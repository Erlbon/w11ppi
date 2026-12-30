<#
  Start-Wizard.ps1 - the deploy window (WPF), in front of Start-Deploy.ps1.
  Steps: Users, Settings, Desktop, Software, Drivers, Review.

  Layout lives in Wizard\*.xaml (shell + one file per page); behaviour in Wizard\*.ps1 (one file per page,
  each with Initialize-*Page, Test-*Page, Get-*Summary and Set-*Config). This file only wires them together.

  It reads config.json, lets you change it, writes work\config.chosen.json (never any password), then runs the
  deploy engine in this same process, handing it the passwords from memory.

  -DryRun    the engine only logs what it would do.
  -SelfTest  builds the window without showing it, drives all pages, runs a dry-run deploy. No window, no changes.
  Needs a single-threaded apartment: start it with powershell.exe -STA.
  Keep this file ASCII only (Windows PowerShell 5.1 reads BOM-less files as ANSI).
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',   # default config.json next to this script ($PSScriptRoot is empty in param defaults under -File)
    [string]$Machine    = '',   # a machine preset from Profiles\Machines (e.g. example): its values are laid over the config as the starting values
    [string]$WorkDir    = '',   # default work\ next to this script
    [switch]$DryRun,
    [switch]$SelfTest,
    [switch]$NoDefault,         # do not start the script in Presets\default by itself, open the wizard
    [string]$SnapshotDir = '',  # render every page to a PNG in this folder and exit (for checking the layout)
    [ValidateSet('auto', 'light', 'dark')][string]$Theme = 'auto'   # auto = follow the Windows app theme
)
$ErrorActionPreference = 'Stop'
$DeployRoot = $PSScriptRoot   # page modules are dot-sourced, so their own $PSScriptRoot is the Wizard folder
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.json' }
if (-not $WorkDir)    { $WorkDir    = Join-Path $PSScriptRoot 'work' }
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'Start the wizard with powershell.exe -STA.' }

# The deploy changes the machine, so it needs administrator rights. Setup's first-logon command already has them; a window opened
# by hand does not. Say so now (and offer the UAC prompt) instead of failing after the last page.
if (-not $DryRun -and -not $SelfTest -and -not $SnapshotDir) {
    $isAdminNow = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdminNow) {
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', ('"{0}"' -f $PSCommandPath))
        if ($PSBoundParameters.ContainsKey('ConfigPath')) { $argList += @('-ConfigPath', ('"{0}"' -f $ConfigPath)) }
        if ($PSBoundParameters.ContainsKey('WorkDir'))    { $argList += @('-WorkDir', ('"{0}"' -f $WorkDir)) }
        if ($Machine)                                     { $argList += @('-Machine', ('"{0}"' -f $Machine)) }
        if ($PSBoundParameters.ContainsKey('Theme'))      { $argList += @('-Theme', $Theme) }
        Write-Host 'Not running as administrator: opening the wizard again with administrator rights (answer the prompt)...' -ForegroundColor Yellow
        try { Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs; exit 0 }
        catch { Write-Host 'Could not get administrator rights. Open PowerShell with "Run as administrator" and start the wizard from there.' -ForegroundColor Red; exit 1 }
    }
}

. (Join-Path $PSScriptRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'Hardening-Lib.ps1')
. (Join-Path $PSScriptRoot 'Firewall-Lib.ps1')
. (Join-Path $PSScriptRoot 'AppTransfer-Lib.ps1')   # App Transfer hand-offs on the stick (read on the Software page)
$WizardDir = Join-Path $PSScriptRoot 'Wizard'
foreach ($f in 'Ui', 'Theme', 'AppTransfer', 'Users', 'Settings', 'Hardening', 'Desktop', 'Software', 'Drivers', 'Export') { . (Join-Path $WizardDir "$f.ps1") }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

$Config = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($Machine) {
    try { $mp = Get-MachinePreset $Machine $PSScriptRoot; if ($mp.PSObject.Properties['config']) { [void](Merge-ConfigOverlay $Config $mp.config) } }
    catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
}
Import-Catalog $Config $PSScriptRoot   # Packs\*.json (the software) and Profiles\*.json, see Common.ps1
# Before any ordinary user exists: only administrators may change C:\Deploy (its scripts run as administrator and as SYSTEM).
if (-not $DryRun -and -not $SelfTest -and -not $SnapshotDir -and (Get-DeployFolderToProtect $DeployRoot)) {
    try { Protect-DeployFolder (Get-DeployFolderToProtect $DeployRoot) }
    catch { Write-Host "WARNING: could not lock the Deploy folder: $($_.Exception.Message)" -ForegroundColor Yellow }
}
# From the first second the wizard is open, the deploy account (password printed in autounattend.xml) must not be usable remotely.
if (-not $DryRun -and -not $SelfTest -and -not $SnapshotDir -and $Config.temp_account -and (Get-Opt $Config.settings 'lock_temp_account' $true)) {
    try { if (Protect-TempAccount ([string]$Config.temp_account) $WorkDir) { Write-Host "Deploy account $($Config.temp_account): remote logon denied, expires in 3 days." } }
    catch { Write-Host "WARNING: could not lock down the deploy account $($Config.temp_account): $($_.Exception.Message)" -ForegroundColor Yellow }
}
if (-not $DryRun -and -not $SelfTest -and -not $SnapshotDir) {
    try { [void](Set-InstallWallpaper ([string]$Config.temp_account) $PSScriptRoot) } catch { Write-Host "WARNING: could not set the install wallpaper: $($_.Exception.Message)" -ForegroundColor Yellow }
}
# On a computer that has been deployed already the engine would run nothing (every stage is marked done): ask first. Yes = every stage
# again, through the wizard (a saved script in Presets\default is skipped then); No = leave, nothing changed.
$RedoStages = @()
if (-not $DryRun -and -not $SelfTest -and -not $SnapshotDir) {
    $already = Resolve-AlreadyDeployed $WorkDir { param($t) [System.Windows.MessageBox]::Show($t, 'W11PPI', 'YesNo', 'Question') -eq 'Yes' }
    if ($already -eq 'cancel') { Write-Host 'Cancelled, nothing was changed.'; exit 1 }
    if ($already -eq 'redo') { $RedoStages = @('all'); $NoDefault = $true }
}
# A script in Presets\default is the saved answer to every question (exported from the last page): run it, with its summary and 30 s
# countdown. Cancelling it (any key) opens the wizard as usual; otherwise this process ends with the script's own exit code.
if (-not $NoDefault -and -not $DryRun -and -not $SelfTest -and -not $SnapshotDir) {
    $def = Get-DefaultRunScript $PSScriptRoot
    if ($def) {
        Write-Host "Found $($def.FullName): running it. It counts down first; any key cancels and opens the wizard instead."
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $def.FullName
        if ($LASTEXITCODE -ne 3) { exit $LASTEXITCODE }
        Write-Host 'Cancelled: opening the wizard.'
    }
}
$MinPw  = Get-WizardMinPassword ([Math]::Max(1, (Get-MinPasswordLength $Config.settings))) ([bool]($DryRun -and -not $SelfTest))   # shortest password the Users page accepts: 1 by default, never empty (none in a dry run)
$Steps  = @('Users', 'Settings', 'Hardening', 'Desktop', 'Software', 'Drivers', 'Review')
$script:Accepted = $false
$script:index = 0

