using System;
using System.Collections;
using System.Collections.Generic;
using System.Dynamic;
using System.Globalization;
using System.Linq;
using System.Web.Script.Serialization;

namespace Guard
{
    /// <summary>
    /// Dynamic JSON object wrapper: keeps unknown fields intact so config round
    /// trips never lose data the client does not understand.
    /// </summary>
    public sealed class JObj : DynamicObject
    {
        public readonly Dictionary<string, object> Map;

        public JObj(Dictionary<string, object> map)
        {
            Map = map ?? new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase);
        }

        public override bool TryGetMember(GetMemberBinder binder, out object result)
        {
            object v;
            result = Map.TryGetValue(binder.Name, out v) ? Wrap(v) : null;
            return true;
        }

        public override bool TrySetMember(SetMemberBinder binder, object value)
        {
            Map[binder.Name] = Unwrap(value);
            return true;
        }

        public override IEnumerable<string> GetDynamicMemberNames()
        {
            return Map.Keys;
        }

        public bool Has(string name) { return Map.ContainsKey(name); }

        public static object Wrap(object v)
        {
            if (v == null) return null;
            if (v is string) return v;
            var d = v as Dictionary<string, object>;
            if (d != null) return new JObj(d);
            var il = v as IList;
            if (il != null)
            {
                var list = new List<object>(il.Count);
                foreach (var x in il) list.Add(Wrap(x));
                return list;
            }
            var e = v as IEnumerable;
            if (e != null)
            {
                var list = new List<object>();
                foreach (var x in e) list.Add(Wrap(x));
                return list;
            }
            return v;
        }

        public static object Unwrap(object v)
        {
            if (v == null) return null;
            if (v is string) return v;

            var jo = v as JObj;
            if (jo != null) return UnwrapMap(jo.Map);

            var generic = v as IDictionary<string, object>;
            if (generic != null) return UnwrapMap(generic);

            var any = v as IDictionary;
            if (any != null)
            {
                var map = new Dictionary<string, object>();
                foreach (DictionaryEntry entry in any) map[Convert.ToString(entry.Key)] = Unwrap(entry.Value);
                return map;
            }

            var e = v as IEnumerable;
            if (e != null)
            {
                var list = new List<object>();
                foreach (var x in e) list.Add(Unwrap(x));
                return list;
            }
            return v;
        }

        private static Dictionary<string, object> UnwrapMap(IEnumerable<KeyValuePair<string, object>> source)
        {
            var d = new Dictionary<string, object>();
            foreach (var kv in source) d[kv.Key] = Unwrap(kv.Value);
            return d;
        }

        public static JObj Parse(string json)
        {
            var ser = new JavaScriptSerializer { MaxJsonLength = int.MaxValue, RecursionLimit = 200 };
            var raw = ser.DeserializeObject(json) as Dictionary<string, object>;
            return new JObj(raw);
        }

        public JObj ParseInto(string json)
        {
            var other = Parse(json);
            foreach (var kv in other.Map) Map[kv.Key] = kv.Value;
            return this;
        }

        public string ToJson()
        {
            var ser = new JavaScriptSerializer { MaxJsonLength = int.MaxValue, RecursionLimit = 200 };
            return ser.Serialize(Unwrap(this));
        }

        public string GetStr(string name, string fallback)
        {
            object v;
            if (!Map.TryGetValue(name, out v) || v == null) return fallback;
            return Convert.ToString(v, CultureInfo.InvariantCulture);
        }

        public int GetInt(string name, int fallback)
        {
            object v;
            if (!Map.TryGetValue(name, out v) || v == null) return fallback;
            int i;
            return int.TryParse(Convert.ToString(v, CultureInfo.InvariantCulture), out i) ? i : fallback;
        }

        public bool GetBool(string name, bool fallback)
        {
            object v;
            if (!Map.TryGetValue(name, out v) || v == null) return fallback;
            if (v is bool) return (bool)v;
            return string.Equals(Convert.ToString(v), "true", StringComparison.OrdinalIgnoreCase);
        }

        public JObj Obj(string name)
        {
            object v;
            if (Map.TryGetValue(name, out v))
            {
                var jo = Wrap(v) as JObj;
                if (jo != null) return jo;
            }
            var d = new Dictionary<string, object>();
            Map[name] = d;
            return new JObj(d);
        }

        public List<object> Arr(string name)
        {
            object v;
            if (Map.TryGetValue(name, out v))
            {
                var l = v as List<object>;
                if (l != null) return l;
                var il = v as IList;
                if (il != null) return il.Cast<object>().ToList();
            }
            var nl = new List<object>();
            Map[name] = nl;
            return nl;
        }

        public void Set(string name, object value)
        {
            Map[name] = Unwrap(value);
        }

        public List<JObj> ObjList(string name)
        {
            var result = new List<JObj>();
            foreach (var item in Arr(name))
            {
                var jo = item as JObj;
                if (jo == null)
                {
                    var d = item as Dictionary<string, object>;
                    if (d != null) jo = new JObj(d);
                }
                if (jo != null) result.Add(jo);
            }
            return result;
        }
    }
}
