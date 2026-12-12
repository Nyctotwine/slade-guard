#Requires -Version 5.1
<#
    Guard uninstaller: stops and removes the GuardCore scheduled task, drops the
    hosts block and IFEO launch blocks, removes DoH policies and the desktop
    shortcut. Config, logs and the folder itself are left untouched.
#>
[CmdletBinding()]
param(
    [switch]$NoPause,
    [switch]$Purge
)

$ErrorActionPreference = 'Stop'
$here     = $PSScriptRoot
$logFile  = Join-Path $here 'Uninstall.log'
$core     = Join-Path $here 'GuardCore.ps1'
$taskName = 'SladeGuard'
$exitCode = 0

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
        Write-Host ('[!] Elevation failed or was cancelled: {0}' -f $_.Exception.Message) -ForegroundColor Red
        if (-not $NoPause) { Read-Host 'Press Enter to close' }
        exit 1
    }
}

try { Start-Transcript -Path $logFile -Append -Force | Out-Null } catch { }

try {
    Write-Host ('=== Guard uninstall started {0} ===' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))

    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task) {
        Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        Write-Host "[OK] scheduled task '$taskName' removed"
    }
    else {
        Write-Host "[--] scheduled task '$taskName' was not registered"
    }

    foreach ($legacy in @('GuardCore', 'GuardAlarm')) {
        $t = Get-ScheduledTask -TaskName $legacy -ErrorAction SilentlyContinue
        if ($t) {
            Unregister-ScheduledTask -TaskName $legacy -Confirm:$false
            Write-Host ("[OK] legacy task removed: {0}" -f $legacy)
        }
    }

    $alarm = Get-ScheduledTask -TaskName 'SladeGuardAlarm' -ErrorAction SilentlyContinue
    if ($alarm) {
        Unregister-ScheduledTask -TaskName 'SladeGuardAlarm' -Confirm:$false
        Write-Host '[OK] alarm task removed'
    }
    $running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*-File*GuardCore*' -and $_.CommandLine -notlike '*-Command*' })
    foreach ($p in $running) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }

    if (Test-Path $core) { & $core -Unblock }

    foreach ($p in @(
            @{ Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; Name = 'DnsOverHttpsMode'; Value = 'off' },
            @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; Name = 'DnsOverHttpsMode'; Value = 'off' })) {
        $v = (Get-ItemProperty -Path $p.Path -Name $p.Name -ErrorAction SilentlyContinue).$($p.Name)
        if ($v -eq $p.Value) {
            Remove-ItemProperty -Path $p.Path -Name $p.Name
            Write-Host ("[OK] DoH policy removed: {0}\{1}" -f $p.Path, $p.Name)
        }
    }
    $ff = 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS'
    $v = (Get-ItemProperty -Path $ff -Name 'Enabled' -ErrorAction SilentlyContinue).Enabled
    if ($v -eq 0) {
        Remove-ItemProperty -Path $ff -Name 'Enabled'
        Write-Host '[OK] DoH policy removed: Firefox\DNSOverHTTPS\Enabled'
    }

    $desktop = [Environment]::GetFolderPath('Desktop')
    $wsh = New-Object -ComObject WScript.Shell
    foreach ($f in @(Get-ChildItem -Path $desktop -Filter *.lnk -ErrorAction SilentlyContinue)) {
        try {
            $sc = $wsh.CreateShortcut($f.FullName)
            if ($sc.WorkingDirectory -and ($sc.WorkingDirectory.TrimEnd('\') -ieq $here.TrimEnd('\'))) {
                Remove-Item -Path $f.FullName -Force
                Write-Host ("[OK] desktop shortcut removed: {0}" -f $f.Name)
            }
        } catch { }
    }

    if (Test-Path (Join-Path $here 'override.txt')) { Remove-Item (Join-Path $here 'override.txt') -Force }

    if ($Purge) {
        Remove-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SladeGuard' -Force -ErrorAction SilentlyContinue
        Write-Host '[OK] purge requested: removing cache, logs, config, then the program folder'
        foreach ($item in @('cache', 'SladeGuard.log', 'SladeGuard.log.1', 'Guard.log', 'slade-guard.pid',
                            'token.txt', 'config.json', 'config.json.bak', '_smoke.log', '_smoke.log.out',
                            'override.txt', 'Install.log', 'Uninstall.log')) {
            $path = Join-Path $here $item
            if (Test-Path -LiteralPath $path) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $script = 'for ($i=0; $i -lt 20; $i++) { Start-Sleep -Seconds 1; ' +
                  'try { Remove-Item -LiteralPath ''' + $here + ''' -Recurse -Force -ErrorAction Stop } catch { } ' +
                  'if (-not (Test-Path -LiteralPath ''' + $here + ''')) { break } }'
        Start-Process -FilePath $ps -WorkingDirectory $env:TEMP -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-Command', $script)
        Write-Host '[OK] program folder will be removed in a few seconds'
        $NoPause = $true
    }
    Write-Host '=== Guard uninstall finished OK (folder kept) ==='
}
catch {
    $exitCode = 1
    Write-Host ''
    Write-Host '[!] UNINSTALL FAILED' -ForegroundColor Red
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
