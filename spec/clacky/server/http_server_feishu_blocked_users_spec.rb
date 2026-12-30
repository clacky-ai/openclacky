# frozen_string_literal: true

require "spec_helper"
require "clacky/server/http_server"
require_relative "../../support/http_server_spec_helpers"

RSpec.describe Clacky::Server::HttpServer, "feishu blocked users API" do
  include HttpServerSpecHelpers

  let(:config) do
    Clacky::ChannelConfig.new(channels: {
      "feishu" => { "id" => "default", "enabled" => true, "app_id" => "cli_a", "app_secret" => "s", "blocked_users" => ["ou_old"] }
    })
  end
  let(:adapter) { double("feishu_adapter", update_blocked_users: nil) }
  let(:manager) { double("channel_manager", adapter_for: adapter) }
  let(:sessions_dir) { Dir.mktmpdir("blocked_users_sessions") }
  let(:session_manager) { double("session_manager", sessions_dir: sessions_dir) }
  let(:bot) { instance_double(Clacky::Channel::Adapters::Feishu::Bot) }
  let(:server) do
    described_class.allocate.tap do |s|
      s.instance_variable_set(:@channel_manager, manager)
      s.instance_variable_set(:@session_manager, session_manager)
    end
  end

  before do
    allow(Clacky::ChannelConfig).to receive(:load).and_return(config)
    allow(config).to receive(:save)
  end

  after { FileUtils.rm_rf(sessions_dir) }

  def get_req(query = {})
    req = double("req", request_method: "GET", path: "", query: query)
    allow(req).to receive(:[]).and_return(nil)
    req
  end

  describe "#api_set_blocked_users" do
    it "persists the deduped list and pushes it to the running adapter" do
      res = fake_res
      req = fake_req(method: "PUT", path: "/api/channels/feishu/blocked_users",
                     body: { blocked_users: ["ou_a", " ou_a ", "", "ou_b"], instance_id: "default" })

      server.api_set_blocked_users("feishu", req, res)

      expect(res.status).to eq(200)
      expect(parsed_body(res)).to include("ok" => true, "instance_id" => "default", "blocked_users" => %w[ou_a ou_b])
      expect(config.instance(:feishu, "default")["blocked_users"]).to eq(%w[ou_a ou_b])
      expect(config).to have_received(:save)
      expect(adapter).to have_received(:update_blocked_users).with(%w[ou_a ou_b])
    end

    it "falls back to the first instance when the body omits instance_id" do
      res = fake_res
      req = fake_req(method: "PUT", path: "/api/channels/feishu/blocked_users", body: { blocked_users: ["ou_a"] })

      server.api_set_blocked_users("feishu", req, res)

      expect(parsed_body(res)["instance_id"]).to eq("default")
    end

    it "rejects an unknown instance without saving or touching the adapter" do
      res = fake_res
      req = fake_req(method: "PUT", path: "/api/channels/feishu/blocked_users",
                     body: { blocked_users: ["ou_a"], instance_id: "ghost" })

      server.api_set_blocked_users("feishu", req, res)

      expect(res.status).to eq(422)
      expect(config.instance(:feishu, "default")["blocked_users"]).to eq(["ou_old"])
      expect(config).not_to have_received(:save)
      expect(adapter).not_to have_received(:update_blocked_users)
    end

    it "clears the list when given an empty array" do
      res = fake_res
      req = fake_req(method: "PUT", path: "/api/channels/feishu/blocked_users",
                     body: { blocked_users: [], instance_id: "default" })

      server.api_set_blocked_users("feishu", req, res)

      expect(config.instance(:feishu, "default")["blocked_users"]).to eq([])
      expect(adapter).to have_received(:update_blocked_users).with([])
    end
  end

  describe "#api_feishu_chats" do
    before { allow(server).to receive(:feishu_bot).and_return(bot) }

    it "returns the chats the bot belongs to" do
      allow(bot).to receive(:list_chats).and_return([{ chat_id: "oc_1", name: "Team", member_count: 3 }])
      res = fake_res

      server.api_feishu_chats(get_req("instance_id" => "default"), res)

      expect(res.status).to eq(200)
      expect(parsed_body(res)).to eq("ok" => true, "chats" => [{ "chat_id" => "oc_1", "name" => "Team", "member_count" => 3 }])
    end

    it "answers with the scope payload when the app lacks the chat scope" do
      allow(bot).to receive(:list_chats)
        .and_raise(Clacky::Channel::Adapters::Feishu::FeishuScopeError.new("https://open.feishu.cn/app/x/auth", required_scopes: ["im:chat:readonly"]))
      res = fake_res

      server.api_feishu_chats(get_req("instance_id" => "default"), res)

      expect(res.status).to eq(200)
      expect(parsed_body(res)).to include(
        "ok" => false, "need_scope" => true,
        "required_scopes" => ["im:chat:readonly"], "auth_url" => "https://open.feishu.cn/app/x/auth"
      )
    end

    it "reports 422 when Feishu is not configured" do
      allow(server).to receive(:feishu_bot).and_return(nil)
      res = fake_res

      server.api_feishu_chats(get_req, res)

      expect(res.status).to eq(422)
    end
  end

  describe "#api_feishu_chat_members" do
    it "returns members for the requested chat" do
      allow(server).to receive(:feishu_bot).and_return(bot)
      expect(bot).to receive(:list_chat_members).with("oc_1").and_return([{ open_id: "ou_a", name: "Ann", avatar: "" }])
      res = fake_res

      server.api_feishu_chat_members("oc_1", get_req("instance_id" => "default"), res)

      expect(res.status).to eq(200)
      expect(parsed_body(res)).to eq("ok" => true, "members" => [{ "open_id" => "ou_a", "name" => "Ann", "avatar" => "" }])
    end
  end

  describe "#api_feishu_recent_users" do
    def write_session(name, channel_info, updated_at)
      data = {
        "name" => name,
        "updated_at" => updated_at,
        "messages" => [{ "role" => "user", "content" => "hi" }],
        "channel_info" => channel_info
      }
      File.write(File.join(sessions_dir, "#{name}.json"), JSON.pretty_generate(data))
    end

    it "lists feishu users from session files, newest first, scoped to the instance" do
      write_session("older", { "platform" => "feishu", "channel_instance_id" => "default", "user_id" => "ou_a", "chat_id" => "oc_1" },
                    "2026-12-01T10:00:00+08:00")
      write_session("newer", { "platform" => "feishu", "channel_instance_id" => "default", "user_id" => "ou_b", "chat_id" => "oc_2" },
                    "2026-12-02T10:00:00+08:00")
      write_session("other-instance", { "platform" => "feishu", "channel_instance_id" => "work", "user_id" => "ou_c", "chat_id" => "oc_3" },
                    "2026-12-03T10:00:00+08:00")
      write_session("telegram", { "platform" => "telegram", "channel_instance_id" => "default", "user_id" => "tg_1", "chat_id" => "tg_c" },
                    "2026-12-04T10:00:00+08:00")
      res = fake_res

      server.api_feishu_recent_users(get_req("instance_id" => "default"), res)

      users = parsed_body(res)["users"]
      expect(users.map { |u| u["user_id"] }).to eq(%w[ou_b ou_a])
      expect(users.first).to include("chat_id" => "oc_2", "session_name" => "newer")
    end

    it "keeps the newest entry when the same user appears in several sessions" do
      write_session("first", { "platform" => "feishu", "user_id" => "ou_a", "chat_id" => "oc_1" }, "2026-12-01T10:00:00+08:00")
      write_session("second", { "platform" => "feishu", "user_id" => "ou_a", "chat_id" => "oc_2" }, "2026-12-05T10:00:00+08:00")
      res = fake_res

      server.api_feishu_recent_users(get_req, res)

      users = parsed_body(res)["users"]
      expect(users.size).to eq(1)
      expect(users.first).to include("chat_id" => "oc_2", "session_name" => "second")
    end
  end
end
