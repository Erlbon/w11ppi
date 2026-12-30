# Hardening-Lib.ps1 - read, change and back up the "hardening" items of Deploy\Hardening\*.json.
# Used by Start-Deploy.ps1 (the hardening stage), by Hardening.ps1 (-Check / -Undo) and by the wizard page.
# Item types: nic_property, nic_power_mgmt, powercfg, registry, task_state, service_start, service_recovery, defender_exclusion, maintenance_task,
# event_log_size, event_log_channel, pagefile, system_restore, windows_feature, defender_preference, asr_rule, smb_server,
# security_state (check only). See Deploy\Hardening\README.md. ASCII only.

function Get-HardeningItems {
    # Every item of every Hardening\*.json (files starting with _ are ignored), each tagged with the file's "title" as .group
    param([string]$Root)
    $dir = Join-Path $Root 'Hardening'
    $items = New-Object System.Collections.ArrayList
    if (Test-Path $dir) {
        foreach ($f in @(Get-ChildItem -Path $dir -Filter '*.json' | Where-Object { $_.Name -notlike '_*' } | Sort-Object Name)) {
            try { $m = Get-Content -Path $f.FullName -Raw | ConvertFrom-Json } catch { throw "hardening file $($f.Name) is not valid JSON: $($_.Exception.Message)" }
            foreach ($i in @($m.items)) {
                if (-not $i.id -or -not $i.type) { throw "hardening file $($f.Name): every item needs an id and a type" }
                Set-Prop $i 'group' ([string](Get-Opt $m 'title' $f.BaseName))
                [void]$items.Add($i)
            }
        }
    }
    return @($items)
}

function Test-HardeningDefaultOn {
    # An item says "default": false when it must start unticked and only be applied when someone picks it on purpose.
    param($Item)
    $p = $Item.PSObject.Properties['default']
    return (-not $p) -or ($p.Value -ne $false)
}

function Test-HardeningWanted {
    # Is an item applied when the config has no explicit "items" list? Its default, plus the ids a machine preset switches on
    # ("hardening": { "on": [ ... ] }, for items that are off by default such as the fixed pagefile), minus "off" ids.
    param($Item, $HardeningConfig)
    $id = [string]$Item.id
    if (@(Get-Opt $HardeningConfig 'off' @()) -contains $id) { return $false }
    if (@(Get-Opt $HardeningConfig 'on' @()) -contains $id) { return $true }
    return (Test-HardeningDefaultOn $Item)
}

function Get-AutoAdapter {
    # the first physical adapter that is up, wired ones before Wi-Fi; "Ethernet" when none can be found
    try {
        $a = Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' } |
            Sort-Object { if ($_.InterfaceDescription -match 'Wi-?Fi|Wireless|WLAN') { 1 } else { 0 } } | Select-Object -First 1
        if ($a) { return [string]$a.Name }
    } catch { }
    return 'Ethernet'
}

function Get-NicClassKey {
    param([string]$Adapter)
    $desc = (Get-NetAdapter -Name $Adapter -ErrorAction Stop).InterfaceDescription
    Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue |
        Where-Object { (Get-ItemProperty $_.PSPath -Name DriverDesc -ErrorAction SilentlyContinue).DriverDesc -eq $desc } | Select-Object -First 1
}

function Get-PowerIndex {
    # The AC value of a power setting. powercfg's labels are translated, so read the last two 0x........ numbers: AC, then DC.
    param([string]$Subgroup, [string]$Setting)
    $txt = (& powercfg.exe /qh SCHEME_CURRENT $Subgroup $Setting 2>$null) -join "`n"
    $m = [regex]::Matches($txt, '0x[0-9a-fA-F]{8}')
    if ($m.Count -lt 2) { return $null }
    return [Convert]::ToInt32($m[$m.Count - 2].Value.Substring(2), 16)
}

