# frozen_string_literal: true

require "spec_helper"

RSpec.describe "token usage line alignment" do
  let(:recording_ui_class) do
    Class.new do
      attr_reader :events

      def initialize
        @events = []
      end

      def show_tool_call(name, _args)
        @events << [:tool_call, name]
      end

      def show_tool_result(_result, ui: nil)
        @events << [:tool_result]
      end

      def show_token_usage(data)
        @events << [:token_usage, data]
      end

      def show_assistant_message(*_args, **_kwargs)
        @events << [:show_assistant_message]
      end

      def method_missing(_name, *_args, **_kwargs); end

      def respond_to_missing?(_name, _include_private = false)
        true
      end
    end
  end

  let(:ui) { recording_ui_class.new }

  describe "live act order" do
    let(:client) { instance_double(Clacky::Client) }
    let(:config) { Clacky::AgentConfig.new(permission_mode: "auto_approve") }
    let(:agent) do
      Clacky::Agent.new(
        client, config,
        working_dir: Dir.pwd, ui: ui, profile: "coding",
        session_id: Clacky::SessionManager.generate_id, source: :manual
      )
    end

    let(:tool_calls) do
      [
        { id: "call_1", name: "glob", arguments: { "pattern" => "*.rb" } },
        { id: "call_2", name: "glob", arguments: { "pattern" => "*.gemspec" } }
      ]
    end

    it "emits token usage right after the first tool_call and before the second" do
      agent.send(:act, tool_calls, token_usage: { prompt_tokens: 10 })

      events = ui.events
      call_indices = events.each_index.select { |i| events[i] == [:tool_call, "glob"] }
      token_indices = events.each_index.select { |i| events[i][0] == :token_usage }

      expect(call_indices.size).to eq(2)
      expect(token_indices.size).to eq(1)
      expect(token_indices.first).to be > call_indices.first
      expect(token_indices.first).to be < call_indices.last
    end

    it "emits token usage once even when every call is denied by a hook" do
      agent.instance_variable_get(:@hooks).add(:before_tool_use) { { action: :deny, reason: "no" } }

      agent.send(:act, tool_calls, token_usage: { prompt_tokens: 10 })

      token_events = ui.events.select { |e| e[0] == :token_usage }
      expect(token_events.size).to eq(1)
      expect(ui.events.select { |e| e[0] == :tool_call }).to be_empty
    end
  end

  describe "history replay order" do
    let(:host) do
      Class.new do
        include Clacky::Agent::SessionSerializer

        def initialize
          @tool_registry = Clacky::ToolRegistry.new
        end

        def replay(msgs, ui)
          msgs.each { |m| _replay_single_message(m, ui) }
        end
      end.new
    end

    let(:tool_calls) do
      [
        { id: "call_1", name: "glob", arguments: { "pattern" => "*.rb" } },
        { id: "call_2", name: "glob", arguments: { "pattern" => "*.gemspec" } }
      ]
    end

    it "emits token usage right after the first tool_call, matching live" do
      host.replay([
        { role: "assistant", content: "", token_usage: { prompt_tokens: 10 },
          tool_calls: tool_calls }
      ], ui)

      events = ui.events
      call_indices = events.each_index.select { |i| events[i] == [:tool_call, "glob"] }
      token_indices = events.each_index.select { |i| events[i][0] == :token_usage }

      expect(call_indices.size).to eq(2)
      expect(token_indices.size).to eq(1)
      expect(token_indices.first).to be > call_indices.first
      expect(token_indices.first).to be < call_indices.last
    end

    it "emits token usage after the assistant message when there are no tool calls" do
      host.replay([
        { role: "assistant", content: "done", token_usage: { prompt_tokens: 10 } }
      ], ui)

      events = ui.events
      msg_index = events.index { |e| e[0] == :show_assistant_message }
      token_index = events.index { |e| e[0] == :token_usage }

      expect(msg_index).not_to be_nil
      expect(token_index).to be > msg_index
    end
  end
end
