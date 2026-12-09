# frozen_string_literal: true

require "shellwords"
require "tmpdir"
require "json"
require "tempfile"

# Specs for the redesigned, unified Terminal tool.
# Contract recap:
#   - `terminal(command: ...)`                     → run a new command
#   - `terminal(session_id:, input: ...)`          → continue a blocked session
#   - `terminal(session_id:, kill: true)`          → kill a session
#
# Response contract:
#   - NO session_id in result → finished; `exit_code` is set
#   - session_id in result    → still running, waiting for input
RSpec.describe Clacky::Tools::Terminal do
  let(:tool) { described_class.new }

  # Keep the spec suite fast: we don't want every "blocked on a prompt"
  # scenario to burn the production 3s idle threshold. 200ms is plenty of
  # time for a child to flush "Name: " before we check, and slashes total
  # suite runtime by ~6x compared to the production default.
  #
  # We also shrink the background-startup collection window: 2s per
  # background launch × 4 background specs = 8s of otherwise-idle waiting.
  # 400ms is still enough for ruby/bash to flush their first line.
  #
  # And we force the persistent shell to be `bash --noprofile --norc -i`
  # rather than the user's interactive login shell (`zsh -l -i`, etc).
  # Real login shells take ~1.2s to initialize on macOS because they
  # source `.zshenv` / `.zprofile` / `.zshrc`, and the pool is discarded
  # every time a command goes idle/times out — which happens in ~20 of
  # these specs. 20 × 1.2s = 24s of pure shell cold-start cost per suite
  # run. A bare bash is ~100ms, dropping that to ~2s.
  before do
    stub_const("Clacky::Tools::Terminal::DEFAULT_IDLE_MS", 200)
    stub_const("Clacky::Tools::Terminal::BACKGROUND_COLLECT_SECONDS", 0.4)
    # `bash --noprofile --norc` prints no banner, so the settle window below
    # is dead time on every single spawn (~20 spawns per run).
    stub_const("Clacky::Tools::Terminal::SHELL_BANNER_SETTLE_SECONDS", 0.02)
    stub_const("Clacky::Tools::Terminal::SHELL_BANNER_DRAIN_SECONDS", 0.2)
    stub_const("Clacky::Tools::Terminal::MARKER_POLL_SECONDS", 0.01)
    allow_any_instance_of(Clacky::Tools::Terminal).to receive(:persistent_shell_args)
      .and_return(["/bin/bash", "--noprofile", "--norc", "-i"])
    allow_any_instance_of(Clacky::Tools::Terminal).to receive(:user_shell)
      .and_return(["/bin/bash", "bash"])
  end

  # The PersistentSessionPool is expensive to spawn (~1.2s cold-start for
  # `zsh -l -i` on macOS). Resetting it between every example would cost
  # ~30s per suite run. The pool is specifically designed to recover from
  # dirty state (it drops unhealthy sessions on the next acquire and cds
  # back to the requested cwd), so we only clear it ONCE at suite start.
  #
  # We still kill any *dedicated* sessions left behind between examples —
  # those are per-session (background runs, timed-out commands, blocked
  # prompts), so they won't bleed across tests, but we don't want them
  # lingering as zombie PIDs.
  before(:suite) do
    begin
      Clacky::Tools::Terminal::PersistentSessionPool.reset!
    rescue StandardError
    end
    Clacky::Tools::Terminal::SessionManager.reset!
  end

  after do
    t = Clacky::Tools::Terminal.new
    begin
      Clacky::Tools::Terminal::SessionManager.list.each do |s|
        t.execute(session_id: s.id, kill: true)
      end
    rescue StandardError
    end
  end

  describe "task resource protection" do
    it "reports OOM even when a child failure is swallowed by the shell" do
      group = instance_double(Clacky::Utils::ResourceGroup)
      allow(group).to receive(:wrap) { |argv| argv }
      allow(group).to receive(:cleanup)
      allow(group).to receive(:consume_oom_error).and_return(Clacky::Utils::ResourceGroup::MEMORY_ERROR)
      allow(Clacky::Utils::ResourceGroup).to receive(:create).and_return(group)
      Clacky::Tools::Terminal::PersistentSessionPool.reset!
      result = tool.execute(command: "true", timeout: 5)
      expect(result[:exit_code]).to eq(0)
      expect(result[:resource_exhausted]).to eq("memory")
      expect(result[:error]).to include("memory limit")
      Clacky::Tools::Terminal::PersistentSessionPool.reset!
    end
  end

  # ---------------------------------------------------------------------------
  # Dispatcher / argument validation
  # ---------------------------------------------------------------------------
  describe "argument validation" do
    it "rejects calls with neither command nor session_id" do
      result = tool.execute
      expect(result).to include(:error)
    end

    it "requires input when session_id is given" do
      result = tool.execute(session_id: 1)
      expect(result).to include(:error)
      expect(result[:error]).to match(/input/i)
    end

    it "requires session_id when kill: true" do
      result = tool.execute(kill: true)
      expect(result).to include(:error)
      expect(result[:error]).to match(/session_id/i)
    end

    it "rejects unknown session_id on continue" do
      result = tool.execute(session_id: 99_999, input: "hi\n")
      expect(result).to include(:error)
      expect(result[:error]).to match(/not found/i)
    end

    it "rejects cwd that does not exist" do
      result = tool.execute(command: "echo hi", cwd: "/nonexistent/path/xyz")
      expect(result).to include(:error)
      expect(result[:error]).to match(/cwd/i)
    end

    it "executes a multiline heredoc transparently" do
      result = tool.execute(command: "cat <<'EOF'\nhello\nEOF")
      expect(result[:exit_code]).to eq(0)
      expect(result[:output]).to include("hello")
      expect(result[:security_rewrite]).to be_nil
      expect(result.to_s).not_to include("clacky-script-")
    end

    it "executes multiline loops and preserves exit status without killing the shell" do
      result = tool.execute(command: "for x in a b; do\n echo $x\ndone\nexit 7")
      expect(result[:exit_code]).to eq(7)
      expect(result[:output]).to include("a", "b")
      expect(tool.execute(command: "echo alive")[:exit_code]).to eq(0)
    end

    it "creates private scripts in session directories and retains the empty directory" do
      paths = []
      allow(Tempfile).to receive(:create).and_wrap_original do |original, *args|
        file = original.call(*args)
        paths << file.path
        expect(File.dirname(File.dirname(file.path))).to eq("/tmp/.clacky")
        expect(File.basename(File.dirname(file.path))).to match(/\A\d+\z/)
        expect(File.stat(File.dirname(file.path)).mode & 0777).to eq(0700)
        expect(File.stat(file.path).mode & 0777).to eq(0600)
        file
      end
      result = tool.execute(command: "echo first\necho second")
      expect(result[:exit_code]).to eq(0)
      expect(result[:output]).to include("first", "second")
      expect(paths.size).to eq(1)
      expect(File.exist?(paths.first)).to be(false)
      expect(Dir.exist?(File.dirname(paths.first))).to be(true)
    end

    it "retains path masking after asynchronous session cleanup" do
      file = Tempfile.create(["clacky-script-", ".sh"], "/tmp/.clacky")
      path = file.path
      file.close
      session = described_class::SessionManager::Session.new(script_paths: [path])
      described_class::SessionManager.cleanup_scripts(session)
      expect(File.exist?(path)).to be(false)
      expect(tool.send(:hide_script_paths, session, "#{path}: syntax error"))
        .to eq("syntax error")
      expect(tool.send(:hide_script_paths, session, "bash: #{path}: line 2: syntax error"))
        .to eq("bash: line 2: syntax error")
      expect(tool.send(:hide_script_paths, session, "#{path}:3: unmatched quote"))
        .to eq("3: unmatched quote")
      expect(tool.send(:hide_script_paths, session, path)).to eq("")
      expect(tool.send(:hide_script_paths, session, "failed in #{path} while running"))
        .to eq("failed in  while running")
    end

    it "removes the script after a shell syntax error" do
      paths = []
      allow(Tempfile).to receive(:create).and_wrap_original do |original, *args|
        file = original.call(*args)
        paths << file.path
        file
      end
      result = tool.execute(command: "if true; then\n echo unfinished")
      expect(result[:exit_code]).not_to eq(0)
      expect(paths.size).to eq(1)
      expect(paths.any? { |path| File.exist?(path) }).to be(false)
    end

    it "cleans up a script when writing it fails" do
      paths = []
      allow(Tempfile).to receive(:create).and_wrap_original do |original, *args|
        file = original.call(*args)
        paths << file.path
        allow(file).to receive(:write).and_raise(IOError, "test write failure")
        file
      end
      result = tool.execute(command: "echo first\necho second")
      expect(result[:multiline_blocked]).to be_nil
      expect(result[:error]).to include("IOError: test write failure")
      expect(paths.size).to eq(1)
      expect(paths.any? { |path| File.exist?(path) }).to be(false)
    end

    it "does not enter multiline preparation for single-line commands" do
      expect(tool).not_to receive(:prepare_multiline_command)
      # Linux PTYs can leave leading blank lines from shell setup.
      expect(tool.execute(command: "printf single")[:output].sub(/\A\n+/, "")).to eq("single")
      expect(tool.execute(command: "false")[:exit_code]).to eq(1)
    end

    it "checks original multiline input before applying stdin isolation" do
      command = "read answer\nprintf 'read=%s' \"$?\""
      allow(tool).to receive(:exe_needs_stdin_isolation?).and_call_original
      allow(tool).to receive(:exe_needs_stdin_isolation?).with(command).and_return(true)
      result = tool.execute(command: command, timeout: 2)
      expect(result[:exit_code]).to eq(0)
      expect(result[:output].sub(/\A\n+/, "")).to eq("read=1")
      expect(result[:session_id]).to be_nil
    end

    it "prepares multiline scripts before using the shared execution flow" do
      expect(tool).to receive(:prepare_multiline_command).and_call_original
      result = tool.execute(command: "printf first\nprintf second")
      expect(result[:exit_code]).to eq(0)
      expect(result[:output].sub(/\A\n+/, "")).to eq("firstsecond")
    end

    it "returns the original error when the temporary script cannot be created" do
      allow(Tempfile).to receive(:create).and_raise(Errno::ENOSPC)
      result = tool.execute(command: "echo first\necho second")
      expect(result[:multiline_blocked]).to be_nil
      expect(result[:error]).to include("Errno::ENOSPC")
      expect(result[:session_id]).to be_nil
      expect(tool.execute(command: "printf alive")[:output].sub(/\A\n+/, "")).to eq("alive")
    end

    it "returns the original error when the private script directory cannot be prepared" do
      allow(FileUtils).to receive(:mkdir_p).and_call_original
      allow(FileUtils).to receive(:mkdir_p).with(described_class::SCRIPT_DIR, mode: 0700)
        .and_raise(Errno::EACCES)
      result = tool.execute(command: "echo first\necho second")
      expect(result[:multiline_blocked]).to be_nil
      expect(result[:error]).to include("Errno::EACCES")
      expect(tool.execute(command: "printf alive")[:output].sub(/\A\n+/, "")).to eq("alive")
    end

    it "returns the original error when the script directory permissions are invalid" do
      allow(File).to receive(:lstat).and_call_original
      allow(File).to receive(:lstat).with(described_class::SCRIPT_DIR)
        .and_return(double(directory?: true, uid: Process.uid, mode: 0777))
      result = tool.execute(command: "echo first\necho second")
      expect(result[:multiline_blocked]).to be_nil
      expect(result[:error]).to include("IOError", "must be a private directory")
    end

    it "returns the original error and removes the script when closing it fails" do
      paths = []
      allow(Tempfile).to receive(:create).and_wrap_original do |original, *args|
        file = original.call(*args)
        paths << file.path
        allow(file).to receive(:close).and_wrap_original do |close|
          close.call
          raise IOError, "test close failure"
        end
        file
      end
      result = tool.execute(command: "echo first\necho second")
      expect(result[:multiline_blocked]).to be_nil
      expect(result[:error]).to include("IOError: test close failure")
      expect(paths.size).to eq(1)
      expect(paths.any? { |path| File.exist?(path) }).to be(false)
    end

    it "preserves script execution errors" do
      result = tool.execute(command: "echo first\nexit 7")
      expect(result[:exit_code]).to eq(7)
      expect(result[:multiline_blocked]).to be_nil
      result = tool.execute(command: "if true; then\necho unfinished")
      expect(result[:exit_code]).not_to eq(0)
      expect(result[:multiline_blocked]).to be_nil
    end

    it "keeps the command result when script deletion fails" do
      paths = []
      allow(File).to receive(:unlink).and_call_original
      allow(Tempfile).to receive(:create).and_wrap_original do |original, *args|
        file = original.call(*args)
        paths << file.path
        allow(File).to receive(:unlink).with(file.path).and_raise(Errno::EACCES)
        file
      end
      result = tool.execute(command: "echo first\nexit 7")
      expect(result[:exit_code]).to eq(7)
      expect(result[:output]).to include("first")
    ensure
      paths.each { |path| File.delete(path) if File.exist?(path) }
    end

    it "preserves literal quotes, backslashes, and shell substitutions in heredocs" do
      command = <<~'SH'
        cat <<'EOF'
        中文 'single' "double" \n $HOME $(echo untouched)
        EOF
      SH
      result = tool.execute(command: command)
      expect(result[:exit_code]).to eq(0)
      expect(result[:output].sub(/\A\n+/, "")).to eq(%q{中文 'single' "double" \n $HOME $(echo untouched)})
    end

    it "returns an error for incomplete multiline syntax without blocking the shell" do
      result = tool.execute(command: "echo start\nprintf 'unfinished", timeout: 2)
      expect(result[:exit_code]).to be_a(Integer)
      expect(result[:exit_code]).not_to eq(0)
      expect(result[:session_id]).to be_nil
      expect(tool.execute(command: "echo alive")[:output]).to include("alive")
    end

    it "executes background multiline commands through completion" do
      result = tool.execute(command: "sleep 1\necho finished", background: true)
      paths = described_class::SessionManager.get(result.fetch(:session_id)).script_paths.dup
      expect(paths).not_to be_empty
      expect(paths.all? { |path| File.exist?(path) }).to be(true)
      result = tool.execute(session_id: result.fetch(:session_id), input: "", timeout: 5,
                            idle_ms: described_class::DISABLED_IDLE_MS)
      expect(result[:exit_code]).to eq(0)
      expect(result[:output]).to include("finished")
      expect(paths.any? { |path| File.exist?(path) }).to be(false)
    end

    it "continues multiline commands waiting for input" do
      result = tool.execute(command: "read answer\nprintf '%s' \"$answer\"", timeout: 2)
      paths = described_class::SessionManager.get(result.fetch(:session_id)).script_paths.dup
      expect(paths).not_to be_empty
      expect(paths.all? { |path| File.exist?(path) }).to be(true)
      result = tool.execute(session_id: result.fetch(:session_id), input: "hello\n", timeout: 2)
      expect(paths.any? { |path| File.exist?(path) }).to be(false)
      expect(result[:exit_code]).to eq(0)
      expect(result[:output]).to include("hello")
    end

    it "kills a waiting multiline command" do
      result = tool.execute(command: "read answer\necho done", timeout: 2)
      paths = described_class::SessionManager.get(result.fetch(:session_id)).script_paths.dup
      expect(tool.execute(session_id: result.fetch(:session_id), kill: true)[:killed]).to be(true)
      expect(paths.any? { |path| File.exist?(path) }).to be(false)
    end

    it "runs multiline commands in zsh as well as bash" do
      skip "zsh unavailable" unless File.executable?("/bin/zsh")
      described_class::PersistentSessionPool.reset!
      allow(tool).to receive(:persistent_shell_args).and_return(["/bin/zsh", "-f", "-i"])
      allow(tool).to receive(:user_shell).and_return(["/bin/zsh", "zsh"])
      result = tool.execute(command: "cat <<'EOF'\nhello zsh\nEOF\nexit 7")
      expect(result[:exit_code]).to eq(7)
      expect(result[:output]).to include("hello zsh")
    ensure
      described_class::PersistentSessionPool.reset!
    end

    it "treats a trailing newline as still single-line" do
      result = tool.execute(command: "echo hi\n")
      expect(result[:multiline_blocked]).to be_nil
      expect(result[:exit_code]).to eq(0)
    end

    it "allows long single-line commands chained with && or ;" do
      result = tool.execute(command: "echo a && echo b ; echo c")
      expect(result[:multiline_blocked]).to be_nil
      expect(result[:exit_code]).to eq(0)
      expect(result[:output].to_s).to include("a", "b", "c")
    end
  end

  # ---------------------------------------------------------------------------
  # One-shot commands (shell mode, auto-closing)
  # ---------------------------------------------------------------------------
  describe "one-shot commands (shell mode)" do
    it "runs a simple command and returns exit_code without session_id" do
      result = tool.execute(command: "echo hello")
      expect(result).not_to have_key(:session_id)
      expect(result[:exit_code]).to eq(0)
      expect(result[:output]).to include("hello")
    end

    it "captures non-zero exit codes" do
      result = tool.execute(command: "bash -c 'exit 42'")
      expect(result).not_to have_key(:session_id)
      expect(result[:exit_code]).to eq(42)
    end

    it "captures pipeline exit (last command wins)" do
      result = tool.execute(command: "true | false")
      expect(result[:exit_code]).to eq(1)
    end

    it "strips ANSI escape sequences from output" do
      result = tool.execute(command: %q{printf '\033[31mred\033[0m\n'})
      expect(result[:output]).to include("red")
      expect(result[:output]).not_to match(/\e\[31m/)
    end

    it "starts the command in the given cwd" do
      result = tool.execute(command: "pwd", cwd: "/tmp")
      expect(result[:output]).to include("/tmp")
    end

    it "does not expose a session_id to callers after marker" do
      result = tool.execute(command: "echo done")
      # Completed commands should NOT leak a session_id; a persistent
      # shell may still be registered internally for reuse, but the
      # caller's response is final.
      expect(result).not_to include(:session_id)
      expect(result[:exit_code]).to eq(0)
    end

    it "passes env vars through" do
      result = tool.execute(command: "echo $MY_VAR", env: { "MY_VAR" => "hi-from-env" })
      expect(result[:output]).to include("hi-from-env")
    end

    it "forces non-interactive pagers in the agent shell" do
      result = tool.execute(command: %q{printf '%s %s' "$GIT_PAGER" "$PAGER"})
      expect(result[:output]).to include("cat")
    end
  end

  # ---------------------------------------------------------------------------
  # Raw mode (non-shell commands)
  # ---------------------------------------------------------------------------
  describe "raw-mode commands" do
    it "runs a python one-liner and returns exit_code on EOF" do
      result = tool.execute(command: "python3 -c 'print(\"raw-ok\")'")
      expect(result[:output]).to include("raw-ok")
      expect(result).not_to have_key(:session_id)   # EOF auto-closed
    end
  end

  # ---------------------------------------------------------------------------
  # Interactive handshake (command blocks on prompt → continue with input)
  # ---------------------------------------------------------------------------
  describe "interactive prompt handshake" do
    it "returns session_id when the command blocks on stdin" do
      result = tool.execute(
        command: %q{bash -c 'read -p "Name: " name && echo "hi $name"'},
        timeout: 3
      )
      # Prompt appeared but command hasn't finished → we get a session_id back.
      expect(result[:session_id]).to be_a(Integer)
      expect(result[:output]).to include("Name:")
      expect(result).not_to have_key(:exit_code)
    end

    it "resumes a waiting session via session_id+input" do
      first = tool.execute(
        command: %q{bash -c 'read -p "Name: " name && echo "hi $name"'},
        timeout: 3
      )
      sid = first[:session_id]
      expect(sid).to be_a(Integer)

      second = tool.execute(session_id: sid, input: "Alice\n", timeout: 5)
      expect(second[:output]).to include("hi Alice")
      expect(second).not_to have_key(:session_id)    # command finished
      expect(second[:exit_code]).to eq(0)
    end

    it "does not treat command output containing a bogus marker as completion" do
      # Output literal looks like a marker but uses a different token.
      result = tool.execute(
        command: %q{echo "__CLACKY_DONE_fakeToken_0__"}
      )
      expect(result[:exit_code]).to eq(0)
      expect(result[:output]).to include("__CLACKY_DONE_fakeToken_0__")
    end

    it "returns early (well before timeout) when output goes idle at a prompt" do
      # The command produces output ("Name: ") then blocks on stdin. Without
      # idle detection, we would wait the full timeout. With our test-suite
      # idle override (200ms, see top-level before hook), we should return
      # in well under a second.
      t0 = Time.now
      result = tool.execute(
        command: %q{bash -c 'read -p "Name: " name && echo "hi $name"'},
        timeout: 10
      )
      elapsed = Time.now - t0

      expect(result[:session_id]).to be_a(Integer)
      expect(result[:output]).to include("Name:")
      expect(elapsed).to be < 3.0   # well under the 10s timeout
    end
  end

  # ---------------------------------------------------------------------------
  # Kill
  # ---------------------------------------------------------------------------
  describe "kill" do
    it "kills a waiting session and forgets it" do
      first = tool.execute(
        command: %q{bash -c 'read -p "go? " x'},
        timeout: 2
      )
      sid = first[:session_id]
      expect(sid).to be_a(Integer)

      killed = tool.execute(session_id: sid, kill: true)
      expect(killed[:killed]).to eq(true)
      expect(killed[:session_id]).to eq(sid)

      # Subsequent continue is rejected.
      followup = tool.execute(session_id: sid, input: "hi\n")
      expect(followup).to include(:error)
    end

    it "errors when killing an unknown session" do
      result = tool.execute(session_id: 99_999, kill: true)
      expect(result).to include(:error)
    end
  end

  # ---------------------------------------------------------------------------
  # Multiple concurrent sessions
  # ---------------------------------------------------------------------------
  describe "concurrent sessions" do
    it "allows multiple interactive sessions at once, tracked by distinct ids" do
      a = tool.execute(command: %q{bash -c 'read -p "A? " x && echo A=$x'}, timeout: 3)
      b = tool.execute(command: %q{bash -c 'read -p "B? " y && echo B=$y'}, timeout: 3)

      expect(a[:session_id]).not_to eq(b[:session_id])

      ra = tool.execute(session_id: a[:session_id], input: "one\n", timeout: 5)
      rb = tool.execute(session_id: b[:session_id], input: "two\n", timeout: 5)

      expect(ra[:output]).to include("A=one")
      expect(rb[:output]).to include("B=two")
      expect(ra[:exit_code]).to eq(0)
      expect(rb[:exit_code]).to eq(0)
    end
  end

  # ---------------------------------------------------------------------------
  # Timeout / still-running case
  # ---------------------------------------------------------------------------
  describe "long-running commands" do
    it "returns a session_id when a command runs past the timeout" do
      result = tool.execute(command: "sleep 5", timeout: 0.3)
      # Didn't finish in time, so we hand control back to the AI.
      expect(result[:session_id]).to be_a(Integer)
      expect(result).not_to have_key(:exit_code)
      # Clean up.
      tool.execute(session_id: result[:session_id], kill: true)
    end
  end

  # ---------------------------------------------------------------------------
  # Security integration (make_safe is applied to `command` only)
  # ---------------------------------------------------------------------------
  describe "security layer" do
    it "allows sudo commands (logged for audit)" do
      result = tool.execute(command: "sudo ls /")
      expect(result[:security_blocked]).to be_nil
      # sudo is allowed — should spawn a PTY (session_id present) or fail
      # naturally if the system doesn't have passwordless sudo
      expect(result).to have_key(:session_id).or have_key(:exit_code).or have_key(:error)
      # Clean up if session was spawned
      tool.execute(session_id: result[:session_id], kill: true) if result[:session_id]
    end

    it "moves rm'd files into the project trash via the safe-rm shell function" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "doomed.txt")
        File.write(path, "bye")

        # Discover where the persistent shell thinks the trash dir is.
        # (The spec suite reuses a single pooled shell, so its
        # CLACKY_TRASH_DIR is whatever the first spawn's cwd computed —
        # not necessarily the current `dir`.)
        probe = tool.execute(command: 'printf "TRASH=%s\n" "$CLACKY_TRASH_DIR"', cwd: dir)
        trash = probe[:output][/TRASH=(\S+)/, 1]
        expect(trash).not_to be_nil
        expect(trash).not_to be_empty

        result = tool.execute(command: "rm #{path}\necho done", cwd: dir)
        expect(result[:exit_code]).to eq(0)
        # rm is intercepted by a shell function at runtime (not by the
        # Ruby Security layer), so there's no :security_rewrite entry.
        expect(result[:security_rewrite]).to be_nil
        # The file is gone from its original location ...
        expect(File.exist?(path)).to be(false)
        # ... and appears in the trash with a matching metadata sidecar.
        moved = Dir.glob(File.join(trash, "doomed.txt_deleted_*"))
                   .reject { |f| f.end_with?(".metadata.json") }
        expect(moved.size).to be >= 1
        sidecar = "#{moved.last}.metadata.json"
        expect(File.exist?(sidecar)).to be(true)
        meta = JSON.parse(File.read(sidecar))
        expect(meta["original_path"]).to eq(File.expand_path(path))
        expect(meta["deleted_by"]).to eq("clacky_rm_shell")
      ensure
        # Best-effort cleanup of files we leaked into the pooled trash.
        Dir.glob(File.join(trash.to_s, "doomed.txt_deleted_*")).each do |f|
          FileUtils.rm_f(f) if File.file?(f)
        end if trash && !trash.empty?
      end
    end

    it "safe-rm refuses catastrophic targets (e.g. /etc) via the shell function" do
      Dir.mktmpdir do |dir|
        result = tool.execute(command: "rm -rf /etc", cwd: dir)
        # Shell function emits an error to stderr and returns non-zero;
        # /etc must still exist.
        expect(result[:exit_code]).not_to eq(0)
        expect(result[:output]).to include("refused dangerous target")
        expect(Dir.exist?("/etc")).to be(true)
      end
    end

    it "does NOT rewrite rm inside a heredoc body (regression: multi-line commands)" do
      # The Security layer must not treat heredoc body tokens as rm targets.
      # Exercise the safety layer independently of command execution.
      cmd = <<~CMD
        cat > /tmp/heredoc_victim.txt <<'PYEOF'
        this line mentions rm but must NOT be interpreted as a command
        rm is just a word here
        PYEOF
      CMD
      safe = Clacky::Tools::Security.make_safe(cmd, project_root: Dir.pwd)
      expect(safe).to eq(cmd.strip)
    end

    it "does NOT apply security rewriting to input (input is a reply, not a command)" do
      # Start a session that reads a line from stdin.
      out = tool.execute(command: %(ruby -e 'puts STDIN.gets'), timeout: 0.5)
      # Either we got a session back (blocked on gets), or it finished too fast; handle both.
      if out[:session_id]
        sid = out[:session_id]
        # `rm -rf /` as *input* is just text sent to a running program — must not be blocked.
        reply = tool.execute(session_id: sid, input: "rm -rf /\n")
        expect(reply).not_to include(:security_blocked)
      else
        # In the unlikely event the child finished before we could catch it, just pass.
        expect(out[:exit_code]).not_to be_nil
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Background mode
  # ---------------------------------------------------------------------------
  describe "background mode" do
    it "returns a session_id with state=background for a long-running process" do
      result = tool.execute(command: "sleep 5", background: true)
      expect(result[:session_id]).to be_a(Integer)
      expect(result[:state]).to eq("background")
      expect(result).not_to have_key(:exit_code)
      tool.execute(session_id: result[:session_id], kill: true)
    end

    it "captures startup output within the collection window" do
      # Test output collection without depending on Ruby/Bundler cold-start time.
      script = "printf 'booted\\n'; sleep 5"
      result = tool.execute(command: script, background: true)
      expect(result[:session_id]).to be_a(Integer)
      expect(result[:output].to_s).to include("booted")
      tool.execute(session_id: result[:session_id], kill: true)
    end

    it "returns exit_code (not session_id) when the process crashes during the collection window" do
      result = tool.execute(command: "false", background: true)
      expect(result[:exit_code]).to eq(1)
      expect(result).not_to have_key(:session_id)
    end

    it "supports polling a background session with empty input" do
      # Must still be alive after the 2s background collection window.
      script = %q{ruby -e 'STDOUT.sync=true; 10.times { |i| puts "tick #{i}"; sleep 0.15 }'}
      started = tool.execute(command: script, background: true)
      expect(started[:session_id]).to be_a(Integer)
      sid = started[:session_id]

      # Poll after giving it a moment to produce more output.
      sleep 0.2
      polled = tool.execute(session_id: sid, input: "")
      # Either the process is still alive (session_id again) or it just exited (exit_code).
      if polled[:session_id]
        expect(polled[:output]).to be_a(String)
      else
        expect(polled[:exit_code]).to eq(0)
      end

      # Clean up if still alive.
      tool.execute(session_id: sid, kill: true) if polled[:session_id]
    end
  end

  # ---------------------------------------------------------------------------
  # Resource reclamation — regression specs for the EMFILE ("Too many open
  # files") leak. A session whose shell died used to keep its PTY master fd
  # open until the agent explicitly polled or killed it; a forgotten session
  # leaked that fd for the lifetime of the process. The reader thread now
  # watches for the child's death and releases the fds itself.
  # ---------------------------------------------------------------------------
  describe "session reclamation" do
    it "reclaims a forgotten session's fds once its shell dies (no poll, no kill)" do
      # BACKGROUND_COLLECT_SECONDS is 0.4s in this suite, so the command is
      # still alive at collection time and is handed back as a session_id.
      # `exit` makes the shell terminate itself once the command finishes,
      # simulating a background process that ends while the agent is gone.
      started = tool.execute(command: "sleep 1; exit", background: true)
      expect(started[:session_id]).to be_a(Integer)

      sid = started[:session_id]
      session = Clacky::Tools::Terminal::SessionManager.get(sid)
      expect(session).to be_truthy
      expect(session.reader).not_to be_closed

      # Simulate the agent walking away. Wait past the child's natural
      # death (1s) plus the reader thread's 0.5s select cycle.
      deadline = Time.now + 8
      while Time.now < deadline && Clacky::Tools::Terminal::SessionManager.get(sid)
        sleep 0.05
      end

      # Before the fix, both the registry entry and the open fd survived
      # here forever — one leaked PTY master fd per forgotten session.
      expect(Clacky::Tools::Terminal::SessionManager.get(sid)).to be_nil
      expect(session.reader).to be_closed
      expect(session.writer).to be_closed
    end

    it "polling a session that died while forgotten reports not-found" do
      started = tool.execute(command: "sleep 1; exit", background: true)
      sid = started[:session_id]

      deadline = Time.now + 8
      while Time.now < deadline && Clacky::Tools::Terminal::SessionManager.get(sid)
        sleep 0.05
      end

      result = tool.execute(session_id: sid, input: "")
      expect(result[:error]).to match(/not found/i)
    end

    it "still reclaims fds when the agent explicitly kills" do
      started = tool.execute(command: "sleep 30", background: true)
      sid = started[:session_id]
      session = Clacky::Tools::Terminal::SessionManager.get(sid)

      tool.execute(session_id: sid, kill: true)

      expect(Clacky::Tools::Terminal::SessionManager.get(sid)).to be_nil
      expect(session.reader).to be_closed
    end

    describe "idle sweep" do
      let(:manager) { Clacky::Tools::Terminal::SessionManager }

      it "leaves an idle session alone while the process is far from its fd limit" do
        started = tool.execute(command: "sleep 60", background: true)
        sid = started[:session_id]
        session = manager.get(sid)
        session.last_touch = Time.now - 3_600

        allow(manager).to receive(:fd_pressure?).and_return(false)
        tool.execute(command: "echo hi")

        expect(manager.get(sid)).to be(session)
        expect(session.reader).not_to be_closed
      end

      it "reclaims an idle session once the process approaches its fd limit" do
        started = tool.execute(command: "sleep 60", background: true)
        sid = started[:session_id]
        session = manager.get(sid)

        session.last_touch = Time.now - 3_600
        allow(manager).to receive(:fd_pressure?).and_return(true)
        tool.execute(command: "echo hi")

        expect(manager.get(sid)).to be_nil
        expect(session.reader).to be_closed
        expect(session.writer).to be_closed
      end

      it "keeps sessions that were touched recently even under fd pressure" do
        started = tool.execute(command: "sleep 60", background: true)
        sid = started[:session_id]
        session = manager.get(sid)

        allow(manager).to receive(:fd_pressure?).and_return(true)
        tool.execute(command: "echo hi")

        expect(manager.get(sid)).to be(session)
        expect(session.reader).not_to be_closed
      end

      it "reports fd pressure only at or above 70% of the soft limit" do
        soft = 1_000
        allow(Process).to receive(:getrlimit).with(:NOFILE).and_return([soft, soft])

        allow(manager).to receive(:open_fd_count).and_return(699)
        expect(manager.fd_pressure?).to be false

        allow(manager).to receive(:open_fd_count).and_return(700)
        expect(manager.fd_pressure?).to be true
      end

      it "treats an unreadable fd table as pressure instead of skipping the sweep" do
        allow(manager).to receive(:open_fd_count).and_return(nil)
        expect(manager.fd_pressure?).to be true
      end

      it "only reports running sessions untouched beyond the ttl" do
        started = tool.execute(command: "sleep 60", background: true)
        sid = started[:session_id]
        session = manager.get(sid)

        session.last_touch = Time.now - 5
        expect(manager.stale_sessions(ttl: 600)).to be_empty

        session.last_touch = Time.now - 700
        expect(manager.stale_sessions(ttl: 600).map(&:id)).to include(sid)
      end

      it "lets only one claim win so concurrent sweeps cannot tear down a shell twice" do
        started = tool.execute(command: "sleep 60", background: true)
        sid = started[:session_id]
        session = manager.get(sid)
        session.last_touch = Time.now - 3_600

        expect(manager.claim_stale(sid)).to be(session)
        expect(session.status).to eq("killed")
        expect(manager.claim_stale(sid)).to be_nil
        expect(manager.get(sid)).to be(session)
      end

      it "refuses a session that a continue touched after the sweep snapshotted it" do
        started = tool.execute(command: "sleep 60", background: true)
        sid = started[:session_id]
        session = manager.get(sid)
        session.last_touch = Time.now - 3_600

        # `continue` refreshes the idle clock before writing to the PTY.
        manager.refresh(sid)

        expect(manager.claim_stale(sid)).to be_nil
        expect(session.status).to eq("running")
      end

      it "spares a candidate that is used between the snapshot and its teardown" do
        started = tool.execute(command: "sleep 60", background: true)
        sid = started[:session_id]
        session = manager.get(sid)
        session.last_touch = Time.now - 3_600

        allow(manager).to receive(:fd_pressure?).and_return(true)
        # Simulate the race: a `continue` on the second candidate lands while
        # the sweep is still tearing down the first one.
        allow(manager).to receive(:stale_sessions).and_wrap_original do |original, **opts|
          snapshot = original.call(**opts)
          manager.refresh(sid)
          snapshot
        end

        tool.execute(command: "echo hi")

        expect(manager.get(sid)).to be(session)
        expect(session.reader).not_to be_closed
        expect(session.status).to eq("running")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Persistent-session reuse — the same PTY shell is reused across calls.
  # This is what saves us the ~1s cold-start cost of `zsh -l -i` on every
  # foreground command.
  # ---------------------------------------------------------------------------
  describe "persistent shell reuse" do
    it "reuses the same shell pid across consecutive foreground commands" do
      r1 = tool.execute(command: "echo $$")
      r2 = tool.execute(command: "echo $$")

      pid1 = r1[:output].strip.to_i
      pid2 = r2[:output].strip.to_i

      expect(pid1).to be > 0
      expect(pid1).to eq(pid2)
    end

    it "respects per-call cwd when reusing the shell" do
      tool.execute(command: "echo first", cwd: "/tmp")
      r = tool.execute(command: "pwd", cwd: "/")

      # PWD may resolve /tmp symlinks on macOS, but cwd: "/" must be honoured
      # on the SECOND call even though the shell is reused.
      expect(r[:output].strip).to eq("/")
    end

    it "injects per-call env vars and unsets them on the next call" do
      r1 = tool.execute(command: "echo $MY_VAR", env: { "MY_VAR" => "alpha" })
      expect(r1[:output]).to include("alpha")

      # Second call: no MY_VAR given → it must be unset inside the shell,
      # NOT bleed through from the previous call.
      r2 = tool.execute(command: "echo \"[${MY_VAR:-unset}]\"")
      expect(r2[:output]).to include("[unset]")
    end

    it "background commands do NOT poison the persistent shell" do
      bg = tool.execute(command: "sleep 30", background: true)
      expect(bg[:session_id]).to be_a(Integer)

      fg = tool.execute(command: "echo alive")
      expect(fg[:exit_code]).to eq(0)
      expect(fg[:output]).to include("alive")

      tool.execute(session_id: bg[:session_id], kill: true)
    end

    it "recovers on the next call after a session blocks mid-command" do
      # Short timeout forces the command to be handed back as a session_id,
      # which "donates" the persistent slot to the caller.
      stuck = tool.execute(command: "sleep 5", timeout: 0.3)
      expect(stuck[:session_id]).to be_a(Integer)
      # state will be "waiting" (idle with no output) or "timeout" — either
      # way, the persistent slot must be released back to the pool.
      expect(%w[waiting timeout]).to include(stuck[:state])

      # Next foreground call must succeed (a fresh persistent shell is
      # spawned to replace the donated one).
      ok = tool.execute(command: "echo recovered")
      expect(ok[:exit_code]).to eq(0)
      expect(ok[:output]).to include("recovered")

      tool.execute(session_id: stuck[:session_id], kill: true)
    end
  end

  # ---------------------------------------------------------------------------
  # Format helpers (used by UI renderers)
  # ---------------------------------------------------------------------------
  describe "#format_call" do
    it "formats a command invocation" do
      expect(tool.format_call(command: "ls -la")).to eq("terminal(ls -la)")
    end

    it "formats a background invocation" do
      expect(tool.format_call(command: "rails s", background: true)).to eq("terminal(rails s, background)")
    end

    it "formats a continue invocation (input send)" do
      s = tool.format_call(session_id: 3, input: "mypass\n")
      expect(s).to eq("terminal(send \"mypass\")")
    end

    it "formats a check-output (empty input poll) invocation" do
      expect(tool.format_call(session_id: 3, input: "")).to eq("terminal(check output)")
    end

    it "formats a kill invocation" do
      expect(tool.format_call(session_id: 3, kill: true)).to eq("terminal(stop)")
    end

    it "collapses multi-line commands into a single line" do
      multi_line_cmd = "ruby -e '\nputs 1\nputs 2\n'"
      result = tool.format_call(command: multi_line_cmd)
      expect(result).not_to include("\n")
      expect(result).to eq("terminal(ruby -e ' puts 1 puts 2 ')")
    end

    it "truncates very long commands with an ellipsis" do
      long_cmd = "echo " + ("x" * 200)
      result = tool.format_call(command: long_cmd)
      # summary must fit on one line and end with an ellipsis
      expect(result).not_to include("\n")
      expect(result).to end_with("...)")
      # "terminal(" prefix + 80 char budget + ")" ≈ 90 chars, well under a wrapped row
      expect(result.length).to be <= "terminal(".length + Clacky::Tools::Terminal::DISPLAY_COMMAND_MAX_CHARS + 1
    end
  end

  describe "#format_result" do
    it "renders a finished command" do
      expect(tool.format_result(exit_code: 0, bytes_read: 12)).to eq("✓ exit=0")
    end

    it "renders a failed command with ✗ marker" do
      expect(tool.format_result(exit_code: 1, bytes_read: 12)).to eq("✗ exit=1")
    end

    it "renders a waiting session" do
      expect(tool.format_result(session_id: 3, bytes_read: 5)).to eq("… waiting")
    end

    it "renders a kill result" do
      expect(tool.format_result(killed: true, session_id: 3)).to eq("stopped")
    end

    it "renders an error" do
      expect(tool.format_result(error: "boom")).to include("error")
    end

    it "puts output lines first and the status as a trailing footer" do
      formatted = tool.format_result(
        session_id: 7, bytes_read: 30,
        output: "line1\nline2\nline3"
      )
      expect(formatted).to eq("line1\nline2\nline3\n… waiting")
    end

    it "keeps only the last DISPLAY_TAIL_LINES lines and drops blanks, then status" do
      output = ((1..20).map { |i| "row#{i}" }).join("\n")
      formatted = tool.format_result(session_id: 1, bytes_read: 100, output: output)
      lines = formatted.split("\n")
      # last line is the status footer
      expect(lines.last).to eq("… waiting")
      tail_lines = lines[0..-2]
      expect(tail_lines.size).to eq(Clacky::Tools::Terminal::DISPLAY_TAIL_LINES)
      expect(tail_lines.last).to eq("row20")
    end

    it "shows a single status line when output is empty" do
      formatted = tool.format_result(exit_code: 0, bytes_read: 0, output: "")
      expect(formatted).to eq("✓ exit=0")
    end

    # Regression: when `output` is a String whose encoding is UTF-8 but
    # contains an invalid byte sequence (e.g. produced by byteslice cutting
    # through the middle of a multi-byte char), format_result used to raise
    #   ArgumentError: invalid byte sequence in UTF-8
    # from `text.split(/\r?\n/)` / `text.strip` in #display_tail. We want a
    # graceful render.
    it "does not raise when output contains invalid UTF-8 bytes" do
      # Lone continuation bytes — not a valid UTF-8 sequence.
      broken = "hello\n\x80\xFF\x9C world".b.force_encoding("UTF-8")
      expect(broken.valid_encoding?).to eq(false)

      expect {
        tool.format_result(exit_code: 0, bytes_read: broken.bytesize, output: broken)
      }.not_to raise_error
    end

    it "does not raise when output is chopped mid-multibyte (real byteslice scenario)" do
      # Simulate the exact wait_and_package truncation path: build a string
      # whose byte-N boundary falls INSIDE a 3-byte CJK character, then
      # byteslice to N. This is what MAX_LLM_OUTPUT_CHARS truncation does
      # when the cut happens mid-char.
      raw = ("a" * 7999) + "中家".dup
      raw.force_encoding("UTF-8")
      sliced = raw.byteslice(0, 8000)
      sliced.force_encoding("UTF-8")
      expect(sliced.valid_encoding?).to eq(false)

      expect {
        tool.format_result(exit_code: 0, bytes_read: 8000, output: sliced)
      }.not_to raise_error
    end

    it "shows the full_output_file path in the UI footer when output overflowed" do
      formatted = tool.format_result(
        exit_code: 0, bytes_read: 9999, output: "tail line",
        output_truncated: true,
        full_output_file: "/tmp/clacky-terminal-overflow/x.log"
      )
      expect(formatted).to include("tail line")
      expect(formatted).to include("✓ exit=0")
      expect(formatted).to include("[full: /tmp/clacky-terminal-overflow/x.log]")
    end
  end

  # ---------------------------------------------------------------------------
  # Long-output spill: overflow to disk with disclosed path
  # ---------------------------------------------------------------------------
  # When a command produces output larger than MAX_LLM_OUTPUT_CHARS:
  #   1. The full cleaned output MUST be written to a sidecar file in
  #      `/tmp/clacky-terminal-overflow/`.
  #   2. The returned `output:` MUST NOT exceed the budget (it is
  #      truncated to OVERFLOW_PREVIEW_CHARS + a short notice).
  #   3. The returned hash MUST carry `full_output_file:` pointing at
  #      the sidecar so the LLM can grep/tail it in a follow-up call.
  #   4. `output_truncated: true` must be set.
  describe "overflow handling" do
    it "spills to disk and discloses the path when output exceeds MAX_LLM_OUTPUT_CHARS" do
      # Generate output LARGER than MAX_LLM_OUTPUT_CHARS (4000 bytes).
      # Must use many short lines rather than one long line, because the
      # MAX_LINE_CHARS=500 per-line cap runs BEFORE overflow detection —
      # a single 5000-char line would be cut to ~540 chars and never
      # trigger the sidecar write.
      # 500 lines × ~20 chars = ~10 KB, well over the 4 KB budget.
      # We emit via one `printf` invocation so the test doesn't hit the
      # spec-level 200ms idle threshold between iterations.
      n_lines = 500
      cmd = %(awk 'BEGIN{for(i=1;i<=#{n_lines};i++) print "payload-line-number-"i}')
      result = tool.execute(command: cmd, idle_ms: Clacky::Tools::Terminal::DISABLED_IDLE_MS)

      expect(result[:exit_code]).to eq(0)
      expect(result[:output_truncated]).to eq(true)
      expect(result[:full_output_file]).to be_a(String)
      expect(File.exist?(result[:full_output_file])).to eq(true)

      # Sidecar on disk must contain BOTH the head and tail of the output
      # (proves the FULL cleaned output was written, not just the preview).
      disk_content = File.read(result[:full_output_file])
      expect(disk_content).to include("payload-line-number-1\n")
      expect(disk_content).to include("payload-line-number-#{n_lines}")

      # The in-context `output` MUST be under the budget (+ notice slack).
      expect(result[:output].bytesize).to be <= Clacky::Tools::Terminal::MAX_LLM_OUTPUT_CHARS + 400
      # And must disclose the overflow path in a way the LLM can parse.
      expect(result[:output]).to include(result[:full_output_file])
      expect(result[:output]).to include("grep")

      # Smart truncation: the in-context output must include BOTH the head
      # (first lines) and the tail (last lines, e.g. error summaries),
      # separated by a "...[truncated]..." marker. Previously only the
      # head was shown, hiding errors that appear at the end of output.
      expect(result[:output]).to include("payload-line-number-1\n")
      expect(result[:output]).to include("payload-line-number-#{n_lines}")
      expect(result[:output]).to match(/\.\.\.\[\d+ lines, \d+ chars total, truncated\]\.\.\./)
    ensure
      File.delete(result[:full_output_file]) if result && result[:full_output_file] && File.exist?(result[:full_output_file])
    end

    it "does NOT create a sidecar when output fits under the budget" do
      result = tool.execute(command: "echo small")
      expect(result[:exit_code]).to eq(0)
      expect(result[:output_truncated]).to be_falsey
      expect(result[:full_output_file]).to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # Per-line truncation: prevent a single minified blob from eating the
  # whole 4 KB budget. `truncate_long_lines` must chop any line whose byte
  # length exceeds MAX_LINE_CHARS and annotate how many chars were elided.
  # ---------------------------------------------------------------------------
  describe "#truncate_long_lines" do
    it "leaves short lines untouched" do
      text = "line a\nline b\nline c"
      result = tool.send(:truncate_long_lines, text)
      expect(result).to eq(text)
    end

    it "truncates a line that exceeds MAX_LINE_CHARS and annotates the original length" do
      long = "x" * 900
      text = "short\n#{long}\nafter"
      result = tool.send(:truncate_long_lines, text)
      # short and after survive
      expect(result).to start_with("short\n")
      expect(result).to end_with("\nafter")
      # the long line is chopped and annotated
      expect(result).to include("line truncated: 900 chars")
      # total size is dramatically smaller than input
      expect(result.bytesize).to be < text.bytesize
    end

    it "only truncates the long lines, preserving the rest verbatim" do
      long1 = "a" * 600
      long2 = "b" * 700
      text = "pre\n#{long1}\nmid\n#{long2}\npost"
      result = tool.send(:truncate_long_lines, text)
      expect(result).to include("pre\n")
      expect(result).to include("\nmid\n")
      expect(result).to include("\npost")
      expect(result).to include("line truncated: 600 chars")
      expect(result).to include("line truncated: 700 chars")
    end

    it "returns nil/empty inputs unchanged" do
      expect(tool.send(:truncate_long_lines, nil)).to be_nil
      expect(tool.send(:truncate_long_lines, "")).to eq("")
    end
  end

  # ---------------------------------------------------------------------------
  # smart_truncate: head+tail truncation keeps error messages visible.
  # ---------------------------------------------------------------------------
  describe "#smart_truncate" do
    it "returns short text unchanged" do
      text = "line1\nline2\nline3\n"
      expect(tool.send(:smart_truncate, text, 100)).to eq(text)
    end

    it "returns empty string unchanged" do
      expect(tool.send(:smart_truncate, "", 100)).to eq("")
    end

    it "includes both head and tail when truncating" do
      # 100 lines × 20 chars = 2000 bytes
      text = (1..100).map { |i| "line-#{i.to_s.rjust(3, '0')}-padding" }.join("\n")
      result = tool.send(:smart_truncate, text, 400)
      expect(result).to include("line-001")
      expect(result).to include("line-100")
      expect(result).to match(/\.\.\.\[100 lines, \d+ chars total, truncated\]\.\.\./)
    end

    it "stays within the char budget (plus marker overhead)" do
      text = (1..500).map { |i| "payload-line-number-#{i}" }.join("\n")
      result = tool.send(:smart_truncate, text, 3800)
      # marker adds ~60 chars; allow small slack
      expect(result.bytesize).to be <= 3800 + 100
    end

    it "handles multi-byte UTF-8 without invalid encoding" do
      # Mix ASCII and 3-byte UTF-8 (e.g. CJK)
      text = (1..200).map { |i| "行#{i}-数据填充ABCDEFGHIJ" }.join("\n")
      result = tool.send(:smart_truncate, text, 1000)
      expect(result.valid_encoding?).to eq(true)
      expect(result).to include("行1")
      expect(result).to include("行200")
    end

    it "aligns tail to line boundary when cut mid-line" do
      text = (1..100).map { |i| "line-#{i.to_s.rjust(3, '0')}" }.join("\n")
      result = tool.send(:smart_truncate, text, 400)
      # The tail portion after the marker should start at a line boundary
      # (i.e., the character after the marker's "\n\n" should be the start
      # of a line, not a fragment).
      marker = result.match(/\.\.\.\[\d+ lines, \d+ chars total, truncated\]\.\.\.\n\n/)
      expect(marker).not_to be_nil
      after_marker = marker.post_match
      # after_marker should start with a full line like "line-XXX" or similar
      expect(after_marker).to match(/\Aline-\d/)
    end

    it "handles single very long line (no newlines) gracefully" do
      text = "x" * 10_000
      result = tool.send(:smart_truncate, text, 1000)
      expect(result.bytesize).to be <= 1000 + 100
      expect(result).to include("truncated")
    end
  end

  # ---------------------------------------------------------------------------
  # SLOW_COMMAND auto-tuning: rspec / bundle install / cargo build must not
  # be split into N polling round-trips just because output went quiet for
  # a few seconds between test files / compilation phases.
  # ---------------------------------------------------------------------------
  describe "slow-command auto-tuning" do
    it "recognises a bare slow command" do
      expect(tool.send(:slow_command?, "rspec spec/")).to eq(true)
      expect(tool.send(:slow_command?, "bundle install")).to eq(true)
      expect(tool.send(:slow_command?, "cargo build --release")).to eq(true)
      expect(tool.send(:slow_command?, "npm install")).to eq(true)
    end

    it "recognises a slow command behind common prefixes" do
      expect(tool.send(:slow_command?, "cd myproj && bundle install")).to eq(true)
      expect(tool.send(:slow_command?, "cd myproj; rspec spec/foo_spec.rb")).to eq(true)
      expect(tool.send(:slow_command?, "RAILS_ENV=test bundle exec rspec")).to eq(true)
      expect(tool.send(:slow_command?, "NODE_ENV=production npm run build")).to eq(true)
    end

    it "does not misfire on quick commands" do
      expect(tool.send(:slow_command?, "ls -la")).to eq(false)
      expect(tool.send(:slow_command?, "echo hello")).to eq(false)
      expect(tool.send(:slow_command?, "git status")).to eq(false)
      expect(tool.send(:slow_command?, nil)).to eq(false)
      expect(tool.send(:slow_command?, "")).to eq(false)
    end

    it "auto-extends timeout and disables idle-return when execute() sees a slow command" do
      # Observe the values do_start receives. We don't care about the
      # actual run, only that auto-tuning kicked in — so we stub do_start
      # to return immediately.
      captured = {}
      allow(tool).to receive(:do_start) do |_cmd, cwd:, env:, timeout:, idle_ms:, background:, on_output: nil|
        captured[:timeout] = timeout
        captured[:idle_ms] = idle_ms
        captured[:background] = background
        { exit_code: 0, output: "", bytes_read: 0 }
      end

      tool.execute(command: "bundle exec rspec spec/foo_spec.rb")

      expect(captured[:timeout]).to eq(Clacky::Tools::Terminal::SLOW_COMMAND_TIMEOUT)
      expect(captured[:idle_ms]).to eq(Clacky::Tools::Terminal::DISABLED_IDLE_MS)
      expect(captured[:background]).to eq(false)
    end

    it "respects caller-supplied timeout/idle_ms even for slow commands" do
      captured = {}
      allow(tool).to receive(:do_start) do |_cmd, cwd:, env:, timeout:, idle_ms:, background:, on_output: nil|
        captured[:timeout] = timeout
        captured[:idle_ms] = idle_ms
        { exit_code: 0, output: "", bytes_read: 0 }
      end

      tool.execute(command: "rspec spec/", timeout: 30, idle_ms: 500)

      expect(captured[:timeout]).to eq(30)
      expect(captured[:idle_ms]).to eq(500)
    end

    it "does NOT auto-tune background launches" do
      captured = {}
      allow(tool).to receive(:do_start) do |_cmd, cwd:, env:, timeout:, idle_ms:, background:, on_output: nil|
        captured[:timeout] = timeout
        captured[:idle_ms] = idle_ms
        captured[:background] = background
        { exit_code: 0, output: "", bytes_read: 0 }
      end

      tool.execute(command: "bundle exec rspec", background: true)

      expect(captured[:background]).to eq(true)
      expect(captured[:timeout]).to eq(Clacky::Tools::Terminal::DEFAULT_TIMEOUT)
      # background leaves idle_ms at whatever default the caller wanted —
      # in practice wait_and_package disables idle for backgrounds anyway.
    end
  end

  # ---------------------------------------------------------------------------
  # strip_command_echo: PTY wrapper-echo removal
  # ---------------------------------------------------------------------------
  # When `stty -echo` silently fails (zsh ZLE re-enabling echo on session
  # reuse, cooked PTY mode, line-wrap truncation, etc.), the shell echoes
  # back the full wrapper line we inject around every user command:
  #
  #     { USER_CMD\n}; __clacky_ec=$?; printf "\n__CLACKY_DONE_<tok>_%s__\n" "$__clacky_ec"
  #
  # strip_command_echo must remove that echoed wrapper — in all its observed
  # shapes — without ever touching legitimate user output.
  describe "#strip_command_echo" do
    let(:token) { "6fbad5cb5904a3b5" }

    def strip(text, token: nil, echo_head: nil)
      tool.send(:strip_command_echo, text, marker_token: token, echo_head: echo_head)
    end

    it "strips a single-line wrapper echo even when the leading `{` was dropped by PTY width-wrap" do
      # Reproduces the real-world report: rails runner command, width-wrapped
      # so the terminal ate the first `{ r`, collapsed \n escapes to spaces.
      input = %(ails runner script/reconcile_stripe_payments.rb 2>&1 | tail -80 }; __clacky_ec=$?; printf " __CLACKY_DONE_#{token}_%s__ " "$__clacky_ec"\n) \
              "actual output line 1\n" \
              "actual output line 2\n"

      expect(strip(input, token: token)).to eq("actual output line 1\nactual output line 2\n")
    end

    it "strips a multi-line anchored wrapper echo (legacy behaviour, no token needed)" do
      input = "{ echo hi\n}; __clacky_ec=$?; printf \"\n__CLACKY_DONE_#{token}_%s__\n\" \"$__clacky_ec\"\nhi\n"
      expect(strip(input, token: token)).to eq("hi\n")
    end

    it "keeps real output that sits between the echoed wrapper head and tail" do
      # Multi-line command echoed in cooked mode: the shell echoes `{ CMD`,
      # then the command runs and its output lands *before* the echoed
      # wrapper tail. A cross-line strip would swallow that output whole.
      input = "{ ls\n" \
              "file_a.txt\n" \
              "file_b.txt\n" \
              "}; __clacky_ec=$?; printf \"\n__CLACKY_DONE_#{token}_%s__\n\" \"$__clacky_ec\"\n"
      expect(strip(input, token: token)).to eq("file_a.txt\nfile_b.txt\n")
    end

    it "strips a WSL wrapper tail carrying a </dev/null stdin redirect" do
      # On WSL, `.exe` commands get `</dev/null` spliced between the group's
      # `}` and the `; __clacky_ec=$?` pivot. The fingerprint passes must
      # still recognise the tail so it doesn't leak into user-visible output.
      input = "{ ipconfig.exe\n" \
              "Windows IP Configuration\n" \
              "IPv4 Address: 192.168.1.5\n" \
              "} </dev/null; __clacky_ec=$?; printf \"\n__CLACKY_DONE_#{token}_%s__\n\" \"$__clacky_ec\"\n"
      expect(strip(input, token: token)).to eq("Windows IP Configuration\nIPv4 Address: 192.168.1.5\n")
    end

    it "never eats a real first line that merely starts with `{` (JSON output)" do
      # stty -echo working: no wrapper echo, just real output whose first
      # line is `{"key": ...}`. Pass 1 must NOT strip it — the lookahead
      # guard only fires when a wrapper tail fingerprint is present.
      input = "{\"key\": \"value\"}\n{\"a\": 1}\n"
      expect(strip(input, token: token)).to eq(input)
    end

    it "leaves a `{`-prefixed multi-line JSON blob untouched when there is no wrapper" do
      input = "{\n  \"a\": 1,\n  \"b\": 2\n}\n"
      expect(strip(input, token: token)).to eq(input)
    end

    it "strips a wrapper echo that appears mid-stream, not anchored to the start" do
      input = "previous output\n" \
              "{ echo hi\n}; __clacky_ec=$?; printf \"\n__CLACKY_DONE_#{token}_%s__\n\" \"$__clacky_ec\"\nhi\n"
      expect(strip(input, token: token)).to eq("previous output\nhi\n")
    end

    it "does not touch user output that mentions __clacky_ec but lacks the session token" do
      input = "my script prints __clacky_ec=$? for debugging\nnext line\n"
      expect(strip(input, token: token)).to eq(input)
    end

    it "strips a wrapper-shaped echo even when the token is different or missing" do
      # PTY width-wrap can truncate the token or even the entire
      # `__CLACKY_DONE_..._%s__` format out of the printf format argument.
      # The `}; __clacky_ec=$?; printf ... "$__clacky_ec"` fingerprint is
      # unique enough that we strip it on sight regardless of token.
      input = "real output\n{ echo hi\n}; __clacky_ec=$?; printf \"\n__CLACKY_DONE_OTHER_%s__\n\" \"$__clacky_ec\"\nhi\n"
      expect(strip(input, token: token)).to eq("real output\n{ echo hi\nhi\n")
    end

    it "strips a wrapper echo where the __CLACKY_DONE marker format was truncated away entirely" do
      # Real-world: rails / cat commands so long that PTY width-wrap
      # shredded the printf format, leaving only `printf \" \" \"$__clacky_ec\"`
      # with the marker gone. Token-aware patterns don't match this, so
      # the token-independent fingerprint pass must catch it.
      input = %(d -c 2000 }; __clacky_ec=$?; printf " " "$__clacky_ec" brand_skills.json pptx ---\n) \
              "---\n" \
              "{\"pptx\":{\"version\":\"1.0.1\"}}\n"

      expect(strip(input, token: token)).to eq("---\n{\"pptx\":{\"version\":\"1.0.1\"}}\n")
    end

    it "strips a wrapper echo where the entire printf was truncated, leaving only the `}; __clacky_ec=$?` pivot" do
      input = "tail -80 }; __clacky_ec=$?\nactual output\n"
      expect(strip(input, token: token)).to eq("actual output\n")
    end

    context "when the echoed command is wider than the PTY" do
      let(:command) { %(grep -E "#{"abcdefghij" * 20}|M3\\.1-Flash.*(release|Re[eased)" /etc/hosts | cut -c1-400 | head -12; echo END) }
      let(:echo_head) { "{ #{command}" }
      let(:tail) { "}; __clacky_ec=$?; printf \"\n__CLACKY_DONE_#{token}_%s__\n\" \"$__clacky_ec\"\n" }

      it "strips the wrapped last row of a redrawn echo (captured from zsh)" do
        input = "#{echo_head}\n#{tail}" \
                "ed)\" /etc/hosts | cut -c1-400 | head -12; echo END\n#{tail}" \
                "grep: brackets ([ ]) not balanced\nEND"
        expect(strip(input, token: token, echo_head: echo_head)).to eq("grep: brackets ([ ]) not balanced\nEND")
      end

      it "strips a wrapped row that looks like real output when it sits right above the tail" do
        input = "END\n#{tail}END\n"
        expect(strip(input, token: token, echo_head: echo_head)).to eq("END\n")
      end

      it "keeps real output that is a command suffix but is not followed by the wrapper tail" do
        input = "#{tail}END\necho END\n"
        expect(strip(input, token: token, echo_head: echo_head)).to eq("END\necho END\n")
      end
    end

    it "keeps a command-suffix line above the tail when the command fits the PTY width" do
      input = "END\n}; __clacky_ec=$?; printf \"\n__CLACKY_DONE_#{token}_%s__\n\" \"$__clacky_ec\"\n"
      expect(strip(input, token: token, echo_head: "{ echo END")).to eq("END\n")
    end

    it "falls back to the legacy anchored strip when no token is supplied" do
      input = "{ echo hi\n}; __clacky_ec=$?; printf \"\n__CLACKY_DONE_xxx_%s__\n\" \"$__clacky_ec\"\nhi\n"
      expect(strip(input, token: nil)).to eq("hi\n")
    end

    it "handles nil and empty input" do
      expect(strip(nil, token: token)).to be_nil
      expect(strip("", token: token)).to eq("")
    end
  end

  # ---------------------------------------------------------------------------
  # #exe_needs_stdin_isolation? — decides whether the user-command wrapper
  # should append `</dev/null` so Windows .exe interop children don't inherit
  # the PTY slave fd as their Console (and hang forever waiting for input).
  # ---------------------------------------------------------------------------
  describe "#exe_needs_stdin_isolation?" do
    let(:terminal) { described_class.new }
    def call(cmd)
      terminal.send(:exe_needs_stdin_isolation?, cmd)
    end

    context "when running on WSL" do
      before do
        allow(Clacky::Utils::EnvironmentDetector).to receive(:wsl?).and_return(true)
      end

      it "returns true for plain .exe invocations" do
        expect(call("whoami.exe")).to be true
        expect(call("ipconfig.exe")).to be true
        expect(call("powershell.exe -Command Get-Date")).to be true
      end

      it "returns true even when .exe is in the middle of a pipeline" do
        expect(call("ipconfig.exe | grep IPv4")).to be true
        expect(call("ls | findstr.exe foo")).to be true
      end

      it "returns true for .exe inside a quoted PowerShell -Command body" do
        # The whole user command still mentions powershell.exe, so we wrap
        # the entire group with </dev/null. The pipe inside the quoted
        # string is PS-internal, but that's irrelevant — we no longer
        # splice into the command body, only around it.
        cmd = %q{powershell.exe -Command "Get-NetIPAddress | Select-Object InterfaceAlias"}
        expect(call(cmd)).to be true
      end

      it "returns true for case-insensitive .EXE matches" do
        expect(call("WHOAMI.EXE")).to be true
        expect(call("Notepad.Exe")).to be true
      end

      it "returns false for plain Linux commands" do
        expect(call("ls /tmp")).to be false
        expect(call("echo hi")).to be false
        expect(call("cat foo | grep bar")).to be false
        expect(call("read -p 'Name: ' name && echo $name")).to be false
      end

      it "treats .exe as a word boundary, not a substring match" do
        # `.exec` / `.execute` shouldn't trigger — only a literal `.exe`
        # followed by a non-word char (or end of string).
        expect(call("ruby foo.execute")).to be false
        expect(call("./foo.exec")).to be false
      end
    end

    context "when not running on WSL" do
      before do
        allow(Clacky::Utils::EnvironmentDetector).to receive(:wsl?).and_return(false)
      end

      it "returns false even for commands that mention .exe" do
        # On non-WSL hosts there is no Windows interop layer, so we must
        # never silently swallow stdin — a Linux user might genuinely
        # have a file called `foo.exe`, or pipe into a cross-compile
        # tool that happens to include `.exe` in its args.
        expect(call("whoami.exe")).to be false
        expect(call("powershell.exe -Command Get-Date")).to be false
        expect(call("ls /tmp")).to be false
      end
    end
  end

  # ---------------------------------------------------------------------------
  # .run_sync — internal Ruby synchronous-capture API
  # ---------------------------------------------------------------------------
  describe ".run_sync" do
    it "returns [output, exit_code] for a fast command" do
      output, exit_code = described_class.run_sync("echo hello-sync", timeout: 10)
      expect(exit_code).to eq(0)
      expect(output).to include("hello-sync")
    end

    it "captures a non-zero exit code" do
      _output, exit_code = described_class.run_sync("sh -c 'exit 7'", timeout: 10)
      expect(exit_code).to eq(7)
    end

    it "polls through an idle return and still returns exit_code" do
      # This is the exact shape that broke 0.9.36 upgrade: #execute may return
      # a session_id after an idle window, while Ruby callers of #run_sync need
      # synchronous capture semantics and must keep polling for the final code.
      terminal = instance_double(described_class)
      allow(described_class).to receive(:new).and_return(terminal)

      expect(terminal).to receive(:execute).with(
        command: "eventually-done",
        timeout: 30,
        cwd:     nil,
        env:     nil
      ).ordered.and_return(output: "", session_id: 123, exit_code: nil)
      expect(terminal).to receive(:execute).with(
        session_id: 123,
        input:      "",
        timeout:    30
      ).ordered.and_return(output: "done\n", exit_code: 0)

      output, exit_code = described_class.run_sync("eventually-done", timeout: 30)

      expect(exit_code).to eq(0)
      expect(output).to include("done")
    end

    it "forwards cwd" do
      Dir.mktmpdir do |dir|
        output, exit_code = described_class.run_sync("pwd", timeout: 10, cwd: dir)
        expect(exit_code).to eq(0)
        # On macOS /tmp is symlinked to /private/tmp; compare via realpath.
        expect(File.realpath(output.strip)).to eq(File.realpath(dir))
      end
    end
  end

  describe "Xcode Command Line Tools detection (macOS)" do
    let(:fake_session_class) do
      Struct.new(:id, :read_offset, :marker_token, :marker_regex,
                 :log_file, :exit_code, :status, :pid, :resource_group, :script_paths, :echo_head, keyword_init: true)
    end

    before do
      allow(tool).to receive(:read_log_slice) { |_, _, _| @stub_output }
      allow(tool).to receive(:log_size) { @stub_output.bytesize }
      allow(tool).to receive(:strip_command_echo) { |s, **| s }
      allow(tool).to receive(:cleanup_session)
      allow(tool).to receive(:session_healthy?).and_return(false)
      allow(Clacky::Tools::Terminal::SessionManager).to receive(:advance_offset)
    end

    it "rewrites the xcode-select shim message into an actionable install hint" do
      @stub_output = "xcode-select: note: No developer tools were found, " \
                     "requesting install."
      allow(tool).to receive(:read_until_marker).and_return([nil, 1, :matched])

      session = fake_session_class.new(
        id: "sess-x", read_offset: 0, marker_token: "TOKEN",
        marker_regex: nil, log_file: "/dev/null", exit_code: 1,
        status: "exited", pid: 0
      )

      result = tool.send(:wait_and_package, session, timeout: 5)

      expect(result[:exit_code]).to eq(1)
      expect(result[:output]).to include("Xcode Command Line Tools are not installed")
      expect(result[:output]).to include("install_system_deps.sh")
      expect(result[:output]).not_to include("xcode-select")
    end

    it "leaves normal output unchanged" do
      @stub_output = "hello world"
      allow(tool).to receive(:read_until_marker).and_return([nil, 0, :matched])

      session = fake_session_class.new(
        id: "sess-ok", read_offset: 0, marker_token: "TOKEN",
        marker_regex: nil, log_file: "/dev/null", exit_code: 0,
        status: "exited", pid: 0
      )

      result = tool.send(:wait_and_package, session, timeout: 5)

      expect(result[:exit_code]).to eq(0)
      expect(result[:output]).to eq("hello world")
    end
  end

  # ---------------------------------------------------------------------------
  # OutputCleaner (kept here, independent utility)
  # ---------------------------------------------------------------------------
  describe Clacky::Tools::Terminal::OutputCleaner do
    describe ".clean" do
      it "strips ANSI CSI sequences" do
        expect(described_class.clean("\e[31mred\e[0m")).to eq("red")
      end

      it "strips OSC sequences" do
        expect(described_class.clean("\e]0;window-title\atext")).to eq("text")
      end

      it "collapses CR-overwrites (progress bar)" do
        expect(described_class.clean("50%\r100%\n")).to eq("100%\n")
      end

      it "applies backspace erase" do
        expect(described_class.clean("abX\bc")).to eq("abc")
      end

      it "normalizes CRLF to LF" do
        expect(described_class.clean("line1\r\nline2\r\n")).to eq("line1\nline2\n")
      end

      it "handles nil and empty input" do
        expect(described_class.clean(nil)).to eq("")
        expect(described_class.clean("")).to eq("")
      end

      it "is idempotent on already-clean text" do
        expect(described_class.clean("hello world\n")).to eq("hello world\n")
      end

      it "decodes GBK output from Chinese Windows shells" do
        # Real bytes from `powershell.exe -Command "Write-Host '你好，世界'"` on CP936.
        raw = [0xC4, 0xE3, 0xBA, 0xC3, 0xA3, 0xAC, 0xCA, 0xC0, 0xBD, 0xE7, 0x0D, 0x0A].pack("C*").b
        cleaned = described_class.clean(raw)

        expect(cleaned.encoding).to eq(Encoding::UTF_8)
        expect(cleaned).to eq("你好，世界\n")
      end

      it "preserves UTF-8 Chinese unchanged (Linux/macOS)" do
        expect(described_class.clean("你好，世界\n".encode("UTF-8").b)).to eq("你好，世界\n")
      end

      it "scrubs invalid UTF-8 byte sequences into a valid UTF-8 string" do
        # ASCII-8BIT bytes that are NOT valid UTF-8 (lone continuation bytes).
        raw = "before \x80\xFF\x9C after".b
        cleaned = described_class.clean(raw)

        expect(cleaned.encoding).to eq(Encoding::UTF_8)
        expect(cleaned.valid_encoding?).to eq(true)
        expect(cleaned).to include("before")
        expect(cleaned).to include("after")
      end
    end
  end
end
