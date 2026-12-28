# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

module Clacky
  module OAuth
    # Minimal JSON-over-HTTP helper shared by the OAuth flows.
    #
    # `requester` is injectable (method/url/headers/body → Response) so specs
    # never touch the network.
    module Http
      Response = Struct.new(:status, :headers, :body)
      MAX_RESPONSE_BYTES = 1_048_576
      DEFAULT_OPEN_TIMEOUT = 10
      DEFAULT_READ_TIMEOUT = 30
      class Error < StandardError; end

      module_function

      def request(method, url, headers = {}, body = nil,
                  open_timeout: DEFAULT_OPEN_TIMEOUT, read_timeout: DEFAULT_READ_TIMEOUT)
        uri = URI.parse(url)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = open_timeout
        http.read_timeout = read_timeout
        klass = method.to_s.upcase == "GET" ? Net::HTTP::Get : Net::HTTP::Post
        req = klass.new(uri.request_uri)
        headers.each { |key, value| req[key] = value.to_s }
        req.body = body if body
        raw = http.request(req)
        body_text = raw.body.to_s
        raise Error, "response too large" if body_text.bytesize > MAX_RESPONSE_BYTES
        Response.new(raw.code.to_i, raw.each_header.to_h, body_text)
      rescue StandardError => e
        raise e if e.is_a?(Error)
        raise Error, "OAuth network request failed (#{e.class})"
      end

      def parse_json(response)
        return {} if response.body.to_s.strip.empty?
        value = JSON.parse(response.body)
        value.is_a?(Hash) ? value : {}
      rescue JSON::ParserError
        {}
      end
    end
  end
end
