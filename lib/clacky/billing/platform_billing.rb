# frozen_string_literal: true

require "uri"
require_relative "../platform_http_client"

module Clacky
  module Billing
    # Authoritative usage data from the OpenClacky platform.
    #
    # The gateway records usage against real upstream model ids, while the
    # client persists the user-facing alias (e.g. "dsk-deepseek-v4-pro" is
    # stored as "deepseek-v4-pro" upstream). These tables bridge the two so
    # the billing UI can merge platform data with local data under one name.
    module PlatformBilling
      # alias → real upstream model id, used to translate the model filter
      # before querying the platform API. Vertex ids are preferred as the
      # "primary" id where the gateway can dispatch an alias two ways.
      # Retired aliases stay here so usage recorded under them still resolves.
      ALIAS_TO_REAL = {
        # deepseek (dsk-)
        # REAL_TO_ALIAS is built with Hash#invert, which keeps the last entry
        # per real id — list the current alias after its retired predecessor.
        "dsk-deepseek-flash"               => "deepseek-flash",
        "dsk-deepseek-v4.1-flash"          => "deepseek-flash",
        "dsk-deepseek-v4-pro"              => "deepseek-v4-pro",
        "dsk-deepseek-v4-flash"            => "deepseek-v4-flash",
        "dsk-deepseek-v4-flash-vision-exp" => "deepseek-v4-flash-vision-exp",
        # gpt via bedrock (abs-, OpenAI-compatible endpoint)
        "abs-gpt-6.3-astra" => "global.openai.gpt-6.3-astra",
        "abs-gpt-6.2-astra" => "global.openai.gpt-6.2-astra",
        "abs-gpt-6.2-sol"   => "global.openai.gpt-6.2-sol",
        "abs-gpt-6-astra"  => "global.openai.gpt-6-astra",
        "abs-gpt-6.1-terra" => "global.openai.gpt-6.1-terra",
        "abs-gpt-6.1-sol"  => "global.openai.gpt-6.1-sol",
        "abs-gpt-6-sol"    => "global.openai.gpt-6-sol",
        "abs-gpt-6-luna"   => "global.openai.gpt-6-luna",
        "abs-gpt-5.6-sol"   => "global.openai.gpt-5.6-sol",
        "abs-gpt-5.6-terra" => "global.openai.gpt-5.6-terra",
        "abs-gpt-5.6-luna"  => "global.openai.gpt-5.6-luna",
        # claude via bedrock (abs-)
        "abs-claude-fable-5-2"  => "global.anthropic.claude-fable-5-2",
        "abs-claude-fable-5-1"  => "global.anthropic.claude-fable-5-1",
        "abs-claude-fable-5"    => "global.anthropic.claude-fable-5",
        "abs-claude-opus-5-6"   => "global.anthropic.claude-opus-5-6",
        "abs-claude-opus-5-5"   => "global.anthropic.claude-opus-5-5",
        "abs-claude-opus-5"     => "global.anthropic.claude-opus-5",
        "abs-claude-opus-4-8"   => "global.anthropic.claude-opus-4-8",
        "abs-claude-opus-4-7"   => "global.anthropic.claude-opus-4-7",
        "abs-claude-opus-4-6"   => "global.anthropic.claude-opus-4-6",
        "abs-claude-sonnet-5-6" => "global.anthropic.claude-sonnet-5-6",
        "abs-claude-sonnet-5-5" => "global.anthropic.claude-sonnet-5-5",
        "abs-claude-sonnet-5"   => "global.anthropic.claude-sonnet-5",
        "abs-claude-sonnet-4-6" => "global.anthropic.claude-sonnet-4-6",
        "abs-claude-sonnet-4-5" => "global.anthropic.claude-sonnet-4-5",
        "abs-claude-haiku-5-5"  => "global.anthropic.claude-haiku-5-5",
        "abs-claude-haiku-4-5"  => "global.anthropic.claude-haiku-4-5",
        # GPT / GLM / Kimi / Grok via TokHub (oc-). The gateway books these under the
        # alias itself, so the mapping is an identity — it exists so the billing UI
        # can resolve the alias instead of dropping the record as unknown.
        "oc-gpt-6.3-astra"      => "oc-gpt-6.3-astra",
        "oc-gpt-6.2-astra"      => "oc-gpt-6.2-astra",
        "oc-gpt-6.2-sol"        => "oc-gpt-6.2-sol",
        "oc-gpt-6.1-terra"      => "oc-gpt-6.1-terra",
        "oc-gpt-6-luna"         => "oc-gpt-6-luna",
        "oc-glm-5.3"            => "oc-glm-5.3",
        "oc-kimi-k3"            => "oc-kimi-k3",
        "oc-grok-4.7"           => "oc-grok-4.7",
        # gemini chat (or-)
        "or-gemini-4-argon"   => "gemini-4-argon",
        "or-gemini-4-neon"    => "gemini-4-neon",
        "or-gemini-4-carbon"  => "gemini-4-carbon",
        "or-gemini-4-hydrogen" => "gemini-4-hydrogen",
        "or-gemini-3-1-pro"   => "gemini-3.1-pro-preview",
        "or-gemini-3-8-flash" => "gemini-3.8-flash",
        "or-gemini-3-7-flash" => "gemini-3.7-flash",
        "or-gemini-3-6-flash" => "gemini-3.6-flash",
        "or-gemini-3-5-flash" => "gemini-3.5-flash",
        # image generation (or-)
        "or-gemini-nano-banana-3"   => "gemini-nano-banana-3",
        "or-gemini-nano-banana-2-1" => "gemini-nano-banana-2.1",
        "or-gemini-3-pro-image"     => "gemini-3-pro-image",
        "or-gemini-3-1-flash-image" => "gemini-3.1-flash-image",
        "or-gemini-3-1-flash-lite-image" => "gemini-3.1-flash-lite-image",
        "or-gpt-image-2-6"          => "openai/gpt-image-2.6-sunburst",
        "or-gpt-image-2-6-flare"    => "openai/gpt-image-2.6-flare",
        "or-seedream-5-5"           => "bytedance-seed/seedream-5-5",
        "or-seedream-5-0-flash"     => "bytedance-seed/seedream-5-0-flash",
        "or-gpt-image-2-5"          => "openai/gpt-image-2.5-sunburst",
        "or-gpt-image-2-5-flare"    => "openai/gpt-image-2.5-flare",
        "or-gpt-image-2"            => "openai/gpt-5.4-image-2",
        # video generation (or-)
        "or-veo-3"       => "veo-3.0-generate-001",
        "or-veo-3-fast"  => "veo-3.0-fast-generate-001",
        "or-veo-3-1"     => "veo-3.1-generate-001",
        "or-veo-3-1-fast" => "veo-3.1-fast-generate-001",
        "or-veo-3-1-lite" => "veo-3.1-lite-generate-001",
        "or-gemini-omni-flash" => "gemini-omni-1.2-flash",
        "or-seedance-2-6"       => "bytedance/seedance-2.6",
        "or-seedance-2-5"       => "bytedance/seedance-2.5",
        "or-seedance-2-5-flash" => "bytedance/seedance-2.5-flash",
        "or-wan-3-0"            => "alibaba/wan-3.0",
        # text-to-speech (or-)
        "or-tts-gemini-2-5-flash" => "gemini-2.5-flash-tts",
        "or-tts-gemini-2-5-pro"   => "gemini-2.5-pro-tts",
        "dsk-deepseek-tts"        => "deepseek-tts",
        # speech-to-text (or-)
        "dsk-deepseek-asr"        => "deepseek-asr",
        "or-stt-gemini-3-8-flash" => "gemini-3.8-flash",
        "or-stt-gemini-3-7-flash" => "gemini-3.7-flash",
        "or-stt-gemini-3-6-flash" => "gemini-3.6-flash",
        "or-stt-gemini-3-5-flash" => "gemini-3.5-flash",
        "or-stt-gemini-1-5-pro"   => "gemini-1.5-pro-002"
      }.freeze

      # real upstream model id → alias, for display. Includes the OpenRouter
      # fallback ids (google/…-preview) the gateway records when Vertex is
      # disabled, in addition to the primary Vertex ids in ALIAS_TO_REAL.
      REAL_TO_ALIAS = ALIAS_TO_REAL.invert.merge(
        "google/gemini-3.1-pro-preview"      => "or-gemini-3-1-pro",
        "google/gemini-3-pro-image-preview"  => "or-gemini-3-pro-image",
        # STT aliases reuse the chat real id; Hash#invert keeps the later STT
        # key, so pin these back to the chat alias for display.
        "gemini-3.8-flash" => "or-gemini-3-8-flash",
        "gemini-3.7-flash" => "or-gemini-3-7-flash",
        "gemini-3.6-flash" => "or-gemini-3-6-flash",
        "gemini-3.5-flash" => "or-gemini-3-5-flash"
      ).freeze

      class << self
        # Translate a real upstream model id back to the user-facing alias.
        # Unknown ids pass through unchanged (other providers' local records).
        def display_model(real_id)
          REAL_TO_ALIAS.fetch(real_id, real_id)
        end

        # Translate a user-facing alias to the primary real upstream model id.
        # Returns nil when the alias is not an openclacky model.
        def real_model(alias_name)
          ALIAS_TO_REAL[alias_name]
        end

        # Fetch and merge usage summaries across multiple openclacky keys
        # (e.g. several accounts). The platform bills per key, so summing
        # per-key results yields the combined total. Failing keys
        # (invalid/revoked) are skipped; returns nil only when every key fails.
        def fetch_summary_merged(api_keys, period:, model: nil)
          summaries = parallel_fetch(Array(api_keys).uniq) { |key| fetch_summary(key, period: period, model: model) }.compact
          return nil if summaries.empty?

          summaries.reduce { |acc, summary| merge_summaries(acc, summary) }
        end

        # Fetch and merge daily breakdowns across multiple openclacky keys.
        # Same skip-on-failure semantics as fetch_summary_merged.
        def fetch_daily_merged(api_keys, days:, model: nil)
          dailies = parallel_fetch(Array(api_keys).uniq) { |key| fetch_daily(key, days: days, model: model) }.compact
          return nil if dailies.empty?

          { days: merge_daily_entries(dailies.flat_map { |daily| daily[:days] }) }
        end

        # Fetch authoritative usage summary for the platform (openclacky).
        # Returns a hash shaped like BillingStore#summary, or nil on failure.
        def fetch_summary(api_key, period:, model: nil)
          path = "/api/v1/usage/summary?period=#{period}"
          path += "&model=#{URI.encode_www_form_component(model)}" if model && !model.empty?

          data = request(api_key, path)
          data && normalize_summary(data)
        end

        # Fetch authoritative daily breakdown for the platform (openclacky).
        # Returns { days: [...] } or nil on failure.
        def fetch_daily(api_key, days:, model: nil)
          path = "/api/v1/usage/daily?days=#{days}"
          path += "&model=#{URI.encode_www_form_component(model)}" if model && !model.empty?

          data = request(api_key, path)
          return nil unless data.is_a?(Hash)

          days_data = data["days"] || data[:days] || []
          days_data = days_data.map do |d|
            next d unless d.is_a?(Hash)

            align_prompt_tokens(d.transform_keys(&:to_sym))
          end
          { days: days_data }
        end

        # Fetch the account credit balance behind an openclacky key. The
        # platform reports one balance per account regardless of which key
        # asks, so the caller only needs a single key.
        # Returns { balance:, currency:, sufficient: } or nil on failure.
        # `sufficient` mirrors the platform's own is_available flag so the UI
        # never has to hard-code the minimum-credit threshold; it is nil when an
        # older platform build omits the field.
        def fetch_balance(api_key)
          data = request(api_key, "/api/v1/balance")
          return nil unless data.is_a?(Hash)

          info = Array(data["balance_infos"] || data[:balance_infos]).first
          return nil unless info.is_a?(Hash)

          total = info["total_balance"] || info[:total_balance]
          return nil if total.nil?

          sufficient = data.key?("is_available") ? data["is_available"] : data[:is_available]
          {
            balance: total.to_f,
            currency: (info["currency"] || info[:currency] || "USD").to_s,
            sufficient: sufficient
          }
        end

        private def request(api_key, path)
          client = Clacky::PlatformHttpClient.new
          result = client.get(path, headers: { "Authorization" => "Bearer #{api_key}" })
          result[:success] ? result[:data] : nil
        rescue StandardError
          nil
        end

        # Every key is one remote round-trip; fetching them in sequence stacks
        # the network latency (3 keys × ~2s ≈ 6s per panel open), so fan the
        # keys out and pay the slowest single request instead of the sum.
        private def parallel_fetch(keys, &fetch)
          keys.map { |key| ThreadRegistry.spawn(name: "billing-usage-fetch") { fetch.call(key) } }.map(&:value)
        end

        private def merge_summaries(a, b)
          merged = {}
          (a.keys | b.keys).each do |key|
            merged[key] =
              case key
              when :by_model then merge_by_model(a[:by_model], b[:by_model])
              when :by_day   then merge_by_day(a[:by_day], b[:by_day])
              else merge_value(a[key], b[key])
              end
          end
          merged
        end

        private def merge_by_model(a, b)
          merged = {}
          (a || {}).each { |model, entry| merged[model] = entry }
          (b || {}).each do |model, entry|
            merged[model] = merged.key?(model) ? merge_entries(merged[model], entry) : entry
          end
          merged
        end

        private def merge_by_day(a, b)
          merged = {}
          (a || {}).each { |date, cost| merged[date] = cost.to_f }
          (b || {}).each { |date, cost| merged[date] = (merged[date] || 0.0) + cost.to_f }
          merged
        end

        private def merge_daily_entries(entries)
          by_date = {}
          entries.each do |entry|
            next unless entry.is_a?(Hash)

            date = entry[:date] || entry["date"]
            next if date.nil?

            by_date[date] = by_date.key?(date) ? merge_entries(by_date[date], entry) : entry
          end
          by_date.values.sort_by { |entry| entry[:date].to_s }
        end

        private def merge_entries(a, b)
          merged = {}
          (a.keys | b.keys).each { |key| merged[key] = merge_value(a[key], b[key]) }
          merged
        end

        # Sum numeric leaf fields. Non-numeric fields (period, from/to,
        # source) are identical across keys — they come from the same query
        # shape — so the first value wins.
        private def merge_value(a, b)
          return b if a.nil?
          return a if b.nil?
          return a + b if a.is_a?(Numeric) && b.is_a?(Numeric)

          a
        end

        # Normalise the platform summary (string keys) to the same shape as
        # BillingStore#summary (symbol keys, symbol-keyed by_model entries).
        private def normalize_summary(data)
          return nil unless data.is_a?(Hash)

          normalized = data.transform_keys(&:to_sym)
          if normalized[:by_model].is_a?(Hash)
            normalized[:by_model] = normalized[:by_model].transform_values do |entry|
              entry.is_a?(Hash) ? entry.transform_keys(&:to_sym) : entry
            end
          end
          align_prompt_tokens(normalized)
          normalized
        end

        # The platform reports prompt_tokens as Anthropic's input_tokens (the
        # post-cache tail), while local records store prompt_tokens with
        # cache_read already folded in. Fold cache_read back so prompt/total
        # line up and the UI's `prompt - cache_read` never goes negative.
        private def align_prompt_tokens(entry)
          cache_read = entry[:cache_read_tokens].to_i
          entry[:prompt_tokens] = entry[:prompt_tokens].to_i + cache_read
          entry[:total_tokens] = entry[:total_tokens].to_i + cache_read if entry.key?(:total_tokens)
          entry[:tokens] = entry[:tokens].to_i + cache_read if entry.key?(:tokens)
          entry
        end
      end
    end
  end
end
