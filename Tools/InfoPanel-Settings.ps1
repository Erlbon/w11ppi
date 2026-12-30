<#
  InfoPanel-Settings.ps1 - a small window for the info panel's look (theme, corner, fonts, colours, rows, refresh). It writes
  %ProgramData%\W11PPI\overlay.json (the file stays the real settings; docs\tweaks.md lists its keys) and Apply redraws the panel
  for this account at once. The same look as the deploy wizard: it uses the wizard's theme and helpers.
      powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File Tools\InfoPanel-Settings.ps1   (or double-click InfoPanel-Settings.cmd)
      -SelfTest        drives the window without showing it and saves into a temporary file
      -SnapshotDir D   renders the window to a PNG in D (layout check)
  Saving needs administrator rights (the file is in ProgramData); the window asks for them when it starts.
  Keep this file ASCII only (Windows PowerShell 5.1 reads BOM-less files as ANSI).
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',
    [switch]$SelfTest,
    [string]$SnapshotDir = '',
    [ValidateSet('auto', 'light', 'dark')][string]$Theme = 'auto'
)
$ErrorActionPreference = 'Stop'
$DeployDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'Deploy'
$WizardDir = Join-Path $DeployDir 'Wizard'
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'Start the window with powershell.exe -STA.' }
$testRun = $SelfTest -or $SnapshotDir
if (-not $ConfigPath -and $testRun) { throw 'Give -ConfigPath with -SelfTest or -SnapshotDir (a test never writes the real settings).' }
if (-not $ConfigPath) { $ConfigPath = Join-Path $env:ProgramData 'W11PPI\overlay.json' }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $testRun) {
    # ProgramData\W11PPI is only writable for administrators: start again elevated (UAC asks)
    Start-Process powershell.exe -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -STA -File "{0}" -ConfigPath "{1}" -Theme {2}' -f $PSCommandPath, $ConfigPath, $Theme)
    exit 0
}

Add-Type -AssemblyName System.Drawing
. (Join-Path $WizardDir 'Ui.ps1')              # Read-Xaml, Register-Controls, Set-Items, Set-Check, Test-Ticked, Show-Msg, Add-ToGrid
. (Join-Path $WizardDir 'Theme.ps1')           # the light and dark palettes
. (Join-Path $DeployDir 'Wallpaper-Lib.ps1')   # Register-UserSignInTask
. (Join-Path $DeployDir 'InfoPanel-Lib.ps1')   # themes, defaults, Save-InfoPanelSettings, Register-InfoPanelTask

