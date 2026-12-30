<#
  Build-Usb-Gui.ps1 - the window for Build-Usb.ps1: four steps (Stick, Settings, Contents, Build), the same look as the deploy
  wizard (it uses the wizard's shell, theme and helpers). It only collects choices; the work is done by Build-Usb.ps1 in a
  hidden child process whose output is shown live, so the command line and the window can never disagree.
      powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File Tools\Build-Usb-Gui.ps1      (or double-click Build-Usb-Gui.cmd)
      -SelfTest        drives all four pages without showing the window and builds into a temporary folder
      -SnapshotDir D   renders every page to a PNG in D (layout check); -DemoStick adds two fake sticks to look at
  Keep this file ASCII only (Windows PowerShell 5.1 reads BOM-less files as ANSI).
#>
[CmdletBinding()]
param(
    [switch]$SelfTest,
    [string]$SnapshotDir = '',
    [switch]$DemoStick,
    [string]$Folder = '',            # open with "build into a folder" ticked and this folder filled in (nothing is written to a stick)
    [ValidateSet('auto', 'light', 'dark')][string]$Theme = 'auto'
)
$ErrorActionPreference = 'Stop'
$ToolsDir = $PSScriptRoot
$Project = Split-Path $ToolsDir -Parent
$DeployDir = Join-Path $Project 'Deploy'
$WizardDir = Join-Path $DeployDir 'Wizard'
$PagesDir = Join-Path $ToolsDir 'BuildUsb'
$BuildScript = Join-Path $ToolsDir 'Build-Usb.ps1'
$SettingsFile = Join-Path $ToolsDir 'usb-settings.json'
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'Start the window with powershell.exe -STA.' }

. (Join-Path $WizardDir 'Ui.ps1')       # Read-Xaml, Register-Controls, Set-Items, Select-FolderPath, Save-PageSnapshots ...
. (Join-Path $WizardDir 'Theme.ps1')    # the light and dark palettes
. (Join-Path $ToolsDir 'Usb-Lib.ps1')   # Get-UsbSticks, Get-UsbContents, Find-Rufus, New-AnswerFile (also used by Build-Usb.ps1)

$Steps = @('Stick', 'Settings', 'Contents', 'Build')
$script:index = 0
$script:State = 'idle'           # idle | running | done | failed
$script:Proc = $null
$script:Tmp = @{}
$script:SelectedLetter = ''
$script:Sticks = @()
$script:StickRows = @()

# ------------------------------------------------------------------ window (the wizard's shell, a smaller size)
$Window = Read-Xaml (Join-Path $WizardDir 'Wizard.xaml')
$ThemeDict = Read-Xaml (Join-Path $WizardDir 'Theme.xaml')
[void]$Window.Resources.MergedDictionaries.Add($ThemeDict)
Register-Controls $Window 'stepBar', 'pageHost', 'btnBack', 'btnNext', 'btnTheme', 'lblMode', 'imgLogo', 'lblHeadTitle', 'lblHeadSub'
Set-Theme $(if ($Theme -eq 'auto') { Get-SystemTheme } else { $Theme })
$Window.Add_SourceInitialized({ Set-TitleBarTheme ($ThemeName -eq 'dark') })
$Window.Title = 'W11 Pre-installer: build the stick'
# the wizard's header band says what this window does (it used to show the wizard's own text), with the 1/2 logo
$Ctl.lblHeadTitle.Text = 'Build the stick'
$Ctl.lblHeadSub.Text = 'Puts the answer file and the Deploy folder on a Windows stick: Windows then installs and sets itself up with no questions.'
try {
    $iconDec = [System.Windows.Media.Imaging.BitmapDecoder]::Create([Uri](Join-Path $DeployDir 'Assets\w11ppi-wizard.ico'), 'None', 'OnLoad')
    $bigFrame = @($iconDec.Frames | Sort-Object PixelWidth -Descending)[0]   # the largest size in the file, shown at 64 px
    $Window.Icon = $bigFrame
    $Ctl.imgLogo.Source = $bigFrame
} catch { }
$Window.Width = 900; $Window.Height = 680; $Window.MinWidth = 760; $Window.MinHeight = 560
$Ctl.lblMode.Text = $(if ($SelfTest) { 'Self test: nothing is written to a stick.' } else { '' })

$Pages = @{}
foreach ($s in $Steps) {
    $Pages[$s] = Read-Xaml (Join-Path $PagesDir "Page-$s.xaml")
    $Pages[$s].Visibility = 'Collapsed'
    [void]$Ctl.pageHost.Children.Add($Pages[$s])
}
Register-Controls $Pages.Stick 'stickList', 'lblNoStick', 'ventoyPanel', 'cmbIso', 'btnRefresh', 'btnRufus', 'btnLocate', 'lblRufus', 'chkFolder', 'txtFolder', 'btnFolder'
Register-Controls $Pages.Settings 'cmbUiLang', 'cmbFormats', 'cmbKeyboard', 'cmbZone', 'txtName', 'txtKey', 'btnSaveDefaults', 'lblSaved'
Register-Controls $Pages.Contents 'chkDeploy', 'lblDeploy', 'chkPinget', 'lblPinget', 'chkSetupDrv', 'lblSetupDrv', 'chkReadPc', 'lblReadPc', 'lblDrivers', 'lblRoom', 'cmbRunScript', 'lblRunScript'
Register-Controls $Pages.Build 'txtPlan', 'pbBuild', 'lblStatus', 'txtLog'

