<#
  Windows-side executor for the computer-use extension.

  The Ruby backend (running inside WSL) launches this through interop, so the
  process inherits whatever desktop session launched WSL — which is what makes
  screen capture and input injection land on the real desktop instead of the
  invisible session 0.

  Every invocation is a fresh process, so a whole operation (capture, downscale,
  grid overlay, input injection) happens in one call to keep latency down.

  A single JSON object always goes to stdout, including on failure, so the
  caller never has to parse PowerShell formatting. Coordinates are physical
  pixels of the virtual desktop, which is the space SetCursorPos uses.
#>
param(
  [Parameter(Mandatory = $true)][string]$Command,
  [string]$ParamsB64 = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

function Write-Json($object) {
  [Console]::Out.Write(($object | ConvertTo-Json -Compress -Depth 64))
}

# Arguments arrive base64-encoded because the caller passes JSON (full of quotes,
# and possibly carrying CJK text) across a Windows command line.
$Params = if ($ParamsB64) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($ParamsB64)) } else { '{}' }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

$nativeSource = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;

public static class CuNative
{
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, int dwData, UIntPtr dwExtraInfo);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

    // AppActivate wants a pid, and the focus fallback in `activate` needs one
    // for a window it only knows by handle.
    public static uint WindowPid(IntPtr hWnd)
    {
        uint pid;
        GetWindowThreadProcessId(hWnd, out pid);
        return pid;
    }
}

public struct CuRect { public int Left; public int Top; public int Right; public int Bottom; }

public class CuWindowInfo
{
    public long Hwnd;
    public uint Pid;
    public string Title;
    public int X;
    public int Y;
    public int Width;
    public int Height;
    public bool Foreground;
}

public static class CuWindows
{
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hWnd, out CuRect r);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int max);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr hWnd, int idx);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hwnd, int attr, out int val, int size);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);

    const int GWL_EXSTYLE = -20;
    const int WS_EX_TOOLWINDOW = 0x80;
    const int DWMWA_CLOAKED = 14;
    const int MIN_SIDE = 50;

    // EnumWindows walks top-level windows in z-order (topmost first), which is
    // the order the caller expects from `windows` and `front_window`.
    public static List<CuWindowInfo> List()
    {
        var result = new List<CuWindowInfo>();
        IntPtr foreground = GetForegroundWindow();
        EnumWindows(delegate(IntPtr h, IntPtr l)
        {
            if (!IsWindowVisible(h) || IsIconic(h)) return true;
            if ((GetWindowLong(h, GWL_EXSTYLE) & WS_EX_TOOLWINDOW) != 0) return true;
            int cloaked = 0;
            try { DwmGetWindowAttribute(h, DWMWA_CLOAKED, out cloaked, 4); } catch { cloaked = 0; }
            if (cloaked != 0) return true;
            StringBuilder sb = new StringBuilder(512);
            if (GetWindowText(h, sb, 512) == 0) return true;
            CuRect r;
            if (!GetWindowRect(h, out r)) return true;
            int w = r.Right - r.Left;
            int ht = r.Bottom - r.Top;
            if (w < MIN_SIDE || ht < MIN_SIDE) return true;
            uint pid;
            GetWindowThreadProcessId(h, out pid);
            CuWindowInfo info = new CuWindowInfo();
            info.Hwnd = h.ToInt64();
            info.Pid = pid;
            info.Title = sb.ToString();
            info.X = r.Left;
            info.Y = r.Top;
            info.Width = w;
            info.Height = ht;
            info.Foreground = (h == foreground);
            result.Add(info);
            return true;
        }, IntPtr.Zero);
        return result;
    }

    public static bool TryGetRect(long hwnd, out int x, out int y, out int width, out int height)
    {
        CuRect r;
        if (!GetWindowRect(new IntPtr(hwnd), out r)) { x = y = width = height = 0; return false; }
        x = r.Left; y = r.Top; width = r.Right - r.Left; height = r.Bottom - r.Top;
        return width > 0 && height > 0;
    }

    // PrintWindow asks the window to paint itself, so it also works while the
    // window is covered. GPU-composited windows (Chromium, WebView2, Windows
    // Terminal) refuse it or paint nothing, which HasVisiblePixels detects.
    public static bool TryPrintWindow(long hwnd, Bitmap target)
    {
        using (Graphics g = Graphics.FromImage(target))
        {
            IntPtr hdc = g.GetHdc();
            try { return PrintWindow(new IntPtr(hwnd), hdc, 2); }
            finally { g.ReleaseHdc(hdc); }
        }
    }

    public static bool HasVisiblePixels(Bitmap bmp)
    {
        BitmapData data = bmp.LockBits(new Rectangle(0, 0, bmp.Width, bmp.Height),
                                       ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            int stride = data.Stride;
            byte[] row = new byte[stride];
            for (int y = 0; y < data.Height; y += 7)
            {
                Marshal.Copy(IntPtr.Add(data.Scan0, y * stride), row, 0, stride);
                for (int x = 3; x < stride; x += 4)
                {
                    if (row[x] != 0) return true;
                }
            }
            return false;
        }
        finally { bmp.UnlockBits(data); }
    }
}

