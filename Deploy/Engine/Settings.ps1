# Engine\Settings.ps1 - the settings stage: computer name, power, lockout, Remote Desktop, access guard, patch window, hardening glue.
# Dot-sourced by Start-Deploy.ps1: only function definitions here, no code that runs. The functions use the script's own
# variables ($Config, $DryRun, $WorkDir, $Failures, ...) and $DeployRoot (the Deploy folder), never $PSScriptRoot, which in a
# dot-sourced file is this folder. Keep this file ASCII only.

function Initialize-Settings {
    $s = $Config.settings

    if ($Config.computer_name -and $Config.computer_name -ne '*' -and $Config.computer_name -ne $env:COMPUTERNAME) {
        Invoke-Change "rename computer to $($Config.computer_name)" { Rename-Computer -NewName $Config.computer_name -Force }
        $script:RebootRequested = $true
    }
    if ($Config.timezone) {
        Invoke-Change "time zone $($Config.timezone)" { Set-TimeZone -Id $Config.timezone }
    }

    if (Get-Opt $s 'never_sleep' $true) {
        Invoke-Change 'power: high performance, never sleep or hibernate' {
            $errs = @()   # one refused setting must not skip the rest, but all of them are reported
            foreach ($a in @(@('/setactive', 'SCHEME_MIN'), @('/change', 'standby-timeout-ac', '0'), @('/change', 'monitor-timeout-ac', '0'),
                             @('/change', 'hibernate-timeout-ac', '0'), @('/hibernate', 'off'))) {
                try { [void](Invoke-Native 'powercfg.exe' $a) } catch { $errs += $_.Exception.Message }
            }
            if ($errs.Count) { throw ($errs -join ' | ') }
        }
        Invoke-Change 'no screensaver, no inactivity lock' {
            $p = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Control Panel\Desktop'
            New-Item -Path $p -Force | Out-Null
            Set-ItemProperty -Path $p -Name ScreenSaveActive -Value '0' -Type String
            $sys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
            Set-ItemProperty -Path $sys -Name InactivityTimeoutSecs -Value 0 -Type DWord
        }
    }

    $lockout = Get-LockoutThreshold $s   # 10 by default; 0 (no lockout) only when the settings ask for it
    Invoke-Change "account lockout threshold $lockout$(if ($lockout -eq 0) { ' (an account never locks)' })" { [void](Invoke-Native 'net.exe' @('accounts', "/lockoutthreshold:$lockout")) }
    $minPw = Get-MinPasswordLength $s   # the same number the wizard and the Run script enforce, now also Windows policy
    Invoke-Change "minimum password length $minPw" { [void](Invoke-Native 'net.exe' @('accounts', "/minpwlen:$minPw")) }
    if (Get-Opt $s 'password_never_expires' $false) {
        Invoke-Change 'maximum password age unlimited' { [void](Invoke-Native 'net.exe' @('accounts', '/maxpwage:unlimited')) }
    }

    $rdp = Get-Opt $s 'rdp' $null
    $rdpGo = $false
    if ($rdp -and (Get-Opt $rdp 'enabled' $false) -and -not (Get-Opt $s 'password_never_expires' $false)) {
        Write-Log 'Remote Desktop is on and passwords expire (Windows: after 42 days). An expired password cannot be changed over Remote Desktop, only at the PC itself: change it in time, or set "password_never_expires"' 'WARN'
    }
    if ($rdp -and (Get-Opt $rdp 'enabled' $false)) {
        # The address list is checked and the firewall rules are restricted FIRST, only then is anything switched on. A typo in the
        # list (or a rule that will not take it) leaves Remote Desktop off and shows up in the problem list: it must never end up open to Any.
        $from = $null
        try { $from = @(Get-FirewallAddressList (Get-Opt $rdp 'allowed_from' @('LocalSubnet'))) }
        catch {
            $msg = "Remote Desktop was NOT switched on: $($_.Exception.Message)"
            Write-Log $msg 'ERROR'
            [void]$script:Failures.Add($msg)
        }
        if ($from) {
            if (@($from | Where-Object { Test-FirewallAddressAny $_ }).Count -gt 0) {
                Write-Log 'WARNING: Remote Desktop is allowed from ANY address, including the internet. Anyone who can guess a password can try it.' 'WARN'
            }
            $failuresBefore = $script:Failures.Count
            Invoke-Change ("RDP firewall rules: open only to " + ($from -join ', ') + " (restricted first, then enabled)") { Set-RdpFirewallRules -Addresses $from }
            if ($script:Failures.Count -gt $failuresBefore) { Write-Log 'Remote Desktop was NOT switched on: the firewall rules could not be restricted (they were switched off again)' 'ERROR' }
            else { $rdpGo = $true }
        }
    }
    if ($rdpGo) {
        $ts = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
        Invoke-Change 'enable Remote Desktop' { Set-ItemProperty -Path $ts -Name fDenyTSConnections -Value 0 -Type DWord }
        $nla = if (Get-Opt $rdp 'nla' $true) { 1 } else { 0 }
        Invoke-Change "RDP network level authentication = $nla" {
            Set-ItemProperty -Path "$ts\WinStations\RDP-Tcp" -Name UserAuthentication -Value $nla -Type DWord
        }
        if (Get-Opt $rdp 'unlimited_sessions_time' $false) {
            Invoke-Change 'RDP: no idle, disconnect or connection time limits, keep-alive on' {
                $pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
                New-Item -Path $pol -Force | Out-Null
                foreach ($n in 'MaxIdleTime', 'MaxDisconnectionTime', 'MaxConnectionTime', 'fResetBroken') {
                    Set-ItemProperty -Path $pol -Name $n -Value 0 -Type DWord
                }
                Set-ItemProperty -Path $pol -Name KeepAliveEnable   -Value 1 -Type DWord
                Set-ItemProperty -Path $pol -Name KeepAliveInterval -Value 1 -Type DWord
            }
        }
        Invoke-Change 'TermService: automatic start, restart on failure' {
            Set-Service -Name TermService -StartupType Automatic
            [void](Invoke-Native 'sc.exe' @('failure', 'TermService', 'reset=', '86400', 'actions=', 'restart/5000/restart/5000/restart/5000'))
            Start-Service -Name TermService -ErrorAction SilentlyContinue
        }
    }

}

