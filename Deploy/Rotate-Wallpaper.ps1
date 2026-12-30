<#
  Rotate-Wallpaper.ps1 - picks a new wallpaper and applies it for the signed-in user.
  Installed by Start-Deploy.ps1 as a scheduled task (at sign-in and every N hours).

  Sources (rotator.json "sources"): chromecast, art, bing, folder. A random order is tried until one works,
  so a dead link or no internet falls through to the next source (folder last, as the offline fallback).
    chromecast  github.com/dconnolly/Chromecast-Backgrounds list (old, many dead links, so it retries)
    art         Art Institute of Chicago public-domain paintings (api.artic.edu)
    bing        Bing's daily image feed (unofficial, widely used for personal wallpapers)
    folder      a random picture from a folder on this machine

  -NoApply  fetch and pick, but do not change the wallpaper (used by the tests).
  Keep this file ASCII only (Windows PowerShell 5.1 reads BOM-less files as ANSI).
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',   # default ProgramData\W11PPI\rotator.json ($PSScriptRoot is empty in param defaults under -File)
    [string]$CacheDir   = '',   # default %LOCALAPPDATA%\W11PPI
    [switch]$NoApply
)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $env:ProgramData 'W11PPI\rotator.json' }
if (-not $CacheDir)   { $CacheDir   = Join-Path $env:LOCALAPPDATA 'W11PPI' }
New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
Add-Type -AssemblyName System.Drawing
$LogPath = Join-Path $CacheDir 'rotate.log'

function Write-RLog {
    param([string]$Message)
    $line = '{0} {1}' -f (Get-Date -Format 's'), $Message
    Add-Content -Path $LogPath -Value $line
    if ($NoApply) { Write-Host $line }
}

function Test-ImageFile {
    param([string]$Path, [int]$MinWidth = 1280, [int]$MinHeight = 720)
    $img = [System.Drawing.Image]::FromFile($Path)
    try { return ($img.Width -ge $MinWidth -and $img.Height -ge $MinHeight) } finally { $img.Dispose() }
}

function Save-Image {
    param([string]$Url, [string]$Dest, [int]$MinWidth = 1280, [int]$MinHeight = 720)
    $tmp = $Dest + '.part'
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $tmp -TimeoutSec 40
        if (-not (Test-ImageFile $tmp $MinWidth $MinHeight)) { throw 'image too small' }
        Move-Item -Path $tmp -Destination $Dest -Force
    } finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
}

function Get-FolderPick {
    param($Cfg)
    $folder = [string]$Cfg.folder
    if (-not $folder -or -not (Test-Path $folder)) { throw "folder not found: $folder" }
    $all = @(Get-ChildItem -Path $folder -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { @('.jpg', '.jpeg', '.png', '.bmp') -contains $_.Extension.ToLower() })
    if ($all.Count -eq 0) { throw "no pictures in $folder" }
    $f = $all | Get-Random
    return [pscustomobject]@{ Path = $f.FullName; Credit = 'local folder' }
}

function Get-ChromecastPick {
    param([string]$Dest)
    $cache = Join-Path $CacheDir 'chromecast.json'
    if (-not (Test-Path $cache) -or ((Get-Date) - (Get-Item $cache).LastWriteTime).TotalDays -gt 7) {
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 40 -OutFile $cache -Uri 'https://raw.githubusercontent.com/dconnolly/Chromecast-Backgrounds/master/backgrounds.json'
    }
    $raw = Get-Content $cache -Raw | ConvertFrom-Json
    $items = @()
    foreach ($x in $raw) { foreach ($y in @($x)) { $items += $y } }   # PowerShell 5.1 may hand the array back nested
    if ($items.Count -eq 0) { throw 'empty chromecast list' }
    foreach ($e in ($items | Get-Random -Count ([Math]::Min(15, $items.Count)))) {
        try { Save-Image -Url $e.url -Dest $Dest; return [pscustomobject]@{ Path = $Dest; Credit = "Photo by $($e.author) (Chromecast archive)" } }
        catch { Write-RLog "chromecast link skipped: $($_.Exception.Message)" }
    }
    throw 'no working chromecast link'
}

