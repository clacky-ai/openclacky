# frozen_string_literal: true

RSpec.describe Clacky::Agent::SkillManager, "#execute_skill_with_subagent" do
  let(:agent_class) do
    Class.new do
      include Clacky::Agent::SkillManager

      def touch_skill_for_lru(_skill); end
      def build_template_context; {}; end
      def fork_subagent(**_kwargs); end
    end
  end

  let(:agent) { agent_class.new }

  let(:skill) do
    double("skill",
           identifier: "persist-memory",
           encrypted?: false,
           has_supporting_files?: false,
           process_content: "manual",
           subagent_model: nil,
           forbidden_tools_list: [])
  end

  it "refuses to fork a skill that is already running in the subagent chain" do
    agent.instance_variable_set(:@active_skill_identifiers, ["persist-memory"])
    expect(agent).not_to receive(:fork_subagent)

    result = agent.execute_skill_with_subagent(skill, "task")

    expect(result).to include("already running")
  end

  it "marks the skill active while its subagent runs" do
    expect(agent).to receive(:fork_subagent) do
      expect(agent.skill_active?("persist-memory")).to be true
      raise "boom"
    end

    expect { agent.execute_skill_with_subagent(skill, "task") }.to raise_error("boom")
    expect(agent.skill_active?("persist-memory")).to be false
  end
end
