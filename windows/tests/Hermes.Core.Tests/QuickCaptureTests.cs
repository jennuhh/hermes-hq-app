using Hermes.Core.Capture;
using Hermes.Core.Model;
using Xunit;

namespace Hermes.Core.Tests;

public class QuickCaptureTests
{
    [Fact]
    public void ScreenRegionRect_NormalizesReverseDragScalesAndClamps()
    {
        var rect = ScreenRegionRect.FromDrag(
            startX: 200, startY: 150,
            endX: 100, endY: 50,
            scaleX: 1.5, scaleY: 1.5,
            boundsWidth: 1920, boundsHeight: 1080);

        Assert.True(rect.IsValid);
        Assert.Equal(150, rect.X);
        Assert.Equal(75, rect.Y);
        Assert.Equal(150, rect.Width);
        Assert.Equal(150, rect.Height);

        var clamped = ScreenRegionRect.FromDrag(-20, -10, 5000, 3000, 1.0, 1.0, 800, 600);
        Assert.Equal(new ScreenRegionRect(0, 0, 800, 600), clamped);

        var tiny = ScreenRegionRect.FromDrag(10, 10, 12, 12, 1.0, 1.0, 800, 600);
        Assert.False(tiny.IsValid);
    }

    [Fact]
    public void ScreenRegionCropper_ExtractsExactBgraPixels()
    {
        const int srcW = 6, srcH = 6;
        var src = new byte[srcW * srcH * 4];
        for (var y = 0; y < srcH; y++)
        {
            for (var x = 0; x < srcW; x++)
            {
                var off = (y * srcW + x) * 4;
                src[off] = (byte)(x * 10);     // B
                src[off + 1] = (byte)(y * 10); // G
                src[off + 2] = 0xAA;           // R
                src[off + 3] = 0xFF;           // A
            }
        }

        var rect = new ScreenRegionRect(1, 2, 4, 4);
        var cropped = ScreenRegionCropper.CropBgra32(src, srcW, srcH, rect);

        Assert.Equal(4 * 4 * 4, cropped.Length);
        // Top-left pixel of crop should be source (1, 2) -> B=10, G=20, R=0xAA, A=0xFF.
        Assert.Equal(10, cropped[0]);
        Assert.Equal(20, cropped[1]);
        Assert.Equal(0xAA, cropped[2]);
        Assert.Equal(0xFF, cropped[3]);

        // Bottom-right pixel of crop should be source (4, 5) -> B=40, G=50.
        var last = cropped.Length - 4;
        Assert.Equal(40, cropped[last]);
        Assert.Equal(50, cropped[last + 1]);
    }

    [Fact]
    public void QuickAskLayout_ComputesCenteredBoundsForCompactAndExpanded()
    {
        var compact = QuickAskLayout.ComputeBounds(0, 0, 1920, 1080, expanded: false);
        Assert.Equal(QuickAskLayout.PreferredWidth, compact.Width);
        Assert.Equal(QuickAskLayout.CompactHeight, compact.Height);
        Assert.Equal((1920 - QuickAskLayout.PreferredWidth) / 2, compact.X);

        var withAttach = QuickAskLayout.ComputeBounds(0, 0, 1920, 1080, expanded: false, hasAttachments: true);
        Assert.True(withAttach.Height > compact.Height);

        var expanded = QuickAskLayout.ComputeBounds(0, 0, 1920, 1080, expanded: true);
        Assert.Equal(QuickAskLayout.ExpandedHeight, expanded.Height);

        // Clamps safely on a small display with non-zero work origin.
        var small = QuickAskLayout.ComputeBounds(1920, 0, 500, 400, expanded: true);
        Assert.True(small.X >= 1920);
        Assert.True(small.Width <= 500 - QuickAskLayout.Margin * 2);
        Assert.True(small.Height <= 400 - QuickAskLayout.Margin * 2);
    }

    [Fact]
    public void QuickAskTranscript_TracksStreamingToolsAndRepliesAfterBaseline()
    {
        var prior = new ChatMessage("m0", Role.Assistant, [new TextPart("Old reply")]);
        var prompt = new ChatMessage("m1", Role.User, [new TextPart("New question")]);

        // Before assistant message arrives, busy session reports Thinking.
        var thinking = QuickAskTranscript.ExtractReply([prior, prompt], baselineCount: 1, sessionBusy: true);
        Assert.True(thinking.IsStreaming);
        Assert.Equal("Thinking…", thinking.Status);
        Assert.False(thinking.HasReply);

        // Running tool shows tool name.
        var toolMsg = new ChatMessage(
            "m2",
            Role.Assistant,
            [new ToolPart(new ToolCall("t1", "web_search", "query", null, ToolState.Running))],
            IsStreaming: true);
        var running = QuickAskTranscript.ExtractReply([prior, prompt, toolMsg], baselineCount: 1, sessionBusy: true);
        Assert.Equal("Running web_search…", running.Status);

        // Completed reply extracts text cleanly.
        var doneMsg = new ChatMessage("m2", Role.Assistant, [new TextPart("Here is the answer.")], IsStreaming: false);
        var done = QuickAskTranscript.ExtractReply([prior, prompt, doneMsg], baselineCount: 1, sessionBusy: false);
        Assert.False(done.IsStreaming);
        Assert.True(done.HasReply);
        Assert.Equal("Here is the answer.", done.Text);
        Assert.Null(done.Status);
    }
}
