# Users.ps1 - the Users page: accounts (create, rename, admin, service, password, picture) and password policy.
# Each page file offers the same four functions: Initialize-*Page, Test-*Page, Get-*Summary, Set-*Config.

$script:UserRows = New-Object System.Collections.ArrayList

function Initialize-UsersPage {
    Register-Controls $Pages.Users 'cmbProfile', 'usersGrid', 'btnAddUser', 'usersNote', 'chkExp', 'chkLock'
    Set-Check $Ctl.chkExp  ([bool](Get-Opt $Config.settings 'password_never_expires' $false))
    Set-Check $Ctl.chkLock ([bool](Get-Opt $Config.settings 'disable_account_lockout' $false))
    $Ctl.usersNote.Text = "Untick Create to skip a user, or change the name. Keep at least one admin. Passwords stay in memory and are never written to disk. " + $(if ($MinPw -eq 0 -and $DryRun) { 'Dry run: nothing is changed, so the passwords can stay empty.' } elseif ($MinPw -le 1) { 'Any password is accepted, but not an empty one (Remote Desktop refuses empty passwords).' } else { "At least $MinPw characters." })
    $Ctl.btnAddUser.Add_Click({ Add-UserRow $null })
    foreach ($u in @($Config.users)) { Add-UserRow $u }
    $script:UsersNoteBase = $Ctl.usersNote.Text
    # "From the old PC": the App Transfer list is picked here and its users are imported only when you say so
    Register-Controls $Pages.Users 'oldPcCard', 'oldPcPick', 'cmbOldPc', 'lblOldPc', 'oldPcChoice', 'rbOldImport', 'rbOldSkip', 'lblOldResult', 'btnOldLook', 'btnOldOpen'
    $Ctl.cmbOldPc.Add_SelectionChanged({
        if ($script:OldPcBusy -or $Ctl.cmbOldPc.SelectedIndex -lt 0) { return }
        $i = $Ctl.cmbOldPc.SelectedIndex
        [void](Select-OldPcList $(if ($i -lt @($script:AtChoices).Count) { @($script:AtChoices)[$i] } else { $null }))
    })
    $Ctl.rbOldImport.Add_Checked({ if (-not $script:OldPcBusy) { Import-HandoffUsers } })
    $Ctl.rbOldSkip.Add_Checked({ if (-not $script:OldPcBusy) { Undo-HandoffUsers; Update-OldPcCard } })
    $Ctl.btnOldLook.Add_Click({ Find-OldPcLists })
    $Ctl.btnOldOpen.Add_Click({ Open-HandoffFile })
}

# ------------------------------------------------------------------ the old PC's users (App Transfer)
$script:OldPcBusy = $false        # the card is being filled from code: its events do nothing
$script:HandoffImported = $false  # the old users are on the page now
$script:UsersSnap = $null         # the page as it was before the import, to put it back

function Get-HandoffUserList { if (-not $script:AtPlan) { return @() }; return @(Get-Opt $script:AtPlan 'Users' @() | Where-Object { $_ -and [string](Get-Opt $_ 'name' '') }) }

