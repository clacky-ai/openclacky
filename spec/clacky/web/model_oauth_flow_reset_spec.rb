# frozen_string_literal: true

require "open3"

RSpec.describe "Web model modal: OAuth device flow reset" do
  let(:script) { File.expand_path("../../support/model_oauth_flow_reset_test.js", __dir__) }

  it "drops a pending flow when the provider changes or the modal closes" do
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
