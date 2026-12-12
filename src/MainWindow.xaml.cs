using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace Guard
{
    public interface ITab
    {
        void Apply(JObj cfg);
        void Collect(JObj cfg);
        void UpdateStatus(JObj status);
        event EventHandler Changed;
    }

    public partial class MainWindow : Window
    {
        private JObj _cfg;
        private bool _dirty;
        private DispatcherTimer _timer;
        private OverviewTab _overview;
        private ShutdownTab _shutdown;
        private EntertainmentTab _entertainment;
        private List<ITab> _tabs = new List<ITab>();
        private bool _engineUp;
        private bool _applyingConfig;

                /// <summary>Only a SYSTEM engine can come from the scheduled task.</summary>
                        private TourOverlay _tour;

        public MainWindow() : this("") { }

        public MainWindow(string startTab)
        {
            InitializeComponent();

            TitleBar.MouseLeftButtonDown += delegate(object s, MouseButtonEventArgs e)
            {
                if (e.ClickCount == 2) { ToggleMaximize(); return; }
                if (WindowState != WindowState.Maximized) DragMove();
            };
            BtnMin.Click += delegate { WindowState = WindowState.Minimized; };
            BtnMax.Click += delegate { ToggleMaximize(); };
            BtnClose.Click += delegate { Close(); };
            StateChanged += delegate { UpdateMaxGlyph(); };
            BtnTour.Click += delegate { StartTour(); };
            BtnLog.Click += delegate
            {
                var path = System.IO.Path.Combine(Api.RootPath, "Guard.log");
                if (System.IO.File.Exists(path)) System.Diagnostics.Process.Start("notepad.exe", "\"" + path + "\"");
            };

            TabOverview.Checked += delegate { ShowTab("overview"); };
            TabShutdown.Checked += delegate { ShowTab("shutdown"); };
            TabEntertainment.Checked += delegate { ShowTab("entertainment"); };

            BtnSave.Click += delegate { SaveConfig(); };
            BtnReload.Click += delegate { ReloadConfig(); };

            Theme.Changed += delegate { ApplyTheme(false); };

            ContentRendered += delegate
            {
                LoadConfig();
                StartTimer();
                if (_cfg != null && !_cfg.Obj("ui").GetBool("tourDone", false))
                {
                    Dispatcher.BeginInvoke(new Action(StartTour), DispatcherPriority.ContextIdle);
                }
            };

            ShowTab("overview");

            if (startTab == "shutdown") TabShutdown.IsChecked = true;
            if (startTab == "entertainment") TabEntertainment.IsChecked = true;
        }

        /// <summary>Tabs are built on first use: only the visible one costs BAML parse at startup.</summary>
        private void ShowTab(string key)
        {
            Control target = null;
            switch (key)
            {
                case "overview":
                    if (_overview == null) { _overview = new OverviewTab(); Hook(_overview); }
                    target = _overview;
                    break;
                case "shutdown":
                    if (_shutdown == null) { _shutdown = new ShutdownTab(); Hook(_shutdown); }
                    target = _shutdown;
                    break;
                case "entertainment":
                    if (_entertainment == null) { _entertainment = new EntertainmentTab(); Hook(_entertainment); }
                    target = _entertainment;
                    break;
            }
            if (target == null) return;
            if (!Host.Children.Contains(target)) Host.Children.Add(target);

            foreach (UIElement child in Host.Children)
            {
                var c = child as Control;
                if (c != null) c.Visibility = c == target ? Visibility.Visible : Visibility.Collapsed;
            }
        }

        private void Hook(ITab tab)
        {
            _tabs.Add(tab);
            tab.Changed += delegate { SetDirty(true); };
            if (_cfg != null)
            {
                _applyingConfig = true;
                try { tab.Apply(_cfg); }
                finally { _applyingConfig = false; }
            }
        }

        private void StartTimer()
        {
            _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
            _timer.Tick += delegate { PollStatus(); };
            _timer.Start();
            PollStatus();
        }

        private void LoadConfig()
        {
            var r = Api.Get("/api/config");
            if (!r.Ok || r.Body == null)
            {
                _engineUp = false;
                SetEngine(false, "引擎未运行");
                BtnSave.IsEnabled = false;
                return;
            }
            _engineUp = true;
            BtnSave.IsEnabled = true;
            _cfg = r.Body;

            _applyingConfig = true;
            try { foreach (var t in _tabs) t.Apply(_cfg); }
            finally { _applyingConfig = false; }

            var ui = _cfg.Obj("ui");
            Theme.Load(Paths.Resolve(ui.GetStr("background", null)));
            ApplyTheme(true);
            SetDirty(false);
        }

        private void ReloadConfig()
        {
            if (_dirty)
            {
                var res = MessageBox.Show(this, "放弃未保存的更改并重新加载？", "重新加载",
                    MessageBoxButton.YesNo, MessageBoxImage.Question);
                if (res != MessageBoxResult.Yes) return;
            }
            LoadConfig();
        }

        private void SaveConfig()
        {
            if (_cfg == null) return;
            foreach (var t in _tabs) t.Collect(_cfg);

            var r = Api.Post("/api/config", _cfg.ToJson());
            if (r.Ok)
            {
                SetDirty(false);
                SaveError.Visibility = Visibility.Collapsed;
                LoadConfig();
                return;
            }

            var msg = "保存失败：";
            if (r.Body != null && r.Body.Has("errors"))
            {
                var list = new List<string>();
                foreach (var item in r.Body.Arr("errors"))
                {
                    var e = item as JObj;
                    if (e != null) list.Add(e.GetStr("field", "?") + " — " + e.GetStr("message", "invalid"));
                }
                if (list.Count > 0) msg = "无法保存：\n" + string.Join("\n", list.ToArray());
            }
            else if (!string.IsNullOrEmpty(r.Error))
            {
                msg = "引擎无响应：" + r.Error;
            }

            SaveError.Text = "保存失败";
            SaveError.Visibility = Visibility.Visible;
            MessageBox.Show(this, msg, "保存失败", MessageBoxButton.OK, MessageBoxImage.Warning);
        }

        private void PollStatus()
        {
            var r = Api.Get("/api/status");
            if (!r.Ok || r.Body == null)
            {
                _engineUp = false;
                SetEngine(false, "引擎未运行");
                return;
            }
            bool wasUp = _engineUp;
            _engineUp = true;
            SetEngine(true, "引擎 pid " + r.Body.GetInt("enginePid", 0));
            if (!wasUp && _cfg == null) LoadConfig();
            foreach (var t in _tabs)
            {
                try { t.UpdateStatus(r.Body); } catch { }
            }
        }

        private void SetEngine(bool up, string text)
        {
            EngineLabel.Text = text;
            EngineLabel.Foreground = up
                ? (Brush)new BrushConverter().ConvertFromString("#98A2B3")
                : (Brush)new BrushConverter().ConvertFromString("#B42318");
        }

        private void SetDirty(bool dirty)
        {
            if (dirty && _applyingConfig) return;
            _dirty = dirty;
            DirtyDot.Fill = dirty
                ? (Brush)new BrushConverter().ConvertFromString("#D97706")
                : (Brush)new BrushConverter().ConvertFromString("#C4C9D2");
            DirtyText.Text = dirty ? "有未保存的更改 · 保存后立即生效" : "没有未保存的更改";
            DirtyText.Foreground = dirty
                ? (Brush)new BrushConverter().ConvertFromString("#7A5800")
                : (Brush)new BrushConverter().ConvertFromString("#667085");
        }

        private void ApplyTheme(bool updateCards)
        {
            var accent = new SolidColorBrush(Theme.Accent);
            accent.Freeze();
            Application.Current.Resources["Accent"] = accent;

            if (Theme.Background != null)
            {
                var brush = new ImageBrush(Theme.Background)
                {
                    Stretch = Stretch.UniformToFill,
                    Opacity = 0.14,
                    AlignmentY = AlignmentY.Top
                };
                brush.Freeze();
                Shell.Background = brush;
            }
            else
            {
                Shell.Background = (Brush)new BrushConverter().ConvertFromString("#F5F6F8");
            }

            if (_overview != null) _overview.RefreshTheme();
        }

        private void StartTour()
        {
            if (_cfg == null) return;
            if (_tour == null) _tour = new TourOverlay(this, RootGrid);
            if (_tour.IsActive) return;
            _tour.Finished = OnTourFinished;

            var steps = new List<TourStep>();

            steps.Add(new TourStep
            {
                Title = "三个页签",
                Body = "总览看当前状态、临时放行和外观；自动关机管闹钟与关机窗口；访问控制管游戏、应用和网页。",
                Target = delegate { return (FrameworkElement)TabOverview; },
                Prepare = delegate { ShowTab("overview"); TabOverview.IsChecked = true; }
            });

            steps.Add(new TourStep
            {
                Title = "状态胶囊",
                Body = "第一枚看引擎是否在跑，第二枚看封锁是否生效，第三枚看夜间关机窗口是否进行中。",
                Target = delegate { return _overview == null ? null : _overview.FindName("PillEngine") as FrameworkElement; },
                Prepare = delegate { ShowTab("overview"); TabOverview.IsChecked = true; }
            });

            steps.Add(new TourStep
            {
                Title = "临时放行",
                Body = "需要破例时填分钟数点「放行」，到点自动恢复封锁，不用记着关。",
                Target = delegate { return _overview == null ? null : _overview.FindName("TxtMinutes") as FrameworkElement; },
                Prepare = delegate { ShowTab("overview"); TabOverview.IsChecked = true; }
            });

            steps.Add(new TourStep
            {
                Title = "自定义背景",
                Body = "选一张图，程序会自动缩放到长边 1920 并从图片边缘取主色作为强调色；「恢复默认主题」一键还原。",
                Target = delegate { return _overview == null ? null : _overview.FindName("BtnPickBackground") as FrameworkElement; },
                Prepare = delegate { ShowTab("overview"); TabOverview.IsChecked = true; }
            });

            steps.Add(new TourStep
            {
                Title = "访问控制：游戏库",
                Body = "点图标即加入封锁，右键可打开 exe 所在文件夹；「重新扫描」会重新读 Steam / WeGame / 指定目录。",
                Target = delegate { return FindInTab(_entertainment, "SelCount"); },
                Prepare = delegate { TabEntertainment.IsChecked = true; }
            });

            steps.Add(new TourStep
            {
                Title = "访问控制：应用管控",
                Body = "游戏之外的任何 exe 都能加进来，规则与游戏库一致；两者共用同一份封锁时段。",
                Target = delegate { return FindInTab(_entertainment, "AppCount"); },
                Prepare = delegate { TabEntertainment.IsChecked = true; }
            });

            steps.Add(new TourStep
            {
                Title = "自动关机",
                Body = "闹钟由独立计划任务在你的登录会话播放（引擎在 SYSTEM 会话放不出声音）；关机窗口内任何开机或唤醒都会立即关机。",
                Target = delegate { return (FrameworkElement)TabShutdown; },
                Prepare = delegate { TabShutdown.IsChecked = true; }
            });

            steps.Add(new TourStep
            {
                Title = "保存并生效",
                Body = "改动先留在界面上，点这里才写盘并热重载引擎。未保存时底部会亮黄点。",
                Target = delegate { return (FrameworkElement)BtnSave; },
                Prepare = delegate { ShowTab("overview"); TabOverview.IsChecked = true; }
            });

            _tour.Start(steps);
        }

        private static FrameworkElement FindInTab(Control tab, string name)
        {
            if (tab == null) return null;
            var found = tab.FindName(name);
            return found as FrameworkElement;
        }

        private void OnTourFinished()
        {
            if (_cfg == null) return;
            _cfg.Obj("ui").Set("tourDone", true);
            try { Api.Post("/api/config", _cfg.ToJson()); } catch { }
        }
        // --- install state: the task path must match the current program folder ---
                        /// <summary>
        /// Reads the registration file written by Install.ps1. Needed because a
        /// SYSTEM-owned task is not always readable from a standard-user process,
        /// which used to show "not installed" even right after installing.
        /// </summary>
                /// <summary>
        /// A standard user cannot read the task definition, but the task file
        /// raises "access denied" only when it exists - that is a reliable
        /// "registered" signal without needing elevation.
        /// </summary>
                                private void ToggleMaximize()
        {
            WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
        }

        private void UpdateMaxGlyph()
        {
            bool maxed = WindowState == WindowState.Maximized;
            MaxGlyphNormal.Visibility = maxed ? Visibility.Collapsed : Visibility.Visible;
            MaxGlyphMaxed.Visibility = maxed ? Visibility.Visible : Visibility.Collapsed;
        }

        // --- keep a borderless window inside the monitor work area when maximized ---
        private const int WM_GETMINMAXINFO = 0x0024;
        private const int MONITOR_DEFAULTTONEAREST = 2;

        [StructLayout(LayoutKind.Sequential)]
        private struct POINT { public int X; public int Y; }

        [StructLayout(LayoutKind.Sequential)]
        private struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        private struct MINMAXINFO
        {
            public POINT ptReserved;
            public POINT ptMaxSize;
            public POINT ptMaxPosition;
            public POINT ptMinTrackSize;
            public POINT ptMaxTrackSize;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MONITORINFO
        {
            public int cbSize;
            public RECT rcMonitor;
            public RECT rcWork;
            public int dwFlags;
        }

        [DllImport("user32.dll")]
        private static extern IntPtr MonitorFromWindow(IntPtr hwnd, int flags);

        [DllImport("user32.dll")]
        private static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO info);

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            var helper = new WindowInteropHelper(this);
            var source = HwndSource.FromHwnd(helper.Handle);
            if (source != null) source.AddHook(WndProc);
        }

        private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (msg == WM_GETMINMAXINFO)
            {
                var mmi = (MINMAXINFO)Marshal.PtrToStructure(lParam, typeof(MINMAXINFO));
                var monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
                if (monitor != IntPtr.Zero)
                {
                    var info = new MONITORINFO();
                    info.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
                    if (GetMonitorInfo(monitor, ref info))
                    {
                        mmi.ptMaxPosition.X = Math.Abs(info.rcWork.Left - info.rcMonitor.Left);
                        mmi.ptMaxPosition.Y = Math.Abs(info.rcWork.Top - info.rcMonitor.Top);
                        mmi.ptMaxSize.X = Math.Abs(info.rcWork.Right - info.rcWork.Left);
                        mmi.ptMaxSize.Y = Math.Abs(info.rcWork.Bottom - info.rcWork.Top);
                    }
                }
                Marshal.StructureToPtr(mmi, lParam, true);
                handled = true;
            }
            return IntPtr.Zero;
        }

        protected override void OnClosing(System.ComponentModel.CancelEventArgs e)
        {
            if (_dirty)
            {
                var res = MessageBox.Show(this, "有未保存的更改，确定关闭？", "关闭",
                    MessageBoxButton.YesNo, MessageBoxImage.Question);
                if (res != MessageBoxResult.Yes) e.Cancel = true;
            }
            base.OnClosing(e);
        }
    }
}
