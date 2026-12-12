using System;
using System.Collections.Generic;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Guard
{
    public partial class EntertainmentTab : UserControl, ITab
    {
        public event EventHandler Changed;

        private static readonly string[] DayNames = { "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday" };

        private sealed class GameItem
        {
            public string Id = "";
            public string Name = "";
            public string Dir = "";
            public string Exe = "";
            public string Icon = "";
            public bool Enabled;
        }

        private JObj _cfg;
        private JObj _mod;
        private readonly List<GameItem> _games = new List<GameItem>();
        private readonly List<GameItem> _apps = new List<GameItem>();
        private readonly List<string> _domains = new List<string>();
        private ToggleButtonRefs _chips;
        private bool _loading;

        private sealed class ToggleButtonRefs
        {
            public ToggleButton[] Items;
        }

        public EntertainmentTab()
        {
            InitializeComponent();

            _chips = new ToggleButtonRefs
            {
                Items = new[] { Chip0, Chip1, Chip2, Chip3, Chip4, Chip5, Chip6 }
            };

            foreach (var chip in _chips.Items)
            {
                chip.Click += delegate { if (!_loading) { Raise(); UpdateHint(); } };
            }

            ModeDaily.Click += delegate
            {
                if (_loading) return;
                ModeDaily.IsChecked = true;
                ModeCont.IsChecked = false;
                Raise();
                UpdateHint();
            };
            ModeCont.Click += delegate
            {
                if (_loading) return;
                ModeCont.IsChecked = true;
                ModeDaily.IsChecked = false;
                Raise();
                UpdateHint();
            };

            TStart.TextChanged += delegate { if (!_loading) { Raise(); UpdateHint(); } };
            TEnd.TextChanged += delegate { if (!_loading) { Raise(); UpdateHint(); } };
            SwEnabled.Click += delegate { if (!_loading) Raise(); };
            SwAnti.Click += delegate { if (!_loading) Raise(); };
            SwLaunch.Click += delegate { if (!_loading) Raise(); };
            ProcNames.TextChanged += delegate { if (!_loading) Raise(); };
            Excludes.TextChanged += delegate { if (!_loading) Raise(); };

            SearchBox.TextChanged += delegate
            {
                SearchHint.Visibility = SearchBox.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
                RenderTiles();
            };
            SearchHint.Visibility = Visibility.Visible;
            SearchHint.IsHitTestVisible = false;

            BtnAddDomain.Click += delegate { AddDomain(); };
            NewDomain.KeyDown += delegate(object s, System.Windows.Input.KeyEventArgs e)
            {
                if (e.Key == System.Windows.Input.Key.Return) { AddDomain(); e.Handled = true; }
            };

            BtnScan.Click += delegate { LoadCatalog(true); };

            BtnSelectAll.Click += delegate { SelectVisible(true); };
            BtnSelectNone.Click += delegate { SelectVisible(false); };

            BtnAppAll.Click += delegate { SelectApps(true); };
            BtnAppNone.Click += delegate { SelectApps(false); };
            AppSearch.TextChanged += delegate
            {
                AppSearchHint.Visibility = AppSearch.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
                RenderApps();
            };

            BtnAddApp.Click += delegate
            {
                var dlg = new Microsoft.Win32.OpenFileDialog();
                dlg.Title = "选择要管控的应用";
                dlg.Filter = "可执行文件 (*.exe)|*.exe";
                if (dlg.ShowDialog() != true) return;

                var r = Api.Get("/api/exeinfo?path=" + Uri.EscapeDataString(dlg.FileName));
                if (!r.Ok || r.Body == null || !r.Body.GetBool("ok", false))
                {
                    MessageBox.Show("读取该程序失败（路径无效或没有权限）。", "添加应用",
                        MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
                var info = r.Body.Obj("item");
                var dir = info.GetStr("dir", "");
                var exe = info.GetStr("exe", "");

                GameItem existing = null;
                foreach (var a in _apps)
                {
                    if (string.Equals(a.Dir, dir, StringComparison.OrdinalIgnoreCase) &&
                        string.Equals(a.Exe, exe, StringComparison.OrdinalIgnoreCase)) { existing = a; break; }
                }
                if (existing != null)
                {
                    existing.Enabled = true;
                }
                else
                {
                    _apps.Add(new GameItem
                    {
                        Id = "app:" + dir.ToLowerInvariant(),
                        Name = info.GetStr("name", ""),
                        Dir = dir,
                        Exe = exe,
                        Icon = info.GetStr("icon", ""),
                        Enabled = true
                    });
                }
                RenderApps();
                Raise();
            };

            BtnAddExe.Click += delegate
            {
                var dlg = new Microsoft.Win32.OpenFileDialog();
                dlg.Title = "选择游戏主程序";
                dlg.Filter = "可执行文件 (*.exe)|*.exe";
                if (dlg.ShowDialog() != true) return;

                var dir = Path.GetDirectoryName(dlg.FileName);
                var name = Path.GetFileNameWithoutExtension(dlg.FileName);
                GameItem existing = null;
                foreach (var g in _games)
                {
                    if (string.Equals(g.Dir, dir, StringComparison.OrdinalIgnoreCase)) { existing = g; break; }
                }
                if (existing != null)
                {
                    existing.Enabled = true;
                }
                else
                {
                    _games.Add(new GameItem
                    {
                        Id = "dir:" + dir.ToLowerInvariant(),
                        Name = name,
                        Dir = dir,
                        Exe = Path.GetFileName(dlg.FileName),
                        Icon = "",
                        Enabled = true
                    });
                }
                RenderTiles();
                Raise();
            };
        }

        private void Raise()
        {
            if (Changed != null) Changed(this, EventArgs.Empty);
        }

        /// <summary>Select/unselect every game that matches the current search filter.</summary>
        private void SelectVisible(bool on)
        {
            var filter = SearchBox.Text.Trim();
            int changed = 0;
            foreach (var g in _games)
            {
                if (filter.Length > 0 && g.Name.IndexOf(filter, StringComparison.OrdinalIgnoreCase) < 0) continue;
                if (g.Enabled != on) { g.Enabled = on; changed++; }
            }
            RenderTiles();
            if (changed > 0) Raise();
        }

        private static void OpenGameFolder(GameItem game)
        {
            try
            {
                var exe = string.IsNullOrEmpty(game.Exe) ? "" : Path.Combine(game.Dir, game.Exe);
                if (exe.Length > 0 && File.Exists(exe))
                {
                    System.Diagnostics.Process.Start("explorer.exe", "/select,\"" + exe + "\"");
                }
                else if (Directory.Exists(game.Dir))
                {
                    System.Diagnostics.Process.Start("explorer.exe", "\"" + game.Dir + "\"");
                }
            }
            catch { }
        }

        private void UpdateHint()
        {
            var mode = ModeCont.IsChecked == true ? "连续" : "每日";
            TimeHint.Text = string.Format("{0}生效 · {1} → {2}", mode, TStart.Text, TEnd.Text);
        }

        public void Apply(JObj cfg)
        {
            _loading = true;
            _cfg = cfg;
            _mod = Config.ModuleNode(cfg, "entertainment");

            var schedule = cfg.Obj("schedule");
            var days = new List<string>();
            foreach (var d in schedule.Arr("days")) days.Add(Convert.ToString(d));

            for (int i = 0; i < DayNames.Length; i++)
            {
                _chips.Items[i].IsChecked = days.Contains(DayNames[i]);
            }
            bool continuous = schedule.GetStr("mode", "daily") == "continuous";
            ModeCont.IsChecked = continuous;
            ModeDaily.IsChecked = !continuous;

            TStart.Text = schedule.GetStr("start", "07:00");
            TEnd.Text = schedule.GetStr("end", "23:00");

            SwEnabled.IsChecked = _mod.GetBool("enabled", false);
            SwAnti.IsChecked = _mod.GetBool("antiLaunch", true);
            SwLaunch.IsChecked = _mod.GetBool("killLaunchers", false);

            var names = new List<string>();
            foreach (var n in _mod.Arr("processNames")) names.Add(Convert.ToString(n));
            ProcNames.Text = string.Join(", ", names.ToArray());

            var excludes = new List<string>();
            foreach (var n in _mod.Arr("exclude")) excludes.Add(Convert.ToString(n));
            Excludes.Text = string.Join(", ", excludes.ToArray());

            _domains.Clear();
            foreach (var d in _mod.Obj("web").Arr("domains")) _domains.Add(Convert.ToString(d));
            RenderDomains();

            _apps.Clear();
            foreach (var a in _mod.ObjList("apps"))
            {
                _apps.Add(new GameItem
                {
                    Id = a.GetStr("id", ""),
                    Name = a.GetStr("name", ""),
                    Dir = a.GetStr("dir", ""),
                    Exe = a.GetStr("exe", ""),
                    Icon = a.GetStr("icon", ""),
                    Enabled = a.GetBool("enabled", false)
                });
            }
            RenderApps();

            UpdateHint();
            _loading = false;
            LoadCatalog(false);
            Dispatcher.BeginInvoke(new Action(delegate { TabScroll.ScrollToTop(); }));
        }

        public void Collect(JObj cfg)
        {
            var schedule = cfg.Obj("schedule");
            var days = new List<object>();
            for (int i = 0; i < DayNames.Length; i++)
            {
                if (_chips.Items[i].IsChecked == true) days.Add(DayNames[i]);
            }
            schedule.Set("days", days);
            schedule.Set("mode", ModeCont.IsChecked == true ? "continuous" : "daily");
            schedule.Set("start", TStart.Text.Trim());
            schedule.Set("end", TEnd.Text.Trim());

            var mod = Config.ModuleNode(cfg, "entertainment");
            mod.Set("enabled", SwEnabled.IsChecked == true);
            mod.Set("antiLaunch", SwAnti.IsChecked == true);
            mod.Set("killLaunchers", SwLaunch.IsChecked == true);
            mod.Set("processNames", SplitList(ProcNames.Text));
            mod.Set("exclude", SplitList(Excludes.Text));

            var web = mod.Obj("web");
            var domains = new List<object>();
            foreach (var d in _domains) domains.Add(d);
            web.Set("domains", domains);

            var games = new List<object>();
            foreach (var g in _games)
            {
                if (!g.Enabled) continue;
                var d = new Dictionary<string, object>();
                d["id"] = g.Id;
                d["name"] = g.Name;
                d["dir"] = g.Dir;
                d["exe"] = g.Exe;
                d["enabled"] = true;
                games.Add(d);
            }
            mod.Set("games", games);

            var apps = new List<object>();
            foreach (var a in _apps)
            {
                var d = new Dictionary<string, object>();
                d["id"] = a.Id;
                d["name"] = a.Name;
                d["dir"] = a.Dir;
                d["exe"] = a.Exe;
                d["icon"] = a.Icon;
                d["enabled"] = a.Enabled;
                apps.Add(d);
            }
            mod.Set("apps", apps);
        }

        private static List<object> SplitList(string text)
        {
            var list = new List<object>();
            foreach (var part in text.Split(','))
            {
                var v = part.Trim();
                if (v.Length > 0) list.Add(v);
            }
            return list;
        }

        private void AddDomain()
        {
            var v = NewDomain.Text.Trim();
            if (v.Length == 0) return;
            if (_domains.Contains(v)) { NewDomain.Text = ""; return; }
            _domains.Add(v);
            NewDomain.Text = "";
            RenderDomains();
            Raise();
        }

        private void RenderDomains()
        {
            DomainList.Children.Clear();
            foreach (var d in _domains)
            {
                var row = new Border
                {
                    BorderBrush = Brush("#F2F4F7"),
                    BorderThickness = new Thickness(0, 0, 0, 1),
                    Padding = new Thickness(0, 4, 0, 4)
                };
                var grid = new Grid();
                var text = new TextBlock
                {
                    Text = d,
                    FontSize = 12,
                    Foreground = Brush("#344054"),
                    VerticalAlignment = VerticalAlignment.Center
                };
                grid.Children.Add(text);

                var del = new Button
                {
                    Content = "×",
                    Style = (Style)Application.Current.Resources["RowDelete"],
                    HorizontalAlignment = HorizontalAlignment.Right,
                    Tag = d
                };
                del.Click += delegate(object s, RoutedEventArgs e)
                {
                    var tag = (string)((Button)s).Tag;
                    _domains.Remove(tag);
                    RenderDomains();
                    Raise();
                };
                grid.Children.Add(del);

                row.Child = grid;
                DomainList.Children.Add(row);
            }
        }

        private void LoadCatalog(bool refresh)
        {
            var path = refresh ? "/api/catalog?refresh=1" : "/api/catalog";
            var r = Api.Get(path);
            if (!r.Ok || r.Body == null) return;

            var enabledDirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (_mod != null)
            {
                foreach (var g in _mod.ObjList("games"))
                {
                    if (g.GetBool("enabled", false)) enabledDirs.Add(g.GetStr("dir", ""));
                }
            }

            _games.Clear();
            foreach (var item in r.Body.ObjList("items"))
            {
                var g = new GameItem
                {
                    Id = item.GetStr("id", ""),
                    Name = item.GetStr("name", ""),
                    Dir = item.GetStr("dir", ""),
                    Exe = item.GetStr("exe", ""),
                    Icon = item.GetStr("icon", ""),
                    Enabled = enabledDirs.Contains(item.GetStr("dir", ""))
                };
                _games.Add(g);
            }
            RenderTiles();
        }

        private void RenderTiles()
        {
            Tiles.Children.Clear();
            var filter = SearchBox.Text.Trim();
            int selected = 0;

            foreach (var g in _games)
            {
                if (g.Enabled) selected++;
                if (filter.Length > 0 && g.Name.IndexOf(filter, StringComparison.OrdinalIgnoreCase) < 0) continue;
                Tiles.Children.Add(BuildTile(g));
            }
            SelCount.Text = "已选 " + selected + " 个";
        }

        private void UpdateSelectionText()
        {
            int selected = 0;
            foreach (var g in _games) if (g.Enabled) selected++;
            SelCount.Text = "已选 " + selected + " 个";

            int apps = 0;
            foreach (var a in _apps) if (a.Enabled) apps++;
            AppCount.Text = "已选 " + apps + " 个";
        }

        private void RenderApps()
        {
            AppTiles.Children.Clear();
            var filter = AppSearch.Text.Trim();
            foreach (var a in _apps)
            {
                if (filter.Length > 0 && a.Name.IndexOf(filter, StringComparison.OrdinalIgnoreCase) < 0) continue;
                AppTiles.Children.Add(BuildTile(a));
            }
            AppEmpty.Visibility = AppTiles.Children.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            UpdateSelectionText();
        }

        private void SelectApps(bool on)
        {
            var filter = AppSearch.Text.Trim();
            int changed = 0;
            foreach (var a in _apps)
            {
                if (filter.Length > 0 && a.Name.IndexOf(filter, StringComparison.OrdinalIgnoreCase) < 0) continue;
                if (a.Enabled != on) { a.Enabled = on; changed++; }
            }
            RenderApps();
            if (changed > 0) Raise();
        }

        private Border BuildTile(GameItem game)
        {
            var tile = new Border
            {
                Width = 116,
                Height = 108,
                Margin = new Thickness(0, 0, 8, 8),
                CornerRadius = new CornerRadius(10),
                Background = Brush("#FFFFFF"),
                BorderThickness = new Thickness(1),
                BorderBrush = Brush("#E6E8EC"),
                Cursor = System.Windows.Input.Cursors.Hand
            };

            var grid = new Grid();
            var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };

            var img = new Image
            {
                Width = 32,
                Height = 32,
                Margin = new Thickness(0, 0, 0, 8),
                HorizontalAlignment = HorizontalAlignment.Center
            };
            var bmp = LoadIcon(game.Icon);
            if (bmp != null) img.Source = bmp;
            stack.Children.Add(img);

            var name = new TextBlock
            {
                Text = game.Name,
                FontSize = 11,
                TextWrapping = TextWrapping.Wrap,
                TextAlignment = TextAlignment.Center,
                MaxWidth = 100,
                MaxHeight = 30,
                LineHeight = 14,
                LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
                Foreground = Brush("#344054"),
                HorizontalAlignment = HorizontalAlignment.Center
            };
            stack.Children.Add(name);

            var badge = new Border
            {
                Width = 14,
                Height = 14,
                CornerRadius = new CornerRadius(7),
                Background = AccentBrush(),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 6, 6, 0),
                Visibility = Visibility.Collapsed
            };
            badge.Child = new TextBlock
            {
                Text = "✓",
                FontSize = 9,
                Foreground = Brush("#FFFFFF"),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };

            grid.Children.Add(stack);
            grid.Children.Add(badge);
            tile.Child = grid;

            var refs = new TileRefs { Border = tile, Badge = badge, Game = game };
            ApplyTileLook(refs);

            tile.ToolTip = string.IsNullOrEmpty(game.Exe)
                ? game.Dir
                : Path.Combine(game.Dir, game.Exe);

            var menu = new ContextMenu();
            var openItem = new MenuItem { Header = "打开 exe 所在文件夹" };
            openItem.Click += delegate { OpenGameFolder(game); };
            var toggleItem = new MenuItem { Header = game.Enabled ? "从封锁中移除" : "加入封锁" };
            toggleItem.Click += delegate
            {
                game.Enabled = !game.Enabled;
                ApplyTileLook(refs);
                UpdateSelectionText();
                Raise();
            };
            menu.Items.Add(openItem);
            menu.Items.Add(toggleItem);
            tile.ContextMenu = menu;

            tile.MouseLeftButtonUp += delegate
            {
                game.Enabled = !game.Enabled;
                ApplyTileLook(refs);
                UpdateSelectionText();
                Raise();
            };
            tile.MouseEnter += delegate
            {
                if (!game.Enabled) tile.BorderBrush = Brush("#C9D3E4");
            };
            tile.MouseLeave += delegate
            {
                if (!game.Enabled) tile.BorderBrush = Brush("#E6E8EC");
            };

            return tile;
        }

        private sealed class TileRefs
        {
            public Border Border;
            public Border Badge;
            public GameItem Game;
        }

        private void ApplyTileLook(TileRefs refs)
        {
            bool on = refs.Game.Enabled;
            refs.Border.BorderThickness = new Thickness(on ? 1.5 : 1);
            refs.Border.BorderBrush = on ? AccentBrush() : Brush("#E6E8EC");
            refs.Border.Background = Brush(on ? "#F4F8FF" : "#FFFFFF");
            refs.Badge.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        }

        private static BitmapImage LoadIcon(string key)
        {
            if (string.IsNullOrEmpty(key)) return null;
            var bytes = Api.GetBytes("/api/icon?k=" + key);
            if (bytes == null || bytes.Length == 0) return null;
            try
            {
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.StreamSource = new MemoryStream(bytes);
                bmp.EndInit();
                bmp.Freeze();
                return bmp;
            }
            catch { return null; }
        }

        private static Brush AccentBrush()
        {
            var b = new SolidColorBrush(Theme.Accent);
            b.Freeze();
            return b;
        }

        private static Brush Brush(string hex)
        {
            var b = (Brush)new BrushConverter().ConvertFromString(hex);
            b.Freeze();
            return b;
        }

        public void UpdateStatus(JObj status)
        {
        }
    }
}