public static class CuSend
{
    const uint INPUT_KEYBOARD = 1;
    const uint KEYEVENTF_KEYUP = 0x0002;
    const uint KEYEVENTF_UNICODE = 0x0004;

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    // Explicit layout so both members share offset 0, exactly like the C union.
    [StructLayout(LayoutKind.Explicit)]
    public struct INPUTUNION
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT
    {
        public uint type;
        public INPUTUNION u;
    }

    [DllImport("user32.dll", SetLastError = true)]
    static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    static INPUT Keyboard(ushort vk, ushort scan, uint flags)
    {
        INPUT item = new INPUT();
        item.type = INPUT_KEYBOARD;
        item.u.ki.wVk = vk;
        item.u.ki.wScan = scan;
        item.u.ki.dwFlags = flags;
        return item;
    }

    // KEYEVENTF_UNICODE carries the character in wScan with a zero wVk, which is
    // the only way to type anything outside the CP1252 range (CJK, emoji).
    public static void Unicode(string text)
    {
        foreach (char c in text)
        {
            INPUT[] batch = new INPUT[]
            {
                Keyboard(0, (ushort)c, KEYEVENTF_UNICODE),
                Keyboard(0, (ushort)c, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP)
            };
            SendInput(2, batch, Marshal.SizeOf(typeof(INPUT)));
        }
    }

    public static void KeyEvent(uint vk, bool up)
    {
        INPUT[] batch = new INPUT[1];
        batch[0] = Keyboard((ushort)vk, 0, up ? KEYEVENTF_KEYUP : 0);
        SendInput(1, batch, Marshal.SizeOf(typeof(INPUT)));
    }
}
'@

# Compiling the P/Invoke wrapper costs 1-2s, which would dominate every call.
# Cache the assembly under a content hash so a changed script recompiles and an
# unchanged one just loads (the hash is in the file name to avoid stale reads).
$cacheDir = Join-Path $env:TEMP 'clacky-computer'
$hashBytes = [Security.Cryptography.SHA1]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($nativeSource))
$hash = ([BitConverter]::ToString($hashBytes) -replace '-', '').Substring(0, 12)
$assemblyPath = Join-Path $cacheDir "CuNative-$hash.dll"

$nativeLoaded = $false
if (Test-Path $assemblyPath) {
  try {
    Add-Type -Path $assemblyPath
    $nativeLoaded = $true
  }
  catch { $nativeLoaded = $false }
}
if (-not $nativeLoaded) {
  if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }
  try {
    Add-Type -TypeDefinition $nativeSource -OutputAssembly $assemblyPath -ReferencedAssemblies System.Drawing -ErrorAction Stop
    Add-Type -Path $assemblyPath
  }
  catch {
    Add-Type -TypeDefinition $nativeSource -ReferencedAssemblies System.Drawing
  }
}

# Before anything reads screen metrics: a scaled display otherwise reports its
# logical size and every coordinate drifts by the scale factor.
[void][CuNative]::SetProcessDPIAware()

$script:P = $Params | ConvertFrom-Json

$MOUSE = @{
  left   = @{ down = 0x0002; up = 0x0004 }
  right  = @{ down = 0x0008; up = 0x0010 }
  middle = @{ down = 0x0020; up = 0x0040 }
}
$WHEEL = 0x0800
$HWHEEL = 0x1000

function Get-DesktopScreens {
  $index = 0
  @([System.Windows.Forms.Screen]::AllScreens | ForEach-Object {
    $item = [ordered]@{
      id      = $index
      primary = [bool]$_.Primary
      name    = $_.DeviceName
      x       = $_.Bounds.X
      y       = $_.Bounds.Y
      width   = $_.Bounds.Width
      height  = $_.Bounds.Height
    }
    $index++
    $item
  })
}

