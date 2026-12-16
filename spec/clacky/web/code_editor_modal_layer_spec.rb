# frozen_string_literal: true

require "open3"

RSpec.describe "Web CodeEditor modal layering" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:styles)  { File.read(File.join(web_dir, "app.css")) }
  let(:kb_view) { File.read(File.expand_path("../../../lib/clacky/default_extensions/knowledge/panels/kb/view.js", __dir__)) }

  def z_index(source, selector)
    block = source[/#{Regexp.escape(selector)}\s*\{[^}]*\}/]
    expect(block).not_to be_nil, "missing #{selector} rule"
    block[/z-index:\s*(\d+)/, 1].to_i
  end

  it "stacks the editor above extension panel dialogs and below toasts" do
    editor_z = z_index(styles, "#code-editor-overlay")
    kb_z     = z_index(kb_view, ".kb-overlay")
    toast_z  = z_index(styles, ".toast-stack")

    expect(editor_z).to be > kb_z
    expect(editor_z).to be < toast_z
  end

  it "closes on Escape without leaking the keydown to a dialog behind it" do
    script = File.expand_path("../../support/code_editor_escape_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
