#Requires -Version 5.1
<#
    GuardCore - enforcement daemon + local API. Shell only: config, scheduling,
    module host, HTTP. Business policy lives in modules\<id>.ps1.

    CLI:
        GuardCore.ps1                 run daemon (scheduled task)
        GuardCore.ps1 -Once           single evaluation then exit
        GuardCore.ps1 -Status         print state
        GuardCore.ps1 -Probe <time>   schedule math check
        GuardCore.ps1 -Unblock        drop hosts / IFEO blocks
        GuardCore.ps1 -NoServer       daemon without HTTP listener
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',
    [switch]$Once,
    [switch]$Status,
    [string]$Probe = '',
    [switch]$Unblock,
    [switch]$NoServer
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$GuardRoot = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($ConfigPath)) { $ConfigPath = Join-Path $GuardRoot 'config.json' }
if (-not (Test-Path $ConfigPath)) {
    $example = Join-Path $GuardRoot 'config.example.json'
    if (Test-Path $example) { Copy-Item $example $ConfigPath -Force }
}
$script:GuardRoot = $GuardRoot
$script:LastError = ''
$script:Modules = @()
$script:ModuleFiles = @()
$Interactive = ($Status -or $Once -or $Probe -or $Unblock)

. (Join-Path $GuardRoot 'lib\util.ps1')
$script:LogInteractive = $Interactive

$script:StartedAt = Get-Date
$script:Cfg = $null
$script:CfgStamp = [datetime]::MinValue

# ------------------------------------------------------------------- config ---
function Get-ConfigRaw {
    if (-not (Test-Path $ConfigPath)) { throw "Config not found: $ConfigPath" }
    return (Get-Content -Path $ConfigPath -Raw -Encoding UTF8) | ConvertFrom-Json
}

