using Hermes.Core.Briefs;
using Hermes.Core.Transcripts;
using Microsoft.UI.Dispatching;

namespace HermesHQ.ViewModels;

public sealed partial class ChatViewModel
{
    private volatile bool _dirty;
    private volatile bool _disposed;
    /// Whether hidden system turns under Presence Mode are currently expanded inline for this open chat.
    private bool _revealSystemTurns;
    private bool _revealArchived;
    private readonly HashSet<string> _expandedFoldRuns = new(StringComparer.Ordinal);

    partial void HandleDividerToggle(string scope);
    partial void HandleArchiveToggle(string scope);
    partial void HandleArchiveClear(string scope);
    partial void HandleTidyChanged(string scope);
    partial void HandleFoldRunToggle(string scope, string runKey);

    private void ObserveChanges()
    {
        _timer.Tick += OnTick;
        Session.Changed += OnChanged;
        ChatDisplaySettings.Changed += OnChanged;
        PresenceMode.Changed += OnPresenceModeChanged;
        PresenceMode.DividerToggleRequested += OnDividerToggleRequested;
        MainChatDeclutter.TidyChanged += OnTidyChanged;
        MainChatDeclutter.ArchiveToggleRequested += OnArchiveToggleRequested;
        MainChatDeclutter.ArchiveClearRequested += OnArchiveClearRequested;
        MainChatDeclutter.FoldRunToggleRequested += OnFoldRunToggleRequested;
    }

    private void OnPresenceModeChanged()
    {
        if (!PresenceMode.IsEnabled) _revealSystemTurns = false;
        OnChanged();
    }

    private void OnDividerToggleRequested(string scope) => HandleDividerToggle(scope);
    private void OnArchiveToggleRequested(string scope) => HandleArchiveToggle(scope);
    private void OnTidyChanged(string scope) => HandleTidyChanged(scope);
    private void OnArchiveClearRequested(string scope) => HandleArchiveClear(scope);
    private void OnFoldRunToggleRequested(string scope, string runKey) => HandleFoldRunToggle(scope, runKey);

    private void OnTick(DispatcherQueueTimer sender, object args) { if (!_disposed) Apply(); }

    private void OnChanged()
    {
        if (_disposed || _dirty) return;
        _dirty = true;
        // A changed notification may have posted this before the UI thread detached the chat.
        _ui.TryEnqueue(() => { if (!_disposed && !_timer.IsRunning) _timer.Start(); });
    }

    public async ValueTask DisposeAsync()
    {
        _disposed = true;
        Session.Changed -= OnChanged;
        ChatDisplaySettings.Changed -= OnChanged;
        PresenceMode.Changed -= OnPresenceModeChanged;
        PresenceMode.DividerToggleRequested -= OnDividerToggleRequested;
        MainChatDeclutter.TidyChanged -= OnTidyChanged;
        MainChatDeclutter.ArchiveToggleRequested -= OnArchiveToggleRequested;
        MainChatDeclutter.ArchiveClearRequested -= OnArchiveClearRequested;
        MainChatDeclutter.FoldRunToggleRequested -= OnFoldRunToggleRequested;
        try { _timer.Tick -= OnTick; }
        finally
        {
            try { _timer.Stop(); }
            finally { await Session.DisposeAsync(); }
        }
    }
}