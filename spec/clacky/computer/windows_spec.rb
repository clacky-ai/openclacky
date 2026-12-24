# frozen_string_literal: true

require "spec_helper"
require File.expand_path(
  "../../../lib/clacky/default_extensions/computer-use/lib/computer/windows", __dir__
)

RSpec.describe Clacky::Computer::Windows do
  # The real constants point at /mnt/c, which does not exist on a macOS build
  # host — which is exactly right, since the code under test is the path mapping.
  let(:shared_dir) { Clacky::Computer::Windows::SHARED_WSL_DIR }
  let(:shots_dir) { Clacky::Computer::Windows::SHOTS_WSL_DIR }

  subject(:backend) { described_class.new }

  before do
    allow(backend).to receive(:ensure_agent!)
    allow(FileUtils).to receive(:mkdir_p)
  end

  def stub_reply(json, exitstatus: 0)
    allow(Open3).to receive(:capture3)
      .and_return([json, "", instance_double(Process::Status, exitstatus: exitstatus)])
  end

  def stub_agent(payload)
    allow(backend).to receive(:run).and_return(payload)
  end

  describe ".wsl?" do
    it "is false on macOS" do
      stub_const("RUBY_PLATFORM", "arm64-darwin24")

      expect(described_class.wsl?).to be false
    end

    it "is false on Linux without a mounted Windows drive" do
      stub_const("RUBY_PLATFORM", "x86_64-linux")
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with("/proc/version").and_return("Linux version 6.5.0-generic")
      allow(File).to receive(:directory?).and_call_original
      allow(File).to receive(:directory?).with("/mnt/c/Windows").and_return(false)

      expect(described_class.wsl?).to be false
    end

    it "is true on WSL" do
      stub_const("RUBY_PLATFORM", "aarch64-linux")
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with("/proc/version")
                                       .and_return("Linux version 6.6.87.2-microsoft-standard-WSL2")
      allow(File).to receive(:directory?).and_call_original
      allow(File).to receive(:directory?).with("/mnt/c/Windows").and_return(true)

      expect(described_class.wsl?).to be true
    end
  end

  describe "#displays" do
    it "normalizes a lone screen, which PowerShell serializes as an object" do
      stub_agent("ok" => true, "screens" => {
                   "id" => 0, "primary" => true, "x" => 0, "y" => 0, "width" => 1512, "height" => 949
                 })

      displays = backend.displays

      expect(displays.length).to eq(1)
      expect(displays.first.width).to eq(1512)
      expect(displays.first.height).to eq(949)
      expect(displays.first.main).to be true
      expect(displays.first.origin_known).to be true
    end

    it "keeps every screen when several are attached" do
      stub_agent("ok" => true, "screens" => [
                   { "id" => 0, "primary" => true, "x" => 0, "y" => 0, "width" => 1512, "height" => 949 },
                   { "id" => 1, "primary" => false, "x" => 1512, "y" => 0, "width" => 1920, "height" => 1080 }
                 ])

      displays = backend.displays

      expect(displays.map(&:id)).to eq([0, 1])
      expect(displays.last.origin_x).to eq(1512)
      expect(displays.last.main).to be false
    end

    it "asks the agent only once" do
      expect(backend).to receive(:run).once.and_return("ok" => true, "screens" => [])

      2.times { backend.displays }
    end
  end

  describe "#capture" do
    let(:capture_reply) do
      {
        "ok" => true, "origin_x" => 0, "origin_y" => 0,
        "points_width" => 1512, "points_height" => 949,
        "image_width" => 1512, "image_height" => 949,
        "model_path" => "C:\\Users\\Public\\clacky-computer\\shots\\shot-1.png"
      }
    end

    it "sends a Windows path and the display rect" do
      sent = nil
      allow(backend).to receive(:run) { |_command, params| sent = params; capture_reply }
      display = Clacky::Computer::Geometry::Display.new(0, 0, 0, 1512, 949, 1512, 949, true, false, true)

      capture = backend.capture(path: File.join(shots_dir, "shot-1.png"), display: display)

      expect(sent[:path]).to eq("C:\\Users\\Public\\clacky-computer\\shots\\shot-1.png")
      expect(sent[:width]).to eq(1512)
      expect(sent[:height]).to eq(949)
      expect(capture.model_path).to eq(File.join(shots_dir, "shot-1.png"))
      expect(capture.points_per_image_pixel_x).to eq(1.0)
    end

    it "lets the agent choose the desktop when there is no rect" do
      sent = nil
      allow(backend).to receive(:run) { |_command, params| sent = params; capture_reply }

      backend.capture(path: File.join(shots_dir, "shot-1.png"))

      expect(sent).not_to have_key(:x)
      expect(sent).not_to have_key(:width)
    end

    it "relocates a capture that would land inside the WSL filesystem" do
      sent = nil
      allow(backend).to receive(:run) { |_command, params| sent = params; capture_reply }

      capture = backend.capture(path: "/tmp/whatever/shot-9.png")

      expect(sent[:path]).to eq("C:\\Users\\Public\\clacky-computer\\shots\\shot-9.png")
      expect(capture.path).to eq(File.join(shots_dir, "shot-9.png"))
    end

    it "passes the downscale and grid options through" do
      sent = nil
      allow(backend).to receive(:run) { |_command, params| sent = params; capture_reply }

      backend.capture(path: File.join(shots_dir, "shot-1.png"), max_width: 800, grid_step: 200)

      expect(sent[:max_width]).to eq(800)
      expect(sent[:grid_step]).to eq(200)
    end

    it "omits a zero max_width so the agent keeps the full resolution" do
      sent = nil
      allow(backend).to receive(:run) { |_command, params| sent = params; capture_reply }

      backend.capture(path: File.join(shots_dir, "shot-1.png"), max_width: 0)

      expect(sent).not_to have_key(:max_width)
    end
  end

  describe "#capture with a window" do
    let(:capture_reply) do
      {
        "ok" => true, "origin_x" => 0, "origin_y" => 0,
        "points_width" => 800, "points_height" => 600,
        "image_width" => 800, "image_height" => 600,
        "model_path" => "C:\\Users\\Public\\clacky-computer\\shots\\win-1.png"
      }
    end

    it "hands the agent the window handle instead of a rect" do
      sent = nil
      allow(backend).to receive(:run) { |_command, params| sent = params; capture_reply }
      window = { number: 197_182, x: 10, y: 20, width: 800, height: 600, owner: "Notepad", name: "x" }

      backend.capture(path: File.join(shots_dir, "win-1.png"), window: window)

      expect(sent[:hwnd]).to eq(197_182)
      expect(sent).not_to have_key(:x)
      expect(sent).not_to have_key(:width)
    end
  end

  describe "#windows" do
    let(:listed) do
      {
        "ok" => true,
        "windows" => [
          { "hwnd" => 100, "app" => "Notepad", "pid" => 10, "title" => "notes.txt - Notepad",
            "x" => 1, "y" => 2, "width" => 800, "height" => 600, "foreground" => true },
          { "hwnd" => 200, "app" => "explorer", "pid" => 20, "title" => "Downloads",
            "x" => 3, "y" => 4, "width" => 640, "height" => 480, "foreground" => false }
        ]
      }
    end

    it "normalizes the agent's window entries" do
      stub_agent(listed)

      windows = backend.windows

      expect(windows.length).to eq(2)
      expect(windows.first[:number]).to eq(100)
      expect(windows.first[:owner]).to eq("Notepad")
      expect(windows.first[:name]).to eq("notes.txt - Notepad")
      expect(windows.first[:foreground]).to be true
      expect(windows.last[:foreground]).to be false
    end

    it "filters by app name or window title" do
      stub_agent(listed)

      expect(backend.windows(app: "notepad").map { |w| w[:number] }).to eq([100])
      expect(backend.windows(app: "Down").map { |w| w[:number] }).to eq([200])
    end

    it "accepts a lone window that PowerShell serialized as an object" do
      stub_agent("ok" => true, "windows" => listed["windows"].first)

      expect(backend.windows.length).to eq(1)
    end
  end

  describe "#front_window" do
    it "prefers the foreground window" do
      stub_agent("ok" => true, "windows" => [
                   { "hwnd" => 1, "app" => "A", "pid" => 1, "title" => "one",
                     "x" => 0, "y" => 0, "width" => 10, "height" => 10, "foreground" => false },
                   { "hwnd" => 2, "app" => "B", "pid" => 2, "title" => "two",
                     "x" => 0, "y" => 0, "width" => 10, "height" => 10, "foreground" => true }
                 ])

      expect(backend.front_window[:number]).to eq(2)
    end

    it "returns nil when nothing is on screen" do
      stub_agent("ok" => true, "windows" => [])

      expect(backend.front_window).to be_nil
    end
  end

  describe "#app_pid" do
    it "looks the process up by app name" do
      stub_agent("ok" => true, "windows" => [
                   { "hwnd" => 1, "app" => "Notepad", "pid" => 77, "title" => "x",
                     "x" => 0, "y" => 0, "width" => 10, "height" => 10, "foreground" => false }
                 ])

      expect(backend.app_pid("notepad")).to eq(77)
    end

    it "names what is missing" do
      stub_agent("ok" => true, "windows" => [])

      expect { backend.app_pid("Safari") }.to raise_error(ArgumentError, /no running app named "Safari"/)
    end
  end

  describe "#activate" do
    def lookup(processes: [], start_apps: [])
      { "ok" => true, "processes" => processes, "start_apps" => start_apps }
    end

    def running(app:, pid:, title:, hwnd:)
      { "pid" => pid, "app" => app, "title" => title, "hwnd" => hwnd }
    end

    def installed(name:, appid:)
      { "name" => name, "appid" => appid }
    end

    let(:focused_reply) do
      { "ok" => true, "opened" => true, "focused" => true,
        "front" => "notes - Notepad", "target_title" => "notes - Notepad" }
    end

    it "focuses a running app named by its process name" do
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(processes: [running(app: "Notepad", pid: 81, title: "notes - Notepad", hwnd: 197_872)])
      )
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "window", hwnd: 197_872 }, wait: 2.0)
        .and_return(focused_reply)

      expect(backend.activate("notepad")).to eq([true, "notes - Notepad", "notes - Notepad"])
    end

    it "resolves the localized title of a packaged app" do
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(processes: [running(app: "ApplicationFrameHost", pid: 55, title: "计算器", hwnd: 900)])
      )
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "window", hwnd: 900 }, wait: 2.0)
        .and_return(focused_reply.merge("front" => "计算器", "target_title" => "计算器"))

      opened, front, expected = backend.activate("计算器")

      expect(opened).to be true
      expect(front).to eq("计算器")
      expect(expected).to eq("计算器")
    end

    it "resolves a unique part of a window title" do
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(processes: [running(app: "Notepad", pid: 81, title: "notes.txt - Notepad", hwnd: 7)])
      )
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "window", hwnd: 7 }, wait: 2.0)
        .and_return(focused_reply)

      expect(backend.activate("notes.txt").first).to be true
    end

    it "refuses an ambiguous running name instead of guessing" do
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(processes: [
                 running(app: "Notepad", pid: 81, title: "a - Notepad", hwnd: 7),
                 running(app: "WordPad", pid: 82, title: "b - WordPad", hwnd: 8)
               ])
      )
      expect(backend).not_to receive(:run).with("activate", anything)

      opened, reason, expected = backend.activate("pad")

      expect(opened).to be false
      expect(reason).to include("2 running windows match \"pad\"")
      expect(reason).to include("Notepad (pid 81, \"a - Notepad\")")
      expect(reason).to include("WordPad (pid 82, \"b - WordPad\")")
      expect(expected).to be_nil
    end

    it "opens a stopped app by the localized name the start menu lists" do
      appid = "Microsoft.WindowsCalculator_8wekyb3d8bbwe!App"
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(start_apps: [installed(name: "计算器", appid: appid)])
      )
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "launch", appid: appid, label: "计算器" }, wait: 2.0)
        .and_return("ok" => true, "opened" => true, "focused" => true,
                    "front" => "计算器", "target_title" => "计算器")

      expect(backend.activate("计算器")).to eq([true, "计算器", "计算器"])
    end

    it "opens an app by its AppID" do
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(start_apps: [installed(name: "Microsoft Edge", appid: "MSEdge")])
      )
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "launch", appid: "MSEdge", label: "Microsoft Edge" }, wait: 2.0)
        .and_return("ok" => true, "opened" => true, "focused" => true,
                    "front" => "New tab", "target_title" => "New tab")

      expect(backend.activate("msedge").first).to be true
    end

    it "matches a unique part of an AppID for a package the model names in English" do
      appid = "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App"
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(start_apps: [installed(name: "记事本", appid: appid)])
      )
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "launch", appid: appid, label: "记事本" }, wait: 2.0)
        .and_return(focused_reply)

      expect(backend.activate("notepad").first).to be true
    end

    it "counts a start menu entry once even when it is listed under two names" do
      appid = "Microsoft.WindowsCalculator_8wekyb3d8bbwe!App"
      stub_agent(lookup(start_apps: [installed(name: "计算器", appid: appid),
                                     installed(name: "Calculator", appid: appid)]))
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "launch", appid: appid, label: "计算器" }, wait: 2.0)
        .and_return(focused_reply.merge("front" => "计算器", "target_title" => "计算器"))

      expect(backend.activate("calc").first).to be true
    end

    it "reports the installed apps a partial name matches" do
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(start_apps: [
                 installed(name: "Microsoft Edge", appid: "MSEdge"),
                 installed(name: "Microsoft Edge (Mac)", appid: "{6D809377}.Edge")
               ])
      )
      expect(backend).not_to receive(:run).with("activate", anything)

      opened, reason, _expected = backend.activate("edge")

      expect(opened).to be false
      expect(reason).to include("2 installed applications match \"edge\"")
      expect(reason).to include("Microsoft Edge (MSEdge)")
      expect(reason).to include("pass the exact name or a path")
    end

    it "launches an executable given as a Windows drive path" do
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with("/mnt/c/Tools/foo.exe").and_return(true)
      expect(backend).not_to receive(:run).with("lookup", anything)
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "launch", path: "C:\\Tools\\foo.exe", label: "foo" }, wait: 2.0)
        .and_return(focused_reply.merge("front" => "foo - Notepad", "target_title" => "foo - Notepad"))

      expect(backend.activate("/mnt/c/Tools/foo.exe").first).to be true
    end

    it "does not start a drive path that is not there" do
      allow(backend).to receive(:run).with("lookup").and_return(lookup)
      expect(backend).not_to receive(:run).with("activate", anything)

      opened, reason, _expected = backend.activate("D:\\nope\\missing.exe")

      expect(opened).to be false
      expect(reason).to include("no running app or installed application matches")
    end

    it "falls back to the System32 executable for a bare name" do
      allow(backend).to receive(:run).with("lookup").and_return(lookup)
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with("/mnt/c/Windows/System32/cmd.exe").and_return(true)
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "launch", path: "C:\\Windows\\System32\\cmd.exe", label: "cmd" },
              wait: 2.0)
        .and_return("ok" => true, "opened" => true, "focused" => true,
                    "front" => "命令提示符", "target_title" => "命令提示符")

      expect(backend.activate("cmd").first).to be true
    end

    it "accepts a System32 executable named with its .exe suffix" do
      allow(backend).to receive(:run).with("lookup").and_return(lookup)
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with("/mnt/c/Windows/System32/notepad.exe").and_return(true)
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "launch", path: "C:\\Windows\\System32\\notepad.exe", label: "notepad" },
              wait: 2.0)
        .and_return("ok" => true, "opened" => true, "focused" => true,
                    "front" => "无标题 - 记事本", "target_title" => "无标题 - 记事本")

      expect(backend.activate("notepad.exe").first).to be true
    end

    it "does not open a second window when the app is already running" do
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with("/mnt/c/Windows/System32/notepad.exe").and_return(true)
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(processes: [running(app: "Notepad", pid: 81, title: "x - Notepad", hwnd: 12)])
      )
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "window", hwnd: 12 }, wait: 2.0)
        .and_return(focused_reply)

      expect(backend.activate("notepad").first).to be true
    end

    it "prefers a running app over an installed one with the same name" do
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(processes: [running(app: "Notepad", pid: 81, title: "x - Notepad", hwnd: 12)],
               start_apps: [installed(name: "Notepad", appid: "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App")])
      )
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "window", hwnd: 12 }, wait: 2.0)
        .and_return(focused_reply)

      expect(backend.activate("Notepad").first).to be true
    end

    it "says so when nothing matches the name" do
      allow(backend).to receive(:run).with("lookup").and_return(lookup)

      opened, reason, expected = backend.activate("No Such XYZ")

      expect(opened).to be false
      expect(reason).to include("no running app or installed application matches \"No Such XYZ\"")
      expect(reason).to include("`windows` lists what is on screen")
      expect(expected).to be_nil
    end

    it "passes on the reason a started app never showed a window" do
      appid = "Microsoft.WindowsCalculator_8wekyb3d8bbwe!App"
      allow(backend).to receive(:run).with("lookup").and_return(
        lookup(start_apps: [installed(name: "计算器", appid: appid)])
      )
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "launch", appid: appid, label: "计算器" }, wait: 2.0)
        .and_return("ok" => true, "opened" => false, "front" => "Program Manager",
                    "error" => "started 计算器 but no window appeared within 2.0 seconds")

      opened, reason, expected = backend.activate("计算器")

      expect(opened).to be false
      expect(reason).to include("no window appeared within 2.0 seconds")
      expect(expected).to be_nil
    end

    it "normalizes a batch reply that Windows serialized as a lone object" do
      stub_agent(lookup(processes: running(app: "Notepad", pid: 81, title: "x - Notepad", hwnd: 12),
                        start_apps: installed(name: "Notepad", appid: "X")))
      expect(backend).to receive(:run)
        .with("activate", target: { kind: "window", hwnd: 12 }, wait: 2.0)
        .and_return(focused_reply)

      expect(backend.activate("notepad").first).to be true
    end
  end

  describe "#ax_tree" do
    let(:tree_reply) do
      {
        "ok" => true, "pid" => 77,
        "root" => {
          "role" => "AXApplication",
          "children" => [{
            "role" => "AXWindow", "title" => "Untitled - Notepad", "enabled" => true, "focused" => true,
            "rect" => [10, 20, 800, 600],
            "children" => [{
              "role" => "AXButton", "title" => "Close", "actions" => ["Press"]
            }]
          }]
        }
      }
    end

    before do
      stub_agent("ok" => true, "windows" => [
                   { "hwnd" => 1, "app" => "Notepad", "pid" => 77, "title" => "Untitled - Notepad",
                     "x" => 0, "y" => 0, "width" => 800, "height" => 600, "foreground" => true }
                 ])
      allow(backend).to receive(:run).with("tree", anything).and_return(tree_reply)
    end

    it "reads the front window's process when no app is named" do
      sent = nil
      allow(backend).to receive(:run).with("tree", anything) { |_cmd, params| sent = params; tree_reply }

      result = backend.ax_tree(max_elements: 50)

      expect(sent[:pid]).to eq(77)
      expect(sent[:max_elements]).to eq(50)
      expect(result[:app]).to eq("Notepad")
      expect(result[:pid]).to eq(77)
    end

    it "turns the agent's nodes into atoms with children and actions" do
      result = backend.ax_tree(app: "Notepad")
      window = result[:root][:children].first

      expect(result[:root][:role]).to eq("AXApplication")
      expect(window[:role]).to eq("AXWindow")
      expect(window[:title]).to eq("Untitled - Notepad")
      expect(window[:rect]).to eq([10, 20, 800, 600])
      expect(window[:children].first[:actions]).to eq(["Press"])
    end

    it "refuses when nothing is on screen" do
      allow(backend).to receive(:run).and_return("ok" => true, "windows" => [])

      expect { backend.ax_tree }.to raise_error(Clacky::Computer::BackendError, /no on-screen window/)
    end
  end

  describe "element commands" do
    let(:frame_reply) do
      { "ok" => true, "role" => "AXButton", "title" => "Close", "rect" => [100, 110, 40, 30] }
    end

    it "passes the path and the recorded identity to frame" do
      sent = nil
      allow(backend).to receive(:run) { |_cmd, params| sent = params; frame_reply }

      result = backend.ax_frame(pid: 77, path: [0, 2], role: "AXButton", name: "Close", rect: [1, 2, 3, 4])

      expect(sent).to include(pid: 77, path: [0, 2], role: "AXButton", name: "Close", rect: [1, 2, 3, 4])
      expect(result).to eq(rect: [100, 110, 40, 30], role: "AXButton", title: "Close")
    end

    it "reports the value the agent read back after setvalue" do
      sent = nil
      reply = frame_reply.merge("role" => "AXTextField", "title" => "Name", "value" => "hello")
      allow(backend).to receive(:run) { |_cmd, params| sent = params; reply }

      result = backend.ax_set_value(pid: 77, path: [0, 3], role: "AXTextField", name: "Name", text: "hello")

      expect(sent[:text]).to eq("hello")
      expect(result[:value]).to eq("hello")
    end

    it "turns a stale element into a message that says to read the tree again" do
      allow(backend).to receive(:run).and_raise(Clacky::Computer::StaleElementError, "element is gone")

      expect { backend.ax_press(pid: 77, path: [0, 2], role: "AXButton", name: "Close") }
        .to raise_error(Clacky::Computer::StaleElementError,
                        /the element button "Close" is gone — run tree again/)
    end
  end

  describe "#run" do
    it "parses the JSON the agent prints" do
      stub_reply('{"ok":true,"session_id":1}')

      expect(backend.run("info")).to include("ok" => true, "session_id" => 1)
    end

    it "ignores PowerShell noise printed before the JSON" do
      stub_reply("WARNING: something went sideways\n{\"ok\":true}")

      expect(backend.run("info")).to include("ok" => true)
    end

    it "raises the agent's own error message" do
      stub_reply('{"ok":false,"error":"boom"}')

      expect { backend.run("click") }
        .to raise_error(described_class::InteropError, /click: boom/)
    end

    it "raises when the agent prints no JSON at all" do
      stub_reply("", exitstatus: 1)

      expect { backend.run("info") }
        .to raise_error(described_class::InteropError, /returned no JSON/)
    end

    it "raises when the JSON is malformed" do
      stub_reply('{"ok":')

      expect { backend.run("info") }
        .to raise_error(described_class::InteropError, /unreadable JSON/)
    end

    it "raises a stale element error the CLI can recognize" do
      stub_reply('{"ok":false,"stale":true,"error":"element is gone"}')

      expect { backend.run("press") }
        .to raise_error(Clacky::Computer::StaleElementError, /element is gone/)
    end

    it "raises an unsupported action error the CLI can tell apart from a stale element" do
      stub_reply('{"ok":false,"unsupported":true,"error":"press is not supported by button \\"Close\\""}')

      expect { backend.run("press") }
        .to raise_error(Clacky::Computer::UnsupportedActionError, /press is not supported/)
    end

    it "raises when WSL has no Windows interop" do
      allow(Open3).to receive(:capture3).and_raise(Errno::ENOENT)

      expect { backend.run("info") }
        .to raise_error(described_class::InteropError, /cannot start/)
    end
  end

  describe "#cursor" do
    it "reads the pointer Windows reports" do
      stub_agent("ok" => true, "cursor" => { "x" => 300, "y" => 200 })

      expect(backend.cursor).to eq([300.0, 200.0])
    end

    it "returns nil when the agent has no cursor reading" do
      stub_agent("ok" => true)

      expect(backend.cursor).to be_nil
    end
  end

  describe "#key" do
    it "translates a combo into a virtual key plus modifiers" do
      sent = nil
      allow(backend).to receive(:run) { |_command, params| sent = params; { "ok" => true } }

      backend.key("ctrl+shift+t")

      expect(sent[:vk]).to eq(0x54)
      expect(sent[:modifiers]).to eq([0x11, 0x10])
      expect(sent[:repeat]).to eq(1)
    end

    it "accepts a combo whose main key is itself a modifier" do
      sent = nil
      allow(backend).to receive(:run) { |_command, params| sent = params; { "ok" => true } }

      backend.key("ctrl+shift")

      expect(sent[:vk]).to eq(0x10)
      expect(sent[:modifiers]).to eq([0x11])
    end

    it "rejects a key it cannot map" do
      expect { backend.key("nonsense") }.to raise_error(ArgumentError, /unknown key/)
    end
  end

  describe "#hold_key" do
    it "presses only the modifiers" do
      sent = nil
      allow(backend).to receive(:run) { |_command, params| sent = params; { "ok" => true } }

      backend.hold_key("shift", duration: 1.5)

      expect(sent[:modifiers]).to eq([0x10])
      expect(sent[:duration]).to eq(1.5)
    end

    it "refuses a combo with no modifier" do
      expect { backend.hold_key("t") }.to raise_error(ArgumentError, /no modifier keys/)
    end
  end

  describe "#diagnostics" do
    before { allow(backend).to receive(:interop_available?).and_return(true) }

    it "flags a capture that landed in session 0" do
      stub_agent("ok" => true, "session_id" => 0, "user" => "leo", "computer" => "BOX",
                 "cursor" => { "x" => 1, "y" => 2 }, "foreground" => "", "screens" => [])

      _lines, problems = backend.diagnostics

      expect(problems.join).to include("session 0")
    end

    it "stays quiet on a healthy interactive session" do
      stub_agent("ok" => true, "session_id" => 1, "user" => "leo", "computer" => "BOX",
                 "cursor" => { "x" => 1, "y" => 2 }, "foreground" => "Notepad",
                 "screens" => [{ "id" => 0, "primary" => true, "x" => 0, "y" => 0,
                                 "width" => 1512, "height" => 949 }])

      lines, problems = backend.diagnostics

      expect(problems).to be_empty
      expect(lines.join).to include("session: 1")
      expect(lines.join).to include("display 0 (main): 1512x949")
    end

    it "reports missing interop instead of failing" do
      allow(backend).to receive(:interop_available?).and_return(false)

      _lines, problems = backend.diagnostics

      expect(problems.join).to include("interop is unavailable")
    end
  end

  describe "capabilities" do
    it "never claims a missing permission, since Windows has no such gate" do
      expect(backend.missing_permissions).to eq([])
      expect(backend.screen_recording_allowed?).to be true
      expect(backend.accessibility_allowed?).to be true
    end

    it "reads trees and window frames through UI Automation" do
      expect(backend.supports_ax_tree?).to be true
      expect(backend.supports_window_capture?).to be true
      expect(backend.supports_window_list?).to be true
    end

    it "leaves process-targeted input to macOS" do
      expect(backend.supports_targeted_input?).to be false
    end
  end
end
