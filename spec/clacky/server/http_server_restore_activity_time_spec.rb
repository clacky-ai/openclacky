# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "json"
require "time"
require "clacky/server/http_server"

RSpec.describe Clacky::Server::HttpServer, "restore activity time" do
  let(:config) { Clacky::AgentConfig.new }

  def write_session_file(dir, session_id:, created_at:, updated_at:)
    data = {
      session_id:    session_id,
      name:          "old-session",
      created_at:    created_at,
      updated_at:    updated_at,
      working_dir:   "/tmp",
      source:        "manual",
      agent_profile: "general",
      pinned:        false,
      messages:      [],
      stats:         { total_tasks: 0, total_cost_usd: 0.0 },
    }
    datetime = Time.parse(created_at).strftime("%Y-%m-%d-%H-%M-%S")
    short_id = session_id[0..7]
    File.write(File.join(dir, "#{datetime}-#{short_id}.json"), JSON.pretty_generate(data))
  end

  it "keeps the persisted last activity when restoring a session for viewing" do
    Dir.mktmpdir("clacky_restore_time_spec") do |dir|
      old_time = "2026-06-28T11:49:00+08:00"
      write_session_file(dir, session_id: "sess_01", created_at: old_time, updated_at: old_time)

      manager  = Clacky::SessionManager.new(sessions_dir: dir)
      registry = Clacky::Server::SessionRegistry.new(session_manager: manager, agent_config: config)
      server = described_class.allocate.tap do |s|
        s.instance_variable_set(:@registry, registry)
        s.instance_variable_set(:@session_manager, manager)
        s.instance_variable_set(:@agent_config, config)
        s.instance_variable_set(:@client_factory, -> { double("client") })
      end

      allow(Clacky::Agent).to receive(:from_session).and_return(double("agent").as_null_object)

      session_data = manager.load("sess_01")
      server.send(:build_session_from_data, session_data)

      expect(registry.get("sess_01")[:updated_at]).to eq(Time.parse(old_time))
      expect(registry.snapshot("sess_01")[:updated_at]).to eq(old_time)
    end
  end

  it "falls back to the current time when the session has no persisted stamp" do
    Dir.mktmpdir("clacky_restore_time_spec") do |dir|
      old_time = "2026-06-28T11:49:00+08:00"
      write_session_file(dir, session_id: "sess_02", created_at: old_time, updated_at: old_time)

      manager  = Clacky::SessionManager.new(sessions_dir: dir)
      registry = Clacky::Server::SessionRegistry.new(session_manager: manager, agent_config: config)
      server = described_class.allocate.tap do |s|
        s.instance_variable_set(:@registry, registry)
        s.instance_variable_set(:@session_manager, manager)
        s.instance_variable_set(:@agent_config, config)
        s.instance_variable_set(:@client_factory, -> { double("client") })
      end

      allow(Clacky::Agent).to receive(:from_session).and_return(double("agent").as_null_object)

      session_data = manager.load("sess_02").merge(updated_at: nil, created_at: nil)
      before = Time.now
      server.send(:build_session_from_data, session_data)

      expect(registry.get("sess_02")[:updated_at]).to be_between(before, Time.now)
    end
  end
end