function Get-HardeningState {
    # -> @{ Supported = does this machine have the setting; Value = what it is now }. Some types add Raw: what Value does not say but
    # an undo needs (delayed start, a service's own recovery settings, the network card's own power value).
    param($Item, [string]$Adapter)
    $none = [pscustomobject]@{ Supported = $false; Value = $null }
    switch ($Item.type) {
        'nic_property' {
            $p = Get-NetAdapterAdvancedProperty -Name $Adapter -DisplayName $Item.name -ErrorAction SilentlyContinue
            if (-not $p) { return $none }
            return [pscustomobject]@{ Supported = $true; Value = [string]$p.DisplayValue }
        }
        'nic_power_mgmt' {
            try { $k = Get-NicClassKey $Adapter } catch { return $none }
            if (-not $k) { return $none }
            $pc = (Get-ItemProperty $k.PSPath -Name PnPCapabilities -ErrorAction SilentlyContinue).PnPCapabilities
            return [pscustomobject]@{ Supported = $true; Value = $(if ($pc -eq 24) { 'Disabled' } else { 'Enabled' }); Raw = $pc }
        }
        'powercfg' {
            $v = Get-PowerIndex $Item.subgroup $Item.setting
            return [pscustomobject]@{ Supported = ($null -ne $v); Value = $v }
        }
        'registry' {
            $p = Get-ItemProperty -Path $Item.path -Name $Item.name -ErrorAction SilentlyContinue
            return [pscustomobject]@{ Supported = $true; Value = $(if ($p) { $p.($Item.name) } else { $null }) }
        }
        'task_state' {
            $t = Get-ScheduledTask -TaskPath $Item.taskpath -TaskName $Item.taskname -ErrorAction SilentlyContinue
            if (-not $t) { return $none }
            return [pscustomobject]@{ Supported = $true; Value = $(if ($t.State -eq 'Disabled') { 'Disabled' } else { 'Enabled' }) }
        }
        'service_start' {
            $s = Get-Service -Name $Item.service -ErrorAction SilentlyContinue
            if (-not $s) { return $none }
            $delayed = (Get-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $Item.service) -Name DelayedAutostart -ErrorAction SilentlyContinue).DelayedAutostart
            return [pscustomobject]@{ Supported = $true; Value = [string]$s.StartType; Raw = $(if ($delayed -eq 1) { 'delayed' }) }
        }
        'service_recovery' {
            if (-not (Get-Service -Name $Item.service -ErrorAction SilentlyContinue)) { return $none }
            $fa = (Get-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $Item.service) -Name FailureActions -ErrorAction SilentlyContinue).FailureActions
            $v = 'None'
            # FailureActions: 20 byte header, then 8 bytes per action (type, delay); type 1 = restart the service
            if ($fa -and $fa.Length -ge 28 -and [BitConverter]::ToInt32($fa, 20) -eq 1) { $v = 'Restart' }
            return [pscustomobject]@{ Supported = $true; Value = $v; Raw = $(if ($fa) { [Convert]::ToBase64String($fa) }) }
        }
        'defender_exclusion' {
            try { $ex = @((Get-MpPreference -ErrorAction Stop).ExclusionPath) } catch { return $none }
            $all = $true
            foreach ($p in @($Item.paths)) { if ($ex -notcontains [Environment]::ExpandEnvironmentVariables([string]$p)) { $all = $false } }
            return [pscustomobject]@{ Supported = $true; Value = $(if ($all) { 'Excluded' } else { 'Scanned' }) }
        }
        'maintenance_task' {
            $t = Get-ScheduledTask -TaskName $Item.taskname -ErrorAction SilentlyContinue
            return [pscustomobject]@{ Supported = $true; Value = $(if ($t) { 'Installed' } else { 'None' }) }
        }
        'event_log_size' {
            # value: the largest size of the log in MB (Windows wraps the oldest events when it is full)
            $l = Get-WinEvent -ListLog ([string]$Item.log) -ErrorAction SilentlyContinue
            if (-not $l) { return $none }
            return [pscustomobject]@{ Supported = $true; Value = [int]([int64]$l.MaximumSizeInBytes / 1MB) }
        }
        'event_log_channel' {
            # value: Enabled / Disabled (an operational channel that Windows ships switched off)
            $l = Get-WinEvent -ListLog ([string]$Item.log) -ErrorAction SilentlyContinue
            if (-not $l) { return $none }
            return [pscustomobject]@{ Supported = $true; Value = $(if ($l.IsEnabled) { 'Enabled' } else { 'Disabled' }) }
        }
        'pagefile' {
            # value: a fixed size in MB on the system drive (minimum = maximum), or "auto" (managed by Windows)
            $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
            if (-not $cs) { return $none }
            if ($cs.AutomaticManagedPagefile) { return [pscustomobject]@{ Supported = $true; Value = 'auto' } }
            $pf = @(Get-CimInstance Win32_PageFileSetting -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "$($env:SystemDrive)*" })[0]
            $v = $(if ($pf -and $pf.InitialSize -eq $pf.MaximumSize -and $pf.MaximumSize -gt 0) { [string]$pf.MaximumSize } elseif ($pf) { 'custom' } else { 'none' })
            return [pscustomobject]@{ Supported = $true; Value = $v }
        }
        'system_restore' {
            # value: "<n>%" (on for the system drive, its restore points capped at n% of the drive) or "Off"
            $sr = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -ErrorAction SilentlyContinue
            if (-not $sr) { return $none }
            if ((Get-Opt $sr 'RPSessionInterval' 0) -ne 1) { return [pscustomobject]@{ Supported = $true; Value = 'Off' } }
            $vs = (& vssadmin.exe list shadowstorage "/for=$($env:SystemDrive)" 2>$null) -join "`n"
            $m = [regex]::Matches($vs, '\((\d+)\s*%\)')
            return [pscustomobject]@{ Supported = $true; Value = $(if ($m.Count) { $m[$m.Count - 1].Groups[1].Value + '%' } else { 'on' }) }
        }
        'windows_feature' {
            # value: Enabled / Disabled, for every feature in "features" (all must be on to count as Enabled)
            $states = @()
            foreach ($f in @($Item.features)) {
                $o = Get-WindowsOptionalFeature -Online -FeatureName ([string]$f) -ErrorAction SilentlyContinue
                if (-not $o) { return $none }
                $states += [string]$o.State
            }
            return [pscustomobject]@{ Supported = $true; Value = $(if (@($states | Where-Object { $_ -ne 'Enabled' -and $_ -ne 'EnablePending' }).Count -eq 0) { 'Enabled' } else { 'Disabled' }) }
        }
        'defender_preference' {
            try { $v = (Get-MpPreference -ErrorAction Stop).([string]$Item.name) } catch { return $none }
            if ($null -eq $v) { return $none }
            return [pscustomobject]@{ Supported = $true; Value = $(switch ([int]$v) { 0 { 'Disabled' } 1 { 'Enabled' } 2 { 'AuditMode' } default { [int]$v } }) }
        }
        'asr_rule' {
            try { $p = Get-MpPreference -ErrorAction Stop } catch { return $none }
            $ids = @($p.AttackSurfaceReductionRules_Ids | ForEach-Object { "$_".ToLower() })
            if ("$ids" -like 'n/a*') { return $none }   # Defender hides it from a non-administrator
            $n = [array]::IndexOf($ids, ([string]$Item.rule).ToLower())
            if ($n -lt 0) { return [pscustomobject]@{ Supported = $true; Value = 'NotConfigured' } }
            $a = [int]@($p.AttackSurfaceReductionRules_Actions)[$n]
            return [pscustomobject]@{ Supported = $true; Value = $(switch ($a) { 0 { 'Disabled' } 1 { 'Enabled' } 2 { 'AuditMode' } 6 { 'Warn' } default { $a } }) }
        }
        'smb_server' {
            try { $v = (Get-SmbServerConfiguration -ErrorAction Stop).([string]$Item.name) } catch { return $none }
            if ($null -eq $v) { return $none }   # the minimum dialect exists from Windows 11 24H2
            return [pscustomobject]@{ Supported = $true; Value = [int]$v }
        }
        'security_state' {
            # read only: a state Windows reports, never one the deploy changes
            try {
                $on = switch ($Item.name) {
                    'memory_integrity'  { @((Get-CimInstance -Namespace 'root\Microsoft\Windows\DeviceGuard' -ClassName Win32_DeviceGuard -ErrorAction Stop).SecurityServicesRunning) -contains 2 }
                    'tamper_protection' { [bool](Get-MpComputerStatus -ErrorAction Stop).IsTamperProtected }
                    # on by default since Windows 11 22H2, so no value means on
                    'driver_blocklist'  { (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config' -ErrorAction SilentlyContinue).VulnerableDriverBlocklistEnable -ne 0 }
                    'smb_signing'       { (Get-SmbServerConfiguration -ErrorAction Stop).RequireSecuritySignature -and (Get-SmbClientConfiguration -ErrorAction Stop).RequireSecuritySignature }
                    'smb1'              { [bool](Get-SmbServerConfiguration -ErrorAction Stop).EnableSMB1Protocol -or [bool](Get-Service -Name mrxsmb10 -ErrorAction SilentlyContinue) }
                    'firewall'          { @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop | Where-Object { "$($_.Enabled)" -ne 'True' }).Count -eq 0 }
                    # readable without elevation, unlike Get-BitLockerVolume; 1 = protection on
                    'bitlocker'         {
                        $v = (New-Object -ComObject Shell.Application).NameSpace("$($env:SystemDrive)\").Self.ExtendedProperty('System.Volume.BitLockerProtection')
                        if ($null -eq $v) { throw 'no answer' }
                        if ($v -eq 3) { 'Encrypting' } else { $v -eq 1 }
                    }
                    'rdp_nla' {
                        $policy = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services' -ErrorAction SilentlyContinue).UserAuthentication
                        if ($null -ne $policy) { $policy -eq 1 } else { (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -ErrorAction Stop).UserAuthentication -eq 1 }
                    }
                    'guest_account'     { [bool](Get-LocalUser -ErrorAction Stop | Where-Object { $_.SID.Value -like '*-501' }).Enabled }
                    default             { throw "unknown security state '$($Item.name)'" }
                }
            } catch { return $none }
            return [pscustomobject]@{ Supported = $true; Value = $(if ($on -is [string]) { $on } elseif ($on) { 'On' } else { 'Off' }) }
        }
        default { throw "unknown hardening item type '$($Item.type)' (item $($Item.id))" }
    }
}

