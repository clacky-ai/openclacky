# frozen_string_literal: true

require "json"
require "open3"

# A document fenced with ```markdown that samples its own ```html code used to
# end at the sample's closing fence, because CommonMark closes a block at the
# first bare run of at least the opener's length. The renderer now lengthens the
# outer fence before marked sees the text, so the sample stays literal (C-5903).
RSpec.describe "Nested code fences in the web chat renderer" do
  root     = File.expand_path("../../..", __dir__)
  web      = File.join(root, "lib/clacky/web")
  js_path  = File.join(web, "sessions.js")
  marked   = File.join(web, "vendor/marked/marked.min.js")
  sessions = File.read(js_path)

  it "widens the outer fence before marked parses the text" do
    call = sessions.index("_widenNestedFences(prepared)")

    expect(call).not_to be_nil
    expect(call).to be < sessions.index("marked.parse(prepared")
  end

  describe "rendering behavior" do
    document = <<~'MD'
      ```markdown
      variable and each view passed it back through an explicit value: option.

      ```html
      <input type="password" name="password" value="mypassword">
      ```

      Three flows were affected, all introduced together in PR #82:

      - `sessions#create` — wrong password on sign-in
      - `identity/password_resets#update` — mismatched confirmation
      ```
    MD

    let(:node) { `command -v node 2>/dev/null`.strip }

    # Runs the renderer's fence widener out of sessions.js, then hands the result
    # to the bundled marked so the assertions describe rendered output rather
    # than a string diff.
    let(:harness) do
      <<~'JS'
        var fs = require("fs");
        var vm = require("vm");

        var source = fs.readFileSync(process.env.SESSIONS_JS, "utf8");
        function slice(from, to) {
          var start = source.indexOf(from);
          if (start < 0) throw new Error("missing " + from);
          var end = source.indexOf(to, start);
          if (end < 0) throw new Error("missing end of " + from);
          return source.slice(start, end + to.length);
        }

        var ctx = vm.createContext({});
        vm.runInContext(
          slice("const _FENCE_LINE =", 'return out.join("\\n");\n  }') +
            "\nthis.widen = _widenNestedFences;",
          ctx
        );

        var marked = require(process.env.MARKED_JS);
        var texts = JSON.parse(fs.readFileSync(0, "utf8"));
        process.stdout.write(JSON.stringify(texts.map(function (text) {
          var widened = ctx.widen(text);
          return {
            widened: widened,
            blocks: marked.lexer(widened).filter(function (t) { return t.type === "code"; })
              .map(function (t) { return { lang: t.lang, text: t.text }; })
          };
        })));
      JS
    end

    def render(node, harness, js_path, marked, texts)
      skip "node is not installed" if node.empty?

      out, err, status = Open3.capture3(
        { "SESSIONS_JS" => js_path, "MARKED_JS" => marked },
        node, "-e", harness, stdin_data: JSON.generate(texts)
      )
      expect(status.success?).to be(true), err
      JSON.parse(out)
    end

    def render_one(node, harness, js_path, marked, text)
      render(node, harness, js_path, marked, [text]).first
    end

    it "keeps a fenced document with an embedded sample in one block" do
      result = render_one(node, harness, js_path, marked, document)

      expect(result["blocks"].length).to eq(1)
      expect(result["blocks"].first["lang"]).to eq("markdown")
      expect(result["blocks"].first["text"]).to include("```html")
      expect(result["blocks"].first["text"]).to include("Three flows were affected")
      expect(result["blocks"].first["text"]).to include("mismatched confirmation")
    end

    it "widens only the outer fence and leaves the sample's fence as written" do
      result = render_one(node, harness, js_path, marked, document)
      lines  = result["widened"].split("\n")

      expect(lines.first).to eq("````markdown")
      expect(lines.last).to eq("````")
      expect(lines).to include("```html")
    end

    it "leaves text that has nothing to widen untouched" do
      untouched = [
        "```js\nconst a = 1;\n```\n",
        "```js\na\n```\n\ntext\n\n```py\nb\n```\n",
        "````markdown\n```js\nx\n```\n````\n",
        "~~~markdown\n```js\nx\n```\n~~~\n",
        "see ```code``` here\n",
        "just text\n"
      ]

      render(node, harness, js_path, marked, untouched).zip(untouched).each do |result, text|
        expect(result["widened"]).to eq(text)
      end
    end

    it "widens past an inner fence that is already longer" do
      result = render_one(node, harness, js_path, marked, "```markdown\n````md\n```html\nx\n```\n````\n```\n")
      lines  = result["widened"].split("\n")

      expect(lines.first).to eq("`````markdown")
      expect(lines.last).to eq("`````")
      expect(lines[1]).to eq("````md")
      expect(result["blocks"].length).to eq(1)
    end

    # Lengthening the inner fences too would make the sample's closer as long as
    # the outer fence, which would then end the document early (C-5903).
    it "leaves deeper fences alone when they are as long as the outer one" do
      result = render_one(node, harness, js_path, marked, "```markdown\n```md\n```html\nx\n```\n```\n```\n")
      lines  = result["widened"].split("\n")

      expect(lines.first).to eq("````markdown")
      expect(lines[1]).to eq("```md")
      expect(lines[2]).to eq("```html")
      expect(lines.last).to eq("````")
      expect(result["blocks"].length).to eq(1)
    end

    it "does not touch a fence of the other kind around the document" do
      result = render_one(node, harness, js_path, marked, "~~~markdown\n```html\nx\n```\n~~~\n")

      expect(result["widened"]).to eq("~~~markdown\n```html\nx\n```\n~~~\n")
      expect(result["blocks"].length).to eq(1)
    end

    it "widens tilde fences too" do
      result = render_one(node, harness, js_path, marked, "~~~markdown\n~~~html\nx\n~~~\n~~~\n")

      expect(result["widened"].split("\n").first).to eq("~~~~markdown")
      expect(result["blocks"].length).to eq(1)
    end

    it "keeps the indentation of a promoted fence" do
      result = render_one(node, harness, js_path, marked, "  ```markdown\n  ```html\n  <b>x</b>\n  ```\n  ```\n")
      lines  = result["widened"].split("\n")

      expect(lines[0]).to eq("  ````markdown")
      expect(lines[3]).to eq("  ```")
      expect(lines[4]).to eq("  ````")
    end

    it "keeps a streamed document open until its closing fence arrives" do
      result = render_one(node, harness, js_path, marked, "```markdown\ntext\n\n```html\n<input>\n")

      expect(result["widened"].split("\n").first).to eq("````markdown")
      expect(result["widened"].split("\n")).not_to include("````")
    end
  end
end
