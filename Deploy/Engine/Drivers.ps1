# Engine\Drivers.ps1 - the driver stages: collected drivers (pnputil), W11DI (headless), the driver installer (SDI), the missing-driver report.
# Dot-sourced by Start-Deploy.ps1: only function definitions here, no code that runs. The functions use the script's own
# variables ($Config, $DryRun, $WorkDir, $Failures, ...) and $DeployRoot (the Deploy folder), never $PSScriptRoot, which in a
# dot-sourced file is this folder. Keep this file ASCII only.

function Get-SdiWaitMinutes {
    # How long the deploy waits for the driver installer (a window a person is meant to close) before it closes it and goes on:
    # 60 minutes, or drivers.snappy_driver_installer.wait_minutes when that is a whole number from 1 to 720.
    param($Sdi)
    $n = 0
    if ([int]::TryParse([string](Get-Opt $Sdi 'wait_minutes' 60), [ref]$n) -and $n -ge 1 -and $n -le 720) { return $n }
    return 60
}

function Start-DriverInstaller {
    # Starts the driver installer in its own folder and waits for it to be closed, but only $Minutes: on a machine nobody sits at, nobody
    # closes it, and the deploy would never finish (the deploy account and autologon would stay). Throws when the limit is reached.
    param([string]$Exe, [string[]]$ArgumentList = @(), [int]$Minutes = 60)
    try { [void](Invoke-WithTimeout $Exe $ArgumentList $Minutes -WorkingDirectory (Split-Path $Exe)) }
    catch {
        if ($_.Exception.Message -match 'did not finish') { throw "Snappy Driver Installer was still open after $Minutes minutes and was closed; the deploy goes on without it (drivers.snappy_driver_installer.wait_minutes sets the limit)" }
        throw
    }
}

function Write-MissingDriverReport {
    # Called when the network test failed: names every network chip that has no driver, with the ids and a lookup link, in the
    # log and in work\missing-network-drivers.txt. Fetch that driver on another computer, put it in Deploy\Drivers, run again.
    $m = @(Get-MissingNetworkDrivers)
    if ($m.Count -eq 0) { Write-Log 'no network device without a driver was found: the adapter may have a driver but no cable, no Wi-Fi password or no DHCP answer' 'WARN'; return }
    $lines = @('Network devices without a driver (found ' + (Get-Date -Format 's') + '):', '')
    foreach ($d in $m) {
        Write-Log ("no driver for {0}: {1}{2}" -f $d.Name, $(if ($d.Short) { $d.Short + ' ' } else { '' }), $d.InstanceId) 'WARN'
        $lines += ('{0}' -f $d.Name); $lines += ('  id    : {0}' -f $d.InstanceId); if ($d.Short) { $lines += ('  chip  : {0}' -f $d.Short); $lines += ('  lookup: {0}' -f $d.Url) }; $lines += ''
    }
    $lines += 'What to do: on another computer open the lookup link, find the chip or the board maker driver, unzip it into a folder with the .inf files,'
    $lines += 'put that folder in C:\Deploy\Drivers (see docs\drivers.md, "Drivers collected from a working computer"), then in an administrator PowerShell run:'
    $lines += '  powershell.exe -File C:\Deploy\Start-Deploy.ps1 -ConfigPath C:\Deploy\work\config.chosen.json -Redo drivers_before,software'
    try { $lines | Set-Content -Path (Join-Path $WorkDir 'missing-network-drivers.txt') -Encoding ASCII } catch { }
}