# ------------------------------------------------------------------ window
$Window = Read-Xaml (Join-Path $WizardDir 'Wizard.xaml')
$ThemeDict = Read-Xaml (Join-Path $WizardDir 'Theme.xaml')   # brushes + control styles, see Theme.ps1 for the palettes
[void]$Window.Resources.MergedDictionaries.Add($ThemeDict)
Register-Controls $Window 'stepBar', 'pageHost', 'btnBack', 'btnNext', 'btnTheme', 'lblMode', 'imgLogo'
Set-Theme $(if ($Theme -eq 'auto') { Get-SystemTheme } else { $Theme })
$Window.Add_SourceInitialized({ Set-TitleBarTheme ($ThemeName -eq 'dark') })
try {
    $iconDec = [System.Windows.Media.Imaging.BitmapDecoder]::Create([Uri](Join-Path $PSScriptRoot 'Assets\w11ppi-wizard.ico'), 'None', 'OnLoad')
    $bigFrame = @($iconDec.Frames | Sort-Object PixelWidth -Descending)[0]   # the largest size in the file; WPF scales it down for the title bar
    $Window.Icon = $bigFrame
    $Ctl.imgLogo.Source = $bigFrame   # and the picture in the header band, like the 2/2 logo in the engine's progress window
} catch { }   # the 1/2 logo (the wizard is step 1, the engine step 2); a missing icon file only means the default icon
$Window.Title = 'W11 Pre-installer: choose the setup' +$(if ($DryRun -or $SelfTest) { ' (dry run)' } else { '' })
$Ctl.lblMode.Text = $(if ($DryRun -or $SelfTest) { 'Dry run: nothing will be changed.' } else { '' })

$Pages = @{}
foreach ($s in $Steps) {
    $Pages[$s] = Read-Xaml (Join-Path $WizardDir "Page-$s.xaml")
    $Pages[$s].Visibility = 'Collapsed'
    [void]$Ctl.pageHost.Children.Add($Pages[$s])
}

Initialize-UsersPage
Initialize-SettingsPage
Initialize-HardeningPage
Initialize-DesktopPage
Initialize-SoftwarePage      # also fills the profile dropdown on the Users page
Initialize-DriversPage
Register-Controls $Pages.Review 'reviewA', 'reviewB', 'lblReviewEnd'
Initialize-ExportPanel       # the "Export script" part of the last page

$StepViews = @()
$StepLabels = @{ Hardening = 'Tweaks' }   # what the step bar shows when it differs from the page's name (most of these items are comfort or reliability, some lower security)
for ($i = 0; $i -lt $Steps.Count; $i++) {
    $tb = New-Object System.Windows.Controls.TextBlock -Property @{ Text = ('{0}  {1}' -f ($i + 1), $(if ($StepLabels.ContainsKey($Steps[$i])) { $StepLabels[$Steps[$i]] } else { $Steps[$i] })); VerticalAlignment = 'Center' }
    $pill = New-Object System.Windows.Controls.Border -Property @{ Child = $tb; Padding = (New-Thickness 14 5 14 5); Margin = (New-Thickness 0 0 6 0); Tag = $i; Cursor = 'Hand' }
    $pill.CornerRadius = New-Object System.Windows.CornerRadius(14)
    $pill.Add_MouseLeftButtonUp({ param($sender, $e) if ([int]$sender.Tag -lt $script:index) { $script:index = [int]$sender.Tag; Show-Page } })
    [void]$Ctl.stepBar.Children.Add($pill)
    $StepViews += [pscustomobject]@{ Pill = $pill; Text = $tb }
}

# ------------------------------------------------------------- behaviour
function Show-Page {
    for ($k = 0; $k -lt $Steps.Count; $k++) {
        $Pages[$Steps[$k]].Visibility = $(if ($k -eq $script:index) { 'Visible' } else { 'Collapsed' })
        $v = $StepViews[$k]
        if ($k -eq $script:index) { $v.Pill.Background = $Window.FindResource('AccentSoftBrush'); $v.Text.Foreground = $Window.FindResource('AccentTextBrush'); $v.Text.FontWeight = 'SemiBold' }
        else { $v.Pill.Background = [System.Windows.Media.Brushes]::Transparent; $v.Text.Foreground = $(if ($k -lt $script:index) { $Window.FindResource('TextBrush') } else { $Window.FindResource('MutedBrush') }); $v.Text.FontWeight = 'Normal' }
    }
    $Ctl.btnBack.IsEnabled = ($script:index -gt 0)
    $last = ($script:index -eq $Steps.Count - 1)
    $Ctl.btnNext.Content = $(if ($last) { 'Start deploy' } else { 'Next' })
    if ($last) { Show-ReviewCards }
    if ($Steps[$script:index] -eq 'Software') { Invoke-AppTransferAutoSearch }   # once, the first time the page opens
}

$SummarySteps = @('Users', 'Settings', 'Hardening', 'Desktop', 'Software', 'Drivers')   # the steps that have a Get-*Summary, in order

function Get-SummaryEnd {
    if (Test-Ticked $Ctl.chkNoReboot) { return 'Start deploy runs the steps above. The machine never restarts by itself: when a restart is due, the log and the progress window say so. Restart it by hand when it suits you (the patch window will not restart it either).' }
    return 'Start deploy runs the steps above. The machine restarts when it is done (and in the middle, if a step needs it: the deploy then resumes by itself).'
}

function Get-Summary {
    # the plain-text form: for the log and the exported script (the Review page shows the same lines as cards)
    $lines = @()
    foreach ($name in $SummarySteps) { $lines += (& "Get-${name}Summary"); $lines += '' }
    $lines += Get-SummaryEnd
    return ($lines -join "`r`n")
}

$script:onReviewChange = { param($sender, $e) $script:index = [int]$sender.Tag; Show-Page }   # an event handler is no closure: the step travels in Tag

