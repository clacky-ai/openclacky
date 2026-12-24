---
name: computer-use
name_zh: 电脑操控
description_zh: 操控桌面上的原生应用、弹窗、菜单栏和文件选择器，处理终端和浏览器够不着的操作，支持 macOS 和 WSL 下的 Windows。
description: Drive the desktop — macOS, or the Windows desktop through WSL — when a task needs a native app, dialog, menu bar, file picker or anything the terminal and browser tools cannot reach. Prefer the accessibility tree, then click and type by coordinates read from a screenshot.
---

# Computer Use (macOS and Windows)

GUI control goes through the script bundled with this skill. The `computer-use` extension is
off by default, so if you are reading this the user has switched it on.

There are two ways in, and the cheap one comes first:

1. **The element tree** (`tree`) — the app's own accessibility tree as a numbered list. Costs
   a couple of hundred tokens instead of an image, and `press` / `setvalue` / `click --element`
   act on an id, so there are no coordinates to misread.
2. **Coordinates from a screenshot** — for apps that expose no tree (games, canvases, remote
   desktops) or controls the tree does not show.

## Platform support

| Host | Backend | Needs |
|---|---|---|
| macOS | CoreGraphics + Quartz events | Screen Recording and Accessibility grants |
| Windows | PowerShell agent launched from inside WSL | WSL running in an interactive desktop session |

On Windows the script only works from a WSL shell on the same machine: it reaches the
Windows desktop through WSL interop, which inherits the logged-on user's session. Run
from a service, an SSH session or anything on session 0 and `doctor` will say so —
screenshots come back black and input goes nowhere. This does not work on plain Linux
without Windows, and there is no macOS-side fallback for it.

The element tree (UI Automation on Windows), window framing and `windows` work on both
platforms. `--pid` / `--app` targeted input and `--menubar` stay macOS only: Windows apps keep
their menu bar inside the window, where `tree` lists it as ordinary menu items. Windows windows
composed by the GPU (terminals, browsers, WebView2) cannot be grabbed off-screen; the script
falls back to a screen grab, so keep the window in front with `activate` before capturing it.

Everything below is the same on both platforms. Key combos keep the macOS spelling
(`cmd`, `shift`), so `cmd` means the Windows key on Windows — `cmd+a` there opens the Start
menu and steals focus from whatever you were typing into. Use `ctrl+a`, `ctrl+c`, `ctrl+v` on
Windows.

## When to use it

- Native apps, dialogs, menu bars, installers, file pickers, System Settings.
- Anything on screen that `terminal` cannot reach and `browser` cannot automate.
- For web automation prefer the `browser` tool while it works. If it fails because remote
  debugging is unavailable, fall back here immediately — do not open `chrome://inspect` or run
  the browser-setup skill unless the user asks for it.

## Workflow

1. Bring the target app forward if another window may cover it:

   ```bash
   ruby <skill_dir>/bin/computer.rb activate "WorkBuddy"
   ```

   It needs no extra permission on either platform. If the name does not match (localized
   app names differ), it prints what is actually frontmost — take a screenshot
   to see the real window order instead of guessing. `wait 0.5` afterwards if the window is
   still animating in.

2. Read the element tree:

   ```bash
   ruby <skill_dir>/bin/computer.rb tree
   ```

   It prints `App (pid N) — M elements` followed by one line per control:

   ```
   1 window "计算器" (306,456 230x408)
     2 scrollarea desc="编辑字段" (316,542 210x42)
       3 statictext value="‎17" (495,545 32x36)
     5 button desc="清除" (370,589 48x48)
     9 button desc="8" (370,643 48x48)
   ```

   Act on those ids:

   ```bash
   ruby <skill_dir>/bin/computer.rb press --element 9        # button, checkbox, radio, cell
   ruby <skill_dir>/bin/computer.rb setvalue --element 7 "新标题"  # text fields, bypasses the IME
   ruby <skill_dir>/bin/computer.rb click --element 9        # replaces press when AXPress is refused
   ```

   - Ids stay valid for 120 seconds and restart from 1 on every `tree`; re-run `tree` after
     anything that changes the layout. Each id is re-checked (role, label, nearest frame)
     before it is used, so a shifted sibling does not silently click the wrong control — if the
     control is really gone you get exit code 3 and the message to run `tree` again.
   - `press` activates the control in place: no pointer movement, no focus theft.
   - `setvalue` writes the value directly, which is what makes Chinese and other IME-backed
     fields work; it prints what the field reads back, and warns when that differs from what
     was sent.
   - `click --element` clicks the centre of the element's frame — use it when `press` says
     AXPress is unsupported.
   - `--app NAME` reads another app's tree, `--window` limits it to the main window, `--max N`
     / `--depth N` cap the output on huge trees, `--actions` lists what each element supports,
     `--json` prints the nodes for machine use.

