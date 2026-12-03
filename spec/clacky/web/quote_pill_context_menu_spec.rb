# frozen_string_literal: true

require "json"
require "open3"

# A right click in the side panel hid the floating quote pill on mousedown and
# then brought it back 60ms later, because the release revalidated the selection
# wherever it happened. One right click was one blink; a run of them flickered
# (C-5904). Only a primary-button release inside a message pane may revalidate.
RSpec.describe "Quote pill during side panel context menus" do
  js_path = File.expand_path("../../../lib/clacky/web/components/quote-select.js", __dir__)
  source  = File.read(js_path)

  let(:node) { `command -v node 2>/dev/null`.strip }

  # The module is one IIFE of definitions, so it can be evaluated without a DOM.
  # Stop before its return statement and expose the handlers under test plus the
  # two pieces of state they read.
  let(:harness) do
    <<~'JS'
      var vm = require("vm");

      var timers = [];
      var timers_cleared = 0;

      class Element {
        constructor(inPane) { this.inPane = inPane; }
        closest() { return this.inPane ? {} : null; }
      }

      var sandbox = {
        Element: Element,
        setTimeout: function (fn, ms) { timers.push(ms); return timers.length; },
        clearTimeout: function () { timers_cleared++; },
        cancelAnimationFrame: function () {},
      };
      vm.createContext(sandbox);

      var tail = "\n  return {\n    init, dismiss, hasActiveSelection";
      var head = process.env.QUOTE_JS.slice(0, process.env.QUOTE_JS.indexOf(tail));

      vm.runInContext(
        head +
          '\n  globalThis.probe = {\n' +
          "    onMouseUp: _onMouseUp,\n" +
          "    onMouseDown: _onDocMouseDown,\n" +
          "    hasSelection: function () { return _snap !== null; },\n" +
          "    setSnapshot: function (v) { _snap = v; },\n" +
          "    setBar: function (b) { _bar = b; },\n" +
          "  };\n" +
          "})();",
        sandbox
      );

      var probe = sandbox.probe;
      var bar = { contains: function () { return false; }, classList: { remove: function () {} } };
      var inPane = new sandbox.Element(true);
      var outside = new sandbox.Element(false);

      function run(steps) {
        probe.setBar(bar);
        probe.setSnapshot({ text: "quoted" });
        timers.length = 0;
        steps.forEach(function (step) {
          if (step[0] === "down") probe.onMouseDown({ button: step[1], target: step[2] });
          if (step[0] === "up") probe.onMouseUp({ button: step[1], target: step[2] });
          if (step[0] === "touch") probe.onMouseUp({ target: step[1] });
        });
        return { timers: timers.slice(), selection: probe.hasSelection() };
      }

      var cases = {
        right_in_panel: [["down", 2, outside], ["up", 2, outside]],
        right_in_message: [["up", 2, inPane]],
        left_in_message: [["up", 0, inPane]],
        left_outside: [["down", 0, outside], ["up", 0, outside]],
        touch_in_message: [["touch", inPane]],
        non_element_target: [["up", 0, {}]],
      };

      var out = {};
      Object.keys(cases).forEach(function (name) {
        out[name] = run(cases[name]);
      });
      process.stdout.write(JSON.stringify(out));
    JS
  end

  def run_cases(node, harness, js_path, source)
    skip "node is not installed" if node.empty?

    out, err, status = Open3.capture3(
      { "QUOTE_JS" => source }, node, "-e", harness
    )
    expect(status.success?).to be(true), err
    JSON.parse(out)
  end

  let(:states) { run_cases(node, harness, js_path, source) }

  it "stays dismissed after a right click in the side panel" do
    expect(states["right_in_panel"]["selection"]).to be(false)
    expect(states["right_in_panel"]["timers"]).to be_empty
  end

  it "ignores a right-button release even inside a message" do
    expect(states["right_in_message"]["timers"]).to be_empty
  end

  it "revalidates a primary release inside a message pane" do
    expect(states["left_in_message"]["timers"]).to eq([60])
  end

  it "ignores a primary release outside every message pane" do
    expect(states["left_outside"]["timers"]).to be_empty
  end

  it "still revalidates a touch release, which carries no button" do
    expect(states["touch_in_message"]["timers"]).to eq([60])
  end

  it "does not trip over a release whose target is not an element" do
    expect(states["non_element_target"]["timers"]).to be_empty
  end
end
