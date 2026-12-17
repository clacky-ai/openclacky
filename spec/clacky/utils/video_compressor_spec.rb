# frozen_string_literal: true

require "tmpdir"
require "fileutils"

RSpec.describe Clacky::Utils::VideoCompressor do
  let(:dir) { Dir.mktmpdir }
  let(:source) do
    path = File.join(dir, "clip.mov")
    File.binwrite(path, "SOURCE" * 100)
    path
  end

  after do
    FileUtils.remove_entry(dir) if dir && File.directory?(dir)
  end

  def stub_ffmpeg(script_body)
    path = File.join(dir, "ffmpeg")
    File.write(path, "#!/bin/sh\n#{script_body}")
    File.chmod(0o755, path)
    allow(described_class).to receive(:ffmpeg_path).and_return(path)
    path
  end

  def success_script(size: 64)
    <<~SH
      printf '%s\\n' "$@" > "#{File.join(dir, 'args.txt')}"
      out=""
      for arg in "$@"; do out="$arg"; done
      printf '\\000\\000\\000\\030ftypisom' > "$out"
      head -c #{size} /dev/zero >> "$out"
      exit 0
    SH
  end

  def temp_outputs
    Dir.glob(File.join(Dir.tmpdir, "clacky-video-*"))
  end

  it "returns nil when ffmpeg is not available" do
    allow(described_class).to receive(:ffmpeg_path).and_return(nil)
    expect(described_class.compress(source)).to be_nil
  end

  it "returns nil for a missing or empty input" do
    stub_ffmpeg(success_script)
    expect(described_class.compress(File.join(dir, "missing.mov"))).to be_nil
    empty = File.join(dir, "empty.mov")
    File.binwrite(empty, "")
    expect(described_class.compress(empty)).to be_nil
  end

  it "returns a smaller mp4 capped at 30 fps and 720p" do
    stub_ffmpeg(success_script)
    out = described_class.compress(source)
    expect(out).not_to be_nil
    expect(File.exist?(out)).to be true
    expect(File.size(out)).to be < File.size(source)

    args = File.read(File.join(dir, "args.txt")).split("\n")
    expect(args).to include("fps='min(source_fps,30)',scale=-2:'min(720,ih)'")
    expect(args).to include("-crf", "28")
    expect(args).to include("-movflags", "+faststart")
  ensure
    File.delete(out) if out && File.exist?(out)
  end

  it "returns nil and removes the output when ffmpeg exits non-zero" do
    stub_ffmpeg(<<~SH)
      out=""
      for arg in "$@"; do out="$arg"; done
      printf '\\000\\000\\000\\030ftypisom' > "$out"
      head -c 64 /dev/zero >> "$out"
      exit 1
    SH
    before = temp_outputs
    expect(described_class.compress(source)).to be_nil
    expect(temp_outputs - before).to be_empty
  end

  it "returns nil when the output is not an mp4" do
    stub_ffmpeg(<<~SH)
      out=""
      for arg in "$@"; do out="$arg"; done
      head -c 64 /dev/zero > "$out"
      exit 0
    SH
    before = temp_outputs
    expect(described_class.compress(source)).to be_nil
    expect(temp_outputs - before).to be_empty
  end

  it "returns nil when the output is not smaller than the source" do
    stub_ffmpeg(success_script(size: File.size(source) + 100))
    before = temp_outputs
    expect(described_class.compress(source)).to be_nil
    expect(temp_outputs - before).to be_empty
  end

  it "kills ffmpeg and returns nil after the timeout" do
    stub_const("Clacky::Utils::VideoCompressor::TIMEOUT_SECONDS", 0.2)
    stub_ffmpeg("exec sleep 10\n")
    before = temp_outputs
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect(described_class.compress(source)).to be_nil
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    expect(elapsed).to be < 5
    expect(temp_outputs - before).to be_empty
  end

  it "returns nil when the ffmpeg binary cannot be executed" do
    path = File.join(dir, "ffmpeg")
    File.write(path, "not executable")
    File.chmod(0o644, path)
    allow(described_class).to receive(:ffmpeg_path).and_return(path)
    expect(described_class.compress(source)).to be_nil
  end
end
