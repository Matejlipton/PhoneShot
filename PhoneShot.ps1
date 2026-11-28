# PhoneShot.ps1
# Press a mouse side button -> screenshot of the whole desktop -> sent to your phone via Telegram.
# Does not open, hide, minimize or focus any window. Runs in the background.
# Run with Windows PowerShell 5.1 (powershell.exe), not PowerShell 7.

# ---------- settings ----------
# Bot token is read from phoneshot-token.txt (kept next to this script/exe, never committed to git).
$selfDir = $PSScriptRoot
if (-not $selfDir) { $selfDir = Split-Path -Parent ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) }
$tokenFile = Join-Path $selfDir 'phoneshot-token.txt'
if (-not (Test-Path $tokenFile)) { throw "Missing token file: $tokenFile  (put your BotFather token in it)" }
$BotToken = (Get-Content $tokenFile -Raw).Trim()
$Button      = 2      # 2 = upper side button (XButton2 / "forward"), 1 = lower (XButton1 / "back")
$BlockButton = $true  # $true = the button only takes screenshots (no "forward" in browsers)
$PrimaryOnly = $false # $true = only the main monitor, $false = all monitors
$SaveDir     = Join-Path ([Environment]::GetFolderPath('MyPictures')) 'PhoneShots'  # local copy; '' = don't save
# ------------------------------

$ErrorActionPreference = 'Stop'

# only one copy at a time
$mutex = New-Object System.Threading.Mutex($false, 'Local\PhoneShot_Mat')
if (-not $mutex.WaitOne(0)) { exit }

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Find your chat id once (you must send any message to your bot first), then remember it.
# folder of the .ps1, or of the .exe when compiled with PS2EXE
$here = $PSScriptRoot
if (-not $here) { $here = Split-Path -Parent ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) }
$chatFile = Join-Path $here 'phoneshot-chatid.txt'
if (Test-Path $chatFile) {
    $ChatId = (Get-Content $chatFile -Raw).Trim()
} else {
    $u = Invoke-RestMethod "https://api.telegram.org/bot$BotToken/getUpdates"
    $ChatId = ($u.result | Where-Object { $_.message } | Select-Object -Last 1).message.chat.id
    if (-not $ChatId) { throw 'No chat found. Open your bot in Telegram, send it any message, then run this again.' }
    Set-Content -Path $chatFile -Value $ChatId
}

$code = @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

public static class PhoneShot
{
    const int WH_MOUSE_LL = 14;
    const int WM_XBUTTONDOWN = 0x020B;
    const int WM_XBUTTONUP = 0x020C;

    [StructLayout(LayoutKind.Sequential)]
    struct MSLLHOOKSTRUCT { public int x; public int y; public uint mouseData; public uint flags; public uint time; public IntPtr extra; }

    delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int idHook, HookProc fn, IntPtr hMod, uint threadId);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

    static readonly HookProc _proc = Hook;   // kept in a field so it is not garbage-collected
    static IntPtr _hook;
    static string _token, _chat, _saveDir, _log;
    static int _button, _busy;
    static bool _block, _primaryOnly;
    static int _last = Environment.TickCount - 10000;

    public static void Run(string token, string chat, int button, bool block, bool primaryOnly, string saveDir)
    {
        _token = token; _chat = chat; _button = button; _block = block; _primaryOnly = primaryOnly; _saveDir = saveDir;
        _log = Path.Combine(Path.GetTempPath(), "PhoneShot.log");

        // capture real pixels on scaled (125%/150%) displays
        try { if (!SetProcessDpiAwarenessContext(new IntPtr(-4))) SetProcessDPIAware(); }
        catch { try { SetProcessDPIAware(); } catch { } }

        _hook = SetWindowsHookEx(WH_MOUSE_LL, _proc, GetModuleHandle("user32.dll"), 0);
        if (_hook == IntPtr.Zero) throw new Exception("Mouse hook failed, error " + Marshal.GetLastWin32Error());
        Log("Started. Button " + button + ", block=" + block);

        // tray icon (bottom-right, near the clock) with a right-click menu
        var menu = new ContextMenuStrip();
        menu.Items.Add("Take screenshot now", null, delegate { Trigger(); });
        if (!string.IsNullOrEmpty(_saveDir))
            menu.Items.Add("Open screenshots folder", null, delegate
            {
                Directory.CreateDirectory(_saveDir);
                System.Diagnostics.Process.Start("explorer.exe", "\"" + _saveDir + "\"");
            });
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Exit", null, delegate { Exit(); });

        Icon icon;
        try { icon = Icon.ExtractAssociatedIcon(System.Diagnostics.Process.GetCurrentProcess().MainModule.FileName); }
        catch { icon = SystemIcons.Application; }
        _tray = new NotifyIcon { Icon = icon, Text = "PhoneShot (side button " + button + ")", ContextMenuStrip = menu, Visible = true };

        Application.Run();   // message loop, needed for the hook and the tray icon
    }

    static NotifyIcon _tray;
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hhk);

    static void Exit()
    {
        UnhookWindowsHookEx(_hook);
        _tray.Visible = false;
        _tray.Dispose();
        Log("Exited.");
        Application.Exit();
    }

    static IntPtr Hook(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            int msg = wParam.ToInt32();
            if (msg == WM_XBUTTONDOWN || msg == WM_XBUTTONUP)
            {
                var s = (MSLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(MSLLHOOKSTRUCT));
                if ((int)(s.mouseData >> 16) == _button)
                {
                    if (msg == WM_XBUTTONDOWN) Trigger();
                    if (_block) return new IntPtr(1);
                }
            }
        }
        return CallNextHookEx(_hook, nCode, wParam, lParam);
    }

    // The hook must return fast, so the real work runs on another thread.
    static void Trigger()
    {
        int now = Environment.TickCount;
        if (unchecked(now - _last) < 1000) return;   // ignore double presses
        _last = now;
        if (Interlocked.CompareExchange(ref _busy, 1, 0) != 0) return;
        ThreadPool.QueueUserWorkItem(delegate
        {
            try { Shoot(); }
            catch (Exception e) { Log("Error: " + e); }
            finally { Interlocked.Exchange(ref _busy, 0); }
        });
    }

    static void Shoot()
    {
        Rectangle r = _primaryOnly ? Screen.PrimaryScreen.Bounds : SystemInformation.VirtualScreen;
        byte[] png;
        using (var bmp = new Bitmap(r.Width, r.Height, PixelFormat.Format24bppRgb))
        {
            using (var g = Graphics.FromImage(bmp))
                g.CopyFromScreen(r.Left, r.Top, 0, 0, r.Size, CopyPixelOperation.SourceCopy);
            using (var ms = new MemoryStream()) { bmp.Save(ms, ImageFormat.Png); png = ms.ToArray(); }
        }

        string name = "shot_" + DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss") + ".png";
        if (!string.IsNullOrEmpty(_saveDir))
        {
            Directory.CreateDirectory(_saveDir);
            File.WriteAllBytes(Path.Combine(_saveDir, name), png);
        }

        // sendPhoto shows a nice preview; if the image is too big for it, send it as a file instead
        if (!Send("sendPhoto", "photo", png, name)) Send("sendDocument", "document", png, name);
    }

    static bool Send(string method, string field, byte[] data, string name)
    {
        string boundary = "----PhoneShot" + DateTime.Now.Ticks.ToString("x");
        var req = (HttpWebRequest)WebRequest.Create("https://api.telegram.org/bot" + _token + "/" + method);
        req.Method = "POST";
        req.ContentType = "multipart/form-data; boundary=" + boundary;
        req.Timeout = 60000;

        using (var body = new MemoryStream())
        {
            byte[] head = Encoding.UTF8.GetBytes(
                "--" + boundary + "\r\nContent-Disposition: form-data; name=\"chat_id\"\r\n\r\n" + _chat + "\r\n" +
                "--" + boundary + "\r\nContent-Disposition: form-data; name=\"" + field + "\"; filename=\"" + name + "\"\r\n" +
                "Content-Type: image/png\r\n\r\n");
            byte[] tail = Encoding.UTF8.GetBytes("\r\n--" + boundary + "--\r\n");
            body.Write(head, 0, head.Length);
            body.Write(data, 0, data.Length);
            body.Write(tail, 0, tail.Length);
            req.ContentLength = body.Length;
            using (var rs = req.GetRequestStream()) body.WriteTo(rs);
        }

        try { using (req.GetResponse()) { } return true; }
        catch (WebException e)
        {
            string msg = e.Message;
            if (e.Response != null)
                using (var sr = new StreamReader(e.Response.GetResponseStream())) msg += " " + sr.ReadToEnd();
            Log(method + " failed: " + msg);
            return false;
        }
    }

    static void Log(string text)
    {
        try { File.AppendAllText(_log, DateTime.Now.ToString("s") + "  " + text + Environment.NewLine); } catch { }
    }
}
'@

Add-Type -TypeDefinition $code -ReferencedAssemblies System.Drawing, System.Windows.Forms
[PhoneShot]::Run($BotToken, [string]$ChatId, $Button, $BlockButton, $PrimaryOnly, $SaveDir)
