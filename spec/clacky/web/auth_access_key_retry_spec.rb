# frozen_string_literal: true

require "open3"

RSpec.describe "Access key prompt" do
  it "explains rejections and never boots the app while locked out" do
    script = File.expand_path("../../support/auth_access_key_retry_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