function Convert-ConfigV1 {
    param($Old)
    Write-Log 'migrating config v1 -> v2'

    $sound = 'Alarm01.wav'
    if ($Old.night -and $Old.night.alarm -and $Old.night.alarm.sound) { $sound = [string]$Old.night.alarm.sound }
    if ($sound -notmatch '[\\/]') { $sound = Join-Path $env:WINDIR ('Media\' + $sound) }

    $ent = [ordered]@{
        id            = 'entertainment'
        enabled       = [bool]$Old.block.enabled
        antiLaunch    = [bool]$Old.block.antiLaunch
        killLaunchers = [bool]$Old.block.killLaunchers
        exclude       = @($Old.block.exclude)
        processNames  = @($Old.block.processNames)
        launchers     = @($Old.block.launchers)
        games         = @($Old.block.games)
        web           = [ordered]@{
            enabled   = [bool]$Old.block.web.enabled
            expandWww = [bool]$Old.block.web.expandWww
            domains   = @($Old.block.web.domains)
        }
    }
    $sd = [ordered]@{
        id      = 'shutdown'
        enabled = [bool]$Old.night.enabled
        alarm   = [ordered]@{
            enabled     = [bool]$Old.night.alarm.enabled
            time        = [string]$Old.night.alarm.time
            ringSeconds = [int]$Old.night.alarm.ringSeconds
            sound       = $sound
        }
        shutdown = [ordered]@{
            enabled = [bool]$Old.night.shutdown.enabled
            start   = [string]$Old.night.shutdown.start
            end     = [string]$Old.night.shutdown.end
        }
    }

    return [pscustomobject][ordered]@{
        schemaVersion = 2
        server        = $Old.server
        tick          = $Old.tick
        ui            = [ordered]@{ theme = 'auto'; background = $null; accent = '#2B6CF6' }
        schedule      = $Old.schedule
        catalog       = $Old.catalog
        modules       = @($ent, $sd)
        overrideUntil = $Old.overrideUntil
    }
}

function Test-CoreConfig {
    param($Cfg)
    $errs = New-Object System.Collections.Generic.List[object]
    $add = {
        param($field, $code, $message)
        $errs.Add([pscustomobject]@{ field = $field; code = $code; message = $message })
    }

    if (-not $Cfg.schemaVersion) { & $add 'schemaVersion' 'missing' 'schemaVersion is required' }
    if (-not $Cfg.schedule) { & $add 'schedule' 'missing' 'schedule section is required' }
    else {
        $mode = [string]$Cfg.schedule.mode
        if ($mode -ne 'daily' -and $mode -ne 'continuous') { & $add 'schedule.mode' 'bad_mode' 'mode must be daily or continuous' }
        $days = @(@($Cfg.schedule.days) | Where-Object { $_ })
        if ($days.Count -eq 0) { & $add 'schedule.days' 'empty_days' 'pick at least one weekday' }
        $validDays = @('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday')
        foreach ($d in $days) { if ($d -notin $validDays) { & $add 'schedule.days' 'bad_day' "unknown weekday: $d" } }
        if (-not (Test-TimeString ([string]$Cfg.schedule.start))) { & $add 'schedule.start' 'bad_time' 'time must be HH:mm' }
        if (-not (Test-TimeString ([string]$Cfg.schedule.end))) { & $add 'schedule.end' 'bad_time' 'time must be HH:mm' }
    }
    if ($Cfg.server -and $Cfg.server.port) {
        $p = [int]$Cfg.server.port
        if ($p -lt 1024 -or $p -gt 65535) { & $add 'server.port' 'bad_port' 'port must be 1024-65535' }
    }
    if ($Cfg.tick -and $Cfg.tick.seconds) {
        $t = [int]$Cfg.tick.seconds
        if ($t -lt 1 -or $t -gt 60) { & $add 'tick.seconds' 'bad_tick' 'tick must be 1-60 seconds' }
    }
    if ($Cfg.ui) {
        if ($Cfg.ui.accent -and ([string]$Cfg.ui.accent -notmatch '^#[0-9A-Fa-f]{6}$')) {
            & $add 'ui.accent' 'bad_color' 'accent must be #RRGGBB'
        }
        $bg = Resolve-GuardPath ([string]$Cfg.ui.background)
        if ($bg -and -not (Test-Path -LiteralPath $bg)) { & $add 'ui.background' 'missing_file' 'background image not found' }
    }
    if (-not $Cfg.modules -or @($Cfg.modules).Count -eq 0) {
        & $add 'modules' 'missing' 'at least one module is required'
    }
    return $errs
}

function Test-Config {
    param($Cfg)
    $errs = @(Test-CoreConfig -Cfg $Cfg)
    foreach ($mod in $script:Modules) {
        if (-not $mod.Validate) { continue }
        $node = @(@($Cfg.modules) | Where-Object { $_ -and $_.id -eq $mod.Id })
        if (-not $node) { continue }
        try {
            $extra = @(& $mod.Validate $node[0] $Cfg)
            foreach ($e in $extra) {
                $field = [string]$e.field
                if ($field -and -not $field.StartsWith($mod.Id + '.')) { $field = $mod.Id + '.' + $field }
                $errs += [pscustomobject]@{ field = $field; code = $e.code; message = $e.message }
            }
        } catch {
            $errs += [pscustomobject]@{ field = $mod.Id; code = 'module_error'; message = $_.Exception.Message }
        }
    }
    return $errs
}

function Set-Config {
    param($Cfg)
    $errs = @(Test-Config -Cfg $Cfg)
    if ($errs.Count -gt 0) { return $errs }

    if (Test-Path $ConfigPath) { Copy-Item $ConfigPath ($ConfigPath + '.bak') -Force }
    $tmp = $ConfigPath + '.tmp'
    ($Cfg | ConvertTo-Json -Depth 12) | Set-Content -Path $tmp -Encoding UTF8
    Move-Item -Path $tmp -Destination $ConfigPath -Force
    return @()
}

function Initialize-Modules {
    param($Cfg)
    foreach ($mod in $script:Modules) {
        if (-not $mod.Initialize) { continue }
        $node = @(@($Cfg.modules) | Where-Object { $_ -and $_.id -eq $mod.Id })
        if (-not $node) { continue }
        try { & $mod.Initialize $node[0] $Cfg }
        catch { Write-Log ('module {0} initialize failed: {1}' -f $mod.Id, $_.Exception.Message) 'ERROR' }
    }
}

# Modules are dot-sourced at script scope on purpose: their helper functions and
# script-scope state must survive, and they are called from the same scope.
function Get-ModuleFiles {
    $dir = Join-Path $GuardRoot 'modules'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    return @(Get-ChildItem -Path $dir -Filter '*.ps1' -File | Sort-Object Name)
}

function Sync-Config {
    if (-not (Test-Path $ConfigPath)) { return }
    $stamp = (Get-Item $ConfigPath).LastWriteTimeUtc
    if ($stamp -eq $script:CfgStamp) { return }
    try {
        $cfg = Get-ConfigRaw
        $migrated = $false
        if (-not $cfg.schemaVersion -or [int]$cfg.schemaVersion -lt 2) {
            $cfg = Convert-ConfigV1 $cfg
            $migrated = $true
        }
        $script:Cfg = $cfg
        $script:CfgStamp = $stamp
        if ($migrated) {
            $merrs = @(Set-Config -Cfg $cfg)
            if ($merrs.Count -gt 0) {
                Write-Log ('migration rejected: ' + (($merrs | ForEach-Object { $_.field + '/' + $_.code }) -join '; ')) 'ERROR'
            }
            $script:CfgStamp = (Get-Item $ConfigPath).LastWriteTimeUtc
            Initialize-Modules -Cfg $cfg
        }
        Write-Log 'config loaded'
    } catch {
        Write-Log ('config parse failed: {0}' -f $_.Exception.Message) 'ERROR'
    }
}

function Get-ModuleNode {
    param([string]$Id)
    return @($script:Cfg.modules) | Where-Object { $_ -and $_.id -eq $Id } | Select-Object -First 1
}

# -------------------------------------------------------------------- state ---
function Get-State {
    $now = Get-Date
    $overrideUntil = $null
    if ($script:Cfg.overrideUntil) {
        $dt = [datetime]::MinValue
        if ([datetime]::TryParse([string]$script:Cfg.overrideUntil, [ref]$dt) -and $dt -gt $now) { $overrideUntil = $dt }
    }
    $next = Get-NextBoundary -Schedule $script:Cfg.schedule -Now $now
    $modState = [ordered]@{}
    foreach ($mod in $script:Modules) {
        $node = Get-ModuleNode $mod.Id
        $st = [ordered]@{ enabled = [bool]($node -and $node.enabled) }
        if ($mod.State) {
            try {
                $extra = & $mod.State $node $script:Cfg
                foreach ($k in $extra.keys) { $st[$k] = $extra[$k] }
            } catch {
                $st['error'] = $_.Exception.Message
            }
        }
        $modState[$mod.Id] = $st
    }
    return [ordered]@{
        now           = $now.ToString('yyyy-MM-dd HH:mm:ss')
        enginePid     = $PID
        startedAt     = $script:StartedAt.ToString('yyyy-MM-dd HH:mm:ss')
        schemaVersion = [int]$script:Cfg.schemaVersion
        engineUser    = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        runningAsSystem = ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name -eq 'NT AUTHORITY\SYSTEM')
        inWindow      = [bool](Test-InWindow -Schedule $script:Cfg.schedule -Now $now)
        nextSwitch    = if ($next) { $next.ToString('yyyy-MM-dd HH:mm') } else { $null }
        overrideUntil = if ($overrideUntil) { $overrideUntil.ToString('yyyy-MM-dd HH:mm') } else { $null }
        lastError     = $script:LastError
        modules       = $modState
    }
}

function Invoke-AllTicks {
    $now = Get-Date
    Sync-Config
    if (-not $script:Cfg) { return }
    foreach ($mod in $script:Modules) {
        $node = Get-ModuleNode $mod.Id
        if (-not $node) { continue }
        if (-not $mod.Tick) { continue }
        try { & $mod.Tick $node $script:Cfg $now }
        catch {
            $msg = $_.Exception.Message
            if ($msg -ne $script:LastTickError -or ((Get-Date) - $script:LastTickAt).TotalMinutes -gt 1) {
                $script:LastTickError = $msg
                $script:LastTickAt = Get-Date
                Write-Log ('module {0} tick failed: {1}' -f $mod.Id, $msg) 'ERROR'
            }
        }
    }
}

function Show-Status {
    $st = Get-State
    Write-Host ''
    Write-Host ('time        : {0}' -f $st.now)
    Write-Host ('engine      : pid {0}, started {1}' -f $st.enginePid, $st.startedAt)
    Write-Host ('schema      : {0}' -f $st.schemaVersion)
    Write-Host ('schedule    : inWindow={0} next={1}' -f $st.inWindow, $st.nextSwitch)
    Write-Host ('override    : {0}' -f $(if ($st.overrideUntil) { $st.overrideUntil } else { 'none' }))
    foreach ($k in $st.modules.keys) {
        $m = $st.modules[$k]
        $pairs = @()
        foreach ($p in $m.keys) { if ($p -ne 'enabled') { $pairs += ('{0}={1}' -f $p, $m[$p]) } }
        Write-Host ('module {0,-14}: enabled={1} {2}' -f $k, $m.enabled, ($pairs -join ' '))
    }
    if ($st.lastError) { Write-Host ('last error  : {0}' -f $st.lastError) -ForegroundColor Yellow }
    Write-Host ''
}

# --------------------------------------------------------------------- http ---
function Send-Json {
    param($Context, $Body, [int]$StatusCode = 200)
    $json = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 12 -Compress }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    try {
        $Context.Response.StatusCode = $StatusCode
        $Context.Response.ContentType = 'application/json; charset=utf-8'
        $Context.Response.ContentLength64 = $bytes.Length
        $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
        $Context.Response.OutputStream.Close()
    } catch { }
}

