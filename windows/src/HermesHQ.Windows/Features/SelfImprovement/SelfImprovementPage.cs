using System.Globalization;
using Hermes.Core.SelfImprovement;
using Hermes.Core.Settings;
using HermesHQ.Features.Settings;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using Windows.UI;

namespace HermesHQ.Features.SelfImprovement;

/// Self-Improvement Review pane: staged memory proposals (`~/.hermes/pending/memory/*.json` or
/// `/api/memory/pending`) with inline Edit-Before-Approve, live `USER.md` / `MEMORY.md` / `SOUL.md`
/// editing, local snapshot history with diff & one-click rollback, and recently observed updates.
[Microsoft.UI.Xaml.Data.Bindable]
public sealed partial class SelfImprovementPage : Page
{
    private enum SectionTab { PendingReview, LiveMemory, History, RecentlyUpdated, NeedsReview }
    private enum LiveDocKind { User, Memory, Soul }

    private readonly Grid _header;
    private readonly ProgressRing _syncRing;
    private readonly Button _refreshButton;
    private readonly InfoBar _feedbackBar;
    private readonly Button _tabPending;
    private readonly Button _tabLive;
    private readonly Button _tabHistory;
    private readonly Button _tabRecent;
    private readonly Button _tabNeedsReview;
    private readonly TextBlock _tabPendingText;
    private readonly TextBlock _tabLiveText;
    private readonly TextBlock _tabHistoryText;
    private readonly TextBlock _tabRecentText;
    private readonly TextBlock _tabNeedsReviewText;
    private readonly ScrollViewer _scroller;
    private readonly StackPanel _itemsPanel;
    private readonly StackPanel _emptyState;
    private readonly FontIcon _emptyIcon;
    private readonly TextBlock _emptyTitle;
    private readonly TextBlock _emptySubtitle;
    private readonly HashSet<string> _actingIds = new(StringComparer.Ordinal);
    private readonly HashSet<string> _expandedDiffIds = new(StringComparer.Ordinal);

    private IDisposable? _veil;
    private bool _open;
    private SectionTab _tab = SectionTab.PendingReview;
    private LiveDocKind _liveDoc = LiveDocKind.User;
    private string? _actionMessage;
    private InfoBarSeverity _actionSeverity = InfoBarSeverity.Informational;

    // Inline Edit-Before-Approve state for staged proposals.
    private string? _editingProposalId;
    private string _editingProposalText = "";
    private bool _editingProposalIsRawJson;
    private string _editingProposalHint = "";

    // Inline Live Memory entry edit / add state.
    private bool _liveBusy;
    private int? _editingEntryIndex;
    private string _editingEntryText = "";
    private bool _addingEntry;
    private string _addingEntryText = "";

    // Inline SOUL.md editor state.
    private string? _soulDraftKey;
    private string _soulDraft = "";
    private bool _soulDirty;
    private bool _soulPreviewDiff;

    // Phase 6: live claims ledger search, filter, and collapsed lineage state.
    private string _claimsSearch = "";
    private string _claimsFilter = "all";
    private readonly HashSet<string> _expandedLineageIds = new(StringComparer.Ordinal);
    private readonly HashSet<string> _loadingLineageIds = new(StringComparer.Ordinal);
    private readonly Dictionary<string, int> _lineageLimits = new(StringComparer.Ordinal);

    public SelfImprovementPage()
    {
        NavigationCacheMode = NavigationCacheMode.Disabled;
        Background = ThemeBrushes.Get("HQPageBrush");

        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        _header = new Grid { Padding = PageBar.Padding(14, 10) };
        _header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var title = new TextBlock { Text = "Self-Improvement", VerticalAlignment = VerticalAlignment.Center };
        PageBar.Title(title, "self-improvement");
        _header.Children.Add(title);

        _syncRing = new ProgressRing
        {
            Width = 14,
            Height = 14,
            IsActive = false,
            Visibility = Visibility.Collapsed,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 8, 0),
        };
        Grid.SetColumn(_syncRing, 1);
        _header.Children.Add(_syncRing);

