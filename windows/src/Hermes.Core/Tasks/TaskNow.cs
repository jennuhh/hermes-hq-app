using System.Text.Json;
using System.Text.RegularExpressions;
using Hermes.Core.Composer;
using Hermes.Core.Sessions;

namespace Hermes.Core.Tasks;

/// Contextual action on a task detail pane (`HermesKit/Pages/Tasks/TaskNow.swift`).
public enum TaskNowKind
{
    Reopen,
    Answer,
    Share,
    OpenLink,
    OpenFile,
    Call,
    AskUpdate,
    AskStart,
    AskHelp,
    MarkDone,
}

public sealed record TaskNowAction(TaskNowKind Kind, string Title, string? Target = null, bool Primary = false);

public sealed record TaskNowPlan(TaskNowAction? Primary, IReadOnlyList<TaskNowAction> Secondary);

/// Chooses the single most helpful "right now" action and quiet secondary actions for a task (`TaskNow.swift` port).
public static partial class TaskNow
{
    [GeneratedRegex(@"(?<!\d)(?:\+\d{1,3}[\s.-]?)?(?:\(\d{3}\)|\d{3})[\s.-]\d{3}[\s.-]\d{4}(?!\d)")]
    private static partial Regex PhoneCandidateRegex();

    [GeneratedRegex(@"https?://\S+", RegexOptions.IgnoreCase)]
    private static partial Regex UrlStripRegex();

    public static TaskNowPlan Pick(TodoTask task, Func<string?, string> botName)
    {
        if (task.IsDone)
        {
            return new TaskNowPlan(
                new TaskNowAction(TaskNowKind.Reopen, "Reopen Task", Primary: true),
                []);
        }

        var secondary = new List<TaskNowAction>();
        TaskNowAction? primary = null;

        var helper = task.Helper;
        var helperName = helper != null ? botName(helper) : null;

        if (task.Status == "needs_you")
        {
            primary = new TaskNowAction(TaskNowKind.Answer, helperName != null ? $"Answer {helperName}" : "Answer Question", Primary: true);
        }
        else if (task.Made.FirstOrDefault(m => m.IsLink && m.LinkUrl != null) is { } link)
        {
            primary = new TaskNowAction(TaskNowKind.OpenLink, $"Open {ShortTitle(link.Title, "Link")}", link.LinkUrl, Primary: true);
        }
        else if (task.Made.FirstOrDefault(m => m.IsFile) is { } file)
        {
            primary = new TaskNowAction(TaskNowKind.OpenFile, $"Open {ShortTitle(file.Title, "File")}", file.Ref, Primary: true);
        }
        else if (Callable(task) is { } number)
        {
            primary = new TaskNowAction(TaskNowKind.Call, $"Call {number}", number, Primary: true);
        }
        else if (helperName != null && task.Status == "working")
        {
            primary = new TaskNowAction(TaskNowKind.AskUpdate, $"Ask {helperName} for Update", helper, Primary: true);
        }
        else if (helperName != null && task.Status == "open")
        {
            primary = new TaskNowAction(TaskNowKind.AskStart, $"Ask {helperName} to Start", helper, Primary: true);
        }
        else if (task.Status == "ready" || task.Offer is { Kept: false })
        {
            primary = new TaskNowAction(TaskNowKind.MarkDone, TasksCopy.MarkDone, Primary: true);
        }
        else
        {
            primary = new TaskNowAction(TaskNowKind.AskHelp, "Ask a Bot for Help", Primary: true);
        }

        // Secondary actions (non-duplicating)
        if (primary.Kind != TaskNowKind.Call && Callable(task) is { } secondaryNumber)
            secondary.Add(new TaskNowAction(TaskNowKind.Call, $"Call {secondaryNumber}", secondaryNumber));
        if (primary.Kind != TaskNowKind.OpenLink && task.Made.FirstOrDefault(m => m.IsLink && m.LinkUrl != null) is { } secLink)
            secondary.Add(new TaskNowAction(TaskNowKind.OpenLink, "Open Link", secLink.LinkUrl));
        if (primary.Kind != TaskNowKind.AskUpdate && helperName != null && task.Status == "working")
            secondary.Add(new TaskNowAction(TaskNowKind.AskUpdate, $"Ask {helperName}", helper));
        if (primary.Kind != TaskNowKind.MarkDone)
            secondary.Add(new TaskNowAction(TaskNowKind.MarkDone, TasksCopy.MarkDone));
        secondary.Add(new TaskNowAction(TaskNowKind.Share, "Copy Summary"));

        return new TaskNowPlan(primary, secondary);
    }

