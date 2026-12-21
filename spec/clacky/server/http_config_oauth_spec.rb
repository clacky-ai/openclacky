# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "clacky/server/http_server"

RSpec.describe Clacky::Server::HttpServer, "provider OAuth login" do
  let(:tmpdir) { Dir.mktmpdir("clacky_http_oauth_spec") }
  let(:config_file) { File.join(tmpdir, "config.yml") }
  let(:models) { [{ "id" => "m1", "model" => "kimi-k3", "base_url" => "https://api.kimi.com/coding", "api_key" => "", "provider_id" => "kimi", "oauth" => true, "type" => "default" }] }
  let(:agent_config) { Clacky::AgentConfig.new(models: models) }
  let(:server) do
    described_class.new(
      host: "127.0.0.1",
      port: 0,
      agent_config: agent_config,
      client_factory: -> { double("client") },
      sessions_dir: File.join(tmpdir, "sessions"),
      master_pid: 12_345
    )
  end
  let(:response) do
    Struct.new(:status, :content_type, :body, :headers) do
      def [](key)
        headers[key]
      end

      def []=(key, value)
        headers[key] = value
      end
    end.new(nil, nil, nil, {})
  end
  # Parsed fresh every call — the same response object is reused across
  # requests within a single example.
  def payload
    JSON.parse(response.body)
  end

  let(:store) { Clacky::OAuth::CredentialStore.new(key: "kimi-code", dir: tmpdir) }
  let(:token_manager) do
    Clacky::OAuth::TokenManager.new(
      provider_key: "kimi",
      config:      Clacky::Providers.oauth_config("kimi"),
      store:       store
    )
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

  def request(query: {}, body: nil)
    double("request", query: query, query_string: "", body: body && JSON.generate(body))
  end

  describe "GET /api/config/oauth" do
    it "reports a disconnected provider without touching the network" do
      server.send(:api_oauth_status, request(query: { "provider_id" => "kimi" }), response)

      expect(response.status).to eq(200)
      expect(payload).to include("ok" => true, "connected" => false)
    end

    it "reports a connected provider with its expiry" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)

      server.send(:api_oauth_status, request(query: { "provider_id" => "kimi" }), response)

      expect(payload["connected"]).to be(true)
      expect(payload["expires_at"]).to be_a(Integer)
    end

    it "rejects a provider without a login block" do
      server.send(:api_oauth_status, request(query: { "provider_id" => "anthropic" }), response)

      expect(response.status).to eq(422)
      expect(payload["error"]).to include("OAuth")
    end

    it "rejects a missing provider id" do
      server.send(:api_oauth_status, request, response)

      expect(response.status).to eq(422)
    end
  end

  describe "POST /api/config/oauth/start" do
    it "opens a flow and returns the user-facing code" do
      flow = instance_double(Clacky::OAuth::DeviceFlow)
      allow(flow).to receive(:start).and_return(
        Clacky::OAuth::DeviceFlow::Start.new("dev-1", "ABCD-1234", "https://auth.kimi.com/verify", "https://auth.kimi.com/verify?code=ABCD-1234", 900, 5)
      )
      allow(Clacky::OAuth::Registry).to receive(:device_flow).and_return(flow)

      server.send(:api_oauth_start, request(body: { "provider_id" => "kimi" }), response)

      expect(response.status).to eq(200)
      expect(payload["user_code"]).to eq("ABCD-1234")
      expect(payload["flow_id"]).to match(/\A[0-9a-f]{16}\z/)
      expect(payload["interval"]).to eq(5)
      expect(payload["verification_uri_complete"]).to include("ABCD-1234")
    end

    it "surfaces an authorization failure as a bad gateway" do
      flow = instance_double(Clacky::OAuth::DeviceFlow)
      allow(flow).to receive(:start).and_raise(Clacky::OAuth::DeviceFlow::Error, "device authorization failed (503)")
      allow(Clacky::OAuth::Registry).to receive(:device_flow).and_return(flow)

      server.send(:api_oauth_start, request(body: { "provider_id" => "kimi" }), response)

      expect(response.status).to eq(502)
      expect(payload["error"]).to include("503")
    end
  end

  describe "POST /api/config/oauth/poll" do
    let(:flow) { instance_double(Clacky::OAuth::DeviceFlow) }

    before { allow(Clacky::OAuth::Registry).to receive(:device_flow).and_return(flow) }

    def open_flow
      allow(flow).to receive(:start).and_return(
        Clacky::OAuth::DeviceFlow::Start.new("dev-1", "ABCD-1234", "https://auth.kimi.com/verify", "https://auth.kimi.com/verify", 900, 5)
      )
      server.send(:api_oauth_start, request(body: { "provider_id" => "kimi" }), response)
      payload["flow_id"]
    end

    it "persists the token and reports success once approved" do
      flow_id = open_flow
      allow(flow).to receive(:poll).and_return(
        Clacky::OAuth::DeviceFlow::Poll.new(:success, { "access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 3600 }, nil, nil)
      )

      server.send(:api_oauth_poll, request(body: { "flow_id" => flow_id }), response)

      expect(payload).to include("ok" => true, "status" => "success")
      expect(store.load["access_token"]).to eq("at-1")
      expect(token_manager.access_token).to eq("at-1")
    end

    it "keeps the flow open while the user has not approved yet" do
      flow_id = open_flow
      allow(flow).to receive(:poll).and_return(
        Clacky::OAuth::DeviceFlow::Poll.new(:pending, nil, "authorization_pending", nil)
      )

      server.send(:api_oauth_poll, request(body: { "flow_id" => flow_id }), response)

      expect(payload).to include("ok" => true, "status" => "pending", "interval" => 5)
    end

    it "drops the flow once the device code expired" do
      flow_id = open_flow
      allow(flow).to receive(:poll).and_return(Clacky::OAuth::DeviceFlow::Poll.new(:expired, nil, "expired_token", nil))

      server.send(:api_oauth_poll, request(body: { "flow_id" => flow_id }), response)

      expect(payload).to include("status" => "expired")

      allow(flow).to receive(:poll).and_return(Clacky::OAuth::DeviceFlow::Poll.new(:pending, nil, nil, nil))
      server.send(:api_oauth_poll, request(body: { "flow_id" => flow_id }), response)

      expect(payload["status"]).to eq("expired")
    end

    it "reports expired for an unknown flow id" do
      server.send(:api_oauth_poll, request(body: { "flow_id" => "nope" }), response)

      expect(payload).to include("ok" => false, "status" => "expired")
    end

    it "surfaces a terminal error status and drops the flow" do
      flow_id = open_flow
      allow(flow).to receive(:poll).and_return(
        Clacky::OAuth::DeviceFlow::Poll.new(:error, nil, "error", "login fail")
      )

      server.send(:api_oauth_poll, request(body: { "flow_id" => flow_id }), response)

      expect(payload).to include("ok" => false, "status" => "error", "error" => "login fail")

      allow(flow).to receive(:poll).and_return(Clacky::OAuth::DeviceFlow::Poll.new(:pending, nil, nil, nil))
      server.send(:api_oauth_poll, request(body: { "flow_id" => flow_id }), response)

      expect(payload["status"]).to eq("expired")
    end

    it "forwards the PKCE code verifier captured at start" do
      allow(flow).to receive(:start).and_return(
        Clacky::OAuth::DeviceFlow::Start.new("USER-1", "USER-1", "https://account.minimaxi.com/verify", "https://account.minimaxi.com/verify", 900, 3, "verifier-1")
      )
      server.send(:api_oauth_start, request(body: { "provider_id" => "minimax" }), response)
      flow_id = payload["flow_id"]
      expect(flow).to receive(:poll).with("USER-1", code_verifier: "verifier-1").and_return(
        Clacky::OAuth::DeviceFlow::Poll.new(:pending, nil, "authorization_pending", nil)
      )

      server.send(:api_oauth_poll, request(body: { "flow_id" => flow_id }), response)

      expect(payload).to include("status" => "pending")
    end
  end

  describe "POST /api/config/oauth/probe" do
    def stub_probe(status, body)
      allow(Clacky::OAuth::Http).to receive(:request).and_return(
        Clacky::OAuth::Http::Response.new(status, {}, body)
      )
    end

    it "reports an active subscription for a paying account" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      stub_probe(200, '{"user_level_name":"Pro"}')

      server.send(:api_oauth_probe, request(body: { "provider_id" => "kimi" }), response)

      expect(payload).to include("subscription" => "active")
      expect(Clacky::OAuth::Http).to have_received(:request).with(
        "GET", "https://api.kimi.com/coding/v1/me",
        hash_including("Authorization" => "Bearer at-1")
      )
    end

    # The coding endpoint answers /models with 200 for free accounts too, so
    # only the account level tells the two apart.
    it "reports no subscription for a free account that still lists models" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      stub_probe(200, '{"user_level_name":"Free","status":"USER_STATUS_NORMAL"}')

      server.send(:api_oauth_probe, request(body: { "provider_id" => "kimi" }), response)

      expect(payload).to include("subscription" => "none")
    end

    it "matches the account level case-insensitively" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      stub_probe(200, '{"user_level_name":"free"}')

      server.send(:api_oauth_probe, request(body: { "provider_id" => "kimi" }), response)

      expect(payload).to include("subscription" => "none")
    end

    it "treats an unreadable body as active rather than blocking the user" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      stub_probe(200, "not json")

      server.send(:api_oauth_probe, request(body: { "provider_id" => "kimi" }), response)

      expect(payload).to include("subscription" => "active")
    end

    it "reports no subscription for a logged-in account without credits" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      stub_probe(403, "")

      server.send(:api_oauth_probe, request(body: { "provider_id" => "kimi" }), response)

      expect(payload).to include("subscription" => "none")
    end

    it "reports no subscription when there is no token at all" do
      expect(Clacky::OAuth::Http).not_to receive(:request)

      server.send(:api_oauth_probe, request(body: { "provider_id" => "kimi" }), response)

      expect(payload).to include("subscription" => "none")
    end

    it "stays unknown on an unexpected upstream error" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      stub_probe(500, "oops")

      server.send(:api_oauth_probe, request(body: { "provider_id" => "kimi" }), response)

      expect(payload).to include("subscription" => "unknown")
    end

    it "reports unknown for MiniMax because login already requires a plan" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      expect(Clacky::OAuth::Http).not_to receive(:request)

      server.send(:api_oauth_probe, request(body: { "provider_id" => "minimax" }), response)

      expect(payload).to include("subscription" => "unknown")
    end
  end

  describe "DELETE /api/config/oauth" do
    it "removes the stored credential" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)

      server.send(:api_oauth_logout, request(body: { "provider_id" => "kimi" }), response)

      expect(payload).to include("ok" => true)
      expect(store.exist?).to be(false)
    end
  end

  describe "POST /api/config/models" do
    it "accepts an empty api_key for a linked subscription account" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)

      server.send(
        :api_add_model,
        request(body: {
                  "model" => "kimi-k3", "base_url" => "https://api.kimi.com/coding",
                  "api_key" => "", "provider_id" => "kimi"
                }),
        response
      )

      expect(response.status).to eq(200)
      added = agent_config.models.last
      expect(added["oauth"]).to be(true)
      expect(added["api_key"]).to eq("")
    end

    it "still requires an api_key when the account is not linked" do
      server.send(
        :api_add_model,
        request(body: {
                  "model" => "kimi-k3", "base_url" => "https://api.kimi.com/coding",
                  "api_key" => "", "provider_id" => "kimi"
                }),
        response
      )

      expect(response.status).to eq(422)
      expect(payload["error"]).to eq("api_key is required")
    end

    it "still requires an api_key for providers without a login block" do
      server.send(
        :api_add_model,
        request(body: {
                  "model" => "claude-sonnet-4-5", "base_url" => "https://api.anthropic.com",
                  "api_key" => "", "provider_id" => "anthropic"
                }),
        response
      )

      expect(response.status).to eq(422)
    end
  end

  describe "DELETE /api/config/models/:id" do
    it "logs the account out when the last row of a provider is removed" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      models << { "id" => "m2", "model" => "claude-sonnet-4-5", "base_url" => "https://api.anthropic.com", "api_key" => "sk-ant" }

      server.send(:api_delete_model, "m1", response)

      expect(payload).to include("ok" => true)
      expect(store.exist?).to be(false)
    end

    it "keeps the credential while another row still uses the provider" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      models << { "id" => "m2", "model" => "kimi-k2", "base_url" => "https://api.kimi.com/coding", "api_key" => "", "provider_id" => "kimi" }

      server.send(:api_delete_model, "m1", response)

      expect(store.exist?).to be(true)
    end
  end

  describe "GET /api/config" do
    it "tags every row with its oauth capability and login state" do
      token_manager.save("access_token" => "at-1", "expires_in" => 3600)
      models << { "id" => "m2", "model" => "claude-sonnet-4-5", "base_url" => "https://api.anthropic.com", "api_key" => "sk-ant-key-123456" }

      server.send(:api_get_config, request, response)

      rows = payload["models"]
      kimi = rows.find { |row| row["id"] == "m1" }
      anth = rows.find { |row| row["id"] == "m2" }
      expect(kimi).to include("oauth" => true, "oauth_connected" => true)
      expect(anth).to include("oauth" => false, "oauth_connected" => false)
    end

    # Both rows name provider "kimi": the subscription endpoint and the
    # pay-per-token one belong to one preset, so the marker must follow the
    # base URL instead of the provider id.
    it "does not mark the same provider's API-key endpoint as a subscription row" do
      models << { "id" => "m2", "model" => "kimi-k3", "base_url" => "https://api.moonshot.cn/v1", "api_key" => "sk-payg", "provider_id" => "kimi" }

      server.send(:api_get_config, request, response)

      row = payload["models"].find { |r| r["id"] == "m2" }
      expect(row).to include("oauth" => false, "oauth_connected" => false)
    end
  end

  describe "GET /api/config/providers" do
    it "flags providers that support subscription login" do
      server.send(:api_list_providers, response)

      providers = payload["providers"]
      expect(providers.find { |p| p["id"] == "kimi" }["oauth"]).to be(true)
      expect(providers.find { |p| p["id"] == "anthropic" }["oauth"]).to be(false)
    end

    it "describes the subscription endpoint without leaking login internals" do
      server.send(:api_list_providers, response)

      conn = payload["providers"].find { |p| p["id"] == "kimi" }["oauth_connection"]
      expect(conn).to include(
        "base_url"      => "https://api.kimi.com/coding",
        "api"           => "anthropic-messages",
        "default_model" => "kimi-for-coding",
        "models"        => ["kimi-for-coding"]
      )
      # A subscription is sold on the vendor's website, not on the API
      # platform the base_url points at — the modal cannot reuse website_url.
      expect(conn["plan_url"]).to eq("https://www.kimi.com/membership/pricing")
      expect(conn.keys).to contain_exactly("base_url", "api", "default_model", "models", "plan_url")
    end
  end

  describe "PATCH /api/config/models/:id" do
    it "clears the subscription marker when the row moves to the key tab" do
      server.send(:api_update_model, "m1", request(body: { "oauth" => false }), response)

      expect(response.status).to eq(200)
      expect(agent_config.models.first).not_to have_key("oauth")
    end

    it "marks a row as a subscription row when asked" do
      models.first.delete("oauth")

      server.send(:api_update_model, "m1", request(body: { "oauth" => true }), response)

      expect(agent_config.models.first["oauth"]).to be(true)
    end
  end
end
