using System.Runtime.InteropServices;
using Hermes.Core.Attachments;
using HermesHQ.Services;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics.Imaging;
using Windows.Storage;

namespace HermesHQ.Features.QuickAsk;

internal sealed record DesktopSnapshot(int X, int Y, int Width, int Height, byte[] BgraPixels);

internal sealed record ClipboardCaptureResult(
    IReadOnlyList<PickedItem> Files,
    string? Text,
    string? TempDirToClean,
    string? Note);

/// Win32 GDI screen capture (multi-monitor virtual desktop) + PNG encoding + Windows clipboard capture.
internal static class ScreenRegionCapture
{
    private const int SmXVirtualScreen = 76;
    private const int SmYVirtualScreen = 77;
    private const int SmCxVirtualScreen = 78;
    private const int SmCyVirtualScreen = 79;
    private const uint SrcCopy = 0x00CC0020;
    private const uint CaptureBlt = 0x40000000;
    private const uint DibRgbColors = 0;

    public static DesktopSnapshot? CaptureVirtualDesktop()
    {
        var vx = GetSystemMetrics(SmXVirtualScreen);
        var vy = GetSystemMetrics(SmYVirtualScreen);
        var vw = GetSystemMetrics(SmCxVirtualScreen);
        var vh = GetSystemMetrics(SmCyVirtualScreen);
        if (vw <= 0 || vh <= 0) return null;

        var screenDc = IntPtr.Zero;
        var memDc = IntPtr.Zero;
        var bmp = IntPtr.Zero;
        var oldObj = IntPtr.Zero;
        try
        {
            screenDc = GetDC(IntPtr.Zero);
            if (screenDc == IntPtr.Zero) return null;
            memDc = CreateCompatibleDC(screenDc);
            if (memDc == IntPtr.Zero) return null;
            bmp = CreateCompatibleBitmap(screenDc, vw, vh);
            if (bmp == IntPtr.Zero) return null;

            oldObj = SelectObject(memDc, bmp);
            if (!BitBlt(memDc, 0, 0, vw, vh, screenDc, vx, vy, SrcCopy | CaptureBlt))
                return null;

            var bmi = new BitmapInfo
            {
                bmiHeader = new BitmapInfoHeader
                {
                    biSize = (uint)Marshal.SizeOf<BitmapInfoHeader>(),
                    biWidth = vw,
                    biHeight = -vh, // top-down DIB
                    biPlanes = 1,
                    biBitCount = 32,
                    biCompression = 0, // BI_RGB
                },
            };

            var pixels = new byte[vw * vh * 4];
            var lines = GetDIBits(memDc, bmp, 0, (uint)vh, pixels, ref bmi, DibRgbColors);
            if (lines == 0) return null;

            // GDI BitBlt leaves alpha bytes at 0 on opaque windows; force opaque 0xFF for WinUI WriteableBitmap.
            for (var i = 3; i < pixels.Length; i += 4)
                pixels[i] = 0xFF;

            return new DesktopSnapshot(vx, vy, vw, vh, pixels);
        }
        catch (Exception ex)
        {
            AppLog.Error("capture", ex);
            return null;
        }
        finally
        {
            if (oldObj != IntPtr.Zero && memDc != IntPtr.Zero) SelectObject(memDc, oldObj);
            if (bmp != IntPtr.Zero) DeleteObject(bmp);
            if (memDc != IntPtr.Zero) DeleteDC(memDc);
            if (screenDc != IntPtr.Zero) ReleaseDC(IntPtr.Zero, screenDc);
        }
    }