function Invoke-Capture {
  if ($null -ne $P.hwnd) {
    $rectX = 0; $rectY = 0; $rectW = 0; $rectH = 0
    if (-not [CuWindows]::TryGetRect([long]$P.hwnd, [ref]$rectX, [ref]$rectY, [ref]$rectW, [ref]$rectH)) {
      throw "the window has no on-screen frame"
    }
    $left = $rectX; $top = $rectY; $width = $rectW; $height = $rectH
    $bitmap = New-Object System.Drawing.Bitmap($width, $height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $printed = $false
    try {
      if ([CuWindows]::TryPrintWindow([long]$P.hwnd, $bitmap)) {
        $printed = [CuWindows]::HasVisiblePixels($bitmap)
      }
    }
    catch { $printed = $false }
    if (-not $printed) {
      # GPU-composited windows (Chromium, WebView2, Windows Terminal) refuse
      # PrintWindow, so grab the same rect off the screen instead — which means
      # the window has to be visible for that to work.
      $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
      try {
        $graphics.CopyFromScreen($left, $top, 0, 0, $bitmap.Size)
      }
      catch {
        $graphics.Dispose()
        $bitmap.Dispose()
        throw "cannot capture the window from the screen (it may be off-screen): $($_.Exception.Message)"
      }
      $graphics.Dispose()
    }
  }
  else {
    if ($null -ne $P.x) {
      $left = [int]$P.x; $top = [int]$P.y
      $width = [int]$P.width; $height = [int]$P.height
    }
    else {
      $virtual = [System.Windows.Forms.SystemInformation]::VirtualScreen
      $left = $virtual.X; $top = $virtual.Y
      $width = $virtual.Width; $height = $virtual.Height
    }

    $bitmap = New-Object System.Drawing.Bitmap($width, $height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.CopyFromScreen($left, $top, 0, 0, $bitmap.Size)
    $graphics.Dispose()
  }
  $bitmap.Save($P.path, [System.Drawing.Imaging.ImageFormat]::Png)

  $modelPath = $P.path
  $modelWidth = $bitmap.Width
  $modelHeight = $bitmap.Height
  $maxWidth = if ($null -eq $P.max_width) { 0 } else { [int]$P.max_width }

  if ($maxWidth -gt 0 -and $bitmap.Width -gt $maxWidth) {
    $ratio = $maxWidth / $bitmap.Width
    $resizedWidth = $maxWidth
    $resizedHeight = [Math]::Max([Math]::Round($bitmap.Height * $ratio), 1)
    $resized = New-Object System.Drawing.Bitmap($resizedWidth, $resizedHeight)
    $resizeGraphics = [System.Drawing.Graphics]::FromImage($resized)
    $resizeGraphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $resizeGraphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $resizeGraphics.DrawImage($bitmap, 0, 0, $resizedWidth, $resizedHeight)
    $resizeGraphics.Dispose()
    $modelPath = [IO.Path]::ChangeExtension($P.path, $null).TrimEnd('.') + "-$maxWidth.png"
    $resized.Save($modelPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $modelWidth = $resizedWidth
    $modelHeight = $resizedHeight
    $resized.Dispose()
  }
  $bitmap.Dispose()

  $gridStep = if ($null -eq $P.grid_step) { 0 } else { [int]$P.grid_step }
  if ($gridStep -ge 25) {
    $gridPath = [IO.Path]::ChangeExtension($modelPath, $null).TrimEnd('.') + "-grid.png"
    $source = [System.Drawing.Image]::FromFile($modelPath)
    $canvas = New-Object System.Drawing.Bitmap($source.Width, $source.Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $canvasGraphics = [System.Drawing.Graphics]::FromImage($canvas)
    $canvasGraphics.DrawImage($source, 0, 0, $source.Width, $source.Height)
    $source.Dispose()

    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(217, 255, 0, 255), 1)
    $font = New-Object System.Drawing.Font('Arial', 12)
    $labelBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
    $labelOutline = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::Black)

    for ($x = $gridStep; $x -lt $canvas.Width; $x += $gridStep) {
      $canvasGraphics.DrawLine($pen, $x, 0, $x, $canvas.Height)
      # Outline pass first: labels stay readable over both light and dark pixels.
      $canvasGraphics.DrawString("$x", $font, $labelOutline, ($x + 3), 1)
      $canvasGraphics.DrawString("$x", $font, $labelBrush, ($x + 2), 0)
    }
    for ($y = $gridStep; $y -lt $canvas.Height; $y += $gridStep) {
      $canvasGraphics.DrawLine($pen, 0, $y, $canvas.Width, $y)
      $canvasGraphics.DrawString("$y", $font, $labelOutline, 3, ($y + 1))
      $canvasGraphics.DrawString("$y", $font, $labelBrush, 2, $y)
    }

    $canvasGraphics.Dispose()
    $canvas.Save($gridPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $canvas.Dispose()
    $pen.Dispose(); $font.Dispose(); $labelBrush.Dispose(); $labelOutline.Dispose()
    $modelPath = $gridPath
  }

  Write-Json ([ordered]@{
    ok            = $true
    path          = $P.path
    model_path    = $modelPath
    image_width   = $modelWidth
    image_height  = $modelHeight
    origin_x      = $left
    origin_y      = $top
    points_width  = $width
    points_height = $height
  })
}

function Invoke-Move {
  [void][CuNative]::SetCursorPos([int]$P.x, [int]$P.y)
}

function Invoke-Click {
  $spec = $MOUSE[$P.button]
  $modifiers = @($P.modifiers)
  [void][CuNative]::SetCursorPos([int]$P.x, [int]$P.y)
  Start-Sleep -Milliseconds 30
  $count = if ($null -eq $P.count) { 1 } else { [int]$P.count }
  foreach ($modifier in $modifiers) { [CuSend]::KeyEvent([uint32]$modifier, $false) }
  for ($i = 0; $i -lt $count; $i++) {
    [CuNative]::mouse_event($spec.down, 0, 0, 0, [UIntPtr]::Zero)
    [CuNative]::mouse_event($spec.up, 0, 0, 0, [UIntPtr]::Zero)
    if ($i -lt $count - 1) { Start-Sleep -Milliseconds 60 }
  }
  [array]::Reverse($modifiers)
  foreach ($modifier in $modifiers) { [CuSend]::KeyEvent([uint32]$modifier, $true) }
}

function Invoke-Drag {
  $spec = if ($P.button -and $MOUSE[$P.button]) { $MOUSE[$P.button] } else { $MOUSE['left'] }
  $fromX = [int]$P.from_x; $fromY = [int]$P.from_y
  $toX = [int]$P.to_x; $toY = [int]$P.to_y
  [void][CuNative]::SetCursorPos($fromX, $fromY)
  Start-Sleep -Milliseconds 60
  [CuNative]::mouse_event($spec.down, 0, 0, 0, [UIntPtr]::Zero)
  $steps = 12
  for ($i = 1; $i -le $steps; $i++) {
    $t = $i / $steps
    $stepX = [int]($fromX + ($toX - $fromX) * $t)
    $stepY = [int]($fromY + ($toY - $fromY) * $t)
    [void][CuNative]::SetCursorPos($stepX, $stepY)
    Start-Sleep -Milliseconds 15
  }
  [void][CuNative]::SetCursorPos($toX, $toY)
  Start-Sleep -Milliseconds 40
  [CuNative]::mouse_event($spec.up, 0, 0, 0, [UIntPtr]::Zero)
}

function Invoke-Scroll {
  [void][CuNative]::SetCursorPos([int]$P.x, [int]$P.y)
  Start-Sleep -Milliseconds 30
  # One wheel notch is 120 units; the caller speaks in pixels, so convert.
  $vertical = [int][Math]::Round([double]$P.dy / 100.0 * 120)
  $horizontal = [int][Math]::Round([double]$P.dx / 100.0 * 120)
  if ($vertical -ne 0) { [CuNative]::mouse_event($WHEEL, 0, 0, $vertical, [UIntPtr]::Zero) }
  if ($horizontal -ne 0) { [CuNative]::mouse_event($HWHEEL, 0, 0, $horizontal, [UIntPtr]::Zero) }
}

function Invoke-Type {
  [CuSend]::Unicode([string]$P.text)
}

function Invoke-Key {
  $modifiers = @($P.modifiers)
  $vk = [uint32]$P.vk
  $repeat = if ($null -eq $P.repeat) { 1 } else { [int]$P.repeat }
  for ($i = 0; $i -lt $repeat; $i++) {
    foreach ($modifier in $modifiers) { [CuSend]::KeyEvent([uint32]$modifier, $false) }
    [CuSend]::KeyEvent($vk, $false)
    [CuSend]::KeyEvent($vk, $true)
    [array]::Reverse($modifiers)
    foreach ($modifier in $modifiers) { [CuSend]::KeyEvent([uint32]$modifier, $true) }
    [array]::Reverse($modifiers)
    Start-Sleep -Milliseconds 50
  }
}

function Invoke-Hold {
  $modifiers = @($P.modifiers)
  foreach ($modifier in $modifiers) { [CuSend]::KeyEvent([uint32]$modifier, $false) }
  Start-Sleep -Milliseconds ([int]([double]$P.duration * 1000))
  [array]::Reverse($modifiers)
  foreach ($modifier in $modifiers) { [CuSend]::KeyEvent([uint32]$modifier, $true) }
}

function Get-WindowTitle([long]$hwnd) {
  $buffer = New-Object System.Text.StringBuilder 512
  [void][CuNative]::GetWindowText([IntPtr]$hwnd, $buffer, 512)
  $buffer.ToString()
}

function Get-ForegroundTitle {
  Get-WindowTitle ([CuNative]::GetForegroundWindow().ToInt64())
}

# SetForegroundWindow is refused when the caller does not own the foreground;
# AppActivate goes through the shell and usually still succeeds.
function Focus-DesktopWindow([long]$hwnd) {
  $handle = [IntPtr]$hwnd
  [void][CuNative]::ShowWindow($handle, 9)   # SW_RESTORE also un-minimizes
  [void][CuNative]::SetForegroundWindow($handle)
  if ([CuNative]::GetForegroundWindow() -ne $handle) {
    try {
      $shell = New-Object -ComObject WScript.Shell
      [void]$shell.AppActivate([int][CuNative]::WindowPid($handle))
    }
    catch { }
  }
}

function Wait-Foreground([long]$hwnd, [double]$seconds) {
  $handle = [IntPtr]$hwnd
  $deadline = (Get-Date).AddSeconds([Math]::Max(0.0, $seconds))
  while ($true) {
    if ([CuNative]::GetForegroundWindow() -eq $handle) { return $true }
    if ((Get-Date) -ge $deadline) { return $false }
    Start-Sleep -Milliseconds 100
  }
}

# How a freshly launched app announces itself: the start menu name it was
# asked for shows up in its window title (无标题 - 记事本) or process name.
function Test-WindowLabel([long]$hwnd, [int]$processId, [string]$label) {
  if (-not $label) { return $false }
  $title = Get-WindowTitle $hwnd
  if ($title.IndexOf($label, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
  $name = Get-AppName $processId
  if ($name -and $name.IndexOf($label, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
  return $false
}

# Prefer a window the launch just created whose label matches, then any new
# window, then an existing window of an app that was already running — starting
# an installed app a second time only focuses the window it already has.
function Find-LaunchedWindow([hashtable]$before, [string]$label) {
  $windows = @([CuWindows]::List())
  $fresh = @($windows | Where-Object { -not $before.ContainsKey([string]$_.Hwnd) })
  foreach ($w in $fresh) {
    if (Test-WindowLabel ([long]$w.Hwnd) ([int]$w.Pid) $label) { return $w }
  }
  if ($fresh.Count -gt 0) { return $fresh[0] }
  foreach ($w in $windows) {
    if (Test-WindowLabel ([long]$w.Hwnd) ([int]$w.Pid) $label) { return $w }
  }
  return $null
}

# Name -> target resolution lives in the Ruby backend, where the rules can be
# tested; the agent only reports what exists and then acts on one target.
function Invoke-Lookup {
  $processes = New-Object System.Collections.ArrayList
  foreach ($p in @(Get-Process)) {
    if ($p.MainWindowHandle -eq [IntPtr]::Zero) { continue }
    $title = ''
    try { $title = [string]$p.MainWindowTitle } catch { $title = '' }
    [void]$processes.Add([ordered]@{
      pid   = [int]$p.Id
      app   = [string]$p.ProcessName
      title = $title
      hwnd  = [long]$p.MainWindowHandle
    })
  }
  $apps = New-Object System.Collections.ArrayList
  try {
    foreach ($a in @(Get-StartApps)) {
      [void]$apps.Add([ordered]@{ name = [string]$a.Name; appid = [string]$a.AppID })
    }
  }
  catch { }
  Write-Json ([ordered]@{
    ok         = $true
    processes  = $processes.ToArray()
    start_apps = $apps.ToArray()
  })
}

function Invoke-Activate {
  $target = $P.target
  $wait = [double]$P.wait
  if ($null -eq $target -or -not $target.kind) {
    Write-Json ([ordered]@{ ok = $true; opened = $false; error = 'activate needs a target' })
    return
  }

  if ([string]$target.kind -eq 'window') {
    $hwnd = [long]$target.hwnd
    Focus-DesktopWindow $hwnd
    $focused = Wait-Foreground $hwnd $wait
    Write-Json ([ordered]@{
      ok           = $true
      opened       = $true
      focused      = $focused
      front        = (Get-ForegroundTitle)
      target_title = (Get-WindowTitle $hwnd)
    })
    return
  }

  $label = [string]$target.label
  $before = @{}
  foreach ($w in [CuWindows]::List()) { $before[[string]$w.Hwnd] = $true }
  if ($target.appid) {
    Start-Process -FilePath 'explorer.exe' -ArgumentList ("shell:AppsFolder\" + [string]$target.appid) | Out-Null
  }
  elseif ($target.path) {
    Start-Process -FilePath ([string]$target.path) | Out-Null
  }
  else {
    Write-Json ([ordered]@{ ok = $true; opened = $false; error = 'activate target has neither an app id nor a path' })
    return
  }

  # A window can show up before it accepts focus (a splash screen, or a frame
  # that is still being built), so each tick re-picks the candidate and focuses
  # it again until the foreground really is the launched window.
  $deadline = (Get-Date).AddSeconds($wait)
  $candidate = $null
  $focused = $false
  while ($true) {
    $candidate = Find-LaunchedWindow $before $label
    if ($null -ne $candidate) {
      $hwnd = [long]$candidate.Hwnd
      Focus-DesktopWindow $hwnd
      if ([CuNative]::GetForegroundWindow() -eq [IntPtr]$hwnd) {
        $focused = $true
        break
      }
    }
    if ((Get-Date) -ge $deadline) { break }
    Start-Sleep -Milliseconds 150
  }

  if ($null -eq $candidate) {
    Write-Json ([ordered]@{
      ok     = $true
      opened = $false
      front  = (Get-ForegroundTitle)
      error  = ("started '{0}' but no window appeared within {1} seconds — run ``windows`` to see what is on screen" -f $label, $wait)
    })
    return
  }

  Write-Json ([ordered]@{
    ok           = $true
    opened       = $true
    focused      = $focused
    front        = (Get-ForegroundTitle)
    target_title = (Get-WindowTitle ([long]$candidate.Hwnd))
  })
}

function Invoke-Info {
  Write-Json ([ordered]@{
    ok         = $true
    session_id = (Get-Process -Id $PID).SessionId
    user       = $env:USERNAME
    computer   = $env:COMPUTERNAME
    screens    = (Get-DesktopScreens)
    virtual    = [ordered]@{
      x      = [System.Windows.Forms.SystemInformation]::VirtualScreen.X
      y      = [System.Windows.Forms.SystemInformation]::VirtualScreen.Y
      width  = [System.Windows.Forms.SystemInformation]::VirtualScreen.Width
      height = [System.Windows.Forms.SystemInformation]::VirtualScreen.Height
    }
    cursor     = [ordered]@{
      x = [System.Windows.Forms.Cursor]::Position.X
      y = [System.Windows.Forms.Cursor]::Position.Y
    }
    foreground = (Get-ForegroundTitle)
  })
}

# ---- window list ----

function Get-AppName([int]$processId) {
  try { (Get-Process -Id $processId -ErrorAction Stop).ProcessName } catch { '' }
}

function Get-TopWindows {
  $out = New-Object System.Collections.ArrayList
  foreach ($w in [CuWindows]::List()) {
    [void]$out.Add([ordered]@{
      hwnd       = [long]$w.Hwnd
      app        = (Get-AppName ([int]$w.Pid))
      pid        = [int]$w.Pid
      title      = [string]$w.Title
      x          = [int]$w.X
      y          = [int]$w.Y
      width      = [int]$w.Width
      height     = [int]$w.Height
      foreground = [bool]$w.Foreground
    })
  }
  return $out.ToArray()
}

function Invoke-Windows {
  $all = @(Get-TopWindows)
  $filter = if ($null -eq $P.app) { '' } else { [string]$P.app }
  if ($filter) {
    $all = @($all | Where-Object { $_.app -ieq $filter -or $_.title -like "*$filter*" })
  }
  Write-Json ([ordered]@{ ok = $true; windows = $all })
}

# ---- UI Automation element tree ----

$script:UiaWalker = [System.Windows.Automation.TreeWalker]::ControlViewWalker

# Roles that carry no meaning of their own are folded onto the names AXTree
# already knows to be quiet, so unlabelled layout wrappers never reach the model.
$script:UiaRoleMap = @{
  'Window'        = 'AXWindow'
  'Pane'          = 'AXGroup'
  'Group'         = 'AXGroup'
  'Custom'        = 'AXGroup'
  'TitleBar'      = 'AXGroup'
  'Button'        = 'AXButton'
  'SplitButton'   = 'AXButton'
  'Edit'          = 'AXTextField'
  'Document'      = 'AXTextArea'
  'Text'          = 'AXStaticText'
  'CheckBox'      = 'AXCheckBox'
  'RadioButton'   = 'AXRadioButton'
  'Tab'           = 'AXTabGroup'
  'TabItem'       = 'AXRadioButton'
  'ComboBox'      = 'AXPopUpButton'
  'Slider'        = 'AXSlider'
  'Spinner'       = 'AXIncrementor'
  'ProgressBar'   = 'AXProgressIndicator'
  'Image'         = 'AXImage'
  'Hyperlink'     = 'AXLink'
  'MenuItem'      = 'AXMenuItem'
  'Menu'          = 'AXMenu'
  'MenuBar'       = 'AXMenuBar'
  'ToolBar'       = 'AXToolbar'
  'Tree'          = 'AXOutline'
  'List'          = 'AXList'
  'DataGrid'      = 'AXTable'
  'Table'         = 'AXTable'
  'StatusBar'     = 'AXStatusBar'
  'Separator'     = 'AXSplitter'
  'Thumb'         = 'AXValueIndicator'
}

function Get-UiaRoleLabel([string]$role) {
  return ($role -replace '^AX', '').ToLower()
}

function Get-UiaControlType($element) {
  try {
    $name = $element.Current.ControlType.ProgrammaticName
  }
  catch { return '' }
  if ($name.StartsWith('ControlType.')) { $name = $name.Substring(12) }
  return $name
}

function Get-UiaInfo($element) {
  $info = @{ role = ''; title = ''; help = ''; enabled = $true; focused = $false; rect = $null }
  try {
    $cur = $element.Current
    $role = $cur.ControlType.ProgrammaticName
    if ($role.StartsWith('ControlType.')) { $role = $role.Substring(12) }
    if ($script:UiaRoleMap.ContainsKey($role)) { $role = $script:UiaRoleMap[$role] }
    $info.role = $role
    $info.title = [string]$cur.Name
    $info.help = [string]$cur.HelpText
    $info.enabled = [bool]$cur.IsEnabled
    $info.focused = [bool]$cur.HasKeyboardFocus
    $rect = $cur.BoundingRectangle
    if (-not $rect.IsEmpty) {
      $w = $rect.Width; $h = $rect.Height
      if (-not [double]::IsInfinity($w) -and -not [double]::IsNaN($w) -and
          -not [double]::IsInfinity($h) -and -not [double]::IsNaN($h) -and
          $w -gt 0 -and $h -gt 0) {
        $info.rect = @([int]$rect.X, [int]$rect.Y, [int]$w, [int]$h)
      }
    }
  }
  catch { }
  return $info
}

function Get-UiaValue($element) {
  $pattern = $null
  try {
    if ($element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
      $text = [string]$pattern.Current.Value
      if ($text.Length -gt 400) { $text = $text.Substring(0, 400) }
      return $text
    }
  }
  catch { }
  return $null
}

function Get-UiaActions($element) {
  $actions = New-Object System.Collections.ArrayList
  $pattern = $null
  try {
    if ($element.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
      [void]$actions.Add('Press')
    }
    elseif ($element.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$pattern)) {
      [void]$actions.Add('Press')
    }
    elseif ($element.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pattern)) {
      [void]$actions.Add('Press')
    }
    if ($element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
      [void]$actions.Add('SetValue')
    }
    if ($element.TryGetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$pattern)) {
      [void]$actions.Add('Expand')
    }
  }
  catch { }
  return $actions.ToArray()
}

function New-UiaNode($element, $opts) {
  $info = Get-UiaInfo $element
  if (-not $info.role) { return $null }
  $node = [ordered]@{ role = $info.role }
  if ($info.title) { $node.title = $info.title }
  $value = Get-UiaValue $element
  if ($value) { $node.value = $value }
  if (-not $info.title -and $info.help) { $node.description = $info.help }
  $node.enabled = $info.enabled
  $node.focused = $info.focused
  if ($null -ne $info.rect) { $node.rect = $info.rect }
  if ($opts.with_actions) {
    $actions = @(Get-UiaActions $element)
    if ($actions.Count -gt 0) { $node.actions = $actions }
  }
  return $node
}

function Add-UiaWalk($element, $path, [int]$depth, $opts) {
  if ($opts.budget -le 0) { return $null }
  $opts.budget = $opts.budget - 1
  $node = New-UiaNode $element $opts
  if ($null -eq $node) { return $null }
  if ($depth -ge $opts.max_depth -or $opts.budget -le 0) { return $node }

  $kids = New-Object System.Collections.ArrayList
  $child = $null
  try { $child = $script:UiaWalker.GetFirstChild($element) } catch { $child = $null }
  $index = 0
  while ($null -ne $child) {
    if ($opts.budget -le 0) { break }
    # ScrollBars are pure chrome and spawn a dozen buttons each.
    if ((Get-UiaControlType $child) -ne 'ScrollBar') {
      $childNode = Add-UiaWalk $child ($path + $index) ($depth + 1) $opts
      if ($null -ne $childNode) { [void]$kids.Add($childNode) }
    }
    $next = $null
    try { $next = $script:UiaWalker.GetNextSibling($child) } catch { $next = $null }
    $child = $next
    $index++
  }
  if ($kids.Count -gt 0) { $node.children = $kids.ToArray() }
  return $node
}

function Get-ProcessWindows([int]$processId) {
  $mine = @(Get-TopWindows | Where-Object { $_.pid -eq $processId })
  return @($mine | Sort-Object { [long]$_.hwnd })
}

function Get-MainWindowIndex($windows) {
  $best = 0
  $bestArea = [int64]-1
  for ($i = 0; $i -lt $windows.Count; $i++) {
    if ($windows[$i].foreground) { return $i }
    $area = [int64]$windows[$i].width * [int64]$windows[$i].height
    if ($area -gt $bestArea) { $bestArea = $area; $best = $i }
  }
  return $best
}

function Invoke-Tree {
  $processId = [int]$P.pid
  $windows = @(Get-ProcessWindows $processId)
  if ($windows.Count -eq 0) {
    Write-Json ([ordered]@{ ok = $false; error = "process $processId has no on-screen window" })
    exit 1
  }
  $onlyWindow = [bool]$P.window
  $mainIndex = Get-MainWindowIndex $windows
  $opts = @{
    max_depth    = [int]$P.max_depth
    budget       = [int]$P.max_elements
    with_actions = [bool]$P.with_actions
  }
  $children = New-Object System.Collections.ArrayList
  for ($i = 0; $i -lt $windows.Count; $i++) {
    if ($opts.budget -le 0) { break }
    if ($onlyWindow -and $i -ne $mainIndex) { continue }
    $element = $null
    try { $element = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr][long]$windows[$i].hwnd) } catch { $element = $null }
    if ($null -eq $element) { continue }
    $node = Add-UiaWalk $element @($i) 0 $opts
    if ($null -ne $node) { [void]$children.Add($node) }
  }
  Write-Json ([ordered]@{
    ok   = $true
    pid  = $processId
    root = [ordered]@{ role = 'AXApplication'; children = $children.ToArray() }
  })
}

function Get-UiaChildAt($element, [int]$index) {
  if ($index -lt 0) { return $null }
  $child = $null
  try { $child = $script:UiaWalker.GetFirstChild($element) } catch { return $null }
  $i = 0
  while ($null -ne $child) {
    if ($i -eq $index) { return $child }
    $next = $null
    try { $next = $script:UiaWalker.GetNextSibling($child) } catch { return $null }
    $child = $next
    $i++
  }
  return $null
}

function Test-UiaMatches($element, [string]$role, [string]$name) {
  $info = Get-UiaInfo $element
  if (-not $info.role) { return $false }
  if ($role -and $info.role -ne $role) { return $false }
  $label = $info.title
  if (-not $label) { $label = $info.help }
  if ($name -and $label -ne $name) { return $false }
  return $true
}

# Path lookup first; when the indices shifted (a panel opened, a row appeared)
# fall back to searching the same role+name, preferring the nearest rect.
function Search-UiaElement([int]$processId, [string]$role, [string]$name, $rect) {
  $windows = @(Get-ProcessWindows $processId)
  $best = $null
  $bestScore = [double]::MaxValue
  $visited = 0
  $limit = 3000
  foreach ($w in $windows) {
    $root = $null
    try { $root = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr][long]$w.hwnd) } catch { $root = $null }
    if ($null -eq $root) { continue }
    $stack = New-Object System.Collections.Stack
    $stack.Push($root)
    while ($stack.Count -gt 0 -and $visited -lt $limit) {
      $element = $stack.Pop()
      $visited++
      if (Test-UiaMatches $element $role $name) {
        $info = Get-UiaInfo $element
        $score = 0.0
        if ($rect -and $info.rect) {
          $score = [Math]::Abs([double]$rect[0] - $info.rect[0]) +
                   [Math]::Abs([double]$rect[1] - $info.rect[1]) +
                   [Math]::Abs([double]$rect[2] - $info.rect[2]) +
                   [Math]::Abs([double]$rect[3] - $info.rect[3])
        }
        if ($score -lt $bestScore) { $bestScore = $score; $best = $element }
        if ($score -eq 0) { return $best }
      }
      $child = $null
      try { $child = $script:UiaWalker.GetFirstChild($element) } catch { $child = $null }
      while ($null -ne $child) {
        $stack.Push($child)
        $next = $null
        try { $next = $script:UiaWalker.GetNextSibling($child) } catch { $next = $null }
        $child = $next
      }
    }
  }
  return $best
}

function Find-UiaElement {
  $processId = [int]$P.pid
  $path = @($P.path)
  $role = if ($null -eq $P.role) { '' } else { [string]$P.role }
  $name = if ($null -eq $P.name) { '' } else { [string]$P.name }
  $windows = @(Get-ProcessWindows $processId)
  $windowIndex = if ($path.Count -gt 0) { [int]$path[0] } else { -1 }
  if ($windowIndex -ge 0 -and $windowIndex -lt $windows.Count) {
    $element = $null
    try { $element = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr][long]$windows[$windowIndex].hwnd) } catch { $element = $null }
    if ($null -ne $element) {
      for ($i = 1; $i -lt $path.Count; $i++) {
        $element = Get-UiaChildAt $element ([int]$path[$i])
        if ($null -eq $element) { break }
      }
      if ($null -ne $element -and (Test-UiaMatches $element $role $name)) { return $element }
    }
  }
  if (-not $role) { return $null }
  return Search-UiaElement $processId $role $name $P.rect
}

