# frozen_string_literal: true

require "json"
require "uri"
require_relative "http"
require_relative "expiry"
require_relative "device_identity"
require_relative "credential_store"

module Clacky
  module OAuth
    # Owns one provider's OAuth grant: reads it from the credential store,
    # refreshes it before it expires, and hands out a usable access token.
    #
    # `access_token` sits on the hot path (`AgentConfig#client_options` runs
    # once per LLM request), so the grant is memoised in memory and the disk is
    # only touched when the process has not loaded it yet or a refresh lands.
    class TokenManager
      REFRESH_MARGIN_SECONDS = 300
      REFRESH_RATIO = 0.5

      attr_reader :provider_key

      def initialize(provider_key:, config:, requester: nil, home: Dir.home, store: nil, clock: nil)
        @provider_key = provider_key.to_s
        @config = config || {}
        @store = store || CredentialStore.new(key: @config["storage"] || @provider_key, home: home)
        @requester = requester || Http.method(:request)
        @home = home
        @clock = clock || -> { Time.now.to_i }
        @mutex = Mutex.new
        @grant = nil
        @loaded = false
      end

      def access_token
        grant = ensure_fresh
        grant && grant["access_token"]
      end

      def present?
        !cached_grant.nil?
      end

      def save(data)
        @mutex.synchronize do
          @grant = build_grant(data, previous: cached_grant)
          @loaded = true
          @store.save(@grant)
          @grant
        end
      end

      def delete
        @mutex.synchronize do
          @grant = nil
          @loaded = true
          @store.delete
        end
      end

      def invalidate!
        @mutex.synchronize { @loaded = false }
      end

      def status
        grant = cached_grant
        {
          connected:  !grant.nil?,
          expires_at: grant && grant["expires_at"],
          expired:    grant ? !usable?(grant) : false
        }
      end

      private def ensure_fresh
        @mutex.synchronize { fresh_grant }
      end

      # Returns a grant that is either still valid or has just been refreshed.
      # A failed refresh falls back to the stored grant so the caller surfaces
      # the upstream 401 instead of silently sending an empty key.
      private def fresh_grant
        grant = cached_grant
        return nil unless grant
        return grant if usable?(grant)

        refresh(grant) || grant
      end

      private def refresh(grant)
        refresh_token = grant["refresh_token"].to_s
        return nil if refresh_token.empty?

        response = @requester.call(
          "POST",
          token_url,
          request_headers,
          URI.encode_www_form(
            "client_id"     => client_id,
            "grant_type"    => "refresh_token",
            "refresh_token" => refresh_token
          )
        )
        data = Http.parse_json(response)

        if refresh_rejected?(response, data)
          Clacky::Logger.warn("[oauth] token refresh rejected", provider: @provider_key, status: response.status)
          return nil
        end

        @grant = build_grant(data, previous: grant)
        @store.save(@grant)
        @grant
      rescue Http::Error => e
        Clacky::Logger.warn("[oauth] token refresh failed", provider: @provider_key, error: e.message)
        nil
      end

      private def build_grant(data, previous: nil)
        now = @clock.call
        expires_in = Expiry.seconds(data, now: now) || 0
        grant = {
          "access_token" => data["access_token"].to_s,
          "expires_in"   => expires_in,
          "expires_at"   => expires_in.positive? ? now + expires_in : nil,
          "scope"        => data["scope"].to_s,
          "updated_at"   => now
        }
        refresh_token = data["refresh_token"].to_s
        refresh_token = previous["refresh_token"].to_s if refresh_token.empty? && previous
        grant["refresh_token"] = refresh_token unless refresh_token.empty?
        grant
      end

      private def usable?(grant)
        return true if grant["access_token"].to_s.empty?

        expires_at = grant["expires_at"]
        return true if expires_at.nil?

        @clock.call < expires_at.to_i - refresh_margin(grant)
      end

      private def refresh_margin(grant)
        expires_in = grant["expires_in"].to_i
        return REFRESH_MARGIN_SECONDS unless expires_in.positive?
        [REFRESH_MARGIN_SECONDS, (expires_in * REFRESH_RATIO).to_i].max
      end

      private def cached_grant
        return @grant if @loaded

        @grant = load_stored_grant
        @loaded = true
        @grant
      end

      private def load_stored_grant
        @store.load
      rescue CredentialStore::Error => e
        Clacky::Logger.warn("[oauth] unreadable credential", provider: @provider_key, error: e.message)
        nil
      end

      private def refresh_rejected?(response, data)
        return true unless response.status == 200 && data["access_token"].to_s != ""
        return true if data["status"].to_s == "error"

        base_resp = data["base_resp"]
        return true if base_resp.is_a?(Hash) && base_resp.key?("status_code") && base_resp["status_code"].to_i != 0

        false
      end

      private def request_headers
        headers = {}
        device_headers = @config["device_headers"]
        if device_headers.is_a?(Hash) && !device_headers.empty?
          headers = DeviceIdentity.headers(device_headers, home: @home)
        end
        headers.merge(
          "Content-Type" => "application/x-www-form-urlencoded",
          "Accept" => "application/json"
        )
      end

      private def token_url
        path = @config["token_path"] || "/api/oauth/token"
        "#{auth_host}#{path}"
      end

      private def auth_host
        @config["auth_host"].to_s.chomp("/")
      end

      private def client_id
        @config["client_id"].to_s
      end
    end
  end
end
