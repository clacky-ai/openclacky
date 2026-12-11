# frozen_string_literal: true

require "open3"

RSpec.describe "Web onboarding: subscription login" do
  let(:script) { File.expand_path("../../support/onboard_subscription_login_test.js", __dir__) }

  it "lets a subscriber link an account on the first-run setup screen" do
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
