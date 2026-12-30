# frozen_string_literal: true

require "spec_helper"
require "clacky/server/channel"

RSpec.describe "Feishu bot chat/member listing" do
  let(:bot) { Clacky::Channel::Adapters::Feishu::Bot.new(app_id: "cli_test", app_secret: "secret") }

  describe "#list_chats" do
    it "follows page_token so long chat lists are not truncated" do
      allow(bot).to receive(:get).with("/open-apis/im/v1/chats", params: { page_size: 100 })
        .and_return("code" => 0, "data" => { "items" => [{ "chat_id" => "oc_1", "name" => "A", "user_count" => 2 }],
                                             "page_token" => "t2", "has_more" => true })
      allow(bot).to receive(:get).with("/open-apis/im/v1/chats", params: { page_size: 100, page_token: "t2" })
        .and_return("code" => 0, "data" => { "items" => [{ "chat_id" => "oc_2", "name" => "B" }],
                                             "page_token" => "", "has_more" => false })

      expect(bot.list_chats).to eq([
        { chat_id: "oc_1", name: "A", member_count: 2 },
        { chat_id: "oc_2", name: "B", member_count: 0 }
      ])
    end

    it "stops on a non-zero code without raising" do
      allow(bot).to receive(:get).and_return("code" => 500, "msg" => "internal error")

      expect(bot.list_chats).to eq([])
    end
  end

  describe "#list_chat_members" do
    it "asks for open_id members and maps them" do
      expect(bot).to receive(:get)
        .with("/open-apis/im/v1/chats/oc_1/members", params: { member_id_type: "open_id", page_size: 100 })
        .and_return("code" => 0, "data" => { "items" => [{ "member_id" => "ou_a", "name" => "Ann", "avatar" => "https://x/a.png" }],
                                             "has_more" => false })

      expect(bot.list_chat_members("oc_1")).to eq([
        { open_id: "ou_a", name: "Ann", avatar: "https://x/a.png" }
      ])
    end

    it "raises FeishuScopeError with the scopes and console link when the app lacks the scope" do
      allow(bot).to receive(:get).and_return(
        "code" => 99991672,
        "msg" => "Access denied. One of the following scopes is required: [im:chat:readonly]. https://open.feishu.cn/app/cli_x/auth?q=im:chat:readonly",
        "error" => { "permission_violations" => [{ "type" => "action", "subject" => "im:chat:readonly" }] }
      )

      expect { bot.list_chat_members("oc_1") }.to raise_error(Clacky::Channel::Adapters::Feishu::FeishuScopeError) do |error|
        expect(error.required_scopes).to eq(["im:chat:readonly"])
        expect(error.auth_url).to include("https://open.feishu.cn/app/cli_x/auth")
      end
    end
  end
end
