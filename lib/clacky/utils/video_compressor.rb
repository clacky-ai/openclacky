# frozen_string_literal: true

require "securerandom"
require "tmpdir"
require "fileutils"

module Clacky
  module Utils
    # Re-encodes a video to a small MP4 before it is sent inline to the
    # video-understanding sidecar. A 10 s phone screen recording (888x1486,
    # 120 fps, 4.3 MB) took ~8 min upstream and ended in a 504; the same clip
    # at 30 fps / 720p / crf 28 (126 KB) came back in ~16 s.
    #
    # ffmpeg is optional and every failure falls back to sending the original
    # file: missing binary, spawn error, non-zero exit, timeout, garbage or
    # non-shrinking output. Callers must treat nil as "use the source video".
    module VideoCompressor
      MAX_FPS = 30
      MAX_HEIGHT = 720
      CRF = 28
      PRESET = "faster"
      TIMEOUT_SECONDS = 120

      EXTRA_BIN_DIRS = %w[
        /opt/homebrew/bin
        /usr/local/bin
        /usr/bin
        /opt/local/bin
        /snap/bin
        /home/linuxbrew/.linuxbrew/bin
      ].freeze

      # @return [String, nil] path to an ffmpeg executable, nil when none found
      def self.ffmpeg_path
        @ffmpeg_path ||= find_ffmpeg
      end

      def self.available?
        !ffmpeg_path.nil?
      end

      def self.ffprobe_path
        @ffprobe_path ||= find_ffprobe
      end

      # @return [Boolean, nil] nil when ffprobe is unavailable or fails
      def self.audio_stream?(path)
        binary = ffprobe_path
        return nil unless binary && path && File.file?(path)

        output = IO.popen(
          [binary, "-v", "error", "-select_streams", "a",
           "-show_entries", "stream=index", "-of", "csv=p=0", path],
          err: File::NULL, &:read
        )
        !output.to_s.strip.empty?
      rescue StandardError
        nil
      end

      # @param path [String] source video path
      # @return [String, nil] path of a temporary MP4 owned by the caller, or
      #   nil when compression is unavailable or skipped
      def self.compress(path)
        output = nil
        binary = ffmpeg_path
        return nil unless binary
        return nil unless path && File.file?(path) && File.readable?(path)

        source_size = File.size(path)
        return nil if source_size <= 0

        output = File.join(Dir.tmpdir, "clacky-video-#{Process.pid}-#{SecureRandom.hex(6)}.mp4")
        ok = transcode(binary, path, output) &&
             mp4?(output) &&
             File.size(output) > 0 &&
             File.size(output) < source_size
        if ok
          output
        else
          discard(output)
          nil
        end
      rescue StandardError => e
        Clacky::Logger.warn("video_compressor.failed", error: "#{e.class}: #{e.message}")
        discard(output) if output
        nil
      end

      private_class_method def self.find_ffmpeg
        override = ENV["CLACKY_FFMPEG_PATH"].to_s
        if !override.empty? && File.executable?(override) && !File.directory?(override)
          return override
        end
        find_binary("ffmpeg")
      end

      private_class_method def self.find_ffprobe
        sibling_dirs = ffmpeg_path ? [File.dirname(ffmpeg_path)] : []
        find_binary("ffprobe", sibling_dirs)
      end

      private_class_method def self.find_binary(name, dirs = [])
        exe = RUBY_PLATFORM.match?(/mswin|mingw|cygwin/) ? "#{name}.exe" : name
        dirs = dirs + ENV["PATH"].to_s.split(File::PATH_SEPARATOR) + EXTRA_BIN_DIRS
        dirs.each do |dir|
          next if dir.nil? || dir.empty?
          candidate = File.join(dir, exe)
          begin
            return candidate if File.executable?(candidate) && !File.directory?(candidate)
          rescue StandardError
            next
          end
        end
        nil
      rescue StandardError
        nil
      end

      private_class_method def self.transcode(binary, input, output)
        args = [
          binary, "-nostdin", "-loglevel", "error", "-y",
          "-i", input,
          "-vf", "fps='min(source_fps,#{MAX_FPS})',scale=-2:'min(#{MAX_HEIGHT},ih)'",
          "-c:v", "libx264", "-preset", PRESET, "-crf", CRF.to_s, "-pix_fmt", "yuv420p",
          "-c:a", "aac", "-b:a", "64k",
          "-movflags", "+faststart",
          output
        ]
        pid = Process.spawn(*args, out: File::NULL, err: File::NULL)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT_SECONDS
        loop do
          done = Process.waitpid2(pid, Process::WNOHANG)
          return done[1].success? if done
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            terminate(pid)
            return false
          end
          sleep 0.05
        end
      rescue StandardError
        terminate(pid) if pid
        false
      end

      private_class_method def self.terminate(pid)
        begin
          Process.kill("KILL", pid)
        rescue StandardError
          nil
        end
        begin
          Process.waitpid(pid)
        rescue StandardError
          nil
        end
      end

      # Guards against truncated / non-MP4 output from a broken ffmpeg build.
      private_class_method def self.mp4?(path)
        return false unless File.file?(path) && File.size(path) >= 12
        header = File.binread(path, 12)
        header && header.bytesize >= 8 && header.byteslice(4, 4) == "ftyp"
      rescue StandardError
        false
      end

      private_class_method def self.discard(path)
        FileUtils.rm_f(path)
      rescue StandardError
        nil
      end
    end
  end
end
