# frozen_string_literal: true

module Clacky
  module Knowledge
    # Folds traditional characters to simplified before tokenizing, so a
    # simplified question can hit a traditional document. The table is a
    # trimmed copy of OpenCC's TSCharacters.txt (Apache-2.0): only one-to-one
    # character pairs, identity mappings dropped.
    #
    # String#tr does the work in C: keys and values line up positionally, so
    # it is a single pass over the text with no per-character block call.
    module T2S
      TABLE_PATH = File.expand_path("t2s.txt", __dir__)

      # Variant forms, not simplified/traditional pairs, so OpenCC's table has
      # none of them. Hakka sources use both spellings interchangeably; fold
      # the rarer one onto the common one so retrieval matches either way.
      VARIANTS = {
        "畬" => "畲",
        "猺" => "瑶"
      }.freeze

      # Most packs are entirely simplified, and String#tr still walks the
      # whole text against the 2000-character mapping on every call — by far
      # the dominant cost of building an index. Test for a single traditional
      # character first and skip the conversion when there is none; on a
      # simplified-only corpus that removes the conversion from the profile
      # entirely (2.3 s -> 0.14 s on 26 000 chunks).
      def self.convert(text)
        s = text.to_s
        s.match?(traditional) ? s.tr(from, to) : s
      end

      def self.traditional
        @traditional ||= Regexp.new("[#{Regexp.escape(from)}]")
      end

      def self.pairs
        @pairs ||= File.readlines(TABLE_PATH, chomp: true, encoding: "UTF-8")
                       .each_with_object({}) do |line, acc|
          source, target = line.split("\t", 2)
          acc[source] = target if source && target
        end.merge(VARIANTS).freeze
      end

      def self.from
        @from ||= pairs.keys.join.freeze
      end

      def self.to
        @to ||= pairs.values.join.freeze
      end
    end
  end
end
