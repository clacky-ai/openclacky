# frozen_string_literal: true

require "json"
require "open3"

# The floating quote pill is position:fixed, so a `left` that is already set
# makes the browser shrink it to the space remaining to its right. Measuring
# before the new anchor was applied meant a pill that last sat near the right
# edge came back wrapped ("引用" stacked on two lines) with a width it never
# had. The measurement must therefore run with `left` parked at 0.
RSpec.describe "Quote pill measurement" do
  js_path  = File.expand_path("../../../lib/clacky/web/components/quote-select.js", __dir__)
  css_path = File.expand_path("../../../lib/clacky/web/app.css", __dir__)
  source   = File.read(js_path)
  css      = File.read(css_path)

  let(:node) { `command -v node 2>/dev/null`.strip }

  let(:harness) do
    <<~'JS'
      var vm = require("vm");

      var measured = [];

      function makeBar() {
        var style = { left: "1400px" };   // the previous anchor, near the right edge
        return {
          style: style,
          classList: { add: function () {}, remove: function () {} },
          querySelector: function (sel) {
            if (String(sel).indexOf("side-chat") !== -1) return { hidden: false };
            return { span: { textContent: "" } };
          },
          getBoundingClientRect: function () {
            // Reproduce shrink-to-fit: a stale large `left` squeezes the pill.
            var left = parseFloat(style.left) || 0;
            var room = 1512 - left;
            var width = room >= 203 ? 203 : Math.max(room, 112);
            measured.push({ left: style.left, width: width });
            return { width: width, height: width > 150 ? 30 : 156 };
          },
        };
      }

      var bar = makeBar();

      var tail = "\n  return {\n    init, dismiss, hasActiveSelection";
      var head = process.env.QUOTE_JS.slice(0, process.env.QUOTE_JS.indexOf(tail));

      var sandbox = {
        window: { innerWidth: 1512 },
        I18n: { lang: function () { return "zh"; }, t: function (k) { return k; } },
      };
      vm.createContext(sandbox);
      vm.runInContext(
        head + '\n  globalThis.probe = { show: _show, setBar: function (b) { _bar = b; } };\n})();',
        sandbox
      );

      sandbox.probe.setBar(bar);
      sandbox.probe.show({ top: 300, bottom: 320, left: 400, width: 100, height: 20 });

      process.stdout.write(JSON.stringify({
        measured: measured,
        finalLeft: bar.style.left,
        finalTop: bar.style.top,
      }));
    JS
  end

  let(:result) do
    skip "node is not installed" if node.empty?
    out, err, status = Open3.capture3({ "QUOTE_JS" => source }, node, "-e", harness)
    expect(status.success?).to be(true), err
    JSON.parse(out)
  end

  it "measures the pill at its natural width, not the space left of the old anchor" do
    expect(result["measured"].length).to eq(1)
    expect(result["measured"].first["left"]).to eq("0px")
    expect(result["measured"].first["width"]).to eq(203)
  end

  it "then places the pill on the selection centre" do
    expect(result["finalLeft"]).to eq("450px")
  end

  it "keeps the labels on one line even when the pill is squeezed" do
    block = css[/^\.quote-select-btn \{(.*?)^\}/m, 1]
    expect(block).to include("white-space: nowrap;")
  end
end
