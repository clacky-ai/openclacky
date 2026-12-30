# frozen_string_literal: true

require "json"
require "uri"
require "net/http"
require "rbconfig"

module Clacky
  module Channel
    module Adapters
      module Wecom
        # QR bind flow for WeCom smart bots — lets a user create a bot by
        # scanning a QR code with the WeCom app, without copying Bot ID/Secret.
        #
        # Protocol (same endpoints the WeCom console uses; not part of the
        # public developer API, so they may change without notice):
        #   1. GET /ai/qc/generate?source=...&plat=... -> { scode, auth_url }
        #   2. render auth_url as a QR code for the user to scan
        #   3. GET /ai/qc/query_result?scode=... ->
        #        status "init"/"pending" while waiting
        #        status "success" with bot_info { botid, secret } once created
        #      The result is readable only once. The API returns "pending" for
        #      an invalid or expired code, so expiry is tracked locally.
        class QrBinder
          HOST          = "work.weixin.qq.com"
          GENERATE_PATH = "/ai/qc/generate"
          QUERY_PATH    = "/ai/qc/query_result"
          SOURCE        = "openclacky"
          EXPIRES_IN    = 300 # QR code lifetime in seconds

          STATUS_PENDING = :pending
          STATUS_SUCCESS = :success
          STATUS_EXPIRED = :expired

          class BindError < StandardError; end

          def initialize(open_timeout: 10, read_timeout: 15)
            @open_timeout = open_timeout
            @read_timeout = read_timeout
          end

          # Request a new QR code.
          # @return [Hash] { scode:, auth_url: }
          def create_task(source: SOURCE)
            resp = get_json(GENERATE_PATH, source: source, plat: platform_code)
            data = resp.is_a?(Hash) && resp["data"].is_a?(Hash) ? resp["data"] : {}
            scode    = data["scode"].to_s
            auth_url = data["auth_url"].to_s

            raise BindError, "generate: missing scode" if scode.empty?
            raise BindError, "generate: unexpected auth_url" unless valid_auth_url?(auth_url)

            { scode: scode, auth_url: auth_url }
          end

          # Check whether the QR code has been scanned.
          # @param scode [String] code returned by create_task
          # @param created_at [Integer, nil] unix time the code was issued;
          #   when given, a code older than EXPIRES_IN is reported as expired
          # @return [Hash] { status:, bot_id:, secret: }
          def poll(scode, created_at: nil)
            if created_at && (Time.now.to_i - created_at.to_i) >= EXPIRES_IN
              return { status: STATUS_EXPIRED }
            end

            resp = get_json(QUERY_PATH, scode: scode)
            data = resp.is_a?(Hash) && resp["data"].is_a?(Hash) ? resp["data"] : {}

            if data["status"].to_s == "success"
              info   = data["bot_info"].is_a?(Hash) ? data["bot_info"] : {}
              bot_id = info["botid"].to_s
              secret = info["secret"].to_s
              raise BindError, "query_result: missing bot credentials" if bot_id.empty? || secret.empty?

              return { status: STATUS_SUCCESS, bot_id: bot_id, secret: secret }
            end

            { status: STATUS_PENDING }
          end

          # Platform flag expected by the generate endpoint: 1 macOS, 2 Windows,
          # 3 Linux; omitted on anything else.
          def platform_code
            host = RbConfig::CONFIG["host_os"].to_s
            return 1 if host.match?(/darwin/i)
            return 2 if host.match?(/mswin|mingw|cygwin/i)
            return 3 if host.match?(/linux/i)
            nil
          end

          private def valid_auth_url?(url)
            uri = URI.parse(url)
            uri.is_a?(URI::HTTP) && uri.host == HOST
          rescue URI::InvalidURIError
            false
          end

          private def get_json(path, params)
            query = URI.encode_www_form(params.compact)
            uri   = URI("https://#{HOST}#{path}?#{query}")
            http  = Net::HTTP.new(uri.host, uri.port)
            http.use_ssl      = true
            http.open_timeout = @open_timeout
            http.read_timeout = @read_timeout

            req = Net::HTTP::Get.new(uri.request_uri)
            req["Accept"] = "application/json"

            res = http.request(req)
            raise BindError, "HTTP #{res.code} from #{path}" unless res.code.to_i.between?(200, 299)

            parsed =
              begin
                JSON.parse(res.body.to_s)
              rescue JSON::ParserError
                raise BindError, "non-JSON response from #{path}"
              end
            raise BindError, "unexpected response from #{path}" unless parsed.is_a?(Hash)

            parsed
          end
        end
      end
    end
  end
end
