<#
.SYNOPSIS
    Builds the 4-theme multi-resolution Windows .ico suite, GUI thumbnails, and README preview graphic for DeskSwitch.
.DESCRIPTION
    Zero-dependency icon pipeline using Windows WPF (PresentationCore / WindowsBase)
    with 4x/8x supersampling, proper un-premultiplied alpha conversion, and strict
    Windows multi-size ICO encoding (16, 24, 32, 48, 64, 128 BGRA DIB + 256 PNG).
    Themes: obsidian, vivid, frost, neon.
#>
[CmdletBinding()]
param(
    [string]$OutputRoot,
    [string]$PreviewPath,
    [string]$ThumbsDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Auto-relaunch in Windows PowerShell 5.1 STA mode when invoked from pwsh or MTA
if ($PSVersionTable.PSEdition -ne 'Desktop' -or [Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    $winPs = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $winPs)) {
        throw "Windows PowerShell 5.1 (powershell.exe) was not found at: $winPs"
    }
    $argList = @('-STA', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    if ($OutputRoot)  { $argList += @('-OutputRoot', $OutputRoot) }
    if ($PreviewPath) { $argList += @('-PreviewPath', $PreviewPath) }
    if ($ThumbsDir)   { $argList += @('-ThumbsDir', $ThumbsDir) }
    & $winPs @argList
    exit $LASTEXITCODE
}

$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $OutputRoot)  { $OutputRoot  = Join-Path $repoRoot 'assets\icons' }
if (-not $PreviewPath) { $PreviewPath = Join-Path $repoRoot 'assets\preview\deskswitch-preview.png' }
if (-not $ThumbsDir)   { $ThumbsDir   = Join-Path $repoRoot 'assets\preview\thumbs' }

New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
New-Item -ItemType Directory -Path (Split-Path -Parent $PreviewPath) -Force | Out-Null
New-Item -ItemType Directory -Path $ThumbsDir -Force | Out-Null

Add-Type -AssemblyName PresentationCore, WindowsBase, System.Drawing, System.Xaml

