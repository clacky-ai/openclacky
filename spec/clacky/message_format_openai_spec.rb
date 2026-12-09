# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::MessageFormat::OpenAI do
  describe ".build_request_body" do
    let(:model) { "deepseek-v4-pro" }
    let(:tools) { [] }
    let(:max_tokens) { 1024 }

    it "passes through plain text messages unchanged" do
      messages = [
        { role: "user", content: "Hello" },
        { role: "assistant", content: "Hi there!" }
      ]

      body = described_class.build_request_body(messages, model, tools, max_tokens, false)
      expect(body[:messages]).to eq(messages)
    end

    it "passes through text-only content arrays unchanged" do
      messages = [
        { role: "user", content: [{ type: "text", text: "Hello" }] }
      ]

      body = described_class.build_request_body(messages, model, tools, max_tokens, false)
      expect(body[:messages]).to eq(messages)
    end

    it "keeps image_url blocks when vision_supported is true (default)" do
      messages = [
        { role: "user", content: [
          { type: "text", text: "Look at this:" },
          { type: "image_url", image_url: { url: "data:image/png;base64,abc123" } }
        ] }
      ]

      body = described_class.build_request_body(messages, model, tools, max_tokens, false)
      expect(body[:messages].first[:content].length).to eq(2)
      expect(body[:messages].first[:content][1][:type]).to eq("image_url")
    end

    it "converts image_url blocks to text placeholders when vision_supported is false" do
      messages = [
        { role: "user", content: [
          { type: "text", text: "Look at this:" },
          { type: "image_url", image_url: { url: "data:image/png;base64,abc123" } }
        ] }
      ]

      body = described_class.build_request_body(
        messages, model, tools, max_tokens, false,
        vision_supported: false
      )
      result_content = body[:messages].first[:content]
      # Both blocks remain: the original text + image_url replaced with text placeholder
      expect(result_content.length).to eq(2)
      expect(result_content[0][:type]).to eq("text")
      expect(result_content[0][:text]).to eq("Look at this:")
      expect(result_content[1][:type]).to eq("text")
      expect(result_content[1][:text]).to include("Image content removed")
    end

    it "replaces a sole image_url block with a placeholder text when vision_supported is false" do
      messages = [
        { role: "user", content: [
          { type: "image_url", image_url: { url: "data:image/png;base64,abc123" } }
        ] }
      ]

      body = described_class.build_request_body(
        messages, model, tools, max_tokens, false,
        vision_supported: false
      )
      result_content = body[:messages].first[:content]
      expect(result_content.length).to eq(1)
      expect(result_content.first[:type]).to eq("text")
      expect(result_content.first[:text]).to include("Image content removed")
    end

    it "drops empty text blocks during conversion" do
      messages = [
        { role: "user", content: [
          { type: "text", text: "" },
          { type: "text", text: "Valid text" }
        ] }
      ]

      body = described_class.build_request_body(messages, model, tools, max_tokens, false)
      result_content = body[:messages].first[:content]
      expect(result_content.length).to eq(1)
      expect(result_content.first[:text]).to eq("Valid text")
    end

    it "preserves cache_control on text blocks" do
      messages = [
        { role: "user", content: [
          { type: "text", text: "Cached text", cache_control: { type: "ephemeral" } }
        ] }
      ]

      body = described_class.build_request_body(messages, model, tools, max_tokens, false)
      result_content = body[:messages].first[:content]
      expect(result_content.first[:cache_control]).to eq({ type: "ephemeral" })
    end

    it "handles messages with String content (no conversion needed)" do
      messages = [
        { role: "user", content: "Plain string content" },
        { role: "assistant", content: "Another string" }
      ]

      body = described_class.build_request_body(
        messages, model, tools, max_tokens, false,
        vision_supported: false
      )
      expect(body[:messages].first[:content]).to eq("Plain string content")
      expect(body[:messages].last[:content]).to eq("Another string")
    end

    it "preserves non-content message fields" do
      messages = [
        { role: "user", content: "Hello", task_id: 5, system_injected: true }
      ]

      body = described_class.build_request_body(messages, model, tools, max_tokens, false)
      expect(body[:messages].first[:task_id]).to eq(5)
      expect(body[:messages].first[:system_injected]).to eq(true)
    end

    it "handles mixed content with multiple image_url blocks when vision_supported is false" do
      messages = [
        { role: "user", content: [
          { type: "image_url", image_url: { url: "data:image/png;base64,img1" } },
          { type: "text", text: "Between images" },
          { type: "image_url", image_url: { url: "data:image/png;base64,img2" } }
        ] }
      ]

      body = described_class.build_request_body(
        messages, model, tools, max_tokens, false,
        vision_supported: false
      )
      result_content = body[:messages].first[:content]
      # All 3 blocks remain, but image_url blocks become text placeholders
      expect(result_content.length).to eq(3)
      expect(result_content[0][:text]).to include("Image content removed")
      expect(result_content[1][:text]).to eq("Between images")
      expect(result_content[2][:text]).to include("Image content removed")
    end

    context "Gemini 3 thought-signature continuation guard" do
      let(:model) { "or-gemini-3-8-flash" }
      let(:unsigned_calls) do
        [{ id: "call_01", type: "function", name: "terminal", arguments: "{\"command\":\"ls\"}" }]
      end

      let(:messages) do
        [
          { role: "user", content: "check config" },
          { role: "assistant", content: "", tool_calls: unsigned_calls },
          { role: "tool", tool_call_id: "call_01", content: "{\"output\":\"done\"}" }
        ]
      end

      it "appends a user turn after unsigned tool results for Gemini 3" do
        body = described_class.build_request_body(messages, model, tools, max_tokens, false)
        expect(body[:messages].length).to eq(4)
        expect(body[:messages].last[:role]).to eq("user")
        expect(body[:messages].last[:content]).to eq("Continue with the tool results above.")
      end

      it "does not mutate the input messages array" do
        described_class.build_request_body(messages, model, tools, max_tokens, false)
        expect(messages.length).to eq(3)
      end

      it "does not append when all tool_calls carry a thought_signature" do
        signed = unsigned_calls.map do |tc|
          tc.merge(extra_content: { google: { thought_signature: "AY89a1/KMWOq" } })
        end
        msgs = [
          { role: "user", content: "check config" },
          { role: "assistant", content: "", tool_calls: signed },
          { role: "tool", tool_call_id: "call_01", content: "{\"output\":\"done\"}" }
        ]

        body = described_class.build_request_body(msgs, model, tools, max_tokens, false)
        expect(body[:messages].length).to eq(3)
      end

      it "does not append when the request does not end with tool results" do
        msgs = messages + [{ role: "user", content: "and now?" }]

        body = described_class.build_request_body(msgs, model, tools, max_tokens, false)
        expect(body[:messages].length).to eq(4)
        expect(body[:messages].last[:content]).to eq("and now?")
      end

      it "does not append for non-Gemini-3 models" do
        body = described_class.build_request_body(messages, "deepseek-v4-pro", tools, max_tokens, false)
        expect(body[:messages].length).to eq(3)
      end

      it "treats an empty-string signature as missing" do
        blank = unsigned_calls.map do |tc|
          tc.merge(extra_content: { google: { thought_signature: "" } })
        end
        msgs = [
          { role: "user", content: "check config" },
          { role: "assistant", content: "", tool_calls: blank },
          { role: "tool", tool_call_id: "call_01", content: "{\"output\":\"done\"}" }
        ]

        body = described_class.build_request_body(msgs, model, tools, max_tokens, false)
        expect(body[:messages].length).to eq(4)
      end
    end
  end

  describe ".build_request_body reasoning_effort mapping" do
    let(:messages) { [{ role: "user", content: "Hi" }] }
    let(:tools) { [] }
    let(:max_tokens) { 1024 }

    context "for GLM models" do
      let(:model) { "glm-5.2" }

      it "maps 'high' to thinking enabled + reasoning_effort high" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "high"
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body[:reasoning_effort]).to eq("high")
      end

      it "maps 'max' to thinking enabled + reasoning_effort max" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "max"
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body[:reasoning_effort]).to eq("max")
      end

      it "collapses 'medium' to thinking enabled + reasoning_effort high" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "medium"
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body[:reasoning_effort]).to eq("high")
      end

      it "maps 'off' to thinking disabled without reasoning_effort" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:thinking]).to eq({ type: "disabled" })
        expect(body).not_to have_key(:reasoning_effort)
      end

      it "adds no thinking or reasoning_effort when reasoning_effort is nil" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: nil
        )
        expect(body).not_to have_key(:thinking)
        expect(body).not_to have_key(:reasoning_effort)
      end
    end

    context "for GLM-5.3 models" do
      let(:model) { "glm-5.3" }

      it "maps 'off' to thinking enabled + effort low (thinking cannot be disabled)" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body[:reasoning_effort]).to eq("low")
      end

      it "keeps 'low' as native low (unlike GLM-5.2 which collapses to high)" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "low"
        )
        expect(body[:reasoning_effort]).to eq("low")
      end

      it "maps 'medium' to low" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "medium"
        )
        expect(body[:reasoning_effort]).to eq("low")
      end

      it "maps 'max' to max" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "max"
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body[:reasoning_effort]).to eq("max")
      end

      it "sends thinking enabled without effort when reasoning_effort is nil" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: nil
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body).not_to have_key(:reasoning_effort)
      end

      it "matches Ark-style ids like glm-5-3-260817" do
        body = described_class.build_request_body(
          messages, "glm-5-3-260817", tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body[:reasoning_effort]).to eq("low")
      end
    end

    context "for GLM-5.4 models" do
      let(:model) { "glm-5.4" }

      it "maps 'off' to thinking enabled + effort low (thinking cannot be disabled)" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body[:reasoning_effort]).to eq("low")
      end

      it "keeps 'high' and 'max' as native values" do
        %w[high max].each do |effort|
          body = described_class.build_request_body(
            messages, model, tools, max_tokens, false, reasoning_effort: effort
          )
          expect(body[:thinking]).to eq({ type: "enabled" })
          expect(body[:reasoning_effort]).to eq(effort)
        end
      end

      it "sends thinking enabled without effort or clear_thinking when reasoning_effort is nil" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: nil
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body).not_to have_key(:reasoning_effort)
      end
    end

    context "for Kimi K3.1 Pro models" do
      it "uses the K3 low/high/max reasoning_effort mapping" do
        %w[kimi-k3.1-pro kimi-k3.1-pro-highspeed].each do |m|
          body = described_class.build_request_body(messages, m, tools, max_tokens, false, reasoning_effort: "off")
          expect(body[:reasoning_effort]).to eq("low")
          expect(body).not_to have_key(:thinking)
        end
      end
    end

    context "for Kimi K3 models" do
      let(:model) { "kimi-k3" }

      it "maps 'high' to reasoning_effort high" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "high"
        )
        expect(body[:reasoning_effort]).to eq("high")
        expect(body).not_to have_key(:thinking)
      end

      it "maps 'max' to reasoning_effort max" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "max"
        )
        expect(body[:reasoning_effort]).to eq("max")
      end

      it "maps 'off' to reasoning_effort low (cannot disable thinking)" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:reasoning_effort]).to eq("low")
      end

      it "adds no reasoning_effort when reasoning_effort is nil" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: nil
        )
        expect(body).not_to have_key(:reasoning_effort)
        expect(body).not_to have_key(:thinking)
      end
    end

    context "for MiMo-V2.5 models" do
      let(:model) { "mimo-v2.5-pro" }

      it "uses max_completion_tokens instead of max_tokens" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false
        )
        expect(body[:max_completion_tokens]).to eq(max_tokens)
        expect(body).not_to have_key(:max_tokens)
      end

      it "maps reasoning_effort to thinking enabled" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "high"
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body).not_to have_key(:reasoning_effort)
      end

      it "maps reasoning_effort 'off' to thinking disabled" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:thinking]).to eq({ type: "disabled" })
      end

      it "omits thinking when reasoning_effort is nil" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: nil
        )
        expect(body).not_to have_key(:thinking)
        expect(body).not_to have_key(:reasoning_effort)
      end

      it "works with the omni-modal variant mimo-v2.5" do
        body = described_class.build_request_body(
          messages, "mimo-v2.5", tools, max_tokens, false, reasoning_effort: "medium"
        )
        expect(body[:thinking]).to eq({ type: "enabled" })
        expect(body[:max_completion_tokens]).to eq(max_tokens)
      end
    end

    context "for MiniMax-M3 models" do
      let(:model) { "MiniMax-M3" }

      it "uses max_completion_tokens instead of max_tokens" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false
        )
        expect(body[:max_completion_tokens]).to eq(max_tokens)
        expect(body).not_to have_key(:max_tokens)
      end

      it "maps a non-off reasoning_effort to adaptive thinking" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "high"
        )
        expect(body[:thinking]).to eq({ type: "adaptive" })
        expect(body).not_to have_key(:reasoning_effort)
      end

      it "maps reasoning_effort 'off' to thinking disabled" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:thinking]).to eq({ type: "disabled" })
      end

      it "omits thinking when reasoning_effort is nil (server default)" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: nil
        )
        expect(body).not_to have_key(:thinking)
        expect(body).not_to have_key(:reasoning_effort)
      end

      it "matches case-insensitively (lowercased id)" do
        body = described_class.build_request_body(
          messages, "minimax-m3", tools, max_tokens, false, reasoning_effort: "medium"
        )
        expect(body[:thinking]).to eq({ type: "adaptive" })
        expect(body[:max_completion_tokens]).to eq(max_tokens)
      end
    end

    context "for MiniMax-M3.1-Flash models" do
      let(:model) { "MiniMax-M3.1-Flash" }

      it "uses max_completion_tokens instead of max_tokens" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false
        )
        expect(body[:max_completion_tokens]).to eq(max_tokens)
        expect(body).not_to have_key(:max_tokens)
      end

      it "passes every supported effort level through as reasoning_effort" do
        %w[low medium high xhigh max].each do |effort|
          body = described_class.build_request_body(
            messages, model, tools, max_tokens, false, reasoning_effort: effort
          )
          expect(body[:reasoning_effort]).to eq(effort)
          expect(body).not_to have_key(:thinking)
        end
      end

      it "maps 'off' to the lightest effort instead of disabling thinking" do
        %w[off nothink disabled].each do |effort|
          body = described_class.build_request_body(
            messages, model, tools, max_tokens, false, reasoning_effort: effort
          )
          expect(body[:reasoning_effort]).to eq("low")
          expect(body).not_to have_key(:thinking)
        end
      end

      it "omits reasoning params when reasoning_effort is nil (server default)" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: nil
        )
        expect(body).not_to have_key(:thinking)
        expect(body).not_to have_key(:reasoning_effort)
      end

      it "matches case-insensitively (lowercased id)" do
        body = described_class.build_request_body(
          messages, "minimax-m3.1-flash", tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:reasoning_effort]).to eq("low")
        expect(body[:max_completion_tokens]).to eq(max_tokens)
      end
    end

    context "for DeepSeek models" do
      let(:model) { "deepseek-v4.1-flash" }

      it "maps 'off' to thinking disabled instead of dropping the parameter" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:thinking]).to eq({ type: "disabled" })
        expect(body).not_to have_key(:reasoning_effort)
      end

      it "passes the documented efforts through unchanged" do
        %w[low high max].each do |level|
          body = described_class.build_request_body(
            messages, model, tools, max_tokens, false, reasoning_effort: level
          )
          expect(body[:reasoning_effort]).to eq(level)
          expect(body).not_to have_key(:thinking)
        end
      end

      it "collapses 'medium' and 'xhigh' onto the documented neighbours" do
        medium = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "medium"
        )
        xhigh = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "xhigh"
        )
        expect(medium[:reasoning_effort]).to eq("high")
        expect(xhigh[:reasoning_effort]).to eq("high")
      end
    end

    context "for Doubao models" do
      let(:model) { "doubao-seed-2-1-pro" }

      it "spells 'off' as the 'minimal' effort that disables thinking" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:reasoning_effort]).to eq("minimal")
        expect(body).not_to have_key(:thinking)
      end

      it "passes low/medium/high through and folds 'max' onto high" do
        %w[low medium high].each do |level|
          body = described_class.build_request_body(
            messages, model, tools, max_tokens, false, reasoning_effort: level
          )
          expect(body[:reasoning_effort]).to eq(level)
        end
        folded = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "max"
        )
        expect(folded[:reasoning_effort]).to eq("high")
      end
    end

    context "for qwen models" do
      it "spells 'off' as 'none' (plain 'off' is rejected by most ids)" do
        %w[qwen4-max qwen3.8-max qwen3.7-plus qwen3.6-flash].each do |m|
          body = described_class.build_request_body(
            messages, m, tools, max_tokens, false, reasoning_effort: "off"
          )
          expect(body[:reasoning_effort]).to eq("none")
          expect(body).not_to have_key(:thinking)
        end
      end

      it "passes the family's real stops through unchanged" do
        %w[low medium high xhigh].each do |level|
          body = described_class.build_request_body(
            messages, "qwen3.8-max", tools, max_tokens, false, reasoning_effort: level
          )
          expect(body[:reasoning_effort]).to eq(level)
        end
      end

      it "adds no reasoning params when reasoning_effort is nil" do
        body = described_class.build_request_body(
          messages, "qwen3.8-max", tools, max_tokens, false, reasoning_effort: nil
        )
        expect(body).not_to have_key(:reasoning_effort)
        expect(body).not_to have_key(:thinking)
      end
    end

    context "for Gemini 3 models" do
      let(:model) { "gemini-3-8-flash" }

      it "maps 'off' to the lightest effort instead of disabling thinking" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:reasoning_effort]).to eq("low")
        expect(body).not_to have_key(:thinking)
      end

      it "caps 'max' and 'xhigh' at high" do
        %w[max xhigh].each do |level|
          body = described_class.build_request_body(
            messages, model, tools, max_tokens, false, reasoning_effort: level
          )
          expect(body[:reasoning_effort]).to eq("high")
        end
      end
    end

    context "for platform-aliased ids" do
      it "matches the family of the upstream model, not the route tag" do
        aliased = described_class.build_request_body(
          messages, "oc-glm-5.3", tools, max_tokens, false, reasoning_effort: "off"
        )
        plain = described_class.build_request_body(
          messages, "glm-5.3", tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(aliased.slice(:thinking, :reasoning_effort)).to eq(plain.slice(:thinking, :reasoning_effort))
        expect(aliased[:reasoning_effort]).to eq("low")
      end

      it "routes dsk-deepseek ids to the DeepSeek branch" do
        body = described_class.build_request_body(
          messages, "dsk-deepseek-v4.1-flash", tools, max_tokens, false, reasoning_effort: "off"
        )
        expect(body[:thinking]).to eq({ type: "disabled" })
      end
    end

    context "for generic OpenAI-compatible models" do
      let(:model) { "gpt-5.4-mini" }

      it "uses max_tokens (not max_completion_tokens)" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false
        )
        expect(body[:max_tokens]).to eq(max_tokens)
        expect(body).not_to have_key(:max_completion_tokens)
      end


      it "passes reasoning_effort through unchanged" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: "high"
        )
        expect(body[:reasoning_effort]).to eq("high")
        expect(body).not_to have_key(:thinking)
      end

      it "adds no reasoning_effort when nil" do
        body = described_class.build_request_body(
          messages, model, tools, max_tokens, false, reasoning_effort: nil
        )
        expect(body).not_to have_key(:reasoning_effort)
      end
    end
  end

  describe ".normalize_block" do
    it "returns nil for empty text blocks" do
      result = described_class.normalize_block(
        { type: "text", text: "" },
        vision_supported: true
      )
      expect(result).to be_nil
    end

    it "returns nil for nil text blocks" do
      result = described_class.normalize_block(
        { type: "text", text: nil },
        vision_supported: true
      )
      expect(result).to be_nil
    end

    it "passes through unknown block types" do
      result = described_class.normalize_block(
        { type: "custom_type", data: "something" },
        vision_supported: true
      )
      expect(result).to eq({ type: "custom_type", data: "something" })
    end

    it "passes through non-hash blocks" do
      result = described_class.normalize_block("plain string", vision_supported: true)
      expect(result).to eq("plain string")
    end
  end
end