$ThemeNames = [ordered]@{ classic = 'Classic'; northern = 'Northern lights'; light = 'Light' }
$Corners = [ordered]@{ bottomright = 'Bottom right'; bottomleft = 'Bottom left'; topright = 'Top right'; topleft = 'Top left' }
$ColorRows = [ordered]@{ title = 'Title (computer name)'; accent = 'Accent bar'; label = 'Labels'; text = 'Values'; warn = 'Warning rows'; bad = 'Problem rows'; background = 'Panel background' }
$Fonts = @((New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object { $_.Name })

$Window = Read-Xaml (Join-Path $PSScriptRoot 'InfoPanel\Settings.xaml')
$ThemeDict = Read-Xaml (Join-Path $WizardDir 'Theme.xaml')
[void]$Window.Resources.MergedDictionaries.Add($ThemeDict)
Register-Controls $Window 'cmbTheme', 'cmbCorner', 'cmbFont', 'cmbValueFont', 'txtSize', 'txtOpacity', 'gridColors', 'btnReset', 'pnlRows', 'txtRefresh', 'btnClose', 'btnTheme', 'btnApply', 'lblMode'
Set-Theme $(if ($Theme -eq 'auto') { Get-SystemTheme } else { $Theme })
$Window.Add_SourceInitialized({ Set-TitleBarTheme ($ThemeName -eq 'dark') })

# ------------------------------------------------------------------ the colour rows and the row ticks, built from the lists
$script:ColorBox = @{}; $script:Swatch = @{}
[void]$Ctl.gridColors.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = [System.Windows.GridLength]::new(170) }))
[void]$Ctl.gridColors.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = [System.Windows.GridLength]::Auto }))
[void]$Ctl.gridColors.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = [System.Windows.GridLength]::Auto }))
$i = 0
foreach ($k in $ColorRows.Keys) {
    [void]$Ctl.gridColors.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition))
    $lbl = New-Object System.Windows.Controls.TextBlock -Property @{ Text = $ColorRows[$k]; VerticalAlignment = 'Center' }
    $sw = New-Object System.Windows.Controls.Button -Property @{ MinWidth = 40; Width = 40; Height = 24; Padding = (New-Thickness 0 0 0 0); ToolTip = 'Pick a colour'; Tag = $k }
    $tb = New-Object System.Windows.Controls.TextBox -Property @{ Width = 90; Tag = $k }
    $sw.Add_Click({ param($s) Select-PanelColor $s.Tag })
    $tb.Add_TextChanged({ param($s) Update-Swatch $s.Tag })
    Add-ToGrid $Ctl.gridColors $lbl $i 0; Add-ToGrid $Ctl.gridColors $sw $i 1; Add-ToGrid $Ctl.gridColors $tb $i 2
    $script:ColorBox[$k] = $tb; $script:Swatch[$k] = $sw
    $i++
}
$script:RowBox = [ordered]@{}
foreach ($r in Get-InfoPanelRowNames) {
    $cb = New-Object System.Windows.Controls.CheckBox -Property @{ Content = $r; Width = 180; Margin = (New-Thickness 0 2 0 2) }
    [void]$Ctl.pnlRows.Children.Add($cb)
    $script:RowBox[$r] = $cb
}

function Update-Swatch {
    param([string]$Key)
    $hex = $script:ColorBox[$Key].Text.Trim()
    $script:Swatch[$Key].Background = $(if ($hex -match '^#?[0-9A-Fa-f]{6}$') {
        [System.Windows.Media.SolidColorBrush]::new([System.Windows.Media.ColorConverter]::ConvertFromString('#' + $hex.TrimStart('#')))
    } else { $null })
}

function Select-PanelColor {
    param([string]$Key)
    $d = New-Object System.Windows.Forms.ColorDialog
    $d.FullOpen = $true
    $c = ConvertTo-PanelColor $script:ColorBox[$Key].Text '#FFFFFF'
    $d.Color = $c
    if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $script:ColorBox[$Key].Text = '#{0:X2}{1:X2}{2:X2}' -f $d.Color.R, $d.Color.G, $d.Color.B }
}

function Get-ComboKey { param($Combo, $Map) @($Map.Keys)[$Combo.SelectedIndex] }

function Show-Style {
    # Fills the font, size, opacity and colour fields from a style (Get-InfoPanelStyle).
    param($Style)
    $script:Loading = $true
    try {
        foreach ($p in @(@($Ctl.cmbFont, $Style.font), @($Ctl.cmbValueFont, $Style.value_font))) {
            $f = [string]$p[1]
            if (-not $p[0].Items.Contains($f)) { [void]$p[0].Items.Add($f) }   # a font this machine lacks (the panel falls back to a standard one)
            $p[0].SelectedItem = $f
        }
        $Ctl.txtOpacity.Text = [string]$Style.opacity
        foreach ($k in $ColorRows.Keys) { $script:ColorBox[$k].Text = [string]$Style[$k] }
    } finally { $script:Loading = $false }
}