$StepViews = @()
for ($i = 0; $i -lt $Steps.Count; $i++) {
    $tb = New-Object System.Windows.Controls.TextBlock -Property @{ Text = ('{0}  {1}' -f ($i + 1), $Steps[$i]); VerticalAlignment = 'Center' }
    $pill = New-Object System.Windows.Controls.Border -Property @{ Child = $tb; Padding = (New-Thickness 14 5 14 5); Margin = (New-Thickness 0 0 6 0); Tag = $i; Cursor = 'Hand' }
    $pill.CornerRadius = New-Object System.Windows.CornerRadius(14)
    $pill.Add_MouseLeftButtonUp({ param($sender, $e) if ($script:State -ne 'running' -and [int]$sender.Tag -lt $script:index) { $script:index = [int]$sender.Tag; Show-Page } })
    [void]$Ctl.stepBar.Children.Add($pill)
    $StepViews += [pscustomobject]@{ Pill = $pill; Text = $tb }
}

# ------------------------------------------------------------------ page 1: the stick
function Set-Dynamic { param($Element, $Property, [string]$Key) $Element.SetResourceReference($Property, $Key) }   # follows the light/dark switch

function Update-Sticks {
    $Ctl.stickList.Children.Clear()
    $script:StickRows = @()
    $script:Sticks = @($(if ($DemoStick) { @([pscustomobject]@{ Letter = 'E'; Label = 'SANDISK'; FileSystem = 'NTFS'; SizeGB = 57.6; FreeGB = 41.2; IsVentoy = $false; Isos = @(); HasWindows = $true },
                [pscustomobject]@{ Letter = 'F'; Label = 'KINGSTON'; FileSystem = 'FAT32'; SizeGB = 14.4; FreeGB = 14.3; IsVentoy = $false; Isos = @(); HasWindows = $false },
                [pscustomobject]@{ Letter = 'G'; Label = 'Ventoy'; FileSystem = 'exFAT'; SizeGB = 118.9; FreeGB = 70.1; IsVentoy = $true; HasWindows = $true
                    Isos = @([pscustomobject]@{ Path = '/Win11_LTSC_26200.iso'; SizeGB = 6.2; IsWindows = $true; HasAnswerFile = $true }, [pscustomobject]@{ Path = '/Linux/ubuntu-24.04.iso'; SizeGB = 5.8; IsWindows = $false; HasAnswerFile = $false }) }) } else { Get-UsbSticks }))
    $Ctl.lblNoStick.Visibility = $(if ($Sticks.Count) { 'Collapsed' } else { 'Visible' })
    foreach ($st in $Sticks) {
        $head = New-Object System.Windows.Controls.TextBlock -Property @{ Text = ('{0}:   {1}   {2} GB   {3}{4}' -f $st.Letter, $(if ($st.Label) { $st.Label } else { '(no label)' }), $st.SizeGB, $st.FileSystem, $(if ($st.IsVentoy) { '   (Ventoy)' } else { '' })); FontWeight = 'SemiBold' }
        $nWin = @(@($st.Isos) | Where-Object { $_.IsWindows -eq $true }).Count; $nAll = @($st.Isos).Count
        $isoWord = $(if ($nAll -eq 1) { '1 ISO file' } else { "$nAll ISO files" })
        $noteText = $(if ($st.IsVentoy) { $(if ($st.HasWindows) { 'Ventoy stick with {0}, {1} of them Windows: pick the Windows ISO below' -f $isoWord, $nWin }
                                           elseif ($nAll) { 'Ventoy stick, but none of its {0} is a Windows installer: copy the Windows ISO onto it first' -f $isoWord }
                                           else { 'Ventoy stick, but no ISO file on it yet: copy the Windows ISO onto it first' }) }
                      elseif ($st.HasWindows) { 'Windows installer found: ready' } else { 'No Windows installer on it yet: write the ISO to it with Rufus first' })
        $note = New-Object System.Windows.Controls.TextBlock -Property @{ Text = $noteText; TextWrapping = 'Wrap' }
        Set-Dynamic $note ([System.Windows.Controls.TextBlock]::ForegroundProperty) $(if ($st.HasWindows) { 'AccentTextBrush' } else { 'DangerBrush' })
        $panel = New-Object System.Windows.Controls.StackPanel
        [void]$panel.Children.Add($head); [void]$panel.Children.Add($note)
        $row = New-Object System.Windows.Controls.Border -Property @{ Child = $panel; Padding = (New-Thickness 12 8 12 8); Margin = (New-Thickness 0 0 0 6); Tag = $st; Cursor = 'Hand' }
        $row.CornerRadius = New-Object System.Windows.CornerRadius(8)
        $row.BorderThickness = New-Thickness 1 1 1 1
        $row.Add_MouseLeftButtonUp({ param($sender, $e) $script:SelectedLetter = $sender.Tag.Letter; $Ctl.chkFolder.IsChecked = $false; Show-StickSelection })
        [void]$Ctl.stickList.Children.Add($row)
        $script:StickRows += $row
    }
    if ($script:SelectedLetter -and @($Sticks | Where-Object { $_.Letter -eq $script:SelectedLetter }).Count -eq 0) { $script:SelectedLetter = '' }
    if (-not $script:SelectedLetter) { $pick = @($Sticks | Where-Object { $_.HasWindows }) | Select-Object -First 1; if ($pick) { $script:SelectedLetter = $pick.Letter } }
    Show-StickSelection
}

