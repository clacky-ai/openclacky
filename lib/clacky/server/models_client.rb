# frozen_string_literal: true

require "faraday"
require "json"

module Clacky
  module Server
    # Shared GET client for the gateway's model metadata endpoints (/models,
    # /model-promos). Used by media preflight, model discovery and the promotion
    # table, so URL building, auth headers, timeouts and error classification
    # live in one place.
    module ModelsClient
      DEFAULT_TIMEOUT = 10
      DEFAULT_OPEN_TIMEOUT = 5

      # Returns { ok: true, body: "..." } on success, or a failure hash
      # { ok: false, message: "...", code: "...", params: {...} } whose English
      # message is surfaced directly by /api/config/models/list.
      def self.fetch(base_url:, api_key: nil, path: "/models",
                     timeout: DEFAULT_TIMEOUT, open_timeout: DEFAULT_OPEN_TIMEOUT)
        url = "#{base_url.to_s.chomp("/")}/#{path.to_s.sub(%r{\A/}, "")}"
        conn = Faraday.new(url: url) do |f|
          f.options.timeout      = timeout
          f.options.open_timeout = open_timeout
        end

        response =
          begin
            conn.get do |req|
              unless api_key.to_s.empty?
                req.headers["Authorization"] = "Bearer #{api_key}"
              end
              req.headers["Accept"] = "application/json"
            end
          rescue Faraday::Error => e
            return { ok: false, message: "Network error: #{e.message}",
                     code: "network_error", params: { message: e.message } }
          end

        case response.status
        when 401, 403
          return { ok: false, message: "Authentication failed (HTTP #{response.status}). Check API key.",
                   code: "auth_failed", params: { status: response.status } }
        when 404
          return { ok: false, message: "Endpoint not found at #{url}. Check Base URL.",
                   code: "endpoint_not_found", params: { url: url } }
        end

        unless response.success?
          body_text = response.body.to_s[0, 200]
          return { ok: false, message: "HTTP #{response.status}: #{body_text}",
                   code: "http_error", params: { status: response.status, message: body_text } }
        end

        { ok: true, body: response.body.to_s }
      end

      # Returns { ok: true, ids: [...] } when the endpoint answered — ids is []
      # when the body exposes no model ids — or the same failure hash as
      # ModelsClient.fetch. The media test endpoints only consume code/params
      # so the UI can localize them.
      def self.model_ids(base_url:, api_key:)
        result = fetch(base_url: base_url, api_key: api_key)
        return result unless result[:ok]

        body = JSON.parse(result[:body]) rescue nil
        # Elements are usually {"id"=>...} hashes, but some gateways serve
        # plain string arrays; `String#[]` would be a substring search there,
        # so dispatch on type and drop entries without a usable id.
        ids =
          if body.is_a?(Hash) && body["data"].is_a?(Array)
            body["data"].map { |m| m.is_a?(Hash) ? m["id"].to_s : m.to_s }
          elsif body.is_a?(Array)
            body.map { |m| m.is_a?(Hash) ? m["id"].to_s : m.to_s }
          else
            []
          end
        ids = ids.reject(&:empty?)

        { ok: true, ids: ids }
      end
    end

    # Global promotion table read from the public, keyless GET /model-promos.
    # The gateway owns every discount rule, so the gem never has to ship a
    # matching price list. A successful response is authoritative: models it
    # does not mention get no promotion. nil means the lookup failed or the
    # gateway predates the endpoint, so the caller may fall back to built-in
    # rules.
    module ModelPromos
      SUCCESS_TTL = 60
      FAILURE_TTL = 10
      PROMO_VERSION = 1
      GATEWAY_URL = "https://api.openclacky.com"
      PROMO_PATH = "/model-promos"

      @mutex = Mutex.new
      @cache = nil

      def self.fetch
        now = Time.now
        cached = @mutex.synchronize { @cache }
        if cached
          ttl = cached[:promos].nil? ? FAILURE_TTL : SUCCESS_TTL
          return cached[:promos] if now - cached[:at] < ttl
        end

        promos = fetch_promos
        @mutex.synchronize { @cache = { at: now, promos: promos } }
        promos
      end

      def self.reset_cache!
        @mutex.synchronize { @cache = nil }
      end

      def self.fetch_promos
        result = ModelsClient.fetch(base_url: GATEWAY_URL, path: PROMO_PATH, timeout: 3, open_timeout: 2)
        return nil unless result[:ok]

        parse_promos(result[:body])
      rescue StandardError
        nil
      end

      def self.parse_promos(body)
        payload = JSON.parse(body.to_s)
        return nil unless payload.is_a?(Hash) && payload["promos"].is_a?(Hash)
        # A gateway that predates /model-promos returns 404; one that serves the
        # endpoint without promo_version is likewise not authoritative, so
        # both fall back to the built-in rules instead of wiping discounts.
        return nil unless payload["promo_version"].to_i >= PROMO_VERSION

        promos = {}
        payload["promos"].each do |alias_name, raw|
          id = alias_name.to_s.strip.downcase
          next if id.empty? || !raw.is_a?(Hash)
          promo = normalize_promo(raw)
          promos[id] = promo if promo
        end
        promos
      rescue JSON::ParserError
        nil
      end

      def self.normalize_promo(raw)
        rate = raw["rate"].to_f
        return nil unless rate.finite?
        return nil if rate <= 0.0 || rate > 1.0

        promo = {
          rate: rate,
          reason: raw["reason"].to_s.downcase == "channel" ? "channel" : "promo"
        }
        ends_at = raw["ends_at"].to_s
        promo[:ends_at] = ends_at unless ends_at.empty?
        starts_at = raw["starts_at"].to_s
        promo[:starts_at] = starts_at unless starts_at.empty?
        promo
      end
    end
  end
end
