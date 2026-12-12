using System;
using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Guard
{
    /// <summary>
    /// Pulls the accent colour out of the background image edges (NetEase style)
    /// and exposes the scaled background. Falls back to the default accent.
    /// </summary>
    public static class Theme
    {
        // brand orange, darkened just enough for white-on-accent text contrast
        public static readonly Color DefaultAccent = Color.FromRgb(0xCC, 0x52, 0x00);
        public static Color Accent = DefaultAccent;
        public static BitmapSource Background;
        public static string BackgroundPath = "";
        public static event EventHandler Changed;

        public static void Load(string path)
        {
            Background = null;
            BackgroundPath = "";
            Accent = DefaultAccent;

            if (!string.IsNullOrEmpty(path) && File.Exists(path))
            {
                try
                {
                    var bmp = new BitmapImage();
                    bmp.BeginInit();
                    bmp.UriSource = new Uri(path, UriKind.Absolute);
                    bmp.CacheOption = BitmapCacheOption.OnLoad;
                    bmp.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
                    bmp.DecodePixelWidth = 1920;
                    bmp.EndInit();
                    bmp.Freeze();
                    Background = bmp;
                    BackgroundPath = path;
                    Accent = EdgeColor(bmp);
                }
                catch
                {
                    Background = null;
                    Accent = DefaultAccent;
                }
            }

            if (Changed != null) Changed(null, EventArgs.Empty);
        }

        public static void Reset()
        {
            Load(null);
        }

        private static Color EdgeColor(BitmapSource src)
        {
            var converted = new FormatConvertedBitmap(src, PixelFormats.Bgra32, null, 0);
            int w = converted.PixelWidth;
            int h = converted.PixelHeight;
            if (w < 8 || h < 8) return DefaultAccent;

            int stride = w * 4;
            var pixels = new byte[stride * h];
            converted.CopyPixels(pixels, stride, 0);

            int bandX = Math.Max(2, w / 40);
            int bandY = Math.Max(2, h / 40);

            double r = 0, g = 0, b = 0, weight = 0;
            for (int y = 0; y < h; y++)
            {
                for (int x = 0; x < w; x++)
                {
                    bool edge = x < bandX || x >= w - bandX || y < bandY || y >= h - bandY;
                    if (!edge) continue;

                    int i = y * stride + x * 4;
                    byte bb = pixels[i], gg = pixels[i + 1], rr = pixels[i + 2];

                    int max = Math.Max(rr, Math.Max(gg, bb));
                    int min = Math.Min(rr, Math.Min(gg, bb));
                    int sat = max == 0 ? 0 : (max - min) * 100 / max;
                    if (max > 245 || max < 12) continue;
                    if (sat < 8) continue;

                    double wgt = 1.0 + sat / 40.0;
                    r += rr * wgt; g += gg * wgt; b += bb * wgt; weight += wgt;
                }
            }

            if (weight < 1) return DefaultAccent;

            var avg = Color.FromRgb((byte)(r / weight), (byte)(g / weight), (byte)(b / weight));
            return Normalize(avg);
        }

        /// <summary>Clamp saturation/lightness so the colour stays readable as an accent.</summary>
        private static Color Normalize(Color c)
        {
            double h, s, l;
            ToHsl(c, out h, out s, out l);
            if (s < 0.30) s = 0.55;
            if (s > 0.85) s = 0.80;
            if (l < 0.36) l = 0.42;
            if (l > 0.62) l = 0.55;
            return FromHsl(h, s, l);
        }

        private static void ToHsl(Color c, out double h, out double s, out double l)
        {
            double r = c.R / 255.0, g = c.G / 255.0, b = c.B / 255.0;
            double max = Math.Max(r, Math.Max(g, b));
            double min = Math.Min(r, Math.Min(g, b));
            l = (max + min) / 2.0;
            double d = max - min;
            if (d < 0.00001) { h = 0; s = 0; return; }
            s = l > 0.5 ? d / (2.0 - max - min) : d / (max + min);
            if (max == r) h = (g - b) / d + (g < b ? 6 : 0);
            else if (max == g) h = (b - r) / d + 2;
            else h = (r - g) / d + 4;
            h /= 6.0;
        }

        private static Color FromHsl(double h, double s, double l)
        {
            double r, g, b;
            if (s < 0.00001) { r = g = b = l; }
            else
            {
                double q = l < 0.5 ? l * (1 + s) : l + s - l * s;
                double p = 2 * l - q;
                r = Hue(p, q, h + 1.0 / 3.0);
                g = Hue(p, q, h);
                b = Hue(p, q, h - 1.0 / 3.0);
            }
            return Color.FromRgb((byte)Math.Round(r * 255), (byte)Math.Round(g * 255), (byte)Math.Round(b * 255));
        }

        private static double Hue(double p, double q, double t)
        {
            if (t < 0) t += 1;
            if (t > 1) t -= 1;
            if (t < 1.0 / 6) return p + (q - p) * 6 * t;
            if (t < 1.0 / 2) return q;
            if (t < 2.0 / 3) return p + (q - p) * (2.0 / 3 - t) * 6;
            return p;
        }

        public static Color Mix(Color a, Color b, double ratio)
        {
            double r = a.R + (b.R - a.R) * ratio;
            double g = a.G + (b.G - a.G) * ratio;
            double bl = a.B + (b.B - a.B) * ratio;
            return Color.FromRgb((byte)r, (byte)g, (byte)bl);
        }
    }
}
