# frozen_string_literal: true

require "base64"
require "json"
require "open3"
require "securerandom"
require "tmpdir"
require "fileutils"
require "faraday"
require_relative "base"

module Clacky
  module Media
    # Video understanding over the OpenAI Responses API video_read tool in
    # client-execution mode (GPT-6.3 Astra on the openclacky gateway). The
    # upstream model asks for metadata and frame / audio slices; this adapter
    # extracts them locally with ffmpeg and replays the accumulated history
    # until the model answers with a plain message.
    class OpenAIResponsesVideo < Base
      MAX_ROUNDS = 8
      REQUEST_TIMEOUT = 240
      MAX_FRAMES_PER_CALL = 60
      # Every round re-sends the whole history, so frames and audio accumulate
      # in each request body. Budget the total base64 media appended across the
      # run instead of only capping each individual call.
      MAX_TOTAL_MEDIA_BYTES = 30 * 1024 * 1024
      MAX_AUDIO_BYTES = 10 * 1024 * 1024
      AUDIO_SAMPLE_RATE = 24_000
      VIDEO_ID = "video_1"

      def understand_video(video_base64:, mime_type: nil, prompt: nil, **_kwargs)
        provider_id = Clacky::Providers.resolve_provider(
          base_url: @base_url, api_key: @api_key
        ) || "custom"
        prompt = "Describe this video." if prompt.to_s.strip.empty?

        if @api_key.to_s.empty?
          return video_understanding_error_response(
            error: "api_key not configured for video understanding model '#{@model}'",
            error_type: "auth_required", provider: provider_id, prompt: prompt
          )
        end

        ffmpeg = Clacky::Utils::VideoCompressor.ffmpeg_path
        ffprobe = Clacky::Utils::VideoCompressor.ffprobe_path
        unless ffmpeg && ffprobe
          return video_understanding_error_response(
            error: "ffmpeg/ffprobe is required to read video frames locally",
            error_type: "ffmpeg_missing", provider: provider_id, prompt: prompt
          )
        end

        video_path = write_temp_video(video_base64, mime_type)
        begin
          meta = probe_metadata(ffprobe, video_path)
          analysis, error = run_read_loop(ffmpeg, video_path, meta, prompt)
          if analysis.nil? || analysis.empty?
            return video_understanding_error_response(
              error: error || "Upstream returned empty analysis",
              error_type: error ? "api_error" : "empty_response",
              provider: provider_id, prompt: prompt
            )
          end

          video_understanding_success_response(
            analysis: analysis, prompt: prompt, provider: provider_id
          )
        ensure
          File.delete(video_path) if video_path && File.exist?(video_path)
        end
      rescue StandardError => e
        video_understanding_error_response(
          error: "#{e.class}: #{e.message}", error_type: "provider_error",
          provider: provider_id || "custom", prompt: prompt
        )
      end

      # @return [Array(String, nil), Array(nil, String)] analysis text or error
      private def run_read_loop(ffmpeg, path, meta, prompt)
        @media_bytes_used = 0
        @media_budget_exhausted = false
        history = [
          {
            "role" => "user",
            "content" => [
              { "type" => "input_text", "text" => prompt },
              { "type" => "input_video_reference", "execution" => "client", "video_id" => VIDEO_ID }
            ]
          }
        ]

        MAX_ROUNDS.times do
          response = post_responses(history)
          return [nil, response[:error]] if response[:error]

          output = response[:json]["output"]
          return [nil, "Invalid responses payload from upstream"] unless output.is_a?(Array)

          calls = output.select { |item| %w[video_metadata_call video_read_call].include?(item["type"]) }
          if calls.empty?
            return [extract_assistant_text(output), nil]
          end

          output.each { |item| history << replay_item(item) }
          calls.each { |call| history << call_output(ffmpeg, path, meta, call) }
        end

        [nil, "video reader did not finish within #{MAX_ROUNDS} rounds"]
      end

      private def post_responses(history)
        payload = {
          "model" => @model,
          "input" => history,
          "tools" => [{ "type" => "video_read", "execution" => "client" }],
          "parallel_tool_calls" => false,
          "store" => false,
          "include" => ["reasoning.encrypted_content"]
        }

        response = connection.post("responses") do |req|
          req.headers["Content-Type"] = "application/json"
          req.headers["Authorization"] = "Bearer #{@api_key}"
          req.body = JSON.generate(payload)
        end

        unless response.success?
          return { error: "Upstream #{response.status}: #{truncate(response.body, 500)}" }
        end

        parsed = JSON.parse(response.body)
        return { error: "Invalid JSON response from upstream" } unless parsed.is_a?(Hash)

        { json: parsed }
      rescue Faraday::Error => e
        { error: "HTTP request failed: #{e.message}" }
      rescue JSON::ParserError
        { error: "Invalid JSON response from upstream" }
      end

      private def replay_item(item)
        return item unless %w[video_metadata_call video_read_call].include?(item["type"])
        item.merge("execution" => "client")
      end

      private def extract_assistant_text(output)
        output.select { |item| item["type"] == "message" }
              .flat_map { |item| Array(item["content"]) }
              .map { |part| part.is_a?(Hash) ? part["text"] : nil }
              .compact.join("\n").strip
      end

      private def call_output(ffmpeg, path, meta, call)
        case call["type"]
        when "video_metadata_call"
          {
            "type" => "video_metadata_call_output",
            "execution" => "client",
            "call_id" => call["call_id"],
            "output" => meta
          }
        else
          {
            "type" => "video_read_call_output",
            "execution" => "client",
            "call_id" => call["call_id"],
            "status" => "completed",
            "output" => read_call_output(ffmpeg, path, meta, call)
          }
        end
      end

      private def read_call_output(ffmpeg, path, meta, call)
        duration = meta["duration_seconds"].to_f
        start_s = call["start_seconds"].to_f
        end_s = call["end_seconds"].to_f
        end_s = duration if end_s <= 0 || end_s > duration
        start_s = 0.0 if start_s.negative?
        out = {}

        modalities = Array(call["modalities"])
        if modalities.include?("frames") && call["frames"].is_a?(Hash)
          budget = remaining_media_budget
          if budget.positive?
            frames = read_frames(ffmpeg, path, start_s, end_s, call["frames"], budget)
            out["frames"] = frames unless frames.empty?
          else
            @media_budget_exhausted = true
          end
        end
        if modalities.include?("audio") && meta["has_audio"]
          budget = [remaining_media_budget, MAX_AUDIO_BYTES].min
          if budget.positive?
            audio = read_audio(ffmpeg, path, start_s, end_s, budget)
            out["audio"] = { "start_seconds" => start_s.round(3), "audio_url" => audio } if audio
          else
            @media_budget_exhausted = true
          end
        end

        return out unless out.empty?
        return "No frames or audio available for the requested interval." unless @media_budget_exhausted

        "Video media budget exhausted for this analysis; answer from the frames and audio already provided."
      end

      private def remaining_media_budget
        [MAX_TOTAL_MEDIA_BYTES - @media_bytes_used, 0].max
      end

      private def base64_size(raw_bytes)
        ((raw_bytes + 2) / 3) * 4
      end

      private def read_frames(ffmpeg, path, start_s, end_s, frame_opts, budget)
        fps = frame_opts["fps"].to_f
        fps = 1.0 if fps <= 0
        span = end_s - start_s
        fps = MAX_FRAMES_PER_CALL / span if span.positive? && (span * fps) > MAX_FRAMES_PER_CALL

        filters = ["fps=#{format('%.3f', fps)}"]
        crop = frame_opts["crop"]
        if crop.is_a?(Hash) && %w[width height x y].all? { |k| crop[k] }
          filters << "crop=#{crop['width'].to_i}:#{crop['height'].to_i}:#{crop['x'].to_i}:#{crop['y'].to_i}"
        end
        size = frame_opts["size"]
        if size.is_a?(Hash) && size["width"].to_i.positive? && size["height"].to_i.positive?
          filters << "scale=#{size['width'].to_i}:#{size['height'].to_i}"
        end

        dir = Dir.mktmpdir("clacky-vframes")
        begin
          cmd = [
            ffmpeg, "-nostdin", "-loglevel", "error", "-y",
            "-ss", format("%.3f", start_s), "-to", format("%.3f", end_s), "-i", path,
            "-vf", filters.join(","), "-q:v", "3", File.join(dir, "frame-%05d.jpg")
          ]
          _out, err, status = Open3.capture3(*cmd)
          raise "ffmpeg frame extraction failed: #{truncate(err, 200)}" unless status.success?

          files = Dir.glob(File.join(dir, "*.jpg")).sort.first(MAX_FRAMES_PER_CALL)
          selected = select_frames_within_budget(files, budget)
          @media_budget_exhausted = true if selected.empty? && !files.empty?
          selected.map do |file, index, size_bytes|
            @media_bytes_used += size_bytes
            {
              "timestamp_seconds" => (start_s + index / fps).round(3),
              "image_url" => "data:image/jpeg;base64,#{Base64.strict_encode64(File.binread(file))}"
            }
          end
        ensure
          FileUtils.remove_entry(dir) if File.directory?(dir)
        end
      end

      # Drops frames evenly across the interval until their base64 payload fits
      # the remaining budget (equivalent to lowering fps for that call).
      private def select_frames_within_budget(files, budget)
        entries = files.each_with_index.map do |file, index|
          [file, index, base64_size(File.size(file))]
        end
        return [] if entries.empty?
        return entries if entries.sum { |e| e[2] } <= budget

        keep = entries.length - 1
        while keep.positive?
          selected = (0...keep).map { |i| entries[(i * entries.length) / keep] }
          return selected if selected.sum { |e| e[2] } <= budget

          keep -= 1
        end
        []
      end

      private def read_audio(ffmpeg, path, start_s, end_s, budget)
        wav = File.join(Dir.tmpdir, "clacky-vaudio-#{Process.pid}-#{SecureRandom.hex(4)}.wav")
        begin
          cmd = [
            ffmpeg, "-nostdin", "-loglevel", "error", "-y",
            "-ss", format("%.3f", start_s), "-to", format("%.3f", end_s), "-i", path,
            "-vn", "-ac", "1", "-ar", AUDIO_SAMPLE_RATE.to_s, "-c:a", "pcm_s16le", wav
          ]
          _out, _err, status = Open3.capture3(*cmd)
          return nil unless status.success? && File.file?(wav) && File.size(wav) > 44
          return nil if File.size(wav) > MAX_AUDIO_BYTES
          if base64_size(File.size(wav)) > budget
            @media_budget_exhausted = true
            return nil
          end

          encoded = "data:audio/wav;base64,#{Base64.strict_encode64(File.binread(wav))}"
          @media_bytes_used += encoded.bytesize
          encoded
        ensure
          File.delete(wav) if File.exist?(wav)
        end
      end

      private def probe_metadata(ffprobe, path)
        stdout, stderr, status = Open3.capture3(
          ffprobe, "-v", "error", "-print_format", "json", "-show_format", "-show_streams", path
        )
        raise "ffprobe failed: #{truncate(stderr, 200)}" unless status.success?

        parsed = JSON.parse(stdout)
        streams = Array(parsed["streams"])
        video = streams.find { |s| s["codec_type"] == "video" }
        raise "no video stream found" unless video

        num, den = video["r_frame_rate"].to_s.split("/").map(&:to_f)
        fps = den.to_f.zero? ? 0.0 : num / den
        fps = 30.0 if fps <= 0

        {
          "width" => video["width"].to_i,
          "height" => video["height"].to_i,
          "duration_seconds" => parsed.dig("format", "duration").to_f,
          "source_fps" => fps.round(3),
          "has_audio" => streams.any? { |s| s["codec_type"] == "audio" }
        }
      end

      private def write_temp_video(video_base64, mime_type)
        ext = case mime_type.to_s
              when /webm/ then "webm"
              when /quicktime|mov/ then "mov"
              when /matroska/ then "mkv"
              else "mp4"
              end
        path = File.join(Dir.tmpdir, "clacky-video-read-#{Process.pid}-#{SecureRandom.hex(6)}.#{ext}")
        File.binwrite(path, Base64.decode64(video_base64.to_s))
        path
      end

      private def connection
        Faraday.new(url: normalized_base_url) do |f|
          f.options.timeout = REQUEST_TIMEOUT
          f.options.open_timeout = 10
        end
      end

      private def normalized_base_url
        "#{@base_url.to_s.chomp('/')}/"
      end

      private def truncate(text, max)
        s = text.to_s
        s.length <= max ? s : "#{s[0, max]}..."
      end
    end
  end
end
