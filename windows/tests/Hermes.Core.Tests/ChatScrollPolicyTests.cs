using System.Collections.ObjectModel;
using System.Collections.Specialized;
using Hermes.Core.Chat;
using Xunit;

namespace Hermes.Core.Tests;

public class ChatScrollPolicyTests
{
    private sealed class Row(string id, string text)
    {
        public string Id { get; } = id;
        public string Text { get; set; } = text;
    }

    [Fact]
    public void TranscriptDiff_DropsLeadingItemsAndReplacesTailWithoutMovingKeptRows()
    {
        var items = new ObservableCollection<Row>(
        [
            new("m0", "old-0"),
            new("m1", "old-1"),
            new("m2", "kept-2"),
            new("m3", "kept-3"),
            new("local-u", "prompt"),
            new("local-a", "reply"),
        ]);

        var moves = 0;
        var mutating = 0;
        items.CollectionChanged += (_, e) =>
        {
            if (e.Action == NotifyCollectionChangedAction.Move) moves++;
        };

        var fresh = new (string Id, string Text)[]
        {
            ("m2", "kept-2"),
            ("m3", "kept-3"),
            ("db-u", "prompt"),
            ("db-a", "reply"),
        };

        var changed = TranscriptDiff.Reconcile(
            items,
            fresh,
            r => r.Id,
            s => s.Id,
            s => new Row(s.Id, s.Text),
            (r, s) => r.Text = s.Text,
            () => mutating++);

        Assert.True(changed);
        Assert.Equal(1, mutating);
        Assert.Equal(0, moves);
        Assert.Equal(["m2", "m3", "db-u", "db-a"], items.Select(r => r.Id));
    }

    [Fact]
    public void TranscriptDiff_PrependsOlderHistoryWithoutMovingExistingRows()
    {
        var items = new ObservableCollection<Row>([new("m2", "two"), new("m3", "three")]);
        var moves = 0;
        items.CollectionChanged += (_, e) =>
        {
            if (e.Action == NotifyCollectionChangedAction.Move) moves++;
        };

        var fresh = new (string Id, string Text)[]
        {
            ("m0", "zero"),
            ("m1", "one"),
            ("m2", "two"),
            ("m3", "three"),
        };

        var changed = TranscriptDiff.Reconcile(
            items,
            fresh,
            r => r.Id,
            s => s.Id,
            s => new Row(s.Id, s.Text),
            (r, s) => r.Text = s.Text);

        Assert.True(changed);
        Assert.Equal(0, moves);
        Assert.Equal(["m0", "m1", "m2", "m3"], items.Select(r => r.Id));
    }

    [Fact]
    public void ScrollPolicy_KeepsStickToEndWhenContentGrowsWithoutUserInput()
    {
        var t0 = DateTimeOffset.FromUnixTimeSeconds(1_760_000_000);
        var policy = new ChatScrollPolicy();

        // Start pinned at the bottom of a 1200px viewport.
        var atBottom = policy.OnViewChanged(1200, 1200, isIntermediate: false, t0);
        Assert.True(atBottom.StickToEnd);
        Assert.False(atBottom.ShouldLoadOlder);

        // Incoming reply grows ScrollableHeight from 1200 to 1900 without user scrolling up.
        var grew = policy.OnViewChanged(1200, 1900, isIntermediate: false, t0.AddSeconds(1));
        Assert.True(grew.StickToEnd);
        Assert.True(grew.ShouldFollowTail);
        Assert.False(grew.ShouldLoadOlder);
    }

    [Fact]
    public void ScrollPolicy_KeepsStickToEndOnSpuriousResetToZeroDuringCollectionMutation()
    {
        var t0 = DateTimeOffset.FromUnixTimeSeconds(1_760_000_000);
        var policy = new ChatScrollPolicy();
        policy.OnViewChanged(1400, 1400, isIntermediate: false, t0);

        // RefreshQuietly mutates Items and WinUI fires ViewChanged(VerticalOffset=0) while re-laying out.
        policy.NoteCollectionMutating(t0.AddMilliseconds(500));
        var reset = policy.OnViewChanged(0, 1450, isIntermediate: false, t0.AddMilliseconds(540));

        Assert.True(reset.StickToEnd);
        Assert.True(reset.ShouldFollowTail);
        Assert.False(reset.ShouldLoadOlder);

        // Even slightly after the collection settle window, an unprompted reset from 1400 -> 0 with no user input
        // is treated as a layout reset rather than user scroll-up.
        var lateReset = policy.OnViewChanged(0, 1500, isIntermediate: false, t0.AddSeconds(2));
        Assert.True(lateReset.StickToEnd);
        Assert.True(lateReset.ShouldFollowTail);
        Assert.False(lateReset.ShouldLoadOlder);
    }

    [Fact]
    public void ScrollPolicy_ClearsStickToEndOnUserScrollUpAndAllowsLoadOlderNearTop()
    {
        var t0 = DateTimeOffset.FromUnixTimeSeconds(1_760_000_000);
        var policy = new ChatScrollPolicy();
        policy.OnViewChanged(2000, 2000, isIntermediate: false, t0);

        // User scrolls up with mouse wheel and stops near the top (offset 200 <= 400).
        policy.NoteUserScrollUp(t0.AddMilliseconds(100));
        var nearTop = policy.OnViewChanged(200, 2000, isIntermediate: false, t0.AddMilliseconds(180));
        Assert.False(nearTop.StickToEnd);
        Assert.False(nearTop.ShouldFollowTail);
        Assert.True(nearTop.ShouldLoadOlder);

        // Scrolling back down to the bottom re-enables StickToEnd.
        policy.NoteUserInteraction(t0.AddSeconds(1));
        var backBottom = policy.OnViewChanged(1980, 2000, isIntermediate: false, t0.AddSeconds(1));
        Assert.True(backBottom.StickToEnd);
        Assert.False(backBottom.ShouldLoadOlder);
    }

    [Fact]
    public void ScrollPolicy_ProgrammaticScrollDoesNotClearStickToEndOrLoadOlder()
    {
        var t0 = DateTimeOffset.FromUnixTimeSeconds(1_760_000_000);
        var policy = new ChatScrollPolicy();

        policy.BeginProgrammaticScroll();
        var during = policy.OnViewChanged(0, 1800, isIntermediate: false, t0);
        Assert.True(during.StickToEnd);
        Assert.False(during.ShouldLoadOlder);
        Assert.False(during.ShouldFollowTail);
        policy.EndProgrammaticScroll(1800, 1800);

        Assert.True(policy.StickToEnd);
    }
}