function Install-LocalDrivers {
    # Drivers collected earlier with Tools\Export-Drivers.ps1 (Deploy\Drivers\<machine>\...). Installed with pnputil before the
    # network test, so the network card of THIS machine comes up without downloading anything or running the driver installer.
    # A folder with machine.json belongs to one computer and is used only there; a folder without is used everywhere.
    if (-not [bool](Get-Opt (Get-Opt $Config 'drivers' $null) 'local_drivers' $true)) { Write-Log 'local driver folder is off'; return }
    $folders = @(Get-LocalDriverFolders $DeployRoot)
    if ($folders.Count -eq 0) { Write-Log 'no driver folders in Deploy\Drivers'; return }
    foreach ($f in @($folders | Where-Object { -not $_.Included })) { Write-Log "driver folder $($f.Name) skipped: $($f.Reason)" }
    $use = @($folders | Where-Object { $_.Included })
    foreach ($f in $use) {
        if ($DryRun) { Write-Log "DRYRUN would install the $($f.InfCount) driver package(s) in Deploy\Drivers\$($f.Name) with pnputil ($($f.Reason))"; continue }
        Invoke-Change "install the $($f.InfCount) driver package(s) in Drivers\$($f.Name) with pnputil ($($f.Reason))" {
            # 0 = done, 3010 = done but a restart is needed, 259 = nothing matched a device here (they stay in the driver store)
            [void](Invoke-Native 'pnputil.exe' @('/add-driver', (Join-Path $f.Path '*.inf'), '/subdirs', '/install') @(0, 259, 3010))
        }
        $script:LocalDriversInstalled = $true
    }
}

function Get-W11diWaitMinutes {
    # How long W11DI may start new driver packages: 30 minutes, or drivers.w11di.wait_minutes when that is a whole number from 1 to 240. With the
    # index made beforehand a run takes a minute or two; without it W11DI first indexes the packs (about 12 minutes for 24 packs).
    param($Cfg)
    $n = 0
    if ([int]::TryParse([string](Get-Opt $Cfg 'wait_minutes' 30), [ref]$n) -and $n -ge 1 -and $n -le 240) { return $n }
    return 30
}

function Install-W11diDrivers {
    # W11DI reads the SDI/SDIO driver packs with its own careful rules and installs headless, with no window:
    # missing drivers when the match is exact and the driver is made for Windows 10/11, plus such upgrades for devices that are not
    # core devices (mode Default; mode Missing = missing only). Working USB, storage, chipset and other core drivers are never
    # replaced. It backs up the drivers it replaces; "W11DI.exe -Undo" in an administrator prompt takes the run back out.
    # Runs in drivers_before, after the collected drivers and before the network test, so a missing Wi-Fi driver is in before
    # anything downloads. Exit codes: 0 done, 1 some failed, 2 could not run, 3010 done and a restart is needed.
    $drv = Get-Opt $Config 'drivers' $null
    $cfg = Get-Opt $drv 'w11di' $null
    if (-not $cfg -or -not (Get-Opt $cfg 'enabled' $false)) { Write-Log 'W11DI is off in config'; return }
    $mode = [string](Get-Opt $cfg 'mode' 'Default'); if (@('Default', 'Missing') -notcontains $mode) { $mode = 'Default' }
    $hit = Find-W11di -Exe ([string](Get-Opt $cfg 'exe' '')) -Folder ([string](Get-Opt $cfg 'folder' 'C:\Deploy\W11DI'))
    $packs = Get-W11diPacks $cfg (Get-Opt $drv 'snappy_driver_installer' $null)
    $minutes = Get-W11diWaitMinutes $cfg
    if ($DryRun) {
        Write-Log ("DRYRUN would run W11DI headless (mode {0}, no new driver after {1} minutes): {2}, packs {3}" -f $mode, $minutes,
            $(if ($hit) { $hit.Exe } else { 'W11DI.exe NOT FOUND' }), $(if ($packs) { $packs } else { 'NOT FOUND' }))
        return
    }
    if (-not $hit) {
        Write-Log 'W11DI.exe not found: not configured, not in C:\Deploy\W11DI, not in \Deploy\W11DI, \W11DI*, \install\W11DI* or \Tools\W11DI* on the stick or another W11PPI drive' 'ERROR'
        [void]$script:Failures.Add('W11DI: W11DI.exe not found (publish it with Tools\Publish.ps1 in the W11DI repo into Deploy\W11DI)')
        return
    }
    if (-not $packs) {
        Write-Log 'W11DI: no driver packs found (drivers.w11di.packs, or the drivers folder of the Snappy Driver Installer copy)' 'ERROR'
        [void]$script:Failures.Add('W11DI: no driver packs found')
        return
    }
    $report = Join-Path $WorkDir 'w11di-report.json'
    $log = Join-Path $WorkDir 'w11di.log'
    Write-Log ("W11DI: {0} ({1}), packs {2}" -f $hit.Exe, $hit.How, $packs)
    Invoke-Change "W11DI: install drivers headless (mode $mode, no new driver after $minutes minutes; log $log, report $report)" {
        # -Index first: unchanged packs are skipped in seconds; a pack without an index is indexed here.
        # -StopAfter ends W11DI between two driver packages. The kill is only for a W11DI that hangs: it can cut a driver install in half,
        # so it comes 15 minutes later, time for the package that is being installed.
        $code = Invoke-WithTimeout $hit.Exe @('-Packs', $packs, '-Index', '-Headless', '-Mode', $mode, '-Report', $report, '-StopAfter', "$minutes") ($minutes + 15) -LogPath $log
        if ($code -eq 3010) { $script:RebootRequested = $true }
        elseif ($code -eq 1) { throw "W11DI did not install every driver: some failed, or the $minutes minutes (drivers.w11di.wait_minutes) were up (exit 1); see $log and $report" }
        elseif ($code -ne 0) { throw "W11DI could not run (exit $code); see $log. If it says 'unknown switch: -StopAfter', this W11DI is too old: publish it again into Deploy\W11DI" }
    }
    $script:W11diRan = $true
}