    /// Extracts a callable phone number from a task's title, notes, or notes attachments while ignoring URLs and dates.
    public static string? Callable(TodoTask task)
    {
        var sources = new List<string> { task.Title, task.Notes };
        sources.AddRange(task.Made.Where(m => !m.IsLink && !m.IsFile).Select(m => m.Ref));
        foreach (var raw in sources)
        {
            if (string.IsNullOrWhiteSpace(raw)) continue;
            var cleaned = UrlStripRegex().Replace(raw, " ");
            var match = PhoneCandidateRegex().Match(cleaned);
            if (!match.Success) continue;
            var value = match.Value.Trim();
            var digits = new string(value.Where(char.IsDigit).ToArray());
            if (digits.Length is >= 10 and <= 15) return value;
        }
        return null;
    }

    private static string ShortTitle(string title, string fallback)
    {
        var t = title.Trim();
        if (t.Length == 0) return fallback;
        return t.Length > 28 ? t[..28] + "…" : t;
    }
}

/// Builds titles and context-carrying chat messages for task-linked and goal-linked chats (`TaskPage.swift`).
public static class TaskChatLinks
{
    public static string SessionTitle(TodoTask task)
    {
        var name = task.Title.Trim();
        return name.Length == 0 ? "Task" : $"Task: {name}";
    }

    public static string GoalSessionTitle(Goal goal) => $"Goal: {goal.Shown}";

    /// Unique per-task session title used when creating a dedicated session via `session.create`.
    public static string UniqueSessionTitle(TodoTask task)
    {
        var name = task.Title.Trim();
        var baseTitle = name.Length == 0 ? "Task" : (name.Length > 70 ? name[..69] + "…" : name);
        return AppendShortId($"Task: {baseTitle}", task.Id);
    }

    /// Unique per-goal session title used when creating a dedicated session via `session.create`.
    public static string UniqueGoalSessionTitle(Goal goal)
    {
        var name = goal.Shown.Trim();
        var baseTitle = name.Length == 0 ? "Goal" : (name.Length > 70 ? name[..69] + "…" : name);
        return AppendShortId($"Goal: {baseTitle}", goal.Id);
    }

    private static string AppendShortId(string title, string id)
    {
        var clean = id.Trim();
        if (clean.Length == 0) return title;
        var prefix = clean.Length > 6 ? clean[..6] : clean;
        return $"{title} · {prefix}";
    }

    /// Builds a clean draft prompt carrying the task's context into its linked chat.
    public static string OutgoingTaskPrompt(TodoTask task, string? actionNote = null)
    {
        var lines = new List<string> { $"Regarding task “{(task.Title.Length == 0 ? TasksCopy.Untitled : task.Title)}” (id: {task.Id}):" };
        if (!string.IsNullOrWhiteSpace(task.Notes)) lines.Add(task.Notes.Trim());
        if (!string.IsNullOrWhiteSpace(actionNote)) lines.Add(actionNote.Trim());
        return string.Join("\n\n", lines);
    }

    public static string OutgoingGoalPrompt(Goal goal, string? actionNote = null)
    {
        var lines = new List<string> { $"Regarding goal “{goal.Shown}” (id: {goal.Id}):" };
        if (!string.IsNullOrWhiteSpace(goal.Why)) lines.Add("Why: " + goal.Why.Trim());
        if (!string.IsNullOrWhiteSpace(actionNote)) lines.Add(actionNote.Trim());
        return string.Join("\n\n", lines);
    }

