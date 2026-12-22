# frozen_string_literal: true

RSpec.describe Clacky::Providers do
  describe ".preset?" do
    it "returns true for a known preset id" do
      expect(described_class.preset?("minimax")).to be true
      expect(described_class.preset?("kimi")).to be true
    end

    it "returns false for an unknown id" do
      expect(described_class.preset?("nope-provider")).to be false
      expect(described_class.preset?("")).to be false
      expect(described_class.preset?(nil)).to be false
    end
  end

  describe ".capabilities" do
    it "returns {} for an unknown provider" do
      expect(described_class.capabilities("nope-provider")).to eq({})
    end

    it "returns the provider-level capabilities hash when no model override" do
      # MiniMax declares vision: false at the provider level.
      expect(described_class.capabilities("minimax")).to eq("vision" => false)
    end

    it "merges model-level override on top of provider-level defaults" do
      # openclacky: provider default vision:true, but DeepSeek models override to false.
      expect(described_class.capabilities("openclacky", model_name: "dsk-deepseek-v4-pro"))
        .to eq("vision" => false)
      expect(described_class.capabilities("openclacky", model_name: "abs-claude-opus-4-7"))
        .to eq("vision" => true)
    end

    it "falls back to provider-level defaults for unknown model_name" do
      # Unknown model under a known provider — use provider-level defaults.
      expect(described_class.capabilities("minimax", model_name: "ghost-model"))
        .to eq("vision" => false)
    end

    it "returns a fresh hash so callers cannot mutate internal state" do
      caps = described_class.capabilities("minimax")
      caps["vision"] = true
      # Next call should still report the original value
      expect(described_class.capabilities("minimax")).to eq("vision" => false)
    end
  end

  describe ".supports?" do
    context "for providers that declare vision: false at provider level" do
      it "returns false for minimax" do
        expect(described_class.supports?("minimax", :vision)).to be false
      end

      it "returns true for kimi (k3/k2.7-code/k2.5/k2.6 are multimodal)" do
        expect(described_class.supports?("kimi", :vision)).to be true
      end

      it "returns false for deepseekv4" do
        expect(described_class.supports?("deepseekv4", :vision)).to be false
      end
    end

    context "for providers that declare vision: true at provider level" do
      it "returns true for openclacky (Claude model)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "abs-claude-opus-4-7")).to be true
      end

      it "returns true for openclacky without a model_name (provider-wide default)" do
        expect(described_class.supports?("openclacky", :vision)).to be true
      end

      it "returns true for openclacky (Claude model)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "abs-claude-sonnet-4-5")).to be true
      end
    end

    context "with model-level overrides" do
      it "returns false for openclacky + DeepSeek models (vision-less sidecar)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "dsk-deepseek-v4-pro")).to be false
        # V4.1 Flash is natively multimodal, unlike its DeepSeek siblings.
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "dsk-deepseek-v4.1-flash")).to be true
        # Sessions created before the rename still send the old alias.
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "dsk-deepseek-flash")).to be true
      end

      it "returns false for openclacky + oc-glm-5.3 (upstream rejects non-text blocks)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "oc-glm-5.3")).to be false
      end

      it "returns true for openclacky + oc-kimi-k3 (natively multimodal)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "oc-kimi-k3")).to be true
      end

      it "returns true for openclacky + oc-grok-4.7 (accepts image input)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "oc-grok-4.7")).to be true
      end

      it "returns true for openclacky + oc-gpt-6.2-astra (accepts image input)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "oc-gpt-6.2-astra")).to be true
      end

      it "returns true for openclacky + oc-gpt-6.3-astra (accepts image input)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "oc-gpt-6.3-astra")).to be true
      end

      it "returns true for openclacky + oc-gpt-6.2-sol (accepts image input)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "oc-gpt-6.2-sol")).to be true
      end

      it "returns true for openclacky + oc-gpt-6.1-terra (accepts image input)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "oc-gpt-6.1-terra")).to be true
      end

      it "returns true for openclacky + oc-gpt-6-luna (accepts image input)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "oc-gpt-6-luna")).to be true
      end

      it "returns true for openclacky + abs-claude-opus-5-6 and abs-claude-sonnet-5-6 (accepts image input)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "abs-claude-opus-5-6")).to be true
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "abs-claude-sonnet-5-6")).to be true
      end

      it "returns true for openclacky + abs-claude-haiku-5-5 (accepts image input)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "abs-claude-haiku-5-5")).to be true
      end

      it "returns true for openclacky + abs-gpt-6.1-terra (accepts image input)" do
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "abs-gpt-6.1-terra")).to be true
      end

      it "returns true for deepseekv4 + V4.1 Flash multimodal override" do
        expect(described_class.supports?("deepseekv4", :vision)).to be false
        expect(described_class.supports?("deepseekv4", :vision,
                                         model_name: "deepseek-v4.1-flash")).to be true
        # Legacy id for configs saved before the rename.
        expect(described_class.supports?("deepseekv4", :vision,
                                         model_name: "deepseek-flash")).to be true
        expect(described_class.supports?("deepseekv4", :vision,
                                         model_name: "deepseek-v4-pro")).to be false
      end

      it "returns true for openclacky + unknown model (falls back to provider default)" do
        # Unknown model inherits provider-level vision=true.
        expect(described_class.supports?("openclacky", :vision,
                                         model_name: "unknown-model")).to be true
      end
    end

    context "for providers with mixed model capabilities" do
      it "returns true for the default MiMo V2.6 model and false for legacy V2.5 Pro" do
        expect(described_class.supports?("mimo", :vision)).to be true
        expect(described_class.supports?("mimo", :vision,
                                         model_name: "mimo-v2.6-pro")).to be true
        expect(described_class.supports?("mimo", :vision,
                                         model_name: "mimo-v2.6-flash")).to be true
        expect(described_class.supports?("mimo", :vision,
                                         model_name: "mimo-v2.5-pro")).to be false
        expect(described_class.supports?("mimo", :vision,
                                         model_name: "mimo-v2.5")).to be true
      end

      it "returns false for glm (default text-only), true for vision SKUs" do
        expect(described_class.supports?("glm", :vision)).to be false
        expect(described_class.supports?("glm", :vision,
                                         model_name: "glm-5.1")).to be false
        expect(described_class.supports?("glm", :vision,
                                         model_name: "glm-5v-turbo")).to be true
        expect(described_class.supports?("glm", :vision,
                                         model_name: "glm-5.3-flash")).to be true
        expect(described_class.supports?("glm", :vision,
                                         model_name: "glm-5.3-flashx")).to be true
      end
    end

    context "for OpenAI (GPT) provider" do
      it "returns true for vision (GPT-5.x and o-series are multimodal)" do
        expect(described_class.supports?("openai", :vision)).to be true
        expect(described_class.supports?("openai", :vision, model_name: "gpt-5.5")).to be true
        expect(described_class.supports?("openai", :vision, model_name: "gpt-5.4")).to be true
        expect(described_class.supports?("openai", :vision, model_name: "gpt-5.4-mini")).to be true
        expect(described_class.supports?("openai", :vision, model_name: "o4-mini")).to be true
      end

      it "resolves default model to gpt-5.5" do
        expect(described_class.default_model("openai")).to eq("gpt-5.5")
      end

      it "returns correct lite model mappings" do
        expect(described_class.lite_model("openai", "gpt-5.6-sol")).to eq("gpt-5.6-luna")
        expect(described_class.lite_model("openai", "gpt-5.6-terra")).to eq("gpt-5.6-luna")
        expect(described_class.lite_model("openai", "gpt-5.5")).to eq("gpt-5.4-mini")
        expect(described_class.lite_model("openai", "gpt-5.4")).to eq("gpt-5.4-mini")
      end

      it "returns nil lite for models without lite pairing" do
        expect(described_class.lite_model("openai", "o4-mini")).to be_nil
        expect(described_class.lite_model("openai", "o3")).to be_nil
        expect(described_class.lite_model("openai", "gpt-5.4-nano")).to be_nil
      end

      it "has correct base_url and api type" do
        expect(described_class.base_url("openai")).to eq("https://api.openai.com/v1")
        expect(described_class.api_type("openai")).to eq("openai-completions")
      end

      it "includes expected models" do
        expect(described_class.models("openai")).to include("gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna", "gpt-5.5", "gpt-5.4", "gpt-5.4-mini", "gpt-5.4-nano", "o4-mini", "o3")
      end
    end

    context "for Ollama (Cloud) provider" do
      it "resolves default model to deepseek-v4-flash" do
        expect(described_class.default_model("ollama")).to eq("deepseek-v4-flash")
      end

      it "has correct base_url and api type" do
        expect(described_class.base_url("ollama")).to eq("https://ollama.com")
        expect(described_class.api_type("ollama")).to eq("openai-completions")
      end

      it "includes expected cloud models" do
        expect(described_class.models("ollama")).to include(
          "glm-5.2", "kimi-k3", "glm-5.1",
          "deepseek-v4-pro", "deepseek-v4-flash",
          "gemini-3-flash-preview", "minimax-m3"
        )
        # Ollama's subscription-billed open-weight models carry no per-token
        # price, so they stay out of the picker.
        expect(described_class.models("ollama")).not_to include(
          "gemma4", "qwen3.5", "nemotron-3-super", "nemotron-3-ultra",
          "nemotron-3-nano", "mistral-large-3", "gpt-oss"
        )
        expect(described_class.models("ollama")).not_to include(
          "qwen3-coder:480b-cloud", "gpt-oss:120b-cloud",
          "gpt-oss:20b-cloud", "deepseek-v3.1:671b-cloud"
        )
      end

      it "returns correct lite model mappings" do
        expect(described_class.lite_model("ollama", "glm-5.2")).to eq("glm-5.1")
        expect(described_class.lite_model("ollama", "kimi-k3")).to eq("kimi-k2.6")
        expect(described_class.lite_model("ollama", "deepseek-v4-pro")).to eq("deepseek-v4-flash")
        expect(described_class.lite_model("ollama", "gemini-3-flash-preview")).to eq("deepseek-v4-flash")
      end

      it "returns nil lite for models without lite pairing" do
        expect(described_class.lite_model("ollama", "glm-5.1")).to be_nil
        expect(described_class.lite_model("ollama", "minimax-m2.7")).to be_nil
        expect(described_class.lite_model("ollama", "minimax-m3")).to be_nil
        expect(described_class.models("ollama")).not_to include("minimax-m2.7")
      end

      it "enforces vision capabilities correctly" do
        # Vision-capable models
        expect(described_class.supports?("ollama", :vision, model_name: "kimi-k3")).to be true
        expect(described_class.supports?("ollama", :vision, model_name: "minimax-m3")).to be true
        # Text-only models
        expect(described_class.supports?("ollama", :vision, model_name: "glm-5.2")).to be false
        expect(described_class.supports?("ollama", :vision, model_name: "deepseek-v4-pro")).to be false
        expect(described_class.supports?("ollama", :vision, model_name: "deepseek-v4-flash")).to be false
        expect(described_class.supports?("ollama", :vision, model_name: "minimax-m2.7")).to be false
      end

      it "resolves provider by base_url" do
        expect(described_class.find_by_base_url("https://ollama.com")).to eq("ollama")
        expect(described_class.find_by_base_url("https://ollama.com/v1/chat/completions")).to eq("ollama")
      end

      it "has a website_url for API keys" do
        preset = described_class::PRESETS["ollama"]
        expect(preset["website_url"]).to eq("https://ollama.com/settings/keys")
      end

      it "has a default_ocr_model" do
        expect(described_class.default_ocr_model("ollama")).to eq("kimi-k2.7-code")
      end
    end

    context "conservative default (unknown or undeclared)" do
      it "returns true for an unknown provider_id" do
        # Custom base_urls map to nil provider_id; assume capability supported
        # rather than over-aggressively downgrading.
        expect(described_class.supports?("nope-provider", :vision)).to be true
      end

      it "returns true for a provider that does not declare the capability at all" do
        # anthropic preset has no capabilities block — default to true.
        expect(described_class.supports?("anthropic", :vision)).to be true
      end

      it "returns true for a brand new capability name the presets don't know" do
        expect(described_class.supports?("minimax", :some_future_capability)).to be true
      end
    end

    it "accepts capability name as String or Symbol" do
      expect(described_class.supports?("minimax", "vision")).to be false
      expect(described_class.supports?("minimax", :vision)).to be false
    end
  end

  describe ".resolve_provider" do
    it "prefers base_url when it matches a known preset" do
      expect(described_class.resolve_provider(
               base_url: "https://api.openclacky.com", api_key: nil
             )).to eq("openclacky")
    end

    it "returns the base_url match even when api_key belongs to a different family" do
      # base_url wins over api_key heuristic — users explicitly pointed there.
      expect(described_class.resolve_provider(
               base_url: "https://api.deepseek.com", api_key: "clacky-abc"
             )).to eq("deepseekv4")
    end

    it "falls back to clacky-* api_key prefix when base_url is unknown (local-debug proxy)" do
      expect(described_class.resolve_provider(
               base_url: "http://localhost:3100", api_key: "clacky-af2a576"
             )).to eq("openclacky")
    end

    it "treats localhost / 127.0.0.1 / 0.0.0.0 as openclacky regardless of api_key (local-proxy debug)" do
      expect(described_class.resolve_provider(
               base_url: "http://localhost:9999", api_key: "sk-generic"
             )).to eq("openclacky")
      expect(described_class.resolve_provider(
               base_url: "http://127.0.0.1:8080", api_key: nil
             )).to eq("openclacky")
      expect(described_class.resolve_provider(
               base_url: "http://0.0.0.0:3100/v1", api_key: ""
             )).to eq("openclacky")
    end

    it "returns nil when base_url is an unknown public host and api_key is not clacky-*" do
      expect(described_class.resolve_provider(
               base_url: "https://example.com/v1", api_key: "sk-generic"
             )).to be_nil
    end

    it "resolves openai by base_url" do
      expect(described_class.resolve_provider(
               base_url: "https://api.openai.com/v1", api_key: nil
             )).to eq("openai")
    end

    it "returns nil when both base_url and api_key are missing" do
      expect(described_class.resolve_provider(base_url: nil, api_key: nil)).to be_nil
    end
  end

  describe ".find_by_base_url with endpoint_variants" do
    # Regression guard for C-5563: providers that expose multiple regional
    # / billing-plan endpoints must be recognised regardless of which URL
    # the user configured, so capability checks (vision=false for GLM
    # text models, MiniMax text-only) fire correctly.

    context "GLM (Zhipu / Z.ai) four endpoints" do
      it "recognises mainland pay-as-you-go" do
        expect(described_class.find_by_base_url("https://open.bigmodel.cn/api/paas/v4"))
          .to eq("glm")
      end

      it "recognises mainland Coding Plan (subpath variant)" do
        # Distinct from paas/v4 — must not be matched as a prefix of the
        # canonical URL, and must be identified as glm via endpoint_variants.
        expect(described_class.find_by_base_url("https://open.bigmodel.cn/api/coding/paas/v4"))
          .to eq("glm")
      end

      it "recognises international pay-as-you-go (api.z.ai)" do
        expect(described_class.find_by_base_url("https://api.z.ai/api/paas/v4"))
          .to eq("glm")
      end

      it "recognises international Coding Plan (api.z.ai)" do
        expect(described_class.find_by_base_url("https://api.z.ai/api/coding/paas/v4"))
          .to eq("glm")
      end

      it "recognises endpoint subpaths under any variant" do
        expect(described_class.find_by_base_url("https://api.z.ai/api/coding/paas/v4/chat/completions"))
          .to eq("glm")
      end

      it "ensures capability detection fires for all four URLs + text model (C-5563 fix)" do
        [
          "https://open.bigmodel.cn/api/paas/v4",
          "https://open.bigmodel.cn/api/coding/paas/v4",
          "https://api.z.ai/api/paas/v4",
          "https://api.z.ai/api/coding/paas/v4"
        ].each do |url|
          id = described_class.find_by_base_url(url)
          # vision=false must be enforced for text-only GLM models regardless
          # of which endpoint the user picked; this is the whole point of
          # declaring endpoint_variants.
          expect(described_class.supports?(id, :vision, model_name: "glm-5.1"))
            .to be(false), "expected vision=false at #{url}"
          # vision model still reports true (per-model override).
          expect(described_class.supports?(id, :vision, model_name: "glm-5v-turbo"))
            .to be(true), "expected vision=true at #{url} for glm-5v-turbo"
        end
      end
    end

    context "MiMo (Xiaomi) two billing endpoints" do
      # The Token Plan subscription endpoint (token-plan-cn.xiaomimimo.com) is a
      # distinct domain from the pay-as-you-go API (api.xiaomimimo.com) but
      # serves the same chat lineup, so both must resolve to "mimo" — otherwise
      # Token Plan users hit "unknown provider" and the vision=true default
      # leaks images into the text-only legacy mimo-v2.5-pro.
      it "uses V2.6 Pro by default and lists the V2.6 models first" do
        preset = described_class::PRESETS.fetch("mimo")
        expect(described_class.default_model("mimo")).to eq("mimo-v2.6-pro")
        expect(preset["models"].first(2)).to eq(["mimo-v2.6-pro", "mimo-v2.6-flash"])
        expect(described_class.default_ocr_model("mimo")).to eq("mimo-v2.6-flash")
      end

      it "recognises pay-as-you-go and Token Plan endpoints" do
        %w[
          https://api.xiaomimimo.com/v1
          https://token-plan-cn.xiaomimimo.com/v1
        ].each do |url|
          expect(described_class.find_by_base_url(url)).to eq("mimo")
        end
      end

      it "recognises endpoint subpaths" do
        expect(described_class.find_by_base_url("https://token-plan-cn.xiaomimimo.com/v1/chat/completions"))
          .to eq("mimo")
      end

      it "enforces vision matrix across both endpoints" do
        %w[
          https://api.xiaomimimo.com/v1
          https://token-plan-cn.xiaomimimo.com/v1
        ].each do |url|
          id = described_class.find_by_base_url(url)
          expect(described_class.supports?(id, :vision, model_name: "mimo-v2.6-pro"))
            .to be(true), "expected vision=true at #{url} for mimo-v2.6-pro"
          expect(described_class.supports?(id, :vision, model_name: "mimo-v2.6-flash"))
            .to be(true), "expected vision=true at #{url} for mimo-v2.6-flash"
          expect(described_class.supports?(id, :vision, model_name: "mimo-v2.5-pro"))
            .to be(false), "expected vision=false at #{url} for mimo-v2.5-pro"
          expect(described_class.supports?(id, :vision, model_name: "mimo-v2.5"))
            .to be(true), "expected vision=true at #{url} for mimo-v2.5"
        end
      end
    end

    context "GLM default model and lineup" do
      it "resolves default model to glm-5.4" do
        expect(described_class.default_model("glm")).to eq("glm-5.4")
      end

      it "lists only the current GLM 5.2, 5.3 and 5.4 lineup" do
        expect(described_class.models("glm")).to eq(
          ["glm-5.4", "glm-5.3", "glm-5.3-flashx", "glm-5.3-flash", "glm-5.2"]
        )
        expect(described_class.default_ocr_model("glm")).to eq("glm-5.3-flash")
      end
    end

    context "Volcengine Ark (Doubao) three endpoints" do
      # Regression guard: Ark base_urls (Pay-as-you-go / Coding Plan / Agent
      # Plan) must resolve to the volcengine-ark preset so text-only models
      # (glm-5.2, DeepSeek-V4) report vision=false and route through OCR
      # instead of being inlined into a model that rejects image input.
      it "recognises all three endpoints" do
        %w[
          https://ark.cn-beijing.volces.com/api/v3
          https://ark.cn-beijing.volces.com/api/coding/v3
          https://ark.cn-beijing.volces.com/api/plan/v3
        ].each do |url|
          expect(described_class.find_by_base_url(url)).to eq("volcengine-ark")
        end
      end

      it "recognises endpoint subpaths" do
        expect(described_class.find_by_base_url("https://ark.cn-beijing.volces.com/api/coding/v3/chat/completions"))
          .to eq("volcengine-ark")
      end

      it "lists the refreshed Ark lineup" do
        models = described_class.models("volcengine-ark")
        expect(models).to include(
          "kimi-k3", "kimi-k3.1-pro", "glm-5.3-flash", "doubao-seed-2.0-mini",
          "doubao-seed-2.1-lite", "deepseek-v4.1-flash", "deepseek-v4.1-flash-economy"
        )
        expect(models).not_to include("doubao-seed-2.0-lite")
        # Subscription-only preview with no per-token price.
        expect(models).not_to include("kimi-k2.8-preview")
        expect(models).not_to include("kimi-k2.6", "minimax-m2.7")
      end

      it "enforces vision matrix across all endpoints" do
        %w[
          https://ark.cn-beijing.volces.com/api/v3
          https://ark.cn-beijing.volces.com/api/coding/v3
          https://ark.cn-beijing.volces.com/api/plan/v3
        ].each do |url|
          id = described_class.find_by_base_url(url)
          expect(described_class.supports?(id, :vision, model_name: "glm-5.3"))
            .to be(false), "expected vision=false at #{url} for glm-5.3"
          expect(described_class.supports?(id, :vision, model_name: "glm-5.2"))
            .to be(false), "expected vision=false at #{url} for glm-5.2"
          expect(described_class.supports?(id, :vision, model_name: "deepseek-v4-pro"))
            .to be(false), "expected vision=false at #{url} for deepseek-v4-pro"
          expect(described_class.supports?(id, :vision, model_name: "doubao-seed-2.1-pro"))
            .to be(true), "expected vision=true at #{url} for doubao-seed-2.1-pro"
          expect(described_class.supports?(id, :vision, model_name: "kimi-k2.7-code"))
            .to be(true), "expected vision=true at #{url} for kimi-k2.7-code"
          expect(described_class.supports?(id, :vision, model_name: "glm-5.3-flash"))
            .to be(true), "expected vision=true at #{url} for glm-5.3-flash"
          expect(described_class.supports?(id, :vision, model_name: "glm-5.4"))
            .to be(true), "expected vision=true at #{url} for glm-5.4"
          %w[doubao-seed-2.1-lite deepseek-v4.1-flash deepseek-v4.1-flash-economy kimi-k3.1-pro].each do |m|
            expect(described_class.supports?(id, :vision, model_name: m))
              .to be(true), "expected vision=true at #{url} for #{m}"
          end
        end
      end

      it "resolves default model and OCR model" do
        expect(described_class.default_model("volcengine-ark")).to eq("doubao-seed-2.1-pro")
        expect(described_class::PRESETS["volcengine-ark"]["default_ocr_model"]).to eq("doubao-seed-2.1-lite")
      end

      describe ".resolve_api_model" do
        let(:base) { "https://ark.cn-beijing.volces.com" }

        it "swaps display names for versioned ids on the pay-as-you-go endpoint" do
          {
            "doubao-seed-2.0-lite"  => "doubao-seed-2-0-lite-260428",
            "doubao-seed-2.1-lite"  => "doubao-seed-2-1-lite-260915",
            "doubao-seed-2.0-mini"  => "doubao-seed-2-0-mini-260428",
            "deepseek-v4.1-flash"   => "deepseek-v4-1-flash-261017",
            "deepseek-v4.1-flash-economy" => "deepseek-v4-1-flash-economy-261017",
            "kimi-k3.1-pro"         => "kimi-k3-1-pro-261024",
            "doubao-seed-2.1-pro"   => "doubao-seed-2-1-pro-260628",
            "doubao-seed-2.1-turbo" => "doubao-seed-2-1-turbo-260628",
            "glm-5.2"               => "glm-5-2-260617",
            "deepseek-v4-pro"       => "deepseek-v4-pro-260425",
            "deepseek-v4-flash"     => "deepseek-v4-flash-260425"
          }.each do |display, real|
            expect(described_class.resolve_api_model(base_url: "#{base}/api/v3", model: display))
              .to eq(real), "expected #{display} -> #{real} on payg"
          end
        end

        it "keeps display names unchanged on Coding and Agent Plan endpoints" do
          ["#{base}/api/coding/v3", "#{base}/api/plan/v3"].each do |url|
            expect(described_class.resolve_api_model(base_url: url, model: "doubao-seed-2.1-pro"))
              .to eq("doubao-seed-2.1-pro")
            expect(described_class.resolve_api_model(base_url: url, model: "glm-5.2"))
              .to eq("glm-5.2")
          end
        end

        it "leaves models without an alias unchanged on payg" do
          # glm-5.3 has no payg alias yet (Ark pay-as-you-go has not listed it);
          # it stays a display-name pass-through until a versioned id is known.
          %w[
            doubao-seed-evolving
            kimi-k2.7-code
            kimi-k2.8-preview
            kimi-k3
            minimax-m3
            glm-5.3
            glm-5.3-flash
          ].each do |m|
            expect(described_class.resolve_api_model(base_url: "#{base}/api/v3", model: m)).to eq(m)
          end
        end

        it "normalises a trailing slash on the endpoint url" do
          expect(described_class.resolve_api_model(base_url: "#{base}/api/v3/", model: "doubao-seed-2.1-turbo"))
            .to eq("doubao-seed-2-1-turbo-260628")
        end

        it "leaves models unchanged for unrelated providers" do
          expect(described_class.resolve_api_model(base_url: "https://api.openai.com/v1", model: "doubao-seed-2.1-pro"))
            .to eq("doubao-seed-2.1-pro")
        end

        it "applies a flat alias map regardless of endpoint" do
          ["https://api.deepseek.com", "https://api.deepseek.com/anthropic"].each do |url|
            expect(described_class.resolve_api_model(base_url: url, model: "deepseek-v4.1-flash"))
              .to eq("deepseek-flash")
          end
        end

        it "passes the legacy upstream id through untouched" do
          expect(described_class.resolve_api_model(base_url: "https://api.deepseek.com", model: "deepseek-flash"))
            .to eq("deepseek-flash")
        end

        it "lists the DeepSeek V4.1 Flash generation name in the picker" do
          models = described_class.models("deepseekv4")
          expect(models).to include("deepseek-v4.1-flash")
          expect(models).not_to include("deepseek-flash")
          expect(described_class.lite_model("deepseekv4")).to eq("deepseek-v4.1-flash")
        end
      end
    end

    context "MiniMax regional endpoints" do
      it "recognises mainland China endpoint (.com)" do
        expect(described_class.find_by_base_url("https://api.minimaxi.com/v1"))
          .to eq("minimax")
      end

      it "recognises international endpoint (.io)" do
        expect(described_class.find_by_base_url("https://api.minimax.io/v1"))
          .to eq("minimax")
      end

      it "enforces vision=false on every regional endpoint" do
        [
          "https://api.minimaxi.com/v1",
          "https://api.minimax.io/v1"
        ].each do |url|
          expect(described_class.supports?(described_class.find_by_base_url(url), :vision))
            .to be(false), "expected vision=false at #{url}"
        end
      end

      it "lists the current lineup with M3.1-Flash as default and vision on the multimodal models" do
        preset = described_class::PRESETS["minimax"]
        expect(preset["models"]).to eq(["MiniMax-M3.1-Flash", "MiniMax-M4", "MiniMax-M3"])
        expect(preset["default_model"]).to eq("MiniMax-M3.1-Flash")
        expect(described_class.supports?("minimax", :vision, model_name: "MiniMax-M4")).to be true
        expect(described_class.supports?("minimax", :vision, model_name: "MiniMax-M3.1-Flash"))
          .to be(true)
        expect(described_class.supports?("minimax", :vision, model_name: "MiniMax-M3"))
          .to be(true)
        expect(described_class.supports?("minimax", :vision, model_name: "MiniMax-M2.7"))
          .to be(false)
        expect(described_class.default_ocr_model("minimax")).to eq("MiniMax-M3.1-Flash")
      end

      it "recognises the subscription endpoint and its protocol" do
        expect(described_class.find_by_base_url("https://api.minimaxi.com/anthropic")).to eq("minimax")
        expect(described_class.oauth_config_for_base_url("https://api.minimaxi.com/anthropic")["api"])
          .to eq("anthropic-messages")
        expect(described_class.oauth_config_for_base_url("https://api.minimaxi.com/v1")).to be_nil
      end

      it "routes OAuth rows to anthropic-messages while PAYG rows stay on openai-completions" do
        expect(described_class.api_type_for_model("minimax", "MiniMax-M4",
                                                  base_url: "https://api.minimaxi.com/anthropic"))
          .to eq("anthropic-messages")
        expect(described_class.api_type_for_model("minimax", "MiniMax-M4",
                                                  base_url: "https://api.minimaxi.com/v1"))
          .to eq("openai-completions")
        expect(described_class.api_type_for_model("minimax", "MiniMax-M4"))
          .to eq("openai-completions")
      end
    end

    context "Kimi (Moonshot) two regional endpoints" do
      it "does not offer the retired kimi-k2.5 model" do
        expect(described_class.models("kimi")).to eq(
          ["kimi-k3.1-pro", "kimi-k3.1-pro-highspeed", "kimi-k3", "kimi-k2.7-code", "kimi-k2.7-code-highspeed", "kimi-k2.6"]
        )
      end

      it "defaults to kimi-k3.1-pro" do
        expect(described_class.default_model("kimi")).to eq("kimi-k3.1-pro")
      end

      it "recognises mainland (.cn)" do
        expect(described_class.find_by_base_url("https://api.moonshot.cn/v1"))
          .to eq("kimi")
      end

      it "recognises international (.ai)" do
        expect(described_class.find_by_base_url("https://api.moonshot.ai/v1"))
          .to eq("kimi")
      end

      it "keeps vision=true on both endpoints" do
        # Unlike GLM/MiniMax, Kimi's current models support vision — so the
        # whole point of declaring variants here is purely to let capability
        # detection (fallback chains, provider-specific behaviours) wire up
        # correctly, not to force vision=false.
        ["https://api.moonshot.cn/v1", "https://api.moonshot.ai/v1"].each do |url|
          expect(described_class.supports?(described_class.find_by_base_url(url), :vision))
            .to be(true), "expected vision=true at #{url}"
        end
      end
    end

    context "Anthropic current model lineup" do
      it "includes the Claude 5 family without changing the default" do
        expect(described_class.models("anthropic")).to include(
          "claude-sonnet-5", "claude-opus-5", "claude-fable-5", "claude-fable-5-1", "claude-fable-5-2"
        )
        expect(described_class.default_model("anthropic")).to eq("claude-sonnet-4-6")
      end
    end

    context "Kimi Code subscription endpoint — second endpoint of the PAYG preset" do
      # The subscription endpoint is declared in the "kimi" preset's oauth
      # block rather than as its own preset: same vendor, and a saved row must
      # still resolve to a single provider card. What differs is the base URL,
      # the model alias and the transport — these tests guard that the routing
      # discriminates on those.
      it "maps the canonical /coding base URL back to the kimi preset" do
        expect(described_class.find_by_base_url("https://api.kimi.com/coding"))
          .to eq("kimi")
      end

      it "maps the OpenAI-compat /coding/v1 sub-path to the same preset" do
        # find_by_base_url uses prefix matching, so the OpenAI-compat URL
        # documented for Roo Code et al. resolves to the same preset.
        expect(described_class.find_by_base_url("https://api.kimi.com/coding/v1"))
          .to eq("kimi")
      end

      it "routes the subscription alias to anthropic-messages" do
        expect(described_class.api_type_for_model("kimi", "kimi-for-coding"))
          .to eq("anthropic-messages")
      end

      it "keeps PAYG aliases on openai-completions" do
        expect(described_class.api_type_for_model("kimi", "kimi-k3"))
          .to eq("openai-completions")
      end

      it "keeps the subscription model list on the oauth block" do
        oauth = described_class.oauth_config("kimi")

        expect(oauth["models"]).to eq(["kimi-for-coding"])
        expect(oauth["default_model"]).to eq("kimi-for-coding")
        expect(oauth["base_url"]).to eq("https://api.kimi.com/coding")
      end

      it "resolves the subscription endpoint to its oauth config" do
        expect(described_class.oauth_config_for_base_url("https://api.kimi.com/coding")["api"])
          .to eq("anthropic-messages")
        expect(described_class.oauth_config_for_base_url("https://api.moonshot.cn/v1")).to be_nil
        expect(described_class.oauth_config_for_base_url(nil)).to be_nil
      end

      it "supports vision (K2.6 backend handles image input)" do
        expect(described_class.supports?("kimi", :vision)).to be(true)
      end
    end

    it "returns nil for an unknown URL unrelated to any preset or variant" do
      expect(described_class.find_by_base_url("https://api.unknown-provider.example/v1"))
        .to be_nil
    end

    it "still recognises the canonical base_url when endpoint_variants is absent" do
      # Anthropic has no endpoint_variants — should behave exactly as before.
      expect(described_class.find_by_base_url("https://api.anthropic.com"))
        .to eq("anthropic")
    end
  end

  describe ".api_type_for_model" do
    it "returns the provider-level api when no overrides are defined" do
      # openai preset has no model_api_overrides → always returns "openai-completions"
      expect(described_class.api_type_for_model("openai", "gpt-5.5"))
        .to eq("openai-completions")
    end

    it "returns nil for an unknown provider" do
      expect(described_class.api_type_for_model("no-such-provider", "anything")).to be_nil
    end

    it "routes OpenRouter anthropic/* models to anthropic-messages" do
      # This is the core fix: native Anthropic endpoint preserves cache_control
      # byte-for-byte, avoiding ~10% prompt-cache misses through the OpenAI shim.
      expect(described_class.api_type_for_model("openrouter", "anthropic/claude-sonnet-4-6"))
        .to eq("anthropic-messages")
      expect(described_class.api_type_for_model("openrouter", "anthropic/claude-opus-4-7"))
        .to eq("anthropic-messages")
    end

    it "also matches bare claude-* aliases on OpenRouter" do
      expect(described_class.api_type_for_model("openrouter", "claude-sonnet-4-6"))
        .to eq("anthropic-messages")
      expect(described_class.api_type_for_model("openrouter", "claude-3.5-haiku"))
        .to eq("anthropic-messages")
    end

    it "keeps non-Claude OpenRouter models on the OpenAI shim" do
      # Gemini, GPT, DeepSeek etc. are best served through /chat/completions.
      expect(described_class.api_type_for_model("openrouter", "google/gemini-3-pro"))
        .to eq("openai-responses")
      expect(described_class.api_type_for_model("openrouter", "openai/gpt-5.5"))
        .to eq("openai-responses")
      expect(described_class.api_type_for_model("openrouter", "openai/gpt-5.6-luna"))
        .to eq("openai-responses")
      expect(described_class.api_type_for_model("openrouter", "deepseek/deepseek-v4-pro"))
        .to eq("openai-responses")
    end
    it "tolerates a nil model_name by returning the provider default" do
      expect(described_class.api_type_for_model("openrouter", nil)).to eq("openai-responses")
    end

    context "with a user_override" do
      it "returns the explicit override regardless of preset resolution" do
        expect(described_class.api_type_for_model("openrouter", "anthropic/claude-sonnet-4-6",
                                                  user_override: "openai-completions"))
          .to eq("openai-completions")
      end

      it "can force anthropic-messages on a provider that defaults to completions" do
        expect(described_class.api_type_for_model("openrouter", "deepseek/deepseek-v4-pro",
                                                  user_override: "anthropic-messages"))
          .to eq("anthropic-messages")
      end

      it "treats nil and empty-string overrides as absent (auto)" do
        expect(described_class.api_type_for_model("openrouter", "anthropic/claude-sonnet-4-6",
                                                  user_override: nil))
          .to eq("anthropic-messages")
        expect(described_class.api_type_for_model("openrouter", "anthropic/claude-sonnet-4-6",
                                                  user_override: ""))
          .to eq("anthropic-messages")
      end

      it "still returns the override for unknown providers" do
        expect(described_class.api_type_for_model("no-such-provider", "anything",
                                                  user_override: "anthropic-messages"))
          .to eq("anthropic-messages")
      end
    end
  end

  describe ".default_ocr_model" do
    it "picks the declared OpenRouter OCR model" do
      # default_ocr_model only honours a declared model that is also in the
      # picker, so this guards the membership of the Gemini entry.
      expect(described_class.default_ocr_model("openrouter")).to eq("google/gemini-3.8-flash")
      expect(described_class.ocr_models("openrouter")).to include("google/gemini-3.8-flash")
    end
  end

  describe ".video_models" do
    it "offers the OpenRouter families alongside Omni and Veo" do
      expect(described_class.video_models("openclacky")).to eq([
        "or-gemini-omni-flash",
        "or-seedance-2-6",
        "or-seedance-2-5",
        "or-seedance-2-5-flash",
        "or-wan-3-0",
        "or-veo-3-1",
        "or-veo-3-1-fast",
        "or-veo-3-1-lite"
      ])
    end

    it "labels the OpenRouter aliases" do
      aliases = described_class.video_model_aliases("openclacky")
      expect(aliases["or-seedance-2-6"]).to eq("Seedance 2.6")
      expect(aliases["or-seedance-2-5"]).to eq("Seedance 2.5")
      expect(aliases["or-seedance-2-5-flash"]).to eq("Seedance 2.5 Flash")
      expect(aliases["or-wan-3-0"]).to eq("Wan 3.0")
    end
  end

  describe ".image_models" do
    it "offers one model per quality and price tier" do
      expect(described_class.image_models("openclacky")).to eq([
        "or-gemini-nano-banana-3",
        "or-gemini-nano-banana-2-1",
        "or-gemini-3-pro-image",
        "or-gemini-3-1-flash-lite-image",
        "or-gpt-image-2-6",
        "or-gpt-image-2-6-flare",
        "or-seedream-5-5",
        "or-seedream-5-0-flash"
      ])
    end

    it "drops retired models from both the list and the display names" do
      retired = %w[
        or-gemini-3-1-flash-image
        or-gpt-image-2-5
        or-gpt-image-2-5-flare
        or-gpt-image-2
      ]
      expect(described_class.image_models("openclacky") & retired).to be_empty
      expect(described_class.image_model_aliases("openclacky").keys & retired).to be_empty
    end
  end

  describe ".anthropic_format_for_model?" do
    it "is true for OpenRouter Claude models" do
      expect(described_class.anthropic_format_for_model?("openrouter", "anthropic/claude-opus-4-7"))
        .to be true
    end

    it "is false for OpenRouter non-Claude models" do
      expect(described_class.anthropic_format_for_model?("openrouter", "google/gemini-3-pro"))
        .to be false
    end

    it "is false for providers without an anthropic-messages override" do
      expect(described_class.anthropic_format_for_model?("openai", "gpt-5.5")).to be false
    end

    it "is false for unknown providers" do
      expect(described_class.anthropic_format_for_model?("ghost-provider", "any-model")).to be false
    end
  end

  describe ".max_output_for" do
    it "returns 65_536 for GLM models" do
      expect(described_class.max_output_for("glm-5.2")).to eq(65_536)
      expect(described_class.max_output_for("glm-5.1")).to eq(65_536)
    end

    it "returns 65_536 for Kimi K3 models" do
      expect(described_class.max_output_for("kimi-k3")).to eq(65_536)
      expect(described_class.max_output_for("kimi-k3.1-pro")).to eq(65_536)
      expect(described_class.max_output_for("kimi-k3.1-pro-highspeed")).to eq(65_536)
    end

    it "returns 65_536 for MiniMax M2.7 models" do
      # The upstream ceiling is 196_608, but the BYOK id gets the same 64K cap.
      expect(described_class.max_output_for("MiniMax-M2.7")).to eq(65_536)
    end

    it "returns nil for Kimi K2-series (falls back to global default)" do
      expect(described_class.max_output_for("kimi-k2.6")).to be_nil
    end

    it "returns 65_536 for MiMo-V2.5-Pro" do
      expect(described_class.max_output_for("mimo-v2.5-pro")).to eq(65_536)
    end

    it "returns 65_536 for MiMo-V2.6 chat models" do
      expect(described_class.max_output_for("mimo-v2.6-pro")).to eq(65_536)
      expect(described_class.max_output_for("mimo-v2.6-flash")).to eq(65_536)
    end

    it "returns 65_536 for Gemini models" do
      expect(described_class.max_output_for("or-gemini-4-argon")).to eq(65_536)
      expect(described_class.max_output_for("or-gemini-3-6-flash")).to eq(65_536)
      expect(described_class.max_output_for("or-gemini-3-5-flash")).to eq(65_536)
      expect(described_class.max_output_for("or-gemini-3-1-pro")).to eq(65_536)
    end

    it "returns 32_768 for MiMo-V2.5 (non-pro)" do
      expect(described_class.max_output_for("mimo-v2.5")).to eq(32_768)
    end

    it "returns nil for models without a declared limit" do
      expect(described_class.max_output_for("gpt-5.5")).to be_nil
      expect(described_class.max_output_for("claude-opus-4-7")).to be_nil
    end

    it "returns nil for nil or empty model name" do
      expect(described_class.max_output_for(nil)).to be_nil
      expect(described_class.max_output_for("")).to be_nil
    end
  end

  describe ".oauth?" do
    it "is true for providers that ship a device-code login" do
      expect(described_class.oauth?("kimi")).to be(true)
      expect(described_class.oauth?("minimax")).to be(true)
    end

    it "is false for API-key providers" do
      expect(described_class.oauth?("anthropic")).to be(false)
      expect(described_class.oauth?("openai")).to be(false)
    end

    it "is false for unknown or nil ids" do
      expect(described_class.oauth?("nope")).to be(false)
      expect(described_class.oauth?(nil)).to be(false)
    end
  end

  describe ".oauth_config" do
    it "returns the device-code block for a subscription provider" do
      config = described_class.oauth_config("kimi")

      expect(config["flow"]).to eq("device_code")
      expect(config["client_id"]).not_to be_empty
      expect(config["storage"]).to eq("kimi-code")
      expect(config["subscription_probe"]).to include("/me")
      expect(config["subscription_inactive"]).to eq("user_level_name" => ["Free"])
      expect(config["plan_url"]).to eq("https://www.kimi.com/membership/pricing")
    end

    it "returns the MiniMax device-code dialect" do
      config = described_class.oauth_config("minimax")

      expect(config["flow"]).to eq("device_code")
      expect(config["auth_host"]).to eq("https://account.minimaxi.com")
      expect(config["device_authorization_path"]).to eq("/oauth2/device/code")
      expect(config["token_path"]).to eq("/oauth2/token")
      expect(config["pkce"]).to be(true)
      expect(config["poll_code_field"]).to eq("user_code")
      expect(config["interval_ms"]).to be(true)
      expect(config["storage"]).to eq("minimax-token-plan")
      expect(config["base_url"]).to eq("https://api.minimaxi.com/anthropic")
      expect(config["api"]).to eq("anthropic-messages")
      expect(config["subscription_probe"]).to be_nil
    end

    it "returns nil for providers without a login block" do
      expect(described_class.oauth_config("anthropic")).to be_nil
    end

    it "lets the environment override the auth host" do
      stub_const("ENV", ENV.to_h.merge("KIMI_CODE_OAUTH_HOST" => "https://auth.staging.example.com"))
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("KIMI_CODE_OAUTH_HOST").and_return("https://auth.staging.example.com")
      allow(ENV).to receive(:[]).with("KIMI_OAUTH_HOST").and_return(nil)

      expect(described_class.oauth_config("kimi")["auth_host"]).to eq("https://auth.staging.example.com")
    end

    it "does not mutate the frozen preset" do
      described_class.oauth_config("kimi")["client_id"] = "tampered"

      expect(described_class::PRESETS["kimi"]["oauth"]["client_id"]).not_to eq("tampered")
    end
  end

  describe "video capability (opt-in)" do
    it "enables video only for models that declare it" do
      expect(described_class.supports?("openclacky", :video, model_name: "oc-gpt-6.3-astra")).to be true
      expect(described_class.supports?("openclacky", :video, model_name: "or-gemini-3-8-flash")).to be true
      expect(described_class.supports?("openclacky", :video, model_name: "or-gemini-3-1-pro")).to be true
    end

    it "stays false for models and providers that never declare video" do
      expect(described_class.supports?("openclacky", :video, model_name: "oc-kimi-k3")).to be false
      expect(described_class.supports?("openclacky", :video)).to be false
      expect(described_class.supports?("openai", :video, model_name: "gpt-5")).to be false
      expect(described_class.supports?("nope", :video)).to be false
    end

    it "keeps non opt-in capabilities defaulting to true" do
      expect(described_class.supports?("openclacky", :audio)).to be true
      expect(described_class.supports?("nope", :vision)).to be true
    end

    it "reports the transport for models that read video" do
      expect(described_class.video_protocol("openclacky", model_name: "oc-gpt-6.3-astra")).to eq("responses")
      expect(described_class.video_protocol("openclacky", model_name: "or-gemini-3-8-flash")).to eq("chat")
      expect(described_class.video_protocol("openclacky", model_name: "oc-kimi-k3")).to be_nil
      expect(described_class.video_protocol("nope")).to be_nil
    end
  end
end
