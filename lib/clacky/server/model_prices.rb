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
    module ModelPrices
      # Priced like any other row, so the baseline reads 1x at its current
      # price and follows promotions as they start or end.
      BASELINE_MODEL = "abs-claude-sonnet-5-5"

      def self.build(models_query, now: Time.now)
        names = (models_query || "").split(",").map(&:strip).reject(&:empty?)

        baseline = billed(BASELINE_MODEL, now)
        base_total = baseline[:in] + baseline[:out]

        prices = {}
        names.each do |name|
          entry = billed(name, now)
          next unless entry
          entry[:ratio] = (entry[:in] + entry[:out]) / base_total
          prices[name] = entry
        end

        {
          baseline: { model: BASELINE_MODEL, in: baseline[:in], out: baseline[:out] },
          prices: prices
        }
      end

      def self.billed(name, now)
        pricing = Clacky::ModelPricing.get_pricing(name)
        pricing = Clacky::ModelPricing.resolve_deepseek_tier(pricing, now) if pricing && pricing[:deepseek]
        return nil unless pricing
        info = Clacky::ModelPricing.discount_info(name)
        rate = info ? info[:rate] : 1.0
        markup = Clacky::ModelPricing.markup_rate(name)
        # Rates are not powers of two, so the discounted product carries float
        # noise (3.0 * 0.95 == 2.8499999999999996) that would surface verbatim
        # in the picker tooltips. Four decimals is already finer than any
        # listed price.
        entry = {
          in: (pricing[:input][:default] * rate * markup).round(4),
          out: (pricing[:output][:default] * rate * markup).round(4)
        }
        entry[:discount] = { rate: rate, reason: info[:reason] } if rate < 1.0
        entry
      end
    end
  end
end
