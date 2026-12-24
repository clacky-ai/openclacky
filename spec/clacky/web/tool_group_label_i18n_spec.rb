# frozen_string_literal: true

require "open3"

RSpec.describe "Tool group header i18n" do
  it "translates the label when the group is built, not only at boot" do
    script = File.expand_path("../../support/tool_group_label_i18n_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
