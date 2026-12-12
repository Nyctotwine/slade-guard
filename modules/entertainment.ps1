#Requires -Version 5.1
<#
    Module: entertainment
    Blocks the selected games (path + name + IFEO) and the configured websites
    (hosts) inside the shared schedule window.

    Contract (returned to GuardCore):
        Id, Title, Initialize, Validate, Tick, State, Action
#>

$script:EntState = @{
    Blocked      = $null
    Kills        = 0
    KillDate     = (Get-Date).Date
    Matched      = @()
    MatchAt      = [datetime]::MinValue
    HostsBlocked = $false
    IfeoActive   = $false
}

function Get-EntRules {
    param($M)
    $dirs = @()
    $names = @()
    $exeNames = @()
    $appExes = @()
    foreach ($g in @($M.games)) {
        if (-not $g -or -not $g.enabled -or -not $g.dir) { continue }
        $dirs += ([string]$g.dir).TrimEnd('\')
        if ($g.exe) { $names += ([string]$g.exe).ToLowerInvariant(); $exeNames += [string]$g.exe }
    }
    foreach ($a in @($M.apps)) {
        if (-not $a -or -not $a.enabled -or -not $a.dir) { continue }
        if ($a.exe) {
            $appExes += (Join-Path ([string]$a.dir) ([string]$a.exe))
            $names += ([string]$a.exe).ToLowerInvariant()
            $exeNames += [string]$a.exe
        }
    }
    foreach ($n in @($M.processNames)) {
        if ($n) { $names += ([string]$n).ToLowerInvariant(); $exeNames += [string]$n }
    }
    if ($M.killLaunchers) {
        foreach ($n in @($M.launchers)) { if ($n) { $names += ([string]$n).ToLowerInvariant(); $exeNames += [string]$n } }
    }
    return [pscustomobject]@{
        Dirs     = $dirs
        Names    = $names
        ExeNames = @($exeNames | Select-Object -Unique)
        AppExes  = @($appExes)
        Exclude  = @($M.exclude)
    }
}

function Get-EntMatched {
    param($M, [switch]$Force)
    $st = $script:EntState
    if (-not $Force -and ((Get-Date) - $st.MatchAt).TotalSeconds -lt 3) { return $st.Matched }
    $rules = Get-EntRules -M $M
    $st.Matched = @(Get-TargetProcesses -Dirs $rules.Dirs -Names $rules.Names -Exclude $rules.Exclude -ExePaths $rules.AppExes)
    $st.MatchAt = Get-Date
    return $st.Matched
}

function Set-EntBlockState {
    param($M, [bool]$Blocked)
    $st = $script:EntState
    if ($M.web.enabled) {
        try {
            Set-HostsBlock -Enabled $Blocked -Web $M.web
            $st.HostsBlocked = $Blocked
            Write-Log ('hosts block -> {0}' -f $Blocked)
        } catch {
            Write-Log ('hosts write failed (admin rights needed): {0}' -f $_.Exception.Message) 'ERROR'
        }
    }
    if ($M.antiLaunch) {
        $rules = Get-EntRules -M $M
        try {
            Set-LaunchBlock -Enabled $Blocked -ExeNames $rules.ExeNames
            $st.IfeoActive = $Blocked
            Write-Log ('launch block -> {0}' -f $Blocked)
        } catch {
            Write-Log ('IFEO write failed: {0}' -f $_.Exception.Message) 'ERROR'
        }
    }
}

function Invoke-EntKill {
    param($M)
    $st = $script:EntState
    if ((Get-Date).Date -ne $st.KillDate) { $st.KillDate = (Get-Date).Date; $st.Kills = 0 }
    $hits = @(Get-EntMatched -M $M -Force)
    $count = 0
    foreach ($t in $hits) {
        try {
            Stop-Process -Id $t.Id -Force -ErrorAction Stop
            $count++
            $st.Kills++
            $st.MatchAt = [datetime]::MinValue
            Write-Log ('blocked {0} (pid {1}, {2})' -f $t.Name, $t.Id, $t.Reason) 'KILL'
        } catch {
            Write-Log ('cannot kill {0} (pid {1}): {2}' -f $t.Name, $t.Id, $_.Exception.Message) 'ERROR'
        }
    }
    return $count
}

@{
    Id    = 'entertainment'
    Title = '娱乐管制'

    Initialize = {
        param($M, $Cfg)
        $script:EntState = @{
            Blocked      = $null
            Kills        = 0
            KillDate     = (Get-Date).Date
            Matched      = @()
            MatchAt      = [datetime]::MinValue
            HostsBlocked = [bool](Test-HostsBlocked)
            IfeoActive   = $false
        }
    }

    Validate = {
        param($M, $Cfg)
        $errs = @()
        if ($null -eq $M.antiLaunch) { $errs += [pscustomobject]@{ field = 'antiLaunch'; code = 'missing'; message = 'antiLaunch flag required' } }
        foreach ($g in @($M.games)) {
            if (-not $g) { continue }
            if ([string]::IsNullOrWhiteSpace([string]$g.dir)) {
                $errs += [pscustomobject]@{ field = 'games'; code = 'game_no_dir'; message = 'game entry is missing its folder' }
            }
        }
        foreach ($a in @($M.apps)) {
            if (-not $a) { continue }
            if ([string]::IsNullOrWhiteSpace([string]$a.dir)) {
                $errs += [pscustomobject]@{ field = 'apps'; code = 'app_no_dir'; message = 'app entry is missing its folder' }
            }
        }
        foreach ($d in @($M.web.domains)) {
            if ([string]::IsNullOrWhiteSpace([string]$d)) {
                $errs += [pscustomobject]@{ field = 'web.domains'; code = 'empty_domain'; message = 'domain cannot be empty' }
            }
            elseif ([string]$d -notmatch '^[A-Za-z0-9\.\-]+$') {
                $errs += [pscustomobject]@{ field = 'web.domains'; code = 'bad_domain'; message = "invalid domain: $d" }
            }
        }
        return $errs
    }

    Tick = {
        param($M, $Cfg, $Now)
        $st = $script:EntState
        $want = [bool]($M.enabled -and (Test-InWindow -Schedule $Cfg.schedule -Now $Now) -and -not (Test-OverrideActive -Cfg $Cfg -Now $Now))

        if ($want -ne $st.Blocked) {
            Set-EntBlockState -M $M -Blocked $want
            $st.Blocked = $want
            if ($want) { Write-Log 'entertainment: entered block window' } else { Write-Log 'entertainment: left block window' }
        }
        if ($want) { [void](Invoke-EntKill -M $M) }
        else { $null = Get-EntMatched -M $M }
    }

    State = {
        param($M, $Cfg)
        $st = $script:EntState
        $rules = Get-EntRules -M $M
        $matched = @(Get-EntMatched -M $M)
        $gamesEnabled = @($M.games | Where-Object { $_ -and $_.enabled }).Count
        $appsEnabled = @($M.apps | Where-Object { $_ -and $_.enabled }).Count
        return [ordered]@{
            blocked      = [bool]$st.Blocked
            killsToday   = $st.Kills
            matched      = @($matched | ForEach-Object { [ordered]@{ name = $_.Name; pid = $_.Id; reason = $_.Reason } })
            hostsBlocked = [bool](Test-HostsBlocked)
            ifeoActive   = [bool]$st.IfeoActive
            gamesEnabled = $gamesEnabled
            appsEnabled = $appsEnabled
            domains      = @($M.web.domains).Count
            antiLaunch   = [bool]$M.antiLaunch
        }
    }

    Action = {
        param($M, $Cfg, $Name, $Payload)
        switch ($Name) {
            'unblockNow' {
                Set-EntBlockState -M $M -Blocked $false
                $script:EntState.Blocked = $false
                return 'hosts and launch blocks removed'
            }
            'killNow' {
                $n = Invoke-EntKill -M $M
                return ('killed {0}' -f $n)
            }
            'refreshMatch' {
                $null = Get-EntMatched -M $M -Force
                return 'ok'
            }
        }
        throw "unknown action: $Name"
    }
}
