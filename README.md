# Slade Guard

Windows 上的自律工具：**按周时段封锁游戏、应用与网页，夜间定时关机。**
一个 SYSTEM 计划任务常驻执行，一个原生桌面客户端负责配置——关掉窗口，封锁照常。

```
引擎  GuardCore.ps1（PowerShell 5.1，SYSTEM 计划任务，无界面）
客户端 slade-guard.exe（C# / WPF，BAML 编译，无控制台）
通信  127.0.0.1:8765 + X-Token
```

## 特性

- **访问控制**：共享时段（星期多选 / 每日·连续）内封锁
  - 游戏库：扫描 Steam 与指定目录，图标从 exe 提取，按目录前缀匹配（覆盖启动器拉起的子进程）
  - 应用管控：任意 exe，按完整路径匹配（不会误伤同目录其他程序）
  - 阻断启动：写 IFEO，封锁时段内双击也起不来
  - 网页：hosts 写入 `0.0.0.0` 段，出时段自动移除；安装时关闭浏览器 DoH
- **自动关机**：闹钟（WAV/MP3/FLAC/M4A，≤20 MB）+ 关机窗口，窗口内任何开机/唤醒立即关机
- **客户端体验**：三页签、8 步高亮引导、自定义背景并按图取强调色、实时状态胶囊、单实例
- **可移植**：资源以相对路径保存，改文件夹名或换盘不失效

## 安装

1. 从 [Releases](../../releases) 下载 `SladeGuard-1.0-win64.zip`，解压到任意目录（可改名）
2. 双击 `Install.cmd`，UAC 点「是」——注册 SYSTEM 计划任务、关闭浏览器 DoH、建桌面快捷方式
3. 之后用桌面「Slade Guard」打开客户端

客户端本身以标准用户运行，只有 `Install.cmd` 需要一次管理员授权。

## 从源码构建

需要 .NET Framework 4.8（Windows 自带）。不需要 SDK、NuGet 或任何第三方库：

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
```

产物：`slade-guard.exe`（约 190 KB）与 `uninstall.exe`（约 50 KB）。

自检：

```powershell
powershell -ExecutionPolicy Bypass -File .\smoke.ps1
```

17 项黑盒检查，退出码 0 表示全绿。

## 配置

`config.json` 是唯一配置源，可直接用记事本改；引擎每 2 秒比对时间戳并热重载。
仓库里提供 `config.example.json`，首次运行会自动复制为 `config.json`。

```jsonc
{
  "schemaVersion": 2,
  "schedule": { "mode": "daily", "days": ["Monday"], "start": "07:00", "end": "23:00" },
  "modules": [
    { "id": "entertainment", "enabled": true, "games": [], "apps": [], "web": { "domains": [] } },
    { "id": "shutdown", "enabled": false, "alarm": {}, "shutdown": {} }
  ]
}
```

旧版 `block` / `night` 结构会在启动时自动迁移，并备份为 `config.json.bak`。

### 加一个新模块

丢一个 `modules\<id>.ps1` 进去，返回 `@{ Id; Title; Initialize; Validate; Tick; State; Action }`，
引擎自动装载，主循环不用改。

## 权限模型

| 进程 | 身份 | 为什么 |
|---|---|---|
| `slade-guard.exe` | 标准用户 | 只读写配置、调本机 API |
| `GuardCore.ps1` | SYSTEM（计划任务） | 写 hosts、写 IFEO、结束任意用户进程 |

## 设计规范

颜色 Token、字号档位、间距、控件规格、布局模式、反模式都在
[`design/DESIGN-SYSTEM.md`](design/DESIGN-SYSTEM.md)，做同品牌的其他软件可直接复用。

## 限制

- 不是内核级管控：管理员可以停任务、改配置、删注册表。它是自律工具。
- 杀进程有代价（存档风险），默认开「阻止启动」从源头拦。
- hosts 不支持通配符；代理 / VPN 会让它失效。
- 引擎在 session 0，所有桌面提示必须由客户端轮询显示。
- 未签名 exe，首次运行可能有 SmartScreen 提示。

## 卸载

双击 `uninstall.exe`，或「设置 → 应用 → 已安装的应用 → Slade Guard」。
清理计划任务、hosts、IFEO、DoH 策略、快捷方式，最后删除程序目录与配置。

## License

MIT，见 [LICENSE](LICENSE)。
