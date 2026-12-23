# frozen_string_literal: true

require_relative "advisor"

# on_complete: a run has ended — reset the per-run analysis budget so the
# next run starts fresh.
Clacky::ExtensionHookRegistry.add do |_result, agent, context|
  enabled = Clacky::Advisor.enabled_for?(agent)
  worker = enabled ? Clacky::Advisor.worker_for(agent) : agent.instance_variable_get(:@advisor_worker)
  next unless worker

  successful = context[:status] == "completed" && !context[:handled]
  worker.finish_run(analyze: enabled && successful, run_id: context[:run_id])
end
