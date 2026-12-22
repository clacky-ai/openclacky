# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "clacky/oauth"

RSpec.describe Clacky::OAuth::TokenManager do
  let(:dir) { Dir.mktmpdir("clacky_oauth_tokens") }
  let(:now) { 1_700_000_000 }
  let(:clock) { -> { now } }
  let(:config) do
    {
      "auth_host"      => "https://auth.example.com",
      "client_id"      => "client-abc",
      "storage"        => "kimi-code",
      "device_headers" => { "X-Msh-Platform" => "kimi_cli" }
    }
  end
  let(:calls) { [] }
  let(:responses) { [] }
  let(:requester) do
    ->(method, url, headers, body) do
      calls << { method: method, url: url, headers: headers, body: body }
      responses.shift
    end
  end
  let(:store) { Clacky::OAuth::CredentialStore.new(key: "kimi-code", dir: dir) }
  let(:manager) do
    described_class.new(provider_key: "kimi", config: config, requester: requester, store: store, clock: clock)
  end

  after { FileUtils.rm_rf(dir) }

  def response(status, payload)
    Clacky::OAuth::Http::Response.new(status, {}, JSON.generate(payload))
  end

  describe "#save / #access_token" do
    it "persists the grant and hands out the access token" do
      manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 3600)

      expect(manager.access_token).to eq("at-1")
      expect(store.load["access_token"]).to eq("at-1")
      expect(store.load["expires_at"]).to eq(now + 3600)
    end

    it "does not hit the network while the token is still fresh" do
      manager.save("access_token" => "at-1", "expires_in" => 3600)
      manager.access_token

      expect(calls).to be_empty
    end

    it "returns nil when nothing was stored" do
      expect(manager.access_token).to be_nil
      expect(manager.present?).to be(false)
    end

    it "treats a stored grant with an unreadable file as absent" do
      store.save("access_token" => "at-1")
      File.write(store.path, "broken")
      allow(Clacky::Logger).to receive(:warn)

      expect(manager.access_token).to be_nil
    end
  end

  describe "refresh" do
    it "refreshes once the token enters the margin and persists the new grant" do
      manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 3600)
      # Move to 300s before expiry — the margin for a one-hour token.
      allow(clock).to receive(:call).and_return(now + 3600 - 300 + 1)
      responses << response(200, { "access_token" => "at-2", "expires_in" => 3600, "refresh_token" => "rt-2" })

      expect(manager.access_token).to eq("at-2")
      expect(calls.first[:url]).to eq("https://auth.example.com/api/oauth/token")
      expect(calls.first[:body]).to include("grant_type=refresh_token")
      expect(calls.first[:body]).to include("refresh_token=rt-1")
      expect(calls.first[:body]).to include("client_id=client-abc")
      expect(store.load["access_token"]).to eq("at-2")
      expect(store.load["refresh_token"]).to eq("rt-2")
    end

    it "keeps the old refresh token when the server does not rotate it" do
      manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 60)
      allow(clock).to receive(:call).and_return(now + 60)
      responses << response(200, { "access_token" => "at-2", "expires_in" => 3600 })

      manager.access_token

      expect(store.load["refresh_token"]).to eq("rt-1")
    end

    it "refreshes only once for concurrent callers" do
      manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 60)
      allow(clock).to receive(:call).and_return(now + 60)
      responses << response(200, { "access_token" => "at-2", "expires_in" => 3600 })
      responses << response(200, { "access_token" => "at-3", "expires_in" => 3600 })

      results = Array.new(4) { Thread.new { manager.access_token } }.map(&:value)

      expect(results.uniq).to eq(["at-2"])
      expect(calls.length).to eq(1)
    end

    it "falls back to the stored token when the refresh is rejected" do
      allow(Clacky::Logger).to receive(:warn)
      manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 60)
      allow(clock).to receive(:call).and_return(now + 60)
      responses << response(400, { "error" => "invalid_grant" })

      expect(manager.access_token).to eq("at-1")
    end

    it "falls back to the stored token when the network fails" do
      allow(Clacky::Logger).to receive(:warn)
      manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 60)
      allow(clock).to receive(:call).and_return(now + 60)
      failing = ->(*) { raise Clacky::OAuth::Http::Error, "connection refused" }
      flaky = described_class.new(provider_key: "kimi", config: config, requester: failing, store: store, clock: clock)

      expect(flaky.access_token).to eq("at-1")
    end

    it "does not attempt a refresh without a refresh token" do
      manager.save("access_token" => "at-1", "expires_in" => 60)
      allow(clock).to receive(:call).and_return(now + 60)

      expect(manager.access_token).to eq("at-1")
      expect(calls).to be_empty
    end

    it "uses a margin proportional to the lifetime for short-lived tokens" do
      manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 600)
      # 600 * 0.5 = 300 → refresh starts right at 300s remaining.
      allow(clock).to receive(:call).and_return(now + 600 - 300 + 1)
      responses << response(200, { "access_token" => "at-2", "expires_in" => 600 })

      expect(manager.access_token).to eq("at-2")
    end
  end

  describe "#status" do
    it "reports a disconnected provider" do
      expect(manager.status).to eq(connected: false, expires_at: nil, expired: false)
    end

    it "reports a live connection with its expiry" do
      manager.save("access_token" => "at-1", "expires_in" => 3600)

      expect(manager.status[:connected]).to be(true)
      expect(manager.status[:expires_at]).to eq(now + 3600)
      expect(manager.status[:expired]).to be(false)
    end

    it "flags an expired grant that can still be refreshed" do
      manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 60)
      allow(clock).to receive(:call).and_return(now + 60)

      expect(manager.status[:expired]).to be(true)
      expect(manager.status[:connected]).to be(true)
    end
  end

  describe "#delete" do
    it "forgets both the memory cache and the file" do
      manager.save("access_token" => "at-1")
      manager.delete

      expect(manager.access_token).to be_nil
      expect(store.exist?).to be(false)
    end
  end

  describe "MiniMax dialect (expired_in + /oauth2/token)" do
    let(:minimax_config) do
      {
        "auth_host"  => "https://account.minimaxi.com",
        "client_id"  => "minimax-client",
        "token_path" => "/oauth2/token",
        "storage"    => "minimax-token-plan"
      }
    end
    let(:minimax_manager) do
      described_class.new(provider_key: "minimax", config: minimax_config, requester: requester, store: store, clock: clock)
    end

    it "stores expiry from MiniMax's absolute millisecond expired_in" do
      minimax_manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expired_in" => (now + 900) * 1000)

      expect(minimax_manager.status[:expires_at]).to eq(now + 900)
      expect(store.load["expires_in"]).to eq(900)
    end

    it "refreshes through /oauth2/token without Kimi device headers" do
      minimax_manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expired_in" => (now + 60) * 1000)
      allow(clock).to receive(:call).and_return(now + 60)
      responses << response(200, {
                              "status"        => "success",
                              "access_token"  => "at-2",
                              "refresh_token" => "rt-2",
                              "expired_in"    => (now + 60 + 3600) * 1000
                            })

      expect(minimax_manager.access_token).to eq("at-2")
      expect(calls.first[:url]).to eq("https://account.minimaxi.com/oauth2/token")
      expect(calls.first[:headers].keys.grep(/X-Msh/)).to be_empty
      expect(store.load["refresh_token"]).to eq("rt-2")
      expect(store.load["expires_at"]).to eq(now + 60 + 3600)
    end

    it "rejects a refresh response whose status is error" do
      allow(Clacky::Logger).to receive(:warn)
      minimax_manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expired_in" => (now + 60) * 1000)
      allow(clock).to receive(:call).and_return(now + 60)
      responses << response(200, { "status" => "error", "access_token" => "at-2" })

      expect(minimax_manager.access_token).to eq("at-1")
      expect(store.load["access_token"]).to eq("at-1")
    end

    it "rejects a refresh response with a non-zero base_resp.status_code" do
      allow(Clacky::Logger).to receive(:warn)
      minimax_manager.save("access_token" => "at-1", "refresh_token" => "rt-1", "expired_in" => (now + 60) * 1000)
      allow(clock).to receive(:call).and_return(now + 60)
      responses << response(200, {
                              "access_token" => "at-2",
                              "base_resp"    => { "status_code" => 1004, "status_msg" => "login fail" }
                            })

      expect(minimax_manager.access_token).to eq("at-1")
    end
  end
end
