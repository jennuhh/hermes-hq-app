using Hermes.Core.Bots;
using Hermes.Core.Coding;
using Hermes.Core.Sessions;
using Hermes.Core.Workspace;
using WorkingRing = Hermes.Core.Settings.WorkingRing;
using DensitySizes = Hermes.Core.Settings.DensitySizes;
using ThemeService = HermesHQ.Features.Settings.ThemeService;
using HermesHQ.Controls;
using HermesHQ.Features.Bots;
using HermesHQ.Features.Coding;
using HermesHQ.Features.Sessions;
using HermesHQ.Shell;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Navigation;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;

namespace HermesHQ.Pages;

/// Sessions (App/Sessions, the Mac's sessions pane): the Chats | Projects switch, the bot (or project) scope, the
/// Needs You, Working and New counts, Filter & Sort, the filter strip, the groups (Pinned, the days, statuses, projects, bots), a
/// project's page (Pinned, Active, Done), search, and the picked chat beside the list. A failed scan says Retry, never
/// "No sessions" (spec 02 §9.1); background runs stay off unless Show › Background Runs.
public sealed partial class SessionsPage : Page, IKeyRefreshing
{
    private ListsHub? _hub;
    private SessionActions? _actions;
    private CodingStore? _codingStore;
    private string? _openId;
    private string? _openProfile;
    private string? _openSessionId;
    private string? _openLineageRoot;
    private string _query = "";
    private string? _pageKey;
    private string? _pageBot;
    private string? _placeholderDetail;
    private (string Query, double Offset, string Key)? _projectReturn;
    private sealed record VirtualRow(Row Model, string Signature, bool First, bool Last);
    private readonly System.Collections.ObjectModel.ObservableCollection<VirtualRow> _rows = [];
    private string? _lastModeSignature;
    private string? _lastHeaderSignature;

    private abstract record Row;
    private sealed record HeaderRow(SessionGroup Group) : Row;
    private sealed record ChatRow(SessionSummary Chat, bool Recent, bool YesterdayGroup = false) : Row;
    private sealed record MoreRow(SessionGroup Group) : Row;
    private sealed record ProjectRow(SessionGroup Group) : Row
    {
        public string Key => SessionListPipeline.ProjectKey(Group.Id)!;
    }

    private const string ListHiddenKey = "hqn.sessions.listHidden";
    private const string ListWidthKey = "hqn.sessions.listWidth";
    private bool _listHidden;
    private bool _draggingList;
    private double _listDragStartX, _listDragStartWidth;

    internal ChatPage? OpenChatPage => ChatFrame.Content as ChatPage;

    public SessionsPage()
    {
        InitializeComponent();
        HermesHQ.Shell.PageBar.Title(BarTitle, "sessions");   // [WIN-49] the Mac's page-title token
        ChatPlaceholder.Children.Add(DetailPlaceholder.Make("No Chat Open", "Choose a chat from the list."));
        _listHidden = HermesHQ.Features.Transcript.FilePreferences.Shared.Get(ListHiddenKey) == "true";
        ApplyListVisibility();
        SessionList.ItemsSource = _rows;
        SessionList.ElementPrepared += (_, args) =>
        {
            if (args.Element is Border holder && Store is { } store) PrepareRow(holder, _rows[args.Index], store);
        };
        SessionList.ElementClearing += (_, args) =>
        {
            if (args.Element is not Border holder) return;
            HermesHQ.Services.UiTree.DeactivateProgressRings(holder);
            holder.Child = null;
        };
    }

    private static double SavedListWidth()
    {
        var raw = HermesHQ.Features.Transcript.FilePreferences.Shared.Get(ListWidthKey);
        return double.TryParse(raw, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var w)
            ? Math.Clamp(w, 280, 540) : 360;
    }

    private void ToggleListPane_Click(object sender, RoutedEventArgs e)
    {
        _listHidden = !_listHidden;
        HermesHQ.Features.Transcript.FilePreferences.Shared.Set(ListHiddenKey, _listHidden ? "true" : null);
        ApplyListVisibility();
    }

    private void ApplyListVisibility()
    {
        if (_listHidden)
        {
            ListColumn.MinWidth = 0;
            ListColumn.Width = new GridLength(0);
            ListPane.Visibility = Visibility.Collapsed;
            ListGrip.Visibility = Visibility.Collapsed;
            ShowListButton.Visibility = Visibility.Visible;
        }
        else
        {
            ListColumn.MinWidth = 280;
            ListColumn.Width = new GridLength(SavedListWidth());
            ListPane.Visibility = Visibility.Visible;
            ListGrip.Visibility = Visibility.Visible;
            ShowListButton.Visibility = Visibility.Collapsed;
        }
    }

    private void ListGrip_PointerPressed(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (_listHidden) return;
        _draggingList = true;
        _listDragStartX = e.GetCurrentPoint(this).Position.X;
        _listDragStartWidth = ListColumn.ActualWidth > 0 ? ListColumn.ActualWidth : SavedListWidth();
        ListGrip.CapturePointer(e.Pointer);
        e.Handled = true;
    }

    private void ListGrip_PointerMoved(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (!_draggingList) return;
        var dx = e.GetCurrentPoint(this).Position.X - _listDragStartX;
        var next = Math.Clamp(_listDragStartWidth + dx, 280, 540);
        ListColumn.Width = new GridLength(next);
        e.Handled = true;
    }

    private void ListGrip_PointerReleased(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e) => EndListDrag(e.Pointer);
    private void ListGrip_PointerCaptureLost(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e) => EndListDrag(null);

    private void EndListDrag(Microsoft.UI.Xaml.Input.Pointer? pointer)
    {
        if (!_draggingList) return;
        _draggingList = false;
        if (pointer != null) ListGrip.ReleasePointerCapture(pointer);
        var w = Math.Clamp(ListColumn.ActualWidth, 280, 540);
        HermesHQ.Features.Transcript.FilePreferences.Shared.Set(ListWidthKey, Math.Round(w).ToString(System.Globalization.CultureInfo.InvariantCulture));
    }

