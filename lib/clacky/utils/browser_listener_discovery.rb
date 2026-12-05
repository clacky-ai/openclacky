# frozen_string_literal: true

require "open3"
require "timeout"
require "json"

module Clacky
  module Utils
    # Best-effort approval-mode fallback when profile access is denied.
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
        listeners.uniq { |item| item[:port] }.map do |item|
          item.merge(mode: :ws_endpoint, value: "ws://127.0.0.1:#{item[:port]}/devtools/browser")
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