function New-ReviewRow {
    # one summary line as a row: "[x] t" a tick, "[ ] t" a dash and "(off)", "WARNING: t" a warning sign in the warning colour,
    # "key: value" the key muted; anything else as it is
    param([string]$Line)
    $t = $Line.Trim()
    $row = New-Object System.Windows.Controls.DockPanel -Property @{ Margin = (New-Thickness 0 3 0 3) }
    $text = New-Object System.Windows.Controls.TextBlock -Property @{ TextWrapping = 'Wrap'; VerticalAlignment = 'Top' }
    $text.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')   # not left to the implicit style: the first card rendered black text
    $icon = $null; $iconBrush = 'MutedBrush'
    if ($t -match '^\[x\] (.*)$') { $icon = 'check'; $iconBrush = 'AccentTextBrush'; $text.Text = $Matches[1] }
    elseif ($t -match '^\[ \] (.*)$') {
        $icon = 'dash'
        [void]$text.Inlines.Add((New-Object System.Windows.Documents.Run($Matches[1])))
        $off = New-Object System.Windows.Documents.Run('  (off)'); $off.SetResourceReference([System.Windows.Documents.TextElement]::ForegroundProperty, 'MutedBrush')
        [void]$text.Inlines.Add($off)
        $text.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'MutedBrush')
    }
    elseif ($t -match '^WARNING: (.*)$') { $icon = 'warn'; $iconBrush = 'WarnBrush'; $text.Text = $Matches[1].Substring(0, 1).ToUpper() + $Matches[1].Substring(1); $text.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'WarnBrush') }
    elseif ($t -match '^([^:]{1,90}): (.*)$') {
        $icon = 'dot'
        $k = New-Object System.Windows.Documents.Run(($Matches[1] + ':  ')); $k.SetResourceReference([System.Windows.Documents.TextElement]::ForegroundProperty, 'MutedBrush')
        [void]$text.Inlines.Add($k); [void]$text.Inlines.Add((New-Object System.Windows.Documents.Run($Matches[2])))
    }
    else { $icon = 'dot'; $text.Text = $t }
    $slot = New-Object System.Windows.Controls.Border -Property @{ Width = 24; VerticalAlignment = 'Top'; Margin = (New-Thickness 0 1 0 0) }
    if ($icon -eq 'dash') { $dash = New-Object System.Windows.Shapes.Rectangle -Property @{ Width = 9; Height = 2; HorizontalAlignment = 'Left'; Margin = (New-Thickness 3 7 0 0) }; $dash.SetResourceReference([System.Windows.Shapes.Shape]::FillProperty, 'MutedBrush'); $slot.Child = $dash }
    elseif ($icon -eq 'dot') { $dot = New-Object System.Windows.Shapes.Ellipse -Property @{ Width = 4; Height = 4; HorizontalAlignment = 'Left'; Margin = (New-Thickness 6 6 0 0) }; $dot.SetResourceReference([System.Windows.Shapes.Shape]::FillProperty, 'LineStrongBrush'); $slot.Child = $dot }
    else { $p = [W11ppiUi.Icons]::NewIcon($icon, 15, $iconBrush); $p.HorizontalAlignment = 'Left'; $p.VerticalAlignment = 'Top'; $slot.Child = $p }
    [System.Windows.Controls.DockPanel]::SetDock($slot, 'Left')
    [void]$row.Children.Add($slot); [void]$row.Children.Add($text)
    return $row
}

function Show-ReviewCards {
    # a card per part of the summary (a step, or a part of one: Remote Desktop is on the Settings step), its icon and heading,
    # a Change button back to the step, one row per line; two columns, each card on the shorter one
    $cols = @($Ctl.reviewA, $Ctl.reviewB)
    foreach ($c in $cols) { $c.Children.Clear() }
    $load = @(0, 0)
    foreach ($name in $SummarySteps) {
        $sections = New-Object System.Collections.ArrayList
        foreach ($line in @(& "Get-${name}Summary")) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            if ($line -notmatch '^\s') { [void]$sections.Add([pscustomobject]@{ Title = $line.Trim(); Lines = (New-Object System.Collections.ArrayList) }); continue }
            if ($sections.Count -eq 0) { [void]$sections.Add([pscustomobject]@{ Title = $name; Lines = (New-Object System.Collections.ArrayList) }) }
            [void]$sections[$sections.Count - 1].Lines.Add($line)
        }
        foreach ($sec in $sections) {
            $card = New-Object System.Windows.Controls.Border
            $card.Style = $Window.FindResource('Card')
            $stack = New-Object System.Windows.Controls.StackPanel
            $card.Child = $stack
            $head = New-Object System.Windows.Controls.DockPanel -Property @{ Margin = (New-Thickness 0 0 0 4) }
            $change = New-Object System.Windows.Controls.Button -Property @{ Content = 'Change'; Style = $Window.FindResource('SmallButton'); Tag = [array]::IndexOf($Steps, $name); VerticalAlignment = 'Top' }
            $change.ToolTip = 'Go back to the {0} step' -f $(if ($StepLabels.ContainsKey($name)) { $StepLabels[$name] } else { $name })
            $change.Add_Click($script:onReviewChange)
            [System.Windows.Controls.DockPanel]::SetDock($change, 'Right')
            $title = New-Object System.Windows.Controls.TextBlock -Property @{ Text = $sec.Title; Style = $Window.FindResource('H'); VerticalAlignment = 'Center' }
            [void]$head.Children.Add($change); [void]$head.Children.Add($title)
            [void]$stack.Children.Add($head)
            foreach ($l in $sec.Lines) { [void]$stack.Children.Add((New-ReviewRow $l)) }
            $side = $(if ($load[0] -le $load[1]) { 0 } else { 1 })
            $load[$side] += $sec.Lines.Count + 2
            [void]$cols[$side].Children.Add($card)
        }
    }
    $Ctl.lblReviewEnd.Text = Get-SummaryEnd
}

function Test-Page {
    $fn = 'Test-{0}Page' -f $Steps[$script:index]
    if (-not (Get-Command $fn -ErrorAction SilentlyContinue)) { return $true }
    $msg = & $fn
    if ($msg) { Show-Msg ([string]$msg); return $false }
    return $true
}

function Invoke-Next {
    if (-not (Test-Page)) { return }
    if ($script:index -lt $Steps.Count - 1) { $script:index++; Show-Page; return }
    $script:Accepted = $true
    if (-not $SelfTest) { $Window.Close() }
}

function Invoke-Back { if ($script:index -gt 0) { $script:index--; Show-Page } }

function Get-ChosenConfig {
    $c = $Config | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    Set-UsersConfig $c
    Set-SettingsConfig $c
    Set-HardeningConfig $c
    Set-DesktopConfig $c
    Set-SoftwareConfig $c
    Set-DriversConfig $c
    return $c
}

$Ctl.btnNext.Add_Click({ Invoke-Next })
$Ctl.btnBack.Add_Click({ Invoke-Back })
$Ctl.btnTheme.Add_Click({ Set-Theme $(if ($ThemeName -eq 'dark') { 'light' } else { 'dark' }); Show-Page })
Show-Page

