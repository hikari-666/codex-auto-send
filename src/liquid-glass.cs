// Adapted from BackdropCapture, GlassSurface, LensRefraction and DwmInterop in
// https://github.com/OutoriNemuri/LiquidGlass.WPF/tree/e85082fccd38e9732230ec06054328fdad0e8fc4
// This notice also covers the adapted GlassSurface template in gui-front.ps1.
/*
MIT License

Copyright (c) 2026 Outori Nemuri

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Media.Effects;
using System.Windows.Threading;

namespace CodexAutoSend
{
    public sealed class LiquidGlass
    {
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        private readonly FrameworkElement scene;
        private readonly Control[] surfaces;
        private readonly DispatcherTimer resize;
        private readonly Dictionary<Border, RadialGradientBrush> glints = new Dictionary<Border, RadialGradientBrush>();

        public LiquidGlass(Window window, FrameworkElement scene, Control[] surfaces)
        {
            this.scene = scene;
            this.surfaces = surfaces;
            resize = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(100) };
            resize.Tick += delegate { resize.Stop(); Refresh(); };
            window.Closed += delegate { resize.Stop(); };
            window.SourceInitialized += delegate {
                if (SystemParameters.HighContrast) return;
                try {
                    var hwnd = new WindowInteropHelper(window).Handle;
                    int dark = 1, caption = 0x302114;
                    DwmSetWindowAttribute(hwnd, 20, ref dark, 4);
                    DwmSetWindowAttribute(hwnd, 35, ref caption, 4);
                } catch (DllNotFoundException) { } catch (EntryPointNotFoundException) { }
            };
            // The artwork is static. Never sample the desktop or render continuously during a countdown.
            window.Loaded += delegate {
                Refresh();
                scene.SizeChanged += QueueRefresh;
                foreach (Control surface in surfaces) surface.SizeChanged += QueueRefresh;
                ((ScrollViewer)window.FindName("Viewport")).ScrollChanged += QueueRefresh;
                if (SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast) {
                    window.MouseMove += delegate(object sender, System.Windows.Input.MouseEventArgs e) {
                        foreach (var pair in glints) {
                            Point p = e.GetPosition(pair.Key);
                            pair.Value.Center = pair.Value.GradientOrigin = p;
                        }
                    };
                    window.MouseLeave += delegate {
                        foreach (var b in glints.Values) b.Center = b.GradientOrigin = new Point(-300, -300);
                    };
                }
            };
        }

        private void QueueRefresh(object sender, RoutedEventArgs args)
        {
            resize.Stop();
            resize.Start();
        }

        public void Refresh()
        {
            resize.Stop();
            if (SystemParameters.HighContrast || scene.ActualWidth < 2 || scene.ActualHeight < 2) return;
            try {
                // Capture only the artwork, once for all lenses. Bound memory on large displays.
                double scale = Math.Min(1, 1400 / Math.Max(scene.ActualWidth, scene.ActualHeight));
                int w = (int)Math.Ceiling(scene.ActualWidth * scale);
                int h = (int)Math.Ceiling(scene.ActualHeight * scale);
                var snapshot = new RenderTargetBitmap(w, h, 96 * scale, 96 * scale, PixelFormats.Pbgra32);
                var frost = new DrawingVisual();
                using (var dc = frost.RenderOpen()) {
                    dc.DrawRectangle(new VisualBrush(scene), null, new Rect(scene.RenderSize));
                }
                frost.Effect = new BlurEffect { Radius = 9, RenderingBias = RenderingBias.Performance };
                snapshot.Render(frost);
                var pixels = new byte[w * h * 4];
                snapshot.CopyPixels(pixels, w * 4, 0);
                if (pixels[4 * (w * h / 2) + 3] == 0) return;
                foreach (Control surface in surfaces) {
                    if (surface.Visibility != Visibility.Visible || surface.ActualHeight < 2 || surface.ActualWidth < 2) continue;
                    var host = surface;
                    if (host is TextBox || host is Button)
                        host = surface.Template.FindName("Glass", surface) as Control;
                    if (host == null || host.Template == null) continue;
                    var lens = host.Template.FindName("PART_Lens", host) as Border;
                    var light = host.Template.FindName("PART_Glint", host) as Border;
                    if (lens == null || light == null || lens.ActualWidth < 2 || lens.ActualHeight < 2) continue;
                    if (!glints.ContainsKey(light)) {
                        var spot = new RadialGradientBrush(Color.FromArgb(150, 221, 249, 247), Color.FromArgb(0, 177, 210, 227)) {
                            MappingMode = BrushMappingMode.Absolute, RadiusX = 122, RadiusY = 82,
                            Center = new Point(-300, -300), GradientOrigin = new Point(-300, -300)
                        };
                        glints.Add(light, spot);
                        // A grazing edge reflection, not a white spotlight over the content.
                        light.BorderBrush = spot;
                    }
                    var origin = lens.TranslatePoint(new Point(), scene);
                    lens.Background = Refract(pixels, w, h, scale, origin, lens);
                }
            } catch (InvalidOperationException) { } catch (ArgumentException) { } catch (COMException) { }
            // A missing rendering surface leaves the XAML tint and rim in place.
        }

        private static ImageBrush Refract(byte[] source, int w, int h, double scale, Point origin, Border lens)
        {
            int width = (int)Math.Ceiling(lens.ActualWidth), height = (int)Math.Ceiling(lens.ActualHeight);
            double radius = Math.Min(lens.CornerRadius.TopLeft, Math.Min(width, height) / 2.0);
            double band = Math.Max(1, Math.Min(12, radius * 0.60));
            var output = new byte[width * height * 4];
            for (int y = 0; y < height; y++) {
                double v = y + 0.5;
                double dy = v - Math.Max(radius, Math.Min(height - radius, v));
                for (int x = 0; x < width; x++) {
                    // Normal of the rounded rim. Bend the three colour channels by slightly different amounts.
                    double u = x + 0.5;
                    double dx = u - Math.Max(radius, Math.Min(width - radius, u));
                    double len = Math.Sqrt(dx * dx + dy * dy);
                    double edge = Math.Max(0, 1 - (radius - len) / band);
                    double bend = edge * edge * band * 1.35 / Math.Max(1, len);
                    double sx = origin.X + u;
                    double sy = origin.Y + v;
                    int offset = (y * width + x) * 4;
                    double specular = Math.Pow(edge, 5) * (0.36 + 0.64 * Math.Abs((dx + dy) / Math.Max(1, len)));
                    double shine = 23 * specular;
                    for (int channel = 0; channel < 3; channel++) {
                        double shift = bend * (0.91 + channel * 0.09);
                        int px = Math.Max(0, Math.Min(w - 1, (int)((sx - dx * shift) * scale)));
                        int py = Math.Max(0, Math.Min(h - 1, (int)((sy - dy * shift) * scale)));
                        output[offset + channel] = (byte)Math.Min(255, source[(py * w + px) * 4 + channel] + shine);
                    }
                    output[offset + 3] = 255;
                }
            }
            var image = BitmapSource.Create(width, height, 96, 96, PixelFormats.Pbgra32, null, output, width * 4);
            var brush = new ImageBrush(image) { Stretch = Stretch.Fill };
            brush.Freeze();
            return brush;
        }
    }
}