function Show-StickSelection {
    foreach ($row in $script:StickRows) {
        $on = ($row.Tag.Letter -eq $script:SelectedLetter -and -not (Test-Ticked $Ctl.chkFolder))
        Set-Dynamic $row ([System.Windows.Controls.Border]::BorderBrushProperty) $(if ($on) { 'AccentBrush' } else { 'LineStrongBrush' })
        Set-Dynamic $row ([System.Windows.Controls.Border]::BackgroundProperty) $(if ($on) { 'AccentSoftBrush' } else { 'CardBrush' })
        $row.BorderThickness = $(if ($on) { New-Thickness 2 2 2 2 } else { New-Thickness 1 1 1 1 })
    }
    # a Ventoy stick: which of its ISO files gets the answer file (the previous choice is kept while the same stick stays selected).
    # Only Windows installers are offered (Linux and other ISOs, and ones that could not be read, never get the answer file);
    # the one an earlier build already gave the answer file says so, and is picked first.
    $st = $(if (Test-Ticked $Ctl.chkFolder) { $null } else { Get-SelectedStick })
    if ($st -and $st.IsVentoy) {
        $Ctl.ventoyPanel.Visibility = 'Visible'
        $win = @(@($st.Isos) | Where-Object { $_.IsWindows -eq $true })
        $prev = $(if ($Ctl.cmbIso.Items.Count -gt 0) { Get-ComboCode $Ctl.cmbIso } else { '' })
        if ($prev -and @($win | Where-Object { $_.Path -eq $prev }).Count -eq 0) { $prev = '' }   # that ISO was on another stick
        if (-not $prev) { $prev = [string](@($win | Where-Object { $_.HasAnswerFile }) | Select-Object -First 1).Path }
        $pairs = @($win | ForEach-Object { , @($_.Path, ('{0}   ({1} GB){2}' -f $_.Path, $_.SizeGB, $(if ($_.HasAnswerFile) { '   - has the W11PPI answer file' } else { '' }))) })
        if ($pairs.Count) { Set-CodeCombo $Ctl.cmbIso $pairs $(if ($prev) { $prev } else { $pairs[0][0] }) } else { $Ctl.cmbIso.Items.Clear(); $Ctl.cmbIso.Tag = @() }
    } else { $Ctl.ventoyPanel.Visibility = 'Collapsed' }
}

function Get-SelectedStick { return @($script:Sticks | Where-Object { $_.Letter -eq $script:SelectedLetter }) | Select-Object -First 1 }

function Initialize-StickPage {
    $script:ShowRufus = {
        $rf = Find-Rufus
        Set-LinkedText $Ctl.lblRufus $(if ($rf) { "Using: $rf" } else { 'Rufus was not found. If you have it, press Locate Rufus; otherwise it is one portable exe (https://rufus.ie, or winget install Rufus.Rufus).' })
        $Ctl.btnRufus.Content = $(if ($rf) { 'Open Rufus' } else { 'Get Rufus' })
    }
    & $script:ShowRufus
    $Ctl.btnRufus.Add_Click({ $r = Find-Rufus; if ($r) { Start-Process -FilePath $r } else { Start-Process 'https://rufus.ie' } })
    $Ctl.btnLocate.Add_Click({
        # no search of the disk: the user points at the exe once and the path is remembered (per user, outside the repo)
        $f = Select-FilePath 'Rufus (rufus*.exe)|rufus*.exe|Programs (*.exe)|*.exe' (Join-Path $env:USERPROFILE 'Downloads')
        if (-not $f) { return }
        if (Save-RufusPath $f) { & $script:ShowRufus } else { Show-Msg "That file does not look like Rufus: $f" }
    })
    $Ctl.btnRefresh.Add_Click({ Update-Sticks })
    $Ctl.chkFolder.Add_Click({ Show-StickSelection })
    $Ctl.btnFolder.Add_Click({ $f = Select-FolderPath; if ($f) { $Ctl.txtFolder.Text = $f; $Ctl.chkFolder.IsChecked = $true; Show-StickSelection } })
    $Window.Add_Activated({ if ($script:index -eq 0 -and $script:State -ne 'running') { Update-Sticks } })   # back from Rufus: look again
    Update-Sticks
}

function Test-StickPage {
    if (Test-Ticked $Ctl.chkFolder) {
        if (-not $Ctl.txtFolder.Text.Trim()) { return 'Pick a folder, or untick "Build into a folder" and pick a stick.' }
        return $null
    }
    $st = Get-SelectedStick
    if (-not $st) { return 'Pick a stick. If yours is not listed, plug it in and press Refresh.' }
    if ($st.IsVentoy) {
        if ($Ctl.cmbIso.Items.Count -eq 0 -or -not (Get-ComboCode $Ctl.cmbIso)) { return $(if (@($st.Isos).Count) { "$($st.Letter): is a Ventoy stick, but none of its ISO files is a Windows installer. Copy the Windows ISO onto it, then press Refresh." } else { "$($st.Letter): is a Ventoy stick with no ISO file on it. Copy the Windows ISO onto it, then press Refresh." }) }
        return $null
    }
    if (-not $st.HasWindows) { return "$($st.Letter): has no Windows installer on it. Write the Windows ISO to it with Rufus first (Open Rufus), then press Refresh." }
    return $null
}

function Get-TargetArgs {
    if (Test-Ticked $Ctl.chkFolder) { return @('-Out', ('"{0}"' -f $Ctl.txtFolder.Text.Trim())) }
    $st = Get-SelectedStick
    if ($st -and $st.IsVentoy) { return @('-Usb', ('{0}:' -f $script:SelectedLetter), '-VentoyIso', ('"{0}"' -f (Get-ComboCode $Ctl.cmbIso))) }
    return @('-Usb', ('{0}:' -f $script:SelectedLetter))
}

