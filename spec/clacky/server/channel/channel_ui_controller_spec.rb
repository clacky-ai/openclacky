# frozen_string_literal: true

require "spec_helper"
require "clacky/server/channel"
require "clacky/server/web_ui_controller"

RSpec.describe Clacky::Channel::ChannelUIController do
  let(:sent) { [] }
  let(:adapter) do
    rec = sent
    double("adapter").tap do |a|
      allow(a).to receive(:send_text) { |_chat_id, text, _opts| rec << text }
    end
  end
  let(:event) { { platform: :feishu, chat_id: "chat_1", message_id: "msg_1" } }
  let(:controller) do
    described_class.new(event, -> { adapter }, -> { @status_enabled }, -> { @process_enabled })
  end

  around do |example|
    previous = Thread.current[:lang]
    Thread.current[:lang] = "en"
    begin
      example.run
    ensure
      Thread.current[:lang] = previous
    end
  end

  before do
    @status_enabled  = true
    @process_enabled = true
    @cards_enabled   = true
  end

  def progress_text(key)
    Clacky::I18n.translations("channel.progress.#{key}")
  end

  def tool_progress_text(name)
    Clacky::I18n.tool_progress_translations(name)
  end

  def complete
    controller.show_complete(iterations: 1, cost: 0.0008, duration: 2.3, cost_source: :pricing)
  end

  describe "#show_complete" do
    it "sends no summary — the reply itself is the completion signal" do
      complete
      expect(sent).to be_empty
    end

    it "sends nothing when status messages are disabled" do
      @status_enabled = false
      complete
      expect(sent).to be_empty
    end
  end

  describe "task progress messages" do
    let(:progress_updates) { [] }
    let(:progress_details) { [] }
    let(:progress_adapter) do
      updates = progress_updates
      details = progress_details
      rec = sent
      double("progress adapter").tap do |a|
        allow(a).to receive(:supports_progress_updates?).and_return(true)
        allow(a).to receive(:send_progress).and_return(
          message_id: "progress_1",
          progress_id: "card_1"
        )
        allow(a).to receive(:update_progress) do |chat_id, message_id, text, state:, content: nil, history: nil|
          updates << [chat_id, message_id, text, state]
          details << { content: content, history: history }
          true
        end
        allow(a).to receive(:send_text) { |_chat_id, text, _opts| rec << text }
      end
    end
    let(:progress_controller) do
      described_class.new(event, -> { progress_adapter }, -> { @status_enabled }, -> { @process_enabled }, -> { @cards_enabled })
    end

    context "when progress cards are turned off" do
      before { @cards_enabled = false }

      it "sends every status and process update as its own message" do
        expect(progress_controller.start_task).to be false

        progress_controller.show_tool_call("terminal", { "command" => "ls" })
        progress_controller.show_assistant_message("Checking the config", files: [], interim: true)
        progress_controller.show_shell_preview("ls -la")
        progress_controller.show_assistant_message("All done", files: [])
        progress_controller.show_complete(iterations: 2, cost: nil, duration: 1.2, cost_source: nil)

        expect(progress_adapter).not_to have_received(:send_progress)
        expect(progress_adapter).not_to have_received(:update_progress)
        expect(sent).to eq(["Thinking...", "Checking the config", "$ ls -la", "All done"])
      end

      it "sends the Thinking status without the reply thread, like adapters without cards" do
        progress_controller.start_task
        expect(progress_adapter).to have_received(:send_text).with("chat_1", "Thinking...", reply_to: nil)
      end
    end

    it "keeps an in-flight card when progress cards are turned off mid-task" do
      progress_controller.start_task
      @cards_enabled = false

      progress_controller.show_tool_call("terminal", { "command" => "ls" })
      progress_controller.show_assistant_message("All done", files: [])

      expect(progress_updates).to eq([
        ["chat_1", "card_1", tool_progress_text("terminal"), :working],
        ["chat_1", "card_1", "All done", :success]
      ])
      expect(sent).to be_empty
    end

    it "uses cards when no progress-cards resolver is given" do
      legacy = described_class.new(event, -> { progress_adapter }, -> { true }, -> { true })
      expect(legacy.start_task).to be true
    end

    it "updates one progress message from thinking through working to the final reply" do
      expect(progress_controller.start_task).to be true
      expect(progress_adapter).to have_received(:send_progress)
        .with("chat_1", progress_text("thinking"), reply_to: "msg_1", state: :running)

      progress_controller.show_tool_call("terminal", { "command" => "ls" })
      progress_controller.show_tool_call("write", { "path" => "a.rb" })
      progress_controller.show_assistant_message("All done", files: [])
      progress_controller.show_complete(iterations: 2, cost: nil, duration: 1.2, cost_source: nil)

      expect(progress_updates).to eq([
        ["chat_1", "card_1", tool_progress_text("terminal"), :working],
        ["chat_1", "card_1", tool_progress_text("write"), :working],
        ["chat_1", "card_1", "All done", :success]
      ])
      expect(sent).to be_empty
    end

    it "keeps the generic working milestone when process messages are disabled" do
      @process_enabled = false
      progress_controller.start_task

      progress_controller.show_tool_call("terminal", { "command" => "ls" })
      progress_controller.show_tool_call("write", { "path" => "a.rb" })

      expect(progress_updates).to eq([
        ["chat_1", "card_1", progress_text("working"), :working]
      ])
      expect(sent).to be_empty
    end

    it "replaces visible progress content and keeps narration in collapsible history" do
      progress_controller.start_task

      progress_controller.show_assistant_message(
        "Checking   the configuration...",
        files: [],
        interim: true
      )

      expect(progress_updates).to eq([
        ["chat_1", "card_1", progress_text("working"), :working]
      ])
      expect(progress_details).to eq([
        {
          content: "Checking   the configuration...",
          history: "Checking   the configuration..."
        }
      ])
      expect(sent).to be_empty
    end

    it "shows only the latest narration while accumulating process history" do
      progress_controller.start_task

      progress_controller.show_assistant_message("First step", files: [], interim: true)
      progress_controller.show_assistant_message("Second step", files: [], interim: true)
      progress_controller.show_assistant_message("Final answer", files: [])

      expect(progress_details).to eq([
        { content: "First step", history: "First step" },
        { content: "Second step", history: "First step\n\nSecond step" },
        { content: "Final answer", history: "First step\n\nSecond step" }
      ])
      expect(progress_updates.last).to eq([
        "chat_1", "card_1", "Final answer", :success
      ])
      expect(sent).to be_empty
    end

    it "updates the progress card with existing process previews" do
      progress_controller.start_task

      progress_controller.buffer_line("$ bundle exec rspec")
      progress_controller.flush_buffer

      expect(progress_updates).to eq([
        ["chat_1", "card_1", "$ bundle exec rspec", :working]
      ])
      expect(sent).to be_empty
    end

    it "uses a safe generic status for unknown tools" do
      progress_controller.start_task

      progress_controller.show_tool_call("private_extension_tool", { "secret" => "value" })

      expect(progress_updates).to eq([
        ["chat_1", "card_1", progress_text("working"), :working]
      ])
      expect(progress_updates.flatten.join).not_to include("private_extension_tool", "secret", "value")
    end

    it "continues suppressing tool results while process updates are enabled" do
      progress_controller.start_task

      progress_controller.show_tool_result("sensitive output")
      progress_controller.show_tool_args("secret arguments")

      expect(progress_updates).to be_empty
      expect(sent).to be_empty
    end

    it "ignores delayed process events after the progress card is finalized" do
      progress_controller.start_task
      progress_controller.show_assistant_message("Final result", files: [])

      progress_controller.show_tool_call("terminal", { "command" => "late command" })
      progress_controller.buffer_line("$ late command")
      progress_controller.show_assistant_message("late narration", files: [], interim: true)

      expect(progress_updates).to eq([
        ["chat_1", "card_1", "Final result", :success]
      ])
      expect(sent).to be_empty
    end

    it "sends a second final message as text once the card is already finalized" do
      progress_controller.start_task
      # Text emitted alongside ask_user finalizes the card; the answer the model
      # produces after the countdown times out must still reach the chat.
      progress_controller.show_assistant_message("Answer body", files: [])
      progress_controller.show_assistant_message("Answer after timeout", files: [])

      expect(progress_updates).to eq([
        ["chat_1", "card_1", "Answer body", :success]
      ])
      expect(sent).to eq(["Answer after timeout"])
    end

    it "sends an error as text once the card is already finalized" do
      progress_controller.start_task
      progress_controller.show_assistant_message("Answer body", files: [])

      progress_controller.show_error("boom")

      expect(sent).to eq(["Error: boom"])
    end

    it "detaches a finished progress card so the next web turn's reply is sent as text" do
      progress_controller.start_task
      progress_controller.show_assistant_message("First result", files: [])

      # A web-originated follow-up after the card reached a terminal state (#603).
      progress_controller.show_user_message("next question")
      progress_controller.show_assistant_message("Next result", files: [])

      expect(progress_updates).to eq([
        ["chat_1", "card_1", "First result", :success]
      ])
      expect(sent).to eq(["[USER] next question", "Next result"])
    end

    it "does not clear a still-running progress card on a web user message" do
      progress_controller.start_task

      progress_controller.show_user_message("quick follow-up")
      progress_controller.show_assistant_message("Result", files: [])

      expect(progress_updates).to eq([
        ["chat_1", "card_1", "Result", :success]
      ])
      expect(sent).to eq(["[USER] quick follow-up"])
    end

    it "falls back to a normal final message when the card update fails" do
      progress_controller.start_task
      allow(progress_adapter).to receive(:update_progress).and_return(false)

      progress_controller.show_assistant_message("Fallback result", files: [])

      expect(sent).to eq(["Fallback result"])
    end

    it "keeps the native card session after a transient milestone failure" do
      progress_controller.start_task
      attempts = 0
      allow(progress_adapter).to receive(:update_progress) do |chat_id, progress_id, text, state:, **details|
        progress_updates << [chat_id, progress_id, text, state]
        progress_details << details
        attempts += 1
        attempts > 1
      end

      progress_controller.show_tool_call("terminal", { "command" => "ls" })
      progress_controller.show_assistant_message("Final result", files: [])

      expect(progress_updates).to eq([
        ["chat_1", "card_1", tool_progress_text("terminal"), :working],
        ["chat_1", "card_1", "Final result", :success]
      ])
      expect(sent).to be_empty
    end

    it "updates the active progress message when the task is interrupted" do
      progress_controller.start_task

      expect(progress_controller.interrupt_task).to be true
      expect(progress_updates).to eq([
        ["chat_1", "card_1", progress_text("task_interrupted"), :interrupted]
      ])
    end

    it "marks the progress message as waiting when the agent requests feedback" do
      progress_controller.start_task

      progress_controller.show_complete(
        iterations: 1,
        cost: nil,
        duration: 1.2,
        cost_source: nil,
        awaiting_user_feedback: true
      )

      expect(progress_updates).to eq([
        ["chat_1", "card_1", progress_text("waiting_response"), :waiting]
      ])
      expect(sent).to be_empty
    end

    it "settles a still-running progress card without replacing its content" do
      progress_controller.start_task

      progress_controller.show_complete(iterations: 2, cost: 0.0008, duration: 1.24, cost_source: :pricing)

      expect(progress_updates).to eq([
        ["chat_1", "card_1", { "zh" => "已完成", "en" => "Done" }, :success]
      ])
      expect(progress_details.last[:content]).to be_nil
      expect(sent).to be_empty
    end

    it "finalizes the progress card with a localized error" do
      progress_controller.start_task

      progress_controller.show_error("boom", top_up_url: "https://example.com/top-up")

      expect(progress_updates).to eq([
        ["chat_1", "card_1", {
          "zh" => "错误：boom\nhttps://example.com/top-up",
          "en" => "Error: boom\nhttps://example.com/top-up"
        }, :failed]
      ])
      expect(sent).to be_empty
    end

    it "clears a previous task before starting with status messages disabled" do
      progress_controller.start_task
      progress_controller.show_assistant_message("First result", files: [])
      @status_enabled = false

      expect(progress_controller.start_task).to be false
      progress_controller.show_assistant_message("Second result", files: [])

      expect(sent).to eq(["Second result"])
    end

    it "keeps standalone status messages for adapters without progress updates" do
      expect(controller.start_task).to be false
      expect(sent).to eq(["Thinking..."])
      expect(adapter).to have_received(:send_text).with("chat_1", "Thinking...", reply_to: nil)
    end

    it "translates the standalone Thinking status to the thread locale" do
      Thread.current[:lang] = "zh"

      expect(controller.start_task).to be false
      expect(sent).to eq(["思考中..."])
    end

    it "does not infer progress support from ordinary message editing" do
      allow(adapter).to receive(:supports_message_updates?).and_return(true)
      allow(adapter).to receive(:supports_progress_updates?).and_return(false)
      allow(adapter).to receive(:send_progress)
      allow(adapter).to receive(:update_progress)

      expect(controller.start_task).to be false

      expect(adapter).not_to have_received(:send_progress)
      expect(sent).to eq(["Thinking..."])
    end

    it "falls back to a standalone status when native card creation fails" do
      allow(progress_adapter).to receive(:send_progress).and_raise("scope missing")

      expect(progress_controller.start_task).to be false
      expect(sent).to eq(["Thinking..."])
    end

    it "sanitizes hidden reasoning before finalizing the progress card" do
      progress_controller.start_task

      progress_controller.show_assistant_message(
        "<think>private reasoning</think>\nVisible answer",
        files: []
      )

      expect(progress_updates).to eq([
        ["chat_1", "card_1", "Visible answer", :success]
      ])
      expect(sent).to be_empty
    end
  end

  describe "#buffer_line" do
    it "flushes buffered previews when process messages are enabled" do
      controller.buffer_line("create: a.rb")
      controller.buffer_line("$ ls")
      controller.flush_buffer
      expect(sent).to eq(["create: a.rb\n$ ls"])
    end

    it "drops previews when process messages are disabled" do
      @process_enabled = false
      controller.buffer_line("create: a.rb")
      controller.buffer_line("$ ls")
      controller.flush_buffer
      expect(sent).to be_empty
    end
  end

  describe "#show_assistant_message" do
    it "suppresses interim narration when process messages are disabled" do
      @process_enabled = false
      controller.show_assistant_message("checking auth...", files: [], interim: true)
      expect(sent).to be_empty
    end

    it "sends interim narration when process messages are enabled" do
      controller.show_assistant_message("checking auth...", files: [], interim: true)
      expect(sent).to eq(["checking auth..."])
    end

    it "flushes pending previews before interim narration" do
      controller.buffer_line("create: a.rb")
      controller.buffer_line("$ ls")
      controller.show_assistant_message("checking auth...", files: [], interim: true)
      expect(sent).to eq(["create: a.rb\n$ ls", "checking auth..."])
    end

    it "always sends the final reply regardless of process messages" do
      @process_enabled = false
      controller.show_assistant_message("done", files: [])
      expect(sent).to eq(["done"])
    end

    it "removes file links while keeping ordinary angle-bracket links" do
      controller.show_assistant_message(
        "看 [报告](file:///tmp/a/备份(旧).pdf) 和 [官网](<https://example.com>)", files: []
      )
      expect(sent.first).to eq("看  和 [官网](<https://example.com>)")
    end

    it "keeps angle-bracket links that are not files" do
      controller.show_assistant_message("[锚](<#top>) [文档](<docs/a.md>)", files: [])
      expect(sent.first).to eq("[锚](<#top>) [文档](<docs/a.md>)")
    end

    it "removes an angle-bracket file link in full" do
      controller.show_assistant_message("见 [备份(旧) 副本.pdf](<file:///tmp/a/备份(旧) 副本.pdf>)", files: [])
      expect(sent.first).to eq("见")
    end
  end

  describe "internal phase output" do
    it "drops chore subagent replies (memory update / skill evolution)" do
      %w[memory_update skill_evolution].each do |kind|
        pid = controller.phase_start(kind: kind)
        controller.show_assistant_message("This task doesn't warrant a new skill.", files: [])
        controller.phase_end(pid)
      end

      expect(sent).to be_empty
    end

    it "drops chore interim narration even when process messages are enabled" do
      pid = controller.phase_start(kind: "memory_update")
      controller.show_assistant_message("checking memory files", files: [], interim: true)
      controller.phase_end(pid)

      expect(sent).to be_empty
    end

    it "drops a subagent's final reply but keeps interim narration" do
      pid = controller.phase_start(kind: "subagent")
      controller.show_assistant_message("looking up the skill", files: [], interim: true)
      controller.show_assistant_message("skill answer", files: [])
      controller.phase_end(pid)

      expect(sent).to eq(["looking up the skill"])
    end

    it "drops fan-out subagent final replies" do
      pid = controller.phase_start(kind: "fanout_subagent", concurrent: true)
      controller.show_assistant_message("subtask done", files: [])
      controller.phase_end(pid)

      expect(sent).to be_empty
    end

    it "resumes sending once the phase closes" do
      pid = controller.phase_start(kind: "memory_update")
      controller.show_assistant_message("no memory change", files: [])
      controller.phase_end(pid)
      controller.show_assistant_message("the real answer", files: [])

      expect(sent).to eq(["the real answer"])
    end

    it "keeps the outer phase active across nested phases" do
      outer = controller.phase_start(kind: "subagent")
      inner = controller.phase_start(kind: "memory_update")
      controller.phase_end(inner)
      controller.show_assistant_message("subagent reply", files: [])
      controller.phase_end(outer)

      expect(sent).to be_empty
    end

    it "keeps background replies out of the chat through WebUIController phases" do
      web_ui = Clacky::Server::WebUIController.new("session-1", ->(_sid, _event) {})
      web_ui.subscribe_channel(controller)

      pid = web_ui.phase_start(kind: "memory_update")
      web_ui.show_assistant_message("无需更新记忆。", files: [])
      web_ui.phase_end(pid)

      web_ui.show_assistant_message("任务完成，结果如下。", files: [])
      expect(sent).to eq(["任务完成，结果如下。"])
    end
  end

  describe "#show_warning" do
    it "still sends warnings when status messages are disabled" do
      @status_enabled = false
      controller.show_warning("disk almost full")
      expect(sent).to eq(["Warning: disk almost full"])
    end
  end

  describe "#show_tool_call" do
    let(:ask_args) do
      {
        "questions" => [
          { "question" => "语言选中文还是英文?", "options" => %w[中文 English] },
          { "question" => "输出格式选 Markdown 还是纯文本?", "options" => %w[Markdown 纯文本] }
        ]
      }
    end

    it "renders ask_user questions as text so IM users can answer" do
      controller.show_tool_call("ask_user", ask_args)
      expect(sent.size).to eq(1)
      expect(sent.first).to include("语言选中文还是英文?", "1. 中文", "2. English")
      expect(sent.first).to include("输出格式选 Markdown 还是纯文本?", "1. Markdown")
    end

    it "sends ask_user even when process messages are disabled" do
      @process_enabled = false
      controller.show_tool_call("ask_user", ask_args)
      expect(sent.size).to eq(1)
      expect(sent.first).to include("语言选中文还是英文?")
    end

    it "accepts a JSON string payload" do
      controller.show_tool_call("ask_user", JSON.generate(ask_args))
      expect(sent.first).to include("语言选中文还是英文?")
    end

    it "renders the retired request_user_feedback name too" do
      controller.show_tool_call("request_user_feedback", ask_args)
      expect(sent.first).to include("语言选中文还是英文?")
    end

    it "flushes pending previews before the question" do
      controller.buffer_line("$ ls")
      controller.show_tool_call("ask_user", ask_args)
      expect(sent).to eq(["$ ls", sent.last])
      expect(sent.last).to include("语言选中文还是英文?")
    end

    it "stays silent when ask_user carries no usable question" do
      controller.show_tool_call("ask_user", { "questions" => [] })
      expect(sent).to be_empty
    end

    context "with an adapter that has interactive question cards" do
      let(:asked) { [] }
      let(:card_result) { { message_id: "om_card" } }
      let(:adapter) do
        rec = sent
        calls = asked
        double("card adapter").tap do |a|
          allow(a).to receive(:send_text) { |_chat_id, text, _opts| rec << text }
          allow(a).to receive(:send_questions) do |chat_id, questions, context:, reply_to:|
            calls << [chat_id, questions, context, reply_to]
            card_result
          end
        end
      end

      it "asks through the card instead of the markdown fallback" do
        controller.show_tool_call("ask_user", ask_args)

        expect(sent).to be_empty
        chat_id, questions, context, reply_to = asked.first
        expect(chat_id).to eq("chat_1")
        expect(reply_to).to eq("msg_1")
        expect(context).to eq("")
        expect(questions.map { |q| q[:question] }).to eq(["语言选中文还是英文?", "输出格式选 Markdown 还是纯文本?"])
      end

      it "falls back to text when the card cannot express the questions" do
        allow(adapter).to receive(:send_questions).and_return(nil)
        controller.show_tool_call("ask_user", ask_args)

        expect(sent.first).to include("语言选中文还是英文?", "1. 中文")
      end

      it "falls back to text when sending the card fails" do
        allow(adapter).to receive(:send_questions).and_raise(StandardError, "boom")
        controller.show_tool_call("ask_user", ask_args)

        expect(sent.first).to include("语言选中文还是英文?")
      end
    end

    it "still suppresses every other tool" do
      controller.show_tool_call("terminal", { "command" => "ls" })
      controller.show_tool_call("write", { "path" => "a.rb" })
      expect(sent).to be_empty
    end
  end

  describe "without a status_messages resolver" do
    it "defaults to not sending status messages" do
      controller = described_class.new(event, -> { adapter })
      controller.show_complete(iterations: 2, cost: nil, duration: nil, cost_source: nil)
      expect(sent).to eq([])
    end
  end

  describe "queued group cards" do
    let(:updates) { [] }
    let(:sends) { [] }
    let(:progress_adapter) do
      ups = updates
      sn = sends
      double("progress adapter").tap do |a|
        allow(a).to receive(:supports_progress_updates?).and_return(true)
        allow(a).to receive(:send_progress) do |chat_id, text, reply_to: nil, state: :running|
          sn << [chat_id, text, reply_to, state]
          { progress_id: "queued_#{sn.size}", message_id: "qm_#{sn.size}" }
        end
        allow(a).to receive(:update_progress) do |chat_id, progress_id, text, state:, content: nil, history: nil|
          ups << [chat_id, progress_id, text, state]
          true
        end
        allow(a).to receive(:send_text)
      end
    end
    let(:group_event) { event.merge(chat_type: :group, user_id: "ou_1") }
    let(:controller) do
      described_class.new(group_event, -> { progress_adapter }, -> { @status_enabled }, -> { @process_enabled }, -> { @cards_enabled })
    end

    it "sends a queued card and returns the context for the queued entry" do
      card = controller.prepare_queued_card(group_event)

      expect(sends).to eq([["chat_1", Clacky::I18n.translations("channel.progress.queued"), "msg_1", :queued]])
      expect(card).to eq(progress_id: "queued_1", chat_id: "chat_1", message_id: "msg_1", chat_type: :group, user_id: "ou_1")
    end

    it "returns nil when progress cards are disabled" do
      @cards_enabled = false
      expect(controller.prepare_queued_card(group_event)).to be_nil
      expect(sends).to be_empty
    end

    it "returns nil when sending the queued card fails" do
      allow(progress_adapter).to receive(:send_progress).and_raise(StandardError, "boom")
      expect(controller.prepare_queued_card(group_event)).to be_nil
    end

    it "adopts the queued card as the active progress card when the entry starts" do
      card = controller.prepare_queued_card(group_event)

      expect(controller.show_queued_input_started({}, channel_context: card)).to be true
      expect(updates).to eq([["chat_1", "queued_1", progress_text("thinking"), :thinking]])

      controller.show_assistant_message("Final answer", files: [])
      expect(updates.last).to eq(["chat_1", "queued_1", "Final answer", :success])
    end

    it "tracks several queued cards independently and adopts only the matching one" do
      first  = controller.prepare_queued_card(group_event.merge(user_id: "u1"))
      second = controller.prepare_queued_card(group_event.merge(user_id: "u2"))

      controller.show_queued_input_started({}, channel_context: second)
      expect(updates.last[1]).to eq("queued_2")

      updates.clear
      controller.show_queued_input_started({}, channel_context: first)
      expect(updates.last[1]).to eq("queued_1")
    end

    it "falls back to a fresh progress card when the queued card is unknown" do
      expect(controller.show_queued_input_started({}, channel_context: { progress_id: "missing" })).to be_truthy
      expect(sends.size).to eq(1)
      expect(sends.first[1]).to eq(progress_text("thinking"))
    end

    it "marks a discarded queued card as interrupted" do
      card = controller.prepare_queued_card(group_event)

      controller.discard_queued_card(card[:progress_id])

      expect(updates).to eq([["chat_1", "queued_1", progress_text("task_interrupted"), :interrupted]])
    end

    it "passes chat_type and the sender user_id to interactive question cards in group chats" do
      allow(progress_adapter).to receive(:respond_to?).and_return(true)
      allow(progress_adapter).to receive(:send_questions)
      questions = [{ question: "Pick one?", options: ["A", "B"] }]

      controller.send(:send_questions, questions, "")

      expect(progress_adapter).to have_received(:send_questions)
        .with("chat_1", questions, context: "", reply_to: "msg_1", chat_type: :group, user_id: "ou_1")
    end

    it "omits user_id when the sender is unknown" do
      allow(progress_adapter).to receive(:respond_to?).and_return(true)
      allow(progress_adapter).to receive(:send_questions)
      questions = [{ question: "Pick one?", options: ["A", "B"] }]
      unknown = described_class.new(event.merge(chat_type: :group), -> { progress_adapter }, -> { @status_enabled }, -> { @process_enabled }, -> { @cards_enabled })

      unknown.send(:send_questions, questions, "")

      expect(progress_adapter).to have_received(:send_questions)
        .with("chat_1", questions, context: "", reply_to: "msg_1", chat_type: :group)
    end

    it "restores the queued sender's user_id for question cards started from the queue" do
      allow(progress_adapter).to receive(:respond_to?).and_return(true)
      allow(progress_adapter).to receive(:send_questions)
      first  = controller.prepare_queued_card(group_event.merge(user_id: "u1"))
      second = controller.prepare_queued_card(group_event.merge(user_id: "u2"))
      questions = [{ question: "Pick one?", options: ["A", "B"] }]

      controller.show_queued_input_started({}, channel_context: second)
      controller.send(:send_questions, questions, "")

      expect(progress_adapter).to have_received(:send_questions)
        .with("chat_1", questions, context: "", reply_to: "msg_1", chat_type: :group, user_id: "u2")
    end
  end

  describe "#emit" do
    let(:options) do
      [
        { action: "退款需要多久到账？", reason: "答案里只说了受理时限" },
        { "action" => "  能退运费吗？  ", "reason" => "政策没覆盖" }
      ]
    end
    let(:card_adapter) do
      rec = sent
      double("card adapter").tap do |a|
        allow(a).to receive(:send_suggestions).and_return(message_id: "card_1")
        allow(a).to receive(:send_text) { |_chat_id, text, _opts| rec << text }
      end
    end

    it "sends a native suggestion card when the adapter supports it" do
      subject = described_class.new(event.merge(chat_type: :group, user_id: "ou_1"),
                                    -> { card_adapter }, -> { @status_enabled }, -> { @process_enabled })

      subject.emit("ext.advisor.recommendations", options: options)

      expect(card_adapter).to have_received(:send_suggestions).with(
        "chat_1",
        [{ action: "退款需要多久到账？", reason: "答案里只说了受理时限" },
         { action: "能退运费吗？", reason: "政策没覆盖" }],
        reply_to: "msg_1", chat_type: :group, user_id: "ou_1"
      )
      expect(sent).to be_empty
    end

    it "falls back to a plain-text list when the adapter has no suggestion cards" do
      controller.emit("ext.advisor.recommendations", options: options)

      expect(sent.size).to eq(1)
      expect(sent[0].lines.first.strip).to eq(Clacky::I18n.t("channel.advisor.title"))
      expect(sent[0]).to include("- 退款需要多久到账？ · 答案里只说了受理时限")
      expect(sent[0]).to include("- 能退运费吗？ · 政策没覆盖")
    end

    it "falls back to plain text when the card call returns nil" do
      allow(card_adapter).to receive(:send_suggestions).and_return(nil)
      subject = described_class.new(event, -> { card_adapter }, -> { @status_enabled }, -> { @process_enabled })

      subject.emit("ext.advisor.recommendations", options: options)

      expect(sent.size).to eq(1)
      expect(sent[0]).to include("- 退款需要多久到账？")
    end

    it "flushes buffered previews before the suggestions" do
      controller.buffer_line("create: a.rb")

      controller.emit("ext.advisor.recommendations", options: options)

      expect(sent.first).to eq("create: a.rb")
      expect(sent.size).to eq(2)
    end

    it "keeps at most three usable options" do
      many = (1..5).map { |i| { action: "Q#{i}", reason: "R#{i}" } }

      controller.emit("ext.advisor.recommendations", options: many)

      expect(sent[0]).to include("- Q3 · R3")
      expect(sent[0]).not_to include("Q4")
    end

    it "ignores other extension events" do
      controller.emit("ext.something.else", options: options)

      expect(sent).to be_empty
    end

    it "sends nothing when there is no usable option" do
      controller.emit("ext.advisor.recommendations", options: [])
      controller.emit("ext.advisor.recommendations", options: [{ action: "   " }, "junk", nil])
      controller.emit("ext.advisor.recommendations")

      expect(sent).to be_empty
    end
  end
end
