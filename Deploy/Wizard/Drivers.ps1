# Drivers.ps1 - W11DI (headless, careful) and Snappy Driver Installer (sdi-tool.org): local copies only, "Browse for SDI..." when not sure.

$script:SdiExe = ''
$script:settingSdi = $false

function Initialize-DriversPage {
    Register-Controls $Pages.Drivers 'chkSdi', 'cmbSdiWhen', 'txtSdiFolder', 'btnSdi', 'lblSdiFound', 'txtSdiTheme', 'txtSdiLang', 'btnNet', 'lblNet', 'chkLocalDrv', 'lblLocalDrv', 'chkW11di', 'cmbW11diMode', 'lblW11diFound'
    $w = Get-Opt (Get-Opt $Config 'drivers' $null) 'w11di' $null
    Set-Check $Ctl.chkW11di ([bool](Get-Opt $w 'enabled' $false))
    $script:W11diModeValues = @('Default', 'Missing')
    Set-Items $Ctl.cmbW11diMode @('missing drivers, plus careful upgrades for devices that are not core devices (recommended)', 'missing drivers only') `
        ([Math]::Max(0, [array]::IndexOf($W11diModeValues, [string](Get-Opt $w 'mode' 'Default'))))
    Set-Check $Ctl.chkLocalDrv ([bool](Get-Opt (Get-Opt $Config 'drivers' $null) 'local_drivers' $true))
    $found = @(Get-LocalDriverFolders $DeployRoot)
    $Ctl.lblLocalDrv.Text = $(if ($found.Count -eq 0) { 'No driver folders yet. Collect the drivers of a working computer with Tools\Export-Drivers.ps1 (network and storage drivers by default) and copy Deploy\Drivers to the USB.' }
        else { (@($found | ForEach-Object { '{0}: {1} package(s), {2}' -f $_.Name, $_.InfCount, $(if ($_.Included) { 'USED on this computer (' + $_.Reason + ')' } else { 'skipped (' + $_.Reason + ')' }) }) -join "`n") })
    $sdi = Get-Opt (Get-Opt $Config 'drivers' $null) 'snappy_driver_installer' $null
    $script:SdiWhenValues = @('auto', 'before_software', 'after_software')
    Set-Items $Ctl.cmbSdiWhen @('automatic: test the network first, drivers first only if it does not work (recommended)', 'always before the programs', 'always after the programs') `
        ([Math]::Max(0, [array]::IndexOf($SdiWhenValues, [string](Get-Opt $sdi 'run_when' 'auto'))))
    $Ctl.btnNet.Add_Click({
        $Ctl.lblNet.Text = 'Testing...'
        $Window.Cursor = [System.Windows.Input.Cursors]::Wait
        $Window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)   # paint "Testing..." before the test blocks
        try { $n = Test-Network 20 } finally { $Window.Cursor = $null }
        $Ctl.lblNet.Text = $(if ($n.Ok) { "Network works ($($n.Detail)). Drivers can wait until the end." } else { "No working network ($($n.Level)): $($n.Detail). Run the driver installer first." })
        $Ctl.lblNet.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $(if ($n.Ok) { 'TextBrush' } else { 'DangerBrush' }))
    })
    $script:SdiExe = [string](Get-Opt $sdi 'exe' '')
    Set-Check $Ctl.chkSdi ([bool](Get-Opt $sdi 'enabled' $false))
    $Ctl.txtSdiFolder.Text = [string](Get-Opt $sdi 'folder' 'C:\Deploy\SDI')
    $Ctl.txtSdiTheme.Text = [string](Get-Opt $sdi 'theme' '')
    $Ctl.txtSdiLang.Text = [string](Get-Opt $sdi 'language' '')
    $Ctl.btnSdi.Add_Click({ Select-SdiProgram })
    $Ctl.txtSdiFolder.Add_TextChanged({
        if (-not $script:settingSdi) { $script:SdiExe = '' }
        Update-SdiStatus
    })
    Update-SdiStatus
}

function Find-W11diHit {
    # The same lookup as the engine (Find-W11di in Common.ps1). -Roots only for the self-test.
    $w = Get-Opt (Get-Opt $Config 'drivers' $null) 'w11di' $null
    return (Find-W11di -Exe ([string](Get-Opt $w 'exe' '')) -Folder ([string](Get-Opt $w 'folder' 'C:\Deploy\W11DI')) -Roots $script:SdiRoots)
}

function Update-W11diStatus {
    $h = Find-W11diHit
    $w = Get-Opt (Get-Opt $Config 'drivers' $null) 'w11di' $null
    $sdiCfg = [pscustomobject]@{ exe = [string]$script:SdiExe; folder = $Ctl.txtSdiFolder.Text.Trim() }
    $packs = Get-W11diPacks $w $sdiCfg -Roots $script:SdiRoots
    $Ctl.lblW11diFound.Text = ('{0} {1}' -f $(if ($h) { "Program: $($h.Exe) ($($h.How))." } else { 'W11DI: not found. Put its folder in Deploy\W11DI or \install\W11DI on the stick.' }),
        $(if ($packs) { "Driver packs: $packs." } else { 'Driver packs: not found. W11DI reads the packs of the SDI folder below.' }))
    $Ctl.lblW11diFound.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $(if ($h -and $packs) { 'TextBrush' } else { 'DangerBrush' }))
}

function Find-SdiHit {
    # The same lookup as the engine (Find-DriverInstaller in Common.ps1): the browsed exe, the folder, then the usual places on
    # every local W11PPI drive (the stick). $null when none. -Roots only for the self-test.
    return (Find-DriverInstaller -Exe ([string]$script:SdiExe) -Folder $Ctl.txtSdiFolder.Text.Trim() -Roots $script:SdiRoots)
}
$script:SdiRoots = $null
function Find-SdiExe { $h = Find-SdiHit; if ($h) { return $h.Exe } return $null }

function Update-SdiStatus {
    $h = Find-SdiHit
    if ($h) {
        $Ctl.lblSdiFound.Text = $(if ($h.How -like 'found on*') { "Found $($h.How.Substring(6)) (not in the folder above): $($h.Exe), $($h.Packs) driver pack(s). It is used from there." }
                                  else { "Found: $($h.Exe), $($h.Packs) driver pack(s)" })
        $Ctl.lblSdiFound.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
    } else {
        $Ctl.lblSdiFound.Text = 'No SDI*.exe found in this folder, nor in \install\SDI*, \SDI*, \Deploy\SDI or \Tools\SDI* on the W11PPI stick. Use "Browse for SDI..." to point at the program.'
        $Ctl.lblSdiFound.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'DangerBrush')
    }
    Update-W11diStatus   # W11DI reads the packs of the SDI copy, so its line follows the SDI folder
}

function Select-SdiProgram {
    $f = Select-FilePath 'SDI (SDI*.exe)|SDI*.exe|Programs (*.exe)|*.exe' $Ctl.txtSdiFolder.Text.Trim()
    if (-not $f) { return }
    $script:settingSdi = $true
    $Ctl.txtSdiFolder.Text = Split-Path $f -Parent
    $script:settingSdi = $false
    $script:SdiExe = $f
    Update-SdiStatus
}

function Test-DriversPage {
    if ((Test-Ticked $Ctl.chkW11di) -and -not $SelfTest -and -not $DryRun -and -not (Find-W11diHit)) {
        return 'W11DI.exe was not found in Deploy\W11DI or on the W11PPI stick. Publish it there (Tools\Publish.ps1 in the W11DI repo), or untick W11DI.'
    }
    if ((Test-Ticked $Ctl.chkSdi) -and -not $SelfTest -and -not $DryRun -and -not (Find-SdiExe)) {
        return 'Snappy Driver Installer was not found in the folder or on the W11PPI stick. Use "Browse for SDI..." to point at it, or untick the option.'
    }
    return $null
}

function Get-DriversSummary {
    return @('Drivers', (Get-SummaryLine 'Install the collected drivers (Deploy\Drivers) first' $Ctl.chkLocalDrv),
        (Get-SummaryLine ('Install drivers with W11DI (' + $W11diModeValues[$Ctl.cmbW11diMode.SelectedIndex].ToLower() + ')') $Ctl.chkW11di),
        (Get-SummaryLine 'Run Snappy Driver Installer' $Ctl.chkSdi),('  Runs: {0}' -f $SdiWhenValues[$Ctl.cmbSdiWhen.SelectedIndex].Replace('_', ' ')))
}

function Set-DriversConfig {
    param($c)
    if ($c.PSObject.Properties['drivers']) { Set-Prop $c.drivers 'local_drivers' (Test-Ticked $Ctl.chkLocalDrv) }
    if ($c.PSObject.Properties['drivers']) {
        if (-not $c.drivers.PSObject.Properties['w11di']) { Set-Prop $c.drivers 'w11di' ([pscustomobject]@{}) }
        Set-Prop $c.drivers.w11di 'enabled' (Test-Ticked $Ctl.chkW11di)
        Set-Prop $c.drivers.w11di 'mode' $W11diModeValues[$Ctl.cmbW11diMode.SelectedIndex]
    }
    if ($c.PSObject.Properties['drivers'] -and $c.drivers.PSObject.Properties['snappy_driver_installer']) {
        Set-Prop $c.drivers.snappy_driver_installer 'enabled' (Test-Ticked $Ctl.chkSdi)
        Set-Prop $c.drivers.snappy_driver_installer 'run_when' $SdiWhenValues[$Ctl.cmbSdiWhen.SelectedIndex]
        Set-Prop $c.drivers.snappy_driver_installer 'theme' $Ctl.txtSdiTheme.Text.Trim()
        Set-Prop $c.drivers.snappy_driver_installer 'language' $Ctl.txtSdiLang.Text.Trim()
        Set-Prop $c.drivers.snappy_driver_installer 'folder' $Ctl.txtSdiFolder.Text.Trim()
        Set-Prop $c.drivers.snappy_driver_installer 'exe' ([string]$script:SdiExe)
    }
}