function Update-OldPcCard {
    # the card at the top of the Users page: which list, what is in it, and the import choice (or how to make a list)
    if (-not $Ctl.ContainsKey('cmbOldPc')) { return }
    $script:OldPcBusy = $true
    try {
        $choices = @($script:AtChoices | Where-Object { $_ })
        $items = @($choices | ForEach-Object { Get-HandoffLabel $_ })
        if ($choices.Count -ge 2) { $items += 'None of them' }
        Set-Items $Ctl.cmbOldPc $items (-1)
        $idx = -1
        if ($script:AtHandoff) { for ($i = 0; $i -lt $choices.Count; $i++) { if ($choices[$i].Path -eq $script:AtHandoff.Path) { $idx = $i } } }
        elseif ($script:AtNoneChosen -and $choices.Count -ge 2) { $idx = $choices.Count }
        $Ctl.cmbOldPc.SelectedIndex = $idx
        $Ctl.oldPcPick.Visibility = $(if ($choices.Count) { 'Visible' } else { 'Collapsed' })
        $users = @(Get-HandoffUserList)
        $Ctl.oldPcChoice.Visibility = $(if ($users.Count) { 'Visible' } else { 'Collapsed' })
        if ($script:HandoffImported) { $Ctl.rbOldImport.IsChecked = $true } elseif (Test-Ticked $Ctl.rbOldImport) { $Ctl.rbOldImport.IsChecked = $false }   # the choice shown is what was done
        $probs = [string]$script:AtProblems
        $Ctl.lblOldPc.Text = $(
            if ($script:AtPlan) {
                $main = @($users | Where-Object { (Get-Opt $_ 'main' $false) -eq $true })[0]
                $nProg = @($script:AtPlan.Catalog).Count + @($script:AtPlan.Extra).Count + @($script:AtPlan.NotMatched).Count
                $who = $(if ($users.Count) { '{0} user{1}{2}' -f $users.Count, $(if ($users.Count -eq 1) { '' } else { 's' }), $(if ($main) { ' (main user ' + [string]$main.name + ')' } else { '' }) } else { 'No users in this list (it was read before users were part of the list)' })
                '{0}, {1} program{2}. The programs are ticked on the Software page.{3}' -f $who, $nProg, $(if ($nProg -eq 1) { '' } else { 's' }), $(if ($script:AtHandoff -and -not $script:AtHandoff.Unused) { ' This list was used before.' } else { '' })
            }
            elseif ($choices.Count -ge 2 -and -not $script:AtNoneChosen) { "The stick has lists from $($choices.Count) old PCs. Pick the one this PC takes over, or None of them." }
            elseif ($choices.Count) { 'No old PC is used.' }
            else {
                $(if ($script:AtStickPresent) { 'No list from an old PC on the stick.' } else { 'No W11PPI stick is plugged in, so no list from an old PC was read.' }) +
                ' To bring an old PC''s users and programs along, run \w11ppi\Read this PC.cmd from the stick on the old PC first, then plug the stick in here and press Look again.'
            }) + $probs
    } finally { $script:OldPcBusy = $false }
}

function Save-UsersSnapshot {
    $script:UsersSnap = [pscustomobject]@{
        Count = $UserRows.Count
        Rows = @($UserRows | ForEach-Object { [pscustomobject]@{ Name = $_.Name.Text; Create = (Test-Ticked $_.Create); Admin = (Test-Ticked $_.Admin); Pic = $_.PicPath; Tip = $_.Name.ToolTip; FromOld = $_.FromOld } })
    }
}

function Remove-LastUserRow {
    $g = $Ctl.usersGrid
    $r = $g.RowDefinitions.Count - 1
    if ($r -lt 1) { return }
    foreach ($el in @($g.Children | Where-Object { [System.Windows.Controls.Grid]::GetRow($_) -eq $r })) { $g.Children.Remove($el) }
    $g.RowDefinitions.RemoveAt($r)
    $UserRows.RemoveAt($UserRows.Count - 1)
}

function Undo-HandoffUsers {
    # "Start without them" (or another list picked): the page goes back to how it was before the import
    if (-not $script:HandoffImported -or -not $script:UsersSnap) { $script:HandoffImported = $false; return }
    while ($UserRows.Count -gt $script:UsersSnap.Count) { Remove-LastUserRow }
    for ($i = 0; $i -lt $script:UsersSnap.Rows.Count -and $i -lt $UserRows.Count; $i++) {
        $s = $script:UsersSnap.Rows[$i]; $row = $UserRows[$i]
        $row.Name.Text = $s.Name; Set-Check $row.Create $s.Create; Set-Check $row.Admin $s.Admin; $row.Name.ToolTip = $s.Tip; $row.FromOld = $s.FromOld
        if ($row.PicPath -ne $s.Pic) { Set-RowPicture $row $s.Pic }
    }
    $script:HandoffImported = $false
    $script:UsersSnap = $null
    $Ctl.usersNote.Text = $script:UsersNoteBase
    Set-OldPcResult ''
}

function Set-OldPcResult {
    # the card's line on what the import did; hidden while empty
    param([string]$Text)
    if (-not $Ctl.ContainsKey('lblOldResult')) { return }
    $Ctl.lblOldResult.Text = $Text
    $Ctl.lblOldResult.Visibility = $(if ($Text) { 'Visible' } else { 'Collapsed' })
    $Ctl.lblOldResult.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'AccentTextBrush')
}

function Reset-HandoffUsers {
    # a list was picked or dropped: undo an import, and the import choice is open again
    Undo-HandoffUsers
    $script:OldPcBusy = $true
    try { if ($Ctl.ContainsKey('rbOldImport')) { $Ctl.rbOldImport.IsChecked = $false; $Ctl.rbOldSkip.IsChecked = $false } } finally { $script:OldPcBusy = $false }
    Set-OldPcResult ''
}

