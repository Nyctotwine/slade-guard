using System;
using System.Windows;
using System.Windows.Controls;
using System.IO;
using System.Windows.Media;

namespace Guard
{
    public partial class OverviewTab : UserControl, ITab
    {
        public event EventHandler Changed;
        private JObj _ui;

        public OverviewTab()
        {
            InitializeComponent();

            BtnOverride.Click += delegate
            {
                int minutes;
                if (!int.TryParse(TxtMinutes.Text.Trim(), out minutes) || minutes < 1 || minutes > 1440)
                {
                    MessageBox.Show("分钟数必须在 1-1440 之间。", "临时放行", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
                var r = Api.Post("/api/override", "{\"minutes\":" + minutes + "}");
                if (!r.Ok) MessageBox.Show("引擎无响应。", "临时放行", MessageBoxButton.OK, MessageBoxImage.Warning);
            };

            BtnClearOverride.Click += delegate
            {
                Api.Post("/api/override", "{\"minutes\":0}");
            };

            BtnPickBackground.Click += delegate
            {
                var dlg = new Microsoft.Win32.OpenFileDialog();
                dlg.Title = "选择背景图片";
                dlg.Filter = "图片 (*.png;*.jpg;*.jpeg;*.bmp)|*.png;*.jpg;*.jpeg;*.bmp";
                if (dlg.ShowDialog() != true) return;
                if (_ui == null) return;
                _ui.Set("background", Paths.Store(dlg.FileName));
                Theme.Load(dlg.FileName);
                LblBackground.Text = Path.GetFileName(dlg.FileName);
                Raise();
            };

            BtnResetTheme.Click += delegate
            {
                if (_ui == null) return;
                _ui.Set("background", null);
                Theme.Reset();
                LblBackground.Text = "未设置背景图";
                Raise();
            };
        }

        private void Raise()
        {
            if (Changed != null) Changed(this, EventArgs.Empty);
        }

        public void Apply(JObj cfg)
        {
            _ui = cfg.Obj("ui");
            var bg = _ui.GetStr("background", null);
            LblBackground.Text = string.IsNullOrEmpty(bg) ? "未设置背景图" : Path.GetFileName(bg);
        }

        public void Collect(JObj cfg)
        {
        }

        public void UpdateStatus(JObj status)
        {
            var ent = Config.ModuleState(status, "entertainment");
            var shut = Config.ModuleState(status, "shutdown");

            bool engineOk = status != null && status.Has("enginePid");
            bool blocked = ent.GetBool("blocked", false);
            bool inWindow = status.GetBool("inWindow", false);
            string overrideUntil = status.GetStr("overrideUntil", null);
            bool nightIn = shut.GetBool("inWindow", false);

            SetPill(PillEngine, DotEngine, TxtEngine, engineOk ? "引擎运行中" : "引擎未运行",
                engineOk ? "#12A150" : "#DC2626", engineOk ? "normal" : "danger");

            if (blocked) SetPill(PillBlock, DotBlock, TxtBlock, "封锁生效中", "#CC5200", "active");
            else if (inWindow && !string.IsNullOrEmpty(overrideUntil)) SetPill(PillBlock, DotBlock, TxtBlock, "已临时放行", "#D97706", "warn");
            else SetPill(PillBlock, DotBlock, TxtBlock, "空闲", "#C4C9D2", "normal");

            if (nightIn) SetPill(PillNight, DotNight, TxtNight, "夜间关机窗口内", "#DC2626", "danger");
            else SetPill(PillNight, DotNight, TxtNight, "夜间窗口未开始", "#C4C9D2", "normal");

            LblBlocked.Text = blocked ? "拦截中" : (inWindow ? "时段内" : "空闲");
            LblGames.Text = ent.GetInt("gamesEnabled", 0).ToString();
            LblApps.Text = ent.GetInt("appsEnabled", 0).ToString();
            LblKills.Text = ent.GetInt("killsToday", 0).ToString();
            LblNext.Text = status.GetStr("nextSwitch", "—");
            if (string.IsNullOrEmpty(LblNext.Text)) LblNext.Text = "—";

            LblShutWindow.Text = nightIn ? "进行中" : "未开始";
            LblAlarm.Text = shut.GetStr("nextAlarm", "—");
            if (string.IsNullOrEmpty(LblAlarm.Text)) LblAlarm.Text = "—";
            LblAlarmTask.Text = TranslateTask(shut.GetStr("alarmTask", "unknown"));

            if (!string.IsNullOrEmpty(overrideUntil))
            {
                LblOverride.Text = "放行至 " + overrideUntil;
                BtnClearOverride.IsEnabled = true;
            }
            else
            {
                LblOverride.Text = "当前无放行";
                BtnClearOverride.IsEnabled = false;
            }
        }

                private static string TranslateTask(string state)
        {
            switch (state)
            {
                case "ready": return "已就绪";
                case "disabled": return "已关闭";
                case "client-exe-missing": return "客户端未生成";
                case "no-session": return "无登录会话";
                case "sound-missing": return "铃声文件缺失";
                case "error": return "创建失败";
                default: return "未知";
            }
        }

        private void SetPill(Border border, System.Windows.Shapes.Ellipse dot, TextBlock text,
                             string message, string color, string tone)
        {
            text.Text = message;
            dot.Fill = (Brush)new BrushConverter().ConvertFromString(color);
            switch (tone)
            {
                case "active":
                    border.Background = Brush("#FFF3E8");
                    border.BorderBrush = Brush("#F8D4B4");
                    text.Foreground = Brush("#9A3412");
                    break;
                case "danger":
                    border.Background = Brush("#FEF3F2");
                    border.BorderBrush = Brush("#FBD5D2");
                    text.Foreground = Brush("#B42318");
                    break;
                case "warn":
                    border.Background = Brush("#FFFAEB");
                    border.BorderBrush = Brush("#FDE7B0");
                    text.Foreground = Brush("#B54708");
                    break;
                default:
                    border.Background = Brush("#FFFFFF");
                    border.BorderBrush = Brush("#E4E6EA");
                    text.Foreground = Brush("#667085");
                    break;
            }
        }

        private static Brush Brush(string hex)
        {
            var b = (Brush)new BrushConverter().ConvertFromString(hex);
            b.Freeze();
            return b;
        }

        public void RefreshTheme()
        {
        }
    }
}