    public static bool IsTaskOrGoalTitle(string? title)
    {
        if (string.IsNullOrWhiteSpace(title)) return false;
        var trimmed = title.TrimStart();
        return trimmed.StartsWith("Task:", StringComparison.OrdinalIgnoreCase)
            || trimmed.StartsWith("Goal:", StringComparison.OrdinalIgnoreCase);
    }

    public static string ContinuePrompt(string title, string? contextSnippet)
    {
        var cleanTitle = string.IsNullOrWhiteSpace(title) ? "Task" : title.Trim();
        var head = $"Continuing task: {cleanTitle}";
        if (string.IsNullOrWhiteSpace(contextSnippet)) return head;
        var clean = string.Join(" ", contextSnippet.Trim().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        if (clean.Length > 400) clean = clean[..399].TrimEnd() + "…";
        return clean.Length == 0 ? head : $"{head}\n\nContext: {clean}";
    }

    /// Resolves drafts for opening a task chat: existing linked chats receive any direct reply/note,
    /// while newly created task chats always preserve full task context via `OutgoingTaskPrompt`.
    public static (string ExistingDraft, string InitialDraft) ResolveTaskDrafts(
        TodoTask task,
        string? note = null,
        string? directDraft = null)
    {
        var existingDraft = directDraft ?? (note != null ? OutgoingTaskPrompt(task, note) : "");
        var initialDraft = OutgoingTaskPrompt(task, note ?? directDraft);
        return (existingDraft, initialDraft);
    }

    public const int MaxSidebarTaskChats = 8;

    /// Filters and caps task sessions for the collapsible sidebar Tasks group.
    public static List<SessionSummary> PickSidebarTaskChats(
        IEnumerable<SessionSummary> taskSessions,
        Func<string, bool> isBotHidden,
        int limit = MaxSidebarTaskChats) =>
        taskSessions
            .Where(s => !s.Archived && !isBotHidden(s.Profile))
            .OrderByDescending(BotChatsUnder.IsActive)
            .ThenByDescending(s => s.LastActive ?? DateTimeOffset.MinValue)
            .Take(Math.Max(0, limit))
            .ToList();
}

/// Device-local fallback cache mapping `task:<id>` / `goal:<id>` to its dedicated `TodoChat` per account
/// so reopening a task whose `chat` patch hasn't echoed back from the gateway yet still lands in the same chat.
public static class TaskChatLinkCache
{
    public const int MaxContinuationEntriesPerAccount = 100;
    private const string ContinuationKeyPrefix = "task-cont:";
    private const string StoreKey = "tasks.chat.links";
    private static readonly object Gate = new();
    private static readonly Dictionary<string, Dictionary<string, (TodoChat Chat, long UpdatedAtMs)>> ByAccount = new(StringComparer.Ordinal);
    private static IKeyValueStore? _store;
    private static bool _loaded;
    private static long _lastStamp;

    public static void ConfigureStore(IKeyValueStore? store)
    {
        lock (Gate)
        {
            _store = store;
            ByAccount.Clear();
            _loaded = false;
            _lastStamp = 0;
        }
    }

    public static TodoChat? Get(string accountId, string key)
    {
        if (string.IsNullOrWhiteSpace(accountId) || string.IsNullOrWhiteSpace(key)) return null;
        lock (Gate)
        {
            EnsureLoadedLocked();
            return ByAccount.TryGetValue(accountId, out var map) && map.TryGetValue(key, out var entry) ? entry.Chat : null;
        }
    }

    public static bool HasSession(string accountId, string sessionId) =>
        FindKeyForSession(accountId, sessionId) != null;

    public static string? FindKeyForSession(string accountId, string sessionId)
    {
        if (string.IsNullOrWhiteSpace(accountId) || string.IsNullOrWhiteSpace(sessionId)) return null;
        lock (Gate)
        {
            EnsureLoadedLocked();
            if (!ByAccount.TryGetValue(accountId, out var map)) return null;
            foreach (var (key, entry) in map)
            {
                if (string.Equals(entry.Chat.SessionId, sessionId, StringComparison.Ordinal))
                    return key;
            }
            return null;
        }
    }

