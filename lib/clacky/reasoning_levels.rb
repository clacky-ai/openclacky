# frozen_string_literal: true

module Clacky
  # Which reasoning stops actually change the outgoing request for a model.
  #
  # The wire formats collapse many of our six stops onto far fewer provider
  # values (GLM-5.3 accepts low/high/max only, MiniMax-M3 is a thinking on/off
  # switch, ...). Offering all six everywhere means the picker shows stops that
  # produce byte-identical requests, so the UI would react while the model does
  # not. This table is the single source of truth for what each family can
  # distinguish; MessageFormat adapters stay the source of truth for *how* a
  # stop is encoded, and ReasoningLevels must never claim a stop that an adapter
  # collapses into its neighbour.
  #
  # Invariant (enforced in spec/clacky/reasoning_levels_spec.rb): for the levels
  # returned here, any two different levels produce different request fields on
  # every transport the model can use.
  module ReasoningLevels
    ALL = %w[off low medium high xhigh max].freeze

    # What the "off" stop does on a model, so a picker can label it without
    # guessing:
    #   :disable  - the adapter sends thinking: disabled. We turn thinking off.
    #   :omit     - the adapter sends no parameter at all. The provider's own
    #               default stands; we never overrode it either way.
    #   :lightest - the family rejects "off", so the adapter clamps it to its
    #               cheapest effort. Such a family does not list "off" at all.
    # Nobody upstream decides any of this - it is our encoding, per family.
    #
    # Matching is anchored and ordered: the first entry that matches wins, so a
    # narrow family must come before the broader one it belongs to.
    FAMILIES = [
      # GLM-5.3/5.4 always think and accept low/high/max only; the adapter maps
      # off/low/medium onto "low".
      [/\Aglm-5[-.][34]/i, %w[low high max], :lightest],
      # Older GLM accepts thinking on/off plus a high/max effort; low and medium
      # both collapse onto "high".
      [/\Aglm-[45]/i, %w[off high max], :disable],
      # Kimi K3 accepts low/high/max; a disabled thinking block is ignored, so
      # "off" is indistinguishable from "low".
      [/\A(kimi-)?k3/i, %w[low high max], :lightest],
      # MiniMax-M4 and M3.1-Flash reject "none" and map off onto its lightest effort.
      [/\Aminimax-(?:m4|m3[.]1-flash)\z/i, %w[low medium high xhigh max], :lightest],
      # MiniMax-M3 is a binary switch: off disables thinking, everything else is
      # "adaptive" with no intensity.
      [/\Aminimax-m3\z/i, %w[off medium], :disable],
      # MiMo-V2 is also binary ({type: enabled|disabled}).
      [/\Amimo-v2/i, %w[off medium], :disable],
      # DeepSeek V4 switches thinking through a native
      # thinking:{type:"disabled"} block and takes low/high/max as efforts;
      # medium and xhigh collapse into their neighbours.
      [/deepseek/i, %w[off low high max], :disable],
      # Gemini always thinks, so there is no "off": Argon and the Gemini 3 ids
      # offer low/medium/high (default medium), Hydrogen adds xhigh (default
      # high). None document minimal, and Argon errors out on it.
      [/gemini-4-argon/i,     %w[low medium high], :lightest],
      [/gemini-4-hydrogen/i,  %w[low medium high xhigh], :lightest],
      [/gemini-3[.-]/i,       %w[low medium high], :lightest],
      # Doubao (Volcengine Ark) accepts low/medium/high with off spelled
      # "minimal"; anything above high folds back onto high.
      [/doubao-seed/i, %w[off low medium high], :disable],
      # qwen families differ in whether they expose "max" at all, and the
      # qwen4 / qwen3.8 ladders fold several of our stops onto one provider
      # value (high/xhigh/max all become xhigh). Offer only the distinct ones.
      [/\Aqwen4-max\z/i,   %w[off low high xhigh],        :disable],
      [/\Aqwen3[.]8-/i,     %w[off low medium xhigh],      :disable],
      [/\Aqwen3[.][67]/i,   %w[off low medium high xhigh], :disable]
    ].freeze

    # Levels for a model, ascending. An empty array means the model has no
    # reasoning control at all, and a host should hide the control entirely.
    def self.for_model(model)
      entry = family_entry(model)
      entry ? entry[1] : ALL
    end

    # How the "off" stop is realised on a model. Unknown models take the generic
    # path, which sends no parameter at all.
    def self.off_mode(model)
      entry = family_entry(model)
      entry ? entry[2] : :omit
    end

    # The FAMILIES row for a model, or nil when it falls through to the generic
    # family. Platform aliases carry a routing tag that says nothing about the
    # family, so it is stripped before matching.
    def self.family_entry(model)
      name = Providers.upstream_model_name(model)
      FAMILIES.find { |pattern, _levels, _mode| name.match?(pattern) }
    end

    # Nearest stop this model can express. Keeps a session on a meaningful
    # level after it switches to a model with coarser granularity. A blank
    # level means "never chosen, use the provider default" and is left alone
    # (nil): for some models the default is the deepest level, so turning it
    # into "off" would silently change behaviour.
    #
    # "off" is an intent, not a stop: the adapter resolves it per family —
    # disable thinking, send nothing, or clamp to its lightest effort (see
    # off_mode). Snapping it to a concrete level would pin a session that never
    # chose one and leave no way back to the default after a model switch.
    def self.clamp(model, level)
      key = level.to_s.downcase
      return nil if key.empty?

      levels = for_model(model)
      return nil if levels.empty?
      return key if key == "off"
      return key if levels.include?(key)

      target = ALL.index(key) || 0
      levels.min_by { |l| (ALL.index(l) - target).abs }
    end
  end
end
