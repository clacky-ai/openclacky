# frozen_string_literal: true

require "spec_helper"
require "clacky/server/channel"

RSpec.describe Clacky::Channel::Adapters::Feishu::Adapter do
  let(:bot) { instance_double(Clacky::Channel::Adapters::Feishu::Bot) }
  let(:routed) { [] }
  let(:allowed_users) { nil }
  let(:adapter) do
    described_class.new(app_id: "cli_test", app_secret: "secret", allowed_users: allowed_users).tap do |a|
      a.instance_variable_set(:@bot, bot)
      a.instance_variable_set(:@on_message, ->(event) { routed << event })
    end
  end
  let(:callback) do
    {
      "event" => {
        "operator" => { "open_id" => "ou_user" },
        "action" => { "value" => { "question_card" => "tok", "question" => 0, "option" => 1 } },
        "context" => { "open_chat_id" => "oc_chat", "open_message_id" => "om_card" }
      }
    }
  end

  before do
    allow(Clacky::ThreadRegistry).to receive(:spawn) { |_opts, &block| block.call }
  end

  describe "#handle_card_action" do
    it "routes a completed card answer back as an inbound message" do
      allow(bot).to receive(:answer_card_action).with(callback)
        .and_return(reply: { toast: { type: "success" } }, text: "Sushi")

      expect(adapter.handle_card_action(callback)).to eq(toast: { type: "success" })
      expect(routed.size).to eq(1)
      expect(routed.first).to include(
        type: :message,
        platform: :feishu,
        chat_id: "oc_chat",
        user_id: "ou_user",
        text: "Sushi",
        message_id: "om_card",
        chat_type: :direct
      )
    end

    it "routes the stored chat and chat_type of a group question card" do
      allow(bot).to receive(:answer_card_action).with(callback)
        .and_return(reply: { toast: { type: "success" } }, text: "Sushi",
                    chat_id: "oc_group", chat_type: :group)

      adapter.handle_card_action(callback)

      expect(routed.first).to include(chat_id: "oc_group", text: "Sushi", chat_type: :group)
    end

    it "answers the click without routing while questions remain" do
      allow(bot).to receive(:answer_card_action).and_return(reply: {}, text: nil)

      expect(adapter.handle_card_action(callback)).to eq({})
      expect(routed).to be_empty
    end

    context "with an allowed users list" do
      let(:allowed_users) { ["ou_other"] }

      it "ignores clicks from anyone else" do
        expect(bot).not_to receive(:answer_card_action)

        expect(adapter.handle_card_action(callback)).to eq({})
        expect(routed).to be_empty
      end
    end

    it "keeps the callback answerable when the bot raises" do
      allow(bot).to receive(:answer_card_action).and_raise(StandardError, "boom")

      expect(adapter.handle_card_action(callback)).to eq({})
      expect(routed).to be_empty
    end
  end

  describe "#send_suggestions" do
    it "forwards the card context to the bot" do
      expect(bot).to receive(:send_suggestions)
        .with("oc_chat", [{ action: "Q?", reason: "R" }], reply_to: "om_1", chat_type: :group, user_id: "ou_a")
        .and_return(message_id: "om_card")

      expect(adapter.send_suggestions("oc_chat", [{ action: "Q?", reason: "R" }],
                                      reply_to: "om_1", chat_type: :group, user_id: "ou_a"))
        .to eq(message_id: "om_card")
    end
  end

  describe "#send_questions" do
    it "forwards the sender user_id to the bot so the card is owner-scoped" do
      expect(bot).to receive(:send_questions)
        .with("oc_chat", [{ question: "Q?", options: ["A"] }], context: "ctx", reply_to: "om_1", chat_type: :group, user_id: "ou_a")
        .and_return(message_id: "om_card")

      expect(adapter.send_questions("oc_chat", [{ question: "Q?", options: ["A"] }],
                                    context: "ctx", reply_to: "om_1", chat_type: :group, user_id: "ou_a"))
        .to eq(message_id: "om_card")
    end
  end

  describe "#handle_message_event" do
    let(:message) { { type: :message, platform: :feishu, chat_id: "oc_chat", user_id: "ou_user", text: "Sushi", chat_type: :direct } }

    it "forgets the sender's pending cards so their buttons cannot answer again" do
      expect(bot).to receive(:forget_question_cards).with("oc_chat", user_id: "ou_user")
      expect(bot).to receive(:forget_suggestion_cards).with("oc_chat", user_id: "ou_user")

      adapter.handle_message_event(message)

      expect(routed).to eq([message])
    end

    it "leaves the cards alone for a message it drops" do
      expect(bot).not_to receive(:forget_question_cards)
      expect(bot).not_to receive(:forget_suggestion_cards)

      adapter.handle_message_event(message.merge(unsupported: true))
    end
  end
end