function Send-Bytes {
    param($Context, [byte[]]$Bytes, [string]$ContentType)
    try {
        $Context.Response.StatusCode = 200
        $Context.Response.ContentType = $ContentType
        $Context.Response.ContentLength64 = $Bytes.Length
        $Context.Response.OutputStream.Write($Bytes, 0, $Bytes.Length)
        $Context.Response.OutputStream.Close()
    } catch { }
}

function Read-Body {
    param($Context)
    $reader = New-Object System.IO.StreamReader($Context.Request.InputStream, [System.Text.Encoding]::UTF8)
    $raw = $reader.ReadToEnd()
    $reader.Close()
    if (-not $raw) { return $null }
    return $raw | ConvertFrom-Json
}

function Set-ConfigNode {
    param($Context, $Body)
    $errs = @(Set-Config -Cfg $Body)
    if ($errs.Count -gt 0) {
        Send-Json $Context @{ ok = $false; errors = @($errs) } 400
        return
    }
    Sync-Config
    Initialize-Modules -Cfg $script:Cfg
    Write-Log 'config updated via API'
    Send-Json $Context @{ ok = $true }
}

function Handle-Action {
    param($Context, $Body)
    $moduleId = [string]$Body.module
    $name = [string]$Body.name
    $payload = $Body.payload
    if (-not $moduleId) {
        switch ($name) {
            'testShutdown' { & shutdown.exe /s /t 60; Send-Json $Context @{ ok = $true; message = 'shutdown in 60s' }; return }
            'cancelShutdown' { & shutdown.exe /a 2>&1 | Out-Null; Send-Json $Context @{ ok = $true; message = 'cancelled' }; return }
            'reloadCatalog' { Send-Json $Context @{ ok = $true; message = 'ok' }; return }
        }
        Send-Json $Context @{ ok = $false; message = 'unknown action' } 400
        return
    }
    $mod = $script:Modules | Where-Object { $_.Id -eq $moduleId } | Select-Object -First 1
    if (-not $mod -or -not $mod.Action) { Send-Json $Context @{ ok = $false; message = 'module not available' } 400; return }
    $node = Get-ModuleNode $moduleId
    try {
        $msg = & $mod.Action $node $script:Cfg $name $payload
        Write-Log ('action {0}.{1} -> {2}' -f $moduleId, $name, $msg) 'ACTION'
        Send-Json $Context @{ ok = $true; message = [string]$msg }
    } catch {
        Send-Json $Context @{ ok = $false; message = $_.Exception.Message } 400
    }
}

