# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::Utils::BrowserDetector do
  let(:path) { "/profiles/chrome/DevToolsActivePort" }

  before do
    allow(described_class).to receive(:user_data_dirs).and_return(["/profiles/chrome"])
    allow(File).to receive(:read).and_call_original
    allow(described_class).to receive(:tcp_open?).and_return(false)
  end

  it "prefers the endpoint file, including a non-default port" do
    allow(File).to receive(:read).with(path, encoding: "utf-8").and_return("54321\n/devtools/browser/id\n")
    allow(described_class).to receive(:tcp_open?).with("127.0.0.1", 54321).and_return(true)
    expect(described_class).not_to receive(:detect_via_default_ports)
    expect(described_class.detect).to include(value: "ws://127.0.0.1:54321/devtools/browser/id", status: :ok)
  end

  [Errno::EPERM, Errno::EACCES, Errno::ENOENT].each do |error|
    it "falls back to the next open default port after #{error}" do
      allow(File).to receive(:read).with(path, encoding: "utf-8").and_raise(error, path)
      allow(described_class).to receive(:tcp_open?).with("127.0.0.1", 9223).and_return(true)
      expect(described_class.detect).to eq(mode: :ws_endpoint,
                                          value: "ws://127.0.0.1:9223/devtools/browser", status: :ok)
    end
  end

  it "tries default ports in order and stops at the first open port" do
    expect(described_class).to receive(:tcp_open?).with("127.0.0.1", 9222).ordered.and_return(false)
    expect(described_class).to receive(:tcp_open?).with("127.0.0.1", 9223).ordered.and_return(false)
    expect(described_class).to receive(:tcp_open?).with("127.0.0.1", 9224).ordered.and_return(true)
    expect(described_class.detect_via_default_ports).to include(value: "ws://127.0.0.1:9224/devtools/browser")
  end

  it "returns not_found when neither file detection nor default ports work" do
    allow(File).to receive(:read).with(path, encoding: "utf-8").and_raise(Errno::EPERM, path)
    expect(described_class.detect).to eq(status: :not_found)
  end
end
