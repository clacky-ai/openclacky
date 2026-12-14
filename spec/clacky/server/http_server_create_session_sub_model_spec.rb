# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require "clacky/server/http_server"
require "clacky/agent_config"
require_relative "../../support/http_server_spec_helpers"

# POST /api/sessions carries the variant the New Session page pinned under
# the chosen card. A pin lives on the session's own config, so the create
# request is the only chance to apply it before the first message runs — the
# server validates it against the card's provider the same way
# PATCH /api/sessions/:id/submodel does.
RSpec.describe Clacky::Server::HttpServer, "POST /api/sessions with sub_model" do
  include HttpServerSpecHelpers

  let(:tmproot)     { Dir.mktmpdir("clacky_create_submodel_spec") }
  let(:config_file) { File.join(tmproot, "config.yml") }

  let(:agent_config) do
    cfg = Clacky::AgentConfig.new(models: [
      {
        "model"    => "MiniMax-M3",
        "api_key"  => "sk-testkey1234567890abcd",
        "base_url" => "https://api.minimaxi.com/v1"
      },
      {
        "model"    => "custom-model",
        "api_key"  => "sk-testkey1234567890abcd",
        "base_url" => "https://api.example.com"
      }
    ])
    stub_const("Clacky::AgentConfig::CONFIG_FILE", config_file)
    cfg
  end

  after { FileUtils.rm_rf(tmproot) }

  def model_id(name)
    agent_config.models.find { |m| m["model"] == name }["id"]
  end

  def create_session(server, body)
    res = fake_res
    dispatch(server, fake_req(method: "POST", path: "/api/sessions", body: body), res)
    [res.status, parsed_body(res)]
  end

  def stored_sub_model(server, session_id)
    server.instance_variable_get(:@session_manager).load(session_id).dig(:config, :sub_model)
  end

  it "pins a variant listed under the card's provider" do
    with_server(agent_config: agent_config) do |server|
      status, body = create_session(server, {
        name: "sub-ok",
        working_dir: File.join(tmproot, "ws1"),
        model_id: model_id("MiniMax-M3"),
        sub_model: "MiniMax-M4"
      })

      expect(status).to eq(201), body.inspect
      session_id = body["session"]["id"]
      expect(stored_sub_model(server, session_id)).to eq("MiniMax-M4")
      expect(body["session"]["model"]).to eq("MiniMax-M4")
    end
  end

  it "rejects a variant the provider does not list without creating a session" do
    with_server(agent_config: agent_config) do |server|
      status, body = create_session(server, {
        name: "sub-bad",
        working_dir: File.join(tmproot, "ws2"),
        model_id: model_id("MiniMax-M3"),
        sub_model: "not-a-variant"
      })

      expect(status).to eq(400)
      expect(body["error"]).to include("not-a-variant")
      expect(server.instance_variable_get(:@registry).list).to be_empty
    end
  end

  it "rejects a variant when the card's endpoint has no provider preset" do
    with_server(agent_config: agent_config) do |server|
      status, body = create_session(server, {
        name: "sub-custom",
        working_dir: File.join(tmproot, "ws3"),
        model_id: model_id("custom-model"),
        sub_model: "MiniMax-M4"
      })

      expect(status).to eq(400)
      expect(body["error"]).to include("no provider preset")
    end
  end
end
