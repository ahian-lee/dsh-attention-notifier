$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Add-Type -TypeDefinition @"
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

[StructLayout(LayoutKind.Sequential)]
public struct FLASHWINFO {
    public uint cbSize;
    public IntPtr hwnd;
    public uint dwFlags;
    public uint uCount;
    public uint dwTimeout;
}

[ComImport]
[Guid("EA1AFB91-9E28-4B86-90E9-9E9F8A5EEFAF")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface ITaskbarList3 {
    [PreserveSig] void HrInit();
    [PreserveSig] void AddTab(IntPtr hwnd);
    [PreserveSig] void DeleteTab(IntPtr hwnd);
    [PreserveSig] void ActivateTab(IntPtr hwnd);
    [PreserveSig] void SetActiveAlt(IntPtr hwnd);
    [PreserveSig] void MarkFullscreenWindow(IntPtr hwnd, [MarshalAs(UnmanagedType.Bool)] bool fFullscreen);
    [PreserveSig] void SetProgressValue(IntPtr hwnd, UInt64 ullCompleted, UInt64 ullTotal);
    [PreserveSig] void SetProgressState(IntPtr hwnd, int tbpFlags);
    [PreserveSig] void RegisterTab(IntPtr hwndTab, IntPtr hwndMDI);
    [PreserveSig] void UnregisterTab(IntPtr hwndTab);
    [PreserveSig] void SetTabOrder(IntPtr hwndTab, IntPtr hwndInsertBefore);
    [PreserveSig] void SetTabActive(IntPtr hwndTab, IntPtr hwndMDI, uint dwReserved);
    [PreserveSig] void ThumbBarAddButtons(IntPtr hwnd, uint cButtons, IntPtr pButton);
    [PreserveSig] void ThumbBarUpdateButtons(IntPtr hwnd, uint cButtons, IntPtr pButton);
    [PreserveSig] void ThumbBarSetImageList(IntPtr hwnd, IntPtr himl);
    [PreserveSig] int SetOverlayIcon(IntPtr hwnd, IntPtr hIcon, [MarshalAs(UnmanagedType.LPWStr)] string pszDescription);
    [PreserveSig] void SetThumbnailTooltip(IntPtr hwnd, [MarshalAs(UnmanagedType.LPWStr)] string pszTip);
    [PreserveSig] void SetThumbnailClip(IntPtr hwnd, IntPtr prcClip);
}

[ComImport]
[Guid("56FDF344-FD6D-11D0-958A-006097C9A090")]
[ClassInterface(ClassInterfaceType.None)]
public class CTaskbarList {}

public static class DshWinAttn {
    public const uint FLASHW_STOP = 0;
    public const uint FLASHW_TRAY = 2;
    public const uint FLASHW_TIMERNOFG = 12;

    [DllImport("user32.dll")] public static extern bool FlashWindowEx(ref FLASHWINFO pwfi);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr handle);

    private static ITaskbarList3 _taskbar;
    private static readonly Dictionary<string, IntPtr> _iconCache = new Dictionary<string, IntPtr>();

    private static ITaskbarList3 Taskbar {
        get {
            if (_taskbar == null) {
                _taskbar = (ITaskbarList3)new CTaskbarList();
                _taskbar.HrInit();
            }
            return _taskbar;
        }
    }

    public static IntPtr FindDshWindow(IntPtr cached) {
        if (cached != IntPtr.Zero && IsWindow(cached) && IsWindowVisible(cached)) {
            return cached;
        }
        try {
            var procs = Process.GetProcessesByName("DeepSeek Harness");
            foreach (var p in procs) {
                try {
                    if (p.MainWindowHandle != IntPtr.Zero && IsWindowVisible(p.MainWindowHandle)) {
                        return p.MainWindowHandle;
                    }
                } finally {
                    p.Dispose();
                }
            }
        } catch {}
        return IntPtr.Zero;
    }

    public static bool IsDshForeground(IntPtr hwnd) {
        IntPtr fg = GetForegroundWindow();
        if (fg == IntPtr.Zero) return false;
        if (hwnd != IntPtr.Zero) {
            if (IsIconic(hwnd)) return false;
            if (fg == hwnd) return true;
        }
        uint fgPid;
        GetWindowThreadProcessId(fg, out fgPid);
        if (fgPid == 0) return false;
        try {
            using (var p = Process.GetProcessById((int)fgPid)) {
                return string.Equals(p.ProcessName, "DeepSeek Harness", StringComparison.OrdinalIgnoreCase);
            }
        } catch {
            return false;
        }
    }

    public static void Flash(IntPtr hwnd, bool on) {
        if (hwnd == IntPtr.Zero) return;
        var fi = new FLASHWINFO();
        fi.cbSize = (uint)Marshal.SizeOf(fi);
        fi.hwnd = hwnd;
        fi.dwFlags = on ? (FLASHW_TRAY | FLASHW_TIMERNOFG) : FLASHW_STOP;
        fi.uCount = on ? 5u : 0u;
        fi.dwTimeout = 0;
        FlashWindowEx(ref fi);
    }

    // Match the DSH app icon dark charcoal-black palette (#2E323A) with a crisp
    // white outer ring and white digit for every notification state.
    private static readonly Color BADGE_BG = Color.FromArgb(255, 46, 50, 58);

    private static IntPtr GetOrCreateIcon(string kind, string label) {
        string key = kind + ":" + label;
        IntPtr existing;
        if (_iconCache.TryGetValue(key, out existing)) return existing;
        using (var bmp = new Bitmap(32, 32))
        using (var g = Graphics.FromImage(bmp)) {
            g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            g.Clear(Color.Transparent);
            using (var brush = new SolidBrush(BADGE_BG)) {
                g.FillEllipse(brush, 1, 1, 30, 30);
            }
            using (var pen = new Pen(Color.FromArgb(245, 255, 255, 255), 1.8f)) {
                g.DrawEllipse(pen, 1.5f, 1.5f, 29, 29);
            }
            float fontSize = label.Length > 1 ? 13.5f : 18.0f;
            using (var font = new Font("Segoe UI", fontSize, FontStyle.Bold, GraphicsUnit.Pixel))
            using (var sf = new StringFormat()) {
                sf.Alignment = StringAlignment.Center;
                sf.LineAlignment = StringAlignment.Center;
                g.DrawString(label, font, Brushes.White, new RectangleF(0, 0.5f, 32, 32), sf);
            }
            IntPtr hIcon = bmp.GetHicon();
            _iconCache[key] = hIcon;
            return hIcon;
        }
    }

    public static int SetBadge(IntPtr hwnd, string kind, int count) {
        if (hwnd == IntPtr.Zero) return -1;
        if (count <= 0) return Taskbar.SetOverlayIcon(hwnd, IntPtr.Zero, "");
        string label = count > 9 ? "9+" : count.ToString();
        IntPtr hIcon = GetOrCreateIcon(kind, label);
        return Taskbar.SetOverlayIcon(hwnd, hIcon, label + " " + kind);
    }

    public static void ClearIcons() {
        foreach (var h in _iconCache.Values) {
            try { DestroyIcon(h); } catch {}
        }
        _iconCache.Clear();
    }
}

