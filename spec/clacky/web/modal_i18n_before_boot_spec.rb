# frozen_string_literal: true

require "open3"

RSpec.describe "Web modals translate their buttons before boot applies i18n" do
  let(:script) { File.expand_path("../../support/modal_i18n_before_boot_test.js", __dir__) }

  it "translates Cancel/OK in prompt and rename dialogs opened before applyAll()" do
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
