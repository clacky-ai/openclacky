# frozen_string_literal: true

require_relative "t2s"

module Clacky
  module Knowledge
    # In-memory BM25 over paragraph chunks with exact string matching. The
    # query is taken as one phrase (see .query_terms); a chunk matches only
    # when that phrase appears in it verbatim. Bigram splitting is gone: a
    # text that merely shares "家山" with "客家山歌" no longer matches.
    #
    # Kept behind #search so a hybrid (BM25 + vector) backend can replace it
    # later without touching the hook or tools.
    class Index
      Chunk = Struct.new(:entry, :text, :hay, :length, keyword_init: true)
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

      # The whole query is one phrase and it has to show up verbatim in a
      # chunk. Nothing is stripped or split, so "振成楼在哪里" looks for exactly
      # that run of characters — never for "振成楼" and "在哪里" on their own.
      def self.query_terms(query)
        term = fold(query).strip
        term.empty? ? [] : [term]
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
          kept ? kept.map { |c| Chunk.new(entry: e, text: c.text, hay: c.hay, length: c.length) } : chunk(e)
        end
        total = @chunks.sum(&:length)
        @avg_len = @chunks.empty? ? 0.0 : total.to_f / @chunks.size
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

      # Best chunks per entry, highest score first. Only chunks holding the
      # query phrase verbatim match; more occurrences score higher.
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
        term = self.class.query_terms(query).first
        return [] if term.nil? || @chunks.empty?

        counts = @chunks.map { |c| occurrences(c.hay, term) }
        df = counts.count(&:positive?)

        by_entry = Hash.new { |h, k| h[k] = [] }
        @chunks.each_with_index do |c, i|
          tf = counts[i]
          next if tf.zero?

          by_entry[c.entry.id] << Hit.new(entry: c.entry, text: c.text, score: term_score(tf, df, c.length))
        end

        by_entry.each_value
                .flat_map { |list| pick(list, per_entry, ratio) }
                .sort_by { |h| -h.score }
                .first(limit)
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

      # The title is part of every chunk's haystack so a title match lifts all
      # of its paragraphs.
      private def chunk(entry)
        chunk_texts(entry).map do |text|
          hay = self.class.fold("#{entry.title}\n#{text}")
          Chunk.new(entry: entry, text: text, hay: hay, length: hay.length)
        end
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
