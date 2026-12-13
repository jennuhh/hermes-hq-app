using System.Text.Json;
using Hermes.Core;
using Hermes.Core.Briefs;
using Hermes.Core.Chat;
using Hermes.Core.Model;
using Hermes.Core.Rpc;
using Hermes.Core.SelfImprovement;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Shapes;

namespace HermesHQ.Features.SelfImprovement;

/// Self-Improvement feature: tracks completed turns that touched memory/skills, syncs staged
/// proposals from the gateway (`~/.hermes/pending/memory/*.json` or `/api/memory/pending`),
/// badges the sidebar item, and hosts `SelfImprovementPage`.
public static class SelfImprovementFeature
{
    private static bool _registered;

    public static void Register()
    {
        if (_registered) return;
        _registered = true;

        Places.Register("self-improvement", typeof(SelfImprovementPage));

        var place = Places.Get("self-improvement");
        place.Badge = MakeSidebarBadge;
        place.BadgeAccessibility = () =>
        {
            var count = SelfImprovementHub.PendingCount;
            return count > 0 ? $"{count} pending review" : null;
        };

        ChatExtensions.OnOpen.Add(ObserveChat);
        AppState.ClientChanged += SelfImprovementHub.Use;
        if (AppState.Client is { } client) SelfImprovementHub.Use(client);
    }

    private static void ObserveChat(ChatContext ctx)
    {
        var session = ctx.Session;
        void Scan()
        {
            if (AppShutdown.Stopping) return;
            var hit = false;
            foreach (var msg in session.Messages)
            {
                if (msg.IsStreaming || msg.Role != Role.Assistant) continue;
                if (SelfImprovementDetector.Detect(msg) is { } summary)
                {
                    if (SelfImprovementHub.Record(session, msg, summary))
                        hit = true;
                }
            }
            if (hit) _ = SelfImprovementHub.RefreshAsync();
        }

        void OnTurnEnded(bool _) => Scan();
        session.TurnEnded += OnTurnEnded;
        ctx.Closed += () => session.TurnEnded -= OnTurnEnded;
        Scan();
    }

    private static FrameworkElement? MakeSidebarBadge(bool rail)
    {
        var count = SelfImprovementHub.PendingCount;
        if (count <= 0) return null;

        if (rail)
        {
            return new Ellipse
            {
                Width = 8,
                Height = 8,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, -2, -3, 0),
                Fill = ThemeBrushes.Get("AccentFillColorDefaultBrush"),
                IsHitTestVisible = false,
            };
        }

        return new Border
        {
            Background = ThemeBrushes.Get("AccentFillColorDefaultBrush"),
            CornerRadius = new CornerRadius(9),
            Padding = new Thickness(6, 1, 6, 1),
            VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock
            {
                Text = count > 99 ? "99+" : count.ToString(),
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeBrushes.Get("TextOnAccentFillColorPrimaryBrush"),
            },
        };
    }
}

public static class SelfImprovementHub
{
    private const int MaxRecentEntries = 120;
    private static readonly object Gate = new();
    private static readonly JsonSerializerOptions JsonOpts = new() { WriteIndented = true };

    private static HermesClient? _client;
    private static DispatcherQueue? _ui;
    private static List<SelfImprovementProposal> _pending = [];
    private static List<SelfImprovementUpdateEntry> _recentLocal = [];
    private static List<SelfImprovementUpdateEntry> _recentServer = [];
    private static PendingLoadSource _loadSource = PendingLoadSource.Empty;
    private static string? _statusNote;
    private static bool _isLoading;
    private static Task? _inFlight;
    private static DateTimeOffset _lastRefresh = DateTimeOffset.MinValue;

    public static event Action? Changed;

    public static int PendingCount { get { lock (Gate) return _pending.Count; } }
    public static bool IsLoading { get { lock (Gate) return _isLoading; } }
    public static PendingLoadSource LoadSource { get { lock (Gate) return _loadSource; } }
    public static string? StatusNote { get { lock (Gate) return _statusNote; } }

