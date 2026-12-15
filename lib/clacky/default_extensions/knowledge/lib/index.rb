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
      CHUNK_CHARS = 600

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

      def initialize(entries)
        @chunks = entries.flat_map { |e| chunk(e) }
        @df = Hash.new(0)
        @chunks.each { |c| c.terms.each_key { |t| @df[t] += 1 } }
        total = @chunks.sum(&:length)
        @avg_len = @chunks.empty? ? 0.0 : total.to_f / @chunks.size
        hay_total = @chunks.sum { |c| c.hay.length }
        @avg_hay_len = @chunks.empty? ? 0.0 : hay_total.to_f / @chunks.size
      end

      def size
        @chunks.size
      end

      # Best chunk per entry, highest score first. The query is split into
      # bigrams / Latin words, so a question finds a paragraph even though the
      # two are never the same string.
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

      # Panel full-text filter: only chunks holding the query phrase verbatim
      # match; more occurrences score higher.
      def search_phrase(query, limit: 5)
        term = self.class.query_terms(query).first
        return [] if term.nil? || @chunks.empty?

        counts = @chunks.map { |c| occurrences(c.hay, term) }
        df = counts.count(&:positive?)

        best = {}
        @chunks.each_with_index do |c, i|
          tf = counts[i]
          next if tf.zero?
          score = phrase_score(tf, df, c.hay.length)
          prev = best[c.entry.id]
          best[c.entry.id] = Hit.new(entry: c.entry, text: c.text, score: score) if prev.nil? || score > prev.score
        end
        best.values.sort_by { |h| -h.score }.first(limit)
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
    end
  end
end
