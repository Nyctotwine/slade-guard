#Requires -Version 5.1
<#
    Guard smoke test. Black box: starts a throw-away engine on a spare port with a
    throw-away config, then checks the API, the block mechanism, hot reload and
    config validation. The real config.json is never touched.

    Exit code 0 = all passed, 1 = at least one failure.
#>
[CmdletBinding()]
param([int]$Port = 8799)

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$smokeCfg = Join-Path $Root '_smoke.json'
$log = Join-Path $Root '_smoke.log'
$results = New-Object System.Collections.Generic.List[object]
$engine = $null
$fakeDir = Join-Path $env:TEMP 'guard-smoke-game'

function Add-Result {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    $results.Add([pscustomobject]@{ name = $Name; ok = $Ok; detail = $Detail })
    $tag = if ($Ok) { 'PASS' } else { 'FAIL' }
    Write-Host ('[{0}] {1} {2}' -f $tag, $Name, $Detail)
}

function Api {
    param([string]$Method, [string]$Path, $Body)
    $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$Port$Path")
    $req.Method = $Method
    $req.Timeout = 10000
    $req.Headers.Add('X-Token', $script:token)
    if ($null -ne $Body) {
        $json = $Body | ConvertTo-Json -Depth 12 -Compress
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $req.ContentType = 'application/json'
        $req.ContentLength = $bytes.Length
        $s = $req.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Close()
    }
    try {
        $resp = $req.GetResponse()
        $r = New-Object IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $t = $r.ReadToEnd(); $r.Close(); $resp.Close()
        return [pscustomobject]@{ status = 200; body = ($t | ConvertFrom-Json) }
    }
    catch [System.Net.WebException] {
        $resp = $_.Exception.Response
        if (-not $resp) { return [pscustomobject]@{ status = 0; body = $null } }
        $r = New-Object IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $t = $r.ReadToEnd(); $r.Close()
        $b = $null
        try { $b = $t | ConvertFrom-Json } catch { $b = $t }
        return [pscustomobject]@{ status = [int]$resp.StatusCode; body = $b }
    }
}

