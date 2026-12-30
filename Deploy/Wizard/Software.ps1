# Software.ps1 - the Software page (programs with a description, a licence and an install-method dropdown each, grouped by
# genre, licence, pack or tier, with a tick box per tier and an "Open source only" filter) and the profile dropdown that sits on the Users page.

$script:SoftCats = New-Object System.Collections.ArrayList     # one entry per pack file: what the config is written from (never regrouped)
$script:ViewGroups = New-Object System.Collections.ArrayList   # the cards on screen right now: they follow the "Group by" choice
$script:AllRows = New-Object System.Collections.ArrayList      # one entry per program: its four controls, moved between cards when the grouping changes
$script:Managers = @('pinget', 'choco', 'scoop', 'local', 'command')   # command: a PowerShell line, for a first-logon program only (the claude command)
$script:Profiles = @()
$script:GroupModes = @('Genre', 'License', 'Pack', 'Tier')
$script:Tiers = @('core', 'optional', 'heavy')
$script:OpenOnly = $false
$script:OpenSaved = @{}     # while "Open source only" is on: the closed programs that were ticked (key -> $true), to give back when it goes off
$script:OpenSwapped = @{}   # ... and the open-source alternatives that were ticked in their place
$script:ClosedLicenseGroups = @('Freeware (closed source)', 'Proprietary', 'Unknown')

function Test-BoxUsable {
    # a program you can tick right now: not greyed out (installer missing) and not hidden by the open-source filter
    param($Box)
    return ($Box.IsEnabled -and $Box.Visibility -eq 'Visible')
}

function Update-CatTitle {
    param($Cat)
    $shown = @($Cat.Boxes | Where-Object { $_.Visibility -eq 'Visible' })
    $n = @($shown | Where-Object { Test-Ticked $_ }).Count
    $Cat.Title.Text = '{0}  ({1} of {2})' -f $Cat.Name, $n, $shown.Count
    if ($Cat.Card) { $Cat.Card.Visibility = $(if ($shown.Count -eq 0) { 'Collapsed' } else { 'Visible' }) }   # a card with nothing left to show goes away
}

function Set-ProfileCustom { $Ctl.cmbProfile.SelectedIndex = $Ctl.cmbProfile.Items.Count - 1 }

# These run on a real click only, so ticking boxes from code (profiles) never flips the profile back to Custom.
$script:BoxByKey = @{}   # a package's default id (as used in "depends_on") -> its checkbox

function Get-TierBoxes {
    # the boxes of one tier; a program with enabled:false is left out (it starts unticked whatever its tier and a tier tick box does not force it on),
    # and so is one that cannot be ticked now
    param([string]$Tier)
    return @($AllRows | ForEach-Object { $_.Box } | Where-Object { ([string](Get-Opt $_.Tag.Pkg 'tier' '')) -eq $Tier -and (Get-Opt $_.Tag.Pkg 'enabled' $true) -ne $false -and (Test-BoxUsable $_) })
}

function Update-TierToggles {
    # each tier tick box shows all (ticked), some (a dash) or none of that tier's programs
    foreach ($t in $Tiers) {
        $cb = $Ctl['chkTier' + $t.Substring(0, 1).ToUpper() + $t.Substring(1)]
        $boxes = @(Get-TierBoxes $t)
        $cb.IsEnabled = ($boxes.Count -gt 0)
        $on = @($boxes | Where-Object { Test-Ticked $_ }).Count
        $cb.IsChecked = $(if ($boxes.Count -eq 0 -or $on -eq 0) { $false } elseif ($on -eq $boxes.Count) { $true } else { $null })
        $cb.ToolTip = '{0} of {1} {2} programs ticked' -f $on, $boxes.Count, $t
    }
}

function Update-AllTitles {
    foreach ($g in $ViewGroups) { Update-CatTitle $g }
    Update-TierToggles
    if ($Ctl.ContainsKey('lblHandoff')) { Update-HandoffLine }   # "14 programs from OLDPC are ticked" follows every click
}

function Update-RowAvailability {
    # Applies the two things that take a program out of reach: a local-only program whose installer file is missing is greyed out with
    # the reason, and with "Open source only" on every closed program is hidden. Either way the program ends up unticked.
    foreach ($r in $AllRows) {
        $p = $r.Box.Tag.Pkg
        $problem = Get-LocalInstallerProblem $p $DeployRoot
        $hide = ($OpenOnly -and -not (Test-OpenLicense ([string](Get-Opt $p 'license' ''))))
        foreach ($c in @($r.Box, $r.Desc, $r.Combo, $r.Lic)) {
            $c.IsEnabled = ($null -eq $problem)
            $c.Visibility = $(if ($hide) { 'Collapsed' } else { 'Visible' })
        }
        $r.Box.ToolTip = $r.BaseTip + $(if ($problem) { "`r`n" + $problem } else { '' })
        if (($problem -or $hide) -and (Test-Ticked $r.Box)) { $r.Box.IsChecked = $false; Clear-Dependents $r.Box }
    }
}