# ------------------------------------------------------------------ page 2: the settings
function Set-CodeCombo {
    # $Pairs = @(@(code, text), ...). The code of the chosen line is kept next to the combo (Tag), the text is what is shown.
    # A current value that is not in the list is added, so a custom entry in usb-settings.json is not lost.
    param($Combo, $Pairs, [string]$Current)
    $codes = @($Pairs | ForEach-Object { $_[0] }); $texts = @($Pairs | ForEach-Object { $_[1] })
    $idx = [array]::IndexOf($codes, $Current)
    if ($idx -lt 0 -and $Current) { $codes += $Current; $texts += $Current; $idx = $codes.Count - 1 }
    Set-Items $Combo $texts ([Math]::Max(0, $idx))
    $Combo.Tag = $codes
}
function Get-ComboCode { param($Combo) return [string]@($Combo.Tag)[$Combo.SelectedIndex] }

function Initialize-SettingsPage {
    $d = Get-Content $SettingsFile -Raw | ConvertFrom-Json
    $cult = { param($c) '{0}   {1}' -f $c, ([System.Globalization.CultureInfo]::GetCultureInfo($c).EnglishName) }
    $langs = @('en-US', 'en-GB', 'nb-NO', 'nn-NO', 'sv-SE', 'da-DK', 'fi-FI', 'de-DE', 'fr-FR', 'nl-NL', 'es-ES', 'it-IT', 'pl-PL', 'pt-PT')
    Set-CodeCombo $Ctl.cmbUiLang @($langs | ForEach-Object { , @($_, (& $cult $_)) }) $d.ui_language
    Set-CodeCombo $Ctl.cmbFormats @($langs | ForEach-Object { , @($_, (& $cult $_)) }) $d.user_locale
    $kb = @(@('0414:00000414', 'Norwegian'), @('0409:00000409', 'US'), @('0809:00000809', 'United Kingdom'), @('041D:0000041D', 'Swedish'), @('0406:00000406', 'Danish'),
            @('040B:0000040B', 'Finnish'), @('0407:00000407', 'German'), @('040C:0000040C', 'French'), @('0413:00000413', 'Dutch'), @('040A:0000040A', 'Spanish'), @('0410:00000410', 'Italian'), @('0415:00000415', 'Polish'))
    Set-CodeCombo $Ctl.cmbKeyboard @($kb | ForEach-Object { , @($_[0], ('{0}   ({1})' -f $_[1], $_[0])) }) $d.keyboard
    Set-CodeCombo $Ctl.cmbZone @([TimeZoneInfo]::GetSystemTimeZones() | ForEach-Object { , @($_.Id, $_.DisplayName) }) $d.time_zone
    $Ctl.txtName.Text = [string]$d.computer_name
    $Ctl.txtKey.Text = [string]$d.product_key
    $Ctl.btnSaveDefaults.Add_Click({
        try { Get-UsbSettings | ConvertTo-Json | Set-Content -Path $SettingsFile -Encoding ASCII; $Ctl.lblSaved.Text = '  Saved to Tools\usb-settings.json' }
        catch { $Ctl.lblSaved.Text = '  Could not save: ' + $_.Exception.Message }
    })
}

function Get-UsbSettings {
    return [pscustomobject]@{
        ui_language = (Get-ComboCode $Ctl.cmbUiLang); system_locale = (Get-ComboCode $Ctl.cmbFormats); user_locale = (Get-ComboCode $Ctl.cmbFormats)
        keyboard = (Get-ComboCode $Ctl.cmbKeyboard); time_zone = (Get-ComboCode $Ctl.cmbZone)
        product_key = $Ctl.txtKey.Text.Trim(); computer_name = $Ctl.txtName.Text.Trim()
    }
}

function Test-SettingsPage {
    # the same checks Build-Usb.ps1 makes: write the answer file once to a scratch file and report why it was refused
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('w11ppi-check-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.xml')
    try { New-AnswerFile (Join-Path $Project 'autounattend.xml') (Get-UsbSettings) $tmp; return $null }
    catch { return [string]$_.Exception.Message }
    finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
}

# ------------------------------------------------------------------ page 3: the contents
function Initialize-ContentsPage {
    Set-Check $Ctl.chkPinget $true
    Set-Check $Ctl.chkSetupDrv $true
    $script:ReadPcTouched = $false
    $Ctl.chkReadPc.Add_Click({ $script:ReadPcTouched = $true })
}

function Update-ReadPcChoice {
    # "This PC's users and programs" is ticked when the new install gets this PC's own name (this PC is being reinstalled),
    # otherwise not; the line under it names both PCs, so a replacement is easy to spot. A tick you set or took off yourself stays.
    param([string]$ThisPc = $env:COMPUTERNAME)
    $new = $Ctl.txtName.Text.Trim()
    $same = ($new -and $new -ne '*' -and $new -ieq $ThisPc)
    if (-not $script:ReadPcTouched) { Set-Check $Ctl.chkReadPc $same }
    $Ctl.lblReadPc.Text = $(if ($same) { "The new install is called $new, like this PC, so it is ticked. The wizard on the new PC fills in its Users page and ticks its programs from this list. WARNING: this does not save any files. If you install Windows over this PC, all its files are lost. Copy them first: run \w11ppi\Read this PC.cmd on the stick, or make your own backup." }
                            elseif ($new -and $new -ne '*') { "This PC is $ThisPc; the new install is called $new. Tick it if $ThisPc is the PC being replaced. It saves the list of users and programs, not the files." }
                            else { "This PC is $ThisPc; the new install gets a name of its own. Tick it if $ThisPc is the PC being reinstalled or replaced. It saves the list of users and programs, not the files." })
}

