# frozen_string_literal: true

require "base64"

module Clacky
  module Utils
    # Prevents the computer from idle-sleeping while a task is running.
    #
    # One helper child process is shared by the whole Ruby process: the first
    # task to acquire starts it, the last release stops it. The helper bounds
    # its own lifetime to IDLE_TIMEOUT_SECONDS (macOS: `caffeinate -t`; WSL: a
    # PowerShell watchdog loop), and heartbeat extends that deadline at most
    # once per RENEW_INTERVAL_SECONDS across all sessions. A frozen Ruby
    # process stops renewing and sleep comes back on its own; a killed one
    # makes the helper exit immediately (macOS: `-w <pid>`; WSL: stdin EOF).
    # Only macOS and WSL (Windows) are supported; elsewhere this is a no-op.
    module KeepAwake
      IDLE_TIMEOUT_SECONDS   = 1800
      RENEW_INTERVAL_SECONDS = 600

      # ES_CONTINUOUS | ES_SYSTEM_REQUIRED: keep the system awake while
      # allowing the display to sleep as usual.
      WIN_KEEP_AWAKE_FLAGS = 0x80000001

      MUTEX = Mutex.new

      # WSL watchdog: sets the execution state once, then exits on stdin EOF
      # (the Ruby process is gone) or after IDLE_TIMEOUT_SECONDS without a
      # renewal line from heartbeat.
      WSL_SCRIPT = <<~PS1
        Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class ClackyKeepAwake { [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags); }'
        [void][ClackyKeepAwake]::SetThreadExecutionState(%d)
        $reader = [System.IO.StreamReader]::new([Console]::OpenStandardInput())
        $last = [DateTime]::UtcNow
        $read = $reader.ReadLineAsync()
        while ($true) {
          if ($read.Wait(500)) {
            $line = $read.Result
            if ($null -eq $line) { break }
            $last = [DateTime]::UtcNow
            $read = $reader.ReadLineAsync()
          }
          if (([DateTime]::UtcNow - $last).TotalSeconds -ge %d) { break }
        }
      PS1

      class << self
        def supported?
          %i[macos wsl].include?(EnvironmentDetector.os_type)
        end

        # Register a running task. Nested and parallel tasks are reference
        # counted; pair every call with #release.
        def acquire
          return unless supported?

          MUTEX.synchronize do
            @holders = @holders.to_i + 1
            start_helper_locked if @helper.nil?
          end
        end

        # Extend the helper's lifetime, throttled globally so any number of
        # parallel sessions still renews at most once per interval.
        def heartbeat
          return if @holders.to_i <= 0
          return if @renewed_at && monotonic_now - @renewed_at < RENEW_INTERVAL_SECONDS

          MUTEX.synchronize do
            return if @holders.to_i <= 0
            return if @renewed_at && monotonic_now - @renewed_at < RENEW_INTERVAL_SECONDS
            renew_helper_locked
          end
        end

        # Unregister one running task; the helper stops when none remain.
        def release
          MUTEX.synchronize do
            return if @holders.to_i <= 0
            @holders -= 1
            stop_helper_locked if @holders <= 0
          end
        end

        private def start_helper_locked
          @renewed_at = monotonic_now
          @helper = EnvironmentDetector.os_type == :wsl ? spawn_wsl_helper : spawn_macos_helper
          true
        rescue StandardError => e
          # Stamp the attempt so a broken environment (no caffeinate, no
          # powershell.exe) is retried at the next interval, not every step.
          Clacky::Logger.warn("[KeepAwake] failed to start helper: #{e.class}: #{e.message}")
          false
        end

        private def renew_helper_locked
          if @helper && @helper[:type] == :wsl
            begin
              @helper[:io].write("1\n")
              @renewed_at = monotonic_now
              return
            rescue Errno::EPIPE, IOError
              # Helper died (e.g. killed externally); fall through to respawn.
              stop_helper_locked
            end
          end

          # Start the replacement before stopping the old helper so coverage
          # has no gap. On failure keep the old one, which still has whatever
          # lifetime is left.
          old = @helper
          return unless start_helper_locked
          stop_helper(old) if old
        end

        private def stop_helper_locked
          stop_helper(@helper)
          @helper = nil
          @renewed_at = nil
        end

        private def stop_helper(helper)
          return unless helper

          begin
            helper[:io].close if helper[:io] && !helper[:io].closed?
          rescue StandardError
            nil
          end
          Process.kill("TERM", helper[:pid])
        rescue StandardError
          nil
        end

        private def spawn_macos_helper
          pid = Process.spawn(
            "caffeinate", "-i",
            "-t", IDLE_TIMEOUT_SECONDS.to_s,
            "-w", Process.pid.to_s,
            out: File::NULL, err: File::NULL
          )
          Process.detach(pid)
          { type: :macos, pid: pid }
        end

        private def spawn_wsl_helper
          script = format(WSL_SCRIPT, WIN_KEEP_AWAKE_FLAGS, IDLE_TIMEOUT_SECONDS)
          encoded = Base64.strict_encode64(script.encode("UTF-16LE"))
          read_io, write_io = IO.pipe
          write_io.sync = true
          pid = Process.spawn(
            "powershell.exe", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden",
            "-EncodedCommand", encoded,
            in: read_io, out: File::NULL, err: File::NULL, close_others: true
          )
          read_io.close
          Process.detach(pid)
          { type: :wsl, pid: pid, io: write_io }
        rescue StandardError
          read_io.close if read_io && !read_io.closed?
          write_io.close if write_io && !write_io.closed?
          raise
        end

        private def monotonic_now
          Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end
      end
    end
  end
end
