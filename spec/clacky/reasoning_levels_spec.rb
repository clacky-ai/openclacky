# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::ReasoningLevels do
  def openai_fields(model, level)
    body = {}
    Clacky::MessageFormat::OpenAI.apply_reasoning_params(body, model, level)
    body.slice(:thinking, :output_config, :reasoning_effort, :reasoning)
  end

  def anthropic_fields(model, level)
    body = Clacky::MessageFormat::Anthropic.build_request_body(
      [], model, [], 1024, false, reasoning_effort: level
    )
    body.slice(:thinking, :output_config, :reasoning_effort, :reasoning)
  end

  FAMILY_SAMPLES = {
    "GLM-5.3"            => %w[low high max],
    "GLM-4.6"            => %w[off high max],
    "kimi-k3"            => %w[low high max],
    "MiniMax-M4"         => %w[low medium high xhigh max],
    "minimax-m3.1-flash" => %w[low medium high xhigh max],
    "minimax-m3"         => %w[off medium],
    "mimo-v2"            => %w[off medium],
    "deepseek-v4.1-flash" => %w[off low high max],
    "or-gemini-4-argon"  => %w[low medium high],
    "or-gemini-4-hydrogen" => %w[low medium high xhigh],
    "gemini-3-pro-preview" => %w[low medium high],
    "doubao-seed-2-1-pro" => %w[off low medium high],
    "qwen4-max"          => %w[off low high xhigh],
    "qwen3.8-max"        => %w[off low medium xhigh],
    "qwen3.7-plus"       => %w[off low medium high xhigh],
    "qwen3.6-flash"      => %w[off low medium high xhigh],
    "abs-claude-sonnet-4-6" => Clacky::ReasoningLevels::ALL
  }.freeze

  # Platform gateways prefix the upstream id with the route that serves it.
  # The prefix says nothing about the family, so it must not change the stops.
  ALIASED_SAMPLES = {
    "oc-glm-5.3"              => "glm-5.3",
    "oc-kimi-k3"              => "kimi-k3",
    "dsk-deepseek-v4.1-flash" => "deepseek-v4.1-flash",
    "or-gemini-4-hydrogen"    => "gemini-4-hydrogen",
    "oc-minimax-m4"           => "minimax-m4",
    "or-minimax-m4"           => "minimax-m4",
    "abs-minimax-m3"          => "minimax-m3"
  }.freeze

  describe ".for_model" do
    FAMILY_SAMPLES.each do |model, expected|
      it "returns #{expected.inspect} for #{model}" do
        expect(described_class.for_model(model)).to eq(expected)
      end
    end

    it "is case insensitive" do
      expect(described_class.for_model("MiniMax-M3")).to eq(%w[off medium])
    end

    it "falls back to every stop for an unknown model" do
      expect(described_class.for_model("some-new-model")).to eq(Clacky::ReasoningLevels::ALL)
    end

    it "treats a nil model as the generic family" do
      expect(described_class.for_model(nil)).to eq(Clacky::ReasoningLevels::ALL)
    end

    it "keeps the narrower GLM-5.3/5.4 entry ahead of the GLM-4/5 entry" do
      expect(described_class.for_model("glm-5.3")).to eq(%w[low high max])
      expect(described_class.for_model("glm-5.4")).to eq(%w[low high max])
    end

    it "keeps the narrower qwen entries ahead of the 3.6/3.7 entry" do
      expect(described_class.for_model("qwen4-max")).to eq(%w[off low high xhigh])
      expect(described_class.for_model("qwen3.8-flash")).to eq(%w[off low medium xhigh])
      expect(described_class.for_model("qwen3.6-27b")).to eq(%w[off low medium high xhigh])
    end
  end

  describe "platform aliases" do
    ALIASED_SAMPLES.each do |aliased, upstream|
      it "gives #{aliased} the stops of #{upstream}" do
        expect(described_class.for_model(aliased)).to eq(described_class.for_model(upstream))
        expect(described_class.off_mode(aliased)).to eq(described_class.off_mode(upstream))
      end
    end
  end

  # The table is only honest while every advertised stop really reaches the
  # provider as a different request. Adapters own the encoding, so they are what
  # this checks against - on both transports a model can run through.
  describe "adapter agreement" do
    FAMILY_SAMPLES.each do |model, levels|
      %i[openai_fields anthropic_fields].each do |transport|
        it "keeps #{model} stops distinct on #{transport}" do
          bodies = levels.map { |l| send(transport, model, l) }
          expect(bodies.uniq.size).to eq(levels.size)
        end
      end
    end

    it "collapses exactly the stops the table drops" do
      # medium is indistinguishable from low on GLM-5.3, which is why the table
      # omits it - a regression here means the table starts lying.
      expect(openai_fields("GLM-5.3", "medium")).to eq(openai_fields("GLM-5.3", "low"))
      expect(openai_fields("minimax-m3", "high")).to eq(openai_fields("minimax-m3", "low"))
    end

    it "turns the off stop into a real off switch instead of a silent no-op" do
      # Dropping the parameter leaves the provider default, which for DeepSeek
      # and qwen is on - so an explicit "off" has to say so.
      expect(openai_fields("deepseek-v4.1-flash", "off")).to eq({ thinking: { type: "disabled" } })
      expect(openai_fields("qwen3.8-max", "off")).to eq({ reasoning_effort: "none" })
      expect(openai_fields("qwen4-max", "off")).to eq({ reasoning_effort: "none" })
      expect(openai_fields("qwen3.7-plus", "off")).to eq({ reasoning_effort: "none" })
      expect(openai_fields("doubao-seed-2-1-pro", "off")).to eq({ reasoning_effort: "minimal" })
    end

    it "keeps an unexpressible Gemini 4 level inside the model's ladder" do
      expect(openai_fields("or-gemini-4-argon", "max")).to eq(openai_fields("or-gemini-4-argon", "high"))
      expect(openai_fields("or-gemini-4-argon", "xhigh")).to eq(openai_fields("or-gemini-4-argon", "high"))
      expect(openai_fields("or-gemini-4-argon", "off")).to eq(openai_fields("or-gemini-4-argon", "low"))
      expect(openai_fields("or-gemini-4-hydrogen", "max")).to eq(openai_fields("or-gemini-4-hydrogen", "xhigh"))
      expect(openai_fields("or-gemini-4-hydrogen", "off")).to eq(openai_fields("or-gemini-4-hydrogen", "low"))
    end
  end

  describe ".off_mode" do
    it "reports how each family realises the off stop" do
      expect(described_class.off_mode("glm-5.2")).to eq(:disable)
      expect(described_class.off_mode("MiniMax-M3")).to eq(:disable)
      expect(described_class.off_mode("mimo-v2.5")).to eq(:disable)
      expect(described_class.off_mode("deepseek-v4.1-flash")).to eq(:disable)
      expect(described_class.off_mode("doubao-seed-2-1-pro")).to eq(:disable)
      expect(described_class.off_mode("qwen3.8-max")).to eq(:disable)
      expect(described_class.off_mode("abs-claude-opus-5-5")).to eq(:omit)
      expect(described_class.off_mode("GLM-5.3")).to eq(:lightest)
      expect(described_class.off_mode("or-gemini-4-argon")).to eq(:lightest)
      expect(described_class.off_mode("gemini-3-pro-preview")).to eq(:lightest)
    end

    it "never claims to disable thinking on a family that cannot express off" do
      %w[GLM-5.3 kimi-k3 minimax-m3.1-flash or-gemini-4-argon or-gemini-4-hydrogen gemini-3-pro-preview].each do |model|
        expect(described_class.for_model(model)).not_to include("off")
        expect(described_class.off_mode(model)).to eq(:lightest)
      end
    end
  end

  describe ".clamp" do
    it "keeps a supported level untouched" do
      expect(described_class.clamp("GLM-5.3", "max")).to eq("max")
    end

    it "snaps an unsupported level to the nearest stop, preferring the cheaper one on a tie" do
      expect(described_class.clamp("GLM-5.3", "medium")).to eq("low")
      expect(described_class.clamp("GLM-5.3", "xhigh")).to eq("high")
    end

    it "leaves a never-chosen level alone so the provider default still applies" do
      expect(described_class.clamp("GLM-5.3", "")).to be_nil
      expect(described_class.clamp("GLM-5.3", nil)).to be_nil
    end

    it "snaps a binary model onto one of its two stops" do
      expect(described_class.clamp("minimax-m3", "max")).to eq("medium")
      expect(described_class.clamp("minimax-m3", "off")).to eq("off")
    end

    it "drops the stops Gemini 4 cannot express" do
      expect(described_class.clamp("or-gemini-4-argon", "max")).to eq("high")
      expect(described_class.clamp("or-gemini-4-hydrogen", "max")).to eq("xhigh")
      expect(described_class.clamp("or-gemini-4-hydrogen", "xhigh")).to eq("xhigh")
    end

    it "drops the qwen and DeepSeek stops the vendor folds away" do
      expect(described_class.clamp("qwen3.8-max", "max")).to eq("xhigh")
      expect(described_class.clamp("qwen4-max", "medium")).to eq("low")
      expect(described_class.clamp("qwen3.7-plus", "max")).to eq("xhigh")
      expect(described_class.clamp("deepseek-v4.1-flash", "medium")).to eq("low")
    end

    it "keeps the default intent even when the model cannot express it" do
      expect(described_class.clamp("or-gemini-4-argon", "off")).to eq("off")
      expect(described_class.clamp("or-gemini-4-hydrogen", "off")).to eq("off")
      expect(described_class.clamp("GLM-5.3", "off")).to eq("off")
      expect(described_class.clamp("kimi-k3", "off")).to eq("off")
      expect(described_class.clamp("minimax-m3.1-flash", "off")).to eq("off")
    end

    it "lets a session return to the default after visiting a model without one" do
      level = described_class.clamp("or-gemini-4-argon", "off")
      expect(described_class.clamp("deepseek-v4.1-flash", level)).to eq("off")
    end

    it "returns nil when the model has no reasoning control" do
      allow(described_class).to receive(:for_model).and_return([])
      expect(described_class.clamp("whatever", "high")).to be_nil
      expect(described_class.clamp("whatever", "off")).to be_nil
    end
  end
end
