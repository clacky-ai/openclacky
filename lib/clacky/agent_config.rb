# frozen_string_literal: true

require "yaml"
require "fileutils"
require "securerandom"

module Clacky
  # ClaudeCode environment variable compatibility layer
  # Provides configuration detection from ClaudeCode's environment variables
  module ClaudeCodeEnv
    # Environment variable names used by ClaudeCode
    ENV_API_KEY = "ANTHROPIC_API_KEY"
    ENV_AUTH_TOKEN = "ANTHROPIC_AUTH_TOKEN"
    ENV_BASE_URL = "ANTHROPIC_BASE_URL"

    # Default Anthropic API endpoint
    DEFAULT_BASE_URL = "https://api.anthropic.com"

    class << self
      # Check if any ClaudeCode authentication is configured
      def configured?
        !api_key.nil? && !api_key.empty?
      end

      # Get API key - prefer ANTHROPIC_API_KEY, fallback to ANTHROPIC_AUTH_TOKEN
      def api_key
        if ENV[ENV_API_KEY] && !ENV[ENV_API_KEY].empty?
          ENV[ENV_API_KEY]
        elsif ENV[ENV_AUTH_TOKEN] && !ENV[ENV_AUTH_TOKEN].empty?
          ENV[ENV_AUTH_TOKEN]
        end
      end

      # Get base URL from environment, or return default Anthropic API URL
      def base_url
        ENV[ENV_BASE_URL] && !ENV[ENV_BASE_URL].empty? ? ENV[ENV_BASE_URL] : DEFAULT_BASE_URL
      end

      # Get configuration as a hash (includes configured values)
      # Returns api_key and base_url (always available as there's a default)
      def to_h
        {
          "api_key" => api_key,
          "base_url" => base_url
        }.compact
      end
    end
  end

  # Clacky environment variable layer
  # Provides configuration from CLACKY_XXX environment variables
  module ClackyEnv
    # Environment variable names for default model
    ENV_API_KEY = "CLACKY_API_KEY"
    ENV_BASE_URL = "CLACKY_BASE_URL"
    ENV_MODEL = "CLACKY_MODEL"
    ENV_ANTHROPIC_FORMAT = "CLACKY_ANTHROPIC_FORMAT"

    # Environment variable names for lite model
    ENV_LITE_API_KEY = "CLACKY_LITE_API_KEY"
    ENV_LITE_BASE_URL = "CLACKY_LITE_BASE_URL"
    ENV_LITE_MODEL = "CLACKY_LITE_MODEL"
    ENV_LITE_ANTHROPIC_FORMAT = "CLACKY_LITE_ANTHROPIC_FORMAT"

    # Default model name (only for model, not base_url)
    DEFAULT_MODEL = "claude-sonnet-5-5"

    class << self
      # Check if default model is configured via environment variables
      def default_configured?
        !default_api_key.nil? && !default_api_key.empty?
      end

      # Check if lite model is configured via environment variables
      def lite_configured?
        !lite_api_key.nil? && !lite_api_key.empty?
      end

      # Get default model API key
      def default_api_key
        ENV[ENV_API_KEY] if ENV[ENV_API_KEY] && !ENV[ENV_API_KEY].empty?
      end

      # Get default model base URL (no default, must be explicitly set)
      def default_base_url
        ENV[ENV_BASE_URL] if ENV[ENV_BASE_URL] && !ENV[ENV_BASE_URL].empty?
      end

      # Get default model name
      def default_model
        ENV[ENV_MODEL] && !ENV[ENV_MODEL].empty? ? ENV[ENV_MODEL] : DEFAULT_MODEL
      end

      # Get default model anthropic_format flag
      def default_anthropic_format
        return true if ENV[ENV_ANTHROPIC_FORMAT].nil? || ENV[ENV_ANTHROPIC_FORMAT].empty?
        ENV[ENV_ANTHROPIC_FORMAT].downcase == "true"
      end

      # Get default model configuration as a hash
      def default_model_config
        {
          "type" => "default",
          "api_key" => default_api_key,
          "base_url" => default_base_url,
          "model" => default_model,
          "anthropic_format" => default_anthropic_format
        }.compact
      end

      # Get lite model API key
      def lite_api_key
        ENV[ENV_LITE_API_KEY] if ENV[ENV_LITE_API_KEY] && !ENV[ENV_LITE_API_KEY].empty?
      end

      # Get lite model base URL (no default, must be explicitly set)
      def lite_base_url
        ENV[ENV_LITE_BASE_URL] if ENV[ENV_LITE_BASE_URL] && !ENV[ENV_LITE_BASE_URL].empty?
      end

      # Get lite model name
      def lite_model
        ENV[ENV_LITE_MODEL] && !ENV[ENV_LITE_MODEL].empty? ? ENV[ENV_LITE_MODEL] : "claude-haiku-4"
      end

      # Get lite model anthropic_format flag
      def lite_anthropic_format
        return true if ENV[ENV_LITE_ANTHROPIC_FORMAT].nil? || ENV[ENV_LITE_ANTHROPIC_FORMAT].empty?
        ENV[ENV_LITE_ANTHROPIC_FORMAT].downcase == "true"
      end

      # Get lite model configuration as a hash
      def lite_model_config
        {
          "type" => "lite",
          "api_key" => lite_api_key,
          "base_url" => lite_base_url,
          "model" => lite_model,
          "anthropic_format" => lite_anthropic_format
        }.compact
      end
    end
  end

  class AgentConfig
    CONFIG_DIR = File.join(Dir.home, ".clacky")
    CONFIG_FILE = File.join(CONFIG_DIR, "config.yml")

    # Default model for ClaudeCode environment
    CLAUDE_DEFAULT_MODEL = "claude-sonnet-5-5"

    PERMISSION_MODES = [:auto_approve, :confirm_safes, :confirm_all].freeze

    # Conversation-history compression defaults. Both are user-configurable
    # via `settings.compression_threshold` / `settings.message_count_threshold`
    # in ~/.clacky/config.yml — local-model users (llama.cpp / ollama / vllm)
    # typically lower compression_threshold to fit their server's context window.
    DEFAULT_COMPRESSION_THRESHOLD = 150_000
    DEFAULT_MESSAGE_COUNT_THRESHOLD = 200

    attr_accessor :ask_user_timeout_seconds, :input_behavior, :permission_mode, :max_tokens, :verbose,
                  :enable_compression, :enable_idle_compression, :enable_prompt_caching,
                  :compression_threshold, :message_count_threshold,
                  :models, :current_model_index, :current_model_id,
                  :memory_update_enabled, :skill_evolution,
                  :max_running_agents, :max_idle_agents,
                  :default_working_dir, :pid_dir,
                  :proxy_url,
                  :clacky_license_server

    def initialize(options = {})
      @permission_mode = validate_permission_mode(options[:permission_mode])
      @input_behavior = %w[queue steer interrupt].include?(options[:input_behavior].to_s) ? options[:input_behavior].to_s : "queue"
      timeout = options.fetch(:ask_user_timeout_seconds, 20)
      @ask_user_timeout_seconds = timeout.is_a?(Integer) && timeout >= 0 ? timeout : 20
      @max_tokens = options[:max_tokens] || 16384
      @verbose = options[:verbose] || false
      @enable_compression = options[:enable_compression].nil? ? true : options[:enable_compression]
      @enable_idle_compression = options[:enable_idle_compression].nil? ? true : options[:enable_idle_compression]
      # Enable prompt caching by default for cost savings
      @enable_prompt_caching = options[:enable_prompt_caching].nil? ? true : options[:enable_prompt_caching]
      # Token threshold that triggers proactive history compression. Local models
      # (llama.cpp, ollama, vllm) often have small context windows (e.g. 64k);
      # users with such setups should lower this to avoid hitting the server-side ceiling.
      @compression_threshold = options[:compression_threshold] || DEFAULT_COMPRESSION_THRESHOLD
      # Message-count threshold that also triggers compression, independent of token count.
      # Guards against pathological histories with many tiny messages.
      @message_count_threshold = options[:message_count_threshold] || DEFAULT_MESSAGE_COUNT_THRESHOLD

      # Models configuration
      @models = options[:models] || []
      # Ensure every model has a stable runtime id — this is the single
      # invariant the rest of the system relies on. Regardless of how the
      # config was built (load from yml, direct .new in tests, add_model,
      # api_save_config), every model in @models will have an id.
      @models.each { |m| m["id"] ||= SecureRandom.uuid }

      @current_model_index = options[:current_model_index] || 0
      # Stable runtime id for the currently-selected model. Preferred over
      # @current_model_index because ids are immune to list reordering,
      # additions, and edits to model fields. Ids are injected at load time
      # and never persisted to config.yml (backward compatible with old files).
      # If caller didn't specify current_model_id, prefer the model marked
      # as `type: default` (the documented convention), falling back to
      # models[current_model_index] only if no default marker exists.
      @current_model_id = options[:current_model_id] ||
                          (@models.find { |m| m["type"] == "default" } || @models[@current_model_index])&.dig("id")

      # Memory and skill evolution configuration
      @memory_update_enabled = options[:memory_update_enabled].nil? ? true : options[:memory_update_enabled]
      @shared_settings = {
        "memory_inject_enabled" => options[:memory_inject_enabled] == true,
        "keep_awake_enabled" => options[:keep_awake_enabled] == true
      }
      # Agent used when a session is created without an explicit profile
      # (New Session page, sidebar quick-create, channel and cron sessions).
      self.default_agent = options[:default_agent]
      @skill_evolution = options[:skill_evolution] || {
        enabled: true,
        auto_create_threshold: 12,
        reflection_mode: "llm_analysis"
      }
      # Deep-symbolize keys — YAML-loaded hashes come with string keys,
      # but the rest of the codebase accesses with symbols.
      @skill_evolution = @skill_evolution.transform_keys(&:to_sym)
      @skill_evolution.transform_values! { |v| v.is_a?(Hash) ? v.transform_keys(&:to_sym) : v }

      @max_running_agents = options[:max_running_agents] || 10
      @max_idle_agents = options[:max_idle_agents] || 10

      @default_working_dir = options[:default_working_dir] || ENV["CLACKY_WORKSPACE_DIR"]
      @pid_dir = options[:pid_dir]

      # HTTP proxy policy. The user's shell ENV (HTTP_PROXY etc.) is always
      # ignored — set proxy_url here to route Clacky's outbound HTTP through
      # a proxy. Leave nil to go direct.
      @proxy_url = options[:proxy_url]
      @clacky_license_server = options[:clacky_license_server]

      # Per-session virtual model overlay.
      # When set, #current_model returns a *merged* hash (the resolved @models
      # entry merged with this overlay) without mutating the shared @models
      # array. Used by fork_subagent's virtual-lite path so a forked subagent
      # can run on different credentials (e.g. Haiku instead of Opus) without
      # polluting the parent agent's shared @models hashes.
      # Keys honored: "api_key", "base_url", "model", "anthropic_format".
      # @return [Hash, nil]
      @virtual_model_overlay = options[:virtual_model_overlay]

      # Per-session sub-model override. Persists across restarts via the
      # session file. Independent of @virtual_model_overlay (which is for
      # short-lived subagent forks). Used by the WebUI sub-model switcher
      # to pin a session to e.g. "dsk-deepseek-v4-pro" while the underlying
      # card still says "abs-claude-sonnet-5". Only the "model" key is
      # honored — sub-model switching never changes credentials.
      @session_model_overlay = options[:session_model_overlay]
    end

    # Load configuration from file
    def self.load(config_file = CONFIG_FILE)
      # Load from config file first
      if File.exist?(config_file)
        data = YAML.load_file(config_file)
      else
        data = nil
      end

      # Extract settings from hash-format config (new format).
      # Old flat-array configs have no settings section — all defaults.
      loaded_settings = {}
      if data.is_a?(Hash) && data["settings"].is_a?(Hash)
        loaded_settings = data["settings"]
      end

      # Parse models from config
      models = parse_models(data)

      # Priority: config file > CLACKY_XXX env vars > ClaudeCode env vars
      if models.empty?
        # Try CLACKY_XXX environment variables first
        if ClackyEnv.default_configured?
          models << ClackyEnv.default_model_config
        # ClaudeCode (Anthropic) environment variable support is disabled
        # elsif ClaudeCodeEnv.configured?
        #   models << {
        #     "type" => "default",
        #     "api_key" => ClaudeCodeEnv.api_key,
        #     "base_url" => ClaudeCodeEnv.base_url,
        #     "model" => CLAUDE_DEFAULT_MODEL,
        #     "anthropic_format" => true
        #   }
        end

        # Add CLACKY_LITE_XXX if configured (only when loading from env)
        if ClackyEnv.lite_configured?
          models << ClackyEnv.lite_model_config
        end
      else
        # Config file exists, but check if we need to add env-based models
        # Only add if no model with that type exists
        has_default = models.any? { |m| m["type"] == "default" }
        has_lite = models.any? { |m| m["type"] == "lite" }

        # Add CLACKY default if not in config and env is set
        if !has_default && ClackyEnv.default_configured?
          models << ClackyEnv.default_model_config
        end

        # Add CLACKY lite if not in config and env is set
        if !has_lite && ClackyEnv.lite_configured?
          models << ClackyEnv.lite_model_config
        end

        # Ensure at least one model has type: default
        # If no model has type: default, assign it to the first model
        unless models.any? { |m| m["type"] == "default" }
          models.first["type"] = "default" if models.any?
        end
      end

      # Auto-inject lite model from provider preset is **no longer materialized
      # into @models**. Lite is now a virtual, on-demand view derived from the
      # currently-selected primary model — see `#lite_model_config_for_current`.
      # This keeps @models a clean "list of user-facing models" and lets the
      # lite companion track the current model at runtime, rather than being
      # frozen at load time to whichever model happened to be the default.
      #
      # Legacy note: prior versions injected an entry here with
      # `auto_injected: true`. That flag is still honored in to_yaml for
      # safety (never persisted), but new injections never happen.

      # Ensure every model has a stable runtime id — covers env-injected
      # models (CLACKY_XXX, CLAUDE_XXX) that don't go through parse_models.
      # Ids are NOT persisted to config.yml (see to_yaml).
      models.each { |m| m["id"] ||= SecureRandom.uuid }

      # Find the index of the model marked as "default" (type: default)
      # Fall back to 0 if no model has type: default
      default_index = models.find_index { |m| m["type"] == "default" } || 0
      default_id = models[default_index] && models[default_index]["id"]

      # Build constructor args from loaded settings (new hash-format config)
      # plus the parsed models. Only pass settings that have explicit values;
      # omitted keys get their default from AgentConfig#initialize.
      constructor_args = {
        models: models,
        current_model_index: default_index,
        current_model_id: default_id
      }
      CONFIG_SETTINGS_KEYS.each do |key|
        if loaded_settings.key?(key)
          constructor_args[key.to_sym] = loaded_settings[key]
        end
      end

      instance = new(**constructor_args)
      instance.derive_media_models!
      instance
    end

    # Auto-injection of provider-preset lite models into @models has been
    # removed. Lite is now a virtual, on-demand role derived per-call from
    # the currently-active primary model — see the instance method
    # `#lite_model_config_for_current`. This class-level helper is kept as
    # a no-op stub purely so older call sites (if any remain) don't blow up;
    # it will be dropped in a future release.
    private_class_method def self.inject_provider_lite_model(_models)
      # no-op: lite is now a virtual view, not a materialized @models entry
    end

    # Create a per-session copy of this config.
    #
    # Plan B (shared models): we deliberately share the SAME @models array
    # reference with all sessions (no deep clone). This is the key design
    # decision that keeps session and global views in sync:
    #   - User adds a model in Settings → every live session sees it instantly.
    #   - User edits api_key/base_url → every live session's next API call
    #     picks up the new credentials (via current_model lookup).
    #   - Model ids are stable across edits, so each session's
    #     @current_model_id continues to resolve correctly.
    #
    # Per-session state that MUST stay isolated (permission_mode,
    # @current_model_id, @current_model_index, fallback state) are scalar
    # copies via `dup` and don't leak between sessions.
    #
    # Before Plan B, sessions held deep-copied @models — which silently
    # diverged from the global list any time the user added/edited a model
    # in Settings, producing bugs like "Failed to switch model" for newly
    # added models on Windows and Linux. See http_server.rb#api_switch_session_model
    # and http_server.rb#api_save_config for the companion logic.
    DEFAULT_AGENT = "general"

    attr_reader :default_agent

    def default_agent=(value)
      id = value.to_s.strip
      @default_agent = id.empty? ? DEFAULT_AGENT : id
    end

    def deep_copy
      # dup gives us a new AgentConfig with independent scalar ivars but
      # the same @models and @shared_settings references — exactly what we want.
      copy = dup
      # But @virtual_model_overlay must be independent: a forked subagent
      # setting/clearing its own overlay must NOT leak into the parent.
      # (dup copies the ivar reference; an unset overlay is nil which is
      # already independent, but an active overlay must be cloned.)
      if @virtual_model_overlay
        copy.instance_variable_set(:@virtual_model_overlay, @virtual_model_overlay.dup)
      end
      if @session_model_overlay
        copy.instance_variable_set(:@session_model_overlay, @session_model_overlay.dup)
      end
      copy
    end

    def save(config_file = CONFIG_FILE)
      config_dir = File.dirname(config_file)
      FileUtils.mkdir_p(config_dir)
      File.write(config_file, to_yaml)
      FileUtils.chmod(0o600, config_file)
      Clacky::ProxyConfig.reset_cache! if defined?(Clacky::ProxyConfig)
    end

    # Re-read config.yml from disk and apply it to this instance in place.
    #
    # Two invariants make this safe for a running server:
    #   1. @models is mutated with #replace, never reassigned — every session
    #      built via #deep_copy shares that array by design (see #deep_copy).
    #   2. Model ids are regenerated on every load and are not persisted, so
    #      fresh entries inherit the id of the matching old entry (same model
    #      name + base_url). Otherwise every session's @current_model_id
    #      would dangle after a reload.
    #
    # Returns true when applied, false when the file could not be parsed —
    # in-memory config is left untouched rather than wiped.
    def reload!(config_file = CONFIG_FILE)
      fresh = self.class.load(config_file)

      fresh.models.each do |m|
        previous = find_model_by_name_and_url(m["model"], m["base_url"])
        m["id"] = previous["id"] if previous
      end

      @models.replace(fresh.models)

      CONFIG_SETTINGS_KEYS.each do |key|
        send("#{key}=", fresh.send(key))
      end

      # A session may have been pinned to a model the user just deleted.
      unless @models.any? { |m| m["id"] == @current_model_id }
        fallback = find_model_by_type("default") || @models.first
        @current_model_id    = fallback && fallback["id"]
        @current_model_index = fallback ? @models.index(fallback).to_i : 0
      end

      Clacky::ProxyConfig.reset_cache! if defined?(Clacky::ProxyConfig)
      true
    rescue StandardError => e
      Clacky::Logger.warn("[AgentConfig] reload! failed: #{e.class}: #{e.message}") if defined?(Clacky::Logger)
      false
    end

    # Convert to YAML format (top-level array)
    # Auto-injected lite models (auto_injected: true) are excluded from persistence —
    # they are regenerated at load time from the provider preset.
    # Runtime-only fields (id, auto_injected) are stripped before writing so
    # config.yml remains backward compatible with users on older versions.
    RUNTIME_ONLY_FIELDS = %w[id auto_injected].freeze

    # Settings keys that are persisted to config.yml.
    # These map directly to AgentConfig accessors.
    CONFIG_SETTINGS_KEYS = %w[
      enable_compression enable_idle_compression enable_prompt_caching
      compression_threshold message_count_threshold
      memory_update_enabled memory_inject_enabled keep_awake_enabled default_agent input_behavior ask_user_timeout_seconds
      skill_evolution max_running_agents max_idle_agents
      default_working_dir pid_dir
      proxy_url clacky_license_server
    ].freeze

    # Settings every live session must observe at once. A session config is a
    # deep_copy snapshot, so these live in @shared_settings, which dup shares by
    # reference like @models.
    SHARED_SETTINGS_KEYS = %w[memory_inject_enabled keep_awake_enabled].freeze

    SHARED_SETTINGS_KEYS.each do |key|
      define_method(key) { @shared_settings[key] }
      define_method("#{key}=") { |value| @shared_settings[key] = value }
    end

    # Serialize the current agent configuration to YAML.
    # Outputs a hash with "settings" and "models" keys (new format).
    # Backward compatibility: old flat-array format is still readable by .load.
    def to_yaml
      persistable_models = @models.reject { |m| m["auto_injected"] }.map do |m|
        m.reject { |k, _| RUNTIME_ONLY_FIELDS.include?(k) }
      end
      settings = {
        "input_behavior" => @input_behavior,
        "ask_user_timeout_seconds" => @ask_user_timeout_seconds,
        "enable_compression" => @enable_compression,
        "enable_idle_compression" => @enable_idle_compression,
        "enable_prompt_caching" => @enable_prompt_caching,
        "compression_threshold" => @compression_threshold,
        "message_count_threshold" => @message_count_threshold,
        "memory_update_enabled" => @memory_update_enabled,
        "memory_inject_enabled" => memory_inject_enabled,
        "keep_awake_enabled" => keep_awake_enabled,
        "default_agent" => @default_agent,
        "skill_evolution" => @skill_evolution,
        "max_running_agents" => @max_running_agents,
        "max_idle_agents" => @max_idle_agents,
        "default_working_dir" => @default_working_dir,
        "pid_dir" => @pid_dir,
        "proxy_url" => @proxy_url,
        "clacky_license_server" => @clacky_license_server
      }
      YAML.dump("settings" => settings, "models" => persistable_models)
    end

    # Check if any model is configured
    def models_configured?
      !@models.empty? && !current_model.nil?
    end

    # NOTE: current_model is defined below (near the id-aware lookup path)
    # — the earlier duplicate definition was removed. Ruby silently picks the
    # last definition, but keeping only one avoids confusion.

    # Get model by index
    def get_model(index)
      @models[index]
    end

    # Switch the current session to a specific model, identified by its
    # stable runtime id.
    #
    # This is a **per-session** operation:
    #   - Updates this AgentConfig's `@current_model_id` (primary truth)
    #   - Updates `@current_model_index` for back-compat observers
    #   - Does NOT mutate the shared `@models` array's `type: "default"`
    #     marker. The "default model" is a global setting (initial model
    #     for new sessions) and is only changed via the Settings UI
    #     "save config" flow (`api_save_config`).
    #
    # @param id [String] the model's runtime id (see parse_models)
    # @return [Boolean] true if switched, false if id not found
    def switch_model_by_id(id)
      return false if id.nil? || id.to_s.empty?

      index = @models.find_index { |m| m["id"] == id }
      return false if index.nil?

      previous_id = @current_model_id
      @current_model_id = id
      @current_model_index = index

      @session_model_overlay = nil if previous_id != id

      true
    end

    # Switch to a model by its display name (fuzzy match, case-insensitive).
    #
    # @param name [String] the model name to search for (e.g. "gpt-5.3-codex")
    # @return [Boolean] true if switched, false if name not found
    def switch_model_by_name(name)
      return false if name.nil? || name.to_s.strip.empty?

      name_str = name.to_s.strip.downcase
      index = @models.find_index { |m| m["model"].to_s.downcase == name_str }
      return false if index.nil?

      @current_model_id = @models[index]["id"]
      @current_model_index = index

      true
    end

    # Set the **global** default model marker (`type: "default"`).
    #
    # This is separate from `switch_model_by_id`:
    #   - `switch_model_by_id` only changes this session's current model.
    #   - `set_default_model_by_id` mutates the shared `@models` array by
    #     moving the `type: "default"` marker to the given model.
    #
    # Use cases:
    #   - CLI (single-session): when the user picks a model, we both switch
    #     this session AND update the global default so future CLI launches
    #     use the same model. Caller must `save` to persist.
    #   - Web UI Settings save flow: also uses this (via payload).
    #
    # Do NOT call from per-session model switching in multi-session contexts
    # (Web UI session-level switch), since it would leak into other sessions
    # and change what new sessions start with.
    #
    # Only one model may carry `type: "default"` at a time — this method
    # clears the marker on any other model that had it.
    #
    # Note: if the target model currently has `type: "lite"`, this method
    # will overwrite it with `"default"`. That matches the existing
    # single-slot `type` field semantics in the codebase.
    #
    # @param id [String] the model's runtime id
    # @return [Boolean] true if marker was moved, false if id not found
    def set_default_model_by_id(id)
      return false if id.nil? || id.to_s.empty?

      target = @models.find { |m| m["id"] == id }
      return false if target.nil?

      # Clear existing default marker(s) — there should only be one, but
      # be defensive in case of corrupted config.
      @models.each do |m|
        next if m["id"] == id
        m.delete("type") if m["type"] == "default"
      end

      target["type"] = "default"
      true
    end

    # Model entries the user can actually chat with.
    #
    # `type` doubles as a record discriminator: `default`/`lite` tag a chat
    # model's role, while the media/ocr kinds mark sidecar capability configs
    # that only the dedicated media UI should surface. Every model switcher
    # (CLI, IM, Web UI) must go through here so the rule lives in one place.
    def chat_models
      @models.select { |m| self.class.chat_model?(m) }
    end

    # @param entry [Hash, nil]
    def self.chat_model?(entry)
      return false unless entry
      return false if entry["auto_injected"]

      !Clacky::Providers::SIDECAR_KINDS.include?(entry["type"].to_s)
    end

    # List all chat model names
    def model_names
      chat_models.map { |m| m["model"] }
    end

    # Get API key for current model
    def api_key
      current_model&.dig("api_key")
    end

    # Set API key for current model.
    # When a virtual overlay is active, writes into the overlay (not the
    # shared @models hash) to keep session-level isolation.
    def api_key=(value)
      return unless resolve_current_model_entry
      if @virtual_model_overlay
        @virtual_model_overlay["api_key"] = value
      else
        resolve_current_model_entry["api_key"] = value
      end
    end

    # Get base URL for current model
    def base_url
      current_model&.dig("base_url")
    end

    # Set base URL for current model (overlay-aware; see #api_key=).
    def base_url=(value)
      return unless resolve_current_model_entry
      if @virtual_model_overlay
        @virtual_model_overlay["base_url"] = value
      else
        resolve_current_model_entry["base_url"] = value
      end
    end

    # Get model name for current model
    def model_name
      current_model&.dig("model")
    end

    # Set model name for current model (overlay-aware; see #api_key=).
    def model_name=(value)
      return unless resolve_current_model_entry
      if @virtual_model_overlay
        @virtual_model_overlay["model"] = value
      else
        resolve_current_model_entry["model"] = value
      end
    end

    # Check if should use Anthropic format for current model
    def anthropic_format?
      current_model&.dig("anthropic_format") || false
    end

    # Explicit user-selected API format for the current model, or nil when
    # unset (auto: follow provider preset resolution).
    def api_format
      value = current_model&.dig("api_format")
      value.nil? || value.to_s.strip.empty? ? nil : value.to_s
    end

    # Check if current model uses Bedrock Converse API (ABSK key prefix or abs- model prefix)
    def bedrock?
      Clacky::MessageFormat::Bedrock.bedrock_api_key?(api_key.to_s, model_name.to_s)
    end

    # Add a new model configuration
    def add_model(model:, api_key:, base_url:, anthropic_format: false, api_format: nil, type: nil,
                  remark: nil)
      @models << {
        "id" => SecureRandom.uuid,
        "api_key" => api_key,
        "base_url" => base_url,
        "model" => model,
        "anthropic_format" => anthropic_format,
        "api_format" => api_format,
        "type" => type,
        "remark" => remark
      }.compact
    end

    # Raw accessor - returns the stored model entry without mode-aware filtering.
    # For media/ocr: does NOT check mode field, only legacy disabled flag.
    # Mode-aware callers should use #effective_media_entry / #effective_ocr_entry.
    # HTTP server uses this to read raw entries for saved_custom / api_key masking.
    def find_model_by_type(type)
      kind = type.to_s
      if Clacky::Providers::MEDIA_KINDS.include?(kind)
        entry = @models.find { |m| m["type"] == kind }
        return nil if entry && entry["disabled"]
        if entry && entry["base_url"].to_s.strip != "" && entry["api_key"].to_s.strip != ""
          return entry
        end
        return derive_media_model(kind, model_override: entry && entry["model"])
      end
      if kind == "ocr"
        entry = @models.find { |m| m["type"] == "ocr" }
        return nil if entry && entry["disabled"]
        if entry && entry["base_url"].to_s.strip != "" && entry["api_key"].to_s.strip != ""
          return entry
        end
        return derive_ocr_model(model_override: entry && entry["model"])
      end
      @models.find { |m| m["type"] == type }
    end

    # Everything Client.new needs from the current card; also the staleness key for a live Client.
    def client_options
      entry = current_model
      {
        api_key: resolved_api_key(entry),
        base_url: base_url,
        model: model_name,
        anthropic_format: anthropic_format?,
        api_format: api_format,
        provider_id: provider_id_for(entry),
        capabilities: entry && entry["capabilities"]
      }
    end

    # OAuth-backed entries persist an empty api_key — the access token lives in
    # the credential store, not the YAML. Resolving it here keeps agent, CLI and
    # the web connection test on one path. A missing or unreadable grant falls
    # back to the stored key so the caller surfaces the upstream 401 instead of
    # silently sending an empty credential.
    #
    # The entry's own base_url decides whether it is subscription-backed: the
    # provider id cannot tell the two modes apart once a provider offers both
    # (Kimi serves key mode and subscription mode on different domains).
    def resolved_api_key(entry)
      if entry && Clacky::Providers.oauth_config_for_base_url(entry["base_url"])
        provider_id = provider_id_for(entry)
        if provider_id
          token = Clacky::OAuth::Registry.token_manager(provider_id).access_token
          return token unless token.to_s.empty?
        end
      end

      entry_key = entry && entry["api_key"]
      return entry_key unless entry_key.to_s.empty?

      # Virtual lite rows carry no key of their own; the primary's key is theirs to borrow.
      api_key
    end

    # Why a row can end up credential-less, in the user's own terms: a
    # subscription row keeps its token in the OAuth store, so pointing that user
    # at /config sends them somewhere that cannot fix it.
    def missing_credential_hint
      if Clacky::Providers.oauth_config_for_base_url(base_url)
        "Subscription login expired. Re-authorize this provider under Settings → Models."
      else
        "API key is not configured! Please run /config to set up your API key."
      end
    end

    # Resolve the provider id for a model entry. An explicit `provider_id`
    # naming a known preset wins over base_url/api_key heuristics — that lets
    # a custom base_url inherit a preset's lineup (media sidecars, OCR models,
    # capabilities) without the URL having to match the preset exactly.
    def provider_id_for(entry)
      return nil unless entry

      pid = entry["provider_id"]
      return pid if Clacky::Providers.preset?(pid)

      Clacky::Providers.resolve_provider(
        base_url: entry["base_url"],
        api_key:  entry["api_key"]
      )
    end

    # Find the API key to use for DeepSeek web search / page fetch.
    # Resolution order:
    #   1. Explicit key stored in ~/.clacky/search.yml, when DeepSeek is selected
    #   2. Key from the model in use, when its provider declares deepseek_web_tools
    #   3. Key from any other configured model declaring the same capability
    #   4. nil if none is configured
    def deepseek_web_key
      if Clacky::SearchConfig.deepseek_web?
        explicit = Clacky::SearchConfig.key.to_s.strip
        return explicit unless explicit.empty?
      end

      entry = web_tool_candidates.find do |m|
        next false unless m.is_a?(Hash)
        next false if m["api_key"].to_s.strip.empty?
        Clacky::Providers.deepseek_web_tools?(provider_id_for(m))
      end
      entry ? entry["api_key"].to_s.strip : nil
    end

    # True when the paid DeepSeek web tools are usable: they are the selected
    # search provider and a key could be resolved.
    def deepseek_web_ready?
      return false unless Clacky::SearchConfig.deepseek_web?

      !deepseek_web_key.to_s.strip.empty?
    rescue StandardError
      false
    end

    # Endpoint base URL for DeepSeek web tools given the resolved key.
    # If the key belongs to an OpenClacky model entry (or starts with clacky-),
    # route to that model's base_url so the platform gateway can proxy and bill
    # through the unified balance. Otherwise direct to DeepSeek official.
    def deepseek_web_base_url(resolved_key = nil)
      key = resolved_key || deepseek_web_key
      default_url = Clacky::DeepSeekWebTools::DEFAULT_BASE_URL
      return default_url if key.nil? || key.empty?

      matching = web_tool_candidates.find { |m| m.is_a?(Hash) && m["api_key"].to_s.strip == key }
      if matching
        pid = provider_id_for(matching)
        if pid == Clacky::Providers::OPENCLACKY_ID && matching["base_url"].to_s.strip != ""
          return matching["base_url"].to_s.chomp("/")
        end
      elsif key.start_with?("clacky-")
        return Clacky::Providers::PRESETS.fetch(Clacky::Providers::OPENCLACKY_ID)["base_url"].chomp("/")
      end

      default_url
    end

    # Current model first (so a session-level switch or overlay wins), then the
    # rest of the configured models as fallback.
    private def web_tool_candidates
      current = current_model
      current ? [current] + @models : @models
    end

    private def derive_media_model(kind, model_override: nil)
      anchor = current_model || find_model_by_type("default")
      return nil unless anchor

      provider_id = provider_id_for(anchor)
      return nil unless provider_id

      if model_override && !model_override.to_s.strip.empty?
        available = Clacky::Providers.media_models(provider_id, kind)
        if available.include?(model_override)
          model_name = model_override
        else
          model_name = Clacky::Providers.default_media_model(provider_id, kind)
        end
      else
        model_name = Clacky::Providers.default_media_model(provider_id, kind)
      end
      return nil if model_name.nil? || model_name.to_s.empty?

      {
        "model"         => model_name,
        "base_url"      => anchor["base_url"],
        "api_key"       => anchor["api_key"],
        "type"          => kind,
        "auto_injected" => true
      }
    end

    # Kept as a no-op for backward compatibility. Media auto entries are
    # now derived virtually on read; nothing is materialized into @models.
    def derive_media_models!
      @models.reject! { |m| m["auto_injected"] && Clacky::Providers::MEDIA_KINDS.include?(m["type"].to_s) }
    end

    private def sidecar_off?(entry)
      entry && (entry["disabled"] || entry["mode"] == "off")
    end

    private def sidecar_custom?(entry)
      entry &&
        entry["base_url"].to_s.strip != "" &&
        entry["api_key"].to_s.strip != "" &&
        entry["mode"] != "auto"
    end

    def effective_media_entry(kind)
      kind = kind.to_s
      raw_entry = @models.find { |m| m["type"] == kind }
      return nil if sidecar_off?(raw_entry)

      is_custom = sidecar_custom?(raw_entry)
      override_model = raw_entry && !is_custom ? raw_entry["model"] : nil
      return raw_entry if is_custom

      if kind == "video_understanding" && override_model.to_s.strip.empty?
        primary = derive_primary_video_model
        return primary if primary
      end

      derive_media_model(kind, model_override: override_model)
    end

    # Derive a native video entry from the model the session is running on.
    # Mirrors #derive_ocr_model: when the primary model reads video itself
    # there is no sidecar hop, so the anchor entry is returned with
    # "primary" => true. nil when the model is not video-capable.
    private def derive_primary_video_model
      anchor = current_model || find_model_by_type("default")
      return nil unless anchor

      provider_id = provider_id_for(anchor)
      return nil unless provider_id
      return nil unless Clacky::Providers.supports?(provider_id, :video, model_name: anchor["model"])

      {
        "model"         => anchor["model"],
        "base_url"      => anchor["base_url"],
        "api_key"       => anchor["api_key"],
        "type"          => "video_understanding",
        "auto_injected" => true,
        "primary"       => true
      }
    end

    def effective_ocr_entry
      raw_entry = @models.find { |m| m["type"] == "ocr" }
      return nil if sidecar_off?(raw_entry)

      is_custom = sidecar_custom?(raw_entry)
      override_model = raw_entry && !is_custom ? raw_entry["model"] : nil

      is_custom ? raw_entry : derive_ocr_model(model_override: override_model)
    end

    # Derive an OCR sidecar model entry from the default model's provider.
    # Resolution order:
    #   1. If the default model itself supports vision → return the default
    #      directly (zero-overhead path; no separate sidecar call needed).
    #   2. Otherwise look up the provider's default_ocr_model (or honour
    #      model_override if it's a vision-capable model on that provider).
    #   3. nil when the provider has no vision-capable lineup at all
    #      (e.g. DeepSeek V4) — caller falls back to today's "no vision" UX.
    private def derive_ocr_model(model_override: nil)
      # Anchor on the model the session is *actually* running on, not the
      # yml `type: default` marker — those diverge whenever the user
      # switches model mid-session (e.g. opus → deepseek).
      anchor = current_model || find_model_by_type("default")
      return nil unless anchor

      provider_id = provider_id_for(anchor)
      return nil unless provider_id

      if Clacky::Providers.supports?(provider_id, :vision, model_name: anchor["model"])
        return {
          "model"         => anchor["model"],
          "base_url"      => anchor["base_url"],
          "api_key"       => anchor["api_key"],
          "type"          => "ocr",
          "auto_injected" => true,
          "primary"       => true
        }
      end

      candidates = Clacky::Providers.ocr_models(provider_id)
      model_name = if model_override && candidates.include?(model_override)
                     model_override
                   else
                     Clacky::Providers.default_ocr_model(provider_id)
                   end
      return nil if model_name.nil? || model_name.to_s.empty?

      {
        "model"         => model_name,
        "base_url"      => anchor["base_url"],
        "api_key"       => anchor["api_key"],
        "type"          => "ocr",
        "auto_injected" => true
      }
    end

    # Returns the configured/derived media model entry for `kind`, plus a
    # hint about its source. UI uses this to render the tri-state control.
    # @param kind [String] one of "image" / "video" / "audio"
    # @return [Hash{String=>Object}] keys:
    #   "configured" [Boolean]            — anything available?
    #   "source"     [String]             — "off" | "auto" | "custom"
    #   "model"      [String, nil]
    #   "base_url"   [String, nil]
    #   "provider"   [String, nil]        — provider id
    #   "available"  [Array<String>]      — auto-source candidates from preset
    def media_state(kind)
      kind = kind.to_s
      raw_entry = @models.find { |m| m["type"] == kind }

      if sidecar_off?(raw_entry)
        default = find_model_by_type("default")
        default_provider = default && provider_id_for(default)
        available = default_provider ? Clacky::Providers.media_models(default_provider, kind) : []
        aliases  = default_provider ? Clacky::Providers.media_model_aliases(default_provider, kind) : {}
        return {
          "configured" => false,
          "source"     => "off",
          "model"      => nil,
          "base_url"   => nil,
          "provider"   => nil,
          "primary"    => false,
          "available"  => available,
          "aliases"    => aliases,
          "stale"      => false
        }
      end

      is_custom = sidecar_custom?(raw_entry)
      override_model = raw_entry && !is_custom ? raw_entry["model"] : nil
      entry = effective_media_entry(kind)

      provider_id = if entry
                      provider_id_for(entry)
                    end

      available_provider_id = if is_custom
                                provider_id
                              else
                                default = find_model_by_type("default")
                                default && provider_id_for(default)
                              end
      available = available_provider_id ? Clacky::Providers.media_models(available_provider_id, kind) : []
      aliases   = available_provider_id ? Clacky::Providers.media_model_aliases(available_provider_id, kind) : {}

      stale = !!(override_model && entry && entry["model"] != override_model)

      {
        "configured" => !entry.nil?,
        "source"     => is_custom ? "custom" : (entry ? "auto" : "off"),
        "model"      => entry && entry["model"],
        "base_url"   => entry && entry["base_url"],
        "provider"   => provider_id,
        "primary"    => !!(entry && entry["primary"]),
        "available"  => available,
        "aliases"    => aliases,
        "stale"      => stale,
        "requested_model" => stale ? override_model : nil
      }
    end

    # Tri-state introspection for the OCR sidecar — mirrors #media_state shape
    # so the Settings UI can reuse the same row component.
    # @return [Hash{String=>Object}] keys:
    #   "configured" — anything available (auto or custom)
    #   "source"     — "off" | "auto" | "custom"
    #   "primary"    — true when auto resolves to the default model itself
    #                  (no sidecar call needed)
    #   "model"/"base_url"/"provider"/"available"
    def ocr_state
      raw_entry = @models.find { |m| m["type"] == "ocr" }

      default = find_model_by_type("default")
      default_provider = default && provider_id_for(default)
      available = default_provider ? Clacky::Providers.ocr_models(default_provider) : []

      if sidecar_off?(raw_entry)
        # A disabled OCR sidecar only means "no separate vision model"; it must
        # not override the fact that the chat model may handle images itself.
        anchor = current_model || default
        anchor_provider = anchor && provider_id_for(anchor)
        if anchor && anchor_provider &&
           Clacky::Providers.supports?(anchor_provider, :vision, model_name: anchor["model"])
          return {
            "configured" => true,
            "source"     => "primary",
            "model"      => anchor["model"],
            "base_url"   => anchor["base_url"],
            "provider"   => anchor_provider,
            "primary"    => true,
            "available"  => available
          }
        end
        return {
          "configured" => false,
          "source"     => "off",
          "model"      => nil,
          "base_url"   => nil,
          "provider"   => nil,
          "primary"    => false,
          "available"  => available
        }
      end

      is_custom = sidecar_custom?(raw_entry)
      override_model = raw_entry && !is_custom ? raw_entry["model"] : nil

      entry = if is_custom
                raw_entry
              else
                derive_ocr_model(model_override: override_model)
              end

      provider_id = if entry
                      provider_id_for(entry)
                    end

      {
        "configured" => !entry.nil?,
        "source"     => is_custom ? "custom" : (entry ? "auto" : "off"),
        "model"      => entry && entry["model"],
        "base_url"   => entry && entry["base_url"],
        "provider"   => provider_id,
        "primary"    => !!(entry && entry["primary"]),
        "available"  => available
      }
    end

    # Find model by composite key (model name + base_url).
    # Used when restoring a session to match its original model without relying
    # on the runtime-only id (which changes on every process restart).
    # base_url is optional for backward compatibility with sessions saved
    # before base_url was persisted.
    # @param model_name [String] the model's "model" field (e.g. "dsk-deepseek-v4-pro")
    # @param base_url [String, nil] the model's "base_url" field
    # @return [Hash, nil] the matching model entry or nil
    def find_model_by_name_and_url(model_name, base_url = nil)
      @models.find do |m|
        m["model"] == model_name &&
          (base_url.nil? || m["base_url"] == base_url)
      end
    end

    # Get the default model (type: default)
    # Falls back to current_model for backward compatibility
    def default_model
      find_model_by_type("default") || current_model
    end

    # Explicit lite model entry (type: "lite") — only present when the user
    # configured `CLACKY_LITE_*` environment variables. Returns nil otherwise.
    #
    # This is the "user override" path. The preferred way for subagents to
    # obtain a lite model is `#lite_model_config_for_current`, which falls
    # back to this method when an explicit lite exists.
    def lite_model
      find_model_by_type("lite")
    end

    # Return a *complete* lite model config hash for the currently-active
    # primary model, or nil if none is available.
    #
    # Resolution order:
    #   1. Explicit user-configured lite (type: "lite", from CLACKY_LITE_*
    #      env vars). Wins over provider presets so power users retain full
    #      control.
    #   2. Provider preset: look up the current model's provider, consult its
    #      per-family `lite_models` table (e.g. openclacky: Claude → Haiku,
    #      DeepSeek V4-pro → DeepSeek V4-flash). If matched, return a virtual
    #      hash that reuses the current model's api_key / base_url — only
    #      the model name (and anthropic_format, if provider-specific) differ.
    #   3. nil — either the provider has no lite mapping for this primary
    #      (e.g. the current model is already lite-class like Haiku), or the
    #      provider is unknown. Callers should treat this as "no lite
    #      available; use the primary as-is".
    #
    # The returned hash is **not** added to @models. It's consumed directly
    # by `Agent#fork_subagent(model: "lite")`, which applies the fields to
    # the forked config. This means:
    #   - Switching the primary model automatically changes which lite is
    #     used, with zero additional bookkeeping.
    #   - @models stays a clean list of user-facing models (no phantom
    #     auto-injected entries cluttering the model picker in the UI).
    #
    # @return [Hash, nil] a hash with keys api_key, base_url, model,
    #   anthropic_format, plus an "id" of the form "lite:<primary_id>" for
    #   logging/debugging; nil if no lite is resolvable.
    def lite_model_config_for_current
      # 1) Explicit user-configured lite wins
      explicit = find_model_by_type("lite")
      return explicit if explicit

      # 2) Provider preset derivation
      primary = current_model
      return nil unless primary && primary["base_url"] && primary["model"]

      # Resolve provider via explicit provider_id first, then base_url and
      # the clacky-* api_key fallback for local-debug / self-hosted proxies.
      provider_id = provider_id_for(primary)
      return nil unless provider_id

      lite_name = Clacky::Providers.lite_model(provider_id, primary["model"])
      return nil unless lite_name

      # If the current primary IS already a lite-class model, skip.
      return nil if lite_name == primary["model"]

      {
        "id"               => "lite:#{primary["id"]}",
        "type"             => "lite",
        "api_key"          => primary["api_key"],
        "base_url"         => primary["base_url"],
        "model"            => lite_name,
        "anthropic_format" => primary["anthropic_format"] || false,
        "virtual"          => true  # marker: not a real @models entry
      }
    end

    # How long to stay on the fallback model before probing the primary again.
    FALLBACK_COOLING_OFF_SECONDS = 30 * 60  # 30 minutes

    # Look up the fallback model name for the given model name.
    # Uses the provider preset's fallback_models table.
    # Returns nil if no fallback is configured for this model.
    # @param model_name [String] the primary model name (e.g. "abs-claude-sonnet-5")
    # @return [String, nil]
    def fallback_model_for(model_name)
      m = current_model
      return nil unless m

      provider_id = provider_id_for(m)
      return nil unless provider_id

      Clacky::Providers.fallback_model(provider_id, model_name)
    end

    # Switch to fallback model and start the cooling-off clock.
    # Idempotent — calling again while already in :fallback_active renews the timestamp.
    # @param fallback_model_name [String] the fallback model to use
    def activate_fallback!(fallback_model_name)
      @fallback_state = :fallback_active
      @fallback_since = Time.now
      @fallback_model  = fallback_model_name
    end

    # Called at the start of every call_llm.
    # If cooling-off has expired, transition from :fallback_active → :probing
    # so the next request will silently test the primary model.
    # No-op in any other state.
    def maybe_start_probing
      return unless @fallback_state == :fallback_active
      return unless @fallback_since && (Time.now - @fallback_since) >= FALLBACK_COOLING_OFF_SECONDS

      @fallback_state = :probing
    end

    # Called when a successful API response is received.
    # If we were :probing (testing primary after cooling-off), this confirms
    # the primary model is healthy again and resets everything.
    # No-op in :primary_ok or :fallback_active states.
    def confirm_fallback_ok!
      return unless @fallback_state == :probing

      @fallback_state = nil
      @fallback_since = nil
      @fallback_model = nil
    end

    # Returns true when a fallback model is currently being used
    # (:fallback_active or :probing states).
    def fallback_active?
      @fallback_state == :fallback_active || @fallback_state == :probing
    end

    # Returns true only when we are silently probing the primary model.
    def probing?
      @fallback_state == :probing
    end

    # The effective model name to use for API calls.
    # - :primary_ok / nil → configured model_name (primary)
    # - :fallback_active   → fallback model
    # - :probing           → configured model_name (trying primary silently)
    def effective_model_name
      case @fallback_state
      when :fallback_active
        @fallback_model || model_name
      else
        # :primary_ok (nil) and :probing both use the primary model
        model_name
      end
    end

    # Get current model configuration.
    #
    # Resolution order:
    #   1. @current_model_id (primary source of truth — stable across list edits)
    #   2. type: default (for config.yml that sets a default explicitly)
    #   3. @current_model_index (back-compat for very old code paths)
    def current_model
      return nil if @models.empty?

      resolved = resolve_current_model_entry
      return nil unless resolved

      # Merge order (low → high): base entry, session-level sub-model override,
      # then short-lived subagent overlay. Both layers are kept separate so
      # a subagent fork can stack its own credentials on top of an active
      # sub-model pin without erasing it.
      merged = resolved
      if @session_model_overlay && !@session_model_overlay.empty?
        merged = merged.merge(@session_model_overlay)
      end
      if @virtual_model_overlay && !@virtual_model_overlay.empty?
        merged = merged.merge(@virtual_model_overlay)
      end
      merged.equal?(resolved) ? resolved : merged
    end

    # Internal: resolve the current model entry from @models (no overlay).
    # Extracted from the old #current_model so overlay logic sits in one place.
    # @return [Hash, nil]
    private def resolve_current_model_entry
      if @current_model_id
        m = @models.find { |mm| mm["id"] == @current_model_id }
        return m if m
        # id no longer exists (model was deleted). Fall through to other
        # resolution strategies below, and clear the stale id. The sub-model
        # pin belonged to the deleted card's provider, so it goes too.
        @current_model_id = nil
        @session_model_overlay = nil
      end

      default_model = find_model_by_type("default")
      if default_model
        # Opportunistically re-anchor to this default's id so subsequent
        # lookups are O(1) and survive list reordering.
        @current_model_id = default_model["id"]
        return default_model
      end

      # Fallback to index-based for backward compatibility
      m = @models[@current_model_index]
      @current_model_id = m["id"] if m
      m
    end

    # Apply a virtual model overlay for this session (and only this session).
    # The overlay fields are merged on top of the current model entry when
    # #current_model is called, without ever mutating the shared @models
    # array or its hashes.
    #
    # Used by Agent#fork_subagent when routing a subagent through a virtual
    # lite model (Haiku for Claude family, Flash for DeepSeek, ...). Apply on
    # the forked config only — the parent config is untouched.
    #
    # @param overlay [Hash, nil] fields to overlay; pass nil or {} to clear.
    #   Recognized keys: "api_key", "base_url", "model", "anthropic_format".
    # @return [void]
    def apply_virtual_model_overlay!(overlay)
      if overlay.nil? || overlay.empty?
        @virtual_model_overlay = nil
      else
        # Dup so later mutations to the passed-in hash don't leak in.
        @virtual_model_overlay = overlay.dup
      end
    end

    # @return [Hash, nil] the active overlay (read-only view; dup before mutating)
    def virtual_model_overlay
      @virtual_model_overlay
    end

    # Apply a session-level sub-model override. Lives on this AgentConfig
    # only (each session deep_copy's its own scalar ivar) and survives a
    # restart through the session file. Pass nil or "" to clear.
    #
    # The override only rewrites the resolved current_model's "model" field —
    # api_key / base_url / anthropic_format come from the underlying card,
    # so the user's credentials and provider identity are untouched.
    #
    # @param model_name [String, nil] sub-model name, e.g. "dsk-deepseek-v4-pro"
    def session_model_overlay=(model_name)
      if model_name.nil? || model_name.to_s.strip.empty?
        @session_model_overlay = nil
      else
        @session_model_overlay = { "model" => model_name.to_s.strip }
      end
    end

    # @return [Hash, nil] the active session sub-model overlay
    def session_model_overlay
      @session_model_overlay
    end

    # Convenience accessor: the sub-model name currently pinned on this
    # session, or nil when no override is active. Used by serializers and
    # the WebUI to surface "card · sub-model" two-line displays.
    # @return [String, nil]
    def session_model_overlay_name
      @session_model_overlay && @session_model_overlay["model"]
    end

    # Query whether the *current* model supports a given capability.
    #
    # This is the single entry-point callers (Agent, downgrade pipeline, UI)
    # should use instead of poking Providers directly. Benefits:
    #   - Always reflects the current model — switching with `/model` takes
    #     effect immediately, no caching, no stale warnings.
    #   - Handles the "custom base_url / unknown provider" case: opt-in
    #     capabilities (see OPT_IN_CAPABILITIES) default to false there,
    #     everything else defaults to true.
    #
    # Resolution order (most specific wins):
    #   1. Explicit `capabilities` hash on the model entry itself — the
    #      escape hatch for custom gateways, e.g.
    #      `capabilities: { vision: false }` on a text-only self-hosted model.
    #   2. `provider_id` when it names a known preset — lets a custom base_url
    #      inherit a preset's capability table (e.g. a DeepSeek relay with
    #      `provider_id: deepseekv4`).
    #   3. base_url match against the preset list.
    #   4. Per-capability default: true, except for opt-in capabilities.
    #
    # @param capability [String, Symbol] capability name (e.g. :vision)
    # @return [Boolean] true if supported (or unknown); false only when the
    #   model entry or a preset explicitly declares the capability unsupported.
    def current_model_supports?(capability)
      m = current_model
      key = capability.to_s
      default = Clacky::Providers::OPT_IN_CAPABILITIES.include?(key) ? false : true
      # No model configured yet → nothing to judge; assume supported so we
      # don't preemptively downgrade before a model is even picked.
      return default unless m && m["base_url"]

      caps = m["capabilities"]
      if caps.is_a?(Hash) && caps.key?(key)
        return caps[key] != false
      end

      # A saved provider_id only counts when it names a real preset; a
      # stale/unknown value falls through to base_url matching below.
      provider_id = m["provider_id"]
      if Clacky::Providers.preset?(provider_id)
        return Clacky::Providers.supports?(provider_id, capability, model_name: m["model"])
      end

      # Custom / self-hosted base_url not in our preset list → use the
      # per-capability default (opt-in capabilities stay off).
      provider_id = Clacky::Providers.find_by_base_url(m["base_url"])
      return default unless provider_id

      Clacky::Providers.supports?(provider_id, capability, model_name: m["model"])
    end

    # Set a model's type (default, lite, image, video, or audio).
    # At most one model carries each type at a time.
    # @param index [Integer] the model index
    # @param type [String, nil] type tag, or nil to clear
    # Returns true if successful
    def set_model_type(index, type)
      return false if index < 0 || index >= @models.length
      return false unless ["default", "lite", "image", "video", "audio", "ocr", nil].include?(type)

      if type
        # Remove type from any other model that has it
        @models.each do |m|
          m.delete("type") if m["type"] == type
        end
        
        # Set type on target model
        @models[index]["type"] = type
      else
        # Remove type from target model
        @models[index].delete("type")
      end

      true
    end

    # Remove a model by index
    # Returns true if removed, false if index out of range or it's the last model
    def remove_model(index)
      # Don't allow removing the last model
      return false if @models.length <= 1
      return false if index < 0 || index >= @models.length

      removed = @models.delete_at(index)

      # Adjust current_model_index if necessary
      if @current_model_index >= @models.length
        @current_model_index = @models.length - 1
      end

      # If the removed model was the current one, clear @current_model_id.
      # current_model will then fall back to type: default / current_model_index.
      if removed && @current_model_id == removed["id"]
        @current_model_id = nil
      end

      true
    end

    private def validate_permission_mode(mode)
      mode ||= :confirm_safes
      mode = mode.to_sym

      unless PERMISSION_MODES.include?(mode)
        raise ArgumentError, "Invalid permission mode: #{mode}. Must be one of #{PERMISSION_MODES.join(', ')}"
      end

      mode
    end

    # Parse models from config data
    private_class_method def self.parse_models(data)
      models = []

      # Handle nil or empty data
      return models if data.nil?

      if data.is_a?(Array)
        # New format: top-level array of model configurations
        models = data.map do |m|
          m.dup.transform_values { |v| v.is_a?(String) ? v.dup : v }
        end
      elsif data.is_a?(Hash) && data["models"]
        # Old format with "models:" key
        if data["models"].is_a?(Array)
          # Array under models key
          models = data["models"].map { |m| m }
        elsif data["models"].is_a?(Hash)
          # Hash format with tier names as keys (very old format)
          data["models"].each do |tier_name, config|
            if config.is_a?(Hash)
              model_config = {
                "api_key" => config["api_key"],
                "base_url" => config["base_url"],
                "model" => config["model_name"] || config["model"] || tier_name,
                "anthropic_format" => config["anthropic_format"] || false
              }
              models << model_config
            elsif config.is_a?(String)
              # Old-style tier with just model name
              model_config = {
                "api_key" => data["api_key"],
                "base_url" => data["base_url"],
                "model" => config,
                "anthropic_format" => data["anthropic_format"] || false
              }
              models << model_config
            end
          end
        end
      elsif data.is_a?(Hash) && data["api_key"]
        # Very old format: single model with global config
        models << {
          "api_key" => data["api_key"],
          "base_url" => data["base_url"],
          "model" => data["model"] || CLAUDE_DEFAULT_MODEL,
          "anthropic_format" => data["anthropic_format"] || false
        }
      end

      # Inject a runtime-only stable id for each model. Ids are NOT written
      # back to config.yml (see `to_yaml`) so this is fully backward
      # compatible — old yml files without ids just get fresh ids on load.
      # The id is the source of truth for session→model identity and is
      # immune to list reordering, additions, and field edits (api_key, etc).
      models.each { |m| m["id"] ||= SecureRandom.uuid }

      models
    end
  end
end
