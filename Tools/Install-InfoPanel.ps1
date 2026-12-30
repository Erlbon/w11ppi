<#
  Install-InfoPanel.ps1 - puts the W11PPI info panel (machine facts on the wallpaper, like BGInfo) on any Windows 10/11
  machine, no W11PPI deploy needed. The same code the deploy uses: Deploy\InfoPanel-Lib.ps1.
      .\Install-InfoPanel.ps1                          install (or update), keeps the settings already in overlay.json
      .\Install-InfoPanel.ps1 -Corner topright -RefreshMinutes 5
      .\Install-InfoPanel.ps1 -Remove                  remove it again (your own wallpaper comes back)
      .\Install-InfoPanel.ps1 -Package D:\InfoPanel    copy the tool and its settings window to a folder to carry to another machine
  Or double-click Install-InfoPanel.cmd. The files go to %ProgramData%\W11PPI and a task runs Show-Info.ps1 for every user at
  sign-in and every few minutes, so it needs administrator rights (it asks for them). Look and rows: InfoPanel-Settings.cmd,
  or %ProgramData%\W11PPI\overlay.json (see docs\tweaks.md).
  -Dest, -NoTask and -NoDraw are for the tests (another folder, no task, no wallpaper change). Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [switch]$Remove,
    [ValidateSet('', 'bottomright', 'bottomleft', 'topright', 'topleft')][string]$Corner = '',
    [ValidateRange(0, 1440)][int]$RefreshMinutes = 0,   # 0 = keep what overlay.json says (10 when new)
    [ValidateRange(0, 72)][int]$Size = 0,               # text size at 1080 lines; 0 = keep (12 when new)
    [string]$Package = '',
    [string]$Dest = '',
    [switch]$NoTask,
    [switch]$NoDraw
)
$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$src = Join-Path $project 'Deploy'
foreach ($lib in 'Wallpaper-Lib.ps1', 'InfoPanel-Lib.ps1') {
    if (-not (Test-Path (Join-Path $src $lib))) { Write-Host "Cannot find Deploy\$lib next to the Tools folder." -ForegroundColor Red; exit 2 }
    . (Join-Path $src $lib)
}

if ($Package) {
    foreach ($f in Get-InfoPanelPackageFiles) {
        $to = Join-Path $Package $f
        New-Item -ItemType Directory -Force -Path (Split-Path $to -Parent) | Out-Null
        Copy-Item -Path (Join-Path $project $f) -Destination $to -Force
    }
    Write-Host "Info panel tool copied to $Package. On the other machine: double-click Tools\Install-InfoPanel.cmd."
    exit 0
}
if (-not $Dest) { $Dest = Join-Path $env:ProgramData 'W11PPI' }

if (-not $NoTask) {
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) {
        # start again elevated (UAC asks), with the same choices; -NoExit keeps the result readable
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', ('"{0}"' -f $PSCommandPath))
        foreach ($p in $PSBoundParameters.GetEnumerator()) { $a += $(if ($p.Value -is [switch]) { "-$($p.Key)" } else { "-$($p.Key)", ('"{0}"' -f $p.Value) }) }
        Start-Process powershell.exe -Verb RunAs -ArgumentList ($a -join ' ')
        exit 0
    }
}

if ($Remove) {
    Uninstall-InfoPanel -Dest $Dest -NoTask:$NoTask -KeepWallpaper:$NoDraw
    Write-Host "Info panel removed from $Dest."
    exit 0
}

$set = [ordered]@{}
if ($Corner) { $set.corner = $Corner }
if ($RefreshMinutes -gt 0) { $set.refresh_minutes = $RefreshMinutes }
if ($Size -gt 0) { $set.size = $Size }
$s = Install-InfoPanelFiles -SourceDir $src -Dest $Dest -Settings $set
if (-not $NoTask) { Register-InfoPanelTask -Dest $Dest -Minutes ([int]$s.refresh_minutes) | Out-Null }
if (-not $NoDraw) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Dest 'Show-Info.ps1') }   # draw it now for this account
Write-Host ("Info panel installed in {0}: corner {1}, refresh every {2} minutes{3}." -f $Dest, $s.corner, $s.refresh_minutes, $(if ($NoTask) { ', no task' } else { ", task $(Get-InfoPanelTaskName)" }))
