# frozen_string_literal: true

require_relative "t2s"

module Clacky
  module Knowledge
    # In-memory BM25 over paragraph chunks. Chinese runs are split into
    # overlapping character bigrams (single char when the run is 1 long);
    # Latin letters / digits become lower-cased words. No dictionary needed.
    #
    # Kept behind #search(query, limit:) so a hybrid (BM25 + vector) backend
    # can replace it later without touching the hook or tools.
    class Index
      Chunk = Struct.new(:entry, :text, :terms, :length, keyword_init: true)
      Hit = Struct.new(:entry, :text, :score, keyword_init: true)

      K1 = 1.2
      B = 0.75
      CHUNK_CHARS = 600

      def self.tokenize(text)
        T2S.convert(text).downcase.scan(/\p{Han}+|[a-z0-9]+/).flat_map do |run|
          next [run] unless run.match?(/\p{Han}/)
          run.length == 1 ? [run] : run.chars.each_cons(2).map(&:join)
        end
      end

      def initialize(entries)
        @chunks = entries.flat_map { |e| chunk(e) }
        @df = Hash.new(0)
        @chunks.each { |c| c.terms.each_key { |t| @df[t] += 1 } }
        total = @chunks.sum(&:length)
        @avg_len = @chunks.empty? ? 0.0 : total.to_f / @chunks.size
      end

      def size
        @chunks.size
      end

      # Best chunk per entry, highest score first.
      def search(query, limit: 5)
        terms = self.class.tokenize(query).uniq
        return [] if terms.empty? || @chunks.empty?

        best = {}
        @chunks.each do |c|
          score = terms.sum { |t| term_score(c, t) }
          next unless score > 0
          prev = best[c.entry.id]
          best[c.entry.id] = Hit.new(entry: c.entry, text: c.text, score: score) if prev.nil? || score > prev.score
        end
        best.values.sort_by { |h| -h.score }.first(limit)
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

      private def term_score(chunk, term)
        tf = chunk.terms[term]
        return 0.0 unless tf
        n = @chunks.size
        idf = Math.log(1 + (n - @df[term] + 0.5) / (@df[term] + 0.5))
        idf * tf * (K1 + 1) / (tf + K1 * (1 - B + B * chunk.length / @avg_len))
      end

      # Paragraphs merged up to CHUNK_CHARS; the title is prepended to every
      # chunk's terms so a title match lifts all of its paragraphs.
      private def chunk(entry)
        paras = entry.body.split(/\n\s*\n/).map(&:strip).reject(&:empty?)
        texts = []
        paras.each do |p|
          if texts.empty? || texts.last.length + p.length > CHUNK_CHARS
            texts << p.dup
          else
            texts.last << "\n\n" << p
          end
        end
        texts = [""] if texts.empty?
        texts.map do |text|
          tokens = self.class.tokenize("#{entry.title}\n#{text}")
          Chunk.new(entry: entry, text: text, terms: term_counts(tokens), length: tokens.size)
        end
      end

      # Enumerable#tally is Ruby 2.7+; the gem still ships to 2.6.
      private def term_counts(tokens)
        tokens.each_with_object(Hash.new(0)) { |t, counts| counts[t] += 1 }
      end
    end
  end
end
