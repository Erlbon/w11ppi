<#
  Maintenance.ps1 - the small background jobs the hardening items install as SYSTEM tasks.
      -Job EventWatch   unexpected shutdowns, blue screens and disk errors of the last 14 days -> health-events.json
      -Job DiskHealth   drive health, wear, temperature -> health-disks.json
      -Job CleanCache   old Windows Update downloads and temp files, component store clean-up -> maintenance.log
  The info panel (Show-Info.ps1) reads the two health files. Everything is in %ProgramData%\W11PPI.
  Keep this file ASCII only.
#>
param(
    [Parameter(Mandatory)][ValidateSet('EventWatch', 'DiskHealth', 'CleanCache')][string]$Job,
    [string]$OutDir = ''   # default %ProgramData%\W11PPI; the tests point it elsewhere
)
$ErrorActionPreference = 'Stop'

function Get-Incidents {
    # One crash or power loss writes event 41 (Kernel-Power) AND event 6008 (EventLog) a few seconds apart at the next start.
    # Events less than $GapMinutes apart are one incident; returns one object per incident, newest first, with its first event time.
    param($Events, [int]$GapMinutes = 5)
    $sorted = @($Events | Sort-Object TimeCreated)
    $out = New-Object System.Collections.ArrayList
    $prev = $null
    foreach ($e in $sorted) {
        if ($null -eq $prev -or ($e.TimeCreated - $prev).TotalMinutes -gt $GapMinutes) { [void]$out.Add([pscustomobject]@{ TimeCreated = $e.TimeCreated }) }
        $prev = $e.TimeCreated
    }
    return @($out | Sort-Object TimeCreated -Descending)
}

function Test-DiskEvent {
    # A System event that counts as a disk error: the known ids, at any level from critical to warning.
    param($Event)
    return (@(7, 11, 15, 51, 55, 98, 129, 153, 157) -contains [int]$Event.Id)
}

function Get-DiskKey {
    # what identifies one physical disk between two runs: its serial number, else its name
    param($Row)
    $s = ([string](Get-Opt2 $Row 'serial' '')).Trim()
    if ($s) { return 'serial:' + $s }
    return 'name:' + [string](Get-Opt2 $Row 'name' '')
}

function Get-Opt2 {
    # Get-Opt without Common.ps1 (this script runs on its own as a SYSTEM task)
    param($Object, [string]$Name, $Default = $null)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    return $Default
}

function Add-MissingDisks {
    # a disk that the last run saw and this run does not is listed as missing (health "Missing", a problem the panel shows),
    # with the time it was last seen. A disk that was already missing stays listed until it is back. USB disks are left out:
    # a stick that is pulled out is not a fault.
    param([object[]]$Rows, $Previous, [string]$Now)
    $out = New-Object System.Collections.ArrayList
    foreach ($r in @($Rows)) { [void]$out.Add($r) }
    if (-not $Previous) { return @($out) }
    $have = @{}
    foreach ($r in @($Rows)) { $have[(Get-DiskKey ([pscustomobject]$r))] = $true }
    foreach ($p in @(Get-Opt2 $Previous 'disks' @())) {
        if ([string](Get-Opt2 $p 'bus' '') -eq 'USB') { continue }
        $k = Get-DiskKey $p
        if ($have.ContainsKey($k)) { continue }
        $seen = $(if ([string](Get-Opt2 $p 'health' '') -eq 'Missing') { [string](Get-Opt2 $p 'last_seen' '') } else { [string](Get-Opt2 $Previous 'checked' '') })
        [void]$out.Add([ordered]@{ name = [string](Get-Opt2 $p 'name' ''); serial = [string](Get-Opt2 $p 'serial' ''); bus = [string](Get-Opt2 $p 'bus' ''); media = [string](Get-Opt2 $p 'media' '')
            health = 'Missing'; temperature = $null; wear = $null; last_seen = $seen; problems = @("missing: not found since $seen") })
        $have[$k] = $true
    }
    return @($out)
}

# dot-sourced (the tests): stop after the function definitions, before anything is created or written
if ($MyInvocation.InvocationName -eq '.') { return }

$dir = $(if ($OutDir) { $OutDir } else { Join-Path $env:ProgramData 'W11PPI' })
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$logPath = Join-Path $dir 'maintenance.log'
function Write-MLog { param([string]$m) Add-Content -Path $logPath -Value ('{0} [{1}] {2}' -f (Get-Date -Format s), $Job, $m) }
if ((Test-Path $logPath) -and (Get-Item $logPath).Length -gt 512KB) { Move-Item $logPath ($logPath + '.old') -Force }