function Invoke-Hardening {
    # The ticked items of Hardening\*.json. After the driver installer, so the network card has its driver.
    # The current values are saved first; Hardening.ps1 -Undo puts them back.
    # -Late: the second pass, after the software stage. An item that was "not on this machine" the first time (the recovery of the
    # Tailscale, Docker or SSH service, which only exist once the software is installed) is applied now; items that are already right
    # are left alone.
    param([switch]$Late)
    $h = Get-Opt $Config 'hardening' $null
    $all = @(Get-HardeningItems $DeployRoot)
    if ($all.Count -eq 0) { Write-Log 'no hardening items'; return }
    $ids = Get-Opt $h 'items' $null                    # no list in the config = every item
    $items = $(if ($null -eq $ids) { @($all | Where-Object { Test-HardeningWanted $_ $h }) } else { @($all | Where-Object { @($ids) -contains $_.id }) })
    $items = @($items | Where-Object { -not (Get-Opt $_ 'check_only' $false) })
    $adapter = [string](Get-Opt $h 'adapter' 'auto')
    if ($DryRun) {
        if ($Late) { Write-Log 'DRYRUN would: apply the tweaks that were not possible before the software was installed (a service that did not exist yet, such as Tailscale, Docker or SSH), if any'; return }
        foreach ($i in $items) { Write-Log "DRYRUN would harden: $($i.desc)" }
        return
    }
    if ($items.Count -eq 0) { Write-Log 'hardening: nothing selected'; return }
    if ($adapter -eq 'auto') { $adapter = Get-AutoAdapter }
    if ($Late) {
        $items = @(Get-PendingHardening $items $adapter)
        if ($items.Count -eq 0) { Write-Log 'hardening after the software: nothing new to apply'; return }
        Write-Log ('hardening after the software: {0} item(s) now possible: {1}' -f $items.Count, (($items | ForEach-Object { $_.id }) -join ', '))
    }
    $backup = Join-Path $env:ProgramData ('W11PPI\hardening-backup-{0:yyyyMMdd-HHmmss}.json' -f (Get-Date))
    $before = $script:Failures.Count
    Invoke-Change "save the current values of the hardening items to $backup" { Save-HardeningBackup $items $adapter $backup }
    if ($script:Failures.Count -gt $before) {
        Write-Log 'the tweaks were NOT applied: without the saved old values nobody could undo them. To try again: -Redo hardening' 'ERROR'
        [void]$script:Failures.Add('the tweaks were not applied, because the old values could not be saved')
        return
    }
    # one change at a time; after each change to the network card it waits for the link to return and rolls the item back if it does not
    Invoke-Change 'apply the hardening items' {
        Invoke-HardeningApply $items $adapter {
            param($m)
            $bad = ($m -match 'FAILED|WARNING')
            Write-Log $m $(if ($bad) { 'ERROR' } else { 'INFO' })
            if ($bad) { [void]$script:Failures.Add($m.Trim()) }
        }
    }
}

