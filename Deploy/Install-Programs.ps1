<#
  Install-Programs.ps1 - the runner: W11PPI's software stage on its own, for any Windows (an organisation's own image).
  Started by "Install these programs.cmd" in an App Transfer hand-off folder on the stick, with that folder:
      powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File \w11ppi\runner\Install-Programs.ps1 -Handoff <folder>
  It asks for administrator rights, shows the programs with tick boxes (searching online first for those App Transfer found no
  package for), installs the ticked ones with the same code as the deploy (Engine\Software.ps1: pinget, run from the runner folder
  and never installed on the PC; a Chocolatey program goes through its pinget id when the PC has no Chocolatey; the same time limits, one log per package; silent installers first, the ones that need clicks last), shows the result and writes
  "used on" into the list on the stick. It never installs Chocolatey. Nothing of it stays on the PC except its folder in the
  temp folder (the log and the per-package logs).

  "Move in from <PC>" (user data transfer slice 1): when the hand-off folder holds the users' files too (<PC>-<date>.data.json,
  docs\app-transfer-handoff.md section 9), the window also asks which user on this PC gets which old user's files (a dropdown per old
  user), and after the programs the files follow: for the user who is signed in now they go straight into place; for the others
  they go to the waiting folder and are moved at that user's next sign-in (Move-In.ps1, task W11PPI-MoveIn), with the checklist page.
  The old PC's own folders (data\@pc\) go straight to their places. "Move in from <PC>.cmd" starts it, as "Install these
  programs.cmd" does for a folder with programs only.

  The runner folder (\w11ppi\runner\, made by Tools\Copy-Runner.ps1) mirrors the Deploy folder: this file, Common.ps1,
  AppTransfer-Lib.ps1, DataTransfer-Lib.ps1, Move-In.ps1, Engine\Core.ps1, Engine\Software.ps1, Wizard\Ui.ps1, Wizard\Theme.ps1,
  Wizard\Theme.xaml, Wizard\AppTransfer.ps1, Wizard\Runner.xaml, Assets\w11ppi-engine.ico and Pinget\pinget.exe.

  -DryRun    shows the window, then only logs what it would install; writes nothing to the stick.
  -SelfTest  no window, no administrator rights, a dry run with the ticks as the list has them; prints the result.
  Dot-sourced (. .\Install-Programs.ps1) it only defines its functions (the tests use that).
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [string]$Handoff = '',     # the hand-off folder, or its list file
    [switch]$DryRun,
    [switch]$SelfTest,
    [string]$WorkDir = '',     # default: a new folder W11PPI-runner-<time> in the temp folder
    [ValidateSet('auto', 'light', 'dark')][string]$Theme = 'auto',
    [string]$SnapshotDir = ''  # render the list window to a PNG in this folder and exit (no search, nothing installed)
)
$ErrorActionPreference = 'Stop'
$DeployRoot = $PSScriptRoot
. (Join-Path $DeployRoot 'Common.ps1')
. (Join-Path $DeployRoot 'AppTransfer-Lib.ps1')
. (Join-Path $DeployRoot 'Engine\Core.ps1')
. (Join-Path $DeployRoot 'Engine\Software.ps1')
. (Join-Path $DeployRoot 'DataTransfer-Lib.ps1')
$script:Failures = New-Object System.Collections.ArrayList
$script:RebootRequested = $false

function Resolve-RunnerHandoff {
    # the list file: the path as given, or the one *.json in the folder that is not the winget import file. $null when there is none.
    param([string]$Path)
    if (-not $Path) { return $null }
    $Path = $Path.TrimEnd('.').TrimEnd('\')
    if (Test-Path -LiteralPath $Path -PathType Leaf) { return (Resolve-Path -LiteralPath $Path).Path }
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $null }
    $f = @(Get-ChildItem -LiteralPath $Path -Filter '*.json' -File -ErrorAction SilentlyContinue | Where-Object { Test-AppTransferListName $_.Name } | Sort-Object Name)
    if ($f.Count -eq 0) { return $null }
    return $f[0].FullName
}