function Get-ArtPick {
    param([string]$Dest)
    $page = Get-Random -Minimum 1 -Maximum 150
    $u = "https://api.artic.edu/api/v1/artworks/search?query[term][is_public_domain]=true&limit=100&page=$page&fields=id,title,artist_display,image_id,thumbnail"
    $r = Invoke-RestMethod -UseBasicParsing -Uri $u -TimeoutSec 40
    $iiif = [string]$r.config.iiif_url
    $wide = @($r.data | Where-Object { $_.image_id -and $_.thumbnail -and $_.thumbnail.width -ge ($_.thumbnail.height * 1.3) })
    if ($wide.Count -eq 0) { throw 'no landscape artwork on that page' }
    foreach ($e in ($wide | Get-Random -Count ([Math]::Min(5, $wide.Count)))) {
        try {
            Save-Image -Url ("{0}/{1}/full/1686,/0/default.jpg" -f $iiif, $e.image_id) -Dest $Dest -MinWidth 1000 -MinHeight 500
            return [pscustomobject]@{ Path = $Dest; Credit = ("{0}, {1} (Art Institute of Chicago, public domain)" -f $e.title, ([string]$e.artist_display -split "`n")[0]) }
        } catch { Write-RLog "art image skipped: $($_.Exception.Message)" }
    }
    throw 'no working artwork image'
}

function Get-BingPick {
    param([string]$Dest)
    $b = Invoke-RestMethod -UseBasicParsing -Uri 'https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=8&mkt=en-US' -TimeoutSec 40
    $e = $b.images | Get-Random
    Save-Image -Url ('https://www.bing.com' + $e.url) -Dest $Dest
    return [pscustomobject]@{ Path = $Dest; Credit = "$($e.copyright) (Bing daily image)" }
}

. (Join-Path $PSScriptRoot 'Wallpaper-Lib.ps1')   # Set-Wallpaper
if (Test-InstallWallpaperUser) { exit 0 }   # the deploy account keeps its "Setting up this PC" wallpaper

# ------------------------------------------------------------------- main
$cfg = Get-Content $ConfigPath -Raw | ConvertFrom-Json
$sources = @($cfg.sources) | Where-Object { $_ }
if ($sources.Count -eq 0) { Write-RLog 'no sources configured'; exit 0 }
# online sources in random order, the folder last as the offline fallback
$order = @($sources | Where-Object { $_ -ne 'folder' } | Sort-Object { Get-Random })
if ($sources -contains 'folder') { $order += 'folder' }

$stamp = Get-Date -Format 'yyyyMMddHHmmss'
$dest = Join-Path $CacheDir "wallpaper-$stamp.jpg"
$pick = $null
foreach ($s in $order) {
    try {
        switch ($s) {
            'chromecast' { $pick = Get-ChromecastPick $dest }
            'art'        { $pick = Get-ArtPick $dest }
            'bing'       { $pick = Get-BingPick $dest }
            'folder'     { $pick = Get-FolderPick $cfg }
            default      { throw "unknown source '$s'" }
        }
        if ($pick) { Write-RLog "source $s -> $($pick.Path)"; break }
    } catch { Write-RLog "source $s failed: $($_.Exception.Message)" }
}
if (-not $pick) { Write-RLog 'no source worked, wallpaper left as it is'; exit 0 }

if ($NoApply) { Write-Host ('PICKED: {0} | {1}' -f $pick.Path, $pick.Credit); exit 0 }
$overlayCfg = Join-Path $env:ProgramData 'W11PPI\overlay.json'
$overlay = $false
if (Test-Path $overlayCfg) { try { $overlay = [bool](Get-Content $overlayCfg -Raw | ConvertFrom-Json).enabled } catch { } }
$overlayScript = Join-Path $PSScriptRoot 'Show-Info.ps1'
if ($overlay -and (Test-Path $overlayScript)) {
    try { & $overlayScript -Base $pick.Path }   # keeps the clean picture as base.jpg and draws the info panel on it
    catch { Write-RLog "info overlay failed, plain wallpaper used: $($_.Exception.Message)"; Set-Wallpaper -Path $pick.Path -Style ([string]$cfg.style) }
} else {
    Set-Wallpaper -Path $pick.Path -Style ([string]$cfg.style)
}
Set-Content -Path (Join-Path $CacheDir 'current.credit.txt') -Value $pick.Credit -Encoding ASCII
Get-ChildItem -Path $CacheDir -Filter 'wallpaper-*.jpg' -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -ne $pick.Path } | Remove-Item -Force -ErrorAction SilentlyContinue