        _refreshButton = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            Content = new FontIcon { Glyph = "\uE72C", FontSize = 14 },
        };
        AutomationProperties.SetAutomationId(_refreshButton, "self-improvement.refresh");
        AutomationProperties.SetName(_refreshButton, "Refresh self-improvement review");
        ToolTipService.SetToolTip(_refreshButton, "Refresh proposals and live memory");
        _refreshButton.Click += (_, _) =>
        {
            _ = SelfImprovementHub.RefreshAsync(force: true);
            if (_tab == SectionTab.LiveMemory)
                _ = SelfImprovementHub.RefreshLiveMemoryAsync(force: true);
        };
        Grid.SetColumn(_refreshButton, 2);
        _header.Children.Add(_refreshButton);
        root.Children.Add(_header);

        (_tabPending, _tabPendingText) = MakeTabButton("self-improvement.tab.pending", "Pending Review", () => SelectTab(SectionTab.PendingReview));
        (_tabLive, _tabLiveText) = MakeTabButton("self-improvement.tab.live", "Live Memory", () => SelectTab(SectionTab.LiveMemory));
        (_tabHistory, _tabHistoryText) = MakeTabButton("self-improvement.tab.history", "History", () => SelectTab(SectionTab.History));
        (_tabRecent, _tabRecentText) = MakeTabButton("self-improvement.tab.recent", "Recently Updated", () => SelectTab(SectionTab.RecentlyUpdated));
        (_tabNeedsReview, _tabNeedsReviewText) = MakeTabButton("self-improvement.tab.needs-review", "Needs Review", () => SelectTab(SectionTab.NeedsReview));

        var tabBar = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Children = { _tabPending, _tabLive, _tabHistory, _tabRecent, _tabNeedsReview },
        };
        var tabScroller = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            MaxWidth = 860,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(24, 6, 24, 6),
            Content = tabBar,
        };
        Grid.SetRow(tabScroller, 1);
        root.Children.Add(tabScroller);

        _feedbackBar = new InfoBar
        {
            IsOpen = false,
            IsClosable = true,
            Margin = new Thickness(0, 0, 0, 8),
        };
        _feedbackBar.Closed += (_, _) => _actionMessage = null;

        _itemsPanel = new StackPanel { Spacing = 10 };

        _emptyIcon = new FontIcon
        {
            Glyph = "\uE9D9",
            FontSize = 32,
            Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
        };
        _emptyTitle = new TextBlock
        {
            FontSize = 16,
            FontWeight = FontWeights.SemiBold,
            HorizontalAlignment = HorizontalAlignment.Center,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        };
        _emptySubtitle = new TextBlock
        {
            FontSize = 13,
            TextWrapping = TextWrapping.Wrap,
            TextAlignment = TextAlignment.Center,
            MaxWidth = 440,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        };
        _emptyState = new StackPanel
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Spacing = 8,
            Margin = new Thickness(24, 56, 24, 24),
            Children = { _emptyIcon, _emptyTitle, _emptySubtitle },
        };

        var bodyHost = new StackPanel
        {
            MaxWidth = 860,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(24, 8, 24, 28),
            Spacing = 6,
            Children = { _feedbackBar, _itemsPanel, _emptyState },
        };

        _scroller = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = bodyHost,
        };
        Grid.SetRow(_scroller, 2);
        root.Children.Add(_scroller);

        Content = root;

        Loaded += (_, _) =>
        {
            _veil ??= PageBar.AttachScrollVeil(_header, _scroller);
            ApplyBackdrop();
            ThemeService.Changed -= OnLookChanged;
            ThemeService.Changed += OnLookChanged;
            BackdropPrefs.Changed -= OnLookChanged;
            BackdropPrefs.Changed += OnLookChanged;
        };
        Unloaded += (_, _) =>
        {
            ThemeService.Changed -= OnLookChanged;
            BackdropPrefs.Changed -= OnLookChanged;
            _veil?.Dispose();
            _veil = null;
        };
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        _open = true;
        AppState.ClientChanged -= OnClientChanged;
        AppState.ClientChanged += OnClientChanged;
        SelfImprovementHub.Changed -= OnHubChanged;
        SelfImprovementHub.Changed += OnHubChanged;
        Render();
        _ = SelfImprovementHub.RefreshAsync(force: true);
        if (_tab == SectionTab.LiveMemory)
            _ = SelfImprovementHub.RefreshLiveMemoryAsync(force: true);
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        _open = false;
        AppState.ClientChanged -= OnClientChanged;
        SelfImprovementHub.Changed -= OnHubChanged;
    }

    private void OnClientChanged(Hermes.Core.HermesClient? client)
    {
        ResetInlineEditors();
        PostRender();
        if (_open)
        {
            _ = SelfImprovementHub.RefreshAsync(force: true);
            if (_tab == SectionTab.LiveMemory)
                _ = SelfImprovementHub.RefreshLiveMemoryAsync(force: true);
        }
    }

    private void OnHubChanged() => PostRender();

    private void OnLookChanged()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (AppShutdown.Stopping) return;
            ApplyBackdrop();
            Render();
        });
    }

    private void PostRender()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_open && !AppShutdown.Stopping) Render();
        });
    }

    private void ApplyBackdrop()
    {
        Background = BackdropPainter.CreateBrush(BackdropPlace.App) ?? ThemeBrushes.Get("HQPageBrush");
    }

    private void ResetInlineEditors()
    {
        _editingProposalId = null;
        _editingProposalText = "";
        _editingEntryIndex = null;
        _editingEntryText = "";
        _addingEntry = false;
        _addingEntryText = "";
        _soulDraftKey = null;
        _soulDraft = "";
        _soulDirty = false;
        _soulPreviewDiff = false;
    }

    private void SelectTab(SectionTab tab)
    {
        if (_tab == tab) return;
        _tab = tab;
        if (tab == SectionTab.LiveMemory)
            _ = SelfImprovementHub.RefreshLiveMemoryAsync();
        Render();
    }

    private void SelectLiveDoc(LiveDocKind kind)
    {
        if (_liveDoc == kind) return;
        _liveDoc = kind;
        _editingEntryIndex = null;
        _editingEntryText = "";
        _addingEntry = false;
        _addingEntryText = "";
        Render();
    }

    private void Render()
    {
        if (AppShutdown.Stopping) return;

        var proposals = SelfImprovementHub.Proposals;
        var needsReview = proposals.Where(p => p.NeedsReview).ToList();
        var recent = SelfImprovementHub.RecentUpdates;
        var snapshots = SelfImprovementHub.Snapshots;

        var loading = SelfImprovementHub.IsLoading || (_tab == SectionTab.LiveMemory && SelfImprovementHub.IsLiveLoading);
        _syncRing.IsActive = loading;
        _syncRing.Visibility = loading ? Visibility.Visible : Visibility.Collapsed;

        _tabPendingText.Text = proposals.Count > 0 ? $"Pending Review ({proposals.Count})" : "Pending Review";
        _tabLiveText.Text = "Live Memory";
        _tabHistoryText.Text = snapshots.Count > 0 ? $"History ({snapshots.Count})" : "History";
        _tabRecentText.Text = recent.Count > 0 ? $"Recently Updated ({recent.Count})" : "Recently Updated";
        _tabNeedsReviewText.Text = needsReview.Count > 0 ? $"Needs Review ({needsReview.Count})" : "Needs Review";

        StyleTab(_tabPending, _tabPendingText, _tab == SectionTab.PendingReview);
        StyleTab(_tabLive, _tabLiveText, _tab == SectionTab.LiveMemory);
        StyleTab(_tabHistory, _tabHistoryText, _tab == SectionTab.History);
        StyleTab(_tabRecent, _tabRecentText, _tab == SectionTab.RecentlyUpdated);
        StyleTab(_tabNeedsReview, _tabNeedsReviewText, _tab == SectionTab.NeedsReview);

        if (!string.IsNullOrWhiteSpace(_actionMessage))
        {
            _feedbackBar.Severity = _actionSeverity;
            _feedbackBar.Message = _actionMessage;
            _feedbackBar.IsOpen = true;
        }
        else if (_tab == SectionTab.LiveMemory && !string.IsNullOrWhiteSpace(SelfImprovementHub.LiveError))
        {
            _feedbackBar.Severity = InfoBarSeverity.Warning;
            _feedbackBar.Message = SelfImprovementHub.LiveError;
            _feedbackBar.IsOpen = true;
        }
        else if (SelfImprovementHub.LoadSource == PendingLoadSource.Offline)
        {
            _feedbackBar.Severity = InfoBarSeverity.Warning;
            _feedbackBar.Message = SelfImprovementHub.StatusNote ?? "Gateway is offline.";
            _feedbackBar.IsOpen = true;
        }
        else if (SelfImprovementHub.LoadSource == PendingLoadSource.Error && !string.IsNullOrWhiteSpace(SelfImprovementHub.StatusNote))
        {
            _feedbackBar.Severity = InfoBarSeverity.Error;
            _feedbackBar.Message = SelfImprovementHub.StatusNote;
            _feedbackBar.IsOpen = true;
        }
        else
        {
            _feedbackBar.IsOpen = false;
        }

        _itemsPanel.Children.Clear();
        switch (_tab)
        {
            case SectionTab.PendingReview:
                RenderProposalList(proposals,
                    emptyTitle: "No pending memory proposals",
                    emptySubtitle: SelfImprovementHub.StatusNote
                        ?? "When self-improvement stages memory writes to ~/.hermes/pending/memory, they appear here for approval.");
                break;

            case SectionTab.LiveMemory:
                RenderLiveMemoryTab();
                break;

            case SectionTab.History:
                RenderHistoryTab(snapshots);
                break;

            case SectionTab.RecentlyUpdated:
                RenderRecentList(recent);
                break;

            case SectionTab.NeedsReview:
                RenderProposalList(needsReview,
                    emptyTitle: "Nothing waiting in Needs Review",
                    emptySubtitle: "Proposals flagged for explicit human approval will appear in this queue.");
                break;
        }
    }

    // ------------------------------------------------------------------ Pending proposals + Edit-Before-Approve

    private void RenderProposalList(IReadOnlyList<SelfImprovementProposal> list, string emptyTitle, string emptySubtitle)
    {
        if (list.Count == 0)
        {
            _emptyIcon.Glyph = "\uE9D9";
            _emptyTitle.Text = emptyTitle;
            _emptySubtitle.Text = emptySubtitle;
            _emptyState.Visibility = Visibility.Visible;
            return;
        }

        _emptyState.Visibility = Visibility.Collapsed;
        foreach (var p in list)
            _itemsPanel.Children.Add(BuildProposalCard(p));
    }

    private FrameworkElement BuildProposalCard(SelfImprovementProposal p)
    {
        var busy = _actingIds.Contains(p.Id);
        var editing = string.Equals(_editingProposalId, p.Id, StringComparison.Ordinal);

        var title = new TextBlock
        {
            Text = p.Title,
            FontSize = 14.5,
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        };

        var metaParts = new List<string> { p.Action, p.Target };
        if (p.CreatedAt is { } at)
            metaParts.Add(at.ToLocalTime().ToString("g", CultureInfo.CurrentCulture));
        if (!string.IsNullOrWhiteSpace(p.FileName))
            metaParts.Add(p.FileName);

        var meta = new TextBlock
        {
            Text = string.Join(" · ", metaParts.Where(s => !string.IsNullOrWhiteSpace(s))),
            FontSize = 12,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            TextWrapping = TextWrapping.Wrap,
        };

        var stack = new StackPanel { Spacing = 8 };
        stack.Children.Add(new StackPanel { Spacing = 2, Children = { title, meta } });

        if (!string.IsNullOrWhiteSpace(p.Reason))
        {
            stack.Children.Add(new TextBlock
            {
                Text = p.Reason,
                FontSize = 12.5,
                TextWrapping = TextWrapping.Wrap,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            });
        }

        if (editing)
        {
            if (!string.IsNullOrWhiteSpace(p.PreviousContent) && !_editingProposalIsRawJson)
                stack.Children.Add(MakeContentBox("Current", p.PreviousContent, subtle: true));

            stack.Children.Add(new TextBlock
            {
                Text = _editingProposalHint,
                FontSize = 12,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            });

            var charCount = new TextBlock
            {
                Text = $"{_editingProposalText.Length:N0} chars",
                FontSize = 11.5,
                Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            };

            var editor = new TextBox
            {
                AcceptsReturn = true,
                Text = _editingProposalText,
                TextWrapping = TextWrapping.Wrap,
                MinHeight = 110,
                MaxHeight = 320,
                FontSize = 12.5,
                IsEnabled = !busy,
            };
            ScrollViewer.SetVerticalScrollBarVisibility(editor, ScrollBarVisibility.Auto);
            editor.TextChanged += (_, _) =>
            {
                _editingProposalText = editor.Text;
                charCount.Text = $"{_editingProposalText.Length:N0} chars";
            };
            stack.Children.Add(editor);
            stack.Children.Add(charCount);

            var saveApproveBtn = new Button
            {
                Content = busy ? "Working…" : "Save & Approve",
                IsEnabled = !busy,
                Style = Application.Current.Resources["AccentButtonStyle"] as Style,
            };
            AutomationProperties.SetAutomationId(saveApproveBtn, $"self-improvement.save-approve.{p.Id}");
            saveApproveBtn.Click += async (_, _) => await ApproveEditedAsync(p);

            var cancelEditBtn = new Button
            {
                Content = "Cancel",
                IsEnabled = !busy,
            };
            cancelEditBtn.Click += (_, _) =>
            {
                _editingProposalId = null;
                _editingProposalText = "";
                Render();
            };

            stack.Children.Add(new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 8,
                Margin = new Thickness(0, 2, 0, 0),
                Children = { saveApproveBtn, cancelEditBtn },
            });
        }
        else
        {
            if (!string.IsNullOrWhiteSpace(p.PreviousContent))
            {
                stack.Children.Add(MakeContentBox("Current", p.PreviousContent, subtle: true));
                stack.Children.Add(MakeContentBox("Proposed", p.Content, subtle: false));
            }
            else
            {
                stack.Children.Add(MakeContentBox(null, p.Content, subtle: false));
            }

            var approveBtn = new Button
            {
                Content = busy ? "Working…" : "Approve",
                IsEnabled = !busy,
                Style = Application.Current.Resources["AccentButtonStyle"] as Style,
            };
            AutomationProperties.SetAutomationId(approveBtn, $"self-improvement.approve.{p.Id}");
            AutomationProperties.SetName(approveBtn, $"Approve {p.Title}");
            approveBtn.Click += async (_, _) => await ActAsync(p, approve: true, edited: false);

            var editBtn = new Button
            {
                Content = "Edit",
                IsEnabled = !busy,
            };
            AutomationProperties.SetAutomationId(editBtn, $"self-improvement.edit.{p.Id}");
            AutomationProperties.SetName(editBtn, $"Edit {p.Title}");
            editBtn.Click += (_, _) =>
            {
                var editable = SelfImprovementProposalEditor.GetEditableText(p);
                _editingProposalId = p.Id;
                _editingProposalText = editable.Text;
                _editingProposalIsRawJson = editable.IsRawJson;
                _editingProposalHint = editable.Hint;
                Render();
            };

            var discardBtn = new Button
            {
                Content = "Discard",
                IsEnabled = !busy,
            };
            AutomationProperties.SetAutomationId(discardBtn, $"self-improvement.discard.{p.Id}");
            AutomationProperties.SetName(discardBtn, $"Discard {p.Title}");
            discardBtn.Click += async (_, _) => await ActAsync(p, approve: false, edited: false);

            stack.Children.Add(new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 8,
                Margin = new Thickness(0, 2, 0, 0),
                Children = { approveBtn, editBtn, discardBtn },
            });
        }

        return WrapCard(stack);
    }

    private async Task ApproveEditedAsync(SelfImprovementProposal original)
    {
        var (editedProposal, err) = SelfImprovementProposalEditor.WithEditedText(
            original,
            _editingProposalText,
            _editingProposalIsRawJson);
        if (err != null || editedProposal == null)
        {
            _actionMessage = err ?? "Couldn't apply edits to this proposal.";
            _actionSeverity = InfoBarSeverity.Error;
            Render();
            return;
        }
        await ActAsync(editedProposal, approve: true, edited: true);
    }

    // ------------------------------------------------------------------ Live Memory & SOUL.md Editor

    private void RenderLiveMemoryTab()
    {
        var userDoc = SelfImprovementHub.LiveUserDoc;
        var memoryDoc = SelfImprovementHub.LiveMemoryDoc;
        var soulDoc = SelfImprovementHub.LiveSoulDoc;

        if (userDoc == null && memoryDoc == null && soulDoc == null)
        {
            _emptyIcon.Glyph = "\uE8F1";
            _emptyTitle.Text = SelfImprovementHub.IsLiveLoading ? "Loading live memory…" : "Live memory unavailable";
            _emptySubtitle.Text = SelfImprovementHub.LiveError ?? "Connect to your gateway and press Refresh to load USER.md, MEMORY.md, and SOUL.md.";
            _emptyState.Visibility = Visibility.Visible;
            return;
        }

        _emptyState.Visibility = Visibility.Collapsed;

        // Top toolbar: file selector pills + optional profile picker.
        var toolbar = new Grid { Margin = new Thickness(0, 0, 0, 4) };
        toolbar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        toolbar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var (btnUser, lblUser) = MakeTabButton("self-improvement.live.user", FormatLivePill("USER.md", userDoc), () => SelectLiveDoc(LiveDocKind.User));
        var (btnMem, lblMem) = MakeTabButton("self-improvement.live.memory", FormatLivePill("MEMORY.md", memoryDoc), () => SelectLiveDoc(LiveDocKind.Memory));
        var (btnSoul, lblSoul) = MakeTabButton("self-improvement.live.soul", "SOUL.md", () => SelectLiveDoc(LiveDocKind.Soul));
        StyleTab(btnUser, lblUser, _liveDoc == LiveDocKind.User);
        StyleTab(btnMem, lblMem, _liveDoc == LiveDocKind.Memory);
        StyleTab(btnSoul, lblSoul, _liveDoc == LiveDocKind.Soul);

        toolbar.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Children = { btnUser, btnMem, btnSoul },
        });

        var profiles = SelfImprovementHub.LiveProfiles;
        if (profiles.Count > 1)
        {
            var picker = new ComboBox
            {
                MinWidth = 140,
                VerticalAlignment = VerticalAlignment.Center,
            };
            var activeName = SelfImprovementHub.ActiveProfile;
            var selectedIdx = 0;
            for (var i = 0; i < profiles.Count; i++)
            {
                var p = profiles[i];
                var label = string.IsNullOrWhiteSpace(p.DisplayName) ? p.Name : $"{p.DisplayName} ({p.Name})";
                picker.Items.Add(new ComboBoxItem { Content = label, Tag = p.Name });
                if (string.Equals(p.Name, activeName, StringComparison.OrdinalIgnoreCase))
                    selectedIdx = i;
            }
            picker.SelectedIndex = selectedIdx;
            picker.SelectionChanged += (_, _) =>
            {
                if (picker.SelectedItem is ComboBoxItem { Tag: string chosen }
                    && !string.Equals(chosen, SelfImprovementHub.ActiveProfile, StringComparison.OrdinalIgnoreCase))
                {
                    _editingEntryIndex = null;
                    _addingEntry = false;
                    _soulDraftKey = null;
                    _soulDirty = false;
                    _ = SelfImprovementHub.RefreshLiveMemoryAsync(chosen, force: true);
                }
            };
            Grid.SetColumn(picker, 1);
            toolbar.Children.Add(picker);
        }

        _itemsPanel.Children.Add(toolbar);

        switch (_liveDoc)
        {
            case LiveDocKind.User:
                RenderMemoryCardsEditor(userDoc, "USER.md", "Personal facts, preferences, and context Hermes keeps about you.");
                break;
            case LiveDocKind.Memory:
                RenderMemoryCardsEditor(memoryDoc, "MEMORY.md", "Persistent project notes, environment facts, and lessons Hermes saves.");
                break;
            case LiveDocKind.Soul:
                RenderSoulEditor(soulDoc);
                break;
        }
    }

    private static string FormatLivePill(string name, LiveMemoryDocument? doc)
    {
        if (SelfImprovementHub.HouseholdStatus != null && (name == "USER.md" || name == "MEMORY.md"))
        {
            var key = name == "USER.md" ? "user" : "memory";
            var claimCount = SelfImprovementHub.ClaimsForTarget(key).Count;
            if (claimCount > 0) return $"{name} ({claimCount})";
        }
        if (doc == null) return name;
        var count = MemoryProposalApplier.SplitEntries(doc.Content).Count;
        return count > 0 ? $"{name} ({count})" : name;
    }

    private void RenderMemoryCardsEditor(LiveMemoryDocument? doc, string fileName, string description)
    {
        var hhStatus = SelfImprovementHub.HouseholdStatus;
        var targetKey = fileName.Equals("USER.md", StringComparison.OrdinalIgnoreCase) ? "user" : "memory";
        var hhClaims = hhStatus != null ? SelfImprovementHub.ClaimsForTarget(targetKey) : [];
        if (hhStatus != null && hhClaims.Count > 0)
        {
            RenderHouseholdClaimsView(hhStatus, hhClaims, fileName, description);
            return;
        }

        if (doc == null)
        {
            _itemsPanel.Children.Add(WrapCard(new TextBlock
            {
                Text = $"Couldn't load {fileName} from the gateway.",
                FontSize = 13,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            }));
            return;
        }

        var entries = MemoryProposalApplier.SplitEntries(doc.Content);
        var charCount = doc.Content.Length;
        var limit = doc.CharLimit ?? (fileName == "USER.md" ? LiveMemoryWire.DefaultUserCharLimit : LiveMemoryWire.DefaultMemoryCharLimit);
        var pct = limit > 0 ? (double)charCount / limit * 100.0 : 0.0;

        // Budget summary card.
        var headerRow = new Grid();
        headerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var summaryStack = new StackPanel { Spacing = 2 };
        summaryStack.Children.Add(new TextBlock
        {
            Text = $"{fileName} · {charCount:N0} / {limit:N0} chars ({Math.Round(pct):0}%) · {entries.Count} {(entries.Count == 1 ? "entry" : "entries")}",
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        });
        summaryStack.Children.Add(new TextBlock
        {
            Text = description,
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        });
        headerRow.Children.Add(summaryStack);

        var addBtn = new Button
        {
            Content = "+ Add entry",
            IsEnabled = !_liveBusy && !_addingEntry,
            Style = Application.Current.Resources["AccentButtonStyle"] as Style,
            VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetAutomationId(addBtn, $"self-improvement.live.add.{fileName}");
        addBtn.Click += (_, _) =>
        {
            _addingEntry = true;
            _addingEntryText = "";
            _editingEntryIndex = null;
            Render();
        };
        Grid.SetColumn(addBtn, 1);
        headerRow.Children.Add(addBtn);

        var bar = new ProgressBar
        {
            Minimum = 0,
            Maximum = 100,
            Value = Math.Clamp(pct, 0, 100),
            Margin = new Thickness(0, 6, 0, 0),
        };
        if (pct > 100)
            bar.Foreground = new SolidColorBrush(Color.FromArgb(255, 220, 38, 38));
        else if (pct >= 85)
            bar.Foreground = new SolidColorBrush(Color.FromArgb(255, 217, 119, 6));

        var budgetStack = new StackPanel { Spacing = 4, Children = { headerRow, bar } };
        budgetStack.Children.Add(new TextBlock
        {
            Text = "Claims ledger projection · Rendered from claims.jsonl on the server (direct file edits may be overwritten by hourly drift-remedy until routed through a server claims endpoint).",
            FontSize = 11.5,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        });
        if (pct > 100)
        {
            budgetStack.Children.Add(new TextBlock
            {
                Text = $"Over configured budget by {charCount - limit:N0} chars. Trim or consolidate entries so Hermes doesn't truncate them.",
                FontSize = 11.5,
                TextWrapping = TextWrapping.Wrap,
                Foreground = new SolidColorBrush(Color.FromArgb(255, 220, 38, 38)),
            });
        }
        _itemsPanel.Children.Add(WrapCard(budgetStack));

        // Inline Add Entry composer card.
        if (_addingEntry)
        {
            var newChars = new TextBlock
            {
                Text = $"{_addingEntryText.Trim().Length:N0} chars",
                FontSize = 11.5,
                Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            };
            var box = new TextBox
            {
                PlaceholderText = $"Write a new {fileName} entry…",
                AcceptsReturn = true,
                Text = _addingEntryText,
                TextWrapping = TextWrapping.Wrap,
                MinHeight = 90,
                MaxHeight = 260,
                FontSize = 12.5,
                IsEnabled = !_liveBusy,
            };
            ScrollViewer.SetVerticalScrollBarVisibility(box, ScrollBarVisibility.Auto);
            box.TextChanged += (_, _) =>
            {
                _addingEntryText = box.Text;
                newChars.Text = $"{_addingEntryText.Trim().Length:N0} chars";
            };

            var saveNewBtn = new Button
            {
                Content = _liveBusy ? "Saving…" : "Save entry",
                IsEnabled = !_liveBusy,
                Style = Application.Current.Resources["AccentButtonStyle"] as Style,
            };
            saveNewBtn.Click += async (_, _) =>
            {
                var trimmed = _addingEntryText.Trim();
                if (trimmed.Length == 0)
                {
                    _actionMessage = "Entry text can't be empty.";
                    _actionSeverity = InfoBarSeverity.Warning;
                    Render();
                    return;
                }
                var updated = new List<string>(entries) { trimmed };
                await SaveEntriesAsync(doc, updated, $"Added entry to {fileName}");
                _addingEntry = false;
                _addingEntryText = "";
                if (_open) Render();
            };

            var cancelNewBtn = new Button { Content = "Cancel", IsEnabled = !_liveBusy };
            cancelNewBtn.Click += (_, _) =>
            {
                _addingEntry = false;
                _addingEntryText = "";
                Render();
            };

            _itemsPanel.Children.Add(WrapCard(new StackPanel
            {
                Spacing = 8,
                Children =
                {
                    new TextBlock { Text = $"New {fileName} entry", FontSize = 13.5, FontWeight = FontWeights.SemiBold },
                    box,
                    new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 8,
                        Children = { saveNewBtn, cancelNewBtn, newChars },
                    },
                },
            }));
        }

        if (entries.Count == 0 && !_addingEntry)
        {
            _itemsPanel.Children.Add(WrapCard(new TextBlock
            {
                Text = $"{fileName} has no entries yet. Click \"+ Add entry\" to add one.",
                FontSize = 13,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            }));
            return;
        }

        for (var i = 0; i < entries.Count; i++)
        {
            var idx = i;
            var entryText = entries[idx];
            var isEditing = _editingEntryIndex == idx;

            var cardHeader = new Grid();
            cardHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            cardHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            cardHeader.Children.Add(new TextBlock
            {
                Text = $"#{idx + 1} · {entryText.Length:N0} chars",
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            });

            if (!isEditing)
            {
                var btnRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };

                var editEntryBtn = MakeCompactButton("Edit", "Edit entry", !_liveBusy);
                editEntryBtn.Click += (_, _) =>
                {
                    _editingEntryIndex = idx;
                    _editingEntryText = entryText;
                    _addingEntry = false;
                    Render();
                };
                btnRow.Children.Add(editEntryBtn);

                if (idx > 0)
                {
                    var upBtn = MakeCompactButton("↑", "Move entry up", !_liveBusy);
                    upBtn.Click += async (_, _) =>
                    {
                        var reordered = new List<string>(entries);
                        (reordered[idx - 1], reordered[idx]) = (reordered[idx], reordered[idx - 1]);
                        await SaveEntriesAsync(doc, reordered, $"Reordered entry #{idx + 1} in {fileName}");
                    };
                    btnRow.Children.Add(upBtn);
                }

                if (idx < entries.Count - 1)
                {
                    var downBtn = MakeCompactButton("↓", "Move entry down", !_liveBusy);
                    downBtn.Click += async (_, _) =>
                    {
                        var reordered = new List<string>(entries);
                        (reordered[idx + 1], reordered[idx]) = (reordered[idx], reordered[idx + 1]);
                        await SaveEntriesAsync(doc, reordered, $"Reordered entry #{idx + 1} in {fileName}");
                    };
                    btnRow.Children.Add(downBtn);
                }

                var delBtn = MakeCompactButton("Delete", "Delete entry", !_liveBusy);
                delBtn.Click += async (_, _) =>
                {
                    var trimmed = new List<string>(entries);
                    trimmed.RemoveAt(idx);
                    await SaveEntriesAsync(doc, trimmed, $"Removed entry #{idx + 1} from {fileName}");
                };
                btnRow.Children.Add(delBtn);

                Grid.SetColumn(btnRow, 1);
                cardHeader.Children.Add(btnRow);

                var stack = new StackPanel { Spacing = 6 };
                stack.Children.Add(cardHeader);
                stack.Children.Add(new TextBlock
                {
                    Text = entryText,
                    FontSize = 13,
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true,
                    Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
                });
                _itemsPanel.Children.Add(WrapCard(stack));
            }
            else
            {
                var deltaText = new TextBlock
                {
                    Text = FormatCharDelta(entryText.Length, _editingEntryText.Trim().Length),
                    FontSize = 11.5,
                    VerticalAlignment = VerticalAlignment.Center,
                    Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
                };
                var box = new TextBox
                {
                    AcceptsReturn = true,
                    Text = _editingEntryText,
                    TextWrapping = TextWrapping.Wrap,
                    MinHeight = 90,
                    MaxHeight = 280,
                    FontSize = 12.5,
                    IsEnabled = !_liveBusy,
                };
                ScrollViewer.SetVerticalScrollBarVisibility(box, ScrollBarVisibility.Auto);
                box.TextChanged += (_, _) =>
                {
                    _editingEntryText = box.Text;
                    deltaText.Text = FormatCharDelta(entryText.Length, _editingEntryText.Trim().Length);
                };

                var saveBtn = new Button
                {
                    Content = _liveBusy ? "Saving…" : "Save",
                    IsEnabled = !_liveBusy,
                    Style = Application.Current.Resources["AccentButtonStyle"] as Style,
                };
                saveBtn.Click += async (_, _) =>
                {
                    var trimmed = _editingEntryText.Trim();
                    if (trimmed.Length == 0)
                    {
                        _actionMessage = "Entry text can't be empty. Use Delete to remove an entry.";
                        _actionSeverity = InfoBarSeverity.Warning;
                        Render();
                        return;
                    }
                    var updated = new List<string>(entries) { [idx] = trimmed };
                    await SaveEntriesAsync(doc, updated, $"Edited entry #{idx + 1} in {fileName}");
                    _editingEntryIndex = null;
                    _editingEntryText = "";
                    if (_open) Render();
                };

                var cancelBtn = new Button { Content = "Cancel", IsEnabled = !_liveBusy };
                cancelBtn.Click += (_, _) =>
                {
                    _editingEntryIndex = null;
                    _editingEntryText = "";
                    Render();
                };

                var stack = new StackPanel { Spacing = 8 };
                stack.Children.Add(cardHeader);
                stack.Children.Add(box);
                stack.Children.Add(new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 8,
                    Children = { saveBtn, cancelBtn, deltaText },
                });
                _itemsPanel.Children.Add(WrapCard(stack));
            }
        }
    }

    private void RenderHouseholdClaimsView(
        HouseholdStatus status,
        IReadOnlyList<HouseholdClaimCard> allClaims,
        string fileName,
        string description)
    {
        var isUser = fileName.Equals("USER.md", StringComparison.OrdinalIgnoreCase);
        var cap = isUser ? status.UserCap : status.MemoryCap;
        var used = cap?.Used ?? allClaims.Sum(c => c.Chars);
        var limit = cap?.Limit ?? (isUser ? LiveMemoryWire.DefaultUserCharLimit : LiveMemoryWire.DefaultMemoryCharLimit);
        var pct = limit > 0 ? (double)used / limit * 100.0 : 0.0;
        var protectedCount = allClaims.Count(c => c.Protected);
        var lineageCount = allClaims.Count(c => c.SupersedesChain.Count > 0);

        // Live server claims ledger header + caps bar.
        var headerRow = new Grid { ColumnSpacing = 10 };
        headerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var summaryStack = new StackPanel { Spacing = 2 };
        summaryStack.Children.Add(new TextBlock
        {
            Text = $"{fileName} · {used:N0} / {limit:N0} chars ({Math.Round(pct):0}%) · {allClaims.Count} live claims",
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        });
        summaryStack.Children.Add(new TextBlock
        {
            Text = $"{description} · {protectedCount} protected · {lineageCount} with lineage · plugin v{status.Version}",
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        });
        headerRow.Children.Add(summaryStack);

        var writeGateColor = status.WriteEnabled
            ? Color.FromArgb(255, 0x3F, 0xB9, 0x50)
            : Color.FromArgb(255, 0xFF, 0xB3, 0x47);
        var writeGatePill = new Border
        {
            Padding = new Thickness(9, 4, 9, 4),
            CornerRadius = new CornerRadius(10),
            VerticalAlignment = VerticalAlignment.Center,
            Background = new SolidColorBrush(Color.FromArgb(38, writeGateColor.R, writeGateColor.G, writeGateColor.B)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(135, writeGateColor.R, writeGateColor.G, writeGateColor.B)),
            BorderThickness = new Thickness(1),
            Child = new TextBlock
            {
                Text = status.WriteEnabled ? "Ledger writes enabled" : "Read-only (write_disabled)",
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(writeGateColor),
            },
        };
        Grid.SetColumn(writeGatePill, 1);
        headerRow.Children.Add(writeGatePill);

        var bar = new ProgressBar
        {
            Minimum = 0,
            Maximum = 100,
            Value = Math.Clamp(pct, 0, 100),
            Margin = new Thickness(0, 6, 0, 0),
        };
        if (pct > 100)
            bar.Foreground = new SolidColorBrush(Color.FromArgb(255, 220, 38, 38));
        else if (pct >= 85)
            bar.Foreground = new SolidColorBrush(Color.FromArgb(255, 217, 119, 6));

        var budgetStack = new StackPanel { Spacing = 4, Children = { headerRow, bar } };
        budgetStack.Children.Add(new TextBlock
        {
            Text = status.WriteEnabled
                ? "Live claims ledger via /api/plugins/limen-household. Bare .md writes remain blocked to prevent drift."
                : "Live claims ledger via /api/plugins/limen-household. Writes are currently locked on the server (409 write_disabled); direct .md edits are blocked so hourly drift-remedy cannot revert them.",
            FontSize = 11.5,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        });
        _itemsPanel.Children.Add(WrapCard(budgetStack));

        // Search & filter bar (keeps 309+ live claims snappy to browse).
        var searchBox = new TextBox
        {
            Text = _claimsSearch,
            PlaceholderText = $"Search {allClaims.Count} claims or claim id…",
            FontSize = 12.5,
            MinWidth = 220,
        };
        searchBox.TextChanged += (_, _) =>
        {
            if (_claimsSearch == searchBox.Text) return;
            _claimsSearch = searchBox.Text;
            Render();
        };

        var filterPills = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        filterPills.Children.Add(MakeClaimsFilterPill($"All ({allClaims.Count})", "all"));
        filterPills.Children.Add(MakeClaimsFilterPill($"Protected ({protectedCount})", "protected"));
        filterPills.Children.Add(MakeClaimsFilterPill($"Lineage ({lineageCount})", "lineage"));

        var filterGrid = new Grid { ColumnSpacing = 10 };
        filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        filterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        filterGrid.Children.Add(searchBox);
        Grid.SetColumn(filterPills, 1);
        filterGrid.Children.Add(filterPills);
        _itemsPanel.Children.Add(WrapCard(filterGrid));

        var needle = _claimsSearch.Trim();
        var filtered = allClaims.Where(c =>
        {
            if (_claimsFilter == "protected" && !c.Protected) return false;
            if (_claimsFilter == "lineage" && c.SupersedesChain.Count == 0) return false;
            if (needle.Length > 0
                && !c.Text.Contains(needle, StringComparison.OrdinalIgnoreCase)
                && !c.ClaimId.Contains(needle, StringComparison.OrdinalIgnoreCase))
                return false;
            return true;
        }).ToList();

        if (filtered.Count == 0)
        {
            _itemsPanel.Children.Add(WrapCard(new TextBlock
            {
                Text = "No claims match the current filter.",
                FontSize = 13,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            }));
            return;
        }

        foreach (var card in filtered)
        {
            var c = card;
            var cardHeader = new Grid { ColumnSpacing = 8 };
            cardHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            cardHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var metaRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            metaRow.Children.Add(new TextBlock
            {
                Text = $"#{c.Index} · {c.Chars:N0} chars · {c.ClaimId}",
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            });
            if (c.Protected)
            {
                var protColor = Color.FromArgb(255, 0xFF, 0xB3, 0x47);
                metaRow.Children.Add(new Border
                {
                    Padding = new Thickness(6, 1, 6, 1),
                    CornerRadius = new CornerRadius(6),
                    Background = new SolidColorBrush(Color.FromArgb(38, protColor.R, protColor.G, protColor.B)),
                    BorderBrush = new SolidColorBrush(Color.FromArgb(130, protColor.R, protColor.G, protColor.B)),
                    BorderThickness = new Thickness(1),
                    Child = new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 4,
                        Children =
                        {
                            new FontIcon { Glyph = "\uE72E", FontSize = 10, Foreground = new SolidColorBrush(protColor) },
                            new TextBlock { Text = "Protected", FontSize = 10.5, FontWeight = FontWeights.SemiBold, Foreground = new SolidColorBrush(protColor) },
                        },
                    },
                });
            }
            cardHeader.Children.Add(metaRow);

            var chainCount = c.SupersedesChain.Count;
            var isExpanded = chainCount > 0 && _expandedLineageIds.Contains(c.ClaimId);
            if (chainCount > 0)
            {
                var chainLabel = HouseholdViewHelpers.FormatChainBadge(chainCount);
                var lineageBtn = MakeCompactButton(
                    isExpanded ? $"Hide lineage ({chainCount:N0})" : $"{chainLabel} · Lineage ›",
                    $"Toggle supersedes lineage for {c.ClaimId}",
                    enabled: true);
                lineageBtn.Click += async (_, _) =>
                {
                    if (!_expandedLineageIds.Add(c.ClaimId))
                    {
                        _expandedLineageIds.Remove(c.ClaimId);
                        Render();
                        return;
                    }
                    if (SelfImprovementHub.CachedLineage(c.ClaimId) == null && _loadingLineageIds.Add(c.ClaimId))
                    {
                        Render();
                        try { await SelfImprovementHub.LoadClaimLineageAsync(c.ClaimId); }
                        finally
                        {
                            _loadingLineageIds.Remove(c.ClaimId);
                            if (_open) Render();
                        }
                    }
                    else
                    {
                        Render();
                    }
                };
                Grid.SetColumn(lineageBtn, 1);
                cardHeader.Children.Add(lineageBtn);
            }

            var stack = new StackPanel { Spacing = 6 };
            stack.Children.Add(cardHeader);
            stack.Children.Add(new TextBlock
            {
                Text = c.Text,
                FontSize = 13,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
                Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
            });

            // Collapsed-by-default supersedes chain viewer (windowed so ~756-claim chains never lag).
            if (isExpanded)
            {
                var lineageBox = new StackPanel { Spacing = 6 };
                if (_loadingLineageIds.Contains(c.ClaimId))
                {
                    lineageBox.Children.Add(new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 8,
                        Children =
                        {
                            new ProgressRing { Width = 14, Height = 14, IsActive = true },
                            new TextBlock
                            {
                                Text = $"Loading {chainCount:N0}-claim lineage…",
                                FontSize = 12,
                                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                            },
                        },
                    });
                }
                else
                {
                    var entries = SelfImprovementHub.CachedLineage(c.ClaimId) ?? [];
                    if (entries.Count == 0)
                    {
                        lineageBox.Children.Add(new TextBlock
                        {
                            Text = "No lineage records returned for this claim.",
                            FontSize = 12,
                            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                        });
                    }
                    else
                    {
                        var take = _lineageLimits.TryGetValue(c.ClaimId, out var lim) ? lim : HouseholdViewHelpers.DefaultLineagePageSize;
                        var (visible, hidden, oldest) = HouseholdViewHelpers.SliceLineageNewestFirst(entries, take);
                        lineageBox.Children.Add(new TextBlock
                        {
                            Text = $"Lineage history · showing newest {visible.Count:N0} of {entries.Count:N0}",
                            FontSize = 11.5,
                            FontWeight = FontWeights.SemiBold,
                            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                        });

                        foreach (var rev in visible)
                        {
                            var when = HouseholdViewHelpers.FormatTimestampShort(rev.Timestamp);
                            var headParts = new List<string> { rev.Id };
                            if (!string.IsNullOrWhiteSpace(rev.Action)) headParts.Add(rev.Action!);
                            if (!string.IsNullOrWhiteSpace(when)) headParts.Add(when);
                            if (!string.IsNullOrWhiteSpace(rev.Note)) headParts.Add(rev.Note!);

                            var revStack = new StackPanel { Spacing = 2 };
                            revStack.Children.Add(new TextBlock
                            {
                                Text = string.Join(" · ", headParts),
                                FontSize = 11,
                                FontWeight = FontWeights.SemiBold,
                                Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
                            });
                            if (!string.IsNullOrWhiteSpace(rev.Content))
                            {
                                var preview = rev.Content!.Trim();
                                if (preview.Length > 280) preview = preview[..279] + "…";
                                revStack.Children.Add(new TextBlock
                                {
                                    Text = preview,
                                    FontSize = 12,
                                    TextWrapping = TextWrapping.Wrap,
                                    IsTextSelectionEnabled = true,
                                    Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                                });
                            }
                            lineageBox.Children.Add(new Border
                            {
                                Padding = new Thickness(8, 6, 8, 6),
                                CornerRadius = new CornerRadius(6),
                                Background = ThemeBrushes.Get("SubtleFillColorSecondaryBrush"),
                                Child = revStack,
                            });
                        }

                        if (hidden > 0)
                        {
                            var moreRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                            var showMoreBtn = MakeCompactButton($"Show older (+25 · {hidden:N0} left)", "Show older lineage entries", enabled: true);
                            showMoreBtn.Click += (_, _) =>
                            {
                                _lineageLimits[c.ClaimId] = take + 25;
                                Render();
                            };
                            moreRow.Children.Add(showMoreBtn);
                            if (oldest != null)
                            {
                                var origWhen = HouseholdViewHelpers.FormatTimestampShort(oldest.Timestamp);
                                moreRow.Children.Add(new TextBlock
                                {
                                    Text = $"Origin: {oldest.Id}{(string.IsNullOrWhiteSpace(origWhen) ? "" : $" · {origWhen}")}",
                                    FontSize = 11.5,
                                    VerticalAlignment = VerticalAlignment.Center,
                                    Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
                                });
                            }
                            lineageBox.Children.Add(moreRow);
                        }
                    }
                }

                stack.Children.Add(new Border
                {
                    Padding = new Thickness(10, 8, 10, 8),
                    CornerRadius = new CornerRadius(8),
                    BorderThickness = new Thickness(1),
                    BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush"),
                    Background = ThemeBrushes.Get("CardBackgroundFillColorSecondaryBrush"),
                    Child = lineageBox,
                });
            }

            _itemsPanel.Children.Add(WrapCard(stack));
        }
    }

    private Button MakeClaimsFilterPill(string label, string key)
    {
        var active = string.Equals(_claimsFilter, key, StringComparison.Ordinal);
        var btn = new Button
        {
            Content = label,
            FontSize = 12,
            Padding = new Thickness(10, 4, 10, 4),
            CornerRadius = new CornerRadius(12),
            Style = active
                ? Application.Current.Resources["AccentButtonStyle"] as Style
                : Application.Current.Resources["QuietButtonStyle"] as Style,
        };
        btn.Click += (_, _) =>
        {
            if (_claimsFilter == key) return;
            _claimsFilter = key;
            Render();
        };
        return btn;
    }

    private void RenderSoulEditor(LiveMemoryDocument? doc)
    {
        if (doc == null)
        {
            _itemsPanel.Children.Add(WrapCard(new TextBlock
            {
                Text = "Couldn't load SOUL.md from the gateway.",
                FontSize = 13,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            }));
            return;
        }

        var key = $"{doc.Profile}:{doc.GatewayPath}";
        if (!string.Equals(_soulDraftKey, key, StringComparison.Ordinal) || !_soulDirty)
        {
            _soulDraftKey = key;
            _soulDraft = doc.Content;
            _soulDirty = false;
        }

        var lineCount = string.IsNullOrEmpty(_soulDraft) ? 0 : _soulDraft.Replace("\r\n", "\n").Split('\n').Length;
        var statsText = new TextBlock
        {
            Text = $"SOUL.md · {_soulDraft.Length:N0} chars · {lineCount:N0} {(lineCount == 1 ? "line" : "lines")}" + (_soulDirty ? " · Unsaved changes" : ""),
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        };

        var diffToggle = new Button
        {
            Content = _soulPreviewDiff ? "Hide Diff" : "Preview Diff",
            IsEnabled = _soulDirty,
        };
        diffToggle.Click += (_, _) =>
        {
            _soulPreviewDiff = !_soulPreviewDiff;
            Render();
        };

        var revertBtn = new Button
        {
            Content = "Revert",
            IsEnabled = _soulDirty && !_liveBusy,
        };
        revertBtn.Click += (_, _) =>
        {
            _soulDraft = doc.Content;
            _soulDirty = false;
            _soulPreviewDiff = false;
            Render();
        };

        var saveBtn = new Button
        {
            Content = _liveBusy ? "Saving…" : "Save SOUL.md",
            IsEnabled = _soulDirty && !_liveBusy,
            Style = Application.Current.Resources["AccentButtonStyle"] as Style,
        };
        AutomationProperties.SetAutomationId(saveBtn, "self-improvement.live.save-soul");
        saveBtn.Click += async (_, _) =>
        {
            _liveBusy = true;
            Render();
            try
            {
                var (ok, msg) = await SelfImprovementHub.SaveLiveDocumentAsync(doc, _soulDraft, "Edited SOUL.md");
                _actionMessage = msg;
                _actionSeverity = ok ? InfoBarSeverity.Success : InfoBarSeverity.Error;
                if (ok)
                {
                    _soulDirty = false;
                    _soulPreviewDiff = false;
                }
            }
            finally
            {
                _liveBusy = false;
                if (_open) Render();
            }
        };

        var topBar = new Grid();
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.Children.Add(statsText);
        var btnBar = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Children = { diffToggle, revertBtn, saveBtn },
        };
        Grid.SetColumn(btnBar, 1);
        topBar.Children.Add(btnBar);

        var stack = new StackPanel { Spacing = 8 };
        stack.Children.Add(topBar);
        stack.Children.Add(new TextBlock
        {
            Text = "Primary identity, tone, and behavior instructions for this profile. Edits take effect on new chats.",
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        });

        if (_soulPreviewDiff && _soulDirty)
        {
            var diffLines = MemoryTextDiff.ComputeLines(doc.Content, _soulDraft, contextLines: 2);
            stack.Children.Add(BuildDiffBox(diffLines, maxLines: 40));
        }

        var box = new TextBox
        {
            AcceptsReturn = true,
            Text = _soulDraft,
            PlaceholderText = "This profile doesn't have a SOUL.md yet. Write instructions here and click Save SOUL.md.",
            TextWrapping = TextWrapping.Wrap,
            MinHeight = 320,
            MaxHeight = 560,
            FontSize = 12.5,
            IsEnabled = !_liveBusy,
        };
        ScrollViewer.SetVerticalScrollBarVisibility(box, ScrollBarVisibility.Auto);
        box.TextChanged += (_, _) =>
        {
            _soulDraft = box.Text;
            var nowDirty = !string.Equals(_soulDraft, doc.Content, StringComparison.Ordinal);
            var dirtyFlipped = nowDirty != _soulDirty;
            _soulDirty = nowDirty;
            var lines = string.IsNullOrEmpty(_soulDraft) ? 0 : _soulDraft.Replace("\r\n", "\n").Split('\n').Length;
            statsText.Text = $"SOUL.md · {_soulDraft.Length:N0} chars · {lines:N0} {(lines == 1 ? "line" : "lines")}" + (_soulDirty ? " · Unsaved changes" : "");
            if (dirtyFlipped)
            {
                diffToggle.IsEnabled = _soulDirty;
                revertBtn.IsEnabled = _soulDirty && !_liveBusy;
                saveBtn.IsEnabled = _soulDirty && !_liveBusy;
                if (!_soulDirty) _soulPreviewDiff = false;
            }
        };
        stack.Children.Add(box);

        _itemsPanel.Children.Add(WrapCard(stack));
    }

    private async Task SaveEntriesAsync(LiveMemoryDocument doc, List<string> entries, string reason)
    {
        _liveBusy = true;
        Render();
        try
        {
            var nextContent = MemoryProposalApplier.JoinEntries(entries);
            var (ok, msg) = await SelfImprovementHub.SaveLiveDocumentAsync(doc, nextContent, reason);
            _actionMessage = msg;
            _actionSeverity = ok ? InfoBarSeverity.Success : InfoBarSeverity.Error;
        }
        finally
        {
            _liveBusy = false;
            if (_open) Render();
        }
    }

    // ------------------------------------------------------------------ Snapshot History & Rollback

    private void RenderHistoryTab(IReadOnlyList<MemorySnapshot> snapshots)
    {
        if (snapshots.Count == 0)
        {
            _emptyIcon.Glyph = "\uE81C";
            _emptyTitle.Text = "No memory snapshots yet";
            _emptySubtitle.Text = "Every time you approve a proposal or edit USER.md, MEMORY.md, or SOUL.md, a local snapshot is saved here for diffing and one-click rollback.";
            _emptyState.Visibility = Visibility.Visible;
            return;
        }

        _emptyState.Visibility = Visibility.Collapsed;
        foreach (var snap in snapshots)
            _itemsPanel.Children.Add(BuildSnapshotCard(snap));
    }

    private FrameworkElement BuildSnapshotCard(MemorySnapshot snap)
    {
        var busy = _actingIds.Contains("snap:" + snap.Id);
        var expanded = _expandedDiffIds.Contains(snap.Id);
        var diffLines = MemoryTextDiff.ComputeLines(snap.BeforeContent, snap.AfterContent, contextLines: 2);
        var deltaStr = FormatCharDelta(snap.BeforeContent.Length, snap.AfterContent.Length);

        var header = new Grid();
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var titleParts = new List<string> { snap.FileName };
        if (!string.IsNullOrWhiteSpace(snap.Profile) && !string.Equals(snap.Profile, "default", StringComparison.OrdinalIgnoreCase))
            titleParts.Add(snap.Profile);
        titleParts.Add(deltaStr);

        var titleStack = new StackPanel { Spacing = 2 };
        titleStack.Children.Add(new TextBlock
        {
            Text = snap.Reason,
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        });
        titleStack.Children.Add(new TextBlock
        {
            Text = string.Join(" · ", titleParts),
            FontSize = 12,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        });
        header.Children.Add(titleStack);

        var stamp = new TextBlock
        {
            Text = snap.CreatedAt.ToLocalTime().ToString("g", CultureInfo.CurrentCulture),
            FontSize = 12,
            Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            VerticalAlignment = VerticalAlignment.Top,
        };
        Grid.SetColumn(stamp, 1);
        header.Children.Add(stamp);

        var stack = new StackPanel { Spacing = 8 };
        stack.Children.Add(header);

        if (diffLines.Count > 0)
        {
            var limit = expanded ? int.MaxValue : 14;
            stack.Children.Add(BuildDiffBox(diffLines, maxLines: limit));
        }

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var restoreBtn = new Button
        {
            Content = busy ? "Restoring…" : "Restore previous",
            IsEnabled = !busy,
            Style = Application.Current.Resources["AccentButtonStyle"] as Style,
        };
        AutomationProperties.SetAutomationId(restoreBtn, $"self-improvement.history.restore.{snap.Id}");
        restoreBtn.Click += async (_, _) => await RestoreSnapshotAsync(snap);
        actions.Children.Add(restoreBtn);

        if (diffLines.Count > 14)
        {
            var toggleDiffBtn = new Button
            {
                Content = expanded ? "Show less" : $"Show all {diffLines.Count} lines",
            };
            toggleDiffBtn.Click += (_, _) =>
            {
                if (!_expandedDiffIds.Remove(snap.Id)) _expandedDiffIds.Add(snap.Id);
                Render();
            };
            actions.Children.Add(toggleDiffBtn);
        }

        var removeBtn = new Button
        {
            Content = "Remove",
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            IsEnabled = !busy,
        };
        removeBtn.Click += (_, _) => SelfImprovementHub.DeleteSnapshot(snap.Id);
        actions.Children.Add(removeBtn);

        stack.Children.Add(actions);
        return WrapCard(stack);
    }

    private async Task RestoreSnapshotAsync(MemorySnapshot snap)
    {
        var key = "snap:" + snap.Id;
        if (!_actingIds.Add(key)) return;
        Render();
        try
        {
            var (ok, msg) = await SelfImprovementHub.RestoreSnapshotAsync(snap);
            _actionMessage = msg;
            _actionSeverity = ok ? InfoBarSeverity.Success : InfoBarSeverity.Error;
        }
        finally
        {
            _actingIds.Remove(key);
            if (_open) Render();
        }
    }

    // ------------------------------------------------------------------ Recently Updated

    private void RenderRecentList(IReadOnlyList<SelfImprovementUpdateEntry> list)
    {
        if (list.Count == 0)
        {
            _emptyIcon.Glyph = "\uE81C";
            _emptyTitle.Text = "No recent self-improvement updates";
            _emptySubtitle.Text = "Completed turns that write to memory or skills appear here, along with a direct link back to the chat.";
            _emptyState.Visibility = Visibility.Visible;
            return;
        }

        _emptyState.Visibility = Visibility.Collapsed;
        foreach (var entry in list)
            _itemsPanel.Children.Add(BuildRecentCard(entry));
    }

    private FrameworkElement BuildRecentCard(SelfImprovementUpdateEntry entry)
    {
        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var label = new TextBlock
        {
            Text = entry.Label,
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var stamp = new TextBlock
        {
            Text = entry.At.ToLocalTime().ToString("g", CultureInfo.CurrentCulture),
            FontSize = 12,
            Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(stamp, 1);
        head.Children.Add(label);
        head.Children.Add(stamp);

        var stack = new StackPanel { Spacing = 6 };
        stack.Children.Add(head);

        if (!string.IsNullOrWhiteSpace(entry.Detail))
        {
            stack.Children.Add(new TextBlock
            {
                Text = entry.Detail,
                FontSize = 13,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            });
        }

        if (!string.IsNullOrWhiteSpace(entry.SessionId))
        {
            var openChat = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                Padding = new Thickness(8, 4, 8, 4),
                Content = new TextBlock
                {
                    Text = $"Open chat: {entry.SessionTitle}",
                    FontSize = 12,
                    Foreground = ThemeBrushes.Get("AccentTextFillColorPrimaryBrush"),
                },
            };
            AutomationProperties.SetName(openChat, $"Open chat {entry.SessionTitle}");
            openChat.Click += (_, _) => Navigator.Go(new ChatDestination(entry.Profile, entry.SessionId, entry.SessionTitle));
            stack.Children.Add(openChat);
        }

        return WrapCard(stack);
    }

    // ------------------------------------------------------------------ Shared Actions & UI Builders

    private async Task ActAsync(SelfImprovementProposal p, bool approve, bool edited)
    {
        if (!_actingIds.Add(p.Id)) return;
        Render();
        try
        {
            var result = await SelfImprovementHub.ActOnProposalAsync(p, approve, edited);
            _actionMessage = result.Message;
            _actionSeverity = result.Succeeded
                ? InfoBarSeverity.Success
                : result.EndpointUnavailable
                    ? InfoBarSeverity.Informational
                    : InfoBarSeverity.Error;
            if (result.Succeeded && string.Equals(_editingProposalId, p.Id, StringComparison.Ordinal))
            {
                _editingProposalId = null;
                _editingProposalText = "";
            }
        }
        finally
        {
            _actingIds.Remove(p.Id);
            if (_open) Render();
        }
    }

    private FrameworkElement BuildDiffBox(IReadOnlyList<MemoryDiffLine> lines, int maxLines)
    {
        var dark = ActualTheme == ElementTheme.Dark;
        var addBg = new SolidColorBrush(Color.FromArgb((byte)(dark ? 54 : 38), 34, 197, 94));
        var remBg = new SolidColorBrush(Color.FromArgb((byte)(dark ? 54 : 38), 239, 68, 68));
        var addFg = new SolidColorBrush(dark ? Color.FromArgb(255, 134, 239, 172) : Color.FromArgb(255, 21, 128, 61));
        var remFg = new SolidColorBrush(dark ? Color.FromArgb(255, 252, 165, 165) : Color.FromArgb(255, 185, 28, 28));

        var panel = new StackPanel { Spacing = 1 };
        var count = Math.Min(lines.Count, maxLines);
        for (var i = 0; i < count; i++)
        {
            var line = lines[i];
            var prefix = line.Kind switch
            {
                MemoryDiffKind.Added => "+ ",
                MemoryDiffKind.Removed => "− ",
                _ => "  ",
            };
            var row = new Border
            {
                Padding = new Thickness(8, 2, 8, 2),
                CornerRadius = new CornerRadius(4),
                Background = line.Kind switch
                {
                    MemoryDiffKind.Added => addBg,
                    MemoryDiffKind.Removed => remBg,
                    _ => new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                },
                Child = new TextBlock
                {
                    Text = prefix + line.Text,
                    FontSize = 12,
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true,
                    Foreground = line.Kind switch
                    {
                        MemoryDiffKind.Added => addFg,
                        MemoryDiffKind.Removed => remFg,
                        _ => ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                    },
                },
            };
            panel.Children.Add(row);
        }

        if (lines.Count > maxLines)
        {
            panel.Children.Add(new TextBlock
            {
                Text = $"… {lines.Count - maxLines} more diff line{(lines.Count - maxLines == 1 ? "" : "s")}",
                FontSize = 11.5,
                Margin = new Thickness(8, 4, 8, 2),
                Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            });
        }

        return new Border
        {
            Padding = new Thickness(6, 6, 6, 6),
            CornerRadius = new CornerRadius(8),
            Background = ThemeBrushes.Get("LayerFillColorDefaultBrush"),
            BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush"),
            BorderThickness = new Thickness(1),
            Child = panel,
        };
    }

    private static string FormatCharDelta(int beforeLen, int afterLen)
    {
        var delta = afterLen - beforeLen;
        return delta > 0 ? $"+{delta:N0} chars"
            : delta < 0 ? $"−{Math.Abs(delta):N0} chars"
            : "0 chars";
    }

    private static Button MakeCompactButton(string text, string tooltip, bool enabled)
    {
        var btn = new Button
        {
            Content = text,
            FontSize = 11.5,
            Padding = new Thickness(8, 3, 8, 3),
            IsEnabled = enabled,
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
        };
        ToolTipService.SetToolTip(btn, tooltip);
        return btn;
    }

    private static FrameworkElement MakeContentBox(string? heading, string text, bool subtle)
    {
        var stack = new StackPanel { Spacing = 4 };
        if (!string.IsNullOrWhiteSpace(heading))
        {
            stack.Children.Add(new TextBlock
            {
                Text = heading,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            });
        }
        stack.Children.Add(new TextBlock
        {
            Text = text,
            FontSize = 12.5,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            Foreground = ThemeBrushes.Get(subtle ? "TextFillColorSecondaryBrush" : "TextFillColorPrimaryBrush"),
        });

        return new Border
        {
            Padding = new Thickness(12, 10, 12, 10),
            CornerRadius = new CornerRadius(8),
            Background = ThemeBrushes.Get(subtle ? "SubtleFillColorTertiaryBrush" : "LayerFillColorDefaultBrush"),
            BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush"),
            BorderThickness = new Thickness(1),
            Child = stack,
        };
    }

    private static Border WrapCard(UIElement child) => new()
    {
        Padding = new Thickness(16, 14, 16, 14),
        CornerRadius = new CornerRadius(12),
        BorderThickness = new Thickness(1),
        Background = ThemeBrushes.Get("HQSoftCardBrush"),
        BorderBrush = ThemeBrushes.Get("HQSoftCardStrokeBrush"),
        Child = child,
    };

    private static (Button Button, TextBlock Label) MakeTabButton(string automationId, string text, Action onClick)
    {
        var label = new TextBlock { Text = text, FontSize = 12.5 };
        var btn = new Button
        {
            Content = label,
            Padding = new Thickness(12, 6, 12, 6),
            CornerRadius = new CornerRadius(8),
            BorderThickness = new Thickness(1),
        };
        AutomationProperties.SetAutomationId(btn, automationId);
        AutomationProperties.SetName(btn, text);
        btn.Click += (_, _) => onClick();
        return (btn, label);
    }

    private static void StyleTab(Button btn, TextBlock label, bool active)
    {
        btn.Background = active
            ? ThemeBrushes.Get("SubtleFillColorSecondaryBrush")
            : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        btn.BorderBrush = active
            ? ThemeBrushes.Get("CardStrokeColorDefaultBrush")
            : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        label.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
        label.Foreground = ThemeBrushes.Get(active ? "TextFillColorPrimaryBrush" : "TextFillColorSecondaryBrush");
    }
}
