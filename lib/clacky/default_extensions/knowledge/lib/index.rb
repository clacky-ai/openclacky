# frozen_string_literal: true

require_relative "t2s"

module Clacky
  module Knowledge
    # In-memory BM25 over paragraph chunks. Chinese runs are split into
    # overlapping character bigrams (single char when the run is 1 long);
    # Latin letters / digits become lower-cased words. No dictionary needed.
    #
    # #search is what the agent hook, kb_search and the recall test use: a
    # natural-language question still finds its passage. #search_phrase backs
    # the panel's full-text filter only, where the query is taken as one whole
    # phrase that has to appear verbatim in the chunk.
    #
    # Kept behind the index so a hybrid (BM25 + vector) backend can replace it
    # later without touching the hook or tools.
    class Index
      Chunk = Struct.new(:entry, :text, :terms, :length, :hay, keyword_init: true)
      Hit = Struct.new(:entry, :text, :score, keyword_init: true)

      K1 = 1.2
      B = 0.75
      # Same ceiling as Knowledge::SNIPPET_CHARS: a chunk no longer than one
      # snippet window is injected whole, so the sentence carrying the answer
      # can never be the part that gets cut off. Measured on the 3M-character
      # customer pack and the 45K-character test pack: 400 retrieves more
      # required facts per question than 600/500/450 and than 350/300/250,
      # because BM25's length normalisation stops diluting a small chunk and
      # one chunk then covers roughly one topic.
      CHUNK_CHARS = 400
      # What merged paragraphs are joined with. It counts against CHUNK_CHARS
      # like any other character, or the chunk would be two characters longer
      # than one snippet window and injection would cut the merged tail off.
      CHUNK_SEP = "\n\n"

      # Traditional -> simplified, lower-cased; the form both sides match in.
      def self.fold(text)
        T2S.convert(text.to_s).downcase
      end

      def self.tokenize(text)
        T2S.convert(text).downcase.scan(/\p{Han}+|[a-z0-9]+/).flat_map do |run|
          next [run] unless run.match?(/\p{Han}/)
          run.length == 1 ? [run] : run.chars.each_cons(2).map(&:join)
        end
      end

      # Panel filter only: the whole query is one phrase and it has to show up
      # verbatim in a chunk ("水温多少" does not fall back to "水温").
      def self.query_terms(query)
        term = fold(query).strip
        term.empty? ? [] : [term]
      end

      # Whether a passage really answers the question. Filler words match any
      # unrelated paragraph ("什么" appears in half of them), so they are peeled
      # off before deciding: what is left has to show up — two terms for a real
      # question, the only term for a one-word one. Rows that fail this still
      # inject their snippet; only the statistics count them as a gap.
      #
      # Order in the alternation matters: longer phrases first, or "是多少"
      # would be eaten by "多少" and leave a dangling "是".
      QUESTION_FILLERS = /
        是什么人|是什么样的|是什么|是谁|是啥|什么样|什么时候|什么的
        |多少钱|多少|几点|多久|多远|多大|多高|多长|有多
        |怎么样|怎么|怎样|如何|为什么|为啥
        |哪一年|哪一个|哪个|哪些|哪里|哪儿|在哪里|在哪儿
        |请问|想问|我想问|你知道|帮我查|麻烦|一下
        |的话|呢|吗|啊|呀|吧|的
      /x

      def self.relevant?(query, hit)
        terms = tokenize(query.to_s.gsub(QUESTION_FILLERS, " ")).uniq
        return false if terms.empty?

        text = "#{hit.entry.title}\n#{hit.text}".downcase
        covered = terms.count { |t| text.include?(t) }
        covered >= [2, terms.size].min
      end

      # `reuse` is the previous index: a document whose path, mtime and size
      # are all unchanged keeps the chunks already built for it. Folding and
      # merging are the bulk of a build, so skipping them for untouched
      # documents is the whole point — the corpus statistics below are still
      # recomputed over every chunk, which costs a fraction of that and keeps
      # them exact.
      def initialize(entries, reuse: nil)
        cached = reuse.respond_to?(:chunks_by_path) ? reuse.chunks_by_path : {}
        @prints = {}
        @chunks = entries.flat_map do |e|
          print = @prints[e.path] = self.class.fingerprint(e.path)
          kept = cached[[e.path, print]]
          # A reused chunk still points at the previous Entry object, which
          # holds a copy of the body. Rebind it so the index only keeps one
          # Entry per document alive.
          kept ? kept.map { |c| Chunk.new(entry: e, text: c.text, terms: c.terms, length: c.length, hay: c.hay) } : chunk(e)
        end
        @df = Hash.new(0)
        @chunks.each { |c| c.terms.each_key { |t| @df[t] += 1 } }
        total = @chunks.sum(&:length)
        @avg_len = @chunks.empty? ? 0.0 : total.to_f / @chunks.size
        hay_total = @chunks.sum { |c| c.hay.length }
        @avg_hay_len = @chunks.empty? ? 0.0 : hay_total.to_f / @chunks.size
      end

      # [path, fingerprint] -> chunks, for the next build to reuse. The
      # fingerprint is the one taken when this index was built, not a fresh
      # one: the file may already have changed on disk by the time a rebuild
      # asks, and keying on the new value would hand back the stale chunks
      # that the change was supposed to invalidate.
      def chunks_by_path
        @chunks_by_path ||= @chunks.each_with_object({}) do |c, h|
          (h[[c.entry.path, @prints[c.entry.path]]] ||= []) << c
        end
      end

      # Mtime plus size, the same pair Store#signature compares. Cheap enough
      # to stat every document twice per build.
      def self.fingerprint(path)
        stat = File.stat(path)
        [stat.mtime.to_f, stat.size]
      rescue SystemCallError
        nil
      end

      def size
        @chunks.size
      end

      # Best chunks per entry, highest score first. The query is split into
      # bigrams / Latin words, so a question finds a paragraph even though the
      # two are never the same string.
      #
      # `per_entry` lets a second paragraph of the same document compete. The
      # best chunk of a document is often not the one holding the answer: a
      # neighbouring paragraph scores higher on the query terms and, with a
      # single slot per document, evicts it before the limit is applied.
      #
      # `ratio` keeps that second slot honest — it only rides along when it
      # scores within this fraction of the entry's best chunk, so a weak tail
      # paragraph cannot take a slot from a strong paragraph elsewhere.
      # 0 disables the check; `limit` still counts chunks, not documents.
      def search(query, limit: 5, per_entry: 1, ratio: 0.0)
        terms = self.class.tokenize(query).uniq
        return [] if terms.empty? || @chunks.empty?

        by_entry = Hash.new { |h, k| h[k] = [] }
        @chunks.each do |c|
          score = terms.sum { |t| term_score(c, t) }
          next unless score > 0

          by_entry[c.entry.id] << Hit.new(entry: c.entry, text: c.text, score: score)
        end

        top(by_entry, limit, per_entry, ratio)
      end

      # Panel full-text filter: only chunks holding the query phrase verbatim
      # match; more occurrences score higher.
      def search_phrase(query, limit: 5, per_entry: 1, ratio: 0.0)
        term = self.class.query_terms(query).first
        return [] if term.nil? || @chunks.empty?

        counts = @chunks.map { |c| occurrences(c.hay, term) }
        df = counts.count(&:positive?)

        by_entry = Hash.new { |h, k| h[k] = [] }
        @chunks.each_with_index do |c, i|
          tf = counts[i]
          next if tf.zero?

          by_entry[c.entry.id] << Hit.new(entry: c.entry, text: c.text, score: phrase_score(tf, df, c.hay.length))
        end

        top(by_entry, limit, per_entry, ratio)
      end

      private def top(by_entry, limit, per_entry, ratio)
        by_entry.each_value
                .flat_map { |list| pick(list, per_entry, ratio) }
                .sort_by { |h| -h.score }
                .first(limit)
      end

      private def term_score(chunk, term)
        tf = chunk.terms[term]
        return 0.0 unless tf
        n = @chunks.size
        idf = Math.log(1 + (n - @df[term] + 0.5) / (@df[term] + 0.5))
        idf * tf * (K1 + 1) / (tf + K1 * (1 - B + B * chunk.length / @avg_len))
      end

      private def phrase_score(tf, df, length)
        n = @chunks.size
        idf = Math.log(1 + (n - df + 0.5) / (df + 0.5))
        idf * tf * (K1 + 1) / (tf + K1 * (1 - B + B * length / @avg_hay_len))
      end

      private def occurrences(hay, term)
        count = 0
        from = 0
        while (at = hay.index(term, from))
          count += 1
          from = at + term.length
        end
        count
      end

      # The entry's best chunk always goes in; the rest only when they score
      # close enough to it.
      private def pick(list, per_entry, ratio)
        sorted = list.sort_by { |h| -h.score }
        best = sorted.first
        extra = sorted[1, [per_entry - 1, 0].max].to_a
        extra = extra.select { |h| h.score >= best.score * ratio } if ratio > 0
        [best] + extra
      end

      # Paragraphs merged up to CHUNK_CHARS. Separate from #chunk so a caller
      # can cache the pieces of an unchanged document and only pay for folding
      # and scoring here.
      private def chunk_texts(entry)
        paras = entry.body.split(/\n\s*\n/).map(&:strip).reject(&:empty?)
        texts = []
        paras.each do |p|
          split_oversize(p).each do |piece|
            # The separator the merge adds counts against the cap too.
            if texts.empty? || texts.last.length + CHUNK_SEP.length + piece.length > CHUNK_CHARS
              texts << piece.dup
            else
              texts.last << CHUNK_SEP << piece
            end
          end
        end
        texts.empty? ? [""] : texts
      end

      # The title is part of every chunk's terms so a title match lifts all of
      # its paragraphs.
      private def chunk(entry)
        chunk_texts(entry).map do |text|
          full = "#{entry.title}\n#{text}"
          tokens = self.class.tokenize(full)
          Chunk.new(entry: entry, text: text, terms: term_counts(tokens), length: tokens.size,
                    hay: self.class.fold(full))
        end
      end

      # Enumerable#tally is Ruby 2.7+; the gem still ships to 2.6.
      private def term_counts(tokens)
        tokens.each_with_object(Hash.new(0)) { |t, counts| counts[t] += 1 }
      end

      # A paragraph longer than one chunk would fill the whole window by
      # itself and hide everything under it. Cut at sentence ends first, then
      # hard-cut the rare sentence that is still too long.
      private def split_oversize(text)
        return [text] if text.length <= CHUNK_CHARS

        text.split(/(?<=[。！？；!?;])/).flat_map do |s|
          s.length > CHUNK_CHARS ? s.scan(/.{1,#{CHUNK_CHARS}}/m) : [s]
        end
      end
    end
  end
end
