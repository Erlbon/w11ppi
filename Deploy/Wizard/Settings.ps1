# Settings.ps1 - computer name, time zone, power, Remote Desktop.

function Initialize-SettingsPage {
    Register-Controls $Pages.Settings 'txtName', 'cmbZone', 'btnZone', 'lblZoneNote', 'chkSleep', 'chkNoReboot', 'chkChocoBackup', 'chkPatch', 'cmbPatchWeek', 'cmbPatchDay', 'txtPatchTime', 'chkRdp', 'chkNla', 'chkTime', 'chkGuard',
        'chkFromLan', 'chkFromTs', 'chkFromAny', 'txtFrom'
    $Ctl.txtName.Text = [string](Get-Opt $Config 'computer_name' '*')
    Set-Check $Ctl.chkSleep ([bool](Get-Opt $Config.settings 'never_sleep' $true))
    Set-Check $Ctl.chkNoReboot (-not [bool](Get-Opt $Config.settings 'allow_deploy_reboots' $true))
    Set-Check $Ctl.chkChocoBackup ([bool](Get-Opt $Config.settings 'choco_backup' $true))
    $pw = Get-Opt $Config.settings 'patch_window' $null
    $script:PatchWeeks = @('first', 'second', 'third', 'fourth', 'last', 'every')
    $script:PatchDays = @('MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN')
    Set-Check $Ctl.chkPatch ([bool](Get-Opt $pw 'enabled' $true))
    Set-Items $Ctl.cmbPatchWeek @('the first', 'the second', 'the third', 'the fourth', 'the last', 'every') ([Math]::Max(0, [array]::IndexOf($PatchWeeks, [string](Get-Opt $pw 'week' 'third'))))
    Set-Items $Ctl.cmbPatchDay @('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday') ([Math]::Max(0, [array]::IndexOf($PatchDays, ([string](Get-Opt $pw 'day' 'SUN')).ToUpper())))
    $Ctl.txtPatchTime.Text = [string](Get-Opt $pw 'time' '03:00')

    $script:Zones = @([TimeZoneInfo]::GetSystemTimeZones())
    $wanted = [string](Get-Opt $Config 'timezone' '')
    if (-not $wanted) { $wanted = [TimeZoneInfo]::Local.Id }   # none configured: start at the zone this computer has now, so choosing nothing changes nothing
    $idx = 0
    for ($k = 0; $k -lt $Zones.Count; $k++) { if ($Zones[$k].Id -eq $wanted) { $idx = $k; break } }
    Set-Items $Ctl.cmbZone @($Zones | ForEach-Object { $_.DisplayName }) $idx
    $Ctl.btnZone.Add_Click({ Find-TimeZoneByIp })

    $rdp = Get-Opt $Config.settings 'rdp' $null
    Set-Check $Ctl.chkRdp  ([bool](Get-Opt $rdp 'enabled' $false))
    Set-Check $Ctl.chkNla  ([bool](Get-Opt $rdp 'nla' $true))
    Set-Check $Ctl.chkTime ([bool](Get-Opt $rdp 'unlimited_sessions_time' $false))
    $guardMode = Get-GuardMode (Get-Opt $rdp 'access_guard' $null)   # report (default) | repair | off
    $script:GuardWasOff = ($guardMode -eq 'off')
    Set-Check $Ctl.chkGuard ($guardMode -eq 'repair')
    $allowed = @(Get-Opt $rdp 'allowed_from' @('LocalSubnet'))
    Set-Check $Ctl.chkFromLan ($allowed -contains 'LocalSubnet')
    Set-Check $Ctl.chkFromTs  ($allowed -contains '100.64.0.0/10')
    Set-Check $Ctl.chkFromAny ($allowed -contains 'Any')
    $Ctl.txtFrom.Text = (@($allowed | Where-Object { @('LocalSubnet', '100.64.0.0/10', 'Any') -notcontains $_ }) -join ', ')
}

function Find-TimeZoneByIp {
    try {
        $r = Invoke-RestMethod -Uri 'https://ipapi.co/json/' -UseBasicParsing -TimeoutSec 15
        $id = Get-WindowsTimeZoneId ([string]$r.timezone)
        $how = 'exact match'
        if (-not $id) {
            $m = [regex]::Match([string]$r.utc_offset, '^([+-])(\d\d)(\d\d)$')
            if (-not $m.Success) { throw "unrecognised answer (timezone '$($r.timezone)')" }
            $off = New-Object TimeSpan([int]$m.Groups[2].Value, [int]$m.Groups[3].Value, 0)
            if ($m.Groups[1].Value -eq '-') { $off = $off.Negate() }
            $hit = $Zones | Where-Object { $_.GetUtcOffset([DateTime]::UtcNow) -eq $off } | Select-Object -First 1
            if (-not $hit) { throw "no Windows zone with offset $($r.utc_offset)" }
            $id = $hit.Id
            $how = 'closest by UTC offset, please check'
        }
        for ($k = 0; $k -lt $Zones.Count; $k++) { if ($Zones[$k].Id -eq $id) { $Ctl.cmbZone.SelectedIndex = $k; break } }
        $Ctl.lblZoneNote.Text = ('Detected {0}, {1} ({2}): {3}' -f $r.city, $r.country_name, $r.timezone, $how)
    } catch { Show-Msg "Could not detect the time zone: $($_.Exception.Message)" }
}

