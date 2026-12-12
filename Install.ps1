#Requires -Version 5.1
<#
    Guard installer.
      1. registers scheduled task "GuardCore" (SYSTEM, startup + logon, auto restart)
      2. disables browser DNS-over-HTTPS so the hosts block actually works
      3. creates a desktop shortcut to the native client
      4. retires the old GameGuard task and NightRoutine autostart (unless -KeepOld)

    Run Install.cmd (double-click). Everything is also written to Install.log.
#>
[CmdletBinding()]
param(
    [switch]$NoDoHPolicy,
    [switch]$NoStart,
    [switch]$KeepOld,
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'
$here      = $PSScriptRoot
$logFile   = Join-Path $here 'Install.log'
$core      = Join-Path $here 'GuardCore.ps1'
$config    = Join-Path $here 'config.json'
$client    = Join-Path $here 'slade-guard.exe'
$taskName  = 'SladeGuard'
$exitCode  = 0

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin -and $env:GUARD_NO_ELEVATE -ne '1') {
    Write-Host '[*] Not running elevated - relaunching with UAC prompt...'
    try {
        $pwshExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $elevArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath))
        Start-Process -FilePath $pwshExe -ArgumentList $elevArgs -Verb RunAs -ErrorAction Stop
        exit 0
    }
    catch {
        Write-Host ''
        Write-Host ('[!] Elevation failed or was cancelled: {0}' -f $_.Exception.Message) -ForegroundColor Red
        if (-not $NoPause) { Read-Host 'Press Enter to close' }
        exit 1
    }
}

try { Start-Transcript -Path $logFile -Append -Force | Out-Null } catch { }

