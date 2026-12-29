# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::Utils::KeepAwake do
  let(:monotonic) { 1000.0 }

  before do
    described_class.instance_variable_set(:@holders, 0)
    described_class.instance_variable_set(:@helper, nil)
    described_class.instance_variable_set(:@renewed_at, nil)
    allow(described_class).to receive(:monotonic_now).and_return(monotonic)
    allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(:macos)
    allow(Clacky::Logger).to receive(:warn)
  end

  describe ".supported?" do
    it "supports macOS and WSL only" do
      %i[macos wsl].each do |os|
        allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(os)
        expect(described_class.supported?).to be(true)
      end
      %i[linux unknown].each do |os|
        allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(os)
        expect(described_class.supported?).to be(false)
      end
    end
  end

  describe "macOS helper lifecycle" do
    let(:spawned) { [] }
    let!(:pid_queue) { [11_001, 11_002, 11_003, 11_004] }

    before do
      allow(Process).to receive(:spawn) do |*args, **_opts|
        spawned << args
        pid_queue.shift
      end
      allow(Process).to receive(:detach)
      allow(Process).to receive(:kill)
    end

    it "does nothing on unsupported platforms" do
      allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(:linux)

      described_class.acquire
      described_class.release

      expect(Process).not_to have_received(:spawn)
    end

    it "starts one bounded caffeinate helper on first acquire and stops it on last release" do
      described_class.acquire
      described_class.acquire

      expect(spawned.size).to eq(1)
      expect(spawned.first).to include("caffeinate", "-i", "-t", "1800", "-w", Process.pid.to_s)

      described_class.release
      expect(Process).not_to have_received(:kill)

      described_class.release
      expect(Process).to have_received(:kill).with("TERM", 11_001)
    end

    it "shares one helper across overlapping tasks and stops it only after the last release" do
      ready = Queue.new
      holding = Queue.new
      threads = 8.times.map do
        Thread.new do
          described_class.acquire
          ready << true
          holding.pop
          described_class.release
        end
      end
      8.times { ready.pop }
      expect(spawned.size).to eq(1)
      expect(Process).not_to have_received(:kill)

      8.times { holding << true }
      threads.each(&:join)

      expect(spawned.size).to eq(1)
      expect(Process).to have_received(:kill).with("TERM", 11_001).once
      expect(described_class.instance_variable_get(:@holders)).to eq(0)
    end

    it "logs and keeps running the task when the helper fails to start" do
      allow(Process).to receive(:spawn).and_raise(Errno::ENOENT)

      expect { described_class.acquire }.not_to raise_error
      expect(Clacky::Logger).to have_received(:warn).with(/KeepAwake/)
      expect(described_class.instance_variable_get(:@helper)).to be_nil

      expect { described_class.release }.not_to raise_error
    end

    it "renews at most once per interval across overlapping tasks" do
      described_class.acquire
      described_class.acquire
      allow(described_class).to receive(:monotonic_now).and_return(monotonic + 599)

      described_class.heartbeat
      expect(spawned.size).to eq(1)

      allow(described_class).to receive(:monotonic_now).and_return(monotonic + 600)
      described_class.heartbeat

      expect(spawned.size).to eq(2)
      expect(spawned.last).to include("-t", "1800")
      expect(Process).to have_received(:kill).with("TERM", 11_001)

      described_class.heartbeat
      expect(spawned.size).to eq(2)
    end

    it "starts the replacement before stopping the old helper" do
      described_class.acquire
      allow(described_class).to receive(:monotonic_now).and_return(monotonic + 600)
      order = []
      allow(Process).to receive(:spawn) { order << :spawn; 11_002 }
      allow(Process).to receive(:kill) { order << :kill }

      described_class.heartbeat

      expect(order).to eq(%i[spawn kill])
    end

    it "keeps the old helper when renewal fails to spawn" do
      described_class.acquire
      allow(described_class).to receive(:monotonic_now).and_return(monotonic + 600)
      allow(Process).to receive(:spawn).and_raise(Errno::ENOENT)

      described_class.heartbeat

      expect(described_class.instance_variable_get(:@helper)[:pid]).to eq(11_001)
      expect(Process).not_to have_received(:kill)
    end

    it "ignores heartbeat when no task holds the lock" do
      described_class.heartbeat
      expect(spawned).to be_empty
    end
  end

  describe "WSL helper lifecycle" do
    let(:write_io) { StringIO.new }
    let(:read_io) { StringIO.new }
    let(:spawned) { [] }

    before do
      allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(:wsl)
      allow(IO).to receive(:pipe).and_return([read_io, write_io])
      allow(Process).to receive(:spawn) do |*args, **_opts|
        spawned << args
        22_001
      end
      allow(Process).to receive(:detach)
      allow(Process).to receive(:kill)
    end

    it "spawns a hidden PowerShell watchdog with the system-only keep-awake flag" do
      described_class.acquire

      expect(spawned.size).to eq(1)
      args = spawned.first
      expect(args.first(5)).to eq(%w[powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden])
      encoded = args[args.index("-EncodedCommand") + 1]
      script = Base64.decode64(encoded).force_encoding("UTF-16LE").encode("UTF-8")
      expect(script).to include("SetThreadExecutionState(2147483649)")
      expect(script).to include("1800")
    end

    it "renews by writing to the running helper instead of respawning" do
      described_class.acquire
      allow(described_class).to receive(:monotonic_now).and_return(monotonic + 600)

      described_class.heartbeat

      expect(write_io.string).to eq("1\n")
      expect(spawned.size).to eq(1)
      expect(Process).not_to have_received(:kill)
    end

    it "stops the helper by closing its stdin and terminating it on release" do
      described_class.acquire
      described_class.release

      expect(write_io).to be_closed
      expect(Process).to have_received(:kill).with("TERM", 22_001)
    end
  end
end
