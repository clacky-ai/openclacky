# frozen_string_literal: true

require "open3"

RSpec.describe "Web new-session default directory" do
  it "prefills from the server default working directory" do
    script = File.expand_path("../../support/new_session_default_dir_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
