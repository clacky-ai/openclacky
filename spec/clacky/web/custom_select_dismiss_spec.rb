# frozen_string_literal: true

require "open3"

# A portalled dropdown is a child of <body>, not of the dialog that owns it, so
# removing the dialog leaves the open panel floating over the page forever.
RSpec.describe "Custom select dismissal" do
  let(:component) { File.read(File.expand_path("../../../lib/clacky/web/components/custom-select.js", __dir__)) }

  it "closes the panel before forgetting an instance whose trigger is gone" do
    expect(component).to match(/inst\.close\(\);\n        if \(!inst\._trigger\.isConnected\) instances\.splice\(i, 1\);/)
    expect(component).to include("function closeAll()", "closeAll: closeAll")
  end

  it "closes every panel on Escape, which never fires a click" do
    expect(component).to match(/addEventListener\("keydown", \(e\) => \{\n      if \(e\.key === "Escape"\) closeAll\(\);/)
  end

  it "drops the open panel when its owner disappears" do
    script = File.expand_path("../../support/custom_select_dismiss_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
