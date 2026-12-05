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
      expect(described_class).to receive(:endpoint_for_port).with(54321).once.and_return(
        mode: :ws_endpoint, value: "ws://127.0.0.1:54321/devtools/browser", approval_candidate: true
      )
      expect(described_class).not_to receive(:endpoint_for_port).with(9222)
      expect(described_class.candidates.first).to include(name: "Microsoft Edge", port: 54321, approval_candidate: true)
    end

    it "degrades gracefully when the OS utility is unavailable" do
      allow(described_class).to receive(:command_output).and_raise(Errno::ENOENT)
      expect(described_class.candidates).to eq([])
    end

    it "uses Windows process-owned listeners under WSL" do
      allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(:wsl)
      expect(described_class).to receive(:command_output).with("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", anything)
        .and_return('[{"name":"msedge","pid":20,"port":54321}]')
      expect(described_class).to receive(:endpoint_for_port).with(54321).and_return(
        mode: :ws_endpoint, value: "ws://127.0.0.1:54321/devtools/browser/id"
      )
      expect(described_class.candidates.first).to include(name: "msedge", port: 54321)
    end

    it "does not invent ports on unsupported systems" do
      allow(Clacky::Utils::EnvironmentDetector).to receive(:os_type).and_return(:unknown)
      expect(described_class).not_to receive(:command_output)
      expect(described_class.candidates).to eq([])
    end
  end

  describe ".endpoint_for_port" do
    # Exercise real HTTP parsing on an ephemeral loopback port, without Chrome
    # or a WebSocket connection (which would trigger a real consent dialog).
    def with_response(code, body)
      server = TCPServer.new("127.0.0.1", 0)
      port = server.addr[1]
      thread = Thread.new do
        socket = server.accept
        while (line = socket.gets) && line != "\r\n"; end
        payload = body.respond_to?(:call) ? body.call(port) : body
        socket.write("HTTP/1.1 #{code}\r\nContent-Length: #{payload.bytesize}\r\nConnection: close\r\n\r\n#{payload}")
      ensure
        socket&.close
      end
      yield port
    ensure
      server&.close
      thread&.kill
      thread&.join
    end

    it "uses the full endpoint from legacy HTTP discovery" do
      body = ->(port) { JSON.generate("webSocketDebuggerUrl" => "ws://localhost:#{port}/devtools/browser/id") }
      with_response("200 OK", body) do |port|
        expect(described_class.endpoint_for_port(port)).to eq(
          mode: :ws_endpoint, value: "ws://127.0.0.1:#{port}/devtools/browser/id"
        )
      end
    end

    it "treats HTTP 404 as an approval-mode candidate, not a confirmed connection" do
      with_response("404 Not Found", "") do |port|
        expect(described_class.endpoint_for_port(port)).to eq(
          mode: :ws_endpoint, value: "ws://127.0.0.1:#{port}/devtools/browser", approval_candidate: true
        )
      end
    end

    ["ws://example.com:9222/devtools/browser/id", "ws://127.0.0.1:1/devtools/browser/id"].each do |endpoint|
      it "rejects an endpoint outside the discovered listener: #{endpoint}" do
        with_response("200 OK", JSON.generate("webSocketDebuggerUrl" => endpoint)) do |port|
          expect(described_class.endpoint_for_port(port)).to be_nil
        end
      end
    end

    [["200 OK", "not json"], ["200 OK", "[]"], ["200 OK", "{}"],
     ["302 Found", ""], ["403 Forbidden", ""], ["500 Error", ""],
     ["200 OK", "x" * 16_385]].each do |code, body|
      it "rejects unsupported or malformed discovery responses (#{code}, #{body.bytesize} bytes)" do
        with_response(code, body) { |port| expect(described_class.endpoint_for_port(port)).to be_nil }
      end
    end
  end
end
