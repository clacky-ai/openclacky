# frozen_string_literal: true

require "yaml"

module Clacky
  # Loads and represents an agent profile (system prompt + skill whitelist).
  #
  # Lookup order for a profile named "coding":
  #   1. ~/.clacky/agents/coding/                (user override, physical dir)
  #   2. extension agent unit with id == "coding" (ext.yml contributes.agents)
  #
  # Each user profile directory (opt-in override) contains:
  #   - profile.yml       — name, description, skills whitelist
  #   - system_prompt.md  — agent-specific system prompt content
  #   - base_agent: <extension-agent-id> reuses that agent's rules/tools/panels
  #     while retaining this profile's name and additional prompt.
  #
  # Global files (shared across all agents) are user-only overrides:
  #   - ~/.clacky/agents/SOUL.md   — agent personality/values (else DEFAULT_SOUL)
  #   - ~/.clacky/agents/USER.md   — user profile info        (else DEFAULT_USER)
  # The universal behavioural rules (todo manager, tool usage, response style,
  # etc.) live in a bundled resource file at lib/clacky/prompts/base.md.
  class AgentProfile
    USER_AGENTS_DIR = File.expand_path("~/.clacky/agents").freeze
    BASE_PROMPT_PATH = File.expand_path("../prompts/base.md", __FILE__).freeze

    DEFAULT_SOUL = <<~MD.freeze
      You are calm, precise, and helpful. You communicate clearly and concisely.
      You are honest about uncertainty and ask for clarification when needed.
      You take initiative but respect the user's preferences and decisions.
    MD

    DEFAULT_USER = "(No user profile configured yet. To personalize, create ~/.clacky/agents/USER.md)"

    NO_TOOLS_ALLOW_OVERRIDE = Object.new.freeze

    # Prompt files can gate a section on how the agent is configured, so one
    # file serves both modes instead of duplicating the whole prompt:
    #   {{#if tools_restricted}}…{{/if}}    kept only with a tool whitelist
    #   {{#if !tools_restricted}}…{{/if}}   kept only without one
    #   {{#if follow_up_questions}}…{{/if}} kept only when that owner setting is on
    PROMPT_CONDITIONAL = /\{\{#if (!?\w+)\}\}(.*?)\{\{\/if\}\}/m

    attr_reader :name, :description

    def initialize(name)
      @name = name.to_s
      result = ExtensionLoader.last_result
      @ext_unit = result&.agents&.find { |u| u.id == @name }
      if @ext_unit.nil?
        result = ExtensionLoader.load_all(force: true)
        @ext_unit = result&.agents&.find { |u| u.id == @name }
      end
      @profile_data = load_profile_yml
      @description = @profile_data["description"] || ""
      @system_prompt_content = load_agent_file("system_prompt.md")
      base = @profile_data["base_agent"].to_s.strip
      unless base.empty?
        @base_unit = result&.agents&.find { |unit| unit.id == base }
        raise ArgumentError, "Base agent '#{base}' is not available from an enabled extension" unless @base_unit
        unless @base_unit.spec["base_agent"].to_s.empty?
          raise ArgumentError, "Chained base_agent references are not supported"
        end
        prompt = @base_unit.spec["prompt_abs"]
        shared = prompt && File.file?(prompt) ? File.read(prompt).strip : ""
        @system_prompt_content = [shared, @system_prompt_content].reject(&:empty?).uniq.join("\n\n")
      end
    end

    # Extensions can recognize their agent even when a user customizes its name.
    def based_on?(id)
      name == id.to_s || (!!@base_unit && @base_unit.id == id.to_s)
    end

    # Optional worker profile used for delegated work; user profiles inherit it.
    def work_agent
      value = @profile_data["work_agent"]
      value = @base_unit&.spec&.dig("work_agent") if value.nil?
      value.to_s.strip
    end

    # Skills explicitly disabled for this agent, matched by skill identifier.
    # Declared via `disabled_skills` in profile.yml or the ext agent spec.
    # @return [Array<String>]
    def disabled_skills
      @disabled_skills ||= (Array(@base_unit&.spec&.dig("disabled_skills")) + Array(@profile_data["disabled_skills"])).map(&:to_s).uniq
    end

    # Extension tools this agent opts into, via `tools:` in profile.yml or the
    # ext agent spec — the only way a contributed tool reaches an agent. Each
    # id is a bare tool id in the agent's own container: `tools/<id>.rb`.
    # @return [Array<String>]
    def tools
      @tools ||= Array((@base_unit ? @base_unit.spec : @profile_data)["tools"]).map(&:to_s)
    end

    # Tool whitelist, declared via `tools_allow` in profile.yml or the ext agent
    # spec. nil = unrestricted (every built-in plus attached tools). When set,
    # the agent gets ONLY these tools — nothing else is registered, sent to the
    # model or executable. Every declaring layer (base, ext, own profile.yml)
    # applies, so a derived or user-overridden profile can only narrow it.
    # @return [Array<String>, nil]
    def tools_allow
      return @tools_allow if defined?(@tools_allow)

      override = tools_allow_override
      return @tools_allow = override unless override.equal?(NO_TOOLS_ALLOW_OVERRIDE)

      lists = [@base_unit&.spec, @ext_unit&.spec, @profile_data]
              .map { |src| src && src["tools_allow"] }
              .compact
              .map { |list| Array(list).map(&:to_s) }
      @tools_allow = lists.empty? ? nil : lists.reduce(:&)
    end

    # Owner-level override written by an extension's own management page
    # (~/.clacky/ext-data/<ext_id>/agent_settings.yml). It wins over every
    # manifest layer, in both directions: the owner may narrow a whitelist or
    # lift it entirely, which the intersect-only manifest layers cannot express.
    private def tools_allow_override
      unit = @ext_unit || @base_unit
      return NO_TOOLS_ALLOW_OVERRIDE unless unit

      agents = ExtensionLoader.agent_settings(unit.ext_id)["agents"]
      entry = agents.is_a?(Hash) ? agents[unit.id] : nil
      return NO_TOOLS_ALLOW_OVERRIDE unless entry.is_a?(Hash) && entry.key?("tools_allow")

      value = entry["tools_allow"]
      return nil if value == "*" || value == ["*"]

      Array(value).map(&:to_s)
    end

    # @return [Boolean] true when the agent runs with a tool whitelist
    def tools_restricted?
      !tools_allow.nil?
    end

    # @param name [String] canonical tool name
    # @return [Boolean]
    def tool_allowed?(name)
      !tools_restricted? || tools_allow.include?(name.to_s)
    end

    # Directory of the ext container this agent belongs to, or nil for a user
    # profile without a base. A derived profile uses its base container and
    # declared tool set; it cannot add arbitrary cross-container tools.
    # @return [String, nil]
    def container_dir
      (@base_unit || @ext_unit)&.dir
    end

    # Whether a skill is usable by this agent: it must not be in the agent's
    # disabled list AND must be allowed by the skill's own `agent:` declaration.
    # @param skill [Skill]
    # @return [Boolean]
    def skill_allowed?(skill)
      # Skills reach the model through invoke_skill; a whitelist without it
      # means the agent has no skills at all (none listed, none runnable).
      return false unless tool_allowed?("invoke_skill")
      return false if disabled_skills.include?(skill.identifier)
      skill.allowed_for_agent?(name) || (!!@base_unit && skill.allowed_for_agent?(@base_unit.id))
    end

    # @param name [String, Symbol] profile name (e.g. "coding", "general")
    # @return [AgentProfile]
    def self.load(name)
      new(name)
    end

    # Whether a profile resolves to a user directory or an enabled extension
    # agent. Used to pick launchable agents for skills with fallbacks.
    # @param name [String, Symbol]
    # @return [Boolean]
    def self.available?(name)
      load(name)
      true
    rescue ArgumentError
      false
    end

    # List all available agent profiles across user + extension layers.
    # Precedence on id collision: user override → extension unit.
    # @param recency [Hash<String, Integer>] agent id => epoch of last use,
    #   used to order third-party extension agents by most-recently-used
    #   instead of their static `order` field.
    # @return [Array<Hash>] each: { id:, title:, title_zh:, description:, description_zh:, source:, order:, layer:, author:, avatar:, hidden: }
    def self.all(recency: {})
      out = {}

      add = lambda do |id, title, title_zh, description, description_zh, source, order, layer, author, avatar, hidden|
        next if id.nil? || id.empty?
        out[id] = {
          id: id,
          title: title,
          title_zh: title_zh,
          description: description,
          description_zh: description_zh,
          source: source,
          order: order,
          layer: layer,
          author: author,
          avatar: avatar,
          hidden: hidden,
        }
      end

      ext_result = ExtensionLoader.last_result || ExtensionLoader.load_all
      ext_result&.agents&.each do |unit|
        spec = unit.spec || {}
        title = spec["title"].to_s
        title = unit.id if title.empty?
        avatar = spec["avatar_abs"].to_s.empty? ? nil : "/agent_avatar/#{unit.id}"
        add.call(
          unit.id, title, spec["title_zh"].to_s,
          spec["description"].to_s, spec["description_zh"].to_s,
          "extension", spec["order"], unit.layer.to_s,
          spec["author"].to_s, avatar, !!spec["hidden"]
        )
      end

      Dir.glob(File.join(USER_AGENTS_DIR, "*")).sort.each do |path|
        next unless File.directory?(path)
        id = File.basename(path)
        next if id.start_with?("_")
        next unless File.file?(File.join(path, "profile.yml"))
        meta = read_profile_yml(File.join(path, "profile.yml"))
        user_avatar = File.file?(File.join(path, "avatar.png")) ? "/agent_avatar/#{id}" : nil
        add.call(
          id, meta["title"] || meta["name"] || id, meta["title_zh"].to_s,
          meta["description"].to_s, meta["description_zh"].to_s,
          "user", meta["order"], "user",
          meta["author"].to_s.empty? ? "You" : meta["author"].to_s, user_avatar, false
        )
      end

      # Builtin agents always come first, then user overrides, then third-party
      # extension agents — so the "start new session" grid keeps the official
      # agents grouped ahead of anything the user installed from the market.
      # Within the third-party group, agents are ordered by most-recently-used
      # first (via `recency`), falling back to their static `order` field for
      # agents that have never been used yet.
      layer_rank = lambda do |a|
        next 0 if a[:layer] == "builtin"
        next 1 if a[:source] == "user"

        2
      end
      out.values.sort_by do |a|
        rank = layer_rank.call(a)
        if rank == 2
          [rank, -(recency[a[:id]] || 0), a[:order] || 999, a[:id]]
        else
          [rank, a[:order] || 999, a[:id]]
        end
      end
    end

    private_class_method def self.read_profile_yml(path)
      return {} unless File.file?(path)
      YAML.safe_load(File.read(path)) || {}
    rescue StandardError
      {}
    end

    # @return [String] agent-specific system prompt content
    def system_prompt
      render_prompt_conditionals(@system_prompt_content)
    end

    # @return [String] base prompt shared by all agents (bundled resource)
    def base_prompt
      # base.md teaches file / todo / skill / memory tools; a whitelisted agent
      # has none of them, so its own system_prompt.md is the whole rulebook.
      return "" if tools_restricted?
      return "" unless File.file?(BASE_PROMPT_PATH)
      File.read(BASE_PROMPT_PATH).strip
    end

    # @return [String] soul content (user override, else default)
    def soul
      user_path = File.join(USER_AGENTS_DIR, "SOUL.md")
      if File.exist?(user_path) && !File.zero?(user_path)
        File.read(user_path).strip
      else
        DEFAULT_SOUL.strip
      end
    end

    # @return [String] user profile content (user override, else default)
    def user_profile
      user_path = File.join(USER_AGENTS_DIR, "USER.md")
      if File.exist?(user_path) && !File.zero?(user_path)
        File.read(user_path).strip
      else
        DEFAULT_USER
      end
    end

    # Prompt conditional rendering: a section tagged with a flag is kept or
    # dropped from the prompt the agent actually receives. Unknown flags keep
    # their body, so a typo cannot silently remove a rule.
    private def render_prompt_conditionals(text)
      return text unless text.include?("{{#if ")

      rendered = text.gsub(PROMPT_CONDITIONAL) do
        body = Regexp.last_match(2)
        prompt_flag?(Regexp.last_match(1)) ? body : ""
      end
      rendered.gsub(/\n{3,}/, "\n\n")
    end

    private def prompt_flag?(flag)
      negated = flag.start_with?("!")
      value =
        case negated ? flag.delete_prefix("!") : flag
        when "tools_restricted" then tools_restricted?
        when "follow_up_questions" then owner_setting?("follow_up_questions")
        else true
        end
      negated ? !value : value
    end

    private def owner_setting?(key)
      unit = @ext_unit || @base_unit
      return false unless unit

      agents = ExtensionLoader.agent_settings(unit.ext_id)["agents"]
      entry = agents.is_a?(Hash) ? agents[unit.id] : nil
      entry.is_a?(Hash) && entry[key] == true
    end

    private def load_profile_yml
      user_yml = File.join(user_agent_dir, "profile.yml")
      if File.file?(user_yml)
        return YAML.safe_load(File.read(user_yml)) || {}
      end

      if @ext_unit
        return {
          "name"        => @name,
          "base_agent"  => @ext_unit.spec["base_agent"],
          "work_agent"  => @ext_unit.spec["work_agent"],
          "description" => @ext_unit.spec["description"],
          "panels"      => @ext_unit.spec["panels"],
          "skills"      => @ext_unit.spec["skills"],
          "disabled_skills" => @ext_unit.spec["disabled_skills"],
          "tools"       => @ext_unit.spec["tools"],
          "tools_allow" => @ext_unit.spec["tools_allow"],
        }
      end

      raise ArgumentError, "Agent profile '#{@name}' not found. " \
        "Looked in #{user_agent_dir} and extension registry."
    end

    # Agent-specific file lookup: user override → extension prompt (system_prompt.md only).
    private def load_agent_file(filename)
      user_path = File.join(user_agent_dir, filename)
      return File.read(user_path).strip if File.exist?(user_path) && !File.zero?(user_path)

      if @ext_unit && filename == "system_prompt.md"
        prompt_abs = @ext_unit.spec["prompt_abs"]
        return File.read(prompt_abs).strip if prompt_abs && File.file?(prompt_abs)
      end

      ""
    end

    private def user_agent_dir
      File.join(USER_AGENTS_DIR, @name)
    end
  end
end
