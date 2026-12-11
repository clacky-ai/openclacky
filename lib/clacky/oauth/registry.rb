# frozen_string_literal: true

require_relative "credential_store"
require_relative "device_flow"
require_relative "token_manager"

module Clacky
  module OAuth
    # Process-wide factory for per-provider OAuth objects.
    #
    # `TokenManager` memoises the grant in memory, so it MUST be shared across
    # callers — building a fresh manager per request would re-read and
    # re-parse the credential file on every LLM turn.
    module Registry
      @managers = {}
      @flows = {}
      @mutex = Mutex.new

      module_function

      def token_manager(provider_id)
        key = provider_id.to_s
        @managers[key] || @mutex.synchronize { @managers[key] ||= build_manager(key) }
      end

      def device_flow(provider_id)
        key = provider_id.to_s
        @flows[key] || @mutex.synchronize { @flows[key] ||= DeviceFlow.new(config: config_for(key)) }
      end

      # Drops every memoised object — used by specs and after a provider's
      # preset changes at runtime.
      def reset!
        @mutex.synchronize do
          @managers.clear
          @flows.clear
        end
      end

      def forget(provider_id)
        key = provider_id.to_s
        @mutex.synchronize do
          @managers.delete(key)
          @flows.delete(key)
        end
      end

      def build_manager(provider_id)
        config = config_for(provider_id)
        TokenManager.new(provider_key: provider_id, config: config)
      end

      def config_for(provider_id)
        Clacky::Providers.oauth_config(provider_id) || {}
      end
    end
  end
end