try {
    Write-Host ''
    Write-Host ('=== Guard install started {0} ===' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    Write-Host ('Folder  : {0}' -f $here)
    Write-Host ('Elevated: {0}' -f $isAdmin)

    if (-not (Test-Path $core)) { throw "Missing $core" }
    if (-not (Test-Path $config)) {
        $example = Join-Path $here 'config.example.json'
        if (-not (Test-Path $example)) { throw "Missing $config and $example" }
        Copy-Item $example $config -Force
        Write-Host '[OK] config.json created from config.example.json'
    }
    if (-not (Test-Path $client)) {
        Write-Host '[*] client exe missing, building...'
        & (Join-Path $here 'build.ps1')
        if (-not (Test-Path $client)) { throw "Missing $client" }
    }
    $null = Get-Content -Path $config -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-Host '[OK] config.json parsed'

    # stop ad-hoc instances so the scheduled task owns the daemon
    $running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*-File*GuardCore*' -and $_.CommandLine -notlike '*-Command*' })
    foreach ($p in $running) {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
        Write-Host ("[OK] stopped ad-hoc daemon pid {0}" -f $p.ProcessId)
    }
    Start-Sleep -Milliseconds 500

    $powerShellExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argument = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $core

    $action = New-ScheduledTaskAction -Execute $powerShellExe -Argument $argument -WorkingDirectory $here
    $triggers = @(
        (New-ScheduledTaskTrigger -AtStartup),
        (New-ScheduledTaskTrigger -AtLogOn)
    )
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -RestartCount 999 `
        -RestartInterval (New-TimeSpan -Minutes 1) `
        -ExecutionTimeLimit ([TimeSpan]::Zero)

    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $triggers -Principal $principal `
        -Settings $settings -Description 'Guard enforcement daemon: blocks selected games/sites in schedule, night shutdown.' `
        -Force -ErrorAction Stop | Out-Null
    if (-not (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue)) {
        throw "Scheduled task '$taskName' was NOT created. Run Install.cmd and accept the UAC prompt."
    }
    Write-Host ("[OK] scheduled task '{0}' registered (SYSTEM, startup + logon, auto-restart)" -f $taskName)

    if (-not $NoDoHPolicy) {
        foreach ($p in @(
                @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'DnsOverHttpsMode'; Value = 'off' },
                @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'DnsOverHttpsMode'; Value = 'off' })) {
            if (-not (Test-Path $p.Path)) { New-Item -Path $p.Path -Force | Out-Null }
            Set-ItemProperty -Path $p.Path -Name $p.Name -Value $p.Value -Type String
            Write-Host ("[OK] DoH disabled: {0}\{1}" -f $p.Path, $p.Name)
        }
        $ff = 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS'
        if (-not (Test-Path $ff)) { New-Item -Path $ff -Force | Out-Null }
        Set-ItemProperty -Path $ff -Name 'Enabled' -Value 0 -Type DWord
        Write-Host ("[OK] DoH disabled: {0}\Enabled" -f $ff)
    }

    if (-not $NoStart) {
        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
        $task = $null
        for ($i = 0; $i -lt 12; $i++) {
            Start-Sleep -Milliseconds 500
            $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($task.State -eq 'Running') { break }
        }
        $info = $task | Get-ScheduledTaskInfo
        Write-Host ("[OK] task state {0}, last result {1}" -f $task.State, $info.LastTaskResult)
        if ($task.State -ne 'Running') { Write-Host '[!] task is not running - check Guard.log' -ForegroundColor Yellow }
    }

    # desktop shortcut
    $desktop = [Environment]::GetFolderPath('Desktop')
    $lnkPath = Join-Path $desktop 'Slade Guard.lnk'
    $wsh = New-Object -ComObject WScript.Shell
    $lnk = $wsh.CreateShortcut($lnkPath)
    $lnk.TargetPath = $client
    $lnk.Arguments = ''
    $lnk.WorkingDirectory = $here
    $lnk.IconLocation = $client
    $lnk.Description = 'Slade Guard - 游戏与网页封锁 + 定时关机'
    $lnk.Save()
    Write-Host ("[OK] desktop shortcut: {0}" -f $lnkPath)

    if (-not $KeepOld) {
        foreach ($legacy in @('GameGuard', 'GuardCore', 'GuardAlarm')) {
            $old = Get-ScheduledTask -TaskName $legacy -ErrorAction SilentlyContinue
            if ($old) {
                Stop-ScheduledTask -TaskName $legacy -ErrorAction SilentlyContinue
                Unregister-ScheduledTask -TaskName $legacy -Confirm:$false
                Write-Host ("[OK] retired legacy task {0}" -f $legacy)
            }
        }
        $nr = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -like '*NightRoutine.ps1*' })
        foreach ($p in $nr) {
            Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
            Write-Host ("[OK] stopped NightRoutine pid {0}" -f $p.ProcessId)
        }
        $startup = [Environment]::GetFolderPath('Startup')
        foreach ($f in @(Get-ChildItem -Path $startup -Filter *.lnk -ErrorAction SilentlyContinue)) {
            try {
                $t = $wsh.CreateShortcut($f.FullName).TargetPath
                $a = $wsh.CreateShortcut($f.FullName).Arguments
                if ("$t $a" -like '*NightRoutine*') {
                    Remove-Item -Path $f.FullName -Force
                    Write-Host ("[OK] removed startup entry: {0}" -f $f.Name)
                }
            } catch { }
        }
    }


    # appear in Windows "Apps & features"
    $uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SladeGuard'
    if (-not (Test-Path $uninstallKey)) { New-Item -Path $uninstallKey -Force | Out-Null }
    $uninstaller = Join-Path $here 'uninstall.exe'
    Set-ItemProperty -Path $uninstallKey -Name 'DisplayName' -Value 'Slade Guard'
    Set-ItemProperty -Path $uninstallKey -Name 'DisplayVersion' -Value '2.0'
    Set-ItemProperty -Path $uninstallKey -Name 'Publisher' -Value 'Slade Guard'
    Set-ItemProperty -Path $uninstallKey -Name 'InstallLocation' -Value $here
    Set-ItemProperty -Path $uninstallKey -Name 'DisplayIcon' -Value ($client + ',0')
    Set-ItemProperty -Path $uninstallKey -Name 'UninstallString' -Value ('"' + $uninstaller + '"')
    Set-ItemProperty -Path $uninstallKey -Name 'QuietUninstallString' -Value ('"' + $uninstaller + '"')
    Set-ItemProperty -Path $uninstallKey -Name 'NoModify' -Value 1 -Type DWord
    Set-ItemProperty -Path $uninstallKey -Name 'NoRepair' -Value 1 -Type DWord
    Set-ItemProperty -Path $uninstallKey -Name 'InstallDate' -Value (Get-Date -Format 'yyyyMMdd')
    Write-Host ('[OK] registered in Apps & features: {0}' -f $uninstallKey)
    Write-Host ''
    Write-Host '[i] The daemon keeps enforcing after the client window is closed.'
    Write-Host '[i] Open the client with the desktop shortcut "个人监控".'
    Write-Host '=== Guard install finished OK ==='
}
catch {
    $exitCode = 1
    Write-Host ''
    Write-Host '[!] INSTALL FAILED' -ForegroundColor Red
    Write-Host ($_ | Out-String)
    Write-Host ('[!] Details written to {0}' -f $logFile) -ForegroundColor Red
}
finally {
    try { Stop-Transcript | Out-Null } catch { }
}

if (-not $NoPause) {
    Write-Host ''
    Read-Host 'Press Enter to close'
}

exit $exitCode