# --------------------------------------------------------------- self-test
function Invoke-SelfTest {
    Add-Type -AssemblyName System.Drawing
    # the header band shows the 1/2 logo at a size you can see (the 256 px frame of the icon, shown at 64)
    if ($null -eq $Ctl.imgLogo.Source -or $Ctl.imgLogo.Source.PixelWidth -lt 64 -or $Ctl.imgLogo.Width -lt 64) { throw 'self-test: the wizard header does not show the 1/2 logo at 64 px or more' }
    # profiles: Blank ticks nothing, Workstation and Media / NAS differ, and the original ticks come back afterwards
    $saved = @(foreach ($sc in $SoftCats) { foreach ($b in $sc.Boxes) { [pscustomobject]@{ Box = $b; Was = (Test-Ticked $b) } } })
    $boxById = { param($id) @($SoftCats | ForEach-Object { $_.Boxes } | Where-Object { $_.Tag.Pkg.id -eq $id })[0] }
    $names = @($Profiles | ForEach-Object { $_.name })
    $savedHard = @($HardBoxes | ForEach-Object { [pscustomobject]@{ Box = $_; Was = (Test-Ticked $_) } })
    # a machine preset's default_profile (example: "Example PC") is the one picked when the wizard opens, and its programs are ticked
    $defP = Get-DefaultProfile $Config
    if ($defP) {
        if ($Ctl.cmbProfile.SelectedIndex -ne [array]::IndexOf($names, [string]$defP.name)) { throw "self-test: the wizard did not open on the default profile '$($defP.name)'" }
        $defOff = @(@($defP.packages) | Where-Object { $b = & $boxById $_; $b -and $b.IsEnabled -and -not (Test-Ticked $b) })
        if ($defOff.Count) { throw "self-test: the default profile's programs are not ticked: $($defOff -join ', ')" }
    }
    Set-Profile ([array]::IndexOf($names, 'Blank'))
    if (@($SoftCats | ForEach-Object { $_.Boxes } | Where-Object { Test-Ticked $_ }).Count -ne 0) { throw 'self-test: the Blank profile left programs ticked' }
    Set-Profile ([array]::IndexOf($names, 'Workstation'))
    if (-not (Test-Ticked (& $boxById 'docker-cli')) -or (Test-Ticked (& $boxById 'filezilla.server'))) { throw 'self-test: the Workstation profile ticked the wrong programs' }
    $hardById = { param($id) @($HardBoxes | Where-Object { $_.Tag.id -eq $id })[0] }
    if ((Test-Ticked (& $hardById 'search-indexer-off')) -or -not (Test-Ticked (& $hardById 'sleep-never'))) { throw 'self-test: the Workstation profile set the wrong hardening items' }
    Set-Profile ([array]::IndexOf($names, 'Media / NAS'))
    if (-not (Test-Ticked (& $boxById 'filezilla.server')) -or (Test-Ticked (& $boxById 'docker-cli'))) { throw 'self-test: the Media / NAS profile ticked the wrong programs' }
    if (-not (Test-Ticked (& $hardById 'search-indexer-off'))) { throw 'self-test: the Media / NAS profile left a hardening item unticked' }
    if (Test-Ticked (& $hardById 'wu-install-on-request')) { throw 'self-test: a profile ticked the item that is off by default (updates never install)' }
    foreach ($s in $savedHard) { Set-Check $s.Box $s.Was }
    # grouping: whatever "Group by" says, every program is on exactly one card; no program lands in "Other" (it has a genre)
    foreach ($mode in $GroupModes) {
        Show-SoftwareGroups $mode
        $onCards = @($ViewGroups | ForEach-Object { $_.Boxes } | ForEach-Object { $_.Tag.Pkg.id })
        $allIds = @($SoftCats | ForEach-Object { $_.Boxes } | ForEach-Object { $_.Tag.Pkg.id })
        if ($onCards.Count -ne $allIds.Count -or @($onCards | Select-Object -Unique).Count -ne $allIds.Count) { throw "self-test: Group by $mode does not show every program exactly once" }
    }
    Show-SoftwareGroups 'Genre'
    if (@($ViewGroups | Where-Object { $_.Name -eq 'Other' }).Count -ne 0) { throw 'self-test: a program has no genre (it would land on the Other card)' }
    # tier tick boxes: a click ticks all of the tier, a second click unticks it, a single tick elsewhere shows "some"
    Set-Profile ([array]::IndexOf($names, 'Blank'))
    & $onTierClick $Ctl.chkTierCore $null
    if ($Ctl.chkTierCore.IsChecked -ne $true -or -not (Test-Ticked (& $boxById 'git')) -or (Test-Ticked (& $boxById 'calibre')) -or $Ctl.chkTierOptional.IsChecked -ne $false) { throw 'self-test: the core tier tick box did not tick exactly the core programs' }
    & $onTierClick $Ctl.chkTierCore $null
    if ($Ctl.chkTierCore.IsChecked -ne $false -or (Test-Ticked (& $boxById 'git'))) { throw 'self-test: the core tier tick box did not untick the core programs' }
    Set-Check (& $boxById 'heidisql') $true
    Update-AllTitles
    if ($null -ne $Ctl.chkTierOptional.IsChecked) { throw 'self-test: one optional program ticked should show the optional tier as partly ticked' }
    # licence grouping: every program of the packs has a licence, so nothing but a record's extras (licence not known, category
    # from_record) lands on the Unknown card
    Show-SoftwareGroups 'License'
    $noLicense = @($ViewGroups | Where-Object { $_.Name -eq 'Unknown' } | ForEach-Object { $_.Boxes } | Where-Object { (Get-Opt $_.Tag.Pkg 'genre' '') -ne 'From the record' } | ForEach-Object { $_.Tag.Pkg.id })
    if ($noLicense.Count -ne 0) { throw "self-test: programs without a licence: $($noLicense -join ', ')" }
    Show-SoftwareGroups 'Genre'
    # open source only: a ticked closed program is swapped for the open alternative the pack names and hidden; with the filter off the choices come back
    Set-Profile ([array]::IndexOf($names, 'Blank'))
    $chrome = & $boxById 'googlechrome'
    $ffox = & $boxById 'firefox'
    Set-Check $chrome $true
    $Ctl.chkOpenOnly.IsChecked = $true
    & $onOpenOnlyClick $Ctl.chkOpenOnly $null
    if ((Test-Ticked $chrome) -or $chrome.Visibility -ne 'Collapsed') { throw 'self-test: the open-source filter left a closed program ticked or visible' }
    if (-not (Test-Ticked $ffox)) { throw 'self-test: the open-source filter did not swap Chrome for its open alternative Firefox' }
    $closedOn = @($SoftCats | ForEach-Object { $_.Boxes } | Where-Object { (Test-Ticked $_) -and -not (Test-OpenLicense ([string](Get-Opt $_.Tag.Pkg 'license' ''))) })
    if ($closedOn.Count -ne 0) { throw 'self-test: a closed program is ticked while the open-source filter is on' }
    $closedInTier = @(Get-TierBoxes 'optional' | Where-Object { -not (Test-OpenLicense ([string](Get-Opt $_.Tag.Pkg 'license' ''))) })
    if ($closedInTier.Count -ne 0) { throw 'self-test: a tier tick box would tick a closed program while the open-source filter is on' }
    $Ctl.chkOpenOnly.IsChecked = $false
    & $onOpenOnlyClick $Ctl.chkOpenOnly $null
    if (-not (Test-Ticked $chrome) -or $chrome.Visibility -ne 'Visible' -or (Test-Ticked $ffox)) { throw 'self-test: turning the open-source filter off did not give the choices back' }
    Set-Check $chrome $false
    # local-only programs (only in the run with a fixture that adds two): greyed out and unticked when their installer file is missing
    $lmiss = @($SoftCats | ForEach-Object { $_.Boxes } | Where-Object { $_.Tag.Pkg.name -eq 'Local missing' })[0]
    $lpres = @($SoftCats | ForEach-Object { $_.Boxes } | Where-Object { $_.Tag.Pkg.name -eq 'Local present' })[0]
    if ($lmiss) {
        if ($lmiss.IsEnabled -or (Test-Ticked $lmiss) -or ([string]$lmiss.ToolTip) -notmatch 'installer not found') { throw 'self-test: a local-only program without its installer file is not greyed out with the reason' }
        if (-not $lpres.IsEnabled) { throw 'self-test: a local-only program with its installer file was greyed out' }
        & $onTierClick $Ctl.chkTierOptional $null
        if ((Test-Ticked $lmiss) -or -not (Test-Ticked $lpres)) { throw 'self-test: the optional tier tick box ticked a greyed-out program, or skipped one that can be installed' }
        & $onTierClick $Ctl.chkTierOptional $null
        Set-Profile ([array]::IndexOf($names, 'Blank'))
        Write-Host 'SELFTEST local-only ok'
    }
    # dependencies: ticking the C++ workload ticks the Build Tools, unticking the Build Tools unticks the workload
    $ws = & $boxById 'visualstudio2026-workload-vctools'
    $bt = & $boxById 'visualstudio2026buildtools'
    Set-Check $bt $false
    Set-Check $ws $true
    Resolve-Dependencies
    if (-not (Test-Ticked $bt)) { throw 'self-test: a dependency was not ticked with the program that needs it' }
    Clear-Dependents $bt
    if (Test-Ticked $ws) { throw 'self-test: unticking a program left the one that needs it ticked' }
    foreach ($s in $saved) { Set-Check $s.Box $s.Was }

    # App Transfer (only in the run with a fixture: W11PPI_HANDOFF_ROOTS names a made-up stick with four lists, see tests\check.ps1)
    $atFound = @(if ($env:W11PPI_HANDOFF_ROOTS) { Find-AppTransferHandoffs } else { @() })
    if ($atFound.Count) {
        if ($script:AtPlan -or $script:AtNote -notmatch '^2 lists from App Transfer on the stick: pick the old PC at the top of the Users page' -or $script:AtNote -notmatch 'format 2') { throw "self-test: two unused hand-offs must be offered on the Users page (none applied) and the newer format named; the line says: $script:AtNote" }
        # the Users page's card offers both lists and None of them, nothing picked, and Next waits for a pick
        if ($Ctl.cmbOldPc.Items.Count -ne 3 -or $Ctl.cmbOldPc.SelectedIndex -ne -1 -or [string]$Ctl.cmbOldPc.Items[2] -ne 'None of them' -or (Test-UsersPage) -notmatch '^Pick which old PC') { throw "self-test: the Users page does not offer the two lists and None of them, unpicked, or lets you on without a pick ($($Ctl.cmbOldPc.Items.Count) items, '$(Test-UsersPage)')" }
        if ($atFound.Count -ne 4 -or @($atFound | Where-Object { $_.Path -like '*.winget.json' }).Count) { throw "self-test: expected the four lists of the marked fixture stick (not the import file, not the unmarked drive), found $($atFound.Count)" }
        $atOld = @($atFound | Where-Object { $_.FromPc -eq 'OLDPC' })[0]
        $atUsed = @($atFound | Where-Object { $_.FolderName -like 'USED-*' })[0]
        $atNew = @($atFound | Where-Object { $_.FolderName -like 'NEW-*' })[0]
        $atSaved = @(foreach ($sc in $SoftCats) { foreach ($b in $sc.Boxes) { [pscustomobject]@{ Box = $b; Was = (Test-Ticked $b) } } })   # the checks after this one expect the ticks as they were
        if (Use-Handoff $atNew) { throw 'self-test: a list of a newer format was applied' }
        Set-Profile ([array]::IndexOf($names, 'Blank'))
        $row0Before = $UserRows[0].Name.Text; $rowsBefore = $UserRows.Count
        $ch = @($script:AtChoices); $oldIdx = -1
        for ($i = 0; $i -lt $ch.Count; $i++) { if ($ch[$i].Path -eq $atOld.Path) { $oldIdx = $i } }
        $Ctl.cmbOldPc.SelectedIndex = $oldIdx   # picked in the card, as a click does
        if (-not $script:AtHandoff -or $script:AtHandoff.Path -ne $atOld.Path -or -not $script:AtPlan) { throw "self-test: picking OLDPC (item $oldIdx) in the Users page card did not use its list" }
        # its users wait for the choice, and Next says so
        if ($UserRows[0].Name.Text -ne $row0Before -or $UserRows.Count -ne $rowsBefore -or (Test-UsersPage) -notmatch '^Choose whether to import the users from OLDPC' -or $Ctl.oldPcChoice.Visibility -ne 'Visible' -or $Ctl.lblOldPc.Text -notmatch '^2 users \(main user Kari\)') { throw "self-test: the old users were imported before the choice, or Next does not ask for it ('$(Test-UsersPage)', '$($Ctl.lblOldPc.Text)')" }
        $Ctl.rbOldImport.IsChecked = $true
        $kari = @($UserRows | Where-Object { $_.Name.Text -eq 'Kari' })[0]; $ola = @($UserRows | Where-Object { $_.Name.Text -eq 'Ola' })[0]
        if ($UserRows[0] -ne $kari -or -not (Test-Ticked $kari.Create) -or ([string]$kari.Name.ToolTip) -notmatch 'main user' -or -not $ola -or (Test-Ticked $ola.Create) -or -not (Test-Ticked $ola.Admin)) { throw 'self-test: the old PC''s main user did not take the first account''s place, or the other old user is not listed unticked with its admin setting' }
        # "Start without them" puts the page back; importing again brings them back
        $Ctl.rbOldSkip.IsChecked = $true
        if ($UserRows[0].Name.Text -ne $row0Before -or $UserRows.Count -ne $rowsBefore -or @($UserRows | Where-Object { $_.Name.Text -in 'Kari', 'Ola' }).Count -or (Test-UsersPage) -match 'import the users') { throw 'self-test: Start without them did not put the Users page back as it was' }
        $Ctl.rbOldImport.IsChecked = $true
        $kari = @($UserRows | Where-Object { $_.Name.Text -eq 'Kari' })[0]; $ola = @($UserRows | Where-Object { $_.Name.Text -eq 'Ola' })[0]
        if ($UserRows[0] -ne $kari -or -not $ola) { throw 'self-test: importing again after Start without them did not bring the old users back' }
        if ($kari.PicPath -ne (Join-Path $WorkDir 'app-transfer\users\Kari.png') -or -not (Test-Path -LiteralPath $kari.PicPath) -or $ola.PicPath) { throw "self-test: the old account picture was not copied into the work folder and shown, or a picture outside the list's folder was used (Kari: '$($kari.PicPath)', Ola: '$($ola.PicPath)')" }
        $chrome = & $boxById 'googlechrome'
        if (-not (Test-Ticked $chrome) -or (Test-Ticked (& $boxById 'firefox'))) { throw 'self-test: a catalogue program of the list did not tick its own box, or an unticked one (found by its winget id) was ticked' }
        if ($Ctl.colA.Children[0] -ne $script:AtCard) { throw 'self-test: the From OLDPC card is not the first card' }
        $atRow = { param($n) @($script:AtState.Rows | Where-Object { $_.Pkg.name -eq $n })[0] }
        $zoom = & $atRow 'Zoom Workplace'; $tool = & $atRow 'Some tool'; $label = & $atRow 'Label printer tool'; $esc = & $atRow 'Escape'
        if (-not $zoom -or (Test-Ticked $zoom.Box) -or ([string]$zoom.Box.Content) -notmatch "Kari's" -or -not (Test-Ticked $tool.Box)) { throw 'self-test: the list''s own programs are not ticked as the list says (or whose they were is not shown)' }
        if (-not (Test-Ticked $label.Box) -or -not $label.Pkg.interactive -or $label.Pkg.id -notlike '*\installers\LabelSetup.cmd') { throw 'self-test: the picked installer of the list is not a ticked row from the hand-off folder' }
        if (-not $esc -or $esc.Box.IsEnabled -or (Test-Ticked $esc.Box)) { throw 'self-test: an installer path outside the hand-off folder was not refused' }
        if (@($script:AtPlan.Skipped).Count -ne 1 -or @($script:AtState.ByHand).Count -ne 2) { throw 'self-test: an unknown install method was not left out, or the two programs without a package are not listed to install by hand' }
        if ($Ctl.lblHandoff.Text -notmatch '^3 programs from OLDPC are ticked') { throw "self-test: the line at the top says '$($Ctl.lblHandoff.Text)', expected 3 programs from OLDPC" }
        Set-Profile ([array]::IndexOf($names, 'Blank'))
        if (-not (Test-Ticked $chrome)) { throw 'self-test: a profile change took away the ticks of the hand-off (they go on top)' }
        Show-SoftwareGroups 'Pack'
        if ($Ctl.colA.Children[0] -ne $script:AtCard) { throw 'self-test: the From OLDPC card moved when the grouping changed' }
        Show-SoftwareGroups 'Genre'
        $offline = Invoke-HandoffSearch $script:AtState $null $null @{} -Search { param($n) throw 'no search without a network' } -Online { $false }
        if ($offline -ne 0 -or $script:AtState.Status.Text -notmatch 'No network') { throw 'self-test: the online search without a network did not say so' }
        $hits = { param($n) if ($n -like 'Accounting*') { @([pscustomobject]@{ Name = 'Accounting Pro'; Id = 'Wrong.One'; Version = '1' }, [pscustomobject]@{ Name = 'Accounting Program 2024 (x64)'; Id = 'Example.Accounting'; Version = '2024.3' }) } else { @([pscustomobject]@{ Name = 'Scanner Tool Deluxe'; Id = 'Not.It'; Version = '1' }) } }
        $nFound = Invoke-HandoffSearch $script:AtState $null $null @{} -Search $hits -Online { $true }
        $acc = & $atRow 'Accounting program 2024'
        if ($nFound -ne 1 -or -not $acc -or $acc.Pkg.id -ne 'Example.Accounting' -or (Test-Ticked $acc.Box) -or ((Get-HandoffPanelByHand $script:AtState) -join ',') -ne 'Old scanner tool') { throw 'self-test: the online search did not offer exactly the program with its own name, unticked, and keep the other one to install by hand' }
        $pickFile = Join-Path $WorkDir 'picked-scanner-setup.exe'
        Set-Content -Path $pickFile -Value 'not a real installer' -Encoding ASCII
        Add-PickedInstaller $script:AtState $script:AtState.ByHand[0] $pickFile
        $picked = & $atRow 'Old scanner tool'
        if ($script:AtState.ByHand.Count -ne 0 -or -not $picked -or -not (Test-Ticked $picked.Box) -or -not $picked.Pkg.interactive -or $picked.Pkg.id -ne $pickFile) { throw 'self-test: a picked installer did not become a ticked row that runs last' }
        $own = @(Get-HandoffPanelPackages $script:AtState | ForEach-Object { $_.name })
        if (($own -join ',') -ne 'Some tool,Label printer tool,Old scanner tool') { throw "self-test: the list's ticked programs are '$($own -join ',')'" }
        if (((Get-SoftwareSummary) -join "`n") -notmatch 'From OLDPC \(App Transfer') { throw 'self-test: the Review page does not list the programs from OLDPC' }
        if (-not (Select-OldPcList $atUsed) -or $script:AtNote -notmatch 'used before \(on NEWPC1\)') { throw 'self-test: a used list opened on purpose was not applied, or the line does not say it was used before' }
        # another list: OLDPC's users are taken off again and the choice is open again; importing brings USED's own users
        if (@($UserRows | Where-Object { $_.Name.Text -in 'Kari', 'Ola', 'Per' }).Count -or (Test-Ticked $Ctl.rbOldImport) -or (Test-Ticked $Ctl.rbOldSkip) -or $UserRows.Count -ne $rowsBefore) { throw 'self-test: picking another list kept the first list''s users, or kept the import choice' }
        $Ctl.rbOldImport.IsChecked = $true
        if (@($UserRows | Where-Object { $_.Name.Text -eq 'Ola' }).Count -ne 1 -or $UserRows[0].Name.Text -ne 'Ola' -or @($UserRows | Where-Object { $_.Name.Text -eq 'Per' -and -not (Test-Ticked $_.Create) }).Count -ne 1) { throw 'self-test: importing the second list did not make Ola the first user with Per listed unticked' }
        $Ctl.rbOldSkip.IsChecked = $true
        # nobody ticked and no administrator after an import: the first old user is ticked and made an administrator, and the card says so
        $ticks = @($UserRows | ForEach-Object { [pscustomobject]@{ Row = $_; C = (Test-Ticked $_.Create); A = (Test-Ticked $_.Admin) } })
        foreach ($t in $ticks) { Set-Check $t.Row.Create $false; Set-Check $t.Row.Admin $false }
        $planKeep = $script:AtPlan
        $script:AtPlan = [pscustomobject]@{ FromPc = 'TESTPC'; Users = @([pscustomobject]@{ name = 'Nora'; admin = $false }, [pscustomobject]@{ name = 'Nils'; admin = $false }) }
        $script:HandoffImported = $false; $script:OldPcBusy = $true; $Ctl.rbOldImport.IsChecked = $false; $Ctl.rbOldSkip.IsChecked = $false; $script:OldPcBusy = $false
        Import-HandoffUsers
        $nora = @($UserRows | Where-Object { $_.Name.Text -eq 'Nora' })[0]
        if (-not $nora -or -not (Test-Ticked $nora.Create) -or -not (Test-Ticked $nora.Admin) -or $Ctl.lblOldResult.Text -notmatch 'Nora is ticked' -or $Ctl.lblOldResult.Text -notmatch 'administrator' -or (Test-UsersPage) -match 'at least one') { throw "self-test: after importing a list without a main user nobody could be created: '$($Ctl.lblOldResult.Text)'" }
        Undo-HandoffUsers
        $script:AtPlan = $planKeep
        foreach ($t in $ticks) { Set-Check $t.Row.Create $t.C; Set-Check $t.Row.Admin $t.A }
        if (@($UserRows | Where-Object { $_.Name.Text -in 'Nora', 'Nils' }).Count -or $UserRows.Count -ne $rowsBefore) { throw 'self-test: undoing the import did not take the added users off' }
        if (-not (Test-StickPresent @($env:W11PPI_HANDOFF_ROOTS -split ';')) -or (Test-StickPresent @($WorkDir))) { throw 'self-test: an install stick was not told apart from a folder without a stick mark' }
        foreach ($s in $atSaved) { Set-Check $s.Box $s.Was }
        [void](Select-OldPcList $atOld)   # what Start deploy below takes: Google Chrome (catalogue), Some tool, Label printer tool (copied)
        $Ctl.rbOldImport.IsChecked = $true    # and Kari and Ola on the Users page
        # no list at all: the card says how to make one
        $keepChoices = $script:AtChoices; $keepH = $script:AtHandoff; $keepP = $script:AtPlan; $keepImp = $script:HandoffImported
        $script:AtChoices = @(); $script:AtHandoff = $null; $script:AtPlan = $null; $script:HandoffImported = $false; $script:AtStickPresent = $true
        Update-OldPcCard
        if ($Ctl.lblOldPc.Text -notmatch '^No list from an old PC on the stick\..*Read this PC\.cmd' -or $Ctl.oldPcPick.Visibility -ne 'Collapsed' -or $Ctl.oldPcChoice.Visibility -ne 'Collapsed') { throw "self-test: without a list the card does not say how to make one: '$($Ctl.lblOldPc.Text)'" }
        $script:AtChoices = $keepChoices; $script:AtHandoff = $keepH; $script:AtPlan = $keepP; $script:HandoffImported = $keepImp
        Update-OldPcCard
        if (-not (Test-Ticked $Ctl.rbOldImport)) { throw 'self-test: the card forgot that the old users were imported' }
        Write-Host 'SELFTEST app transfer ok'
    }

    # users: deselect the second one (the config may have only one: then a second is added first), add one, refuse duplicate and invalid names
    while ($UserRows.Count -lt 2) { Add-UserRow ([pscustomobject]@{ name = 'second-user'; admin = $false }) }
    Set-Check $UserRows[1].Create $false
    Add-UserRow $null
    $new = $UserRows[$UserRows.Count - 1]
    foreach ($r in $UserRows) { $r.Pw.Password = 'selftest-pw-1'; $r.Pw2.Password = 'selftest-pw-1' }
    $new.Name.Text = $UserRows[0].Name.Text
    if (Test-Page) { throw 'self-test: a duplicate user name was accepted' }
    $new.Name.Text = 'bad name!'
    if (Test-Page) { throw 'self-test: an invalid user name was accepted' }
    foreach ($taken in ([string]$Config.temp_account), 'Administrator') {
        $new.Name.Text = $taken
        if (Test-Page) { throw "self-test: the user name '$taken' was accepted" }
    }
    $new.Name.Text = 'extra-user'
    # the default minimum is 1: any password that is not empty, with no warning about short ones; a config can raise it
    if ($MinPw -ne 1) { throw "self-test: the default minimum password length is $MinPw, not 1" }
    $UserRows[0].Pw.Password = 'a'; $UserRows[0].Pw2.Password = 'a'
    if (-not (Test-Page)) { throw 'self-test: a one-character password was refused with the default minimum' }
    if ((Get-UsersSummary) -match 'short password') { throw 'self-test: the Review page still warns about a short password' }
    $UserRows[0].Pw.Password = ''; $UserRows[0].Pw2.Password = ''
    if (Test-Page) { throw 'self-test: an empty password was accepted' }
    $script:MinPw = 8
    $UserRows[0].Pw.Password = '1234567'; $UserRows[0].Pw2.Password = '1234567'
    if (Test-Page) { throw 'self-test: a 7-character password was accepted with a configured minimum of 8' }
    # a dry run changes nothing and takes an empty password, so you can click through; a real run keeps the minimum
    if ((Get-WizardMinPassword 1 $false) -ne 1 -or (Get-WizardMinPassword 1 $true) -ne 0) { throw 'self-test: the dry-run minimum password is wrong' }
    $script:MinPw = Get-WizardMinPassword 1 $true
    if (-not (Test-Page)) { throw 'self-test: a dry run refused an empty password' }
    if (@((Get-Passwords).Keys).Count -lt 1) { throw 'self-test: a dry run with an empty password gave no password table' }
    $script:MinPw = 1
    $UserRows[0].Pw.Password = 'selftest-pw-1'; $UserRows[0].Pw2.Password = 'selftest-pw-1'
    $tp = Join-Path $WorkDir 'selftest-picture.png'
    $bm = New-Object System.Drawing.Bitmap(300, 200)
    $gg = [System.Drawing.Graphics]::FromImage($bm)
    $gg.Clear([System.Drawing.Color]::SteelBlue)
    $gg.Dispose()
    $bm.Save($tp, [System.Drawing.Imaging.ImageFormat]::Png)
    $bm.Dispose()
    Set-RowPicture $UserRows[0] $tp

    # software: untick one, switch one install method, refuse a method without an id
    $dev = $SoftCats | Where-Object { $_.Key -eq 'development' } | Select-Object -First 1
    if ($dev -and $dev.Boxes.Count -gt 0) { Set-Check $dev.Boxes[0] $false }
    $sys = $SoftCats | Where-Object { $_.Key -eq 'system_tools' } | Select-Object -First 1
    $nana = $sys.Boxes | Where-Object { $_.Tag.Pkg.id -eq 'nanazip' } | Select-Object -First 1
    $nana.Tag.Combo.SelectedIndex = [array]::IndexOf($Managers, 'choco')   # from pinget (its default) to the backup
    $gdu = $sys.Boxes | Where-Object { $_.Tag.Pkg.id -eq 'gdu' } | Select-Object -First 1
    $script:index = [array]::IndexOf($Steps, 'Software')
    $gduSources = $gdu.Tag.Pkg.sources
    $gduTicked = Test-Ticked $gdu   # only ticked programs are checked; a profile (the example one) may leave it unticked
    Set-Check $gdu $true
    Set-Prop $gdu.Tag.Pkg 'sources' ([pscustomobject]@{})   # no Chocolatey id for it, whatever the pack says today
    $gdu.Tag.Combo.SelectedIndex = [array]::IndexOf($Managers, 'choco')
    if (Test-Page) { throw 'self-test: a package without an id for the chosen method was accepted' }
    $gdu.Tag.Combo.SelectedIndex = [array]::IndexOf($Managers, 'pinget')
    Set-Prop $gdu.Tag.Pkg 'sources' $gduSources
    Set-Check $gdu $gduTicked

    # remote desktop: nobody allowed must be refused
    $script:index = [array]::IndexOf($Steps, 'Settings')
    Set-Check $Ctl.chkRdp $true   # off by default: switched on here so the address list and the access guard are exercised
    Set-Check $Ctl.chkFromLan $false
    Set-Check $Ctl.chkFromTs $false
    if (Test-Page) { throw 'self-test: Remote Desktop with nobody allowed was accepted' }
    Set-Check $Ctl.chkFromLan $true
    Set-Check $Ctl.chkFromTs $true
    $Ctl.txtFrom.Text = 'ocalSubnet'   # a typo must be refused here, not reach the firewall
    if (Test-Page) { throw 'self-test: an address that is not an address was accepted' }
    $Ctl.txtFrom.Text = ''
    Set-Check $Ctl.chkFromAny $true
    if (-not ((Get-SettingsSummary) -match 'WARNING: Remote Desktop is open to any address')) { throw 'self-test: no warning on the Review page for "any address"' }
    Set-Check $Ctl.chkFromAny $false
    $script:index = 0

    # driver installer: x64 preferred, a browsed program honoured
    $sdiDir = Join-Path $WorkDir 'sdi-test'
    New-Item -ItemType Directory -Force -Path $sdiDir | Out-Null
    Set-Content -Path (Join-Path $sdiDir 'SDI_x64_R9999.exe') -Value 'not a real program' -Encoding ASCII
    Set-Content -Path (Join-Path $sdiDir 'SDI_R9999.exe') -Value 'not a real program' -Encoding ASCII
    $Ctl.txtSdiFolder.Text = $sdiDir
    if ((Find-SdiExe) -notlike '*SDI_x64_R9999.exe') { throw 'self-test: SDI search did not prefer the x64 program' }
    # not in the folder: found on a "drive" in \install\SDI*; the copy with driver packs beats a newer one without
    $fakeDrives = @((Join-Path $WorkDir 'sdi-drive1'), (Join-Path $WorkDir 'sdi-drive2'))
    New-Item -ItemType Directory -Force -Path (Join-Path $fakeDrives[0] 'install\SDI_R3000'), (Join-Path $fakeDrives[1] 'install\SDI_R2000\drivers'), (Join-Path $WorkDir 'sdi-empty') | Out-Null
    Set-Content -Path (Join-Path $fakeDrives[0] 'install\SDI_R3000\SDI_x64_R3000.exe') -Value 'not a real program' -Encoding ASCII
    Set-Content -Path (Join-Path $fakeDrives[1] 'install\SDI_R2000\SDI_x64_R2000.exe') -Value 'not a real program' -Encoding ASCII
    Set-Content -Path (Join-Path $fakeDrives[1] 'install\SDI_R2000\drivers\DP_LAN_Realtek.7z') -Value 'x' -Encoding ASCII
    foreach ($fd in $fakeDrives) { Set-Content -Path (Join-Path $fd 'w11ppi-manifest.txt') -Value 'W11PPI USB manifest' -Encoding ASCII }   # only W11PPI drives are searched
    $script:SdiRoots = $fakeDrives
    $Ctl.txtSdiFolder.Text = Join-Path $WorkDir 'sdi-empty'
    if ((Find-SdiExe) -notlike '*sdi-drive2\install\SDI_R2000\SDI_x64_R2000.exe' -or $Ctl.lblSdiFound.Text -notmatch 'not in the folder above.*1 driver pack') { throw "self-test: SDI on a drive not found, or the copy without driver packs won: $(Find-SdiExe) / $($Ctl.lblSdiFound.Text)" }
    $script:SdiRoots = @()   # from here on no drive is searched: the rest of the self-test must not depend on this PC's drives
    $Ctl.txtSdiFolder.Text = $sdiDir
    Set-Check $Ctl.chkSdi $true   # off by default: ticked here so the driver installer steps are exercised
    $script:SdiExe = Join-Path $sdiDir 'SDI_R9999.exe'
    if ((Find-SdiExe) -notlike '*SDI_R9999.exe') { throw 'self-test: a browsed SDI program was not honoured' }

    # desktop + rotator options
    Set-Check $Ctl.chkDark $true
    Set-Check $Ctl.chkRot $true
    Set-Check $Ctl.chkRotFolder $true
    $Ctl.txtRotFolder.Text = $WorkDir
    Set-Check $Ctl.chkRotCopy $false
    $Ctl.cmbRotInt.SelectedIndex = 3

    Set-Check $HardBoxes[0] $false   # one hardening item off, to see it leave the chosen config

    # the Review page says what happens at the end, matching the "Never restart by itself" tick box
    Set-Check $Ctl.chkNoReboot $false
    if ((Get-Summary) -notmatch 'restarts when it is done') { throw 'self-test: the Review page does not say the machine restarts when it is done' }
    Set-Check $Ctl.chkNoReboot $true
    if ((Get-Summary) -notmatch 'never restarts by itself' -or (Get-Summary) -match 'restarts when it is done') { throw 'self-test: with "Never restart by itself" ticked the Review page must say that nothing restarts' }
    Set-Check $Ctl.chkNoReboot $false

    for ($k = 0; $k -lt $Steps.Count; $k++) { Invoke-Next }
}

