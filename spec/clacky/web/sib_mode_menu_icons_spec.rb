# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Question mode menu icons" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:html)    { File.read(File.join(web_dir, "index.html")) }
  let(:css)     { File.read(File.join(web_dir, "app.css")) }
  let(:i18n)    { File.read(File.join(web_dir, "i18n.js")) }
  let(:menu)    { html[/<div id="sib-mode-menu".*?<\/div>/m] }

  it "gives each mode row exactly one icon" do
    expect(menu).not_to be_nil
    expect(menu.scan(/class="sib-mode-icon"/).size).to eq(2)
    expect(menu.scan(/<svg/).size).to eq(2)
  end

  it "keeps the icon outside the translatable nodes" do
    # I18n.applyAll writes textContent, which would wipe an <svg> nested inside.
    expect(menu).not_to match(/data-i18n="[^"]*"[^>]*>\s*<svg/)
    expect(menu.scan(/<span class="sib-mode-copy">/).size).to eq(2)
  end

  it "lays the row out as icon + copy" do
    row = css[/#sib-mode-menu button \{[^}]*\}/]
    expect(row).to include("display: flex")
    expect(row).to include("align-items: flex-start")
    expect(css).to include("#sib-mode-menu .sib-mode-icon { flex: none;")
  end

  it "keeps both help strings in both language blocks" do
    expect(i18n.scan(/"sib\.mode\.manualHelp"/).size).to eq(2)
    expect(i18n.scan(/"sib\.mode\.autoHelp"/).size).to eq(2)
    expect(html).to include('data-i18n="sib.mode.manualHelp"')
    expect(html).to include('data-i18n="sib.mode.autoHelp"')
  end
end