3. Screenshot only what the tree cannot answer:

   ```bash
   ruby <skill_dir>/bin/computer.rb screenshot --grid
   ```

   It frames the front window of the frontmost app by default, which is both smaller and
   sharper than a display capture; it prints `window <owner> #<id> (x,y WxH)` and then
   `image WxH scale S origin (x,y)`, and writes a sidecar `.json` next to the PNG. Use
   `--whole` (or `--display N`) for the whole screen and `--app NAME` for a specific app's
   window.

   The grid image is the one to read: its magenta lines and pixel labels give exact
   coordinates, so prefer it over writing your own crop or PIL overlay scripts. `--grid 100`
   sets a denser step; the default is 200.

   Chrome note: the tab strip and toolbar are published as sibling windows, so a window
   capture of Chrome starts below the toolbar. Read those with `tree` or take `--whole`.

4. Read that PNG with the `read` tool — it is attached to the conversation as an
   image. Need to read small text, or click inside a region? Crop and upscale it
   first, with `--grid`:

   ```bash
   ruby <skill_dir>/bin/computer.rb zoom 400,300,900,600 --grid --out /tmp/clacky-shot-2.png
   ```

   Always pass `--grid`: its labels are in the zoomed image's own pixel space,
   ready to feed straight into `click`, so you never convert coordinates
   yourself. Hand-converting a downscaled image is the usual source of
   misclicks — do not do it. `zoom` also pads the region it captures, so the
   `origin (x,y)` it prints is not the region you asked for; the grid labels are
   what to trust, not the origin.

   Note: the read tool downscales every image to 800px wide by default. That is
   fine for `--grid` captures; pass `image_max_width: 0` only when reading a
   `screenshot --original` capture, since re-downscaling would defeat it.

5. Act, always passing the image you are looking at:

   ```bash
   ruby <skill_dir>/bin/computer.rb click 812 430 --from /tmp/clacky-shot-1.png
   ruby <skill_dir>/bin/computer.rb type "hello world"
   ruby <skill_dir>/bin/computer.rb key "cmd+s"
   ```

   `--from` accepts the grid copy too (`shot-1-grid.png`); it resolves back to
   the capture's sidecar automatically.

   `type` and `key` go to whatever holds the focus, and the script cannot tell
   where that is — a `key` aimed at a field that never got focus lands on another
   panel and fails silently. Screenshot to confirm the focus is where you mean
   it, and `click` the field once before typing or sending. If a field ignores
   `type` altogether (common with IME-backed native inputs), use `setvalue` on the
   tree id, or paste — `pbcopy` on macOS, `clip` on Windows — then `key "cmd+v"`.

   To aim at one process without bringing it to the front, add `--pid N` or
   `--app NAME` to `type` / `key`. Chromium-based apps (Chrome, Electron) ignore
   events posted to a pid, so drop the flag for those.

6. Batch a gesture into one call so a click-wait-type-screenshot run costs one
   round-trip instead of five:

   ```bash
   ruby <skill_dir>/bin/computer.rb script - <<'EOF'
   press --element 9
   wait 0.3
   setvalue --element 3 "8+9"
   press --element 23
   tree
   EOF
   ```

   One command per line, `#` starts a comment, quoting follows shell rules. Steps share one
   process and one backend, stop at the first failure and report `error: step N (...) failed
   with exit X`. `script` cannot be nested.

7. Verify the result with `tree` or a screenshot — do not assume the click landed.

## Reading the tree output

