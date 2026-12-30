<#
  Download-WinDirStat.ps1 - puts WinDirStat (GPL-3.0) on the stick, for Read this PC's "Look closer..." button on the size page
  (user data transfer). Run once on a PC with internet. It fills Deploy\WinDirStat with:
      WinDirStat.exe    the 64-bit program from the release zip
      NOTICE.txt        version, licence (GPL-3.0), where the source is, date and SHA-256 of the zip and of the program
  The version, address and SHA-256 are pinned in Deploy\Common.ps1 ($WinDirStatPin). The zip must have that SHA-256, or nothing is
  written. Deploy\WinDirStat is not in git (.gitignore): the program is WinDirStat's, and it is fetched again from the pin.
  Tools\Copy-Runner.ps1 copies the folder into the stick's runner when it is there; without it the button is not shown.
      .\Download-WinDirStat.ps1            skip it when the pinned version is already there
      .\Download-WinDirStat.ps1 -Force     download again
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [string]$Dest = '',    # default Deploy\WinDirStat next to Tools
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # the progress bar makes Invoke-WebRequest many times slower in Windows PowerShell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
$deployDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'Deploy'
. (Join-Path $deployDir 'Common.ps1')   # $WinDirStatPin
if (-not $Dest) { $Dest = Join-Path $deployDir 'WinDirStat' }
$exe = Join-Path $Dest 'WinDirStat.exe'
$notice = Join-Path $Dest 'NOTICE.txt'

if (-not $Force -and (Test-Path $exe) -and (Test-Path $notice) -and ((Get-Content $notice -Raw) -match [regex]::Escape("version: $($WinDirStatPin.Version)"))) {
    Write-Host "WinDirStat $($WinDirStatPin.Version) is already in $Dest. Use -Force to download again."
    exit 0
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windirstat-dl-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
try {
    $zip = Join-Path $tmp 'WinDirStat.zip'
    Write-Host ("Downloading WinDirStat {0} ({1:n1} MB)`r`n  from {2}`r`n  to   {3}" -f $WinDirStatPin.Version, ($WinDirStatPin.Size / 1MB), $WinDirStatPin.Url, $zip)
    Invoke-WebRequest -UseBasicParsing -Uri $WinDirStatPin.Url -OutFile $zip
    $zipHash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    if ($zipHash -ne $WinDirStatPin.Sha256) { throw "SHA256 of the download is $zipHash, the pin says $($WinDirStatPin.Sha256): not used" }
    Write-Host "  SHA256 matches the pin."
    $x = Join-Path $tmp 'x'
    Expand-Archive -LiteralPath $zip -DestinationPath $x -Force
    # The WinDirStat.exe in a folder named x64 (or amd64), else the only one there is (2.9.3, 8 Dec 2026: this picks the 64-bit
    # program, signed).
    $all = @(Get-ChildItem -LiteralPath $x -Recurse -File -Filter 'WinDirStat.exe')
    $pick = @($all | Where-Object { $_.FullName -match '\\(x64|amd64)\\' })[0]
    if (-not $pick -and $all.Count -eq 1) { $pick = $all[0] }
    if (-not $pick) { throw ("no 64-bit WinDirStat.exe in the zip (found: {0})" -f $(if ($all.Count) { ($all | ForEach-Object { $_.FullName.Substring($x.Length) }) -join ', ' } else { 'none' })) }
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    Copy-Item -LiteralPath $pick.FullName -Destination $exe -Force
    $exeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
    @("WinDirStat $($WinDirStatPin.Version), a disk usage viewer, used by W11PPI's Read this PC (Look closer...).",
      "version: $($WinDirStatPin.Version)", "licence: GNU General Public License, version 3 (GPL-3.0). WinDirStat is free software;",
      "  W11PPI only carries the unchanged program. The licence: https://www.gnu.org/licenses/gpl-3.0.html",
      "source: $($WinDirStatPin.Source)", "download: $($WinDirStatPin.Url)", "downloaded: $(Get-Date -Format s)",
      "zip sha256: $zipHash", "WinDirStat.exe sha256: $exeHash") | Set-Content -Path $notice -Encoding ASCII
    Write-Host "Done: $exe"
} finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
