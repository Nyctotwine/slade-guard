#Requires -Version 5.1
<#
    Module: shutdown
    Nightly alarm + forced shutdown window.

    The alarm cannot be played by the engine: it runs as SYSTEM in session 0, so
    audio would go nowhere. Instead this module keeps a daily scheduled task that
    runs in the interactive user session and calls "<client>.exe --play <file>".
#>

$script:ShutState = @{
    InWindow    = $false
    ShutdownAt  = [datetime]::MinValue
    AlarmTask   = 'unknown'
    AlarmUser   = ''
    NextSync    = [datetime]::MinValue
    ConfigKey   = ''
}

$TaskName = 'SladeGuardAlarm'
$Schtasks = Join-Path $env:WINDIR 'System32\schtasks.exe'

function Get-InteractiveUser {
    try {
        $p = Get-CimInstance -ClassName Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if (-not $p) { return '' }
        $owner = Invoke-CimMethod -InputObject $p -MethodName GetOwner -ErrorAction SilentlyContinue
        if (-not $owner -or -not $owner.User) { return '' }
        if ($owner.Domain) { return ($owner.Domain + '\' + $owner.User) }
        return [string]$owner.User
    } catch { return '' }
}

function Get-ClientExePath {
    return (Join-Path $GuardRoot 'slade-guard.exe')
}

function Sync-AlarmTask {
    param($M, [switch]$Force)

    $st = $script:ShutState
    $alarm = $M.alarm
    $want = [bool]($M.enabled -and $alarm.enabled)
    $exe = Get-ClientExePath
    $key = '{0}|{1}|{2}|{3}|{4}' -f $want, $alarm.time, $alarm.ringSeconds, $alarm.sound, (Test-Path $exe)
    if (-not $Force -and $key -eq $st.ConfigKey -and (Get-Date) -lt $st.NextSync) { return }
    $st.ConfigKey = $key
    $st.NextSync = (Get-Date).AddMinutes(1)

    if (-not $want) {
        $null = & $Schtasks /Delete /F /TN $TaskName 2>&1
        $st.AlarmTask = 'disabled'
        return
    }
    if (-not (Test-Path $exe)) {
        $st.AlarmTask = 'client-exe-missing'
        Write-Log 'alarm task skipped: client exe not built yet' 'WARN'
        return
    }
    $user = Get-InteractiveUser
    if (-not $user) {
        $st.AlarmTask = 'no-session'
        return
    }
    $st.AlarmUser = $user

    $sound = Resolve-GuardPath ([string]$alarm.sound)
    if ($sound -and -not (Test-Path -LiteralPath $sound)) {
        $st.AlarmTask = 'sound-missing'
        Write-Log ('alarm task skipped: sound not found: {0}' -f $sound) 'WARN'
        return
    }

    $sec = 120
    if ($alarm.ringSeconds) { $sec = [int]$alarm.ringSeconds }
    $tr = '"{0}" --play "{1}" --seconds {2}' -f $exe, $sound, $sec
    $out = & $Schtasks /Create /F /TN $TaskName /SC DAILY /ST ([string]$alarm.time) /RU $user /IT /TR $tr 2>&1
    if ($LASTEXITCODE -eq 0) {
        $st.AlarmTask = 'ready'
        Write-Log ('alarm task set: {0} daily at {1} as {2}' -f $TaskName, $alarm.time, $user) 'ACTION'
    }
    else {
        $st.AlarmTask = 'error'
        Write-Log ('alarm task create failed: {0}' -f ($out -join ' ')) 'ERROR'
    }
}

@{
    Id    = 'shutdown'
    Title = '自动关机'

    Initialize = {
        param($M, $Cfg)
        $script:ShutState.InWindow = $false
        $script:ShutState.NextSync = [datetime]::MinValue
        $script:ShutState.ConfigKey = ''
        # drop the pre-rename task if it is still around
        $null = & $Schtasks /Delete /F /TN 'GuardAlarm' 2>&1
        if ($M) { Sync-AlarmTask -M $M -Force }
    }

    Validate = {
        param($M, $Cfg)
        $errs = @()
        if (-not (Test-TimeString ([string]$M.alarm.time))) {
            $errs += [pscustomobject]@{ field = 'alarm.time'; code = 'bad_time'; message = 'time must be HH:mm' }
        }
        if (-not (Test-TimeString ([string]$M.shutdown.start))) {
            $errs += [pscustomobject]@{ field = 'shutdown.start'; code = 'bad_time'; message = 'time must be HH:mm' }
        }
        if (-not (Test-TimeString ([string]$M.shutdown.end))) {
            $errs += [pscustomobject]@{ field = 'shutdown.end'; code = 'bad_time'; message = 'time must be HH:mm' }
        }
        $ring = 0
        if (-not [int]::TryParse([string]$M.alarm.ringSeconds, [ref]$ring) -or $ring -lt 1 -or $ring -gt 3600) {
            $errs += [pscustomobject]@{ field = 'alarm.ringSeconds'; code = 'bad_range'; message = 'ring seconds must be 1-3600' }
        }
        $sound = Resolve-GuardPath ([string]$M.alarm.sound)
        if ($M.alarm.enabled -and $sound -and -not (Test-Path -LiteralPath $sound)) {
            $errs += [pscustomobject]@{ field = 'alarm.sound'; code = 'missing_file'; message = 'sound file not found' }
        }
        return $errs
    }

    Tick = {
        param($M, $Cfg, $Now)
        if (-not $M.enabled) { return }
        Sync-AlarmTask -M $M

        $st = $script:ShutState
        $inWindow = Test-InRange -Now $Now -Start ([string]$M.shutdown.start) -End ([string]$M.shutdown.end)
        $st.InWindow = $inWindow

        if ($inWindow -and $M.shutdown.enabled) {
            if (($Now - $st.ShutdownAt).TotalMinutes -gt 3) {
                $st.ShutdownAt = $Now
                Write-Log 'shutdown window active, shutting down' 'ACTION'
                & shutdown.exe /s /t 0
            }
        }
    }

    State = {
        param($M, $Cfg)
        $st = $script:ShutState
        $nextAlarm = $null
        if ($M.enabled -and $M.alarm.enabled -and (Test-TimeString ([string]$M.alarm.time))) {
            $nextAlarm = (Get-Date).Date.Add([TimeSpan]::Parse([string]$M.alarm.time))
            if ($nextAlarm -le (Get-Date)) { $nextAlarm = $nextAlarm.AddDays(1) }
        }
        return [ordered]@{
            inWindow   = [bool]$st.InWindow
            nextAlarm  = if ($nextAlarm) { $nextAlarm.ToString('yyyy-MM-dd HH:mm') } else { $null }
            alarmTask  = $st.AlarmTask
            alarmUser  = $st.AlarmUser
            sound      = [string]$M.alarm.sound
            ringSeconds = [int]$M.alarm.ringSeconds
        }
    }

    Action = {
        param($M, $Cfg, $Name, $Payload)
        switch ($Name) {
            'testShutdown' {
                & shutdown.exe /s /t 60
                return 'shutdown in 60s'
            }
            'cancelShutdown' {
                & shutdown.exe /a 2>&1 | Out-Null
                return 'cancelled'
            }
            'testAlarm' {
                Sync-AlarmTask -M $M -Force
                $null = & $Schtasks /Run /TN $TaskName 2>&1
                if ($LASTEXITCODE -eq 0) { return 'alarm task triggered' }
                return ('alarm task not available: ' + $script:ShutState.AlarmTask)
            }
            'syncAlarm' {
                Sync-AlarmTask -M $M -Force
                return $script:ShutState.AlarmTask
            }
        }
        throw "unknown action: $Name"
    }
}
