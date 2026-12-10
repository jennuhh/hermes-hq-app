using System.Text.Json.Nodes;
using Hermes.Core;
using Hermes.Core.Composer;
using Hermes.Core.Sessions;
using Hermes.Core.Settings;
using Hermes.Core.Tasks;
using HermesHQ.Features.Kanban;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace HermesHQ.Features.Tasks;

/// Deterministic task/goal chat router: every task and goal owns its own dedicated session keyed by id.
/// Opens the linked session if one exists, otherwise creates a dedicated titled session and saves the link;
/// never falls back to a bot's main chat (`BotChatDestination` / `Canonical.OpenId`).
internal static class TaskChatRouter
{
    private static readonly object Gate = new();
    private static readonly HashSet<string> InFlight = new(StringComparer.Ordinal);
    private static bool _storeConfigured;

    private static void EnsureStore()
    {
        if (_storeConfigured) return;
        lock (Gate)
        {
            if (_storeConfigured) return;
            TaskChatLinkCache.ConfigureStore(new JsonFileStore(Path.Combine(AppPaths.Root, "task-chat-links.json")));
            _storeConfigured = true;
        }
    }

    public static void SignedOut(string accountKey)
    {
        EnsureStore();
        TaskChatLinkCache.Purge(accountKey);
    }

    public static Task OpenTaskChatAsync(TodoTask task, TasksStore store, string? note = null, string? directDraft = null, XamlRoot? root = null)
    {
        var key = $"task:{task.Id}";
        var title = TaskChatLinks.SessionTitle(task);
        var uniqueTitle = TaskChatLinks.UniqueSessionTitle(task);
        var (existingDraft, initialDraft) = TaskChatLinks.ResolveTaskDrafts(task, note, directDraft);
        var preferredProfile = task.Helper ?? task.SourceProfile ?? task.CreatedBy;

        return OpenDedicatedAsync(
            key,
            task.Chat,
            title,
            uniqueTitle,
            existingDraft,
            initialDraft,
            preferredProfile,
            chat => store.PatchAsync(task.Id, new JsonObject { ["chat"] = chat.Wire() }),
            root);
    }

    public static Task OpenGoalChatAsync(Goal goal, TasksStore store, string? directDraft = null, string? preferredProfile = null, XamlRoot? root = null)
    {
        var key = $"goal:{goal.Id}";
        var title = TaskChatLinks.GoalSessionTitle(goal);
        var uniqueTitle = TaskChatLinks.UniqueGoalSessionTitle(goal);
        var existingDraft = directDraft ?? "";
        var initialDraft = directDraft ?? TaskChatLinks.OutgoingGoalPrompt(goal);
        var profile = preferredProfile ?? GoalBots.PickPlanner(goal, [.. PageKit.Bots.Select(b => b.Name)]);

        return OpenDedicatedAsync(
            key,
            goal.Chat,
            title,
            uniqueTitle,
            existingDraft,
            initialDraft,
            profile,
            chat => store.PatchGoalAsync(goal.Id, new JsonObject { ["chat"] = chat.Wire() }),
            root);
    }

