# frozen_string_literal: true

require "clacky/ui2/ui_controller"
require "clacky/ui2/progress_handle"
require "clacky/ui2/view_renderer"

# A single (non-fanout) subagent shares the parent's terminal. Its closing
# reply used to print in full right before the parent's own answer, so the
# user saw the same content twice — looked like the subagent's output was
# leaking. The CLI now drops that closing reply and keeps the phase banner,
# the subagent's progress chatter and its tool activity.
RSpec.describe Clacky::UI2::UIController, "subagent phase output" do
  class SubagentFakeLayout
    def initialize
      @entries = {}
      @order = []
      @next_id = 0
    end

    def append_output(content)
      @next_id += 1
      @entries[@next_id] = content
      @order << @next_id
      @next_id
    end

    def update_entry(id, content)
      @entries[id] = content if @entries.key?(id)
    end

    def remove_entry(id)
      @entries.delete(id)
      @order.delete(id)
    end

    def render_input; end
    def hide_todos; end

    def visible
      @order.map { |id| @entries[id] }.compact
    end

    def text
      visible.join("\n")
    end
  end

  def build_controller(verbose: false)
    layout = SubagentFakeLayout.new
    ctrl = Clacky::UI2::UIController.allocate
    ctrl.instance_variable_set(:@layout, layout)
    ctrl.instance_variable_set(:@renderer, Clacky::UI2::ViewRenderer.new)
    ctrl.instance_variable_set(:@progress_mutex, Mutex.new)
    ctrl.instance_variable_set(:@progress_stack, [])
    ctrl.instance_variable_set(:@config, Struct.new(:verbose).new(verbose))
    ctrl.instance_variable_set(:@stdout_lines, [])
    ctrl.define_singleton_method(:update_sessionbar) { |**| }
    ctrl.define_singleton_method(:update_entry) { |id, c| @layout.update_entry(id, c) }
    ctrl.define_singleton_method(:remove_entry) { |id| @layout.remove_entry(id) }
    [ctrl, layout]
  end

  after do
    Thread.current[:clacky_phase_id] = nil
    Thread.current[:clacky_phase_label] = nil
    Thread.current[:clacky_subagent_phase_depth] = nil
  end

  it "drops the subagent's closing reply but keeps banner, chatter and tool activity" do
    ctrl, layout = build_controller
    pid = ctrl.phase_start(kind: "subagent", label: "code-explorer · gpt-6.1")
    ctrl.show_tool_call("read", { "path" => "lib/clacky/agent.rb" })
    ctrl.show_assistant_message("let me check the agent loop", files: nil, interim: true)
    ctrl.show_assistant_message("## SUBAGENT FINAL ANSWER", files: nil)
    ctrl.phase_end(pid)

    expect(layout.text).to include("code-explorer · gpt-6.1")
    expect(layout.text).to include("let me check the agent loop")
    expect(layout.text).to include("read")
    expect(layout.text).not_to include("SUBAGENT FINAL ANSWER")
  end

  it "prints the parent's answer once the subagent phase closes" do
    ctrl, layout = build_controller
    pid = ctrl.phase_start(kind: "subagent", label: "code-explorer")
    ctrl.show_assistant_message("subagent answer", files: nil)
    ctrl.phase_end(pid)
    ctrl.show_assistant_message("PARENT ANSWER", files: nil)

    expect(layout.text).to include("PARENT ANSWER")
  end

  it "keeps the full reply in verbose mode" do
    ctrl, layout = build_controller(verbose: true)
    pid = ctrl.phase_start(kind: "subagent", label: "code-explorer")
    ctrl.show_assistant_message("SUBAGENT FINAL ANSWER", files: nil)
    ctrl.phase_end(pid)

    expect(layout.text).to include("SUBAGENT FINAL ANSWER")
  end

  it "keeps suppressing after a nested phase closes inside the subagent" do
    ctrl, layout = build_controller
    outer = ctrl.phase_start(kind: "subagent", label: "outer")
    inner = ctrl.phase_start(kind: "subagent", label: "inner")
    ctrl.phase_end(inner)
    ctrl.show_assistant_message("OUTER FINAL ANSWER", files: nil)
    ctrl.phase_end(outer)

    expect(layout.text).not_to include("OUTER FINAL ANSWER")
  end
end
