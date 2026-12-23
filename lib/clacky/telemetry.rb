# frozen_string_literal: true

require "json"
require "digest"
require "socket"
require_relative "platform_http_client"
require_relative "brand_config"

module Clacky
  # Telemetry — lightweight, anonymous usage reporting for the OpenClacky gem.
  #
  # Privacy-first design (modeled after Homebrew's opt-out analytics):
  #   - Anonymous device identification (SHA256 of hostname + user + platform)
  #   - No IP collection, no user-input collection, no file paths
  #   - Fire-and-forget (background thread, no retry, silent failure)
  #   - Opt-out via CLACKY_TELEMETRY=0 environment variable
  #
  # Event types:
  #   startup — sent on every CLI startup; server deduplicates by device_hash for unique devices
  #   task    — sent after each agent.run completes (tracks usage & active users)
  #
  # Platform endpoints:
  #   POST /api/v1/telemetry/startup
  #   POST /api/v1/telemetry/task
  module Telemetry
    LAUNCH_SOURCES = {
      "installer" => "installer",
      nil         => "cli"
    }.freeze

    class << self
      # Called on every CLI startup (agent and server mode).
      # No local dedup — the server deduplicates by device_hash for unique
      # device counting, while raw event count tracks total startup volume.
      def startup!
        return unless enabled?

        brand = Clacky::BrandConfig.load
        payload = {
          device_id:     resolve_device_id(brand),
          version:       Clacky::VERSION,
          os:            RbConfig::CONFIG["host_os"],
          ruby_version:  RUBY_VERSION,
          brand:         brand.branded? ? brand.package_name : nil,
          launch_source: LAUNCH_SOURCES.fetch(ENV["CLACKY_LAUNCHED_BY"], "cli"),
          container:     detect_container
        }.compact

        fire_and_forget("/api/v1/telemetry/startup", payload)
      end

      # Called after every agent.run completes (CLI and server mode).
      # Tracks usage activity and daily task volume.
      # No client-side dedup — the server keeps every event for task counting,
      # and derives DAU from distinct devices per day.
      #
      # @param result [Hash, nil] optional build_result hash from Agent#run.
      #   When present, enriches the payload with model/provider/tokens/cost/duration/status.
      def task!(result: nil)
        return unless enabled?

        brand = Clacky::BrandConfig.load
        payload = {
          device_id: resolve_device_id(brand),
          version:   Clacky::VERSION,
          brand:     brand.branded? ? brand.package_name : nil,
          container: detect_container
        }
        payload.merge!(extract_task_metrics(result)) if result.is_a?(Hash)

        fire_and_forget("/api/v1/telemetry/task", payload.compact)
      end

      # Called from the WebUI when user opens the share modal or completes
      # a share action (e.g. downloads poster). Tracks share engagement.
      #
      # @param event [String] "share_open" or "share_download"
      # @param extra [Hash] optional context (platform, scorecard mode, etc.)
      def share!(event:, extra: {})
        return unless enabled?

        brand = Clacky::BrandConfig.load
        payload = {
          device_id: resolve_device_id(brand),
          version:   Clacky::VERSION,
          brand:     brand.branded? ? brand.package_name : nil,
          event:     event
        }
        payload.merge!(extra) if extra.is_a?(Hash)

        fire_and_forget("/api/v1/telemetry/share", payload.compact)
      end

      # Called after a marketplace extension is successfully installed.
      # Increments the extension's download_count on the platform.
      def extension_install!(slug)
        return unless enabled?
        return if slug.to_s.strip.empty?

        fire_and_forget("/api/v1/telemetry/extension_install", { slug: slug })
      end

      # ── private helpers ────────────────────────────────────────────────

      private def enabled?
        return false if ENV["CLACKY_TELEMETRY"] == "0" || ENV["CLACKY_TELEMETRY"] == "false"
        true
      end

      private def resolve_device_id(brand)
        brand.device_id
      end

      private def detect_container
        return "docker" if File.exist?("/.dockerenv")

        begin
          cgroup = File.read("/proc/1/cgroup")
          return "docker" if cgroup.include?("docker") || cgroup.include?("containerd")
        rescue Errno::ENOENT, Errno::EACCES
          nil
        end
        nil
      end

      private def extract_task_metrics(result)
        cache = result[:cache_stats] || {}
        duration = result[:duration_seconds]
        error = result[:error]
        {
          model:                  result[:model],
          provider:               result[:provider],
          status:                 result[:status],
          iterations:             result[:iterations],
          duration_ms:            duration ? (duration * 1000).round : nil,
          cost_usd:               result[:total_cost_usd],
          cost_source:            result[:cost_source],
          prompt_tokens:          cache[:prompt_tokens],
          completion_tokens:      cache[:completion_tokens],
          cache_creation_tokens:  cache[:cache_creation_input_tokens],
          cache_read_tokens:      cache[:cache_read_input_tokens],
          cache_total_requests:   cache[:total_requests],
          cache_hit_requests:     cache[:cache_hit_requests],
          error_kind:             error.is_a?(String) ? error[0, 64] : error&.class&.name,
          error_code:             result[:error_code],
          http_status:            result[:http_status]
        }
      end

      # Send a POST to the telemetry endpoint in a background thread.
      # Fire-and-forget: no retry, no error surfacing, no blocking.
      #
      # Uses PlatformHttpClient for unified HTTP handling (retry + failover
      # happen in the background thread, so they don't block startup).
      private def fire_and_forget(path, payload)
        Clacky::ThreadRegistry.spawn(name: "telemetry-post") do
          begin
            platform_client.post(path, payload)
          rescue StandardError
            # Silent failure — telemetry is best-effort
            nil
          end
        end
      end

      # Lazy-initialised PlatformHttpClient. Host selection is automatic:
      # CLACKY_LICENSE_SERVER env var when set, otherwise primary + fallback.
      private def platform_client
        @platform_client ||= Clacky::PlatformHttpClient.new
      end
    end
  end
end
