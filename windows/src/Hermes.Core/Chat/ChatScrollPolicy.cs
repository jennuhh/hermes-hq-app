using System.Collections.ObjectModel;

namespace Hermes.Core.Chat;

/// Reconciles an observable view collection with a new projected list while minimizing structural moves.
/// Removing obsolete rows before inserting/moving replacements keeps WinUI `ItemsStackPanel` anchored on kept
/// rows instead of shifting indexes across the whole viewport.
public static class TranscriptDiff
{
    public static bool Reconcile<TItem, TSource>(
        IList<TItem> items,
        IReadOnlyList<TSource> fresh,
        Func<TItem, string> itemId,
        Func<TSource, string> freshId,
        Func<TSource, TItem> create,
        Action<TItem, TSource> update,
        Action? beforeStructuralChange = null)
    {
        if (items.Count == fresh.Count)
        {
            var sameOrder = true;
            for (var i = 0; i < fresh.Count; i++)
            {
                if (!string.Equals(itemId(items[i]), freshId(fresh[i]), StringComparison.Ordinal))
                {
                    sameOrder = false;
                    break;
                }
            }
            if (sameOrder)
            {
                for (var i = 0; i < fresh.Count; i++) update(items[i], fresh[i]);
                return false;
            }
        }

        beforeStructuralChange?.Invoke();

        var freshIds = new HashSet<string>(fresh.Count, StringComparer.Ordinal);
        for (var i = 0; i < fresh.Count; i++) freshIds.Add(freshId(fresh[i]));

        for (var i = items.Count - 1; i >= 0; i--)
        {
            if (!freshIds.Contains(itemId(items[i]))) items.RemoveAt(i);
        }

        var observable = items as ObservableCollection<TItem>;
        for (var i = 0; i < fresh.Count; i++)
        {
            var src = fresh[i];
            var targetId = freshId(src);
            if (i < items.Count && string.Equals(itemId(items[i]), targetId, StringComparison.Ordinal))
            {
                update(items[i], src);
                continue;
            }

            var existingIndex = -1;
            for (var j = i + 1; j < items.Count; j++)
            {
                if (string.Equals(itemId(items[j]), targetId, StringComparison.Ordinal))
                {
                    existingIndex = j;
                    break;
                }
            }

            if (existingIndex > i)
            {
                var existing = items[existingIndex];
                if (observable != null) observable.Move(existingIndex, i);
                else
                {
                    items.RemoveAt(existingIndex);
                    items.Insert(i, existing);
                }
                update(existing, src);
            }
            else
            {
                items.Insert(i, create(src));
            }
        }

        while (items.Count > fresh.Count) items.RemoveAt(items.Count - 1);
        return true;
    }
}

public readonly record struct ScrollViewDecision(
    bool StickToEnd,
    bool ShouldFollowTail,
    bool ShouldLoadOlder,
    bool ShouldMarkSeen);

/// Tracks whether a chat transcript should stay pinned to the newest tail vs. remain scrolled up reading older history,
/// distinguishing real user scrolling from WinUI layout/collection resets.
public sealed class ChatScrollPolicy
{
    public const double BottomThreshold = 60.0;
    public const double LoadOlderThreshold = 400.0;
    public static readonly TimeSpan CollectionSettleWindow = TimeSpan.FromMilliseconds(350);
    public static readonly TimeSpan UserInteractionWindow = TimeSpan.FromMilliseconds(400);

    private int _programmaticDepth;
    private bool _directManipulation;
    private DateTimeOffset _lastUserInput = DateTimeOffset.MinValue;
    private DateTimeOffset _lastCollectionMutation = DateTimeOffset.MinValue;

    public bool StickToEnd { get; private set; } = true;
    public bool ProgrammaticScrollActive => _programmaticDepth > 0;
    public double LastVerticalOffset { get; private set; }
    public double LastScrollableHeight { get; private set; }

    public void SetStickToEnd(bool value) => StickToEnd = value;

    public void NoteUserScrollUp(DateTimeOffset now)
    {
        StickToEnd = false;
        _lastUserInput = now;
    }

    public void NoteUserInteraction(DateTimeOffset now) => _lastUserInput = now;

    public void SetDirectManipulation(bool active, DateTimeOffset now)
    {
        _directManipulation = active;
        _lastUserInput = now;
    }

    public void NoteCollectionMutating(DateTimeOffset now) => _lastCollectionMutation = now;

    public void BeginProgrammaticScroll()
    {
        _programmaticDepth++;
        StickToEnd = true;
    }

    public void EndProgrammaticScroll(double verticalOffset, double scrollableHeight)
    {
        if (_programmaticDepth > 0) _programmaticDepth--;
        LastVerticalOffset = verticalOffset;
        LastScrollableHeight = scrollableHeight;
    }

    public ScrollViewDecision OnViewChanged(
        double verticalOffset,
        double scrollableHeight,
        bool isIntermediate,
        DateTimeOffset now)
    {
        var userActive = _directManipulation || (now - _lastUserInput) <= UserInteractionWindow;
        var settling = (now - _lastCollectionMutation) <= CollectionSettleWindow;
        var prevOffset = LastVerticalOffset;
        var prevHeight = LastScrollableHeight;
        LastVerticalOffset = verticalOffset;
        LastScrollableHeight = scrollableHeight;

        if (ProgrammaticScrollActive)
            return new ScrollViewDecision(StickToEnd, ShouldFollowTail: false, ShouldLoadOlder: false, ShouldMarkSeen: !isIntermediate && StickToEnd);

        if (StickToEnd && !userActive)
        {
            if (settling)
                return new ScrollViewDecision(true, ShouldFollowTail: verticalOffset < scrollableHeight - 2, ShouldLoadOlder: false, ShouldMarkSeen: false);

            if (scrollableHeight > prevHeight + 1 && verticalOffset >= prevOffset - 4)
                return new ScrollViewDecision(true, ShouldFollowTail: verticalOffset < scrollableHeight - 2, ShouldLoadOlder: false, ShouldMarkSeen: false);

            if (verticalOffset <= 1 && prevOffset > BottomThreshold)
                return new ScrollViewDecision(true, ShouldFollowTail: scrollableHeight > 1, ShouldLoadOlder: false, ShouldMarkSeen: false);
        }

        if (!isIntermediate)
            StickToEnd = scrollableHeight <= 1 || verticalOffset >= scrollableHeight - BottomThreshold;

        var shouldLoadOlder = !StickToEnd
            && !ProgrammaticScrollActive
            && !settling
            && scrollableHeight > 0
            && verticalOffset <= LoadOlderThreshold;
        var shouldMarkSeen = !isIntermediate && StickToEnd;
        return new ScrollViewDecision(StickToEnd, ShouldFollowTail: false, ShouldLoadOlder: shouldLoadOlder, ShouldMarkSeen: shouldMarkSeen);
    }
}
