# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Time machine panel i18n" do
  let(:view_path) { File.expand_path("../../../lib/clacky/default_extensions/time_machine/panels/time_machine/view.js", __dir__) }
  let(:i18n_path) { File.expand_path("../../../lib/clacky/web/i18n.js", __dir__) }

  let(:view) { File.read(view_path) }
  let(:i18n) { File.read(i18n_path) }

  let(:en_keys) { i18n[/\n    en: \{\n(.*?)\n    \}/m, 1].scan(/^\s+"([\w.]+)":/).flatten }
  let(:zh_keys) { i18n[/\n    zh: \{\n(.*?)\n    \}/m, 1].scan(/^\s+"([\w.]+)":/).flatten }
  let(:used_keys) { view.scan(/\bt\(\s*"([\w.]+)"/).flatten.uniq }

  it "resolves every t() call to a real translation" do
    missing = used_keys.reject { |key| en_keys.include?(key) && zh_keys.include?(key) }
    expect(missing).to be_empty
  end

  it "keeps the tm.* key set identical in en and zh" do
    en_tm = en_keys.select { |k| k.start_with?("tm.") }.sort
    zh_tm = zh_keys.select { |k| k.start_with?("tm.") }.sort
    expect(en_tm).not_to be_empty
    expect(en_tm).to eq(zh_tm)
  end

  it "re-renders the panel when the UI language changes" do
    expect(view).to include('document.addEventListener("langchange"')
    expect(view).to include('removeEventListener("langchange"')
  end
end