public static class DshStdinQueue {
    private static readonly ConcurrentQueue<string> _queue = new ConcurrentQueue<string>();
    private static readonly AutoResetEvent _signal = new AutoResetEvent(false);
    private static volatile bool _eof;
    private static int _started;

    public static void Start() {
        if (Interlocked.Exchange(ref _started, 1) != 0) return;
        var t = new Thread(() => {
            try {
                using (var raw = Console.OpenStandardInput())
                using (var sr = new StreamReader(raw, new UTF8Encoding(false))) {
                    string line;
                    while ((line = sr.ReadLine()) != null) {
                        _queue.Enqueue(line);
                        _signal.Set();
                    }
                }
            } catch {
            } finally {
                _eof = true;
                _signal.Set();
            }
        });
        t.IsBackground = true;
        t.Name = "DshStdinReader";
        t.Start();
    }

    public static bool TryDequeue(out string line) {
        return _queue.TryDequeue(out line);
    }

    public static bool IsEof {
        get { return _eof && _queue.IsEmpty; }
    }

    public static void Wait(int timeoutMs) {
        if (_queue.IsEmpty && !_eof) {
            _signal.WaitOne(timeoutMs);
        }
    }
}
"@ -ReferencedAssemblies System.Drawing

[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null

$script:cachedHwnd = [IntPtr]::Zero
$script:notifier = $null
$script:activeAumid = $null
$script:badgeActive = $false
$script:flashActive = $false
$script:badgeCount = 0
$script:wasForeground = $false

function Get-Notifier {
    if ($null -ne $script:notifier) { return $script:notifier }
    $candidates = @(
        'electron.app.DeepSeek Harness',
        'com.deepseek.dsh',
        '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
    )
    foreach ($id in $candidates) {
        try {
            $n = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($id)
            if ($null -ne $n -and $null -ne $n.Setting -and $n.Setting.ToString() -eq 'Enabled') {
                $script:notifier = $n
                $script:activeAumid = $id
                return $n
            }
        } catch {}
    }
    return $null
}

function Show-Toast([string]$title, [string]$body, [string]$tag) {
    $n = Get-Notifier
    if ($null -eq $n) {
        [Console]::Error.WriteLine('toast skipped: no enabled Windows notification AUMID found')
        return
    }
    $escTitle = [System.Security.SecurityElement]::Escape($title)
    $escBody = [System.Security.SecurityElement]::Escape($body)
    $xmlText = '<toast activationType="protocol" launch="dsh://open"><visual><binding template="ToastGeneric">' +
               '<text>' + $escTitle + '</text>' +
               '<text>' + $escBody + '</text>' +
               '</binding></visual><audio silent="true"/></toast>'
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xml.LoadXml($xmlText)
    $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
    if ($tag) {
        $safeTag = ($tag -replace '[^A-Za-z0-9_-]', '')
        if ($safeTag.Length -gt 60) { $safeTag = $safeTag.Substring($safeTag.Length - 60) }
        if ($safeTag.Length -gt 0) {
            try { $toast.Tag = $safeTag } catch {}
        }
    }
    try {
        $n.Show($toast)
    } catch {
        [Console]::Error.WriteLine("toast failed ($($script:activeAumid)): $($_.Exception.Message)")
    }
}

function Clear-AttentionUI {
    $script:badgeActive = $false
    $script:flashActive = $false
    $script:badgeCount = 0
    if ($script:cachedHwnd -ne [IntPtr]::Zero) {
        [void][DshWinAttn]::SetBadge($script:cachedHwnd, 'done', 0)
        [DshWinAttn]::Flash($script:cachedHwnd, $false)
    }
}

[DshStdinQueue]::Start()

try {
    $done = $false
    while (-not $done) {
        $line = $null
        $gotLine = [DshStdinQueue]::TryDequeue([ref]$line)
        if (-not $gotLine) {
            if ([DshStdinQueue]::IsEof) { break }
            [DshStdinQueue]::Wait(250)
            $gotLine = [DshStdinQueue]::TryDequeue([ref]$line)
            if (-not $gotLine) {
                if ([DshStdinQueue]::IsEof) { break }
                $script:cachedHwnd = [DshWinAttn]::FindDshWindow($script:cachedHwnd)
                $isFgNow = [DshWinAttn]::IsDshForeground($script:cachedHwnd)
                if ($isFgNow) {
                    # Clicking back into DSH always clears any active badge and stops flashing.
                    if ($script:badgeActive -or $script:flashActive -or $script:badgeCount -gt 0) {
                        Clear-AttentionUI
                    }
                    if (-not $script:wasForeground) {
                        [Console]::Out.WriteLine('{"event":"foreground"}')
                        [Console]::Out.Flush()
                    }
                }
                $script:wasForeground = $isFgNow
                continue
            }
        }
        if ($null -eq $line -or $line.Trim().Length -eq 0) { continue }
        try {
            $cmd = $line | ConvertFrom-Json
        } catch {
            continue
        }
        $script:cachedHwnd = [DshWinAttn]::FindDshWindow($script:cachedHwnd)
        $isFg = [DshWinAttn]::IsDshForeground($script:cachedHwnd)
        $script:wasForeground = $isFg
        switch ($cmd.op) {
            'toast' {
                if (-not $cmd.onlyWhenBackground -or -not $isFg) {
                    Show-Toast ([string]$cmd.title) ([string]$cmd.body) ([string]$cmd.tag)
                }
            }
            'flash' {
                if ($cmd.on) {
                    if (-not $isFg) {
                        $script:flashActive = $true
                        [DshWinAttn]::Flash($script:cachedHwnd, $true)
                    }
                } else {
                    $script:flashActive = $false
                    [DshWinAttn]::Flash($script:cachedHwnd, $false)
                }
            }
            'badge' {
                $count = [int]$cmd.count
                $kind = [string]$cmd.kind
                if ($kind -ne 'alert' -and $kind -ne 'answer' -and $kind -ne 'done') { $kind = 'done' }
                if ($count -le 0) {
                    Clear-AttentionUI
                } elseif ($isFg) {
                    # User is already looking at DSH; keep the taskbar icon clean.
                    Clear-AttentionUI
                } else {
                    $script:badgeActive = $true
                    $script:badgeCount = $count
                    $hr = [DshWinAttn]::SetBadge($script:cachedHwnd, $kind, $count)
                    if ($hr -ne 0) {
                        [Console]::Error.WriteLine("SetBadge failed hr=0x$($hr.ToString('X8')) hwnd=$($script:cachedHwnd) kind=$kind count=$count")
                    }
                }
            }
            'clearBadge' {
                Clear-AttentionUI
            }
            'ping' {
                $n = Get-Notifier
                Write-Output ('{"ok":true,"hwnd":' + $script:cachedHwnd.ToInt64() + ',"fg":' + ($isFg.ToString().ToLower()) + ',"aumid":"' + ($script:activeAumid) + '","notifier":' + (($null -ne $n).ToString().ToLower()) + '}')
                [Console]::Out.Flush()
            }
            'quit' {
                $done = $true
            }
        }
    }
} finally {
    if ($script:cachedHwnd -ne [IntPtr]::Zero) {
        try { [void][DshWinAttn]::SetBadge($script:cachedHwnd, 'done', 0) } catch {}
    }
    [DshWinAttn]::ClearIcons()
}
