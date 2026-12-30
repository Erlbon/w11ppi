# AppTransfer.ps1 - the screen part of App Transfer: the list of an old PC's programs (the "From <PC>" card on the wizard's Software
# page, and the body of the runner's window), the online search for the programs App Transfer found no package for, and
# "Pick or download installer..." for what is still unmatched. Dot-sourced after Ui.ps1 and AppTransfer-Lib.ps1. ASCII only.

function New-MutedText {
    param([string]$Text, [double]$Size = 12)
    $t = New-Object System.Windows.Controls.TextBlock -Property @{ Text = $Text; VerticalAlignment = 'Center'; FontSize = $Size; TextWrapping = 'Wrap' }
    $t.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'MutedBrush')
    return $t
}

function Get-HandoffSourceLabel {
    # what the row says about where the program comes from
    param($Pkg)
    switch ([string]$Pkg.manager) {
        'local' { if (Get-Opt $Pkg 'picked_here' $false) { return 'file picked here' } else { return 'from the stick' } }
        'choco' { return 'Chocolatey' }
        default { return [string]$Pkg.manager }
    }
}

function Add-HandoffRow {
    # one program with a tick box: name (and whose it was), old version, where it comes from, "needs you" when it has no silent switch
    param($State, $Pkg)
    $g = New-Object System.Windows.Controls.Grid -Property @{ Margin = (New-Thickness 0 2 0 2) }
    foreach ($w in @('*', 'Auto', 'Auto')) {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        $cd.Width = $(if ($w -eq '*') { New-Object System.Windows.GridLength(1, 'Star') } else { [System.Windows.GridLength]::Auto })
        [void]$g.ColumnDefinitions.Add($cd)
    }
    $user = [string](Get-Opt $Pkg 'user' '')
    $cb = New-Object System.Windows.Controls.CheckBox -Property @{ Content = ([string]$Pkg.name + $(if ($user) { "  ($user's)" } else { '' })); IsChecked = [bool]$Pkg.ticked; VerticalAlignment = 'Center' }
    $tip = '{0} {1}' -f $Pkg.manager, $(if ($Pkg.manager -eq 'local') { Split-Path ([string]$Pkg.id) -Leaf } else { $Pkg.id })
    if (Get-Opt $Pkg 'found_online' $false) { $tip += "`r`nfound by the online search (App Transfer had no match): check that it is the right program" }
    if (Get-Opt $Pkg 'match' '') { $tip += "`r`nApp Transfer's match: " + $Pkg.match }
    if ($Pkg.problem) { $cb.IsEnabled = $false; $cb.IsChecked = $false; $tip += "`r`n" + $Pkg.problem }
    $cb.ToolTip = $tip
    [System.Windows.Controls.ToolTipService]::SetShowOnDisabled($cb, $true)
    $cb.Add_Click($State.OnChange)
    $was = New-MutedText $(if ($Pkg.was) { 'was ' + $Pkg.was } else { '' })
    $was.Margin = New-Thickness 10 0 10 0
    $src = New-MutedText (Get-HandoffSourceLabel $Pkg)
    if (Test-NeedsYouPkg $Pkg) { $src.Text += ', needs you' ; $src.ToolTip = 'No silent switch is known: it runs last, and someone has to click through its installer.' }
    if ($Pkg.problem) { $src.Text = $Pkg.problem }
    Add-ToGrid $g $cb 0 0; Add-ToGrid $g $was 0 1; Add-ToGrid $g $src 0 2
    [void]$State.ListPanel.Children.Add($g)
    $row = [pscustomobject]@{ Box = $cb; Pkg = $Pkg; Grid = $g }
    [void]$State.Rows.Add($row)
    return $row
}

function Test-NeedsYouPkg { param($P) return ($P.manager -eq 'local' -and (Get-Opt $P 'interactive' $false) -eq $true) }

