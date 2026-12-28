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

        public void RefreshAppearance()
        {
            if (!scene.IsLoaded) return; // Loaded takes the initial snapshot itself.
            // A changed theme must not keep the previous backdrop on any surface during the next frame.
            foreach (Control surface in surfaces) {
                var host = surface;
                if ((host is TextBox || host is Button) && surface.Template != null)
                    host = surface.Template.FindName("Glass", surface) as Control;
                if (host == null || host.Template == null) continue;
                var lens = host.Template.FindName("PART_Lens", host) as Border;
                if (lens != null) lens.Background = null;
            }
            if (scene.IsLoaded) QueueRefresh(null, null);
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
                        var spot = new RadialGradientBrush(Color.FromArgb(215, 237, 253, 250), Color.FromArgb(0, 187, 218, 255)) {
                            MappingMode = BrushMappingMode.Absolute, RadiusX = 122, RadiusY = 82,
                            Center = new Point(-300, -300), GradientOrigin = new Point(-300, -300)
                        };
                        spot.GradientStops.Insert(1, new GradientStop(Color.FromArgb(102, 117, 205, 248), 0.52));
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
            double band = Math.Max(1, Math.Min(16, radius * 0.68));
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
                    double shine = (radius >= 23 ? 52 : 37) * specular;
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

    // Appearance only. Apply() is also the deterministic, offline preview entry point.
    // Attach delays system/preference I/O to a real HWND and never touches the scheduler.
    public sealed class SenderTheme
    {
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        private static readonly Dictionary<string, string> LightPalette = new Dictionary<string, string> {
            { "102634", "102F4D" },
            { "191729", "102F4D" },
            { "88172652", "958FB8D4" },
            { "90235076", "95305276" },
            { "10D2E8FF", "1769B6FF" },
            { "153D73", "DFEFFA" },
            { "192D58", "E7F4FD" },
            { "19366E", "EBF8FF" },
            { "1B2F60", "E5F4FF" },
            { "1B315B", "DDECF8" },
            { "21FFFFFF", "29477BBB" },
            { "252D68", "E5DFFA" },
            { "270B142F", "2454789D" },
            { "27A4F1DC", "269EE9E0" },
            { "31E0F8FF", "AAFFFFFF" },
            { "389AB9E5", "4483ADDD" },
            { "3C8BA8FE", "4A6DA6EE" },
            { "433A7E9B", "72B4D9F5" },
            { "464A5DE5", "436F88E5" },
            { "477CADDF", "6B9AC5E9" },
            { "4C4898FA", "487DA6F3" },
            { "53CAEAFF", "87FFFFFF" },
            { "583F73E6", "6A9EBEFF" },
            { "597DAFFF", "6090B9F8" },
            { "5D54D5D5", "5F78D6D8" },
            { "5DADCEF4", "9487A8C4" },
            { "6489E7F5", "6490C9DE" },
            { "66A2BCED", "8AA9C9E2" },
            { "67C4E3FF", "B097C4E4" },
            { "6C95A3FF", "7BA5B4F1" },
            { "6DAAC8FF", "84B1D7F3" },
            { "739BC9", "7D9DC2" },
            { "752C639B", "92D0E9FF" },
            { "788FDC", "89B5F1" },
            { "86B5CEF7", "8C81A8CF" },
            { "94B7F2", "305F90" },
            { "963A93E9", "A98EBFFF" },
            { "986B71E8", "8FC2B1F9" },
            { "98F0FFFC", "A4F8FFFC" },
            { "9BCFF8", "375F9A" },
            { "A0FFE5", "176C5C" },
            { "A36DD9FF", "B8B1EFF8" },
            { "A8243A67", "C2F3FAFF" },
            { "AA8266F5", "A4CEB9F2" },
            { "AD233967", "B5DEEBF4" },
            { "AE2B487C", "9FE0F1FF" },
            { "B1263567", "B9F0F7FF" },
            { "B82B4B82", "BAE7F2FB" },
            { "B9213670", "C4F1F7FF" },
            { "B9FCEC", "376F87" },
            { "BCB8FCF9", "CEDBF8F7" },
            { "BCF0FAFF", "B56F9ACC" },
            { "BE9AFBE0", "B19BF2DC" },
            { "BFE3FF", "355F8D" },
            { "C5253978", "C9F7FBFF" },
            { "C5D8FF", "49668A" },
            { "D2E5FF", "315E89" },
            { "D41B3B74", "D2F0F8FF" },
            { "D4E0F8FF", "F0FFFFFF" },
            { "D5EAEE", "153E70" },
            { "D5EDFDFC", "CAFBFFFC" },
            { "D629477D", "E1F5FBFF" },
            { "DAE6FF", "294766" },
            { "DF4CDBD8", "CE7DDFDF" },
            { "A9D7F8FF", "92FFFFFF" },
            { "E1E9FC", "4D6986" },
            { "E3F0FF", "294B72" },
            { "EABF80", "90610A" },
            { "EAF1FF", "213F63" },
            { "EBF5FF", "2C4B70" },
            { "F0ECFF", "526EAB" },
            { "F0F5FF", "204768" },
            { "F4F8FF", "17365B" },
            { "F6FFFD", "173E67" },
            { "F7FAFF", "25456C" },
            { "F8FAFF", "183B64" },
            { "FAFCFF", "173C68" },
            { "FFADA9", "A31E33" },
            { "FFE0A9", "895607" },
            { "E5B6DCFC", "E5B1DCF0" },
            { "781B3B74", "88EDF8FF" },
            { "498CAEF0", "8D85ADC7" },
            { "96DCC1", "17694F" },
            { "E2BF80", "8B5817" },
            { "D2DCE7", "2C506D" },
            { "A5FFFFFF", "BFFFFFFF" },
            { "35FFFFFF", "90FFFFFF" },
            { "006FD8FF", "006FD8FF" },
            { "64ACF6F4", "7984C9E5" },
            { "92EEFFFD", "96FFFFFF" },
            { "CAF4FAFF", "CCFFFFFF" },
            { "C8C1D5FF", "C9D6E8FF" },
            { "CEA4DEFF", "CBADE2FB" },
            { "CBA6F9DE", "D0B7FAE7" },
        };

        private readonly Window window;
        private readonly LiquidGlass glass;
        private HwndSource source;
        private string mode = "System";
        private string preferencePath;
        private bool updating, closed;
        private bool? currentDark;

        private SenderTheme(Window window, LiquidGlass glass)
        {
            this.window = window;
            this.glass = glass;
            window.SourceInitialized += OnSourceInitialized;
            window.Closed += OnClosed;
        }

        public static void Attach(Window window, LiquidGlass glass) { new SenderTheme(window, glass); }

        public static string NormalizePreference(string value)
        {
            return value == "Light" || value == "Dark" ? value : "System";
        }

        public static bool ResolveDark(string choice, bool systemDark)
        {
            choice = NormalizePreference(choice);
            return choice == "Dark" || (choice == "System" && systemDark);
        }

        public static string LoadPreference(string path)
        {
            try { return NormalizePreference(System.IO.File.ReadAllText(path).Trim()); }
            catch (System.IO.IOException) { }
            catch (UnauthorizedAccessException) { }
            catch (ArgumentException) { }
            return "System";
        }

        public static void SavePreference(string path, string choice)
        {
            try {
                System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path));
                System.IO.File.WriteAllText(path, NormalizePreference(choice));
            } catch (System.IO.IOException) { }
              catch (UnauthorizedAccessException) { }
              catch (ArgumentException) { }
        }

        private static bool GetSystemDark()
        {
            try {
                using (var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                    @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")) {
                    return key != null && Object.Equals(key.GetValue("AppsUseLightTheme", 1), 0);
                }
            } catch (System.Security.SecurityException) { }
              catch (UnauthorizedAccessException) { }
              catch (System.IO.IOException) { }
            return false;
        }

        private static Color ColorValue(string hex) { return (Color)ColorConverter.ConvertFromString("#" + hex); }

        private static void UseBrush(ResourceDictionary resources, string key, string darkHex, bool dark)
        {
            string value = dark ? darkHex : LightPalette[darkHex];
            var brush = new SolidColorBrush(ColorValue(value));
            brush.Freeze();
            resources[key] = brush;
        }

        public static void Apply(Window window, bool dark)
        {
            var resources = window.Resources;
            foreach (var entry in LightPalette) {
                string value = dark ? entry.Key : entry.Value;
                string color = "Color_" + entry.Key;
                string brush = "Brush_" + entry.Key;
                if (resources.Contains(color)) resources[color] = ColorValue(value);
                if (resources.Contains(brush)) UseBrush(resources, brush, entry.Key, dark);
            }
            UseBrush(resources, "Secondary", "DAE6FF", dark);
            UseBrush(resources, "Lilac", "D2E5FF", dark);
            UseBrush(resources, "Mint", "A0FFE5", dark);
            UseBrush(resources, "StatusComplete", "96DCC1", dark);
            UseBrush(resources, "StatusStopped", "E2BF80", dark);
            UseBrush(resources, "StatusFinishDetail", "D2DCE7", dark);
        }

        private RadioButton Choice(string name) { return (RadioButton)window.FindName("Theme" + name); }

        private void OnSourceInitialized(object sender, EventArgs e)
        {
            preferencePath = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "CodexAutoSend", "ui-theme.txt");
            mode = LoadPreference(preferencePath);
            source = PresentationSource.FromVisual(window) as HwndSource;
            if (source != null) source.AddHook(ThemeMessage);
            updating = true;
            Choice(mode).IsChecked = true;
            updating = false;
            Choice("System").Checked += OnChoice;
            Choice("Light").Checked += OnChoice;
            Choice("Dark").Checked += OnChoice;
            RefreshChoice();
        }

        private void OnChoice(object sender, RoutedEventArgs e)
        {
            if (updating || closed) return;
            mode = NormalizePreference(((RadioButton)sender).Name.Substring(5));
            // Only an explicit local theme choice writes the dedicated preference.
            SavePreference(preferencePath, mode);
            RefreshChoice();
        }

        private IntPtr ThemeMessage(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (mode == "System" && (message == 0x001A || message == 0x031A)) {
                window.Dispatcher.BeginInvoke(DispatcherPriority.Normal, new Action(RefreshChoice));
            }
            return IntPtr.Zero;
        }

        private void RefreshChoice()
        {
            if (closed) return;
            bool dark = ResolveDark(mode, GetSystemDark());
            if (currentDark.HasValue && currentDark.Value == dark) return;
            currentDark = dark;
            Apply(window, dark);
            if (glass != null) glass.RefreshAppearance();
            if (source != null && !SystemParameters.HighContrast) {
                try {
                    int immersive = dark ? 1 : 0, caption = dark ? 0x63351B : 0xFDF4E7;
                    DwmSetWindowAttribute(source.Handle, 20, ref immersive, 4);
                    DwmSetWindowAttribute(source.Handle, 35, ref caption, 4);
                } catch (DllNotFoundException) { } catch (EntryPointNotFoundException) { }
            }
        }

        private void OnClosed(object sender, EventArgs e)
        {
            closed = true;
            if (source != null && !source.IsDisposed) source.RemoveHook(ThemeMessage);
            Choice("System").Checked -= OnChoice;
            Choice("Light").Checked -= OnChoice;
            Choice("Dark").Checked -= OnChoice;
            window.SourceInitialized -= OnSourceInitialized;
            window.Closed -= OnClosed;
            source = null;
        }
    }

}
