using System;
using System.Collections.Generic;
using System.Windows;

namespace Guard
{
    public static class Config
    {
        public static JObj ModuleNode(JObj cfg, string id)
        {
            if (cfg == null) return null;
            foreach (var m in cfg.ObjList("modules"))
            {
                if (m.GetStr("id", "") == id) return m;
            }
            var d = new Dictionary<string, object>();
            d["id"] = id;
            d["enabled"] = false;
            cfg.Arr("modules").Add(d);
            return new JObj(d);
        }

        public static JObj ModuleState(JObj status, string id)
        {
            if (status == null || !status.Has("modules")) return new JObj(null);
            var modules = JObj.Wrap(status.Map["modules"]) as JObj;
            if (modules == null) return new JObj(null);
            return modules.Obj(id);
        }
    }
}
