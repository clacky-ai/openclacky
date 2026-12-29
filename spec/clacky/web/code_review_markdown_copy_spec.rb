# frozen_string_literal: true

require "open3"

RSpec.describe "Code review markdown code blocks" do
  it "renders the code block container and copies code from the panel" do
    script = File.expand_path("../../support/code_review_markdown_copy_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
