using System.Runtime.InteropServices;

namespace HermesHQ.Services;

/// Registers a system-wide Windows hotkey (Ctrl+Alt+H) to summon Hermes HQ to the front from any app.
internal sealed class GlobalHotkey : IDisposable
{
    private const int HotkeyId = 0x4848; // 'HH'
    private const uint ModAlt = 0x0001;
    private const uint ModControl = 0x0002;
    private const uint ModNoRepeat = 0x4000;
    private const uint VkH = 0x48;
    private const uint WmHotkey = 0x0312;
    private const nuint SubclassId = 0x4848;

    private readonly IntPtr _hwnd;
    private readonly Action _onPressed;
    private readonly SubclassProc _proc;
    private bool _registered;
    private bool _subclassed;
    private bool _disposed;

    private delegate IntPtr SubclassProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam, nuint uIdSubclass, IntPtr dwRefData);

    public GlobalHotkey(IntPtr hwnd, Action onPressed)
    {
        _hwnd = hwnd;
        _onPressed = onPressed;
        _proc = OnMessage;
        try
        {
            if (SetWindowSubclass(_hwnd, _proc, SubclassId, IntPtr.Zero))
                _subclassed = true;
            if (RegisterHotKey(_hwnd, HotkeyId, ModControl | ModAlt | ModNoRepeat, VkH))
            {
                _registered = true;
                AppLog.Note("shell", "global summon hotkey registered (Ctrl+Alt+H)");
            }
        }
        catch (Exception ex)
        {
            AppLog.Note("shell", $"global hotkey unavailable: {ex.GetType().Name}");
        }
    }

    private IntPtr OnMessage(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam, nuint uIdSubclass, IntPtr dwRefData)
    {
        if (uMsg == WmHotkey && wParam.ToInt32() == HotkeyId)
        {
            try { _onPressed(); }
            catch (Exception ex) { AppLog.Error("shell", ex); }
            return IntPtr.Zero;
        }
        return DefSubclassProc(hWnd, uMsg, wParam, lParam);
    }

    public static void BringToFront(IntPtr hwnd)
    {
        try
        {
            if (IsIconic(hwnd)) ShowWindow(hwnd, 9); // SW_RESTORE
            SetForegroundWindow(hwnd);
        }
        catch { }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        try
        {
            if (_registered) UnregisterHotKey(_hwnd, HotkeyId);
            if (_subclassed) RemoveWindowSubclass(_hwnd, _proc, SubclassId);
        }
        catch { }
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("comctl32.dll", SetLastError = true)]
    private static extern bool SetWindowSubclass(IntPtr hWnd, SubclassProc pfnSubclass, nuint uIdSubclass, IntPtr dwRefData);

    [DllImport("comctl32.dll", SetLastError = true)]
    private static extern bool RemoveWindowSubclass(IntPtr hWnd, SubclassProc pfnSubclass, nuint uIdSubclass);

    [DllImport("comctl32.dll")]
    private static extern IntPtr DefSubclassProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam);
}