function Add-ByHandRow {
    # a program nobody found a package for: name, publisher and old version, "Pick or download installer..." and "Search the web"
    param($State, $Item)
    $g = New-Object System.Windows.Controls.DockPanel -Property @{ Margin = (New-Thickness 0 2 0 2); LastChildFill = $true }
    $links = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal' }
    [System.Windows.Controls.DockPanel]::SetDock($links, 'Right')
    $pick = New-Object System.Windows.Controls.Button -Property @{ Content = 'Pick or download installer...'; Style = $State.Window.FindResource('LinkButton'); Margin = (New-Thickness 10 0 0 0) }
    $web = New-Object System.Windows.Controls.Button -Property @{ Content = 'Search the web'; Style = $State.Window.FindResource('LinkButton'); Margin = (New-Thickness 10 0 0 0) }
    [void]$links.Children.Add($pick); [void]$links.Children.Add($web)
    [void]$g.Children.Add($links)
    $label = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal' }
    $nt = New-Object System.Windows.Controls.TextBlock -Property @{ Text = [string]$Item.name; VerticalAlignment = 'Center' }
    $nt.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
    [void]$label.Children.Add($nt)
    $more = @(@([string](Get-Opt $Item 'publisher' ''), $(if (Get-Opt $Item 'was' '') { 'was ' + $Item.was } else { '' })) | Where-Object { $_ }) -join ', '
    $m = New-MutedText $more; $m.Margin = New-Thickness 8 0 0 0; $m.TextWrapping = 'NoWrap'; $m.TextTrimming = 'CharacterEllipsis'
    if ($more) { $label.ToolTip = ([string]$Item.name + ' (' + $more + ')') }
    [void]$label.Children.Add($m)
    [void]$g.Children.Add($label)
    [void]$State.ByHandPanel.Children.Add($g)
    $bh = [pscustomobject]@{ Name = [string]$Item.name; Item = $Item; Row = $g }
    $pick.Tag = [pscustomobject]@{ State = $State; Bh = $bh }; $web.Tag = $pick.Tag   # an event handler is no closure: what it needs travels in Tag
    $pick.Add_Click({ param($s, $e) Invoke-HandoffPick $s.Tag.State $s.Tag.Bh })
    $web.Add_Click({ param($s, $e) try { Start-Process ('https://duckduckgo.com/?q=' + [Uri]::EscapeDataString($s.Tag.Bh.Name + ' download')) } catch { } })
    [void]$State.ByHand.Add($bh)
    Update-ByHandTitle $State
    return $bh
}

function Update-ByHandTitle {
    param($State)
    $n = $State.ByHand.Count
    $State.ByHandTitle.Text = 'Install by hand ({0})' -f $n
    $vis = $(if ($n -gt 0) { 'Visible' } else { 'Collapsed' })
    $State.ByHandTitle.Visibility = $vis; $State.ByHandPanel.Visibility = $vis
}

function Remove-ByHand {
    param($State, $Bh)
    [void]$State.ByHandPanel.Children.Remove($Bh.Row)
    [void]$State.ByHand.Remove($Bh)
    Update-ByHandTitle $State
}

function Add-PickedInstaller {
    # a file picked for a program with no package: a ticked row of its own, run last ("needs you": its silent switches are unknown)
    param($State, $Bh, [string]$File)
    $State.PickCount++
    $p = [pscustomobject]@{ manager = 'local'; id = $File; name = $Bh.Name; key = ('at-picked-{0}' -f $State.PickCount); was = [string](Get-Opt $Bh.Item 'was' '')
        user = (Get-Opt $Bh.Item 'user' $null); match = 'picked'; ticked = $true; interactive = $true; args = ''; timeout_minutes = 30; from_handoff = $true; picked_here = $true; problem = '' }
    Remove-ByHand $State $Bh
    [void](Add-HandoffRow $State $p)
    & $State.OnChange $null $null
}

function Invoke-HandoffPick {
    param($State, $Bh)
    $start = $(if ($State.Plan -and $State.Plan.Folder) { $State.Plan.Folder } else { '' })
    $f = Select-FilePath 'Installers (*.exe;*.msi;*.msix)|*.exe;*.msi;*.msix;*.msixbundle|All files|*.*' $start
    if ($f) { Add-PickedInstaller $State $Bh $f }
}

