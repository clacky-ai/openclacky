# frozen_string_literal: true

require "json"
require "time"
require "fileutils"
require "date"
require_relative "store"
require_relative "../../../utils/channel_prompt"

module Clacky
  module Knowledge
    # Question log behind the statistics page.
    #
    # One JSON line per question, appended to <root>/stats/YYYY-MM.jsonl, so the
    # date filter is a file choice rather than a full scan: "today" opens one
    # file, and a busy month is only a few MB.
    #
    # A row is grouped by its session: whatever the host calls that
    # conversation ("微信 | 黄土标", a titled web session…) is what the panel
    # shows, so the same code works for IM accounts and for web-only setups.
    # Platform / account / sender ids ride along for the source tag only.
    class Stats
      QUESTION_MAX = 500

      # Column order of a cached row. Arrays instead of hashes: a year of heavy
      # use is ~300k rows, and hashes would hold ~4x the memory for the same data.
      T = 0    # epoch seconds
      Q = 1    # question text
      SID = 2  # session id
      SN = 3   # session name at the time of asking
      SRC = 4  # "web" | "channel"
      PF = 5   # platform (feishu / wecom / weixin / dingtalk / qq)
      CI = 6   # channel instance id
      U = 7    # sender id
      N = 8    # number of hits
      SC = 9   # best score
      F = 10   # folder of the best hit
      COLUMNS = 11

      NO_THEME = "\u0000"
      NO_SESSION = "-"

      RANGE_DAYS = { "today" => 1, "week" => 7, "month" => 30, "all" => 0 }.freeze

      # Above this many distinct questions only the most frequent ones take
      # part in wording normalisation: the long tail can never reach the top-20
      # or the gap list, and a full pairwise comparison would crawl.
      MERGE_CANDIDATES = 300
      MERGE_THRESHOLD = 0.75

      @cache = {}
      @mutex = Mutex.new

      class << self
        attr_reader :cache, :mutex

        def reset_cache!
          mutex.synchronize { cache.clear }
        end
      end

      attr_reader :store

      def initialize(store = nil)
        @store = store || Clacky::Knowledge.store
      end

      # ── Writing ─────────────────────────────────────────────────────────

      # Never raises: a failed log line must not affect an answer.
      def record(question:, hits: [], session_id: nil, session_name: nil, channel_info: nil, now: Time.now)
        info = channel_info || {}
        source = info[:platform].to_s.empty? ? "web" : "channel"
        q = question.to_s.strip
        q = Clacky::Utils::ChannelPrompt.strip(q).strip if source == "channel"
        return if q.empty?

        best = best_hit(hits)
        row = [
          now.to_i,
          q[0, QUESTION_MAX],
          session_id.to_s,
          session_name.to_s[0, 80],
          source,
          source == "channel" ? info[:platform].to_s : "",
          source == "channel" ? instance_id_of(info) : "",
          source == "channel" ? info[:user_id].to_s : "",
          Array(hits).size,
          best ? best[:score].to_f.round(3) : 0.0,
          best ? best[:folder].to_s : ""
        ]
        append(row, now)
        row
      end

      # ── Reading ─────────────────────────────────────────────────────────

      def report(days: 30, session: nil, theme: nil, now: Time.now)
        window = window_for(days, now)
        all = rows_between(window[:from], now)
        labels = session_labels(all)

        rows = all
        rows = rows.select { |r| session_key(r) == session.to_s } unless no_filter?(session)
        rows = rows.select { |r| theme_key(r) == theme_filter(theme) } unless no_filter?(theme)

        {
          range: { days: window[:days], from: iso(Time.at(window[:from].to_i)), to: iso(now) },
          kpi: kpi(rows),
          trend: trend(rows, window, now),
          themes: themes(rows),
          top: top_questions(rows),
          gaps: gaps(rows),
          hours: hours(rows),
          sessions: sessions(rows, labels),
          filters: {
            sessions: session_options(all, labels),
            themes: theme_options(all)
          }
        }
      end

      # ── Files ───────────────────────────────────────────────────────────

      private def append(row, now)
        FileUtils.mkdir_p(store.stats_dir)
        File.open(store.stats_path(now), "a:UTF-8") do |f|
          f.write("#{JSON.generate(row)}\n")
        end
      rescue StandardError => e
        Clacky::Logger.warn("knowledge.stats_write_failed", error: e) if defined?(Clacky::Logger)
        nil
      end

      private def rows_between(from, to)
        months(from, to).flat_map { |path| load_month(path) }.select do |r|
          t = r[T].to_i
          t >= from.to_i && t <= to.to_i
        end
      end

      # Only the month files covering the range; a single day never reads more
      # than the current month.
      private def months(from, to)
        first = Time.at(from.to_i)
        last = Time.at(to.to_i)
        cursor = Date.new(first.year, first.month, 1)
        stop = Date.new(last.year, last.month, 1)
        out = []
        while cursor <= stop
          path = store.stats_path(Time.new(cursor.year, cursor.month, 1))
          out << path if File.file?(path)
          cursor >>= 1
        end
        out
      end

      private def load_month(path)
        stat = File.stat(path)
        signature = [stat.mtime.to_f, stat.size]
        cached = self.class.mutex.synchronize { self.class.cache[path] }
        return cached[:rows] if cached && cached[:signature] == signature

        rows = []
        File.foreach(path, encoding: "UTF-8") do |line|
          row = begin
            JSON.parse(line)
          rescue JSON::ParserError
            nil
          end
          next unless row.is_a?(Array) && row.size == COLUMNS

          # Rows logged before the sender prefix was stripped at write time.
          row[Q] = Clacky::Utils::ChannelPrompt.strip(row[Q]).strip if row[SRC].to_s == "channel"
          rows << row
        end
        self.class.mutex.synchronize { self.class.cache[path] = { signature: signature, rows: rows } }
        rows
      rescue SystemCallError
        []
      end

      private def window_for(days, now)
        count = if days.is_a?(String) && days =~ /\A\d+\z/
                  days.to_i
                elsif days.is_a?(String)
                  RANGE_DAYS[days] || 30
                else
                  days.to_i
                end
        if count <= 0
          { days: 0, from: [earliest_record_time(now), now - (365 * 86_400)].max }
        else
          { days: count, from: Time.at(now.to_i - ((count - 1) * 86_400)).to_date.to_time }
        end
      end

      private def earliest_record_time(now)
        first = Dir.glob(File.join(store.stats_dir, "*.jsonl")).sort.first
        return now - (365 * 86_400) unless first

        stamp = File.basename(first, ".jsonl")
        Time.strptime("#{stamp}-01", "%Y-%m-%d")
      rescue ArgumentError
        now - (365 * 86_400)
      end

      # ── Aggregation ─────────────────────────────────────────────────────

      private def kpi(rows)
        total = rows.size
        hit = rows.count { |r| r[N].to_i.positive? }
        {
          total: total,
          sessions: rows.map { |r| session_key(r) }.uniq.size,
          hit: hit,
          hit_rate: total.zero? ? 0.0 : (hit.to_f / total).round(4),
          gaps: rows.count { |r| r[N].to_i.zero? }
        }
      end

      private def trend(rows, window, now)
        span = (now.to_i - window[:from].to_i) / 86_400
        bucket = if span <= 31 then :day
                 elsif span <= 180 then :week
                 else :month
                 end
        counts = Hash.new(0)
        rows.each { |r| counts[bucket_key(bucket, Time.at(r[T].to_i))] += 1 }
        # Empty buckets stay in the series: a quiet day has to read as a dip,
        # not as a chart whose whole width is one bar. A filter that matched
        # nothing keeps the empty list so the block can say so in words.
        keys = rows.empty? ? [] : bucket_keys(bucket, Time.at(window[:from].to_i), now)
        { bucket: bucket.to_s, buckets: keys.map { |k| { key: k, count: counts[k] } } }
      end

      private def bucket_key(bucket, time)
        case bucket
        when :day then time.strftime("%Y-%m-%d")
        when :week then monday(time).strftime("%Y-%m-%d")
        else time.strftime("%Y-%m")
        end
      end

      private def bucket_keys(bucket, from, now)
        keys = []
        cursor = case bucket
                 when :day then from.to_date
                 when :week then monday(from)
                 else Date.new(from.year, from.month, 1)
                 end
        last = case bucket
               when :day then now.to_date
               when :week then monday(now)
               else Date.new(now.year, now.month, 1)
               end
        while cursor <= last
          keys << (bucket == :month ? cursor.strftime("%Y-%m") : cursor.strftime("%Y-%m-%d"))
          cursor = case bucket
                   when :day then cursor + 1
                   when :week then cursor + 7
                   else cursor >> 1
                   end
        end
        keys
      end

      private def themes(rows)
        counts = Hash.new(0)
        rows.each { |r| counts[theme_key(r)] += 1 }
        total = rows.size
        counts.sort_by { |k, v| [-v, k] }.map do |key, count|
          { key: key == NO_THEME ? nil : key, count: count, share: total.zero? ? 0.0 : (count.to_f / total).round(4) }
        end
      end

      private def top_questions(rows)
        clusters(rows).first(20).map do |c|
          { q: c[:q], count: c[:count], theme: c[:theme] == NO_THEME ? nil : c[:theme], last: iso(Time.at(c[:last])) }
        end
      end

      private def gaps(rows)
        clusters(rows.select { |r| r[N].to_i.zero? }).first(50).map do |c|
          { q: c[:q], count: c[:count], last: iso(Time.at(c[:last])) }
        end
      end

      private def hours(rows)
        counts = Array.new(24, 0)
        rows.each { |r| counts[Time.at(r[T].to_i).hour] += 1 }
        peak = counts.each_with_index.max_by { |v, i| [v, -i] }
        { buckets: counts.each_with_index.map { |v, i| { hour: i, count: v } }, peak: peak && peak[0].positive? ? peak[1] : nil }
      end

      # session id → label, taken from the newest row that still knows the name;
      # a session never renamed falls back to its first question.
      private def session_labels(rows)
        names = {}
        first_q = {}
        first_t = {}
        rows.each do |r|
          sid = session_key(r)
          name = r[SN].to_s.strip
          names[sid] = { t: r[T].to_i, name: name } if !name.empty? && (names[sid].nil? || r[T].to_i >= names[sid][:t])
          if first_t[sid].nil? || r[T].to_i < first_t[sid]
            first_t[sid] = r[T].to_i
            first_q[sid] = r[Q].to_s
          end
        end
        labels = {}
        names.each { |sid, v| labels[sid] = v[:name] }
        first_q.each { |sid, q| labels[sid] ||= q[0, 24] }
        labels
      end

      private def sessions(rows, labels)
        grouped = Hash.new { |h, k| h[k] = { count: 0, days: {}, last: 0, src: "web", pf: "" } }
        rows.each do |r|
          g = grouped[session_key(r)]
          g[:count] += 1
          g[:days][Time.at(r[T].to_i).strftime("%Y-%m-%d")] = true
          g[:last] = [g[:last], r[T].to_i].max
          g[:src] = r[SRC].to_s
          g[:pf] = r[PF].to_s
        end
        grouped.map do |key, g|
          { key: key, name: labels[key] || default_label(key), src: g[:src], platform: g[:pf],
            count: g[:count], days: g[:days].size, last: iso(Time.at(g[:last])) }
        end.sort_by { |g| [-g[:count], g[:name]] }
      end

      private def session_options(rows, labels)
        sessions(rows, labels).map { |s| { key: s[:key], name: s[:name], count: s[:count] } }
      end

      private def theme_options(rows)
        themes(rows).map { |t| { key: t[:key] || NO_THEME, name: t[:key], count: t[:count] } }
      end

      private def default_label(key)
        key == NO_SESSION ? "—" : key[0, 8]
      end

      private def session_key(row)
        sid = row[SID].to_s
        sid.empty? ? NO_SESSION : sid
      end

      private def theme_key(row)
        folder = row[F].to_s
        return NO_THEME if row[N].to_i.zero? || folder.empty?

        folder.split("/").first
      end

      private def theme_filter(theme)
        value = theme.to_s
        value == NO_THEME || value == "unmatched" ? NO_THEME : value
      end

      private def best_hit(hits)
        list = Array(hits)
        return nil if list.empty?

        list.max_by { |h| h[:score].to_f }
      end

      private def instance_id_of(info)
        raw = info[:channel_instance_id].to_s
        raw.empty? ? "default" : raw
      end

      # Not String#strip-based: the "no match" sentinel is a NUL byte, which
      # strip would eat, silently dropping the filter.
      private def no_filter?(value)
        value.nil? || value.to_s.empty?
      end

      private def iso(time)
        time.getlocal.iso8601
      end

      private def monday(time)
        date = time.to_date
        date - (date.wday.zero? ? 6 : date.wday - 1)
      end

      # ── Wording normalisation ───────────────────────────────────────────
      # "门票多少钱" / "门票多少钱？" / "门票多少" are one row: punctuation,
      # polite lead-ins and trailing particles are stripped, then near
      # duplicates are merged by character-bigram Jaccard similarity. Local and
      # deterministic — no model call.

      PUNCT = /[\s[:punct:]、。，！？；：""''‘’“”（）【】《》〈〉…—～·「」『』]/.freeze
      LEAD_IN = /\A(?:请问|想请问|我想问一下|我想问|想问一下|想问下|想问|问一下|问下|你好|您好|打扰一下|麻烦问一下|麻烦问下)[，,。\s]*/.freeze
      TAIL = /(?:吗|呢|呀|啊|吧|哈|嘛|哦|喔|谢谢|多谢)+\z/.freeze

      def normalize(text)
        s = text.to_s.downcase.gsub(PUNCT, "")
        s = s.sub(LEAD_IN, "")
        s = s.sub(TAIL, "")
        s.strip.empty? ? text.to_s.strip : s
      end

      # [{q:, count:, last:, theme:}] — most frequent first.
      # The key is the normalised wording; the label shown is the wording people
      # actually typed (most used, shortest on a tie), so "有讲解吗" never turns
      # into "有讲解" in the list.
      private def clusters(rows)
        grouped = Hash.new { |h, k| h[k] = { key: k, raws: Hash.new(0), count: 0, last: 0, themes: Hash.new(0) } }
        rows.each do |r|
          c = grouped[normalize(r[Q])]
          c[:raws][r[Q].to_s] += 1
          c[:count] += 1
          c[:last] = [c[:last], r[T].to_i].max
          c[:themes][theme_key(r)] += 1
        end
        merged = merge_similar(grouped.values)
        merged.each do |c|
          c[:q] = pick_label(c[:raws])
          c[:theme] = c[:themes].max_by { |k, v| [v, k == NO_THEME ? 0 : 1] }&.first || NO_THEME
          c.delete(:themes)
          c.delete(:raws)
          c.delete(:key)
        end
        merged.sort_by { |c| [-c[:count], c[:q]] }
      end

      private def pick_label(raws)
        best = raws.max_by { |text, count| [count, -text.length] }
        best ? best.first : ""
      end

      private def merge_similar(items)
        items = items.sort_by { |i| [-i[:count], i[:key]] }
        head = items.first(MERGE_CANDIDATES)
        tail = items.drop(MERGE_CANDIDATES)
        return items if head.size < 2

        grams = head.map { |i| bigrams(i[:key]) }
        parent = (0...head.size).to_a
        find = lambda do |i|
          i = parent[i] while parent[i] != i
          i
        end
        head.each_with_index do |a, i|
          ((i + 1)...head.size).each do |j|
            next if (a[:key].length - head[j][:key].length).abs > 3
            next unless similar_grams?(grams[i], grams[j])

            ri = find.call(i)
            rj = find.call(j)
            parent[rj] = ri unless ri == rj
          end
        end

        buckets = Hash.new { |h, k| h[k] = [] }
        head.each_with_index { |item, i| buckets[find.call(i)] << item }
        tail + buckets.values.map do |members|
          raws = Hash.new(0)
          themes = Hash.new(0)
          members.each do |m|
            m[:raws].each { |text, n| raws[text] += n }
            m[:themes].each { |k, v| themes[k] += v }
          end
          { key: members.first[:key], raws: raws, count: members.reduce(0) { |acc, m| acc + m[:count] },
            last: members.map { |m| m[:last] }.max, themes: themes }
        end
      end

      private def bigrams(text)
        chars = text.to_s.chars
        return [text.to_s] if chars.size < 2

        chars.each_cons(2).map { |a, b| "#{a}#{b}" }.uniq
      end

      private def similar_grams?(a, b)
        return true if a == b

        inter = (a & b).size
        return false if inter.zero?

        inter.to_f / (a.size + b.size - inter) >= MERGE_THRESHOLD
      end
    end
  end
end
