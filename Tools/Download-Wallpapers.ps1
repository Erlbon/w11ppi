<#
  Download-Wallpapers.ps1 - run this on a PC with internet to fill Deploy\Wallpapers before building the USB.
  Downloads the pictures from the Chromecast backgrounds archive
  (github.com/dconnolly/Chromecast-Backgrounds, a list of Google-hosted photos with the photographer's name).

  - Safe to run again: pictures already downloaded are skipped, and links that failed before are remembered
    in dead-links.txt (use -RetryDead to try them again). Many links in that old list are dead.
  - Pictures smaller than 1280x720 are deleted.
  - credits.csv lists file, photographer and source URL for every picture.
  - The photos belong to their photographers. This is for your own machines; do not redistribute the folder.

  -ListOnly  only reads the list and prints how many entries it has. Downloads nothing.
  -Limit N   stop after N new pictures (0 = all).
  Keep this file ASCII only (Windows PowerShell 5.1 reads BOM-less files as ANSI).
#>
[CmdletBinding()]
param(
    [string]$OutDir = '',      # default: Deploy\Wallpapers\Chromecast next to this Tools folder
    [int]$Limit = 0,
    [int]$MinWidth = 1280,
    [int]$MinHeight = 720,
    [switch]$ListOnly,
    [switch]$RetryDead
)
$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'Deploy\Wallpapers\Chromecast' }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
Add-Type -AssemblyName System.Drawing

$raw = Invoke-RestMethod -UseBasicParsing -Uri 'https://raw.githubusercontent.com/dconnolly/Chromecast-Backgrounds/master/backgrounds.json'
$items = @()
foreach ($x in $raw) { foreach ($y in @($x)) { $items += $y } }   # PowerShell 5.1 may hand the array back nested

$sha = [System.Security.Cryptography.SHA1]::Create()
function Get-ShortHash {
    param([string]$Text)
    $b = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))
    return (($b[0..4] | ForEach-Object { $_.ToString('x2') }) -join '')
}

$unique = @{}
foreach ($e in $items) { if ($e.url -and -not $unique.ContainsKey($e.url)) { $unique[$e.url] = $e } }
Write-Host ("{0} entries in the list, {1} unique links." -f $items.Count, $unique.Count)
if ($ListOnly) { Write-Host "Would download into: $OutDir"; exit 0 }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$deadPath    = Join-Path $OutDir 'dead-links.txt'
$creditsPath = Join-Path $OutDir 'credits.csv'
$dead = @{}
if ((Test-Path $deadPath) -and -not $RetryDead) { Get-Content $deadPath | ForEach-Object { $dead[$_] = $true } }
if (-not (Test-Path $creditsPath)) { Set-Content -Path $creditsPath -Value 'file,photographer,url' -Encoding ASCII }

$new = 0; $skipped = 0; $failed = 0; $n = 0
foreach ($url in $unique.Keys) {
    $n++
    $e = $unique[$url]
    $file = Join-Path $OutDir ('cc-' + (Get-ShortHash $url) + '.jpg')
    if ((Test-Path $file) -or $dead.ContainsKey($url)) { $skipped++; continue }
    $tmp = $file + '.part'
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $tmp -TimeoutSec 40
        $img = [System.Drawing.Image]::FromFile($tmp)
        $ok = ($img.Width -ge $MinWidth -and $img.Height -ge $MinHeight)
        $img.Dispose()
        if (-not $ok) { throw 'too small' }
        Move-Item -Path $tmp -Destination $file -Force
        Add-Content -Path $creditsPath -Value ('"{0}","{1}","{2}"' -f (Split-Path $file -Leaf), ([string]$e.author -replace '"', ''), $url)
        $new++
    } catch {
        $failed++
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        Add-Content -Path $deadPath -Value $url
    }
    if (($new + $failed) % 25 -eq 0) { Write-Host ("  {0}/{1}: {2} new, {3} failed, {4} skipped" -f $n, $unique.Count, $new, $failed, $skipped) }
    if ($Limit -gt 0 -and $new -ge $Limit) { break }
}
$have = @(Get-ChildItem -Path $OutDir -Filter 'cc-*.jpg').Count
$mb = [Math]::Round((Get-ChildItem -Path $OutDir -Filter 'cc-*.jpg' | Measure-Object Length -Sum).Sum / 1MB, 1)
Write-Host ("Done. {0} new, {1} failed, {2} skipped. Folder now holds {3} pictures ({4} MB): {5}" -f $new, $failed, $skipped, $have, $mb, $OutDir)
