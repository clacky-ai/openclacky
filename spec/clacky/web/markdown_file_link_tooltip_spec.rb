# frozen_string_literal: true

require "open3"

RSpec.describe "Markdown file link tooltip" do
  it "shows the decoded file path in data-tooltip on file:// links" do
    script = File.expand_path("../../support/markdown_file_link_tooltip_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
