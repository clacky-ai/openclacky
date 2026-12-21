# frozen_string_literal: true
require "spec_helper"
require "clacky/server/http_server"

RSpec.describe Clacky::Server::HttpServer, "input behavior routing" do
  let(:config) { Clacky::AgentConfig.new }
  let(:registry) { Clacky::Server::SessionRegistry.new(agent_config: config) }
  let(:agent) { double("agent") }
  let(:server) do
    described_class.allocate.tap do |s|
      s.instance_variable_set(:@registry, registry)
      s.instance_variable_set(:@agent_config, config)
      s.instance_variable_set(:@ws_mutex, Mutex.new)
      s.instance_variable_set(:@ws_clients, {})
      s.instance_variable_set(:@all_ws_conns, [])
    end
  end
  before do
    registry.create(session_id: "s")
    registry.with_session("s") { |s| s[:agent] = agent; s[:status] = :running }
  end

  describe "permission switching" do
    let(:response) { WEBrick::HTTPResponse.new(WEBrick::Config::HTTP) }
    let(:request) { double("request", body: JSON.generate(permission_mode: "auto_approve")) }

    before do
      server.instance_variable_set(:@session_manager, double("manager", save: true))
      allow(server).to receive(:broadcast_session_update)
      allow(agent).to receive(:goal_active?).and_return(false)
    end

    it "changes and saves an idle session" do
      registry.with_session("s") { |s| s[:status] = :idle }
      expect(agent).to receive(:permission_mode=).with("auto_approve")
      expect(agent).to receive(:to_session_data).and_return({})
      server.send(:api_switch_session_permission_mode, "s", request, response)
      expect(response.status).to eq(200)
    end

    it "changes mode without interrupting a running task" do
      expect(agent).to receive(:permission_mode=).with("auto_approve")
      expect(agent).to receive(:to_session_data).and_return({})
      expect(server).not_to receive(:interrupt_session)
      server.send(:api_switch_session_permission_mode, "s", request, response)
      expect(response.status).to eq(200)
    end

    it "allows switching while a worker thread is alive" do
      registry.with_session("s") do |session|
        session[:status] = :idle
        session[:thread] = double("worker", alive?: true)
      end
      expect(agent).to receive(:permission_mode=).with("auto_approve")
      expect(agent).to receive(:to_session_data).and_return({})
      server.send(:api_switch_session_permission_mode, "s", request, response)
      expect(response.status).to eq(200)
    end

    it "allows switching during an active goal" do
      registry.with_session("s") { |session| session[:status] = :idle }
      allow(agent).to receive(:goal_active?).and_return(true)
      expect(agent).to receive(:permission_mode=).with("auto_approve")
      expect(agent).to receive(:to_session_data).and_return({})
      server.send(:api_switch_session_permission_mode, "s", request, response)
      expect(response.status).to eq(200)
    end

    it "rejects invalid modes" do
      allow(request).to receive(:body).and_return(JSON.generate(permission_mode: "unknown"))
      expect(agent).not_to receive(:permission_mode=)
      server.send(:api_switch_session_permission_mode, "s", request, response)
      expect(response.status).to eq(400)
    end
  end

  it "routes feedback with attachments through the normal path after intervention" do
    events = Queue.new
    ui = Clacky::Server::WebUIController.new("s", ->(_sid, event) { events << event })
    registry.with_session("s") { |session| session[:ui] = ui }
    config.input_behavior = "interrupt"
    worker = Thread.new do
      ui.request_feedback_with_countdown(seconds: 20)
      registry.with_session("s") { |session| session[:status] = :awaiting_feedback }
    end
    registry.with_session("s") { |session| session[:thread] = worker }
    started = Timeout.timeout(2) { events.pop }
    server.on_ws_message(double("connection"), JSON.generate(
      type: "feedback_intervene", session_id: "s", request_id: started[:request_id]
    ))
    files = [{ "name" => "answer.txt", "path" => "/tmp/answer.txt" }]
    references = [{ "type" => "file", "path" => "/tmp/context.txt" }]
    allow(agent).to receive(:history).and_return([{}])
    allow(agent).to receive(:parse_skill_command).and_return(found: false)
    allow(ui).to receive(:show_user_message)
    server.instance_variable_set(:@channel_manager, double(channel_ui_for_session: nil))
    expect(agent).not_to receive(:enqueue_input)
    expect(agent).to receive(:run).with("my answer", hash_including(
      files: files, reference_contexts: references))
    expect(server).not_to receive(:interrupt_session)
    allow(server).to receive(:run_agent_task).and_yield
    server.send(:handle_user_message, "s", "my answer", files, references: references)
    expect(worker).not_to be_alive
  ensure
    worker&.kill
    worker&.join
  end

  it "queues an opted-in message without interrupting or spawning another run" do
    expect(agent).to receive(:enqueue_input).with("extra", hash_including(files: [], reference_contexts: []))
    expect(server).not_to receive(:interrupt_session)
    expect(server).not_to receive(:run_agent_task)
    config.input_behavior = "steer"
    server.send(:handle_user_message, "s", "extra")
    expect(registry.get("s")[:status]).to eq(:running)
    expect(registry.current_epoch("s")).to eq(0)
  end

  it "uses the persisted default when the client omits a mode" do
    config.input_behavior = "steer"
    expect(agent).to receive(:enqueue_input)
    expect(server).not_to receive(:interrupt_session)
    server.send(:handle_user_message, "s", "extra")
  end

  it "queues normal messages by default as separate tasks" do
    expect(agent).to receive(:enqueue_input).with("next", hash_including(delivery: :queue))
    expect(server).not_to receive(:interrupt_session)
    expect(server).not_to receive(:run_agent_task)
    server.send(:handle_user_message, "s", "next")
  end

  it "passes the displayed task ID through the guidance action" do
    expect(agent).to receive(:steer_pending_input).with("p1", expected_task_id: 1).and_return(true)
    server.on_ws_message(double("connection"), JSON.generate(type: "steer_pending_input", session_id: "s", id: "p1", task_id: 1))
  end

  it "reports a stale guidance action without interrupting the task" do
    expect(agent).to receive(:steer_pending_input).with("p1", expected_task_id: 0).and_return(false)
    expect(server).to receive(:broadcast).with("s", hash_including(type: "input_queue_notice", key: "chat.input.guidanceRejected"))
    expect(server).not_to receive(:interrupt_session)
    server.on_ws_message(double("connection"), JSON.generate(type: "steer_pending_input", session_id: "s", id: "p1", task_id: 0))
  end

  it "routes the cancel-guidance action to the agent" do
    expect(agent).to receive(:unsteer_pending_input).with("p1").and_return(true)
    expect(server).not_to receive(:interrupt_session)
    server.on_ws_message(double("connection"), JSON.generate(type: "unsteer_pending_input", session_id: "s", id: "p1"))
  end

  it "stays silent when the cancelled entry was already consumed" do
    expect(agent).to receive(:unsteer_pending_input).with("p1").and_return(false)
    expect(server).not_to receive(:broadcast)
    server.on_ws_message(double("connection"), JSON.generate(type: "unsteer_pending_input", session_id: "s", id: "p1"))
  end

  describe "sending pending input immediately" do
    let(:entry) { { id: "p1", content: "extra", options: { files: [{ name: "a.pdf" }], reference_contexts: [{ type: "quote", text: "context" }] } } }

    it "interrupts and runs the original entry without changing the configured mode" do
      config.input_behavior = "steer"
      expect(agent).to receive(:remove_pending_input).with("p1", for_execution: true).ordered.and_return(entry)
      expect(server).to receive(:interrupt_session).with("s", reason: :replacement).ordered
      expect(agent).to receive(:run_pending_input).with(entry)
      expect(server).to receive(:run_agent_task).with("s", agent) { |&task| task.call; true }
      expect(agent).not_to receive(:enqueue_input)
      server.send(:send_pending_input, "s", "p1")
      expect(config.input_behavior).to eq("steer")
    end

    it "does not start a replacement until the previous worker has stopped" do
      worker = double("worker", join: nil)
      registry.with_session("s") { |session| session[:thread] = worker }
      expect(agent).to receive(:remove_pending_input).with("p1", for_execution: true).and_return(entry)
      expect(server).to receive(:interrupt_session).with("s", reason: :replacement)
      expect(server).to receive(:broadcast).with("s", hash_including(type: "input_queue_notice"))
      expect(server).not_to receive(:run_agent_task)
      expect(agent).to receive(:restore_pending_input).with(entry)
      server.send(:send_pending_input, "s", "p1")
    end

    it "does not interrupt when the message has already been consumed" do
      expect(agent).to receive(:remove_pending_input).with("p1", for_execution: true).and_return(nil)
      expect(server).not_to receive(:interrupt_session)
      expect(server).not_to receive(:run_agent_task)
      server.send(:send_pending_input, "s", "p1")
    end

    it "restores the message if starting the task is rejected" do
      registry.with_session("s") { |s| s[:status] = :idle }
      expect(agent).to receive(:remove_pending_input).with("p1", for_execution: true).and_return(entry)
      expect(server).not_to receive(:interrupt_session)
      expect(server).to receive(:run_agent_task).and_return(nil)
      expect(agent).to receive(:restore_pending_input).with(entry)
      server.send(:send_pending_input, "s", "p1")
    end
  end

  it "retains the explicitly configured interrupt path" do
    config.input_behavior = "interrupt"
    expect(server).to receive(:interrupt_session).with("s", reason: :replacement) { throw :interrupted }
    expect(agent).not_to receive(:enqueue_input)
    catch(:interrupted) { server.send(:handle_user_message, "s", "extra") }
  end