function Install-AccessGuard {
    # A scheduled task (SYSTEM, at start-up and every 15 minutes) that keeps remote access working, see Access-Guard.ps1.
    $rdp = Get-Opt $Config.settings 'rdp' $null
    if (-not $rdp -or -not (Get-Opt $rdp 'enabled' $false)) { return }
    $mode = Get-GuardMode (Get-Opt $rdp 'access_guard' $null)   # report (default) | repair (only when asked for) | off
    if ($mode -eq 'off') { Write-Log 'access guard is off'; return }
    try { $from = @(Get-FirewallAddressList (Get-Opt $rdp 'allowed_from' @('LocalSubnet'))) }
    catch { Write-Log "access guard not installed: the list of allowed addresses is not usable ($($_.Exception.Message))" 'WARN'; return }
    $dest = Join-Path $env:ProgramData 'W11PPI'
    $reserved = Get-ReservedUserNames
    $users = @($Config.users | Where-Object { -not (Test-UserName ([string]$_.name) $reserved) } | ForEach-Object { [pscustomobject]@{ name = [string]$_.name; admin = [bool](Get-Opt $_ 'admin' $false) } })
    if ($DryRun) {
        Write-Log ("DRYRUN would install the access guard in {0} (start-up and every 15 minutes) for RDP, its firewall rule and the accounts: {1}" -f $(if ($mode -eq 'repair') { 'repair mode' } else { 'report-only mode (it only logs what is off)' }), (($users | ForEach-Object { $_.name }) -join ', '))
        return
    }
    Invoke-Change 'install the access guard (scheduled task W11PPI-AccessGuard)' {
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        Copy-Item -Path (Join-Path $DeployRoot 'Access-Guard.ps1') -Destination $dest -Force
        Copy-Item -Path (Join-Path $DeployRoot 'Firewall-Lib.ps1') -Destination $dest -Force   # the guard dot-sources it
        [pscustomobject]@{
            repair = ($mode -eq 'repair')
            users = $users; allowed_from = $from; make_network_private = [bool](Get-Opt $rdp 'make_network_private' $false); nla = [bool](Get-Opt $rdp 'nla' $true)
            lockout_threshold = (Get-LockoutThreshold $Config.settings); password_never_expires = [bool](Get-Opt $Config.settings 'password_never_expires' $false)
        } | ConvertTo-Json -Depth 5 | Set-Content -Path (Join-Path $dest 'access-guard.json') -Encoding ASCII
        $action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $dest 'Access-Guard.ps1'))
        $trigs   = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 15)))
        $princ   = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        $set     = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
        Register-ScheduledTask -TaskName 'W11PPI-AccessGuard' -Action $action -Trigger $trigs -Principal $princ -Settings $set -Force
        Start-ScheduledTask -TaskName 'W11PPI-AccessGuard'
    }
}