    private SessionStore? Store => _hub?.Sessions;

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        _hub = ListsHub.Current;
        if (_hub == null) return;
        _lastModeSignature = null;
        _lastHeaderSignature = null;
        _projectReturn = null;
        _pageKey = _pageBot = null;
        _rows.Clear();
        _actions = new SessionActions(_hub, () => XamlRoot, PillHost);
        _codingStore = CodingFeature.GetStore();
        _codingStore.Changed += OnCodingChanged;
        _hub.Changed += Rebuild;
        ChatPage.SessionIdRotated += OnSessionIdRotated;
        WorkingRing.Changed += OnWorkingRing;
        DensitySizes.Changed += OnDensity;
        ThemeService.Changed += OnThemeChanged;
        // View Sessions / "N more" open here with that bot's chip picked.
        if (e.Parameter is PlaceArgs { Argument: string bot })
        {
            if (_hub.Sessions.Prefs.Pills == SessionPills.Projects) _hub.Sessions.ApplyFilter(new(SessionFilterActionKind.Group, SessionGroupBy.Date), bot);
            _hub.Sessions.BotFilter = bot;
        }
        if (e.Parameter is PlaceArgs { Argument: Hermes.Core.Shell.OpenQuickly.OpenProject target } &&
            _hub.Sessions.SearchableProjects().Any(p => p.Key == target.Key))
        {
            _hub.Sessions.BotFilter = null;
            _hub.Sessions.Prefs.StatusFilter.Clear();
            OpenProject(target.Key);
        }
        else if (_hub.Sessions.Prefs.ShowArchived || _hub.Sessions.Prefs.Pills == SessionPills.Projects)
            _ = _hub.Sessions.LoadArchivedAsync();
        Rebuild();
        if (!_hub.Sessions.Loaded) _ = _hub.Sessions.RefreshAsync();
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        HermesHQ.Services.UiTree.DeactivateProgressRings(SessionList);
        CloseEmbeddedChat();
        ListLoading.IsActive = false;
        if (_codingStore != null)
        {
            _codingStore.Changed -= OnCodingChanged;
            _codingStore = null;
        }
        if (_hub == null) return;
        _hub.Changed -= Rebuild;
        ChatPage.SessionIdRotated -= OnSessionIdRotated;
        WorkingRing.Changed -= OnWorkingRing;
        DensitySizes.Changed -= OnDensity;
        ThemeService.Changed -= OnThemeChanged;
        // Chats read here keep their New rank until the page is left.
        _hub.Sessions.KeepNew.Clear();
    }

    private void OnCodingChanged() => DispatcherQueue.TryEnqueue(Rebuild);

    private void CloseEmbeddedChat()
    {
        if (ChatFrame.Content is ChatPage chat) _ = chat.EndForQuitAsync();
        ChatFrame.Content = null;
        ChatFrame.BackStack.Clear();
        _openId = null;
        _openProfile = null;
        _openSessionId = null;
        _openLineageRoot = null;
        ChatPlaceholder.Visibility = Visibility.Visible;
    }

    private void OnSessionIdRotated(string profile, string fromId, string toId)
    {
        if (_openProfile != profile || (_openSessionId != fromId && _openSessionId != toId)) return;
        var nextKey = profile + "/" + toId;
        var changed = _openSessionId != toId || _openId != nextKey;
        _openSessionId = toId;
        _openId = nextKey;
        if (Store is { } store)
        {
            var nextSel = (profile, toId);
            if (store.Selected != nextSel) store.Selected = nextSel;
        }
        if (changed) Rebuild();
    }

    private void OnThemeChanged()
    {
        _lastModeSignature = null;
        _lastHeaderSignature = null;
        Rebuild();
    }

    private string HomeBot => Store?.Selected?.Profile ?? _hub?.Bots.Layout.Flat.FirstOrDefault()?.Id ?? "default";

    // ------------------------------------------------------------------ drawing

    /// [working-ring] The switch moved in Settings: a working chat's ring goes or comes back at once.
    private void OnWorkingRing() => Rebuild();
    /// [density] Theme › Density: the rows again at the new sizes.
    private void OnDensity() => Rebuild();

    private static string SessionModeSignature(SessionStore store) =>
        $"{(ThemeService.State.Compact ? '1' : '0')}|{(WorkingRing.IsOn ? '1' : '0')}|{(ThemeService.Dark ? 'D' : 'L')}|{ThemeService.State.SkinId}|{(ThemeService.State.DesktopLook ? '1' : '0')}|{ThemeService.State.ShapeRadius(Hermes.Core.Settings.ShapeRole.Card, 12):0.##}|{(store.Prefs.BotFaces ? '1' : '0')}|{(store.Prefs.RecentRows ? '1' : '0')}|{string.Join(",", store.Prefs.ShownDetail.OrderBy(d => d).Select(d => (int)d))}";

    private string SessionRowSignature(Row row, SessionStore store) => row switch
    {
        HeaderRow h => $"H|{h.Group.Id}|{h.Group.Title}|{h.Group.Sessions.Count}|{h.Group.Total}|{h.Group.Unread}|{(h.Group.Collapsed ? '1' : '0')}",
        ProjectRow p => $"P|{p.Group.Id}|{p.Group.Title}|{p.Group.DistinguishingPath}|{ProjectDigest(p.Group, store)}|{ListTime.Format(p.Group.Newest)}|{_codingStore?.SettingsFor(p.Key).Look}|{ProjectBot(p.Key)}|{store.ReadOnly}",
        MoreRow m => $"M|{m.Group.Id}|{m.Group.More}|{(m.Group.Expanded ? '1' : '0')}",
        ChatRow c => ChatRowSignature(c, store),
        _ => "",
    };

    private string ChatRowSignature(ChatRow c, SessionStore store)
    {
        var s = c.Chat;
        var detail = store.Prefs.ShownDetail;
        var timeLabel = c.YesterdayGroup ? ListTime.FormatClock(s.LastActive) : ListTime.Format(s.LastActive);
        var pending = s.Pending is { } pen ? $"{(pen.Failed ? 'F' : 'P')}:{pen.Prefix}:{pen.Text}" : "";
        var prSig = "";
        if (ResolvePR(s) is { } pr)
        {
            var showMark = pr.DrawsMark && !(pr.State == SessionPRState.Unknown && pr.UnknownReason == SessionPRUnknownReason.Unmatched);
            var verdict = showMark ? PRVerdict.ForActiveRow(pr)?.DisplayText : null;
            prSig = $"{(showMark ? '1' : '0')}|{(int)pr.State}|{pr.Number}|{pr.Label}|{pr.Summary}|{(CodingPipeline.IsReadyToMerge(s, pr) ? '1' : '0')}|{(CodingPipeline.HasFailingChecks(s, pr) ? '1' : '0')}|{pr.Checks?.Failed}|{verdict}";
        }
        var muted = _hub?.Bots.MuteOf(s.Profile, DateTimeOffset.UtcNow) != null;
        return $"C|{s.Profile}/{s.Id}|{(s.Profile + "/" + s.Id == _openId ? 'S' : 'N')}|{s.Title}|{(int)s.Status}|{(s.IsRunning ? '1' : '0')}|{s.Step}|{timeLabel}|{(s.Unread ? '1' : '0')}|{(s.Pinned ? '1' : '0')}|{(s.Archived ? '1' : '0')}|{(c.Recent ? '1' : '0')}|{(c.YesterdayGroup ? '1' : '0')}|{(WorkingRing.ShowsChatRing(s, WorkingRing.IsOn) ? '1' : '0')}|{SessionRules.OwnerName(s.Profile, store.BotNames)}|{(muted ? '1' : '0')}|{pending}|{SessionRowWords.DetailText(s, detail)}|{SessionRowWords.Trailing(s, detail, timeLabel)}|{prSig}";
    }

    private void Rebuild()
    {
        if (Store is not { } store || _hub == null) return;
        var prefs = store.Prefs;
        var input = store.Input(liveUnderProjects: false);
        var filter = store.FilterState(input);

        FilterGlyph.Foreground = ThemeBrushes.Get(SessionFilterWords.FilterCount(filter) > 0 ? "AccentTextFillColorPrimaryBrush" : "TextFillColorPrimaryBrush");
        ToolTipService.SetToolTip(FilterButton, SessionFilterWords.ButtonLabel(filter));
        StripText.Text = SessionFilterWords.StripText(filter) ?? "";
        Strip.Visibility = StripText.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;

        var groups = SessionListPipeline.Groups(input);
        var page = groups.FirstOrDefault(g => g.Id == SessionListPipeline.PageId);
        var directory = prefs.Pills == SessionPills.Projects && page == null && !SessionListPipeline.IsFlat(prefs);
        SearchBox.PlaceholderText = page != null ? $"Search chats in {page.LatestTitle}" :
            directory ? "Search projects and chats" : "Search chats";
        if (_query.Length > 0)
        {
            var hits = store.Search(_query, input, filter);
            groups = directory ? groups.Where(g => ProjectDirectory.Matches(g, _query)).ToList() : [];
            if (hits.Count > 0) groups.Add(new SessionGroup
            {
                Id = SessionListPipeline.FlatId, Title = groups.Count > 0 ? "Chats" : "", Sessions = hits,
            });
        }

        DrawHeader(store, input, onPage: page != null);
        if (page != null) DrawProjectPage(store, page);
        else _pageKey = _pageBot = null;
        var (prompt, hint) = page != null
            ? ("No Chat Open", PageCompose.IsEnabled ? "Choose a chat or start a new one in this project." : "Choose a chat from the list.")
            : directory && _query.Length == 0
                ? ("Choose a project", "Open a project to see its chats.")
                : ("No Chat Open", "Choose a chat from the list.");
        if (_placeholderDetail != hint)
        {
            _placeholderDetail = hint;
            ChatPlaceholder.Children.Clear();
            ChatPlaceholder.Children.Add(DetailPlaceholder.Make(prompt, hint));
        }
        CreateProject.Visibility = directory && !store.ProjectsUnsupported && !store.ReadOnly ? Visibility.Visible : Visibility.Collapsed;
        ComposeButton.Visibility = page == null ? Visibility.Visible : Visibility.Collapsed;
        PageHeader.Visibility = page != null ? Visibility.Visible : Visibility.Collapsed;

        var liveSummaries = store.LiveSummaries();
        var archivedSummaries = store.Prefs.ShowArchived ? store.ArchivedSummaries() : null;
        SessionSummary? openMatch = null;
        if (_openProfile is { } openProfile && _openSessionId is { } openSessionId)
        {
            bool MatchesOpen(SessionSummary s) =>
                s.Profile == openProfile && (s.Id == openSessionId || s.MatchesSessionId(openSessionId)
                    || (_openLineageRoot != null && (s.DurableId == _openLineageRoot || s.MatchesSessionId(_openLineageRoot))));
            openMatch = liveSummaries.FirstOrDefault(s => (!s.Archived || store.Prefs.ShowArchived) && MatchesOpen(s))
                ?? (store.Prefs.ShowArchived ? archivedSummaries?.FirstOrDefault(MatchesOpen) : null);
            if (openMatch != null)
            {
                _openLineageRoot ??= openMatch.DurableId;
                if (openMatch.Id != _openSessionId)
                {
                    _openSessionId = openMatch.Id;
                    _openId = openMatch.Profile + "/" + openMatch.Id;
                    store.Selected = (openMatch.Profile, openMatch.Id);
                    (ChatFrame.Content as ChatPage)?.FollowCompactedId(openMatch.Id);
                }
            }
        }

        var sections = new List<List<Row>>();
        var recentRows = prefs.RecentRows;
        var searching = _query.Length > 0;
        var hasOpenRow = false;
        foreach (var g in groups.Where(g => g.Id != SessionListPipeline.PageId))
        {
            var groupRows = new List<Row>();
            if (SessionListPipeline.IsProject(g.Id)) groupRows.Add(new ProjectRow(g));
            else if (g.Title.Length > 0) groupRows.Add(new HeaderRow(g));
            var yesterday = !searching && g.Id == "yesterday";
            foreach (var s in g.Sessions)
            {
                if (_openId != null && s.Profile + "/" + s.Id == _openId) hasOpenRow = true;
                groupRows.Add(new ChatRow(s, recentRows, yesterday));
            }
            if (g.More > 0 || g.Expanded) groupRows.Add(new MoreRow(g));
            // Adjacent projects form one list, including when the user enables Soft Cards.
            if (groupRows is [ProjectRow] && sections.LastOrDefault()?.LastOrDefault() is ProjectRow)
                sections[^1].AddRange(groupRows);
            else if (groupRows.Count > 0) sections.Add(groupRows);
        }

        var filtersNarrow = SessionFilterWords.FilterCount(filter) > 0 || store.StatusChip != null || store.BotFilter != null;
        if (_openId != null && !hasOpenRow && openMatch == null && store.Loaded && store.Failure == null
            && _query.Length == 0 && !filtersNarrow && (ChatFrame.Content as ChatPage)?.HasActiveTurn != true
            && !input.Live.Any(s => s.Profile + "/" + s.Id == _openId && (!s.Archived || store.Prefs.ShowArchived)))
        {
            CloseEmbeddedChat();
        }

        var mode = SessionModeSignature(store);
        if (_lastModeSignature != mode) _rows.Clear();
        _lastModeSignature = mode;
        var position = 0;
        foreach (var section in sections)
        {
            for (var index = 0; index < section.Count; index++, position++)
            {
                var model = section[index];
                var sig = SessionRowSignature(model, store);
                var first = index == 0;
                var last = index == section.Count - 1;
                if (position < _rows.Count && _rows[position] is { } old && old.Signature == sig &&
                    old.First == first && old.Last == last) continue;
                var row = new VirtualRow(model, sig, first, last);
                if (position == _rows.Count) _rows.Add(row);
                else _rows[position] = row;
            }
        }
        while (_rows.Count > position) _rows.RemoveAt(_rows.Count - 1);
        ListLoading.IsActive = !store.Loaded;
        Empty(store, filter, _rows.Count == 0, page);
    }

    private static string ScopeWords(SessionStore store)
    {
        if (store.Prefs.Pills == SessionPills.Projects)
        {
            var picked = store.Prefs.ProjectFilter.Intersect(store.ProjectEntries().Select(p => p.Key)).ToList();
            return picked.Count == 1 ? store.ProjectEntries().FirstOrDefault(p => p.Key == picked[0])?.Label ?? "All Projects" : "All Projects";
        }
        return store.BotFilter is { } bot ? SessionRules.OwnerName(bot, store.BotNames) : "All Bots";
    }

    /// The Mac's "All Bots" / "All Projects" menu: All, then each bot (or project), the picked one checked.
    private MenuFlyout ScopeMenu(SessionStore store)
    {
        var menu = new MenuFlyout();
        void Add(string text, bool on, Action pick)
        {
            var i = new ToggleMenuFlyoutItem { Text = text, IsChecked = on };
            i.Click += (_, _) => { pick(); Rebuild(); };
            menu.Items.Add(i);
        }
        if (store.Prefs.Pills == SessionPills.Projects)
        {
            var projects = store.ProjectEntries().Where(p => p.Key != SessionProjects.HomeKey).ToList();
            var suffixes = ProjectDirectory.Distinguish(store.ProjectEntries());
            Add("All Projects", store.Prefs.ProjectFilter.Count == 0, BackToProjects);
            if (projects.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
            foreach (var p in projects) Add(ProjectDirectory.DisplayName(p, suffixes), store.Prefs.ProjectFilter.SetEquals([p.Key]), () => OpenProject(p.Key));
        }
        else
        {
            Add("All Bots", store.BotFilter == null, () => store.BotFilter = null);
            menu.Items.Add(new MenuFlyoutSeparator());
            foreach (var b in _hub!.Bots.Rows.Where(b => !b.Hidden).OrderBy(b => b.Name, StringComparer.CurrentCultureIgnoreCase))
                Add(b.Name, store.BotFilter == b.Id, () => { store.BotFilter = b.Id; _ = store.RefreshAsync(); });
        }
        return menu;
    }

    // ------------------------------------------------------------------ the row under the bar

    private IReadOnlyList<SessionsHeaderRowPanel> _headerRows = [];
    private IReadOnlyList<double>? _headerIdeals;
    /// [WIN-SESSIONS-WORKING-CHIP] Which of the Mac's four drawings is showing (`SessionsHeaderRow.Variants`), for the walk.
    internal int HeaderVariant { get; private set; } = -1;

    /// Pick a view, scope and quick status. A project's own page carries its leading status.
    private void DrawHeader(SessionStore store, SessionListInput input, bool onPage)
    {
        // The folder name is its own scope switcher. Keep only one set of navigation controls.
        PageNavigation.Visibility = onPage ? Visibility.Visible : Visibility.Collapsed;
        BarTitle.Visibility = HeaderHost.Visibility = onPage ? Visibility.Collapsed : Visibility.Visible;
        if (onPage) return;
        var counts = new List<(SessionStatusChip, int, bool, Action)>();
        if (SessionsHeaderRow.ShowsCounts(onPage))
        {
            var numbers = SessionListPipeline.ChipCounts(input);
            foreach (var chip in Enum.GetValues<SessionStatusChip>())
            {
                var n = numbers[chip];
                if (n == 0 && store.StatusChip != chip) continue;
                var c = chip;
                counts.Add((c, n, store.StatusChip == c, () => { store.StatusChip = store.StatusChip == c ? null : c; Rebuild(); }));
            }
        }
        var projects = store.Prefs.Pills == SessionPills.Projects;
        var scope = ScopeWords(store);
        var headerSig = $"{(projects ? 'P' : 'C')}|{(onPage ? '1' : '0')}|{scope}|{string.Join(",", counts.Select(c => $"{(int)c.Item1}:{c.Item2}:{(c.Item3 ? '1' : '0')}"))}";
        if (headerSig == _lastHeaderSignature && HeaderHost.Child != null) return;
        _lastHeaderSignature = headerSig;

        var header = new SessionsHeaderInput(true, projects, SelectView, scope, () => ScopeMenu(store), counts);
        var (leading, trailing) = SessionsHeaderRow.Insets(RowInset, SessionsHeaderRow.MenuEndsRow(true, onPage, counts.Count));
        HeaderHost.Margin = new Thickness(leading, 0, trailing, 0);
        _headerRows = [.. SessionsHeaderRow.Variants.Select(v => SessionsHeaderBar.Build(header, v))];
        _headerIdeals = null;
        PlaceHeader();
    }

    /// The list rows' own room either side (each ListViewItem's padding): the row's edges stand on theirs.
    private const double RowInset = 6;

    private void HeaderHost_SizeChanged(object sender, SizeChangedEventArgs e) => PlaceHeader();

    /// `ViewThatFits`: the first drawing whose ideal width fits the row, else the last.
    private void PlaceHeader()
    {
        if (_headerRows.Count == 0) return;
        var keyboardFocus = (HeaderHost.Child as SessionsHeaderRowPanel)?.KeyboardFocusId;
        var width = HeaderHost.ActualWidth;
        if (width <= 0 || !HeaderHost.IsLoaded) { Show(0); return; }
        if (_headerIdeals == null || _headerIdeals.Any(w => w <= 0))
        {
            HeaderHost.Child = null;   // a drawing is measured in the probe, so none may stay in the row
            _headerIdeals = SessionsHeaderBar.Ideals(_headerRows, HeaderProbe);
        }
        Show(SessionsHeaderRow.Pick(_headerIdeals, width));

        void Show(int index)
        {
            if (HeaderVariant == index && HeaderHost.Child == _headerRows[index]) return;
            HeaderHost.Child = null;
            HeaderHost.Child = _headerRows[index];
            HeaderVariant = index;
            if (keyboardFocus != null) _headerRows[index].RestoreKeyboardFocus(keyboardFocus);
        }
    }

    private void Empty(SessionStore store, SessionFilterState filter, bool empty, SessionGroup? page)
    {
        ChatPlaceholder.Visibility = !empty && _openId == null ? Visibility.Visible : Visibility.Collapsed;
        ListEmpty.Visibility = empty && store.Loaded ? Visibility.Visible : Visibility.Collapsed;
        EmptyCompose.Visibility = EmptyClear.Visibility = RetryButton.Visibility = Visibility.Collapsed;
        if (!empty) return;
        if (store.Failure is { } failure)
        {
            ListEmptyTitle.Text = "Couldn’t Load Sessions";
            ListEmptyText.Text = failure;
            RetryButton.Visibility = Visibility.Visible;
        }
        else if (_query.Length > 0)
        {
            ListEmptyTitle.Text = "No Results";
            ListEmptyText.Text = page == null && store.Prefs.Pills == SessionPills.Projects
                ? $"No projects or chats match “{_query}”." : $"No chats match “{_query}”.";
        }
        else if (page != null && filter.Prefs.StatusFilter.Count == 0 && store.StatusChip == null)
        {
            ListEmptyTitle.Text = "No Recent Chats";
            ListEmptyText.Text = PageCompose.IsEnabled ? "Start a chat here or search for older chats."
                : "A bot with access to this folder is required to start a chat.";
        }
        else if (page == null && store.Prefs.Pills == SessionPills.Projects && !SessionFilterWords.FiltersActive(filter) && store.StatusChip == null)
        {
            ListEmptyTitle.Text = store.ProjectsUnsupported ? "Projects Unavailable" : "No Projects to Show";
            ListEmptyText.Text = store.ProjectsUnsupported ? "This gateway doesn’t support projects."
                : store.ReadOnly ? "No saved projects are visible." : "Choose New Project to set up a working folder.";
        }
        else if (store.BotFilter is { } bot && filter.Prefs.StatusFilter.Count == 0 && store.StatusChip == null)
        {
            var name = SessionRules.OwnerName(bot, store.BotNames);
            ListEmptyTitle.Text = $"{name} Has No Chats Yet";
            ListEmptyText.Text = $"New chats you start with {name} appear here.";
            EmptyCompose.Visibility = EmptyClear.Visibility = Visibility.Visible;
        }
        else if (SessionFilterWords.FiltersActive(filter) || store.StatusChip != null)
        {
            ListEmptyTitle.Text = "No Matching Chats";
            ListEmptyText.Text = "No chats match these filters.";
            EmptyClear.Visibility = Visibility.Visible;
        }
        else
        {
            ListEmptyTitle.Text = "No Chats Yet";
            ListEmptyText.Text = "Chats you start with your bots appear here.";
            EmptyCompose.Visibility = Visibility.Visible;
        }
    }

    private static Brush Res(string key) => ThemeBrushes.Get(key);

    private void PrepareRow(Border holder, VirtualRow row, SessionStore store)
    {
        var r = ThemeService.State.ShapeRadius(Hermes.Core.Settings.ShapeRole.Card, 12);
        holder.Background = Res("HQListSoftCardBrush");
        holder.BorderBrush = Res("HQListSoftCardStrokeBrush");
        holder.BorderThickness = new Thickness(1, row.First ? 1 : 0, 1, row.Last ? 1 : 0);
        holder.CornerRadius = new CornerRadius(row.First ? r : 0, row.First ? r : 0, row.Last ? r : 0, row.Last ? r : 0);
        holder.Padding = new Thickness(6, row.First ? 2 : 0, 6, row.Last ? 6 : 0);
        holder.Margin = new Thickness(0, row.First ? 4 : 0, 0, row.Last ? 8 : 0);
        var button = MakeRowButton(row.Model, store);
        holder.Child = button;
        if (row.Model is not ProjectRow project || store.ReadOnly || ProjectBot(project.Key) is not { } bot) return;
        holder.Child = null;
        var line = new Grid();
        line.ColumnDefinitions.Add(new ColumnDefinition());
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.Children.Add(button);
        var add = new Button
        {
            Content = new FontIcon { Glyph = "\uE710", FontSize = 12, Foreground = Res("TextFillColorSecondaryBrush") },
            MinWidth = 32, MinHeight = 32,
            Style = (Style)Application.Current.Resources["QuietButtonStyle"], VerticalAlignment = VerticalAlignment.Center,
        };
        var label = $"New Chat in {project.Group.Title} with {SessionRules.OwnerName(bot, store.BotNames)}";
        if (project.Group.DistinguishingPath != null) label += $" · {project.Group.DistinguishingPath}";
        AutomationProperties.SetName(add, label);
        ToolTipService.SetToolTip(add, label);
        add.Click += (_, _) => StartInProject(project.Key, bot);
        Grid.SetColumn(add, 1);
        line.Children.Add(add);
        holder.Child = line;
    }

    private Button MakeRowButton(Row row, SessionStore store)
    {
        UIElement view = row switch
        {
            HeaderRow h => HeaderView(h.Group),
            ProjectRow p => ProjectView(p.Group, store),
            MoreRow m => new TextBlock
            {
                Text = m.Group.Expanded ? "Show Less" : $"Show More ({m.Group.More})", FontSize = 13, Margin = new Thickness(30, 4, 0, 4),
                Foreground = Res("AccentTextFillColorPrimaryBrush"),
            },
            ChatRow c => ChatView(c, store),
            _ => new Border(),
        };
        var selected = row is ChatRow ch && ch.Chat.Profile + "/" + ch.Chat.Id == _openId;
        var item = new Button
        {
            Content = view,
            Tag = row,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(6, 0, 6, 0),
            MinHeight = row is ChatRow ? DensitySizes.Sessions(ThemeService.State.Compact).Row : 26,
            BorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(8),
            Background = selected ? Res("SubtleFillColorSecondaryBrush") : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        item.Click += (_, _) => HandleRowClick(row);
        if (row is MoreRow m2) Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(item, SessionRowWords.ShowMoreLabel(m2.Group.Expanded ? 0 : m2.Group.More));
        if (row is ProjectRow proj && SessionListPipeline.ProjectKey(proj.Group.Id) is { } projKey)
        {
            var folder = ProjectDirectory.Folder(projKey);
            var description = string.Join(". ", new[] { proj.Group.Title, folder, ProjectDigest(proj.Group, store),
                ListTime.Format(proj.Group.Newest), "Open project" }.Where(x => !string.IsNullOrEmpty(x)));
            AutomationProperties.SetName(item, description);
            ToolTipService.SetToolTip(item, description);
            if (projKey != SessionProjects.HomeKey) item.ContextFlyout = ProjectMenu(projKey, proj.Group.Title);
        }
        if (row is ChatRow chat)
        {
            var menu = new MenuFlyout();
            menu.Opening += (_, _) =>
            {
                _actions?.FillRowMenu(menu.Items, chat.Chat);
                AppendPRQuickActions(menu.Items, chat.Chat, store);
                if (menu.Items.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
                menu.Items.Add(Features.QuickActions.FavoritesPinAction.ForSession(
                    chat.Chat.Profile,
                    chat.Chat.Id,
                    chat.Chat.Title,
                    SessionRules.OwnerName(chat.Chat.Profile, store.BotNames)));
            };
            item.ContextFlyout = menu;
            var detail = store.Prefs.ShownDetail;
            var timeText = chat.YesterdayGroup ? ListTime.FormatClock(chat.Chat.LastActive) : ListTime.Format(chat.Chat.LastActive);
            var a11y = SessionRowWords.AccessibilityLabel(chat.Chat.Title, chat.Chat,
                SessionRules.OwnerName(chat.Chat.Profile, store.BotNames), detail, timeText,
                _hub?.Bots.MuteOf(chat.Chat.Profile, DateTimeOffset.UtcNow) != null);
            if (ResolvePR(chat.Chat) is { DrawsMark: true } pr)
            {
                a11y += ". Pull request: " + pr.Summary;
                if (PRVerdict.ForActiveRow(pr) is { } verdict) a11y += ". " + verdict.Spoken;
            }
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(item, a11y);
        }
        return item;
    }

    private static UIElement HeaderView(SessionGroup g)
    {
        // [density] breakAbove: a caption stands closer under the group above it in Compact.
        var s = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Padding = new Thickness(0, DensitySizes.HeaderAbove(ThemeService.State.Compact), 0, 2) };
        s.Children.Add(new TextBlock { Text = g.Title, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = Res("TextFillColorSecondaryBrush") });
        if (SessionListPipeline.Folds(g))
            s.Children.Add(new FontIcon { Glyph = g.Collapsed ? "" : "", FontSize = 9, Foreground = Res("TextFillColorTertiaryBrush") });
        if (g.Collapsed)
            s.Children.Add(new TextBlock
            {
                Text = g.Unread > 0 ? $"{g.Total} · {g.Unread} unread" : $"{g.Total}", FontSize = 12, Foreground = Res("TextFillColorTertiaryBrush"),
            });
        return s;
    }

    private static string? ProjectDigest(SessionGroup group, SessionStore store) =>
        ProjectDirectory.Digest(group, !ThemeService.State.Compact && store.Prefs.ShownDetail.Contains(SessionRowDetail.Preview));

    private static UIElement ProjectView(SessionGroup g, SessionStore store)
    {
        var z = DensitySizes.Project(ThemeService.State.Compact);
        var pad = z.Pad + (ThemeService.State.Compact ? 0 : 2);
        var grid = new Grid { ColumnSpacing = z.Gap, Padding = new Thickness(0, pad, 0, pad) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var key = SessionListPipeline.ProjectKey(g.Id)!;
        var tile = ProjectMark.Make(key, g.Title, ThemeService.State.Compact ? 26 : 32, z.Folder - 2);
        grid.Children.Add(tile);
        var lines = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        lines.Children.Add(new TextBlock
        {
            Text = g.Title, FontSize = z.Name, FontWeight = g.Needs > 0 ? FontWeights.SemiBold : FontWeights.Medium,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        if (g.DistinguishingPath != null)
            lines.Children.Add(new TextBlock
            {
                Text = g.DistinguishingPath, FontSize = 12, TextWrapping = TextWrapping.Wrap,
                Foreground = Res("TextFillColorSecondaryBrush"),
            });
        if (ProjectDigest(g, store) is { } digest)
        {
            var summary = new TextBlock
            {
                FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis,
                Foreground = Res("TextFillColorSecondaryBrush"),
            };
            if (g.Needs > 0 && ProjectDirectory.Activity(g) is { } priority)
            {
                summary.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
                {
                    Text = priority, Foreground = Res("TextFillColorPrimaryBrush"), FontWeight = FontWeights.SemiBold,
                });
                summary.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = digest[priority.Length..] });
            }
            else summary.Text = digest;
            lines.Children.Add(summary);
        }
        Grid.SetColumn(lines, 1);
        grid.Children.Add(lines);
        if (!ThemeService.State.Compact && g.Newest != null && store.Prefs.ShownDetail.Contains(SessionRowDetail.Time))
        {
            var time = new TextBlock { Text = ListTime.Format(g.Newest), FontSize = 12, Foreground = Res("TextFillColorSecondaryBrush") };
            Grid.SetColumn(time, 2);
            grid.Children.Add(time);
        }
        return grid;
    }

    private SessionPRStatus? ResolvePR(SessionSummary s) =>
        s.PullRequest ?? (_codingStore ?? CodingFeature.GetStore()).StatusFor(s.Profile, s.Id);

    private void AppendPRQuickActions(IList<MenuFlyoutItemBase> items, SessionSummary s, SessionStore store)
    {
        var pr = ResolvePR(s);
        if (pr is not { DrawsMark: true } || (pr.State == SessionPRState.Unknown && pr.UnknownReason == SessionPRUnknownReason.Unmatched))
            return;

        var botName = SessionRules.OwnerName(s.Profile, store.BotNames);
        var chatWorking = s.IsRunning || s.Status == SessionStatus.Working;
        var card = PullRequestCardModel.Build(s, pr, botName: botName, chatWorking: chatWorking);
        var codingStore = _codingStore ?? CodingFeature.GetStore();
        var comments = CodingFeature.GetCommentStore(s.Key);

        var prItems = new List<MenuFlyoutItemBase>();

        if (CodingPipeline.IsReadyToMerge(s, pr)
            && card.Actions.FirstOrDefault(a => a.Kind == PullRequestQuickAction.Merge) is { BotPrompt: { Length: > 0 } } mergeAction)
        {
            var merge = new MenuFlyoutItem { Text = "Merge PR…", Icon = new FontIcon { Glyph = "\uE73E" } };
            merge.Click += (_, _) => _ = CodingFeature.ExecuteActionAsync(
                XamlRoot, s, pr, mergeAction with { ConfirmationTitle = card.MergeConfirmTitle(chatWorking) },
                codingStore, comments, openChat: () => Open(s));
            prItems.Add(merge);
        }

        if (CodingPipeline.HasFailingChecks(s, pr)
            && card.Actions.FirstOrDefault(a => a.Kind == PullRequestQuickAction.AskBotToFixCI) is { BotPrompt: { Length: > 0 } } fixAction)
        {
            var fix = new MenuFlyoutItem { Text = "Fix Failing Checks…", Icon = new FontIcon { Glyph = "\uE90F" } };
            fix.Click += (_, _) => _ = CodingFeature.ExecuteActionAsync(
                XamlRoot, s, pr, fixAction with { ConfirmationTitle = $"Ask {botName} to Fix Checks" },
                codingStore, comments, openChat: () => Open(s));
            prItems.Add(fix);
        }
        else if (card.Actions.FirstOrDefault(a => a.Kind == PullRequestQuickAction.AskBotToOpenPR) is { BotPrompt: { Length: > 0 } } openPrAction)
        {
            var openPr = new MenuFlyoutItem { Text = openPrAction.Label + "…", Icon = new FontIcon { Glyph = "\uE943" } };
            openPr.Click += (_, _) => _ = CodingFeature.ExecuteActionAsync(
                XamlRoot, s, pr, openPrAction, codingStore, comments, openChat: () => Open(s));
            prItems.Add(openPr);
        }

        var details = new MenuFlyoutItem { Text = "Pull Request Details…", Icon = new FontIcon { Glyph = "\uE943" } };
        details.Click += (_, _) => _ = CodingFeature.OpenPullRequestCardAsync(
            XamlRoot, s, pr, codingStore, comments, openChat: () => Open(s));
        prItems.Add(details);

        if (prItems.Count == 0) return;
        for (var i = 0; i < prItems.Count; i++)
            items.Insert(i, prItems[i]);
        items.Insert(prItems.Count, new MenuFlyoutSeparator());
    }

    /// A chat: its bot's face (Show › Bot Faces), title (bold while unread), PR badge + compact PR verdict when known,
    /// Row Detail's trailing words and the unread dot; the second line is its live state or (Row Detail › Preview) the preview.
    private UIElement ChatView(ChatRow row, SessionStore store)
    {
        var s = row.Chat;
        var prefs = store.Prefs;
        var detail = prefs.ShownDetail;
        var owner = SessionRules.OwnerName(s.Profile, store.BotNames);
        var pr = ResolvePR(s);
        var showPRMark = pr is { DrawsMark: true } && !(pr.State == SessionPRState.Unknown && pr.UnknownReason == SessionPRUnknownReason.Unmatched);
        var verdict = showPRMark ? PRVerdict.ForActiveRow(pr) : null;
        // [density] macTight: Compact's shorter row and smaller face.
        var z = DensitySizes.Sessions(ThemeService.State.Compact);
        var grid = new Grid { ColumnSpacing = 10, Padding = new Thickness(0, z.Pad, 0, z.Pad) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        if (prefs.BotFaces)
            grid.Children.Add(new BotHead { DisplayName = owner, Width = z.Face, Height = z.Face, VerticalAlignment = VerticalAlignment.Center });
        var lines = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        lines.Children.Add(new TextBlock
        {
            Text = s.Title, TextTrimming = TextTrimming.CharacterEllipsis,
            FontWeight = s.Unread ? FontWeights.Bold : FontWeights.SemiBold,
        });
        var status = SessionRowWords.StatusWords(s.Status, s.Step);
        var second = status
            ?? (row.Recent && !detail.Contains(SessionRowDetail.Preview) ? null : SessionRowWords.DetailText(s, detail));
        UIElement? secondLineEl = null;
        if (status == null && s.Pending is { } pending && second != null)
        {
            // [WIN-LOST-SEND-MARKER] The pending line: its lead semibold, "Not Delivered:" red (SessionRowViews `secondLine`).
            var line = new TextBlock { FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis, Foreground = Res("TextFillColorSecondaryBrush") };
            if (!row.Recent) line.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = $"{owner} · " });
            line.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
            {
                Text = pending.Prefix, FontWeight = FontWeights.SemiBold,
                Foreground = Res(pending.Failed ? "SystemFillColorCriticalBrush" : "TextFillColorPrimaryBrush"),
            });
            line.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = " " + pending.Text });
            secondLineEl = line;
        }
        else if (second != null)
        {
            secondLineEl = new TextBlock
            {
                Text = row.Recent ? second : $"{owner} · {second}", FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis,
                Foreground = Res(s.Status is SessionStatus.NeedsInput ? "SystemFillColorCautionBrush" : "TextFillColorSecondaryBrush"),
            };
        }

        if (verdict != null)
        {
            var verdictEl = BuildPRVerdictLine(verdict);
            if (secondLineEl != null)
            {
                var subGrid = new Grid { ColumnSpacing = 8 };
                subGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                subGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                subGrid.Children.Add(secondLineEl);
                Grid.SetColumn(verdictEl, 1);
                subGrid.Children.Add(verdictEl);
                lines.Children.Add(subGrid);
            }
            else
            {
                lines.Children.Add(verdictEl);
            }
        }
        else if (secondLineEl != null)
        {
            lines.Children.Add(secondLineEl);
        }

        Grid.SetColumn(lines, 1);
        grid.Children.Add(lines);
        var trail = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        if (showPRMark && pr != null)
            trail.Children.Add(BuildPRBadge(s, pr));
        if (s.Pinned && !prefs.RecentRows) trail.Children.Add(new FontIcon { Glyph = "", FontSize = 10, Foreground = Res("TextFillColorTertiaryBrush") });
        if (s.Archived) trail.Children.Add(new FontIcon { Glyph = "", FontSize = 10, Foreground = Res("TextFillColorTertiaryBrush") });
        var timeLabel = row.YesterdayGroup ? ListTime.FormatClock(s.LastActive) : ListTime.Format(s.LastActive);
        if (SessionRowWords.Trailing(s, detail, timeLabel) is { } words)
            trail.Children.Add(new TextBlock { Text = words, FontSize = 12, Foreground = Res("TextFillColorSecondaryBrush") });
        if (s.Unread) trail.Children.Add(new Ellipse { Width = 7, Height = 7, Fill = Res("AccentFillColorDefaultBrush") });
        Grid.SetColumn(trail, 2);
        grid.Children.Add(trail);
        // [working-ring] The ring round a working chat while Working Ring is on; its "Working…" line stays either way.
        // [WIN-SESSIONS-WORKING-CHIP] Flush on the row's box at the sides (its RowInset of padding), in the Mac's row corner
        // (`WorkingArc.rowCorner`): the line seen at a working row's right edge is this ring's travelling spike.
        return WorkingRingView.Wrap(grid, WorkingRing.ShowsChatRing(s, WorkingRing.IsOn), new Thickness(RowInset, 1, RowInset, 1),
            WorkingRing.RowCorner(ThemeService.State.DesktopLook));
    }

    private UIElement BuildPRBadge(SessionSummary s, SessionPRStatus pr)
    {
        var ready = CodingPipeline.IsReadyToMerge(s, pr);
        var failing = CodingPipeline.HasFailingChecks(s, pr);
        string text;
        Color tint;
        if (ready)
        {
            text = pr.Number is { } n ? $"\u2713 #{n}" : "\u2713 Open";
            tint = Color.FromArgb(255, 0x30, 0xB9, 0x4D);
        }
        else if (failing)
        {
            var failed = Math.Max(1, pr.Checks?.Failed ?? 1);
            text = pr.Number is { } n ? $"\u2715 #{n}" : $"\u2715 {failed}";
            tint = Color.FromArgb(255, 0xFF, 0x3B, 0x30);
        }
        else
        {
            text = pr.Number is { } n ? $"#{n}" : pr.Label;
            tint = pr.State switch
            {
                SessionPRState.Open => Color.FromArgb(255, 0x30, 0xB9, 0x4D),
                SessionPRState.Merged => Color.FromArgb(255, 0xAF, 0x52, 0xDE),
                SessionPRState.Closed => Color.FromArgb(255, 0xFF, 0x3B, 0x30),
                _ => Color.FromArgb(255, 0x8E, 0x8E, 0x93),
            };
        }

        var pill = new Border
        {
            CornerRadius = new CornerRadius(7),
            Padding = new Thickness(5, 1, 5, 1),
            Background = new SolidColorBrush(Color.FromArgb(28, tint.R, tint.G, tint.B)),
            Child = new TextBlock
            {
                Text = text,
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(tint),
            },
        };
        var btn = new Button
        {
            Content = pill,
            Padding = new Thickness(0),
            MinWidth = 0,
            MinHeight = 0,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            VerticalAlignment = VerticalAlignment.Center,
        };
        ToolTipService.SetToolTip(btn, pr.Summary);
        AutomationProperties.SetName(btn, pr.Summary);
        AutomationProperties.SetAutomationId(btn, "session-row.pr." + s.Id);
        btn.Click += (_, _) => _ = CodingFeature.OpenPullRequestCardAsync(
            XamlRoot, s, pr, _codingStore ?? CodingFeature.GetStore(), openChat: () => Open(s));
        return btn;
    }

    private static FrameworkElement BuildPRVerdictLine(PRVerdict verdict)
    {
        if (verdict is PRVerdict.Running)
        {
            var running = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            running.Children.Add(new ProgressRing { IsActive = true, Width = 10, Height = 10, VerticalAlignment = VerticalAlignment.Center });
            running.Children.Add(new TextBlock
            {
                Text = verdict.DisplayText,
                FontSize = 11.5,
                Foreground = Res("TextFillColorSecondaryBrush"),
                VerticalAlignment = VerticalAlignment.Center,
            });
            return running;
        }
        return new TextBlock
        {
            Text = verdict.DisplayText,
            FontSize = 11.5,
            Foreground = Res(verdict is PRVerdict.Failing ? "SystemFillColorCriticalBrush" : "TextFillColorSecondaryBrush"),
            VerticalAlignment = VerticalAlignment.Center,
        };
    }

    // ------------------------------------------------------------------ picks

    private void HandleRowClick(Row? row)
    {
        if (Store is not { } store) return;
        switch (row)
        {
            case HeaderRow { Group: var g } when SessionListPipeline.Folds(g):
                if (g.Collapsed)
                {
                    store.OpenGroups.Add(g.Id);
                    store.SetCollapsed(g.Id, false);
                }
                else
                {
                    store.OpenGroups.Remove(g.Id);
                    store.SetCollapsed(g.Id, true);
                }
                break;
            case ProjectRow { Group: var g } when SessionListPipeline.ProjectKey(g.Id) is { } key:
                OpenProject(key);
                break;
            case MoreRow { Group: var g }:
                store.Toggle(store.ExpandedGroups, g.Id);
                break;
            case ChatRow { Chat: var s }:
                Open(s);
                break;
        }
    }

    private List<string> ProjectBots(string key)
    {
        if (_hub == null) return [];
        return ProjectDirectory.Holders(key, _hub.Sessions.ProjectsByProfile, _hub.Bots.Rows
            .Where(b => !b.Hidden && (_hub.Sessions.BotFilter == null || b.Id == _hub.Sessions.BotFilter)).Select(b => b.Id));
    }

    private string? ProjectBot(string key)
    {
        var holders = ProjectBots(key);
        if (_pageKey == key && _pageBot != null && holders.Contains(_pageBot)) return _pageBot;
        return holders.Contains(HomeBot) ? HomeBot : holders.FirstOrDefault();
    }

    private void DrawProjectPage(SessionStore store, SessionGroup page)
    {
        var key = page.PageKey!;
        var title = page.LatestTitle ?? "";
        var folder = ProjectDirectory.Folder(key);
        var home = key == SessionProjects.HomeKey;
        var coding = !home && _codingStore?.SettingsFor(key).CodingProject == true;
        _pageBot = ProjectBot(key);
        _pageKey = key;
        var botName = _pageBot == null ? "No bot" : SessionRules.OwnerName(_pageBot, store.BotNames);
        var bots = ProjectBots(key);
        PageTitle.Text = title;
        PageMark.Child = ProjectMark.Make(key, title, 32, 14);
        AutomationProperties.SetName(PageSwitch, $"Switch Project, {title}");
        PageFolder.Text = home ? "Chats outside projects" : folder ?? "Folder unavailable";
        ToolTipService.SetToolTip(PageFolder, PageFolder.Text);
        PageActions.Visibility = home ? Visibility.Collapsed : Visibility.Visible;
        PageActions.Flyout = home ? null : ProjectMenu(key, title);
        PageBotName.Text = botName;
        PageBot.IsEnabled = bots.Count > 1;
        PageBotArrow.Visibility = PageBot.IsEnabled ? Visibility.Visible : Visibility.Collapsed;
        AutomationProperties.SetName(PageBot, $"Bot for New Chat · {botName}");
        ToolTipService.SetToolTip(PageBot, $"Bot for New Chat · {botName}");
        var choices = new MenuFlyout();
        foreach (var bot in bots)
        {
            var item = new ToggleMenuFlyoutItem { Text = SessionRules.OwnerName(bot, store.BotNames), IsChecked = bot == _pageBot };
            item.Click += (_, _) => { _pageBot = bot; Rebuild(); };
            choices.Items.Add(item);
        }
        PageBot.Flyout = choices;
        PageCompose.IsEnabled = !store.ReadOnly && _pageBot != null;
        AutomationProperties.SetName(PageCompose, $"New Chat in {title} with {botName}");
        PageFiles.Visibility = _pageBot != null && WorkspaceRoot.Folder(folder) != null ? Visibility.Visible : Visibility.Collapsed;
        var parts = new List<string>();
        if (ProjectDirectory.Activity(page) is { } activity) parts.Add(activity);
        if (coding && page.Branch != null) parts.Add(page.Branch);
        if (coding && _codingStore?.RepoFor(key) is { } repo && repo.Path != folder) parts.Add($"Repository · {repo.Path}");
        if (store.BotFilter is { } scope) parts.Add($"Only {SessionRules.OwnerName(scope, store.BotNames)}");
        PageLine.Text = string.Join(" · ", parts);
        PageLine.Visibility = parts.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        // Preserve the other counts for Narrator and on hover without repeating the list on screen.
        var counts = new List<string>();
        if (page.Needs > 0) counts.Add(SessionsHeaderRow.CountText(SessionStatusChip.NeedsYou, page.Needs, true));
        if (page.Ready > 0) counts.Add(SessionsHeaderRow.CountText(SessionStatusChip.New, page.Ready, true));
        if (page.Busy > 0) counts.Add(SessionsHeaderRow.CountText(SessionStatusChip.Working, page.Busy, true));
        var status = string.Join(", ", counts);
        AutomationProperties.SetHelpText(PageLine, status);
        ToolTipService.SetToolTip(PageLine, counts.Count > 0 ? status : null);
    }

    private MenuFlyout ProjectMenu(string key, string title)
    {
        var menu = new MenuFlyout();
        var folder = ProjectDirectory.Folder(key);
        var settings = new MenuFlyoutItem { Text = "Project Settings…", Icon = new FontIcon { Glyph = "\uE713" } };
        settings.Click += (_, _) => _ = CodingFeature.OpenProjectSettingsAsync(XamlRoot, key, title, folder);
        menu.Items.Add(settings);
        if (_codingStore?.SettingsFor(key).CodingProject == true)
        {
            var pipeline = new MenuFlyoutItem { Text = "Open Coding Pipeline", Icon = new FontIcon { Glyph = "\uE943" } };
            pipeline.Click += (_, _) => CodingFeature.OpenProjectPipeline(new CodingProjectContext(key, title, folder));
            var repo = new MenuFlyoutItem { Text = "Project Repository…", Icon = new FontIcon { Glyph = "\uE8B7" } };
            repo.Click += (_, _) => CodingFeature.OpenProjectRepository(new CodingProjectContext(key, title, folder));
            menu.Items.Add(pipeline);
            menu.Items.Add(repo);
        }
        return menu;
    }

    /// Entering the page never opens a chat or marks anything read.
    private void OpenProject(string key)
    {
        if (Store is not { } store) return;
        if (_pageKey == null) _projectReturn = (_query, SessionScroll.VerticalOffset, key);
        if (store.Prefs.Pills != SessionPills.Projects) store.SelectView(SessionPills.Projects, HomeBot);
        if (SessionListPipeline.IsFlat(store.Prefs)) store.ApplyFilter(new(SessionFilterActionKind.Sort, SessionSortBy.Updated), HomeBot);
        store.Prefs.ProjectFilter.Clear();
        store.Prefs.ProjectFilter.Add(key);
        store.StatusChip = null;
        SearchBox.Visibility = Visibility.Collapsed;
        _query = SearchBox.Text = "";
        _ = store.LoadArchivedAsync();
        Rebuild();
        SessionScroll.ChangeView(null, 0, null, disableAnimation: true);
        PageBack.Focus(FocusState.Programmatic);
        store.Changed_();
    }

    private void BackToProjects()
    {
        if (Store is not { } store) return;
        store.Prefs.ProjectFilter.Clear();
        var origin = _projectReturn;
        _projectReturn = null;
        var query = origin?.Query ?? "";
        SearchBox.Visibility = query.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        _query = SearchBox.Text = query;
        Rebuild();
        if (origin is { } back) DispatcherQueue.TryEnqueue(() =>
        {
            if (_pageKey != null || !IsLoaded) return;
            SessionScroll.UpdateLayout();
            SessionScroll.ChangeView(null, back.Offset, null, disableAnimation: true);
            var idx = _rows.ToList().FindIndex(r => r.Model is ProjectRow p && p.Key == back.Key);
            if (idx >= 0 && SessionList.TryGetElement(idx) is Border holder)
            {
                var button = holder.Child is Grid line ? line.Children[0] as Button : holder.Child as Button;
                button?.Focus(FocusState.Programmatic);
            }
        });
        store.Changed_();
    }

    private void PageBack_Click(object sender, RoutedEventArgs e) => BackToProjects();
    private void PageChats_Click(object sender, RoutedEventArgs e) => SelectView(SessionPills.Bots);
    private void PageSwitch_Click(object sender, RoutedEventArgs e)
    {
        if (Store is { } store) ScopeMenu(store).ShowAt(PageSwitch);
    }

    private void StartInProject(string key, string bot)
    {
        if (Store is not { ReadOnly: false } store || _actions == null || !ProjectBots(key).Contains(bot)) return;
        var folder = NewChatCompose.Folder(key, bot, store.ProjectsByProfile);
        if (folder == null && key != SessionProjects.HomeKey) return;
        _ = _actions.NewChatAsync(bot, folder);
    }

    private void PageCompose_Click(object sender, RoutedEventArgs e)
    {
        if (_pageKey != null && _pageBot != null) StartInProject(_pageKey, _pageBot);
    }

    private void CreateProject_Click(object sender, RoutedEventArgs e)
    {
        if (Store is { ReadOnly: false } store && _actions != null)
            _ = _actions.NewProjectAsync(store.BotFilter ?? HomeBot, null);
    }

    private void PageFiles_Click(object sender, RoutedEventArgs e)
    {
        if (_hub != null && _pageKey != null && _pageBot != null && ProjectBots(_pageKey).Contains(_pageBot)
            && WorkspaceRoot.Folder(ProjectDirectory.Folder(_pageKey)) is { } folder)
            Navigator.Open("files", new WorkspaceVisit.ProjectFolder(_hub.Client.AccountId, _pageBot, folder));
    }

    private void Open(SessionSummary s)
    {
        if (Store is not { } store) return;
        var key = s.Profile + "/" + s.Id;
        if (key == _openId) return;
        _openProfile = s.Profile;
        _openSessionId = s.Id;
        _openLineageRoot = s.DurableId;
        _openId = key;
        store.Selected = (s.Profile, s.Id);
        if (SessionListPipeline.Matches(SessionStatusChip.New, s)) store.KeepNew.Add(SessionListPipeline.Key(s));
        _ = store.OpenedAsync(s.Profile, s.Id);
        ChatPlaceholder.Visibility = Visibility.Collapsed;
        ChatFrame.Navigate(typeof(ChatPage), new ChatPage.Args(s.Profile, s.Id, s.Title), new SuppressNavigationTransitionInfo());
        ChatFrame.BackStack.Clear();
        Rebuild();
    }

    private void Filter_Click(object sender, RoutedEventArgs e) => _actions?.FilterMenu(HomeBot).ShowAt(FilterButton);

    private void SearchToggle_Click(object sender, RoutedEventArgs e)
    {
        var on = SearchBox.Visibility != Visibility.Visible;
        SearchBox.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        if (on) SearchBox.Focus(FocusState.Keyboard);
        else { SearchBox.Text = ""; _query = ""; Rebuild(); }
    }

    private void SearchBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        _query = SearchBox.Text.Trim();
        Rebuild();
    }

    private void SelectView(SessionPills view)
    {
        if (Store is not { } store) return;
        var reselected = store.Prefs.Pills == view;
        _projectReturn = null;
        store.SelectView(view, HomeBot);
        if (reselected) SessionScroll.ChangeView(null, 0, null, disableAnimation: true);
        else if (view == SessionPills.Projects)
        {
            _ = store.LoadProjectsAsync();
            _ = store.LoadArchivedAsync();
        }
    }

    private void StripClear_Click(object sender, RoutedEventArgs e)
    {
        if (Store is not { } store) return;
        store.Prefs.StatusFilter.Clear();
        if (store.Prefs.Pills != SessionPills.Projects) store.Prefs.ProjectFilter.Clear();
        store.StatusChip = null;
        if (ReferenceEquals(sender, EmptyClear)) store.BotFilter = null;
        store.ApplyFilter(new(SessionFilterActionKind.Sort, store.Prefs.SortBy), HomeBot);   // keeps and redraws
    }

    /// Compose (and the empty page's New Chat): the one New Chat sheet, lit on the picked chip's bot, as the Mac's
    /// `compose(profile: pickedBot, asksProject: true)` (Features/NewChat).
    private void Compose_Click(object sender, RoutedEventArgs e)
    {
        if (Store is { } store) HermesHQ.Features.NewChat.NewChatSheet.Show(XamlRoot, store.BotFilter, asksProject: Hermes.Core.Settings.ChatPrefs.NewChatAsksProject);
    }

    private void Refresh_Click(object sender, RoutedEventArgs e) => _ = Store?.RefreshAsync();

    /// View › Refresh (Ctrl+R, F5): the list's refresh, as its Refresh button.
    public void KeyRefresh() => _ = Store?.RefreshAsync();
}
