# frozen_string_literal: true

require "spec_helper"
require "clacky/server/channel"

RSpec.describe Clacky::Channel::Adapters::Feishu::MessageParser do
  let(:bot_open_id) { "ou_bot" }
  let(:mentions) do
    [
      { "key" => "@_user_1", "name" => "本地开发", "id" => { "open_id" => "ou_bot" } }
    ]
  end

  def event(text, mentions_list = mentions, chat_type: "group")
    {
      "header"   => { "event_type" => "im.message.receive_v1" },
      "event"    => {
        "sender"  => { "sender_id" => { "open_id" => "ou_robin" } },
        "message" => {
          "message_type" => "text",
          "content"      => JSON.generate({ "text" => text }),
          "chat_id"      => "oc_chat",
          "chat_type"    => chat_type,
          "message_id"   => "om_1",
          "create_time"  => "1700000000000",
          "mentions"     => mentions_list
        }
      }
    }
  end

  it "drops the bot's own @mention from the message text" do
    parsed = described_class.parse(event("@_user_1 在哪"), bot_open_id: bot_open_id)

    expect(parsed[:text]).to eq("在哪")
    expect(parsed[:mentioned_open_ids]).to eq(["ou_bot"])
  end

  it "keeps @mentions of other people as context" do
    mentions << { "key" => "@_user_2", "name" => "张三", "id" => { "open_id" => "ou_zhang" } }

    parsed = described_class.parse(event("@_user_1 @_user_2 这个谁负责"), bot_open_id: bot_open_id)

    expect(parsed[:text]).to eq("@张三 这个谁负责")
  end

  it "still parses a bare @bot so the agent can answer the call" do
    parsed = described_class.parse(event("@_user_1 "), bot_open_id: bot_open_id)

    expect(parsed).not_to be_nil
    expect(parsed[:text]).to eq("")
  end

  it "keeps the mention when the bot's own open_id is unknown" do
    parsed = described_class.parse(event("@_user_1 在哪"))

    expect(parsed[:text]).to eq("@本地开发 在哪")
  end

  it "still drops an empty text message with no mentions" do
    expect(described_class.parse(event("   ", []), bot_open_id: bot_open_id)).to be_nil
  end

  describe "#handle_event" do
    let(:bot) { instance_double(Clacky::Channel::Adapters::Feishu::Bot, bot_open_id: "ou_bot") }
    let(:routed) { [] }
    let(:adapter) do
      Clacky::Channel::Adapters::Feishu::Adapter.new(app_id: "cli_test", app_secret: "secret").tap do |a|
        a.instance_variable_set(:@bot, bot)
        a.instance_variable_set(:@on_message, ->(e) { routed << e })
      end
    end

    before do
      allow(Clacky::ThreadRegistry).to receive(:spawn) { |_opts, &block| block.call }
      allow(bot).to receive(:forget_question_cards)
      allow(bot).to receive(:forget_suggestion_cards)
      allow(bot).to receive(:fetch_chat_history).and_return([])
    end

    it "routes the group message without the bot's own @mention" do
      adapter.handle_event(event("@_user_1 在哪"))

      expect(routed.size).to eq(1)
      expect(routed.first[:text]).to eq("在哪")
    end
  end
end
