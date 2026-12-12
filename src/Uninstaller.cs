using System;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace SladeGuardUninstall
{
    /// <summary>
    /// Standalone uninstaller: shipped as uninstall.exe next to the program and
    /// listed in Windows "Apps &amp; features". Runs Uninstall.ps1 -Purge elevated.
    /// </summary>
    public static class Program
    {
        [STAThread]
        public static void Main()
        {
            var root = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            var script = Path.Combine(root, "Uninstall.ps1");

            var app = new Application();
            app.Run(BuildWindow(root, script));
        }

        private static Window BuildWindow(string root, string script)
        {
            var win = new Window
            {
                Title = "卸载 Slade Guard",
                Width = 480,
                Height = 330,
                ResizeMode = ResizeMode.NoResize,
                WindowStartupLocation = WindowStartupLocation.CenterScreen,
                Background = Brushes.White,
                FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI"),
                FontSize = 12.5,
                WindowStyle = WindowStyle.SingleBorderWindow
            };

            var stack = new StackPanel { Margin = new Thickness(22) };

            stack.Children.Add(new TextBlock
            {
                Text = "卸载 Slade Guard",
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = Hex("#0F172A"),
                Margin = new Thickness(0, 0, 0, 10)
            });

            stack.Children.Add(new TextBlock
            {
                Text = "将停止自启并删除计划任务、闹钟任务、桌面快捷方式，" +
                       "还原 hosts 封锁段、删除 IFEO 拦截项、恢复浏览器 DoH 策略，" +
                       "然后删除日志、缓存、配置以及整个程序目录。\n\n此操作不可撤销。",
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 19,
                Foreground = Hex("#667085")
            });

            stack.Children.Add(new TextBlock
            {
                Text = "安装位置：" + root,
                FontSize = 11,
                Foreground = Hex("#98A2B3"),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 10, 0, 0)
            });

            var buttons = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(0, 18, 0, 0)
            };

            var cancel = FlatButton("取消", "#FFFFFF", "#374151", "#DFE3E8");
            cancel.Click += delegate { win.Close(); };
            buttons.Children.Add(cancel);

            var go = FlatButton("卸载", "#B42318", "#FFFFFF", "#B42318");
            go.Margin = new Thickness(8, 0, 0, 0);
            go.Click += delegate
            {
                if (!File.Exists(script))
                {
                    MessageBox.Show(win, "找不到 Uninstall.ps1，程序文件不完整。", "卸载 Slade Guard",
                        MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
                try
                {
                    Process.Start(new ProcessStartInfo
                    {
                        FileName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "WindowsPowerShell\\v1.0\\powershell.exe"),
                        Arguments = "-NoProfile -ExecutionPolicy Bypass -File \"" + script + "\" -NoPause -Purge",
                        WorkingDirectory = root,
                        UseShellExecute = true,
                        Verb = "runas"
                    });
                    win.Close();
                }
                catch
                {
                    MessageBox.Show(win, "卸载需要管理员权限。", "卸载 Slade Guard",
                        MessageBoxButton.OK, MessageBoxImage.Warning);
                }
            };
            buttons.Children.Add(go);

            stack.Children.Add(buttons);
            win.Content = stack;
            return win;
        }

        private static Button FlatButton(string text, string background, string foreground, string border)
        {
            var button = new Button
            {
                Content = text,
                Height = 30,
                MinWidth = 88,
                Padding = new Thickness(14, 0, 14, 0),
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = Hex(foreground),
                Background = Hex(background),
                BorderBrush = Hex(border),
                BorderThickness = new Thickness(1),
                Cursor = System.Windows.Input.Cursors.Hand
            };

            var template = new ControlTemplate(typeof(Button));
            var borderElement = new FrameworkElementFactory(typeof(System.Windows.Controls.Border));
            borderElement.SetValue(System.Windows.Controls.Border.CornerRadiusProperty, new CornerRadius(6));
            borderElement.SetValue(System.Windows.Controls.Border.BackgroundProperty,
                new TemplateBindingExtension(Control.BackgroundProperty));
            borderElement.SetValue(System.Windows.Controls.Border.BorderBrushProperty,
                new TemplateBindingExtension(Control.BorderBrushProperty));
            borderElement.SetValue(System.Windows.Controls.Border.BorderThicknessProperty,
                new TemplateBindingExtension(Control.BorderThicknessProperty));

            var presenter = new FrameworkElementFactory(typeof(ContentPresenter));
            presenter.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            presenter.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
            borderElement.AppendChild(presenter);
            template.VisualTree = borderElement;

            var hover = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
            hover.Setters.Add(new Setter(UIElement.OpacityProperty, 0.85));
            template.Triggers.Add(hover);
            button.Template = template;
            return button;
        }

        private static Brush Hex(string hex)
        {
            var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
            brush.Freeze();
            return brush;
        }
    }
}
