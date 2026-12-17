using System.Runtime.InteropServices;

namespace HermesHQ.Services;

/// Registers system-wide Windows hotkeys on the main window HWND:
/// - Ctrl+Alt+H: Summon Hermes HQ to the front
/// - Ctrl+Shift+Space: Toggle the floating Quick-Ask overlay
/// - Ctrl+Alt+S: Capture a region screenshot directly into Quick-Ask or the open chat
/// - Ctrl+Alt+W: Toggle the Limen Corner Widget
internal sealed class GlobalHotkey : IDisposable
{
    private const int SummonId = 0x4848;      // 'HH'
    private const int QuickAskId = 0x4851;    // 'HQ'
    private const int RegionSnipId = 0x4853;  // 'HS'
    private const int CornerWidgetId = 0x4857; // 'HW'

    private const uint ModAlt = 0x0001;
    private const uint ModControl = 0x0002;
    private const uint ModShift = 0x0004;
    private const uint ModNoRepeat = 0x4000;

    private const uint VkH = 0x48;
    private const uint VkS = 0x53;
    private const uint VkW = 0x57;
    private const uint VkSpace = 0x20;
    private const uint WmHotkey = 0x0312;
    private const nuint SubclassId = 0x4848;

    private readonly IntPtr _hwnd;
    private readonly Dictionary<int, Action> _handlers = [];
    private readonly List<int> _registeredIds = [];
    private readonly SubclassProc _proc;
    private bool _subclassed;
    private bool _disposed;

    private delegate IntPtr SubclassProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam, nuint uIdSubclass, IntPtr dwRefData);

    public GlobalHotkey(
        IntPtr hwnd,
        Action onSummon,
        Action? onQuickAsk = null,
        Action? onRegionCapture = null,
        Action? onCornerWidget = null)
    {
        _hwnd = hwnd;
        _proc = OnMessage;
        try
        {
            if (SetWindowSubclass(_hwnd, _proc, SubclassId, IntPtr.Zero))
                _subclassed = true;

            TryRegister(SummonId, ModControl | ModAlt | ModNoRepeat, VkH, onSummon, "Ctrl+Alt+H (summon)");
            if (onQuickAsk != null)
                TryRegister(QuickAskId, ModControl | ModShift | ModNoRepeat, VkSpace, onQuickAsk, "Ctrl+Shift+Space (quick ask)");
            if (onRegionCapture != null)
                TryRegister(RegionSnipId, ModControl | ModAlt | ModNoRepeat, VkS, onRegionCapture, "Ctrl+Alt+S (region capture)");
            if (onCornerWidget != null)
                TryRegister(CornerWidgetId, ModControl | ModAlt | ModNoRepeat, VkW, onCornerWidget, "Ctrl+Alt+W (corner widget)");
        }
        catch (Exception ex)
        {
            AppLog.Note("shell", $"global hotkey unavailable: {ex.GetType().Name}");
        }
    }

    private void TryRegister(int id, uint modifiers, uint vk, Action handler, string label)
    {
        if (RegisterHotKey(_hwnd, id, modifiers, vk))
        {
            _registeredIds.Add(id);
            _handlers[id] = handler;
            AppLog.Note("shell", $"global hotkey registered: {label}");
        }
        else
        {
            AppLog.Note("shell", $"global hotkey unavailable (already in use?): {label}");
        }
    }

    private IntPtr OnMessage(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam, nuint uIdSubclass, IntPtr dwRefData)
    {
        if (uMsg == WmHotkey && _handlers.TryGetValue(wParam.ToInt32(), out var action))
        {
            try { action(); }
            catch (Exception ex) { AppLog.Error("shell", ex); }
            return IntPtr.Zero;
        }
        return DefSubclassProc(hWnd, uMsg, wParam, lParam);
    }

    public static bool IsForeground(IntPtr hwnd)
    {
        try { return GetForegroundWindow() == hwnd; }
        catch { return false; }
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
            foreach (var id in _registeredIds)
                UnregisterHotKey(_hwnd, id);
            _registeredIds.Clear();
            _handlers.Clear();
            if (_subclassed) RemoveWindowSubclass(_hwnd, _proc, SubclassId);
        }
        catch { }
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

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
