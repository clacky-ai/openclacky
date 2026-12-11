# frozen_string_literal: true

module Clacky
  module Knowledge
    # PDF / Word extraction drops paragraph structure: a chapter can arrive as
    # one 40 000-character line, wrapped lines stay wrapped, and page breaks
    # glue a heading onto the sentence before it. The index splits on blank
    # lines only, so a document without blank lines becomes a single chunk and
    # search can never see past its first 400 characters.
    #
    # `reflow` puts the blank lines back and caps paragraph length. It moves
    # whitespace and nothing else — no character is edited, reordered or
    # dropped — and the result is checked against the input before it is
    # returned, so a bug here can never damage an entry.
    module Normalizer
      # Same 600 as Index::CHUNK_CHARS: a paragraph longer than one chunk is
      # cut. TARGET keeps the pieces from coming out as a long one plus a
      # scrap.
      CHUNK = 600
      TARGET = 420

      # A line ending like this closes a paragraph, so the next line starts a
      # new one instead of continuing this sentence.
      SENT_END = /[。！？；…]$|[.!?;]\z/
      # Headings that carry no Markdown marker but obviously begin a section.
      BREAK_BEFORE = /\A(?>第[一二三四五六七八九十百千零〇\d]+[章节篇回讲]|[一二三四五六七八九十]+、|（[一二三四五六七八九十]+）|\([一二三四五六七八九十]+\)|【|摘\s*要|内容摘要|关键词|参考文献|引用文献|注\s*释|结\s*语|绪\s*论|前\s*言|附\s*录|\d+[\.、]\s*|(?:Chapter|Section|Abstract|Keywords|References|Introduction|Conclusion)\b)/i
      # Lines that already are a structure of their own — Markdown blocks,
      # table rows, list items — must not be glued onto a paragraph.
      STRUCT = /\A(\#{1,6}\s|[-*+•]\s|\d+[.)]\s|\||>\s|```|={3,}|-{3,}|\+{3,})/
      TABLE = /\A\|/
      LIST  = /\A([-*+•]\s|\d+[.)]\s)/

      def self.reflow(text)
        src = text.to_s
        return src if src.strip.empty?

        out = src.split(/(?:\r?\n[ \t]*){2,}/).map { |block| reflow_block(block) }.join("\n\n")
        same_text?(src, out) ? out : src
      end

      # Only whitespace may move between the two versions.
      def self.same_text?(a, b)
        squeeze(a) == squeeze(b)
      end

      def self.squeeze(text)
        text.to_s.gsub(/\s+/, "")
      end

      def self.reflow_block(block)
        paras = []
        block.split("\n").each do |raw|
          line = raw.strip
          next if line.empty?

          if line =~ STRUCT || line.count("\t") >= 2
            paras << [:raw, line]
          elsif line =~ BREAK_BEFORE && !paras.empty?
            # A heading owns its line: the sentence under it is a new paragraph
            # even though the heading carries no closing punctuation.
            paras << [:head, line]
          elsif paras.empty? || raw.start_with?("\u3000\u3000") || paras.last[0] != :body || paras.last[1] =~ SENT_END
            paras << [:body, line]
          else
            paras.last[1] = glue(paras.last[1], line)
          end
        end

        out = []
        paras.each do |kind, text|
          (kind == :body ? split_long(text) : [text]).each do |piece|
            if out.empty?
              out << [kind, piece]
            elsif kind == :raw && out.last[0] == :raw && same_structure?(out.last[1], piece)
              out.last[1] += "\n#{piece}"
            else
              out << [kind, piece]
            end
          end
        end
        out.map { |_kind, text| text }.join("\n\n")
      end

      # Table rows and list items only make sense glued to their neighbours;
      # a heading or a fenced block needs the blank line.
      def self.same_structure?(a, b)
        return true if a =~ TABLE && b =~ TABLE
        return true if a =~ LIST && b =~ LIST

        a.count("\t") >= 2 && b.count("\t") >= 2
      end

      # English wraps mid-sentence, so a blind join fuses two words. CJK needs
      # no separator at all.
      def self.glue(head, tail)
        head =~ %r{[A-Za-z0-9,;:]$} && tail =~ /\A[A-Za-z0-9]/ ? "#{head} #{tail}" : "#{head}#{tail}"
      end

      def self.split_long(text)
        return [text] if text.length <= CHUNK

        pieces = text.split(/(?<=[。！？])/).flat_map { |s| s.length <= CHUNK ? [s] : chop(s) }

        out = []
        buf = +""
        pieces.each do |piece|
          if !buf.empty? && (buf.length >= TARGET || buf.length + piece.length > CHUNK)
            out << buf
            buf = +""
          end
          buf << piece
        end
        out << buf unless buf.empty?
        out
      end

      # A single sentence longer than a chunk (an abstract with no full stop,
      # a wall of OCR text) — fall back to clause marks, then to a hard cut.
      def self.chop(sentence)
        out = []
        buf = +""
        sentence.split(/(?<=[，；、,;])/).each do |part|
          while part.length > CHUNK
            out << part[0, CHUNK]
            part = part[CHUNK..-1]
          end
          if buf.length + part.length > CHUNK
            out << buf
            buf = +""
          end
          buf << part
        end
        out << buf unless buf.empty?
        out.reject(&:empty?)
      end
    end
  end
end