function Update-RunScriptChoice {
    # "After the install": leave Presets\default as it is in the project, none (the wizard opens), or one of the exported scripts
    $scripts = @(Get-RunScripts $DeployDir)
    $cur = @($scripts | Where-Object { $_.Where -eq 'default' }) | Select-Object -First 1
    $prev = $(if ($Ctl.cmbRunScript.Items.Count -gt 0) { Get-ComboCode $Ctl.cmbRunScript } else { '' })
    $pairs = @(, @('', ('As it is in the project now: ' + $(if ($cur) { $cur.Name + ' runs by itself' } else { 'nothing, the wizard opens' }))))
    $pairs += , @('none', 'The wizard opens (no script runs by itself)')
    foreach ($s in $scripts) { $pairs += , @($s.Name, ('Run  {0}   (in {1}){2}' -f $s.Name, $s.Where, $(if ($s.HasPassword) { '   - holds a plain-text password' } else { '' }))) }
    Set-CodeCombo $Ctl.cmbRunScript $pairs $prev
    $sel = @($scripts | Where-Object { $_.Name -eq (Get-ComboCode $Ctl.cmbRunScript) }) | Select-Object -First 1
    $withPw = $(if ($sel) { $sel.HasPassword } elseif ((Get-ComboCode $Ctl.cmbRunScript) -eq '' -and $cur) { $cur.HasPassword } else { $false })
    $Ctl.lblRunScript.Text = $(if ($withPw) { 'This script holds an initial password in plain text, and it goes on the stick: keep the stick safe, and change the password after the install (the wallpaper panel reminds you).' } else { '' })
    Set-Dynamic $Ctl.lblRunScript ([System.Windows.Controls.TextBlock]::ForegroundProperty) 'DangerBrush'
}

function Update-ContentsPage {
    Update-RunScriptChoice
    Update-ReadPcChoice
    $c = Get-UsbContents $DeployDir (Join-Path $DeployDir 'Drivers')
    $Ctl.lblDeploy.Text = '{0} files, {1:n1} MB' -f $c.Files.Count, ($c.Bytes / 1MB)
    $Ctl.lblPinget.Text = $(if ($c.PingetPresent) { 'Already downloaded (pinget.exe, about 20 MB, signed by Devolutions).' } else { 'Not downloaded yet: about 8 MB are fetched from github.com/Devolutions/pinget when you build (Tools\Download-Pinget.ps1). Without it the deploy downloads it itself.' })
    $Ctl.lblSetupDrv.Text = $(if ($c.SetupDrivers.Count) { '{0} package(s) from {1} machine folder(s).' -f $c.SetupDrivers.Count, @($c.SetupDrivers | Select-Object -ExpandProperty Machine -Unique).Count } else { 'None collected yet (Tools\Export-Drivers.ps1 makes them).' })
    $dd = Join-Path $DeployDir 'Drivers'
    $lines = @()
    if (Test-Path $dd) {
        foreach ($m in @(Get-ChildItem -Path $dd -Directory)) {
            $n = @(Get-ChildItem -Path $m.FullName -Recurse -Filter '*.inf' -File).Count
            if ($n -eq 0) { continue }
            $who = 'used on every computer'
            $mj = Join-Path $m.FullName 'machine.json'
            if (Test-Path $mj) { try { $j = Get-Content $mj -Raw | ConvertFrom-Json; $who = "only on {0} / {1}" -f $j.board, $j.model } catch { } }
            $lines += ('{0}: {1} driver file(s), {2}' -f $m.Name, $n, $who)
        }
    }
    $Ctl.lblDrivers.Text = $(if ($lines.Count) { $lines -join "`n" } else { 'None yet.' })
    $need = $c.Bytes + $(if ((Test-Ticked $Ctl.chkPinget) -and -not $c.PingetPresent) { 20MB } else { 0 })
    $st = Get-SelectedStick
    $Ctl.lblRoom.Text = $(if ((Test-Ticked $Ctl.chkFolder) -or -not $st) { 'About {0:n0} MB will be written.' -f ($need / 1MB) }
        else { '{0}: has {1:n1} GB free; about {2:n0} MB will be written.{3}' -f $st.Letter, $st.FreeGB, ($need / 1MB), $(if ($st.FreeGB * 1GB -lt ($need + 200MB)) { '  Not enough room.' } else { '' }) })
}

# ------------------------------------------------------------------ page 4: build
function Read-NewText {
    param([string]$Path, [ref]$Offset)
    try {
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        try { [void]$fs.Seek($Offset.Value, 'Begin'); $t = (New-Object IO.StreamReader($fs)).ReadToEnd(); $Offset.Value = $fs.Position; return $t } finally { $fs.Dispose() }
    } catch { return '' }
}

function Get-BuildArgs {
    # the command line for Build-Usb.ps1 from the choices on the pages
    param([string]$SettingsFile, [switch]$Plan)
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $BuildScript)) + @(Get-TargetArgs) + @('-Settings', ('"{0}"' -f $SettingsFile))
    if (-not (Test-Ticked $Ctl.chkPinget)) { $a += '-SkipPinget' }
    if (-not (Test-Ticked $Ctl.chkSetupDrv)) { $a += '-SkipSetupDrivers' }
    $runChoice = Get-ComboCode $Ctl.cmbRunScript
    if ($runChoice) { $a += @('-Preset', $runChoice) }
    if (Test-Ticked $Ctl.chkReadPc) { $a += '-ReadThisPc' }
    if ($Plan) { $a += '-Plan' }
    return $a
}