- Role names drop the `AX` prefix and are lowercased: `button`, `textfield`, `statictext`.
- `"…"` after the role is the title; `desc=` is the accessibility description (native icon
  buttons such as Calculator's keys are labelled only that way); `value=` is the current
  content; `hint=` is the placeholder.
- `(x,y WxH)` is the frame in screen points — what `click --element` clicks.
- `focused` and `disabled` appear only when true; `{AXPress,AXConfirm}` only with `--actions`.
- Long labels are cut at 60 characters with `…`.

## Menus

Menu bar items report a 0x0 frame until the menu is actually open, so `tree` skips the menu
bar by default. To drive a menu: `tree --menubar` to find the top-level item, `press
--element N` to open it, then `tree` again (no flag) to read the open menu and press the item.
Menus drawn by the app itself — not the system menu bar — just show up in the normal tree.

## Apps that expose nothing

Chromium and Electron keep their accessibility tree switched off until a client asks for it.
The script asks when the first read comes back empty and retries for about a second, but an
app with no on-screen window (minimized, or on another Space) still reads 0 elements. When
`tree` prints `no readable elements`, stop retrying and drive the app with screenshots.

The same goes for anything that draws its own UI — games, canvases, remote desktops: no tree,
use coordinates.

## Locating elements without the tree

Follow this order and do not invent your own image-processing pipeline (no PIL scripts, no
pixel counting):

1. Plain screenshot for overall layout.
2. `--grid` when you need to click something and coordinates are not obvious.
3. `zoom` on a region to read small text, `zoom --grid` when it must be clicked.
4. `screenshot --original` (read with `image_max_width: 0`) when small detail
   is needed across many regions at once and zooming one by one costs more
   rounds — full resolution costs many more tokens, so prefer zoom first.
5. Only then click, using the coordinates read off the image you last looked at.

## Coordinates

- `X Y` are pixels **of the image you last looked at**, origin at its top-left corner.
- Always pass `--from <that png>`. Without it the script falls back to the most recent
  screenshot if it is under 120 seconds old; otherwise it fails and you must screenshot again.
- Never carry coordinates over from an older screenshot — the window may have moved.
- `windows` lists what is on screen right now (`#id owner pid= x,y WxH`), which is the quick
  way to check an app really has a visible window before reading it.

## Commands

| Command | Notes |
|---|---|
| `screenshot [--out PATH] [--app NAME] [--whole] [--display N] [--max-width W] [--grid [STEP]]` | front window by default; prints size, scale and origin |
| `zoom x1,y1,x2,y2 [--out PATH] [--grid [STEP]]` | crop + upscale for reading small text |
| `tree [--app NAME] [--window] [--depth N] [--max N] [--actions] [--json]` | numbered element list, remembered for 120s |
| `press --element N` | activates a control in place |
| `setvalue --element N "text"` | writes a field's value directly, no IME involved |
| `click --element N [--button ...] [--count N] [--mods ...]` | clicks the centre of an element |
| `click X Y [--from IMG] [--button left/right/middle] [--count 1-3] [--mods cmd,shift]` | |
| `move X Y [--from IMG]` | |
| `drag X1 Y1 X2 Y2 [--from IMG]` | |
| `scroll X Y --dx N --dy N [--from IMG]` | |
| `type "text" [--pid N \| --app NAME]` | types into the focused field, or into one process |
| `key "cmd+shift+t" [--repeat N] [--pid N \| --app NAME]` | |
| `hold "shift" --duration 1.5` | holds modifiers while other actions run |
| `cursor` | the pointer position: Windows reads it, macOS reports `unknown` |
| `activate "AppName" [--wait SECONDS]` | brings an app to the front, no automation grant needed; takes a name `windows` lists or the app's own localized name, an app id, or an executable path — stopped apps are started too; a name matching several apps lists the candidates instead of guessing |
| `windows [--app NAME] [--json]` | on-screen windows with owner, pid and frame |
| `wait SECONDS` | 0.05..30, for animations and slow dialogs |
| `script FILE\|-` | run up to 100 commands in one process, stop on first failure |
| `doctor` | platform, backend and permission self-check |

## Safety

- Ask the user before changing system, browser or application settings, and before anything
  destructive (deleting files, sending messages, installing software).
- Exit codes: `0` ok · `2` permission missing or backend unusable · `3` screenshot or element
  tree state missing, stale, or the element is gone · `4` disabled by `~/.clacky/computer.yml` ·
  `5` the element does not support the action asked of it.
- On a permission error, relay the System Settings → Privacy & Security grant it asks for and
  wait for the user. Do not retry in a loop.
- On exit `5`, the element exists but cannot do that: fall back to `click --element` (then type
  or press keys) or click by coordinates. Do not ask the user for permissions and do not repeat
  the same command.
