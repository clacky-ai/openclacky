# frozen_string_literal: true

require "open3"

RSpec.describe "Web media test i18n" do
  it "translates media test result codes and interpolates params" do
    script = File.expand_path("../../support/media_test_i18n_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
