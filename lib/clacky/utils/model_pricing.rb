# frozen_string_literal: true

module Clacky
  # Module for handling AI model pricing
  # Supports different pricing tiers and prompt caching
  module ModelPricing
    # Pricing per 1M tokens (MTok) in USD
    # All pricing is based on official API documentation
    PRICING_TABLE = {
      # Claude Fable 5.2 — cheaper than 5.1 ($8/$40, cache read $0.20,
      # cache write $10). Source: Anthropic pricing table.
      "claude-fable-5-2" => {
        input: {
          default: 8.00,               # $8/MTok for prompts ≤ 200K tokens
          over_200k: 8.00
        },
        output: {
          default: 40.00,             # $40/MTok for prompts ≤ 200K tokens
          over_200k: 40.00
        },
        cache: {
          write: 10.00,               # $10/MTok cache write (5-min tier)
          read: 0.20                  # $0.20/MTok cache read
        }
      },

      # Claude Fable 5.1 — same input/output as Fable 5, but cache read is
      # $0.25/MTok (vs $1.00 for Fable 5). Source: Anthropic pricing table.
      "claude-fable-5-1" => {
        input: {
          default: 10.00,              # $10/MTok for prompts ≤ 200K tokens
          over_200k: 10.00
        },
        output: {
          default: 50.00,             # $50/MTok for prompts ≤ 200K tokens
          over_200k: 50.00
        },
        cache: {
          write: 12.50,               # $12.50/MTok cache write (5-min tier)
          read: 0.25                  # $0.25/MTok cache read
        }
      },

      # Claude 4.5 models - tiered pricing based on prompt length
      "claude-fable-5" => {
        input: {
          default: 10.00,              # $10/MTok for prompts ≤ 200K tokens
          over_200k: 10.00             # same for all tiers
        },
        output: {
          default: 50.00,             # $50/MTok for prompts ≤ 200K tokens
          over_200k: 50.00            # same for all tiers
        },
        cache: {
          write: 12.50,               # $12.50/MTok cache write (5-min tier)
          read: 1.00                  # $1.00/MTok cache read
        }
      },

      # Claude Sonnet 5 (2026) — flat rate, no 200K tier (matches
      # llm_proxy's costMap: single price regardless of prompt length).
      # Source: openclacky-platform/llm_proxy/internal/proxy/proxy.go
      "claude-sonnet-5" => {
        input: {
          default: 2.00,               # $2/MTok, same for all tiers
          over_200k: 2.00
        },
        output: {
          default: 10.00,              # $10/MTok, same for all tiers
          over_200k: 10.00
        },
        cache: {
          write: 2.50,                 # $2.50/MTok cache write
          read: 0.20                   # $0.20/MTok cache read
        }
      },

      # Claude Sonnet 5.5 (2026) — same input/output as Sonnet 5, but its
      # cache read was halved on 2026-10-07 ($0.20 -> $0.10), so the two
      # entries can no longer be shared.
      # Source: openclacky-platform/llm_proxy/internal/proxy/proxy.go
      "claude-sonnet-5.5" => {
        input: {
          default: 2.00,               # $2/MTok, same for all tiers
          over_200k: 2.00
        },
        output: {
          default: 10.00,              # $10/MTok, same for all tiers
          over_200k: 10.00
        },
        cache: {
          write: 2.50,                 # $2.50/MTok cache write (5min TTL)
          read: 0.10                   # $0.10/MTok cache read — 0.05x base input
        }
      },

      # Claude Sonnet 5.6 (2026) — same $2/$10 card as Sonnet 5.5: $2.50 cache
      # write, $0.10 cache read. Own key so the dash-form alias never falls
      # through to the Sonnet 5 branch below.
      "claude-sonnet-5.6" => {
        input: {
          default: 2.00,               # $2/MTok, same for all tiers
          over_200k: 2.00
        },
        output: {
          default: 10.00,              # $10/MTok, same for all tiers
          over_200k: 10.00
        },
        cache: {
          write: 2.50,                 # $2.50/MTok cache write (5min TTL)
          read: 0.10                   # $0.10/MTok cache read — 0.05x base input
        }
      },

      "claude-opus-5.5" => {
        input: {
          default: 4.00,               # $4/MTok, same for all tiers
          over_200k: 4.00
        },
        output: {
          default: 20.00,              # $20/MTok, same for all tiers
          over_200k: 20.00
        },
        cache: {
          write: 5.00,                 # $5/MTok cache write (5min TTL)
          read: 0.20                   # $0.20/MTok cache read — 0.05x base input, not the usual 0.1x
        }
      },

      # Claude Opus 5.6 (2026) — same $4/$20 card as Opus 5.5: $5 cache write,
      # $0.20 cache read. Kept separate from "claude-opus-5" so its dash-form
      # alias does not fall through to the $5/$25 Opus 5 card.
      "claude-opus-5.6" => {
        input: {
          default: 4.00,               # $4/MTok, same for all tiers
          over_200k: 4.00
        },
        output: {
          default: 20.00,              # $20/MTok, same for all tiers
          over_200k: 20.00
        },
        cache: {
          write: 5.00,                 # $5/MTok cache write (5min TTL)
          read: 0.20                   # $0.20/MTok cache read — 0.05x base input
        }
      },

      "claude-opus-5" => {
        input: {
          default: 5.00,               # $5/MTok, same for all tiers
          over_200k: 5.00
        },
        output: {
          default: 25.00,              # $25/MTok, same for all tiers
          over_200k: 25.00
        },
        cache: {
          write: 6.25,                 # $6.25/MTok cache write
          read: 0.50                   # $0.50/MTok cache read
        }
      },

      "claude-opus-4.5" => {
        input: {
          default: 5.00,              # $5/MTok for prompts ≤ 200K tokens
          over_200k: 5.00             # same for all tiers
        },
        output: {
          default: 25.00,             # $25/MTok for prompts ≤ 200K tokens
          over_200k: 25.00            # same for all tiers
        },
        cache: {
          write: 6.25,                # $6.25/MTok cache write
          read: 0.50                  # $0.50/MTok cache read
        }
      },

      "claude-sonnet-4.5" => {
        input: {
          default: 3.00,              # $3/MTok for prompts ≤ 200K tokens
          over_200k: 6.00             # $6/MTok for prompts > 200K tokens
        },
        output: {
          default: 15.00,             # $15/MTok for prompts ≤ 200K tokens
          over_200k: 22.50            # $22.50/MTok for prompts > 200K tokens
        },
        cache: {
          write_default: 3.75,        # $3.75/MTok cache write (≤ 200K)
          write_over_200k: 7.50,      # $7.50/MTok cache write (> 200K)
          read_default: 0.30,         # $0.30/MTok cache read (≤ 200K)
          read_over_200k: 0.60        # $0.60/MTok cache read (> 200K)
        }
      },

      # Claude Haiku 5.5 (released 2026-10-07) — $0.10/MTok input and $0.50/MTok
      # output for prompts up to 100K, then 5x those rates above it. Its
      # breakpoint is the model's own, so the entry declares :tier_threshold and
      # keys its tiered rates as over_100k; every other Claude entry keeps the
      # global 200K tier.
      "claude-haiku-5.5" => {
        input: {
          default: 0.10,              # $0.10/MTok for prompts ≤ 100K tokens
          over_100k: 0.50             # $0.50/MTok for prompts > 100K tokens
        },
        output: {
          default: 0.50,              # $0.50/MTok for prompts ≤ 100K tokens
          over_100k: 2.50             # $2.50/MTok for prompts > 100K tokens
        },
        cache: {
          write_default: 0.125,       # $0.125/MTok cache write (≤ 100K)
          write_over_100k: 0.625,     # $0.625/MTok cache write (> 100K)
          read_default: 0.01,         # $0.01/MTok cache read (≤ 100K)
          read_over_100k: 0.05        # $0.05/MTok cache read (> 100K)
        },
        tier_threshold: 100_000
      },

      "claude-haiku-4.5" => {
        input: {
          default: 1.00,              # $1/MTok
          over_200k: 1.00             # same for all tiers
        },
        output: {
          default: 5.00,              # $5/MTok
          over_200k: 5.00             # same for all tiers
        },
        cache: {
          write: 1.25,                # $1.25/MTok cache write
          read: 0.10                  # $0.10/MTok cache read
        }
      },

      # Claude 3.5 models (for backwards compatibility)
      "claude-3-5-sonnet-20241022" => {
        input: {
          default: 3.00,
          over_200k: 6.00
        },
        output: {
          default: 15.00,
          over_200k: 22.50
        },
        cache: {
          write_default: 3.75,
          write_over_200k: 7.50,
          read_default: 0.30,
          read_over_200k: 0.60
        }
      },

      "claude-3-5-sonnet-20240620" => {
        input: {
          default: 3.00,
          over_200k: 6.00
        },
        output: {
          default: 15.00,
          over_200k: 22.50
        },
        cache: {
          write_default: 3.75,
          write_over_200k: 7.50,
          read_default: 0.30,
          read_over_200k: 0.60
        }
      },

      "claude-3-5-haiku-20241022" => {
        input: {
          default: 1.00,
          over_200k: 1.00
        },
        output: {
          default: 5.00,
          over_200k: 5.00
        },
        cache: {
          write: 1.25,
          read: 0.10
        }
      },

      # DeepSeek V4 models
      # Source: https://api-docs.deepseek.com/quick_start/pricing (USD / 1M tokens)
      # DeepSeek billing model:
      #   - "cache miss input" = regular prompt_tokens rate
      #   - "cache hit input"  = cache_read rate (DeepSeek has no separate cache-write charge)
      #   - No tiered pricing (single rate regardless of context length)
      # Peak/off-peak billing (off-peak = half of peak; peak = 01:00-04:00 &
      # 06:00-10:00 UTC). Weekends (Sat/Sun, Beijing time) are billed entirely
      # at off-peak rates regardless of hour.
      # Each entry carries peak/off_peak tiers; calculate_cost resolves the
      # active tier from the request time.
      # V4.1 Flash — canonical model id, natively multimodal. The retired
      # v4-flash / v4-flash-vision-exp ids below are no longer offered, but
      # keep their entries so already-billed history still resolves to a price.
      "deepseek-flash" => {
        deepseek: true,
        peak: {
          input:  { default: 0.30,   over_200k: 0.30 },
          output: { default: 1.20,   over_200k: 1.20 },
          cache:  { write: 0.30,     read: 0.006 }
        },
        off_peak: {
          input:  { default: 0.15,   over_200k: 0.15 },
          output: { default: 0.60,   over_200k: 0.60 },
          cache:  { write: 0.15,     read: 0.003 }
        }
      },

      # Retired alias — kept so already-billed history still resolves to a price.
      "deepseek-v4-flash" => {
        deepseek: true,
        peak: {
          input:  { default: 0.30,   over_200k: 0.30 },   # $0.30/MTok  cache miss (peak)
          output: { default: 1.20,   over_200k: 1.20 },   # $1.20/MTok
          cache:  { write: 0.30,     read: 0.006 }        # $0.006/MTok cache hit
        },
        off_peak: {
          input:  { default: 0.15,   over_200k: 0.15 },   # $0.15/MTok  (half of peak)
          output: { default: 0.60,   over_200k: 0.60 },   # $0.60/MTok
          cache:  { write: 0.15,     read: 0.003 }        # $0.003/MTok cache hit
        }
      },

      # Retired vision variant of v4-flash; identical token rates. Kept for
      # history only.
      "deepseek-v4-flash-vision-exp" => {
        deepseek: true,
        peak: {
          input:  { default: 0.30,   over_200k: 0.30 },
          output: { default: 1.20,   over_200k: 1.20 },
          cache:  { write: 0.30,     read: 0.006 }
        },
        off_peak: {
          input:  { default: 0.15,   over_200k: 0.15 },
          output: { default: 0.60,   over_200k: 0.60 },
          cache:  { write: 0.15,     read: 0.003 }
        }
      },

      "deepseek-v4-pro" => {
        deepseek: true,
        peak: {
          input:  { default: 1.32,   over_200k: 1.32 },   # $1.32/MTok  cache miss (peak)
          output: { default: 3.96,   over_200k: 3.96 },   # $3.96/MTok
          cache:  { write: 1.32,     read: 0.044 }        # $0.044/MTok cache hit
        },
        off_peak: {
          input:  { default: 0.66,   over_200k: 0.66 },   # $0.66/MTok  (half of peak)
          output: { default: 1.98,   over_200k: 1.98 },   # $1.98/MTok
          cache:  { write: 0.66,     read: 0.022 }        # $0.022/MTok cache hit
        }
      },

      # Xiaomi MiMo — USD per 1M tokens, international (海外) list price.
      # Source: https://mimo.mi.com/docs/zh-CN/price/pay-as-you-go
      # V2.6 prices effective 2026-09-22; V2.5 prices effective 2026-05-27.
      # Cache write is "limited-time free" per Xiaomi's notice; per the
      # project's "displayed ≤ actual" convention we bill writes at the
      # input-miss rate so that when the promo ends users won't see a cost
      # spike. Cache hits use the explicit cache-hit rate.
      #
      # As of 2026-06-01, mimo-v2-pro/omni are forwarded to the V2.5 series
      # and billed at V2.5 rates; mimo-v2-pro mirrors mimo-v2.5-pro and
      # mimo-v2-omni mirrors mimo-v2.5. Both were retired on 2026-06-30.
      "mimo-v2.6-pro" => {
        input:  { default: 0.435,   over_200k: 0.435 },
        output: { default: 0.87,    over_200k: 0.87 },
        cache:  { write: 0.435,     read: 0.0036 }
      },

      "mimo-v2.6-flash" => {
        input:  { default: 0.14,    over_200k: 0.14 },
        output: { default: 0.28,    over_200k: 0.28 },
        cache:  { write: 0.14,      read: 0.0028 }
      },

      "mimo-v2.5-pro" => {
        input:  { default: 0.435,   over_200k: 0.435 },
        output: { default: 0.87,    over_200k: 0.87 },
        cache:  { write: 0.435,     read: 0.0036 }
      },

      "mimo-v2.5" => {
        input:  { default: 0.14,    over_200k: 0.14 },
        output: { default: 0.28,    over_200k: 0.28 },
        cache:  { write: 0.14,      read: 0.0028 }
      },

      "mimo-v2-pro" => {
        input:  { default: 0.435,   over_200k: 0.435 },
        output: { default: 0.87,    over_200k: 0.87 },
        cache:  { write: 0.435,     read: 0.0036 }
      },

      "mimo-v2-omni" => {
        input:  { default: 0.14,    over_200k: 0.14 },
        output: { default: 0.28,    over_200k: 0.28 },
        cache:  { write: 0.14,      read: 0.0028 }
      },

      "mimo-v2-flash" => {
        input:  { default: 0.10,    over_200k: 0.10 },
        output: { default: 0.30,    over_200k: 0.30 },
        cache:  { write: 0.10,      read: 0.01 }
      },

      # Kimi K2.5 / K2.6 multimodal models
      # Source: https://platform.moonshot.cn (USD / 1M tokens)
      # Kimi billing model (same shape as DeepSeek):
      #   - "cache miss input" = regular prompt_tokens rate
      #   - "cache hit input"  = cache_read rate (no separate cache-write charge)
      #   - No tiered pricing (single rate regardless of context length)
      "kimi-k2.5" => {
        input: {
          default: 0.60,                  # $0.60/MTok cache miss
          over_200k: 0.60                 # no tiered pricing
        },
        output: {
          default: 3.00,                  # $3.00/MTok
          over_200k: 3.00
        },
        cache: {
          write: 0.60,                    # Kimi doesn't charge extra for writes; bill at miss rate
          read: 0.10                      # $0.10/MTok cache hit
        }
      },

      "kimi-k2.6" => {
        input: {
          default: 0.95,                  # $0.95/MTok cache miss
          over_200k: 0.95
        },
        output: {
          default: 4.00,                  # $4.00/MTok
          over_200k: 4.00
        },
        cache: {
          write: 0.95,                    # no separate write charge; bill at miss rate
          read: 0.16                      # $0.16/MTok cache hit
        }
      },

      # Kimi K3.1 Pro (1M context, native vision, tool calling).
      # Source: https://platform.kimi.ai (USD / 1M tokens)
      "kimi-k3.1-pro" => {
        input: {
          default: 2.00,                   # $2.00/MTok cache miss
          over_200k: 2.00
        },
        output: {
          default: 10.00,                  # $10.00/MTok
          over_200k: 10.00
        },
        cache: {
          write: 2.00,                     # bill at miss rate (= 5m write price)
          read: 0.20                       # $0.20/MTok cache hit
        }
      },

      "kimi-k3.1-pro-highspeed" => {
        input: {
          default: 4.00,                   # $4.00/MTok cache miss
          over_200k: 4.00
        },
        output: {
          default: 20.00,                  # $20.00/MTok
          over_200k: 20.00
        },
        cache: {
          write: 4.00,                     # bill at miss rate (= 5m write price)
          read: 0.20                       # $0.20/MTok cache hit
        }
      },

      # Kimi K3 flagship model (1M context, native vision, tool calling).
      # Source: https://platform.moonshot.ai (USD / 1M tokens)
      "kimi-k3" => {
        input: {
          default: 3.00,                   # $3.00/MTok cache miss
          over_200k: 3.00
        },
        output: {
          default: 15.00,                  # $15.00/MTok
          over_200k: 15.00
        },
        cache: {
          write: 3.00,                     # no separate write charge; bill at miss rate
          read: 0.30                       # $0.30/MTok cache hit
        }
      },

      # GPT-6.3 Astra rides the same ciyuan gpt group and 272K breakpoint as
      # 6.2 Astra with an unchanged card: $8/$40 sub-272K, all four buckets
      # doubling above it.
      "oc-gpt-6.3-astra" => {
        input: {
          default: 8.00,                   # $8.00/MTok
          over_272k: 16.00                 # $16.00/MTok
        },
        output: {
          default: 40.00,                  # $40.00/MTok
          over_272k: 60.00                 # $60.00/MTok
        },
        cache: {
          write_default: 10.00,            # $10.00/MTok cache write
          write_over_272k: 20.00,
          read_default: 0.40,              # $0.40/MTok cache hit
          read_over_272k: 0.80
        },
        tier_threshold: 272_000
      },

      # GPT-6.2 Astra shares the 272K breakpoint and the oc-gpt- series discount
      # but carries a much higher card: $8/$40 sub-272K, doubling above it.
      "oc-gpt-6.2-astra" => {
        input: {
          default: 8.00,                   # $8.00/MTok
          over_272k: 16.00                 # $16.00/MTok
        },
        output: {
          default: 40.00,                  # $40.00/MTok
          over_272k: 60.00                 # $60.00/MTok
        },
        cache: {
          write_default: 10.00,            # $10.00/MTok cache write
          write_over_272k: 20.00,
          read_default: 0.40,              # $0.40/MTok cache hit
          read_over_272k: 0.80
        },
        tier_threshold: 272_000
      },

      # GPT-6.2 Sol served through the openclacky gateway (oc- prefix, TokHub
      # gpt group) — the same model as abs-gpt-6.2-sol, which is served by
      # Bedrock; the two aliases exist because the lanes are priced differently.
      # OpenAI's own card, tiered at 272K prompt tokens (the model's breakpoint,
      # not the global 200K): above it prompt/output/cache-write double and
      # cache reads double too.
      "oc-gpt-6.2-sol" => {
        input: {
          default: 2.00,                   # $2.00/MTok
          over_272k: 4.00                  # $4.00/MTok
        },
        output: {
          default: 10.00,                  # $10.00/MTok
          over_272k: 15.00                 # $15.00/MTok
        },
        cache: {
          write_default: 2.50,             # $2.50/MTok cache write
          write_over_272k: 5.00,
          read_default: 0.10,              # $0.10/MTok cache hit
          read_over_272k: 0.20
        },
        tier_threshold: 272_000
      },

      # GPT-6.1 Terra rides the same ciyuan gpt group and 272K breakpoint as
      # Sol/Astra: $1.00 in / $5.00 out below 272K, doubling prompt/cache and
      # lifting output to $7.50 above it.
      "oc-gpt-6.1-terra" => {
        input: {
          default: 1.00,                   # $1.00/MTok
          over_272k: 2.00                  # $2.00/MTok
        },
        output: {
          default: 5.00,                   # $5.00/MTok
          over_272k: 7.50                  # $7.50/MTok
        },
        cache: {
          write_default: 1.25,             # $1.25/MTok cache write
          write_over_272k: 2.50,
          read_default: 0.05,              # $0.05/MTok cache hit
          read_over_272k: 0.10
        },
        tier_threshold: 272_000
      },

      # GPT-6 Luna rides the same ciyuan gpt group and 272K breakpoint as
      # Sol/Astra, but sits at the cheap end: $0.10 in / $0.50 out.
      "oc-gpt-6-luna" => {
        input: {
          default: 0.10,                   # $0.10/MTok
          over_272k: 0.20                  # $0.20/MTok
        },
        output: {
          default: 0.50,                   # $0.50/MTok
          over_272k: 0.75                  # $0.75/MTok
        },
        cache: {
          write_default: 0.125,            # $0.125/MTok cache write
          write_over_272k: 0.25,
          read_default: 0.01,              # $0.01/MTok cache hit
          read_over_272k: 0.02
        },
        tier_threshold: 272_000
      },

      # GLM 5.3 served through the openclacky gateway (oc- prefix, TokHub
      # upstream) — not the same thing as a Bedrock-hosted GLM. Domestic list
      # price from bigmodel.cn: ¥8 / ¥28 / ¥2 per MTok at 7.0.
      "oc-glm-5.3" => {
        input: {
          default: 1.142,                  # ¥8/MTok
          over_200k: 1.142
        },
        output: {
          default: 4.00,                   # ¥28/MTok
          over_200k: 4.00
        },
        cache: {
          write: 1.142,                    # no separate write charge; bill at miss rate
          read: 0.2857                     # ¥2/MTok
        }
      },

      # Kimi K3 served through the openclacky gateway (oc- prefix, TokHub
      # upstream). Same list price as the BYOK kimi-k3 entry above.
      "oc-kimi-k3" => {
        input: {
          default: 3.00,                   # $3.00/MTok cache miss
          over_200k: 3.00
        },
        output: {
          default: 15.00,                  # $15.00/MTok
          over_200k: 15.00
        },
        cache: {
          write: 3.00,                     # no separate write charge; bill at miss rate
          read: 0.30                       # $0.30/MTok cache hit
        }
      },

      # Grok 4.7 served through the openclacky gateway (oc- prefix, TokHub
      # upstream). Official xAI list price; the long-context surcharge xAI
      # applies above 200K prompt tokens is not passed through, so both tiers
      # bill the same here.
      "oc-grok-4.7" => {
        input: {
          default: 2.00,                   # $2.00/MTok
          over_200k: 2.00
        },
        output: {
          default: 6.00,                   # $6.00/MTok
          over_200k: 6.00
        },
        cache: {
          write: 2.00,                     # no separate write charge; bill at miss rate
          read: 0.50                       # $0.50/MTok cache hit
        }
      },

      # Kimi K2.7 Code (256K context, multimodal coding model).
      # Source: https://platform.moonshot.ai (USD / 1M tokens)
      "kimi-k2.7-code" => {
        input: {
          default: 0.95,                   # $0.95/MTok cache miss
          over_200k: 0.95
        },
        output: {
          default: 4.00,                   # $4.00/MTok
          over_200k: 4.00
        },
        cache: {
          write: 0.95,                     # no separate write charge; bill at miss rate
          read: 0.19                       # $0.19/MTok cache hit
        }
      },

      "kimi-k2.7-code-highspeed" => {
        input: {
          default: 1.90,                   # $1.90/MTok cache miss
          over_200k: 1.90
        },
        output: {
          default: 8.00,                   # $8.00/MTok
          over_200k: 8.00
        },
        cache: {
          write: 1.90,                     # no separate write charge; bill at miss rate
          read: 0.38                       # $0.38/MTok cache hit
        }
      },

      # Volcengine Ark (Doubao) — priced in CNY, converted at 1 USD = 6.7730 CNY
      # (2026-07-23) and rounded up to the cent. Ark tiers by input length in K
      # tokens; we map (32,128] → default and (128,256] → over_200k, matching
      # the coarse two-tier structure used elsewhere. Single-tier [0,256] models
      # use the same value for both. cache.write bills at the miss (input) rate.
      "doubao-seed-evolving" => {
        input:  { default: 0.89, over_200k: 0.89 },
        output: { default: 4.43, over_200k: 4.43 },
        cache:  { write: 0.89, read: 0.18 }
      },
      "doubao-seed-2.1-pro" => {
        input:  { default: 0.89, over_200k: 0.89 },
        output: { default: 4.43, over_200k: 4.43 },
        cache:  { write: 0.89, read: 0.18 }
      },
      "doubao-seed-2.1-turbo" => {
        input:  { default: 0.45, over_200k: 0.45 },
        output: { default: 2.22, over_200k: 2.22 },
        cache:  { write: 0.45, read: 0.09 }
      },
      "doubao-seed-2.1-lite" => {
        input:  { default: 0.12, over_200k: 0.12 },
        output: { default: 0.40, over_200k: 0.40 },
        cache:  { write: 0.12, read: 0.03 }
      },
      # Ark's peak window (Mon-Fri 09-12/14-18 Beijing) equals DeepSeek's, so
      # the economy tier reuses the deepseek peak/off-peak resolution. Cache
      # reads keep three decimals: rounding up to the cent would double them.
      "deepseek-v4.1-flash-economy" => {
        deepseek: true,
        peak: {
          input:  { default: 0.24, over_200k: 0.24 },
          output: { default: 0.95, over_200k: 0.95 },
          cache:  { write: 0.24, read: 0.005 }
        },
        off_peak: {
          input:  { default: 0.12, over_200k: 0.12 },
          output: { default: 0.48, over_200k: 0.48 },
          cache:  { write: 0.12, read: 0.003 }
        }
      },
      "doubao-seed-2.0-lite" => {
        input:  { default: 0.14, over_200k: 0.27 },
        output: { default: 0.80, over_200k: 1.60 },
        cache:  { write: 0.14, read: 0.03 }
      },
      "doubao-seed-2.0-mini" => {
        input:  { default: 0.06, over_200k: 0.12 },
        output: { default: 0.60, over_200k: 1.19 },
        cache:  { write: 0.06, read: 0.02 }
      },

      # Google Gemini 4 Argon (GA 2026-10-13, via Vertex AI). Flat pricing,
      # 1M context, 1M output ceiling. Registered at the post-launch rate
      # ($4.00/$20.00) rather than the introductory half price, so the 12-01
      # increase needs no fire drill. Cache write bills at the input rate:
      # Vertex's OpenAI shim only exposes cache-hit (read) tokens.
      "gemini-4-argon" => {
        input: {
          default: 4.00,
          over_200k: 4.00
        },
        output: {
          default: 20.00,
          over_200k: 20.00
        },
        cache: {
          write: 4.00,
          read: 0.20
        }
      },

      # Gemini 4 Neon (GA 2026-11-18). $3.00/$15.00 with no promotional rate,
      # matching the Vertex list price for the global region.
      "gemini-4-neon" => {
        input: {
          default: 3.00,
          over_200k: 3.00
        },
        output: {
          default: 15.00,
          over_200k: 15.00
        },
        cache: {
          write: 3.00,
          read: 0.15
        }
      },

      # Gemini 4 Carbon. Registered at the post-launch rate ($4.00/$20.00,
      # cache read $0.20) rather than the introductory half price that ends
      # on 2026-11-30.
      "gemini-4-carbon" => {
        input: {
          default: 4.00,
          over_200k: 4.00
        },
        output: {
          default: 20.00,
          over_200k: 20.00
        },
        cache: {
          write: 4.00,
          read: 0.20
        }
      },

      # Gemini 4 Hydrogen (GA 2026-11-12), the cheap tier for everyday agent
      # work. Implicit caching only — explicit cache writes are unavailable.
      "gemini-4-hydrogen" => {
        input: {
          default: 1.50,
          over_200k: 1.50
        },
        output: {
          default: 7.50,
          over_200k: 7.50
        },
        cache: {
          write: 1.50,
          read: 0.075
        }
      },

      # Google Gemini 3 series (via Vertex AI). Tiered at 200K input tokens
      # for Pro; Flash has flat pricing.
      "gemini-3.1-pro" => {
        input: {
          default: 2.00,
          over_200k: 4.00
        },
        output: {
          default: 12.00,
          over_200k: 18.00
        },
        cache: {
          write: 2.00,
          read: 0.50
        }
      },

      "gemini-3-flash" => {
        input: {
          default: 0.50,
          over_200k: 0.50
        },
        output: {
          default: 3.00,
          over_200k: 3.00
        },
        cache: {
          write: 0.50,
          read: 0.05
        }
      },

      # Gemini 3.8 Flash. Flat pricing, 1M context, 64K max output.
      # Same list price as 3.7/3.6 Flash; intro rate $0.75/$3.75 through
      # 2026-12-31 before settling at $1.50/$7.50 (list price shown).
      # Cache write billed at input rate (Vertex doesn't expose a separate
      # cache-write charge in the OpenAI shim usage response).
      "gemini-3.8-flash" => {
        input: {
          default: 1.50,
          over_200k: 1.50
        },
        output: {
          default: 7.50,
          over_200k: 7.50
        },
        cache: {
          write: 1.50,
          read: 0.15
        }
      },

      # Gemini 3.7 Flash. Flat pricing, 1M context, 64K max output.
      # Same list price as 3.6 Flash; both carry an intro rate of $0.75/$3.75
      # through 2026-12-31 before settling at $1.50/$7.50 (list price shown).
      # Cache write billed at input rate (Vertex doesn't expose a separate
      # cache-write charge in the OpenAI shim usage response).
      # No longer offered through the gateway; the entry stays so records
      # billed before the retirement still resolve to a price.
      "gemini-3.7-flash" => {
        input: {
          default: 1.50,
          over_200k: 1.50
        },
        output: {
          default: 7.50,
          over_200k: 7.50
        },
        cache: {
          write: 1.50,
          read: 0.15
        }
      },

      # Gemini 3.6 Flash (GA 2026-07-21). Flat pricing, 1M context, 64K max output.
      # Source: https://deepmind.google/models/gemini/flash/
      # Cache write billed at input rate (Vertex doesn't expose a separate
      # cache-write charge in the OpenAI shim usage response).
      "gemini-3.6-flash" => {
        input: {
          default: 1.50,
          over_200k: 1.50
        },
        output: {
          default: 7.50,
          over_200k: 7.50
        },
        cache: {
          write: 1.50,
          read: 0.15
        }
      },

      # GPT-5.6 via Bedrock's OpenAI-compatible endpoint (Global CRIS).
      # Tiered at 272K input tokens (OpenAI's breakpoint) — same caveat as
      # GPT-6 Astra below. USD per 1M tokens, source: llm_proxy bedrock_openai
      # pricing. *-pro variants are priced identically to the base tier.
      "gpt-5.6-sol" => {
        input: {
          default: 4.00,
          over_200k: 8.00
        },
        output: {
          default: 20.00,
          over_200k: 30.00
        },
        cache: {
          write_default: 5.00,
          write_over_200k: 10.00,
          read_default: 0.40,
          read_over_200k: 0.80
        }
      },

      "gpt-5.6-terra" => {
        input: {
          default: 2.00,
          over_200k: 4.00
        },
        output: {
          default: 12.00,
          over_200k: 18.00
        },
        cache: {
          write_default: 2.50,
          write_over_200k: 5.00,
          read_default: 0.20,
          read_over_200k: 0.40
        }
      },

      "gpt-5.6-luna" => {
        input: {
          default: 0.20,
          over_200k: 0.40
        },
        output: {
          default: 1.20,
          over_200k: 1.80
        },
        cache: {
          write_default: 0.25,
          write_over_200k: 0.50,
          read_default: 0.02,
          read_over_200k: 0.04
        }
      },

      # GPT-6.3 Astra via Bedrock's OpenAI-compatible endpoint (Global CRIS).
      # Same card as 6.2 Astra, tiered at 272K upstream (200K here, same
      # over-estimation caveat as the other GPT-6 SKUs). Source: Bedrock
      # model card, llm_proxy bedrock_openai pricing.
      "gpt-6.3-astra" => {
        input: {
          default: 8.00,
          over_200k: 16.00
        },
        output: {
          default: 40.00,
          over_200k: 60.00
        },
        cache: {
          write_default: 10.00,
          write_over_200k: 20.00,
          read_default: 0.40,
          read_over_200k: 0.80
        }
      },

      # GPT-6.2 Astra / Sol via Bedrock's OpenAI-compatible endpoint (Global
      # CRIS). Same 272K breakpoint and 200K–272K over-estimation caveat as
      # the GPT-6 SKUs below. USD per 1M tokens, source: llm_proxy
      # bedrock_openai pricing.
      "gpt-6.2-astra" => {
        input: {
          default: 8.00,
          over_200k: 16.00
        },
        output: {
          default: 40.00,
          over_200k: 60.00
        },
        cache: {
          write_default: 10.00,
          write_over_200k: 20.00,
          read_default: 0.40,
          read_over_200k: 0.80
        }
      },

      "gpt-6.2-sol" => {
        input: {
          default: 2.00,
          over_200k: 4.00
        },
        output: {
          default: 10.00,
          over_200k: 15.00
        },
        cache: {
          write_default: 2.50,
          write_over_200k: 5.00,
          read_default: 0.10,
          read_over_200k: 0.20
        }
      },

      # GPT-6.1 Terra via Bedrock's OpenAI-compatible endpoint (Global CRIS).
      # Tiered at 272K input tokens like the other GPT-6 SKUs. Cache read is
      # billed at 0.05x input, cache write at 1.25x input. USD per 1M tokens,
      # source: Bedrock model card, llm_proxy bedrock_openai pricing.
      "gpt-6.1-terra" => {
        input: {
          default: 1.00,
          over_272k: 2.00
        },
        output: {
          default: 5.00,
          over_272k: 7.50
        },
        cache: {
          write_default: 1.25,
          write_over_272k: 2.50,
          read_default: 0.05,
          read_over_272k: 0.10
        },
        tier_threshold: 272_000
      },

      # GPT-6.1 Sol via Bedrock's OpenAI-compatible endpoint (Global CRIS).
      # Tiered at 272K input tokens like the other GPT-6 SKUs, so the
      # 200K–272K band is slightly over-estimated. Cache read is billed at
      # 0.05x input for this SKU (GPT-6 Sol bills 0.10x). USD per 1M tokens,
      # source: llm_proxy bedrock_openai pricing.
      "gpt-6.1-sol" => {
        input: {
          default: 2.00,
          over_200k: 4.00
        },
        output: {
          default: 10.00,
          over_200k: 15.00
        },
        cache: {
          write_default: 2.50,
          write_over_200k: 5.00,
          read_default: 0.10,
          read_over_200k: 0.20
        }
      },

      # GPT-6 Sol / Luna via Bedrock's OpenAI-compatible endpoint (Global CRIS).
      # Tiered at 272K input tokens (OpenAI's breakpoint, not the global 200K)
      # — the 200K–272K band is slightly over-estimated, same caveat as GPT-6
      # Astra below. USD per 1M tokens; Bedrock commercial regions match
      # OpenAI direct pricing.
      "gpt-6-sol" => {
        input: {
          default: 2.00,
          over_200k: 4.00
        },
        output: {
          default: 10.00,
          over_200k: 15.00
        },
        cache: {
          write_default: 2.50,
          write_over_200k: 5.00,
          read_default: 0.20,
          read_over_200k: 0.40
        }
      },

      "gpt-6-luna" => {
        input: {
          default: 0.10,
          over_200k: 0.20
        },
        output: {
          default: 0.50,
          over_200k: 0.75
        },
        cache: {
          write_default: 0.125,
          write_over_200k: 0.25,
          read_default: 0.01,
          read_over_200k: 0.02
        }
      },

      # GPT-6 Astra via Bedrock's OpenAI-compatible endpoint (Global CRIS).
      # Tiered at 272K input tokens (OpenAI's breakpoint, not the global 200K)
      # — the 200K–272K band is slightly over-estimated, same caveat as
      # GPT-5.5/5.4 below. USD per 1M tokens, source: llm_proxy bedrock_openai
      # pricing.
      "gpt-6-astra" => {
        input: {
          default: 10.00,
          over_200k: 20.00
        },
        output: {
          default: 50.00,
          over_200k: 75.00
        },
        cache: {
          write_default: 12.50,
          write_over_200k: 25.00,
          read_default: 1.00,
          read_over_200k: 2.00
        }
      },

      # OpenAI GPT-5.5 / GPT-5.4 - breakpoint at 272K input tokens      # Source: https://openai.com/api/pricing/ (USD / 1M tokens)
      # Note: OpenAI's actual tiered-pricing threshold is 272K, not the
      # global 200K below.  Prompts between 200K–272K will slightly
      # over-estimate costs until a per-model threshold is implemented.
      "gpt-5.5" => {
        input: {
          default: 5.00,              # $5/MTok for prompts ≤ 272K tokens
          over_200k: 10.00            # $10/MTok for prompts > 272K tokens
        },
        output: {
          default: 30.00,             # $30/MTok for prompts ≤ 272K tokens
          over_200k: 45.00            # $45/MTok for prompts > 272K tokens
        },
        cache: {
          write_default: 5.00,        # $5/MTok cache write (≤ 272K)
          write_over_200k: 10.00,     # $10/MTok cache write (> 272K)
          read_default: 0.50,         # $0.50/MTok cache read (≤ 272K)
          read_over_200k: 1.00        # $1.00/MTok cache read (> 272K)
        }
      },

      "gpt-5.4" => {
        input: {
          default: 2.50,              # $2.50/MTok for prompts ≤ 272K tokens
          over_200k: 5.00             # $5/MTok for prompts > 272K tokens
        },
        output: {
          default: 15.00,             # $15/MTok for prompts ≤ 272K tokens
          over_200k: 22.50           # $22.50/MTok for prompts > 272K tokens
        },
        cache: {
          write_default: 2.50,        # $2.50/MTok cache write (≤ 272K)
          write_over_200k: 5.00,      # $5/MTok cache write (> 272K)
          read_default: 0.25,         # $0.25/MTok cache read (≤ 272K)
          read_over_200k: 0.50        # $0.50/MTok cache read (> 272K)
        }
      },

      # GPT-5.4 flat-rate models (no breakpoint, single rate regardless of context)
      "gpt-5.4-mini" => {
        input: {
          default: 0.75,              # $0.75/MTok
          over_200k: 0.75
        },
        output: {
          default: 4.50,              # $4.50/MTok
          over_200k: 4.50
        },
        cache: {
          write: 0.75,                # $0.75/MTok cache write
          read: 0.075                 # $0.075/MTok cache read (10% of input)
        }
      },

      "gpt-5.4-nano" => {
        input: {
          default: 0.20,              # $0.20/MTok
          over_200k: 0.20
        },
        output: {
          default: 1.25,              # $1.25/MTok
          over_200k: 1.25
        },
        cache: {
          write: 0.20,                # $0.20/MTok cache write
          read: 0.02                  # $0.02/MTok cache read (10% of input)
        }
      },

      # O-series reasoning models — flat-rate (200K context window)
      # Source: https://openai.com/api/pricing/
      "o3" => {
        input: {
          default: 2.00,              # $2/MTok
          over_200k: 2.00             # flat rate
        },
        output: {
          default: 8.00,              # $8/MTok
          over_200k: 8.00
        },
        cache: {
          write: 2.00,                # $2/MTok cache write (same as input)
          read: 0.50                  # $0.50/MTok cache read (25% of input)
        }
      },

      "o4-mini" => {
        input: {
          default: 1.10,              # $1.10/MTok
          over_200k: 1.10             # flat rate
        },
        output: {
          default: 4.40,              # $4.40/MTok
          over_200k: 4.40
        },
        cache: {
          write: 1.10,                # $1.10/MTok cache write (same as input)
          read: 0.275                 # $0.275/MTok cache read (25% of input)
        }
      },

      # GLM (Zhipu / Z.ai) — USD per 1M tokens.
      # Source: https://docs.z.ai/guides/overview/pricing (Z.ai international).
      # Pricing policy: we always bill at the Z.ai international flat rate,
      # regardless of which endpoint (mainland bigmodel.cn vs intl z.ai) the
      # user configured. Rationale:
      #   1. Mainland GLM uses tiered pricing (≤32K / >32K / >128K) where the
      #      >32K tier is hit by the vast majority of real requests, and is
      #      actually a few RMB cheaper than Z.ai's flat rate — displaying the
      #      (slightly higher) Z.ai rate gives users a "displayed ≤ actual"
      #      experience which is psychologically safer than the reverse.
      #   2. Single flat rate keeps the table shape consistent with every
      #      other provider here (no special-case tier logic for just GLM).
      # Cache-write: same convention as DeepSeek/Kimi — OpenAI-compatible
      # endpoints don't charge separately for cache writes (Z.ai's page lists
      # "Cached Input Storage: Limited-time Free"), so bill writes at the
      # regular input miss rate for safe "displayed ≤ actual" behaviour.
      # GLM-5.3 shares GLM-5.2's base model (all gains are post-training per
      # Z.ai's release notes) and Z.ai's pricing page does not list a separate
      # GLM-5.3 row yet, so it is billed at the GLM-5.2 flat rate.
      # GLM-5.3-Flash: GLM-5's first natively-multimodal model (image/video/
      # file input). Listed at the non-promotional Z.ai rates — input $0.15,
      # output $0.50, cache read $0.03 per 1M tokens; the 50%-off launch promo
      # ($0.075 / $0.25 / $0.015, ends 2026-09-09) is ignored per the
      # "displayed ≤ actual" rule. Cache write bills at the input miss rate
      # (storage is "Limited-time Free").
      "glm-5.3-flash" => {
        input:  { default: 0.15, over_200k: 0.15 },
        output: { default: 0.50, over_200k: 0.50 },
        cache:  { write: 0.15, read: 0.03 }
      },

      "glm-5.3-flashx" => {
        input:  { default: 0.37, over_200k: 0.37 },
        output: { default: 1.25, over_200k: 1.25 },
        cache:  { write: 0.37, read: 0.075 }
      },

      # GLM-5.4 is listed on Z.ai's pricing page at the same flat rate as 5.3.
      "glm-5.4" => {
        input:  { default: 1.40, over_200k: 1.40 },
        output: { default: 4.40, over_200k: 4.40 },
        cache:  { write: 1.40, read: 0.26 }
      },

      "glm-5.3" => {
        input:  { default: 1.40, over_200k: 1.40 },
        output: { default: 4.40, over_200k: 4.40 },
        cache:  { write: 1.40, read: 0.26 }
      },

      "glm-5.2" => {
        input:  { default: 1.40, over_200k: 1.40 },
        output: { default: 4.40, over_200k: 4.40 },
        cache:  { write: 1.40, read: 0.26 }
      },

      "glm-5.1" => {
        input:  { default: 1.40, over_200k: 1.40 },
        output: { default: 4.40, over_200k: 4.40 },
        cache:  { write: 1.40, read: 0.26 }
      },

      "glm-5" => {
        input:  { default: 1.00, over_200k: 1.00 },
        output: { default: 3.20, over_200k: 3.20 },
        cache:  { write: 1.00, read: 0.20 }
      },

      "glm-5-turbo" => {
        input:  { default: 1.20, over_200k: 1.20 },
        output: { default: 4.00, over_200k: 4.00 },
        cache:  { write: 1.20, read: 0.24 }
      },

      # GLM-5V-Turbo is the multimodal sibling of GLM-5-Turbo (vision capable,
      # see providers.rb model_capabilities override). Same input/output rate
      # as 5-Turbo per Z.ai's Vision Models table.
      "glm-5v-turbo" => {
        input:  { default: 1.20, over_200k: 1.20 },
        output: { default: 4.00, over_200k: 4.00 },
        cache:  { write: 1.20, read: 0.24 }
      },

      "glm-4.7" => {
        input:  { default: 0.60, over_200k: 0.60 },
        output: { default: 2.20, over_200k: 2.20 },
        cache:  { write: 0.60, read: 0.11 }
      },

      # MiniMax — USD per 1M tokens.
      # Source: https://platform.minimax.io/docs/api-reference/api-overview
      # (Pay-as-You-Go). MiniMax pricing is identical across the international
      # (.io) and mainland China (.com) endpoints per the team's verification.
      # Same cache-write convention as DeepSeek/Kimi/GLM: bill writes at the
      # input miss rate (OpenAI-compatible usage responses from MiniMax don't
      # reliably carry a separate cache_creation_input_tokens field, so a
      # distinct write rate would be dead code in practice).
      # Note: providers.rb uses the capitalised "MiniMax-M*" model id, but
      # the pricing table keys are lowercased to stay consistent with the
      # rest of this file; normalize_model_name() lowercases incoming model
      # names before lookup.

      # M2.x is retired on MiniMax's own API but still served via OpenRouter/Ollama — keep these rows.
      # M2.5 — high-throughput text model, optimised for coding and agent tasks
      # (40,960-token context window). Listed at Pay-as-You-Go prices.
      # Source: https://www.minimax.io/models/text (MiniMax-M2.5 product page).
      "minimax-m2.5" => {
        input:  { default: 0.30, over_200k: 0.30 },
        output: { default: 1.20, over_200k: 1.20 },
        cache:  { write: 0.30, read: 0.03 }
      },

      # M4 standard rates per million tokens, including cache reads.
      # https://platform.minimax.io/docs/pricing/overview
      "minimax-m4" => {
        input:  { default: 0.80, over_200k: 0.80 },
        output: { default: 3.10, over_200k: 3.10 },
        cache:  { write: 0.80, read: 0.05 }
      },

      # M3.1-Flash (released 2026-10-19) — flat pricing, 1M context. Source:
      # https://www.minimax.io/blog/minimax-m31f. No cache-write price is
      # published; billed at the input rate per this table's convention.
      "minimax-m3.1-flash" => {
        input:  { default: 0.15, over_200k: 0.15 },
        output: { default: 0.60, over_200k: 0.60 },
        cache:  { write: 0.15, read: 0.015 }
      },

      # M3 — tiered at 512K input tokens; cache write billed at the input rate.
      # Source: https://platform.minimax.io/docs/guides/pricing-paygo (Standard).
      "minimax-m3" => {
        input:  { default: 0.30, over_512k: 0.60 },
        output: { default: 1.20, over_512k: 2.40 },
        cache:  {
          write_default: 0.30, write_over_512k: 0.60,
          read_default:  0.06, read_over_512k:  0.12
        },
        tier_threshold: 512_000
      },

      # M2.7 — text-only model (204,800-token context window). Listed at
      # original (non-promotional) prices: input $0.30, output $1.20, cache
      # read $0.06 per 1M tokens; cache write billed at the input miss rate.
      "minimax-m2.7" => {
        input:  { default: 0.30, over_200k: 0.30 },
        output: { default: 1.20, over_200k: 1.20 },
        cache:  { write: 0.30, read: 0.06 }
      },

      # Qwen (Alibaba DashScope) - USD per 1M tokens, international (Singapore) list price.
      # Source: Alibaba Cloud Model Studio international console per-model pages.
      #
      # Pricing convention:
      #   - These rates are used for user-facing cost ESTIMATION, so we always use
      #     the standard LIST price and intentionally ignore any limited-time promo
      #     discounts. A promo lowers the user's actual bill, never raises it, so
      #     estimating at list price keeps the estimate a safe upper bound and avoids
      #     churn whenever a promo starts or ends.
      #   - We record the model's LOWEST context tier (e.g. input<=256k / <=128k) as a
      #     flat rate, since the global TIERED_PRICING_THRESHOLD is 200K and does not
      #     match Qwen's per-model breakpoints.
      #   - cache.write = official explicit-cache-create price.
      #   - cache.read  = official explicit-cache-hit price.
      #   - When a model has NO published explicit-cache price (e.g. qwen3.6-27b,
      #     qwen-plus-latest), cache.write/read fall back to the input rate.
      #
      # Retired from the picker but still served upstream, so their rows stay —
      # a session pinned to one of these ids must keep estimating its cost:
      #   qwen3.6-plus, qwen3.6-max, qwen3.6-27b, qwen-plus-latest.
      # qwen4-max: NOT tiered (single 0<Token<=1M band; thinking and
      #   non-thinking are priced alike). List price: input 1.5, output 4.5.
      #   The model page leaves the cache column empty, so cache.write/read
      #   follow Alibaba's documented defaults of 125% / 10% of input.
      "qwen4-max" => {
        input:  { default: 1.5, over_200k: 1.5 },
        output: { default: 4.5, over_200k: 4.5 },
        cache:  { write: 1.875, read: 0.15 }
      },

      # qwen3.8-max: NOT tiered (single flat tier). List price:
      #   input 2, output 6, explicit write 2.5, explicit read 0.17.
      "qwen3.8-max" => {
        input:  { default: 2.0, over_200k: 2.0 },
        output: { default: 6.0, over_200k: 6.0 },
        cache:  { write: 2.5, read: 0.17 }
      },

      # qwen3.8-flash: NOT tiered (single 0<Token<=1M band). List price:
      #   input 0.15, output 0.47, explicit write 0.2, explicit read 0.016.
      "qwen3.8-flash" => {
        input:  { default: 0.15, over_200k: 0.15 },
        output: { default: 0.47, over_200k: 0.47 },
        cache:  { write: 0.2, read: 0.016 }
      },

      # qwen3.7-max: NOT tiered (single flat tier per Alibaba's definition).
      #   List price: input 2.5, output 7.5, explicit write 3.125, explicit read 0.25.
      "qwen3.7-max" => {
        input:  { default: 2.5, over_200k: 2.5 },
        output: { default: 7.5, over_200k: 7.5 },
        cache:  { write: 3.125, read: 0.25 }
      },

      # qwen3.7-plus: list price (<=256k tier):
      #   input 0.4, output 1.6, explicit write 0.5, explicit read 0.04.
      "qwen3.7-plus" => {
        input:  { default: 0.4, over_200k: 0.4 },
        output: { default: 1.6, over_200k: 1.6 },
        cache:  { write: 0.5, read: 0.04 }
      },

      # qwen3.6-plus: list price (<=256k tier). Official explicit-cache prices.
      #   input 0.50, output 3.00, explicit write 0.625, explicit read 0.05
      "qwen3.6-plus" => {
        input:  { default: 0.50, over_200k: 0.50 },
        output: { default: 3.00, over_200k: 3.00 },
        cache:  { write: 0.625, read: 0.05 }
      },

      # qwen3.6-max (qwen3.6-max-preview): list price (<=128k tier).
      #   input 1.30, output 7.80, explicit write 1.625, explicit read 0.13
      "qwen3.6-max" => {
        input:  { default: 1.30, over_200k: 1.30 },
        output: { default: 7.80, over_200k: 7.80 },
        cache:  { write: 1.625, read: 0.13 }
      },

      # qwen3.6-27b: list price, no explicit-cache pricing published.
      #   Cache write/read fall back to the input rate (no cache discount).
      "qwen3.6-27b" => {
        input:  { default: 0.60, over_200k: 0.60 },
        output: { default: 3.60, over_200k: 3.60 },
        cache:  { write: 0.60, read: 0.60 }
      },

      # qwen3.6-flash: list price (<=256k tier).
      #   input 0.25, output 1.50, explicit write 0.3125, explicit read 0.025
      "qwen3.6-flash" => {
        input:  { default: 0.25, over_200k: 0.25 },
        output: { default: 1.50, over_200k: 1.50 },
        cache:  { write: 0.3125, read: 0.025 }
      },

      # qwen-plus-latest: list price (<=256k tier), no explicit-cache pricing.
      #   Cache write/read fall back to the input rate (no cache discount).
      "qwen-plus-latest" => {
        input:  { default: 0.40, over_200k: 0.40 },
        output: { default: 1.20, over_200k: 1.20 },
        cache:  { write: 0.40, read: 0.40 }
      },

      # qwen3-vl-plus: replaces the retiring qwen-vl-plus. List price
      #   (128k<input<=256k tier). input 0.60, output 4.80,
      #   explicit write 0.75, explicit read 0.06.
      "qwen3-vl-plus" => {
        input:  { default: 0.60, over_200k: 0.60 },
        output: { default: 4.80, over_200k: 4.80 },
        cache:  { write: 0.75, read: 0.06 }
      },

    }.freeze

    # Threshold for tiered pricing (200K tokens)
    # NOTE: OpenAI GPT-5.5/GPT-5.4 use a 272K breakpoint, not 200K.
    # Costs for prompts between 200K–272K will be slightly over-estimated.
    TIERED_PRICING_THRESHOLD = 200_000

    # Series-wide promotions, applied on top of PRICING_TABLE. Rules match the
    # model alias the user selected rather than the pricing-table key: a
    # platform-served "abs-claude-*" and a BYOK "claude-*" normalise to the
    # same PRICING_TABLE entry, so discounting the table itself would silently
    # cut the price for customers who bring their own credentials. The "oc-*"
    # and "or-*" aliases exist only on the platform side, so their rules stay
    # narrower than the BYOK ids leaning on the same list price.
    #
    # The gateway owns the live list (modelPromoRuleSpecs in promo.go) and
    # publishes it on GET /model-promos; Server::ModelPromos copies that metadata
    # into server_promos= so the picker and cost estimates follow the server.
    # This table is only the offline fallback (no gateway response /
    # non-platform endpoints), so keep it aligned with those gateway rules.
    #
    # Rates follow what the ciyuan upstream bills us. Claude (cc-max group)
    # costs 0.368x of list and Grok 4.7 (grok group) about 0.086x, so both
    # carry a deep cut; Kimi K3 (self-hosted tier) costs 0.6x and covers 10%,
    # while GLM still arrives at 0.8x under its own group and covers only 5%.
    # Those four are "channel" discounts. The "or-*" lane is Google's own
    # Vertex endpoint, billed at list, so its promo carries reason "promo"
    # and the UI explains it as a limited-time offer instead of claiming the
    # model is served through a third party.
    DISCOUNT_RULES = [
      { match: /\Aabs-claude-/,      rate: 0.50, reason: "channel" }, # Claude via ciyuan cc-max - 50% off
      { match: /\Aoc-glm-/,          rate: 0.95, reason: "channel" }, # GLM via ciyuan glm - 5% off
      { match: /\Aoc-kimi-/,         rate: 0.9,  reason: "channel" }, # Kimi K3 via ciyuan - 10% off
      { match: /\Aoc-grok-/,         rate: 0.3,  reason: "channel" }, # Grok 4.7 via ciyuan grok - 70% off
      { match: /\Aoc-gpt-/,          rate: 0.3,  reason: "channel" }, # GPT via ciyuan gpt - 70% off
      { match: /\Aor-(gemini|veo)-/, rate: 0.8,  reason: "promo" }    # Vertex Gemini/Veo launch promo - 20% off
    ].freeze

    # Lanes sold above the rates in PRICING_TABLE. Bedrock GPT is the only
    # one: Global CRIS bills at OpenAI list plus an AWS 6.6% fee, so the
    # standard 5% would sell below cost. 12% keeps roughly 4.8% margin -
    # mirrored by bedrockOpenAIMarkup in llm_proxy. BYOK callers hit Bedrock
    # under their own account and keep the list price, so only the "abs-"
    # alias matches.
    MARKUP_RULES = [
      { match: /\Aabs-gpt-/, rate: 1.12 }
    ].freeze

    class << self
      # Promotion metadata pushed from the gateway's GET /models. When set it
      # is authoritative: models missing from the map carry no promotion, and
      # DISCOUNT_RULES is used only as an offline fallback (nil).
      def server_promos=(promos)
        @server_promos = promos.nil? ? nil : normalize_server_promos(promos)
      end

      def server_promos
        @server_promos
      end

      def clear_server_promos
        @server_promos = nil
      end

      # Matching promotion for a model alias, or nil when none applies.
      #   rate   - multiplier applied to the list price
      #   reason - "channel" when a third-party channel feeds the model below
      #            list, "promo" when the vendor's own endpoint is discounted
      def discount_info(model)
        name = model.to_s.downcase
        return nil if name.empty?

        unless @server_promos.nil?
          promo = @server_promos[name]
          return promo ? promo_to_discount_info(promo) : nil
        end

        rule = DISCOUNT_RULES.find { |r| r[:match].match?(name) }
        rule ? { rate: rule[:rate], reason: rule[:reason] } : nil
      end

      def normalize_server_promos(promos)
        normalized = {}
        promos.each do |key, raw|
          next unless raw.is_a?(Hash)
          rate = (raw[:rate] || raw["rate"]).to_f
          next unless rate.finite?
          next if rate <= 0.0 || rate > 1.0

          reason = (raw[:reason] || raw["reason"]).to_s.downcase == "channel" ? "channel" : "promo"
          item = { rate: rate, reason: reason }
          ends_at = raw[:ends_at] || raw["ends_at"]
          item[:ends_at] = ends_at.to_s unless ends_at.to_s.empty?
          starts_at = raw[:starts_at] || raw["starts_at"]
          item[:starts_at] = starts_at.to_s unless starts_at.to_s.empty?
          normalized[key.to_s.downcase] = item
        end
        normalized
      end

      def promo_to_discount_info(promo)
        info = {
          rate: promo[:rate].to_f,
          reason: promo[:reason] || "promo"
        }
        info[:ends_at] = promo[:ends_at] if promo[:ends_at]
        info[:starts_at] = promo[:starts_at] if promo[:starts_at]
        info
      end

      # Multiplier applied to the final price for a model alias: 1.0 when no
      # promotion applies, otherwise the matching rule's rate.
      def discount_rate(model)
        info = discount_info(model)
        info ? info[:rate] : 1.0
      end

      # Multiplier applied to the list price by the lane serving this alias.
      def markup_rate(model)
        name = model.to_s.downcase
        return 1.0 if name.empty?

        rule = MARKUP_RULES.find { |r| r[:match].match?(name) }
        rule ? rule[:rate] : 1.0
      end

      # What a token actually costs us: promotion and lane markup combined.
      def effective_rate(model)
        discount_rate(model) * markup_rate(model)
      end

      # Calculate cost for the given model and usage
      #
      # @param model [String] Model identifier
      # @param usage [Hash] Usage statistics containing:
      #   - prompt_tokens: number of input tokens
      #   - completion_tokens: number of output tokens
      #   - cache_creation_input_tokens: tokens written to cache (optional)
      #   - cache_read_input_tokens: tokens read from cache (optional)
      # @param now [Time] Request time used to resolve peak/off-peak tiers
      #   (defaults to the current time)
      # @return [Hash] Hash containing:
      #   - cost: Cost in USD (Float) or nil if model pricing is unknown
      #   - source: Cost source (:price) or nil if unknown (Symbol or nil)
      def calculate_cost(model:, usage:, now: Time.now)
        pricing_result = get_pricing_with_source(model)
        pricing = pricing_result[:pricing]
        source = pricing_result[:source]

        # If no pricing table matches this model, return nil cost.
        # Unknown models should display as N/A, never fall back to guesses.
        return { cost: nil, source: nil } unless pricing

        # DeepSeek peak/off-peak pricing: resolve to the tier active at `now`.
        pricing = resolve_deepseek_tier(pricing, now) if pricing[:deepseek]

        prompt_tokens = usage[:prompt_tokens] || 0
        completion_tokens = usage[:completion_tokens] || 0
        cache_write_tokens = usage[:cache_creation_input_tokens] || 0
        cache_read_tokens = usage[:cache_read_input_tokens] || 0

        # Determine which tier applies. Haiku 5.5 breaks at 100K instead of the
        # global 200K, so an entry may declare :tier_threshold and key its
        # tiered rates as over_<n>k (100_000 → :over_100k) — any breakpoint
        # works without touching this method.
        # Note: prompt_tokens includes cache_read_tokens but NOT cache_write_tokens
        # cache_write_tokens are additional tokens that were written to cache
        threshold = pricing[:tier_threshold] || TIERED_PRICING_THRESHOLD
        tier_key = pricing[:tier_threshold] ? :"over_#{threshold / 1000}k" : :over_200k
        total_input_tokens = prompt_tokens + cache_write_tokens
        over_threshold = total_input_tokens > threshold

        # Calculate regular input cost (non-cached tokens)
        # prompt_tokens already includes cache_read_tokens, so we need to subtract them
        # cache_write_tokens are not part of prompt_tokens, so they're handled separately in cache_cost
        regular_input_tokens = prompt_tokens - cache_read_tokens
        input_rate = over_threshold ? pricing[:input][tier_key] : pricing[:input][:default]
        input_cost = (regular_input_tokens / 1_000_000.0) * input_rate

        # Calculate output cost
        output_rate = over_threshold ? pricing[:output][tier_key] : pricing[:output][:default]
        output_cost = (completion_tokens / 1_000_000.0) * output_rate

        # Calculate cache costs
        cache_cost = calculate_cache_cost(
          pricing: pricing,
          cache_write_tokens: cache_write_tokens,
          cache_read_tokens: cache_read_tokens,
          over_threshold: over_threshold,
          tier_key: tier_key
        )

        # Promotions are keyed on the requested alias, so apply them last: the
        # table above holds list prices shared with BYOK callers.
        {
          cost: (input_cost + output_cost + cache_cost) * effective_rate(model),
          source: source
        }
      end

      # Get pricing for a specific model
      # Falls back to default pricing if model not found
      #
      # @param model [String] Model identifier
      # @return [Hash] Pricing structure for the model
      def get_pricing(model)
        get_pricing_with_source(model)[:pricing]
      end

      # Get pricing with source information
      #
      # @param model [String] Model identifier
      # @return [Hash] Hash containing:
      #   - pricing: Pricing structure or nil if model is unknown
      #   - source: :price (matched) or nil (unknown)
      def get_pricing_with_source(model)
        # Normalize model name (remove version suffixes, handle variations)
        normalized_model = normalize_model_name(model)

        if normalized_model
          # Found specific pricing for this model
          {
            pricing: PRICING_TABLE[normalized_model],
            source: :price
          }
        else
          # No matching pricing table entry — cost is unknown
          { pricing: nil, source: nil }
        end
      end


      # Normalize model name to match pricing table keys.
      # Returns the canonical key on match, or nil when no pricing is available.
      def normalize_model_name(model)
        return nil if model.nil? || model.empty?

        model = model.downcase.strip

        # OpenRouter-style ids carry a "<vendor>/" prefix (e.g.
        # "google/gemini-3.5-flash", "z-ai/glm-5.2", "anthropic/claude-sonnet-5").
        # The pricing table is keyed by bare upstream ids, so drop the vendor
        # segment up front — the anchored rules below would otherwise miss
        # every prefixed form.
        model = model.sub(%r{\A[a-z0-9][a-z0-9_.-]*/}, "")

        # Direct match
        return model if PRICING_TABLE.key?(model)

        # Check for Claude model variations
        # Support both dot and dash separators (e.g., "4.5", "4-5", "4-6")
        # Also handles Bedrock cross-region prefixes (e.g. "jp.anthropic.claude-sonnet-4-6")
        case model
        when /claude.*fable.*5[.-]2/i
          "claude-fable-5-2"
        when /claude.*fable.*5[.-]1/i
          "claude-fable-5-1"
        when /claude.*fable.*5/i
          "claude-fable-5"
        # Claude Sonnet 5 / Opus 5 (2026) — anchored on the literal "sonnet-5"
        # / "opus-5" substring (no "4" in between) so this never collides
        # with "sonnet-4-5" / "opus-4-5", which are handled by the 4.x
        # tiered-pricing branches below. Also matches Bedrock cross-region
        # prefixes like "global.anthropic.claude-sonnet-5".
        # Claude Sonnet 5.6 / 5.5 must precede the branches below: their
        # (?!\d) lookahead still accepts "sonnet-5-6"/"sonnet-5-5" (a dash is
        # not a digit), so without these branches they resolve to 5.
        when /claude.*sonnet-5[.-]6/i
          "claude-sonnet-5.6"
        when /claude.*sonnet-5[.-]5/i
          "claude-sonnet-5.5"
        when /claude.*sonnet-5(?!\d)/i
          "claude-sonnet-5"
        # Claude Opus 5.6 / 5.5 (2026) must precede the "opus-5" branch below:
        # its (?!\d) lookahead still accepts "opus-5-6"/"opus-5-5" (a dash is
        # not a digit), so without these branches they resolve to 5.
        when /claude.*opus-5[.-]6/i
          "claude-opus-5.6"
        when /claude.*opus-5[.-]5/i
          "claude-opus-5.5"
        when /claude.*opus-5(?!\d)/i
          "claude-opus-5"
        when /claude.*opus.*4[.-]?[5-9]/i
          "claude-opus-4.5"
        when /claude.*sonnet.*4[.-]?[5-9]/i
          "claude-sonnet-4.5"
        # Claude Haiku 5.5 (released 2026-10-07) keeps its own breakpoint (100K)
        # and its own rates, so it must not fall through to the 4.x branch below.
        when /claude.*haiku-5[.-]5/i
          "claude-haiku-5.5"
        when /claude.*haiku.*4[.-]?[5-9]/i
          "claude-haiku-4.5"
        when /claude-3-5-sonnet-20241022/i
          "claude-3-5-sonnet-20241022"
        when /claude-3-5-sonnet-20240620/i
          "claude-3-5-sonnet-20240620"
        when /claude-3-5-haiku-20241022/i
          "claude-3-5-haiku-20241022"
        when /deepseek-v4-pro/i, /deepseek.*v4.*pro/i
          "deepseek-v4-pro"
        # V4.1 Flash — canonical generation id; natively multimodal. Must be
        # matched BEFORE the v4-flash rules below, whose `.*v4.*flash` tails
        # would otherwise catch "v4.1-flash".
        when /deepseek-v4[.-]1-flash/i
          "deepseek-flash"
        # Vision variant must be matched BEFORE the v4-flash rule below —
        # "deepseek-v4-flash-vision-exp" would otherwise be substring-matched
        # to v4-flash and billed at the wrong model's rate.
        when /deepseek-v4-flash-vision-exp/i, /deepseek.*flash.*vision/i
          "deepseek-v4-flash-vision-exp"
        when /deepseek-v4-flash/i, /deepseek.*v4.*flash/i
          "deepseek-v4-flash"
        # Bare upstream id for V4.1 Flash.
        when /deepseek-flash/i
          "deepseek-flash"
        # Legacy aliases: deepseek-chat and deepseek-reasoner are being
        # deprecated on 2026-07-24 and map to deepseek-v4-flash's
        # non-thinking / thinking modes respectively. Bill at flash rates.
        when /^deepseek-chat$/i, /^deepseek-reasoner$/i
          "deepseek-v4-flash"
        # Xiaomi MiMo — strict anchored match per registered model id in
        # providers.rb. Retired V2 ids remain priced for historical records and
        # manually configured legacy ids, but are not exposed by the preset.
        when /^mimo-v2\.?6-pro$/i
          "mimo-v2.6-pro"
        when /^mimo-v2\.?6-flash$/i
          "mimo-v2.6-flash"
        when /^mimo-v2\.?5-pro$/i
          "mimo-v2.5-pro"
        when /^mimo-v2\.?5$/i
          "mimo-v2.5"
        when /^mimo-v2-pro$/i
          "mimo-v2-pro"
        when /^mimo-v2-omni$/i
          "mimo-v2-omni"
        when /^mimo-v2-flash$/i
          "mimo-v2-flash"
        # Kimi K2.5 / K2.6 — strict match only. K2 text-only models
        # (kimi-k2-0905-preview, kimi-k2-thinking, etc.) are not yet
        # registered in providers.rb and will be added in a follow-up
        # issue together with their model_capabilities overrides.
        when /^kimi-k2\.?5$/i
          "kimi-k2.5"
        when /^kimi-k2\.?6$/i
          "kimi-k2.6"
        # GLM (Zhipu / Z.ai) - the models registered in providers.rb.
        # GLM-5V-Turbo is the vision variant; all share the same Z.ai
        # international flat-rate pricing regardless of which endpoint
        # (mainland bigmodel.cn vs intl z.ai) the user configured.
        # Strict anchored match so unrelated strings like "glm-5-x-foo"
        # don't silently borrow a nearby model's rate.
        when /^glm-5\.3-flashx$/i
          "glm-5.3-flashx"
        when /^glm-5\.3-flash$/i
          "glm-5.3-flash"
        when /^glm-5\.4$/i
          "glm-5.4"
        when /^glm-5\.3$/i
          "glm-5.3"
        when /^glm-5\.2$/i
          "glm-5.2"
        when /^glm-5\.1$/i
          "glm-5.1"
        when /^glm-5v-turbo$/i
          "glm-5v-turbo"
        when /^glm-5-turbo$/i
          "glm-5-turbo"
        when /^glm-5$/i
          "glm-5"
        when /^glm-4\.7$/i
          "glm-4.7"
        # MiniMax — model ids in providers.rb use capitalised "MiniMax-M*"
        # but we match case-insensitively and map to the lowercased table key.
        when /^minimax-m3[.]1-flash$/i
          "minimax-m3.1-flash"
        when /^minimax-m3$/i
          "minimax-m3"
        when /^minimax-m2\.7$/i
          "minimax-m2.7"
        when /^minimax-m2\.5(-highspeed)?$/i
          "minimax-m2.5"

        # Qwen (Alibaba DashScope) — strict anchored match per registered
        # model id in providers.rb. qwen4-max is the latest flagship;
        # qwen3.8-* / qwen3.7-* / qwen3.6-* are previous generations;
        # qwen-plus-latest is the rolling alias for the latest Qwen-Plus
        # release; qwen3-vl-plus is the multimodal SKU (replaces the retired
        # qwen-vl-plus/max). Delisted ids keep their branch so a session still
        # pinned to one of them maps onto its price row.
        when /^qwen4-max$/i
          "qwen4-max"
        when /^qwen3\.8-max$/i
          "qwen3.8-max"
        when /^qwen3\.8-flash$/i
          "qwen3.8-flash"
        when /^qwen3\.7-max$/i
          "qwen3.7-max"
        when /^qwen3\.7-plus$/i
          "qwen3.7-plus"
        when /^qwen3\.6-plus$/i
          "qwen3.6-plus"
        when /^qwen3\.6-max$/i
          "qwen3.6-max"
        when /^qwen3\.6-27b$/i
          "qwen3.6-27b"
        when /^qwen3\.6-flash$/i
          "qwen3.6-flash"
        when /^qwen-plus-latest$/i
          "qwen-plus-latest"
        when /^qwen3-vl-plus$/i
          "qwen3-vl-plus"

        # Google Gemini 3 series. Match the platform aliases (or-gemini-*)
        # and the bare upstream ids returned by Vertex.
        when /^or-gemini-4-argon$/i, /^gemini-4-argon$/i
          "gemini-4-argon"
        when /^or-gemini-4-neon$/i, /^gemini-4-neon$/i
          "gemini-4-neon"
        when /^or-gemini-4-carbon$/i, /^gemini-4-carbon$/i
          "gemini-4-carbon"
        when /^or-gemini-4-hydrogen$/i, /^gemini-4-hydrogen$/i
          "gemini-4-hydrogen"
        when /^or-gemini-3-1-pro$/i, /^gemini-3\.1-pro(-preview)?$/i
          "gemini-3.1-pro"
        when /^or-gemini-3-5-flash$/i, /^gemini-3\.5-flash$/i, /^gemini-3-flash(-preview)?$/i
          "gemini-3-flash"
        when /^or-gemini-3-6-flash$/i, /^gemini-3\.6-flash$/i
          "gemini-3.6-flash"
        when /^or-gemini-3-7-flash$/i, /^gemini-3\.7-flash$/i
          "gemini-3.7-flash"
        when /^or-gemini-3-8-flash$/i, /^gemini-3\.8-flash$/i
          "gemini-3.8-flash"

        # OpenAI GPT-5.x models - match various dashed/dotted/compact forms
        # (e.g. "gpt-5.5", "gpt-5-5", "gpt5.5", "gpt55").
        # Every tier also accepts the gateway ("abs-", "us.openai.",
        # "global.openai.") and OpenRouter ("openai/") prefixes - the anchored
        # rules would otherwise miss them. GPT-5.6 additionally accepts the
        # "-pro" suffix (priced identically to the base tier). Batch ids
        # (":batch") stay unmatched - they bill at half price.
        when /^(?:abs-|us\.openai\.|global\.openai\.|openai\/)?gpt-?6[.-]?3[.-]?astra$/i
          "gpt-6.3-astra"
        when /^(?:abs-|us\.openai\.|global\.openai\.|openai\/)?gpt-?6[.-]?2[.-]?astra$/i
          "gpt-6.2-astra"
        when %r{^(?:abs-|us\.openai\.|global\.openai\.|openai/)?gpt-?6[\.-]?2[\.-]?sol(-pro)?$}i
          "gpt-6.2-sol"
        when /^(?:abs-|us\.openai\.|global\.openai\.|openai\/)?gpt-?6[.-]?astra$/i
          "gpt-6-astra"
        when %r{^(?:abs-|us\.openai\.|global\.openai\.|openai/)?gpt-?6[\.-]?1[\.-]?terra(-pro)?$}i
          "gpt-6.1-terra"
        when %r{^(?:abs-|us\.openai\.|global\.openai\.|openai/)?gpt-?6[\.-]?1[\.-]?sol(-pro)?$}i
          "gpt-6.1-sol"
        when %r{^(?:abs-|us\.openai\.|global\.openai\.|openai/)?gpt-?6[\.-]?sol(-pro)?$}i
          "gpt-6-sol"
        when %r{^(?:abs-|us\.openai\.|global\.openai\.|openai/)?gpt-?6[\.-]?luna(-pro)?$}i
          "gpt-6-luna"
        when %r{^(?:abs-|global\.openai\.|openai/)?gpt-?5[\.-]?6[\.-]?sol(-pro)?$}i
          "gpt-5.6-sol"
        when %r{^(?:abs-|global\.openai\.|openai/)?gpt-?5[\.-]?6[\.-]?terra(-pro)?$}i
          "gpt-5.6-terra"
        when %r{^(?:abs-|global\.openai\.|openai/)?gpt-?5[\.-]?6[\.-]?luna(-pro)?$}i
          "gpt-5.6-luna"
        when %r{^(?:abs-|us\.openai\.|global\.openai\.|openai/)?gpt-?5[\.-]?5$}i
          "gpt-5.5"
        when %r{^(?:abs-|us\.openai\.|global\.openai\.|openai/)?gpt-?5[\.-]?4[\.-]?mini$}i
          "gpt-5.4-mini"
        when %r{^(?:abs-|us\.openai\.|global\.openai\.|openai/)?gpt-?5[\.-]?4[\.-]?nano$}i
          "gpt-5.4-nano"
        when %r{^(?:abs-|us\.openai\.|global\.openai\.|openai/)?gpt-?5[\.-]?4$}i
          "gpt-5.4"
        # O-series reasoning models
        when /^o4[\.-]?mini$/i
          "o4-mini"
        when /^o3$/i
          "o3"
        else
          nil  # No pricing available for this model — cost will show as N/A
        end
      end

      # Calculate cache-related costs
      def calculate_cache_cost(pricing:, cache_write_tokens:, cache_read_tokens:, over_threshold:, tier_key: :over_200k)
        cache_cost = 0.0

        # Cache write cost
        if cache_write_tokens > 0
          write_rate = if pricing[:cache].key?(:write)
                         # Simple pricing (Opus 4.5, Haiku 4.5)
                         pricing[:cache][:write]
                       elsif over_threshold
                         # Tiered pricing (Sonnet 4.5 and friends at 200K,
                         # Haiku 5.5 at 100K)
                         pricing[:cache][:"write_#{tier_key}"]
                       else
                         pricing[:cache][:write_default]
                       end

          cache_cost += (cache_write_tokens / 1_000_000.0) * write_rate
        end

        # Cache read cost
        if cache_read_tokens > 0
          read_rate = if pricing[:cache].key?(:read)
                        # Simple pricing (Opus 4.5, Haiku 4.5)
                        pricing[:cache][:read]
                      elsif over_threshold
                        # Tiered pricing (Sonnet 4.5 and friends at 200K,
                        # Haiku 5.5 at 100K)
                        pricing[:cache][:"read_#{tier_key}"]
                      else
                        pricing[:cache][:read_default]
                      end

          cache_cost += (cache_read_tokens / 1_000_000.0) * read_rate
        end

        cache_cost
      end

      # Resolve a DeepSeek pricing entry (which holds peak/off_peak tiers) to
      # the single tier that applies at the given time.
      def resolve_deepseek_tier(pricing, now)
        if deepseek_weekend?(now) || !deepseek_peak_hour?(now)
          pricing[:off_peak]
        else
          pricing[:peak]
        end
      end

      # Peak hours: 01:00-04:00 and 06:00-10:00 UTC (all other hours off-peak).
      def deepseek_peak_hour?(time)
        hour = time.utc.hour
        (hour >= 1 && hour < 4) || (hour >= 6 && hour < 10)
      end

      # Weekends (Sat/Sun, Beijing time) are billed entirely at off-peak
      # rates regardless of hour.
      def deepseek_weekend?(time)
        weekday = (time.utc + (8 * 3600)).wday
        weekday == 0 || weekday == 6
      end
    end
  end
end
