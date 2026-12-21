# frozen_string_literal: true

require "spec_helper"
require "clacky/server/channel"

RSpec.describe Clacky::Channel::ChannelManager, "route_message input behavior" do
  let(:registry) { Clacky::Server::SessionRegistry.new(agent_config: Clacky::AgentConfig.new) }
  let(:agent) { double("agent") }
  let(:adapter) { double("adapter", platform_id: :feishu, instance_id: "default") }
  let(:interrupts) { [] }
  let(:runs) { [] }
  let(:channel_config) do
    Clacky::ChannelConfig.new
  end
  let(:manager) do
    described_class.new(
      session_registry:  registry,
      session_builder:  ->(_opts) { raise "should not auto-create a session" },
      run_agent_task:   ->(_sid, _ag, &task) { runs << :task; task&.call },
      interrupt_session: ->(sid) { interrupts << sid },
      channel_config:   channel_config
    )
  end
  let(:event) do
    { platform: :feishu, chat_id: "chat-1", user_id: "user-1", text: "hello", files: [] }
  end

  before do
    registry.create(session_id: "s")
    registry.with_session("s") do |s|
      s[:agent]  = agent
      s[:status] = :running
    end
    allow(manager).to receive(:resolve_session).and_return("s")
    allow(agent).to receive(:channel_info=)
    allow(agent).to receive(:run)
    allow(manager).to receive(:build_prompt_with_context).and_return("prompt")
  end

  it "interrupts the running task instead of queueing the message" do
    expect(agent).not_to receive(:enqueue_input)
    expect(agent).to receive(:run).with("prompt", hash_including(files: [], display_text: "hello", created_at: Float))

    manager.send(:route_message, adapter, event)

    expect(interrupts).to eq(["s"])
    expect(runs).to eq([:task])
  end

  it "interrupts even when a previous task thread has already finished" do
    dead_thread = double("dead-thread", alive?: false, join: nil)
    registry.with_session("s") { |s| s[:thread] = dead_thread }

    expect(agent).not_to receive(:enqueue_input)
    manager.send(:route_message, adapter, event)

    expect(interrupts).to eq(["s"])
    expect(runs).to eq([:task])
  end

  it "runs the message as a new task on an idle session without interrupting" do
    registry.with_session("s") { |s| s[:status] = :idle }

    expect(agent).not_to receive(:enqueue_input)
    manager.send(:route_message, adapter, event)

    expect(interrupts).to be_empty
    expect(runs).to eq([:task])
  end

  it "retains the safety valve when the interrupted task does not stop in time" do
    live_thread = double("live-thread", alive?: true, join: nil)
    registry.with_session("s") { |s| s[:thread] = live_thread }

    expect(agent).to receive(:enqueue_input)
      .with("prompt", hash_including(files: [], display_text: "hello", source: :channel))
    expect(adapter).to receive(:send_text)
      .with("chat-1", "The current task is still stopping. Your message remains queued.")
    expect(manager).not_to receive(:run_agent_task)

    manager.send(:route_message, adapter, event)

    expect(interrupts).to eq(["s"])
    expect(runs).to be_empty
  end
  it "broadcasts channel text and files with the same created_at passed to agent.run" do
    events = []
    web_ui = Clacky::Server::WebUIController.new("s", ->(_sid, ev) { events << ev })
    registry.with_session("s") { |s| s[:ui] = web_ui }
    files = [{ name: "a.jpg", path: "/tmp/a.jpg", type: "image", data_url: "data:image/jpeg;base64,AAAA" }]

    manager.send(:route_message, adapter, event.merge(text: "", files: files))

    user_ev = events.find { |e| e[:type] == "history_user_message" }
    expect(user_ev[:images]).to eq(["data:image/jpeg;base64,AAAA"])
    expect(user_ev[:created_at]).to be_a(Float)
    expect(agent).to have_received(:run)
      .with("prompt", hash_including(files: files, created_at: user_ev[:created_at]))
  end

  describe "setup from the current conversation" do
    let(:channel_config) do
      Clacky::ChannelConfig.new(channels: {
        "feishu" => [{ "id" => "default", "bind_session_id" => "original" },
                     { "id" => "other" }]
      })
    end

    before do
      allow(channel_config).to receive(:save)
      registry.create(session_id: "original")
      registry.with_session("original") { |s| s[:agent] = agent; s[:status] = :idle }
      allow(registry).to receive(:list).and_return([{ id: "s", source: "manual" }, { id: "original", source: "manual" }])
      allow(manager).to receive(:resolve_session).and_call_original
    end

    it "runs the first ordinary message in the original session without a pairing command" do
      expect(manager).not_to receive(:auto_create_session)
      expect(agent).to receive(:channel_info=).with(hash_including(chat_id: "chat-1")).at_least(:once)
      expect(agent).to receive(:run).with("prompt", hash_including(files: [], display_text: "hello", created_at: Float))
      manager.route_message(adapter, event)
      expect(manager.resolve_session(event)).to eq("original")
      expect(channel_config.instance(:feishu)["bind_session_id"]).to be_nil
      expect(channel_config).to have_received(:save)
      # The setup target is consumed, not used as a default for every chat.
      expect(manager.resolve_session(event.merge(chat_id: "another-chat"))).to be_nil
    end

    it "does not apply the target to another bot instance" do
      allow(manager).to receive(:resolve_session).and_return("s")
      expect(manager).not_to receive(:bind_session)
      manager.route_message(adapter, event.merge(channel_instance_id: "other"))
      expect(channel_config.instance(:feishu)["bind_session_id"]).to eq("original")
      expect(channel_config).not_to have_received(:save)
    end

    it "does not silently replace a deleted target with a new conversation" do
      channel_config.instance(:feishu)["bind_session_id"] = "missing"
      expect(manager).not_to receive(:auto_create_session)
      expect(agent).not_to receive(:run)
      expect(adapter).to receive(:send_text).with("chat-1", /no longer exists/)
      manager.route_message(adapter, event)
    end
  end


  describe "group chat queueing" do
    let(:group_event) { event.merge(chat_type: :group) }
    let(:channel_ui) { double("channel_ui") }
    let(:enqueued) { [] }

    before do
      registry.with_session("s") { |s| s[:channel_ui] = channel_ui }
      allow(channel_ui).to receive(:prepare_queued_card).and_return(nil)
      allow(channel_ui).to receive(:discard_queued_card)
      allow(channel_ui).to receive(:update_message_context)
      allow(channel_ui).to receive(:interrupt_task)
      allow(channel_ui).to receive(:start_task)
      allow(channel_ui).to receive(:show_queued_input_started)
      allow(agent).to receive(:enqueue_input) do |content, **opts|
        enqueued << [content, opts]
        1
      end
      allow(agent).to receive(:channel_info=)
    end

    it "queues a running group message instead of interrupting the task" do
      card = { progress_id: "p1", chat_id: "chat-1", message_id: "m1", chat_type: :group }
      allow(channel_ui).to receive(:prepare_queued_card).and_return(card)

      manager.send(:route_message, adapter, group_event)

      expect(interrupts).to be_empty
      expect(runs).to be_empty
      expect(agent).not_to have_received(:run)
      expect(enqueued.size).to eq(1)
      content, opts = enqueued.first
      expect(content).to eq("prompt")
      expect(opts).to include(source: :channel, display_text: "hello", files: [], channel_context: card)
      expect(opts[:created_at]).to be_a(Float)
      expect(channel_ui).to have_received(:prepare_queued_card).with(group_event)
    end

    it "still queues when no queued card could be prepared" do
      manager.send(:route_message, adapter, group_event)

      expect(interrupts).to be_empty
      expect(enqueued.size).to eq(1)
      expect(enqueued.first[1][:channel_context]).to be_nil
    end

    it "discards the queued card and falls through to the normal path when queueing raises" do
      card = { progress_id: "p1", chat_id: "chat-1", message_id: "m1", chat_type: :group }
      allow(channel_ui).to receive(:prepare_queued_card).and_return(card)
      allow(agent).to receive(:enqueue_input).and_raise("queue broken")
      allow(manager).to receive(:ensure_channel_ui_subscribed)
      allow(agent).to receive(:run)

      manager.send(:route_message, adapter, group_event)

      expect(channel_ui).to have_received(:discard_queued_card).with("p1")
      expect(channel_ui).to have_received(:start_task)
      expect(runs).to eq([:task])
    end

    it "reuses the prepared card instead of closing it when the session stopped running before enqueueing" do
      card = { progress_id: "p1", chat_id: "chat-1", message_id: "m1", chat_type: :group }
      allow(channel_ui).to receive(:prepare_queued_card) do
        # The running task settled (e.g. ask_user awaiting feedback) mid-route.
        registry.with_session("s") { |s| s[:status] = :awaiting_feedback }
        card
      end
      allow(manager).to receive(:ensure_channel_ui_subscribed)
      allow(agent).to receive(:run)

      manager.send(:route_message, adapter, group_event)

      expect(agent).not_to have_received(:enqueue_input)
      expect(channel_ui).not_to have_received(:discard_queued_card)
      expect(channel_ui).not_to have_received(:start_task)
      expect(channel_ui).to have_received(:show_queued_input_started).with({}, channel_context: card)
      expect(interrupts).to be_empty
      expect(runs).to eq([:task])
    end

    it "closes the prepared card and interrupts when the session is running again by the time the card is reused" do
      card = { progress_id: "p1", chat_id: "chat-1", message_id: "m1", chat_type: :group }
      allow(channel_ui).to receive(:prepare_queued_card).and_return(card)
      # The enqueue sees a non-running status, then the session turns running
      # again before route_message reaches its running branch.
      allow(agent).to receive(:enqueue_input) do
        registry.with_session("s") { |s| s[:status] = :running }
        raise "status flipped"
      end
      allow(manager).to receive(:ensure_channel_ui_subscribed)
      allow(agent).to receive(:run)

      manager.send(:route_message, adapter, group_event)

      expect(channel_ui).to have_received(:discard_queued_card).with("p1")
      expect(channel_ui).to have_received(:interrupt_task)
      expect(channel_ui).to have_received(:start_task)
      expect(channel_ui).not_to have_received(:show_queued_input_started)
      expect(interrupts).to eq(["s"])
      expect(runs).to eq([:task])
    end

    it "keeps FIFO order for several group senders, even with identical text within the dedup window" do
      allow(agent).to receive(:channel_info=)
      first  = group_event.merge(user_id: "user-1", text: "same question")
      second = group_event.merge(user_id: "user-2", text: "same question")
      third  = group_event.merge(user_id: "user-1", text: "another question")

      allow(channel_ui).to receive(:prepare_queued_card).and_return(nil)
      [first, second, third].each { |ev| manager.send(:route_message, adapter, ev) }

      expect(interrupts).to be_empty
      expect(enqueued.size).to eq(3)
    end

    it "still drops a repeated message from the same sender in a group within the dedup window" do
      allow(channel_ui).to receive(:prepare_queued_card).and_return(nil)
      manager.send(:route_message, adapter, group_event)
      manager.send(:route_message, adapter, group_event)

      expect(enqueued.size).to eq(1)
    end

    it "keeps the interrupt behavior for direct chats" do
      allow(agent).to receive(:run)
      manager.send(:route_message, adapter, event.merge(chat_type: :direct))

      expect(interrupts).to eq(["s"])
      expect(enqueued).to be_empty
    end
  end
end
