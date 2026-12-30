<#
  Patch-Window.ps1 - installs Windows updates in a fixed window and, only then, restarts. Run by the scheduled task
  "W11PPI-PatchWindow" (SYSTEM) at the day and time chosen in the wizard; nothing else on the machine may restart it
  (the Hardening items stop Windows Update from restarting by itself).
      .\Patch-Window.ps1 -Check    only list what is waiting, install nothing (needs no administrator rights)
      .\Patch-Window.ps1           search, download, install; restart afterwards only if patch-window.json says "restart": true
  The restart follows the wizard's "Never restart by itself": ticked = updates still install in the window but no restart
  happens (the wallpaper panel shows "Restart pending" until you restart). Otherwise the restart is announced and starts
  after "restart_delay_seconds" (default 120); "shutdown /a" in that time cancels it. A run that catches up on a missed window
  (the machine was off then) installs only: somebody may be working. The restart waits for the next window, or for you.
  Uses the Windows Update agent (COM), so it needs no extra module. Drivers are left out (Type='Software' only), in line with
  the "Windows Update never replaces your graphics or network driver" hardening item.
  Files in %ProgramData%\W11PPI: patch-window.json (settings), patch-window.log, patch-status.json (last result, read by
  the info panel). Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [switch]$Check,
    [string]$Dir = ''
)
$ErrorActionPreference = 'Stop'

function Test-InPatchWindow {
    # $true when $Now is less than an hour after the window's time ("03:00") on its day ("SUN"): the task was started by its schedule
    param([string]$Day, [string]$Time, [datetime]$Now = (Get-Date))
    if (-not $Day -or -not $Time) { return $false }
    $start = $Now.Date + [timespan]$Time
    if ($start -gt $Now) { $start = $start.AddDays(-1) }   # 23:30, and it is past midnight now
    return ([string]$start.DayOfWeek).Substring(0, 3) -eq $Day -and ($Now - $start).TotalMinutes -lt 60
}
# dot-sourced (tests): stop after the function definition
if ($MyInvocation.InvocationName -eq '.') { return }

if (-not $Dir) { $Dir = Join-Path $env:ProgramData 'W11PPI' }
New-Item -ItemType Directory -Force -Path $Dir | Out-Null
$logPath = Join-Path $Dir 'patch-window.log'
$statusPath = Join-Path $Dir 'patch-status.json'

function Say {
    param([string]$Message)
    $line = '{0} {1}' -f (Get-Date -Format 's'), $Message
    Write-Host $line
    if (-not $Check) { try { Add-Content -Path $logPath -Value $line } catch { } }
}

$cfg = $null
$cfgPath = Join-Path $Dir 'patch-window.json'
if (Test-Path $cfgPath) { try { $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json } catch { } }
$restartAllowed = [bool]($cfg -and $cfg.restart)
$inWindow = Test-InPatchWindow ([string]$cfg.day) ([string]$cfg.time)
$delay = $(if ($cfg -and $cfg.restart_delay_seconds) { [int]$cfg.restart_delay_seconds } else { 120 })

$status = [ordered]@{ lastRun = (Get-Date -Format 's'); found = 0; installed = 0; failed = 0; rebootRequired = $false; restarting = $false; error = '' }
try {
    $session = New-Object -ComObject Microsoft.Update.Session
    $found = $session.CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0 and Type='Software'")
    $list = @(for ($i = 0; $i -lt $found.Updates.Count; $i++) { $found.Updates.Item($i) })
    $status.found = $list.Count
    Say ("{0} update(s) waiting" -f $list.Count)
    foreach ($u in $list) { Say ("  {0}" -f $u.Title) }
    if ($Check) { exit 0 }

    if ($list.Count -gt 0) {
        $coll = New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($u in $list) {
            if ($u.InstallationBehavior.CanRequestUserInput) { Say ("  skipped (needs a person at the screen): {0}" -f $u.Title); continue }
            if (-not $u.EulaAccepted) { $u.AcceptEula() }
            [void]$coll.Add($u)
        }
        if ($coll.Count -gt 0) {
            $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll
            $dr = $dl.Download()
            Say ("download finished, result code {0} (2 = ok)" -f $dr.ResultCode)
            $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
            $ir = $inst.Install()
            for ($i = 0; $i -lt $coll.Count; $i++) {
                $r = $ir.GetUpdateResult($i)
                if ($r.ResultCode -eq 2 -or $r.ResultCode -eq 3) { $status.installed++ } else { $status.failed++; Say ("  FAILED (code {0}, 0x{1:X8}): {2}" -f $r.ResultCode, $r.HResult, $coll.Item($i).Title) }
            }
            $status.rebootRequired = [bool]$ir.RebootRequired
            Say ("installed {0}, failed {1}, restart needed: {2}" -f $status.installed, $status.failed, $status.rebootRequired)
        }
    }
    # a restart can also be waiting from earlier updates
    if (-not $status.rebootRequired) { $status.rebootRequired = [bool](New-Object -ComObject Microsoft.Update.SystemInfo).RebootRequired }

    if ($status.rebootRequired -and $restartAllowed -and -not $inWindow) {
        Say 'a restart is needed, but this run is outside the patch window: it waits for the next window, or for you'
    } elseif ($status.rebootRequired -and $restartAllowed) {
        $status.restarting = $true
        Say ("restarting in {0} seconds to finish the updates (shutdown /a cancels)" -f $delay)
        & shutdown.exe /r /t $delay /c "Patch window: restarting to finish Windows updates" | Out-Null
    } elseif ($status.rebootRequired) {
        Say 'a restart is needed but this machine is set to never restart by itself: it waits for you'
    }
} catch {
    $status.error = $_.Exception.Message
    Say ("FAILED: {0}" -f $status.error)
}
$status | ConvertTo-Json | Set-Content -Path $statusPath -Encoding ASCII
try { if ((Get-Item $logPath -ErrorAction SilentlyContinue).Length -gt 512KB) { Get-Content $logPath -Tail 300 | Set-Content $logPath } } catch { }
if ($status.error) { exit 1 } else { exit 0 }
