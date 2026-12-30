# Hardening.ps1 (wizard page) - the Hardening step: one tick box per item of Deploy\Hardening\*.json.

$script:HardBoxes = New-Object System.Collections.ArrayList   # checkbox per item; Tag = the item

function Initialize-HardeningPage {
    Register-Controls $Pages.Hardening 'cmbAdapter', 'hardPanel'
    $h = Get-Opt $Config 'hardening' $null
    $names = @('auto (the first wired adapter that is up)')
    try { $names += @(Get-NetAdapter -Physical -ErrorAction Stop | ForEach-Object { [string]$_.Name }) } catch { }
    $wanted = [string](Get-Opt $h 'adapter' 'auto')
    Set-Items $Ctl.cmbAdapter $names ([Math]::Max(0, [array]::IndexOf($names, $wanted)))

    $ticked = Get-Opt $h 'items' $null          # no list in the config = every item starts ticked
    $items = @(Get-HardeningItems $DeployRoot | Where-Object { -not (Get-Opt $_ 'check_only' $false) })
    foreach ($group in @($items | Group-Object { $_.group })) {
        $card = New-Object System.Windows.Controls.Border
        $card.Style = $Window.FindResource('Card')
        $stack = New-Object System.Windows.Controls.StackPanel
        $card.Child = $stack
        $title = New-Object System.Windows.Controls.TextBlock -Property @{ Text = [string]$group.Name; Style = $Window.FindResource('H') }
        [void]$stack.Children.Add($title)
        foreach ($it in $group.Group) {
            $cb = New-Object System.Windows.Controls.CheckBox -Property @{ Content = [string]$it.desc; IsChecked = $(if ($null -eq $ticked) { [bool](Test-HardeningWanted $it $h) } else { @($ticked) -contains $it.id }) }
            $cb.Tag = $it
            $cb.ToolTip = ('{0}: {1}' -f $it.id, $it.type)
            [void]$stack.Children.Add($cb)
            [void]$HardBoxes.Add($cb)
        }
        [void]$Ctl.hardPanel.Children.Add($card)
    }
}

function Set-HardeningProfile {
    # A profile with "hardening_off": ["id", ...] ticks every hardening item except those; a profile without it leaves the ticks alone.
    param($Profile)
    if (-not $Profile.PSObject.Properties['hardening_off']) { return }   # checked by name: an empty list comes back from a function as $null
    $off = @($Profile.hardening_off)
    foreach ($cb in $HardBoxes) { $cb.IsChecked = (@($off) -notcontains $cb.Tag.id) -and (Test-HardeningWanted $cb.Tag (Get-Opt $Config 'hardening' $null)) }   # an item that is off by default stays off (unless the machine preset turns it on)
}

function Get-HardeningAdapter {
    if ($Ctl.cmbAdapter.SelectedIndex -le 0) { return 'auto' }
    return [string]$Ctl.cmbAdapter.SelectedItem
}

function Get-HardeningSummary {
    $on = @($HardBoxes | Where-Object { Test-Ticked $_ } | ForEach-Object { '  [x] ' + $_.Tag.desc })
    $off = @($HardBoxes | Where-Object { -not (Test-Ticked $_) } | ForEach-Object { '  [ ] ' + $_.Tag.desc })
    return @('Tweaks', ('  Adapter: {0}' -f (Get-HardeningAdapter)), ('  On: {0}, off: {1}' -f $on.Count, $off.Count)) + $on + $off
}

function Set-HardeningConfig {
    param($c)
    $ids = @($HardBoxes | Where-Object { Test-Ticked $_ } | ForEach-Object { [string]$_.Tag.id })
    Set-Prop $c 'hardening' ([pscustomobject]@{ adapter = (Get-HardeningAdapter); items = $ids })
}
