# frozen_string_literal: true

require "json"
require "uri"
require "securerandom"
require "digest"
require "base64"
require_relative "http"
require_relative "expiry"
require_relative "device_identity"

module Clacky
  module OAuth
    # RFC 8628 device authorization grant against a provider's OAuth host.
    #
    # The browser navigation is left to the caller: `start` returns the
    # verification URL and user code, and the caller polls `poll` at the
    # server-advertised interval until the user approves in the browser.
    #
    # Providers differ in small dialect details (paths, PKCE/state, whether
    # polling sends `device_code` or `user_code`, how expiry/interval are
    # encoded). Those differences are declared in the provider's `oauth`
    # config block so this class stays provider-agnostic.
    class DeviceFlow
      class Error < StandardError; end

      DEVICE_CODE_GRANT = "urn:ietf:params:oauth:grant-type:device_code"
      DEFAULT_DEVICE_AUTHORIZATION_PATH = "/api/oauth/device_authorization"
      DEFAULT_TOKEN_PATH = "/api/oauth/token"
      DEFAULT_POLL_CODE_FIELD = "device_code"
      TERMINAL_ERRORS = %w[
        bad_verification_code
        incorrect_client_credentials
        unauthorized_client
        unsupported_grant_type
        invalid_scope
      ].freeze

      Start = Struct.new(:device_code, :user_code, :verification_uri, :verification_uri_complete, :expires_in, :interval, :code_verifier)
      Poll  = Struct.new(:status, :token, :error, :error_description)

      def initialize(config:, requester: nil, home: Dir.home)
        @config = config || {}
        @requester = requester || Http.method(:request)
        @home = home
      end

      def start
        verifier = nil
        state = nil
        fields = { "client_id" => client_id }

        scope = @config["scope"].to_s
        fields["scope"] = scope unless scope.empty?

        if pkce?
          verifier = SecureRandom.urlsafe_base64(32)
          challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(verifier)).delete("=")
          state = SecureRandom.urlsafe_base64(16)
          fields["code_challenge"] = challenge
          fields["code_challenge_method"] = "S256"
          fields["state"] = state
        end

        response = post_form(device_authorization_path, fields)
        data = Http.parse_json(response)
        code = data["device_code"] || data["user_code"]
        unless response.status == 200 && !code.to_s.empty?
          raise Error, "device authorization failed (#{response.status})"
        end

        if pkce? && data["state"].to_s != state.to_s
          raise Error, "device authorization state mismatch"
        end

        Start.new(
          code.to_s,
          data["user_code"].to_s,
          data["verification_uri"].to_s,
          (data["verification_uri_complete"] || data["verification_uri"]).to_s,
          Expiry.seconds(data, now: Time.now.to_i) || 0,
          resolve_interval(data["interval"]),
          verifier
        )
      end

      def poll(device_code, code_verifier: nil)
        fields = {
          "client_id" => client_id,
          poll_code_field => device_code,
          "grant_type" => DEVICE_CODE_GRANT
        }
        fields["code_verifier"] = code_verifier.to_s if pkce? && !code_verifier.to_s.empty?

        response = post_form(token_path, fields)
        data = Http.parse_json(response)

        if response.status == 200 && data["access_token"]
          return Poll.new(:success, data, nil, nil)
        end
        raise Error, "token polling failed (#{response.status})" if response.status >= 500

        if data["status"].to_s == "error"
          message = data["error_description"].to_s
          message = data["error"].to_s if message.empty?
          base_resp = data["base_resp"]
          if message.empty? && base_resp.is_a?(Hash)
            message = base_resp["status_msg"].to_s
          end
          error = data["error"].to_s
          return Poll.new(:error, nil, error.empty? ? "error" : error, message)
        end

        error = data["error"].to_s
        return Poll.new(:expired, nil, error, data["error_description"].to_s) if error == "expired_token"
        if TERMINAL_ERRORS.include?(error)
          return Poll.new(:error, nil, error, data["error_description"].to_s)
        end

        Poll.new(:pending, nil, error.empty? ? "authorization_pending" : error, data["error_description"].to_s)
      end

      private def post_form(path, fields)
        @requester.call(
          "POST",
          "#{auth_host}#{path}",
          request_headers,
          URI.encode_www_form(fields)
        )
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

      private def resolve_interval(raw_value)
        raw = raw_value.to_i
        if @config["interval_ms"]
          return raw.positive? ? [((raw / 1000.0).ceil), 1].max : 5
        end

        raw.positive? ? raw : 5
      end

      private def device_authorization_path
        @config["device_authorization_path"] || DEFAULT_DEVICE_AUTHORIZATION_PATH
      end

      private def token_path
        @config["token_path"] || DEFAULT_TOKEN_PATH
      end

      private def poll_code_field
        @config["poll_code_field"] || DEFAULT_POLL_CODE_FIELD
      end

      private def pkce?
        @config["pkce"] == true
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
