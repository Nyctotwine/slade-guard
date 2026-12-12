#Requires -Version 5.1
<#
    Builds the Guard desktop client with the MSBuild that ships with the .NET
    Framework (no SDK, no NuGet). Produces <root>\个人监控.exe.
#>
[CmdletBinding()]
param([switch]$Clean)

$ErrorActionPreference = 'Stop'
$src = Join-Path $PSScriptRoot 'src'
$ico = Join-Path $src 'app.ico'
$msbuild = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\MSBuild.exe'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (-not (Test-Path $msbuild)) { throw "MSBuild not found: $msbuild" }
if (-not (Test-Path $csc)) { throw "csc not found: $csc" }

# ---------------------------------------------------------------- icon --------
function New-AppIcon {
    param([string]$Source, [string]$Target)
    Add-Type -AssemblyName System.Drawing
    $img = [System.Drawing.Image]::FromFile($Source)
    $size = 256
    $bmp = New-Object System.Drawing.Bitmap($size, $size)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.DrawImage($img, 0, 0, $size, $size)
    $g.Dispose()
    $img.Dispose()

    $icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    $fs = [System.IO.File]::Create($Target)
    $icon.Save($fs)
    $fs.Close()
    $icon.Dispose()
    $bmp.Dispose()
}

$logo = Join-Path $PSScriptRoot 'assets\logo.png'
if (-not (Test-Path $ico) -or ((Get-Item $ico).LastWriteTime -lt (Get-Item $logo).LastWriteTime)) {
    Write-Host '[build] generating app.ico from assets\logo.png'
    New-AppIcon -Source $logo -Target $ico
}
# --------------------------------------------------------------- build --------
$proj = Join-Path $src 'Guard.csproj'
if ($Clean) { Remove-Item (Join-Path $src 'bin') -Recurse -Force -ErrorAction SilentlyContinue }

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$log = & $msbuild $proj /nologo /v:minimal /p:Configuration=Release /p:TargetFrameworkVersion=v4.8 2>&1
$sw.Stop()

$errors = @($log | Where-Object { $_ -match ': error ' })
if ($errors.Count -gt 0) {
    $errors | ForEach-Object { Write-Host $_ -ForegroundColor Red }
    throw ("build failed with {0} error(s)" -f $errors.Count)
}

$exe = Join-Path $src 'bin\SladeGuard.exe'
if (-not (Test-Path $exe)) { throw "missing output: $exe" }

$target = Join-Path $PSScriptRoot 'slade-guard.exe'
Copy-Item $exe $target -Force
Remove-Item (Join-Path $PSScriptRoot '个人监控.exe') -Force -ErrorAction SilentlyContinue
$info = Get-Item $target
$uninstSrc = Join-Path $src 'Uninstaller.cs'
$uninstOut = Join-Path $PSScriptRoot 'uninstall.exe'
$wpfRoot = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\WPF'
$uninstArgs = @(
    '/nologo', '/target:winexe', '/platform:anycpu',
    ('/out:' + $uninstOut),
    ('/win32icon:' + $ico),
    ('/r:' + (Join-Path $wpfRoot 'PresentationFramework.dll')),
    ('/r:' + (Join-Path $wpfRoot 'PresentationCore.dll')),
    ('/r:' + (Join-Path $wpfRoot 'WindowsBase.dll')),
    ('/r:' + (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\System.Xaml.dll')),
    $uninstSrc
)
$uninstLog = & $csc @uninstArgs 2>&1
$uninstErrors = @($uninstLog | Where-Object { $_ -match ': error ' })
if ($uninstErrors.Count -gt 0) {
    $uninstErrors | ForEach-Object { Write-Host $_ -ForegroundColor Red }
    throw 'uninstaller build failed'
}

Write-Host ('[build] ok in {0:N1}s  ->  {1}  ({2:N0} KB)' -f $sw.Elapsed.TotalSeconds, $target, ($info.Length / 1KB))
Write-Host ('[build] uninstaller -> {0}  ({1:N0} KB)' -f $uninstOut, ((Get-Item $uninstOut).Length / 1KB))
