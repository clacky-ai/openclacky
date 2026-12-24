# frozen_string_literal: true

RSpec.describe "Settings default working directory" do
  let(:root)     { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:html)     { File.read(File.join(root, "index.html")) }
  let(:settings) { File.read(File.join(root, "settings.js")) }
  let(:store)    { File.read(File.join(root, "features/new-session/store.js")) }
  let(:view)     { File.read(File.join(root, "features/new-session/view.js")) }
  let(:styles)   { File.read(File.join(root, "app.css")) }
  let(:i18n)     { File.read(File.join(root, "i18n.js")) }

  it "renders a path row with a change button in the General tab" do
    expect(html).to include('data-i18n="settings.workspace.title"')
    expect(html).to include('id="settings-default-working-dir"')
    expect(html).to include('id="btn-change-working-dir"')
    expect(html).to include('data-i18n="settings.defaultWorkingDir.change"')
    expect(styles).to match(/\.settings-dir-path \{[^}]*text-overflow: ellipsis/)
  end

  it "loads, picks and saves the directory through the existing settings API" do
    expect(settings).to match(/async function _loadDefaultWorkingDir\(\)[\s\S]*?\/api\/config\/settings/)
    expect(settings).to match(/async function _changeDefaultWorkingDir\(\)[\s\S]*?openDirectoryPicker\(current, null\)/)
    save_fn = settings[/async function _changeDefaultWorkingDir\(\)[\s\S]*?\n  \}/]
    expect(save_fn).to include('body: JSON.stringify({ default_working_dir: picked })')
    expect(save_fn).to include("settings.defaultWorkingDir.saved")
    expect(save_fn).to include("settings.defaultWorkingDir.saveFailed")
    expect(settings).to match(/_loadDefaultAgent\(\);\s*_loadDefaultWorkingDir\(\);/)
    expect(settings).to include('document.getElementById("btn-change-working-dir")?.addEventListener("click", _changeDefaultWorkingDir)')
  end

  it "prefills new sessions from the server default instead of a hardcoded home workspace" do
    load_fn = store[/async function loadDefaultDirectory\(\)[\s\S]*?\n  \}/]
    expect(load_fn).to include("data.default")
    expect(load_fn).to include("_state.defaultDir = dir")
  end

  it "lets the prefill follow Settings changes without overriding a manual pick" do
    prefill = view[/async function _prefillDefaultDir\(\)[\s\S]*?\n  \}/]
    expect(prefill).to include("current !== NewSessionStore.state.defaultDir")
    expect(prefill).to include("NewSessionStore.loadDefaultDirectory()")
  end

  it "ships the copy in both locales" do
    %w[
      settings.workspace.title
      settings.defaultWorkingDir.label
      settings.defaultWorkingDir.desc
      settings.defaultWorkingDir.change
      settings.defaultWorkingDir.saved
      settings.defaultWorkingDir.saveFailed
    ].each do |key|
      expect(i18n.scan(/#{Regexp.escape(key)}/).size).to eq(2), "expected #{key} in both locales"
    end
  end
end
