$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;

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
        if (hwnd == IntPtr.Zero) return false;
        if (IsIconic(hwnd)) return false;
        IntPtr fg = GetForegroundWindow();
        if (fg == IntPtr.Zero) return false;
        if (fg == hwnd) return true;
        uint fgPid, dshPid;
        GetWindowThreadProcessId(fg, out fgPid);
        GetWindowThreadProcessId(hwnd, out dshPid);
        return fgPid != 0 && fgPid == dshPid;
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

    private static Color ColorForKind(string kind) {
        if (kind == "alert") return Color.FromArgb(255, 220, 38, 38);
        if (kind == "answer") return Color.FromArgb(255, 217, 119, 6);
        return Color.FromArgb(255, 37, 99, 235);
    }

    private static IntPtr GetOrCreateIcon(string kind, string label) {
        string key = kind + ":" + label;
        IntPtr existing;
        if (_iconCache.TryGetValue(key, out existing)) return existing;
        using (var bmp = new Bitmap(32, 32))
        using (var g = Graphics.FromImage(bmp)) {
            g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            g.Clear(Color.Transparent);
            using (var brush = new SolidBrush(ColorForKind(kind))) {
                g.FillEllipse(brush, 1, 1, 30, 30);
            }
            using (var pen = new Pen(Color.FromArgb(230, 255, 255, 255), 1.5f)) {
                g.DrawEllipse(pen, 1.5f, 1.5f, 29, 29);
            }
            float fontSize = label.Length > 1 ? 13.5f : 17.5f;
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
"@ -ReferencedAssemblies System.Drawing

[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null

$script:cachedHwnd = [IntPtr]::Zero
$script:notifier = $null
$script:activeAumid = $null
$script:persistentDone = $false
$script:badgeKind = 'done'
$script:badgeCount = 0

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

$reader = [Console]::In
$pendingRead = $reader.ReadLineAsync()

try {
    while ($true) {
        if (-not $pendingRead.Wait(450)) {
            if ($script:persistentDone -and $script:badgeCount -gt 0) {
                $script:cachedHwnd = [DshWinAttn]::FindDshWindow($script:cachedHwnd)
                if ([DshWinAttn]::IsDshForeground($script:cachedHwnd)) {
                    $script:persistentDone = $false
                    $script:badgeCount = 0
                    [void][DshWinAttn]::SetBadge($script:cachedHwnd, 'done', 0)
                    [DshWinAttn]::Flash($script:cachedHwnd, $false)
                }
            }
            continue
        }
        $line = $pendingRead.Result
        if ($null -eq $line) { break }
        $pendingRead = $reader.ReadLineAsync()
        if ($line.Trim().Length -eq 0) { continue }
        try {
            $cmd = $line | ConvertFrom-Json
        } catch {
            continue
        }
        $script:cachedHwnd = [DshWinAttn]::FindDshWindow($script:cachedHwnd)
        $isFg = [DshWinAttn]::IsDshForeground($script:cachedHwnd)
        switch ($cmd.op) {
            'toast' {
                if (-not $cmd.onlyWhenBackground -or -not $isFg) {
                    Show-Toast ([string]$cmd.title) ([string]$cmd.body) ([string]$cmd.tag)
                }
            }
            'flash' {
                if ($cmd.on) {
                    if (-not $isFg) { [DshWinAttn]::Flash($script:cachedHwnd, $true) }
                } else {
                    [DshWinAttn]::Flash($script:cachedHwnd, $false)
                }
            }
            'badge' {
                $count = [int]$cmd.count
                $kind = [string]$cmd.kind
                if ($kind -ne 'alert' -and $kind -ne 'answer' -and $kind -ne 'done') { $kind = 'done' }
                if ($count -le 0) {
                    $script:persistentDone = $false
                    $script:badgeCount = 0
                    [void][DshWinAttn]::SetBadge($script:cachedHwnd, 'done', 0)
                } elseif ($kind -eq 'done' -and $isFg) {
                    # Do not raise a persistent completion badge while already looking at DSH.
                } else {
                    $script:badgeKind = $kind
                    $script:badgeCount = $count
                    $script:persistentDone = ($kind -eq 'done')
                    [void][DshWinAttn]::SetBadge($script:cachedHwnd, $kind, $count)
                }
            }
            'clearBadge' {
                $script:persistentDone = $false
                $script:badgeCount = 0
                [void][DshWinAttn]::SetBadge($script:cachedHwnd, 'done', 0)
                [DshWinAttn]::Flash($script:cachedHwnd, $false)
            }
            'ping' {
                $n = Get-Notifier
                Write-Output ('{"ok":true,"hwnd":' + $script:cachedHwnd.ToInt64() + ',"fg":' + ($isFg.ToString().ToLower()) + ',"aumid":"' + ($script:activeAumid) + '","notifier":' + (($null -ne $n).ToString().ToLower()) + '}')
            }
            'quit' {
                break
            }
        }
    }
} finally {
    if ($script:cachedHwnd -ne [IntPtr]::Zero) {
        try { [void][DshWinAttn]::SetBadge($script:cachedHwnd, 'done', 0) } catch {}
    }
    [DshWinAttn]::ClearIcons()
}