function Write-StaleElement {
  Write-Json ([ordered]@{ ok = $false; stale = $true; error = 'element is gone' })
  exit 1
}

function Write-ElementResult($element, $extra) {
  $info = Get-UiaInfo $element
  $result = [ordered]@{ ok = $true; role = $info.role; title = $info.title }
  if ($null -ne $info.rect) { $result.rect = $info.rect }
  if ($null -ne $extra) {
    foreach ($key in $extra.Keys) { $result[$key] = $extra[$key] }
  }
  Write-Json $result
}

function Invoke-Frame {
  $element = Find-UiaElement
  if ($null -eq $element) { Write-StaleElement }
  Write-ElementResult $element $null
}

function Invoke-Press {
  $element = Find-UiaElement
  if ($null -eq $element) { Write-StaleElement }
  $pattern = $null
  $done = $false
  try {
    if ($element.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
      $pattern.Invoke(); $done = $true
    }
    elseif ($element.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$pattern)) {
      $pattern.Toggle(); $done = $true
    }
    elseif ($element.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pattern)) {
      $pattern.Select(); $done = $true
    }
    elseif ($element.TryGetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$pattern)) {
      $pattern.Expand(); $done = $true
    }
  }
  catch { throw "press failed: $($_.Exception.Message)" }
  if (-not $done) {
    $info = Get-UiaInfo $element
    Write-Json ([ordered]@{
      ok          = $false
      unsupported = $true
      error       = ('press is not supported by {0} "{1}" - use `click --element` instead' -f (Get-UiaRoleLabel $info.role), $info.title)
    })
    exit 1
  }
  Write-ElementResult $element $null
}