function Import-HandoffUsers {
    # "Import the old users": the list's users go onto the page (Set-HandoffUsers), then the ticks are set so that the page can be passed
    if ($script:HandoffImported) { return }
    $users = @(Get-HandoffUserList)
    if ($users.Count -eq 0) { return }
    Save-UsersSnapshot
    $script:HandoffImported = $true
    $done = @(Set-HandoffUsers $script:AtPlan | Where-Object { $_ -and $_.PSObject.Properties['Main'] -and $_.PSObject.Properties['Row'] })
    $rows = @($done | ForEach-Object { $_.Row })
    $said = @()
    if (@(Get-CreatedUsers).Count -eq 0 -and $rows.Count) {
        Set-Check $rows[0].Create $true
        $said += "$($rows[0].Name.Text) is ticked, so that somebody is created"
    }
    if (-not @(Get-CreatedUsers | Where-Object { Test-Ticked $_.Admin }).Count) {
        $adm = @($done | Where-Object { $_.Main -and (Test-Ticked $_.Row.Create) } | ForEach-Object { $_.Row })[0]
        if (-not $adm) { $adm = @($rows | Where-Object { Test-Ticked $_.Create })[0] }
        if (-not $adm) { $adm = @(Get-CreatedUsers)[0] }
        if ($adm) { Set-Check $adm.Admin $true; $said += "$($adm.Name.Text) is made an administrator, so that one is" }
    }
    Set-OldPcResult $(if ($said.Count) { ($said -join '; ') + '.' } else { '' })
}

function Set-RowPicture {
    param($Row, [string]$Path)
    $Row.PicPath = $Path
    $Row.Pic.Source = $null
    if ($Path -and (Test-Path $Path)) {
        $bi = New-Object System.Windows.Media.Imaging.BitmapImage
        $bi.BeginInit()
        $bi.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad   # do not keep the file locked
        $bi.DecodePixelWidth = 80
        $bi.UriSource = New-Object System.Uri($Path)
        $bi.EndInit()
        $Row.Pic.Source = $bi
    }
}

$script:onPickPicture = {
    param($sender, $e)
    $f = Select-FilePath 'Pictures (*.jpg;*.jpeg;*.png;*.bmp)|*.jpg;*.jpeg;*.png;*.bmp'
    if ($f) { Set-RowPicture $sender.Tag $f }
}
$script:onClearPicture = { param($sender, $e) Set-RowPicture $sender.Tag '' }

function Add-UserRow {
    # $Orig = a user from config.json (rename or deselect it), or $null for a new user.
    param($Orig)
    $g = $Ctl.usersGrid
    $r = $g.RowDefinitions.Count
    $rd = New-Object System.Windows.Controls.RowDefinition
    $rd.Height = [System.Windows.GridLength]::Auto
    [void]$g.RowDefinitions.Add($rd)

    $mid = New-Thickness 0 0 16 0
    $create = New-Object System.Windows.Controls.CheckBox -Property @{ IsChecked = $true; VerticalAlignment = 'Center'; Margin = $mid }
    $name = New-Object System.Windows.Controls.TextBox -Property @{ Width = 160; MaxLength = 20; Text = $(if ($Orig) { [string]$Orig.name } else { '' }) }
    $admin = New-Object System.Windows.Controls.CheckBox -Property @{ IsChecked = $(if ($Orig) { [bool](Get-Opt $Orig 'admin' $false) } else { $false }); VerticalAlignment = 'Center'; Margin = $mid }
    $svc = New-Object System.Windows.Controls.CheckBox -Property @{ IsChecked = $(if ($Orig) { [bool](Get-Opt $Orig 'service_account' $false) } else { $false }); VerticalAlignment = 'Center'; Margin = $mid }
    $pw1 = New-Object System.Windows.Controls.PasswordBox -Property @{ Width = 140 }
    $pw2 = New-Object System.Windows.Controls.PasswordBox -Property @{ Width = 140 }

    $img = New-Object System.Windows.Controls.Image -Property @{ Width = 36; Height = 36; Stretch = 'UniformToFill'; Margin = (New-Thickness 0 0 8 0) }
    $frame = New-Object System.Windows.Controls.Border -Property @{ BorderThickness = (New-Thickness 1 1 1 1); Child = $img; Margin = (New-Thickness 0 0 8 0); Width = 38; Height = 38 }
    $frame.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'LineStrongBrush')
    $btnPic = New-Object System.Windows.Controls.Button -Property @{ Content = 'Choose...'; MinWidth = 80 }
    $btnClr = New-Object System.Windows.Controls.Button -Property @{ Content = 'Remove'; MinWidth = 0; ToolTip = 'Remove the picture' }
    $panel = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal' }
    foreach ($c in $frame, $btnPic, $btnClr) { [void]$panel.Children.Add($c) }

    Add-ToGrid $g $create $r 0
    Add-ToGrid $g $name   $r 1
    Add-ToGrid $g $admin  $r 2
    Add-ToGrid $g $svc    $r 3
    Add-ToGrid $g $pw1    $r 4
    Add-ToGrid $g $pw2    $r 5
    Add-ToGrid $g $panel  $r 6

    $row = [pscustomobject]@{ Orig = $Orig; Create = $create; Name = $name; Admin = $admin; Svc = $svc; Pw = $pw1; Pw2 = $pw2; Pic = $img; PicPath = ''; FromOld = '' }   # FromOld: the old PC's user it was imported from (their files follow it)
    $btnPic.Tag = $row
    $btnClr.Tag = $row
    $btnPic.Add_Click($onPickPicture)
    $btnClr.Add_Click($onClearPicture)
    $initial = [string](Get-Opt $Orig 'picture' '')
    if ($initial) { Set-RowPicture $row $initial }
    [void]$UserRows.Add($row)
}