function New-HandoffPanel {
    # The list for one plan (Get-AppTransferPlan), built into a StackPanel. $OnChange runs after every tick (param sender, e).
    # Returns the state: Panel, Rows (Box + Pkg), ByHand, Status (a line for the search), Plan.
    param($Plan, $Window, [scriptblock]$OnChange = { })
    $root = New-Object System.Windows.Controls.StackPanel
    $state = [pscustomobject]@{ Panel = $root; Plan = $Plan; Window = $Window; OnChange = $OnChange; Rows = (New-Object System.Collections.ArrayList)
        ByHand = (New-Object System.Collections.ArrayList); PickCount = 0; ListPanel = $null; ByHandPanel = $null; ByHandTitle = $null; Status = $null; Searched = $false }
    if ($Plan.ManagedBy) {
        $mb = New-Object System.Windows.Controls.TextBlock -Property @{ Text = "This PC was managed by $($Plan.ManagedBy)."; FontWeight = 'SemiBold'; Margin = (New-Thickness 0 0 0 6); TextWrapping = 'Wrap' }
        $mb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
        [void]$root.Children.Add($mb)
    }
    $state.ListPanel = New-Object System.Windows.Controls.StackPanel
    [void]$root.Children.Add($state.ListPanel)
    foreach ($x in @($Plan.Extra)) { [void](Add-HandoffRow $state $x) }
    $state.Status = New-MutedText ''
    $state.Status.Margin = New-Thickness 0 6 0 0
    $state.Status.Visibility = 'Collapsed'
    [void]$root.Children.Add($state.Status)
    $state.ByHandTitle = New-Object System.Windows.Controls.TextBlock -Property @{ FontWeight = 'SemiBold'; Margin = (New-Thickness 0 10 0 2) }
    $state.ByHandTitle.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
    $state.ByHandPanel = New-Object System.Windows.Controls.StackPanel
    [void]$root.Children.Add($state.ByHandTitle); [void]$root.Children.Add($state.ByHandPanel)
    foreach ($n in @($Plan.NotMatched)) { [void](Add-ByHandRow $state $n) }
    Update-ByHandTitle $state
    if (@($Plan.Organisation).Count) {
        $who = $(if ($Plan.ManagedBy) { $Plan.ManagedBy } else { 'the organisation' })
        $org = New-MutedText ("Put there by ${who}, not ticked: " + (@($Plan.Organisation | ForEach-Object { '{0}{1}' -f $_.name, $(if (Get-Opt $_ 'was' '') { ' ' + $_.was } else { '' }) }) -join ', '))
        $org.Margin = New-Thickness 0 10 0 0
        [void]$root.Children.Add($org)
    }
    if (@($Plan.NotMoved).Count) {
        $nm = New-MutedText ('Not moved (runtimes, drivers, maker''s tools): {0}' -f @($Plan.NotMoved).Count)
        $nm.ToolTip = (@($Plan.NotMoved | ForEach-Object { '{0} ({1})' -f $_.name, (Get-Opt $_ 'why' '') }) -join "`r`n")
        $nm.Margin = New-Thickness 0 6 0 0
        [void]$root.Children.Add($nm)
    }
    return $state
}

function Get-HandoffPanelPackages {
    # the ticked programs of the list, as the engine installs them
    param($State)
    return @($State.Rows | Where-Object { (Test-Ticked $_.Box) -and $_.Box.IsEnabled } | ForEach-Object { ConvertTo-HandoffPackage $_.Pkg })
}

function Get-HandoffPanelByHand { param($State) return @($State.ByHand | ForEach-Object { $_.Name }) }

function Invoke-HandoffSearch {
    # The online search for the "install by hand" names. A name found with exactly its own name becomes an unticked row
    # ("found online"); the rest stay "install by hand". $Search: a stand-in for Search-PackageOnline (tests). Returns how many were found.
    param($State, [string]$Pinget, [string]$Winget, [hashtable]$Env = @{}, [scriptblock]$Search = $null, [scriptblock]$Online = $null)
    $todo = @($State.ByHand)
    if ($todo.Count -eq 0) { return 0 }
    $State.Status.Visibility = 'Visible'
    if (-not $Pinget -and -not $Winget -and -not $Search) { $State.Status.Text = 'Online search not possible: neither Pinget nor winget is here.'; return 0 }
    $ok = $(if ($Online) { & $Online } else { (Test-InternetHosts 8).Ok })
    if (-not $ok) { $State.Status.Text = 'No network yet, so the programs below were not searched online.'; return 0 }
    $State.Status.Text = 'Searching online for {0} programs...' -f $todo.Count
    try { $State.Window.Dispatcher.Invoke([action]{ }, [System.Windows.Threading.DispatcherPriority]::Render) } catch { }
    $found = 0
    foreach ($bh in $todo) {
        $hits = $(if ($Search) { & $Search $bh.Name } else { Search-PackageOnline $bh.Name $Pinget $Winget 30 $Env })
        $hit = Find-OnlineMatch $bh.Name @($hits)
        if (-not $hit) { continue }
        $p = [pscustomobject]@{ manager = 'winget'; id = [string]$hit.Id; name = $bh.Name; key = ('at-winget-' + ([string]$hit.Id -replace '[^A-Za-z0-9._-]', '_')); was = [string](Get-Opt $bh.Item 'was' '')
            user = (Get-Opt $bh.Item 'user' $null); match = 'online'; ticked = $false; interactive = $false; from_handoff = $true; found_online = $true; problem = '' }
        Remove-ByHand $State $bh
        [void](Add-HandoffRow $State $p)
        $found++
    }
    $State.Searched = $true
    $left = $State.ByHand.Count
    $State.Status.Text = $(if ($found) { "Found online: $found (not ticked: check them). " } else { 'The online search found none of them. ' }) + $(if ($left) { "$left still to install by hand." } else { '' })
    & $State.OnChange $null $null
    return $found
}