try {
    switch ($Job) {
        'EventWatch' {
            $since = (Get-Date).AddDays(-14)
            # 41 = restart without a clean shutdown, 6008 = previous shutdown unexpected (both for the same incident)
            $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41, 6008; StartTime = $since } -ErrorAction SilentlyContinue)
            $unexpected = @(Get-Incidents $ev)
            # Level 3 too: Windows logs 51 (paging error), 129 (reset to device), 153 (I/O retried) and 157 (disk surprise removed) as
            # WARNINGS, and those are the signs of a disk that vanishes (before, only levels 1 and 2 were read).
            $disk = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'disk', 'Ntfs', 'storahci', 'stornvme', 'storport'; Level = 1, 2, 3; StartTime = $since } -ErrorAction SilentlyContinue |
                Where-Object { Test-DiskEvent $_ } | Sort-Object TimeCreated -Descending)
            # 1001 from the error reporting service = "The computer has rebooted from a bugcheck" (a blue screen)
            $bug = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001; StartTime = $since } -ErrorAction SilentlyContinue | Sort-Object TimeCreated -Descending)
            $res = [ordered]@{
                checked = (Get-Date -Format s)
                unexpected_count = $unexpected.Count
                last_unexpected = $(if ($unexpected.Count) { $unexpected[0].TimeCreated.ToString('s') } else { $null })
                disk_error_count = $disk.Count
                last_disk_error = $(if ($disk.Count) { $disk[0].TimeCreated.ToString('s') } else { $null })
                bugcheck_count = $bug.Count
                last_bugcheck = $(if ($bug.Count) { $bug[0].TimeCreated.ToString('s') } else { $null })
            }
            $res | ConvertTo-Json | Set-Content -Path (Join-Path $dir 'health-events.json') -Encoding ASCII
            if ($unexpected.Count -or $disk.Count -or $bug.Count) { Write-MLog ("{0} unexpected shutdown event(s), {1} blue screen(s), {2} disk error(s) in 14 days" -f $unexpected.Count, $bug.Count, $disk.Count) }
        }
        'DiskHealth' {
            $rows = @()
            foreach ($d in @(Get-PhysicalDisk)) {
                $rc = $d | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
                $problem = @()
                if ([string]$d.HealthStatus -ne 'Healthy') { $problem += "health $($d.HealthStatus)" }
                if ([string]$d.OperationalStatus -ne 'OK') { $problem += "status $($d.OperationalStatus)" }
                if ($rc -and $rc.Wear -ne $null -and $rc.Wear -ge 80) { $problem += "wear $($rc.Wear)%" }
                if ($rc -and $rc.Temperature -ne $null -and $rc.Temperature -ge 65) { $problem += "temperature $($rc.Temperature) C" }
                if ($rc -and $rc.ReadErrorsUncorrected -gt 0) { $problem += "$($rc.ReadErrorsUncorrected) uncorrected read errors" }
                $rows += [ordered]@{ name = [string]$d.FriendlyName; serial = ([string]$d.SerialNumber).Trim(); bus = [string]$d.BusType; media = [string]$d.MediaType; health = [string]$d.HealthStatus
                    temperature = $(if ($rc) { $rc.Temperature } else { $null }); wear = $(if ($rc) { $rc.Wear } else { $null }); problems = @($problem) }
            }
            $hdPath = Join-Path $dir 'health-disks.json'
            $prev = $null
            if (Test-Path $hdPath) { try { $prev = Get-Content -Path $hdPath -Raw | ConvertFrom-Json } catch { $prev = $null } }
            $rows = @(Add-MissingDisks $rows $prev (Get-Date -Format s))
            [ordered]@{ checked = (Get-Date -Format s); disks = @($rows) } | ConvertTo-Json -Depth 5 | Set-Content -Path $hdPath -Encoding ASCII
            foreach ($r in $rows) { if ($r.problems.Count) { Write-MLog ("{0}: {1}" -f $r.name, ($r.problems -join ', ')) } }
        }
        'CleanCache' {
            $cut = (Get-Date).AddDays(-7)
            $freed = 0
            foreach ($p in @("$env:SystemRoot\SoftwareDistribution\Download", "$env:SystemRoot\Temp")) {
                if (-not (Test-Path $p)) { continue }
                foreach ($f in @(Get-ChildItem -Path $p -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cut })) {
                    try { $len = $f.Length; Remove-Item -Path $f.FullName -Force -ErrorAction Stop; $freed += $len } catch { }   # in use: leave it
                }
            }
            & dism.exe /Online /Cleanup-Image /StartComponentCleanup /Quiet | Out-Null
            Write-MLog ("removed {0} MB of old downloads and temp files, component store cleaned" -f [int]($freed / 1MB))
        }
    }
} catch {
    Write-MLog ("FAILED {0}" -f $_.Exception.Message)
    exit 1
}