function Handle-Request {
    param($Context)
    try {
        $req = $Context.Request
        $path = $req.Url.AbsolutePath
        $query = $req.Url.Query

        if ($path -eq '/' -or $path -eq '/index.html') {
            Send-Json $Context @{ ok = $false; message = 'Guard API is running. Use the desktop client.' }
            return
        }
        if (($req.Headers['X-Token']) -ne (Get-Token)) {
            Send-Json $Context @{ ok = $false; message = 'unauthorized' } 401
            return
        }

        switch ($path) {
            '/api/status' { Send-Json $Context (Get-State); return }
            '/api/config' {
                if ($req.HttpMethod -eq 'POST') { Set-ConfigNode $Context (Read-Body $Context) }
                else { Send-Json $Context $script:Cfg }
                return
            }
            '/api/catalog' {
                $refresh = [bool]($query -match 'refresh=1')
                Send-Json $Context @{ items = @(Get-Catalog -Config $script:Cfg -Refresh:$refresh) }
                return
            }
            '/api/icon' {
                $k = ''
                if ($query -match 'k=([a-f0-9]{16,40})') { $k = $matches[1] }
                if (-not $k) { Send-Json $Context @{ ok = $false } 400; return }
                $png = Join-Path $script:IconDir ($k + '.png')
                if (-not (Test-Path $png)) { Send-Json $Context @{ ok = $false } 404; return }
                Send-Bytes $Context ([System.IO.File]::ReadAllBytes($png)) 'image/png'
                return
            }
            '/api/exeinfo' {
                $info = $null
                if ($query -match 'path=([^&]+)') {
                    $raw = [System.Uri]::UnescapeDataString($matches[1])
                    if (Test-Path -LiteralPath $raw) {
                        $item = Get-Item -LiteralPath $raw
                        if (-not $item.PSIsContainer) {
                            $info = [ordered]@{
                                name = [System.IO.Path]::GetFileNameWithoutExtension($item.Name)
                                dir  = [System.IO.Path]::GetDirectoryName($item.FullName)
                                exe  = $item.Name
                                icon = (Get-IconKey $item.FullName)
                            }
                        }
                    }
                }
                if (-not $info) { Send-Json $Context @{ ok = $false; message = 'not a file' } 400; return }
                Send-Json $Context @{ ok = $true; item = $info }
                return
            }
            '/api/override' {
                if ($req.HttpMethod -ne 'POST') { Send-Json $Context @{ ok = $false } 405; return }
                $body = Read-Body $Context
                $minutes = 0
                if ($body -and $body.minutes) { $minutes = [int]$body.minutes }
                $cfg = Get-ConfigRaw
                if ($minutes -gt 0) { $cfg.overrideUntil = (Get-Date).AddMinutes($minutes).ToString('yyyy-MM-dd HH:mm:ss') }
                else { $cfg.overrideUntil = $null }
                $cfg | ConvertTo-Json -Depth 12 | Set-Content -Path $ConfigPath -Encoding UTF8
                Sync-Config
                Send-Json $Context @{ ok = $true; overrideUntil = $cfg.overrideUntil }
                return
            }
            '/api/action' {
                if ($req.HttpMethod -ne 'POST') { Send-Json $Context @{ ok = $false } 405; return }
                Handle-Action $Context (Read-Body $Context)
                return
            }
            '/api/log' {
                $tail = 60
                if ($query -match 'tail=(\d+)') { $tail = [int]$matches[1] }
                $lines = @()
                if (Test-Path $script:LogFile) { $lines = @(Get-Content $script:LogFile -Tail $tail -ErrorAction SilentlyContinue) }
                Send-Json $Context @{ lines = $lines }
                return
            }
            default { Send-Json $Context @{ ok = $false; message = 'not found' } 404 }
        }
    }
    catch {
        Write-Log ('http handler failed: {0}' -f $_.Exception.Message) 'ERROR'
        try { Send-Json $Context @{ ok = $false; message = $_.Exception.Message } 500 } catch { }
    }
}