if (-not (Get-Command Write-MissingDriverReport -ErrorAction SilentlyContinue)) {
    function Write-MissingDriverReport { Write-Log 'no working network: connect the PC to the internet and start the runner again' 'WARN' }
}

function Invoke-RunnerInstall {
    # The software stage for the chosen programs: the engine sees a config with one category, app_transfer. Returns one result per
    # package (Add-PackageResult in Engine\Software.ps1).
    param([object[]]$Packages, $Plan, [string[]]$ByHand = @())
    $Config = [pscustomobject]@{
        settings = [pscustomobject]@{ prefer_saved_installers = $false; choco_backup = $false }
        software = [pscustomobject]@{ app_transfer = @($Packages) }
        app_transfer = (New-AppTransferInfo $Plan $ByHand)
    }
    $NoChocolateyBootstrap = $true   # the runner never installs Chocolatey on someone else's Windows
    $ChocoBackup = $false
    Install-Software
    return @($script:PackageResults)
}

function Get-RunnerResultText {
    # the result as lines: "installed  Name", "FAILED  Name: why", then what is left to install by hand
    param([object[]]$Results, [string[]]$ByHand = @())
    $l = New-Object System.Collections.ArrayList
    foreach ($r in $Results) {
        $s = $(switch ($r.Status) { 'installed' { 'installed' } 'failed' { 'FAILED' } default { $r.Status } })
        [void]$l.Add(('{0,-10} {1}{2}{3}' -f $s, $r.Name, $(if ($r.NeedsYou) { ' (needed you)' } else { '' }), $(if ($r.Detail -and $r.Status -ne 'installed') { ': ' + $r.Detail } else { '' })))
    }
    foreach ($n in $ByHand) { [void]$l.Add(('{0,-10} {1}' -f 'by hand', $n)) }
    return @($l)
}

function Get-RunnerLocalUsers {
    # the people's accounts on this PC (enabled local accounts, without Windows' own and W11PPI's deploy account)
    try { return @(Get-LocalUser -ErrorAction Stop | Where-Object { $_.Enabled -and $_.SID.Value -notmatch '-(500|501|503|504)$' -and $_.Name -ne 'deploy-tmp' } | ForEach-Object { [string]$_.Name } | Sort-Object) }
    catch { return @() }
}

function Get-RunnerSignedInUser {
    # the user signed in at the screen (the runner itself may run as another administrator): its account name, or ''
    try { $n = [string](Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).UserName; if ($n) { return ($n -split '\\')[-1] } } catch { }
    return $env:USERNAME
}

function Get-RunnerDataMap {
    # Which user on this PC gets which old user's files, as the dropdowns start: an account of the same name, else the
    # old main user's files to the user who is signed in; else nobody ('' = not moved). Returns From, To, Main, Bytes, Items.
    param($List, [string[]]$LocalUsers, [string]$SignedIn)
    $out = @()
    foreach ($u in @(Get-Opt $List 'users' @() | Where-Object { $_ })) {
        $t = @($u.items | Where-Object { $_.ticked })
        if (-not $t.Count) { continue }
        $bytes = [int64]0; foreach ($i in $t) { $bytes += [int64]$i.bytes }
        $to = @($LocalUsers | Where-Object { $_ -eq [string]$u.name })[0]
        if (-not $to -and (Get-Opt $u 'main' $false) -and $SignedIn -and ($LocalUsers -contains $SignedIn)) { $to = $SignedIn }
        $out += [pscustomobject]@{ From = [string]$u.name; To = [string]$to; Main = [bool](Get-Opt $u 'main' $false); Bytes = $bytes; Items = $t.Count }
    }
    return $out
}

