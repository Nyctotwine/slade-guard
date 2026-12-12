using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows;

namespace Guard
{
    public partial class App : Application
    {
        private static Mutex _mutex;

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hWnd);

        /// <summary>Second launch: surface the window that is already open instead of doing nothing.</summary>
        private static void BringExistingToFront()
        {
            try
            {
                foreach (var p in System.Diagnostics.Process.GetProcessesByName("slade-guard"))
                {
                    if (p.MainWindowHandle == IntPtr.Zero) continue;
                    ShowWindow(p.MainWindowHandle, 9);
                    SetForegroundWindow(p.MainWindowHandle);
                    return;
                }
            }
            catch { }
        }

        protected override void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);

            var root = AppDomain.CurrentDomain.BaseDirectory;
            Api.RootPath = root;

            var startTab = string.Empty;
            var playFile = string.Empty;
            var playSeconds = 120;
            for (int i = 0; i < e.Args.Length; i++)
            {
                if (e.Args[i] == "--play" && i + 1 < e.Args.Length) playFile = e.Args[i + 1];
                if (e.Args[i] == "--tab" && i + 1 < e.Args.Length) startTab = e.Args[i + 1];
                if (e.Args[i] == "--seconds" && i + 1 < e.Args.Length)
                {
                    int.TryParse(e.Args[i + 1], out playSeconds);
                }
            }

            int port = 8765;
            try
            {
                var cfgFile = Path.Combine(root, "config.json");
                if (File.Exists(cfgFile))
                {
                    var cfg = JObj.Parse(File.ReadAllText(cfgFile));
                    var server = cfg.Obj("server");
                    port = server.GetInt("port", 8765);
                }
            }
            catch { }
            Api.Init(port);

            if (!string.IsNullOrEmpty(playFile))
            {
                Player.PlayFile(playFile, playSeconds);
                return;
            }

            bool mine;
            _mutex = new Mutex(true, "Global\\GuardClient", out mine);
            if (!mine)
            {
                BringExistingToFront();
                Shutdown(0);
                return;
            }

            var window = new MainWindow(startTab);
            MainWindow = window;
            window.Show();
        }
    }
}