    public static IReadOnlyList<SelfImprovementProposal> Proposals
    {
        get { lock (Gate) return [.. _pending]; }
    }

    public static IReadOnlyList<SelfImprovementUpdateEntry> RecentUpdates
    {
        get
        {
            lock (Gate)
            {
                return [.. _recentServer
                    .Concat(_recentLocal)
                    .GroupBy(e => e.Id, StringComparer.Ordinal)
                    .Select(g => g.First())
                    .OrderByDescending(e => e.At)
                    .Take(MaxRecentEntries)];
            }
        }
    }

    public static void Use(HermesClient? client)
    {
        lock (Gate)
        {
            _ui ??= DispatcherQueue.GetForCurrentThread();
            if (ReferenceEquals(_client, client)) return;
            _client = client;
            _pending = [];
            _recentServer = [];
            _loadSource = client == null ? PendingLoadSource.Offline : PendingLoadSource.Empty;
            _statusNote = null;
            _lastRefresh = DateTimeOffset.MinValue;
            _recentLocal = client == null ? [] : LoadRecentLocked(client.AccountId);
        }
        NotifyChanged();
        if (client != null && client.Rpc.State == ConnectionState.Open)
            _ = RefreshAsync();
    }

    public static bool Record(ChatSession? session, ChatMessage message, SelfImprovementTurnSummary summary)
    {
        if (session == null) return false;
        var entry = new SelfImprovementUpdateEntry(
            Id: $"{session.Profile}:{session.StoredId}:{message.Id}",
            Profile: session.Profile,
            SessionId: session.StoredId,
            SessionTitle: string.IsNullOrWhiteSpace(session.Title) ? "Chat" : session.Title,
            Label: summary.ChipLabel,
            Detail: summary.Detail,
            Kind: summary.Kind,
            At: summary.At ?? DateTimeOffset.UtcNow);

        var added = false;
        lock (Gate)
        {
            if (_client == null || !ReferenceEquals(_client, session.Client)) return false;
            var existingIdx = _recentLocal.FindIndex(e => string.Equals(e.Id, entry.Id, StringComparison.Ordinal));
            if (existingIdx >= 0)
            {
                if (_recentLocal[existingIdx] == entry) return false;
                _recentLocal[existingIdx] = entry;
            }
            else
            {
                _recentLocal.Insert(0, entry);
                if (_recentLocal.Count > MaxRecentEntries)
                    _recentLocal.RemoveRange(MaxRecentEntries, _recentLocal.Count - MaxRecentEntries);
                added = true;
            }
            SaveRecentLocked(session.Client.AccountId, _recentLocal);
        }
        if (added) NotifyChanged();
        return added;
    }

    public static Task RefreshAsync(bool force = false)
    {
        if (AppShutdown.Stopping) return Task.CompletedTask;
        HermesClient? client;
        Task task;
        lock (Gate)
        {
            if (_inFlight != null && !_inFlight.IsCompleted) return _inFlight;
            client = _client ?? AppState.Client;
            if (client == null)
            {
                _pending = [];
                _loadSource = PendingLoadSource.Offline;
                _statusNote = "Connect to a gateway to inspect staged memory proposals.";
                _isLoading = false;
                NotifyChanged();
                return Task.CompletedTask;
            }
            if (!force && DateTimeOffset.UtcNow - _lastRefresh < TimeSpan.FromSeconds(15))
                return Task.CompletedTask;

            _lastRefresh = DateTimeOffset.UtcNow;
            _isLoading = true;
            NotifyChanged();
            task = _inFlight = RunRefreshAsync(client);
        }
        return task;
    }

