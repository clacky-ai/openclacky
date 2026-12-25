#!/usr/bin/env ruby
# frozen_string_literal: true

# Shell front-end for the computer-use extension.
#
# The agent drives the desktop through the `terminal` tool instead of a
# registered Ruby tool, which keeps ~1.2k tokens of tool schema out of every
# request. Each run is a fresh process, so the coordinate context travels
# through files: every capture writes a sidecar `.json` next to its PNG, and
# `last.json` in the state dir remembers the newest capture for commands that
# omit `--from`.

require "json"
require "fileutils"
require "securerandom"
require "shellwords"
require "stringio"
require "tmpdir"
require "yaml"

# Resolved from this file's own location so the script works both in the repo
# and inside an installed gem (whose path carries the version number).
EXTENSION_ROOT = File.expand_path("../../..", __dir__)
require File.join(EXTENSION_ROOT, "lib", "computer", "geometry")
require File.join(EXTENSION_ROOT, "lib", "computer", "ax")

module ComputerUse
  EXIT_OK = 0
  EXIT_USAGE = 1
  EXIT_PERMISSION = 2
  EXIT_STATE = 3
  EXIT_DISABLED = 4
  EXIT_UNSUPPORTED = 5

  STATE_DIR = File.join(Dir.tmpdir, "clacky-computer")
  SHOTS_DIR = File.join(STATE_DIR, "shots")
  LAST_STATE_PATH = File.join(STATE_DIR, "last.json")
  TREE_STATE_PATH = File.join(STATE_DIR, "tree.json")
  STATE_TTL_SECONDS = 120
  DEFAULT_MAX_WIDTH = 1512
  MAX_SCROLL_PIXELS = 5000
  MAX_WAIT_SECONDS = 30
  COORDINATE_TOLERANCE = 2
  CONFIG_PATH = File.join(Dir.home, ".clacky", "computer.yml")

  COMMANDS = %w[screenshot zoom click move drag scroll type key hold cursor activate
                tree press setvalue windows wait script doctor].freeze
  # Every command's accepted long options. parse_argv records any --flag it sees,
  # so an unknown or misspelled one is rejected instead of silently ignored.
  COMMAND_OPTIONS = {
    "screenshot" => %i[out app whole display max_width original grid],
    "zoom" => %i[from out grid],
    "click" => %i[from element button count mods],
    "move" => %i[from],
    "drag" => %i[from],
    "scroll" => %i[from dx dy],
    "type" => %i[pid app text],
    "key" => %i[repeat pid app],
    "hold" => %i[duration],
    "cursor" => [],
    "activate" => %i[wait],
    "tree" => %i[app window menubar depth max actions json],
    "press" => %i[element],
    "setvalue" => %i[element text],
    "windows" => %i[app json],
    "wait" => %i[seconds],
    "script" => %i[file],
    "doctor" => []
  }.freeze
  SCRIPT_FORBIDDEN = %w[script].freeze
  NUMBER = /\A-?\d+(\.\d+)?\z/
  DEFAULT_GRID_STEP = 200
  GRID_STEP_RANGE = (25..1000).freeze
  DEFAULT_TREE_DEPTH = 10
  MAX_TREE_DEPTH = 30
  DEFAULT_TREE_MAX = 200
  MAX_TREE_MAX = 2000
  MAX_SCRIPT_STEPS = 100

  class UsageError < StandardError; end
  class StateError < StandardError; end

  class CLI
    def initialize(argv: ARGV, stdout: $stdout, stderr: $stderr, backend: nil)
      @argv = argv.dup
      @stdout = stdout
      @stderr = stderr
      @injected_backend = backend
    end

    def run
      command = @argv.shift.to_s
      if command.empty? || %w[-h --help help].include?(command)
        @stdout.puts usage
        return command.empty? ? EXIT_USAGE : EXIT_OK
      end

      unless COMMANDS.include?(command)
        @stderr.puts "error: unknown command #{command.inspect}"
        @stderr.puts usage
        return EXIT_USAGE
      end

      if command != "doctor" && disabled_by_config?
        @stderr.puts "computer-use is switched off in #{CONFIG_PATH} (enabled: false)"
        return EXIT_DISABLED
      end

      positional, options = parse_argv(@argv)
      validate_options!(command, options)
      send("cmd_#{command}", positional, options) || EXIT_OK
    rescue UsageError => e
      @stderr.puts "error: #{e.message}"
      EXIT_USAGE
    rescue StateError, Clacky::Computer::StaleElementError => e
      @stderr.puts "error: #{e.message}"
      EXIT_STATE
    rescue Clacky::Computer::PermissionError => e
      @stderr.puts "permission: #{e.message}"
      EXIT_PERMISSION
    rescue Clacky::Computer::UnsupportedActionError => e
      @stderr.puts "error: #{e.message}"
      EXIT_UNSUPPORTED
    rescue Clacky::Computer::BackendError => e
      # The environment itself is not ready — the same situation a missing
      # permission leaves the caller in.
      @stderr.puts "error: #{e.message}"
      EXIT_PERMISSION
    rescue ArgumentError => e
      # A backend raises this for a key or combo it cannot map to a keycode.
      @stderr.puts "error: #{e.message}"
      EXIT_USAGE
    end

    private def cmd_screenshot(_positional, options)
      if options[:original] && options[:max_width]
        raise UsageError, "--original and --max-width are mutually exclusive"
      end

      max_width = if options[:original]
                    nil
                  else
                    options[:max_width] ? options[:max_width].to_i : DEFAULT_MAX_WIDTH
                  end
      grid_step = grid_step_for(options)
      window = window_for_capture(options)
      capture = backend.capture(path: shot_path(options),
                                display: display_for(options[:display]),
                                window: window,
                                max_width: max_width && max_width > 0 ? max_width : nil,
                                grid_step: grid_step)
      write_capture_state(capture)
      if window
        @stdout.puts "window #{window[:owner]} ##{window[:number]} " \
                     "(#{window[:x]},#{window[:y]} #{window[:width]}x#{window[:height]})"
      end
      report_capture(capture)
      if options[:original]
        @stdout.puts "full resolution — read #{capture.model_path} with image_max_width: 0 " \
                     "(downscaling there would defeat --original)"
      end
      EXIT_OK
    end

    private def cmd_zoom(positional, options)
      source = capture_for(options)
      x1, y1, x2, y2 = parse_quad(positional, "zoom")
      left = source.image_to_points(x1, y1)
      right = source.image_to_points(x2, y2)
      rect = zoom_rect(left, right)
      grid_step = grid_step_for(options)

      capture = backend.capture(path: shot_path(options), rect: rect,
                                grid_step: grid_step)
      write_capture_state(capture)
      report_capture(capture)
    end

    private def cmd_click(positional, options)
      button = (options[:button] || "left").to_s
      unless %w[left right middle].include?(button)
        raise UsageError, "--button must be left, right or middle"
      end

      count = options[:count] ? options[:count].to_i : 1
      raise UsageError, "--count must be 1..3" unless (1..3).cover?(count)

      if options[:element] && !positional.empty?
        raise UsageError, "click takes either X Y or --element N, not both"
      end

      if options[:element]
        target = element_target(options)
        points_x, points_y = element_center(target)
        label = element_label(target)
      else
        capture = capture_for(options)
        x, y = parse_pair(positional, "click")
        points_x, points_y = to_points(capture, x, y)
        label = "#{points_x.round},#{points_y.round} points"
      end

      backend.click(points_x, points_y, button: button, count: count,
                                       modifiers: split_list(options[:mods]))
      @stdout.puts "click #{button} x#{count} at #{label}"
    end

    private def cmd_move(positional, options)
      capture = capture_for(options)
      x, y = parse_pair(positional, "move")
      points_x, points_y = to_points(capture, x, y)

      backend.move(points_x, points_y)
      @stdout.puts "moved to #{points_x.round},#{points_y.round} points"
    end

    private def cmd_drag(positional, options)
      capture = capture_for(options)
      from_x, from_y, to_x, to_y = parse_quad(positional, "drag")
      start_x, start_y = to_points(capture, from_x, from_y)
      end_x, end_y = to_points(capture, to_x, to_y)

      backend.drag(start_x, start_y, end_x, end_y)
      @stdout.puts "dragged #{start_x.round},#{start_y.round} -> #{end_x.round},#{end_y.round} points"
    end

    private def cmd_scroll(positional, options)
      capture = capture_for(options)
      x, y = parse_pair(positional, "scroll")
      points_x, points_y = to_points(capture, x, y)
      dx = options[:dx] ? options[:dx].to_i : 0
      dy = options[:dy] ? options[:dy].to_i : 0
      if dx.zero? && dy.zero?
        raise UsageError, "scroll needs --dx and/or --dy (positive dy scrolls up)"
      end

      if [dx.abs, dy.abs].max > MAX_SCROLL_PIXELS
        raise UsageError, "scroll is capped at #{MAX_SCROLL_PIXELS} px per call"
      end

      backend.scroll(points_x, points_y, dx, dy)
      @stdout.puts "scrolled dx #{dx} dy #{dy} at #{points_x.round},#{points_y.round} points"
    end

    private def cmd_type(positional, options)
      text = positional.join(" ")
      text = options[:text].to_s if text.empty? && options[:text]
      raise UsageError, 'type needs text, e.g. type "hello world"' if text.empty?

      pid = target_pid_for(options)
      if pid
        backend.type(text, pid: pid)
        @stdout.puts "typed #{text.length} characters into pid #{pid}"
      else
        backend.type(text)
        @stdout.puts "typed #{text.length} characters"
      end
    end

    private def cmd_key(positional, options)
      combo = positional.first.to_s
      raise UsageError, 'key needs a combo, e.g. key "cmd+s"' if combo.strip.empty?

      repeat = options[:repeat] ? options[:repeat].to_i : 1
      raise UsageError, "--repeat must be 1..100" unless (1..100).cover?(repeat)

      pid = target_pid_for(options)
      if pid
        backend.key(combo, repeat: repeat, pid: pid)
        @stdout.puts "pressed #{combo} x#{repeat} in pid #{pid}"
      else
        backend.key(combo, repeat: repeat)
        @stdout.puts "pressed #{combo} x#{repeat}"
      end
    end

    private def cmd_hold(positional, options)
      combo = positional.first.to_s
      raise UsageError, 'hold needs a key, e.g. hold "shift"' if combo.strip.empty?

      duration = options[:duration] ? options[:duration].to_f : 1.0
      raise UsageError, "--duration must be 0.05..#{MAX_WAIT_SECONDS} seconds" unless (0.05..MAX_WAIT_SECONDS).cover?(duration)

      backend.hold_key(combo, duration: duration)
      @stdout.puts "held #{combo} for #{duration}s"
    end

    # macOS exposes no way to read the pointer, and every run is a fresh process,
    # so there is nothing to report — say so instead of guessing. Windows does
    # expose it, so report the real thing there.
    private def cmd_cursor(_positional, _options)
      position = backend.cursor
      if position.nil?
        @stdout.puts "cursor position is unknown; take a screenshot and locate the pointer in the image"
        return EXIT_OK
      end

      @stdout.puts "cursor at #{position[0].round},#{position[1].round} points"
      EXIT_OK
    end

    private def cmd_activate(positional, options)
      app = positional.join(" ").to_s
      raise UsageError, 'activate needs an application name, e.g. activate "WorkBuddy"' if app.strip.empty?

      wait = options[:wait] ? options[:wait].to_f : 2.0
      unless (0.1..MAX_WAIT_SECONDS).cover?(wait)
        raise UsageError, "--wait must be 0.1..#{MAX_WAIT_SECONDS} seconds"
      end

      opened, front, known = backend.activate(app, wait: wait)
      unless opened
        @stderr.puts "error: cannot open #{app.inspect} — #{front}"
        return EXIT_USAGE
      end

      if front.to_s.casecmp?(app) || (!known.nil? && front.to_s.casecmp?(known.to_s))
        @stdout.puts "activated #{app} (frontmost: #{front})"
      else
        @stdout.puts "asked the desktop to focus #{app}; frontmost is now #{front || 'unknown'}"
        @stdout.puts "take a screenshot to confirm the window you need is visible"
      end
      EXIT_OK
    end

    private def cmd_tree(_positional, options)
      require_ax_tree!
      app = app_option(options)
      if options[:window] && options[:menubar]
        raise UsageError, "--window and --menubar are mutually exclusive"
      end
      max_depth = whole_number(options, :depth, 1..MAX_TREE_DEPTH, DEFAULT_TREE_DEPTH, "--depth")
      max_elements = whole_number(options, :max, 1..MAX_TREE_MAX, DEFAULT_TREE_MAX, "--max")

      result = backend.ax_tree(app: app, window: options[:window] ? true : false,
                               menu_bar: options[:menubar] ? true : false,
                               max_depth: max_depth, max_elements: max_elements,
                               with_actions: options[:actions] ? true : false)
      nodes = Clacky::Computer::AXTree.flatten(result[:root], max_depth: max_depth,
                                                                    max_elements: max_elements)
      write_tree_state(result, nodes)
      if options[:json]
        @stdout.puts JSON.generate(nodes)
        return EXIT_OK
      end

      truncated = nodes.length >= max_elements ? " (hit --max #{max_elements})" : ""
      @stdout.puts "#{result[:app]} (pid #{result[:pid]}) — #{nodes.length} elements#{truncated}"
      if nodes.empty?
        @stdout.puts "no readable elements — the app exposes no accessibility tree; use screenshot and click"
      else
        @stdout.puts Clacky::Computer::AXTree.render(nodes)
      end
      EXIT_OK
    end

    private def cmd_press(_positional, options)
      target = element_target(options)
      frame = backend.ax_press(**target[:lookup])
      @stdout.puts "pressed #{element_label(target.merge(title: frame[:title], rect: frame[:rect]))}"
    end

    private def cmd_setvalue(positional, options)
      text = positional.join(" ")
      text = options[:text].to_s if text.empty? && options[:text]
      raise UsageError, 'setvalue needs text, e.g. setvalue --element 12 "hello"' if text.empty?

      target = element_target(options)
      result = backend.ax_set_value(**target[:lookup], text: text)
      @stdout.puts "set value on #{element_label(target)} -> #{Clacky::Computer::AXTree.quote(result[:value])}"
      if result[:value].to_s != text
        @stderr.puts "warning: the field now reads #{Clacky::Computer::AXTree.quote(result[:value])}, not what was sent"
      end
      EXIT_OK
    end

    private def cmd_windows(_positional, options)
      require_window_list!
      app = app_option(options)
      entries = backend.windows(app: app)
      if options[:json]
        @stdout.puts JSON.generate(entries)
        return EXIT_OK
      end

      if entries.empty?
        @stdout.puts "no on-screen windows"
        return EXIT_OK
      end

      entries.each do |entry|
        @stdout.puts format("#%-8d %-28s pid=%-6d %d,%d %dx%d",
                            entry[:number], entry[:owner], entry[:pid],
                            entry[:x], entry[:y], entry[:width], entry[:height])
      end
      EXIT_OK
    end

    private def cmd_wait(positional, options)
      value = positional.first || options[:seconds]
      if value.nil? || value == true
        raise UsageError, "wait needs a duration in seconds, e.g. wait 0.8"
      end
      raise UsageError, "#{value.inspect} is not a number" unless value.to_s.match?(NUMBER)

      seconds = value.to_f
      unless (0.05..MAX_WAIT_SECONDS).cover?(seconds)
        raise UsageError, "wait must be 0.05..#{MAX_WAIT_SECONDS} seconds"
      end

      sleep(seconds)
      @stdout.puts "waited #{seconds}s"
    end

    # Runs a list of commands in one process, so a whole gesture (click, wait,
    # type, screenshot) costs one model round-trip instead of five.
    private def cmd_script(positional, options)
      source = positional.first
      source = options[:file] if (source.nil? || source == "-") && options[:file]
      if source.nil? || source == true
        raise UsageError, "script needs a file path, or - to read the commands from stdin"
      end

      text = source.to_s == "-" ? $stdin.read : read_script_file(source)
      steps = parse_script(text)
      raise UsageError, "the script has no commands" if steps.empty?
      raise UsageError, "a script may hold at most #{MAX_SCRIPT_STEPS} commands" if steps.length > MAX_SCRIPT_STEPS

      steps.each_with_index do |argv, index|
        stdout = StringIO.new
        stderr = StringIO.new
        code = CLI.new(argv: argv, stdout: stdout, stderr: stderr, backend: backend).run
        @stdout.print(stdout.string)
        if code != EXIT_OK
          @stderr.print(stderr.string)
          @stderr.puts "error: step #{index + 1} (#{argv.join(' ')}) failed with exit #{code}"
          return code
        end
        @stderr.print(stderr.string) unless stderr.string.empty?
      end
      EXIT_OK
    end

    private def cmd_doctor(_positional, _options)
      @stdout.puts "platform: #{RUBY_PLATFORM}"
      @stdout.puts "kill switch: #{File.exist?(CONFIG_PATH) ? CONFIG_PATH : 'absent'}"
      @stdout.puts "enabled: #{disabled_by_config? ? 'no' : 'yes'}"

      # Resolving the backend is the step that fails on a host with no desktop —
      # it raises UsageError, which the CLI reports as a normal usage failure.
      # Keeping it last means the report still says which host it looked at.
      @stdout.puts "backend: #{backend.class.name.split('::').last}"
      lines, problems = backend.diagnostics
      lines.each { |line| @stdout.puts line }
      return EXIT_OK if problems.empty?

      problems.each { |problem| @stderr.puts "problem: #{problem}" }
      EXIT_PERMISSION
    end

    # ---- capture bookkeeping ----

    private def report_capture(capture)
      scale = capture.points_per_image_pixel_x.round(3)
      @stdout.puts "image #{capture.image_width}x#{capture.image_height} scale #{scale} " \
                   "origin (#{capture.origin_x.round}, #{capture.origin_y.round})"
      @stdout.puts "read #{capture.model_path}"
    end

    private def write_capture_state(capture)
      payload = {
        "image" => [capture.image_width, capture.image_height],
        "points" => [capture.points_width, capture.points_height],
        "origin" => [capture.origin_x, capture.origin_y],
        "path" => capture.path,
        "model_path" => capture.model_path,
        "created_at" => Time.now.to_f
      }
      atomic_write(sidecar_path(capture.path), JSON.generate(payload))
      atomic_write(LAST_STATE_PATH, JSON.generate(payload))
    end

    # ---- element tree bookkeeping ----

    private def write_tree_state(result, nodes)
      payload = {
        "pid" => result[:pid],
        "app" => result[:app],
        "created_at" => Time.now.to_f,
        "elements" => Clacky::Computer::AXTree.index(nodes)
      }
      atomic_write(TREE_STATE_PATH, JSON.generate(payload))
    end

    private def read_tree_state
      unless File.exist?(TREE_STATE_PATH)
        raise StateError, "no element tree yet — run: ruby #{script_path} tree"
      end

      payload = JSON.parse(File.read(TREE_STATE_PATH))
      age = Time.now.to_f - payload["created_at"].to_f
      if age > STATE_TTL_SECONDS
        raise StateError, "the last tree is #{age.round}s old (limit #{STATE_TTL_SECONDS}s) — run tree again"
      end

      payload
    rescue JSON::ParserError
      raise StateError, "#{TREE_STATE_PATH} is unreadable — run tree again"
    end

    # Turns `--element N` into a live element: the id only names a path in the
    # tree that was printed, so the backend re-walks that path and checks the
    # role still matches before anything is clicked or written.
    private def element_target(options)
      require_ax_tree!
      payload = read_tree_state
      id = options[:element]
      if id.nil? || id == true
        raise UsageError, "this command needs --element N (an id printed by `tree`)"
      end

      entry = payload["elements"][id.to_s]
      if entry.nil?
        raise StateError, "unknown element #{id} — run tree again (ids restart from 1 on every tree)"
      end

      lookup = element_lookup(payload["pid"], entry)
      frame = backend.ax_frame(**lookup)
      { id: id, pid: payload["pid"], lookup: lookup, role: frame[:role],
        title: frame[:title], rect: frame[:rect] }
    end

    private def element_lookup(pid, entry)
      { pid: pid, path: entry["path"], role: entry["role"], name: entry["name"], rect: entry["rect"] }
    end

    private def element_center(target)
      x, y, width, height = target[:rect]
      if x.nil? || width.nil? || width <= 0 || height <= 0
        raise StateError, "element #{target[:id]} has no on-screen frame — run tree again"
      end

      [x + width / 2.0, y + height / 2.0]
    end

    private def element_label(target)
      name = target[:title].to_s
      suffix = name.empty? ? "" : " #{Clacky::Computer::AXTree.quote(name)}"
      "element #{target[:id]} #{Clacky::Computer::AXTree.role_label(target[:role])}#{suffix}"
    end

    private def capture_for(options)
      payload = options[:from] ? read_sidecar(options[:from].to_s) : read_last_state
      Clacky::Computer::Geometry::Capture.new(
        origin_x: payload["origin"][0],
        origin_y: payload["origin"][1],
        points_width: payload["points"][0],
        points_height: payload["points"][1],
        path: payload["path"],
        model_path: payload["model_path"] || payload["path"],
        image_width: payload["image"][0],
        image_height: payload["image"][1]
      )
    end

    # The agent reads the model copy (path-1512.png, path-grid.png), but the
    # sidecar lives next to the capture the user passed to --out, so strip the
    # resample/grid suffixes before giving up.
    private def read_sidecar(png)
      candidates = [png.to_s]
      stripped = png.to_s.sub(/-grid\.png\z/i, ".png")
      candidates << stripped.sub(/-\d+\.png\z/i, ".png")
      candidates << stripped

      path = candidates.map { |candidate| sidecar_path(candidate) }.find { |candidate| File.exist?(candidate) }
      unless path
        raise StateError, "no coordinates recorded for #{png} — screenshot with `--out #{png}` first, " \
                          "or drop --from to use the most recent screenshot"
      end

      JSON.parse(File.read(path))
    rescue JSON::ParserError
      raise StateError, "#{path} is unreadable — take a fresh screenshot"
    end

    private def read_last_state
      unless File.exist?(LAST_STATE_PATH)
        raise StateError, "no screenshot yet — run: ruby #{script_path} screenshot"
      end

      payload = JSON.parse(File.read(LAST_STATE_PATH))
      age = Time.now.to_f - payload["created_at"].to_f
      if age > STATE_TTL_SECONDS
        raise StateError, "the last screenshot is #{age.round}s old (limit #{STATE_TTL_SECONDS}s) — " \
                          "take a fresh one, or pass --from <png> to pin an older one"
      end

      payload
    rescue JSON::ParserError
      raise StateError, "#{LAST_STATE_PATH} is unreadable — take a fresh screenshot"
    end

    private def atomic_write(path, content)
      FileUtils.mkdir_p(File.dirname(path))
      tmp = "#{path}.#{Process.pid}.tmp"
      File.open(tmp, File::WRONLY | File::CREAT | File::TRUNC, 0o600) do |file|
        file.flock(File::LOCK_EX)
        file.write(content)
      end
      File.rename(tmp, path)
    end

    private def sidecar_path(png)
      png.to_s.sub(/\.png\z/i, "") + ".json"
    end

    private def shot_path(options)
      return File.expand_path(options[:out].to_s) if options[:out]

      FileUtils.mkdir_p(SHOTS_DIR)
      File.join(SHOTS_DIR, "shot-#{Time.now.strftime('%Y%m%d-%H%M%S')}-#{SecureRandom.hex(3)}.png")
    end

    # ---- geometry ----

    private def zoom_rect(left, right)
      width = (right[0] - left[0]).abs
      height = (right[1] - left[1]).abs
      pad_x = [width * 0.75, 25].max
      pad_y = [height * 0.75, 25].max
      rect = [(left[0] - pad_x).round, (left[1] - pad_y).round,
              (width + 2 * pad_x).round, (height + 2 * pad_y).round]
      rect[0] = [rect[0], 0].max
      rect[1] = [rect[1], 0].max
      rect[2] = 150 if rect[2] < 150
      rect[3] = 150 if rect[3] < 150
      rect
    end

    private def to_points(capture, x, y)
      unless capture.include?(x, y) ||
             (x >= -COORDINATE_TOLERANCE && y >= -COORDINATE_TOLERANCE &&
              x <= capture.image_width + COORDINATE_TOLERANCE &&
              y <= capture.image_height + COORDINATE_TOLERANCE)
        raise UsageError, "coordinate #{x},#{y} is outside the image " \
                          "(#{capture.image_width}x#{capture.image_height} px)"
      end

      capture.image_to_points(
        [[x, 0].max, capture.image_width - 1].min,
        [[y, 0].max, capture.image_height - 1].min
      )
    end

    private def parse_pair(values, label)
      numbers = split_numbers(values)
      unless numbers.length == 2
        raise UsageError, "#{label} needs two coordinates in the current image, e.g. #{label} 812 430"
      end

      numbers
    end

    private def parse_quad(values, label)
      numbers = split_numbers(values)
      unless numbers.length == 4
        raise UsageError, "#{label} needs four coordinates, e.g. #{label} 100 100 400 300"
      end

      numbers
    end

    private def grid_step_for(options)
      return nil unless options.key?(:grid)

      value = options[:grid]
      step = value == true ? DEFAULT_GRID_STEP : value.to_i
      unless GRID_STEP_RANGE.cover?(step)
        raise UsageError, "--grid must be #{GRID_STEP_RANGE.min}..#{GRID_STEP_RANGE.max} pixels"
      end

      step
    end

    private def split_numbers(values)
      parts = values.flat_map { |value| value.to_s.split(",") }.map(&:strip).reject(&:empty?)
      parts.each do |part|
        raise UsageError, "#{part.inspect} is not a number" unless part.match?(NUMBER)
      end

      parts.map(&:to_f)
    end

    private def split_list(value)
      return [] if value.nil? || value == true

      value.to_s.split(/[+,\s]+/).map(&:strip).reject(&:empty?)
    end

    # ---- script parsing ----

    private def read_script_file(path)
      File.read(File.expand_path(path.to_s))
    rescue SystemCallError => e
      raise UsageError, "cannot read script #{path}: #{e.message}"
    end

    def parse_script(text)
      steps = []
      text.to_s.each_line.with_index(1) do |line, number|
        stripped = line.strip
        next if stripped.empty? || stripped.start_with?("#")

        argv = begin
          Shellwords.split(stripped)
        rescue ArgumentError => e
          raise UsageError, "script line #{number}: #{e.message}"
        end
        next if argv.empty?
        if SCRIPT_FORBIDDEN.include?(argv.first)
          raise UsageError, "script line #{number}: #{argv.first} cannot be used inside a script"
        end

        steps << argv
      end
      steps
    end

    # ---- environment ----

    private def backend
      @backend ||= @injected_backend || if RUBY_PLATFORM.include?("darwin")
                                          require File.join(EXTENSION_ROOT, "lib", "computer", "macos")
                                          Clacky::Computer::MacOS.new
                                        else
                                          require File.join(EXTENSION_ROOT, "lib", "computer", "windows")
                                          unless Clacky::Computer::Windows.wsl?
                                            raise UsageError, "computer-use drives the macOS desktop, or the Windows desktop " \
                                                              "through WSL (running on #{RUBY_PLATFORM})"
                                          end

                                          Clacky::Computer::Windows.new
                                        end
    end

    private def require_ax_tree!
      return true if backend.supports_ax_tree?

      raise UsageError, "this host exposes no accessibility tree — use screenshot plus click coordinates"
    end

    private def require_window_list!
      return true if backend.supports_window_list?

      raise UsageError, "this host cannot list windows"
    end

    # The window the next screenshot should frame: the front window of the
    # frontmost app (or of --app), falling back to the whole display when there is
    # none — never silently on a name the caller asked for.
    private def window_for_capture(options)
      app = app_option(options)
      return nil if options[:whole] || options[:display]

      unless backend.supports_window_capture?
        raise UsageError, "--app needs window capture, which this host does not provide" if app

        return nil
      end

      window = backend.front_window(app: app)
      if window.nil?
        raise UsageError, "no on-screen window for #{app.inspect} — `windows` lists them" if app

        @stdout.puts "no on-screen window — capturing the whole display"
      end
      window
    end

    private def target_pid_for(options)
      app = app_option(options)
      pid = options[:pid]
      raise UsageError, "--pid needs a process id" if pid == true
      raise UsageError, "--pid and --app are mutually exclusive" if pid && app

      if app
        require_targeted_input!
        return backend.app_pid(app)
      end
      return nil if pid.nil?

      require_targeted_input!
      raise UsageError, "--pid must be a positive integer" unless pid.to_s.match?(/\A\d+\z/)

      pid.to_i
    end

    private def require_targeted_input!
      return true if backend.supports_targeted_input?

      raise UsageError, "--pid and --app target one process, which is macOS only"
    end

    private def app_option(options)
      app = options[:app]
      raise UsageError, "--app needs an application name" if app == true

      app.nil? || app.to_s.empty? ? nil : app.to_s
    end

    private def whole_number(options, key, range, default, label)
      value = options[key]
      return default if value.nil?
      raise UsageError, "#{label} needs a number" if value == true

      number = value.to_i
      raise UsageError, "#{label} must be #{range.min}..#{range.max}" unless range.cover?(number)

      number
    end

    private def display_for(id)
      return nil if id.nil? || id == true

      display = backend.displays.find { |d| d.id == id.to_i }
      raise UsageError, "unknown display #{id}" if display.nil?

      display
    end

    private def disabled_by_config?
      return false unless File.exist?(CONFIG_PATH)

      config = YAML.safe_load(File.read(CONFIG_PATH))
      config.is_a?(Hash) && config["enabled"] == false
    rescue StandardError
      false
    end

    private def script_path
      File.expand_path(__FILE__)
    end

    private def parse_argv(argv)
      options = {}
      positional = []
      index = 0
      while index < argv.length
        arg = argv[index].to_s
        if arg.start_with?("--")
          name, inline = arg[2..-1].split("=", 2)
          key = name.tr("-", "_").to_sym
          if inline
            options[key] = inline
            index += 1
          elsif argv[index + 1] && !argv[index + 1].to_s.start_with?("--")
            options[key] = argv[index + 1]
            index += 2
          else
            options[key] = true
            index += 1
          end
        else
          positional << arg
          index += 1
        end
      end
      [positional, options]
    end

    private def validate_options!(command, options)
      allowed = COMMAND_OPTIONS.fetch(command, [])
      unknown = options.keys.reject { |key| allowed.include?(key) }
      return if unknown.empty?

      raise UsageError, "unknown option --#{unknown.first.to_s.tr('_', '-')} for #{command}"
    end

    private def usage
      <<~USAGE
        computer.rb — drive the desktop (macOS, or Windows through WSL)

        Usage: ruby computer.rb <command> [args] [--options]

          screenshot [--out FILE] [--app NAME] [--whole] [--display N] [--max-width W | --original] [--grid [STEP]]
          zoom X1 Y1 X2 Y2 [--from IMG] [--out FILE] [--grid [STEP]]
          tree [--app NAME] [--window] [--depth N] [--max N] [--actions] [--json]
          click X Y [--from IMG] [--button left|right|middle] [--count N] [--mods cmd,shift]
          click --element N [--button ...] [--count N] [--mods ...]
          press --element N
          setvalue --element N "text"
          move X Y [--from IMG]
          drag X1 Y1 X2 Y2 [--from IMG]
          scroll X Y [--dx N] [--dy N] [--from IMG]
          type "text" [--pid N | --app NAME]
          key "cmd+shift+t" [--repeat N] [--pid N | --app NAME]
          hold "shift" [--duration SECONDS]
          cursor
          activate "AppName" [--wait SECONDS]
          windows [--app NAME] [--json]
          wait SECONDS
          script FILE|- 
          doctor

        X/Y are pixels of the image printed by the last screenshot or zoom, origin
        top-left. Pass --from <png> to pin that image; otherwise the newest capture
        from the last #{STATE_TTL_SECONDS} seconds is used.

        A screenshot frames the front window of the frontmost app (--app NAME picks
        the app, --whole or --display N takes the whole display). The window is
        both smaller and sharper than a display capture.

        `tree` prints the app's accessibility elements as a numbered list; the ids
        stay valid for #{STATE_TTL_SECONDS}s and drive `click --element`,
        `press --element` and `setvalue --element` without reading coordinates off
        an image. `press` activates a control in place, `setvalue` writes a field's
        value directly (no IME involved). `--max N` budgets visited nodes including
        hidden containers, so fewer than N lines may be printed; `--depth N` limits
        nesting. `--window` reads only the main window, `--app NAME` another app.
        On Windows the tree comes from UI Automation; `--menubar` and the `--pid` /
        `--app` targets on type and key are macOS only. GPU-composed windows fall
        back to a screen grab, so activate the window before framing it.
        `activate` takes the app name `windows` lists or the app's own localized
        name, an app id, or a path; stopped apps are started too. A name that
        matches several apps lists the candidates instead of guessing. Key combos
        use the macOS spelling, so on Windows `cmd` is the Windows key — select all
        with `ctrl+a` there, not `cmd+a`.

        --pid/--app on type and key deliver the events to that process instead of
        the focused app; Chromium apps ignore them, so drop the flag when typing
        does not land.

        `script` runs one command per line in a single process (quotes as in a
        shell, # starts a comment), stopping at the first failure.

        --grid blends a labelled pixel grid over the screenshot (step defaults to
        #{DEFAULT_GRID_STEP}px) so coordinates can be read off the image directly.

        --original skips the downscale so the model copy is the full-resolution
        screenshot — read it with image_max_width: 0 (the read tool re-scales
        images to 800px otherwise). Costs many more tokens per image.

        Exit codes: 0 ok, 1 bad usage, 2 permission missing or backend unusable,
        3 screenshot or element-tree state missing or stale, or the element is
        gone, 4 disabled by #{CONFIG_PATH}, 5 action not supported by the
        element.
      USAGE
    end
  end
end

exit ComputerUse::CLI.new.run if $PROGRAM_NAME == __FILE__