function Get-PatchWindowArgs {
    # The schtasks.exe arguments for the patch window. schtasks (not New-ScheduledTaskTrigger) because only schtasks can say
    # "the FIRST Sunday of every month"; its day codes (MON..SUN) work in every language. Throws on a value it cannot use.
    param($Pw, [string]$Script)
    $day = ([string](Get-Opt $Pw 'day' 'SUN')).ToUpper()
    if ($day.Length -gt 3) { $day = $day.Substring(0, 3) }
    if (@('MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN') -notcontains $day) { throw "patch window: unknown day '$day'" }
    $time = [string](Get-Opt $Pw 'time' '03:00')
    if ($time -notmatch '^([01]\d|2[0-3]):[0-5]\d$') { throw "patch window: time '$time' is not HH:mm" }
    $week = ([string](Get-Opt $Pw 'week' 'third')).ToLower()
    $a = @('/create', '/tn', 'W11PPI-PatchWindow', '/tr', "powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script", '/ru', 'SYSTEM', '/rl', 'HIGHEST', '/f', '/st', $time)
    if ($week -eq 'every') { $a += @('/sc', 'WEEKLY', '/d', $day) }
    else {
        $mo = @{ first = 'FIRST'; second = 'SECOND'; third = 'THIRD'; fourth = 'FOURTH'; last = 'LAST' }[$week]
        if (-not $mo) { throw "patch window: unknown week '$week'" }
        $a += @('/sc', 'MONTHLY', '/mo', $mo, '/d', $day)
    }
    return $a
}

function Install-PatchWindow {
    # A scheduled task that installs Windows updates (and restarts, if allowed) at a fixed time, see Patch-Window.ps1.
    $pw = Get-Opt $Config.settings 'patch_window' $null
    if (-not $pw -or -not (Get-Opt $pw 'enabled' $false)) { Write-Log 'patch window off'; return }
    $dest = Join-Path $env:ProgramData 'W11PPI'
    $script = Join-Path $dest 'Patch-Window.ps1'
    $restart = [bool](Get-Opt $Config.settings 'allow_deploy_reboots' $true)   # "Never restart by itself" ticked = no restart in the window either
    $schArgs = @(Get-PatchWindowArgs $pw $script)   # throws early on a bad value, also in a dry run ($args is a reserved name)
    if ($DryRun) {
        Write-Log ("DRYRUN would install the patch window: {0} {1} at {2}, restart after updates: {3}" -f (Get-Opt $pw 'week' 'third'), (Get-Opt $pw 'day' 'SUN'), (Get-Opt $pw 'time' '03:00'), $(if ($restart) { 'yes' } else { 'no (never restart by itself)' }))
        return
    }
    Invoke-Change 'install the patch window (scheduled task W11PPI-PatchWindow)' {
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        Copy-Item -Path (Join-Path $DeployRoot 'Patch-Window.ps1') -Destination $dest -Force
        # day and time: the script restarts only when it runs in the window, not when it catches up on a missed one
        [pscustomobject]@{ restart = $restart; restart_delay_seconds = 120; day = $schArgs[$schArgs.IndexOf('/d') + 1]; time = $schArgs[$schArgs.IndexOf('/st') + 1] } | ConvertTo-Json | Set-Content -Path (Join-Path $dest 'patch-window.json') -Encoding ASCII
        [void](Invoke-Native 'schtasks.exe' $schArgs)
        # Settings only: Set-ScheduledTask -InputObject fails ("invalid parameter") on a task schtasks made with a monthly trigger.
        # StartWhenAvailable = a window missed because the machine was off runs at the next start (and then does not restart the machine).
        $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 3)
        [void](Set-ScheduledTask -TaskName 'W11PPI-PatchWindow' -Settings $set)
    }
}
