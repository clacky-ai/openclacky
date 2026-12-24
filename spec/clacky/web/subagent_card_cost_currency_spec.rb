# frozen_string_literal: true

require "open3"

RSpec.describe "Replayed subagent card cost currency" do
  it "formats the subagent cost in the selected currency" do
    script = File.expand_path("../../support/subagent_card_cost_currency_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
