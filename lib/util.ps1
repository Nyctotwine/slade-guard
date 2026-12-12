#Requires -Version 5.1
<#
    Guard shared primitives. Dot-sourced by GuardCore.ps1 and by every module.
    No policy decisions here - only reusable mechanics (log, time, hosts, IFEO,
    process scan, catalog, token).
#>

$script:GuardRoot      = $GuardRoot
$script:LogFile        = Join-Path $GuardRoot 'SladeGuard.log'
$script:TokenFile      = Join-Path $GuardRoot 'token.txt'
$script:IconDir        = Join-Path $GuardRoot 'cache\icons'
$script:CatalogCache   = Join-Path $GuardRoot 'cache\catalog.json'
$script:HostsFile      = if ($env:GUARD_HOSTS) { $env:GUARD_HOSTS } else { Join-Path $env:WINDIR 'System32\drivers\etc\hosts' }
$script:IfeoRoot       = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options'
$script:DebuggerValue  = 'C:\Windows\System32\cmd.exe /c exit'
$script:BeginTag       = '# >>> Guard BEGIN >>>'
$script:EndTag         = '# <<< Guard END <<<'

$script:LogInteractive = $false

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try {
        if ((Test-Path $script:LogFile) -and ((Get-Item $script:LogFile).Length -gt 1048576)) {
            Move-Item -Path $script:LogFile -Destination ($script:LogFile + '.1') -Force
        }
        Add-Content -Path $script:LogFile -Value $line -Encoding UTF8
    } catch { }
    if ($script:LogInteractive) { Write-Host $line }
    $script:LastError = if ($Level -eq 'ERROR') { $Message } else { $script:LastError }
}

# ------------------------------------------------------------------ time ------
$script:DayIndex = @{ Monday = 0; Tuesday = 1; Wednesday = 2; Thursday = 3; Friday = 4; Saturday = 5; Sunday = 6 }

function Test-TimeString {
    param([string]$Value)
    return ($Value -match '^([01][0-9]|2[0-3]):[0-5][0-9]$')
}

