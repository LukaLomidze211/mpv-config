# Installs this mpv setup into %APPDATA%\mpv
#  - run install.bat (double-click), or in PowerShell:
#    irm https://github.com/LukaLomidze211/mpv-config/releases/latest/download/install.ps1 | iex
#  - your current mpv folder is backed up first (mpv-backup-<date> next to it)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$repoZip = "https://github.com/LukaLomidze211/mpv-config/releases/latest/download/mpv-config.zip"
$dest = Join-Path $env:APPDATA "mpv"

Write-Host ""
Write-Host "  mpv setup installer" -ForegroundColor Cyan
Write-Host ""

# where are the files? next to this script (unzipped release) - otherwise download the latest release
$src = $null
if ($PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot "scripts\uosc\main.lua"))) {
    $src = $PSScriptRoot
} else {
    Write-Host "  Downloading the latest version..."
    $tmp = Join-Path $env:TEMP ("mpv-config-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $zip = Join-Path $tmp "mpv-config.zip"
    Invoke-WebRequest -Uri $repoZip -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    $src = (Get-ChildItem -Path $tmp -Recurse -Filter "main.lua" | Where-Object { $_.FullName -like "*scripts\uosc\main.lua" } | Select-Object -First 1).Directory.Parent.Parent.FullName
}

# back up what's there now
if ((Test-Path $dest) -and (Get-ChildItem $dest -Force | Select-Object -First 1)) {
    $backup = Join-Path $env:APPDATA ("mpv-backup-" + (Get-Date -Format "yyyy-MM-dd_HH-mm-ss"))
    Copy-Item -Path $dest -Destination $backup -Recurse
    Write-Host "  Your old mpv folder was backed up to:" -ForegroundColor Yellow
    Write-Host "    $backup"
}

# copy the setup (your watch history / per-show settings in the folder are left alone)
New-Item -ItemType Directory -Force -Path $dest | Out-Null
foreach ($item in @("mpv.conf", "input.conf", "scripts", "script-opts", "fonts", "bin")) {
    Copy-Item -Path (Join-Path $src $item) -Destination $dest -Recurse -Force
}

# thumbnails need to know where mpv.exe is
$mpv = $null
$cmd = Get-Command mpv.exe -ErrorAction SilentlyContinue
if ($cmd) { $mpv = $cmd.Source }
if (-not $mpv) {
    $guesses = @("C:\mpv\mpv.exe", "$env:ProgramFiles\mpv\mpv.exe", "${env:ProgramFiles(x86)}\mpv\mpv.exe",
                 "$env:LOCALAPPDATA\Programs\mpv\mpv.exe", "$env:USERPROFILE\scoop\apps\mpv\current\mpv.exe")
    foreach ($g in $guesses) { if (Test-Path $g) { $mpv = $g; break } }
}
if (-not $mpv) {
    $found = Get-ChildItem -Path "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter mpv.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { $mpv = $found.FullName }
}
$tf = Join-Path $dest "script-opts\thumbfast.conf"
if ($mpv) {
    (Get-Content $tf) -replace '^mpv_path=.*', "mpv_path=$mpv" | Set-Content $tf
    Write-Host "  Found mpv: $mpv"
} else {
    (Get-Content $tf) -replace '^mpv_path=.*', "mpv_path=mpv" | Set-Content $tf
    Write-Host "  mpv.exe wasn't found. Install it from https://mpv.io/installation/ - if seek-bar" -ForegroundColor Yellow
    Write-Host "  thumbnails don't show afterwards, put its path in script-opts\thumbfast.conf (mpv_path=...)." -ForegroundColor Yellow
}

Write-Host ""
Write-Host "  Done! Open any video with mpv. Press H for all shortcuts, D for settings." -ForegroundColor Green
Write-Host ""
