# frozen_string_literal: true

require "spec_helper"
require "clacky/server/channel"
require "clacky/server/web_ui_controller"

RSpec.describe Clacky::Channel::ChannelManager, "#route_message" do
  let(:session_id) { "sess_feishu1234" }
  let(:adapter) do
    double("adapter", platform_id: :feishu, instance_id: "test_instance", send_text: { message_id: "m_out" })
  end
  let(:web_events) { [] }
  let(:web_ui) do
    Clacky::Server::WebUIController.new(session_id, ->(_sid, ev) { web_events << ev })
  end
  let(:channel_ui) do
    Clacky::Channel::ChannelUIController.new(event, -> { adapter }, -> { false }, -> { false })
  end
  let(:agent) do
    double("agent", channel_info: nil, history: [])
  end
  let(:run_calls) { [] }
  let(:event) do
    {
      platform: :feishu,
      chat_id: "oc_chat_1",
      user_id: "ou_user_1",
      message_id: "om_msg_1",
      text: "你好，飞书"
    }
  end
  let(:session) do
    {
      id: session_id,
      status: :idle,
      ui: web_ui,
      channel_ui: channel_ui,
      agent: agent,
      channel_keys: Set.new(["feishu:chat:oc_chat_1"])
    }
  end
  let(:registry) do
    store = session
    sid = session_id
    double("registry").tap do |r|
      allow(r).to receive(:list).and_return([{ id: sid, source: "channel" }])
      allow(r).to receive(:ensure).and_return(true)
      allow(r).to receive(:get).with(sid).and_return(store)
      allow(r).to receive(:with_session).with(sid).and_yield(store)
      allow(r).to receive(:agent_config_input_behavior).and_return("queue")
    end
  end
  let(:manager) do
    calls = run_calls
    described_class.new(
      session_registry: registry,
      session_builder: ->(**_kw) { session_id },
      run_agent_task: ->(s_id, ag, &blk) { calls << [s_id, ag]; blk&.call },
      interrupt_session: ->(*) {},
      channel_config: double("channel_config", status_messages_enabled?: false, process_messages_enabled?: false, instance: nil),
      binding_mode: :chat
    )
  end

  before do
    allow(agent).to receive(:channel_info=)
    allow(agent).to receive(:run)
    allow(adapter).to receive(:start_typing_keepalive)
    allow(adapter).to receive(:stop_typing_keepalive)
  end

  it "broadcasts inbound channel messages to WebUI with created_at and forwards the same timestamp to agent.run" do
    manager.route_message(adapter, event)

    user_ev = web_events.find { |e| e[:type] == "history_user_message" }
    expect(user_ev).not_to be_nil
    expect(user_ev[:content]).to eq("你好，飞书")
    expect(user_ev[:created_at]).to be_a(Float)
    expect(agent).to have_received(:run)
      .with("[Sender: ou_user_1]\n你好，飞书", files: [], display_text: "你好，飞书", created_at: user_ev[:created_at])
  end

  it "forwards channel file attachments to WebUI even when text is empty" do
    files = [{ name: "photo.jpg", path: "/tmp/photo.jpg", type: "image", data_url: "data:image/jpeg;base64,AAAA" }]
    manager.route_message(adapter, event.merge(text: "", files: files))

    user_ev = web_events.find { |e| e[:type] == "history_user_message" }
    expect(user_ev).not_to be_nil
    expect(user_ev[:images]).to eq(["data:image/jpeg;base64,AAAA"])
    expect(agent).to have_received(:run).with(anything, hash_including(files: files))
  end
end
