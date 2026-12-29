# frozen_string_literal: true

require "spec_helper"
require "clacky/server/http_server"

RSpec.describe Clacky::Server::HttpServer, "keep awake setting" do
  KeepAwakeSpecRes = Struct.new(:status, :content_type, :body, :headers) do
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
  end unless defined?(KeepAwakeSpecRes)

  let(:tmpdir) { Dir.mktmpdir("clacky_keep_awake_spec") }
  let(:config) { Clacky::AgentConfig.new(models: [{ "model" => "m", "api_key" => "k", "base_url" => "http://x", "type" => "default" }]) }
  let(:server) do
    described_class.new(
      host: "127.0.0.1", port: 0, agent_config: config,
      client_factory: -> { double("client") },
      sessions_dir: File.join(tmpdir, "sessions")
    )
  end

  before { allow(config).to receive(:save) }
  after { FileUtils.rm_rf(tmpdir) }

  def call(method, body = nil)
    res = KeepAwakeSpecRes.new
    if body
      server.send(method, Struct.new(:body).new(JSON.generate(body)), res)
    else
      server.send(method, res)
    end
    [res.status, JSON.parse(res.body)]
  end

  it "exposes the setting as off by default, with platform support flag" do
    status, body = call(:api_get_settings)

    expect(status).to eq(200)
    expect(body["keep_awake_enabled"]).to be(false)
    expect(body["keep_awake_supported"]).to eq(Clacky::Utils::KeepAwake.supported?)
  end

  it "saves the toggle through PATCH" do
    status, = call(:api_update_settings, "keep_awake_enabled" => true)

    expect(status).to eq(200)
    expect(config.keep_awake_enabled).to be(true)
    expect(config).to have_received(:save)
    expect(call(:api_get_settings)[1]["keep_awake_enabled"]).to be(true)

    call(:api_update_settings, "keep_awake_enabled" => false)
    expect(config.keep_awake_enabled).to be(false)
  end

  it "reports unsupported on Linux desktops" do
    allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(:linux)

    expect(call(:api_get_settings)[1]["keep_awake_supported"]).to be(false)
  end
end
