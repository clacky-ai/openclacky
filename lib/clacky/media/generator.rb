# frozen_string_literal: true

require_relative "openai_compat"
require_relative "openai_responses_video"
require_relative "gemini"
require_relative "dashscope"
require_relative "volcengine"

module Clacky
  module Media
    # Top-level dispatcher: takes an AgentConfig and a request, picks the
    # right provider class based on the configured image model's base_url,
    # and delegates.
    #
    # Adding a new modality (video / audio) means:
    #   1. add a generate_<modality> method here that resolves the correct
    #      type=<modality> entry and class
    #   2. add a provider class under lib/clacky/media/ implementing the call
    class Generator
      # Hosts that speak the native Google AI Studio API instead of an
      # OpenAI-compatible facade. Matched as a substring against the
      # configured base_url so any regional / staging variant is caught.
      GOOGLE_NATIVE_HOSTS = [
        "generativelanguage.googleapis.com",
        "aiplatform.googleapis.com"
      ].freeze

      # Hosts that speak Alibaba's native DashScope (Qwen-Image) API instead
      # of an OpenAI-compatible facade. Matched as a substring so every
      # regional variant (dashscope / dashscope-intl / dashscope-us, and the
      # Singapore *.maas.aliyuncs.com workspace hosts) is caught. Third-party
      # aggregators (SiliconFlow, OpenRouter, …) that re-expose qwen-image
      # behind an OpenAI-compatible endpoint are NOT under aliyuncs.com, so
      # they correctly keep going through OpenAICompat.
      DASHSCOPE_NATIVE_HOSTS = [
        "aliyuncs.com"
      ].freeze

      # Hosts that speak Volcengine Ark's native async video-task API
      # (ByteDance Doubao Seedance) instead of an OpenAI-compatible facade.
      # Matched as a substring so regional variants are caught.
      VOLCENGINE_NATIVE_HOSTS = [
        "volces.com"
      ].freeze

      # @param agent_config [Clacky::AgentConfig]
      def initialize(agent_config)
        @agent_config = agent_config
      end

      # @return [Hash, nil] the type=image model entry, or nil if not configured
      def image_model_entry
        @agent_config.effective_media_entry("image")
      end

      # @return [Hash, nil] the type=video model entry, or nil if not configured
      def video_model_entry
        @agent_config.effective_media_entry("video")
      end

      # @return [Hash, nil] the type=audio model entry, or nil if not configured
      def audio_model_entry
        @agent_config.effective_media_entry("audio")
      end

      def generate_image(prompt:, aspect_ratio: "landscape", output_dir: nil, **kwargs)
        entry = image_model_entry
        if entry.nil?
          return {
            "success"    => false,
            "image"      => nil,
            "error"      => "No image model configured. Add a model with type=image in settings.",
            "error_type" => "not_configured",
            "provider"   => "",
            "model"      => "",
            "prompt"     => prompt
          }
        end

        provider = build_provider_for(entry)
        provider.generate_image(
          prompt: prompt,
          aspect_ratio: aspect_ratio,
          output_dir: output_dir,
          **kwargs
        )
      end

      def generate_video(prompt:, aspect_ratio: "landscape", duration_seconds: nil, output_dir: nil, **kwargs)
        entry = video_model_entry
        if entry.nil?
          return {
            "success"    => false,
            "video"      => nil,
            "error"      => "No video model configured. Add a model with type=video in settings.",
            "error_type" => "not_configured",
            "provider"   => "",
            "model"      => "",
            "prompt"     => prompt
          }
        end

        provider = build_provider_for(entry)
        provider.generate_video(
          prompt: prompt,
          aspect_ratio: aspect_ratio,
          duration_seconds: duration_seconds,
          output_dir: output_dir,
          **kwargs
        )
      end

      def video_status(task_id:, output_dir: nil)
        entry = video_model_entry
        if entry.nil?
          return {
            "success"    => false,
            "status"     => "failed",
            "error"      => "No video model configured. Add a model with type=video in settings.",
            "error_type" => "not_configured",
            "provider"   => "",
            "model"      => ""
          }
        end

        provider = build_provider_for(entry)
        unless provider.respond_to?(:video_status)
          return {
            "success"    => false,
            "status"     => "failed",
            "error"      => "Status queries are only supported for Volcengine (Seedance) video; this provider generates synchronously.",
            "error_type" => "unsupported",
            "provider"   => "",
            "model"      => ""
          }
        end

        provider.video_status(task_id: task_id, output_dir: output_dir)
      end

      def generate_speech(input:, voice: nil, output_dir: nil, **kwargs)
        entry = audio_model_entry
        if entry.nil?
          return {
            "success"    => false,
            "audio"      => nil,
            "error"      => "No audio model configured. Add a model with type=audio in settings.",
            "error_type" => "not_configured",
            "provider"   => "",
            "model"      => "",
            "input"      => input
          }
        end

        provider = build_provider_for(entry)
        provider.generate_speech(
          input: input,
          voice: voice,
          output_dir: output_dir,
          **kwargs
        )
      end

      def stt_model_entry
        @agent_config.effective_media_entry("stt")
      end

      def video_understanding_model_entry
        @agent_config.effective_media_entry("video_understanding")
      end

      def generate_transcription(audio_base64:, mime_type:, **kwargs)
        entry = stt_model_entry
        if entry.nil?
          return {
            "success"    => false,
            "text"       => nil,
            "error"      => "No STT model configured. Add a model with type=stt in settings.",
            "error_type" => "not_configured",
            "provider"   => "",
            "model"      => ""
          }
        end

        provider = build_provider_for(entry)
        provider.generate_transcription(
          audio_base64: audio_base64,
          mime_type: mime_type,
          **kwargs
        )
      end

      def understand_video(video_base64:, mime_type:, prompt: nil, **kwargs)
        entry = video_understanding_model_entry
        if entry.nil?
          return {
            "success"    => false,
            "analysis"   => nil,
            "error"      => "No video understanding model configured. Add a model with type=video_understanding in settings.",
            "error_type" => "not_configured",
            "provider"   => "",
            "model"      => "",
            "prompt"     => prompt
          }
        end

        provider = video_provider_for(entry)
        provider.understand_video(
          video_base64: video_base64,
          mime_type: mime_type,
          prompt: prompt,
          **kwargs
        )
      end

      # Native video understanding picks its transport from the provider's
      # declared video capability: the OpenAI Responses video_read protocol
      # needs its own adapter, everything else keeps the chat/completions
      # image_url path.
      private def video_provider_for(entry)
        provider_id = Clacky::Providers.resolve_provider(
          base_url: entry["base_url"], api_key: entry["api_key"]
        )
        if Clacky::Providers.video_protocol(provider_id, model_name: entry["model"]) == "responses"
          OpenAIResponsesVideo.new(entry)
        else
          build_provider_for(entry)
        end
      end

      # Pick the adapter class for a media model entry.
      #
      # Routing rules:
      #   • base_url points directly at a Google AI Studio host → Gemini
      #     (native /v1beta/models/<m>:generateContent schema).
      #   • base_url points at an Alibaba DashScope host (*.aliyuncs.com) →
      #     DashScope (native /api/v1/.../multimodal-generation schema for
      #     Qwen-Image). Third-party aggregators re-exposing qwen-image behind
      #     an OpenAI-compatible facade are NOT on aliyuncs.com and fall through.
      #   • base_url points at a Volcengine Ark host (*.volces.com) →
      #     Volcengine (native async /api/v3/contents/generations/tasks schema
      #     for Doubao Seedance video).
      #   • everything else → OpenAICompat. This covers OpenAI itself, the
      #     openclacky gateway, OpenRouter, and any third-party proxy that
      #     re-exposes Gemini / Imagen / DALL-E behind /v1/images/generations.
      #     OpenAICompat#generate_image branches internally on model id to
      #     drop OpenAI-only params (size) when talking to Gemini families.
      private def build_provider_for(entry)
        url = entry["base_url"].to_s
        if GOOGLE_NATIVE_HOSTS.any? { |host| url.include?(host) }
          Gemini.new(entry)
        elsif DASHSCOPE_NATIVE_HOSTS.any? { |host| url.include?(host) }
          DashScope.new(entry)
        elsif VOLCENGINE_NATIVE_HOSTS.any? { |host| url.include?(host) }
          Volcengine.new(entry)
        else
          OpenAICompat.new(entry)
        end
      end
    end
  end
end