    private static async Task RunRefreshAsync(HermesClient client)
    {
        try
        {
            if (client.Rpc.State != ConnectionState.Open && client.Rpc.State != ConnectionState.Connecting)
            {
                lock (Gate)
                {
                    if (!ReferenceEquals(_client, client)) return;
                    _loadSource = PendingLoadSource.Offline;
                    _statusNote = "Gateway is offline. Staged proposals will load once connected.";
                }
                return;
            }

            var result = await SelfImprovementWire.LoadPendingAsync(client.Session, CancellationToken.None);
            lock (Gate)
            {
                if (!ReferenceEquals(_client, client)) return;
                _pending = [.. result.Proposals];
                _recentServer = [.. result.ServerRecent];
                _loadSource = result.Source;
                _statusNote = result.Note;
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            AppLog.Error("self-improvement", ex);
            lock (Gate)
            {
                if (!ReferenceEquals(_client, client)) return;
                _loadSource = PendingLoadSource.Error;
                _statusNote = "Couldn't refresh staged proposals from the gateway.";
            }
        }
        finally
        {
            lock (Gate)
            {
                if (ReferenceEquals(_client, client))
                    _isLoading = false;
            }
            NotifyChanged();
        }
    }

    public static async Task<ProposalActionResult> ActOnProposalAsync(SelfImprovementProposal proposal, bool approve)
    {
        HermesClient? client;
        lock (Gate) client = _client ?? AppState.Client;
        if (client == null)
            return new ProposalActionResult(false, false, "Connect to a gateway before approving or discarding proposals.");

        var result = await SelfImprovementWire.ApplyActionAsync(client.Session, proposal, approve, CancellationToken.None);
        if (result.Succeeded)
        {
            lock (Gate)
            {
                if (ReferenceEquals(_client, client))
                {
                    _pending.RemoveAll(p => string.Equals(p.Id, proposal.Id, StringComparison.Ordinal));
                    if (approve)
                    {
                        _recentLocal.Insert(0, new SelfImprovementUpdateEntry(
                            Id: $"approved:{proposal.Id}:{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}",
                            Profile: proposal.Profile ?? "default",
                            SessionId: proposal.SourceSessionId ?? "",
                            SessionTitle: proposal.Title,
                            Label: "Self-improvement review · Proposal approved",
                            Detail: proposal.Content,
                            Kind: SelfImprovementKind.MemoryUpdated,
                            At: DateTimeOffset.UtcNow));
                        if (_recentLocal.Count > MaxRecentEntries)
                            _recentLocal.RemoveRange(MaxRecentEntries, _recentLocal.Count - MaxRecentEntries);
                        SaveRecentLocked(client.AccountId, _recentLocal);
                    }
                }
            }
            NotifyChanged();
            _ = RefreshAsync(force: true);
        }
        return result;
    }

    private static void NotifyChanged()
    {
        if (AppShutdown.Stopping) return;
        Changed?.Invoke();
        if (_ui != null)
            _ui.TryEnqueue(() => { if (!AppShutdown.Stopping) Places.InvalidateBadges(); });
        else
            Places.InvalidateBadges();
    }

    private static string CachePath(string accountId) =>
        System.IO.Path.Combine(AppPaths.Root, "self-improvement", $"recent-{MainChatDeclutter.AccountHash(accountId)}.json");

    private static List<SelfImprovementUpdateEntry> LoadRecentLocked(string accountId)
    {
        try
        {
            var path = CachePath(accountId);
            if (!File.Exists(path)) return [];
            var json = File.ReadAllText(path);
            return JsonSerializer.Deserialize<List<SelfImprovementUpdateEntry>>(json) ?? [];
        }
        catch { return []; }
    }

    private static void SaveRecentLocked(string accountId, List<SelfImprovementUpdateEntry> items)
    {
        try
        {
            var path = CachePath(accountId);
            var dir = System.IO.Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var tmp = path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(items, JsonOpts));
            File.Move(tmp, path, overwrite: true);
        }
        catch { }
    }
}