function Test-HardeningSatisfied {
    # Is the machine already at the item's value, or stricter? "Audit" must never turn an enforced protection back into a log line,
    # nor a minimum SMB dialect come down.
    param($Item, $Value)
    if ([string]$Value -eq [string]$Item.value) { return $true }
    if (@('defender_preference', 'asr_rule') -contains $Item.type -and $Item.value -eq 'AuditMode') { return (@('Disabled', 'NotConfigured', '5') -notcontains [string]$Value) }
    if ($Item.type -eq 'smb_server') { return ([int]$Value -ge [int]$Item.value) }
    return $false
}

function Set-HardeningState {
    # Sets the item to $Value (the item's own "value" when applying, the backed-up one when undoing, with its $Raw: see
    # Get-HardeningState). Throws on failure.
    param($Item, [string]$Adapter, $Value, $Raw = $null)
    switch ($Item.type) {
        'nic_property' { Set-NetAdapterAdvancedProperty -Name $Adapter -DisplayName $Item.name -DisplayValue ([string]$Value) }
        'nic_power_mgmt' {
            $k = Get-NicClassKey $Adapter
            if (-not $k) { throw "no driver key found for adapter $Adapter" }
            if ([string]$Value -eq 'Disabled') { Set-ItemProperty -Path $k.PSPath -Name PnPCapabilities -Value 24 -Type DWord }
            elseif ($null -ne $Raw) { Set-ItemProperty -Path $k.PSPath -Name PnPCapabilities -Value ([int]$Raw) -Type DWord }
            else { Remove-ItemProperty -Path $k.PSPath -Name PnPCapabilities -ErrorAction SilentlyContinue }
            Restart-NetAdapter -Name $Adapter   # needed for it to take effect; the network drops for a few seconds
        }
        'powercfg' {
            & powercfg.exe /setacvalueindex SCHEME_CURRENT $Item.subgroup $Item.setting ([int]$Value) | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "powercfg exit code $LASTEXITCODE" }
            & powercfg.exe /setactive SCHEME_CURRENT | Out-Null
        }
        'registry' {
            if ($null -eq $Value) { Remove-ItemProperty -Path $Item.path -Name $Item.name -ErrorAction SilentlyContinue }
            else {
                if (-not (Test-Path $Item.path)) { New-Item -Path $Item.path -Force | Out-Null }
                Set-ItemProperty -Path $Item.path -Name $Item.name -Value $Value -Type ([string](Get-Opt $Item 'regtype' 'DWord'))
            }
            $svc = [string](Get-Opt $Item 'restart_service' '')
            if ($svc -and (Get-Service -Name $svc -ErrorAction SilentlyContinue)) { Restart-Service -Name $svc -Force -ErrorAction SilentlyContinue }
        }
        'service_start' {
            Set-Service -Name $Item.service -StartupType ([string]$Value)
            if ([string]$Value -eq 'Automatic' -and $Raw -eq 'delayed') {   # Set-Service has no word for it in Windows PowerShell
                $out = & sc.exe config $Item.service start= delayed-auto
                if ($LASTEXITCODE -ne 0) { throw "sc.exe config: $out" }
            }
            if ([string]$Value -eq 'Disabled') { Stop-Service -Name $Item.service -Force -ErrorAction SilentlyContinue }
            elseif ([string]$Value -eq 'Automatic' -and (Get-Service -Name $Item.service).Status -ne 'Running') { Start-Service -Name $Item.service -ErrorAction SilentlyContinue }
        }
        'service_recovery' {
            if ($Raw) { Set-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $Item.service) -Name FailureActions -Value ([Convert]::FromBase64String([string]$Raw)) -Type Binary; return }
            if ([string]$Value -eq 'Restart') { $out = & sc.exe failure $Item.service reset= 86400 actions= restart/60000/restart/60000/restart/60000 2>&1 }
            else { $out = & cmd.exe /c ('sc.exe failure {0} reset= 0 actions= ""' -f $Item.service) 2>&1 }
            if ($LASTEXITCODE -ne 0) { throw "sc.exe failure: $out" }
        }
        'defender_exclusion' {
            foreach ($p in @($Item.paths)) {
                $full = [Environment]::ExpandEnvironmentVariables([string]$p)
                if ([string]$Value -eq 'Excluded') { Add-MpPreference -ExclusionPath $full -ErrorAction Stop } else { Remove-MpPreference -ExclusionPath $full -ErrorAction Stop }
            }
        }
        'maintenance_task' {
            if ([string]$Value -ne 'Installed') { Unregister-ScheduledTask -TaskName $Item.taskname -Confirm:$false -ErrorAction SilentlyContinue; return }
            $dest = Join-Path $env:ProgramData 'W11PPI'
            New-Item -ItemType Directory -Force -Path $dest | Out-Null
            Copy-Item -Path (Join-Path $PSScriptRoot 'Maintenance.ps1') -Destination $dest -Force
            $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -Job {1}' -f (Join-Path $dest 'Maintenance.ps1'), $Item.job)
            $trig = $(switch ([string]$Item.schedule) {
                'startup' { New-ScheduledTaskTrigger -AtStartup }
                'daily'   { New-ScheduledTaskTrigger -Daily -At '03:15' }
                default   { New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '03:30' }
            })
            $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 2)
            Register-ScheduledTask -TaskName $Item.taskname -Action $act -Trigger $trig -Settings $set -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
            Start-ScheduledTask -TaskName $Item.taskname -ErrorAction SilentlyContinue   # one run now, so the panel has data
        }
        'task_state' {
            $disable = ([string]$Value -eq 'Disabled')
            try {
                if ($disable) { Disable-ScheduledTask -TaskPath $Item.taskpath -TaskName $Item.taskname -ErrorAction Stop | Out-Null }
                else { Enable-ScheduledTask -TaskPath $Item.taskpath -TaskName $Item.taskname -ErrorAction Stop | Out-Null }
            } catch {
                # the Update Orchestrator tasks refuse changes from an administrator; SYSTEM is allowed to
                Invoke-AsSystem ('schtasks.exe /change /tn "{0}{1}" /{2}' -f $Item.taskpath, $Item.taskname, $(if ($disable) { 'disable' } else { 'enable' }))
            }
            $now = (Get-ScheduledTask -TaskPath $Item.taskpath -TaskName $Item.taskname -ErrorAction SilentlyContinue).State
            if (($disable -and $now -ne 'Disabled') -or (-not $disable -and $now -eq 'Disabled')) { throw "the task is still $now" }
        }
        'event_log_size' {
            if ($null -eq $Value) { return }
            $l = Get-WinEvent -ListLog ([string]$Item.log) -ErrorAction Stop
            $l.MaximumSizeInBytes = [int64]$Value * 1MB
            $l.SaveChanges()
        }
        'event_log_channel' {
            $l = Get-WinEvent -ListLog ([string]$Item.log) -ErrorAction Stop
            $l.IsEnabled = ([string]$Value -eq 'Enabled')
            $l.SaveChanges()
        }
        'pagefile' {
            $v = [string]$Value
            $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
            if ($v -eq 'auto') { Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop; return }
            if ($v -notmatch '^\d+$') { return }   # "custom" or "none" from a backup: left as it is, not guessed
            if ($cs.AutomaticManagedPagefile) { Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $false } -ErrorAction Stop }
            $name = "$($env:SystemDrive)\pagefile.sys"
            $pf = @(Get-CimInstance Win32_PageFileSetting -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $name })[0]
            if (-not $pf) { $pf = New-CimInstance -ClassName Win32_PageFileSetting -Property @{ Name = $name } -ErrorAction Stop }
            Set-CimInstance -InputObject $pf -Property @{ InitialSize = [uint32]$v; MaximumSize = [uint32]$v } -ErrorAction Stop   # takes effect at the next start
        }
        'system_restore' {
            $v = [string]$Value
            $drive = "$($env:SystemDrive)\"
            if ($v -eq 'Off') { Disable-ComputerRestore -Drive $drive -ErrorAction Stop; return }
            if ($v -notmatch '^(\d+)%$') { return }
            Enable-ComputerRestore -Drive $drive -ErrorAction Stop
            $out = & vssadmin.exe resize shadowstorage "/for=$($env:SystemDrive)" "/on=$($env:SystemDrive)" "/maxsize=$v" 2>&1
            if ($LASTEXITCODE -ne 0) { throw "vssadmin resize shadowstorage: $(($out | Out-String).Trim())" }
        }
        'windows_feature' {
            foreach ($f in @($Item.features)) {
                if ([string]$Value -eq 'Enabled') { [void](Enable-WindowsOptionalFeature -Online -FeatureName ([string]$f) -All -NoRestart -ErrorAction Stop) }
                else { [void](Disable-WindowsOptionalFeature -Online -FeatureName ([string]$f) -NoRestart -ErrorAction Stop) }
            }
        }
        'defender_preference' {
            $a = @{ [string]$Item.name = $Value; ErrorAction = 'Stop' }
            Set-MpPreference @a
            # tamper protection can ignore a change without an error
            $now = (Get-HardeningState $Item $Adapter).Value
            if ([string]$now -ne [string]$Value) { throw "Defender kept it at $now" }
        }
        'asr_rule' {
            if ([string]$Value -eq 'NotConfigured') { Remove-MpPreference -AttackSurfaceReductionRules_Ids $Item.rule -ErrorAction Stop }
            else { Add-MpPreference -AttackSurfaceReductionRules_Ids $Item.rule -AttackSurfaceReductionRules_Actions $Value -ErrorAction Stop }
            $now = (Get-HardeningState $Item $Adapter).Value
            if ([string]$now -ne [string]$Value) { throw "Defender kept it at $now" }
        }
        'smb_server' {
            $a = @{ [string]$Item.name = [int]$Value; Force = $true; ErrorAction = 'Stop' }
            Set-SmbServerConfiguration @a
        }
        default { throw "unknown hardening item type '$($Item.type)' (item $($Item.id))" }
    }
}

