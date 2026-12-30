# frozen_string_literal: true

require "spec_helper"
require "clacky/server/channel"

RSpec.describe "Channel blocked users (web UI)" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:view)    { File.read(File.join(web_dir, "features/channels/view.js")) }
  let(:store)   { File.read(File.join(web_dir, "features/channels/store.js")) }
  let(:i18n)    { File.read(File.join(web_dir, "i18n.js")) }
  let(:css)     { File.read(File.join(web_dir, "app.css")) }

  it "offers the entry only for Feishu, between add-account and the divider" do
    item = %q{item("blocklist", I18n.t("channels.btn.blocklist"))}
    expect(view).to include(%q{(platform === "feishu" ? } + item + %q{ : "")})
    expect(view.index(item)).to be > view.index(%q{item("add"})
    expect(view.index(item)).to be < view.index("ext-row-menu-divider")
    expect(view).to match(/else if \(kind === "blocklist"\) _openBlockDialog\(platform, instanceId\)/)
  end

  it "opens a modal with blocked, group-member and recent sections" do
    dialog = view[/function _openBlockDialog\(platform, instanceId\) \{(.*?)\n  \}/m, 1]
    expect(dialog).not_to be_nil
    %w[
      channel-block-overlay channel-block-close channel-block-blocked-list
      channel-block-chat channel-block-search channel-block-members-notice
      channel-block-members-list channel-block-recent-list
    ].each { |id| expect(dialog).to include(id) }
    expect(dialog).to include("document.body.appendChild(overlay)")
    expect(dialog).to include(%q{ev.key === "Escape"})
    expect(dialog).to include("[data-block-toggle]")
  end

  it "renders the blocked count from the translation lookup" do
    expect(view).to include(%q{state.blocked.length})
    expect(view).to include(%q{I18n.t("channels.block.section.blocked", { count: state.blocked.length })})
  end

  it "surfaces the missing Feishu scope with a console link instead of failing silently" do
    notice = view[/function _showBlockMembersNotice\(info\) \{(.*?)\n  \}/m, 1]
    expect(notice).not_to be_nil
    expect(notice).to include("info.need_scope")
    expect(notice).to include("channels.block.needScope")
    expect(notice).to include("channels.block.grant")
    expect(notice).to include('/^https?:\\/\\//')
    expect(i18n).to include("channels.block.grant")
  end

  it "toggles optimistically and rolls back when the API rejects" do
    toggle = view[/async function _onBlockToggle\(openId\) \{(.*?)\n  \}/m, 1]
    expect(toggle).not_to be_nil
    expect(toggle.index("_renderBlockBlocked()")).to be < toggle.index("Channels.setBlockedUsers")
    expect(toggle).to include("state.blocked = previous")
    expect(toggle).to include("channels.block.toast.fail")
  end

  it "says nothing about members when the member call failed, and uses a glyph for nameless ids" do
    expect(view).to include("state.chatId && !state.memberError")
    expect(view).to include(%q{<span class="channel-block-avatar"><svg width="12" height="12"})
  end

  it "uses the shared CustomSelect component for the group picker" do
    expect(view).not_to include("<select")
    expect(view).to include("window.CustomSelect.init({")
    expect(view).to include("portal: true")
    expect(view).to include("window.CustomSelect.closeAll()")
  end

  it "shows skeleton rows while the group, member and recent lists are loading" do
    members = view[/function _renderBlockMembersList\(\) \{(.*?)\n  \}/m, 1]
    recent  = view[/function _renderBlockRecent\(\) \{(.*?)\n  \}/m, 1]
    expect(members).to include("_blockSkelRows(")
    expect(recent).to include("_blockSkelRows(")
    expect(view).to include("_setBlockChatSkeleton()")
    expect(view).not_to include("channels.block.loading")
    expect(css).to include(".channel-block-skel {")
    expect(css).to include(".channel-block-skel-avatar {")
  end

  it "keeps a stale member response from overwriting the newly picked group" do
    loader = view[/async function _loadBlockMembers\(\) \{(.*?)\n  \}/m, 1]
    expect(loader).not_to be_nil
    expect(loader).to include("const chatId = state.chatId")
    expect(loader).to include("if (_blockState !== state || state.chatId !== chatId) return;")
  end

  it "calls the blocked_users and Feishu picker endpoints" do
    body = store[/async setBlockedUsers\(platform, instanceId, userIds\) \{(.*?)\n    \},/m, 1]
    expect(body).not_to be_nil
    expect(body).to include(%q{"PUT"})
    expect(body).to include("/api/channels/${encodeURIComponent(platform)}/blocked_users")
    expect(body).to include("Channels.load({ silent: true })")

    expect(store).to include("/api/channels/feishu/chats${q}")
    expect(store).to include("/api/channels/feishu/chats/${encodeURIComponent(chatId)}/members${q}")
    expect(store).to include("/api/channels/feishu/recent_users${q}")
    expect(store).to include("instance_id=${encodeURIComponent(instanceId)}")
  end

  it "translates every blocked-users string in both locales" do
    keys = view.scan(/I18n\.t\("(channels\.btn\.blocklist|channels\.block\.[^"]+)"/).flatten.uniq
    expect(keys.size).to be >= 12
    keys.each do |key|
      expect(i18n.scan(/^\s+"#{Regexp.escape(key)}":/).size).to eq(2), "#{key} must exist in en and zh"
    end
    expect(i18n).to include("屏蔽用户")
    expect(i18n).to include("Blocked users")
  end

  it "styles the modal with rem units" do
    expect(css).to include(".channel-block-modal {")
    %w[channel-block-body channel-block-row channel-block-btn channel-block-picker channel-block-notice].each do |cls|
      expect(css).to include(".#{cls}")
    end
    rule = css[/\.channel-block-modal \{(.*?)\}/m, 1]
    expect(rule).not_to be_nil
    expect(rule).to include("rem")
  end
end