function New-BuildProcess {
    param([switch]$Plan)
    $script:Tmp.Settings = Join-Path ([IO.Path]::GetTempPath()) ('w11ppi-usb-settings-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.json')
    (Get-UsbSettings | ConvertTo-Json) | Set-Content -Path $script:Tmp.Settings -Encoding ASCII
    $script:Tmp.Out = $script:Tmp.Settings + '.out'; $script:Tmp.Err = $script:Tmp.Settings + '.err'
    $a = @(Get-BuildArgs $script:Tmp.Settings -Plan:$Plan)
    return (Start-Process -FilePath 'powershell.exe' -ArgumentList $a -PassThru -WindowStyle Hidden -RedirectStandardOutput $script:Tmp.Out -RedirectStandardError $script:Tmp.Err)
}

function Show-Plan {
    $Ctl.txtPlan.Text = 'Checking...'
    $Window.Cursor = [System.Windows.Input.Cursors]::Wait
    try {
        $p = New-BuildProcess -Plan
        $null = $p.Handle
        [void]$p.WaitForExit(120000)
        $text = (Get-Content $script:Tmp.Out -Raw -ErrorAction SilentlyContinue) + (Get-Content $script:Tmp.Err -Raw -ErrorAction SilentlyContinue)
        $Ctl.txtPlan.Text = $(if ($text) { $text.Trim() } else { '(no output)' })
    } finally { $Window.Cursor = $null }
}

function Start-Build {
    $script:State = 'running'
    $Ctl.txtLog.Text = ''
    $Ctl.lblStatus.Text = 'Building...'; Set-Dynamic $Ctl.lblStatus ([System.Windows.Controls.TextBlock]::ForegroundProperty) 'TextBrush'
    $Ctl.pbBuild.Visibility = 'Visible'
    $script:Proc = New-BuildProcess
    $null = $script:Proc.Handle
    $script:OffOut = 0; $script:OffErr = 0
    Show-Page
    if (-not $SelfTest) {
        $script:Timer = New-Object System.Windows.Threading.DispatcherTimer
        $script:Timer.Interval = [TimeSpan]::FromMilliseconds(400)
        $script:Timer.Add_Tick({ Update-Build })
        $script:Timer.Start()
    }
}

function Update-Build {
    $t = (Read-NewText $script:Tmp.Out ([ref]$script:OffOut)) + (Read-NewText $script:Tmp.Err ([ref]$script:OffErr))
    if ($t) { $Ctl.txtLog.AppendText($t); $Ctl.txtLog.ScrollToEnd() }
    if ($script:Proc.HasExited) {
        if ($script:Timer) { $script:Timer.Stop() }
        Start-Sleep -Milliseconds 200
        $t = (Read-NewText $script:Tmp.Out ([ref]$script:OffOut)) + (Read-NewText $script:Tmp.Err ([ref]$script:OffErr))
        if ($t) { $Ctl.txtLog.AppendText($t); $Ctl.txtLog.ScrollToEnd() }
        Complete-Build
    }
}

function Complete-Build {
    $ok = ($script:Proc.ExitCode -eq 0)
    $script:State = $(if ($ok) { 'done' } else { 'failed' })
    $Ctl.pbBuild.Visibility = 'Collapsed'
    if ($ok) {
        $vst = $(if (Test-Ticked $Ctl.chkFolder) { $null } else { Get-SelectedStick })
        $Ctl.lblStatus.Text = $(if (Test-Ticked $Ctl.chkFolder) { 'Done. The folder is ready to copy onto a stick that already holds the Windows installer.' }
                               elseif ($vst -and $vst.IsVentoy) { 'Done. Boot from the stick and pick the ISO. Keep the stick plugged in until the first sign-in: the install copies the Deploy folder from it.' }
                               else { 'Done. Eject the stick safely, then boot the machine from it.' })
        Set-Dynamic $Ctl.lblStatus ([System.Windows.Controls.TextBlock]::ForegroundProperty) 'AccentTextBrush'
    } else {
        $Ctl.lblStatus.Text = 'It stopped with an error (see the log below). Go Back to change something, or press Build again.'
        Set-Dynamic $Ctl.lblStatus ([System.Windows.Controls.TextBlock]::ForegroundProperty) 'DangerBrush'
    }
    Show-Page
}

# ------------------------------------------------------------------ steps
function Show-Page {
    for ($k = 0; $k -lt $Steps.Count; $k++) {
        $Pages[$Steps[$k]].Visibility = $(if ($k -eq $script:index) { 'Visible' } else { 'Collapsed' })
        $v = $StepViews[$k]
        if ($k -eq $script:index) { $v.Pill.Background = $Window.FindResource('AccentSoftBrush'); $v.Text.Foreground = $Window.FindResource('AccentTextBrush'); $v.Text.FontWeight = 'SemiBold' }
        else { $v.Pill.Background = [System.Windows.Media.Brushes]::Transparent; $v.Text.Foreground = $(if ($k -lt $script:index) { $Window.FindResource('TextBrush') } else { $Window.FindResource('MutedBrush') }); $v.Text.FontWeight = 'Normal' }
    }
    $busy = ($script:State -eq 'running')
    $Ctl.btnBack.IsEnabled = ($script:index -gt 0 -and -not $busy)
    $Ctl.btnNext.IsEnabled = -not $busy
    $last = ($script:index -eq $Steps.Count - 1)
    $Ctl.btnNext.Content = $(if (-not $last) { 'Next' } elseif ($script:State -eq 'done') { 'Close' } elseif ($busy) { 'Building...' } elseif ($script:State -eq 'failed') { 'Build again' } else { 'Build' })
    if ($script:index -eq 2) { Update-ContentsPage }
    if ($last -and $script:State -eq 'idle') { Show-Plan }
}

