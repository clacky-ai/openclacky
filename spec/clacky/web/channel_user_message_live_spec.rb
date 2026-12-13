# frozen_string_literal: true

require "open3"

RSpec.describe "Web live channel user message rendering" do
  it "renders inbound IM channel messages immediately without duplicating optimistic WebUI bubbles" do
    script = File.expand_path("../../support/channel_user_message_live_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