$csharpSource = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace DeskSwitch
{
    public static class IconBuilder
    {
        private static readonly int[] IconSizes = new int[] { 16, 24, 32, 48, 64, 128, 256 };

        public enum IconTheme
        {
            Obsidian,
            Vivid,
            Frost,
            Neon
        }

        public enum IconKind
        {
            Shutdown,
            BiosUefi
        }

        private static string ThemeSlug(IconTheme t)
        {
            switch (t)
            {
                case IconTheme.Obsidian: return "obsidian";
                case IconTheme.Vivid:    return "vivid";
                case IconTheme.Frost:    return "frost";
                case IconTheme.Neon:     return "neon";
                default:                 return "obsidian";
            }
        }

        private static string ThemeLabel(IconTheme t)
        {
            switch (t)
            {
                case IconTheme.Obsidian: return "Obsidian Glow";
                case IconTheme.Vivid:    return "Vivid Fluent";
                case IconTheme.Frost:    return "Frost Light";
                case IconTheme.Neon:     return "Cyber Neon";
                default:                 return "Obsidian Glow";
            }
        }

        private static string ThemeSub(IconTheme t)
        {
            switch (t)
            {
                case IconTheme.Obsidian: return "Dark Glass";
                case IconTheme.Vivid:    return "Vibrant Color";
                case IconTheme.Frost:    return "Clean Light";
                case IconTheme.Neon:     return "OLED Neon";
                default:                 return "Dark Glass";
            }
        }

        public static void BuildAll(string outputRoot, string thumbsDir, string previewPath)
        {
            Directory.CreateDirectory(outputRoot);
            Directory.CreateDirectory(thumbsDir);
            Directory.CreateDirectory(Path.GetDirectoryName(previewPath));

            var themes = new IconTheme[] { IconTheme.Obsidian, IconTheme.Vivid, IconTheme.Frost, IconTheme.Neon };
            var allSeries = new Dictionary<string, Dictionary<int, Bitmap>>();

            try
            {
                foreach (var theme in themes)
                {
                    string slug = ThemeSlug(theme);
                    string themeDir = Path.Combine(outputRoot, slug);
                    Directory.CreateDirectory(themeDir);

                    var shutdownSeries = RenderSeries(theme, IconKind.Shutdown);
                    var biosSeries     = RenderSeries(theme, IconKind.BiosUefi);

                    allSeries[slug + "-shutdown"]  = shutdownSeries;
                    allSeries[slug + "-bios-uefi"] = biosSeries;

                    WriteIco(Path.Combine(themeDir, "shutdown.ico"), shutdownSeries);
                    WriteIco(Path.Combine(themeDir, "bios-uefi.ico"), biosSeries);

                    shutdownSeries[128].Save(Path.Combine(thumbsDir, slug + "-shutdown.png"), ImageFormat.Png);
                    biosSeries[128].Save(Path.Combine(thumbsDir, slug + "-bios-uefi.png"), ImageFormat.Png);
                }

                BuildPreview(previewPath, themes, allSeries);
            }
            finally
            {
                foreach (var kv in allSeries)
                {
                    foreach (var bmp in kv.Value.Values) bmp.Dispose();
                }
            }
        }

        private static Dictionary<int, Bitmap> RenderSeries(IconTheme theme, IconKind kind)
        {
            var dict = new Dictionary<int, Bitmap>();
            foreach (int size in IconSizes)
            {
                dict[size] = RenderIconBitmap(theme, kind, size);
            }
            return dict;
        }

        private static System.Windows.Media.Color Rgb(byte a, string hex)
        {
            hex = hex.TrimStart('#');
            byte r = Convert.ToByte(hex.Substring(0, 2), 16);
            byte g = Convert.ToByte(hex.Substring(2, 2), 16);
            byte b = Convert.ToByte(hex.Substring(4, 2), 16);
            return System.Windows.Media.Color.FromArgb(a, r, g, b);
        }

        private static System.Windows.Media.Color Rgb(string hex)
        {
            return Rgb(255, hex);
        }

        private static Bitmap RenderIconBitmap(IconTheme theme, IconKind kind, int targetSize)
        {
            int supersample = (targetSize <= 64) ? 8 : 4;
            int renderSize  = targetSize * supersample;
            if (renderSize > 1024) renderSize = 1024;

            var visual = new DrawingVisual();
            using (DrawingContext dc = visual.RenderOpen())
            {
                DrawIcon(dc, renderSize, targetSize, theme, kind);
            }

            var rtb = new RenderTargetBitmap(renderSize, renderSize, 96, 96, PixelFormats.Pbgra32);
            rtb.Render(visual);

            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(rtb));
            byte[] pngBytes;
            using (var ms = new MemoryStream())
            {
                encoder.Save(ms);
                pngBytes = ms.ToArray();
            }

            using (var ms = new MemoryStream(pngBytes))
            using (var hiRes = new Bitmap(ms))
            {
                if (hiRes.Width == targetSize && hiRes.Height == targetSize)
                {
                    return new Bitmap(hiRes);
                }

                var result = new Bitmap(targetSize, targetSize, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
                result.SetResolution(96, 96);
                using (var g = Graphics.FromImage(result))
                {
                    g.Clear(System.Drawing.Color.Transparent);
                    g.CompositingMode    = CompositingMode.SourceCopy;
                    g.CompositingQuality = CompositingQuality.HighQuality;
                    g.InterpolationMode  = InterpolationMode.HighQualityBicubic;
                    g.SmoothingMode      = SmoothingMode.HighQuality;
                    g.PixelOffsetMode    = PixelOffsetMode.HighQuality;

                    using (var ia = new ImageAttributes())
                    {
                        ia.SetWrapMode(WrapMode.TileFlipXY);
                        var dest = new Rectangle(0, 0, targetSize, targetSize);
                        g.DrawImage(hiRes, dest, 0, 0, hiRes.Width, hiRes.Height, GraphicsUnit.Pixel, ia);
                    }
                }
                return result;
            }
        }

        private static void DrawIcon(DrawingContext dc, double s, int logicalSize, IconTheme theme, IconKind kind)
        {
            bool compact = (logicalSize <= 24);
            double marginL = compact ? s * 0.035 : s * 0.070;
            double marginR = compact ? s * 0.035 : s * 0.070;
            double marginT = compact ? s * 0.035 : s * 0.060;
            double marginB = compact ? s * 0.035 : s * 0.088;

            var tileRect = new Rect(marginL, marginT, s - marginL - marginR, s - marginT - marginB);
            double radius = tileRect.Width * (compact ? 0.24 : 0.225);

            double cx = tileRect.Left + tileRect.Width * 0.5;
            double cy = tileRect.Top + tileRect.Height * 0.5;
            bool isShutdown = (kind == IconKind.Shutdown);

            // Grounded ambient drop shadow (for 32px+)
            if (!compact)
            {
                double[] offsets = new double[] { s * 0.026, s * 0.018, s * 0.010 };
                double[] spreads = new double[] { s * 0.018, s * 0.010, s * 0.003 };
                byte[]   alphas  = (theme == IconTheme.Frost)
                    ? new byte[] { 18, 28, 38 }
                    : new byte[] { 28, 40, 52 };

                for (int i = 0; i < offsets.Length; i++)
                {
                    var sr = new Rect(
                        tileRect.Left   - spreads[i],
                        tileRect.Top    + offsets[i],
                        tileRect.Width  + spreads[i] * 2,
                        tileRect.Height + spreads[i] * 1.15);
                    var sb = new SolidColorBrush(System.Windows.Media.Color.FromArgb(alphas[i], 3, 6, 14));
                    dc.DrawRoundedRectangle(sb, null, sr, radius + spreads[i] * 0.7, radius + spreads[i] * 0.7);
                }
            }

            var tileGeo = new RectangleGeometry(tileRect, radius, radius);
            dc.PushClip(tileGeo);

            // Background tile fill per theme
            if (theme == IconTheme.Obsidian)
            {
                var bgBrush = new System.Windows.Media.LinearGradientBrush();
                bgBrush.StartPoint = new System.Windows.Point(0.2, 0.0);
                bgBrush.EndPoint   = new System.Windows.Point(0.8, 1.0);
                bgBrush.GradientStops.Add(new GradientStop(Rgb("#283145"), 0.0));
                bgBrush.GradientStops.Add(new GradientStop(Rgb("#161C29"), 0.48));
                bgBrush.GradientStops.Add(new GradientStop(Rgb("#0B0F17"), 1.0));
                dc.DrawRectangle(bgBrush, null, tileRect);

                string glowMain = isShutdown ? "#F43F5E" : "#0EA5E9";
                string glowDeep = isShutdown ? "#9F1239" : "#1D4ED8";

                var ambientGlow = new RadialGradientBrush
                {
                    Center = new System.Windows.Point(0.5, 0.56),
                    GradientOrigin = new System.Windows.Point(0.5, 0.54),
                    RadiusX = 0.58,
                    RadiusY = 0.56
                };
                ambientGlow.GradientStops.Add(new GradientStop(Rgb((byte)(compact ? 95 : 88), glowMain), 0.0));
                ambientGlow.GradientStops.Add(new GradientStop(Rgb((byte)(compact ? 42 : 38), glowDeep), 0.52));
                ambientGlow.GradientStops.Add(new GradientStop(Rgb(0, glowDeep), 1.0));
                dc.DrawRectangle(ambientGlow, null, tileRect);

                var bottomBounce = new RadialGradientBrush
                {
                    Center = new System.Windows.Point(0.5, 1.02),
                    GradientOrigin = new System.Windows.Point(0.5, 1.02),
                    RadiusX = 0.55,
                    RadiusY = 0.24
                };
                bottomBounce.GradientStops.Add(new GradientStop(Rgb(72, glowMain), 0.0));
                bottomBounce.GradientStops.Add(new GradientStop(Rgb(0, glowMain), 1.0));
                dc.DrawRectangle(bottomBounce, null, tileRect);

                DrawTopSheen(dc, tileRect, 30, 9);
                if (!compact) DrawInnerRim(dc, tileRect, radius, s, 68, 14, Rgb(38, glowMain));
            }
            else if (theme == IconTheme.Vivid)
            {
                var bgBrush = new System.Windows.Media.LinearGradientBrush();
                bgBrush.StartPoint = new System.Windows.Point(0.15, 0.0);
                bgBrush.EndPoint   = new System.Windows.Point(0.85, 1.0);
                if (isShutdown)
                {
                    bgBrush.GradientStops.Add(new GradientStop(Rgb("#FF6A7D"), 0.0));
                    bgBrush.GradientStops.Add(new GradientStop(Rgb("#E11D48"), 0.52));
                    bgBrush.GradientStops.Add(new GradientStop(Rgb("#9F1239"), 1.0));
                }
                else
                {
                    bgBrush.GradientStops.Add(new GradientStop(Rgb("#38BDF8"), 0.0));
                    bgBrush.GradientStops.Add(new GradientStop(Rgb("#0284C7"), 0.50));
                    bgBrush.GradientStops.Add(new GradientStop(Rgb("#1E3A8A"), 1.0));
                }
                dc.DrawRectangle(bgBrush, null, tileRect);

                var topHighlight = new RadialGradientBrush
                {
                    Center = new System.Windows.Point(0.28, 0.14),
                    GradientOrigin = new System.Windows.Point(0.28, 0.14),
                    RadiusX = 0.65,
                    RadiusY = 0.55
                };
                topHighlight.GradientStops.Add(new GradientStop(System.Windows.Media.Color.FromArgb(62, 255, 255, 255), 0.0));
                topHighlight.GradientStops.Add(new GradientStop(System.Windows.Media.Color.FromArgb(0, 255, 255, 255), 1.0));
                dc.DrawRectangle(topHighlight, null, tileRect);

                DrawTopSheen(dc, tileRect, 42, 12);
                if (!compact) DrawInnerRim(dc, tileRect, radius, s, 96, 26, System.Windows.Media.Color.FromArgb(40, 255, 255, 255));
            }
            else if (theme == IconTheme.Frost)
            {
                var bgBrush = new System.Windows.Media.LinearGradientBrush();
                bgBrush.StartPoint = new System.Windows.Point(0.15, 0.0);
                bgBrush.EndPoint   = new System.Windows.Point(0.85, 1.0);
                bgBrush.GradientStops.Add(new GradientStop(Rgb("#FFFFFF"), 0.0));
                bgBrush.GradientStops.Add(new GradientStop(Rgb("#F2F6FC"), 0.55));
                bgBrush.GradientStops.Add(new GradientStop(Rgb("#DCE6F4"), 1.0));
                dc.DrawRectangle(bgBrush, null, tileRect);

                var softTint = new RadialGradientBrush
                {
                    Center = new System.Windows.Point(0.5, 0.85),
                    GradientOrigin = new System.Windows.Point(0.5, 0.85),
                    RadiusX = 0.65,
                    RadiusY = 0.45
                };
                softTint.GradientStops.Add(new GradientStop(Rgb(34, isShutdown ? "#F43F5E" : "#0284C7"), 0.0));
                softTint.GradientStops.Add(new GradientStop(Rgb(0,  isShutdown ? "#F43F5E" : "#0284C7"), 1.0));
                dc.DrawRectangle(softTint, null, tileRect);

                DrawTopSheen(dc, tileRect, 80, 18);
                if (!compact) DrawInnerRim(dc, tileRect, radius, s, 210, 90, System.Windows.Media.Color.FromArgb(90, 255, 255, 255));
            }
            else // Neon
            {
                var bgBrush = new System.Windows.Media.LinearGradientBrush();
                bgBrush.StartPoint = new System.Windows.Point(0.5, 0.0);
                bgBrush.EndPoint   = new System.Windows.Point(0.5, 1.0);
                bgBrush.GradientStops.Add(new GradientStop(Rgb("#141928"), 0.0));
                bgBrush.GradientStops.Add(new GradientStop(Rgb("#080B12"), 0.55));
                bgBrush.GradientStops.Add(new GradientStop(Rgb("#04060A"), 1.0));
                dc.DrawRectangle(bgBrush, null, tileRect);

                string neonHex = isShutdown ? "#FF2A6D" : "#00E5FF";
                var neonBg = new RadialGradientBrush
                {
                    Center = new System.Windows.Point(0.5, 0.52),
                    GradientOrigin = new System.Windows.Point(0.5, 0.52),
                    RadiusX = 0.62,
                    RadiusY = 0.62
                };
                neonBg.GradientStops.Add(new GradientStop(Rgb(74, neonHex), 0.0));
                neonBg.GradientStops.Add(new GradientStop(Rgb(24, neonHex), 0.55));
                neonBg.GradientStops.Add(new GradientStop(Rgb(0,  neonHex), 1.0));
                dc.DrawRectangle(neonBg, null, tileRect);

                // Subtle neon inner halo border
                double innerGlowW = compact ? s * 0.042 : s * 0.028;
                var innerRect = new Rect(
                    tileRect.Left + innerGlowW * 0.5,
                    tileRect.Top + innerGlowW * 0.5,
                    tileRect.Width - innerGlowW,
                    tileRect.Height - innerGlowW);
                dc.DrawRoundedRectangle(null,
                    new System.Windows.Media.Pen(new SolidColorBrush(Rgb(95, neonHex)), innerGlowW * 2.1),
                    innerRect, radius, radius);
                dc.DrawRoundedRectangle(null,
                    new System.Windows.Media.Pen(new SolidColorBrush(Rgb(235, neonHex)), innerGlowW * 0.85),
                    innerRect, radius, radius);
            }

            // Draw function glyph
            if (isShutdown)
                DrawShutdownGlyph(dc, cx, cy, tileRect.Width, logicalSize, compact, theme);
            else
                DrawBiosUefiGlyph(dc, cx, cy, tileRect.Width, logicalSize, compact, theme);

            dc.Pop(); // end tile clip

            // Outer contrast perimeter border
            double outerBorder = compact ? Math.Max(1.0, s * 0.028) : Math.Max(1.0, s * 0.013);
            System.Windows.Media.Color outerCol = (theme == IconTheme.Frost)
                ? System.Windows.Media.Color.FromArgb(88, 15, 23, 42)
                : (theme == IconTheme.Vivid)
                    ? System.Windows.Media.Color.FromArgb(110, 6, 12, 24)
                    : (theme == IconTheme.Neon)
                        ? Rgb(180, isShutdown ? "#FF2A6D" : "#00E5FF")
                        : System.Windows.Media.Color.FromArgb(155, 4, 8, 16);

            var outerPen = new System.Windows.Media.Pen(new SolidColorBrush(outerCol), outerBorder);
            dc.DrawRoundedRectangle(
                null,
                outerPen,
                new Rect(
                    tileRect.Left + outerBorder * 0.5,
                    tileRect.Top + outerBorder * 0.5,
                    tileRect.Width - outerBorder,
                    tileRect.Height - outerBorder),
                radius,
                radius);

            if (compact && theme != IconTheme.Frost && theme != IconTheme.Neon)
            {
                double rim = Math.Max(1.0, s * 0.016);
                var rimBrush = new System.Windows.Media.LinearGradientBrush(
                    System.Windows.Media.Color.FromArgb(72, 255, 255, 255),
                    System.Windows.Media.Color.FromArgb(24, 255, 255, 255),
                    90);
                var rimPen = new System.Windows.Media.Pen(rimBrush, rim);
                dc.DrawRoundedRectangle(
                    null,
                    rimPen,
                    new Rect(
                        tileRect.Left + outerBorder + rim * 0.5,
                        tileRect.Top + outerBorder + rim * 0.5,
                        tileRect.Width - (outerBorder + rim * 0.5) * 2,
                        tileRect.Height - (outerBorder + rim * 0.5) * 2),
                    radius - outerBorder,
                    radius - outerBorder);
            }
        }

        private static void DrawTopSheen(DrawingContext dc, Rect tileRect, byte topAlpha, byte midAlpha)
        {
            var sheenBrush = new System.Windows.Media.LinearGradientBrush
            {
                StartPoint = new System.Windows.Point(0.5, 0.0),
                EndPoint   = new System.Windows.Point(0.5, 0.52)
            };
            sheenBrush.GradientStops.Add(new GradientStop(System.Windows.Media.Color.FromArgb(topAlpha, 255, 255, 255), 0.0));
            sheenBrush.GradientStops.Add(new GradientStop(System.Windows.Media.Color.FromArgb(midAlpha, 255, 255, 255), 0.58));
            sheenBrush.GradientStops.Add(new GradientStop(System.Windows.Media.Color.FromArgb(0, 255, 255, 255), 1.0));
            dc.DrawRectangle(sheenBrush, null, tileRect);
        }

        private static void DrawInnerRim(DrawingContext dc, Rect tileRect, double radius, double s, byte topA, byte midA, System.Windows.Media.Color bottomCol)
        {
            double rimStroke = Math.Max(1.0, s * 0.012);
            var rimBrush = new System.Windows.Media.LinearGradientBrush
            {
                StartPoint = new System.Windows.Point(0, 0),
                EndPoint   = new System.Windows.Point(0, 1)
            };
            rimBrush.GradientStops.Add(new GradientStop(System.Windows.Media.Color.FromArgb(topA, 255, 255, 255), 0.0));
            rimBrush.GradientStops.Add(new GradientStop(System.Windows.Media.Color.FromArgb(midA, 255, 255, 255), 0.36));
            rimBrush.GradientStops.Add(new GradientStop(bottomCol, 1.0));

            var innerRect = new Rect(
                tileRect.Left   + rimStroke * 1.1,
                tileRect.Top    + rimStroke * 1.1,
                tileRect.Width  - rimStroke * 2.2,
                tileRect.Height - rimStroke * 2.2);
            dc.DrawRoundedRectangle(null, new System.Windows.Media.Pen(rimBrush, rimStroke), innerRect, radius - rimStroke, radius - rimStroke);
        }

        private static StreamGeometry CreateArcGeometry(double cx, double cy, double r, double startDeg, double sweepDeg)
        {
            double startRad = startDeg * Math.PI / 180.0;
            double endRad   = (startDeg + sweepDeg) * Math.PI / 180.0;

            var p0 = new System.Windows.Point(cx + r * Math.Cos(startRad), cy + r * Math.Sin(startRad));
            var p1 = new System.Windows.Point(cx + r * Math.Cos(endRad),   cy + r * Math.Sin(endRad));

            bool isLargeArc = Math.Abs(sweepDeg) > 180.0;
            var dir = sweepDeg >= 0 ? SweepDirection.Clockwise : SweepDirection.Counterclockwise;

            var geo = new StreamGeometry();
            using (var ctx = geo.Open())
            {
                ctx.BeginFigure(p0, false, false);
                ctx.ArcTo(p1, new System.Windows.Size(r, r), 0, isLargeArc, dir, true, false);
            }
            geo.Freeze();
            return geo;
        }

        private static void DrawShutdownGlyph(DrawingContext dc, double cx, double cy, double tileW, int logicalSize, bool compact, IconTheme theme)
        {
            double arcRadius = compact ? tileW * 0.275 : (logicalSize == 32 ? tileW * 0.258 : tileW * 0.248);
            double stroke    = compact ? tileW * 0.125 : (logicalSize == 32 ? tileW * 0.106 : tileW * 0.094);

            double gcy    = cy + tileW * 0.025;
            double gapDeg = compact ? 84.0 : 78.0;
            double start  = -90.0 + gapDeg * 0.5;
            double sweep  = 360.0 - gapDeg;

            var arcGeo = CreateArcGeometry(cx, gcy, arcRadius, start, sweep);
            double stemTop    = gcy - arcRadius - tileW * (compact ? 0.045 : 0.055);
            double stemBottom = gcy - tileW * (compact ? 0.015 : 0.020);
            var stemP0 = new System.Windows.Point(cx, stemTop);
            var stemP1 = new System.Windows.Point(cx, stemBottom);

            // Glow bloom on Obsidian & Neon
            if (theme == IconTheme.Obsidian || theme == IconTheme.Neon)
            {
                string bloomHex = (theme == IconTheme.Neon) ? "#FF2A6D" : "#F43F5E";
                double[] mults  = (theme == IconTheme.Neon) ? new double[] { 2.8, 2.0, 1.45 } : new double[] { 2.4, 1.75, 1.3 };
                byte[]   alphas = (theme == IconTheme.Neon) ? new byte[]   { 32,  58,  86 }   : new byte[]   { 22,  36,   54 };
                for (int i = 0; i < mults.Length; i++)
                {
                    var bp = new System.Windows.Media.Pen(new SolidColorBrush(Rgb(alphas[i], bloomHex)), stroke * mults[i])
                    {
                        StartLineCap = PenLineCap.Round,
                        EndLineCap   = PenLineCap.Round
                    };
                    dc.DrawGeometry(null, bp, arcGeo);
                    dc.DrawLine(bp, stemP0, stemP1);
                }
            }

            // Grounded glyph drop shadow
            if (!compact && theme != IconTheme.Neon)
            {
                byte sAlpha = (theme == IconTheme.Frost) ? (byte)36 : (theme == IconTheme.Vivid ? (byte)78 : (byte)115);
                var sCol = (theme == IconTheme.Vivid) ? Rgb(sAlpha, "#4C0519") : System.Windows.Media.Color.FromArgb(sAlpha, 0, 0, 0);
                var sp = new System.Windows.Media.Pen(new SolidColorBrush(sCol), stroke)
                {
                    StartLineCap = PenLineCap.Round,
                    EndLineCap   = PenLineCap.Round
                };
                dc.PushTransform(new TranslateTransform(0, tileW * 0.020));
                dc.DrawGeometry(null, sp, arcGeo);
                dc.DrawLine(sp, stemP0, stemP1);
                dc.Pop();
            }

            // Main glyph gradient
            var grad = new System.Windows.Media.LinearGradientBrush
            {
                StartPoint  = new System.Windows.Point(cx, stemTop),
                EndPoint    = new System.Windows.Point(cx, gcy + arcRadius),
                MappingMode = BrushMappingMode.Absolute
            };

            if (theme == IconTheme.Vivid)
            {
                grad.GradientStops.Add(new GradientStop(Rgb("#FFFFFF"), 0.0));
                grad.GradientStops.Add(new GradientStop(Rgb("#FFF1F2"), 0.65));
                grad.GradientStops.Add(new GradientStop(Rgb("#FFE4E6"), 1.0));
            }
            else if (theme == IconTheme.Frost)
            {
                grad.GradientStops.Add(new GradientStop(Rgb("#F43F5E"), 0.0));
                grad.GradientStops.Add(new GradientStop(Rgb("#E11D48"), 0.50));
                grad.GradientStops.Add(new GradientStop(Rgb("#9F1239"), 1.0));
            }
            else if (theme == IconTheme.Neon)
            {
                grad.GradientStops.Add(new GradientStop(Rgb("#FF75A0"), 0.0));
                grad.GradientStops.Add(new GradientStop(Rgb("#FF2A6D"), 0.45));
                grad.GradientStops.Add(new GradientStop(Rgb("#E11D55"), 1.0));
            }
            else
            {
                grad.GradientStops.Add(new GradientStop(Rgb("#FF99AA"), 0.0));
                grad.GradientStops.Add(new GradientStop(Rgb("#FB4D6A"), 0.40));
                grad.GradientStops.Add(new GradientStop(Rgb("#E11D48"), 1.0));
            }

            var mainPen = new System.Windows.Media.Pen(grad, stroke)
            {
                StartLineCap = PenLineCap.Round,
                EndLineCap   = PenLineCap.Round
            };
            dc.DrawGeometry(null, mainPen, arcGeo);
            dc.DrawLine(mainPen, stemP0, stemP1);

            // Inner glowing filament highlight
            if (theme == IconTheme.Obsidian || theme == IconTheme.Neon)
            {
                var coreBrush = new System.Windows.Media.LinearGradientBrush
                {
                    StartPoint  = new System.Windows.Point(cx, stemTop),
                    EndPoint    = new System.Windows.Point(cx, gcy + arcRadius),
                    MappingMode = BrushMappingMode.Absolute
                };
                if (theme == IconTheme.Neon)
                {
                    coreBrush.GradientStops.Add(new GradientStop(Rgb(240, "#FFF5F8"), 0.0));
                    coreBrush.GradientStops.Add(new GradientStop(Rgb(190, "#FFD6E5"), 1.0));
                }
                else
                {
                    coreBrush.GradientStops.Add(new GradientStop(Rgb((byte)(compact ? 115 : 135), "#FFF1F2"), 0.0));
                    coreBrush.GradientStops.Add(new GradientStop(Rgb((byte)(compact ? 55 : 68), "#FFE4E6"), 0.55));
                    coreBrush.GradientStops.Add(new GradientStop(Rgb(20, "#FDA4AF"), 1.0));
                }
                var corePen = new System.Windows.Media.Pen(coreBrush, stroke * (theme == IconTheme.Neon ? 0.34 : 0.30))
                {
                    StartLineCap = PenLineCap.Round,
                    EndLineCap   = PenLineCap.Round
                };
                dc.DrawGeometry(null, corePen, arcGeo);
                dc.DrawLine(corePen, stemP0, stemP1);
            }
        }

        private static void DrawBiosUefiGlyph(DrawingContext dc, double cx, double cy, double tileW, int logicalSize, bool compact, IconTheme theme)
        {
            double bodySize   = tileW * (compact ? 0.50 : 0.455);
            double bodyRadius = bodySize * 0.19;
            var bodyRect = new Rect(cx - bodySize * 0.5, cy - bodySize * 0.5, bodySize, bodySize);

            int    pinCount   = compact ? 2 : 3;
            double pinWidth   = compact ? tileW * 0.082 : (logicalSize == 32 ? tileW * 0.058 : tileW * 0.052);
            double pinLen     = compact ? tileW * 0.115 : tileW * 0.105;
            double pinOverlap = pinWidth * 0.35;
            double pinRadius  = pinWidth * 0.42;
            double pinSpread  = compact ? bodySize * 0.42 : bodySize * 0.56;

            // Soft ambient halo behind chip on dark themes
            if (theme == IconTheme.Obsidian || theme == IconTheme.Neon)
            {
                string haloHex = (theme == IconTheme.Neon) ? "#00E5FF" : "#38BDF8";
                var chipHalo = new RadialGradientBrush
                {
                    Center = new System.Windows.Point(0.5, 0.5),
                    GradientOrigin = new System.Windows.Point(0.5, 0.5),
                    RadiusX = 0.48,
                    RadiusY = 0.48
                };
                chipHalo.GradientStops.Add(new GradientStop(Rgb((byte)(theme == IconTheme.Neon ? 102 : 76), haloHex), 0.0));
                chipHalo.GradientStops.Add(new GradientStop(Rgb(28, "#0284C7"), 0.65));
                chipHalo.GradientStops.Add(new GradientStop(Rgb(0, "#0284C7"), 1.0));
                dc.DrawEllipse(chipHalo, null, new System.Windows.Point(cx, cy), tileW * 0.45, tileW * 0.45);
            }

            // Pin + frame brush
            var metalBrush = new System.Windows.Media.LinearGradientBrush
            {
                StartPoint  = new System.Windows.Point(bodyRect.Left, bodyRect.Top - pinLen),
                EndPoint    = new System.Windows.Point(bodyRect.Right, bodyRect.Bottom + pinLen),
                MappingMode = BrushMappingMode.Absolute
            };

            // Silicon die interior brush
            var dieBrush = new System.Windows.Media.LinearGradientBrush
            {
                StartPoint  = new System.Windows.Point(bodyRect.Left, bodyRect.Top),
                EndPoint    = new System.Windows.Point(bodyRect.Right, bodyRect.Bottom),
                MappingMode = BrushMappingMode.Absolute
            };

            // Arrow brush
            double arrowRadius = bodySize * (compact ? 0.275 : 0.265);
            var arrowBrush = new System.Windows.Media.LinearGradientBrush
            {
                StartPoint  = new System.Windows.Point(cx - arrowRadius, cy - arrowRadius),
                EndPoint    = new System.Windows.Point(cx + arrowRadius, cy + arrowRadius),
                MappingMode = BrushMappingMode.Absolute
            };

            if (theme == IconTheme.Vivid)
            {
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#FFFFFF"), 0.0));
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#E0F2FE"), 1.0));

                dieBrush.GradientStops.Add(new GradientStop(Rgb("#0369A1"), 0.0));
                dieBrush.GradientStops.Add(new GradientStop(Rgb("#0C4A6E"), 1.0));

                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#FFFFFF"), 0.0));
                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#E0F2FE"), 1.0));
            }
            else if (theme == IconTheme.Frost)
            {
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#0EA5E9"), 0.0));
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#0284C7"), 0.50));
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#1D4ED8"), 1.0));

                dieBrush.GradientStops.Add(new GradientStop(Rgb("#F0F9FF"), 0.0));
                dieBrush.GradientStops.Add(new GradientStop(Rgb("#DBEAFE"), 1.0));

                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#0284C7"), 0.0));
                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#1D4ED8"), 1.0));
            }
            else if (theme == IconTheme.Neon)
            {
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#A5F3FC"), 0.0));
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#00E5FF"), 0.45));
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#0EA5E9"), 1.0));

                dieBrush.GradientStops.Add(new GradientStop(Rgb("#061722"), 0.0));
                dieBrush.GradientStops.Add(new GradientStop(Rgb("#030A11"), 1.0));

                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#ECFEFF"), 0.0));
                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#67E8F9"), 0.50));
                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#00E5FF"), 1.0));
            }
            else
            {
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#BAE6FD"), 0.0));
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#38BDF8"), 0.38));
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#0284C7"), 0.72));
                metalBrush.GradientStops.Add(new GradientStop(Rgb("#2563EB"), 1.0));

                dieBrush.GradientStops.Add(new GradientStop(Rgb("#172A4A"), 0.0));
                dieBrush.GradientStops.Add(new GradientStop(Rgb("#0D182C"), 0.55));
                dieBrush.GradientStops.Add(new GradientStop(Rgb("#091120"), 1.0));

                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#F0F9FF"), 0.0));
                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#7DD3FC"), 0.55));
                arrowBrush.GradientStops.Add(new GradientStop(Rgb("#38BDF8"), 1.0));
            }

            // Grounded chip drop shadow
            if (!compact && theme != IconTheme.Neon)
            {
                byte sA = (theme == IconTheme.Frost) ? (byte)32 : (theme == IconTheme.Vivid ? (byte)70 : (byte)115);
                var sCol = (theme == IconTheme.Vivid) ? Rgb(sA, "#082F49") : System.Windows.Media.Color.FromArgb(sA, 0, 0, 0);
                var shadowBrush = new SolidColorBrush(sCol);
                dc.PushTransform(new TranslateTransform(0, tileW * 0.019));
                DrawPins(dc, bodyRect, cx, cy, pinCount, pinWidth, pinLen, pinOverlap, pinRadius, pinSpread, shadowBrush);
                dc.DrawRoundedRectangle(shadowBrush, null, bodyRect, bodyRadius, bodyRadius);
                dc.Pop();
            }

            DrawPins(dc, bodyRect, cx, cy, pinCount, pinWidth, pinLen, pinOverlap, pinRadius, pinSpread, metalBrush);

            double frameStroke = compact ? tileW * 0.056 : (logicalSize == 32 ? tileW * 0.046 : tileW * 0.040);
            var framePen = new System.Windows.Media.Pen(metalBrush, frameStroke);
            dc.DrawRoundedRectangle(dieBrush, framePen, bodyRect, bodyRadius, bodyRadius);

            if (!compact && theme != IconTheme.Frost)
            {
                var innerGloss = new System.Windows.Media.LinearGradientBrush
                {
                    StartPoint = new System.Windows.Point(0, 0),
                    EndPoint   = new System.Windows.Point(0, 0.55)
                };
                innerGloss.GradientStops.Add(new GradientStop(System.Windows.Media.Color.FromArgb(26, 224, 242, 254), 0.0));
                innerGloss.GradientStops.Add(new GradientStop(System.Windows.Media.Color.FromArgb(0, 224, 242, 254), 1.0));
                var recessRect = new Rect(
                    bodyRect.Left + frameStroke * 0.65,
                    bodyRect.Top + frameStroke * 0.65,
                    bodyRect.Width - frameStroke * 1.3,
                    bodyRect.Height - frameStroke * 1.3);
                dc.DrawRoundedRectangle(innerGloss, null, recessRect, bodyRadius * 0.72, bodyRadius * 0.72);
            }

            // Inner clockwise restart arrow
            double arrowStroke = bodySize * (compact ? 0.145 : (logicalSize == 32 ? 0.125 : 0.112));
            double startDeg = 14.0;
            double sweepDeg = 286.0;
            double endDeg   = startDeg + sweepDeg;

            var arrowArc = CreateArcGeometry(cx, cy, arrowRadius, startDeg, sweepDeg);
            double endRad  = endDeg * Math.PI / 180.0;
            double tipX    = cx + arrowRadius * Math.Cos(endRad);
            double tipY    = cy + arrowRadius * Math.Sin(endRad);
            double tx = -Math.Sin(endRad);
            double ty =  Math.Cos(endRad);
            double rx =  Math.Cos(endRad);
            double ry =  Math.Sin(endRad);

            double headLen   = arrowStroke * (compact ? 1.85 : 1.75);
            double headHalfW = arrowStroke * (compact ? 1.28 : 1.18);

            var pTip   = new System.Windows.Point(tipX + tx * (headLen * 0.48), tipY + ty * (headLen * 0.48));
            var pBack1 = new System.Windows.Point(tipX - tx * (headLen * 0.52) + rx * headHalfW,
                                                  tipY - ty * (headLen * 0.52) + ry * headHalfW);
            var pBack2 = new System.Windows.Point(tipX - tx * (headLen * 0.52) - rx * headHalfW,
                                                  tipY - ty * (headLen * 0.52) - ry * headHalfW);

            var headGeo = new StreamGeometry();
            using (var ctx = headGeo.Open())
            {
                ctx.BeginFigure(pTip, true, true);
                ctx.LineTo(pBack1, true, false);
                ctx.LineTo(pBack2, true, false);
            }
            headGeo.Freeze();

            if (theme == IconTheme.Obsidian || theme == IconTheme.Neon)
            {
                string glowHex = (theme == IconTheme.Neon) ? "#00E5FF" : "#38BDF8";
                byte gA = (theme == IconTheme.Neon) ? (byte)96 : (byte)60;
                var agp = new System.Windows.Media.Pen(new SolidColorBrush(Rgb(gA, glowHex)), arrowStroke * (theme == IconTheme.Neon ? 2.5 : 2.1))
                {
                    StartLineCap = PenLineCap.Round,
                    EndLineCap   = PenLineCap.Flat
                };
                dc.DrawGeometry(null, agp, arrowArc);
            }

            var arrowPen = new System.Windows.Media.Pen(arrowBrush, arrowStroke)
            {
                StartLineCap = PenLineCap.Round,
                EndLineCap   = PenLineCap.Flat
            };
            dc.DrawGeometry(null, arrowPen, arrowArc);

            var headJoinPen = new System.Windows.Media.Pen(arrowBrush, arrowStroke * 0.16)
            {
                LineJoin = PenLineJoin.Round
            };
            dc.DrawGeometry(arrowBrush, headJoinPen, headGeo);
        }

        private static void DrawPins(
            DrawingContext dc,
            Rect bodyRect,
            double cx,
            double cy,
            int pinCount,
            double pinWidth,
            double pinLen,
            double pinOverlap,
            double pinRadius,
            double pinSpread,
            System.Windows.Media.Brush brush)
        {
            for (int i = 0; i < pinCount; i++)
            {
                double t = (pinCount == 1) ? 0.0 : (-0.5 + (double)i / (pinCount - 1));
                double offset = t * pinSpread;

                dc.DrawRoundedRectangle(brush, null,
                    new Rect(cx + offset - pinWidth * 0.5, bodyRect.Top - pinLen, pinWidth, pinLen + pinOverlap),
                    pinRadius, pinRadius);
                dc.DrawRoundedRectangle(brush, null,
                    new Rect(cx + offset - pinWidth * 0.5, bodyRect.Bottom - pinOverlap, pinWidth, pinLen + pinOverlap),
                    pinRadius, pinRadius);
                dc.DrawRoundedRectangle(brush, null,
                    new Rect(bodyRect.Left - pinLen, cy + offset - pinWidth * 0.5, pinLen + pinOverlap, pinWidth),
                    pinRadius, pinRadius);
                dc.DrawRoundedRectangle(brush, null,
                    new Rect(bodyRect.Right - pinOverlap, cy + offset - pinWidth * 0.5, pinLen + pinOverlap, pinWidth),
                    pinRadius, pinRadius);
            }
        }

        private static byte[] EncodeDibEntry(Bitmap bmp)
        {
            int w = bmp.Width;
            int h = bmp.Height;

            var rect = new Rectangle(0, 0, w, h);
            BitmapData data = bmp.LockBits(rect, ImageLockMode.ReadOnly, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
            byte[] src = new byte[data.Stride * h];
            try
            {
                Marshal.Copy(data.Scan0, src, 0, src.Length);
            }
            finally
            {
                bmp.UnlockBits(data);
            }

            int xorSize      = w * h * 4;
            int maskRowBytes = ((w + 31) / 32) * 4;
            int maskSize     = maskRowBytes * h;

            using (var ms = new MemoryStream())
            using (var bw = new BinaryWriter(ms))
            {
                bw.Write((uint)40);
                bw.Write((int)w);
                bw.Write((int)(h * 2));
                bw.Write((ushort)1);
                bw.Write((ushort)32);
                bw.Write((uint)0);
                bw.Write((uint)(xorSize + maskSize));
                bw.Write((int)0);
                bw.Write((int)0);
                bw.Write((uint)0);
                bw.Write((uint)0);

                for (int y = h - 1; y >= 0; y--)
                {
                    int rowStart = y * data.Stride;
                    bw.Write(src, rowStart, w * 4);
                }

                byte[] maskRow = new byte[maskRowBytes];
                for (int y = h - 1; y >= 0; y--)
                {
                    Array.Clear(maskRow, 0, maskRowBytes);
                    int rowStart = y * data.Stride;
                    for (int x = 0; x < w; x++)
                    {
                        byte alpha = src[rowStart + x * 4 + 3];
                        if (alpha == 0)
                        {
                            maskRow[x >> 3] |= (byte)(0x80 >> (x & 7));
                        }
                    }
                    bw.Write(maskRow);
                }

                bw.Flush();
                return ms.ToArray();
            }
        }

        private static byte[] EncodePngEntry(Bitmap bmp)
        {
            using (var ms = new MemoryStream())
            {
                bmp.Save(ms, ImageFormat.Png);
                return ms.ToArray();
            }
        }

        private static void WriteIco(string path, Dictionary<int, Bitmap> bitmaps)
        {
            var entries = new List<Tuple<int, byte[]>>();
            foreach (int size in IconSizes)
            {
                byte[] payload = (size >= 256)
                    ? EncodePngEntry(bitmaps[size])
                    : EncodeDibEntry(bitmaps[size]);
                entries.Add(Tuple.Create(size, payload));
            }

            using (var fs = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None))
            using (var bw = new BinaryWriter(fs))
            {
                bw.Write((ushort)0);
                bw.Write((ushort)1);
                bw.Write((ushort)entries.Count);

                uint offset = (uint)(6 + entries.Count * 16);
                foreach (var entry in entries)
                {
                    int size = entry.Item1;
                    byte[] payload = entry.Item2;
                    byte dim = (size >= 256) ? (byte)0 : (byte)size;

                    bw.Write(dim);
                    bw.Write(dim);
                    bw.Write((byte)0);
                    bw.Write((byte)0);
                    bw.Write((ushort)1);
                    bw.Write((ushort)32);
                    bw.Write((uint)payload.Length);
                    bw.Write(offset);

                    offset += (uint)payload.Length;
                }

                foreach (var entry in entries)
                {
                    bw.Write(entry.Item2);
                }
            }
        }

        private static GraphicsPath RoundedRectPath(RectangleF rect, float radius)
        {
            float d = radius * 2f;
            var path = new GraphicsPath();
            path.AddArc(rect.Left, rect.Top, d, d, 180, 90);
            path.AddArc(rect.Right - d, rect.Top, d, d, 270, 90);
            path.AddArc(rect.Right - d, rect.Bottom - d, d, d, 0, 90);
            path.AddArc(rect.Left, rect.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        private static void BuildPreview(
            string previewPath,
            IconTheme[] themes,
            Dictionary<string, Dictionary<int, Bitmap>> allSeries)
        {
            const int W = 1280;
            const int H = 620;

            using (var canvas = new Bitmap(W, H, System.Drawing.Imaging.PixelFormat.Format32bppArgb))
            using (var g = Graphics.FromImage(canvas))
            {
                g.SmoothingMode     = SmoothingMode.HighQuality;
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.PixelOffsetMode   = PixelOffsetMode.HighQuality;
                g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;

                using (var bg = new System.Drawing.Drawing2D.LinearGradientBrush(
                    new Rectangle(0, 0, W, H),
                    System.Drawing.Color.FromArgb(255, 11, 15, 24),
                    System.Drawing.Color.FromArgb(255, 7, 10, 17),
                    115f))
                {
                    g.FillRectangle(bg, 0, 0, W, H);
                }

                using (var titleFont = new Font("Segoe UI", 24, System.Drawing.FontStyle.Bold, GraphicsUnit.Pixel))
                using (var subFont   = new Font("Segoe UI", 13.5f, System.Drawing.FontStyle.Regular, GraphicsUnit.Pixel))
                using (var cardTitle = new Font("Segoe UI", 15, System.Drawing.FontStyle.Bold, GraphicsUnit.Pixel))
                using (var secFont   = new Font("Segoe UI", 11.5f, System.Drawing.FontStyle.Bold, GraphicsUnit.Pixel))
                using (var lblFont   = new Font("Segoe UI", 12, System.Drawing.FontStyle.Regular, GraphicsUnit.Pixel))
                using (var tinyFont  = new Font("Segoe UI", 11, System.Drawing.FontStyle.Regular, GraphicsUnit.Pixel))
                using (var pillFont  = new Font("Segoe UI", 9.5f, System.Drawing.FontStyle.Bold, GraphicsUnit.Pixel))
                using (var tagFont   = new Font("Segoe UI", 9f, System.Drawing.FontStyle.Bold, GraphicsUnit.Pixel))
                using (var whiteBr   = new SolidBrush(System.Drawing.Color.FromArgb(245, 242, 246, 252)))
                using (var mutedBr   = new SolidBrush(System.Drawing.Color.FromArgb(195, 148, 163, 184)))
                using (var sfCenter  = new StringFormat { Alignment = StringAlignment.Center })
                {
                    g.DrawString("DeskSwitch Icon Styles", titleFont, whiteBr, 44, 28);
                    g.DrawString("Obsidian Glow  |  Vivid Fluent  |  Frost Light  |  Cyber Neon   (16 - 256 px)", subFont, mutedBr, 326, 36);

                    // 4 theme cards across
                    float cardW = 282f;
                    float cardH = 382f;
                    float gap   = 24f;
                    float startX = 40f;
                    float cardY  = 80f;

                    for (int i = 0; i < themes.Length; i++)
                    {
                        var theme = themes[i];
                        string slug = ThemeSlug(theme);
                        float x = startX + i * (cardW + gap);
                        var cardRect = new RectangleF(x, cardY, cardW, cardH);

                        using (var path = RoundedRectPath(cardRect, 16f))
                        {
                            using (var pBg = new System.Drawing.Drawing2D.LinearGradientBrush(
                                cardRect,
                                System.Drawing.Color.FromArgb(255, 22, 29, 44),
                                System.Drawing.Color.FromArgb(255, 14, 19, 30),
                                135f))
                            {
                                g.FillPath(pBg, path);
                            }
                            using (var pBorder = new System.Drawing.Pen(
                                i == 0 ? System.Drawing.Color.FromArgb(145, 56, 189, 248) : System.Drawing.Color.FromArgb(48, 255, 255, 255),
                                i == 0 ? 1.6f : 1.0f))
                            {
                                g.DrawPath(pBorder, path);
                            }
                        }

                        // Dark preview band
                        var darkBand = new RectangleF(x + 14, cardY + 68, cardW - 28, 146);
                        using (var dp = RoundedRectPath(darkBand, 12f))
                        {
                            using (var db = new SolidBrush(System.Drawing.Color.FromArgb(255, 10, 14, 22)))
                                g.FillPath(db, dp);
                            using (var dpen = new System.Drawing.Pen(System.Drawing.Color.FromArgb(28, 255, 255, 255), 1f))
                                g.DrawPath(dpen, dp);
                        }

                        // Light preview band
                        var lightBand = new RectangleF(x + 14, cardY + 226, cardW - 28, 104);
                        using (var lp = RoundedRectPath(lightBand, 12f))
                        {
                            using (var lb = new System.Drawing.Drawing2D.LinearGradientBrush(
                                lightBand,
                                System.Drawing.Color.FromArgb(255, 228, 238, 250),
                                System.Drawing.Color.FromArgb(255, 244, 247, 252),
                                135f))
                                g.FillPath(lb, lp);
                            using (var lpen = new System.Drawing.Pen(System.Drawing.Color.FromArgb(40, 15, 23, 42), 1f))
                                g.DrawPath(lpen, lp);
                        }

                        g.DrawString(ThemeLabel(theme), cardTitle, whiteBr, x + 18, cardY + 18);
                        g.DrawString(ThemeSub(theme), tinyFont, mutedBr, x + 18, cardY + 40);

                        if (i == 0)
                        {
                            var pill = new RectangleF(x + cardW - 78, cardY + 20, 62, 22);
                            using (var pp = RoundedRectPath(pill, 11f))
                            using (var pb = new SolidBrush(System.Drawing.Color.FromArgb(48, 56, 189, 248)))
                            using (var ppen = new System.Drawing.Pen(System.Drawing.Color.FromArgb(140, 56, 189, 248), 1f))
                            {
                                g.FillPath(pb, pp);
                                g.DrawPath(ppen, pp);
                            }
                            using (var cyanBr = new SolidBrush(System.Drawing.Color.FromArgb(255, 125, 211, 252)))
                                g.DrawString("DEFAULT", pillFont, cyanBr, x + cardW - 47, cardY + 25, sfCenter);
                        }

                        var shutBmps = allSeries[slug + "-shutdown"];
                        var biosBmps = allSeries[slug + "-bios-uefi"];

                        g.DrawImage(shutBmps[128], x + 36, cardY + 90, 96, 96);
                        g.DrawImage(biosBmps[128], x + 150, cardY + 90, 96, 96);
                        g.DrawString("DARK", tagFont, mutedBr, x + 28, cardY + 76);

                        g.DrawImage(shutBmps[64], x + 52, cardY + 248, 64, 64);
                        g.DrawImage(biosBmps[64], x + 166, cardY + 248, 64, 64);
                        using (var lLbl = new SolidBrush(System.Drawing.Color.FromArgb(170, 51, 65, 85)))
                            g.DrawString("LIGHT", tagFont, lLbl, x + 28, cardY + 234);

                        g.DrawString("Shutdown", lblFont, mutedBr, x + 84, cardY + 344, sfCenter);
                        g.DrawString("BIOS-UEFI", lblFont, mutedBr, x + 198, cardY + 344, sfCenter);
                    }

                    // Bottom strip: multi-res check using Obsidian default
                    var stripCard = new RectangleF(40, 482, 1200, 114);
                    using (var path = RoundedRectPath(stripCard, 14f))
                    {
                        using (var pBg = new SolidBrush(System.Drawing.Color.FromArgb(255, 18, 24, 36)))
                            g.FillPath(pBg, path);
                        using (var pBorder = new System.Drawing.Pen(System.Drawing.Color.FromArgb(40, 255, 255, 255), 1f))
                            g.DrawPath(pBorder, path);
                    }

                    g.DrawString("MULTI-RESOLUTION CHECK (OBSIDIAN GLOW FROM .ICO)", secFont, mutedBr, 62, 496);

                    int[] previewSizes = new int[] { 64, 48, 32, 24, 16 };
                    float curX = 76;
                    var defShut = allSeries["obsidian-shutdown"];
                    var defBios = allSeries["obsidian-bios-uefi"];
                    foreach (int sz in previewSizes)
                    {
                        float yCenter = 544;
                        g.InterpolationMode = InterpolationMode.NearestNeighbor;
                        g.PixelOffsetMode   = PixelOffsetMode.Half;

                        g.DrawImage(defShut[sz], curX, yCenter - sz * 0.5f, sz, sz);
                        g.DrawImage(defBios[sz], curX + sz + 14, yCenter - sz * 0.5f, sz, sz);

                        g.DrawString(sz + " px", tinyFont, mutedBr, curX + sz + 7, 577, sfCenter);
                        curX += sz * 2 + 54;
                    }

                    g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    g.PixelOffsetMode   = PixelOffsetMode.HighQuality;

                    g.DrawString("Formats: 16, 24, 32, 48, 64, 128 (32-bit DIB) + 256 (PNG)", lblFont, whiteBr, 838f, 526);
                    g.DrawString("Shortcuts: Shutdown (/s /t 0)  \u2022  BIOS-UEFI (/r /fw /t 0)", subFont, mutedBr, 838f, 550);
                }

                canvas.Save(previewPath, ImageFormat.Png);
            }
        }
    }
}
'@

if (-not ('DeskSwitch.IconBuilder' -as [type])) {
    Add-Type -TypeDefinition $csharpSource -ReferencedAssemblies @(
        'PresentationCore',
        'WindowsBase',
        'System.Drawing',
        'System.Xaml'
    )
}

Write-Host 'Building DeskSwitch icons and preview...' -ForegroundColor Cyan
[DeskSwitch.IconBuilder]::BuildAll($OutputRoot, $ThumbsDir, $PreviewPath)

foreach ($theme in @('obsidian', 'vivid', 'frost', 'neon')) {
    $sPath = Join-Path $OutputRoot "$theme\shutdown.ico"
    $bPath = Join-Path $OutputRoot "$theme\bios-uefi.ico"
    Write-Host ("  {0}: shutdown.ico ({1:N0} B), bios-uefi.ico ({2:N0} B)" -f $theme, (Get-Item -LiteralPath $sPath).Length, (Get-Item -LiteralPath $bPath).Length)
}
Write-Host ("  preview: {0} ({1:N0} B)" -f $PreviewPath, (Get-Item -LiteralPath $PreviewPath).Length)