function Resolve-Dependencies {
    # ticking a program also ticks what it depends on (repeat, because a dependency can have its own);
    # a dependency that cannot be ticked (greyed out, hidden by the filter) unticks the program instead
    $changed = $true
    while ($changed) {
        $changed = $false
        foreach ($sc in $SoftCats) {
            foreach ($b in $sc.Boxes) {
                if (-not (Test-Ticked $b)) { continue }
                foreach ($d in @(Get-Opt $b.Tag.Pkg 'depends_on' @())) {
                    $db = $BoxByKey[$d]
                    if ($db -and -not (Test-Ticked $db)) {
                        if (Test-BoxUsable $db) { $db.IsChecked = $true } else { $b.IsChecked = $false }
                        $changed = $true
                    }
                }
            }
        }
    }
}

function Clear-Dependents {
    # unticking a program also unticks what needs it
    param($Box)
    $key = [string](Get-Opt $Box.Tag.Pkg 'key' $Box.Tag.Pkg.id)
    foreach ($sc in $SoftCats) {
        foreach ($b in $sc.Boxes) {
            if ((Test-Ticked $b) -and (@(Get-Opt $b.Tag.Pkg 'depends_on' @()) -contains $key)) { $b.IsChecked = $false; Clear-Dependents $b }
        }
    }
}

$script:onBoxClick = {
    param($sender, $e)
    if (Test-Ticked $sender) { Resolve-Dependencies } else { Clear-Dependents $sender }
    Update-AllTitles
    Set-ProfileCustom
}
$script:onSetAll = {
    param($sender, $e)
    $boxes = @($sender.Tag.Boxes | Where-Object { Test-BoxUsable $_ })
    foreach ($b in $boxes) { $b.IsChecked = $sender.Tag.Value }
    if ($sender.Tag.Value) { Resolve-Dependencies } else { foreach ($b in $boxes) { Clear-Dependents $b } }
    Update-AllTitles
    Set-ProfileCustom
}
$script:onTierClick = {
    param($sender, $e)
    # all of the tier ticked: untick it; anything else: tick all of it (the tick box itself is redrawn from the boxes afterwards)
    $boxes = @(Get-TierBoxes ([string]$sender.Tag))
    $value = -not (@($boxes | Where-Object { -not (Test-Ticked $_) }).Count -eq 0)
    foreach ($b in $boxes) { $b.IsChecked = $value }
    if ($value) { Resolve-Dependencies } else { foreach ($b in $boxes) { Clear-Dependents $b } }
    Update-AllTitles
    Set-ProfileCustom
}
$script:onGroupChanged = { Show-SoftwareGroups ([string]$Ctl.cmbGroup.SelectedItem) }
$script:onOpenOnlyClick = {
    param($sender, $e)
    $script:OpenOnly = [bool]$Ctl.chkOpenOnly.IsChecked
    if ($OpenOnly) {
        # closed programs that are ticked are swapped for the open-source alternative the pack names (when it can be ticked)
        $script:OpenSaved = @{}; $script:OpenSwapped = @{}
        foreach ($r in $AllRows) {
            $p = $r.Box.Tag.Pkg
            if ((Test-OpenLicense ([string](Get-Opt $p 'license' ''))) -or -not (Test-Ticked $r.Box)) { continue }
            $OpenSaved[[string]$p.id] = $true
            $alt = [string](Get-Opt $p 'open_alternative' '')
            $ab = $(if ($alt) { $BoxByKey[$alt] } else { $null })
            if ($ab -and -not (Test-Ticked $ab) -and (Test-OpenLicense ([string](Get-Opt $ab.Tag.Pkg 'license' ''))) -and $null -eq (Get-LocalInstallerProblem $ab.Tag.Pkg $DeployRoot)) {
                $ab.IsChecked = $true
                $OpenSwapped[$alt] = $true
            }
        }
        Update-RowAvailability
    } else {
        # the filter goes off: the closed programs come back and get their ticks back, what was ticked only as a swap is unticked
        Update-RowAvailability
        foreach ($r in $AllRows) {
            $id = [string]$r.Box.Tag.Pkg.id
            if ($OpenSaved.ContainsKey($id) -and (Test-BoxUsable $r.Box)) { $r.Box.IsChecked = $true }
            if ($OpenSwapped.ContainsKey($id)) { $r.Box.IsChecked = $false }
        }
        $script:OpenSaved = @{}; $script:OpenSwapped = @{}
    }
    Resolve-Dependencies
    Update-AllTitles
    Set-ProfileCustom
}

function Get-SoftwareGroupName {
    # which card a program goes on, for the chosen "Group by"
    param($Box, [string]$Mode)
    $p = $Box.Tag.Pkg
    if ($Mode -eq 'Pack') { return [string]$Box.Tag.Cat.Name }
    if ($Mode -eq 'Tier') {
        $t = [string](Get-Opt $p 'tier' '')
        if ($t) { return ($t.Substring(0, 1).ToUpper() + $t.Substring(1)) }
        return 'No tier'
    }
    if ($Mode -eq 'License') {
        $l = ([string](Get-Opt $p 'license' '')).Trim()
        if (-not $l) { return 'Unknown' }
        switch ($l.ToLower()) { 'freeware' { return 'Freeware (closed source)' } 'proprietary' { return 'Proprietary' } 'public-domain' { return 'Public domain' } default { return $l } }
    }
    $g = [string](Get-Opt $p 'genre' '')
    if ($g) { return $g }
    return 'Other'
}

