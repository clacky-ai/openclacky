# frozen_string_literal: true

require "fiddle"
require "fiddle/import"
require "json"
require "open3"
require_relative "geometry"
require_relative "keycodes"
require_relative "grid"
require_relative "ax"

module Clacky
  module Computer
    # macOS backend. Screen capture shell outs to `screencapture`; everything else
    # goes straight to CoreGraphics through Fiddle.
    #
    # WHY Fiddle instead of `osascript`: the desktop app runs under a hardened
    # runtime without the com.apple.security.automation.apple-events entitlement,
    # so tccd rejects every AppleEvent it sends. Direct CoreGraphics calls instead
    # inherit the app's own Screen Recording / Accessibility grants.
    #
    # WHY odd-looking signatures: Fiddle cannot receive struct *return* values
    # (libffi struct support is not exposed), so no API returning CGPoint/CGRect is
    # called. Where a CGPoint must be passed *by value* it is declared as two
    # doubles — the register assignment is byte-identical to a {double,double}
    # struct on arm64 and x86_64, so the ABI still matches.
    class MacOS
      class PermissionError < ::Clacky::Computer::PermissionError; end

      APP_SERVICES = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"
      CORE_FOUNDATION = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"
      LIB_SYSTEM = "/usr/lib/libSystem.B.dylib"
      SCREENCAPTURE = "/usr/sbin/screencapture"

      # TCC grants bind to the process that launched this server, so point at the
      # user-facing app rather than an internal binary name.
      PERMISSION_HINT = "Open System Settings → Privacy & Security, enable it for the app that launched this server " \
                        "(OpenClacky, or your terminal app), then retry.".freeze

      WINDOW_LIST_ON_SCREEN_ONLY = 1
      NULL_WINDOW_ID = 0
      UTF8 = 0x08000100

      # kCGEventTapLocation / kCGScrollEventUnit / mouse event kinds
      HID_EVENT_TAP = 0
      SESSION_EVENT_TAP = 1
      SCROLL_UNIT_PIXEL = 0
      MOUSE_EVENT_TYPES = {
        "left" => { down: 1, up: 2, dragged: 6, button: 0 },
        "right" => { down: 3, up: 4, dragged: 7, button: 1 },
        "middle" => { down: 25, up: 26, dragged: 27, button: 2 }
      }.freeze
      MOUSE_MOVED = 5
      EVENT_FLAGS_CHANGED = 12
      SCROLL_EVENT = 22
      CLICK_STATE_FIELD = 1

      module API
        extend Fiddle::Importer
        dlload APP_SERVICES, CORE_FOUNDATION, LIB_SYSTEM

        # -- permissions --
        extern "int CGPreflightScreenCaptureAccess()"
        extern "int CGRequestScreenCaptureAccess()"
        extern "int AXIsProcessTrusted()"

        # -- displays --
        extern "unsigned int CGMainDisplayID()"
        extern "int CGGetActiveDisplayList(unsigned int, void*, void*)"
        extern "int CGDisplayIsMain(unsigned int)"
        extern "int CGDisplayIsBuiltin(unsigned int)"
        extern "void* CGDisplayCopyDisplayMode(unsigned int)"
        extern "unsigned long CGDisplayModeGetWidth(void*)"
        extern "unsigned long CGDisplayModeGetHeight(void*)"
        extern "unsigned long CGDisplayModeGetPixelWidth(void*)"
        extern "unsigned long CGDisplayModeGetPixelHeight(void*)"

        # -- window list (display origins live here) --
        extern "void* CGWindowListCopyWindowInfo(unsigned int, unsigned int)"
        extern "long CFArrayGetCount(void*)"
        extern "void* CFArrayGetValueAtIndex(void*, long)"
        extern "void* CFDictionaryGetValue(void*, void*)"
        extern "void* CFStringCreateWithCString(void*, char*, unsigned int)"
        extern "int CFStringGetCString(void*, char*, long, unsigned int)"
        extern "int CFNumberGetValue(void*, int, void*)"
        extern "int CFGetTypeID(void*)"
        extern "unsigned long CFNumberGetTypeID()"
        extern "unsigned long CFStringGetTypeID()"
        extern "void* CFRetain(void*)"
        extern "void CFRelease(void*)"

        # -- event injection --
        extern "int CGWarpMouseCursorPosition(double, double)"
        extern "void* CGEventCreate(void*)"
        extern "void* CGEventCreateMouseEvent(void*, unsigned int, double, double, unsigned int)"
        extern "void* CGEventCreateKeyboardEvent(void*, unsigned int, int)"
        extern "void* CGEventCreateScrollWheelEvent2(void*, unsigned int, unsigned int, int, int, int)"
        extern "void CGEventKeyboardSetUnicodeString(void*, unsigned long, void*)"
        extern "void CGEventSetIntegerValueField(void*, unsigned int, long)"
        extern "void CGEventSetFlags(void*, unsigned long)"
        extern "void CGEventPost(unsigned int, void*)"
        extern "void CGEventPostToPid(int, void*)"

        # -- process identity --
        extern "int proc_pidpath(int, void*, unsigned int)"

        # -- accessibility tree --
        extern "void* AXUIElementCreateApplication(int)"
        extern "int AXUIElementCopyAttributeValue(void*, void*, void*)"
        extern "int AXUIElementCopyActionNames(void*, void*)"
        extern "int AXUIElementPerformAction(void*, void*)"
        extern "int AXUIElementSetAttributeValue(void*, void*, void*)"
        extern "int AXUIElementSetMessagingTimeout(void*, float)"
        extern "int AXValueGetValue(void*, int, void*)"
        extern "unsigned long AXValueGetTypeID()"
        extern "unsigned long CFArrayGetTypeID()"
        extern "unsigned long CFBooleanGetTypeID()"
        extern "int CFBooleanGetValue(void*)"
      end

      MAX_DISPLAYS = 16
      SIPS = "/usr/bin/sips"

      CLICK_INTERVAL = 0.05      # gap between clicks of a double/triple click
      KEY_INTERVAL = 0.05        # gap between repeated key presses
      DRAG_STEPS = 12            # interpolated move events inside one drag
      UNICODE_CHUNK_CHARS = 20   # apps truncate long unicode keyboard events

      # Accessibility calls block when the target app is busy; a hung app must
      # turn into an error, not into a stuck agent.
      AX_TIMEOUT_SECONDS = 1.5
      AX_VALUE_CGPOINT = 1
      AX_VALUE_CGSIZE = 2
      AX_PLACEHOLDER_ROLES = %w[AXTextField AXTextArea AXSearchField AXComboBox].freeze
      AX_SEARCH_LIMIT = 400
      AX_SEARCH_DEPTH = 14
      MIN_WINDOW_SIDE = 60

      PLUTIL = "/usr/bin/plutil"
      APP_DISPLAY_KEYS = %w[CFBundleDisplayName CFBundleName].freeze
      APP_SCAN_DEPTH = 3

      # When set, input events are delivered to that pid instead of the focused
      # app, so the user's own window never loses focus.
      attr_accessor :target_pid

      def initialize
        @cursor = nil
        @handles = nil
        @target_pid = nil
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
        true
      end

      # macOS cannot read the pointer — CGEventGetLocation returns a CGPoint by
      # value, which Fiddle cannot marshal — so callers always get nil. @cursor
      # still tracks the last position this process moved to, for internal use.
      def cursor
        nil
      end

      def screen_recording_allowed?
        API.CGPreflightScreenCaptureAccess.to_i != 0
      end

      # macOS never prompts for Screen Recording; an app only appears in
      # System Settings after it has asked at least once, so this call is what
      # makes the toggle exist.
      def request_screen_recording!
        API.CGRequestScreenCaptureAccess.to_i != 0
      end

      def accessibility_allowed?
        API.AXIsProcessTrusted.to_i != 0
      end

      # Posts a harmless zero-delta scroll, which is what makes macOS show the
      # "wants to control this computer" prompt and register the app in
      # System Settings > Accessibility.
      def request_accessibility!
        post_scroll(0, 0)
        accessibility_allowed?
      end

      def missing_permissions
        list = []
        list << "screen_recording" unless screen_recording_allowed?
        list << "accessibility" unless accessibility_allowed?
        list
      end

      def require_permissions!
        missing = missing_permissions
        return true if missing.empty?

        raise PermissionError,
              "macOS permission missing: #{missing.join(', ')}. " + PERMISSION_HINT
      end

      # [lines, problems] for `doctor` — what the backend can see, and what is
      # stopping it from working.
      def diagnostics
        lines = [
          "screen recording: #{screen_recording_allowed? ? 'granted' : 'MISSING'}",
          "accessibility: #{accessibility_allowed? ? 'granted' : 'MISSING'}"
        ]
        displays.each do |display|
          lines << "display #{display.id}#{display.main ? ' (main)' : ''}: " \
                   "#{display.width}x#{display.height} points, origin #{display.origin_x},#{display.origin_y}"
        end
        problems = missing_permissions.map { |name| "#{name} permission is missing — #{PERMISSION_HINT}" }
        [lines, problems]
      end

      # All active displays, main first. Origins come from the window server (see
      # #desktop_window_rects); a display whose origin cannot be resolved is
      # returned with origin_known=false so callers refuse it instead of clicking
      # at a silently wrong offset.
      def displays
        main_id = API.CGMainDisplayID
        rects = desktop_window_rects
        active_display_ids.map do |id|
          mode = API.CGDisplayCopyDisplayMode(id)
          width = API.CGDisplayModeGetWidth(mode).to_i
          height = API.CGDisplayModeGetHeight(mode).to_i
          pixel_width = API.CGDisplayModeGetPixelWidth(mode).to_i
          pixel_height = API.CGDisplayModeGetPixelHeight(mode).to_i
          API.CFRelease(mode) if mode.to_i != 0

          is_main = API.CGDisplayIsMain(id).to_i != 0
          origin = is_main ? [0, 0, true] : match_origin(rects, width, height)
          Geometry::Display.new(id, origin[0], origin[1], width, height,
                                pixel_width, pixel_height, is_main,
                                API.CGDisplayIsBuiltin(id).to_i != 0, origin[2])
        end
      end

      def active_display_ids
        buf = Fiddle::Pointer.malloc(4 * MAX_DISPLAYS)
        count = Fiddle::Pointer.malloc(4)
        rc = API.CGGetActiveDisplayList(MAX_DISPLAYS, buf, count)
        return [API.CGMainDisplayID] unless rc.to_i.zero?

        n = count[0, 4].unpack1("L").to_i
        return [API.CGMainDisplayID] if n.zero?

        buf[0, 4 * n].unpack("L*")
      end

      # ---- screen capture ----

      # Captures a point-space rect (a whole display by default) to a PNG and
      # returns a Geometry::Capture describing the image handed to the model.
      # With max_width, a downscaled copy is written next to the original and the
      # Capture reports that copy's measured dimensions, so model coordinates
      # always map through the exact image it actually saw. With grid_step, a
      # labelled coordinate grid is blended over the model copy so pixel
      # positions can be read straight off the image.
      def capture(path:, display: nil, rect: nil, max_width: nil, grid_step: nil, window: nil)
        if window
          # WHY a window is captured as its bounds rect instead of `-l <windowid>`:
          # `-l` on a Chrome window returns an image taller than the window
          # (its tab strip and toolbar live in sibling layers), and the extra
          # band above silently shifts every y coordinate. `-R` on the bounds
          # keeps image pixels and screen points in exact correspondence.
          x, y, w, h = window[:x].to_f, window[:y].to_f, window[:width].to_f, window[:height].to_f
        else
          display ||= Geometry.pick_display(displays, *(@cursor || [0, 0]))
          rect = display.rect if rect.nil?
          x, y, w, h = rect
        end

        unless screen_recording_allowed?
          raise PermissionError,
                "Screen Recording permission is missing. " + PERMISSION_HINT
        end

        region = format("%d,%d,%d,%d", x.round, y.round, w.round, h.round)
        _out, err, status = Open3.capture3(SCREENCAPTURE, "-x", "-R", region, path)
        unless status.success?
          raise PermissionError, "`#{SCREENCAPTURE} -R #{region}` failed: #{err.to_s.strip}"
        end

        model_path = path
        if max_width && png_size(path)[0] > max_width
          model_path = resample_to_width(path, max_width)
        end
        if grid_step
          begin
            model_path = Grid.annotate(model_path, grid_step)
          rescue Grid::GridError => e
            warn "grid overlay failed: #{e.message} — using the plain screenshot"
          end
        end
        image_width, image_height = png_size(model_path)
        Geometry::Capture.new(
          origin_x: x, origin_y: y, points_width: w, points_height: h,
          path: path, model_path: model_path,
          image_width: image_width, image_height: image_height
        )
      end

      # ---- input injection ----

      def move(x, y, duration: nil)
        require_accessibility!
        x = x.to_f
        y = y.to_f
        if duration.to_f > 0 && @cursor
          from_x, from_y = @cursor
          steps = [[(duration * 60).ceil, 2].max, 90].min
          steps.times do |i|
            t = (i + 1).to_f / steps
            post_event(mouse_event(MOUSE_MOVED, from_x + (x - from_x) * t,
                                                  from_y + (y - from_y) * t, 0))
            sleep(duration.to_f / steps)
          end
        else
          API.CGWarpMouseCursorPosition(x, y)
          post_event(mouse_event(MOUSE_MOVED, x, y, 0))
        end
        @cursor = [x, y]
      end

      def click(x, y, button: "left", count: 1, modifiers: [])
        require_accessibility!
        spec = button_spec(button)
        flags = Keycodes.flags_for(modifiers)
        count.to_i.times do |i|
          post_button_event(spec, :down, x, y, i + 1, flags)
          post_button_event(spec, :up, x, y, i + 1, flags)
          sleep(CLICK_INTERVAL) if i < count - 1
        end
        @cursor = [x.to_f, y.to_f]
      end

      def mouse_down(x, y, button: "left")
        require_accessibility!
        spec = button_spec(button)
        post_button_event(spec, :down, x, y, 1, 0)
        @cursor = [x.to_f, y.to_f]
      end

      def mouse_up(x, y, button: "left")
        require_accessibility!
        spec = button_spec(button)
        post_button_event(spec, :up, x, y, 1, 0)
        @cursor = [x.to_f, y.to_f]
      end

      def drag(from_x, from_y, to_x, to_y, button: "left", duration: 0.3)
        require_accessibility!
        spec = button_spec(button)
        from_x = from_x.to_f
        from_y = from_y.to_f
        to_x = to_x.to_f
        to_y = to_y.to_f
        post_button_event(spec, :down, from_x, from_y, 1, 0)
        steps = DRAG_STEPS
        steps.times do |i|
          t = (i + 1).to_f / steps
          event = API.CGEventCreateMouseEvent(
            nil, spec[:dragged],
            from_x + (to_x - from_x) * t, from_y + (to_y - from_y) * t, spec[:button]
          )
          API.CGEventSetIntegerValueField(event, CLICK_STATE_FIELD, 1)
          post_event(event)
          sleep(duration.to_f / steps)
        end
        post_button_event(spec, :up, to_x, to_y, 1, 0)
        @cursor = [to_x, to_y]
      end

      def scroll(x, y, dx, dy)
        require_accessibility!
        move(x, y)
        post_scroll(dx.to_i, dy.to_i)
      end

      def type(text, pid: nil)
        with_target_pid(pid) do
          require_accessibility!
          chunk = +""
          text.to_s.each_char do |char|
            chunk << char
            next if chunk.length < UNICODE_CHUNK_CHARS

            post_unicode_chunk(chunk)
            chunk = +""
          end
          post_unicode_chunk(chunk) unless chunk.empty?
          true
        end
      end

      def key(combo, repeat: 1, pid: nil)
        with_target_pid(pid) do
          require_accessibility!
          modifiers, name = Keycodes.parse(combo)
          code = Keycodes.code_for(name)
          raise ArgumentError, "unknown key #{name.inspect} in #{combo.inspect}" if code.nil?

          flags = Keycodes.flags_for(modifiers)
          repeat.to_i.times do
            down = API.CGEventCreateKeyboardEvent(nil, code, 1)
            up = API.CGEventCreateKeyboardEvent(nil, code, 0)
            API.CGEventSetFlags(down, flags) if flags > 0
            API.CGEventSetFlags(up, flags) if flags > 0
            post_event(down)
            post_event(up)
            sleep(KEY_INTERVAL)
          end
          true
        end
      end

      def hold_key(combo, duration: 1.0)
        require_accessibility!
        modifiers, key = Keycodes.parse(combo)
        # `hold "shift"` names a lone modifier; parse reads a single part as the
        # key, so fold it back into the modifier list.
        modifiers = [key] if modifiers.empty? && Keycodes.modifier?(key)
        codes = modifiers.map { |m| Keycodes.modifier_keycode(m) }.compact
        raise ArgumentError, "no modifier keys in #{combo.inspect}" if codes.empty?

        codes.each { |c| post_event(API.CGEventCreateKeyboardEvent(nil, c, 1)) }
        sleep(duration.to_f)
        codes.each { |c| post_event(API.CGEventCreateKeyboardEvent(nil, c, 0)) }
        true
      end

      CF_NUMBER_CGFLOAT = 16

      # Windows that can only be desktop backdrops: display-sized and below every
      # normal layer.
      private def desktop_window_rects
        window_entries.select { |e| e[:width].to_i > 0 && e[:layer].to_i < 0 }
      end

      # The desktop backdrop is display-sized with a very low window number (it is
      # created early in the session). Dock and overlay windows are also
      # display-sized but carry much higher numbers, so the lowest number wins.
      private def match_origin(rects, width, height)
        candidate = rects.select { |r| r[:width] == width && r[:height] == height }
                         .min_by { |r| r[:number].to_i }
        candidate ? [candidate[:x], candidate[:y], true] : [0, 0, false]
      end

      private def window_entries
        list = API.CGWindowListCopyWindowInfo(WINDOW_LIST_ON_SCREEN_ONLY, NULL_WINDOW_ID)
        return [] if list.nil? || list.to_i.zero?

        bounds_key = cf_key("kCGWindowBounds")
        number_key = cf_key("kCGWindowNumber")
        layer_key = cf_key("kCGWindowLayer")
        owner_key = cf_key("kCGWindowOwnerName")
        pid_key = cf_key("kCGWindowOwnerPID")
        name_key = cf_key("kCGWindowName")
        keys = axis_keys
        entries = (0...API.CFArrayGetCount(list).to_i).map do |i|
          dict = API.CFArrayGetValueAtIndex(list, i)
          bounds = API.CFDictionaryGetValue(dict, bounds_key)
          box = keys.map { |key| cf_number(API.CFDictionaryGetValue(bounds, key)) }
          {
            x: (box[0] || 0).round,
            y: (box[1] || 0).round,
            width: (box[2] || 0).round,
            height: (box[3] || 0).round,
            number: cf_number(API.CFDictionaryGetValue(dict, number_key)).to_i,
            layer: cf_number(API.CFDictionaryGetValue(dict, layer_key)).to_i,
            owner: cf_string_value(API.CFDictionaryGetValue(dict, owner_key)),
            pid: cf_number(API.CFDictionaryGetValue(dict, pid_key)).to_i,
            name: cf_string_value(API.CFDictionaryGetValue(dict, name_key))
          }
        end
        API.CFRelease(list)
        entries
      end

      # Normal-layer windows in front-to-back order. Small panels are dropped
      # because `screencapture -l` on a 20px overlay is never what the caller meant.
      def windows(app: nil)
        list = window_entries.select do |entry|
          entry[:layer].to_i.zero? &&
            entry[:width].to_i >= MIN_WINDOW_SIDE && entry[:height].to_i >= MIN_WINDOW_SIDE
        end
        return list if app.nil? || app.to_s.empty?

        list.select { |entry| entry[:owner].to_s.casecmp?(app.to_s) }
      end

      # The window that fills the front of the screen, optionally limited to one
      # app — the default capture region, since a window is far smaller than a
      # display and its pixels land on what the caller is looking at.
      #
      # Chrome publishes its tab strip and toolbar as extra layers of the same
      # app, each ahead of the real window in the list, so a titled window wins
      # over an anonymous one; among anonymous ones the largest wins.
      def front_window(app: nil)
        list = windows(app: app || nil)
        return nil if list.empty?

        owner = list.first[:owner]
        same_app = list.select { |entry| entry[:owner] == owner }
        same_app.find { |entry| !entry[:name].to_s.empty? } ||
          same_app.max_by { |entry| entry[:width].to_i * entry[:height].to_i }
      end

      # Resolves an app name to its pid through the window list, falling back to
      # an exact process-name match for apps that are running without windows.
      def app_pid(name)
        pid, = running_app(name)
        raise ArgumentError, "no running app named #{name.inspect} — `windows` lists what is on screen" if pid.zero?

        pid
      end

      # The app that owns the topmost normal window, per the window server's
      # front-to-back ordering.
      def frontmost_window_owner
        entry = frontmost_window_entry
        entry && entry[:owner]
      end

      # Brings an application to the front via LaunchServices — no Apple Events
      # automation grant is needed, unlike `osascript ... activate`. Returns
      # [opened, frontmost_owner, expected_owner] where expected_owner is the
      # display name of the process the name resolved to (nil when unknown).
      #
      # `open -a` only knows bundle names while `windows` prints the localized
      # name (微信 vs WeChat), so the name is resolved to a bundle path first —
      # from the running process, or from the application directories when the
      # app is not running yet.
      def activate(app_name, wait: 2.0)
        name = app_name.to_s.strip
        target = resolve_target(name)
        return [false, target[:error], nil] if target && target[:error]

        opened, err = open_app(name, target)
        return [false, err, nil] unless opened

        target ||= {}
        deadline = Time.now.to_f + wait.to_f
        loop do
          if target[:pid].to_i.zero? || target[:owner].nil?
            fresh = resolve_target(name)
            if fresh && !fresh[:error] && (fresh[:pid].to_i.positive? || !fresh[:owner].nil?)
              target = fresh
            end
          end
          front = frontmost_window_entry
          return [true, front[:owner], target[:owner]] if front_matches?(front, name, target)
          break if Time.now.to_f >= deadline

          sleep(0.1)
        end
        front = frontmost_window_entry
        [true, front && front[:owner], target[:owner]]
      end

      # What `activate` needs to open and then watch an app: the window owner and
      # bundle of a running process, or the bundle of an installed, stopped one.
      private def resolve_target(name)
        return nil if name.empty?

        pid, owner = running_app(name)
        return { pid: pid, owner: owner, path: bundle_path(pid) } if pid.positive?

        lookup_installed_app(name)
      end

      # A name from `windows` (localized owner) or from the process table
      # (bundle name) both resolve to the same running app.
      private def running_app(name)
        wanted = name.to_s.strip
        entry = window_entries.find do |e|
          e[:pid].to_i.positive? && e[:owner].to_s.casecmp?(wanted)
        end
        return [entry[:pid].to_i, entry[:owner].to_s] if entry

        pids = pgrep(wanted)
        return [0, nil] if pids.empty?

        pids.each do |pid|
          win = window_entries.find { |e| e[:pid].to_i == pid && !e[:owner].to_s.empty? }
          return [pid, win[:owner].to_s] if win
        end
        [pids.first, nil]
      end

      private def pgrep(name)
        return [] if name.to_s.empty?

        out, _err, status = Open3.capture3("/usr/bin/pgrep", "-x", name.to_s)
        status.success? ? out.to_s.split.map(&:to_i).reject(&:zero?) : []
      end

      # Finds an installed bundle by display name, bundle name or file name.
      # macOS keeps localized names outside Info.plist — <lang>.lproj/InfoPlist.strings
      # for older apps, InfoPlist.loctable for newer system apps — so both are
      # indexed. A name matching several apps is an error: guessing would focus
      # the wrong one.
      private def lookup_installed_app(name)
        wanted = name.to_s.strip
        return nil if wanted.empty?
        return { path: wanted } if wanted.start_with?("/") && File.directory?(wanted)

        key = wanted.sub(/\.app\z/i, "").downcase
        return nil if key.empty?

        index = installed_app_index
        exact = index.select { |app| app[:names].any? { |n| n.casecmp?(key) } }
        return { path: exact.first[:path] } if exact.size == 1
        return { error: ambiguous_app_error(wanted, exact) } if exact.size > 1

        partial = index.select { |app| app[:names].any? { |n| n.downcase.include?(key) } }
        return { path: partial.first[:path] } if partial.size == 1
        return { error: ambiguous_app_error(wanted, partial) } if partial.size > 1

        nil
      end

      private def ambiguous_app_error(name, apps)
        shown = apps.first(5).map { |app| "#{app[:names].first || app[:path]} (#{app[:path]})" }
        more = apps.size > shown.size ? ", ..." : ""
        "#{apps.size} installed applications match #{name.inspect}: " \
          "#{shown.join(', ')}#{more} — pass a bundle name or a full path"
      end

      private def installed_app_index
        roots = app_search_roots
        stamp = roots.map { |root| root_mtime(root) }
        if @installed_app_index.nil? || @installed_app_stamp != stamp
          @installed_app_stamp = stamp
          @installed_app_index = roots.flat_map { |root| app_paths_in(root) }.sort.map do |path|
            { path: path, names: app_names(path) }
          end
        end
        @installed_app_index
      end

      private def app_search_roots
        roots = ["/Applications", "/System/Applications"]
        home = ENV["HOME"].to_s
        roots << File.join(home, "Applications") unless home.empty?
        roots.select { |root| File.directory?(root) }
      end

      private def root_mtime(root)
        File.mtime(root).to_f
      rescue SystemCallError
        0.0
      end

      private def app_paths_in(root)
        found = []
        pending = [[root, 1]]
        until pending.empty?
          dir, depth = pending.pop
          entries = begin
            Dir.children(dir)
          rescue SystemCallError
            next
          end
          entries.each do |entry|
            next if entry.start_with?(".")

            full = File.join(dir, entry)
            if entry.downcase.end_with?(".app")
              found << full if File.directory?(full)
            elsif depth < APP_SCAN_DEPTH && File.directory?(full)
              pending << [full, depth + 1]
            end
          end
        end
        found
      end

      private def app_names(path)
        resources = File.join(path, "Contents", "Resources")
        names = plist_names(File.join(path, "Contents", "Info.plist"))
        names.concat(loctable_names(File.join(resources, "InfoPlist.loctable")))
        preferred_locales.each do |locale|
          strings = File.join(resources, "#{locale}.lproj", "InfoPlist.strings")
          names.concat(plist_names(strings)) if File.file?(strings)
        end
        names << File.basename(path).sub(/\.app\z/i, "")
        names.map { |name| name.to_s.strip }.reject(&:empty?).uniq
      end

      private def plist_names(file)
        dict = plist_hash(file)
        if dict
          APP_DISPLAY_KEYS.map { |key| dict[key] }.grep(String)
        else
          APP_DISPLAY_KEYS.map { |key| plist_raw_string(file, key) }.compact
        end
      end

      private def loctable_names(file)
        table = plist_hash(file)
        return [] unless table

        table.values.flat_map do |localized|
          next [] unless localized.is_a?(Hash)

          APP_DISPLAY_KEYS.map { |key| localized[key] }.grep(String)
        end
      end

      # -convert json keeps one read per file, but not every plist converts (dates,
      # data blobs); callers fall back to -extract per key in that case.
      private def plist_hash(file)
        return nil unless File.file?(file)

        out, _err, status = Open3.capture3(PLUTIL, "-convert", "json", "-o", "-", file)
        return nil unless status.success?

        parsed = JSON.parse(out)
        parsed.is_a?(Hash) ? parsed : nil
      rescue SystemCallError, JSON::ParserError
        nil
      end

      private def plist_raw_string(file, key)
        return nil unless File.file?(file)

        out, _err, status = Open3.capture3(PLUTIL, "-extract", key, "raw", "-o", "-", file)
        status.success? ? out.to_s.strip : nil
      rescue SystemCallError
        nil
      end

      # .lproj names for the user's preferred languages: "zh-Hans-CN" may live in
      # zh-Hans-CN.lproj, zh-Hans.lproj, zh_CN.lproj or zh.lproj.
      private def preferred_locales
        @preferred_locales ||= begin
          tags = system_languages.first(3)
          tags = ["en"] if tags.empty?
          tags.flat_map { |tag| locale_candidates(tag) }.uniq + ["Base"]
        end
      end

      private def system_languages
        file = File.expand_path("~/Library/Preferences/.GlobalPreferences.plist")
        list = plist_extract(file, "AppleLanguages")
        list.is_a?(Array) ? list.grep(String) : []
      end

      # Whole-file JSON conversion gives up on plists holding dates or data blobs
      # (the global preferences plist is one), so single keys go through -extract.
      private def plist_extract(file, key)
        return nil unless File.file?(file)

        out, _err, status = Open3.capture3(PLUTIL, "-extract", key, "json", "-o", "-", file)
        if status.success?
          begin
            return JSON.parse(out)
          rescue JSON::ParserError
            return out.to_s.strip
          end
        end
        plist_raw_string(file, key)
      rescue SystemCallError
        nil
      end

      private def locale_candidates(tag)
        parts = tag.to_s.split(/[-_]/).reject(&:empty?)
        return [] if parts.empty?

        out = [tag.to_s]
        (parts.size - 1).downto(1) { |n| out << parts[0, n].join("-") }
        out << parts[0]
        out << parts[0, 2].join("_") if parts.size > 1
        out.uniq
      end

      private def open_app(name, target)
        path = target && target[:path]
        path ||= bundle_path(target[:pid]) if target && target[:pid].to_i.positive?
        if path
          _out, _err, status = Open3.capture3("/usr/bin/open", path)
          return [true, nil] if status.success?
        end

        _out, err, status = Open3.capture3("/usr/bin/open", "-a", name)
        status.success? ? [true, nil] : [false, err.to_s.strip]
      end

      private def bundle_path(pid)
        buffer = Fiddle::Pointer.malloc(4096)
        length = API.proc_pidpath(pid.to_i, buffer, 4096)
        return nil if length.to_i <= 0

        match = buffer[0, length].to_s.match(%r{\A(/.+?\.app)(?:/|\z)}i)
        match && match[1]
      end

      private def frontmost_window_entry
        window_entries.find { |e| e[:layer].to_i.zero? && e[:width].to_i.positive? }
      end

      private def front_matches?(front, name, target)
        return false if front.nil?

        target_pid = target && target[:pid].to_i
        return true if target_pid && target_pid.positive? && front[:pid].to_i == target_pid
        return true if front[:owner].to_s.casecmp?(name)

        owner = target && target[:owner]
        !owner.nil? && front[:owner].to_s.casecmp?(owner.to_s)
      end

      # ---- accessibility tree ----

      # Reads the accessibility tree of one app. Returns { app:, pid:, root: } with
      # a synthetic app node whose children are the app's AXChildren — or just its
      # main window when `window` is set. Nothing but Ruby values leaves this
      # method: element refs die at the end of the call, so callers work with the
      # AXChildren index path instead, which is what AXTree.flatten records.
      #
      # The menu bar is skipped by default: its items report a 0x0 frame until the
      # menu is actually open, so they would spend the element budget on rows that
      # cannot be clicked. `menu_bar: true` walks it when the caller is about to
      # open a menu.
      def ax_tree(app: nil, window: false, menu_bar: false, max_depth: 10, max_elements: 200,
                  with_actions: false)
        require_accessibility!
        target = ax_target_app(app)
        app_element = API.AXUIElementCreateApplication(target[:pid])
        API.AXUIElementSetMessagingTimeout(app_element, AX_TIMEOUT_SECONDS)
        opts = { max_depth: max_depth.to_i, with_actions: with_actions,
                 budget: { left: max_elements.to_i }, found: 0 }
        begin
          children = ax_collect(app_element, window, menu_bar, opts)
          if opts[:found].zero?
            ax_kick_accessibility(app_element)
            4.times do
              sleep 0.25
              opts = { max_depth: max_depth.to_i, with_actions: with_actions,
                       budget: { left: max_elements.to_i }, found: 0 }
              children = ax_collect(app_element, window, menu_bar, opts)
              break unless opts[:found].zero?
            end
          end
        ensure
          API.CFRelease(app_element)
        end
        { app: target[:name], pid: target[:pid], root: { role: "AXApplication", children: children } }
      end

      # Current frame of an element id from an earlier tree, freshly read so a
      # stale stored rect cannot steer a click. Falls back to searching for the
      # same role+name when the path shifted, and raises StaleElementError when
      # the element is really gone.
      def ax_frame(pid:, path:, role: nil, name: nil, rect: nil)
        locate = ax_locate(pid: pid, path: path, role: role, name: name, rect: rect)
        begin
          { rect: locate[:rect], role: locate[:role], title: locate[:title] }
        ensure
          API.CFRelease(locate[:element])
        end
      end

      # AXPress: activates a control without moving the pointer or stealing focus.
      def ax_press(pid:, path:, role: nil, name: nil, rect: nil)
        locate = ax_locate(pid: pid, path: path, role: role, name: name, rect: rect)
        begin
          err = API.AXUIElementPerformAction(locate[:element], ax_key("AXPress")).to_i
          if err != 0
            raise UnsupportedActionError, "AXPress is not supported by #{locate[:role].to_s.sub(/\AAX/, '').downcase}" \
                                          "#{display_title(locate)} (AXError #{err}) — use `click --element` instead"
          end
          { rect: locate[:rect], role: locate[:role], title: locate[:title] }
        ensure
          API.CFRelease(locate[:element])
        end
      end

      # Writes AXValue directly, which is what makes typing into IME-backed fields
      # work. Returns what the element reports afterwards, so a value that did not
      # stick is visible immediately.
      def ax_set_value(pid:, path:, role: nil, name: nil, rect: nil, text:)
        locate = ax_locate(pid: pid, path: path, role: role, name: name, rect: rect)
        begin
          value_ref = cf_string(text.to_s)
          begin
            err = API.AXUIElementSetAttributeValue(locate[:element], ax_key("AXValue"), value_ref).to_i
          ensure
            API.CFRelease(value_ref)
          end
          if err != 0
            raise UnsupportedActionError, "AXValue could not be set on #{locate[:role].to_s.sub(/\AAX/, '').downcase}" \
                                          "#{display_title(locate)} (AXError #{err})"
          end
          { rect: locate[:rect], role: locate[:role], title: locate[:title],
            value: ax_value_text(locate[:element]) }
        ensure
          API.CFRelease(locate[:element])
        end
      end

      private def ax_target_app(name)
        if name.nil? || name.to_s.empty?
          entry = windows.first
          raise BackendError, "no on-screen window to read — activate the app you want first" if entry.nil?

          return { name: entry[:owner], pid: entry[:pid] }
        end

        { name: name.to_s, pid: app_pid(name) }
      end

      # Chrome exposes its toolbar layers as extra AXWindows; the real one is the
      # main window, and failing that the largest.
      private def ax_main_window_index(kids)
        windows = kids.each_with_index.select { |child, _| ax_string(child, "AXRole") == "AXWindow" }
        return nil if windows.empty?

        main = windows.find { |child, _| ax_bool(child, "AXMain") }
        return main.last if main

        windows.max_by { |child, index| rect = ax_rect(child); [rect ? rect[2] * rect[3] : 0, -index] }.last
      end

      private def ax_collect(app_element, window, menu_bar, opts)
        children = []
        kids = ax_children(app_element)
        begin
          if window
            index = ax_main_window_index(kids)
            children << ax_walk(kids[index], [index], 0, opts) if index
          else
            kids.each_with_index do |child, i|
              break if opts[:budget][:left] <= 0
              next if !menu_bar && ax_string(child, "AXRole") == "AXMenuBar"
              next if menu_bar && ax_string(child, "AXRole") != "AXMenuBar"

              children << ax_walk(child, [i], 0, opts)
            end
          end
        ensure
          kids.each { |child| API.CFRelease(child) }
        end
        children
      end

      # Chromium (Chrome, Electron) keeps its accessibility tree switched off
      # until an assistive client turns it on; these two attributes are what
      # VoiceOver sets, and the tree shows up a moment later.
      private def ax_kick_accessibility(app_element)
        cf_true = cf_boolean_true
        %w[AXManualAccessibility AXEnhancedUserInterface].each do |attribute|
          API.AXUIElementSetAttributeValue(app_element, ax_key(attribute), cf_true)
        end
      end

      private def cf_boolean_true
        @cf_boolean_true ||= begin
          address = Fiddle::Handle::DEFAULT["kCFBooleanTrue"]
          Fiddle::Pointer.new(address)[0, Fiddle::SIZEOF_VOIDP].unpack1("J")
        end
      end

      private def ax_walk(element, path, depth, opts)
        node = ax_node(element, opts[:with_actions])
        opts[:budget][:left] -= 1
        opts[:found] += 1 if AXTree.show?(node)
        return node if depth >= opts[:max_depth] || opts[:budget][:left] <= 0

        kids = ax_children(element)
        begin
          node[:children] = []
          kids.each_with_index do |child, i|
            break if opts[:budget][:left] <= 0

            node[:children] << ax_walk(child, path + [i], depth + 1, opts)
          end
        ensure
          kids.each { |child| API.CFRelease(child) }
        end
        node
      end

      private def ax_node(element, with_actions)
        role = ax_string(element, "AXRole")
        # AXTitle and AXDescription are two spellings of the same label; reading
        # only the second when the first is empty halves the IPC per element.
        title = ax_string(element, "AXTitle")
        description = title.nil? ? ax_string(element, "AXDescription") : nil
        node = { role: role, title: title, value: ax_value_text(element), description: description }
        unlabelled = node[:title].to_s.empty? && node[:value].to_s.empty? && node[:description].to_s.empty?
        node[:placeholder] = ax_string(element, "AXPlaceholderValue") if unlabelled && AX_PLACEHOLDER_ROLES.include?(role)
        if AXTree.show?(node)
          node[:enabled] = ax_bool(element, "AXEnabled")
          node[:focused] = ax_bool(element, "AXFocused")
          node[:rect] = ax_rect(element)
        end
        node[:actions] = ax_actions(element) if with_actions
        node
      end

      private def ax_locate(pid:, path:, role: nil, name: nil, rect: nil)
        require_accessibility!
        name = nil if name.to_s.empty?
        app_element = API.AXUIElementCreateApplication(pid.to_i)
        API.AXUIElementSetMessagingTimeout(app_element, AX_TIMEOUT_SECONDS)
        begin
          element = ax_element_at(app_element, Array(path))
          if element
            return ax_describe(element) if ax_matches?(element, role, name)

            API.CFRelease(element)
          end
          found, = ax_search(app_element, role, name, rect, 0, { left: AX_SEARCH_LIMIT }) if role && (name || rect)
          return ax_describe(found) if found

          raise StaleElementError,
                "the element #{AXTree.role_label(role)} #{AXTree.quote(name)} is gone — run tree again"
        ensure
          API.CFRelease(app_element)
        end
      end

      # Walks AXChildren by index. Returns a retained element or nil; the caller
      # releases it, never the passed-in parent.
      private def ax_element_at(element, path)
        current = nil
        path.each do |index|
          kids = ax_children(current || element)
          child = kids[index.to_i]
          kids.each { |kid| API.CFRelease(kid) if kid != child }
          API.CFRelease(current) if current
          return nil if child.nil?

          current = child
        end
        current
      end

      private def ax_matches?(element, role, name)
        return false if role && ax_string(element, "AXRole") != role
        return false if name && ax_name(element) != name

        true
      end

      private def ax_describe(element)
        { element: element, rect: ax_rect(element), role: ax_string(element, "AXRole"),
          title: ax_name(element) }
      end

      # Preference order for the label a user would recognise: AXTitle, then
      # AXDescription (Calculator labels every key that way).
      private def ax_name(element)
        ax_string(element, "AXTitle") || ax_string(element, "AXDescription")
      end

      # When the stored path no longer matches, look for the same role+name
      # elsewhere in the app and take the instance closest to the stored rect.
      # Returns [retained element or nil, distance].
      private def ax_search(element, role, name, rect, depth, budget)
        return [nil, nil] if budget[:left] <= 0 || depth > AX_SEARCH_DEPTH

        budget[:left] -= 1
        best = nil
        best_distance = nil
        if depth.positive? && ax_string(element, "AXRole") == role && (name.nil? || ax_name(element) == name)
          distance = rect_distance(rect, ax_rect(element))
          best = API.CFRetain(element).to_i
          best_distance = distance
        end

        kids = ax_children(element)
        begin
          kids.each do |kid|
            found, distance = ax_search(kid, role, name, rect, depth + 1, budget)
            next if found.nil?

            if best.nil? || distance < best_distance
              API.CFRelease(best) if best
              best = found
              best_distance = distance
            else
              API.CFRelease(found)
            end
          end
        ensure
          kids.each { |kid| API.CFRelease(kid) }
        end
        [best, best_distance]
      end

      private def rect_distance(stored, actual)
        return 1e9 if stored.nil? || actual.nil? || stored.length < 4 || actual.length < 4

        dx = (stored[0] + stored[2] / 2.0) - (actual[0] + actual[2] / 2.0)
        dy = (stored[1] + stored[3] / 2.0) - (actual[1] + actual[3] / 2.0)
        Math.sqrt(dx * dx + dy * dy)
      end

      private def display_title(locate)
        title = locate[:title].to_s
        title.empty? ? "" : " #{AXTree.quote(title)}"
      end

      private def ax_children(element)
        ref = ax_attribute(element, "AXChildren")
        return [] if ref.nil?

        unless API.CFGetTypeID(ref).to_i == API.CFArrayGetTypeID.to_i
          API.CFRelease(ref)
          return []
        end

        kids = []
        (0...API.CFArrayGetCount(ref).to_i).each do |i|
          child = API.CFArrayGetValueAtIndex(ref, i).to_i
          next if child.zero?

          kids << API.CFRetain(child).to_i
        end
        kids
      ensure
        API.CFRelease(ref) if ref
      end

      private def ax_actions(element)
        out = Fiddle::Pointer.malloc(8)
        return [] unless API.AXUIElementCopyActionNames(element, out).zero?

        ref = out[0, 8].unpack1("Q")
        return [] if ref.zero?

        begin
          names = []
          (0...API.CFArrayGetCount(ref).to_i).each do |i|
            name = cf_string_value(API.CFArrayGetValueAtIndex(ref, i))
            names << name.sub(/\AAX/, "") if name
          end
          names
        ensure
          API.CFRelease(ref)
        end
      end

      private def ax_attribute(element, name)
        out = Fiddle::Pointer.malloc(8)
        return nil unless API.AXUIElementCopyAttributeValue(element, ax_key(name), out).zero?

        ref = out[0, 8].unpack1("Q")
        ref.zero? ? nil : ref
      end

      # Attribute names are CFStrings created once per process and kept: each run
      # is a short-lived process, and re-creating them per element would add
      # thousands of allocations for nothing.
      private def ax_key(name)
        @ax_keys ||= {}
        @ax_keys[name] ||= cf_string(name)
      end

      private def ax_string(element, name)
        ref = ax_attribute(element, name)
        return nil if ref.nil?

        cf_string_value(ref)
      ensure
        API.CFRelease(ref) if ref
      end

      private def ax_bool(element, name)
        ref = ax_attribute(element, name)
        return nil if ref.nil?
        return nil unless API.CFGetTypeID(ref).to_i == API.CFBooleanGetTypeID.to_i

        API.CFBooleanGetValue(ref).to_i != 0
      ensure
        API.CFRelease(ref) if ref
      end

      private def ax_value_text(element)
        ref = ax_attribute(element, "AXValue")
        return nil if ref.nil?

        type = API.CFGetTypeID(ref).to_i
        if type == API.CFStringGetTypeID.to_i
          cf_string_value(ref)
        elsif type == API.CFNumberGetTypeID.to_i
          number = cf_number(ref)
          number.nil? ? nil : format_number(number)
        elsif type == API.CFBooleanGetTypeID.to_i
          API.CFBooleanGetValue(ref).to_i.zero? ? "false" : "true"
        end
      ensure
        API.CFRelease(ref) if ref
      end

      private def ax_rect(element)
        position = ax_cg_values(element, "AXPosition", AX_VALUE_CGPOINT)
        size = ax_cg_values(element, "AXSize", AX_VALUE_CGSIZE)
        return nil if position.nil? || size.nil?

        [position[0], position[1], size[0], size[1]]
      end

      private def ax_cg_values(element, name, type)
        ref = ax_attribute(element, name)
        return nil if ref.nil?
        return nil unless API.CFGetTypeID(ref).to_i == API.AXValueGetTypeID.to_i

        out = Fiddle::Pointer.malloc(16)
        API.AXValueGetValue(ref, type, out).to_i.zero? ? nil : out[0, 16].unpack("dd")
      ensure
        API.CFRelease(ref) if ref
      end

      private def format_number(number)
        number == number.round ? number.round.to_s : number.round(2).to_s
      end

      private def axis_keys
        @axis_keys ||= %w[X Y Width Height].map { |name| cf_string(name) }
      end

      private def cf_string(str)
        buf = Fiddle::Pointer.malloc(str.bytesize + 1)
        buf[0, str.bytesize] = str
        API.CFStringCreateWithCString(nil, buf, UTF8).to_i
      end

      # Data symbols such as kCGWindowBounds hold a CFStringRef, hence the extra
      # dereference.
      private def cf_key(name)
        Fiddle::Pointer.new(cg_handle[name])[0, 8].unpack1("Q")
      end

      private def cg_handle
        @handle ||= Fiddle::Handle.new(APP_SERVICES)
      end

      private def cf_number(ref)
        return nil if ref.nil? || ref.to_i.zero?
        return nil unless API.CFGetTypeID(ref).to_i == API.CFNumberGetTypeID.to_i

        out = Fiddle::Pointer.malloc(8)
        API.CFNumberGetValue(ref, CF_NUMBER_CGFLOAT, out)
        out[0, 8].unpack1("D")
      end

      # Window-list values may be CFNumber or CFString; kCGWindowOwnerName is a
      # CFString, everything numeric arrives as CFNumber.
      private def cf_string_value(ref)
        return nil if ref.nil? || ref.to_i.zero?
        return nil unless API.CFGetTypeID(ref).to_i == API.CFStringGetTypeID.to_i

        size = 256
        buf = Fiddle::Pointer.malloc(size)
        # Fiddle hands back BINARY; the AX strings are UTF-8, and mixing the two
        # raises as soon as a label is non-ASCII.
        API.CFStringGetCString(ref, buf, size, UTF8).zero? ? nil : buf.to_s.force_encoding(Encoding::UTF_8).scrub("?")
      end

      private def require_accessibility!
        return if accessibility_allowed?

        raise PermissionError,
              "Accessibility permission is missing. " + PERMISSION_HINT
      end

      private def button_spec(button)
        MOUSE_EVENT_TYPES.fetch(button.to_s) do
          raise ArgumentError, "unknown button #{button.inspect} (left/right/middle)"
        end
      end

      private def mouse_event(type, x, y, button)
        API.CGEventCreateMouseEvent(nil, type, x.to_f, y.to_f, button)
      end

      private def post_button_event(spec, phase, x, y, click_state, flags)
        event = mouse_event(spec[phase], x, y, spec[:button])
        return if event.nil? || event.to_i.zero?

        API.CGEventSetIntegerValueField(event, CLICK_STATE_FIELD, click_state)
        API.CGEventSetFlags(event, flags) if flags > 0
        post_event(event)
      end

      private def post_event(event)
        return if event.nil? || event.to_i.zero?

        if @target_pid
          API.CGEventPostToPid(@target_pid.to_i, event)
        else
          API.CGEventPost(HID_EVENT_TAP, event)
        end
      end

      # Posting to a pid keeps the user's own window focused. Chromium/Electron
      # apps ignore those events, so the CLI documents the fallback (drop --pid
      # and use the focus-stealing path) instead of guessing.
      private def with_target_pid(pid)
        return yield if pid.nil?

        @target_pid = pid.to_i
        begin
          yield
        ensure
          @target_pid = nil
        end
      end

      # wheel1 = vertical delta (positive scrolls up), wheel2 = horizontal
      # (positive scrolls right). Pixels are the unit. Zero-delta events are the
      # Accessibility prompt trigger (see #request_accessibility!), so this must
      # never early-return and must never require permissions.
      private def post_scroll(dx, dy)
        event = API.CGEventCreateScrollWheelEvent2(nil, SCROLL_UNIT_PIXEL, 2,
                                                   dy.to_i, dx.to_i, 0)
        post_event(event)
      end

      private def post_unicode_chunk(text)
        data = text.encode("UTF-16LE").bytes
        buf = Fiddle::Pointer.malloc(data.size)
        buf[0, data.size] = data.pack("C*")
        down = API.CGEventCreateKeyboardEvent(nil, 0, 1)
        up = API.CGEventCreateKeyboardEvent(nil, 0, 0)
        API.CGEventKeyboardSetUnicodeString(down, data.size / 2, buf)
        API.CGEventKeyboardSetUnicodeString(up, data.size / 2, buf)
        post_event(down)
        post_event(up)
        sleep(0.01)
      end

      # PNG IHDR: width/height are big-endian uint32 at byte offsets 16/20.
      private def png_size(path)
        header = File.binread(path, 24)
        [header[16, 4].unpack1("N"), header[20, 4].unpack1("N")]
      end

      private def resample_to_width(path, width)
        out_path = path.sub(/\.png\z/i, "") + "-#{width}.png"
        ok = system(SIPS, "--resampleWidth", width.to_s, path, "--out", out_path,
                    out: File::NULL, err: File::NULL)
        raise "`#{SIPS} --resampleWidth #{width}` failed" unless ok && File.exist?(out_path)

        out_path
      end
    end
  end
end
