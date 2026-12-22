# frozen_string_literal: true

module Clacky
  module Server
    # GET /api/model_prices?models=a,b,c
    # Resolves each model's input/output price (USD per 1M tokens) from
    # Clacky::ModelPricing plus a cost ratio vs the baseline model, so the
    # web UI never hardcodes prices - updating PRICING_TABLE is enough.
    # Prices are what the platform actually bills: post-promotion rates plus
    # any lane markup. `discount` is present when a promotion applied,
    # carrying both the rate and its reason ("channel" or "promo") so the UI
    # can pick the right explanation.
    #
    # `promos` is the gateway's promo map. When given (even as an empty hash)
    # it is authoritative and DISCOUNT_RULES is ignored, so a promotion can be
    # changed or cancelled in the gateway config without shipping a new gem.
    # nil falls back to the built-in rules for offline / third-party setups.
    module ModelPrices
      BASELINE_MODEL = "claude-sonnet-5"

      def self.build(models_query, promos: nil, now: Time.now)
        names = (models_query || "").split(",").map(&:strip).reject(&:empty?)

        baseline = Clacky::ModelPricing.get_pricing(BASELINE_MODEL)
        base_total = baseline[:input][:default] + baseline[:output][:default]

        prices = {}
        names.each do |name|
          pricing = Clacky::ModelPricing.get_pricing(name)
          pricing = Clacky::ModelPricing.resolve_deepseek_tier(pricing, now) if pricing && pricing[:deepseek]
          next unless pricing

          info =
            if promos.nil?
              Clacky::ModelPricing.discount_info(name)
            else
              promo = lookup_promo(promos, name)
              promo ? promo_info(promo) : nil
            end
          rate = info ? info[:rate] : 1.0
          markup = Clacky::ModelPricing.markup_rate(name)
          # Rates are not powers of two, so the discounted product carries float
          # noise (3.0 * 0.95 == 2.8499999999999996) that would surface verbatim
          # in the picker tooltips. Four decimals is already finer than any
          # listed price.
          pin  = (pricing[:input][:default] * rate * markup).round(4)
          pout = (pricing[:output][:default] * rate * markup).round(4)
          entry = { in: pin, out: pout, ratio: (pin + pout) / base_total }
          if rate < 1.0
            discount = { rate: rate, reason: info[:reason] || "promo" }
            discount[:ends_at] = info[:ends_at] if info[:ends_at]
            discount[:starts_at] = info[:starts_at] if info[:starts_at]
            entry[:discount] = discount
          end
          prices[name] = entry
        end

        {
          baseline: {
            model: BASELINE_MODEL,
            in: baseline[:input][:default],
            out: baseline[:output][:default]
          },
          prices: prices
        }
      end

      def self.lookup_promo(promos, name)
        key = name.to_s.strip
        promos[key] || promos[key.downcase] ||
          promos[key.to_sym] || promos[key.downcase.to_sym]
      end

      def self.promo_info(promo)
        raw = promo.is_a?(Hash) ? promo : {}
        rate = (raw[:rate] || raw["rate"]).to_f
        return nil unless rate.finite?
        return nil if rate <= 0.0 || rate > 1.0

        reason = (raw[:reason] || raw["reason"]).to_s.downcase == "channel" ? "channel" : "promo"
        info = { rate: rate, reason: reason }
        ends_at = raw[:ends_at] || raw["ends_at"]
        info[:ends_at] = ends_at.to_s unless ends_at.to_s.empty?
        starts_at = raw[:starts_at] || raw["starts_at"]
        info[:starts_at] = starts_at.to_s unless starts_at.to_s.empty?
        info
      end
    end
  end
end
