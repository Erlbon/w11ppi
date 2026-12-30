<#
  Copy-Runner.ps1 - puts the W11PPI runner (Deploy\Install-Programs.ps1 and what it needs) into a folder, normally a stick's
  \w11ppi\runner\, where App Transfer's "Install these programs.cmd" looks for it (two folders up from each hand-off).
  Called by New-UsbStick.ps1 for W11PPI's own stick; the Ianitor builder calls it the same way for an IanitorPE stick:
      powershell.exe -NoProfile -ExecutionPolicy Bypass -File <w11ppi>\Tools\Copy-Runner.ps1 -Destination E:\w11ppi\runner
  The folder mirrors the Deploy folder (the runner uses the same code), plus runner-version.txt. It also holds "Read this PC"
  (Read-ThisPc.ps1, ThisPc-Lib.ps1 and W11PPI's catalogue, Packs\*.json), and "Read this PC.cmd" is written one folder up, at the
  stick's \w11ppi\, when the destination is a folder named runner. Files of an older runner in that folder are replaced;
  nothing else is touched. Exit code 0 = done, 1 = a file was missing (nothing copied).
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Destination,
    [string]$DeployDir = ''    # default: Deploy next to Tools
)
$ErrorActionPreference = 'Stop'
if (-not $DeployDir) { $DeployDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'Deploy' }

# Every file the runner loads. The check (tests\check.ps1) copies the runner with this list and runs its self-test from the copy,
# so a file the runner starts to need and this list lacks shows up there.
$script:RunnerFiles = @(
    'Install-Programs.ps1', 'Common.ps1', 'AppTransfer-Lib.ps1', 'Engine\Core.ps1', 'Engine\Software.ps1',
    'Wizard\Ui.ps1', 'Wizard\Theme.ps1', 'Wizard\Theme.xaml', 'Wizard\AppTransfer.ps1', 'Wizard\Runner.xaml', 'Assets\w11ppi-engine.ico',
    'Read-ThisPc.ps1', 'ThisPc-Lib.ps1',
    'DataTransfer-Lib.ps1', 'Move-In.ps1'   # user data transfer: the copy, the waiting folder and the move at first sign-in
)
# W11PPI's catalogue, for "Read this PC" to match programs against (the pack files, not the _example)
$script:RunnerFiles += @(Get-ChildItem -LiteralPath (Join-Path $DeployDir 'Packs') -Filter '*.json' -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '_*' } | ForEach-Object { 'Packs\' + $_.Name })
# fetched by Tools\Download-Pinget.ps1 (without it the runner downloads the pinned pinget itself) and Tools\Download-WinDirStat.ps1
# (without it Read this PC's "Look closer..." button is not shown)
$optional = @('Pinget\pinget.exe', 'WinDirStat\WinDirStat.exe', 'WinDirStat\NOTICE.txt')
$optionalNote = @{
    'Pinget\pinget.exe'         = 'the runner will download the pinned pinget into its temp folder; Tools\Download-Pinget.ps1 fetches it'
    'WinDirStat\WinDirStat.exe' = 'Read this PC shows no "Look closer..." button; Tools\Download-WinDirStat.ps1 fetches it'
    'WinDirStat\NOTICE.txt'     = 'Tools\Download-WinDirStat.ps1 writes it'
}

$missing = @($script:RunnerFiles | Where-Object { -not (Test-Path -LiteralPath (Join-Path $DeployDir $_) -PathType Leaf) })
if ($missing.Count) { Write-Host ("Runner not copied: missing in {0}: {1}" -f $DeployDir, ($missing -join ', ')) -ForegroundColor Red; exit 1 }
New-Item -ItemType Directory -Force -Path $Destination | Out-Null
$copied = 0
foreach ($f in @($script:RunnerFiles) + @($optional)) {
    $src = Join-Path $DeployDir $f
    if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { Write-Host ("  (no {0}: {1})" -f $f, $optionalNote[$f]) -ForegroundColor Yellow; continue }
    $to = Join-Path $Destination $f
    New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
    Copy-Item -LiteralPath $src -Destination $to -Force
    $copied++
}
$git = ''
try { $git = (& git -C (Split-Path $DeployDir -Parent) rev-parse --short HEAD 2>$null) } catch { }
@('W11PPI runner (Install-Programs.ps1), started by "Install these programs.cmd" in a hand-off folder',
  ('copied : {0}' -f (Get-Date -Format 's')), ('commit : {0}' -f $(if ($git) { $git } else { '(not a git checkout)' })), ('from   : {0}' -f $DeployDir)) |
    Set-Content -Path (Join-Path $Destination 'runner-version.txt') -Encoding ASCII
if ((Split-Path $Destination -Leaf) -eq 'runner') {
    # "Read this PC.cmd" beside the runner folder (the stick's \w11ppi\); the text comes from ThisPc-Lib.ps1
    . (Join-Path $DeployDir 'ThisPc-Lib.ps1')
    [IO.File]::WriteAllText((Join-Path (Split-Path $Destination -Parent) 'Read this PC.cmd'), (Get-ReadThisPcCmdText), [Text.Encoding]::ASCII)
}
Write-Host "Runner copied to $Destination ($copied files)."
$global:LASTEXITCODE = 0
exit 0
