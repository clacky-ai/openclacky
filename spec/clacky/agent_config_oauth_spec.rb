# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "clacky/oauth"
require "clacky/client"

RSpec.describe Clacky::AgentConfig, "OAuth subscription credentials" do
  let(:tmpdir) { Dir.mktmpdir("clacky_agent_config_oauth") }
  let(:config_file) { File.join(tmpdir, "config.yml") }
  let(:models) do
    [{ "id" => "m1", "model" => "kimi-k3", "base_url" => "https://api.kimi.com/coding", "api_key" => "", "provider_id" => "kimi", "anthropic_format" => true, "type" => "default" }]
  end
  let(:config) { described_class.new(models: models) }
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

  describe "#resolved_api_key" do
    it "uses the access token for a linked subscription provider" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)

      expect(config.client_options[:api_key]).to eq("at-1")
    end

    it "falls back to the stored key when the account is not linked" do
      models.first["api_key"] = "sk-fallback"

      expect(config.client_options[:api_key]).to eq("sk-fallback")
    end

    it "never touches the credential store for a non-OAuth provider" do
      models.replace([{ "id" => "m1", "model" => "claude-sonnet-4-5", "base_url" => "https://api.anthropic.com", "api_key" => "sk-ant", "type" => "default" }])
      expect(Clacky::OAuth::Registry).not_to receive(:token_manager)

      expect(config.client_options[:api_key]).to eq("sk-ant")
    end

    it "reports the provider so the client can pick the right transport" do
      expect(config.client_options[:provider_id]).to eq("kimi")
    end

    it "resolves a MiniMax subscription row from its anthropic base_url" do
      models.replace([{
        "id" => "m1", "model" => "MiniMax-M4", "base_url" => "https://api.minimaxi.com/anthropic",
        "api_key" => "", "provider_id" => "minimax", "oauth" => true, "type" => "default"
      }])
      token_manager.save("access_token" => "at-minimax", "expires_in" => 3600)

      expect(config.client_options[:api_key]).to eq("at-minimax")
      expect(config.client_options[:provider_id]).to eq("minimax")
    end

    it "prefers the entry's own key over the current model's" do
      models.replace([
        { "id" => "m1", "model" => "claude-sonnet-4-5", "base_url" => "https://api.anthropic.com", "api_key" => "sk-main", "type" => "default" },
        { "id" => "m2", "model" => "claude-haiku-4-5", "base_url" => "https://api.anthropic.com", "api_key" => "sk-lite", "type" => "lite" }
      ])

      expect(config.resolved_api_key(models.last)).to eq("sk-lite")
    end

    it "borrows the current key when a virtual row carries none" do
      models.first["api_key"] = "sk-main"
      virtual_lite = { "api_key" => "", "base_url" => "https://api.kimi.com/coding", "provider_id" => "kimi" }

      expect(config.resolved_api_key(virtual_lite)).to eq("sk-main")
    end
  end

  describe "#missing_credential_hint" do
    it "points a subscription user at re-authorizing" do
      expect(config.missing_credential_hint).to include("Re-authorize")
    end

    it "keeps the /config hint for key-based providers" do
      models.replace([{ "id" => "m1", "model" => "claude-sonnet-4-5", "base_url" => "https://api.anthropic.com", "api_key" => "sk-ant", "type" => "default" }])

      expect(config.missing_credential_hint).to include("/config")
    end
  end
end

RSpec.describe Clacky::Client, "Kimi coding OAuth transport" do
  def build_client(api_key)
    described_class.new(
      api_key,
      base_url:    "https://api.kimi.com/coding",
      model:       "kimi-k3",
      provider_id: "kimi"
    )
  end

  it "sends the credential as a Bearer token" do
    conn = build_client("at-1").send(:anthropic_connection)

    expect(conn.headers["Authorization"]).to eq("Bearer at-1")
  end

  it "keeps the api_key header so static keys still work" do
    conn = build_client("sk-static").send(:anthropic_connection)

    expect(conn.headers["x-api-key"]).to eq("sk-static")
  end

  it "leaves other providers on the plain api_key header" do
    client = described_class.new(
      "sk-ant",
      base_url: "https://api.anthropic.com",
      model:    "claude-sonnet-4-5"
    )

    expect(client.send(:anthropic_connection).headers["Authorization"]).to be_nil
  end
end
