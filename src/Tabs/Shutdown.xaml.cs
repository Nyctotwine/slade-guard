using System;
using System.Windows;
using System.Windows.Controls;

namespace Guard
{
    public partial class ShutdownTab : UserControl, ITab
    {
        public event EventHandler Changed;
        private JObj _mod;
        private bool _shutdownPending;

        public ShutdownTab()
        {
            InitializeComponent();

            SwEnabled.Click += delegate { Raise(); };
            SwAlarm.Click += delegate { Raise(); };
            SwShutdown.Click += delegate { Raise(); };
            TxtAlarmTime.TextChanged += delegate { Raise(); };
            TxtRingSeconds.TextChanged += delegate { Raise(); };
            TxtStart.TextChanged += delegate { Raise(); };
            TxtEnd.TextChanged += delegate { Raise(); };

            BtnSound.Click += delegate
            {
                var dlg = new Microsoft.Win32.OpenFileDialog();
                dlg.Title = "选择铃声";
                dlg.Filter = "音频 (*.wav;*.mp3;*.flac;*.m4a)|*.wav;*.mp3;*.flac;*.m4a";
                if (dlg.ShowDialog() != true) return;
                var info = new System.IO.FileInfo(dlg.FileName);
                if (info.Length > 20L * 1024 * 1024)
                {
                    MessageBox.Show("文件超过 20 MB，请换一个小一点的。", "铃声", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
                TxtSound.Text = Paths.Store(dlg.FileName);
                Raise();
            };

            BtnPreview.Click += delegate
            {
                var path = Paths.Resolve(TxtSound.Text.Trim());
                if (path.Length == 0 || !System.IO.File.Exists(path))
                {
                    MessageBox.Show("先选择一个铃声文件。", "试听", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }
                Player.Preview(path, 5);
            };

            BtnTestAlarm.Click += delegate
            {
                var r = Api.Post("/api/action", "{\"module\":\"shutdown\",\"name\":\"testAlarm\"}");
                if (!r.Ok)
                {
                    MessageBox.Show("引擎无响应。", "立即响铃", MessageBoxButton.OK, MessageBoxImage.Warning);
                }
            };

            BtnTestShutdown.Click += delegate
            {
                if (_shutdownPending)
                {
                    Api.Post("/api/action", "{\"module\":\"shutdown\",\"name\":\"cancelShutdown\"}");
                    _shutdownPending = false;
                    BtnTestShutdown.Content = "测试关机（60 秒）";
                    return;
                }
                var res = MessageBox.Show("60 秒后关机。\n再点一次此按钮可取消。\n\n继续？", "测试关机",
                    MessageBoxButton.YesNo, MessageBoxImage.Warning);
                if (res != MessageBoxResult.Yes) return;
                var r = Api.Post("/api/action", "{\"module\":\"shutdown\",\"name\":\"testShutdown\"}");
                if (r.Ok)
                {
                    _shutdownPending = true;
                    BtnTestShutdown.Content = "取消关机";
                }
            };
        }

        private void Raise()
        {
            if (Changed != null) Changed(this, EventArgs.Empty);
        }

        public void Apply(JObj cfg)
        {
            _mod = Config.ModuleNode(cfg, "shutdown");
            var alarm = _mod.Obj("alarm");
            var shutdown = _mod.Obj("shutdown");

            SwEnabled.IsChecked = _mod.GetBool("enabled", false);
            SwAlarm.IsChecked = alarm.GetBool("enabled", false);
            SwShutdown.IsChecked = shutdown.GetBool("enabled", false);
            TxtAlarmTime.Text = alarm.GetStr("time", "01:00");
            TxtRingSeconds.Text = alarm.GetInt("ringSeconds", 120).ToString();
            TxtSound.Text = alarm.GetStr("sound", "");
            TxtStart.Text = shutdown.GetStr("start", "01:15");
            TxtEnd.Text = shutdown.GetStr("end", "08:00");
        }

        public void Collect(JObj cfg)
        {
            var mod = Config.ModuleNode(cfg, "shutdown");
            var alarm = mod.Obj("alarm");
            var shutdown = mod.Obj("shutdown");

            mod.Set("enabled", SwEnabled.IsChecked == true);
            alarm.Set("enabled", SwAlarm.IsChecked == true);
            alarm.Set("time", TxtAlarmTime.Text.Trim());
            int ring;
            if (!int.TryParse(TxtRingSeconds.Text.Trim(), out ring)) ring = 120;
            alarm.Set("ringSeconds", ring);
            alarm.Set("sound", TxtSound.Text.Trim());
            shutdown.Set("enabled", SwShutdown.IsChecked == true);
            shutdown.Set("start", TxtStart.Text.Trim());
            shutdown.Set("end", TxtEnd.Text.Trim());
        }

        public void UpdateStatus(JObj status)
        {
            var shut = Config.ModuleState(status, "shutdown");
            LblNextAlarm.Text = shut.GetStr("nextAlarm", "—");
            if (string.IsNullOrEmpty(LblNextAlarm.Text)) LblNextAlarm.Text = "—";

            var task = shut.GetStr("alarmTask", "unknown");
            LblTask.Text = Translate(task);
            LblUser.Text = shut.GetStr("alarmUser", "—");
            if (string.IsNullOrEmpty(LblUser.Text)) LblUser.Text = "—";
        }

        private static string Translate(string state)
        {
            switch (state)
            {
                case "ready": return "已就绪";
                case "disabled": return "已关闭";
                case "client-exe-missing": return "客户端 exe 未生成";
                case "no-session": return "无登录会话";
                case "sound-missing": return "铃声文件缺失";
                case "error": return "创建失败";
                default: return "未知";
            }
        }
    }
}