function Wait-Api {
    param([int]$Seconds = 20)
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        if ((Api 'GET' '/api/status' $null).status -eq 200) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

try {
    Write-Host '=== Guard smoke test ==='

    # ---- fixture ----
    New-Item -ItemType Directory -Path $fakeDir -Force | Out-Null
    Copy-Item (Join-Path $env:WINDIR 'System32\ping.exe') (Join-Path $fakeDir 'fakegame.exe') -Force

    $base = Get-Content (Join-Path $Root 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $cfg = [pscustomobject][ordered]@{
        schemaVersion = 2
        server        = [pscustomobject]@{ port = $Port }
        tick          = [pscustomobject]@{ seconds = 1 }
        ui            = [pscustomobject]@{ theme = 'auto'; background = $null; accent = '#2B6CF6' }
        schedule      = [pscustomobject]@{ mode = 'daily'; days = @('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'); start = '00:00'; end = '23:59' }
        catalog       = [pscustomobject]@{ roots = @() }
        modules       = @(
            [pscustomobject][ordered]@{
                id = 'entertainment'; enabled = $true; antiLaunch = $false; killLaunchers = $false
                exclude = @(); processNames = @(); launchers = @()
                games = @([pscustomobject]@{ id = 'smoke'; name = 'SmokeGame'; dir = $fakeDir; exe = 'fakegame.exe'; enabled = $true })
                web = [pscustomobject]@{ enabled = $false; expandWww = $true; domains = @('example.com') }
            },
            [pscustomobject][ordered]@{
                id = 'shutdown'; enabled = $false
                alarm = [pscustomobject]@{ enabled = $false; time = '01:00'; ringSeconds = 10; sound = '' }
                shutdown = [pscustomobject]@{ enabled = $false; start = '01:15'; end = '08:00' }
            }
        )
        overrideUntil = $null
    }
    $cfg | ConvertTo-Json -Depth 12 | Set-Content -Path $smokeCfg -Encoding UTF8

    # ---- start engine ----
    $engine = Start-Process -FilePath 'powershell.exe' -PassThru -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Root 'GuardCore.ps1'), '-ConfigPath', $smokeCfg
    ) -RedirectStandardError $log -RedirectStandardOutput ($log + '.out')
    Start-Sleep -Seconds 2

    $tokenFile = Join-Path $Root 'token.txt'
    if (Test-Path $tokenFile) { $script:token = (Get-Content $tokenFile -Raw).Trim() } else { $script:token = '' }

    Add-Result 'engine responds' (Wait-Api 20)

    $st = Api 'GET' '/api/status' $null
    Add-Result 'status 200' ($st.status -eq 200)
    Add-Result 'schemaVersion=2' ($st.status -eq 200 -and [int]$st.body.schemaVersion -eq 2)
    Add-Result 'module entertainment present' ($st.status -eq 200 -and $st.body.modules.entertainment -ne $null)
    Add-Result 'module shutdown present' ($st.status -eq 200 -and $st.body.modules.shutdown -ne $null)

    $c = Api 'GET' '/api/config' $null
    Add-Result 'config 200' ($c.status -eq 200)

    $cat = Api 'GET' '/api/catalog' $null
    Add-Result 'catalog 200' ($cat.status -eq 200)

    $ov = Api 'POST' '/api/override' @{ minutes = 5 }
    Add-Result 'override 200' ($ov.status -eq 200)

    # ---- block a fake game ----
    Remove-Item ($smokeCfg + '.bak') -ErrorAction SilentlyContinue
    $null = Api 'POST' '/api/override' @{ minutes = 0 }
    Start-Process -FilePath (Join-Path $fakeDir 'fakegame.exe') -WindowStyle Hidden -ArgumentList '-t', '127.0.0.1'
    $killed = $false
    for ($i = 0; $i -lt 20; $i++) {
        Start-Sleep -Milliseconds 500
        if (-not (Get-Process -Name 'fakegame' -ErrorAction SilentlyContinue)) { $killed = $true; break }
    }
    Add-Result 'fake game killed within 10s' $killed

    $st2 = Api 'GET' '/api/status' $null
    Add-Result 'killsToday counted' ($st2.status -eq 200 -and [int]$st2.body.modules.entertainment.killsToday -ge 1)

    # ---- validation ----
    $bad = Get-Content $smokeCfg -Raw -Encoding UTF8 | ConvertFrom-Json
    $bad.schedule.start = '25:00'
    $r = Api 'POST' '/api/config' $bad
    Add-Result 'invalid config rejected 400' ($r.status -eq 400)
    Add-Result 'invalid config has field error' ($r.status -eq 400 -and @($r.body.errors).Count -ge 1)

    # ---- hot reload ----
    $good = Get-Content $smokeCfg -Raw -Encoding UTF8 | ConvertFrom-Json
    $good.schedule.start = '06:30'
    $r2 = Api 'POST' '/api/config' $good
    Start-Sleep -Milliseconds 500
    $c2 = Api 'GET' '/api/config' $null
    Add-Result 'valid config saved' ($r2.status -eq 200 -and $c2.body.schedule.start -eq '06:30')

    Add-Result 'engine still alive' (-not $engine.HasExited)

    # ---- migration ----
    $v1 = [pscustomobject][ordered]@{
        server   = [pscustomobject]@{ port = $Port + 1 }
        tick     = [pscustomobject]@{ seconds = 2 }
        schedule = [pscustomobject]@{ mode = 'daily'; days = @('Monday'); start = '07:00'; end = '23:00' }
        catalog  = [pscustomobject]@{ roots = @() }
        block    = [pscustomobject][ordered]@{
            enabled = $true; antiLaunch = $true; killLaunchers = $false; exclude = @(); processNames = @(); launchers = @()
            games = @(); web = [pscustomobject]@{ enabled = $true; expandWww = $true; domains = @('a.com') }
        }
        night    = [pscustomobject][ordered]@{
            enabled = $true; alarm = [pscustomobject]@{ enabled = $true; time = '01:00'; ringSeconds = 30; sound = 'Alarm01.wav' }
            shutdown = [pscustomobject]@{ enabled = $true; start = '01:15'; end = '08:00' }
        }
        overrideUntil = $null
    }
    $v1Path = Join-Path $Root '_smoke_v1.json'
    $v1 | ConvertTo-Json -Depth 12 | Set-Content -Path $v1Path -Encoding UTF8
    $migOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'GuardCore.ps1') -Status -ConfigPath $v1Path 2>&1
    $migrated = Get-Content $v1Path -Raw -Encoding UTF8 | ConvertFrom-Json
    Add-Result 'v1 config migrated to v2' ([int]$migrated.schemaVersion -eq 2)
    Add-Result 'v1 modules mapped' (@($migrated.modules).Count -eq 2)
    $soundOk = $false
    if (@($migrated.modules).Count -ge 2) { $soundOk = ([string]$migrated.modules[1].alarm.sound -like '*\Media\Alarm01.wav') }
    Add-Result 'v1 sound path absolutized' $soundOk

    Remove-Item $v1Path -Force -ErrorAction SilentlyContinue
    Remove-Item ($v1Path + '.bak') -Force -ErrorAction SilentlyContinue
}
catch {
    Add-Result 'unexpected error' $false $_.Exception.Message
}
finally {
    try {
        if ($engine -and -not $engine.HasExited) { Stop-Process -Id $engine.Id -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 500
        Get-Process -Name 'fakegame' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Remove-Item $smokeCfg -Force -ErrorAction SilentlyContinue
        Remove-Item ($smokeCfg + '.bak') -Force -ErrorAction SilentlyContinue
        Remove-Item $fakeDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    catch {
        Write-Host ('[cleanup] ' + $_.Exception.Message)
    }
}

try {
    $failed = @($results | Where-Object { -not $_.ok }).Count
    $total = $results.Count
    Write-Host ''
    Write-Host ('=== {0} passed, {1} failed ===' -f ($total - $failed), $failed)
    if ($failed -gt 0) { $exit = 1 } else { $exit = 0 }
}
catch {
    Write-Host ('[summary] ' + $_.Exception.Message)
    Write-Host $_.InvocationInfo.PositionMessage
    $exit = 1
}

exit $exit