# ---------------------------------------------------------------------- main --
$script:Modules = @()
foreach ($file in @(Get-ModuleFiles)) {
    try {
        $mod = . $file.FullName
        if (-not $mod -or -not $mod.Id) { Write-Log ('module file has no Id: {0}' -f $file.Name) 'ERROR'; continue }
        $script:Modules += $mod
        Write-Log ('module loaded: {0}' -f $mod.Id)
    } catch {
        Write-Log ('module load failed: {0} -> {1}' -f $file.Name, $_.Exception.Message) 'ERROR'
    }
}
Sync-Config
if ($script:Cfg) { Initialize-Modules -Cfg $script:Cfg }

if ($Status) { Show-Status; return }

if ($Probe) {
    $t = [datetime]::MinValue
    if (-not [datetime]::TryParse($Probe, [ref]$t)) { throw "cannot parse time: $Probe" }
    $next = Get-NextBoundary -Schedule $script:Cfg.schedule -Now $t
    Write-Host ('{0}  inWindow={1}  next={2}' -f $t, (Test-InWindow -Schedule $script:Cfg.schedule -Now $t), $(if ($next) { $next } else { 'n/a' }))
    return
}

if ($Unblock) {
    foreach ($mod in $script:Modules) {
        if ($mod.Id -ne 'entertainment') { continue }
        $node = Get-ModuleNode 'entertainment'
        if ($node -and $mod.Action) { try { $null = & $mod.Action $node $script:Cfg 'unblockNow' $null } catch { } }
    }
    Write-Host 'blocks removed.'
    return
}

