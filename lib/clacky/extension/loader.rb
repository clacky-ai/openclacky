# frozen_string_literal: true

require "fileutils"
require "json"
require "yaml"

module Clacky
  # Discovers extension containers across three source layers and resolves them
  # into a flat list of capability units (panels, api, skills, agents) for the
  # rest of the system to mount.
  #
  # A container is a directory holding an `ext.yml` manifest:
  #
  #   id: canvas-suite
  #   name: Canvas Suite
  #   version: "1.0.0"
  #   author: Jane Doe                # display credit (optional)
  #   homepage: https://example.com   # optional
  #   license: MIT                    # optional, SPDX identifier
  #   origin: self                 # self | marketplace | enterprise
  #   contributes:
  #     panels:
  #       - id: canvas
  #         view: panels/canvas/view.js
  #         attach: [designer]               # optional: panel author's default
  #                                          # ("*" = all agents; omit = hidden
  #                                          # unless an agent references it)
  #     api: api/handler.rb                  # single backend for the whole ext
  #
  # Source layers (ascending priority — same id, higher layer wins):
  #   builtin    gem default_extensions/<id>/
  #   installed  ~/.clacky/ext/installed/<id>/
  #   local      ~/.clacky/ext/local/<id>/
  #
  # This class only *discovers and resolves*; actual mounting is done by the
  # existing call sites:
  #   - api unit      → ApiExtensionLoader.load_one(...)  (server boot / reload)
  #   - panel units   → http_server ext_script_block(...) (rendered per request)
  #   - skill units   → SkillLoader#load_extension_skills (reads last_result on load_all)
  #   - agent units   → AgentProfile + http_server agent_profile_data (lookup by id)
  #   - channel units → channel.rb extension_adapter_loader (require + register at boot)
  #   - patch units   → PatchLoader.load_extension_patches (require at boot)
  #   - hook units    → ShellHookLoader.load_extension_hooks (register at boot)
  #   - tool units    → Agent#register_extension_tools (require + register at agent init)
  module ExtensionLoader
    BUILTIN_DIR   = File.expand_path("../default_extensions", __dir__)
    INSTALLED_DIR = File.expand_path("~/.clacky/ext/installed")
    LOCAL_DIR     = File.expand_path("~/.clacky/ext/local")
    STATE_FILE    = File.expand_path("~/.clacky/ext/state.json")
    # Pre-state.json switch store: a bare array of disabled ids. Read once by
    # migrate_legacy_switches! so upgrades keep the user's opt-outs.
    LEGACY_DISABLED_FILE = File.expand_path("~/.clacky/ext/disabled.json")
    MANIFEST      = "ext.yml"

    # User data lives OUTSIDE the package tree so uninstalling (which deletes
    # the package dir) never takes the data with it, and reinstalling the same
    # extension transparently reconnects to it.
    DATA_DIR      = File.expand_path("~/.clacky/ext-data")

    # Layers in ascending priority; later entries override earlier ones by id.
    LAYERS = %i[builtin installed local].freeze
    ORIGINS = %w[self marketplace enterprise].freeze

    # One resolved capability unit. `kind` is :panel or :api.
    Unit = Struct.new(
      :kind, :id, :ext_id, :layer, :origin, :dir, :spec,
      keyword_init: true
    )

    # One resolution error, structured so an AI author can locate and fix it.
    Error = Struct.new(:ext_id, :layer, :unit, :message, :file, keyword_init: true)

    Result = Struct.new(:panels, :api, :skills, :agents, :channels, :patches, :hooks, :tools, :errors, :overridden, :containers, keyword_init: true) do
      def units
        panels + api + skills + agents + channels + patches + hooks + tools
      end
    end

    class << self
      def dir_for(layer)
        case layer
        when :builtin   then BUILTIN_DIR
        when :installed then INSTALLED_DIR
        when :local     then LOCAL_DIR
        end
      end

      # Package-external directory holding an extension's persisted user data.
      def data_dir_for(id)
        File.join(DATA_DIR, id.to_s)
      end

      # Owner-level settings for an extension's agents, written by the
      # extension's own management API and read by AgentProfile:
      #
      #   agents:
      #     knowledge:
      #       tools_allow: [kb_search, kb_read]
      #
      # Kept outside ext.yml because a package upgrade overwrites the manifest,
      # and because this layer may LIFT a whitelist as well as narrow it: the
      # manifest layers only ever intersect, so "give me the full toolset back"
      # has no expression there.
      def agent_settings_path(id)
        File.join(data_dir_for(id), "agent_settings.yml")
      end

      # @return [Hash] parsed settings, {} when absent or unreadable
      def agent_settings(id)
        path = agent_settings_path(id)
        return {} unless File.file?(path)
        data = YAMLCompat.load_file(path)
        data.is_a?(Hash) ? data : {}
      rescue StandardError
        {}
      end

      def save_agent_settings(id, data)
        path = agent_settings_path(id)
        if data.nil? || data.empty?
          FileUtils.rm_f(path)
          return path
        end
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, YAML.dump(data))
        path
      end

      # Scan all layers, resolve overrides, return a structured Result.
      # `layers` maps layer name => root dir; defaults to the real three-layer
      # dirs. Tests inject temp dirs through it.
      #
      # Cached by a fingerprint of every container's `ext.yml` mtime — a hot
      # path (per web request, per API call) hits the cache; the moment any
      # manifest changes, we invalidate and rescan. Pass `force: true` to
      # bypass the cache (used by CLI / tests).
      def load_all(layers: default_layers, force: false)
        migrate_legacy_switches!
        fingerprint = [fingerprint_layers(layers), state_fingerprint]
        if !force && @last_result && @last_fingerprint == fingerprint
          return @last_result
        end

        by_id = {}          # ext_id => resolved container (winning layer)
        overridden = []     # [ext_id, losing_layer, winning_layer]
        errors = []

        layers.each do |layer, root|
          next unless root && Dir.exist?(root)

          Dir.children(root).sort.each do |ext_id|
            next if ext_id.start_with?("_", ".")
            dir = File.join(root, ext_id)
            next unless File.directory?(dir)

            manifest = File.join(dir, MANIFEST)
            next unless File.file?(manifest)

            container = read_container(ext_id, layer, dir, manifest, errors)
            next unless container

            if (prev = by_id[ext_id])
              overridden << [ext_id, prev[:layer], layer]
            end
            by_id[ext_id] = container
          end
        end

        result = Result.new(panels: [], api: [], skills: [], agents: [], channels: [], patches: [], hooks: [], tools: [], errors: errors, overridden: overridden, containers: by_id)
        switches = ext_switch_state
        by_id.each_value do |container|
          container[:disabled] = disabled_for?(container, switches)
          resolve_units(container, result) unless container[:disabled]
        end

        @last_result = result
        @last_fingerprint = fingerprint
        result
      end

      def default_layers
        LAYERS.each_with_object({}) { |layer, h| h[layer] = dir_for(layer) }
      end

      def last_result
        @last_result || load_all
      end

      # Discard the mtime cache so the next `load_all` rescans from disk.
      # Used by CLI commands that mutate the ext tree (new / pack).
      def invalidate_cache!
        @last_fingerprint = nil
      end

      # ── Extension switches ────────────────────────────────────────────
      # One file, ~/.clacky/ext/state.json, shaped { "<ext_id>" => true|false }:
      #   false   → the user turned it off
      #   true    → the user turned it on — the only way an extension declaring
      #             `enabled_by_default: false` stays on across restarts
      #   absent  → no user opinion, fall back to the manifest default
      # A disabled extension stays discoverable (still listed as installed)
      # but contributes no units.
      #
      # Releases before state.json recorded opt-outs as a bare array of ids in
      # disabled.json; migrate_legacy_switches! folds those in on first read.

      def ext_switch_state
        migrate_legacy_switches!
        read_switch_state
      end

      def disabled_ids
        ext_switch_state.select { |_id, on| on == false }.keys.to_set
      end

      def enabled_ids
        ext_switch_state.select { |_id, on| on == true }.keys.to_set
      end

      # External lookup (skill loader, API responses) — resolves containers so
      # a manifest's enabled_by_default is honoured.
      def disabled?(id)
        id = id.to_s
        opinion = ext_switch_state[id]
        return !opinion unless opinion.nil?

        # `last_result` rather than `load_all`: callers may have primed the
        # cache with their own layers, and a forced default-layer scan here
        # would clobber it mid-load.
        container = last_result.containers[id]
        container ? container.dig(:raw, "enabled_by_default") == false : false
      end

      # Locate the disabled extension that contributes an agent id. Disabled
      # containers resolve no agent units, so this lets callers explain an
      # unavailable agent without leaking internal lookup paths.
      # @return [Hash, nil] { id:, display_name:, display_name_zh: }
      def disabled_extension_for_agent(agent_id)
        agent_id = agent_id.to_s
        containers = last_result&.containers
        return nil unless containers.is_a?(Hash)

        containers.each do |ext_id, container|
          next unless container[:disabled]
          contributes = container[:contributes]
          next unless contributes.is_a?(Hash)

          agents = Array(contributes["agents"])
          next unless agents.any? { |spec| spec.is_a?(Hash) && spec["id"].to_s == agent_id }

          raw = container[:raw].is_a?(Hash) ? container[:raw] : {}
          fallback_name = container[:name].to_s
          fallback_name = ext_id.to_s if fallback_name.empty?
          display_name = raw["display_name"].to_s
          display_name = fallback_name if display_name.empty?
          return {
            id: ext_id.to_s,
            display_name: display_name,
            display_name_zh: raw["display_name_zh"].to_s
          }
        end
        nil
      end

      def disable!(id)
        write_switch_state(ext_switch_state.merge(id.to_s => false))
      end

      def enable!(id)
        write_switch_state(ext_switch_state.merge(id.to_s => true))
      end

      # Forget any explicit user opinion for this id (used on uninstall).
      def forget_switch!(id)
        state = ext_switch_state
        return if state.delete(id.to_s).nil?

        write_switch_state(state)
      end

      # Remove an installed extension by deleting its installed-layer dir.
      # Only the installed layer is removable (builtin ships with the gem;
      # local is the author's own working copy). Package-external user data is
      # preserved by default so a reinstall reconnects to it; pass
      # `purge_data: true` to also delete ~/.clacky/ext-data/<id>. Returns true
      # on removal.
      def uninstall!(id, purge_data: false)
        dir = File.join(INSTALLED_DIR, id.to_s)
        return false unless File.directory?(dir)

        FileUtils.rm_rf(dir)
        FileUtils.rm_rf(data_dir_for(id)) if purge_data
        forget_switch!(id)
        invalidate_cache!
        true
      end

      private def write_switch_state(state)
        FileUtils.mkdir_p(File.dirname(STATE_FILE))
        tmp = "#{STATE_FILE}.#{Process.pid}.tmp"
        File.write(tmp, JSON.generate(state))
        File.rename(tmp, STATE_FILE)
        invalidate_cache!
      end

      # Raw read, no migration — keeps migrate_legacy_switches! off its own
      # recursion path.
      private def read_switch_state
        return {} unless File.file?(STATE_FILE)

        data = JSON.parse(File.read(STATE_FILE))
        return {} unless data.is_a?(Hash)

        data.each_with_object({}) { |(id, on), acc| acc[id.to_s] = (on == true) }
      rescue StandardError
        {}
      end

      # Fold the legacy disabled.json array into state.json, then park the old
      # file as disabled.json.migrated. Two details matter:
      #   - only ids state.json has no opinion on are filled in, so a re-enable
      #     made on a newer build always wins over the stale array;
      #   - the rename is what makes this a one-shot. Leaving the array in place
      #     would let a later uninstall's forget_switch! get undone on the next
      #     scan, resurrecting an opt-out for an id the user no longer has.
      private def migrate_legacy_switches!
        return unless File.file?(LEGACY_DISABLED_FILE)

        ids = JSON.parse(File.read(LEGACY_DISABLED_FILE))
        return unless ids.is_a?(Array)

        state  = read_switch_state
        absent = ids.map(&:to_s).uniq.reject { |id| state.key?(id) }
        unless absent.empty?
          absent.each { |id| state[id] = false }
          write_switch_state(state)
        end

        File.rename(LEGACY_DISABLED_FILE, "#{LEGACY_DISABLED_FILE}.migrated")
      rescue StandardError
        nil
      end

      # User opinion first, manifest default second.
      private def disabled_for?(container, switches)
        opinion = switches[container[:ext_id].to_s]
        return !opinion unless opinion.nil?

        container.dig(:raw, "enabled_by_default") == false
      end

      private def state_fingerprint
        File.file?(STATE_FILE) ? File.mtime(STATE_FILE).to_f : 0.0
      rescue StandardError
        Object.new
      end


      # A layer's fingerprint is the list of [ext_id, manifest path, mtime] for
      # every container manifest present. Cheap to compute (one stat per
      # manifest); the whole map compared as a Hash so a container appearing
      # or disappearing also invalidates. The path belongs in the key: two
      # roots can hold the same ext_id with manifests whose mtimes collide, and
      # reusing a result across roots would hand back stale dirs.
      private def fingerprint_layers(layers)
        layers.each_with_object({}) do |(layer, root), acc|
          next unless root && Dir.exist?(root)

          entries = []
          Dir.children(root).sort.each do |ext_id|
            next if ext_id.start_with?("_", ".")
            manifest = File.join(root, ext_id, MANIFEST)
            next unless File.file?(manifest)

            entries << [ext_id, manifest, File.mtime(manifest).to_f]
          end
          acc[layer] = entries
        end
      rescue StandardError
        # On any stat error just return a unique object so we always rescan.
        Object.new
      end

      private def read_container(ext_id, layer, dir, manifest, errors)
        data = YAMLCompat.load_file(manifest) || {}
        unless data.is_a?(Hash)
          errors << Error.new(ext_id: ext_id, layer: layer.to_s,
                              message: "ext.yml must be a mapping", file: manifest)
          return nil
        end

        origin = (data["origin"] || "self").to_s
        unless ORIGINS.include?(origin)
          errors << Error.new(ext_id: ext_id, layer: layer.to_s,
                              message: "invalid origin #{origin.inspect} (expected one of #{ORIGINS.join('/')})",
                              file: manifest)
          return nil
        end

        { ext_id: ext_id, layer: layer, dir: dir, origin: origin,
          public: data["public"] == true,
          name: (data["name"] || ext_id).to_s,
          version: data["version"].to_s,
          author: data["author"].to_s,
          homepage: data["homepage"].to_s,
          license: data["license"].to_s,
          contributes: data["contributes"] || {},
          raw: data }
      rescue StandardError => e
        errors << Error.new(ext_id: ext_id, layer: layer.to_s,
                            message: "failed to parse ext.yml: #{e.message}", file: manifest)
        nil
      end

      private def resolve_units(container, result)
        contributes = container[:contributes]
        return unless contributes.is_a?(Hash)

        Array(contributes["panels"]).each do |spec|
          unit = build_panel_unit(container, spec, result.errors)
          result.panels << unit if unit
        end

        if (api_spec = contributes["api"])
          unit = build_api_unit(container, api_spec, result.errors)
          result.api << unit if unit
        end

        Array(contributes["skills"]).each do |spec|
          unit = build_skill_unit(container, spec, result.errors)
          result.skills << unit if unit
        end

        Array(contributes["agents"]).each do |spec|
          unit = build_agent_unit(container, spec, result.errors)
          result.agents << unit if unit
        end

        Array(contributes["channels"]).each do |spec|
          unit = build_channel_unit(container, spec, result.errors)
          result.channels << unit if unit
        end

        Array(contributes["patches"]).each do |spec|
          unit = build_patch_unit(container, spec, result.errors)
          result.patches << unit if unit
        end

        Array(contributes["hooks"]).each do |spec|
          unit = build_hook_unit(container, spec, result.errors)
          result.hooks << unit if unit
        end

        Array(contributes["tools"]).each do |spec|
          unit = build_tool_unit(container, spec, result.errors)
          result.tools << unit if unit
        end
      end

      private def build_panel_unit(container, spec, errors)
        ext_id = container[:ext_id]
        unless spec.is_a?(Hash) && spec["id"] && spec["view"]
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "panel",
                              message: "panel needs both `id` and `view`")
          return nil
        end

        view_abs = File.join(container[:dir], spec["view"])
        unless File.file?(view_abs)
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "panel/#{spec['id']}",
                              message: "view file not found: #{spec['view']}", file: view_abs)
          return nil
        end

        Unit.new(kind: :panel, id: spec["id"].to_s, ext_id: ext_id,
                 layer: container[:layer], origin: container[:origin],
                 dir: container[:dir],
                 spec: {
                   "view"           => spec["view"],
                   "title"          => spec["title"],
                   "title_zh"       => spec["title_zh"],
                   "description"    => spec["description"],
                   "description_zh" => spec["description_zh"],
                   "order"          => spec["order"],
                   "attach"         => Array(spec["attach"]).map(&:to_s),
                 })
      end

      private def build_api_unit(container, spec, errors)
        ext_id = container[:ext_id]
        handler_rel = spec.is_a?(String) ? spec : nil
        unless handler_rel && !handler_rel.empty?
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "api",
                              message: "api must be a string path to the handler file (e.g. `api: api/handler.rb`)",
                              file: File.join(container[:dir], "ext.yml"))
          return nil
        end

        handler_abs = File.join(container[:dir], handler_rel)
        unless File.file?(handler_abs)
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "api",
                              message: "handler file not found: #{handler_rel}", file: handler_abs)
          return nil
        end

        Unit.new(kind: :api, id: ext_id, ext_id: ext_id,
                 layer: container[:layer], origin: container[:origin],
                 dir: container[:dir],
                 spec: { "handler" => handler_rel, "handler_abs" => handler_abs })
      end

      private def build_skill_unit(container, spec, errors)
        ext_id = container[:ext_id]
        unless spec.is_a?(Hash) && spec["id"]
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "skill",
                              message: "skill needs `id`")
          return nil
        end

        rel_dir = spec["dir"] || "skills/#{spec['id']}"
        skill_dir = File.join(container[:dir], rel_dir)
        unless File.directory?(skill_dir)
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "skill/#{spec['id']}",
                              message: "skill dir not found: #{rel_dir}", file: skill_dir)
          return nil
        end

        encrypted = File.file?(File.join(skill_dir, "SKILL.md.enc"))
        plain     = File.file?(File.join(skill_dir, "SKILL.md"))
        unless encrypted || plain
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "skill/#{spec['id']}",
                              message: "skill dir missing SKILL.md or SKILL.md.enc", file: skill_dir)
          return nil
        end

        protected_default = container[:origin] == "marketplace"
        protected_flag = spec.key?("protected") ? !!spec["protected"] : protected_default

        Unit.new(kind: :skill, id: spec["id"].to_s, ext_id: ext_id,
                 layer: container[:layer], origin: container[:origin],
                 dir: container[:dir],
                 spec: { "dir" => rel_dir, "skill_dir_abs" => skill_dir,
                         "protected" => protected_flag, "encrypted" => encrypted })
      end

      private def build_agent_unit(container, spec, errors)
        ext_id = container[:ext_id]
        unless spec.is_a?(Hash) && spec["id"] && spec["prompt"]
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "agent",
                              message: "agent needs both `id` and `prompt`")
          return nil
        end

        prompt_abs = File.join(container[:dir], spec["prompt"])
        unless File.file?(prompt_abs)
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "agent/#{spec['id']}",
                              message: "prompt file not found: #{spec['prompt']}", file: prompt_abs)
          return nil
        end

        avatar_rel = spec["avatar"].to_s
        avatar_abs = avatar_rel.empty? ? "" : File.join(container[:dir], avatar_rel)
        avatar_abs = "" unless !avatar_abs.empty? && File.file?(avatar_abs)

        Unit.new(kind: :agent, id: spec["id"].to_s, ext_id: ext_id,
                 layer: container[:layer], origin: container[:origin],
                 dir: container[:dir],
                 spec: {
                   "title"          => spec["title"].to_s,
                   "title_zh"       => spec["title_zh"].to_s,
                   "prompt"         => spec["prompt"],
                   "prompt_abs"     => prompt_abs,
                   "base_agent"     => spec["base_agent"],
                   "work_agent"     => spec["work_agent"],
                   "avatar"         => avatar_rel,
                   "avatar_abs"     => avatar_abs,
                   "description"    => spec["description"].to_s,
                   "description_zh" => spec["description_zh"].to_s,
                   "order"          => spec["order"],
                   "hidden"         => !!spec["hidden"],
                   "author"         => container[:author],
                   "homepage"       => container[:homepage],
                   "license"        => container[:license],
                   "panels"         => Array(spec["panels"]).map(&:to_s),
                   "skills"         => Array(spec["skills"]).map(&:to_s),
                   "disabled_skills" => Array(spec["disabled_skills"]).map(&:to_s),
                   "tools"          => Array(spec["tools"]).map(&:to_s),
                   # nil (key absent) = unrestricted; [] = no tools at all.
                   "tools_allow"    => spec.key?("tools_allow") ? Array(spec["tools_allow"]).map(&:to_s) : nil,
                 })
      end

      private def build_channel_unit(container, spec, errors)
        ext_id = container[:ext_id]
        unless spec.is_a?(Hash) && spec["id"] && spec["adapter"]
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "channel",
                              message: "channel needs both `id` and `adapter`")
          return nil
        end

        adapter_abs = File.join(container[:dir], spec["adapter"])
        unless File.file?(adapter_abs)
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "channel/#{spec['id']}",
                              message: "adapter file not found: #{spec['adapter']}", file: adapter_abs)
          return nil
        end

        Unit.new(kind: :channel, id: spec["id"].to_s, ext_id: ext_id,
                 layer: container[:layer], origin: container[:origin],
                 dir: container[:dir],
                 spec: { "adapter" => spec["adapter"], "adapter_abs" => adapter_abs })
      end

      private def build_patch_unit(container, spec, errors)
        ext_id = container[:ext_id]
        unless spec.is_a?(Hash) && spec["target"] && spec["file"]
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "patch",
                              message: "patch needs both `target` and `file`")
          return nil
        end

        file_abs = File.join(container[:dir], spec["file"])
        unless File.file?(file_abs)
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "patch/#{spec['target']}",
                              message: "patch file not found: #{spec['file']}", file: file_abs)
          return nil
        end

        Unit.new(kind: :patch, id: spec["target"].to_s, ext_id: ext_id,
                 layer: container[:layer], origin: container[:origin],
                 dir: container[:dir],
                 spec: {
                   "target"      => spec["target"].to_s,
                   "file"        => spec["file"],
                   "file_abs"    => file_abs,
                   "fingerprint" => spec["fingerprint"].to_s,
                   "on_mismatch" => (spec["on_mismatch"] || "disable").to_s,
                 })
      end

      private def build_hook_unit(container, spec, errors)
        ext_id = container[:ext_id]
        unless spec.is_a?(Hash) && spec["event"] && spec["file"]
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "hook",
                              message: "hook needs both `event` and `file`")
          return nil
        end

        file_abs = File.join(container[:dir], spec["file"])
        unless File.file?(file_abs)
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "hook/#{spec['event']}",
                              message: "hook file not found: #{spec['file']}", file: file_abs)
          return nil
        end

        Unit.new(kind: :hook, id: "#{spec['event']}/#{File.basename(spec['file'], '.rb')}", ext_id: ext_id,
                 layer: container[:layer], origin: container[:origin],
                 dir: container[:dir],
                 spec: { "event" => spec["event"].to_s, "file" => spec["file"], "file_abs" => file_abs })
      end

      private def build_tool_unit(container, spec, errors)
        ext_id = container[:ext_id]
        unless spec.is_a?(Hash) && spec["id"] && spec["file"]
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "tool",
                              message: "tool needs both `id` and `file`")
          return nil
        end

        file_abs = File.join(container[:dir], spec["file"])
        unless File.file?(file_abs)
          errors << Error.new(ext_id: ext_id, layer: container[:layer].to_s, unit: "tool/#{spec['id']}",
                              message: "tool file not found: #{spec['file']}", file: file_abs)
          return nil
        end

        Unit.new(kind: :tool, id: spec["id"].to_s, ext_id: ext_id,
                 layer: container[:layer], origin: container[:origin],
                 dir: container[:dir],
                 spec: {
                   "id"      => spec["id"].to_s,
                   "file"    => spec["file"],
                   "file_abs" => file_abs,
                   "attach"   => Array(spec["attach"]).map(&:to_s),
                 })
      end
    end
  end
end
