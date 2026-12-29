# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require "webrick"
require "clacky/server/http_server"
require "clacky/agent_config"

RSpec.describe Clacky::Server::HttpServer, "chat-only mode" do
  ChatOnlySpecRes = Struct.new(:status, :content_type, :body, :headers) do
    def initialize
      super
      self.headers = {}
    end

    def [](key)
      headers[key]
    end

    def []=(key, value)
      headers[key] = value
    end
  end

  let(:tmpdir) { Dir.mktmpdir("clacky_chat_only_spec") }
  let(:config) do
    Clacky::AgentConfig.new(models: [{ "model" => "m", "api_key" => "k", "base_url" => "http://x", "type" => "default" }])
  end
  let(:server) do
    described_class.new(
      host: "127.0.0.1", port: 0, agent_config: config,
      client_factory: -> { double("client") },
      sessions_dir: File.join(tmpdir, "sessions")
    )
  end
  let(:agents) do
    [{ id: "general", hidden: false }, { id: "knowledge", hidden: false }, { id: "advisor", hidden: true }]
  end

  before do
    allow(Clacky::AgentProfile).to receive(:all).and_return(agents)
    allow(Clacky::AccessKey).to receive(:resolve).and_return(nil)
    allow(config).to receive(:save)
  end
  after { FileUtils.rm_rf(tmpdir) }

  def call(method, body = nil)
    res = ChatOnlySpecRes.new
    if body
      server.send(method, Struct.new(:body).new(JSON.generate(body)), res)
    else
      server.send(method, res)
    end
    [res.status, JSON.parse(res.body), res]
  end

  def make_req(method: "GET", path: "/", body: nil, cookies: [], peer_ip: "192.168.1.50")
    req = double("WEBrick::HTTPRequest")
    allow(req).to receive(:peeraddr).and_return(["AF_INET", 0, "host", peer_ip])
    allow(req).to receive(:[]).and_return(nil)
    allow(req).to receive(:query_string).and_return("")
    allow(req).to receive(:cookies).and_return(cookies)
    allow(req).to receive(:path).and_return(path)
    allow(req).to receive(:request_method).and_return(method)
    allow(req).to receive(:body).and_return(body)
    req
  end

  def make_cookie(name, value)
    double("WEBrick::Cookie", name: name, value: value)
  end

  def http_res
    WEBrick::HTTPResponse.new(WEBrick::Config::HTTP)
  end

  describe "settings API" do
    it "reports chat_only as false by default" do
      expect(call(:api_get_settings)[1]["chat_only"]).to be(false)
    end

    it "rejects enabling chat_only when no access key exists" do
      status, body = call(:api_update_settings, "chat_only" => true)

      expect(status).to eq(422)
      expect(body["ok"]).to be(false)
      expect(config.chat_only).to be(false)
      expect(config).not_to have_received(:save)
    end

    it "enables chat_only when an access key exists and saves the change" do
      allow(Clacky::AccessKey).to receive(:resolve).and_return("admin-key")

      status, body = call(:api_update_settings, "chat_only" => true)

      expect(status).to eq(200)
      expect(body["ok"]).to be(true)
      expect(config.chat_only).to be(true)
      expect(config).to have_received(:save)
      expect(call(:api_get_settings)[1]["chat_only"]).to be(true)
    end

    it "allows disabling chat_only without an access key" do
      config.chat_only = true

      status, = call(:api_update_settings, "chat_only" => false)

      expect(status).to eq(200)
      expect(config.chat_only).to be(false)
    end
  end

  describe "chat_only_enabled?" do
    it "is false when the flag is off" do
      expect(server.send(:chat_only_enabled?)).to be(false)
    end

    it "is false when the flag is on but no access key exists" do
      config.chat_only = true

      expect(server.send(:chat_only_enabled?)).to be(false)
    end

    it "is true when the flag is on and an access key exists" do
      config.chat_only = true
      allow(Clacky::AccessKey).to receive(:resolve).and_return("admin-key")

      expect(server.send(:chat_only_enabled?)).to be(true)
    end
  end

  describe "chat_only_admin?" do
    before do
      config.chat_only = true
      allow(Clacky::AccessKey).to receive(:resolve).and_return("admin-key")
    end

    it "is true when the cookie matches the access key" do
      req = make_req(cookies: [make_cookie("clacky_access_key", "admin-key")])

      expect(server.send(:chat_only_admin?, req)).to be(true)
    end

    it "is false when the cookie does not match" do
      req = make_req(cookies: [make_cookie("clacky_access_key", "wrong-key")])

      expect(server.send(:chat_only_admin?, req)).to be(false)
    end

    it "is false when the cookie is absent or empty" do
      expect(server.send(:chat_only_admin?, make_req)).to be(false)
      expect(server.send(:chat_only_admin?, make_req(cookies: [make_cookie("clacky_access_key", "")]))).to be(false)
    end

    it "is false when no access key exists" do
      allow(Clacky::AccessKey).to receive(:resolve).and_return(nil)
      req = make_req(cookies: [make_cookie("clacky_access_key", "admin-key")])

      expect(server.send(:chat_only_admin?, req)).to be(false)
    end
  end

  describe "check_access_key in chat-only mode" do
    before do
      server.instance_variable_set(:@localhost_only, false)
      server.instance_variable_set(:@access_key, "admin-key")
      server.instance_variable_set(:@auth_failures, {})
      server.instance_variable_set(:@auth_failures_mutex, Mutex.new)
    end

    it "lets students through without any key" do
      config.chat_only = true

      expect(server.send(:check_access_key, make_req, http_res)).to be(true)
    end

    it "still enforces the key when the flag is off" do
      res = http_res

      expect(server.send(:check_access_key, make_req, res)).to be(false)
      expect(res.status).to eq(401)
    end
  end

  describe "POST /api/chat_only/unlock" do
    before do
      server.instance_variable_set(:@localhost_only, false)
      server.instance_variable_set(:@access_key, "admin-key")
      server.instance_variable_set(:@auth_failures, {})
      server.instance_variable_set(:@auth_failures_mutex, Mutex.new)
    end

    it "sets the admin cookie and returns 200 with the correct key" do
      config.chat_only = true

      status, body, res = call(:api_chat_only_unlock, "key" => "admin-key")

      expect(status).to eq(200)
      expect(body["ok"]).to be(true)
      expect(res["Set-Cookie"]).to include("clacky_access_key=admin-key")
      expect(res["Set-Cookie"]).to include("Path=/")
    end

    it "returns 401 with remaining_attempts for a wrong key" do
      config.chat_only = true

      status, body, = call(:api_chat_only_unlock, "key" => "nope")

      expect(status).to eq(401)
      expect(body["remaining_attempts"]).to be_a(Integer)
    end

    it "locks out after too many failures" do
      config.chat_only = true

      statuses = Array.new(Clacky::Server::HttpServer::AUTH_MAX_FAILURES) do
        call(:api_chat_only_unlock, "key" => "nope").first
      end

      expect(statuses.last).to eq(429)
    end

    it "returns 404 when chat-only mode is not enabled" do
      status, body, = call(:api_chat_only_unlock, "key" => "admin-key")

      expect(status).to eq(404)
      expect(body["ok"]).to be(false)
    end

    it "returns 400 when the key is blank" do
      config.chat_only = true

      status, body, = call(:api_chat_only_unlock, "key" => "  ")

      expect(status).to eq(400)
      expect(body["ok"]).to be(false)
    end
  end

  describe "chat-only welcome copy" do
    before do
      allow(Clacky::AccessKey).to receive(:resolve).and_return("admin-key")
      config.chat_only = true
    end

    def stub_welcome_env(title: nil, subtitle: nil, prompts: nil)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("CLACKY_CHAT_ONLY_WELCOME_TITLE").and_return(title)
      allow(ENV).to receive(:[]).with("CLACKY_CHAT_ONLY_WELCOME_SUBTITLE").and_return(subtitle)
      allow(ENV).to receive(:[]).with("CLACKY_CHAT_ONLY_WELCOME_PROMPTS").and_return(prompts)
    end

    it "returns blank values when no welcome env vars are set" do
      stub_welcome_env
      expect(server.send(:chat_only_welcome_config)).to eq(
        "title" => "", "subtitle" => "", "prompts" => []
      )
    end

    it "ignores the welcome env vars when chat-only mode is off" do
      stub_welcome_env(title: "Custom AI", subtitle: "Ask me", prompts: "Q1|Q2")
      config.chat_only = false

      expect(server.send(:chat_only_welcome_config)).to eq(
        "title" => "", "subtitle" => "", "prompts" => []
      )
    end

    it "ignores the welcome env vars when chat-only mode has no access key" do
      stub_welcome_env(title: "Custom AI", prompts: "Q1|Q2")
      allow(Clacky::AccessKey).to receive(:resolve).and_return(nil)

      expect(server.send(:chat_only_welcome_config)).to eq(
        "title" => "", "subtitle" => "", "prompts" => []
      )
    end

    it "reads title, subtitle and pipe-separated prompts from env vars" do
      stub_welcome_env(
        title: "  你好，我是 XX 图书馆的 AI 助理 ",
        subtitle: "关于 XX 的问题可以直接问我",
        prompts: "介绍一下 XX| 建筑特色？ || 总结这份文件 "
      )

      expect(server.send(:chat_only_welcome_config)).to eq(
        "title" => "你好，我是 XX 图书馆的 AI 助理",
        "subtitle" => "关于 XX 的问题可以直接问我",
        "prompts" => ["介绍一下 XX", "建筑特色？", "总结这份文件"]
      )
    end

    it "escapes markup so the JSON cannot break out of the inline script tag" do
      stub_welcome_env(title: "</script><img src=x>", prompts: "a & b")

      json = server.send(:chat_only_welcome_json)
      expect(json).not_to include("</script>")
      expect(json).to include('\u003c/script\u003e')
      expect(json).to include('a \u0026 b')
      expect(JSON.parse(json)["title"]).to eq("</script><img src=x>")
    end

    it "substitutes the welcome JSON placeholder when serving index.html" do
      source = File.read(described_class.instance_method(:chat_only_welcome_json).source_location.first)
      expect(source).to include('.gsub("{{CHAT_ONLY_WELCOME_JSON}}", self.send(:chat_only_welcome_json))')
    end
  end
end
