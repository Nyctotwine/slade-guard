using System;
using System.IO;
using System.Net;
using System.Text;

namespace Guard
{
    public sealed class ApiResult
    {
        public int Status { get; set; }
        public JObj Body { get; set; }
        public string Raw { get; set; }
        public bool Ok { get { return Status >= 200 && Status < 300; } }
        public string Error { get; set; }
    }

    public static class Api
    {
        private static string _base;
        private static string _token;

        public static string RootPath { get; set; }

        public static void Init(int port)
        {
            _base = "http://127.0.0.1:" + port;
            var tokenFile = Path.Combine(RootPath, "token.txt");
            _token = File.Exists(tokenFile) ? File.ReadAllText(tokenFile).Trim() : string.Empty;
        }

        private static HttpWebRequest Make(string path, string method)
        {
            var req = (HttpWebRequest)WebRequest.Create(_base + path);
            req.Method = method;
            req.Timeout = 15000;
            req.ReadWriteTimeout = 15000;
            req.Proxy = null;
            req.Headers.Add("X-Token", _token);
            return req;
        }

        private static ApiResult Run(HttpWebRequest req, string payload, bool wantBytes, int retries)
        {
            var result = new ApiResult();
            for (int attempt = 0; ; attempt++)
            {
                try
                {
                    if (payload != null)
                    {
                        var bytes = Encoding.UTF8.GetBytes(payload);
                        req.ContentType = "application/json";
                        req.ContentLength = bytes.Length;
                        using (var s = req.GetRequestStream()) s.Write(bytes, 0, bytes.Length);
                    }
                    using (var resp = (HttpWebResponse)req.GetResponse())
                    using (var reader = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                    {
                        result.Status = (int)resp.StatusCode;
                        result.Raw = reader.ReadToEnd();
                        result.Body = string.IsNullOrEmpty(result.Raw) ? new JObj(null) : JObj.Parse(result.Raw);
                    }
                    return result;
                }
                catch (WebException ex)
                {
                    var web = ex.Response as HttpWebResponse;
                    if (web != null)
                    {
                        result.Status = (int)web.StatusCode;
                        using (var reader = new StreamReader(web.GetResponseStream(), Encoding.UTF8))
                        {
                            result.Raw = reader.ReadToEnd();
                            try { result.Body = JObj.Parse(result.Raw); } catch { result.Body = new JObj(null); }
                        }
                        return result;
                    }
                    result.Error = ex.Message;
                    if (attempt >= retries) return result;
                    System.Threading.Thread.Sleep(150);
                }
                catch (Exception ex)
                {
                    result.Error = ex.Message;
                    return result;
                }
            }
        }

        public static ApiResult Get(string path)
        {
            return Run(Make(path, "GET"), null, false, 1);
        }

        public static ApiResult Post(string path, string json)
        {
            return Run(Make(path, "POST"), json, false, 0);
        }

        public static byte[] GetBytes(string path)
        {
            try
            {
                using (var resp = (HttpWebResponse)Make(path, "GET").GetResponse())
                using (var ms = new MemoryStream())
                {
                    resp.GetResponseStream().CopyTo(ms);
                    return ms.ToArray();
                }
            }
            catch
            {
                return null;
            }
        }

        public static string PlayLogTail(int lines)
        {
            var r = Get("/api/log?tail=" + lines);
            if (!r.Ok) return string.Empty;
            var sb = new StringBuilder();
            foreach (var item in r.Body.Arr("lines")) sb.AppendLine(Convert.ToString(item));
            return sb.ToString();
        }
    }
}
