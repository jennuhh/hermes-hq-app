using Hermes.Core.Model;

namespace Hermes.Core.Capture;

public readonly record struct ScreenRegionRect(int X, int Y, int Width, int Height)
{
    public const int MinimumSide = 4;

    public bool IsValid => Width >= MinimumSide && Height >= MinimumSide;

    /// Normalizes a click-drag selection in DIPs into clamped physical pixel coordinates.
    public static ScreenRegionRect FromDrag(
        double startX,
        double startY,
        double endX,
        double endY,
        double scaleX,
        double scaleY,
        int boundsWidth,
        int boundsHeight)
    {
        if (boundsWidth <= 0 || boundsHeight <= 0 || scaleX <= 0 || scaleY <= 0)
            return default;

        var leftDip = Math.Min(startX, endX);
        var topDip = Math.Min(startY, endY);
        var rightDip = Math.Max(startX, endX);
        var bottomDip = Math.Max(startY, endY);

        var x1 = Math.Clamp((int)Math.Floor(leftDip * scaleX), 0, boundsWidth);
        var y1 = Math.Clamp((int)Math.Floor(topDip * scaleY), 0, boundsHeight);
        var x2 = Math.Clamp((int)Math.Ceiling(rightDip * scaleX), 0, boundsWidth);
        var y2 = Math.Clamp((int)Math.Ceiling(bottomDip * scaleY), 0, boundsHeight);

        return new ScreenRegionRect(x1, y1, Math.Max(0, x2 - x1), Math.Max(0, y2 - y1));
    }
}

/// Pure BGRA32 framebuffer cropper for Win32 region screenshots.
public static class ScreenRegionCropper
{
    public static byte[] CropBgra32(byte[] sourceBgra, int srcWidth, int srcHeight, ScreenRegionRect rect)
    {
        ArgumentNullException.ThrowIfNull(sourceBgra);
        if (srcWidth <= 0 || srcHeight <= 0)
            throw new ArgumentOutOfRangeException(nameof(srcWidth), "Source dimensions must be positive.");
        if (!rect.IsValid)
            throw new ArgumentException("Selection rectangle is too small to crop.", nameof(rect));
        if (rect.X < 0 || rect.Y < 0 || rect.X + rect.Width > srcWidth || rect.Y + rect.Height > srcHeight)
            throw new ArgumentOutOfRangeException(nameof(rect), "Selection rectangle exceeds source bounds.");

        var srcStride = srcWidth * 4;
        if (sourceBgra.Length < srcStride * srcHeight)
            throw new ArgumentException("Source buffer is smaller than srcWidth * srcHeight * 4.", nameof(sourceBgra));

        var dstStride = rect.Width * 4;
        var output = new byte[dstStride * rect.Height];
        for (var row = 0; row < rect.Height; row++)
        {
            var srcOffset = ((rect.Y + row) * srcStride) + (rect.X * 4);
            Buffer.BlockCopy(sourceBgra, srcOffset, output, row * dstStride, dstStride);
        }
        return output;
    }
}

/// Positioning and sizing rules for the floating Quick-Ask overlay.
public static class QuickAskLayout
{
    public const int PreferredWidth = 640;
    public const int CompactHeight = 186;
    public const int ExpandedHeight = 520;
    public const int Margin = 24;

    public static ScreenRegionRect ComputeBounds(
        int workX,
        int workY,
        int workWidth,
        int workHeight,
        bool expanded,
        bool hasAttachments = false)
    {
        var width = Math.Min(PreferredWidth, Math.Max(360, workWidth - Margin * 2));
        var desiredHeight = expanded
            ? ExpandedHeight
            : hasAttachments ? CompactHeight + 48 : CompactHeight;
        var height = Math.Min(desiredHeight, Math.Max(160, workHeight - Margin * 2));

        var x = workX + (workWidth - width) / 2;
        var topOffset = Math.Min(110, Math.Max(Margin, (workHeight - height) / 5));
        var y = workY + topOffset;
        if (y + height > workY + workHeight - Margin)
            y = Math.Max(workY + Margin, workY + workHeight - height - Margin);

        return new ScreenRegionRect(x, y, width, height);
    }
}

public sealed record QuickAskReplyState(
    string Text,
    string? Status,
    bool IsStreaming,
    bool HasReply,
    string? Error);

/// Extracts the latest assistant reply and live status from a `ChatSession`'s message list for Quick-Ask.
public static class QuickAskTranscript
{
    public static QuickAskReplyState ExtractReply(IReadOnlyList<ChatMessage> messages, int baselineCount, bool sessionBusy)
    {
        ChatMessage? latestAssistant = null;
        for (var i = messages.Count - 1; i >= Math.Max(0, baselineCount); i--)
        {
            if (messages[i].Role == Role.Assistant)
            {
                latestAssistant = messages[i];
                break;
            }
        }

        if (latestAssistant == null)
        {
            return sessionBusy
                ? new QuickAskReplyState("", "Thinking…", IsStreaming: true, HasReply: false, Error: null)
                : new QuickAskReplyState("", null, IsStreaming: false, HasReply: false, Error: null);
        }

        var text = latestAssistant.Text.Trim();
        var runningTool = latestAssistant.Tools.LastOrDefault(t => t.State == ToolState.Running);
        var isStreaming = latestAssistant.IsStreaming || sessionBusy;

        string? status = null;
        if (!string.IsNullOrWhiteSpace(latestAssistant.Error))
            status = latestAssistant.Error;
        else if (runningTool != null)
            status = $"Running {runningTool.Name}…";
        else if (isStreaming)
            status = text.Length == 0 ? "Thinking…" : "Streaming reply…";
        else if (latestAssistant.Interrupted)
            status = "Stopped";

        return new QuickAskReplyState(
            Text: text,
            Status: status,
            IsStreaming: isStreaming,
            HasReply: text.Length > 0 || !string.IsNullOrWhiteSpace(latestAssistant.Error),
            Error: latestAssistant.Error);
    }
}