end

RSpec.describe Clacky::Server::HttpServer, "queued input during task finalization" do
  let(:config) { Clacky::AgentConfig.new(input_behavior: "steer") }
  let(:registry) { Clacky::Server::SessionRegistry.new(agent_config: config) }
  let(:pending) { { id: "message-1", content: "late guidance", options: {} } }
  let(:agent) { double("agent", to_session_data: {}, name: "s") }
  let(:server) do
    described_class.allocate.tap do |s|
      s.instance_variable_set(:@registry, registry)
      s.instance_variable_set(:@session_manager, double("sessions", save: nil))
    end
  end

  before do
    registry.create(session_id: "s")
    registry.with_session("s") { |s| s[:agent] = agent }
    allow(registry).to receive(:evict_excess_idle!)
    allow(server).to receive(:broadcast_session_update)
    allow(server).to receive(:broadcast_all)
    allow(server).to receive(:broadcast)
  end

  it "drains late guidance on the same worker before marking idle" do
    allow(agent).to receive(:take_pending_input).and_return(pending, nil)
    expect(agent).to receive(:run_pending_input).with(pending) do
      expect(registry.get("s")[:status]).to eq(:running)
      { status: :success }
    end
    server.send(:run_agent_task, "s", agent) { { status: :success } }
    expect(registry.get("s")[:thread].join(2)).not_to be_nil
    expect(registry.get("s")[:status]).to eq(:idle)
    expect(registry.current_epoch("s")).to eq(1)
  end

  [{ status: :success, awaiting_user_feedback: true },
   { status: :success, queue_paused: true },
   { status: :error }].each do |result|
    it "does not drain the queue for #{result.inspect}" do
      expect(agent).not_to receive(:take_pending_input)
      server.send(:run_agent_task, "s", agent) { result }
      expect(registry.get("s")[:thread].join(2)).not_to be_nil
      expect(registry.get("s")[:status]).to eq(result[:awaiting_user_feedback] ? :awaiting_feedback : :idle)
    end
  end

  [:user, :replacement].each do |reason|
    it "broadcasts the #{reason} interruption reason from the interrupted worker" do
      ready = Queue.new
      expect(agent).not_to receive(:take_pending_input)
      expect(server).to receive(:broadcast).with("s", hash_including(type: "interrupted", reason: reason))
      worker = server.send(:run_agent_task, "s", agent) do
        ready << true
        Queue.new.pop
      end
      ready.pop
      server.send(:interrupt_session, "s", reason: reason)
      expect(worker.join(2)).not_to be_nil
    ensure
      worker&.kill if worker&.alive?
    end
  end

  it "does not drain queued work after explicit interruption" do
    expect(agent).not_to receive(:take_pending_input)
    server.send(:run_agent_task, "s", agent) { raise Clacky::AgentInterrupted }
    expect(registry.get("s")[:thread].join(2)).not_to be_nil
    expect(registry.get("s")[:status]).to eq(:idle)
  end

  describe "channel-queued group messages" do
    let(:channel_entry) { { id: "c1", content: "group question", options: { source: :channel } } }
    let(:channel_entry2) { { id: "c2", content: "another group question", options: { source: :channel } } }

    before do
      allow(agent).to receive(:take_pending_input)
      allow(agent).to receive(:take_pending_channel_input)
    end

    it "keeps draining channel-queued messages after the task completes" do
      expect(agent).to receive(:take_pending_input).and_return(nil)
      expect(agent).to receive(:take_pending_channel_input).and_return(channel_entry, channel_entry2, nil)
      expect(agent).to receive(:run_pending_input).with(channel_entry).and_return({ status: :success })
      expect(agent).to receive(:run_pending_input).with(channel_entry2).and_return({ status: :success })
      allow(agent).to receive(:to_session_data).and_return({})

      server.send(:run_agent_task, "s", agent) { { status: :success } }

      expect(registry.get("s")[:thread].join(2)).not_to be_nil
      expect(registry.get("s")[:status]).to eq(:idle)
      expect(registry.get("s")[:error]).to be_nil
    end

    it "keeps draining channel-queued messages after a task error" do
      expect(agent).to receive(:take_pending_channel_input).and_return(channel_entry, nil)
      expect(agent).to receive(:run_pending_input).with(channel_entry).and_return({ status: :success })
      expect(agent).to receive(:record_error_event)
      allow(agent).to receive(:to_session_data).and_return({})

      server.send(:run_agent_task, "s", agent) { raise StandardError, "boom" }

      expect(registry.get("s")[:thread].join(2)).not_to be_nil
      expect(registry.get("s")[:status]).to eq(:idle)
      expect(registry.get("s")[:error]).to be_nil
    end

    it "skips task_finished bookkeeping when the task fails with nothing queued" do
      expect(agent).to receive(:take_pending_channel_input).and_return(nil)
      expect(agent).not_to receive(:take_pending_input)
      expect(agent).to receive(:record_error_event)
      expect(server).not_to receive(:broadcast_all)
      allow(agent).to receive(:to_session_data).and_return({})

      server.send(:run_agent_task, "s", agent) { raise StandardError, "boom" }

      expect(registry.get("s")[:thread].join(2)).not_to be_nil
      expect(registry.get("s")[:status]).to eq(:error)
    end

    it "keeps draining channel-queued messages after an explicit interruption" do
      expect(agent).to receive(:take_pending_channel_input).and_return(channel_entry, nil)
      expect(agent).to receive(:run_pending_input).with(channel_entry).and_return({ status: :success })
      allow(agent).to receive(:to_session_data).and_return({})

      server.send(:run_agent_task, "s", agent) { raise Clacky::AgentInterrupted }

      expect(registry.get("s")[:thread].join(2)).not_to be_nil
      expect(registry.get("s")[:status]).to eq(:idle)
    end

    it "broadcasts no interrupt when channel work took over after an interruption" do
      expect(agent).to receive(:take_pending_channel_input).and_return(channel_entry, nil)
      expect(agent).to receive(:run_pending_input).with(channel_entry).and_return({ status: :success })
      allow(agent).to receive(:to_session_data).and_return({})
      expect(server).not_to receive(:broadcast).with("s", hash_including(type: "interrupted"))

      server.send(:run_agent_task, "s", agent) { raise Clacky::AgentInterrupted }

      expect(registry.get("s")[:thread].join(2)).not_to be_nil
      expect(registry.get("s")[:status]).to eq(:idle)
    end

    it "drains channel-queued messages while awaiting user feedback, but not web-queued ones" do
      expect(agent).not_to receive(:take_pending_input)
      expect(agent).to receive(:take_pending_channel_input).and_return(channel_entry, nil)
      expect(agent).to receive(:run_pending_input).with(channel_entry)
        .and_return({ status: :success, awaiting_user_feedback: true })
      allow(agent).to receive(:to_session_data).and_return({})

      server.send(:run_agent_task, "s", agent) { { status: :success, awaiting_user_feedback: true } }

      expect(registry.get("s")[:thread].join(2)).not_to be_nil
      expect(registry.get("s")[:status]).to eq(:awaiting_feedback)
    end

    it "stays awaiting feedback when nothing is channel-queued" do
      expect(agent).to receive(:take_pending_channel_input).and_return(nil)
      expect(agent).not_to receive(:take_pending_input)

      server.send(:run_agent_task, "s", agent) { { status: :success, awaiting_user_feedback: true } }

      expect(registry.get("s")[:thread].join(2)).not_to be_nil
      expect(registry.get("s")[:status]).to eq(:awaiting_feedback)
    end

    it "still drains channel-queued messages after a queued task fails" do
      expect(agent).to receive(:take_pending_channel_input)
        .and_return(channel_entry, channel_entry2, nil)
      expect(agent).to receive(:run_pending_input).with(channel_entry).and_raise(StandardError, "queued failed")
      expect(agent).to receive(:run_pending_input).with(channel_entry2).and_return({ status: :success })
      expect(agent).to receive(:record_error_event)
      allow(agent).to receive(:to_session_data).and_return({})

      server.send(:run_agent_task, "s", agent) { { status: :success } }

      expect(registry.get("s")[:thread].join(2)).not_to be_nil
      expect(registry.get("s")[:status]).to eq(:idle)
      expect(registry.get("s")[:error]).to be_nil
    end
  end
