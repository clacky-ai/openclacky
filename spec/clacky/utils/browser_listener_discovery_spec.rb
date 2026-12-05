# frozen_string_literal: true

require "spec_helper"
require "clacky/utils/browser_listener_discovery"

RSpec.describe Clacky::Utils::BrowserListenerDiscovery do
  describe ".parse_lsof" do
    it "keeps Chrome and Edge loopback ports and excludes other processes and interfaces" do
      output = <<~LSOF
        p10
        cGoogle Chrome
        n127.0.0.1:9222
        p20
        cMicrosoft Edge
        n127.0.0.1:62883
        n*:9333
        n192.168.1.2:9444
        n[::1]:9555
        p30
        cnode
        n127.0.0.1:9223
        p40
        cGoogle Chrome Helper
        n127.0.0.1:9666
      LSOF
      expect(described_class.parse_lsof(output)).to eq([
        { name: "Google Chrome", pid: 10, port: 9222 },
        { name: "Microsoft Edge", pid: 20, port: 62883 }
      ])
    end
  end

  describe ".parse_ss" do
    it "extracts Linux browser listeners with owning process information" do
      output = <<~SS
        LISTEN 0 10 127.0.0.1:54321 0.0.0.0:* users:(("msedge",pid=20,fd=7))
        LISTEN 0 10 127.0.0.1:9222 0.0.0.0:* users:(("chrome",pid=10,fd=8))
        LISTEN 0 10 127.0.0.1:9223 0.0.0.0:* users:(("node",pid=30,fd=9))
        LISTEN 0 10 127.0.0.1:9224 0.0.0.0:*
        LISTEN 0 10 0.0.0.0:9225 0.0.0.0:* users:(("chrome",pid=40,fd=8))
      SS
      expect(described_class.parse_ss(output)).to eq([
        { name: "msedge", pid: 20, port: 54321 },
        { name: "chrome", pid: 10, port: 9222 }
      ])
    end
  end

  describe ".candidates" do
    before do
      allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(:macos)
    end

    it "deduplicates browser ports and checks only discovered listeners" do
      allow(described_class).to receive(:command_output).and_return("p10\ncMicrosoft Edge\nn127.0.0.1:54321\nn127.0.0.1:54321\np20\ncnode\nn127.0.0.1:9222\n")
      expect(described_class.candidates).to eq([
        { name: "Microsoft Edge", pid: 10, port: 54321,
          mode: :ws_endpoint, value: "ws://127.0.0.1:54321/devtools/browser" }
      ])
    end

    it "degrades gracefully when the OS utility is unavailable" do
      allow(described_class).to receive(:command_output).and_raise(Errno::ENOENT)
      expect(described_class.candidates).to eq([])
    end

    it "uses Windows process-owned listeners under WSL" do
      allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(:wsl)
      expect(described_class).to receive(:command_output).with("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", anything)
        .and_return('[{"name":"msedge","pid":20,"port":54321}]')
      expect(described_class.candidates.first).to include(name: "msedge", port: 54321)
    end

    it "does not invent ports on unsupported systems" do
      allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(:unknown)
      expect(described_class).not_to receive(:command_output)
      expect(described_class.candidates).to eq([])
    end
  end

end
