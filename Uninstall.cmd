@echo off
setlocal
title Guard - Uninstall
cd /d "%~dp0"

fltmc >nul 2>&1
if errorlevel 1 (
    echo [*] Administrator privileges required - requesting UAC...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -ErrorAction Stop } catch { Write-Host ''; Write-Host '[!] Elevation failed or was cancelled:' $_.Exception.Message -ForegroundColor Red; Read-Host 'Press Enter to close' }"
    exit /b
)

echo [*] Running Uninstall.ps1 ...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Uninstall.ps1" -NoPause %*
set "RC=%errorlevel%"
rem release the handle on the program folder so a purge can delete it
cd /d "%TEMP%"

echo.
if not "%RC%"=="0" (
    echo [!] UNINSTALL FAILED  ^(exit code %RC%^)
    echo [!] Full output saved to: %~dp0Uninstall.log
) else (
    echo [*] UNINSTALL OK
)
echo.
echo ---- press any key to close ----
pause >nul
exit /b %RC%
