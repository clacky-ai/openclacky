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

    it "stops on a terminal OAuth error such as an invalid device code" do
      responses << response(400, { "error" => "bad_verification_code", "error_description" => "bad code" })

      result = flow.poll("dev-1")

      expect(result.status).to eq(:error)
      expect(result.error).to eq("bad_verification_code")
      expect(result.error_description).to eq("bad code")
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

  describe "MiniMax dialect (PKCE + user_code polling)" do
    let(:config) do
      {
        "auth_host"                 => "https://account.minimaxi.com",
        "client_id"                 => "minimax-client",
        "scope"                     => "openid profile coding_plan",
        "pkce"                      => true,
        "device_authorization_path" => "/oauth2/device/code",
        "token_path"                => "/oauth2/token",
        "poll_code_field"           => "user_code",
        "interval_ms"               => true
      }
    end

    it "starts with PKCE challenge, state, scope and no Kimi device headers" do
      now = Time.now.to_i
      # The state is generated per start call; echo it back from the request
      # so the client can validate the response.
      echo_requester = lambda do |method, url, headers, body|
        calls << { method: method, url: url, headers: headers, body: body }
        form = URI.decode_www_form(body).to_h
        response(200, {
                   "user_code"        => "YMVQ-2SHQ",
                   "verification_uri" => "https://platform.minimaxi.com/oauth-authorize?user_code=YMVQ-2SHQ",
                   "expired_in"       => (now + 600) * 1000,
                   "interval"         => 3000,
                   "state"            => form["state"]
                 })
      end
      echo_flow = described_class.new(config: config, requester: echo_requester, home: dir)

      start = echo_flow.start

      expect(calls.first[:url]).to eq("https://account.minimaxi.com/oauth2/device/code")
      form = URI.decode_www_form(calls.first[:body]).to_h
      expect(form["client_id"]).to eq("minimax-client")
      expect(form["scope"]).to eq("openid profile coding_plan")
      expect(form["code_challenge_method"]).to eq("S256")
      expect(form["code_challenge"].to_s).not_to be_empty
      expect(form["state"].to_s).not_to be_empty

      expect(start.device_code).to eq("YMVQ-2SHQ")
      expect(start.user_code).to eq("YMVQ-2SHQ")
      expect(start.verification_uri_complete).to include("user_code=YMVQ-2SHQ")
      expect(start.expires_in).to be_within(5).of(600)
      expect(start.interval).to eq(3)
      expect(start.code_verifier.to_s).not_to be_empty
      expect(calls.first[:headers].keys.grep(/X-Msh/)).to be_empty
    end

    it "rejects a mismatched state in the authorization response" do
      responses << response(200, {
                              "user_code"        => "YMVQ-2SHQ",
                              "verification_uri" => "https://platform.minimaxi.com/oauth-authorize",
                              "expired_in"       => (Time.now.to_i + 600) * 1000,
                              "interval"         => 3000,
                              "state"            => "wrong-state"
                            })

      expect { flow.start }.to raise_error(Clacky::OAuth::DeviceFlow::Error, /state mismatch/)
    end

    it "polls with user_code and code_verifier and keeps pending" do
      responses << response(200, { "status" => "pending" })

      result = flow.poll("YMVQ-2SHQ", code_verifier: "verifier-1")

      expect(result.status).to eq(:pending)
      expect(calls.first[:url]).to eq("https://account.minimaxi.com/oauth2/token")
      form = URI.decode_www_form(calls.first[:body]).to_h
      expect(form["client_id"]).to eq("minimax-client")
      expect(form["user_code"]).to eq("YMVQ-2SHQ")
      expect(form["code_verifier"]).to eq("verifier-1")
      expect(form["grant_type"]).to eq(Clacky::OAuth::DeviceFlow::DEVICE_CODE_GRANT)
      expect(calls.first[:headers].keys.grep(/X-Msh/)).to be_empty
    end

    it "returns success once MiniMax approves the login" do
      responses << response(200, {
                              "status"        => "success",
                              "access_token"  => "at-minimax",
                              "refresh_token" => "rt-minimax",
                              "expired_in"    => (Time.now.to_i + 3600) * 1000
                            })

      result = flow.poll("YMVQ-2SHQ", code_verifier: "verifier-1")

      expect(result.status).to eq(:success)
      expect(result.token["access_token"]).to eq("at-minimax")
    end

    it "treats status=error as terminal with the server message" do
      responses << response(200, {
                              "status"    => "error",
                              "base_resp" => { "status_code" => 1004, "status_msg" => "login fail" }
                            })

      result = flow.poll("YMVQ-2SHQ", code_verifier: "verifier-1")

      expect(result.status).to eq(:error)
      expect(result.error_description).to eq("login fail")
    end
  end
end
