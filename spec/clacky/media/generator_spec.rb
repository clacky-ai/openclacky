# frozen_string_literal: true

require "spec_helper"
require "clacky/agent_config"
require "clacky/media/generator"

RSpec.describe Clacky::Media::Generator do
  describe "#generate_image" do
    context "when no type=image model is configured" do
      it "returns a not_configured error response" do
        config = Clacky::AgentConfig.new(models: [
          { "model" => "some-chat-model", "type" => "default",
            "base_url" => "https://example.invalid/v1", "api_key" => "k" }
        ])
        result = described_class.new(config).generate_image(prompt: "a cat")

        expect(result["success"]).to be false
        expect(result["error_type"]).to eq("not_configured")
        expect(result["error"]).to include("type=image")
      end
    end

    context "when image model is configured" do
      it "delegates to OpenAICompat with the correct entry" do
        image_entry = {
          "model"    => "or-gpt-image-1",
          "type"     => "image",
          "base_url" => "https://api.openclacky.com",
          "api_key"  => "clacky-test"
        }
        config = Clacky::AgentConfig.new(models: [image_entry])

        fake_provider = instance_double(Clacky::Media::OpenAICompat)
        expect(Clacky::Media::OpenAICompat).to receive(:new) do |entry|
          expect(entry["model"]).to eq("or-gpt-image-1")
          expect(entry["type"]).to eq("image")
          fake_provider
        end
        expect(fake_provider).to receive(:generate_image).with(
          prompt: "a cat", aspect_ratio: "square", output_dir: "/tmp/work"
        ).and_return({ "success" => true, "image" => "/tmp/work/assets/generated/img.png" })

        result = described_class.new(config).generate_image(
          prompt: "a cat", aspect_ratio: "square", output_dir: "/tmp/work"
        )
        expect(result["success"]).to be true
      end

      it "routes an aliyuncs.com base_url to DashScope" do
        image_entry = {
          "model"    => "qwen-image-2.0-pro",
          "type"     => "image",
          "base_url" => "https://dashscope.aliyuncs.com/compatible-mode/v1",
          "api_key"  => "sk-test"
        }
        config = Clacky::AgentConfig.new(models: [image_entry])

        fake_provider = instance_double(Clacky::Media::DashScope)
        expect(Clacky::Media::DashScope).to receive(:new).and_return(fake_provider)
        expect(fake_provider).to receive(:generate_image).and_return({ "success" => true })

        described_class.new(config).generate_image(prompt: "a cat", output_dir: "/tmp/work")
      end

      it "routes a third-party aggregator (non-aliyuncs) qwen-image to OpenAICompat, not DashScope" do
        image_entry = {
          "model"    => "Qwen/Qwen-Image",
          "type"     => "image",
          "base_url" => "https://api.siliconflow.cn/v1",
          "api_key"  => "sk-test"
        }
        config = Clacky::AgentConfig.new(models: [image_entry])

        fake_provider = instance_double(Clacky::Media::OpenAICompat)
        expect(Clacky::Media::DashScope).not_to receive(:new)
        expect(Clacky::Media::OpenAICompat).to receive(:new).and_return(fake_provider)
        expect(fake_provider).to receive(:generate_image).and_return({ "success" => true })

        described_class.new(config).generate_image(prompt: "a cat", output_dir: "/tmp/work")
      end
    end
  end

  describe "#understand_video" do
    it "honors an explicitly disabled sidecar" do
      config = Clacky::AgentConfig.new(models: [{
        "model" => "or-gemini-3-8-flash", "type" => "video_understanding",
        "base_url" => "https://api.openclacky.com", "api_key" => "test-key",
        "mode" => "off"
      }])

      expect(Clacky::Media::OpenAICompat).not_to receive(:new)
      result = described_class.new(config).understand_video(
        video_base64: "encoded", mime_type: "video/mp4"
      )

      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("not_configured")
    end

    it "routes a primary video-capable model to the Responses video adapter" do
      config = Clacky::AgentConfig.new(models: [
        { "type" => "default", "provider_id" => "openclacky", "model" => "oc-gpt-6.3-astra",
          "base_url" => "https://api.openclacky.com", "api_key" => "clacky-test" },
        { "type" => "video_understanding", "mode" => "auto" }
      ])

      fake_provider = instance_double(Clacky::Media::OpenAIResponsesVideo)
      expect(Clacky::Media::OpenAIResponsesVideo).to receive(:new) do |entry|
        expect(entry["model"]).to eq("oc-gpt-6.3-astra")
        expect(entry["primary"]).to be true
        fake_provider
      end
      expect(fake_provider).to receive(:understand_video).with(
        video_base64: "encoded", mime_type: "video/mp4", prompt: "what happens?"
      ).and_return({ "success" => true, "analysis" => "a red square" })

      result = described_class.new(config).understand_video(
        video_base64: "encoded", mime_type: "video/mp4", prompt: "what happens?"
      )
      expect(result["success"]).to be true
      expect(result["analysis"]).to eq("a red square")
    end

    it "keeps the chat/completions adapter for a non-video primary model with a sidecar" do
      config = Clacky::AgentConfig.new(models: [
        { "type" => "default", "provider_id" => "openclacky", "model" => "oc-kimi-k3",
          "base_url" => "https://api.openclacky.com", "api_key" => "clacky-test" },
        { "type" => "video_understanding", "mode" => "custom", "model" => "gpt-4o",
          "base_url" => "https://api.openai.com/v1", "api_key" => "sk-openai" }
      ])

      fake_provider = instance_double(Clacky::Media::OpenAICompat)
      expect(Clacky::Media::OpenAICompat).to receive(:new).and_return(fake_provider)
      expect(fake_provider).to receive(:understand_video).and_return({ "success" => true, "analysis" => "ok" })

      result = described_class.new(config).understand_video(
        video_base64: "encoded", mime_type: "video/mp4"
      )
      expect(result["success"]).to be true
    end
  end

  describe "video provider routing" do
    it "routes a volces.com base_url to Volcengine" do
      video_entry = {
        "model"    => "doubao-seedance-2-0-260128",
        "type"     => "video",
        "base_url" => "https://ark.cn-beijing.volces.com/api/v3",
        "api_key"  => "ark-test"
      }
      config = Clacky::AgentConfig.new(models: [video_entry])

      fake_provider = instance_double(Clacky::Media::Volcengine)
      expect(Clacky::Media::Volcengine).to receive(:new).and_return(fake_provider)
      expect(fake_provider).to receive(:generate_video).and_return({ "success" => true })

      described_class.new(config).generate_video(prompt: "a cat", output_dir: "/tmp/work")
    end
  end

  describe "#video_status" do
    it "delegates to Volcengine for a volces.com base_url" do
      config = Clacky::AgentConfig.new(models: [{
        "model" => "doubao-seedance-2-0-260128", "type" => "video",
        "base_url" => "https://ark.cn-beijing.volces.com/api/v3", "api_key" => "ark-test"
      }])

      fake_provider = instance_double(Clacky::Media::Volcengine)
      expect(Clacky::Media::Volcengine).to receive(:new).and_return(fake_provider)
      expect(fake_provider).to receive(:video_status).with(task_id: "cgt-1", output_dir: "/tmp/work")
        .and_return({ "success" => true, "status" => "running" })

      result = described_class.new(config).video_status(task_id: "cgt-1", output_dir: "/tmp/work")
      expect(result["status"]).to eq("running")
    end

    it "returns unsupported for a synchronous provider (Veo)" do
      config = Clacky::AgentConfig.new(models: [{
        "model" => "or-veo-3-1", "type" => "video",
        "base_url" => "https://api.openclacky.com", "api_key" => "clacky-test"
      }])

      result = described_class.new(config).video_status(task_id: "cgt-1")
      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("unsupported")
    end

    it "returns not_configured when no video model is set" do
      config = Clacky::AgentConfig.new(models: [
        { "model" => "chat", "type" => "default", "base_url" => "https://example.invalid/v1", "api_key" => "k" }
      ])
      result = described_class.new(config).video_status(task_id: "cgt-1")
      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("not_configured")
    end
  end

  describe "#generate_video" do
    context "when no type=video model is configured" do
      it "returns a not_configured error response" do
        config = Clacky::AgentConfig.new(models: [
          { "model" => "some-chat-model", "type" => "default",
            "base_url" => "https://example.invalid/v1", "api_key" => "k" }
        ])
        result = described_class.new(config).generate_video(prompt: "a clip")

        expect(result["success"]).to be false
        expect(result["error_type"]).to eq("not_configured")
        expect(result["error"]).to include("type=video")
      end
    end

    context "when video model is configured" do
      it "delegates to OpenAICompat with the correct entry" do
        video_entry = {
          "model"    => "or-veo-3-1",
          "type"     => "video",
          "base_url" => "https://api.openclacky.com",
          "api_key"  => "clacky-test"
        }
        config = Clacky::AgentConfig.new(models: [video_entry])

        fake_provider = instance_double(Clacky::Media::OpenAICompat)
        expect(Clacky::Media::OpenAICompat).to receive(:new).and_return(fake_provider)
        expect(fake_provider).to receive(:generate_video).with(
          prompt: "a clip", aspect_ratio: "landscape", duration_seconds: 8,
          output_dir: "/tmp/work", image: nil
        ).and_return({ "success" => true, "video" => "/tmp/work/assets/generated/vid.mp4" })

        result = described_class.new(config).generate_video(
          prompt: "a clip", aspect_ratio: "landscape", duration_seconds: 8,
          output_dir: "/tmp/work", image: nil
        )
        expect(result["success"]).to be true
      end
    end
  end

  describe "#generate_speech" do
    context "when no type=audio model is configured" do
      it "returns a not_configured error response" do
        config = Clacky::AgentConfig.new(models: [
          { "model" => "some-chat-model", "type" => "default",
            "base_url" => "https://example.invalid/v1", "api_key" => "k" }
        ])
        result = described_class.new(config).generate_speech(input: "hello")

        expect(result["success"]).to be false
        expect(result["error_type"]).to eq("not_configured")
        expect(result["error"]).to include("type=audio")
      end
    end

    context "when audio model is configured" do
      it "delegates to OpenAICompat with the correct entry" do
        audio_entry = {
          "model"    => "or-tts-gemini-2-5-flash",
          "type"     => "audio",
          "base_url" => "https://api.openclacky.com",
          "api_key"  => "clacky-test"
        }
        config = Clacky::AgentConfig.new(models: [audio_entry])

        fake_provider = instance_double(Clacky::Media::OpenAICompat)
        expect(Clacky::Media::OpenAICompat).to receive(:new).and_return(fake_provider)
        expect(fake_provider).to receive(:generate_speech).with(
          input: "hello", voice: "Kore", output_dir: "/tmp/work"
        ).and_return({ "success" => true, "audio" => "/tmp/work/assets/generated/tts.wav" })

        result = described_class.new(config).generate_speech(
          input: "hello", voice: "Kore", output_dir: "/tmp/work"
        )
        expect(result["success"]).to be true
      end
    end
  end

  describe "#generate_transcription" do
    it "honors an explicitly disabled STT sidecar" do
      config = Clacky::AgentConfig.new(models: [
        { "model" => "dsk-deepseek-v4", "type" => "default",
          "base_url" => "https://api.openclacky.com", "api_key" => "k" },
        { "type" => "stt", "mode" => "off" }
      ])
      expect(Clacky::Media::OpenAICompat).not_to receive(:new)

      result = described_class.new(config).generate_transcription(
        audio_base64: "AAAA", mime_type: "audio/wav"
      )

      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("not_configured")
    end

    it "derives the provider default when the sidecar is left on auto" do
      config = Clacky::AgentConfig.new(models: [
        { "model" => "dsk-deepseek-v4", "type" => "default",
          "base_url" => "https://api.openclacky.com", "api_key" => "k" }
      ])

      fake_provider = instance_double(Clacky::Media::OpenAICompat)
      expect(Clacky::Media::OpenAICompat).to receive(:new) do |entry|
        expect(entry["model"]).to eq("dsk-deepseek-asr")
        fake_provider
      end
      expect(fake_provider).to receive(:generate_transcription)
        .and_return({ "success" => true, "text" => "hi" })

      result = described_class.new(config).generate_transcription(
        audio_base64: "AAAA", mime_type: "audio/wav"
      )
      expect(result["success"]).to be true
    end
  end
end