function Invoke-RunnerData {
    # The files after the programs: each mapped old user's copy goes to the new user's waiting folder; for the user signed in
    # now it is moved into place at once (and the checklist opened), for the others at their next sign-in (Move-In.ps1 and the task
    # W11PPI-MoveIn). The old PC's own folders go straight to their places. -DryRun only says what it would do. Returns lines.
    param($List, [string]$ListPath, [object[]]$Map, [string]$SignedIn, [string]$WorkDir, $Handoff = $null, [switch]$DryRun)
    $l = New-Object System.Collections.ArrayList
    $folder = Split-Path $ListPath
    $pc = [string]$List.from_pc
    $needTask = $false
    $pcProblems = @()
    if (-not $DryRun) {
        if (-not $env:W11PPI_DT_WAITING) {
            try { [void](Protect-DataFolder) } catch { return @("failed   no files were copied: $($_.Exception.Message)") }
        }
        # the PC's own folders first: what goes wrong with them is on every user's checklist too
        $got = Copy-DtPcItems $List $folder $WorkDir
        foreach ($x in $got.Lines) { [void]$l.Add('this PC  ' + $x) }
        foreach ($x in $got.Problems) { [void]$l.Add('failed   ' + $x) }
        $pcProblems = $got.Problems
    }
    foreach ($m in @($Map | Where-Object { $_.To })) {
        $now = ($m.To -eq $SignedIn)
        if ($DryRun) { [void]$l.Add(('files    {0} -> {1}: {2}, {3}' -f $m.From, $m.To, (Format-DtSize $m.Bytes), $(if ($now) { 'into place now' } else { 'at their next sign-in' }))); continue }
        $sid = Get-DtUserSid $m.To
        if (-not $sid) { [void]$l.Add(('failed   files {0} -> {1}: there is no account {1} on this PC' -f $m.From, $m.To)); continue }
        $w = Copy-DtToWaiting $List $folder $m.From $m.To $sid '' $Handoff (Join-Path $WorkDir 'robocopy.log') -PcProblems $pcProblems
        foreach ($p in $w.Problems) { [void]$l.Add(('failed   {0}: {1}' -f $m.From, $p)) }
        if (-not $w.Plan) { continue }
        $targets = $(if ($now) { Get-DtTargetsForSid $sid } else { $null })
        if ($targets) {
            $r = Invoke-DtMoveIn $w.Folder $targets ("Registry::HKEY_USERS\$sid\Software\Microsoft\Windows NT\CurrentVersion\Fonts") $m.To
            [void]$l.Add(('moved    {0} -> {1}: {2} into place{3}' -f $m.From, $m.To, (Format-DtCount $r.Done.Count 'folder'), $(if ($r.Renamed) { ", $($r.Renamed) renamed ""(from $pc)""" } else { '' })))
            foreach ($f in $r.Failed) { [void]$l.Add(('failed   ' + $f)) }
            try { Copy-Item -LiteralPath $r.Checklist -Destination $WorkDir -Force } catch { }
            if (-not $script:RunnerChecklist) { $script:RunnerChecklist = $r.Checklist }
        } else {
            $needTask = $true
            [void]$l.Add(('waiting  {0} -> {1}: {2}, moved in at {1}''s next sign-in' -f $m.From, $m.To, (Format-DtSize $m.Bytes)))
        }
    }
    if ($DryRun) {
        foreach ($i in @((Get-Opt $List 'pc' $null).items | Where-Object { $_ -and $_.ticked })) { [void]$l.Add(('files    this PC: {0} -> {1}' -f $i.label, $i.target)) }
        return @($l)
    }
    if ($needTask) {
        try { [void](Register-DtMoveInTask $DeployRoot) } catch { [void]$l.Add(('failed   the sign-in step (task W11PPI-MoveIn) could not be set up: ' + $_.Exception.Message)) }
    }
    return @($l)
}