function Invoke-SetValue {
  $element = Find-UiaElement
  if ($null -eq $element) { Write-StaleElement }
  $pattern = $null
  $supported = $false
  try {
    $supported = $element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)
  }
  catch { $supported = $false }
  if (-not $supported) {
    $info = Get-UiaInfo $element
    Write-Json ([ordered]@{
      ok          = $false
      unsupported = $true
      error       = ('value could not be set on {0} "{1}" (no ValuePattern) - use `click --element` and type' -f (Get-UiaRoleLabel $info.role), $info.title)
    })
    exit 1
  }
  $pattern.SetValue([string]$P.text)
  $value = ''
  try { $value = [string]$pattern.Current.Value } catch { $value = '' }
  Write-ElementResult $element ([ordered]@{ value = $value })
}

try {
  switch ($Command) {
    'info' { Invoke-Info }
    'capture' { Invoke-Capture }
    'move' { Invoke-Move; Write-Json ([ordered]@{ ok = $true }) }
    'click' { Invoke-Click; Write-Json ([ordered]@{ ok = $true }) }
    'drag' { Invoke-Drag; Write-Json ([ordered]@{ ok = $true }) }
    'scroll' { Invoke-Scroll; Write-Json ([ordered]@{ ok = $true }) }
    'type' { Invoke-Type; Write-Json ([ordered]@{ ok = $true }) }
    'key' { Invoke-Key; Write-Json ([ordered]@{ ok = $true }) }
    'hold' { Invoke-Hold; Write-Json ([ordered]@{ ok = $true }) }
    'lookup' { Invoke-Lookup }
    'activate' { Invoke-Activate }
    'windows' { Invoke-Windows }
    'tree' { Invoke-Tree }
    'frame' { Invoke-Frame }
    'press' { Invoke-Press }
    'setvalue' { Invoke-SetValue }
    default {
      Write-Json ([ordered]@{ ok = $false; error = "unknown command '$Command'" })
      exit 1
    }
  }
}
catch {
  Write-Json ([ordered]@{ ok = $false; error = $_.Exception.Message })
  exit 1
}
