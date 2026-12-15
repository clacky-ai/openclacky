# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "zip"
require "json"
require "clacky/server/http_server"
require "clacky/agent_config"

# A brand skill can pin itself to one agent through `agent:` in its SKILL.md
# frontmatter (e.g. `agent: coding`). Brand skills load through the
# cached_metadata fast path (brand_skills.json), so every behavioral
# frontmatter field must be cached and restored there — otherwise "use"
# launches the default agent (C-5921).
RSpec.describe "Brand skill frontmatter" do
  let(:tmp_dir) { Dir.mktmpdir }

  before do
    stub_const("Clacky::BrandConfig::CONFIG_DIR", tmp_dir)
    stub_const("Clacky::BrandConfig::BRAND_FILE", File.join(tmp_dir, "brand.yml"))
  end

  after { FileUtils.rm_rf(tmp_dir) }

  def skill_md(agent: "coding")
    <<~SKILL
      ---
      name: Resume Screener
      description: Screen resumes.
      agent: #{agent}
      ---

      Screen the attached resume.
    SKILL
  end

  def write_skill_file(slug, body)
    dir = File.join(tmp_dir, "brand_skills", slug)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "SKILL.md"), body)
    dir
  end

  def write_brand_skills_json(entries)
    path = File.join(tmp_dir, "brand_skills", "brand_skills.json")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(entries))
  end

  def read_brand_skills_json
    JSON.parse(File.read(File.join(tmp_dir, "brand_skills", "brand_skills.json")))
  end

  # A brand_skills.json entry. Legacy entries (written by older versions) have
  # no "frontmatter" key at all.
  def brand_metadata(frontmatter: :absent)
    meta = {
      "version"     => "1.0.0",
      "name"        => "resume-screener",
      "description" => "Screen resumes.",
      "encrypted"   => false
    }
    meta["frontmatter"] = frontmatter unless frontmatter == :absent
    meta
  end

  describe "Clacky::Skill cached-brand fast path" do
    it "restores behavioral fields from cached frontmatter" do
      dir = write_skill_file("resume-screener", skill_md)
      cached = {
        "name"        => "resume-screener",
        "description" => "Screen resumes.",
        "frontmatter" => { "agent" => "coding", "allowed-tools" => ["Read"] }
      }

      skill = Clacky::Skill.new(dir, source_path: dir, brand_skill: true, cached_metadata: cached)

      expect(skill.agent_type).to eq("coding")
      expect(skill.agents_scope).to eq(["coding"])
      expect(skill.allowed_for_agent?("coding")).to be true
      expect(skill.allowed_for_agent?("general")).to be false
      expect(skill.allowed_tools).to eq(["Read"])
      # Display fields still come from the registry, not the raw frontmatter.
      expect(skill.identifier).to eq("resume-screener")
    end

    it "treats a legacy cache entry without frontmatter as unconstrained" do
      dir = write_skill_file("resume-screener", skill_md)
      cached = { "name" => "resume-screener", "description" => "Screen resumes." }

      skill = Clacky::Skill.new(dir, source_path: dir, brand_skill: true, cached_metadata: cached)

      expect(skill.agents_scope).to eq(["all"])
      expect(skill.allowed_for_agent?("coding")).to be true
    end

    it "treats a nil frontmatter (failed backfill) as unconstrained" do
      dir = write_skill_file("resume-screener", skill_md)
      cached = { "name" => "resume-screener", "frontmatter" => nil }

      skill = Clacky::Skill.new(dir, source_path: dir, brand_skill: true, cached_metadata: cached)

      expect(skill.agents_scope).to eq(["all"])
    end
  end

  describe "Clacky::Skill.agents_scope_from" do
    it "normalizes nil, scalar and array forms" do
      expect(Clacky::Skill.agents_scope_from(nil)).to eq(["all"])
      expect(Clacky::Skill.agents_scope_from("all")).to eq(["all"])
      expect(Clacky::Skill.agents_scope_from("coding")).to eq(["coding"])
      expect(Clacky::Skill.agents_scope_from(%w[coding general])).to eq(%w[coding general])
    end
  end

  describe "Clacky::BrandConfig#install_brand_skill! frontmatter caching" do
    let(:fake_client) { instance_double(Clacky::PlatformHttpClient) }

    def install_plain_skill(body, slug: "resume-screener")
      allow(fake_client).to receive(:download_file) do |_url, dest|
        FileUtils.mkdir_p(File.dirname(dest))
        Zip::File.open(dest, create: true) do |zip|
          zip.get_output_stream("SKILL.md") { |io| io.write(body) }
        end
        { success: true, bytes: File.size(dest), error: nil }
      end
      brand = Clacky::BrandConfig.new({})
      allow(brand).to receive(:platform_client).and_return(fake_client)
      skill_info = {
        "name"           => slug,
        "description"    => "Screen resumes.",
        "latest_version" => { "version" => "1.0.0", "download_url" => "https://example.com/x.zip" }
      }
      brand.install_brand_skill!(skill_info, encrypted: false)
    end

    it "caches the parsed frontmatter in brand_skills.json" do
      result = install_plain_skill(skill_md)

      expect(result[:success]).to be true
      meta = read_brand_skills_json.fetch("resume-screener")
      expect(meta["frontmatter"]["agent"]).to eq("coding")
    end

    it "never fails an install when the frontmatter cannot be read" do
      allow(Clacky::Skill).to receive(:new).and_raise(RuntimeError, "boom")

      result = install_plain_skill(skill_md)

      expect(result[:success]).to be true
      expect(read_brand_skills_json.fetch("resume-screener")).to have_key("frontmatter")
      expect(read_brand_skills_json.fetch("resume-screener")["frontmatter"]).to be_nil
    end
  end

  describe "Clacky::BrandConfig#backfill_installed_skill_frontmatter!" do
    it "fills frontmatter for legacy entries" do
      write_skill_file("resume-screener", skill_md)
      write_brand_skills_json("resume-screener" => brand_metadata)

      Clacky::BrandConfig.new({}).backfill_installed_skill_frontmatter!

      meta = read_brand_skills_json.fetch("resume-screener")
      expect(meta["frontmatter"]["agent"]).to eq("coding")
    end

    it "leaves entries that already carry frontmatter untouched" do
      write_skill_file("resume-screener", skill_md)
      write_brand_skills_json("resume-screener" => brand_metadata(frontmatter: { "agent" => "general" }))

      Clacky::BrandConfig.new({}).backfill_installed_skill_frontmatter!

      expect(read_brand_skills_json.fetch("resume-screener")["frontmatter"]).to eq("agent" => "general")
    end

    it "does not decrypt again once cached" do
      dir = write_skill_file("resume-screener", skill_md)
      write_brand_skills_json("resume-screener" => brand_metadata)
      brand = Clacky::BrandConfig.new({})

      brand.backfill_installed_skill_frontmatter!
      File.write(File.join(dir, "SKILL.md"), skill_md(agent: "general"))
      brand.backfill_installed_skill_frontmatter!

      expect(read_brand_skills_json.fetch("resume-screener")["frontmatter"]["agent"]).to eq("coding")
    end

    it "records a failed read as nil and does not retry it" do
      write_skill_file("resume-screener", skill_md)
      write_brand_skills_json("resume-screener" => brand_metadata)
      calls = 0
      allow(Clacky::Skill).to receive(:new) { calls += 1; raise "boom" }
      brand = Clacky::BrandConfig.new({})

      brand.backfill_installed_skill_frontmatter!
      expect(read_brand_skills_json.fetch("resume-screener")["frontmatter"]).to be_nil

      brand.backfill_installed_skill_frontmatter!
      expect(calls).to eq(1)
    end
  end

  describe "brand skills HTTP API payloads" do
    let(:res) do
      Struct.new(:status, :content_type, :body) do
        def []=(_key, _value); end
      end.new
    end

    let(:server) do
      Clacky::Server::HttpServer.new(
        agent_config:   Clacky::AgentConfig.new(models: []),
        client_factory: -> { double("client") },
        sessions_dir:   tmp_dir
      )
    end

    def stub_brand(attrs = {})
      brand = Clacky::BrandConfig.new(attrs)
      allow(Clacky::BrandConfig).to receive(:load).and_return(brand)
      brand
    end

    def payload_skills
      JSON.parse(res.body).fetch("skills").each_with_object({}) { |s, h| h[s["name"]] = s }
    end

    it "exposes agents for installed skills in GET /api/brand/skills" do
      brand = stub_brand("license_key" => "test-license")
      write_skill_file("resume-screener", skill_md)
      # Legacy entry: agents must resolve via the lazy backfill.
      write_brand_skills_json("resume-screener" => brand_metadata)
      allow(brand).to receive(:fetch_brand_skills!).and_return(
        success:    true,
        expires_at: nil,
        skills:     [
          { "name" => "resume-screener", "installed_version" => "1.0.0", "needs_update" => false },
          { "name" => "other-skill", "installed_version" => nil, "needs_update" => false }
        ]
      )

      server.send(:api_brand_skills, res)

      skills = payload_skills
      expect(skills["resume-screener"]["agents"]).to eq(["coding"])
      expect(skills["other-skill"]["agents"]).to eq(["all"])
    end

    it "exposes agents for the offline fallback skill list" do
      brand = stub_brand("license_key" => "test-license")
      write_skill_file("resume-screener", skill_md)
      write_brand_skills_json("resume-screener" => brand_metadata(frontmatter: { "agent" => "coding" }))
      allow(brand).to receive(:fetch_brand_skills!).and_return(success: false, error: "offline", skills: [])

      server.send(:api_brand_skills, res)

      expect(payload_skills["resume-screener"]["agents"]).to eq(["coding"])
    end

    it "exposes agents in free mode" do
      brand = stub_brand("product_name" => "TestBrand", "package_name" => "testbrand")
      write_skill_file("resume-screener", skill_md)
      write_brand_skills_json("resume-screener" => brand_metadata(frontmatter: { "agent" => "coding" }))
      allow(brand).to receive(:fetch_free_skills!).and_return(
        success: true, paid_skills_count: 2,
        skills:  [{ "name" => "resume-screener" }, { "name" => "other-free" }]
      )

      server.send(:api_brand_skills, res)

      skills = payload_skills
      expect(skills["resume-screener"]["agents"]).to eq(["coding"])
      expect(skills["other-free"]["agents"]).to eq(["all"])
    end

    it "returns agents from POST /api/brand/skills/:name/install" do
      brand = stub_brand("product_name" => "TestBrand", "package_name" => "testbrand")
      allow(brand).to receive(:fetch_free_skills!).and_return(
        success: true, paid_skills_count: 0,
        skills:  [{
          "name"           => "resume-screener",
          "description"    => "Screen resumes.",
          "latest_version" => { "version" => "1.0.0", "download_url" => "https://example.com/x.zip" }
        }]
      )
      fake_client = instance_double(Clacky::PlatformHttpClient)
      allow(fake_client).to receive(:download_file) do |_url, dest|
        FileUtils.mkdir_p(File.dirname(dest))
        Zip::File.open(dest, create: true) do |zip|
          zip.get_output_stream("SKILL.md") { |io| io.write(skill_md) }
        end
        { success: true, bytes: File.size(dest), error: nil }
      end
      allow(brand).to receive(:platform_client).and_return(fake_client)

      server.send(:api_brand_skill_install, "resume-screener", nil, res)

      data = JSON.parse(res.body)
      expect(data["ok"]).to be true
      expect(data["agents"]).to eq(["coding"])
    end
  end
end
