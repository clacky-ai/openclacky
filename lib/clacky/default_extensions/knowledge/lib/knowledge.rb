# frozen_string_literal: true

require_relative "store"
require_relative "index"
require_relative "stats"
require_relative "normalizer"

module Clacky
  # Shared entry point for the knowledge extension's hook and tools.
  module Knowledge
    DEFAULT_ROOT = "~/.clacky/knowledge"
    DEFAULT_TOP_K = 10
    SNIPPET_CHARS = 400
    # Chunks run to 600 chars, so a 400-char window can cut the one sentence
    # that answers the question, and the panel only shows the first two lines
    # of the snippet. Start just before the first matched phrase so the hit is
    # visible in both the model's context and the result row.
    SNIPPET_LEAD = 40
    @mutex = Mutex.new

    class << self
      attr_writer :root

      def root
        @root || ENV["CLACKY_KNOWLEDGE_DIR"] || DEFAULT_ROOT
      end

      def store
        Store.new(root)
      end

      def stats
        Stats.new(store)
      end

      def enabled?
        store.enabled?
      end

      # Index cached per root; rebuilt when kb.yml or any entry changes.
      def index
        s = store
        sig = s.signature
        @mutex.synchronize do
          unless @cache && @cache[:root] == s.root && @cache[:sig] == sig
            @cache = { root: s.root, sig: sig, index: Index.new(s.entries) }
          end
          @cache[:index]
        end
      end

      def top_k
        k = store.config["inject_top_k"].to_i
        k > 0 ? k : DEFAULT_TOP_K
      end

      # Hits that can carry an answer. The rest are still injected (a weak
      # snippet may help the model) but the log counts them as a gap.
      def grounding_hits(question, hits)
        Array(hits).select { |h| Index.relevant?(question, h) }
      end

      AGENT_ID = "knowledge"

      # Only the knowledge agent recalls automatically; subagents never do.
      # Making it the default agent in Settings › General is how it covers
      # every new and channel session.
      def inject_for?(agent)
        return false if agent.instance_variable_get(:@is_subagent)
        profile = agent.respond_to?(:agent_profile) && agent.agent_profile
        !!profile && profile.name == AGENT_ID
      end

      # "[K1] title · folder: 书/章 · source: … (id: …)\nsnippet"
      def format_hits(hits, question = nil)
        hits.each_with_index.map do |h, i|
          e = h.entry
          head = ["[K#{i + 1}] #{e.title}", (e.folder.to_s.empty? ? nil : "folder: #{e.folder}"), e.source && "source: #{e.source}"].compact.join(" · ")
          "#{head} (id: #{e.id})\n#{snippet(h.text, question)}"
        end.join("\n\n")
      end

      def snippet(text, question = nil)
        text = text.to_s
        return text if text.length <= SNIPPET_CHARS

        at = match_offset(text, question)
        from = at && at > SNIPPET_LEAD ? [at - SNIPPET_LEAD, text.length - SNIPPET_CHARS].min : 0
        body = text[from, SNIPPET_CHARS]
        body = "#{body}…" if from + SNIPPET_CHARS < text.length
        from > 0 ? "…#{body}" : body
      end

      private def match_offset(text, question)
        terms = Index.tokenize(question.to_s.gsub(Index::QUESTION_FILLERS, " ")).uniq
        return nil if terms.empty?

        haystack = T2S.convert(text).downcase
        terms.map { |t| haystack.index(t) }.compact.min
      end

      def reminder(hits, question = nil)
        <<~MD.strip
          <knowledge_base>
          Passages auto-retrieved from the user's knowledge base for this question (may be partial or irrelevant).
          Ground your answer in them; the [K1] labels are for your reference only — never write them in the reply. If they are not enough, call kb_search with other keywords or kb_read for the full document.
          Do not invent facts the knowledge base does not support; say so when nothing relevant is found.

          #{format_hits(hits, question)}
          </knowledge_base>
        MD
      end
    end
  end
end
