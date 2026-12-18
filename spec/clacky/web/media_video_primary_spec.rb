# frozen_string_literal: true

RSpec.describe "Settings media primary note" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:settings) { File.read(File.join(web_dir, "settings.js")) }
  let(:i18n)     { File.read(File.join(web_dir, "i18n.js")) }
  let(:render_fn) { settings[/function _renderMediaRow\(kind\)[\s\S]*?\n  \}/] }

  it "uses the read-only primary note for the video row as well as OCR" do
    expect(render_fn).to include('kind === "ocr" ? "settings.media.vision.primary"')
    expect(render_fn).to include('kind === "video_understanding" ? "settings.media.video.primary"')
    expect(render_fn).to include("I18n.t(primaryNoteKey)")
  end

  it "only treats auto-sourced entries backed by the primary model as primary" do
    expect(render_fn).to include("const isPrimary = !!primaryNoteKey && state.source === \"auto\" && state.primary;")
  end

  it "ships the video primary copy in both locales" do
    expect(i18n.scan(/settings\.media\.video\.primary/).size).to eq(2)
    expect(i18n.scan(/settings\.media\.vision\.primary/).size).to eq(2)
  end
end