Write-Log ('GuardCore started (pid {0}, user {1})' -f $PID, [System.Security.Principal.WindowsIdentity]::GetCurrent().Name)
try { Set-Content -Path (Join-Path $GuardRoot 'slade-guard.pid') -Value $PID -Encoding ASCII } catch { }

$null = Get-Token
$script:Listener = $null
if (-not $NoServer) {
    $port = 8765
    if ($script:Cfg.server -and $script:Cfg.server.port) { $port = [int]$script:Cfg.server.port }
    try {
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add("http://127.0.0.1:$port/")
        $listener.Start()
        $script:Listener = $listener
        Write-Log ('API listening on http://127.0.0.1:{0}/' -f $port)
    } catch {
        Write-Log ('API failed to start (port in use?): {0}' -f $_.Exception.Message) 'ERROR'
    }
}

if ($Once) { Invoke-AllTicks; Show-Status; return }

$tickMs = 2000
if ($script:Cfg.tick -and $script:Cfg.tick.seconds) { $tickMs = [int]$script:Cfg.tick.seconds * 1000 }

while ($true) {
    if ($script:Listener) {
        $ar = $script:Listener.BeginGetContext($null, $null)
        while (-not $ar.AsyncWaitHandle.WaitOne($tickMs)) { Invoke-AllTicks }
        try {
            $ctx = $script:Listener.EndGetContext($ar)
            Handle-Request -Context $ctx
        } catch { Write-Log ('request failed: {0}' -f $_.Exception.Message) 'ERROR' }
        Invoke-AllTicks
    }
    else {
        Invoke-AllTicks
        Start-Sleep -Milliseconds $tickMs
    }
}
