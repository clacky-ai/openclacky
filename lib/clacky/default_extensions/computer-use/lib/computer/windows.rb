# frozen_string_literal: true

require "base64"
require "fileutils"
require "json"
require "open3"
require "timeout"
require_relative "ax"
require_relative "geometry"
require_relative "windows_keycodes"

module Clacky
  module Computer
    # Windows desktop backend, driven from inside WSL through interop.
    #
    # WHY interop rather than a native Windows build: Clacky runs inside WSL, and
    # WSL 2 has no display server that mirrors the Windows desktop, so the only
    # way to reach it is to start a Windows process. Interop children inherit the
    # session that launched WSL, which is what makes capture and input injection
    # land on the interactive desktop (session 1) instead of the invisible
    # session 0 where `CopyFromScreen` returns a blank frame and `wsl.exe` itself
    # refuses to run.
    #
    # WHY one PowerShell process per call: that startup is the single biggest
    # cost (~0.3-1s), so the Windows side takes a whole operation — capture plus
    # downscale plus grid, or a complete drag with interpolated moves — instead of
    # exposing chatty primitives.
    #
    # Coordinates are physical pixels of the virtual desktop, which is both the
    # space SetCursorPos consumes and the space a full-desktop capture produces,
    # so no scale factor is involved.
    class Windows
      class InteropError < ::Clacky::Computer::BackendError; end

      WINDOWS_DIR = "/mnt/c/Windows"
      SYSTEM32_DIR = "#{WINDOWS_DIR}/System32"
      SYSTEM32_WINDOWS_PATH = "C:\\Windows\\System32"
      POWERSHELL = "#{SYSTEM32_DIR}/WindowsPowerShell/v1.0/powershell.exe"
      AGENT_FILENAME = "windows_agent.ps1"
      SHARED_WSL_DIR = "/mnt/c/Users/Public/clacky-computer"
      SHOTS_WSL_DIR = "#{SHARED_WSL_DIR}/shots"
      WINDOWS_DRIVE = %r{\A/mnt/([a-z])/(.*)\z}
      DRIVE_LETTER = %r{\A([a-zA-Z]):[/\\](.*)\z}
      CALL_TIMEOUT = 90

      PERMISSION_HINT = "Start WSL from an interactive Windows desktop session — open Windows Terminal " \
                        "or PowerShell on the desktop and run `wsl` there. A WSL instance started by a " \
                        "service or scheduled task runs in session 0 and cannot see the desktop.".freeze

      # WSL reports itself in /proc/version; the /mnt/c check rules out a Linux
      # box that happens to mount a Windows share elsewhere.
      def self.wsl?
        platform = RUBY_PLATFORM
        return false unless platform.include?("linux")

        version = begin
          File.read("/proc/version")
        rescue StandardError
          ""
        end
        version.downcase.include?("microsoft") && File.directory?("/mnt/c/Windows")
      end

      def initialize
        @displays = nil
      end

      def interop_available?
        File.executable?(POWERSHELL)
      end

      # ---- capabilities ----

      # Windows has no TCC-style gate; the failure mode is a wrong desktop
      # session, which `diagnostics` reports instead.
      def screen_recording_allowed?
        true
      end

      def accessibility_allowed?
        true
      end

      def missing_permissions
        []
      end

      def require_permissions!
        true
      end

      def supports_ax_tree?
        true
      end

      def supports_window_capture?
        true
      end

      def supports_window_list?
        true
      end

      def supports_targeted_input?
        false
      end

      def displays
        @displays ||= begin
          screens = run("info")["screens"]
          # PowerShell collapses a one-element array to an object on the way out.
          screens = [screens] if screens.is_a?(Hash)
          Array(screens).map do |screen|
            width = screen["width"].to_i
            height = screen["height"].to_i
            Geometry::Display.new(screen["id"].to_i, screen["x"].to_i, screen["y"].to_i,
                                  width, height, width, height,
                                  screen["primary"] ? true : false, false, true)
          end
        end
      end

      def cursor
        position = run("info")["cursor"]
        return nil unless position

        [position["x"].to_f, position["y"].to_f]
      end

      # ---- capture ----

      def capture(path:, display: nil, rect: nil, max_width: nil, grid_step: nil, window: nil)
        rect = display.rect if rect.nil? && display
        target = windows_visible_path(path)
        params = { path: windows_path(target) }
        if window
          params[:hwnd] = window[:number].to_i
        elsif rect
          x, y, width, height = rect
          params[:x] = x.round
          params[:y] = y.round
          params[:width] = width.round
          params[:height] = height.round
        end
        params[:max_width] = max_width.to_i if max_width && max_width.to_i > 0
        params[:grid_step] = grid_step.to_i if grid_step && grid_step.to_i > 0

        result = run("capture", params)
        Geometry::Capture.new(
          origin_x: result["origin_x"].to_f,
          origin_y: result["origin_y"].to_f,
          points_width: result["points_width"].to_f,
          points_height: result["points_height"].to_f,
          path: target,
          model_path: wsl_path(result["model_path"]),
          image_width: result["image_width"].to_i,
          image_height: result["image_height"].to_i
        )
      end

      # ---- window list ----

      def windows(app: nil)
        list = window_entries
        return list if app.nil? || app.to_s.empty?

        filter = app.to_s.downcase
        list.select do |entry|
          entry[:owner].to_s.downcase == filter || entry[:name].to_s.downcase.include?(filter)
        end
      end

      # Windows keeps no separate layer list: the topmost entry of the z-ordered
      # enumeration is the window in front.
      def front_window(app: nil)
        list = windows(app: app)
        return nil if list.empty?
        return list.first unless app.nil? || app.to_s.empty?

        list.find { |entry| entry[:foreground] } ||
          list.find { |entry| !entry[:name].to_s.empty? } ||
          list.first
      end

      def app_pid(name)
        filter = name.to_s.downcase
        entry = window_entries.find do |candidate|
          candidate[:owner].to_s.downcase == filter || candidate[:name].to_s.downcase.include?(filter)
        end
        return entry[:pid] if entry && entry[:pid].to_i.positive?

        raise ArgumentError, "no running app named #{name.inspect} — `windows` lists what is on screen"
      end

      private def window_entries
        list = wrap_list(run("windows")["windows"]).compact
        list.map do |entry|
          {
            number: entry["hwnd"].to_i,
            owner: entry["app"].to_s,
            pid: entry["pid"].to_i,
            x: entry["x"].to_i,
            y: entry["y"].to_i,
            width: entry["width"].to_i,
            height: entry["height"].to_i,
            name: entry["title"].to_s,
            foreground: entry["foreground"] ? true : false
          }
        end
      end

      # ---- accessibility tree ----

      def ax_tree(app: nil, window: false, menu_bar: false, max_depth: 10, max_elements: 200,
                  with_actions: false)
        target = ax_target_app(app)
        payload = run("tree", pid: target[:pid], window: window ? true : false,
                              menu_bar: menu_bar ? true : false,
                              max_depth: max_depth.to_i,
                              max_elements: max_elements.to_i,
                              with_actions: with_actions ? true : false)
        root = node_from_json(payload["root"]) || { role: "AXApplication", children: [] }
        root[:role] = "AXApplication"
        root[:title] = nil
        { app: target[:name], pid: target[:pid], root: root }
      end

      def ax_frame(pid:, path:, role: nil, name: nil, rect: nil)
        payload = element_command("frame", pid: pid, path: path, role: role, name: name, rect: rect)
        element_frame(payload)
      end

      def ax_press(pid:, path:, role: nil, name: nil, rect: nil)
        payload = element_command("press", pid: pid, path: path, role: role, name: name, rect: rect)
        element_frame(payload)
      end

      def ax_set_value(pid:, path:, role: nil, name: nil, rect: nil, text:)
        payload = element_command("setvalue", pid: pid, path: path, role: role, name: name,
                                             rect: rect, text: text.to_s)
        element_frame(payload).merge(value: payload["value"].to_s)
      end

      private def ax_target_app(name)
        if name.nil? || name.to_s.empty?
          entry = front_window
          raise BackendError, "no on-screen window to read — activate the app you want first" if entry.nil?

          return { name: entry[:owner], pid: entry[:pid] }
        end

        { name: name.to_s, pid: app_pid(name) }
      end

      private def element_command(command, pid:, path:, role: nil, name: nil, rect: nil, **extra)
        params = {
          pid: pid.to_i,
          path: Array(path).map(&:to_i),
          role: role.to_s,
          name: name.to_s,
          rect: rect && Array(rect).map(&:to_i)
        }
        params.merge!(extra) unless extra.empty?
        run(command, params)
      rescue StaleElementError
        raise StaleElementError, "the element #{AXTree.role_label(role)} #{AXTree.quote(name)} " \
                                 "is gone — run tree again"
      end

      private def element_frame(payload)
        {
          rect: normalize_rect(payload["rect"]),
          role: payload["role"].to_s,
          title: presence(payload["title"])
        }
      end

      private def normalize_rect(value)
        return nil unless value.is_a?(Array) && value.length == 4

        value.map(&:to_i)
      end

      private def presence(value)
        text = value.to_s
        text.empty? ? nil : text
      end

      private def node_from_json(raw)
        return nil unless raw.is_a?(Hash)

        node = {
          role: raw["role"].to_s,
          title: presence(raw["title"]),
          value: presence(raw["value"]),
          description: presence(raw["description"]),
          enabled: raw.key?("enabled") ? (raw["enabled"] ? true : false) : nil,
          focused: raw["focused"] ? true : false,
          rect: normalize_rect(raw["rect"])
        }
        actions = raw["actions"]
        node[:actions] = Array(actions).map(&:to_s) if actions.is_a?(Array) && !actions.empty?
        children = raw["children"]
        if children.is_a?(Array)
          node[:children] = children.map { |child| node_from_json(child) }.compact
        end
        node
      end

      # ---- input injection ----

      def move(x, y)
        run("move", x: x.round, y: y.round)
      end

      def click(x, y, button: "left", count: 1, modifiers: [])
        run("click", x: x.round, y: y.round, button: button.to_s, count: count.to_i,
                     modifiers: WindowsKeycodes.modifier_vks(modifiers))
      end

      def drag(from_x, from_y, to_x, to_y, button: "left", duration: 0.3)
        run("drag", from_x: from_x.round, from_y: from_y.round,
                   to_x: to_x.round, to_y: to_y.round, button: button.to_s)
      end

      def scroll(x, y, dx, dy)
        run("scroll", x: x.round, y: y.round, dx: dx.to_i, dy: dy.to_i)
      end

      def type(text)
        run("type", text: text.to_s)
        true
      end

      def key(combo, repeat: 1)
        modifiers, name = WindowsKeycodes.parse(combo)
        code = WindowsKeycodes.code_for(name)
        raise ArgumentError, "unknown key #{name.inspect} in #{combo.inspect}" if code.nil?

        run("key", vk: code, modifiers: WindowsKeycodes.modifier_vks(modifiers),
                   repeat: repeat.to_i)
        true
      end

      def hold_key(combo, duration: 1.0)
        modifiers, key = WindowsKeycodes.parse(combo)
        # `hold "shift"` names a lone modifier; parse reads a single part as the
        # key, so fold it back into the modifier list.
        modifiers = [key] if modifiers.empty? && WindowsKeycodes.modifier?(key)
        codes = WindowsKeycodes.modifier_vks(modifiers)
        raise ArgumentError, "no modifier keys in #{combo.inspect}" if codes.empty?

        run("hold", modifiers: codes, duration: duration.to_f)
        true
      end

      # Brings a running app to the front or starts a stopped one. Returns
      # [opened, frontmost_title_or_error, expected_title]; the title
      # comparison in the CLI turns a failed focus into its "asked to focus"
      # wording instead of claiming success.
      #
      # The name is resolved here rather than in the agent so the rules stay
      # testable: a running process or window title, an installed app from the
      # start menu (localized names and AppIDs), an .exe path, or a bare name
      # that lives in System32. A name matching several apps is refused, not
      # guessed.
      def activate(app_name, wait: 2.0)
        name = app_name.to_s.strip
        target = resolve_target(name)
        return [false, target[:error], nil] if target.is_a?(Hash) && target[:error]
        return [false, not_found_message(name), nil] if target.nil?

        result = run("activate", target: target, wait: wait.to_f)
        return [false, result["error"].to_s, nil] if result["error"]

        [result["opened"] ? true : false, result["front"].to_s, result["target_title"].to_s]
      end

      private def resolve_target(name)
        return nil if name.empty?

        path = explicit_path(name)
        return { kind: "launch", path: path, label: exe_label(path) } if path

        data = lookup_data
        resolve_running(data[:processes], name) ||
          resolve_installed(data[:start_apps], name) ||
          resolve_system32(name)
      end

      # A path the caller spelled out is only launched when the file is there —
      # a typo should not turn into "opened".
      private def explicit_path(name)
        if (match = name.match(WINDOWS_DRIVE))
          return File.file?(name) ? "#{match[1].upcase}:\\#{match[2].tr('/', '\\')}" : nil
        end
        if name.match?(DRIVE_LETTER)
          return File.file?(wsl_path(name)) ? name : nil
        end

        nil
      end

      # The names `windows` prints as a window's app that are plain executables
      # in System32 (cmd, calc, osk, notepad.exe) and have no start menu entry.
      private def resolve_system32(name)
        return nil if name.include?("/") || name.include?("\\")

        exe = name.downcase.end_with?(".exe") ? name : "#{name}.exe"
        return nil unless File.file?(File.join(SYSTEM32_DIR, exe))

        { kind: "launch", path: "#{SYSTEM32_WINDOWS_PATH}\\#{exe}", label: exe_label(exe) }
      end

      # "C:\Tools\foo.exe" -> "foo"; File.basename cannot split a Windows path
      # when the backend runs inside WSL.
      private def exe_label(path)
        path.split(/[\\\/]/).last.to_s.sub(/\.[^.]+\z/, "")
      end

      # A name read off `windows` is a process name (Notepad); a user may also
      # call the app by its localized title (计算器), which for a packaged app
      # belongs to ApplicationFrameHost rather than to a process of its own.
      private def resolve_running(processes, name)
        wanted = name.downcase
        exact = processes.select { |p| p[:app].downcase == wanted }
        return window_target(exact.first) unless exact.empty?

        exact_title = processes.select { |p| p[:title].downcase == wanted }
        return window_target(exact_title.first) if exact_title.size == 1
        return { error: ambiguous_running_error(name, exact_title) } if exact_title.size > 1

        partial = processes.select do |p|
          p[:app].downcase.include?(wanted) || p[:title].downcase.include?(wanted)
        end
        return window_target(partial.first) if partial.size == 1
        return { error: ambiguous_running_error(name, partial) } if partial.size > 1

        nil
      end

      private def resolve_installed(apps, name)
        wanted = name.downcase
        exact = app_matches(apps.select do |a|
          a[:name].downcase == wanted || a[:appid].downcase == wanted
        end)
        return launch_target(exact.first) if exact.size == 1
        return { error: ambiguous_installed_error(name, exact) } if exact.size > 1

        partial = app_matches(apps.select do |a|
          a[:name].downcase.include?(wanted) || a[:appid].downcase.include?(wanted)
        end)
        return launch_target(partial.first) if partial.size == 1
        return { error: ambiguous_installed_error(name, partial) } if partial.size > 1

        nil
      end

      # One AppID can appear under several names (language variants), so the
      # candidates are counted by AppID: that is the thing being launched.
      private def app_matches(apps)
        seen = {}
        apps.each { |app| seen[app[:appid]] ||= app }
        seen.values
      end

      private def window_target(process)
        { kind: "window", hwnd: process[:hwnd] }
      end

      private def launch_target(app)
        { kind: "launch", appid: app[:appid], label: app[:name] }
      end

      # PowerShell serializes a lone array element as the element itself.
      private def wrap_list(value)
        return [] if value.nil?
        return value if value.is_a?(Array)

        [value]
      end

      private def lookup_data
        payload = run("lookup")
        processes = wrap_list(payload["processes"]).map do |entry|
          {
            pid: entry["pid"].to_i,
            app: entry["app"].to_s,
            title: entry["title"].to_s,
            hwnd: entry["hwnd"].to_i
          }
        end.reject { |entry| entry[:hwnd].zero? }

        apps = wrap_list(payload["start_apps"]).map do |entry|
          { name: entry["name"].to_s, appid: entry["appid"].to_s }
        end.reject { |entry| entry[:name].empty? || entry[:appid].empty? }

        { processes: processes, start_apps: apps }
      end

      private def ambiguous_running_error(name, processes)
        shown = processes.first(5).map { |p| "#{p[:app]} (pid #{p[:pid]}, #{p[:title].inspect})" }
        more = processes.size > shown.size ? ", ..." : ""
        "#{processes.size} running windows match #{name.inspect}: " \
          "#{shown.join(', ')}#{more} — pass the window title"
      end

      private def ambiguous_installed_error(name, apps)
        shown = apps.first(5).map { |a| "#{a[:name]} (#{a[:appid]})" }
        more = apps.size > shown.size ? ", ..." : ""
        "#{apps.size} installed applications match #{name.inspect}: " \
          "#{shown.join(', ')}#{more} — pass the exact name or a path"
      end

      private def not_found_message(name)
        "no running app or installed application matches #{name.inspect} — " \
          "`windows` lists what is on screen"
      end

      # ---- diagnostics ----

      # Returns [lines, problems] for `doctor`: what the agent can see, and what
      # would make it silently useless.
      def diagnostics
        lines = []
        problems = []
        unless interop_available?
          problems << "Windows interop is unavailable (#{POWERSHELL} not found) — WSL 2 on Windows 11 is required"
          return [lines, problems]
        end

        info = run("info")
        session = info["session_id"].to_i
        lines << "windows session: #{session} (user #{info['user']}@#{info['computer']})"
        if session.zero?
          problems << "the agent is running in session 0, which has no desktop — #{PERMISSION_HINT}"
        end
        position = info["cursor"]
        lines << "cursor: #{position['x']},#{position['y']}" if position
        lines << "foreground window: #{info['foreground']}"
        displays.each do |display|
          lines << "display #{display.id}#{display.main ? ' (main)' : ''}: " \
                   "#{display.width}x#{display.height} at #{display.origin_x},#{display.origin_y}"
        end
        [lines, problems]
      end

      # ---- agent plumbing ----

      def run(command, params = {})
        ensure_agent!
        encoded = Base64.strict_encode64(JSON.generate(params))
        stdout, stderr, status = Timeout.timeout(CALL_TIMEOUT) do
          Open3.capture3(POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                         "-File", windows_path(agent_wsl_path),
                         "-Command", command.to_s, "-ParamsB64", encoded)
        end
        payload = parse_reply(stdout, stderr, status)
        unless payload["ok"] == true
          raise StaleElementError, payload["error"].to_s if payload["stale"]
          raise UnsupportedActionError, "#{command}: #{payload['error']}" if payload["unsupported"]

          raise InteropError, "#{command}: #{payload['error']}"
        end

        payload
      rescue Timeout::Error
        raise InteropError, "#{command}: the Windows agent did not answer within #{CALL_TIMEOUT}s"
      rescue Errno::ENOENT
        raise InteropError, "#{command}: cannot start #{POWERSHELL} — run WSL on a Windows host"
      end

      private def parse_reply(stdout, stderr, status)
        text = stdout.to_s
        match = text.match(/\{.*\}\s*\z/m)
        if match.nil?
          # A lone `{` means something JSON-shaped arrived but was cut short —
          # that points at the agent, not at the wrong program being launched.
          if text.include?("{")
            raise InteropError, "the Windows agent returned unreadable JSON: #{text.strip[0, 200]}"
          end

          detail = [stderr.to_s.strip, text.strip].reject(&:empty?).join(" / ")
          raise InteropError, "the Windows agent returned no JSON (exit #{status.exitstatus}): #{detail[0, 300]}"
        end

        JSON.parse(match[0])
      rescue JSON::ParserError
        raise InteropError, "the Windows agent returned unreadable JSON: #{match[0][0, 200]}"
      end

      private def agent_wsl_path
        File.join(SHARED_WSL_DIR, AGENT_FILENAME)
      end

      # The agent must run from a Windows path because it is PowerShell that
      # loads it, and PowerShell has no view of the WSL filesystem.
      private def ensure_agent!
        FileUtils.mkdir_p(SHARED_WSL_DIR)
        source = File.join(__dir__, AGENT_FILENAME)
        target = agent_wsl_path
        return if File.exist?(target) && File.read(target) == File.read(source)

        FileUtils.cp(source, target)
      end

      # A path the Windows side can open: anything already on a mounted drive
      # passes through, anything inside the WSL filesystem is relocated to the
      # shared directory so the capture is not lost.
      private def windows_visible_path(path)
        expanded = File.expand_path(path)
        return expanded if expanded.match?(WINDOWS_DRIVE)

        FileUtils.mkdir_p(SHOTS_WSL_DIR)
        File.join(SHOTS_WSL_DIR, File.basename(expanded))
      end

      private def windows_path(path)
        match = File.expand_path(path).match(WINDOWS_DRIVE)
        raise InteropError, "#{path} is not on a Windows drive" unless match

        "#{match[1].upcase}:\\#{match[2].tr('/', '\\')}"
      end

      private def wsl_path(path)
        match = path.to_s.match(DRIVE_LETTER)
        return path unless match

        "/mnt/#{match[1].downcase}/#{match[2].tr('\\', '/')}"
      end
    end
  end
end
