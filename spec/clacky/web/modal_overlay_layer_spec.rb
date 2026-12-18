# frozen_string_literal: true

RSpec.describe "Web shared modal layering" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:styles)  { File.read(File.join(web_dir, "app.css")) }
  let(:kb_view) { File.read(File.expand_path("../../../lib/clacky/default_extensions/knowledge/panels/kb/view.js", __dir__)) }

  def z_index(source, selector)
    block = source[/#{Regexp.escape(selector)}\s*\{[^}]*\}/]
    expect(block).not_to be_nil, "missing #{selector} rule"
    block[/z-index:\s*(\d+)/, 1].to_i
  end

  it "stacks the confirm box above extension panel dialogs and below toasts" do
    modal_z  = z_index(styles, "#modal-overlay")
    kb_z     = z_index(kb_view, ".kb-overlay")
    editor_z = z_index(styles, "#code-editor-overlay")
    toast_z  = z_index(styles, ".toast-stack")

    expect(modal_z).to be > kb_z
    expect(modal_z).to be > editor_z
    expect(modal_z).to be < toast_z
  end
end
