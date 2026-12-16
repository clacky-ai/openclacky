# frozen_string_literal: true

module Clacky
  module Utils
    # Agent-only context prepended to channel messages; build and strip share these fragments.
    module ChannelPrompt
      SENDER_OPEN        = "[Sender: "
      SENDER_CLOSE       = "]"
      GROUP_HEADER_OPEN  = "[Group chat history ("
      GROUP_HEADER_CLOSE = " messages)]"
      NOTICE_OPEN        = "[System Notice] "
      SEPARATOR          = "---"

      SENDER_LINE = /#{Regexp.escape(SENDER_OPEN)}[^#{Regexp.escape(SENDER_CLOSE)}]*#{Regexp.escape(SENDER_CLOSE)}\n?/.freeze
      GROUP_BLOCK = /#{Regexp.escape(GROUP_HEADER_OPEN)}\d+#{Regexp.escape(GROUP_HEADER_CLOSE)}\n.*?\n#{Regexp.escape(SEPARATOR)}\n/m.freeze
      NOTICE_BLOCK = /#{Regexp.escape(NOTICE_OPEN)}.*?\n#{Regexp.escape(SEPARATOR)}\n/m.freeze
      # Only the leading context blocks and the first sender line go, so one the user typed at the start of their text survives.
      PREFIX = /\A(?:(?:#{NOTICE_BLOCK})|(?:#{GROUP_BLOCK}))*#{SENDER_LINE}/.freeze

      # @param history [Array<Hash>, nil] group chat entries with :user_id and :text
      # @param notices [Array<String>, nil] agent-only notes about this message's context
      def self.build(text, sender:, history: nil, notices: nil)
        sender_line = "#{SENDER_OPEN}#{sender}#{SENDER_CLOSE}"
        blocks = Array(notices).map { |n| notice_block(n) }
        blocks << group_block(history) if history && !history.empty?
        return "#{sender_line}\n#{text}" if blocks.empty?

        (blocks + [sender_line, text.to_s]).join("\n")
      end

      def self.notice_block(notice)
        "#{NOTICE_OPEN}#{notice.to_s.tr("\n", " ")}\n#{SEPARATOR}"
      end

      def self.group_block(history)
        header = "#{GROUP_HEADER_OPEN}#{history.size}#{GROUP_HEADER_CLOSE}"
        lines  = history.map { |e| "#{e[:user_id]}: #{e[:text]}" }.join("\n")
        [header, lines, SEPARATOR].join("\n")
      end

      def self.strip(text)
        text.to_s.sub(PREFIX, "")
      end
    end
  end
end
