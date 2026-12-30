# frozen_string_literal: true

require "open3"

RSpec.describe "Code review panel scroll position" do
  it "keeps the scroll offset when the same view is redrawn" do
    script = File.expand_path("../../support/code_review_scroll_preserve_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
