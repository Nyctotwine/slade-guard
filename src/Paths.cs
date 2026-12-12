using System;
using System.IO;

namespace Guard
{
    /// <summary>
    /// Everything the config stores for assets is relative to the program folder
    /// when the file lives inside it, so renaming or moving the extracted folder
    /// never breaks the background image or the ringtone.
    /// </summary>
    public static class Paths
    {
        public static readonly string Root = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');

        public static string Resolve(string stored)
        {
            if (string.IsNullOrWhiteSpace(stored)) return "";
            var p = stored.Replace('/', '\\');
            if (p.StartsWith(".\\")) p = p.Substring(2);
            try
            {
                if (Path.IsPathRooted(p)) return p;
            }
            catch { }
            return Path.Combine(Root, p);
        }

        public static string Store(string full)
        {
            if (string.IsNullOrWhiteSpace(full)) return "";
            var root = Root.TrimEnd('\\') + "\\";
            if (full.StartsWith(root, StringComparison.OrdinalIgnoreCase)) return full.Substring(root.Length);
            return full;
        }

        public static bool Exists(string stored)
        {
            var full = Resolve(stored);
            return full.Length > 0 && File.Exists(full);
        }
    }
}