function Show-Settings {
    $s = Read-InfoPanelSettings $ConfigPath
    $t = [string]$s.theme; if (-not $ThemeNames.Contains($t)) { $t = 'classic' }
    $script:Loading = $true
    $Ctl.cmbTheme.SelectedIndex = @($ThemeNames.Keys).IndexOf($t)
    $c = [string]$s.corner; if (-not $Corners.Contains($c)) { $c = 'bottomright' }
    $Ctl.cmbCorner.SelectedIndex = @($Corners.Keys).IndexOf($c)
    $script:Loading = $false
    $Ctl.txtSize.Text = [string]$s.size
    $Ctl.txtRefresh.Text = [string]$s.refresh_minutes
    $hidden = @($s.hide_rows | ForEach-Object { [string]$_ })
    foreach ($r in $script:RowBox.Keys) { Set-Check $script:RowBox[$r] ($hidden -notcontains $r) }
    Show-Style (Get-InfoPanelStyle $s)
    $script:Settings = $s
    $Ctl.lblMode.Text = $(if (-not (Test-Path $ConfigPath)) { 'Not installed yet: run Install-InfoPanel.ps1 first. Apply writes the settings anyway.' } else { '' })
}

function Get-FormSettings {
    # The window's values as settings, or a list of problems (strings) when a field is wrong.
    $bad = @()
    $n = 0
    if (-not [int]::TryParse($Ctl.txtSize.Text.Trim(), [ref]$n) -or $n -lt 6 -or $n -gt 72) { $bad += 'Text size must be a whole number from 6 to 72.' } else { $size = $n }
    if (-not [int]::TryParse($Ctl.txtOpacity.Text.Trim(), [ref]$n) -or $n -lt 0 -or $n -gt 100) { $bad += 'Panel opacity must be 0 to 100.' } else { $opacity = $n }
    if (-not [int]::TryParse($Ctl.txtRefresh.Text.Trim(), [ref]$n) -or $n -lt 1 -or $n -gt 1440) { $bad += 'Refresh must be 1 to 1440 minutes.' } else { $refresh = $n }
    foreach ($k in $ColorRows.Keys) { if ($script:ColorBox[$k].Text.Trim() -notmatch '^#?[0-9A-Fa-f]{6}$') { $bad += ('{0}: a colour is #RRGGBB, for example #5EEAC4.' -f $ColorRows[$k]) } }
    $fontL = [string]$Ctl.cmbFont.SelectedItem; $fontV = [string]$Ctl.cmbValueFont.SelectedItem
    if (-not $fontL.Trim() -or -not $fontV.Trim()) { $bad += 'Pick both fonts.' }
    if ($bad.Count) { return ,$bad }
    $s = [ordered]@{}
    foreach ($k in $script:Settings.Keys) { $s[$k] = $script:Settings[$k] }   # keys the window does not show stay as they are
    $s.theme = Get-ComboKey $Ctl.cmbTheme $ThemeNames
    $s.corner = Get-ComboKey $Ctl.cmbCorner $Corners
    $s.size = $size; $s.refresh_minutes = $refresh; $s.opacity = $opacity
    $s.font = $fontL.Trim(); $s.value_font = $fontV.Trim()
    foreach ($k in $ColorRows.Keys) { $s[$k] = '#' + $script:ColorBox[$k].Text.Trim().TrimStart('#').ToUpper() }
    $s.hide_rows = @($script:RowBox.Keys | Where-Object { -not (Test-Ticked $script:RowBox[$_]) })
    $s
}

function Invoke-Apply {
    $s = Get-FormSettings
    if ($s -is [array]) { $Ctl.lblMode.Text = ($s -join ' '); return $false }
    $dir = Split-Path $ConfigPath -Parent
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $oldMinutes = [int]$script:Settings.refresh_minutes
    Save-InfoPanelSettings $s $ConfigPath
    $script:Settings = Read-InfoPanelSettings $ConfigPath
    $msg = 'Saved.'
    $info = Join-Path $dir 'Show-Info.ps1'
    if (-not $testRun) {
        if ($s.refresh_minutes -ne $oldMinutes -and (Get-ScheduledTask -TaskName (Get-InfoPanelTaskName) -ErrorAction SilentlyContinue)) {
            Register-InfoPanelTask -Dest $dir -Minutes $s.refresh_minutes | Out-Null; $msg += " Refresh every $($s.refresh_minutes) minutes."
        }
        if (Test-Path $info) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $info | Out-Null; $msg += ' The panel is redrawn.' }
    }
    $Ctl.lblMode.Text = $msg
    return $true
}

