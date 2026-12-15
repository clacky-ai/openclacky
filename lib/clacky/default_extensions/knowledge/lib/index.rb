# frozen_string_literal: true

require_relative "t2s"

module Clacky
  module Knowledge
    # In-memory BM25 over paragraph chunks with exact string matching. The
    # query is taken as one phrase (see .query_terms); a chunk matches only
    # when that phrase appears in it verbatim. Bigram splitting is gone: a
    # text that merely shares "家山" with "客家山歌" no longer matches.
    #
    # Kept behind #search(query, limit:) so a hybrid (BM25 + vector) backend
    # can replace it later without touching the hook or tools.
    class Index
      Chunk = Struct.new(:entry, :text, :hay, :length, keyword_init: true)
      Hit = Struct.new(:entry, :text, :score, keyword_init: true)

      K1 = 1.2
      B = 0.75
      CHUNK_CHARS = 600

      # Traditional -> simplified, lower-cased; the form both sides match in.
      def self.fold(text)
        T2S.convert(text.to_s).downcase
      end

      # The whole query is one phrase and it has to show up verbatim in a
      # chunk. Nothing is stripped or split, so "振成楼在哪里" looks for exactly
      # that run of characters — never for "振成楼" and "在哪里" on their own.
      def self.query_terms(query)
        term = fold(query).strip
        term.empty? ? [] : [term]
      end

      def initialize(entries)
        @chunks = entries.flat_map { |e| chunk(e) }
        @avg_len = @chunks.empty? ? 0.0 : @chunks.sum(&:length).to_f / @chunks.size
      end

      def size
        @chunks.size
      end

      # Best chunk per entry, highest score first. Only chunks holding the
      # query phrase verbatim match; more occurrences score higher.
      def search(query, limit: 5)
        term = self.class.query_terms(query).first
        return [] if term.nil? || @chunks.empty?

        counts = @chunks.map { |c| occurrences(c.hay, term) }
        df = counts.count(&:positive?)

        best = {}
        @chunks.each_with_index do |c, i|
          tf = counts[i]
          next if tf.zero?
          score = term_score(tf, df, c.length)
          prev = best[c.entry.id]
          best[c.entry.id] = Hit.new(entry: c.entry, text: c.text, score: score) if prev.nil? || score > prev.score
        end
        best.values.sort_by { |h| -h.score }.first(limit)
      end

      private def term_score(tf, df, length)
        n = @chunks.size
        idf = Math.log(1 + (n - df + 0.5) / (df + 0.5))
        idf * tf * (K1 + 1) / (tf + K1 * (1 - B + B * length / @avg_len))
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

      # Paragraphs merged up to CHUNK_CHARS; the title is part of every chunk's
      # haystack so a title match lifts all of its paragraphs.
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
          hay = self.class.fold("#{entry.title}\n#{text}")
          Chunk.new(entry: entry, text: text, hay: hay, length: hay.length)
        end
      end
    end
  end
end
