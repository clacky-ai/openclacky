# frozen_string_literal: true

require "open3"

RSpec.describe "Web assistant message action bar" do
  it "renders the timestamp and copy button below the assistant bubble" do
    script = File.expand_path("../../support/assistant_message_actions_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
