# frozen_string_literal: true

require_relative "../lib/knowledge"

# on_start: search the knowledge base with the user's question and append the
# top hits as a system-injected message, so every user-facing turn (web or
# channel) is grounded without relying on the model to call kb_search.
# Never blocks the turn: any failure is logged and the run continues.

# Loaded once at process start: create entries/ so there is an obvious place
# to drop documents — no kb.yml needed.
Clacky::Knowledge.store.ensure_dirs!
# Add ask_user to whitelists stored by older versions (idempotent).
Clacky::Knowledge.migrate_restricted_tools!

Clacky::ExtensionHookRegistry.add do |user_input, agent, context|
  begin
    # Channel messages arrive with the agent-only sender/group-history prefix.
    question = Clacky::Utils::ChannelPrompt.strip(user_input.to_s).strip
    next if question.empty?
    next unless Clacky::Knowledge.inject_for?(agent)
    next unless Clacky::Knowledge.enabled?

    hits = Clacky::Knowledge.search(question)
    # Logged before the early return: an unanswered question is the most
    # useful row in the log — it is how the gap list gets filled. Only hits
    # that carry the question's terms count as grounding, and a hit that
    # shares a single bigram ("什么" in an unrelated paragraph) is not one.
    Clacky::Knowledge.stats.record(
      question: question,
      hits: Clacky::Knowledge.grounding_hits(question, hits).map { |h| { score: h.score, folder: h.entry.folder } },
      session_id: agent.respond_to?(:session_id) ? agent.session_id : nil,
      session_name: agent.respond_to?(:name) ? agent.name : nil,
      channel_info: agent.respond_to?(:channel_info) ? agent.channel_info : nil
    )
    next if hits.empty?

    agent.history.append(
      role: "user",
      content: Clacky::Knowledge.reminder(hits, question),
      system_injected: true,
      knowledge_recall: true,
      task_id: context&.dig(:run_id).to_i
    )
  rescue StandardError => e
    Clacky::Logger.warn("knowledge.inject_failed", error: e)
  end
  nil
end
