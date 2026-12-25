# frozen_string_literal: true

require "open3"

RSpec.describe "Web message timestamp formatting" do
  let(:root) { File.expand_path("../../..", __dir__) }
  let(:i18n) { File.read(File.join(root, "lib/clacky/web/i18n.js")) }
  let(:sessions) { File.read(File.join(root, "lib/clacky/web/sessions.js")) }

  it "formats timestamps in the active language and refreshes them on language switch" do
    script = File.expand_path("../../support/message_time_format_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end

  it "ships the message date templates in both languages" do
    %w[time.monthDay time.yearMonthDay].each do |key|
      expect(i18n.scan(%("#{key}":)).size).to eq(2),
        "#{key} must exist in en and zh"
    end
  end

  it "builds message dates from i18n instead of hardcoded Chinese units" do
    expect(sessions).to include('I18n.t("time.monthDay"')
    expect(sessions).to include('I18n.t("time.yearMonthDay"')
    expect(sessions).not_to include("月")
    expect(sessions).not_to include("年")
  end

  it "refreshes rendered message timestamps when the language changes" do
    expect(sessions).to include("function _refreshMsgTimes()")
    expect(sessions).to include('span.dataset.ts  = String(d.getTime())')
    expect(sessions).to include("_refreshMsgTimes();")
  end
end
