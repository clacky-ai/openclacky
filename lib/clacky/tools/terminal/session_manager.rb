# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "securerandom"

module Clacky
  module Tools
    class Terminal < Base
      # In-process registry of interactive PTY sessions.
      #
      # Lifecycle: sessions die with the openclacky process because the child
      # bash is a grandchild of openclacky (PTY.spawn forks then execs), and
      # we also SIGKILL them on interpreter exit via an at_exit hook.
      #
      # Thread-safety: all mutations go through a class-level Mutex.  The
      # reader thread writes to Session#log_io concurrently with the main
      # thread reading log_file, but File IO is append-safe on POSIX so we
      # don't need to lock reads — we just pin them by byte offset.
      #
      # Status values:
      #   "starting" - PTY spawned, setup in progress
      #   "running"  - ready to receive commands
      #   "exited"   - child process ended
      #   "killed"   - we signalled it
      class SessionManager
        Session = Struct.new(
          :id,              # Integer, 1-based unique id within this openclacky process
          :pid,             # Integer, PID of the PTY child
          :command,         # String, original command launched
          :cwd,             # String, working directory at launch
          :started_at,      # Time
          :last_touch,      # Time, refreshed on every read/write/refresh
          :log_file,        # String path, raw PTY output append-only
          :log_io,          # File, write handle owned by reader thread
          :reader,          # IO, PTY read end
          :writer,          # IO, PTY write end
          :reader_thread,   # Thread, reads PTY → log file
          :status,          # "starting" | "running" | "exited" | "killed"
          :exit_code,       # Integer or nil
          :mode,            # "shell" (marker-based) | "raw" (idle-based)
          :marker_token,    # String, unique per-session token for PROMPT_COMMAND
          :marker_regex,    # Regexp, compiled match for marker
          :read_offset,     # Integer, bytes already returned by previous read calls
          :mutex,           # per-session mutex for PTY writes
          :resource_group,   # Optional cgroup for task limits and OOM attribution
          :script_paths,    # Internal script paths for cleanup and output masking
          :shell_name,      # "zsh" | "bash" | "sh" — informs marker syntax & rc reload
          :echo_head,       # String, last `{ CMD` line written; strips its wrapped echo
          keyword_init: true
        )

        # Idle sessions are reclaimed once they have been untouched for this
        # long, but only when the process is near its fd limit — see
        # Terminal#sweep_stale_sessions.
        IDLE_SESSION_TTL  = 600
        FD_PRESSURE_RATIO = 0.7

        @sessions = {}
        @next_id  = 0
        @mutex    = Mutex.new

        class << self
          # Register a new session.  Caller has already spawned the PTY and
          # started the reader thread; we just record the metadata.
          def register(pid:, command:, cwd:, log_file:, log_io:, reader:, writer:,
                       reader_thread:, mode:, marker_token: nil, shell_name: nil, resource_group: nil)
            @mutex.synchronize do
              @next_id += 1
              session = Session.new(
                id: @next_id,
                pid: pid,
                command: command,
                cwd: cwd,
                started_at: Time.now,
                last_touch: Time.now,
                log_file: log_file,
                log_io: log_io,
                reader: reader,
                writer: writer,
                reader_thread: reader_thread,
                status: "starting",
                exit_code: nil,
                mode: mode,
                marker_token: marker_token,
                marker_regex: marker_token ? /__CLACKY_DONE_#{marker_token}_(\d+)__/ : nil,
                read_offset: 0,
                mutex: Mutex.new,
                resource_group: resource_group,
                script_paths: [],
                shell_name: shell_name
              )
              @sessions[session.id] = session
              session
            end
          end

          def get(id)
            @mutex.synchronize { @sessions[id] }
          end

          def list
            refresh_all
            @mutex.synchronize { @sessions.values.sort_by(&:id) }
          end

          # Send signal to child, mark as killed.  Returns the Session, or nil
          # if unknown.
          def kill(id, signal: "TERM")
            session = @mutex.synchronize { @sessions[id] }
            return nil unless session

            begin
              Process.kill(signal, session.pid)
            rescue Errno::ESRCH, Errno::EPERM
              # Already dead — fall through and mark killed.
            end

            @mutex.synchronize do
              if session.status == "starting" || session.status == "running"
                session.status = "killed"
              end
            end
            session
          end

          # Forget a session (after it has been killed/exited).  Does NOT kill
          # the process — callers should kill first.
          def forget(id)
            session = @mutex.synchronize { @sessions.delete(id) }
            cleanup_scripts(session) if session
          end

          # Cleanup must never replace the command's result with an unlink error.
          def cleanup_scripts(session)
            # The reader may clean up before buffered output is packaged.
            # Preserve paths so error messages can still mask internal filenames.
            Array(session.script_paths).each do |path|
              begin
                File.unlink(path)
              rescue SystemCallError
                # Best effort; retain the path for a later cleanup attempt.
              end
            end
          end

          # Refresh status of one session in-place (mutex-held).
          private def refresh_locked(session)
            return unless session.status == "starting" || session.status == "running"

            # Probe the child with kill(0).
            begin
              Process.kill(0, session.pid)
            rescue Errno::ESRCH
              session.status = "exited"
            rescue Errno::EPERM
              # Process exists but owned by someone else; keep as-is.
            end
          end

          def refresh_all
            @mutex.synchronize do
              @sessions.each_value { |s| refresh_locked(s) }
            end
          end

          def refresh(id)
            @mutex.synchronize do
              session = @sessions[id]
              if session
                refresh_locked(session)
                session.last_touch = Time.now
              end
              session
            end
          end

          # Mark running (called by the Terminal action after setup completes).
          def mark_running(id)
            @mutex.synchronize do
              session = @sessions[id]
              if session && session.status == "starting"
                session.status = "running"
                session.last_touch = Time.now
              end
            end
          end

          def advance_offset(id, new_offset)
            @mutex.synchronize do
              s = @sessions[id]
              if s
                s.read_offset = new_offset
                s.last_touch = Time.now
              end
            end
          end

          # Running sessions untouched for longer than ttl. Returned outside
          # the lock so the caller can perform slow teardown.
          def stale_sessions(ttl: IDLE_SESSION_TTL)
            cutoff = Time.now - ttl
            @mutex.synchronize do
              @sessions.values.select do |s|
                s.status == "running" && s.last_touch && s.last_touch < cutoff
              end
            end
          end

          # Take ownership of a stale session, or nil if someone else got there
          # first or it has been used since the caller's snapshot. Teardown is
          # slow (signals, sleeps, fd closes), so candidates must be re-checked
          # under the lock and marked before releasing it — otherwise a session
          # that a `continue` just touched gets killed mid-command, and two
          # concurrent sweeps tear down the same shell twice.
          def claim_stale(id, ttl: IDLE_SESSION_TTL)
            cutoff = Time.now - ttl
            @mutex.synchronize do
              session = @sessions[id]
              return nil unless session
              return nil unless session.status == "running"
              return nil if session.last_touch.nil? || session.last_touch >= cutoff

              session.status = "killed"
              session
            end
          end

          # Fds held by this process, or nil when the platform exposes no
          # per-process fd table.
          def open_fd_count
            dir = File.directory?("/proc/self/fd") ? "/proc/self/fd" : "/dev/fd"
            Dir.children(dir).size
          rescue StandardError
            nil
          end

          # True when the process is close enough to its fd limit that idle
          # sessions must be reclaimed. When the fd count or the limit cannot be
          # read this returns true on every call, so reclamation runs before
          # every new command rather than once. Candidates are still bounded by
          # IDLE_SESSION_TTL, so only sessions idle past the TTL are ever
          # touched — losing the guard must not silently disable reclamation
          # and bring back the fd exhaustion it exists to prevent.
          def fd_pressure?(ratio: FD_PRESSURE_RATIO)
            used = open_fd_count
            return true if used.nil?

            soft_limit = Process.getrlimit(:NOFILE).first
            return true unless soft_limit.is_a?(Integer) && soft_limit > 0

            used >= (soft_limit * ratio).to_i
          rescue StandardError
            true
          end

          def log_dir
            @log_dir ||= begin
              dir = File.join(Dir.tmpdir, "clacky-terminals-#{Process.pid}")
              FileUtils.mkdir_p(dir)
              dir
            end
          end

          def allocate_log_file
            @mutex.synchronize do
              next_id = @next_id + 1
              File.join(log_dir, "#{next_id}.log")
            end
          end

          # Kill every live session and close any open fds. Called from at_exit.
          def kill_all!
            (@sessions.values rescue []).each do |s|
              begin
                Process.kill("KILL", s.pid) unless %w[exited killed].include?(s.status.to_s)
              rescue StandardError
                # ignore
              end
              s.log_io&.close rescue nil
              s.writer&.close rescue nil
              s.reader&.close rescue nil
              cleanup_scripts(s)
            end
          end

          # Test-only: clear state without killing processes.
          def reset!
            @mutex.synchronize do
              @sessions.clear
              @next_id = 0
              @log_dir = nil
            end
          end
        end
      end
    end
  end
end

# Ensure orphaned PTY children are reaped even on unclean exit.
at_exit do
  begin
    Clacky::Tools::Terminal::SessionManager.kill_all!
  rescue StandardError
    # never raise out of at_exit
  end
end