function Get-CreatedUsers { return @($UserRows | Where-Object { Test-Ticked $_.Create }) }

function Test-UsersPage {
    # the old PC first: which list, then whether its users come along
    if (@($script:AtChoices).Count -ge 2 -and -not $script:AtPlan -and -not $script:AtNoneChosen) { return 'Pick which old PC this PC takes over (the list at the top of the page), or None of them.' }
    if ($script:AtPlan -and @(Get-HandoffUserList).Count -and -not (Test-Ticked $Ctl.rbOldImport) -and -not (Test-Ticked $Ctl.rbOldSkip)) { return "Choose whether to import the users from $($script:AtPlan.FromPc) (at the top of the page)." }
    $created = Get-CreatedUsers
    if ($created.Count -eq 0) { return 'Select at least one user to create.' }
    $seen = @{}
    $reserved = @([string]$Config.temp_account, $env:COMPUTERNAME)
    if ($Ctl.ContainsKey('txtName') -and $Ctl.txtName.Text.Trim() -and $Ctl.txtName.Text.Trim() -ne '*') { $reserved += $Ctl.txtName.Text.Trim() }
    foreach ($r in $created) {
        $n = $r.Name.Text.Trim()
        $badName = Test-UserName $n $reserved
        if ($badName) { return $badName }
        if ($seen.ContainsKey($n.ToLower())) { return "The user name '$n' is used twice." }
        $seen[$n.ToLower()] = $true
        if ($r.Pw.Password.Length -lt $MinPw) { return "The password for $n needs at least $MinPw characters." }
        if ($r.Pw.Password -cne $r.Pw2.Password) { return "The two passwords for $n are different." }
        if ($r.PicPath -and -not (Test-Path $r.PicPath)) { return "The picture for $n was not found: $($r.PicPath)" }
    }
    if (-not ($created | Where-Object { Test-Ticked $_.Admin })) { return 'At least one created user must be an admin.' }
    return $null
}

function Get-UsersSummary {
    $l = New-Object System.Collections.ArrayList
    [void]$l.Add('Users')
    foreach ($r in (Get-CreatedUsers)) {
        [void]$l.Add(('  {0}: {1}{2}{3}' -f $r.Name.Text.Trim(), $(if (Test-Ticked $r.Admin) { 'admin' } else { 'standard' }), $(if (Test-Ticked $r.Svc) { ', service account' } else { '' }), $(if ($r.PicPath) { ', account picture ' + (Split-Path $r.PicPath -Leaf) } else { '' })))
    }
    if (@(Get-CreatedUsers | Where-Object { Test-Ticked $_.Admin }).Count -lt 2) {
        [void]$l.Add('  WARNING: only one admin account. On a machine with remote access only, keep a second one: if one account breaks, the other still lets you in.')
    }
    [void]$l.Add((Get-SummaryLine 'Passwords never expire' $Ctl.chkExp))
    [void]$l.Add((Get-SummaryLine 'No account lockout' $Ctl.chkLock))
    return @($l)
}

