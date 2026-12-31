# frozen_string_literal: true

require "open3"

RSpec.describe "Web advisor suggestion card" do
  it "renders at the tail of the message stream and follows stream mutations" do
    script = File.expand_path("../../support/advisor_card_stream_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