function Show-RunnerError {
    param([string]$Text)
    if ($SelfTest -or -not [Environment]::UserInteractive) { Write-Host "RUNNER ERROR: $Text"; return }
    try { Add-Type -AssemblyName PresentationFramework; [void][System.Windows.MessageBox]::Show($Text, 'W11PPI') } catch { Write-Host $Text }
}

if ($MyInvocation.InvocationName -eq '.') { return }

# ------------------------------------------------------------------ administrator rights
if (-not $DryRun -and -not $SelfTest -and -not $SnapshotDir) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', ('"{0}"' -f $PSCommandPath), '-Handoff', ('"{0}"' -f $Handoff.TrimEnd('\')), '-Theme', $Theme)
        if ($WorkDir) { $a += @('-WorkDir', ('"{0}"' -f $WorkDir)) }
        Write-Host 'Asking for administrator rights...'
        try { Start-Process -FilePath 'powershell.exe' -ArgumentList $a -Verb RunAs; exit 0 }
        catch { Show-RunnerError 'The programs can only be installed with administrator rights. Start "Install these programs" again and answer Yes.'; exit 1 }
    }
}

# ------------------------------------------------------------------ the list
$hPath = Resolve-RunnerHandoff $Handoff
if (-not $hPath) { Show-RunnerError "No App Transfer list was found in '$Handoff'."; exit 1 }
if (-not $WorkDir) { $WorkDir = Join-Path ([IO.Path]::GetTempPath()) ('W11PPI-runner-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$LogPath = Join-Path $WorkDir 'runner.log'
$h = Read-AppTransferHandoff $hPath
if (-not $h.Ok) { Show-RunnerError "$($h.FolderName): $($h.Problem)"; exit 1 }
$plan = Get-AppTransferPlan $h $null      # the runner has no catalogue: every program in the list is one of its own rows
Write-Log ("runner: list {0} from {1}: {2} programs, {3} ticked, {4} without a package{5}" -f $hPath, $plan.FromPc, @($plan.Extra).Count, (Get-AppTransferTickedCount $plan), @($plan.NotMatched).Count, $(if ($DryRun -or $SelfTest) { ' (dry run)' } else { '' }))
foreach ($s in $plan.Skipped) { Write-Log "not used: $s" 'WARN' }
$pinget = Find-Pinget $DeployRoot
$winget = $(try { (Get-Command winget.exe -ErrorAction Stop).Source } catch { $null })
# the users' files beside the list (user data transfer). W11PPI_RUNNER_USERS (;-separated) and W11PPI_RUNNER_SIGNEDIN stand
# in for this PC's accounts and the user at the screen (the checks).
$dataList = $null
if ($plan.DataList) {
    if ($plan.DataList.Problem) { Write-Log ('files not used: ' + $plan.DataList.Problem) 'WARN' } else { $dataList = $plan.DataList.Data }
}
$localUsers = $(if ($env:W11PPI_RUNNER_USERS) { @($env:W11PPI_RUNNER_USERS -split ';' | Where-Object { $_ }) } else { @(Get-RunnerLocalUsers) })
$signedIn = $(if ($env:W11PPI_RUNNER_SIGNEDIN) { $env:W11PPI_RUNNER_SIGNEDIN } else { Get-RunnerSignedInUser })
$dataMap = $(if ($dataList) { @(Get-RunnerDataMap $dataList $localUsers $signedIn) } else { @() })
if ($dataList) { Write-Log ("runner: files from {0} for {1}: {2}" -f $plan.FromPc, (Format-DtCount @($dataMap).Count 'old user'), ((@($dataMap | ForEach-Object { '{0} -> {1}' -f $_.From, $(if ($_.To) { $_.To } else { '(not moved)' }) })) -join ', ')) }
$handoffData = $h.Data
$script:RunnerChecklist = ''

if ($SelfTest) {
    $DryRun = $true
    $packages = @($plan.Extra | Where-Object { $_.ticked -and -not $_.problem } | ForEach-Object { ConvertTo-HandoffPackage $_ })
    $byHand = @($plan.NotMatched | ForEach-Object { [string]$_.name })
    $results = @(Invoke-RunnerInstall $packages $plan $byHand)
    foreach ($line in (Get-RunnerResultText $results $byHand)) { Write-Host "RUNNER $line" }
    if ($dataList) { foreach ($line in (Invoke-RunnerData $dataList $plan.DataList.Path $dataMap $signedIn $WorkDir $handoffData -DryRun)) { Write-Host "RUNNER $line" } }
    Write-Host "RUNNER log $LogPath"
    Write-Host 'RUNNER OK'
    exit 0
}

# ------------------------------------------------------------------ the window: what to install
$WizardDir = Join-Path $DeployRoot 'Wizard'
foreach ($f in 'Ui', 'Theme', 'AppTransfer') { . (Join-Path $WizardDir "$f.ps1") }
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { Show-RunnerError 'Start the runner with powershell.exe -STA (Install these programs.cmd does).'; exit 1 }
$themeName = $(if ($Theme -eq 'auto') { Get-SystemTheme } else { $Theme })

function New-RunnerWindow {
    $w = Read-Xaml (Join-Path $WizardDir 'Runner.xaml')
    $script:ThemeDict = Read-Xaml (Join-Path $WizardDir 'Theme.xaml')
    [void]$w.Resources.MergedDictionaries.Add($script:ThemeDict)
    $script:Window = $w
    Register-Controls $w 'imgLogo', 'lblTitle', 'lblSub', 'body', 'btnTheme', 'btnClose', 'btnInstall', 'lblInfo'
    Set-Theme $themeName
    $w.Add_SourceInitialized({ Set-TitleBarTheme ($script:ThemeName -eq 'dark') })
    $Ctl.btnTheme.Add_Click({ Set-Theme $(if ($script:ThemeName -eq 'dark') { 'light' } else { 'dark' }); $script:themeName = $script:ThemeName })
    try {
        $dec = [System.Windows.Media.Imaging.BitmapDecoder]::Create([Uri](Join-Path $DeployRoot 'Assets\w11ppi-engine.ico'), 'None', 'OnLoad')
        $big = @($dec.Frames | Sort-Object PixelWidth -Descending)[0]
        $w.Icon = $big; $Ctl.imgLogo.Source = $big
    } catch { }
    return $w
}

$script:Go = $false
$win = New-RunnerWindow
$Ctl.lblTitle.Text = $(if ($dataList) { "Move in from $($plan.FromPc)" } else { "Install the programs from $($plan.FromPc)" })
$Ctl.lblSub.Text = 'The ticked programs are installed on this PC. Programs that need you are run last.' + $(if ($dataList) { ' Then the files follow, to the users picked below.' } else { '' }) + $(if ($DryRun) { ' Dry run: nothing is installed.' } else { '' })
$script:DataCombos = @()
$updateInfo = {
    $n = @($script:RunnerState.Rows | Where-Object { (Test-Ticked $_.Box) -and $_.Box.IsEnabled }).Count
    $f = @($script:DataCombos | Where-Object { $_.Combo.SelectedIndex -ge 0 -and $_.Combo.SelectedIndex -lt $localUsers.Count }).Count
    $Ctl.lblInfo.Text = "$n programs ticked" + $(if ($dataList) { ", files for $(Format-DtCount $f 'user')" } else { '' })
    $Ctl.btnInstall.IsEnabled = ($n -gt 0 -or $f -gt 0)
}
$script:RunnerState = New-HandoffPanel $plan $win { param($s, $e) & $updateInfo }
[void]$Ctl.body.Children.Add($script:RunnerState.Panel)
if ($dataList) {
    # which user on this PC gets which old user's files
    $Ctl.btnInstall.Content = 'Move in'
    $hd = New-Object System.Windows.Controls.TextBlock -Property @{ Text = "Files from $($plan.FromPc)"; Margin = (New-Thickness 0 16 0 2) }
    $hd.SetResourceReference([System.Windows.FrameworkElement]::StyleProperty, 'H')   # an H heading with its icon (Theme.xaml, Ui.ps1)
    [void]$Ctl.body.Children.Add($hd)
    [void]$Ctl.body.Children.Add((New-MutedText ("Pick who on this PC gets each old user's files. $signedIn (signed in now) gets them at once; the others when they next sign in. A name that is taken gets "" (from $($plan.FromPc))"". Make a missing account first, then start this again.") 12))
    foreach ($m in $dataMap) {
        $g = New-Object System.Windows.Controls.DockPanel -Property @{ Margin = (New-Thickness 0 4 0 0) }
        $cb = New-Object System.Windows.Controls.ComboBox -Property @{ Width = 200; Margin = (New-Thickness 8 0 0 0) }
        foreach ($lu in $localUsers) { [void]$cb.Items.Add($lu + $(if ($lu -eq $signedIn) { ' (signed in now)' } else { '' })) }
        [void]$cb.Items.Add('(not moved)')
        $cb.SelectedIndex = $(if ($m.To) { [array]::IndexOf(@($localUsers), $m.To) } else { $localUsers.Count })
        $cb.Add_SelectionChanged({ & $updateInfo })
        [System.Windows.Controls.DockPanel]::SetDock($cb, 'Right')
        [void]$g.Children.Add($cb)
        $t = New-Object System.Windows.Controls.TextBlock -Property @{ Text = ('{0}{1}: {2} in {3}' -f $m.From, $(if ($m.Main) { ' (main user)' } else { '' }), (Format-DtSize $m.Bytes), (Format-DtCount $m.Items 'folder')); VerticalAlignment = 'Center' }
        $t.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
        [void]$g.Children.Add($t)
        [void]$Ctl.body.Children.Add($g)
        $script:DataCombos += [pscustomobject]@{ Map = $m; Combo = $cb }
    }
}
& $updateInfo
if ($SnapshotDir) { Save-PageSnapshots $win $SnapshotDir @('runner') { param($k) } 820 640; exit 0 }
$Ctl.btnInstall.Add_Click({ $script:Go = $true; $win.Close() })
$Ctl.btnClose.Add_Click({ $win.Close() })
$win.Add_ContentRendered({ [void](Invoke-HandoffSearch $script:RunnerState $pinget $winget (Get-PingetEnv)) })
[void]$win.ShowDialog()
if (-not $script:Go) {
    Write-Log 'closed without installing anything'
    Remove-Item -LiteralPath (Join-Path $WorkDir 'pinget') -Recurse -Force -ErrorAction SilentlyContinue
    exit 0
}

# ------------------------------------------------------------------ install
$packages = @(Get-HandoffPanelPackages $script:RunnerState)
$byHand = @(Get-HandoffPanelByHand $script:RunnerState)
Write-Host ''
Write-Host ("Installing {0} programs. Keep this window open; the result is shown at the end." -f $packages.Count) -ForegroundColor Cyan
$results = @(if ($packages.Count) { Invoke-RunnerInstall $packages $plan $byHand })   # files only: no network wait for no programs
$dataLines = @()
if ($dataList) {
    foreach ($c in $script:DataCombos) { $c.Map.To = $(if ($c.Combo.SelectedIndex -ge 0 -and $c.Combo.SelectedIndex -lt $localUsers.Count) { [string]$localUsers[$c.Combo.SelectedIndex] } else { '' }) }
    Write-Host 'Moving the files in...' -ForegroundColor Cyan
    $dataLines = @(Invoke-RunnerData $dataList $plan.DataList.Path $dataMap $signedIn $WorkDir $handoffData -DryRun:$DryRun)
    foreach ($dl in $dataLines) { Write-Log ('files: ' + $dl) $(if ($dl -like 'failed *') { 'ERROR' } else { 'INFO' }) }
    if ($script:RunnerChecklist) { try { Start-Process -FilePath $script:RunnerChecklist } catch { } }
}
if (-not $DryRun) {
    try { [void](Add-AppTransferUse $hPath $env:COMPUTERNAME 'runner'); Write-Log "list $hPath marked as used on $env:COMPUTERNAME" }
    catch { Write-Log "could not write ""used on"" into the list on the stick: $($_.Exception.Message)" 'WARN' }
} else { Write-Log "DRYRUN would write ""used on $env:COMPUTERNAME"" into $hPath" }
Remove-Item -LiteralPath (Join-Path $WorkDir 'pinget') -Recurse -Force -ErrorAction SilentlyContinue   # Pinget's source cache
Remove-Item Env:\PINGET_APPROOT -ErrorAction SilentlyContinue

# ------------------------------------------------------------------ the window: the result
$ok = @($results | Where-Object { $_.Status -eq 'installed' }).Count
$bad = @($results | Where-Object { $_.Status -ne 'installed' }).Count
$rw = New-RunnerWindow
$Ctl.lblTitle.Text = $(if ($DryRun) { "Dry run: $($results.Count) programs would be installed" } elseif ($bad) { "Done: $ok installed, $bad not installed" } else { "Done: $ok installed" })
$Ctl.lblSub.Text = $(if ($script:RebootRequested) { 'Restart the PC to finish: an installer asked for it. ' } else { '' }) + "Log: $LogPath"
$Ctl.btnInstall.Visibility = 'Collapsed'
$Ctl.lblInfo.Text = ''
foreach ($r in $results) {
    $g = New-Object System.Windows.Controls.DockPanel -Property @{ Margin = (New-Thickness 0 2 0 2) }
    $st = New-Object System.Windows.Controls.TextBlock -Property @{ Text = $(switch ($r.Status) { 'installed' { 'installed' } 'failed' { 'not installed' } default { $r.Status } }); MinWidth = 100; FontWeight = 'Bold' }   # Calibri has no SemiBold
    if ($r.Status -ne 'installed') { $st.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'DangerBrush') }
    [System.Windows.Controls.DockPanel]::SetDock($st, 'Left')
    [void]$g.Children.Add($st)
    $nm = New-Object System.Windows.Controls.TextBlock -Property @{ Text = ($r.Name + $(if ($r.NeedsYou) { ' (needed you)' } else { '' })); TextWrapping = 'Wrap' }
    $nm.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
    if ($r.Status -eq 'installed') { $st.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush') }
    if ($r.Detail -and $r.Status -ne 'installed') { $nm.ToolTip = $r.Detail; $nm.Text += ': ' + $r.Detail }
    [void]$g.Children.Add($nm)
    [void]$Ctl.body.Children.Add($g)
}
if ($byHand.Count) {
    $bt = New-Object System.Windows.Controls.TextBlock -Property @{ Text = "Install by hand ($($byHand.Count))"; Margin = (New-Thickness 0 14 0 2) }
    $bt.SetResourceReference([System.Windows.FrameworkElement]::StyleProperty, 'H')
    [void]$Ctl.body.Children.Add($bt)
    foreach ($n in $byHand) { [void]$Ctl.body.Children.Add((New-MutedText $n 13)) }
}
if ($dataLines.Count) {
    $ft = New-Object System.Windows.Controls.TextBlock -Property @{ Text = "Files from $($plan.FromPc)"; Margin = (New-Thickness 0 14 0 2) }
    $ft.SetResourceReference([System.Windows.FrameworkElement]::StyleProperty, 'H')
    [void]$Ctl.body.Children.Add($ft)
    foreach ($n in $dataLines) { [void]$Ctl.body.Children.Add((New-MutedText $n 13)) }
}
$Ctl.btnClose.Add_Click({ $rw.Close() })
[void]$rw.ShowDialog()
exit 0
