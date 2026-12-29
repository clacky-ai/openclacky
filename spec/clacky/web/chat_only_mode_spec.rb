# frozen_string_literal: true

require "spec_helper"
require "open3"

RSpec.describe "Chat-only mode UI" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:index_html) { File.read(File.join(web_dir, "index.html")) }
  let(:i18n) { File.read(File.join(web_dir, "i18n.js")) }
  let(:app_css) { File.read(File.join(web_dir, "app.css")) }

  let(:en_keys) { i18n[/\n    en: \{\n(.*?)\n    \}/m, 1].scan(/^\s+"([\w.]+)":/).flatten }
  let(:zh_keys) { i18n[/\n    zh: \{\n(.*?)\n    \}/m, 1].scan(/^\s+"([\w.]+)":/).flatten }

  it "injects both chat-only flags exactly once" do
    expect(index_html.scan("{{CHAT_ONLY_FLAG}}").size).to eq(1)
    expect(index_html.scan("{{CHAT_ONLY_ADMIN_FLAG}}").size).to eq(1)
    expect(index_html.scan("{{CHAT_ONLY_WELCOME_JSON}}").size).to eq(1)
    expect(index_html).to include("window.CLACKY_CHAT_ONLY_WELCOME = {{CHAT_ONLY_WELCOME_JSON}};")
  end

  it "ships the settings toggle and admin controls" do
    %w[settings-chat-only-toggle chat-only-admin-row btn-exit-admin-mode].each do |id|
      expect(index_html).to include("id=\"#{id}\""), "missing ##{id}"
    end
  end

  it "translates every settings.chatOnly key in both languages" do
    used = (index_html + File.read(File.join(web_dir, "settings.js"))).scan(/settings\.chatOnly\.[\w.]+/).uniq
    expect(used).not_to be_empty
    missing_en = used.reject { |key| en_keys.include?(key) }
    missing_zh = used.reject { |key| zh_keys.include?(key) }
    expect(missing_en).to be_empty
    expect(missing_zh).to be_empty
  end

  it "hides the admin shell via body.chat-only" do
    block = app_css[/body\.chat-only\s+#sidebar.*?\n\}/m]
    expect(block).not_to be_nil
    %w[#sidebar #header-cmdbar #ext-slot-header-right #btn-toggle-sidebar #session-aside
       #btn-slash].each do |sel|
      expect(block).to include(sel)
    end
    %w[#btn-attach #session-info-bar #header-print-receipt #notify-toggle-header
       #header-session-title #header-left::after].each do |sel|
      expect(block).not_to include(sel)
    end
  end

  it "shrinks the header brand zone and keeps its divider" do
    expect(app_css).to match(/body\.chat-only #header-left\s*\{[^}]*width:\s*auto/)
    expect(app_css).not_to match(/#app:has\(#sidebar\.hidden\) #header-left::after\s*\{[^}]*opacity:\s*0/)
  end

  it "hides the header divider together with the session title" do
    expect(app_css).to match(/#header-left:has\(\+ #header-session-title\[hidden\]\)::after\s*\{[^}]*opacity:\s*0/)
  end

  it "keeps status, latency, cost and attachments in chat-only" do
    hidden = app_css[/body\.chat-only #sib-dir.*?\n\}/m]
    expect(hidden).not_to be_nil
    %w[#sib-dir #sib-model-wrap #sib-mode-wrap #todo-panel #sib-id-wrap].each do |sel|
      expect(hidden).to include(sel)
    end
    %w[#sib-status #sib-signal-wrap #sib-cost #btn-attach].each do |sel|
      expect(hidden).not_to include(sel)
    end

    hide_block = app_css[/body\.chat-only #sidebar,.*?\n\}/m]
    expect(hide_block).not_to include("#input-behavior-control")

    sessions_js = File.read(File.join(web_dir, "sessions.js"))
    composer = sessions_js[/function _initComposer\(\).*?\n  \}/m]
    expect(composer).to include('document.getElementById("btn-attach")')
    expect(composer).to include('document.getElementById("image-file-input").addEventListener("change"')
    expect(composer).not_to match(/if \(chatOnly\)[^}]*return;/m)
  end

  it "shows the library welcome hint on an empty chat-only session" do
    %w[chat.empty.chatOnlyTitle chat.empty.chatOnlySubtitle
       chat.empty.chatOnlyTip1 chat.empty.chatOnlyTip2 chat.empty.chatOnlyTip3].each do |key|
      expect(en_keys).to include(key)
      expect(zh_keys).to include(key)
    end
    sessions_js = File.read(File.join(web_dir, "sessions.js"))
    expect(sessions_js).to include("chat.empty.chatOnlyTitle")
    expect(sessions_js).to include("window.CLACKY_CHAT_ONLY_WELCOME")
    expect(sessions_js).to include('!(chatOnly && el.classList.contains("history-start-marker"))')
  end

  it "keeps the default chat-only welcome copy generic" do
    defaults = i18n.scan(/^\s+"chat\.empty\.chatOnly(?:Title|Subtitle|Tip\d)":\s+"([^"]*)"/).flatten
    expect(defaults.size).to eq(10)
    joined = defaults.join("\n")
    %w[振成楼 土楼 客家 Zhencheng tulou Hakka].each do |word|
      expect(joined).not_to include(word)
    end
  end

  it "hides the placeholder session title in the chat-only header" do
    sessions_js = File.read(File.join(web_dir, "sessions.js"))
    header = sessions_js[/updateChatHeader\(s\) \{.*?\n    \}/m]
    expect(header).to include("window.CLACKY_CHAT_ONLY === true")
    expect(header).to include('/^Session \\d+$/.test(title)')
  end

  it "turns chat-only example prompts into buttons that prefill the composer" do
    sessions_js = File.read(File.join(web_dir, "sessions.js"))
    expect(sessions_js).to include('<button type="button" class="chat-empty-tip">')
    expect(sessions_js).to include("Composer.setText(input, btn.textContent")
    expect(app_css).to match(/body\.chat-only \.chat-empty-hint\s*\{[^}]*pointer-events: auto/)
    expect(app_css).to include("body.chat-only .chat-empty-tip")
  end

  it "keeps Enter-to-send working where SkillAC is disabled" do
    app_js = File.read(File.join(web_dir, "app.js"))
    sessions_js = File.read(File.join(web_dir, "sessions.js"))
    expect(app_js).to include("if (!CHAT_ONLY) SkillAC.init();")
    branch = sessions_js[/if \(chatOnly\) \{\n.*?\n    \}/m]
    expect(branch).to include('IME.bindEnter($("user-input"), _sendMessage)')
  end

  it "keeps chat-page hashes and single-session boot working" do
    script = File.expand_path("../../support/chat_only_mode_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end
end
