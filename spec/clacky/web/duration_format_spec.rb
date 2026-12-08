# frozen_string_literal: true

require "open3"

RSpec.describe "Web duration formatting" do
  let(:root) { File.expand_path("../../..", __dir__) }
  let(:utils) { File.read(File.join(root, "lib/clacky/web/utils.js")) }
  let(:i18n) { File.read(File.join(root, "lib/clacky/web/i18n.js")) }
  let(:sessions) { File.read(File.join(root, "lib/clacky/web/sessions.js")) }
  let(:tasks_view) { File.read(File.join(root, "lib/clacky/web/features/tasks/view.js")) }

  it "switches units at a minute and an hour in both languages" do
    script = File.expand_path("../../support/duration_format_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end

  it "ships one shared formatter instead of per-call site string building" do
    expect(utils).to include("const Duration = (() => {")
    expect(utils).to include("return { format: format };")
    expect(tasks_view).not_to include("`${m}m ${s}s`"), "the tasks page must reuse the shared formatter"
    expect(tasks_view).to include("Duration.format(secs, { decimals: 0 })")
  end

  it "renders the done summary and the live progress line through it" do
    expect(sessions).to include('I18n.t("chat.done.duration", { duration: Duration.format(ev.duration) })')
    expect(sessions).to include("parts.push(Duration.format(elapsed, { decimals: 0 }))")
  end

  it "keeps the unit out of the done-summary template" do
    expect(i18n.scan('"chat.done.duration":  " · {{duration}}"').size).to eq(2)
  end

  it "ships all four duration shapes in both languages" do
    %w[seconds minutes minutesSeconds hours hoursMinutes].each do |shape|
      expect(i18n.scan(%("time.duration.#{shape}":)).size).to eq(2),
        "time.duration.#{shape} must exist in en and zh"
    end
  end
end
