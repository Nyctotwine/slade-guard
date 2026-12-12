@echo off
setlocal
title Guard - Install
cd /d "%~dp0"

fltmc >nul 2>&1
if errorlevel 1 (
    echo [*] Administrator privileges required - requesting UAC...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -ErrorAction Stop } catch { Write-Host ''; Write-Host '[!] Elevation failed or was cancelled:' $_.Exception.Message -ForegroundColor Red; Read-Host 'Press Enter to close' }"
    exit /b
)

echo [*] Running Install.ps1 ...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install.ps1" -NoPause
set "RC=%errorlevel%"

echo.
if not "%RC%"=="0" (
    echo [!] INSTALL FAILED  ^(exit code %RC%^)
    echo [!] Full output saved to: %~dp0Install.log
) else (
    echo [*] INSTALL OK
    echo [*] Full output saved to: %~dp0Install.log
)
echo.
echo ---- press any key to close ----
pause >nul
exit /b %RC%
