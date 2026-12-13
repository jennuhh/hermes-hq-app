using Hermes.Core.Jobs;
using Hermes.Core.Model;

namespace Hermes.Core.Briefs;

/// Syncs scheduled cron outputs (run documents, chat-backed runs, Cron Inbox deliveries, and stub chat briefs)
/// from the gateway into `BriefsStore`.
public sealed class BriefsGatewaySync
{
    private const int MaxJobsToSync = 25;
    private const int MaxRunsPerJob = 5;
    private const int MaxAutoFullBodyJobs = 12;
    private const int MaxInboxFullBody = 5;
    private const int MaxStubSessionsToUpgrade = 5;
    private const int MaxConcurrency = 4;

    private readonly HermesClient _client;
    private readonly JobsApi _jobsApi;
    private readonly IJobRunDocumentSource _docSource;

    public BriefsGatewaySync(
        HermesClient client,
        JobsApi? jobsApi = null,
        IJobRunDocumentSource? docSource = null)
    {
        _client = client;
        _jobsApi = jobsApi ?? new JobsApi(client.Session);
        _docSource = docSource ?? new GatewayJobRunDocumentSource(client.Session);
    }

    public async Task SyncAsync(BriefsStore store, CancellationToken ct = default)
    {
        var existing = store.SnapshotEntries();
        var byId = existing.ToDictionary(e => e.Id, StringComparer.Ordinal);
        var lastSync = store.LastSyncedAtUtc;
        var initialBackfill = lastSync == null;

        await UpgradeStubSessionsAsync(store, existing, ct).ConfigureAwait(false);

        var fullBodyTargets = new List<BriefEntry>();
        var seenTargets = new HashSet<string>(StringComparer.Ordinal);

        void QueueFullBody(BriefEntry entry)
        {
            if (entry.IsFullBody) return;
            if (byId.TryGetValue(entry.Id, out var prev) && prev.IsFullBody && !string.IsNullOrWhiteSpace(prev.Body))
                return;
            if (seenTargets.Add(entry.Id))
                fullBodyTargets.Add(entry);
        }

        var inboxEntries = await SyncInboxAsync(store, initialBackfill, ct).ConfigureAwait(false);
        foreach (var entry in inboxEntries.OrderByDescending(e => e.Timestamp).Take(MaxInboxFullBody))
            QueueFullBody(entry);

        var runEntriesForAutoLoad = await SyncJobsAndRunsAsync(store, initialBackfill, lastSync, ct).ConfigureAwait(false);
        foreach (var entry in runEntriesForAutoLoad.Take(MaxAutoFullBodyJobs))
            QueueFullBody(entry);

        if (fullBodyTargets.Count > 0)
        {
            using var gate = new SemaphoreSlim(MaxConcurrency, MaxConcurrency);
            var tasks = fullBodyTargets.Select(async entry =>
            {
                await gate.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    await LoadFullBodyAsync(store, entry, ct).ConfigureAwait(false);
                }
                catch (Exception) when (!ct.IsCancellationRequested)
                {
                    // Per-entry fetch failure should not abort the rest of the sync.
                }
                finally
                {
                    gate.Release();
                }
            });
            await Task.WhenAll(tasks).ConfigureAwait(false);
        }