    public static async Task<string> SaveBgraAsPngAsync(byte[] bgra, int width, int height)
    {
        var dir = Path.Combine(Path.GetTempPath(), "HQNCapture-" + Guid.NewGuid().ToString("N")[..10]);
        Directory.CreateDirectory(dir);
        var stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
        var filePath = Path.Combine(dir, $"screenshot-{stamp}.png");

        await using var fs = new FileStream(filePath, FileMode.Create, FileAccess.ReadWrite, FileShare.None);
        using var ras = fs.AsRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, ras);
        encoder.SetPixelData(
            BitmapPixelFormat.Bgra8,
            BitmapAlphaMode.Ignore,
            (uint)width,
            (uint)height,
            96.0,
            96.0,
            bgra);
        await encoder.FlushAsync();
        return filePath;
    }

    public static async Task<ClipboardCaptureResult> CaptureClipboardAsync()
    {
        DataPackageView content;
        try
        {
            content = Clipboard.GetContent();
        }
        catch (Exception ex)
        {
            AppLog.Error("capture", ex);
            return new ClipboardCaptureResult([], null, null, "Couldn't read the Windows clipboard.");
        }

        try
        {
            if (content.Contains(StandardDataFormats.StorageItems))
            {
                var items = await content.GetStorageItemsAsync();
                var picks = items
                    .OfType<StorageFile>()
                    .Where(f => !string.IsNullOrEmpty(f.Path))
                    .Select(f => new PickedItem(f.Path, f.Name, PickSource.File))
                    .ToList();
                if (picks.Count > 0)
                    return new ClipboardCaptureResult(picks, null, null, null);
            }

            if (content.Contains(StandardDataFormats.Bitmap))
            {
                var bitmap = await content.GetBitmapAsync();
                using var stream = await bitmap.OpenReadAsync();
                stream.Seek(0);
                var dir = Path.Combine(Path.GetTempPath(), "HQNClip-" + Guid.NewGuid().ToString("N")[..10]);
                Directory.CreateDirectory(dir);
                var stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
                var filePath = Path.Combine(dir, $"clipboard-{stamp}.png");
                await using (var output = File.Create(filePath))
                    await stream.AsStreamForRead().CopyToAsync(output);
                return new ClipboardCaptureResult(
                    [new PickedItem(filePath, Path.GetFileName(filePath), PickSource.Clipboard)],
                    null,
                    dir,
                    null);
            }

            if (content.Contains(StandardDataFormats.Text))
            {
                var text = await content.GetTextAsync();
                if (!string.IsNullOrWhiteSpace(text))
                    return new ClipboardCaptureResult([], text, null, null);
            }

            return new ClipboardCaptureResult([], null, null, "Nothing on the clipboard to attach or paste.");
        }
        catch (Exception ex)
        {
            AppLog.Error("capture", ex);
            return new ClipboardCaptureResult([], null, null, "Couldn't read the clipboard contents.");
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BitmapInfoHeader
    {
        public uint biSize;
        public int biWidth;
        public int biHeight;
        public ushort biPlanes;
        public ushort biBitCount;
        public uint biCompression;
        public uint biSizeImage;
        public int biXPelsPerMeter;
        public int biYPelsPerMeter;
        public uint biClrUsed;
        public uint biClrImportant;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BitmapInfo
    {
        public BitmapInfoHeader bmiHeader;
        public uint bmiColors;
    }

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int nIndex);

    [DllImport("user32.dll")]
    private static extern IntPtr GetDC(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);

    [DllImport("gdi32.dll")]
    private static extern IntPtr CreateCompatibleDC(IntPtr hdc);

    [DllImport("gdi32.dll")]
    private static extern bool DeleteDC(IntPtr hdc);

    [DllImport("gdi32.dll")]
    private static extern IntPtr CreateCompatibleBitmap(IntPtr hdc, int nWidth, int nHeight);

    [DllImport("gdi32.dll")]
    private static extern IntPtr SelectObject(IntPtr hdc, IntPtr h);

    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr ho);

    [DllImport("gdi32.dll")]
    private static extern bool BitBlt(IntPtr hdcDest, int xDest, int yDest, int width, int height,
        IntPtr hdcSrc, int xSrc, int ySrc, uint rop);

    [DllImport("gdi32.dll")]
    private static extern int GetDIBits(IntPtr hdc, IntPtr hbm, uint start, uint cLines,
        [Out] byte[] lpvBits, ref BitmapInfo lpbmi, uint usage);
}
