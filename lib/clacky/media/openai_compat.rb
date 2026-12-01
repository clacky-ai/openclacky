# frozen_string_literal: true

require "faraday"
require "json"
require "base64"
require "securerandom"
require "uri"
require_relative "base"

module Clacky
  module Media
    # OpenAI-compatible image generation provider.
    #
    # Talks to POST <base_url>/images/generations with the standard OpenAI
    # request shape. Handles three providers under one class because they
    # all expose the same endpoint: OpenAI, OpenRouter, and the openclacky
    # platform gateway. Provider-specific quirks (model id naming, billing)
    # live in PRESETS, not here.
    class OpenAICompat < Base
      ASPECT_TO_SIZE = {
        "landscape" => "1536x1024",
        "square"    => "1024x1024",
        "portrait"  => "1024x1536"
      }.freeze

      # The mainland chat preset uses a different host from the H3 image API.
      MINIMAX_H3_ENDPOINTS = {
        "https://api.minimaxi.com/v1" => "https://api.minimax.cn/v1/images/generations",
        "https://api.minimax.cn/v1"   => "https://api.minimax.cn/v1/images/generations",
        "https://api.minimax.io/v1"   => "https://api.minimax.io/v1/images/generations"
      }.freeze

      DEFAULT_ASPECT = "landscape"

      # Video aspect ratios accepted by the gateway's /videos/generations
      # endpoint. The human-friendly labels map straight through; the gateway
      # normalises to Veo's "16:9" / "9:16" internally.
      VIDEO_ASPECTS = %w[landscape portrait].freeze
      DEFAULT_VIDEO_DURATION = 8

      # DeepSeek's standalone ASR endpoint lives at /v1/tools/asr, bills by
      # audio duration, and decodes only 16 kHz PCM WAV and Ogg Opus. Browsers
      # record webm/opus (Chrome) or mp4/aac (Safari), so callers either
      # transcode first or fall back to a Gemini STT alias.
      DEEPSEEK_ASR_ALIASES = %w[dsk-deepseek-asr deepseek-asr].freeze
      # List price, not the running 50% promo: the discount has no published
      # end date, so booking it would silently understate cost once withdrawn.
      DEEPSEEK_ASR_RMB_PER_AUDIO_HOUR = 0.78
      RMB_PER_USD = 7.2
      DEEPSEEK_ASR_MIME_TYPES = %w[
        audio/wav audio/x-wav audio/wave audio/ogg audio/opus application/ogg
      ].freeze

      # DeepSeek's TTS endpoint (/v1/tools/tts) answers with raw WAV bytes and
      # no usage block, bills per character (¥3 / 10,000, CJK counts twice),
      # and offers exactly two voices. A relay of 24 kHz mono audio runs
      # ~48 KB/s, and the response is base64-wrapped by the caller, so a long
      # script turns into an unusable payload — hence the cap.
      DEEPSEEK_TTS_ALIASES = %w[dsk-deepseek-tts deepseek-tts].freeze
      DEEPSEEK_TTS_RMB_PER_KCHAR = 0.30
      DEEPSEEK_TTS_VOICES = %w[stella tide].freeze
      DEEPSEEK_TTS_DEFAULT_VOICE = "stella"
      DEEPSEEK_TTS_MAX_BILLING_CHARS = 2000

      def generate_image(prompt:, aspect_ratio: DEFAULT_ASPECT, output_dir: nil, n: 1, image: nil, images: nil, **_kwargs)
        h3_endpoint = if Clacky::Providers::MINIMAX_H3_MODELS.include?(@model)
          MINIMAX_H3_ENDPOINTS[@base_url.to_s.chomp("/")]
        end
        provider_id = h3_endpoint ? "minimax" : (Clacky::Providers.find_by_base_url(@base_url) || "custom")
        aspect      = ASPECT_TO_SIZE.key?(aspect_ratio) ? aspect_ratio : DEFAULT_ASPECT
        size        = ASPECT_TO_SIZE[aspect]

        if prompt.to_s.strip.empty?
          return error_response(
            error: "Prompt is required and must be a non-empty string",
            error_type: "invalid_argument",
            provider: provider_id,
            aspect_ratio: aspect
          )
        end

        if @api_key.to_s.empty?
          return error_response(
            error: "api_key not configured for image model '#{@model}'",
            error_type: "auth_required",
            provider: provider_id,
            prompt: prompt,
            aspect_ratio: aspect
          )
        end

        begin
          input_images = normalize_input_images(image, images)
        rescue ArgumentError => e
          return error_response(
            error: e.message,
            error_type: "invalid_argument",
            provider: provider_id,
            prompt: prompt,
            aspect_ratio: aspect
          )
        end

        if h3_endpoint && !input_images.empty?
          return error_response(
            error: "MiniMax H3 supports text-to-image generation only",
            error_type: "invalid_argument", provider: provider_id, prompt: prompt, aspect_ratio: aspect
          )
        end

        payload = { model: @model, n: n }
        if h3_endpoint
          payload[:response_format] = "b64_json"
          payload[:output_format] = "png"
        end
        if gemini_family?(@model)
          # Gemini image models (routed via openclacky / openrouter gateway)
          # don't accept the OpenAI `size` parameter — they infer aspect from
          # the prompt text. Embedding a hint keeps the user's aspect choice
          # honoured without breaking the gateway request validator.
          payload[:prompt] = "#{prompt}\n\n[aspect: #{aspect}]"
        else
          payload[:prompt] = prompt
          payload[:size]   = size
        end

        # With input image(s) this becomes an edit: the gateway forwards them
        # to the model alongside the prompt. Sent as `images` (array) so
        # multi-image edits work; the gateway also accepts a single `image`.
        payload[:images] = input_images unless input_images.empty?

        begin
          response = connection.post(h3_endpoint || "images/generations") do |req|
            req.options.timeout = 600 if h3_endpoint
            req.headers["Content-Type"]  = "application/json"
            req.headers["Authorization"] = "Bearer #{@api_key}"
            req.body = JSON.generate(payload)
          end
        rescue Faraday::Error => e
          return error_response(
            error: "HTTP request failed: #{e.message}",
            error_type: "network_error",
            provider: provider_id,
            prompt: prompt,
            aspect_ratio: aspect
          )
        end

        unless response.success?
          return error_response(
            error: "Upstream #{response.status}: #{truncate(response.body, 500)}",
            error_type: "api_error",
            provider: provider_id,
            prompt: prompt,
            aspect_ratio: aspect
          )
        end

        body = parse_json(response.body)
        return error_response(
          error: "Invalid JSON response from upstream",
          error_type: "invalid_response",
          provider: provider_id,
          prompt: prompt,
          aspect_ratio: aspect
        ) unless body.is_a?(Hash)

        data = body["data"] || []
        first = data.first
        if h3_endpoint && first && first["error"]
          # The endpoint can return HTTP 200 with a mixture of failed and successful images.
          first = data.find { |item| item["b64_json"] || item["url"] }
          unless first
            failure = data.first["error"]
            return error_response(
              error: [failure["code"], failure["message"]].compact.join(": "),
              error_type: "api_error", provider: provider_id, prompt: prompt, aspect_ratio: aspect
            )
          end
        end
        if first.nil?
          return error_response(
            error: "Upstream returned no image data",
            error_type: "empty_response",
            provider: provider_id,
            prompt: prompt,
            aspect_ratio: aspect
          )
        end

        image_ref =
          if first["b64_json"]
            save_b64_image(first["b64_json"], output_dir: output_dir || Dir.pwd, prefix: "img")
          elsif first["url"]
            first["url"]
          end

        if image_ref.nil?
          return error_response(
            error: "Response contained neither b64_json nor url",
            error_type: "empty_response",
            provider: provider_id,
            prompt: prompt,
            aspect_ratio: aspect
          )
        end

        success_response(
          image: image_ref,
          prompt: prompt,
          aspect_ratio: aspect,
          provider: provider_id,
          extra: {
            "size"     => size,
            "usage"    => body["usage"],
            "cost_usd" => body["cost_usd"]
          }.compact
        )
      end

      def generate_video(prompt:, aspect_ratio: DEFAULT_ASPECT, duration_seconds: nil, output_dir: nil,
                          image: nil, first_frame: nil, last_frame: nil,
                          reference_images: nil, reference_videos: nil, reference_audios: nil,
                          **_kwargs)
        provider_id = Clacky::Providers.find_by_base_url(@base_url) || "custom"
        aspect      = VIDEO_ASPECTS.include?(aspect_ratio) ? aspect_ratio : DEFAULT_ASPECT
        duration    = duration_seconds.to_i
        duration    = DEFAULT_VIDEO_DURATION if duration <= 0

        if prompt.to_s.strip.empty?
          return video_error_response(
            error: "Prompt is required and must be a non-empty string",
            error_type: "invalid_argument", provider: provider_id, aspect_ratio: aspect
          )
        end
        if @api_key.to_s.empty?
          return video_error_response(
            error: "api_key not configured for video model '#{@model}'",
            error_type: "auth_required", provider: provider_id, prompt: prompt, aspect_ratio: aspect
          )
        end

        # The OpenAI-compatible video endpoint has two independent image channels:
        #   • the first frame (exact anchor), carried as `image` — Veo-style
        #     image-to-video, and the only thing this facade honored before.
        #   • reference images (non-exact subject/identity/style guidance),
        #     carried as `input_references` — forwarded to Seedance 2.x's
        #     reference-to-video. `last_frame` and video/audio references are
        #     NOT representable on this facade (only the native Volcengine Ark
        #     path supports them); callers wanting those must use an Ark model.
        # A bare `first_frame` (no explicit `image`) acts as the first frame.
        first_frame_image = normalize_video_first_frame(image, first_frame)
        begin
          references = normalize_video_references(reference_images)
        rescue ArgumentError => e
          return video_error_response(
            error: e.message,
            error_type: "invalid_argument", provider: provider_id, prompt: prompt, aspect_ratio: aspect
          )
        end
        unsupported = []
        unsupported << "last_frame" unless to_list(last_frame).empty?
        unsupported << "reference_videos" unless to_list(reference_videos).empty?
        unsupported << "reference_audios" unless to_list(reference_audios).empty?
        unless unsupported.empty?
          return video_error_response(
            error: "#{unsupported.join('/')} #{unsupported.length == 1 ? 'is' : 'are'} only " \
                   "supported by the native Volcengine (Seedance Ark) video backend, not by this " \
                   "OpenAI-compatible video model '#{@model}'. Use first_frame and/or " \
                   "reference_images here, or configure a *.volces.com video model for " \
                   "last_frame / reference_videos / reference_audios.",
            error_type: "invalid_argument", provider: provider_id, prompt: prompt, aspect_ratio: aspect
          )
        end

        payload = { model: @model, prompt: prompt, aspect_ratio: aspect, duration_seconds: duration }
        payload[:image] = first_frame_image unless first_frame_image.nil?
        payload[:input_references] = references unless references.empty?

        begin
          response = video_connection.post("videos/generations") do |req|
            req.headers["Content-Type"]  = "application/json"
            req.headers["Authorization"] = "Bearer #{@api_key}"
            req.body = JSON.generate(payload)
          end
        rescue Faraday::Error => e
          return video_error_response(
            error: "HTTP request failed: #{e.message}",
            error_type: "network_error", provider: provider_id, prompt: prompt, aspect_ratio: aspect
          )
        end

        unless response.success?
          return video_error_response(
            error: "Upstream #{response.status}: #{truncate(response.body, 500)}",
            error_type: "api_error", provider: provider_id, prompt: prompt, aspect_ratio: aspect
          )
        end

        body = parse_json(response.body)
        return video_error_response(
          error: "Invalid JSON response from upstream",
          error_type: "invalid_response", provider: provider_id, prompt: prompt, aspect_ratio: aspect
        ) unless body.is_a?(Hash)

        first = (body["data"] || []).first
        if first.nil? || first["b64_json"].to_s.empty?
          return video_error_response(
            error: "Upstream returned no video data",
            error_type: "empty_response", provider: provider_id, prompt: prompt, aspect_ratio: aspect
          )
        end

        path = save_b64_video(first["b64_json"], output_dir: output_dir || Dir.pwd, prefix: "vid")
        video_success_response(
          video: path, prompt: prompt, aspect_ratio: aspect, provider: provider_id,
          extra: {
            "duration_seconds" => duration,
            "usage"            => body["usage"],
            "cost_usd"         => body["cost_usd"]
          }.compact
        )
      end

      def generate_speech(input:, voice: nil, output_dir: nil, **_kwargs)
        provider_id = Clacky::Providers.find_by_base_url(@base_url) || "custom"

        if input.to_s.strip.empty?
          return audio_error_response(
            error: "input is required and must be a non-empty string",
            error_type: "invalid_argument", provider: provider_id, voice: voice.to_s
          )
        end
        if @api_key.to_s.empty?
          return audio_error_response(
            error: "api_key not configured for audio model '#{@model}'",
            error_type: "auth_required", provider: provider_id, input: input, voice: voice.to_s
          )
        end

        return deepseek_speech(
          input: input, voice: voice, output_dir: output_dir, provider_id: provider_id
        ) if deepseek_direct?

        payload = { model: @model, input: input }
        payload[:voice] = voice if voice && !voice.to_s.strip.empty?

        begin
          response = audio_connection.post("audio/speech") do |req|
            req.headers["Content-Type"]  = "application/json"
            req.headers["Authorization"] = "Bearer #{@api_key}"
            req.body = JSON.generate(payload)
          end
        rescue Faraday::Error => e
          return audio_error_response(
            error: "HTTP request failed: #{e.message}",
            error_type: "network_error", provider: provider_id, input: input, voice: voice.to_s
          )
        end

        unless response.success?
          return audio_error_response(
            error: "Upstream #{response.status}: #{truncate(response.body, 500)}",
            error_type: "api_error", provider: provider_id, input: input, voice: voice.to_s
          )
        end

        body = parse_json(response.body)
        return audio_error_response(
          error: "Invalid JSON response from upstream",
          error_type: "invalid_response", provider: provider_id, input: input, voice: voice.to_s
        ) unless body.is_a?(Hash)

        first = (body["data"] || []).first
        if first.nil? || first["b64_json"].to_s.empty?
          return audio_error_response(
            error: "Upstream returned no audio data",
            error_type: "empty_response", provider: provider_id, input: input, voice: voice.to_s
          )
        end

        ext = case first["mime_type"].to_s
              when "audio/mpeg", "audio/mp3" then "mp3"
              when "audio/ogg" then "ogg"
              else "wav"
              end

        path = save_b64_audio(first["b64_json"], output_dir: output_dir || Dir.pwd, prefix: "tts", extension: ext)
        audio_success_response(
          audio: path, input: input, voice: body["voice"] || voice.to_s, provider: provider_id,
          extra: {
            "mime_type" => first["mime_type"],
            "usage"     => body["usage"],
            "cost_usd"  => body["cost_usd"]
          }.compact
        )
      end

      def generate_transcription(audio_base64:, mime_type:, prompt: nil, **_kwargs)
        provider_id = Clacky::Providers.find_by_base_url(@base_url) || "custom"

        if @api_key.to_s.empty?
          return transcription_error_response(
            error: "api_key not configured for STT model '#{@model}'",
            error_type: "auth_required", provider: provider_id
          )
        end

        base_mime = mime_type.to_s.split(";").first.to_s.strip.downcase
        ext = base_mime.split("/").last.to_s.then { |e| e == "mpeg" ? "mp3" : e }

        return deepseek_transcription(audio_base64: audio_base64, mime_type: base_mime, provider_id: provider_id) if deepseek_direct?

        model = @model.to_s
        if deepseek_asr_model?(model) && !DEEPSEEK_ASR_MIME_TYPES.include?(base_mime)
          # The gateway answers dsk- aliases from the mainland, and DeepSeek
          # rejects every container the browser records natively. Prefer a
          # slower success over a hard failure.
          fallback = Clacky::Providers.stt_models(provider_id).find { |m| !deepseek_asr_model?(m) }
          if fallback.nil?
            return transcription_error_response(
              error: "DeepSeek ASR accepts only 16 kHz PCM WAV or Ogg Opus audio (got #{base_mime})",
              error_type: "unsupported_audio_format", provider: provider_id
            )
          end
          model = fallback
        end

        # OpenRouter caps multipart uploads at 25 MB and redirects larger files
        # to base64 JSON via input_audio. Plain OpenAI-compatible providers keep
        # multipart (incl. the openclacky gateway, which only parses multipart
        # on its /audio/transcriptions today — enable the JSON flavor there once
        # the server supports it).
        if provider_id == Clacky::Providers::OPENROUTER_ID
          ext = "m4a" if ext == "mp4" # OpenRouter wants the audio format, not the container
          payload = {
            model: model,
            input_audio: {
              data:   audio_base64, # raw base64 bytes, NOT a data URI
              format: ext
            }
          }
          payload[:prompt] = prompt.to_s.strip unless prompt.to_s.strip.empty?

          begin
            response = stt_json_connection.post("audio/transcriptions") do |req|
              req.headers["Content-Type"]  = "application/json"
              req.headers["Authorization"] = "Bearer #{@api_key}"
              req.body = JSON.generate(payload)
            end
          rescue Faraday::Error => e
            return transcription_error_response(
              error: "HTTP request failed: #{e.message}",
              error_type: "network_error", provider: provider_id
            )
          end
        else
          filename = "chunk.#{ext}"
          audio_data = Base64.decode64(audio_base64)
          boundary = "----FormBoundary#{SecureRandom.hex(8)}"
          # A multipart body is a byte stream: build it in binary so UTF-8 text
          # parts (e.g. a non-ASCII vocabulary prompt) don't clash with the
          # ASCII-8BIT audio bytes.
          body = "".b
          body << "--#{boundary}\r\n".b
          body << "Content-Disposition: form-data; name=\"file\"; filename=\"#{filename}\"\r\n".b
          body << "Content-Type: #{mime_type.split(';').first}\r\n\r\n".b
          body << audio_data.b
          body << "\r\n--#{boundary}\r\n".b
          body << "Content-Disposition: form-data; name=\"model\"\r\n\r\n".b
          body << model.b
          unless prompt.to_s.strip.empty?
            body << "\r\n--#{boundary}\r\n".b
            body << "Content-Disposition: form-data; name=\"prompt\"\r\n\r\n".b
            body << prompt.to_s.strip.b
          end
          body << "\r\n--#{boundary}--\r\n".b

          begin
            response = stt_connection.post("audio/transcriptions") do |req|
              req.headers["Content-Type"]  = "multipart/form-data; boundary=#{boundary}"
              req.headers["Authorization"] = "Bearer #{@api_key}"
              req.body = body
            end
          rescue Faraday::Error => e
            return transcription_error_response(
              error: "HTTP request failed: #{e.message}",
              error_type: "network_error", provider: provider_id
            )
          end
        end

        unless response.success?
          return transcription_error_response(
            error: "Upstream #{response.status}: #{truncate(response.body, 500)}",
            error_type: "api_error", provider: provider_id
          )
        end

        parsed = parse_json(response.body)
        unless parsed.is_a?(Hash)
          return transcription_error_response(
            error: "Invalid JSON response from upstream",
            error_type: "invalid_response", provider: provider_id
          )
        end

        transcription_success_response(
          text: parsed["text"].to_s.strip,
          provider: provider_id,
          extra: {
            "model"    => model,
            "usage"    => parsed["usage"],
            "cost_usd" => parsed["cost_usd"]
          }.compact
        )
      end

      # DeepSeek's standalone speech endpoint is not OpenAI-shaped: it lives on
      # /v1/tools/asr, takes only the file part, and bills by audio duration.
      private def deepseek_transcription(audio_base64:, mime_type:, provider_id:)
        unless DEEPSEEK_ASR_MIME_TYPES.include?(mime_type)
          return transcription_error_response(
            error: "DeepSeek ASR accepts only 16 kHz PCM WAV or Ogg Opus audio (got #{mime_type})",
            error_type: "unsupported_audio_format", provider: provider_id
          )
        end

        ext = mime_type.include?("ogg") ? "ogg" : "wav"
        audio_data = Base64.decode64(audio_base64)
        boundary = "----FormBoundary#{SecureRandom.hex(8)}"
        body = "".b
        body << "--#{boundary}\r\n".b
        body << "Content-Disposition: form-data; name=\"file\"; filename=\"chunk.#{ext}\"\r\n".b
        body << "Content-Type: #{mime_type}\r\n\r\n".b
        body << audio_data.b
        body << "\r\n--#{boundary}--\r\n".b

        begin
          response = stt_connection.post(deepseek_asr_path) do |req|
            req.headers["Content-Type"]  = "multipart/form-data; boundary=#{boundary}"
            req.headers["Authorization"] = "Bearer #{@api_key}"
            req.body = body
          end
        rescue Faraday::Error => e
          return transcription_error_response(
            error: "HTTP request failed: #{e.message}",
            error_type: "network_error", provider: provider_id
          )
        end

        unless response.success?
          return transcription_error_response(
            error: "Upstream #{response.status}: #{truncate(response.body, 500)}",
            error_type: "api_error", provider: provider_id
          )
        end

        parsed = parse_json(response.body)
        unless parsed.is_a?(Hash)
          return transcription_error_response(
            error: "Invalid JSON response from upstream",
            error_type: "invalid_response", provider: provider_id
          )
        end

        transcription_success_response(
          text: parsed["text"].to_s.strip,
          provider: provider_id,
          extra: deepseek_transcription_billing(@model, parsed["duration_ms"])
        )
      end

      # A BYO DeepSeek key is billed by audio duration, and the upstream body
      # carries only duration_ms — nothing to read a cost from, so it is
      # estimated locally from the list price. Callers keep the row as
      # :estimated instead of pretending it is an API-confirmed amount.
      private def deepseek_transcription_billing(model, duration_ms)
        duration = duration_ms.to_i
        extra = { "model" => model, "duration_ms" => duration_ms }.compact
        return extra unless duration > 0

        extra.merge(
          "usage" => { "audio_seconds" => duration / 1000.0, "duration_ms" => duration },
          "cost_usd" => duration / 3_600_000.0 * DEEPSEEK_ASR_RMB_PER_AUDIO_HOUR / RMB_PER_USD,
          "cost_source" => "estimated"
        )
      end

      # DeepSeek's TTS endpoint answers with raw WAV bytes instead of a JSON
      # envelope, reports no usage, and streams a WAV whose two size fields are
      # 0xFFFFFFFF placeholders. Everything specific to that contract stays
      # here so the OpenAI-shaped callers never see it.
      private def deepseek_speech(input:, voice:, output_dir:, provider_id:)
        billing_chars = deepseek_tts_billing_chars(input)
        if billing_chars > DEEPSEEK_TTS_MAX_BILLING_CHARS
          return audio_error_response(
            error: "input is #{billing_chars} billing characters (a CJK character counts as 2); " \
                   "DeepSeek TTS accepts up to #{DEEPSEEK_TTS_MAX_BILLING_CHARS} per request — " \
                   "split the script into paragraphs and synthesize them one at a time",
            error_type: "invalid_argument", provider: provider_id, input: input, voice: voice.to_s
          )
        end

        voice_id = deepseek_tts_voice(voice)
        payload = {
          text: input.to_s,
          voice_id: voice_id,
          format: "wav",
          filter_markdown: true
        }

        begin
          response = audio_connection.post(deepseek_tts_path) do |req|
            req.headers["Content-Type"]  = "application/json"
            req.headers["Authorization"] = "Bearer #{@api_key}"
            req.body = JSON.generate(payload)
          end
        rescue Faraday::Error => e
          return audio_error_response(
            error: "HTTP request failed: #{e.message}",
            error_type: "network_error", provider: provider_id, input: input, voice: voice_id
          )
        end

        unless response.success?
          return audio_error_response(
            error: "Upstream #{response.status}: #{truncate(response.body, 500)}",
            error_type: "api_error", provider: provider_id, input: input, voice: voice_id
          )
        end

        wav = repair_wav_sizes(response.body)
        if wav.bytesize < 44
          return audio_error_response(
            error: "Upstream returned #{wav.bytesize} bytes, too short to be a WAV file",
            error_type: "empty_response", provider: provider_id, input: input, voice: voice_id
          )
        end

        path = save_audio_bytes(wav, output_dir: output_dir, prefix: "tts", extension: "wav")
        audio_success_response(
          audio: path, input: input, voice: voice_id, provider: provider_id,
          extra: {
            "mime_type"   => "audio/wav",
            "usage"       => {
              "characters"    => billing_chars,
              "audio_seconds" => wav_duration_seconds(wav)
            },
            "cost_usd"    => billing_chars / 1000.0 * DEEPSEEK_TTS_RMB_PER_KCHAR / RMB_PER_USD,
            "cost_source" => "estimated"
          }
        )
      end

      # DeepSeek ships two voices and ignores unknown names, but the `voice`
      # field is free-form for OpenAI-shaped callers, so a Gemini voice name
      # must degrade to the default instead of failing.
      private def deepseek_tts_voice(voice)
        candidate = voice.to_s.strip.downcase
        DEEPSEEK_TTS_VOICES.include?(candidate) ? candidate : DEEPSEEK_TTS_DEFAULT_VOICE
      end

      # DeepSeek counts a CJK character as two billing characters; every
      # multi-byte rune is treated the same way so the estimate never
      # understates a mixed-language script.
      private def deepseek_tts_billing_chars(text)
        text.to_s.each_char.sum { |ch| ch.bytesize > 1 ? 2 : 1 }
      end

      private def deepseek_tts_path
        @base_url.to_s.chomp("/").end_with?("/v1") ? "tools/tts" : "v1/tools/tts"
      end

      # Rewrites the two size fields DeepSeek leaves as placeholders. Without
      # this a browser reports a bogus duration and refuses to seek.
      private def repair_wav_sizes(wav)
        data = wav.to_s.dup.force_encoding(Encoding::BINARY)
        return data if data.bytesize < 44
        return data unless data.byteslice(0, 4) == "RIFF" && data.byteslice(8, 4) == "WAVE"

        data[4, 4] = [data.bytesize - 8].pack("V")
        offset = 12
        while offset + 8 <= data.bytesize
          chunk_id = data.byteslice(offset, 4)
          size = data.byteslice(offset + 4, 4).unpack1("V")
          if chunk_id == "data"
            data[offset + 4, 4] = [data.bytesize - (offset + 8)].pack("V")
            break
          end
          break if size <= 0 || size > data.bytesize - (offset + 8)

          offset += 8 + size + (size % 2)
        end
        data
      end

      private def wav_duration_seconds(wav)
        byte_rate = 0
        data_len = 0
        offset = 12
        while offset + 8 <= wav.bytesize
          chunk_id = wav.byteslice(offset, 4)
          size = wav.byteslice(offset + 4, 4).unpack1("V")
          case chunk_id
          when "fmt "
            byte_rate = wav.byteslice(offset + 16, 4).unpack1("V") if size >= 12
          when "data"
            data_len = size
            available = wav.bytesize - (offset + 8)
            data_len = available if data_len > available
            break
          end
          break if size <= 0 || size > wav.bytesize - (offset + 8)

          offset += 8 + size + (size % 2)
        end
        return 0.0 if byte_rate <= 0 || data_len <= 0

        data_len.to_f / byte_rate
      end

      private def deepseek_direct?
        URI.parse(@base_url.to_s).host.to_s.end_with?("deepseek.com")
      rescue URI::InvalidURIError
        false
      end

      private def deepseek_asr_model?(model)
        DEEPSEEK_ASR_ALIASES.include?(model.to_s)
      end

      # A custom provider may point at either https://api.deepseek.com or the
      # /v1 form; only one of them needs the version segment.
      private def deepseek_asr_path
        @base_url.to_s.chomp("/").end_with?("/v1") ? "tools/asr" : "v1/tools/asr"
      end

      def understand_video(video_base64:, mime_type:, prompt: nil, **_kwargs)
        provider_id = Clacky::Providers.find_by_base_url(@base_url) || "custom"
        prompt = "Describe what you see in this frame." if prompt.to_s.strip.empty?

        if @api_key.to_s.empty?
          return video_understanding_error_response(
            error: "api_key not configured for video understanding model '#{@model}'",
            error_type: "auth_required", provider: provider_id, prompt: prompt
          )
        end

        data_url = "data:#{mime_type};base64,#{video_base64}"

        payload = {
          model: @model,
          messages: [
            {
              role: "user",
              content: [
                { type: "text", text: prompt },
                { type: "image_url", image_url: { url: data_url } }
              ]
            }
          ]
        }

        begin
          response = vu_connection.post("chat/completions") do |req|
            req.headers["Content-Type"]  = "application/json"
            req.headers["Authorization"] = "Bearer #{@api_key}"
            req.body = JSON.generate(payload)
          end
        rescue Faraday::Error => e
          return video_understanding_error_response(
            error: "HTTP request failed: #{e.message}",
            error_type: "network_error", provider: provider_id, prompt: prompt
          )
        end

        unless response.success?
          return video_understanding_error_response(
            error: "Upstream #{response.status}: #{truncate(response.body, 500)}",
            error_type: "api_error", provider: provider_id, prompt: prompt
          )
        end

        parsed = parse_json(response.body)
        unless parsed.is_a?(Hash)
          return video_understanding_error_response(
            error: "Invalid JSON response from upstream",
            error_type: "invalid_response", provider: provider_id, prompt: prompt
          )
        end

        choices = parsed["choices"]
        if choices.nil? || choices.empty?
          return video_understanding_error_response(
            error: "Upstream returned no content",
            error_type: "empty_response", provider: provider_id, prompt: prompt
          )
        end

        text = choices.first.dig("message", "content").to_s.strip
        if text.empty?
          return video_understanding_error_response(
            error: "Upstream returned empty analysis",
            error_type: "empty_response", provider: provider_id, prompt: prompt
          )
        end

        video_understanding_success_response(
          analysis: text,
          prompt: prompt,
          provider: provider_id,
          extra: {
            "usage"    => parsed["usage"],
            "cost_usd" => parsed["cost_usd"]
          }.compact
        )
      end

      private def connection
        Faraday.new(url: normalized_base_url) do |f|
          f.options.timeout      = 240
          f.options.open_timeout = 10
        end
      end

      # Video generation runs the gateway's submit+poll cycle inside one
      # request, which can take several minutes; give it a much longer read
      # timeout than the image path.
      private def video_connection
        Faraday.new(url: normalized_base_url) do |f|
          f.options.timeout      = 600
          f.options.open_timeout = 10
        end
      end

      # TTS generates the audio synchronously upstream; long inputs can take
      # several minutes. Stay slightly above the gateway's own 300s budget so
      # the gateway is the one that gives up first and reports why.
      private def audio_connection
        Faraday.new(url: normalized_base_url) do |f|
          f.options.timeout      = 330
          f.options.open_timeout = 10
        end
      end

      # The gateway is slow on this path: ~7 s for a 2 s clip, ~60 s for 13 s
      # and over 140 s for 15 s. Keep the read timeout above the worst case a
      # single piece can hit, so a slow answer is reported by the gateway
      # instead of being cut off here as a bare Net::ReadTimeout.
      private def stt_connection
        Faraday.new(url: normalized_base_url) do |f|
          f.options.timeout      = 240
          f.options.open_timeout = 10
        end
      end

      # STT JSON body carries a large base64 payload; upstream may need longer
      # to decode/transcribe it than the multipart path.
      private def stt_json_connection
        Faraday.new(url: normalized_base_url) do |f|
          f.options.timeout      = 200
          f.options.open_timeout = 10
        end
      end

      private def vu_connection
        Faraday.new(url: normalized_base_url) do |f|
          f.options.timeout      = 60
          f.options.open_timeout = 10
        end
      end

      private def gemini_family?(model_name)
        model_name.to_s.match?(/gemini|imagen/i)
      end

      # Normalise the optional image/edit inputs into an array of data URLs
      # ("data:<mime>;base64,<payload>") the gateway understands. Each input
      # may be a local file path, a data URL, or a bare base64 string.
      # `images` (array or single) takes precedence over `image`.
      # Raises ArgumentError on a missing file or undecodable input.
      private def normalize_input_images(image, images)
        raw = images.nil? ? image : images
        return [] if raw.nil?

        list = raw.is_a?(Array) ? raw : [raw]
        list.filter_map do |item|
          s = item.to_s.strip
          next if s.empty?
          to_data_url(s)
        end
      end

      # Coerce one video media ref into the first-frame image hash the gateway's
      # /videos endpoint expects: { "b64_json" => "<base64 or data URL>",
      # "mime_type" => "image/..." }. An explicit `image` (already that hash)
      # wins; otherwise a `first_frame` string (file path / data URL / bare
      # base64) or hash is accepted. Returns nil when neither is given.
      private def normalize_video_first_frame(image, first_frame)
        if image.is_a?(Hash) && !image["b64_json"].to_s.strip.empty?
          return image
        end
        source = first_frame
        source = first_frame.first if first_frame.is_a?(Array) && !first_frame.empty?
        return nil if source.nil?

        if source.is_a?(Hash)
          return source unless source["b64_json"].to_s.strip.empty?
          return nil
        end
        s = source.to_s.strip
        return nil if s.empty?
        { "b64_json" => to_data_url(s) }
      end

      # Normalise reference images into the gateway `input_references` array:
      # a list of data-URL / https strings. Accepts a single value or an array,
      # where each entry is a file path, a data URL, a bare base64 string, an
      # http(s) URL, or a { "b64_json", "mime_type" } hash. Raises ArgumentError
      # on an undecodable local input (same contract as normalize_input_images).
      private def normalize_video_references(reference_images)
        to_list(reference_images).filter_map do |item|
          if item.is_a?(Hash)
            b64 = item["b64_json"].to_s.strip
            next if b64.empty?
            next b64 if b64.start_with?("data:")
            mime = item["mime_type"].to_s.strip
            mime = "image/png" if mime.empty?
            next "data:#{mime};base64,#{b64}"
          end
          s = item.to_s.strip
          next if s.empty?
          next s if s.start_with?("http://", "https://")
          to_data_url(s)
        end
      end

      # Coerce a nil / scalar / array value into an array, dropping a nil.
      private def to_list(value)
        return [] if value.nil?
        value.is_a?(Array) ? value : [value]
      end

      private def to_data_url(input)
        return input if input.start_with?("data:")

        # A filesystem path → read and encode.
        if File.file?(input)
          bytes = File.binread(input)
          mime  = mime_for_path(input)
          return "data:#{mime};base64,#{Base64.strict_encode64(bytes)}"
        end

        # Otherwise treat as a bare base64 payload; validate it decodes.
        begin
          Base64.strict_decode64(input)
        rescue ArgumentError
          raise ArgumentError, "input image is neither an existing file path nor valid base64"
        end
        "data:image/png;base64,#{input}"
      end

      private def mime_for_path(path)
        case File.extname(path).downcase
        when ".jpg", ".jpeg" then "image/jpeg"
        when ".webp"         then "image/webp"
        when ".gif"          then "image/gif"
        else                      "image/png"
        end
      end

      # base_url is taken verbatim from PRESETS (each provider already
      # includes the API version segment when needed). We only ensure a
      # trailing slash so Faraday's relative-path join behaves.
      private def normalized_base_url
        "#{@base_url.to_s.chomp("/")}/"
      end

      private def parse_json(body)
        JSON.parse(body)
      rescue JSON::ParserError
        nil
      end

      private def truncate(str, max)
        s = str.to_s
        s.length > max ? "#{s[0, max]}..." : s
      end
    end
  end
end