function Test-Page {
    $fn = 'Test-{0}Page' -f $Steps[$script:index]
    if (-not (Get-Command $fn -ErrorAction SilentlyContinue)) { return $true }
    $msg = & $fn
    if ($msg) { Show-Msg ([string]$msg); return $false }
    return $true
}

function Invoke-Next {
    if ($script:index -lt $Steps.Count - 1) {
        if (-not (Test-Page)) { return }
        $script:index++; $script:State = 'idle'; Show-Page; return
    }
    switch ($script:State) {
        'running' { return }
        'done' { if (-not $SelfTest) { $Window.Close() } }
        default { Start-Build }
    }
}
function Invoke-Back { if ($script:index -gt 0 -and $script:State -ne 'running') { $script:index--; $script:State = 'idle'; Show-Page } }

$Window.Add_Closed({ foreach ($f in @($script:Tmp.Settings, $script:Tmp.Out, $script:Tmp.Err)) { if ($f) { Remove-Item $f -Force -ErrorAction SilentlyContinue } } })
$Ctl.btnNext.Add_Click({ Invoke-Next })
$Ctl.btnBack.Add_Click({ Invoke-Back })
$Ctl.btnTheme.Add_Click({ Set-Theme $(if ($ThemeName -eq 'dark') { 'light' } else { 'dark' }); Show-Page })

Initialize-StickPage
Initialize-SettingsPage
Initialize-ContentsPage
if ($Folder) { $Ctl.txtFolder.Text = $Folder; $Ctl.chkFolder.IsChecked = $true; Show-StickSelection }
Show-Page

