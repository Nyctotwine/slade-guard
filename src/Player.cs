using System;
using System.IO;
using System.Media;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;

namespace Guard
{
    /// <summary>
    /// Plays the alarm sound. Runs in the interactive user session: the engine is
    /// session 0 and cannot produce audio, so the daily scheduled task calls
    /// "<this exe> --play <file> --seconds N" instead.
    /// </summary>
    public static class Player
    {
        public static void PlayFile(string path, int seconds)
        {            if (seconds < 1) seconds = 1;
            if (seconds > 3600) seconds = 3600;

            if (!File.Exists(path))
            {
                try { SystemSounds.Exclamation.Play(); } catch { }
                Application.Current.Shutdown(2);
                return;
            }

            var ext = Path.GetExtension(path).ToLowerInvariant();
            if (ext == ".wav")
            {
                try
                {
                    var sp = new SoundPlayer(path);
                    sp.Load();
                    sp.PlayLooping();
                    var t0 = new DispatcherTimer { Interval = TimeSpan.FromSeconds(seconds) };
                    t0.Tick += (s, e) =>
                    {
                        t0.Stop();
                        try { sp.Stop(); } catch { }
                        Application.Current.Shutdown(0);
                    };
                    t0.Start();
                    return;
                }
                catch { }
            }

            try
            {
                var player = new MediaPlayer();
                player.Volume = 1.0;
                player.Open(new Uri(path, UriKind.Absolute));
                player.Play();

                var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(seconds) };
                timer.Tick += (s, e) =>
                {
                    timer.Stop();
                    try { player.Stop(); } catch { }
                    try { player.Close(); } catch { }
                    Application.Current.Shutdown(0);
                };
                timer.Start();
            }
            catch
            {
                Application.Current.Shutdown(3);
            }
        }

        /// <summary>Plays a short preview inside the running client (no shutdown).</summary>
        public static void Preview(string path, int seconds)
        {
            if (!File.Exists(path)) return;
            if (seconds < 1) seconds = 1;

            var ext = Path.GetExtension(path).ToLowerInvariant();
            if (ext == ".wav")
            {
                try
                {
                    var sp = new SoundPlayer(path);
                    sp.Load();
                    sp.Play();
                    var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(seconds) };
                    t.Tick += (s, e) => { t.Stop(); try { sp.Stop(); } catch { } };
                    t.Start();
                    return;
                }
                catch { }
            }

            try
            {
                var player = new MediaPlayer();
                player.Volume = 1.0;
                player.Open(new Uri(path, UriKind.Absolute));
                player.Play();
                var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(seconds) };
                timer.Tick += (s, e) =>
                {
                    timer.Stop();
                    try { player.Stop(); } catch { }
                    try { player.Close(); } catch { }
                };
                timer.Start();
            }
            catch { }
        }
    }
}
