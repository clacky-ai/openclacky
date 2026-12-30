# frozen_string_literal: true

require "spec_helper"
require "clacky/server/http_server"
require_relative "../../support/http_server_spec_helpers"

RSpec.describe Clacky::Server::HttpServer, "WeCom QR bind" do
  include HttpServerSpecHelpers

  let(:config) { Clacky::ChannelConfig.new }
  let(:manager) { double("channel_manager", reload_platform: nil) }
  let(:binder) { instance_double(Clacky::Channel::Adapters::Wecom::QrBinder) }
  let(:server) do
    described_class.allocate.tap do |s|
      s.instance_variable_set(:@channel_manager, manager)
    end
  end

  before do
    allow(Clacky::ChannelConfig).to receive(:load).and_return(config)
    allow(config).to receive(:save)
    allow(Clacky::Channel::Adapters::Wecom::QrBinder).to receive(:new).and_return(binder)
  end

  def call(method_name, body = {})
    res = fake_res
    server.send(method_name, fake_req(method: "POST", path: "/api/channels/wecom/qr", body: body), res)
    res
  end

  def start_task
    allow(binder).to receive(:create_task)
      .and_return(scode: "S1", auth_url: "https://work.weixin.qq.com/ai/qc/auth?code=S1")
    res = call(:api_wecom_qr_start)
    [parsed_body(res), res]
  end

  describe "POST /api/channels/wecom/qr/start" do
    it "returns a task id and auth url without exposing the scode" do
      body, res = start_task
      expect(res.status).to eq(200)
      expect(body["ok"]).to be(true)
      expect(body["auth_url"]).to eq("https://work.weixin.qq.com/ai/qc/auth?code=S1")
      expect(body["expires_in"]).to eq(300)
      expect(body).not_to have_key("scode")
      expect(body["task_id"]).not_to be_empty
    end

    it "returns 422 when fetching the QR code fails" do
      allow(binder).to receive(:create_task).and_raise(Clacky::Channel::Adapters::Wecom::QrBinder::BindError, "boom")
      res = call(:api_wecom_qr_start)
      expect(res.status).to eq(422)
      expect(parsed_body(res)["error"]).to eq("boom")
    end
  end

  describe "POST /api/channels/wecom/qr/poll" do
    it "reports pending while waiting" do
      body, = start_task
      allow(binder).to receive(:poll).and_return(status: :pending)

      res = call(:api_wecom_qr_poll, task_id: body["task_id"])
      expect(res.status).to eq(200)
      expect(parsed_body(res)["status"]).to eq("pending")
    end

    it "reports expired and drops the task" do
      body, = start_task
      allow(binder).to receive(:poll).and_return(status: :expired)

      res = call(:api_wecom_qr_poll, task_id: body["task_id"])
      expect(parsed_body(res)["status"]).to eq("expired")
      expect(server.send(:qr_bind_store)).not_to have_key(body["task_id"])
    end

    it "saves the scanned credentials, reloads WeCom and hides the secret" do
      body, = start_task
      allow(binder).to receive(:poll).and_return(status: :success, bot_id: "bot123", secret: "topsecret")

      expect(manager).to receive(:reload_platform).with(:wecom, config, "default")
      res = call(:api_wecom_qr_poll, task_id: body["task_id"])
      expect(res.status).to eq(200)
      expect(parsed_body(res)["status"]).to eq("completed")
      expect(res.body).not_to include("topsecret")
      expect(res.body).not_to include("bot123")
      expect(config.instance(:wecom)["bot_id"]).to eq("bot123")
      expect(config.instance(:wecom)["secret"]).to eq("topsecret")
      expect(config.instance(:wecom)["enabled"]).to be(true)
      expect(server.send(:qr_bind_store)).not_to have_key(body["task_id"])
    end

    it "writes an additional instance when an instance id is supplied" do
      allow(binder).to receive(:create_task)
        .and_return(scode: "S2", auth_url: "https://work.weixin.qq.com/ai/qc/auth?code=S2")
      body = parsed_body(call(:api_wecom_qr_start, instance_id: "wecom-2"))
      allow(binder).to receive(:poll).and_return(status: :success, bot_id: "bot456", secret: "s2")

      expect(manager).to receive(:reload_platform).with(:wecom, config, "wecom-2")
      res = call(:api_wecom_qr_poll, task_id: body["task_id"])
      expect(parsed_body(res)["instance_id"]).to eq("wecom-2")
      expect(config.instance(:wecom, "wecom-2")["bot_id"]).to eq("bot456")
    end

    it "returns 422 for an unknown task" do
      res = call(:api_wecom_qr_poll, task_id: "missing")
      expect(res.status).to eq(422)
    end

    it "returns 422 when the poll request fails" do
      body, = start_task
      allow(binder).to receive(:poll)
        .and_raise(Clacky::Channel::Adapters::Wecom::QrBinder::BindError, "HTTP 500 from /ai/qc/query_result")

      res = call(:api_wecom_qr_poll, task_id: body["task_id"])
      expect(res.status).to eq(422)
      expect(parsed_body(res)["error"]).to include("HTTP 500")
    end
  end
end
