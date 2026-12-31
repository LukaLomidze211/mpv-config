# Installs this mpv setup into %APPDATA%\mpv
#  - run install.bat (double-click), or in PowerShell:
#    irm https://raw.githubusercontent.com/LukaLomidze211/mpv-config/main/install.ps1 | iex
#  - your current mpv folder is backed up first (mpv-backup-<date> next to it)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$repoZip = "https://github.com/LukaLomidze211/mpv-config/archive/refs/heads/main.zip"   # always the newest version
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
foreach ($item in @("mpv.conf", "input.conf", "scripts", "fonts", "bin", "assets")) {
    Copy-Item -Path (Join-Path $src $item) -Destination $dest -Recurse -Force
}
# settings files: the ones holding your keys / folders are kept if you already filled them in
New-Item -ItemType Directory -Force -Path (Join-Path $dest "script-opts") | Out-Null
$keep = @("subtrans.conf", "opensubs.conf", "trakt.conf", "lastwatched.conf")
foreach ($f in Get-ChildItem (Join-Path $src "script-opts")) {
    $to = Join-Path $dest ("script-opts\" + $f.Name)
    if (($keep -contains $f.Name) -and (Test-Path $to)) { continue }
    Copy-Item -Path $f.FullName -Destination $to -Force
}

# what's installed for the optional extras (see EXTRAS.md) - nothing breaks without them
function Have($name, $paths) {
    if (Get-Command $name -ErrorAction SilentlyContinue) { return $true }
    foreach ($p in $paths) { if (Test-Path $p) { return $true } }
    return $false
}
Write-Host ""
Write-Host "  Optional extras:" -ForegroundColor Cyan
$checks = @(
    @("mpv.exe",     @(),                                                    "mpv itself (https://mpv.io/installation)"),
    @("yt-dlp.exe",  @(),                                                    "YouTube and other links"),
    @("ffmpeg.exe",  @(),                                                    "built-in subtitles for sync / translate (or MKVToolNix)"),
    @("mkvextract.exe", @("$env:ProgramFiles\MKVToolNix\mkvextract.exe"),  "faster subtitle reading from MKV files"),
    @("streamlink.exe", @("$env:LOCALAPPDATA\Programs\Streamlink\bin\streamlink.exe", "$env:ProgramFiles\Streamlink\bin\streamlink.exe"), "Twitch live streams")
)
foreach ($c in $checks) {
    if (Have $c[0] $c[1]) { Write-Host ("    [ok]  " + $c[0] + " - " + $c[2]) -ForegroundColor Green }
    else { Write-Host ("    [--]  " + $c[0] + " - " + $c[2] + " (not found, see EXTRAS.md)") -ForegroundColor DarkGray }
}
$opts = Join-Path $dest "script-opts"
$keys = @(@("subtrans.conf", "gemini_key", "AI subtitle translation"), @("opensubs.conf", "api_key", "subtitle downloads"), @("trakt.conf", "client_id", "cast panel, posters, ratings"))
foreach ($k in $keys) {
    $line = Select-String -Path (Join-Path $opts $k[0]) -Pattern ("^" + $k[1] + "=(.+)$") -ErrorAction SilentlyContinue
    if ($line) { Write-Host ("    [ok]  " + $k[2]) -ForegroundColor Green }
    else { Write-Host ("    [--]  " + $k[2] + " - off until you add a free key (see EXTRAS.md)") -ForegroundColor DarkGray }
}

Write-Host ""
Write-Host "  Done! Open any video with mpv. Press H for all shortcuts, D for settings, Ctrl+H for the home screen." -ForegroundColor Green
Write-Host ""
