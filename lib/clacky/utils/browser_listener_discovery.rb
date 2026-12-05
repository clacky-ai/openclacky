# frozen_string_literal: true

require "open3"
require "timeout"
require "net/http"
require "json"

module Clacky
  module Utils
    # Best-effort fallback when profile files cannot supply an endpoint.
    # Only inspect browser-owned IPv4 loopback listeners; never scan arbitrary ports.
    module BrowserListenerDiscovery
      BROWSER_PROCESS = /\A(?:Google Chrome(?: Beta| Canary)?|Microsoft Edge(?: Beta| Dev| Canary)?|chrome|google-chrome(?:-beta|-unstable)?|msedge|microsoft-edge(?:-beta|-dev)?)\z/i.freeze

      def self.candidates
        listeners = case EnvironmentDetector.os_type
                    when :macos then parse_lsof(command_output("lsof", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"))
                    when :linux then parse_ss(command_output("ss", "-H", "-ltnp"))
                    when :wsl then windows_listeners
                    else []
                    end
        listeners.uniq { |item| item[:port] }.filter_map do |item|
          endpoint = endpoint_for_port(item[:port])
          item.merge(endpoint) if endpoint
        end
      rescue StandardError => e
        Clacky::Logger.debug("[BrowserDetector] Listener discovery failed: #{e.class}: #{e.message}")
        []
      end

      def self.parse_lsof(output)
        process = nil
        pid = nil
        output.lines.filter_map do |line|
          case line[0]
          when "p" then pid = line[1..-1].strip; nil
          when "c" then process = line[1..-1].strip; nil
          when "n"
            match = line.strip.match(/\An127\.0\.0\.1:(\d+)\z/)
            listener(process, pid, match[1]) if match
          end
        end
      end

      def self.parse_ss(output)
        output.lines.filter_map do |line|
          fields = line.split
          address = fields[3].to_s.match(/\A127\.0\.0\.1:(\d+)\z/)
          owner = line.match(/users:\(\("([^"]+)",pid=(\d+)/)
          listener(owner[1], owner[2], address[1]) if address && owner
        end
      end

      def self.windows_listeners
        script = <<~PS
          $ErrorActionPreference = 'Stop'
          $browserProcesses = @(Get-Process -Name chrome,msedge -ErrorAction SilentlyContinue)
          $rows = @(Get-NetTCPConnection -State Listen | Where-Object {
            $_.LocalAddress -eq '127.0.0.1' -and $browserProcesses.Id -contains $_.OwningProcess
          } | ForEach-Object {
            $owner = $browserProcesses | Where-Object Id -eq $_.OwningProcess | Select-Object -First 1
            [PSCustomObject]@{name=$owner.ProcessName; pid=$_.OwningProcess; port=$_.LocalPort}
          })
          ConvertTo-Json -InputObject $rows -Compress
        PS
        rows = JSON.parse(command_output("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script))
        rows.filter_map { |row| listener(row["name"], row["pid"], row["port"]) }
      end

      def self.listener(name, pid, port)
        return unless BROWSER_PROCESS.match?(name.to_s) && (1..65_535).cover?(port.to_i)

        { name: name, pid: pid.to_i, port: port.to_i }
      end

      def self.endpoint_for_port(port)
        # Disable proxy inheritance for loopback discovery. HTTP 404 is expected in
        # approval mode; it is a candidate, not proof of a successful CDP session.
        http = Net::HTTP.new("127.0.0.1", port, nil)
        http.open_timeout = 0.5
        http.read_timeout = 0.5
        response = nil
        body = +""
        Timeout.timeout(1) do
          http.request_get("/json/version") do |res|
            response = res
            res.read_body do |chunk|
              body << chunk
              raise IOError, "Discovery response too large" if body.bytesize > 16_384
            end
          end
        end
        if response.code == "404"
          { mode: :ws_endpoint, value: "ws://127.0.0.1:#{port}/devtools/browser", approval_candidate: true }
        elsif response.code == "200"
          data = JSON.parse(body)
          return unless data.is_a?(Hash)

          ws = data["webSocketDebuggerUrl"]
          # Do not follow redirects or accept a remote/different-port endpoint.
          return unless ws.is_a?(String) && ws.match?(%r{\Aws://(?:127\.0\.0\.1|localhost):#{port}/devtools/browser/[^\s/?#]+\z})

          { mode: :ws_endpoint, value: ws.sub("ws://localhost:", "ws://127.0.0.1:") }
        end
      rescue StandardError => e
        Clacky::Logger.debug("[BrowserDetector] Listener #{port}: #{e.class}: #{e.message}")
        nil
      end

      def self.command_output(*argv)
        Open3.popen2e(*argv) do |stdin, stdout, thread|
          stdin.close
          begin
            Timeout.timeout(5) do
              output = stdout.read
              thread.value.success? ? output : ""
            end
          ensure
            if thread.alive?
              Process.kill("KILL", thread.pid) rescue nil
              thread.join
            end
          end
        end
      end
    end
  end
end
