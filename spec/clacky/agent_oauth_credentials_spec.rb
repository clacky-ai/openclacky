# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "clacky/oauth"
require "clacky/client"

RSpec.describe Clacky::Agent, "subagent credentials under OAuth subscription" do
  let(:tmpdir) { Dir.mktmpdir("clacky_fork_subagent_oauth") }
  let(:config_file) { File.join(tmpdir, "config.yml") }
  let(:models) do
    [{ "id" => "m1", "model" => "kimi-k3", "base_url" => "https://api.kimi.com/coding", "api_key" => "", "provider_id" => "kimi", "anthropic_format" => true, "type" => "default" }]
  end
  let(:config) { Clacky::AgentConfig.new(models: models) }
  let(:store) { Clacky::OAuth::CredentialStore.new(key: "kimi-code", dir: tmpdir) }
  let(:token_manager) do
    Clacky::OAuth::TokenManager.new(provider_key: "kimi", config: Clacky::Providers.oauth_config("kimi"), store: store)
  end

  before do
    stub_const("Clacky::AgentConfig::CONFIG_FILE", config_file)
    Clacky::OAuth::Registry.reset!
    allow(Clacky::OAuth::Registry).to receive(:build_manager).and_return(token_manager)
  end

  after do
    Clacky::OAuth::Registry.reset!
    FileUtils.rm_rf(tmpdir)
  end

  # fork_subagent only needs a handful of parent ivars; Agent#initialize pulls in
  # brand config, MCP servers and the tool registry, none of which this test cares about.
  def bare_agent(config)
    agent = Clacky::Agent.allocate
    agent.instance_variable_set(:@config, config)
    agent.instance_variable_set(:@history, Clacky::MessageHistory.new([]))
    agent.instance_variable_set(:@task_parents, {})
    agent.instance_variable_set(:@current_task_id, 0)
    agent.instance_variable_set(:@active_task_id, 0)
    agent.instance_variable_set(:@task_meta, {})
    agent.instance_variable_set(:@working_dir, Dir.pwd)
    agent.instance_variable_set(:@ui, nil)
    agent.instance_variable_set(:@source, :web)
    agent.instance_variable_set(:@agent_profile, double("profile", name: "default", tools: []))
    agent
  end

  def subagent_client_for(agent)
    captured = nil
    allow(Clacky::Agent).to receive(:new) do |client, *_rest|
      captured = client
      double("subagent").as_null_object
    end
    agent.fork_subagent
    captured
  end

  describe "#fork_subagent" do
    it "hands the access token to the subagent client" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)

      client = subagent_client_for(bare_agent(config))

      expect(client.instance_variable_get(:@api_key)).to eq("at-1")
    end

    it "falls back to the stored key when the account is not linked" do
      models.first["api_key"] = "sk-fallback"

      client = subagent_client_for(bare_agent(config))

      expect(client.instance_variable_get(:@api_key)).to eq("sk-fallback")
    end
  end

  describe "#think" do
    it "sends an unlinked subscription user to re-authorize, not to /config" do
      agent = bare_agent(config)
      client = Clacky::Client.new("", base_url: "https://api.kimi.com/coding", model: "kimi-k3", provider_id: "kimi")
      agent.instance_variable_set(:@client, client)
      ui = double("ui")
      allow(ui).to receive(:show_error)
      agent.instance_variable_set(:@ui, ui)

      expect { agent.send(:think) }.to raise_error(Clacky::AgentError, /Re-authorize/)
      expect(ui).to have_received(:show_error).with(/Re-authorize/)
    end
  end
end