function Save-Snapshots {
    param([string]$Dir, [int]$Width = 1120, [int]$Height = 760)
    Save-PageSnapshots $Window $Dir $Steps { param($k) $script:index = $k; Show-Page } $Width $Height   # the renderer is shared, see Wizard\Ui.ps1
}

if ($SnapshotDir) { Save-Snapshots $SnapshotDir; exit 0 }
if ($SelfTest) { Invoke-SelfTest } else {
    # First logon: the desktop is still settling (Start menu, sign-in animation). Fit the window to the screen and force it to the front.
    $wa = [System.Windows.SystemParameters]::WorkArea
    $Window.MinWidth = [Math]::Min($Window.MinWidth, $wa.Width - 20); $Window.MinHeight = [Math]::Min($Window.MinHeight, $wa.Height - 20)
    $Window.Width = [Math]::Min($Window.Width, $wa.Width - 20); $Window.Height = [Math]::Min($Window.Height, $wa.Height - 20)
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class W11ppiFocus {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    // The process that owns the window in front (0 when there is none).
    public static uint ForegroundPid() { uint pid = 0; IntPtr f = GetForegroundWindow(); if (f != IntPtr.Zero) { GetWindowThreadProcessId(f, out pid); } return pid; }
    // Windows refuses SetForegroundWindow from a process that was not the last to get input; a synthetic Alt press lifts that.
    public static void Grab(IntPtr h, bool closeMenus) {
        if (closeMenus) { keybd_event(0x1B, 0, 0, UIntPtr.Zero); keybd_event(0x1B, 0, 2, UIntPtr.Zero); }   // Escape closes an open Start menu
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);                       // Alt down, up
        BringWindowToTop(h); SetForegroundWindow(h);
    }
}
'@
    # Windows can open the Start menu (or search) by itself well after the sign-in, later still when the first logon waited
    # for the Deploy folder. So for up to 90 s: whenever one of those shell windows is in front, close it and take the front
    # again. The watch ends at the first click or key press in the wizard, so it never fights someone who is working.
    $script:GrabTries = 0
    $script:ShellPopups = @('StartMenuExperienceHost', 'SearchHost', 'SearchApp', 'ShellExperienceHost')
    $stopWatch = { if ($script:FocusTimer) { $script:FocusTimer.Stop(); $Window.Topmost = $false } }
    $Window.Add_PreviewMouseDown($stopWatch)
    $Window.Add_PreviewKeyDown({ param($s, $e) if (@('System', 'LeftAlt', 'RightAlt', 'Escape') -notcontains [string]$e.Key) { & $stopWatch } })   # not the Alt/Escape presses Grab sends itself
    $Window.Add_ContentRendered({
        $Window.Topmost = $true
        $t = New-Object System.Windows.Threading.DispatcherTimer
        $t.Interval = [TimeSpan]::FromMilliseconds(700)
        $t.Add_Tick({
            $script:GrabTries++
            $h = (New-Object System.Windows.Interop.WindowInteropHelper($Window)).Handle
            if ($script:GrabTries -le 5) {
                [W11ppiFocus]::Grab($h, ($script:GrabTries -le 2)); [void]$Window.Activate()   # the first ~3.5 s: take the front every tick
            } else {
                $fg = Get-Process -Id ([W11ppiFocus]::ForegroundPid()) -ErrorAction SilentlyContinue
                if ($fg -and $script:ShellPopups -contains $fg.ProcessName) { [W11ppiFocus]::Grab($h, $true); [void]$Window.Activate() }
            }
            if ($script:GrabTries -ge 128) { $Window.Topmost = $false; $this.Stop() }   # ~90 s, then leave the window alone
        })
        $script:FocusTimer = $t
        $t.Start()
    })
    [void]$Window.ShowDialog()
}
if (-not $script:Accepted) { Write-Host 'Cancelled, nothing was changed.'; exit 1 }

# ------------------------------------------------------------------- main
$chosenPath = Join-Path $WorkDir 'config.chosen.json'
$chosenCfg = Get-ChosenConfig
Add-AppTransferConfig $chosenCfg   # an App Transfer hand-off's own programs (and its installer files, copied to work\app-transfer)
Set-Content -Path $chosenPath -Value (ConvertTo-AsciiJson $chosenCfg 10) -Encoding ASCII   # an ASCII file; letters outside ASCII are written as unicode escapes and read back unchanged
$passwords = Get-Passwords
Clear-Passwords
Write-Host "Chosen settings saved to $chosenPath (no passwords in it)."

$engine = Join-Path $PSScriptRoot 'Start-Deploy.ps1'
$dry = ($DryRun -or $SelfTest)
& $engine -ConfigPath $chosenPath -WorkDir $WorkDir -Passwords $passwords -Redo $RedoStages -DryRun:$dry
if ($SelfTest) { Write-Host 'SELFTEST OK' }