function Get-AllowedFrom {
    if (Test-Ticked $Ctl.chkFromAny) { return @('Any') }
    $a = @()
    if (Test-Ticked $Ctl.chkFromLan) { $a += 'LocalSubnet' }
    if (Test-Ticked $Ctl.chkFromTs)  { $a += '100.64.0.0/10' }
    $a += @($Ctl.txtFrom.Text -split '\s*,\s*' | Where-Object { $_ })
    return $a
}

function Test-SettingsPage {
    if ((Test-Ticked $Ctl.chkPatch) -and $Ctl.txtPatchTime.Text.Trim() -notmatch '^([01]\d|2[0-3]):[0-5]\d$') {
        return 'The patch window time must be written as hours and minutes on a 24-hour clock, for example 03:00.'
    }
    if ((Test-Ticked $Ctl.chkRdp) -and @(Get-AllowedFrom).Count -eq 0) {
        return 'Remote Desktop is on, but nobody is allowed to connect. Tick at least one option under "Who may connect".'
    }
    if (Test-Ticked $Ctl.chkRdp) {
        try { [void](Get-FirewallAddressList @(Get-AllowedFrom)) }
        catch { return "Check the list under ""Other addresses"": $($_.Exception.Message)" }
    }
    return $null
}

function Get-SettingsSummary {
    $l = New-Object System.Collections.ArrayList
    [void]$l.Add('Settings')
    [void]$l.Add(('  Computer name: {0}' -f $Ctl.txtName.Text))
    [void]$l.Add(('  Time zone: {0}' -f $Ctl.cmbZone.SelectedItem))
    [void]$l.Add((Get-SummaryLine 'Never sleep or hibernate' $Ctl.chkSleep))
    [void]$l.Add((Get-SummaryLine 'Never restart by itself (setup and Windows Update)' $Ctl.chkNoReboot))
    [void]$l.Add((Get-SummaryLine 'Try Chocolatey when pinget cannot install a program' $Ctl.chkChocoBackup))
    [void]$l.Add($(if (Test-Ticked $Ctl.chkPatch) { '  Patch window: {0} {1} at {2}' -f $Ctl.cmbPatchWeek.SelectedItem, $Ctl.cmbPatchDay.SelectedItem, $Ctl.txtPatchTime.Text.Trim() } else { '  Patch window: off (Windows installs updates by itself, without restarting)' }))
    [void]$l.Add('')
    [void]$l.Add('Remote Desktop')
    [void]$l.Add((Get-SummaryLine 'Remote Desktop on' $Ctl.chkRdp))
    [void]$l.Add((Get-SummaryLine 'Network level authentication' $Ctl.chkNla))
    [void]$l.Add((Get-SummaryLine 'Sessions never time out' $Ctl.chkTime))
    [void]$l.Add((Get-SummaryLine 'Access guard repairs by itself, every 15 minutes (unticked: it only reports)' $Ctl.chkGuard))
    [void]$l.Add(('  Allowed from: {0}' -f ((Get-AllowedFrom) -join ', ')))
    if ((Test-Ticked $Ctl.chkRdp) -and @(Get-AllowedFrom | Where-Object { Test-FirewallAddressAny $_ }).Count -gt 0) {
        [void]$l.Add('  WARNING: Remote Desktop is open to any address, including the internet. Anyone can try to guess a password. Pick the home network or your VPN instead.')
    }
    if ((Test-Ticked $Ctl.chkRdp) -and $Ctl.ContainsKey('chkExp') -and -not (Test-Ticked $Ctl.chkExp)) {
        [void]$l.Add('  WARNING: passwords expire (Windows: after 42 days), and an expired password cannot be changed over Remote Desktop: you would have to sign in at the PC itself. Tick "Passwords never expire" on the Users page if you cannot get to the PC.')
    }
    return @($l)
}

function Set-SettingsConfig {
    param($c)
    Set-Prop $c 'computer_name' $Ctl.txtName.Text.Trim()
    Set-Prop $c 'timezone' $Zones[$Ctl.cmbZone.SelectedIndex].Id
    Set-Prop $c.settings 'never_sleep' (Test-Ticked $Ctl.chkSleep)
    Set-Prop $c.settings 'allow_deploy_reboots' (-not (Test-Ticked $Ctl.chkNoReboot))
    Set-Prop $c.settings 'choco_backup' (Test-Ticked $Ctl.chkChocoBackup)
    Set-Prop $c.settings 'patch_window' ([pscustomobject]@{ enabled = (Test-Ticked $Ctl.chkPatch); week = $PatchWeeks[$Ctl.cmbPatchWeek.SelectedIndex]; day = $PatchDays[$Ctl.cmbPatchDay.SelectedIndex]; time = $Ctl.txtPatchTime.Text.Trim() })
    if (-not $c.settings.PSObject.Properties['rdp']) { Set-Prop $c.settings 'rdp' ([pscustomobject]@{}) }
    Set-Prop $c.settings.rdp 'enabled' (Test-Ticked $Ctl.chkRdp)
    Set-Prop $c.settings.rdp 'nla' (Test-Ticked $Ctl.chkNla)
    Set-Prop $c.settings.rdp 'unlimited_sessions_time' (Test-Ticked $Ctl.chkTime)
    Set-Prop $c.settings.rdp 'access_guard' $(if (Test-Ticked $Ctl.chkGuard) { 'repair' } elseif ($script:GuardWasOff) { 'off' } else { 'report' })
    Set-Prop $c.settings.rdp 'allowed_from' @(Get-AllowedFrom)
}