function Get-SoftwareGroupOrder {
    # the cards in this order: packs as the files are named, tiers from small to big, genres A to Z (the catch-all "Other" last),
    # licences: open ones A to Z, then freeware, proprietary and unknown
    param([string[]]$Names, [string]$Mode)
    if ($Mode -eq 'Pack') { return @($SoftCats | ForEach-Object { $_.Name } | Where-Object { $Names -contains $_ }) }
    if ($Mode -eq 'Tier') { return @(@('Core', 'Optional', 'Heavy', 'No tier') | Where-Object { $Names -contains $_ }) }
    if ($Mode -eq 'License') { return @(@($Names | Where-Object { $ClosedLicenseGroups -notcontains $_ } | Sort-Object) + @($ClosedLicenseGroups | Where-Object { $Names -contains $_ })) }
    return @(@($Names | Where-Object { $_ -ne 'Other' } | Sort-Object) + @($Names | Where-Object { $_ -eq 'Other' }))
}

function Show-SoftwareGroups {
    param([string]$Mode = 'Genre')
    $columns = @($Ctl.colA, $Ctl.colB)
    # free the controls from their old cards first: a WPF control can sit in one parent only
    foreach ($r in $AllRows) {
        foreach ($c in @($r.Box, $r.Desc, $r.Lic, $r.Combo)) {
            if ($c.Parent -is [System.Windows.Controls.Panel]) { $c.Parent.Children.Remove($c) }
        }
    }
    foreach ($col in $columns) { $col.Children.Clear() }
    $ViewGroups.Clear()

    $byName = @{}
    foreach ($r in $AllRows) {
        $n = Get-SoftwareGroupName $r.Box $Mode
        if (-not $byName.ContainsKey($n)) { $byName[$n] = New-Object System.Collections.ArrayList }
        [void]$byName[$n].Add($r)
    }
    $load = @(0, 0)   # rows per column, so the two columns end up about equally tall
    if ($script:AtCard) {   # an App Transfer hand-off's own programs: always the first card, whatever the grouping
        [void]$columns[0].Children.Add($script:AtCard)
        $load[0] += @($script:AtState.Rows).Count + @($script:AtState.ByHand).Count + 3
    }
    foreach ($name in (Get-SoftwareGroupOrder @($byName.Keys) $Mode)) {
        $rows = @($byName[$name])
        if ($Mode -ne 'Pack') { $rows = @($rows | Sort-Object { ([string](Get-Opt $_.Box.Tag.Pkg 'name' $_.Box.Tag.Pkg.id)).ToLower() }) }

        $card = New-Object System.Windows.Controls.Border
        $card.Style = $Window.FindResource('Card')
        $card.Margin = New-Thickness 0 0 12 12
        $stack = New-Object System.Windows.Controls.StackPanel
        $card.Child = $stack

        $head = New-Object System.Windows.Controls.DockPanel
        $title = New-Object System.Windows.Controls.TextBlock -Property @{ Style = $Window.FindResource('H') }
        [W11ppiUi.Icons]::SetFallback($title, 'package')   # genres have their own icon (Ui.ps1); packs, tiers and licences the package
        $links = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal' }
        [System.Windows.Controls.DockPanel]::SetDock($links, 'Right')
        [void]$head.Children.Add($links)
        [void]$head.Children.Add($title)
        [void]$stack.Children.Add($head)

        $group = [pscustomobject]@{ Name = $name; Title = $title; Card = $card; Boxes = (New-Object System.Collections.ArrayList) }
        foreach ($spec in @(@('Select all', $true), @('Select none', $false))) {
            $lnk = New-Object System.Windows.Controls.Button -Property @{ Content = $spec[0]; Style = $Window.FindResource('LinkButton') }
            $lnk.Tag = [pscustomobject]@{ Boxes = $group.Boxes; Value = $spec[1] }
            $lnk.Add_Click($onSetAll)
            [void]$links.Children.Add($lnk)
        }

        $grid = New-Object System.Windows.Controls.Grid
        foreach ($w in @('Auto', '*', 'Auto', 'Auto')) {
            $cd = New-Object System.Windows.Controls.ColumnDefinition
            $cd.Width = $(if ($w -eq '*') { New-Object System.Windows.GridLength(1, 'Star') } else { [System.Windows.GridLength]::Auto })
            [void]$grid.ColumnDefinitions.Add($cd)
        }
        [void]$stack.Children.Add($grid)

        $rowNo = 0
        foreach ($r in $rows) {
            $rd = New-Object System.Windows.Controls.RowDefinition
            $rd.Height = [System.Windows.GridLength]::Auto
            [void]$grid.RowDefinitions.Add($rd)
            Add-ToGrid $grid $r.Box $rowNo 0
            Add-ToGrid $grid $r.Desc $rowNo 1
            Add-ToGrid $grid $r.Lic $rowNo 2
            Add-ToGrid $grid $r.Combo $rowNo 3
            [void]$group.Boxes.Add($r.Box)
            $rowNo++
        }
        $side = $(if ($load[0] -le $load[1]) { 0 } else { 1 })
        $load[$side] += $rows.Count + 2
        [void]$columns[$side].Children.Add($card)
        [void]$ViewGroups.Add($group)
    }
    Update-AllTitles
}