function Get-BlockWindows {
    param($Schedule, [datetime]$Now)
    if (-not $Schedule) { return @() }
    $startTime = [TimeSpan]::Parse([string]$Schedule.start)
    $endTime = [TimeSpan]::Parse([string]$Schedule.end)
    $days = @(@($Schedule.days) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    if ($days.Count -eq 0) { return @() }

    $monday = $Now.Date.AddDays(-((([int]$Now.DayOfWeek) + 6) % 7))
    $result = @()
    foreach ($weekShift in @(-1, 0, 1)) {
        if ([string]$Schedule.mode -eq 'continuous') {
            $s = $monday.AddDays($weekShift * 7 + $script:DayIndex[$days[0]]).Add($startTime)
            $e = $monday.AddDays($weekShift * 7 + $script:DayIndex[$days[$days.Count - 1]]).Add($endTime)
            if ($e -le $s) { $e = $e.AddDays(7) }
            $result += , @($s, $e)
        }
        else {
            foreach ($d in $days) {
                $s = $monday.AddDays($weekShift * 7 + $script:DayIndex[$d]).Add($startTime)
                $e = $s.Date.Add($endTime)
                if ($e -le $s) { $e = $e.AddDays(1) }
                $result += , @($s, $e)
            }
        }
    }
    return $result
}

function Test-InWindow {
    param($Schedule, [datetime]$Now)
    foreach ($w in (Get-BlockWindows -Schedule $Schedule -Now $Now)) {
        if ($Now -ge $w[0] -and $Now -lt $w[1]) { return $true }
    }
    return $false
}

function Get-NextBoundary {
    param($Schedule, [datetime]$Now)
    $next = [datetime]::MaxValue
    foreach ($w in (Get-BlockWindows -Schedule $Schedule -Now $Now)) {
        if ($w[0] -gt $Now -and $w[0] -lt $next) { $next = $w[0] }
        if ($w[1] -gt $Now -and $w[1] -lt $next) { $next = $w[1] }
    }
    if ($next -eq [datetime]::MaxValue) { return $null }
    return $next
}

function Test-InRange {
    param([datetime]$Now, [string]$Start, [string]$End)
    $s = [TimeSpan]::Parse($Start); $e = [TimeSpan]::Parse($End); $t = $Now.TimeOfDay
    if ($s -le $e) { return ($t -ge $s -and $t -lt $e) }
    return ($t -ge $s -or $t -lt $e)
}

function Test-OverrideActive {
    param($Cfg, [datetime]$Now)
    if (-not $Cfg -or -not $Cfg.overrideUntil) { return $false }
    $until = [datetime]::MinValue
    if ([datetime]::TryParse([string]$Cfg.overrideUntil, [ref]$until)) { return ($Now -lt $until) }
    return $false
}

# ------------------------------------------------------------------- hosts ----
function Get-SiteList {
    param($Web)
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($raw in @($Web.domains)) {
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        $d = ([string]$raw).Trim().ToLowerInvariant()
        if ($d.StartsWith('*.')) { $d = $d.Substring(2) }
        [void]$set.Add($d)
        if ($Web.expandWww -and -not $d.StartsWith('www.') -and (($d -split '\.').Count -eq 2)) {
            [void]$set.Add('www.' + $d)
        }
    }
    return @($set)
}

function Test-HostsBlocked {
    if (-not (Test-Path $script:HostsFile)) { return $false }
    foreach ($l in (Get-Content -Path $script:HostsFile -ErrorAction SilentlyContinue)) {
        if ($l.Trim() -eq $script:BeginTag) { return $true }
    }
    return $false
}

function Set-HostsBlock {
    param([bool]$Enabled, $Web)
    $current = @()
    if (Test-Path $script:HostsFile) { $current = @(Get-Content -Path $script:HostsFile -ErrorAction Stop) }

    $lines = [System.Collections.Generic.List[string]]::new()
    $inside = $false
    foreach ($l in $current) {
        $t = ([string]$l).Trim()
        if ($t -eq $script:BeginTag) { $inside = $true; continue }
        if ($t -eq $script:EndTag) { $inside = $false; continue }
        if (-not $inside) { $lines.Add([string]$l) }
    }
    if ($Enabled) {
        $lines.Add($script:BeginTag)
        foreach ($d in (Get-SiteList -Web $Web)) { $lines.Add(('0.0.0.0 {0}' -f $d)) }
        $lines.Add($script:EndTag)
    }
    while ($lines.Count -gt 0 -and [string]::IsNullOrWhiteSpace($lines[$lines.Count - 1])) { $lines.RemoveAt($lines.Count - 1) }

    [System.IO.File]::WriteAllLines($script:HostsFile, $lines.ToArray(), [System.Text.Encoding]::Default)
    ipconfig /flushdns 2>&1 | Out-Null
}

# -------------------------------------------------------------------- ifeo ----
function Set-LaunchBlock {
    param([bool]$Enabled, [string[]]$ExeNames)
    foreach ($n in @($ExeNames | Where-Object { $_ } | Select-Object -Unique)) {
        $key = Join-Path $script:IfeoRoot $n
        if ($Enabled) {
            if (-not (Test-Path $key)) { New-Item -Path $key -Force -ErrorAction Stop | Out-Null }
            Set-ItemProperty -Path $key -Name 'Debugger' -Value $script:DebuggerValue -Type String -ErrorAction Stop
        }
        elseif (Test-Path $key) {
            $dbg = (Get-ItemProperty -Path $key -Name 'Debugger' -ErrorAction SilentlyContinue).Debugger
            if ($dbg -and $dbg -like '*cmd.exe /c exit*') { Remove-ItemProperty -Path $key -Name 'Debugger' -ErrorAction SilentlyContinue }
        }
    }
}

# ----------------------------------------------------------------- process ----
function Get-TargetProcesses {
    param([string[]]$Dirs, [string[]]$Names, [string[]]$Exclude, [string[]]$ExePaths)
    $dirList = @($Dirs | Where-Object { $_ } | ForEach-Object { ([string]$_).TrimEnd('\') + '\' })
    $nameList = @($Names | Where-Object { $_ } | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $excludeList = @($Exclude | Where-Object { $_ } | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $exeSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($x in @($ExePaths)) { if ($x) { [void]$exeSet.Add([string]$x) } }

    $result = @()
    $procs = @(Get-CimInstance -ClassName Win32_Process -Property ProcessId, Name, ExecutablePath -ErrorAction SilentlyContinue)
    foreach ($p in $procs) {
        $procId = [int]$p.ProcessId
        if ($procId -eq $PID) { continue }
        $name = ''
        if ($p.Name) { $name = ([string]$p.Name).ToLowerInvariant() }
        if ($excludeList -contains $name) { continue }

        $reason = ''
        if ($p.ExecutablePath -and $exeSet.Contains([string]$p.ExecutablePath)) { $reason = 'exe' }
        elseif ($nameList -contains $name) { $reason = 'name' }
        elseif ($p.ExecutablePath) {
            $exe = [string]$p.ExecutablePath
            foreach ($d in $dirList) {
                if ($exe.StartsWith($d, [System.StringComparison]::OrdinalIgnoreCase)) { $reason = "path=$d"; break }
            }
        }
        if ($reason) { $result += [pscustomobject]@{ Id = $procId; Name = $name; Reason = $reason } }
    }
    return $result
}

# ----------------------------------------------------------------- catalog ----
function Get-PathKey {
    param([string]$Value)
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $bytes = $md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Value.ToLowerInvariant()))
    return ([System.BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant().Substring(0, 24)
}

function Get-MainExe {
    param([string]$Dir)
    if (-not (Test-Path -LiteralPath $Dir)) { return $null }
    $bad = '(?i)(unins|uninstall|setup|install|update|vcredist|dxsetup|dxwebsetup|directx|redist|crash|report|unitycrashhandler|easyanticheat|beservice|dotnet|7z|hpatchz|vmware|webview|helper|updater)'

    $found = @(Get-ChildItem -LiteralPath $Dir -Filter *.exe -File -Recurse -Depth 1 -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch $bad })
    if ($found.Count -eq 0) {
        $found = @(Get-ChildItem -LiteralPath $Dir -Filter *.exe -File -Recurse -Depth 2 -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch $bad })
    }

    $norm = { param($s) ($s -replace '[^A-Za-z0-9]', '').ToLowerInvariant() }
    $folder = & $norm (Split-Path -Leaf $Dir)
    $best = $null
    $bestScore = [double]::MinValue
    foreach ($e in $found) {
        if ($e.FullName -match '(?i)\\(_CommonRedist|redist|DirectX)\\|\\WeGameLauncher\\|\\TCLS\\') { continue }
        $base = & $norm ([System.IO.Path]::GetFileNameWithoutExtension($e.Name))
        $score = 0.0
        if ($folder.Length -ge 3 -and $base.Length -ge 3) {
            if ($base.Contains($folder) -or $folder.Contains($base)) { $score += 1e9 }
        }
        if ($base -match '^(launcher|start|startgame|run)$') { $score -= 1e9 }
        $score += [double]$e.Length
        if ($score -gt $bestScore) { $bestScore = $score; $best = $e }
    }
    return $best
}

function Get-IconKey {
    param([string]$ExePath)
    if (-not $ExePath -or -not (Test-Path -LiteralPath $ExePath)) { return $null }
    $key = Get-PathKey $ExePath
    $png = Join-Path $script:IconDir ($key + '.png')
    if (Test-Path $png) { return $key }
    try {
        $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($ExePath)
        if ($ico) {
            if (-not (Test-Path $script:IconDir)) { New-Item -ItemType Directory -Path $script:IconDir -Force | Out-Null }
            $ico.ToBitmap().Save($png, [System.Drawing.Imaging.ImageFormat]::Png)
            return $key
        }
    } catch { }
    return $null
}

function Get-SteamGames {
    $items = @()
    $libs = @()
    try {
        $reg = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -Name SteamPath -ErrorAction SilentlyContinue).SteamPath
        if ($reg) { $libs += ($reg -replace '/', '\') }
    } catch { }
    foreach ($lib in @($libs)) {
        foreach ($vdf in @((Join-Path $lib 'steamapps\libraryfolders.vdf'), (Join-Path $lib 'config\libraryfolders.vdf'))) {
            if (-not (Test-Path $vdf)) { continue }
            $txt = Get-Content -Path $vdf -Raw -ErrorAction SilentlyContinue
            foreach ($m in [regex]::Matches($txt, '"path"\s+"([^"]+)"')) { $libs += ($m.Groups[1].Value -replace '\\\\', '\') }
        }
    }
    $libs = @($libs | Select-Object -Unique)

    foreach ($lib in $libs) {
        $apps = Join-Path $lib 'steamapps'
        if (-not (Test-Path $apps)) { continue }
        foreach ($acf in @(Get-ChildItem -Path $apps -Filter 'appmanifest_*.acf' -File -ErrorAction SilentlyContinue)) {
            $txt = Get-Content -Path $acf.FullName -Raw -ErrorAction SilentlyContinue
            if (-not $txt) { continue }
            $appid = if ($txt -match '"appid"\s+"(\d+)"') { $matches[1] } else { '' }
            $name = if ($txt -match '"name"\s+"([^"]*)"') { $matches[1] } else { '' }
            $installdir = if ($txt -match '"installdir"\s+"([^"]*)"') { $matches[1] } else { '' }
            if (-not $name -or -not $installdir) { continue }
            if ($name -match '(?i)redistributable|Steamworks Common') { continue }
            $dir = Join-Path $apps ('common\' + $installdir)
            if (-not (Test-Path -LiteralPath $dir)) { continue }
            $exe = Get-MainExe $dir
            $items += [pscustomobject]@{
                id = 'steam:' + $appid; name = $name; source = 'steam'; dir = $dir
                exe = if ($exe) { $exe.Name } else { '' }
                icon = if ($exe) { Get-IconKey $exe.FullName } else { $null }
            }
        }
    }
    return $items
}

function Get-ScannedGames {
    param([string[]]$Roots)
    $items = @()
    foreach ($root in @($Roots)) {
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }
        foreach ($sub in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
            $exe = Get-MainExe $sub.FullName
            if (-not $exe) { continue }
            $name = ($sub.Name -replace '\s*\(\d+\)$', '').Trim()
            $items += [pscustomobject]@{
                id = 'dir:' + $sub.FullName.ToLowerInvariant(); name = $name; source = 'local'; dir = $sub.FullName
                exe = $exe.Name; icon = Get-IconKey $exe.FullName
            }
        }
    }
    return $items
}

function Add-EnabledFlag {
    param($Items, $ConfiguredGames)
    $out = @()
    foreach ($i in @($Items)) {
        $enabled = $false
        foreach ($g in @($ConfiguredGames)) {
            if ($g -and $g.dir -and ($g.dir -ieq $i.dir)) { $enabled = [bool]$g.enabled }
        }
        $out += [pscustomobject]@{
            id = $i.id; name = $i.name; source = $i.source; dir = $i.dir
            exe = $i.exe; icon = $i.icon; enabled = $enabled
        }
    }
    return $out
}

function Get-Catalog {
    param($Config, [switch]$Refresh)

    $keySrc = ((@($Config.catalog.roots) | ForEach-Object { ([string]$_).ToLowerInvariant() }) -join '|') + '#' +
              ((@(Get-ConfiguredGames -Config $Config) | ForEach-Object { ([string]$_.dir).ToLowerInvariant() }) -join '|')
    $cacheFile = Join-Path (Split-Path -Parent $script:CatalogCache) ('catalog-' + (Get-PathKey $keySrc) + '.json')

    if (-not $Refresh) {
        if ((Test-Path $cacheFile) -and ((Get-Date) - (Get-Item $cacheFile).LastWriteTime).TotalMinutes -lt 10) {
            try {
                $items = @((Get-Content -Path $cacheFile -Raw -Encoding UTF8 | ConvertFrom-Json).items)
                return (Add-EnabledFlag -Items $items -ConfiguredGames (Get-ConfiguredGames -Config $Config))
            } catch { }
        }
    }

    $all = @()
    try { $all += Get-SteamGames } catch { Write-Log ('steam scan failed: {0}' -f $_.Exception.Message) 'ERROR' }
    try { $all += Get-ScannedGames -Roots @($Config.catalog.roots) } catch { Write-Log ('folder scan failed: {0}' -f $_.Exception.Message) 'ERROR' }

    $configured = @(Get-ConfiguredGames -Config $Config)
    foreach ($g in $configured) {
        if (-not $g -or -not $g.dir) { continue }
        if ($all | Where-Object { $_.dir -ieq $g.dir }) { continue }
        $all += [pscustomobject]@{ id = 'dir:' + ([string]$g.dir).ToLowerInvariant(); name = [string]$g.name; source = 'manual'; dir = [string]$g.dir; exe = [string]$g.exe; icon = $null }
    }

    $seen = @{}
    $result = @()
    foreach ($item in $all) {
        $k = ([string]$item.dir).ToLowerInvariant()
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        foreach ($g in $configured) {
            if ($g -and $g.dir -and ($g.dir -ieq $item.dir) -and $g.exe) { $item.exe = [string]$g.exe }
        }
        $result += $item
    }

    try {
        if (-not (Test-Path (Split-Path -Parent $cacheFile))) { New-Item -ItemType Directory -Path (Split-Path -Parent $cacheFile) -Force | Out-Null }
        @{ items = $result } | ConvertTo-Json -Depth 8 | Set-Content -Path $cacheFile -Encoding UTF8
    } catch { }
    return (Add-EnabledFlag -Items $result -ConfiguredGames $configured)
}

function Get-ConfiguredGames {
    param($Config)
    $mod = @($Config.modules) | Where-Object { $_ -and $_.id -eq 'entertainment' }
    if (-not $mod) { return @() }
    return @($mod[0].games)
}

# ------------------------------------------------------------------- token ----
function Get-Token {
    if (Test-Path $script:TokenFile) {
        $t = (Get-Content $script:TokenFile -Raw).Trim()
        if ($t) { return $t }
    }
    $chars = 'abcdef0123456789'.ToCharArray()
    $t = -join (1..32 | ForEach-Object { $chars[(Get-Random -Maximum $chars.Length)] })
    Set-Content -Path $script:TokenFile -Value $t -Encoding ASCII
    return $t
}

# ------------------------------------------------------- relocatable paths ----
# Assets are stored relative to the program folder when they live inside it, so
# renaming or moving the extracted folder never breaks background/ringtone.
function Resolve-GuardPath {
    param([string]$Stored)
    if ([string]::IsNullOrWhiteSpace($Stored)) { return '' }
    $p = $Stored -replace '/', '\'
    if ($p.StartsWith('.\')) { $p = $p.Substring(2) }
    if ([System.IO.Path]::IsPathRooted($p)) { return $p }
    return (Join-Path $GuardRoot $p)
}

function ConvertTo-GuardStoredPath {
    param([string]$Full)
    if ([string]::IsNullOrWhiteSpace($Full)) { return '' }
    $root = $GuardRoot.TrimEnd('\') + '\'
    if ($Full.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $Full.Substring($root.Length)
    }
    return $Full
}