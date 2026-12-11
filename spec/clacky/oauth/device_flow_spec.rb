# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "clacky/oauth"

RSpec.describe Clacky::OAuth::DeviceFlow do
  let(:dir) { Dir.mktmpdir("clacky_oauth_flow") }
  let(:config) do
    {
      "auth_host"     => "https://auth.example.com",
      "client_id"     => "client-abc",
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
  let(:flow) { described_class.new(config: config, requester: requester, home: dir) }

  after { FileUtils.rm_rf(dir) }

  def response(status, payload)
    Clacky::OAuth::Http::Response.new(status, {}, JSON.generate(payload))
  end

  describe "#start" do
    it "posts the client id and surfaces the user-facing codes" do
      responses << response(200, {
                              "device_code"              => "dev-1",
                              "user_code"                => "ABCD-1234",
                              "verification_uri"         => "https://auth.example.com/verify",
                              "verification_uri_complete" => "https://auth.example.com/verify?code=ABCD-1234",
                              "expires_in"               => 900,
                              "interval"                 => 5
                            })

      start = flow.start

      expect(start.device_code).to eq("dev-1")
      expect(start.user_code).to eq("ABCD-1234")
      expect(start.verification_uri_complete).to include("code=ABCD-1234")
      expect(start.expires_in).to eq(900)
      expect(start.interval).to eq(5)
      expect(calls.first[:url]).to eq("https://auth.example.com/api/oauth/device_authorization")
      expect(calls.first[:body]).to eq("client_id=client-abc")
      expect(calls.first[:headers]["X-Msh-Platform"]).to eq("kimi_cli")
      expect(calls.first[:headers]["Content-Type"]).to eq("application/x-www-form-urlencoded")
    end

    it "falls back to a 5 second interval when the server omits it" do
      responses << response(200, { "device_code" => "dev-1", "user_code" => "X", "expires_in" => 900 })

      expect(flow.start.interval).to eq(5)
    end

    it "raises on a rejected authorization request" do
      responses << response(400, { "error" => "invalid_client" })

      expect { flow.start }.to raise_error(Clacky::OAuth::DeviceFlow::Error, /400/)
    end
  end

  describe "#poll" do
    it "returns success with the token payload once approved" do
      responses << response(200, { "access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 3600 })

      result = flow.poll("dev-1")

      expect(result.status).to eq(:success)
      expect(result.token["access_token"]).to eq("at-1")
      expect(calls.first[:body]).to eq("client_id=client-abc&device_code=dev-1&grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code")
    end

    it "keeps polling while authorization is pending" do
      responses << response(400, { "error" => "authorization_pending" })

      result = flow.poll("dev-1")

      expect(result.status).to eq(:pending)
      expect(result.error).to eq("authorization_pending")
    end

    it "treats an unknown error as pending rather than terminal" do
      responses << response(400, { "error" => "slow_down" })

      expect(flow.poll("dev-1").status).to eq(:pending)
    end

    it "stops when the device code expired" do
      responses << response(400, { "error" => "expired_token", "error_description" => "code expired" })

      result = flow.poll("dev-1")

      expect(result.status).to eq(:expired)
      expect(result.error_description).to eq("code expired")
    end

    it "raises on a server error so the caller can surface it" do
      responses << response(503, {})

      expect { flow.poll("dev-1") }.to raise_error(Clacky::OAuth::DeviceFlow::Error, /503/)
    end
  end

  describe "auth host override" do
    it "honours auth_host from the config as-is" do
      responses << response(200, { "device_code" => "dev-1", "user_code" => "X" })
      flow.start

      expect(calls.first[:url]).to start_with("https://auth.example.com")
    end
  end
end
