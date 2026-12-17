using System.Text.Json;
using Hermes.Core;
using Hermes.Core.BotPages;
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

    private static MemorySnapshotStore? _snapshotStore;
    private static IReadOnlyList<ProfileRow> _liveProfiles = [];
    private static string _activeProfile = "default";
    private static string? _hermesHome;
    private static LiveMemoryDocument? _liveUserDoc;
    private static LiveMemoryDocument? _liveMemoryDoc;
    private static LiveMemoryDocument? _liveSoulDoc;
    private static HouseholdStatus? _householdStatus;
    private static Task<HouseholdStatus?>? _statusInFlight;
    private static DateTimeOffset _lastStatusRefresh = DateTimeOffset.MinValue;
    private static IReadOnlyList<HouseholdClaimCard> _householdClaims = [];
    private static readonly Dictionary<string, IReadOnlyList<HouseholdLineageEntry>> LineageCache = new(StringComparer.Ordinal);
    private static bool _isLiveLoading;
    private static string? _liveError;
    private static Task? _liveInFlight;
    private static DateTimeOffset _lastLiveRefresh = DateTimeOffset.MinValue;

    public static event Action? Changed;

    public static int PendingCount { get { lock (Gate) return _pending.Count; } }
    public static bool IsLoading { get { lock (Gate) return _isLoading; } }
    public static PendingLoadSource LoadSource { get { lock (Gate) return _loadSource; } }
    public static string? StatusNote { get { lock (Gate) return _statusNote; } }

    public static IReadOnlyList<ProfileRow> LiveProfiles { get { lock (Gate) return _liveProfiles; } }
    public static string ActiveProfile { get { lock (Gate) return _activeProfile; } }
    public static LiveMemoryDocument? LiveUserDoc { get { lock (Gate) return _liveUserDoc; } }
    public static LiveMemoryDocument? LiveMemoryDoc { get { lock (Gate) return _liveMemoryDoc; } }
    public static LiveMemoryDocument? LiveSoulDoc { get { lock (Gate) return _liveSoulDoc; } }
    public static HouseholdStatus? HouseholdStatus { get { lock (Gate) return _householdStatus; } }
    public static IReadOnlyList<HouseholdClaimCard> HouseholdClaims { get { lock (Gate) return _householdClaims; } }

    public static IReadOnlyList<HouseholdClaimCard> ClaimsForTarget(string target)
    {
        lock (Gate)
            return _householdClaims.Where(c => string.Equals(c.Target, target, StringComparison.OrdinalIgnoreCase)).ToList();
    }

    public static IReadOnlyList<HouseholdLineageEntry>? CachedLineage(string claimId)
    {
        lock (Gate)
            return LineageCache.TryGetValue(claimId, out var list) ? list : null;
    }

    public static async Task<IReadOnlyList<HouseholdLineageEntry>?> LoadClaimLineageAsync(string claimId)
    {
        if (string.IsNullOrWhiteSpace(claimId)) return null;
        HermesClient? client;
        lock (Gate)
        {
            if (LineageCache.TryGetValue(claimId, out var cached)) return cached;
            client = _client ?? AppState.Client;
        }
        if (client == null) return null;
        var loaded = await LimenHouseholdWire.GetLineageAsync(client.Session, claimId, CancellationToken.None);
        if (loaded != null)
        {
            lock (Gate)
            {
                if (ReferenceEquals(_client, client))
                    LineageCache[claimId] = loaded;
            }
            NotifyChanged();
        }
        return loaded;
    }
    public static bool IsLiveLoading { get { lock (Gate) return _isLiveLoading; } }
    public static string? LiveError { get { lock (Gate) return _liveError; } }
    public static IReadOnlyList<MemorySnapshot> Snapshots
    {
        get
        {
            MemorySnapshotStore? store;
            lock (Gate) store = _snapshotStore;
            return store?.List() ?? [];
        }
    }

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
            _snapshotStore = client == null ? null : new MemorySnapshotStore(SnapshotsPath(client.AccountId));
            _liveProfiles = [];
            _activeProfile = "default";
            _hermesHome = null;
            _liveUserDoc = null;
            _liveMemoryDoc = null;
            _liveSoulDoc = null;
            _householdStatus = null;
            _statusInFlight = null;
            _lastStatusRefresh = DateTimeOffset.MinValue;
            _householdClaims = [];
            LineageCache.Clear();
            _isLiveLoading = false;
            _liveError = null;
            _lastLiveRefresh = DateTimeOffset.MinValue;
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
            var hhStatus = await FetchHouseholdStatusAsync(client, force: false);
            lock (Gate)
            {
                if (!ReferenceEquals(_client, client)) return;
                _pending = [.. result.Proposals];
                _recentServer = [.. result.ServerRecent];
                _loadSource = result.Source;
                _statusNote = result.Note;
                _householdStatus = hhStatus;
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

    public static async Task<ProposalActionResult> ActOnProposalAsync(
        SelfImprovementProposal proposal,
        bool approve,
        bool edited = false)
    {
        HermesClient? client;
        string? fallbackSessionId = null;
        string? fallbackProfile = null;
        MemorySnapshotStore? snapshotStore;
        string activeProfile;
        lock (Gate)
        {
            client = _client ?? AppState.Client;
            snapshotStore = _snapshotStore;
            activeProfile = _activeProfile;
            var recentMatch = _recentLocal.FirstOrDefault(e =>
                !string.IsNullOrWhiteSpace(e.SessionId)
                && (string.IsNullOrWhiteSpace(proposal.Profile)
                    || string.Equals(e.Profile, proposal.Profile, StringComparison.OrdinalIgnoreCase)))
                ?? _recentLocal.FirstOrDefault(e => !string.IsNullOrWhiteSpace(e.SessionId));
            if (recentMatch != null)
            {
                fallbackSessionId = recentMatch.SessionId;
                fallbackProfile = recentMatch.Profile;
            }
        }
        if (client == null)
            return new ProposalActionResult(false, false, "Connect to a gateway before approving or discarding proposals.");

        var result = await SelfImprovementWire.ApplyActionAsync(
            client,
            proposal,
            approve,
            fallbackSessionId,
            fallbackProfile,
            forceFilesystemApply: edited,
            ct: CancellationToken.None);

        if (result.AppliedChanges is { Count: > 0 } deltas && snapshotStore != null)
        {
            var reason = edited
                ? $"Approved edited proposal {proposal.Id}"
                : $"Approved proposal {proposal.Id}";
            var snapProfile = !string.IsNullOrWhiteSpace(proposal.Profile) ? proposal.Profile : activeProfile;
            foreach (var delta in deltas)
            {
                if (!string.Equals(delta.BeforeContent, delta.AfterContent, StringComparison.Ordinal))
                    snapshotStore.Record(delta.FileName, delta.GatewayPath, snapProfile, reason, delta.BeforeContent, delta.AfterContent);
            }
        }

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
                            Label: edited ? "Self-improvement review · Edited proposal approved" : "Self-improvement review · Proposal approved",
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
            if (approve) _ = RefreshLiveMemoryAsync(force: true);
        }
        return result;
    }

    public static Task RefreshLiveMemoryAsync(string? profile = null, bool force = false)
    {
        if (AppShutdown.Stopping) return Task.CompletedTask;
        HermesClient? client;
        string? targetProfile;
        string? homeHint;
        Task task;
        lock (Gate)
        {
            client = _client ?? AppState.Client;
            if (client == null)
            {
                _liveError = "Connect to a gateway to inspect live memory files.";
                _isLiveLoading = false;
                NotifyChanged();
                return Task.CompletedTask;
            }
            var profileChanged = !string.IsNullOrWhiteSpace(profile)
                && !string.Equals(profile.Trim(), _activeProfile, StringComparison.OrdinalIgnoreCase);
            if (!force && !profileChanged && _liveInFlight != null && !_liveInFlight.IsCompleted)
                return _liveInFlight;
            if (!force && !profileChanged && _liveUserDoc != null && DateTimeOffset.UtcNow - _lastLiveRefresh < TimeSpan.FromSeconds(15))
                return Task.CompletedTask;

            targetProfile = !string.IsNullOrWhiteSpace(profile) ? profile.Trim() : _activeProfile;
            homeHint = profileChanged ? null
                : _hermesHome ?? _pending.Select(p => MemoryProposalApplier.DeriveHermesHome(p.FilePath)).FirstOrDefault(h => !string.IsNullOrWhiteSpace(h));
            _lastLiveRefresh = DateTimeOffset.UtcNow;
            _isLiveLoading = true;
            _liveError = null;
            NotifyChanged();
            task = _liveInFlight = RunRefreshLiveMemoryAsync(client, targetProfile, homeHint);
        }
        return task;
    }

    private static Task<HouseholdStatus?> FetchHouseholdStatusAsync(HermesClient client, bool force)
    {
        lock (Gate)
        {
            if (!force && _statusInFlight != null && !_statusInFlight.IsCompleted)
                return _statusInFlight;
            if (!force && _householdStatus != null && DateTimeOffset.UtcNow - _lastStatusRefresh < TimeSpan.FromSeconds(10))
                return Task.FromResult<HouseholdStatus?>(_householdStatus);

            _lastStatusRefresh = DateTimeOffset.UtcNow;
            var task = LimenHouseholdWire.GetStatusAsync(client.Session, CancellationToken.None);
            _statusInFlight = task;
            return task;
        }
    }

    private static async Task RunRefreshLiveMemoryAsync(HermesClient client, string? targetProfile, string? homeHint)
    {
        try
        {
            var liveTask = LiveMemoryWire.LoadAsync(client.Session, targetProfile, homeHint, CancellationToken.None);
            var statusTask = FetchHouseholdStatusAsync(client, force: false);
            var claimsTask = LimenHouseholdWire.GetClaimsAsync(client.Session, "all", CancellationToken.None);
            await Task.WhenAll(liveTask, statusTask, claimsTask);

            var res = liveTask.Result;
            var hhStatus = statusTask.Result;
            var hhClaims = claimsTask.Result;
            lock (Gate)
            {
                if (!ReferenceEquals(_client, client)) return;
                _liveProfiles = res.Profiles;
                _activeProfile = res.ActiveProfile;
                _hermesHome = res.HermesHome;
                _liveUserDoc = res.UserDoc;
                _liveMemoryDoc = res.MemoryDoc;
                _liveSoulDoc = res.SoulDoc;
                _liveError = res.Error;
                _householdStatus = hhStatus;
                _householdClaims = hhClaims ?? [];
                LineageCache.Clear();
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            AppLog.Error("self-improvement-live", ex);
            lock (Gate)
            {
                if (!ReferenceEquals(_client, client)) return;
                _liveError = "Couldn't load live memory files from the gateway.";
            }
        }
        finally
        {
            lock (Gate)
            {
                if (ReferenceEquals(_client, client))
                    _isLiveLoading = false;
            }
            NotifyChanged();
        }
    }

    public static async Task<(bool Ok, string Message)> SaveLiveDocumentAsync(
        LiveMemoryDocument doc,
        string newContent,
        string reason)
    {
        HermesClient? client;
        MemorySnapshotStore? snapshotStore;
        bool isLedgerProjection;
        lock (Gate)
        {
            client = _client ?? AppState.Client;
            snapshotStore = _snapshotStore;
            isLedgerProjection = _householdStatus != null
                && (doc.FileName.Equals("USER.md", StringComparison.OrdinalIgnoreCase)
                    || doc.FileName.Equals("MEMORY.md", StringComparison.OrdinalIgnoreCase));
        }
        if (client == null)
            return (false, "Connect to a gateway before saving memory files.");
        if (isLedgerProjection)
            return (false, $"{doc.FileName} is a claims ledger projection. Direct .md file writes are blocked so hourly drift-remedy cannot revert changes.");

        var previous = doc.Content;
        var (ok, message) = await LiveMemoryWire.SaveAsync(client.Session, doc, newContent, CancellationToken.None);
        if (ok)
        {
            if (snapshotStore != null && !string.Equals(previous, newContent, StringComparison.Ordinal))
                snapshotStore.Record(doc.FileName, doc.GatewayPath, doc.Profile, reason, previous, newContent);

            var updated = doc with { Content = newContent, Exists = true };
            lock (Gate)
            {
                if (ReferenceEquals(_client, client))
                {
                    if (doc.FileName.Equals("USER.md", StringComparison.OrdinalIgnoreCase)) _liveUserDoc = updated;
                    else if (doc.FileName.Equals("MEMORY.md", StringComparison.OrdinalIgnoreCase)) _liveMemoryDoc = updated;
                    else if (doc.FileName.Equals("SOUL.md", StringComparison.OrdinalIgnoreCase)) _liveSoulDoc = updated;
                }
            }
            NotifyChanged();
        }
        return (ok, message);
    }

    public static async Task<(bool Ok, string Message)> RestoreSnapshotAsync(MemorySnapshot snapshot)
    {
        HermesClient? client;
        MemorySnapshotStore? snapshotStore;
        LiveMemoryDocument? currentDoc = null;
        lock (Gate)
        {
            client = _client ?? AppState.Client;
            snapshotStore = _snapshotStore;
            if (string.Equals(_activeProfile, snapshot.Profile, StringComparison.OrdinalIgnoreCase))
            {
                currentDoc = snapshot.FileName.ToUpperInvariant() switch
                {
                    "USER.MD" => _liveUserDoc,
                    "MEMORY.MD" => _liveMemoryDoc,
                    "SOUL.MD" => _liveSoulDoc,
                    _ => null,
                };
            }
        }
        if (client == null)
            return (false, "Connect to a gateway before restoring a snapshot.");

        var docToWrite = currentDoc ?? new LiveMemoryDocument(
            snapshot.Profile,
            snapshot.FileName,
            snapshot.GatewayPath,
            snapshot.AfterContent,
            CharLimit: null,
            Exists: true);

        var currentBeforeRollback = currentDoc?.Content ?? snapshot.AfterContent;
        var (ok, message) = await LiveMemoryWire.SaveAsync(client.Session, docToWrite, snapshot.BeforeContent, CancellationToken.None);
        if (ok)
        {
            if (snapshotStore != null && !string.Equals(currentBeforeRollback, snapshot.BeforeContent, StringComparison.Ordinal))
            {
                snapshotStore.Record(
                    snapshot.FileName,
                    snapshot.GatewayPath,
                    snapshot.Profile,
                    $"Restored {snapshot.FileName} to snapshot from {snapshot.CreatedAt.ToLocalTime():g}",
                    currentBeforeRollback,
                    snapshot.BeforeContent);
            }
            _ = RefreshLiveMemoryAsync(snapshot.Profile, force: true);
            NotifyChanged();
            return (true, $"Restored {snapshot.FileName} to the previous version.");
        }
        return (false, message);
    }

    public static void DeleteSnapshot(string id)
    {
        MemorySnapshotStore? store;
        lock (Gate) store = _snapshotStore;
        if (store?.Delete(id) == true) NotifyChanged();
    }

    private static string SnapshotsPath(string accountId) =>
        System.IO.Path.Combine(AppPaths.Root, "self-improvement", $"snapshots-{MainChatDeclutter.AccountHash(accountId)}.json");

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