function Set-UsersConfig {
    param($c)
    $users = New-Object System.Collections.ArrayList
    foreach ($r in (Get-CreatedUsers)) {
        $u = [pscustomobject]@{ name = $r.Name.Text.Trim(); admin = (Test-Ticked $r.Admin); password = 'prompt'; service_account = (Test-Ticked $r.Svc) }
        if ($r.PicPath) { Set-Prop $u 'picture' $r.PicPath }
        # the old PC's user whose files this account receives (user data transfer, read by Add-AppTransferConfig)
        if ($r.FromOld) { Set-Prop $u 'from_old' $r.FromOld }
        [void]$users.Add($u)
    }
    Set-Prop $c 'users' @($users)
    Set-Prop $c.settings 'password_never_expires' (Test-Ticked $Ctl.chkExp)
    Set-Prop $c.settings 'disable_account_lockout' (Test-Ticked $Ctl.chkLock)
}

function Get-Passwords {
    # user name -> SecureString, memory only
    $h = @{}
    foreach ($r in (Get-CreatedUsers)) {
        # an empty password only happens in a dry run (ConvertTo-SecureString refuses an empty string)
        $h[$r.Name.Text.Trim()] = $(if ($r.Pw.Password.Length -eq 0) { New-Object System.Security.SecureString } else { ConvertTo-SecureString $r.Pw.Password -AsPlainText -Force })
    }
    return $h
}

function Clear-Passwords { foreach ($r in $UserRows) { $r.Pw.Clear(); $r.Pw2.Clear() } }

function Set-HandoffUsers {
    # the users of an App Transfer list ("users", written by Read this PC). The old PC's main user takes the place of the
    # profile's first account, ticked, keeping that account's admin setting; the other old users are added unticked, with their old
    # admin setting. A name already on the page is ticked (main user) or left as it is. Called by Import-HandoffUsers ("Import the old
    # users"), which can undo it. Returns the rows it filled in or added: Row, Main.
    param($Plan)
    $users = @(Get-Opt $Plan 'Users' @() | Where-Object { $_ -and [string](Get-Opt $_ 'name' '') })
    if ($users.Count -eq 0) { return }
    $from = [string]$Plan.FromPc
    $main = @($users | Where-Object { (Get-Opt $_ 'main' $false) -eq $true })[0]
    foreach ($u in $users) {
        $name = [string]$u.name
        $isMain = ($null -ne $main -and [string]$main.name -eq $name)
        $tip = 'From ' + $from + $(if ($isMain) { ', main user' } else { '' }) + $(if ([string](Get-Opt $u 'email' '')) { ' (' + [string]$u.email + ')' } else { '' })
        # the old account picture (Read this PC), copied into the work folder so the accounts stage does not need the stick
        $pic = [string](Get-Opt $u 'picture_path' '')
        if ($pic -and $WorkDir) {
            try {
                $dest = Join-Path $WorkDir ('app-transfer\users\' + [IO.Path]::GetFileName($pic))
                New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
                Copy-Item -LiteralPath $pic -Destination $dest -Force
                $pic = $dest
            } catch { }
        }
        $row = @($UserRows | Where-Object { $_.Name.Text.Trim() -eq $name })[0]
        if ($row) { if ($isMain) { Set-Check $row.Create $true }; if ($pic -and -not $row.PicPath) { Set-RowPicture $row $pic }; $row.Name.ToolTip = $tip; $row.FromOld = $name; [pscustomobject]@{ Row = $row; Main = $isMain }; continue }
        if ($isMain -and $UserRows.Count) {
            $row = $UserRows[0]; $row.Name.Text = $name; Set-Check $row.Create $true; $row.Name.ToolTip = $tip; $row.FromOld = $name
            if ($pic) { Set-RowPicture $row $pic }
            [pscustomobject]@{ Row = $row; Main = $true }; continue
        }
        Add-UserRow ([pscustomobject]@{ name = $name; admin = ((Get-Opt $u 'admin' $false) -eq $true); service_account = $false; picture = $pic })
        $row = $UserRows[$UserRows.Count - 1]
        Set-Check $row.Create $isMain
        $row.Name.ToolTip = $tip
        $row.FromOld = $name
        [pscustomobject]@{ Row = $row; Main = $isMain }
    }
    $Ctl.usersNote.Text = ('Users from {0}: {1} is filled in; the others are listed unticked. ' -f $from, $(if ($main) { [string]$main.name } else { 'nobody' })) + $script:UsersNoteBase
}