Set-Items $Ctl.cmbTheme @($ThemeNames.Values)
Set-Items $Ctl.cmbCorner @($Corners.Values)
foreach ($c in $Ctl.cmbFont, $Ctl.cmbValueFont) { Set-Items $c $Fonts -1 }
$Ctl.cmbTheme.Add_SelectionChanged({ if (-not $script:Loading) { Show-Style (Get-InfoPanelThemes)[(Get-ComboKey $Ctl.cmbTheme $ThemeNames)] } })
$Ctl.btnReset.Add_Click({ Show-Style (Get-InfoPanelThemes)[(Get-ComboKey $Ctl.cmbTheme $ThemeNames)] })
$Ctl.btnApply.Add_Click({ [void](Invoke-Apply) })
$Ctl.btnClose.Add_Click({ $Window.Close() })
$Ctl.btnTheme.Add_Click({ Set-Theme $(if ($ThemeName -eq 'dark') { 'light' } else { 'dark' }) })
Show-Settings

# ------------------------------------------------------------------ self-test and snapshot
function Invoke-SelfTest {
    # A theme sets the fields; one changed colour is the only style key saved; a bad colour is refused and nothing is written.
    $hadMine = $script:Settings.Contains('mine')   # check.ps1 puts a key of its own in the file: it must survive
    $Ctl.cmbTheme.SelectedIndex = 1   # northern
    if ($script:ColorBox['title'].Text -ne '#7DFFB8' -or $Ctl.cmbFont.SelectedItem -ne 'Calibri') { throw "self-test: the theme did not fill the fields (title $($script:ColorBox['title'].Text), font $($Ctl.cmbFont.SelectedItem))" }
    $script:ColorBox['text'].Text = '#123456'
    $Ctl.cmbCorner.SelectedIndex = 3   # topleft
    Set-Check $script:RowBox['CPU'] $false
    $Ctl.txtRefresh.Text = '7'
    if (-not (Invoke-Apply)) { throw "self-test: good settings were refused: $($Ctl.lblMode.Text)" }
    $j = Get-Content $ConfigPath -Raw | ConvertFrom-Json
    $styleKeys = @($j.PSObject.Properties.Name | Where-Object { (Get-InfoPanelThemes)['northern'].Contains($_) })
    if ($j.theme -ne 'northern' -or $j.text -ne '#123456' -or ($styleKeys -join ',') -ne 'text' -or $j.corner -ne 'topleft' -or @($j.hide_rows) -notcontains 'CPU' -or $j.refresh_minutes -ne 7 -or ($hadMine -and $j.mine -ne 'kept')) {
        throw "self-test: overlay.json is wrong: $(Get-Content $ConfigPath -Raw)"
    }
    $before = Get-Content $ConfigPath -Raw
    $script:ColorBox['bad'].Text = 'red'
    if (Invoke-Apply) { throw 'self-test: a colour that is not #RRGGBB was accepted' }
    if ((Get-Content $ConfigPath -Raw) -ne $before -or $Ctl.lblMode.Text -notmatch 'Problem rows') { throw "self-test: a refused Apply changed the file or did not say why: $($Ctl.lblMode.Text)" }
    $script:ColorBox['bad'].Text = '#A32D2D'
    $Ctl.btnReset.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    if ($script:ColorBox['text'].Text -ne '#E6F4F1') { throw 'self-test: "use the theme''s colours" did not reset the text colour' }
    Write-Host 'SELFTEST OK'
}

if ($SnapshotDir) {
    Save-PageSnapshots $Window $SnapshotDir @('infopanel-settings') { param($k) } 640 1100   # tall enough to show every card
    exit 0
}
if ($SelfTest) { Invoke-SelfTest; exit 0 }
$wa = [System.Windows.SystemParameters]::WorkArea
$Window.Height = [Math]::Min($Window.Height, $wa.Height - 20)
[void]$Window.ShowDialog()