end

RSpec.describe Clacky::Server::HttpServer, "task queue integration" do
  it "finishes each task and its hooks before running the next queued task" do
    config = Clacky::AgentConfig.new(memory_update_enabled: false, skill_evolution: { enabled: false })
    agent = Clacky::Agent.new(double("client", current_model: nil), config, working_dir: Dir.pwd,
                              ui: nil, profile: "coding", session_id: Clacky::SessionManager.generate_id, source: :manual)
    registry = Clacky::Server::SessionRegistry.new(agent_config: config)
    registry.create(session_id: "s")
    registry.with_session("s") { |session| session[:agent] = agent }
    server = described_class.allocate
    server.instance_variable_set(:@registry, registry)
    server.instance_variable_set(:@agent_config, config)
    server.instance_variable_set(:@session_manager, double("sessions", save: nil))
    allow(registry).to receive(:evict_excess_idle!)
    allow(server).to receive(:broadcast_session_update)
    allow(server).to receive(:broadcast_all)
    allow(server).to receive(:broadcast)
    allow(agent).to receive(:run_skill_evolution_hooks)
    events = []
    allow(agent).to receive(:think) do
      input = agent.history.to_a.reverse.find { |message| message[:role] == "user" && !message[:system_injected] }[:content]
      events << input
      if input == "A"
        server.handle_user_message("s", "B")
        server.handle_user_message("s", "C")
      end
      { content: "done", tool_calls: [] }
    end
    allow(agent).to receive(:run_memory_update_subagent) { events << "cleanup" }
    worker = server.send(:run_agent_task, "s", agent) { agent.run("A") }
    expect(worker.join(3)).not_to be_nil
    expect(events).to eq(["A", "cleanup", "B", "cleanup", "C", "cleanup"])
    expect(agent.total_tasks).to eq(3)
    expect(agent.pending_inputs).to be_empty
    expect(registry.get("s")[:status]).to eq(:idle)
  ensure
    worker&.kill if worker&.alive?
  end
end
