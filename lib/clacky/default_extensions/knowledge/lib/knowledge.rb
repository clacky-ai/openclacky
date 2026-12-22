# frozen_string_literal: true

require_relative "store"
require_relative "index"
require_relative "stats"
require_relative "normalizer"

module Clacky
  # Shared entry point for the knowledge extension's hook and tools.
  module Knowledge
    DEFAULT_ROOT = "~/.clacky/knowledge"
    # Chunks, not documents: with two chunks per entry these come from roughly
    # nine documents. Raised from 10 together with the per-entry quota — a
    # second chunk of an already matched document has to fit inside the limit
    # or it is cut off again right after being scored.
    DEFAULT_TOP_K = 18
    # How many chunks of one document may be injected. The search hits are
    # ranked per chunk but the answer often sits in the paragraph next to the
    # one that scored best.
    DEFAULT_PER_ENTRY = 2
    # A second chunk only rides along when it scores at least this fraction of
    # its document's best chunk, so a weak tail paragraph cannot take a slot
    # from a strong paragraph elsewhere.
    DEFAULT_RATIO = 0.7
    SNIPPET_CHARS = 400
    # Chunks are capped at Index::CHUNK_CHARS, which equals SNIPPET_CHARS, so
    # a snippet is normally the whole chunk. This window still slides when
    # something longer reaches it — a pack indexed before the cap changed.
    SNIPPET_LEAD = 80
    # Panel result rows clamp to two lines, so the panel gets a much shorter
    # window that starts just before the match. Recall keeps its own #snippet
    # and the whole chunk.
    EXCERPT_CHARS = 160
    EXCERPT_LEAD = 20
    AGENT_ID = "knowledge"
    # Tools the owner switch pins the agent to when "allow all tools" is
    # off. ask_user joins only when follow-up suggestions are enabled.
    RESTRICTED_TOOLS = %w[kb_search kb_read].freeze
    FOLLOW_UP_TOOL = "ask_user"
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
            # Pass the previous index so unchanged documents keep their
            # chunks; tokenising them again is the bulk of a rebuild.
            prior = @cache && @cache[:root] == s.root ? @cache[:index] : nil
            @cache = { root: s.root, sig: sig, index: Index.new(s.entries, reuse: prior) }
          end
          @cache[:index]
        end
      end

      def top_k(config = store.config)
        k = config["inject_top_k"].to_i
        k > 0 ? k : DEFAULT_TOP_K
      end

      # 1 reproduces the old "never show one document twice" behaviour.
      def per_entry(config = store.config)
        raw = config["inject_per_entry"]
        return DEFAULT_PER_ENTRY if raw.nil?

        n = raw.to_i
        n > 0 ? n : 1
      end

      def ratio(config = store.config)
        raw = config["inject_ratio"]
        return DEFAULT_RATIO if raw.nil?

        r = raw.to_f
        r.negative? ? 0.0 : [r, 1.0].min
      end

      # One entry point for "what would the agent see". The inject hook, the
      # recall tester and the panel preview all go through it, otherwise the
      # numbers they report describe a different retriever than the one that
      # actually answers.
      def search(question, limit: nil)
        config = store.config
        index.search(
          question,
          limit: limit || top_k(config),
          per_entry: per_entry(config),
          ratio: ratio(config)
        )
      end

      # Hits that can carry an answer. The rest are still injected (a weak
      # snippet may help the model) but the log counts them as a gap.
      def grounding_hits(question, hits)
        Array(hits).select { |h| Index.relevant?(question, h) }
      end

      # Owner setting: whether the knowledge agent appends 2-3 suggested
      # follow-up questions to every knowledge-base answer. Off by default.
      def follow_up_questions?
        settings = Clacky::ExtensionLoader.agent_settings(AGENT_ID)
        agents = settings["agents"]
        entry = agents.is_a?(Hash) ? agents[AGENT_ID] : nil
        entry.is_a?(Hash) && entry["follow_up_questions"] == true
      rescue StandardError
        false
      end

      # Tool whitelist used when "allow all tools" is off. ask_user is only
      # granted when follow-up suggestions are enabled.
      def restricted_tools(follow_up: follow_up_questions?)
        follow_up ? RESTRICTED_TOOLS + [FOLLOW_UP_TOOL] : RESTRICTED_TOOLS.dup
      end

      # Persist both owner switches together without dropping unrelated
      # settings from agent_settings.yml.
      def save_settings(allow_all:, follow_up_questions:)
        settings = Clacky::ExtensionLoader.agent_settings(AGENT_ID)
        agents = settings["agents"].is_a?(Hash) ? settings["agents"] : {}
        entry = agents[AGENT_ID].is_a?(Hash) ? agents[AGENT_ID] : {}

        if allow_all
          entry.delete("tools_allow")
        else
          entry["tools_allow"] = restricted_tools(follow_up: follow_up_questions)
        end
        if follow_up_questions
          entry["follow_up_questions"] = true
        else
          entry.delete("follow_up_questions")
        end

        if entry.empty?
          agents.delete(AGENT_ID)
        else
          agents[AGENT_ID] = entry
        end
        if agents.empty?
          settings.delete("agents")
        else
          settings["agents"] = agents
        end
        Clacky::ExtensionLoader.save_agent_settings(AGENT_ID, settings)
      end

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

      def excerpt(text, terms)
        text = text.to_s
        return text if text.length <= EXCERPT_CHARS

        at = offset_of(text, terms)
        from = at && at > EXCERPT_LEAD ? at - EXCERPT_LEAD : 0
        body = text[from, EXCERPT_CHARS]
        body = "#{body}…" if from + EXCERPT_CHARS < text.length
        from > 0 ? "…#{body}" : body
      end

      private def match_offset(text, question)
        terms = Index.tokenize(question.to_s.gsub(Index::QUESTION_FILLERS, " ")).uniq
        return nil if terms.empty?

        offset_of(text, terms)
      end

      private def offset_of(text, terms)
        haystack = Index.fold(text)
        Array(terms).map { |t| haystack.index(Index.fold(t)) }.compact.min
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