function Initialize-SoftwarePage {
    Register-Controls $Pages.Software 'colA', 'colB', 'cmbGroup', 'chkTierCore', 'chkTierOptional', 'chkTierHeavy', 'chkOpenOnly'
    foreach ($t in $Tiers) {
        $tb = $Ctl['chkTier' + $t.Substring(0, 1).ToUpper() + $t.Substring(1)]
        $tb.Tag = $t
        $tb.Add_Click($onTierClick)
    }
    $Ctl.chkOpenOnly.Add_Click($onOpenOnlyClick)
    foreach ($cat in $Config.software.PSObject.Properties) {
        $items = @($cat.Value)
        $name = [string](Get-Opt $Config.category_titles $cat.Name '')   # "title" of the pack file
        if (-not $name) { $name = ($cat.Name -replace '_', ' '); $name = $name.Substring(0, 1).ToUpper() + $name.Substring(1) }
        $catObj = [pscustomobject]@{ Key = $cat.Name; Name = $name; Boxes = (New-Object System.Collections.ArrayList) }

        foreach ($p in $items) {
            $cb = New-Object System.Windows.Controls.CheckBox -Property @{ Content = [string](Get-Opt $p 'name' $p.id); MinWidth = 170; IsChecked = (Test-PackageDefaultOn $p $Config) }
            $desc = [string](Get-Opt $p 'desc' '')
            $d = New-Object System.Windows.Controls.TextBlock -Property @{ Text = $desc; ToolTip = $desc; TextTrimming = 'CharacterEllipsis'; VerticalAlignment = 'Center'; Margin = (New-Thickness 4 0 10 0) }
            $d.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'MutedBrush')
            $lic = New-Object System.Windows.Controls.TextBlock -Property @{ Text = (Get-LicenseLabel $p); MinWidth = 78; VerticalAlignment = 'Center'; Margin = (New-Thickness 0 0 10 0); FontSize = 11 }
            $lic.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'MutedBrush')
            if (-not (Test-OpenLicense ([string](Get-Opt $p 'license' '')))) { $lic.FontStyle = 'Italic' }   # closed (or unknown) licences stand out
            $combo = New-Object System.Windows.Controls.ComboBox -Property @{ Width = 84 }
            $saved = $(if ([bool](Get-Opt $Config.settings 'prefer_saved_installers' $true)) { Get-SavedInstaller $p } else { $null })   # saved by Tools\Save-Installers.ps1: starts on "local"
            Set-Items $combo $Managers ([Math]::Max(0, [array]::IndexOf($Managers, $(if ($saved) { 'local' } else { [string]$p.manager }))))
            $cb.Tag = [pscustomobject]@{ Pkg = $p; Cat = $catObj; Combo = $combo }
            $needs = @(Get-Opt $p 'depends_on' @())
            $baseTip = ('default: {0} {1}{2}{3}{4}{5}' -f $p.manager, $p.id, $(if (Get-Opt $p 'genre' '') { "`r`ngenre: " + $p.genre } else { '' }), $(if (Get-Opt $p 'tier' '') { "`r`ntier: " + $p.tier } else { '' }), $(if ($needs.Count) { "`r`nneeds: " + ($needs -join ', ') } else { '' }), $(if ($saved) { "`r`nsaved installer: version $($saved.Version), $($saved.File)" } else { '' }))
            [System.Windows.Controls.ToolTipService]::SetShowOnDisabled($cb, $true)
            [System.Windows.Controls.ToolTipService]::SetShowOnDisabled($lic, $true)
            $script:BoxByKey[[string](Get-Opt $p 'key' $p.id)] = $cb
            $cb.Add_Click($onBoxClick)
            [void]$catObj.Boxes.Add($cb)
            [void]$AllRows.Add([pscustomobject]@{ Box = $cb; Desc = $d; Lic = $lic; Combo = $combo; BaseTip = $baseTip })
        }
        [void]$SoftCats.Add($catObj)
    }
    # the licence's tooltip names the open-source alternative, so it is filled in once every program has its box
    foreach ($r in $AllRows) {
        $p = $r.Box.Tag.Pkg
        $tip = 'licence: ' + [string](Get-Opt $p 'license' 'not given')
        if (Get-Opt $p 'license_note' '') { $tip += "`r`n" + $p.license_note }
        if (-not (Test-OpenLicense ([string](Get-Opt $p 'license' '')))) {
            $alt = [string](Get-Opt $p 'open_alternative' '')
            $ab = $(if ($alt -and $alt -ne 'none') { $BoxByKey[$alt] } else { $null })
            $tip += "`r`n" + $(if ($ab) { 'open-source alternative: ' + [string](Get-Opt $ab.Tag.Pkg 'name' $alt) } else { 'no open-source alternative in the catalog' })
        }
        $r.Lic.ToolTip = $tip
    }
    Update-RowAvailability   # greys out local-only programs whose installer file is missing
    Set-Items $Ctl.cmbGroup $GroupModes 0
    $Ctl.cmbGroup.Add_SelectionChanged($onGroupChanged)
    Show-SoftwareGroups 'Genre'
    Initialize-ProfileBar
    Initialize-AppTransfer   # an App Transfer hand-off on the stick: ticked on top
}

