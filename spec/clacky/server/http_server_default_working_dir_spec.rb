# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require "clacky/server/http_server"
require "clacky/agent_config"
require_relative "../../support/http_server_spec_helpers"

RSpec.describe Clacky::Server::HttpServer, "default working directory setting" do
  include HttpServerSpecHelpers

  let(:tmproot)     { Dir.mktmpdir("clacky_default_dir_spec") }
  let(:config_file) { File.join(tmproot, "config.yml") }
  let(:agent_config) do
    cfg = Clacky::AgentConfig.new(models: [
      {
        "model"            => "test-model",
        "api_key"          => "sk-testkey1234567890abcd",
        "base_url"         => "https://api.example.com",
        "type"             => "default"
      }
    ])
    stub_const("Clacky::AgentConfig::CONFIG_FILE", config_file)
    cfg
  end

  around do |example|
    saved = ENV["CLACKY_WORKSPACE_DIR"]
    ENV.delete("CLACKY_WORKSPACE_DIR")
    example.run
  ensure
    ENV["CLACKY_WORKSPACE_DIR"] = saved
  end

  after { FileUtils.rm_rf(tmproot) }

  def request(server, method, path, body = nil)
    res = fake_res
    dispatch(server, fake_req(method: method, path: path, body: body), res)
    [res.status, parsed_body(res)]
  end

  def settings(server)
    request(server, "GET", "/api/config/settings")
  end

  def patch_settings(server, body)
    request(server, "PATCH", "/api/config/settings", body)
  end

  it "reports the fallback workspace until one is configured" do
    with_server(agent_config: agent_config) do |server|
      status, body = settings(server)
      expect(status).to eq(200)
      expect(body["default_working_dir"]).to eq(File.expand_path("~/clacky_workspace"))
    end
  end

  it "saves a picked directory and persists it to config" do
    with_server(agent_config: agent_config) do |server|
      dir = File.join(tmproot, "workspace")
      FileUtils.mkdir_p(dir)

      status, = patch_settings(server, "default_working_dir" => dir)
      expect(status).to eq(200)
      expect(agent_config.default_working_dir).to eq(dir)
      expect(settings(server)[1]["default_working_dir"]).to eq(dir)
      expect(Clacky::AgentConfig.load(config_file).default_working_dir).to eq(dir)
    end
  end

  it "expands a ~ path" do
    with_server(agent_config: agent_config) do |server|
      status, = patch_settings(server, "default_working_dir" => "~/custom_ws")
      expect(status).to eq(200)
      expect(agent_config.default_working_dir).to eq(File.join(Dir.home, "custom_ws"))
    end
  end

  it "rejects a path that points at a file" do
    with_server(agent_config: agent_config) do |server|
      dir = File.join(tmproot, "workspace")
      file = File.join(tmproot, "not_a_dir.txt")
      FileUtils.mkdir_p(dir)
      File.write(file, "x")
      patch_settings(server, "default_working_dir" => dir)

      status, body = patch_settings(server, "default_working_dir" => file)
      expect(status).to eq(422)
      expect(body["error"]).to include("default_working_dir")
      expect(agent_config.default_working_dir).to eq(dir)
    end
  end

  it "falls back to the default workspace when cleared" do
    with_server(agent_config: agent_config) do |server|
      patch_settings(server, "default_working_dir" => File.join(tmproot, "workspace"))
      status, = patch_settings(server, "default_working_dir" => "")

      expect(status).to eq(200)
      expect(agent_config.default_working_dir).to be_nil
      expect(settings(server)[1]["default_working_dir"]).to eq(File.expand_path("~/clacky_workspace"))
    end
  end

  it "uses the configured directory for sessions created without a working_dir" do
    with_server(agent_config: agent_config) do |server|
      dir = File.join(tmproot, "new_default_ws")
      patch_settings(server, "default_working_dir" => dir)

      status, body = request(server, "POST", "/api/sessions", { "name" => "s1" })
      expect(status).to eq(201), body.inspect
      expect(body["session"]["working_dir"]).to eq(dir)
    end
  end
end
