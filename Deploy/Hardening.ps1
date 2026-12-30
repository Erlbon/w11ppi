<#
  Hardening.ps1 - apply, check or undo the hardening items of Deploy\Hardening\*.json.
  The deploy applies them too; this script is for later.
      .\Hardening.ps1 -Check     show current vs. wanted, change nothing (works without elevation)
      .\Hardening.ps1            apply (a backup of the old values is saved first)
      .\Hardening.ps1 -Undo      put back what the machine had before the FIRST apply (every item from its earliest backup)
      .\Hardening.ps1 -Only sleep-never,fast-startup-off     just those items
      .\Hardening.ps1 -IncludeOptional   also the items that are off by default ("default": false in their file)
      .\Hardening.ps1 -Goal security      only the items with that goal (security or declutter): safe on any PC, unlike the
                                          full list, which is made for an always-on machine
  Check-only items are listed by -Check and never changed.
  Backups: %ProgramData%\W11PPI\hardening-backup-<time>.json.

  Safe for a machine you only reach remotely: a change to the network card briefly drops the network, so when you run this
  over Remote Desktop those items are handed to a one-time SYSTEM task that does not depend on your session. It waits for
  the link to come back and pings the gateway, and if the network does not return it puts the old value back by itself.
  Reconnect after a minute; what happened is in %ProgramData%\W11PPI\net-change.log.
  Keep this file ASCII only.
#>
param(
    [string]$Adapter = 'auto',
    [switch]$Check,
    [switch]$Undo,
    [string[]]$Only = @(),
    [ValidateSet('', 'security', 'declutter')] [string]$Goal = '',
    [switch]$IncludeOptional,   # also the items that are off by default ("default": false), e.g. updates never install by themselves
    [switch]$Internal   # used by the one-time SYSTEM task, not by hand
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'Hardening-Lib.ps1')

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $Check) { Write-Host 'Needs an elevated PowerShell (Run as administrator), or use -Check.' -ForegroundColor Red; exit 1 }

$all = @(Get-HardeningItems $PSScriptRoot)
$items = $(if ($IncludeOptional) { $all } else { @($all | Where-Object { Test-HardeningDefaultOn $_ }) })
if ($Goal) { $items = @($items | Where-Object { (Get-Opt $_ 'goal' '') -eq $Goal }) }
if ($Only.Count -gt 0) { $items = @($all | Where-Object { $Only -contains $_.id }) }   # naming an item picks it, optional or not
if ($Adapter -eq 'auto') { $Adapter = Get-AutoAdapter }
$dataDir = Join-Path $env:ProgramData 'W11PPI'
$netLog = Join-Path $dataDir 'net-change.log'
if (-not $Check) { foreach ($x in @(Protect-DataFolder $dataDir)) { Write-Host "$x was not made by an administrator: not used, moved to a set-aside folder in $dataDir" -ForegroundColor Yellow } }
$logTo = { param($m) Write-Host $m }
if ($Internal) { $logTo = { param($m) Add-Content -Path (Join-Path $env:ProgramData 'W11PPI\net-change.log') -Value ('{0} {1}' -f (Get-Date -Format s), $m) } }

if ($Undo) {
    # every apply writes a backup, and a later one holds the already hardened values: the originals are the earliest values of each item
    $orig = @(Get-HardeningOriginals $dataDir)
    if ($orig.Count -eq 0) { Write-Host 'No backup file found.' -ForegroundColor Red; exit 1 }
    Write-Host ("Restoring the values from before the first apply ({0} items, from {1} backup file(s) in {2})" -f $orig.Count, @($orig | ForEach-Object { $_.backup } | Sort-Object -Unique).Count, $dataDir)
    $lines = @(Restore-HardeningOriginals $orig $all)
    $lines | ForEach-Object { Write-Host "  $_" }
    $bad = @($lines | Where-Object { $_ -match ': FAILED ' })
    if ($bad.Count) { Write-Host "$($bad.Count) of $($lines.Count) not put back: see the FAILED lines." -ForegroundColor Red; exit 1 }
    exit 0
}

if (-not $Internal) {
    Write-Host ("`nAdapter: {0}" -f $Adapter)
    Write-Host ('{0,-30} {1,-12} {2}' -f 'Item', 'Now', 'Wanted')
    foreach ($i in $items) {
        $s = Get-HardeningState $i $Adapter
        $now = $(if ($s.Supported) { [string]$s.Value } else { 'n/a' })
        Write-Host ('{0,-30} {1,-12} {2}   {3}' -f $i.id, $now, $i.value, $(if (-not $s.Supported) { '(not on this machine)' } elseif (Test-HardeningSatisfied $i $s.Value) { '(already)' } elseif (Get-Opt $i 'check_only' $false) { '(check only)' } else { '' }))
    }
}
if ($Check) { exit 0 }
$items = @($items | Where-Object { -not (Get-Opt $_ 'check_only' $false) })

if (-not $Internal) {
    $backup = Join-Path $dataDir ('hardening-backup-{0:yyyyMMdd-HHmmss}.json' -f (Get-Date))
    Save-HardeningBackup $items $Adapter $backup
    Write-Host "`nBackup written: $backup"
}

$viaRdp = ($env:SESSIONNAME -like 'RDP-*') -and -not $Internal
$nicPending = @($items | Where-Object { $_.type -like 'nic_*' } | Where-Object { $s = Get-HardeningState $_ $Adapter; $s.Supported -and [string]$s.Value -ne [string]$_.value })
if ($viaRdp -and $nicPending.Count -gt 0) {
    $now = @($items | Where-Object { $_.type -notlike 'nic_*' })
    Invoke-HardeningApply $now $Adapter $logTo
    New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
    $arg = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -Adapter "{1}" -Only {2} -Internal' -f $PSCommandPath, $Adapter, (($nicPending | ForEach-Object { $_.id }) -join ',')
    Register-ScheduledTask -TaskName 'W11PPI-NetChange' -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg) -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    Start-ScheduledTask -TaskName 'W11PPI-NetChange'
    Write-Host "`nThe network card items run in the background as SYSTEM so they do not depend on this session." -ForegroundColor Yellow
    Write-Host "This connection may drop for a few seconds; reconnect after about a minute. Result: $netLog" -ForegroundColor Yellow
    exit 0
}

Invoke-HardeningApply $items $Adapter $logTo
if ($Internal) { Unregister-ScheduledTask -TaskName 'W11PPI-NetChange' -Confirm:$false -ErrorAction SilentlyContinue }
else { Write-Host 'Done. Run with -Check to verify, -Undo to roll back.' -ForegroundColor Green }
