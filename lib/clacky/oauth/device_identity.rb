# frozen_string_literal: true

require "fileutils"
require "securerandom"
require "socket"
require "rbconfig"
require_relative "../utils/encoding"

module Clacky
  module OAuth
    # Device fingerprint headers required by Kimi's OAuth backend.
    #
    # The backend rejects token requests that do not identify the calling
    # device, so the id is persisted (0600) and reused across runs — a new id
    # per login would look like a new device every time.
    module DeviceIdentity
      module_function

      def headers(static_headers = {}, home: Dir.home)
        base = {}
        (static_headers || {}).each { |key, value| base[key.to_s] = value.to_s }
        base["X-Msh-Version"]     ||= Clacky::VERSION
        base["X-Msh-Device-Name"] ||= hostname
        base["X-Msh-Device-Model"] ||= device_model
        base["X-Msh-Os-Version"]  ||= RbConfig::CONFIG["host_os"].to_s
        base["X-Msh-Device-Id"]   ||= device_id(home: home)
        base
      end

      def device_id(home: Dir.home)
        path = File.join(File.expand_path(home), ".clacky", "oauth", "device_id")
        return File.read(path).strip if File.file?(path)

        FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
        id = SecureRandom.uuid
        File.open(path, File::WRONLY | File::CREAT | File::TRUNC, 0o600) { |file| file.write(id) }
        id
      rescue SystemCallError
        SecureRandom.uuid
      end

      def hostname
        Socket.gethostname.to_s
      rescue StandardError
        "openclacky"
      end

      def device_model
        [host_os_name, os_release, RUBY_PLATFORM.to_s.split("-").last].compact.reject(&:empty?).join(" ")
      end

      def host_os_name
        case RbConfig::CONFIG["host_os"].to_s
        when /darwin/ then "macOS"
        when /linux/  then "Linux"
        when /mswin|mingw/ then "Windows"
        else RbConfig::CONFIG["host_os"].to_s
        end
      end

      def os_release
        @os_release ||= if host_os_name == "macOS"
                          read_command("sw_vers -productVersion")
                        elsif host_os_name == "Linux"
                          File.read("/etc/os-release")[/^VERSION_ID="?([^"\n]+)"?/, 1] rescue nil
                        else
                          read_command("uname -r")
                        end
      end

      def read_command(command)
        value = Clacky::Utils::Encoding.cmd_to_utf8(`#{command} 2>/dev/null`, source_encoding: "UTF-8").strip
        value.empty? ? nil : value
      rescue StandardError
        nil
      end
    end
  end
end
