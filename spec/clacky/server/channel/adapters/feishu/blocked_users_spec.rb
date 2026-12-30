# frozen_string_literal: true

require "spec_helper"
require "clacky/server/channel"

RSpec.describe "Feishu adapter blocked users" do
  let(:bot) { instance_double(Clacky::Channel::Adapters::Feishu::Bot) }
  let(:routed) { [] }
  let(:blocked_users) { ["ou_blocked"] }
  let(:allowed_users) { nil }
  let(:adapter) do
    Clacky::Channel::Adapters::Feishu::Adapter.new(
      app_id: "cli_test",
      app_secret: "secret",
      allowed_users: allowed_users,
      blocked_users: blocked_users
    ).tap do |a|
      a.instance_variable_set(:@bot, bot)
      a.instance_variable_set(:@on_message, ->(event) { routed << event })
    end
  end

  before do
    allow(Clacky::ThreadRegistry).to receive(:spawn) { |_opts, &block| block.call }
  end

  def message(user_id, chat_type: :direct)
    { type: :message, platform: :feishu, chat_id: "oc_chat", user_id: user_id, text: "hi", chat_type: chat_type }
  end

  describe "#handle_message_event" do
    it "drops a direct message from a blocked user" do
      expect(bot).not_to receive(:forget_question_cards)

      adapter.handle_message_event(message("ou_blocked"))

      expect(routed).to be_empty
    end

    it "drops a group message from a blocked user before the @-mention check" do
      expect(bot).not_to receive(:bot_open_id)

      adapter.handle_message_event(message("ou_blocked", chat_type: :group))

      expect(routed).to be_empty
    end

    it "still routes messages from users who are not blocked" do
      allow(bot).to receive(:forget_question_cards)
      allow(bot).to receive(:forget_suggestion_cards)

      adapter.handle_message_event(message("ou_friend"))

      expect(routed.size).to eq(1)
    end

    context "when the sender is on both the allow list and the block list" do
      let(:allowed_users) { ["ou_blocked"] }

      it "keeps the block list authoritative" do
        adapter.handle_message_event(message("ou_blocked"))

        expect(routed).to be_empty
      end
    end
  end

  describe "#handle_card_action" do
    let(:callback) do
      {
        "event" => {
          "operator" => { "open_id" => "ou_blocked" },
          "action" => { "value" => { "question_card" => "tok", "question" => 0, "option" => 1 } },
          "context" => { "open_chat_id" => "oc_chat", "open_message_id" => "om_card" }
        }
      }
    end

    it "ignores card clicks from a blocked user without calling Feishu" do
      expect(bot).not_to receive(:answer_card_action)

      expect(adapter.handle_card_action(callback)).to eq({})
      expect(routed).to be_empty
    end
  end

  describe "#update_blocked_users" do
    before do
      allow(bot).to receive(:forget_question_cards)
      allow(bot).to receive(:forget_suggestion_cards)
    end

    it "takes effect immediately without restarting the adapter" do
      adapter.handle_message_event(message("ou_late"))
      expect(routed.size).to eq(1)

      adapter.update_blocked_users(["ou_late"])
      adapter.handle_message_event(message("ou_late"))

      expect(routed.size).to eq(1)
    end

    it "re-enables a user removed from the list" do
      adapter.update_blocked_users([])
      adapter.handle_message_event(message("ou_blocked"))

      expect(routed.size).to eq(1)
    end
  end

  describe "env conversion" do
    it "round-trips blocked_users through the env hash" do
      klass = Clacky::Channel::Adapters::Feishu::Adapter
      env = {}
      klass.set_env_data(env, app_id: "cli_test", app_secret: "secret", blocked_users: ["ou_a", "ou_b"])

      expect(env["IM_FEISHU_BLOCKED_USERS"]).to eq("ou_a,ou_b")
      expect(klass.platform_config(env)[:blocked_users]).to eq(["ou_a", "ou_b"])
    end

    it "leaves blocked_users unset when the env key is missing" do
      expect(Clacky::Channel::Adapters::Feishu::Adapter.platform_config({})[:blocked_users]).to be_nil
    end
  end
end
