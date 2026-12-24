# frozen_string_literal: true

require "open3"

RSpec.describe "Web sidebar responsive auto-collapse" do
  it "auto-collapses on narrow viewports and restores the desktop state" do
    script = File.expand_path("../../support/sidebar_responsive_collapse_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
