# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require "clacky/server/http_server"
require "clacky/agent_config"
require_relative "../../support/http_server_spec_helpers"

RSpec.describe "Session agent profile fallback" do
  include HttpServerSpecHelpers

  let(:tmpdir) { Dir.mktmpdir("clacky_session_agent_fallback") }
  let(:config) do
    Clacky::AgentConfig.new(
      memory_update_enabled: false,
      enable_idle_compression: false,
      skill_evolution: { enabled: false },
      models: [
        { "model" => "test", "api_key" => "test", "base_url" => "https://example.invalid", "type" => "default" }
      ]
    )
  end

  after do
    FileUtils.rm_rf(tmpdir)
    Clacky::ExtensionLoader.instance_variable_set(:@last_result, nil)
    Clacky::ExtensionLoader.instance_variable_set(:@last_fingerprint, nil)
  end

  def make_ext(root, ext_id, manifest, files = {})
    dir = File.join(root, ext_id)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "ext.yml"), manifest)
    files.each do |rel, content|
      path = File.join(dir, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
    end
  end

  def capture_build_session(server)
    captured = nil
    allow(server).to receive(:build_session) do |**kwargs|
      captured = kwargs
      "sid"
    end
    allow(server).to receive(:broadcast_session_update)
    allow(server.instance_variable_get(:@registry)).to receive(:session_summary).and_return({ id: "sid" })
    -> { captured }
  end

  describe "disabled extension lookup" do
    let(:builtin) { Dir.mktmpdir("agent-fallback-builtin") }
    let(:installed) { Dir.mktmpdir("agent-fallback-installed") }
    let(:local) { Dir.mktmpdir("agent-fallback-local") }

    after do
      [builtin, installed, local].each { |dir| FileUtils.rm_rf(dir) }
    end

    it "finds the disabled extension that owns an agent id" do
      manifest = <<~YAML
        id: secretary
        name: Secretary
        display_name: Secretary
        display_name_zh: 生活秘书
        origin: self
        contributes:
          agents:
            - id: secretary
              prompt: prompts/secretary.md
      YAML
      make_ext(local, "secretary", manifest, "prompts/secretary.md" => "prompt")

      allow(Clacky::ExtensionLoader).to receive(:ext_switch_state).and_return({ "secretary" => false })
      result = Clacky::ExtensionLoader.load_all(
        layers: { builtin: builtin, installed: installed, local: local },
        force: true
      )
      expect(result.agents.map(&:id)).not_to include("secretary")

      info = Clacky::ExtensionLoader.disabled_extension_for_agent("secretary")
      expect(info[:id]).to eq("secretary")
      expect(info[:display_name]).to eq("Secretary")
      expect(info[:display_name_zh]).to eq("生活秘书")
    end

    it "returns nil when the agent belongs to an enabled extension" do
      manifest = <<~YAML
        id: coding
        name: Coding
        display_name: Coding
        origin: self
        contributes:
          agents:
            - id: coding
              prompt: prompts/coding.md
      YAML
      make_ext(local, "coding", manifest, "prompts/coding.md" => "prompt")

      allow(Clacky::ExtensionLoader).to receive(:ext_switch_state).and_return({})
      result = Clacky::ExtensionLoader.load_all(
        layers: { builtin: builtin, installed: installed, local: local },
        force: true
      )
      expect(result.agents.map(&:id)).to include("coding")
      expect(Clacky::ExtensionLoader.disabled_extension_for_agent("coding")).to be_nil
    end
  end

  describe "AgentProfile.available?" do
    it "reports loadable profiles and hides lookup errors" do
      allow(Clacky::AgentProfile).to receive(:load).with("coding").and_return(double("profile"))
      allow(Clacky::AgentProfile).to receive(:load).with("missing").and_raise(ArgumentError, "not found")

      expect(Clacky::AgentProfile.available?("coding")).to be(true)
      expect(Clacky::AgentProfile.available?("missing")).to be(false)
    end
  end

  describe "POST /api/sessions" do
    it "falls back to the next available candidate" do
      allow(Clacky::AgentProfile).to receive(:available?) { |id| id == "coding" }

      with_server(agent_config: config) do |server|
        captured = capture_build_session(server)
        req = fake_req(method: "POST", path: "/api/sessions",
                       body: { name: "s", source: "skill", agent_profiles: ["secretary", "coding"], working_dir: tmpdir })
        res = fake_res
        dispatch(server, req, res)

        expect(res.status).to eq(201)
        expect(captured.call[:profile]).to eq("coding")
      end
    end

    it "returns structured agent_unavailable with the disabled extension when all candidates fail" do
      allow(Clacky::AgentProfile).to receive(:available?).and_return(false)
      allow(Clacky::ExtensionLoader).to receive(:disabled_extension_for_agent) do |id|
        id == "secretary" ? { id: "secretary", display_name: "Secretary", display_name_zh: "生活秘书" } : nil
      end

      with_server(agent_config: config) do |server|
        expect(server).not_to receive(:build_session)
        req = fake_req(method: "POST", path: "/api/sessions",
                       body: { name: "s", source: "skill", agent_profiles: ["secretary", "coding"], working_dir: tmpdir })
        res = fake_res
        dispatch(server, req, res)

        expect(res.status).to eq(422)
        body = parsed_body(res)
        expect(body["code"]).to eq("agent_unavailable")
        expect(body["params"]["agents"]).to eq(["secretary", "coding"])
        expect(body["params"]["extension"]["id"]).to eq("secretary")
        expect(body["error"]).not_to include(".clacky")
      end
    end

    it "returns structured agent_unavailable for an explicit disabled profile" do
      allow(Clacky::AgentProfile).to receive(:available?).and_return(false)
      allow(Clacky::ExtensionLoader).to receive(:disabled_extension_for_agent) do |id|
        id == "secretary" ? { id: "secretary", display_name: "Secretary", display_name_zh: "" } : nil
      end

      with_server(agent_config: config) do |server|
        expect(server).not_to receive(:build_session)
        req = fake_req(method: "POST", path: "/api/sessions",
                       body: { name: "s", agent_profile: "secretary", working_dir: tmpdir })
        res = fake_res
        dispatch(server, req, res)

        expect(res.status).to eq(422)
        body = parsed_body(res)
        expect(body["code"]).to eq("agent_unavailable")
        expect(body["params"]["agent"]).to eq("secretary")
        expect(body["params"]["extension"]["id"]).to eq("secretary")
      end
    end

    it "treats an all-only candidate list as no preference" do
      with_server(agent_config: config) do |server|
        captured = capture_build_session(server)
        req = fake_req(method: "POST", path: "/api/sessions",
                       body: { name: "s", source: "skill", agent_profiles: ["all"], working_dir: tmpdir })
        res = fake_res
        dispatch(server, req, res)

        expect(res.status).to eq(201)
        expect(captured.call[:profile]).to eq("")
      end
    end
  end
end