function Initialize-ProfileBar {
    $script:Profiles = @(Get-Opt $Config 'profiles' @())
    $labels = @($Profiles | ForEach-Object {
        $n = [string]$_.name
        if (Get-Opt $_ 'record_problem' '') { $n += ' (record missing)' }
        elseif (@(Get-Opt $_ 'guesses' @()).Count -or @(Get-Opt $_ 'by_hand' @()).Count) {
            $n += (' ({0} guesses unticked, {1} by hand)' -f @(Get-Opt $_ 'guesses' @()).Count, @(Get-Opt $_ 'by_hand' @()).Count)
        }
        $n })
    Set-Items $Ctl.cmbProfile ($labels + 'Custom (keep the current selection)') ($Profiles.Count)
    $Ctl.cmbProfile.Add_SelectionChanged({ Set-Profile $Ctl.cmbProfile.SelectedIndex })
    # a machine file's default_profile (example: "Example PC") is picked when the wizard opens
    $def = Get-DefaultProfile $Config
    if ($def) { $Ctl.cmbProfile.SelectedIndex = [array]::IndexOf($Profiles, $def) }   # fires Set-Profile, which ticks its packages
}

function Set-Profile {
    param([int]$Index)
    if ($Index -lt 0 -or $Index -ge $Profiles.Count) { return }   # "Custom" changes nothing
    $ids = @($Profiles[$Index].packages)
    foreach ($sc in $SoftCats) {
        foreach ($b in $sc.Boxes) { $b.IsChecked = ($ids -contains $b.Tag.Pkg.id) }
    }
    Update-RowAvailability   # what is greyed out or hidden stays unticked, whatever the profile says
    Resolve-Dependencies
    Set-AppTransferTicks     # a hand-off ticks on top of the profile
    Update-AllTitles
    Set-HardeningProfile $Profiles[$Index]   # a profile may also say which hardening items start unticked (Wizard\Hardening.ps1)
}

function Get-ChosenPackage {
    # The package as it will be installed: the dropdown's manager and the id that manager uses.
    param($Tag)
    $sel = [string]$Tag.Combo.SelectedItem
    $p = $Tag.Pkg
    $o = [pscustomobject]@{ manager = $sel; id = (Get-SourceId $p $sel); name = [string](Get-Opt $p 'name' $p.id); key = [string]$p.id }
    # per-package extras from the pack file travel with it: depends_on, params (choco), args (silent switches), post (after-install
    # command), sources: the ids for the other methods, which the engine's Chocolatey backup needs (a real-PC run 2026-11-02: a fallback
    # without them had nothing to try), and first_logon / missing_reason, which decide when and whether it is installed
    foreach ($extra in 'depends_on', 'params', 'args', 'post', 'timeout_minutes', 'sources', 'first_logon', 'local_only', 'missing_reason') {
        $val = Get-Opt $p $extra $null
        if ($null -ne $val) { Set-Prop $o $extra $val }
    }
    if ($sel -eq 'local') {
        $loc = Get-Opt (Get-Opt $p 'sources' $null) 'local' $null
        Set-Prop $o 'args' ([string](Get-Opt $loc 'args' ''))
        if ($null -eq $loc) { $saved = Get-SavedInstaller $p; if ($saved) { Set-Prop $o 'args' $saved.Args } }   # the silent switches of a saved installer
    }
    return $o
}

function Test-SoftwarePage {
    $missing = @()
    foreach ($sc in $SoftCats) {
        foreach ($b in @($sc.Boxes | Where-Object { Test-Ticked $_ })) {
            $cp = Get-ChosenPackage $b.Tag
            if (-not $cp.id) { $missing += ('{0} ({1})' -f $cp.name, $cp.manager) }
        }
    }
    if ($missing.Count -gt 0) {
        return ("No package id for the chosen install method: " + ($missing -join ', ') + ".`r`nPick another method, or add the id under 'sources' in config.json.")
    }
    return $null
}

function Get-SoftwareSummary {
    $l = New-Object System.Collections.ArrayList
    [void]$l.Add('Software')
    $later = @()
    foreach ($sc in $SoftCats) {
        $chosen = @($sc.Boxes | Where-Object { Test-Ticked $_ } | ForEach-Object { Get-ChosenPackage $_.Tag })
        [void]$l.Add(('  {0} ({1}): {2}' -f $sc.Name, $chosen.Count, (@($chosen | ForEach-Object { '{0} [{1}]' -f $_.name, $_.manager }) -join ', ')))
        $later += @($chosen | Where-Object { (Get-Opt $_ 'first_logon' $false) -eq $true } | ForEach-Object { $_.name })
    }
    if ($later.Count) {
        $who = [string](Get-Opt $Config.settings 'first_logon_user' '')
        [void]$l.Add(('  Installed only when {0} signs in for the first time, for that user alone: {1}' -f $(if ($who) { $who } else { 'the first administrator' }), ($later -join ', ')))
    }
    foreach ($x in @(Get-AppTransferSummary)) { [void]$l.Add($x) }
    return @($l)
}

function Set-SoftwareConfig {
    param($c)
    foreach ($sc in $SoftCats) {
        $keep = @($sc.Boxes | Where-Object { Test-Ticked $_ } | ForEach-Object { Get-ChosenPackage $_.Tag })
        Set-Prop $c.software $sc.Key $keep
    }
    Set-Prop $c 'profile' $(if ($Ctl.cmbProfile.SelectedIndex -lt $Profiles.Count) { [string]$Profiles[$Ctl.cmbProfile.SelectedIndex].name } else { 'Custom' })
}