function Save-HardeningBackup {
    param($Items, [string]$Adapter, [string]$Path)
    $state = [ordered]@{}
    foreach ($i in $Items) {
        $s = Get-HardeningState $i $Adapter
        $state[[string]$i.id] = [ordered]@{ supported = $s.Supported; value = $s.Value; raw = (Get-Opt $s 'Raw') }
    }
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    [ordered]@{ taken = (Get-Date -Format s); adapter = $Adapter; state = $state } | ConvertTo-Json -Depth 6 | Set-Content -Path $Path -Encoding UTF8
}

function Invoke-AsSystem {
    # Runs one command line as SYSTEM through a throw-away scheduled task and waits for it.
    param([string]$CommandLine, [int]$Seconds = 60)
    $name = 'W11PPI-RunAsSystem'
    $act = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument ('/c ' + $CommandLine)
    Register-ScheduledTask -TaskName $name -Action $act -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    try {
        Start-ScheduledTask -TaskName $name
        $end = (Get-Date).AddSeconds($Seconds)
        Start-Sleep -Seconds 2
        while ((Get-Date) -lt $end -and (Get-ScheduledTask -TaskName $name).State -eq 'Running') { Start-Sleep -Seconds 1 }
    } finally { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue }
}

function Test-NetworkBack {
    # Waits for the adapter to be up again and, when there is a default gateway, for the gateway to answer.
    # A gateway that does not answer ping (the Hyper-V Default Switch host, many routers) is not proof that the network is down: the
    # link and an address are checked, then the gateway by ping, then the internet by a fresh HTTPS connection ($Ping and $Internet
    # take an address / return $true when it answers; replaceable for the tests).
    param([string]$Adapter, [int]$Seconds = 90,
          [scriptblock]$Ping = { param($ip) [bool](Test-Connection -ComputerName $ip -Count 1 -Quiet -ErrorAction SilentlyContinue) },
          [scriptblock]$Internet = {
              foreach ($h in 'community.chocolatey.org', 'github.com') {
                  $c = New-Object System.Net.Sockets.TcpClient
                  try { $r = $c.BeginConnect($h, 443, $null, $null); if ($r.AsyncWaitHandle.WaitOne(5000) -and $c.Connected) { return $true } } catch { } finally { $c.Close() }
              }
              return $false
          },
          [scriptblock]$Probe = {
              param($name)
              $a = Get-NetAdapter -Name $name -ErrorAction SilentlyContinue
              $cfg = Get-NetIPConfiguration -InterfaceAlias $name -ErrorAction SilentlyContinue
              [pscustomobject]@{ Up = [bool]($a -and $a.Status -eq 'Up'); Gateway = $(if ($cfg -and $cfg.IPv4DefaultGateway) { [string]$cfg.IPv4DefaultGateway.NextHop } else { '' }) }
          })
    $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) {
        $p = & $Probe $Adapter
        if ($p.Up) {
            if (-not $p.Gateway) { return $true }   # nothing to ping (isolated or static): the link being up is the best check there is
            if (& $Ping $p.Gateway) { return $true }
            if (& $Internet) { return $true }
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Invoke-HardeningApply {
    # Applies the items, skipping what is already right or not on this machine. After every change to the network card
    # it waits for the link to come back; if it does not, that item is put back and the card is left alone from then on.
    param($Items, [string]$Adapter, [scriptblock]$Log = { param($m) Write-Host $m })
    $nicBroken = $false
    foreach ($i in $Items) {
        $s = Get-HardeningState $i $Adapter
        if (-not $s.Supported) { & $Log "  $($i.id): not on this machine, skipped"; continue }
        if (Test-HardeningSatisfied $i $s.Value) { & $Log "  $($i.id): already set"; continue }
        $isNic = ($i.type -like 'nic_*')
        if ($isNic -and $nicBroken) { & $Log "  $($i.id): SKIPPED, an earlier network card change did not come back"; continue }
        try {
            Set-HardeningState $i $Adapter $i.value
            & $Log "  $($i.id): set to $($i.value)"
            if ($isNic -and -not (Test-NetworkBack $Adapter 90)) {
                & $Log "  $($i.id): FAILED, the network did not come back; putting the old value back"
                Set-HardeningState $i $Adapter $s.Value (Get-Opt $s 'Raw')
                $nicBroken = $true
                if (-not (Test-NetworkBack $Adapter 90)) { & $Log "  WARNING: the network is still down after the rollback, check the machine" }
            }
        } catch { & $Log "  $($i.id): FAILED $($_.Exception.Message)" }
    }
}

function Get-HardeningOriginals {
    # What each item was BEFORE the deploy first changed it. Every apply writes a backup of the values it finds, and a second apply
    # (a rerun, -Redo hardening, the pass after the software stage) finds the already hardened values: restoring "the newest backup"
    # then put the hardened values back and reported success. The original is the value in the EARLIEST backup in which the item was
    # supported (an item not on the machine yet, such as a service installed later, takes its value from the first backup that has it).
    # Returns one object per item: id, adapter, supported, value, raw ($null in a backup made before 30 Dec 2026), backup (the file it came from).
    param([string]$Dir)
    $out = [ordered]@{}
    foreach ($f in @(Get-ChildItem -Path $Dir -Filter 'hardening-backup-*.json' -ErrorAction SilentlyContinue | Sort-Object Name)) {
        try { $b = Get-Content -Path $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        foreach ($prop in $b.state.PSObject.Properties) {
            $id = [string]$prop.Name
            if ($out.Contains($id) -and ($out[$id].supported -or -not $prop.Value.supported)) { continue }
            $out[$id] = [pscustomobject]@{ id = $id; adapter = [string]$b.adapter; supported = [bool]$prop.Value.supported; value = $prop.Value.value; raw = (Get-Opt $prop.Value 'raw'); backup = $f.Name }
        }
    }
    return @($out.Values)
}

function Restore-HardeningOriginals {
    # Puts every item back to its original (see Get-HardeningOriginals); returns one line of text per item. A failing item does not
    # stop the others. $Setter can be replaced (tests).
    param($Originals, $Items, [scriptblock]$Setter = { param($item, $adapter, $value, $raw) Set-HardeningState $item $adapter $value $raw })
    $lines = @()
    foreach ($o in @($Originals)) {
        $item = @($Items | Where-Object { $_.id -eq $o.id }) | Select-Object -First 1
        if (-not $item) { $lines += "$($o.id): no longer in the hardening files, left alone"; continue }
        if (-not $o.supported) { $lines += "$($o.id): was not supported here, nothing to restore"; continue }
        try { & $Setter $item $o.adapter $o.value (Get-Opt $o 'raw'); $lines += "$($o.id): restored to $($o.value)" }
        catch { $lines += "$($o.id): FAILED $($_.Exception.Message)" }
    }
    return $lines
}

function Get-PendingHardening {
    # The items that are supported on this machine now and not yet at their wanted value: what a later pass still has to apply
    # (items that were not on the machine at the first pass, such as the recovery of a service that was installed afterwards).
    param($Items, [string]$Adapter, [scriptblock]$GetState = { param($item, $adapter) Get-HardeningState $item $adapter })
    foreach ($i in @($Items)) {
        $s = & $GetState $i $Adapter
        if ($s.Supported -and -not (Test-HardeningSatisfied $i $s.Value)) { $i }
    }
}

function Restore-HardeningBackup {
    # puts every backed-up value back; returns one line of text per item
    param([string]$Path, $Items)
    $b = Get-Content -Path $Path -Raw | ConvertFrom-Json
    $lines = @()
    foreach ($prop in $b.state.PSObject.Properties) {
        $item = @($Items | Where-Object { $_.id -eq $prop.Name }) | Select-Object -First 1
        if (-not $item) { $lines += "$($prop.Name): no longer in the hardening files, left alone"; continue }
        if (-not $prop.Value.supported) { $lines += "$($prop.Name): was not supported here, nothing to restore"; continue }
        try { Set-HardeningState $item $b.adapter $prop.Value.value; $lines += "$($prop.Name): restored to $($prop.Value.value)" }
        catch { $lines += "$($prop.Name): FAILED $($_.Exception.Message)" }
    }
    return $lines
}
