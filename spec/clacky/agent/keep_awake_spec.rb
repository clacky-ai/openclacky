# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::Agent, "keep awake during tasks" do
  let(:config) do
    Clacky::AgentConfig.new(memory_update_enabled: false, skill_evolution: { enabled: false },
                            keep_awake_enabled: true)
  end
  let(:client) { Clacky::Client.new("test", base_url: "https://unused.invalid", model: "test") }
  let(:ui) { double("ui").as_null_object }
  let(:agent) do
    described_class.new(client, config, working_dir: Dir.pwd, ui: ui, profile: "coding",
                        session_id: Clacky::SessionManager.generate_id, source: :web)
  end
  let(:keep_awake) { Clacky::Utils::KeepAwake }

  before do
    allow(keep_awake).to receive(:acquire)
    allow(keep_awake).to receive(:heartbeat)
    allow(keep_awake).to receive(:release)
    allow(agent).to receive(:run_skill_evolution_hooks)
    allow(agent).to receive(:run_memory_update_subagent)
    allow(Clacky::Telemetry).to receive(:task!)
    allow(agent).to receive(:maybe_continue_goal).and_return(nil)
  end

  it "acquires and releases around a normal task" do
    allow(agent).to receive(:think).and_return({ content: "done", tool_calls: [] })

    expect(agent.run("request")[:status]).to eq(:success)

    expect(keep_awake).to have_received(:acquire).once
    expect(keep_awake).to have_received(:release).once
  end

  it "heartbeats once per iteration" do
    allow(agent).to receive(:think).and_return({ content: "done", tool_calls: [] })

    agent.run("request")

    expect(keep_awake).to have_received(:heartbeat).once
  end

  it "does nothing when the setting is off" do
    config.keep_awake_enabled = false
    allow(agent).to receive(:think).and_return({ content: "done", tool_calls: [] })

    agent.run("request")

    expect(keep_awake).not_to have_received(:acquire)
    expect(keep_awake).not_to have_received(:heartbeat)
    expect(keep_awake).not_to have_received(:release)
  end

  it "releases when the task raises" do
    allow(agent).to receive(:think).and_raise(StandardError, "boom")

    expect { agent.run("request") }.to raise_error(StandardError, "boom")

    expect(keep_awake).to have_received(:release).once
  end

  it "releases when the task is interrupted" do
    allow(agent).to receive(:think).and_raise(Clacky::AgentInterrupted, "stop")

    expect { agent.run("request") }.to raise_error(Clacky::AgentInterrupted)

    expect(keep_awake).to have_received(:release).once
  end

  it "does not acquire for /goal control commands that return early" do
    result = agent.run("/goal status")

    expect(result).to be_a(Hash)
    expect(keep_awake).not_to have_received(:acquire)
    expect(keep_awake).not_to have_received(:release)
  end

  it "releases when an on_start hook short-circuits the task" do
    agent.add_hook(:on_start) { { action: :handled, result: { status: :success } } }

    agent.run("request")

    expect(keep_awake).to have_received(:acquire).once
    expect(keep_awake).to have_received(:release).once
  end

  it "holds the lock from before the first model call until after the last one" do
    order = []
    allow(keep_awake).to receive(:acquire) { order << :acquire }
    allow(keep_awake).to receive(:release) { order << :release }
    allow(agent).to receive(:think) { order << :think; { content: "done", tool_calls: [] } }

    agent.run("request")

    expect(order).to eq(%i[acquire think release])
  end

  it "stops heartbeat but still releases when the setting is switched off mid-task" do
    calls = 0
    allow(agent).to receive(:think) do
      calls += 1
      config.keep_awake_enabled = false
      calls < 2 ? { content: nil, tool_calls: [{ name: "calculator", arguments: '{"expression":"1+1"}' }] } : { content: "done", tool_calls: [] }
    end

    agent.run("request")

    expect(keep_awake).to have_received(:heartbeat).once
    expect(keep_awake).to have_received(:release).once
  end
end