# ------------------------------------------------------------------ App Transfer
# A hand-off from IanitorPE's App Transfer ticks its programs on top of the chosen profile: catalogue programs tick their own box,
# the others are rows on the "From <PC>" card, which is always the first card. The functions for the list itself are in AppTransfer.ps1.
$script:AtPlan = $null       # Get-AppTransferPlan of the hand-off in use ($null = none)
$script:AtState = $null      # its list on the card (New-HandoffPanel)
$script:AtCard = $null
$script:AtNote = ''          # the line at the top when no hand-off is in use: why
$script:AtAutoSearched = $false
$script:AtHandoff = $null       # the read hand-off in use ($null = none)
$script:AtChoices = @()         # the lists the Users page offers: the unused ones on the stick, and any opened on purpose
$script:AtNoneChosen = $false   # "None of them" was picked there
$script:AtStickPresent = $false

function Get-HandoffLabel {
    # how a list is named in the Users page's list box: the old PC and when it was read
    param($Handoff)
    $on = ([string](Get-Opt $Handoff.Data 'read_on' '')).Replace('T', ' ')
    if ($on.Length -gt 16) { $on = $on.Substring(0, 16) }
    return ('{0}, read {1}{2}' -f $Handoff.FromPc, $(if ($on) { $on } else { '?' }), $(if ($Handoff.Unused) { '' } else { ' (used before)' }))
}

function Clear-Handoff {
    # no list in use: its card and its ticks go (the profile's ticks come back), and so do the old users it put on the Users page
    if (Get-Command Reset-HandoffUsers -ErrorAction SilentlyContinue) { Reset-HandoffUsers }
    $script:AtPlan = $null; $script:AtState = $null; $script:AtCard = $null; $script:AtHandoff = $null
    if ($Ctl.cmbProfile.SelectedIndex -ge 0) { Set-Profile $Ctl.cmbProfile.SelectedIndex }
    Show-SoftwareGroups ([string]$Ctl.cmbGroup.SelectedItem)
    Update-HandoffLine
}

function Select-OldPcList {
    # the old PC is picked in the Users page's card. $null = "None of them". The list's programs are ticked on the Software
    # page; its users wait for the import choice on the Users page.
    param($Handoff)
    $script:AtNoneChosen = ($null -eq $Handoff)
    if ($Handoff -and $script:AtHandoff -and $script:AtHandoff.Path -eq $Handoff.Path) { return $true }
    if ($script:AtPlan) { Clear-Handoff }
    $ok = $(if ($Handoff) { Use-Handoff $Handoff } else { $true })
    if (Get-Command Update-OldPcCard -ErrorAction SilentlyContinue) { Update-OldPcCard }
    return $ok
}

function Set-AppTransferTicks {
    # the catalogue programs the list ticks get their own box ticked (what cannot be ticked now stays unticked); used again after a
    # profile change, since a profile resets every box
    if (-not $script:AtPlan) { return }
    foreach ($c in @($script:AtPlan.Catalog | Where-Object { $_.Ticked })) {
        $b = $BoxByKey[$c.Key]
        if ($b -and (Test-BoxUsable $b)) { $b.IsChecked = $true }
    }
    Resolve-Dependencies
}

function Get-HandoffTickedNow {
    # how many of the list's programs are ticked right now (its catalogue boxes and its own rows)
    if (-not $script:AtPlan) { return 0 }
    $n = @($script:AtPlan.Catalog | Where-Object { $b = $BoxByKey[$_.Key]; $b -and (Test-Ticked $b) }).Count
    if ($script:AtState) { $n += @($script:AtState.Rows | Where-Object { (Test-Ticked $_.Box) -and $_.Box.IsEnabled }).Count }
    return $n
}

function Update-HandoffLine {
    if ($script:AtPlan) {
        $n = Get-HandoffTickedNow
        $Ctl.lblHandoff.Text = ('{0} program{1} from {2} {3} ticked' -f $n, $(if ($n -eq 1) { '' } else { 's' }), $script:AtPlan.FromPc, $(if ($n -eq 1) { 'is' } else { 'are' })) + $(if ($script:AtNote) { '. ' + $script:AtNote } else { '' })
        $Ctl.lblHandoff.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'AccentTextBrush')
        $Ctl.lblHandoff.FontWeight = 'SemiBold'
    } else {
        $Ctl.lblHandoff.Text = $script:AtNote
        $Ctl.lblHandoff.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'MutedBrush')
        $Ctl.lblHandoff.FontWeight = 'Normal'
    }
    if ($script:AtCard) {
        $rows = @($script:AtState.Rows)
        $script:AtCardTitle.Text = 'From {0}  ({1} of {2})' -f $script:AtPlan.FromPc, @($rows | Where-Object { Test-Ticked $_.Box }).Count, $rows.Count
    }
}

$script:onHandoffChange = { param($s, $e) Update-HandoffLine }