    private static async Task OpenDedicatedAsync(
        string key,
        TodoChat? serverChat,
        string title,
        string uniqueTitle,
        string existingDraft,
        string initialDraft,
        string? preferredProfile,
        Func<TodoChat, Task<bool>> persistLink,
        XamlRoot? root)
    {
        EnsureStore();

        var client = AppState.Client;
        var accountId = client?.AccountId ?? "";
        var cached = accountId.Length > 0 ? TaskChatLinkCache.Get(accountId, key) : null;
        var linked = serverChat ?? cached;

        if (linked != null)
        {
            if (serverChat != null && accountId.Length > 0)
                TaskChatLinkCache.Remember(accountId, key, serverChat);
            Navigator.Go(new ChatDestination(linked.Profile, linked.SessionId, title, existingDraft));
            return;
        }

        if (client == null)
        {
            await ShowFailureAsync(root, "Couldn’t Open Chat", "Sign in to your gateway to open this dedicated chat.");
            return;
        }

        var flightKey = $"{accountId}|{key}";
        lock (Gate)
        {
            if (!InFlight.Add(flightKey)) return;
        }

        try
        {
            var profile = PickProfile(preferredProfile);
            var parameters = new JsonObject
            {
                ["profile"] = profile,
                ["title"] = uniqueTitle,
                ["follow_profile_config"] = true,
            };
            var created = await SessionCreate.CallAsync(
                client.Rpc.RequestAsync,
                parameters,
                profile,
                TimeSpan.FromSeconds(30)).ConfigureAwait(true);

            if (AppShutdown.Stopping || !ReferenceEquals(AppState.Client, client))
                return;

            var sessionId = created.Text("stored_session_id") ?? created.Text("session_id");
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                await ShowFailureAsync(root, "Couldn’t Open Chat", "The gateway didn’t return a session for this chat.");
                return;
            }

            var made = new TodoChat(profile, sessionId);
            if (accountId.Length > 0) TaskChatLinkCache.Remember(accountId, key, made);
            _ = PersistQuietlyAsync(persistLink, made, key);
            Navigator.Go(new ChatDestination(profile, sessionId, title, initialDraft));
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            if (AppShutdown.Stopping || !ReferenceEquals(AppState.Client, client))
                return;
            AppLog.Note("tasks", $"dedicated chat create failed for {key}: {ex.GetType().Name}");
            await ShowFailureAsync(root, "Couldn’t Open Chat", "Couldn’t start a dedicated chat right now. Please try again.");
        }
        finally
        {
            lock (Gate) InFlight.Remove(flightKey);
        }
    }

    private static string PickProfile(string? preferred)
    {
        var bots = PageKit.Bots;
        if (!string.IsNullOrWhiteSpace(preferred))
        {
            if (bots.Count == 0 || bots.Any(b => string.Equals(b.Name, preferred, StringComparison.Ordinal)))
                return preferred;
        }
        return bots.FirstOrDefault()?.Name ?? "default";
    }

    private static async Task PersistQuietlyAsync(Func<TodoChat, Task<bool>> persistLink, TodoChat chat, string key)
    {
        try { await persistLink(chat).ConfigureAwait(false); }
        catch (Exception ex) { AppLog.Note("tasks", $"chat link patch skipped for {key}: {ex.GetType().Name}"); }
    }

    private static Task ShowFailureAsync(XamlRoot? root, string title, string message) =>
        SafeDialog.ShowAsync(root, new ContentDialog
        {
            Title = title,
            Content = new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap },
            CloseButtonText = "OK",
            DefaultButton = ContentDialogButton.Close,
        });

    public static bool IsTaskSession(string accountId, SessionSummary session)
    {
        EnsureStore();
        return TaskChatLinks.IsTaskOrGoalTitle(session.Title)
            || (!string.IsNullOrEmpty(accountId) && TaskChatLinkCache.HasSession(accountId, session.Id));
    }

    public static async Task ContinueInTaskChatAsync(string profile, string rawTitle, string? contextSnippet, XamlRoot? root)
    {
        EnsureStore();
        var client = AppState.Client;
        if (client == null)
        {
            await ShowFailureAsync(root, "Couldn’t Open Task Chat", "Sign in to your gateway to open a dedicated task chat.");
            return;
        }
        var resolvedProfile = PickProfile(profile);
        var cleanName = string.IsNullOrWhiteSpace(rawTitle) ? "Task" : rawTitle.Trim();
        var title = cleanName.StartsWith("Task:", StringComparison.OrdinalIgnoreCase)
            ? cleanName
            : $"Task: {cleanName}";
        try
        {
            var parameters = new JsonObject
            {
                ["profile"] = resolvedProfile,
                ["title"] = title,
                ["follow_profile_config"] = true,
            };
            var created = await SessionCreate.CallAsync(
                client.Rpc.RequestAsync,
                parameters,
                resolvedProfile,
                TimeSpan.FromSeconds(30)).ConfigureAwait(true);

            if (AppShutdown.Stopping || !ReferenceEquals(AppState.Client, client))
                return;

            var sessionId = created.Text("stored_session_id") ?? created.Text("session_id");
            if (string.IsNullOrWhiteSpace(sessionId))
            {
                await ShowFailureAsync(root, "Couldn’t Open Task Chat", "The gateway didn’t return a session for this chat.");
                return;
            }
            var accountId = client.AccountId;
            if (accountId.Length > 0)
                TaskChatLinkCache.Remember(accountId, $"task-cont:{sessionId}", new TodoChat(resolvedProfile, sessionId));
            Navigator.Go(new ChatDestination(resolvedProfile, sessionId, title, TaskChatLinks.ContinuePrompt(cleanName, contextSnippet)));
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            if (AppShutdown.Stopping || !ReferenceEquals(AppState.Client, client))
                return;
            AppLog.Note("tasks", $"continue in task chat failed: {ex.GetType().Name}");
            await ShowFailureAsync(root, "Couldn’t Open Task Chat", "Couldn’t start a dedicated task chat right now. Please try again.");
        }
    }
}
