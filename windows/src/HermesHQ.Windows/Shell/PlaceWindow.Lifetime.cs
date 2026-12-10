namespace HermesHQ.Shell;

/// UI-free lifetime hook so AppShutdown compiles cleanly inside non-WinUI unit tests.
public static class PlaceWindows
{
    public static Func<int>? CloseAll { get; set; }

    public static int CloseAllForQuit() => CloseAll?.Invoke() ?? 0;
}