function Use-Handoff {
    # Applies a read hand-off: its card, its catalogue ticks, the line at the top. Returns $true when it was applied.
    param($Handoff)
    if (-not $Handoff.Ok) { $script:AtNote = "$($Handoff.FolderName): $($Handoff.Problem)"; Update-HandoffLine; return $false }
    $script:AtPlan = Get-AppTransferPlan $Handoff $Config
    $script:AtNote = $(if ($Handoff.Unused) { '' } else { 'This list was used before (on ' + ((@($Handoff.Data.used_on) | ForEach-Object { [string]$_.pc }) -join ', ') + ')' })
    $script:AtState = New-HandoffPanel $script:AtPlan $Window $script:onHandoffChange
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $Window.FindResource('Card')
    $card.Margin = New-Thickness 0 0 12 12
    $stack = New-Object System.Windows.Controls.StackPanel
    $head = New-Object System.Windows.Controls.DockPanel
    $again = New-Object System.Windows.Controls.Button -Property @{ Content = 'Search online again'; Style = $Window.FindResource('LinkButton') }
    $again.Add_Click({ [void](Invoke-HandoffSearch $script:AtState (Find-Pinget) (Get-WizardWinget) @{ PINGET_APPROOT = (Join-Path $WorkDir 'pinget') }) })
    [System.Windows.Controls.DockPanel]::SetDock($again, 'Right')
    if (@($script:AtPlan.NotMatched).Count) { [void]$head.Children.Add($again) }
    $script:AtCardTitle = New-Object System.Windows.Controls.TextBlock -Property @{ Style = $Window.FindResource('H') }
    [void]$head.Children.Add($script:AtCardTitle)
    [void]$stack.Children.Add($head)
    [void]$stack.Children.Add($script:AtState.Panel)
    $card.Child = $stack
    $script:AtCard = $card
    $script:AtAutoSearched = $false
    $script:AtHandoff = $Handoff
    if (@($script:AtChoices | Where-Object { $_.Path -eq $Handoff.Path }).Count -eq 0) { $script:AtChoices = @($script:AtChoices) + @($Handoff) }
    if (Get-Command Reset-HandoffUsers -ErrorAction SilentlyContinue) { Reset-HandoffUsers }   # its users wait for the choice on the Users page
    Set-AppTransferTicks
    Show-SoftwareGroups ([string]$Ctl.cmbGroup.SelectedItem)
    Update-HandoffLine
    return $true
}

function Get-WizardWinget { try { return (Get-Command winget.exe -ErrorAction Stop).Source } catch { return $null } }

function Test-StickPresent {
    # is any install stick plugged in (not just C: with C:\Deploy): a stick has \w11ppi\stick.id, \ianitorpe\stick.id or w11ppi-manifest.txt
    param([string[]]$Roots)
    foreach ($r in $Roots) { foreach ($m in 'w11ppi\stick.id', 'ianitorpe\stick.id', 'w11ppi-manifest.txt') { if (Test-Path -LiteralPath (Join-Path $r $m) -PathType Leaf) { return $true } } }
    return $false
}

function Initialize-AppTransfer {
    # At wizard start: read the hand-offs on the stick. One unused list is used at once (its programs ticked; its users
    # wait for the choice on the Users page). Two or more are offered in the Users page's card; nothing is picked.
    Register-Controls $Pages.Software 'lblHandoff', 'btnOpenHandoff'
    $Ctl.btnOpenHandoff.Add_Click({ Open-HandoffFile })
    Find-OldPcLists
}

function Find-OldPcLists {
    # reads the stick (again: "Look again" on the Users page) and fills the Users page's card
    $roots = $(if ($SelfTest -and -not $env:W11PPI_HANDOFF_ROOTS) { @() } else { @(Get-AppTransferRoots) })   # the self-test never reads this PC's own drives
    $sel = Select-AppTransferHandoff @(Find-AppTransferHandoffs $roots)
    $probs = $(if ($sel.Problems.Count) { ' Not used: ' + ($sel.Problems -join '; ') } else { '' })
    $script:AtStickPresent = Test-StickPresent $roots
    $keep = @($script:AtChoices | Where-Object { $_ -and -not $_.Unused })   # lists opened on purpose stay offered
    $script:AtChoices = @(@($sel.Choices) + @($keep | Where-Object { $p = $_.Path; @($sel.Choices | Where-Object { $_.Path -eq $p }).Count -eq 0 }) | Where-Object { $_ })
    if (-not $script:AtPlan) {
        switch ($sel.Mode) {
            'apply' { [void](Use-Handoff $sel.Handoff) }
            'ask' { $script:AtNote = "$($sel.Choices.Count) lists from App Transfer on the stick: pick the old PC at the top of the Users page." }
            default {
                if (-not $script:AtStickPresent) { $script:AtNote = 'No W11PPI stick is plugged in, so no App Transfer list was read.' }
                elseif ($sel.Used.Count) { $script:AtNote = 'The App Transfer lists on the stick were used before. Open a hand-off... uses one again.' }
                else { $script:AtNote = '' }
            }
        }
        $script:AtNote += $probs
    }
    $script:AtProblems = $probs
    Update-HandoffLine
    if (Get-Command Update-OldPcCard -ErrorAction SilentlyContinue) { Update-OldPcCard }
}

function Open-HandoffFile {
    # "Open a hand-off...": any list, also a used one (the same machine installed more than once)
    $start = @(Get-AppTransferRoots | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'w11ppi\app-transfer') } | ForEach-Object { Join-Path $_ 'w11ppi\app-transfer' })[0]
    $f = Select-FilePath 'App Transfer list (*.json)|*.json' $start
    if (-not $f) { return }
    $h = Read-AppTransferHandoff $f
    if (-not $h.Ok) { Show-Msg "$f`r`n$($h.Problem)"; return }
    [void](Select-OldPcList $h)   # offered in the Users page's card from now on
}

