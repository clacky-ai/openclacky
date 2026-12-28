# frozen_string_literal: true

require "spec_helper"
require "json"
require "stringio"
require File.expand_path(
  "../../../lib/clacky/default_extensions/computer-use/skills/computer-use/bin/computer.rb", __dir__
)

# Only the failure paths are covered here: every command that passes its
# checks ends with real mouse/keyboard injection, which a spec must not do.
RSpec.describe ComputerUse::CLI do
  let(:state_dir) { Dir.mktmpdir("clacky-computer-spec") }
  let(:config_path) { File.join(state_dir, "computer.yml") }
  let(:last_state_path) { File.join(state_dir, "last.json") }
  let(:tree_state_path) { File.join(state_dir, "tree.json") }
  let(:png) { File.join(state_dir, "shot.png") }

  before do
    stub_const("ComputerUse::STATE_DIR", state_dir)
    stub_const("ComputerUse::SHOTS_DIR", File.join(state_dir, "shots"))
    stub_const("ComputerUse::LAST_STATE_PATH", last_state_path)
    stub_const("ComputerUse::TREE_STATE_PATH", tree_state_path)
    stub_const("ComputerUse::CONFIG_PATH", config_path)
  end

  after do
    FileUtils.remove_entry(state_dir) if Dir.exist?(state_dir)
  end

  def run(*argv, backend: nil)
    stdout = StringIO.new
    stderr = StringIO.new
    code = described_class.new(argv: argv, stdout: stdout, stderr: stderr, backend: backend).run
    [code, stdout.string, stderr.string]
  end

  def capture_payload(width: 800, height: 600, age: 0.0)
    {
      "image" => [width, height],
      "points" => [width, height],
      "origin" => [0, 0],
      "path" => png,
      "model_path" => png,
      "created_at" => Time.now.to_f - age
    }
  end

  def write_state(path, payload)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(payload))
  end

  def sidecar_path(image)
    image.sub(/\.png\z/i, "") + ".json"
  end

  # A captured image plus the PNG placeholder it points at.
  def given_a_capture(age: 0.0)
    write_state(sidecar_path(png), capture_payload(age: age))
    File.write(png, "")
    png
  end

  describe "shell contract" do
    it "prints usage and fails when no command is given" do
      code, stdout, = run

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stdout).to include("Usage: ruby computer.rb")
      expect(stdout).to include("Exit codes:")
      expect(stdout).to include("5 action not supported")
    end

    it "prints usage and succeeds for --help" do
      code, stdout, = run("--help")

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("Usage: ruby computer.rb")
    end

    it "rejects an unknown command" do
      code, _stdout, stderr = run("wiggle")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include('unknown command "wiggle"')
    end

    it "documents activate and --grid in usage" do
      code, stdout, = run("--help")

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include('activate "AppName"')
      expect(stdout).to include("--grid [STEP]")
    end

    it "documents --original in usage" do
      code, stdout, = run("--help")

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("[--max-width W | --original]")
      expect(stdout).to include("image_max_width: 0")
    end

    it "answers cursor instead of guessing a pointer position" do
      code, stdout, stderr = run("cursor")

      if RUBY_PLATFORM.include?("darwin")
        expect(code).to eq(ComputerUse::EXIT_OK)
        expect(stdout).to include("unknown")
      else
        # Plain Linux has no desktop backend: only macOS and WSL-on-Windows do.
        expect(code).to eq(ComputerUse::EXIT_USAGE)
        expect(stderr).to include("WSL")
      end
    end
  end

  describe "option validation" do
    it "rejects an unknown option instead of ignoring it" do
      code, _stdout, stderr = run("tree", "--foo", "bar", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("unknown option --foo for tree")
      expect(backend).not_to have_received(:ax_tree)
    end

    it "rejects a misspelled option rather than falling back to the default" do
      code, _stdout, stderr = run("tree", "--dept", "1", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("unknown option --dept for tree")
      expect(backend).not_to have_received(:ax_tree)
    end

    it "rejects --pid on tree, which takes no process target" do
      code, _stdout, stderr = run("tree", "--pid", "2229", "--max", "3", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("unknown option --pid for tree")
      expect(backend).not_to have_received(:ax_tree)
    end

    it "rejects an unknown option on a command with no options" do
      code, _stdout, stderr = run("cursor", "--json", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("unknown option --json for cursor")
    end

    it "rejects an unknown option inside a script step" do
      steps_path = File.join(state_dir, "steps.txt")
      File.write(steps_path, "tree --foo bar\n")

      code, _stdout, stderr = run("script", steps_path, backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("unknown option --foo for tree")
      expect(stderr).to include("step 1")
      expect(backend).not_to have_received(:ax_tree)
    end
  end

  describe "kill switch" do
    it "refuses to act when computer.yml sets enabled: false" do
      File.write(config_path, "enabled: false\n")

      code, _stdout, stderr = run("click", "10", "10")

      expect(code).to eq(ComputerUse::EXIT_DISABLED)
      expect(stderr).to include("switched off")
    end

    it "ignores the kill switch for doctor" do
      File.write(config_path, "enabled: false\n")

      code, stdout, = run("doctor")

      expect(code).not_to eq(ComputerUse::EXIT_DISABLED)
      expect(stdout).to include("enabled: no")
    end

    it "stays open when computer.yml is unreadable" do
      File.write(config_path, "::: not yaml :::")

      code, _stdout, stderr = run("click", "10", "10")

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("no screenshot yet")
    end
  end

  describe "capture state" do
    it "asks for a screenshot when nothing was captured yet" do
      code, _stdout, stderr = run("click", "10", "10")

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("no screenshot yet")
    end

    it "refuses a stale last capture" do
      write_state(last_state_path, capture_payload(age: ComputerUse::STATE_TTL_SECONDS + 5))

      code, _stdout, stderr = run("click", "10", "10")

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("old")
    end

    it "refuses an unreadable last capture" do
      File.write(last_state_path, "{ truncated")

      code, _stdout, stderr = run("click", "10", "10")

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("unreadable")
    end

    it "asks for a matching screenshot when --from has no sidecar" do
      code, _stdout, stderr = run("click", "10", "10", "--from", png)

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("no coordinates recorded")
    end

    it "pins an older capture through --from" do
      given_a_capture(age: 9999)

      code, _stdout, stderr = run("click", "5000", "5000", "--from", png)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("outside the image (800x600 px)")
    end

    it "resolves --from through the resample and grid suffixes" do
      given_a_capture

      grid_copy = png.sub(/\.png\z/i, "-1512-grid.png")
      code, _stdout, stderr = run("click", "5000", "5000", "--from", grid_copy)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("outside the image (800x600 px)")
    end

    it "resolves --from through a bare grid suffix" do
      given_a_capture

      grid_copy = png.sub(/\.png\z/i, "-grid.png")
      code, _stdout, stderr = run("click", "5000", "5000", "--from", grid_copy)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("outside the image (800x600 px)")
    end
  end

  describe "argument checks" do
    let!(:capture) { given_a_capture }

    it "rejects an incomplete coordinate pair" do
      code, _stdout, stderr = run("move", "40", "--from", png)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("needs two coordinates")
    end

    it "rejects a non-numeric coordinate" do
      code, _stdout, stderr = run("move", "left", "12", "--from", png)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("is not a number")
    end

    it "rejects an incomplete zoom rectangle" do
      code, _stdout, stderr = run("zoom", "1", "2", "3", "--from", png)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("needs four coordinates")
    end

    it "rejects an unknown mouse button" do
      code, _stdout, stderr = run("click", "10", "10", "--button", "side", "--from", png)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("--button must be")
    end

    it "rejects an out-of-range click count" do
      code, _stdout, stderr = run("click", "10", "10", "--count", "4", "--from", png)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("--count must be 1..3")
    end

    it "rejects a scroll without a delta" do
      code, _stdout, stderr = run("scroll", "10", "10", "--from", png)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("scroll needs --dx and/or --dy")
    end

    it "caps a single scroll" do
      code, _stdout, stderr = run("scroll", "10", "10", "--dy", "6000", "--from", png)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("capped at 5000 px")
    end

    it "rejects empty text" do
      code, _stdout, stderr = run("type")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("type needs text")
    end

    it "rejects an empty key combo" do
      code, _stdout, stderr = run("key")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("key needs a combo")
    end

    it "rejects an out-of-range repeat count" do
      code, _stdout, stderr = run("key", "cmd+s", "--repeat", "0")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("--repeat must be 1..100")
    end

    it "rejects an out-of-range hold duration" do
      code, _stdout, stderr = run("hold", "shift", "--duration", "0.01")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("--duration must be 0.05..")
    end

    it "rejects activate without an application name" do
      code, _stdout, stderr = run("activate")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("activate needs an application name")
    end

    it "rejects an out-of-range activate wait" do
      code, _stdout, stderr = run("activate", "WorkBuddy", "--wait", "99")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("--wait must be 0.1..")
    end

    it "rejects an out-of-range grid step" do
      code, _stdout, stderr = run("screenshot", "--grid", "10")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("--grid must be 25..1000 pixels")
    end

    it "rejects --original together with --max-width" do
      code, _stdout, stderr = run("screenshot", "--original", "--max-width", "800")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("mutually exclusive")
    end

    it "rejects an out-of-range grid step on zoom" do
      code, _stdout, stderr = run("zoom", "10", "10", "20", "20", "--from", png, "--grid", "2000")

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("--grid must be 25..1000 pixels")
    end
  end

  describe "doctor" do
    it "reports the platform, backend and health" do
      code, stdout, stderr = run("doctor")

      expect(stdout).to include("platform: #{RUBY_PLATFORM}")
      expect(stdout).to include("kill switch: absent")

      if RUBY_PLATFORM.include?("darwin")
        expect(stdout).to include("backend: MacOS")
        expect(stdout).to include("screen recording:")
        expect(stdout).to include("accessibility:")
        expect([ComputerUse::EXIT_OK, ComputerUse::EXIT_PERMISSION]).to include(code)
        expect(stderr).to include("permission is missing") if code == ComputerUse::EXIT_PERMISSION
      else
        # Plain Linux has no desktop backend: only macOS and WSL-on-Windows do.
        expect(code).to eq(ComputerUse::EXIT_USAGE)
        expect(stderr).to include("WSL")
      end
    end
  end

  # The element commands are bookkeeping around backend calls, so a double keeps
  # these specs off the real desktop.
  let(:demo_root) do
    {
      role: "AXApplication",
      children: [
        {
          role: "AXWindow", title: "演示", rect: [10, 20, 300, 200],
          children: [
            { role: "AXButton", title: "保存", description: "保存文件", rect: [40, 60, 80, 30] },
            { role: "AXTextField", description: "名称", value: "草稿", rect: [40, 100, 120, 24] }
          ]
        }
      ]
    }
  end

  let(:backend) do
    double("backend").tap do |fake|
      allow(fake).to receive(:supports_ax_tree?).and_return(true)
      allow(fake).to receive(:supports_window_capture?).and_return(true)
      allow(fake).to receive(:supports_window_list?).and_return(true)
      allow(fake).to receive(:supports_targeted_input?).and_return(true)
      allow(fake).to receive(:ax_tree).and_return({ app: "演示", pid: 4242, root: demo_root })
      allow(fake).to receive(:ax_frame).and_return({ rect: [40, 60, 80, 30], role: "AXButton", title: "保存" })
      allow(fake).to receive(:ax_press).and_return({ rect: [40, 60, 80, 30], role: "AXButton", title: "保存" })
      allow(fake).to receive(:ax_set_value)
        .and_return({ rect: [40, 100, 120, 24], role: "AXTextField", title: nil, value: "新标题" })
      allow(fake).to receive(:windows).and_return([])
      allow(fake).to receive(:front_window).and_return(nil)
      allow(fake).to receive(:app_pid).and_return(4242)
    end
  end

  def tree_payload(elements: {}, age: 0.0)
    { "pid" => 4242, "app" => "演示", "created_at" => Time.now.to_f - age, "elements" => elements }
  end

  describe "element tree" do
    it "prints the numbered tree and remembers it for the next command" do
      code, stdout, = run("tree", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("演示 (pid 4242) — 3 elements")
      expect(stdout).to include('2 button "保存" desc="保存文件"')
      expect(stdout).to include('3 textfield value="草稿" desc="名称"')
    end

    it "records path, role, name and frame of every printed element" do
      run("tree", backend: backend)

      saved = JSON.parse(File.read(tree_state_path))
      expect(saved["elements"]["2"])
        .to include("role" => "AXButton", "name" => "保存", "path" => [0, 0], "rect" => [40, 60, 80, 30])
    end

    it "prints the flattened nodes as JSON on --json" do
      code, stdout, = run("tree", "--json", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(JSON.parse(stdout).map { |n| n["role"] }).to eq(%w[AXWindow AXButton AXTextField])
    end

    it "says so when the app exposes nothing" do
      allow(backend).to receive(:ax_tree).and_return({ app: "演示", pid: 4242, root: { role: "AXApplication" } })

      code, stdout, = run("tree", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("no readable elements")
    end

    it "tells a backend without accessibility support to use coordinates" do
      allow(backend).to receive(:supports_ax_tree?).and_return(false)

      code, _stdout, stderr = run("tree", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("no accessibility tree")
    end

    it "asks for a tree before any element command" do
      code, _stdout, stderr = run("press", "--element", "2", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("no element tree yet")
    end

    it "refuses a tree older than its time to live" do
      write_state(tree_state_path, tree_payload(age: ComputerUse::STATE_TTL_SECONDS + 5))

      code, _stdout, stderr = run("press", "--element", "2", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("run tree again")
    end

    it "refuses an id the last tree never printed" do
      run("tree", backend: backend)

      code, _stdout, stderr = run("press", "--element", "99", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("unknown element 99")
    end

    it "presses the element through the path the tree recorded" do
      run("tree", backend: backend)

      expect(backend).to receive(:ax_press)
        .with(hash_including(pid: 4242, path: [0, 0], role: "AXButton", name: "保存"))
        .and_return({ rect: [40, 60, 80, 30], role: "AXButton", title: "保存" })
      code, stdout, = run("press", "--element", "2", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include('pressed element 2 button "保存"')
    end

    it "reports an action the element does not support as its own exit code" do
      run("tree", backend: backend)
      allow(backend).to receive(:ax_press)
        .and_raise(Clacky::Computer::UnsupportedActionError,
                   'AXPress is not supported by button "保存" (AXError -25204) — use `click --element` instead')

      code, _stdout, stderr = run("press", "--element", "2", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_UNSUPPORTED)
      expect(code).not_to eq(ComputerUse::EXIT_PERMISSION)
      expect(stderr).to include("error: AXPress is not supported by button")
    end

    it "still reports a backend that is not ready as a permission failure" do
      run("tree", backend: backend)
      allow(backend).to receive(:ax_press)
        .and_raise(Clacky::Computer::BackendError, "no on-screen window to read — activate the app you want first")

      code, _stdout, stderr = run("press", "--element", "2", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_PERMISSION)
      expect(stderr).to include("no on-screen window")
    end

    it "writes a value without touching the keyboard" do
      run("tree", backend: backend)

      expect(backend).to receive(:ax_set_value)
        .with(hash_including(pid: 4242, path: [0, 1], role: "AXTextField", text: "新标题"))
        .and_return({ rect: [40, 100, 120, 24], role: "AXTextField", title: nil, value: "新标题" })
      code, stdout, = run("setvalue", "--element", "3", "新标题", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("set value on element 3")
      expect(stdout).to include('-> "新标题"')
    end

    it "warns when the field reads back differently than what was sent" do
      run("tree", backend: backend)
      allow(backend).to receive(:ax_set_value)
        .and_return({ rect: [40, 100, 120, 24], role: "AXTextField", title: nil, value: "别的" })

      code, _stdout, stderr = run("setvalue", "--element", "3", "新标题", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stderr).to include('warning: the field now reads "别的"')
    end

    it "clicks the centre of an element" do
      run("tree", backend: backend)

      expect(backend).to receive(:click).with(80.0, 75.0, button: "left", count: 1, modifiers: [])
      code, stdout, = run("click", "--element", "2", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include('click left x1 at element 2 button "保存"')
    end

    it "rejects a click that passes both coordinates and an element" do
      code, _stdout, stderr = run("click", "10", "10", "--element", "2", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("either X Y or --element N")
    end

    it "reports a vanished element as a stale tree" do
      run("tree", backend: backend)
      allow(backend).to receive(:ax_press).and_raise(Clacky::Computer::StaleElementError, "the element is gone")

      code, _stdout, stderr = run("press", "--element", "2", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("the element is gone")
    end
  end

  describe "window framing" do
    let(:window) do
      { number: 7, owner: "演示", name: "演示", pid: 4242, x: 10, y: 20, width: 300, height: 200 }
    end

    before do
      allow(backend).to receive(:capture) do |opts|
        Clacky::Computer::Geometry::Capture.new(
          origin_x: 10, origin_y: 20, points_width: 300, points_height: 200,
          path: opts[:path], model_path: opts[:path], image_width: 300, image_height: 200
        )
      end
    end

    it "captures the front window and prints which one it framed" do
      allow(backend).to receive(:front_window).and_return(window)

      code, stdout, = run("screenshot", "--out", png, backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("window 演示 #7 (10,20 300x200)")
      expect(stdout).to include("image 300x200")
      expect(backend).to have_received(:capture).with(hash_including(window: hash_including(number: 7)))
    end

    it "takes the whole display on --whole" do
      allow(backend).to receive(:front_window).and_return(window)

      code, stdout, = run("screenshot", "--whole", "--out", png, backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).not_to include("window ")
      expect(stdout).to include("image 300x200")
      expect(backend).to have_received(:capture).with(hash_including(window: nil))
    end

    it "refuses an --app that has no on-screen window" do
      code, _stdout, stderr = run("screenshot", "--app", "Ghost", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include('no on-screen window for "Ghost"')
    end
  end

  describe "windows and wait" do
    it "lists every window with its owner, pid and frame" do
      allow(backend).to receive(:windows).and_return([
        { number: 130917, owner: "Google Chrome", name: "演示", pid: 85887,
          x: 0, y: 155, width: 1512, height: 827 }
      ])

      code, stdout, = run("windows", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("#130917")
      expect(stdout).to include("Google Chrome")
      expect(stdout).to include("pid=85887")
      expect(stdout).to include("0,155 1512x827")
    end

    it "says when nothing is on screen" do
      code, stdout, = run("windows", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("no on-screen windows")
    end

    it "prints the window list as JSON on --json" do
      allow(backend).to receive(:windows).and_return([{ number: 7, owner: "演示", pid: 4242,
                                                        x: 0, y: 0, width: 10, height: 10 }])

      code, stdout, = run("windows", "--json", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(JSON.parse(stdout).first).to include("owner" => "演示")
    end

    it "waits the asked number of seconds" do
      code, stdout, = run("wait", "0.05")

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("waited 0.05s")
    end

    it "rejects a wait that is too short or not a number" do
      code, _stdout, stderr = run("wait", "0.01")
      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("wait must be 0.05..30 seconds")

      code, _stdout, stderr = run("wait", "soon")
      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("is not a number")

      code, _stdout, stderr = run("wait")
      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("wait needs a duration")
    end
  end

  describe "targeted input" do
    it "delivers typing to the pid instead of the focused app" do
      expect(backend).to receive(:type).with("hi", pid: 4242)

      code, stdout, = run("type", "hi", "--pid", "4242", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("typed 2 characters into pid 4242")
    end

    it "resolves --app to the pid of that application" do
      allow(backend).to receive(:key)
      expect(backend).to receive(:key).with("cmd+s", repeat: 1, pid: 4242)

      code, stdout, = run("key", "cmd+s", "--app", "演示", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(stdout).to include("pressed cmd+s x1 in pid 4242")
    end

    it "rejects a pid that is not a number" do
      code, _stdout, stderr = run("type", "hi", "--pid", "abc", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("--pid must be a positive integer")
    end

    it "rejects --pid together with --app" do
      code, _stdout, stderr = run("type", "hi", "--pid", "42", "--app", "演示", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("--pid and --app are mutually exclusive")
    end

    it "rejects --pid on a backend that cannot target a process" do
      allow(backend).to receive(:supports_targeted_input?).and_return(false)

      code, _stdout, stderr = run("type", "hi", "--pid", "4242", backend: backend)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("macOS only")
    end
  end

  describe "script" do
    let(:steps_path) { File.join(state_dir, "steps.txt") }
    let(:script_cli) { described_class.new(argv: [], stdout: StringIO.new, stderr: StringIO.new) }

    it "splits commands, skipping comments and blank lines" do
      steps = script_cli.parse_script("# 先点再等\n\nwait 0.1\nclick 10 10 --mods 'cmd,shift'\n")

      expect(steps).to eq([["wait", "0.1"], ["click", "10", "10", "--mods", "cmd,shift"]])
    end

    it "refuses a script inside a script" do
      expect { script_cli.parse_script("script other.txt\n") }
        .to raise_error(ComputerUse::UsageError, /cannot be used inside a script/)
    end

    it "names the line with an unbalanced quote" do
      expect { script_cli.parse_script("wait 0.1\ntype \"hi\n") }
        .to raise_error(ComputerUse::UsageError, /script line 2/)
    end

    it "runs every step in one process against the same backend" do
      File.write(steps_path, "tree\npress --element 2\n")

      code, stdout, = run("script", steps_path, backend: backend)

      expect(code).to eq(ComputerUse::EXIT_OK)
      expect(backend).to have_received(:ax_tree).once
      expect(backend).to have_received(:ax_press).once
      expect(stdout).to include("演示 (pid 4242) — 3 elements")
      expect(stdout).to include('pressed element 2 button "保存"')
    end

    it "stops at the first failing step and says which one it was" do
      run("tree", backend: backend)
      File.write(steps_path, "press --element 99\npress --element 2\n")
      allow(backend).to receive(:ax_press)

      code, _stdout, stderr = run("script", steps_path, backend: backend)

      expect(code).to eq(ComputerUse::EXIT_STATE)
      expect(stderr).to include("error: step 1 (press --element 99) failed with exit #{ComputerUse::EXIT_STATE}")
      expect(backend).not_to have_received(:ax_press)
    end

    it "rejects a script with no commands" do
      File.write(steps_path, "# nothing to do\n")

      code, _stdout, stderr = run("script", steps_path)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("the script has no commands")
    end

    it "caps the number of commands in one script" do
      File.write(steps_path, "wait 0.05\n" * (ComputerUse::MAX_SCRIPT_STEPS + 1))

      code, _stdout, stderr = run("script", steps_path)

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("at most #{ComputerUse::MAX_SCRIPT_STEPS} commands")
    end

    it "reports an unreadable script file" do
      code, _stdout, stderr = run("script", File.join(state_dir, "missing.txt"))

      expect(code).to eq(ComputerUse::EXIT_USAGE)
      expect(stderr).to include("cannot read script")
    end
  end
end