    public static void Remember(string accountId, string key, TodoChat chat)
    {
        if (string.IsNullOrWhiteSpace(accountId) || string.IsNullOrWhiteSpace(key) || string.IsNullOrWhiteSpace(chat.SessionId)) return;
        lock (Gate)
        {
            EnsureLoadedLocked();
            if (!ByAccount.TryGetValue(accountId, out var map))
            {
                map = new Dictionary<string, (TodoChat Chat, long UpdatedAtMs)>(StringComparer.Ordinal);
                ByAccount[accountId] = map;
            }
            map[key] = (chat, NextStampLocked());
            if (key.StartsWith(ContinuationKeyPrefix, StringComparison.Ordinal))
                PruneContinuationsLocked(map);
            SaveLocked();
        }
    }

    public static void Clear(string accountId, string key)
    {
        if (string.IsNullOrWhiteSpace(accountId) || string.IsNullOrWhiteSpace(key)) return;
        lock (Gate)
        {
            EnsureLoadedLocked();
            if (ByAccount.TryGetValue(accountId, out var map) && map.Remove(key))
            {
                if (map.Count == 0) ByAccount.Remove(accountId);
                SaveLocked();
            }
        }
    }

    public static void Purge(string accountId)
    {
        if (string.IsNullOrWhiteSpace(accountId)) return;
        lock (Gate)
        {
            EnsureLoadedLocked();
            if (ByAccount.Remove(accountId))
                SaveLocked();
        }
    }

    private sealed record Entry(string Profile, string SessionId, long UpdatedAtMs = 0);

    private static long NextStampLocked()
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        _lastStamp = Math.Max(now, _lastStamp + 1);
        return _lastStamp;
    }

    private static void PruneContinuationsLocked(Dictionary<string, (TodoChat Chat, long UpdatedAtMs)> map)
    {
        var contCount = 0;
        foreach (var k in map.Keys)
        {
            if (k.StartsWith(ContinuationKeyPrefix, StringComparison.Ordinal))
                contCount++;
        }
        while (contCount > MaxContinuationEntriesPerAccount)
        {
            string? oldestKey = null;
            var oldestStamp = long.MaxValue;
            foreach (var (k, v) in map)
            {
                if (!k.StartsWith(ContinuationKeyPrefix, StringComparison.Ordinal)) continue;
                if (v.UpdatedAtMs < oldestStamp)
                {
                    oldestStamp = v.UpdatedAtMs;
                    oldestKey = k;
                }
            }
            if (oldestKey == null) break;
            map.Remove(oldestKey);
            contCount--;
        }
    }

    private static void EnsureLoadedLocked()
    {
        if (_loaded) return;
        _loaded = true;
        var raw = _store?.Get(StoreKey);
        if (string.IsNullOrWhiteSpace(raw)) return;
        try
        {
            var data = JsonSerializer.Deserialize<Dictionary<string, Dictionary<string, Entry>>>(raw);
            if (data == null) return;
            foreach (var (acct, entries) in data)
            {
                var map = new Dictionary<string, (TodoChat Chat, long UpdatedAtMs)>(StringComparer.Ordinal);
                foreach (var (k, v) in entries)
                {
                    if (!string.IsNullOrWhiteSpace(v.SessionId))
                    {
                        var stamp = v.UpdatedAtMs > 0 ? v.UpdatedAtMs : NextStampLocked();
                        map[k] = (new TodoChat(string.IsNullOrWhiteSpace(v.Profile) ? "default" : v.Profile, v.SessionId), stamp);
                    }
                }
                if (map.Count > 0) ByAccount[acct] = map;
            }
        }
        catch (JsonException) { }
    }

    private static void SaveLocked()
    {
        if (_store == null) return;
        if (ByAccount.Count == 0)
        {
            _store.Set(StoreKey, null);
            return;
        }
        var data = ByAccount.ToDictionary(
            kv => kv.Key,
            kv => kv.Value.ToDictionary(
                e => e.Key,
                e => new Entry(e.Value.Chat.Profile, e.Value.Chat.SessionId, e.Value.UpdatedAtMs),
                StringComparer.Ordinal),
            StringComparer.Ordinal);
        _store.Set(StoreKey, JsonSerializer.Serialize(data));
    }
}