function Invoke-AppTransferAutoSearch {
    # the first time the Software page opens, the "install by hand" names are searched online (when there is a network)
    if ($SelfTest -or $SnapshotDir -or $script:AtAutoSearched -or -not $script:AtState) { return }
    $script:AtAutoSearched = $true
    if ($script:AtState.ByHand.Count -eq 0) { return }
    [void](Invoke-HandoffSearch $script:AtState (Find-Pinget) (Get-WizardWinget) @{ PINGET_APPROOT = (Join-Path $WorkDir 'pinget') })
}

function Add-AppTransferConfig {
    # Start deploy: the list's own ticked programs go into software.app_transfer and where the list came from into app_transfer (to
    # write "used on" back). Installer files from the hand-off are copied into the work folder first. Not part of an exported
    # script: a run script is reused on other PCs, a hand-off belongs to one.
    param($c)
    if (-not $script:AtPlan) { return }
    $pk = @(Get-HandoffPanelPackages $script:AtState)
    [void](Copy-HandoffInstallers $pk $script:AtPlan.Folder $WorkDir)
    Set-Prop $c.software 'app_transfer' $pk
    Set-Prop $c 'app_transfer' (New-AppTransferInfo $script:AtPlan @(Get-HandoffPanelByHand $script:AtState))
    $ud = New-UserDataInfo
    if ($ud) { Set-Prop $c 'user_data' $ud }
}

function Get-UserDataMap {
    # user data transfer: the created accounts that came from an old user of the list ("Import the old users"), old name -> new name,
    # only for old users the file list has files for
    $dl = $(if ($script:AtPlan) { $script:AtPlan.DataList } else { $null })
    if (-not $dl -or -not $dl.Data) { return @() }
    $old = @(@(Get-Opt $dl.Data 'users' @()) | ForEach-Object { [string]$_.name })
    return @(Get-CreatedUsers | Where-Object { $_.FromOld -and ($old -contains [string]$_.FromOld) } | ForEach-Object { [pscustomobject]@{ from = [string]$_.FromOld; to = $_.Name.Text.Trim() } })
}

function New-UserDataInfo {
    # the "user_data" block for the engine stage user_data (Engine\UserData.ps1); $null when the list has no files with it
    $dl = $(if ($script:AtPlan) { $script:AtPlan.DataList } else { $null })
    if (-not $dl -or -not $dl.Data -or $dl.Problem) { return $null }
    return [pscustomobject]@{
        list = $dl.Path; folder = (Split-Path $script:AtPlan.Folder -Leaf); file = (Split-Path $dl.Path -Leaf); handoff = $script:AtPlan.Path
        from_pc = $script:AtPlan.FromPc; map = @(Get-UserDataMap)
        left = @(@(Get-Opt $dl.Data 'users' @()) | Where-Object { $_ } | ForEach-Object { [string]$_.name } | Where-Object { @(Get-UserDataMap | ForEach-Object { $_.from }) -notcontains $_ })
    }
}

function Get-AppTransferSummary {
    if (-not $script:AtPlan) { return @() }
    $own = @(Get-HandoffPanelPackages $script:AtState | ForEach-Object { '{0} [{1}]' -f $_.name, $_.manager })
    $l = @(('  From {0} (App Transfer; not part of an exported script): {1} ticked in the catalogue above, {2} of its own: {3}' -f $script:AtPlan.FromPc, @($script:AtPlan.Catalog | Where-Object { $b = $BoxByKey[$_.Key]; $b -and (Test-Ticked $b) }).Count, $own.Count, ($own -join ', ')))
    $hand = @(Get-HandoffPanelByHand $script:AtState)
    if ($hand.Count) { $l += ('  Install by hand afterwards ({0}): {1}' -f $hand.Count, ($hand -join ', ')) }
    $dl = $script:AtPlan.DataList
    if ($dl -and $dl.Data -and -not $dl.Problem) {
        $map = @(Get-UserDataMap)
        $l += $(if ($map.Count) { '  Files from {0}: {1} (moved in at each user''s first sign-in, with a checklist page)' -f $script:AtPlan.FromPc, (($map | ForEach-Object { $_.from + ' -> ' + $_.to }) -join ', ') } else { '  Files from {0}: no account receives them (import the old users on the Users page)' -f $script:AtPlan.FromPc })
        $pcOwn = @(@((Get-Opt $dl.Data 'pc' $null).items) | Where-Object { $_ -and $_.ticked } | ForEach-Object { [string]$_.label })
        if ($pcOwn.Count) { $l += ('  Folders of {0} itself, for every user of this PC: {1}' -f $script:AtPlan.FromPc, ($pcOwn -join ', ')) }
        $left = @(@(Get-Opt $dl.Data 'users' @()) | Where-Object { $_ } | ForEach-Object { [string]$_.name } | Where-Object { @($map | ForEach-Object { $_.from }) -notcontains $_ })
        if ($map.Count -and $left.Count) { $l += ('  WARNING: files NOT moved, no account receives them: {0} (they stay on the stick)' -f ($left -join ', ')) }
    } elseif ($dl -and $dl.Problem) { $l += ('  Files from {0}: not used: {1}' -f $script:AtPlan.FromPc, $dl.Problem) }
    return $l
}