        store.MarkSynced(DateTimeOffset.UtcNow);
    }

    public async Task<bool> LoadFullBodyAsync(BriefsStore store, BriefEntry entry, CancellationToken ct = default)
    {
        string body;
        if (!string.IsNullOrWhiteSpace(entry.DocumentPath))
        {
            var bytes = await _docSource.ReadAsync(entry.DocumentPath, entry.Profile, ct).ConfigureAwait(false);
            var text = JobRunDocument.Text(bytes);
            body = BriefParser.ExtractResponseFromRunDocument(text);
        }
        else if (!string.IsNullOrWhiteSpace(entry.SessionId))
        {
            var page = await _client.HistoryAsync(entry.Profile, entry.SessionId, limit: 20, offset: 0, ct: ct).ConfigureAwait(false);
            body = BriefParser.ExtractAssistantBrief(page.Messages);
        }
        else
        {
            return false;
        }

        var updated = !string.IsNullOrWhiteSpace(body)
            ? entry with { Body = body, IsFullBody = true }
            : entry with { IsFullBody = true };
        store.UpsertGatewayEntries([updated], markAsReadIfNew: false);
        return true;
    }

    private async Task UpgradeStubSessionsAsync(BriefsStore store, IReadOnlyList<BriefEntry> existing, CancellationToken ct)
    {
        var stubSessions = existing
            .Where(e => e.JobId == null && e.DocumentPath == null && !string.IsNullOrWhiteSpace(e.SessionId) && e.Body.Length <= 40)
            .Select(e => (Profile: string.IsNullOrWhiteSpace(e.Profile) ? "default" : e.Profile, e.SessionId))
            .Distinct()
            .Take(MaxStubSessionsToUpgrade)
            .ToList();

        foreach (var (profile, sessionId) in stubSessions)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var page = await _client.HistoryAsync(profile, sessionId, limit: 40, offset: 0, ct: ct).ConfigureAwait(false);
                var proj = TranscriptFilter.Project(
                    page.Messages,
                    $"{profile}|{sessionId}",
                    presenceMode: false,
                    revealSystemTurns: false);
                if (proj.RoutedBriefs.Count > 0)
                    store.Ingest(profile, sessionId, proj.RoutedBriefs);
            }
            catch (Exception) when (!ct.IsCancellationRequested)
            {
                // Best-effort upgrade for older stub entries.
            }
        }
    }

    private async Task<List<BriefEntry>> SyncInboxAsync(BriefsStore store, bool initialBackfill, CancellationToken ct)
    {
        CronInboxPage page;
        try
        {
            page = await CronInboxApi.ListAsync(_client.Rpc, profile: null, limit: 50, ct: ct).ConfigureAwait(false);
        }
        catch (Exception) when (!ct.IsCancellationRequested)
        {
            return [];
        }

        if (page.Unsupported || page.Items.Count == 0) return [];

        var readEntries = new List<BriefEntry>();
        var unreadEntries = new List<BriefEntry>();
        var all = new List<BriefEntry>(page.Items.Count);

        foreach (var item in page.Items)
        {
            var entry = new BriefEntry(
                Id: $"inbox|{item.Profile}|{item.SessionId}",
                JobName: item.JobName,
                Body: JobWords.RunPreview(item.Preview),
                Timestamp: item.DeliveredAt > 0 ? item.DeliveredDate : DateTimeOffset.UtcNow,
                Profile: item.Profile,
                SessionId: item.SessionId,
                JobId: item.JobId,
                DocumentPath: null,
                IsFullBody: false);
            all.Add(entry);
            if (initialBackfill || !item.Unread) readEntries.Add(entry);
            else unreadEntries.Add(entry);
        }

        if (readEntries.Count > 0) store.UpsertGatewayEntries(readEntries, markAsReadIfNew: true);
        if (unreadEntries.Count > 0) store.UpsertGatewayEntries(unreadEntries, markAsReadIfNew: false);
        return all;
    }

    private async Task<List<BriefEntry>> SyncJobsAndRunsAsync(
        BriefsStore store,
        bool initialBackfill,
        DateTimeOffset? lastSync,
        CancellationToken ct)
    {
        List<CronJob> jobs;
        try
        {
            jobs = await _jobsApi.ListAsync("all", ct).ConfigureAwait(false);
        }
        catch (Exception) when (!ct.IsCancellationRequested)
        {
            return [];
        }

        if (jobs.Count == 0) return [];

        var casing = JobWords.KnownWordCasing(jobs.Select(JobWords.JobTitle));
        var recentJobs = jobs
            .Select(j => (Job: j, LastRunAt: PagesDate.Parse(j.LastRunAt, TimeZoneInfo.Utc)))
            .Where(x => x.LastRunAt.HasValue)
            .OrderByDescending(x => x.LastRunAt!.Value)
            .Take(MaxJobsToSync)
            .ToList();

        if (recentJobs.Count == 0) return [];

        var perJobResults = new (int Order, List<BriefEntry> Entries)[recentJobs.Count];
        using var gate = new SemaphoreSlim(MaxConcurrency, MaxConcurrency);

        var fetchTasks = recentJobs.Select(async (item, index) =>
        {
            await gate.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                var runs = await _jobsApi.RunsAsync(item.Job.Id, item.Job.Owner, ct).ConfigureAwait(false);
                var jobTitle = JobWords.HumanJobTitle(JobWords.JobTitle(item.Job), casing);
                var fallbackAt = item.LastRunAt!.Value;

                var orderedRuns = runs
                    .OrderByDescending(r => r.EndedAt ?? r.LastActive ?? r.StartedAt ?? 0)
                    .Take(MaxRunsPerJob);

                var entries = new List<BriefEntry>();
                foreach (var run in orderedRuns)
                {
                    var owner = run.Profile is { Length: > 0 } p ? p : item.Job.Owner;
                    var sec = run.EndedAt ?? run.LastActive ?? run.StartedAt;
                    var ts = sec is { } s and > 0
                        ? DateTimeOffset.FromUnixTimeMilliseconds((long)(s * 1000))
                        : fallbackAt;
                    var docPath = JobRunDocument.Opening(item.Job, run, jobTitle)?.Path;
                    var sessionId = run.Opens is RunOpens.Chat ? run.Id : "";
                    var preview = JobWords.RunPreview(run.Preview);
                    if (string.IsNullOrWhiteSpace(preview))
                        preview = JobWords.CronRunLabel(run).Detail;
                    if (string.IsNullOrWhiteSpace(docPath) && string.IsNullOrWhiteSpace(sessionId) && string.IsNullOrWhiteSpace(preview))
                        continue;

                    var isFullBody = string.IsNullOrEmpty(docPath) && string.IsNullOrEmpty(sessionId);
                    entries.Add(new BriefEntry(
                        Id: $"run|{owner}|{item.Job.Id}|{run.Id}",
                        JobName: jobTitle,
                        Body: preview,
                        Timestamp: ts,
                        Profile: owner,
                        SessionId: sessionId,
                        JobId: item.Job.Id,
                        DocumentPath: docPath,
                        IsFullBody: isFullBody));
                }
                perJobResults[index] = (index, entries);
            }
            catch (Exception) when (!ct.IsCancellationRequested)
            {
                perJobResults[index] = (index, []);
            }
            finally
            {
                gate.Release();
            }
        });

        await Task.WhenAll(fetchTasks).ConfigureAwait(false);

        var readEntries = new List<BriefEntry>();
        var unreadEntries = new List<BriefEntry>();
        var latestRunPerJob = new List<BriefEntry>();

        foreach (var (_, entries) in perJobResults.OrderBy(r => r.Order))
        {
            if (entries.Count == 0) continue;
            latestRunPerJob.Add(entries[0]);
            foreach (var entry in entries)
            {
                if (initialBackfill || (lastSync is { } ls && entry.Timestamp <= ls))
                    readEntries.Add(entry);
                else
                    unreadEntries.Add(entry);
            }
        }

        if (readEntries.Count > 0) store.UpsertGatewayEntries(readEntries, markAsReadIfNew: true);
        if (unreadEntries.Count > 0) store.UpsertGatewayEntries(unreadEntries, markAsReadIfNew: false);

        return latestRunPerJob;
    }
}