# ------------------------------------------------------------------ self-test and snapshots
function Invoke-SelfTest {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('w11ppi-usbgui-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        # page 1: nothing picked refuses; a folder is accepted
        $Ctl.chkFolder.IsChecked = $false; $script:SelectedLetter = ''; $script:Sticks = @()
        if (-not (Test-StickPage)) { throw 'self-test: page 1 accepted no stick and no folder' }
        # a web address in a hint is a link that opens in the browser, and the text around it stays
        $probe = New-Object System.Windows.Controls.TextBlock
        Set-LinkedText $probe 'one portable exe (https://rufus.ie, or winget)'
        $links = @($probe.Inlines | Where-Object { $_ -is [System.Windows.Documents.Hyperlink] })
        $shown = (New-Object System.Windows.Documents.TextRange($probe.ContentStart, $probe.ContentEnd)).Text   # .Text is empty once a link is in it
        if ($links.Count -ne 1 -or $links[0].NavigateUri.AbsoluteUri -ne 'https://rufus.ie/' -or $shown -ne 'one portable exe (https://rufus.ie, or winget)') { throw "self-test: Set-LinkedText made '$shown' with $($links.Count) link(s)" }
        if (-not (Find-Rufus) -and -not @($Ctl.lblRufus.Inlines | Where-Object { $_ -is [System.Windows.Documents.Hyperlink] })) { throw 'self-test: the Rufus hint has no link to rufus.ie' }
        # a Ventoy stick needs an ISO picked; its target arguments carry the ISO (no real stick is touched: the arguments are only built)
        # another Ventoy stick is picked first: its ISO must not follow to G (it is not on G)
        # only Windows ISOs are offered: G's Linux ISO and its unreadable one are left out of the list
        $iso = { param($p, $w, $a) [pscustomobject]@{ Path = $p; SizeGB = 5; IsWindows = $w; HasAnswerFile = $a } }
        $script:Sticks = @([pscustomobject]@{ Letter = 'H'; Label = 'Ventoy'; FileSystem = 'exFAT'; SizeGB = 60; FreeGB = 30; IsVentoy = $true; HasWindows = $true; Isos = @((& $iso '/OnlyOnH.iso' $true $false)) },
                           [pscustomobject]@{ Letter = 'G'; Label = 'Ventoy'; FileSystem = 'exFAT'; SizeGB = 100; FreeGB = 50; IsVentoy = $true; HasWindows = $true
                               Isos = @((& $iso '/Win.iso' $true $false), (& $iso '/Other.iso' $true $false), (& $iso '/linux.iso' $false $false), (& $iso '/broken.iso' $null $false)) })
        $script:SelectedLetter = 'H'; $Ctl.chkFolder.IsChecked = $false
        Show-StickSelection
        $script:SelectedLetter = 'G'
        Show-StickSelection
        $targ = (Get-TargetArgs) -join ' '
        if ($Ctl.ventoyPanel.Visibility -ne 'Visible' -or $Ctl.cmbIso.Items.Count -ne 2 -or $targ -notmatch '-Usb G: -VentoyIso "/Win.iso"') { throw "self-test: the Ventoy picker or its arguments are wrong: $targ" }
        # the ISO an earlier build gave the answer file is picked first and marked
        $script:Sticks[1].Isos[1].HasAnswerFile = $true
        $Ctl.cmbIso.Items.Clear(); $Ctl.cmbIso.Tag = @(); Show-StickSelection   # a fresh pick (a choice still on the stick is kept)
        $targ = (Get-TargetArgs) -join ' '
        $marked = @($Ctl.cmbIso.Items | Where-Object { [string]$_ -match 'has the W11PPI answer file' }).Count
        if ($targ -notmatch '-VentoyIso "/Other.iso"' -or $marked -ne 1) { throw "self-test: the ISO with the W11PPI answer file is not picked or marked: $targ, marked=$marked" }
        # a Ventoy stick with only a Linux ISO is refused, and says why
        $script:Sticks[1].Isos = @((& $iso '/linux.iso' $false $false)); $script:Sticks[1].HasWindows = $false; Show-StickSelection
        $why = Test-StickPage
        if (-not $why -or $why -notmatch 'none of its ISO files is a Windows installer') { throw "self-test: a Ventoy stick with only a Linux ISO was accepted: $why" }
        $script:Sticks[1].Isos = @(); Show-StickSelection   # G without an ISO
        if (-not (Test-StickPage)) { throw 'self-test: a Ventoy stick without an ISO was accepted' }
        $script:Sticks = @(); $script:SelectedLetter = ''
        $Ctl.chkFolder.IsChecked = $true; $Ctl.txtFolder.Text = $dir; Show-StickSelection
        if (Test-StickPage) { throw 'self-test: page 1 refused a folder' }
        Invoke-Next
        # page 2: a bad product key is refused with the reason, then the real values
        $Ctl.txtKey.Text = '12345'
        if (-not (Test-SettingsPage)) { throw 'self-test: a bad product key was accepted' }
        $Ctl.txtKey.Text = 'M7XTQ-FN8P6-TTKYV-9D4CC-J462D'
        $Ctl.txtName.Text = 'GUITEST1'
        if (Test-SettingsPage) { throw 'self-test: good settings were refused' }
        Invoke-Next
        # page 3: no pinget download in a test; "After the install" offers keep/none, and "none" means no script in Presets\default on the result
        Set-Check $Ctl.chkPinget $false
        Invoke-Next
        if ($Ctl.cmbRunScript.Items.Count -lt 2 -or (Get-ComboCode $Ctl.cmbRunScript) -ne '') { throw 'self-test: the After the install choice is missing or does not start as "as it is"' }
        $Ctl.cmbRunScript.SelectedIndex = 1
        if ((Get-ComboCode $Ctl.cmbRunScript) -ne 'none') { throw 'self-test: the second After the install choice should be none' }
        # "This PC's users and programs" is off for another PC's name, on for this PC's own name, and a tick set by hand stays
        if ((Test-Ticked $Ctl.chkReadPc) -or $Ctl.lblReadPc.Text -notmatch 'GUITEST1') { throw "self-test: Read this PC is ticked for another PC's name, or the line does not name it: $($Ctl.lblReadPc.Text)" }
        Update-ReadPcChoice -ThisPc 'guitest1'
        if (-not (Test-Ticked $Ctl.chkReadPc) -or $Ctl.lblReadPc.Text -notmatch 'like this PC' -or $Ctl.lblReadPc.Text -notmatch 'files are lost') { throw "self-test: Read this PC is not ticked for this PC's own name: $($Ctl.lblReadPc.Text)" }
        if (@(Get-BuildArgs 'probe.json') -notcontains '-ReadThisPc') { throw 'self-test: the tick does not reach Build-Usb.ps1 as -ReadThisPc' }
        $script:ReadPcTouched = $true; Set-Check $Ctl.chkReadPc $false; Update-ReadPcChoice -ThisPc 'guitest1'
        if (Test-Ticked $Ctl.chkReadPc) { throw 'self-test: a tick taken off by hand came back' }
        $script:ReadPcTouched = $false; Update-ReadPcChoice   # back to this PC's real name: off (the build below must not read this PC)
        if (Test-Ticked $Ctl.chkReadPc) { throw 'self-test: Read this PC stayed ticked' }
        $script:index = 2; Invoke-Next   # back on the contents page, on to Build
        if ($script:index -ne 3 -or $Ctl.txtPlan.Text -notmatch 'Answer file') { throw "self-test: the plan is missing on the build page: '$($Ctl.txtPlan.Text)'" }
        Invoke-Next   # Build
        $p = $script:Proc
        while (-not $p.HasExited) { Start-Sleep -Milliseconds 300 }
        Update-Build
        if ($script:State -ne 'done') { throw "self-test: the build did not finish well (state $($script:State)): $($Ctl.txtLog.Text)" }
        $xml = Get-Content (Join-Path $dir 'autounattend.xml') -Raw
        if ($xml -notmatch 'GUITEST1' -or -not (Test-Path (Join-Path $dir 'sources\$OEM$\$1\Deploy\Start-Wizard.ps1'))) { throw 'self-test: the folder lacks the answer file values or the Deploy copy' }
        $defLeft = @(Get-ChildItem (Join-Path $dir 'sources\$OEM$\$1\Deploy\Presets\default') -File -ErrorAction SilentlyContinue).Count
        if ($defLeft -ne 0) { throw "self-test: 'none' was chosen but $defLeft file(s) are in Presets\default on the result" }
        if (-not (Test-Path (Join-Path $dir 'w11ppi\Read this PC.cmd')) -or -not (Test-Path (Join-Path $dir 'w11ppi\runner\Read-ThisPc.ps1'))) { throw 'self-test: the build lacks \w11ppi\Read this PC.cmd or its runner' }
        if (Test-Path (Join-Path $dir 'w11ppi\app-transfer')) { throw 'self-test: this PC was read although the tick was off' }
        Write-Host 'SELFTEST OK'
    } finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($SnapshotDir) {
    $script:SelectedLetter = $(if ($DemoStick) { 'G' } else { '' }); Update-Sticks   # the demo selects the Ventoy stick: the most to look at
    Save-PageSnapshots $Window $SnapshotDir $Steps { param($k) $script:index = $k; Show-Page } 900 680
    exit 0
}
if ($SelfTest) { Invoke-SelfTest; exit 0 }
$wa = [System.Windows.SystemParameters]::WorkArea
$Window.Width = [Math]::Min($Window.Width, $wa.Width - 20); $Window.Height = [Math]::Min($Window.Height, $wa.Height - 20)
[void]$Window.ShowDialog()
