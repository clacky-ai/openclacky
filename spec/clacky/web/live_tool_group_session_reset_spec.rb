# frozen_string_literal: true

require "open3"

RSpec.describe "Web live tool group reset across session switches" do
  it "resets live pointers and ignores detached tool groups" do
    script = File.expand_path("../../support/live_tool_group_session_reset_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
