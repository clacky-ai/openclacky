# frozen_string_literal: true

require "open3"

RSpec.describe "Web CodeMirror on-demand loading" do
  it "fetches CodeMirror only when an editor is opened" do
    script = File.expand_path("../../support/code_editor_lazy_load_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end

  it "does not reference the CodeMirror bundle from index.html" do
    html = File.read(File.expand_path("../../../lib/clacky/web/index.html", __dir__))
    expect(html).not_to include("/vendor/codemirror/codemirror.min.js")
    expect(html).to include("/components/code-editor.js")
  end
end
