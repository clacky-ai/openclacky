# frozen_string_literal: true

RSpec.describe "Assistant Memory document layout" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:html)    { File.read(File.join(web_dir, "index.html")) }
  let(:styles)  { File.read(File.join(web_dir, "app.css")) }
  let(:view)    { File.read(File.join(web_dir, "features/profile/view.js")) }

  it "keeps every page subtitle under its title instead of beside it" do
    # .channels-page-header is a space-between flex row, so a subtitle that is a
    # direct child lands at the far right edge of the page instead of under the
    # title — it has to sit inside the header's text column.
    headers = html.split('<div class="channels-page-header">').drop(1)
    expect(headers).not_to be_empty
    headers.each do |block|
      next unless block.include?("channels-page-subtitle")

      before_subtitle = block[0, block.index("channels-page-subtitle")]
      expect(before_subtitle).to include('class="channels-page-header-main"')
    end
  end

  it "gives the SOUL / USER panes a document layout that fills the page" do
    expect(html.scan(/profile-tab-panel[^"]*profile-doc/).size).to eq(2)
    # The body fills the content area; only the heading row drops its own rule,
    # since the paper below already draws the boundary.
    expect(styles).to include(".profile-doc > .profile-section-head {")
    expect(styles).not_to include("max-width: 46rem;")
  end

  it "draws the markdown body as a bordered page" do
    expect(styles).to include(".profile-markdown {")
    expect(styles).to match(/\.profile-markdown \{[^}]*border: 1px solid var\(--color-border-primary\)/)
    expect(styles).to match(/\.profile-markdown \{[^}]*font-size: 0\.875rem/)
    expect(styles).not_to include(".profile-markdown h1 { font-size: 1.125rem; }")
  end

  it "shows the full memory path on hover" do
    expect(view).to include("pathEl.title")
  end

  it "explains what each tab controls and routes a symptom to its tab" do
    # The panel renders raw prompt files, so without a one-line description the
    # user has no way to tell which file governs which behaviour.
    expect(html).to include('data-i18n="profile.soul.hint"')
    expect(html).to include('data-i18n="profile.user.hint"')

    chips = html.scan(/class="profile-guide-chip" data-goto-tab="(\w+)"/).flatten
    expect(chips).to eq(%w[soul user memories])
    expect(html).to include('data-i18n="profile.guide.soul"')
    expect(html).to include('data-i18n="profile.guide.user"')
    expect(html).to include('data-i18n="profile.guide.memories"')

    expect(view).to include("dataset.gotoTab")
  end

  it "highlights the curate button after routing SOUL / USER chips" do
    chip_tags = html.scan(/<button[^>]*class="profile-guide-chip"[^>]*>/)
    expect(chip_tags.size).to eq(3)
    expect(chip_tags[0]).to include('data-goto-tab="soul"', 'data-guide-target="#btn-profile-curate-soul"')
    expect(chip_tags[1]).to include('data-goto-tab="user"', 'data-guide-target="#btn-profile-curate-user"')
    expect(chip_tags[2]).to include('data-goto-tab="memories"')
    expect(chip_tags[2]).not_to include("data-guide-target")

    expect(view).to include("dataset.guideTarget")
    expect(view).to include("_highlightGuide")
    expect(view).to include("is-guide-highlight")
    expect(view).to include("scrollIntoView")

    expect(styles).to include("@keyframes profile-guide-flash")
    expect(styles).to include(".btn-profile-update.is-guide-highlight {\n  animation: profile-guide-flash 2.4s ease-in-out;\n}")
    expect(styles).to include("@media (prefers-reduced-motion: reduce) {\n  .btn-profile-update.is-guide-highlight {\n    animation: none;")
  end
end
