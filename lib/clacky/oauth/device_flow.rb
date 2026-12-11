# frozen_string_literal: true

require "json"
require "uri"
require_relative "http"
require_relative "device_identity"

module Clacky
  module OAuth
    # RFC 8628 device authorization grant against a provider's OAuth host.
    #
    # The browser navigation is left to the caller: `start` returns the
    # verification URL and user code, and the caller polls `poll` at the
    # server-advertised interval until the user approves in the browser.
    class DeviceFlow
      class Error < StandardError; end

      DEVICE_CODE_GRANT = "urn:ietf:params:oauth:grant-type:device_code"

      Start = Struct.new(:device_code, :user_code, :verification_uri, :verification_uri_complete, :expires_in, :interval)
      Poll  = Struct.new(:status, :token, :error, :error_description)

      def initialize(config:, requester: nil, home: Dir.home)
        @config = config || {}
        @requester = requester || Http.method(:request)
        @home = home
      end

      def start
        response = post_form("/api/oauth/device_authorization", "client_id" => client_id)
        data = Http.parse_json(response)
        unless response.status == 200 && data["device_code"]
          raise Error, "device authorization failed (#{response.status})"
        end

        Start.new(
          data["device_code"].to_s,
          data["user_code"].to_s,
          data["verification_uri"].to_s,
          (data["verification_uri_complete"] || data["verification_uri"]).to_s,
          data["expires_in"].to_i,
          data["interval"].to_i.positive? ? data["interval"].to_i : 5
        )
      end

      def poll(device_code)
        response = post_form(
          "/api/oauth/token",
          "client_id"   => client_id,
          "device_code" => device_code,
          "grant_type"  => DEVICE_CODE_GRANT
        )
        data = Http.parse_json(response)

        if response.status == 200 && data["access_token"]
          return Poll.new(:success, data, nil, nil)
        end
        raise Error, "token polling failed (#{response.status})" if response.status >= 500

        error = data["error"].to_s
        # Only an expired device code is terminal; every other status means
        # "keep polling" (the backend does not implement slow_down).
        return Poll.new(:expired, nil, error, data["error_description"].to_s) if error == "expired_token"

        Poll.new(:pending, nil, error.empty? ? "authorization_pending" : error, data["error_description"].to_s)
      end

      private def post_form(path, fields)
        @requester.call(
          "POST",
          "#{auth_host}#{path}",
          DeviceIdentity.headers(@config["device_headers"], home: @home)
                         .merge("Content-Type" => "application/x-www-form-urlencoded",
                                "Accept" => "application/json"),
          URI.encode_www_form(fields)
        )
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