function Install-Drivers {
    param([string]$When)   # 'before_software' or 'after_software': the stage runs twice, only the matching one acts
    # Snappy Driver Installer (SDI, sdi-tool.org) or Snappy Driver Installer Origin (SDIO, snappy-driver-installer.org). Runs after the
    # software stage and waits until it is closed, so the final reboot never happens under a running driver install. The exe is
    # SDI_R####.exe / SDI_x64_R####.exe or SDIO_R####.exe / SDIO_x64_R####.exe (all match SDI*.exe, see Find-DriverInstallerExe).
    $sdi = Get-Opt (Get-Opt $Config 'drivers' $null) 'snappy_driver_installer' $null
    if (-not $sdi -or -not (Get-Opt $sdi 'enabled' $false)) { Write-Log 'driver installer disabled in config'; return }
    # run_when: before_software | after_software | auto. "auto" tests the network first: when it does not work the drivers
    # (Wi-Fi, network card) come first, because nothing after this can download; when it works the installer runs last.
    $runWhen = [string](Get-Opt $sdi 'run_when' 'auto')
    if ($runWhen -eq 'auto') {
        if ($DryRun) { if ($When -eq 'before_software') { Write-Log 'DRYRUN would: test the network; if it fails run Snappy Driver Installer first, otherwise after the software' }; return }
        if ($When -eq 'before_software') {
            $net = $(if ($script:LocalDriversInstalled -or $script:W11diRan) { Wait-Network 45 } else { Test-Network })   # a just-installed network driver needs a moment to get an address
            if ($net.Ok) { Write-Log "network test passed ($($net.Detail)): the driver installer will run after the software"; return }
            Write-Log "network test failed ($($net.Level): $($net.Detail)): running the driver installer first" 'WARN'
            Write-MissingDriverReport
            $script:SdiRanFirst = $true
        } elseif ($script:SdiRanFirst) { Write-Log 'driver installer already ran first (network test failed then)'; return }
    } elseif ($runWhen -ne $When) { Write-Log "driver installer is set to run $runWhen, not now"; return }
    if ($DryRun) { Write-Log ('DRYRUN would: start Snappy Driver Installer and wait until it is closed (at most {0} minutes)' -f (Get-SdiWaitMinutes $sdi)); return }

    # Local copy only: the portable SDI folder (exe + driver packs + indexes) ships on the install media.
    # Nothing is downloaded and no package manager is used for this step.
    # Find-DriverInstaller (Common.ps1, the wizard uses the same): the browsed exe, the configured folder, then the usual places
    # on the local W11PPI drives only (\install\SDI* on the stick, and so on; never a drive without a W11PPI mark).
    $folder = Get-Opt $sdi 'folder' 'C:\Deploy\SDI'
    $hit = Find-DriverInstaller -Exe ([string](Get-Opt $sdi 'exe' '')) -Folder $folder
    if (-not $hit) {
        Write-Log "SDI executable not found: not browsed, not in $folder, not in \Deploy\SDI, \SDI*, \install\SDI* or \Tools\SDI* on a W11PPI drive (the stick)" 'ERROR'
        [void]$script:Failures.Add("driver installer: no SDI*.exe or SDIO*.exe in $folder or on the W11PPI stick")
        return
    }
    $exe = $hit.Exe
    Write-Log ("driver installer: {0} ({1}, {2} driver pack(s))" -f $exe, $hit.How, $hit.Packs)
    $argList = @(Get-Opt $sdi 'extra_args' @())   # command-line options of the exe, unverified; empty by default
    $theme = [string](Get-Opt $sdi 'theme' '')
    if ($theme) {
        # SDI keeps its settings as command-line style lines in sdi.cfg next to the exe, e.g. "-theme:Coax".
        Invoke-Change "SDI theme: $theme" {
            $sdiDir = Split-Path $exe
            $themesDir = Join-Path $sdiDir 'tools\SDI\themes'
            $ours = Join-Path $DeployRoot "SDI-themes\$theme.txt"
            if ((Test-Path $ours) -and (Test-Path $themesDir) -and -not (Test-Path (Join-Path $themesDir "$theme.txt"))) {
                Copy-Item $ours $themesDir
                $oursImages = Join-Path $DeployRoot "SDI-themes\$theme"   # the theme's image folder, if it has one
                if (Test-Path $oursImages) { Copy-Item $oursImages $themesDir -Recurse -Force }
            }
            $cfg = Join-Path $sdiDir 'sdi.cfg'
            if (-not (Test-Path $cfg)) { throw "sdi.cfg not found next to $exe" }
            $txt = Get-Content $cfg -Raw -Encoding Default
            if ($txt -match '"-theme:[^"]*"') { $txt = [regex]::Replace($txt, '"-theme:[^"]*"', ('"-theme:' + $theme + '"')) }
            else { $txt = $txt.TrimEnd() + "`r`n" + '"-theme:' + $theme + '"' + "`r`n" }
            Set-Content -Path $cfg -Value $txt -Encoding Default
        }
    }
    $lang = [string](Get-Opt $sdi 'language' '')   # a file name from tools\SDI\langs, e.g. English
    if ($lang) {
        Invoke-Change "SDI language: $lang" {
            $cfg = Join-Path (Split-Path $exe) 'sdi.cfg'
            if (-not (Test-Path $cfg)) { throw "sdi.cfg not found next to $exe" }
            $txt = Get-Content $cfg -Raw -Encoding Default
            if ($txt -match '"-lang:[^"]*"') { $txt = [regex]::Replace($txt, '"-lang:[^"]*"', ('"-lang:' + $lang + '"')) }
            else { $txt = $txt.TrimEnd() + "`r`n" + '"-lang:' + $lang + '"' + "`r`n" }
            Set-Content -Path $cfg -Value $txt -Encoding Default
        }
    }
    $waitMinutes = Get-SdiWaitMinutes $sdi
    Invoke-Change "start Snappy Driver Installer ($exe) and wait for it to be closed (at most $waitMinutes minutes)" {
        Start-DriverInstaller $exe $argList $waitMinutes
        $script:RebootRequested = $true
    }
}
