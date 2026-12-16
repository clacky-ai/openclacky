# frozen_string_literal: true

require "open3"

RSpec.describe "Skill launch agent fallback" do
  let(:root) { File.expand_path("../../..", __dir__) }
  let(:web_dir) { File.join(root, "lib/clacky/web") }

  it "sends declared agent candidates and explains disabled extensions" do
    script = File.expand_path("../../support/skill_launch_agent_fallback_test.js", __dir__)
    output, status = Open3.capture2e("node", script)
    expect(status.success?).to be(true), output
  end

  it "launches every skill button with the full skill object" do
    view = File.read(File.join(web_dir, "features/skills/view.js"))
    expect(view).not_to include("_launchAgent")
    expect(view.scan("Skills.useInstalledSkill(skill)").size).to eq(4)
    expect(view).not_to include("Skills.useInstalledSkill(skill.name")
  end

  it "defines the agent-unavailable copy in both locales" do
    i18n = File.read(File.join(web_dir, "i18n.js"))
    expect(i18n.scan(/"skills\.try\.agentDisabled":/).size).to eq(2)
    expect(i18n.scan(/"skills\.try\.agentUnavailable":/).size).to eq(2)
    expect(i18n.scan(/"skills\.try\.enableAction":/).size).to eq(2)
  end
end
