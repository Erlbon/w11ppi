<#
  Show-Progress.ps1 - the engine's progress window ("step 2 of 2", the 2/2 logo; the wizard is step 1 of 2).
  Started by Start-Deploy.ps1 in a process of its own, at the start of every engine run (also after a restart). It only reads: the
  newest deploy-*.log and state.json in the work folder, every two seconds, and shows the ten stages, the step in progress, a
  progress bar, the last log lines and the problems so far. Closing it does not touch the install. A second copy ends at once.

  -SnapshotPath <file.png> renders the window once, from the work folder, to a picture and exits (for tests/check.ps1).
  Keep this file ASCII only: Windows PowerShell 5.1 reads BOM-less files as ANSI.
#>
[CmdletBinding()]
param(
    [string]$WorkDir = '',
    [string]$SnapshotPath = '',
    [ValidateSet('auto', 'light', 'dark')][string]$Theme = 'auto'
)
$ErrorActionPreference = 'Stop'
if (-not $WorkDir) { $WorkDir = Join-Path $PSScriptRoot 'work' }

if (-not $SnapshotPath) {
    # one window is enough: a second copy (the engine starts one per run) ends here
    $created = $false
    $script:Mutex = New-Object System.Threading.Mutex($true, 'Local\W11PPI-Progress', [ref]$created)
    if (-not $created) { exit 0 }
}

$DeployRoot = $PSScriptRoot
$WizardDir = Join-Path $PSScriptRoot 'Wizard'
. (Join-Path $WizardDir 'Ui.ps1')       # WPF helpers (Read-Xaml ...), the same ones the wizard uses
. (Join-Path $WizardDir 'Theme.ps1')    # the light and dark palettes
. (Join-Path $PSScriptRoot 'Progress-Lib.ps1')

$Window = Read-Xaml (Join-Path $WizardDir 'Progress.xaml')
$ThemeDict = Read-Xaml (Join-Path $WizardDir 'Theme.xaml')
[void]$Window.Resources.MergedDictionaries.Add($ThemeDict)
Register-Controls $Window 'imgLogo', 'lblHeading', 'pnlStages', 'lblStep', 'bar', 'lblLog', 'lblProblems', 'pnlProblems'
$Ctl.btnTheme = New-Object System.Windows.Controls.Button   # Set-Theme (Theme.ps1) writes the switch caption into it; this window has no switch
Set-Theme $(if ($Theme -eq 'auto') { Get-SystemTheme } else { $Theme })
$Window.Add_SourceInitialized({ Set-TitleBarTheme ($ThemeName -eq 'dark') })

# the 2/2 logo: the window icon and the picture at the top (the largest size in the icon file)
try {
    $iconDec = [System.Windows.Media.Imaging.BitmapDecoder]::Create([Uri](Join-Path $PSScriptRoot 'Assets\w11ppi-engine.ico'), 'None', 'OnLoad')
    $big = @($iconDec.Frames | Sort-Object PixelWidth -Descending)[0]
    $Window.Icon = $big
    $Ctl.imgLogo.Source = $big
} catch { }

function Update-ProgressWindow {
    $logFile = Get-ChildItem -Path $WorkDir -Filter 'deploy-*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
    $lines = @()
    if ($logFile) { try { $lines = @((Read-SharedText $logFile.FullName) -split "`r?`n" | Select-Object -Last 600) } catch { return } }
    $state = $null
    $statePath = Join-Path $WorkDir 'state.json'
    if (Test-Path $statePath) { try { $state = Read-SharedText $statePath | ConvertFrom-Json } catch { } }
    $v = Get-ProgressView $lines $state -TailCount 14   # as many log lines as the log card holds at the window's size

    $Ctl.lblHeading.Text = $v.Heading
    $Ctl.lblStep.Text = $v.Step
    $Ctl.bar.Value = $v.Percent
    $Ctl.lblLog.Text = ($v.Log -join "`r`n")
    $Ctl.lblProblems.Text = $v.Problems
    $Ctl.pnlProblems.Visibility = $(if ($v.Problems) { 'Visible' } else { 'Collapsed' })

    # the stages as one step bar, like the wizard's: done ones with a tick, the one in progress highlighted, the rest muted
    $Ctl.pnlStages.Children.Clear()
    $n = 0
    foreach ($s in $v.Stages) {
        $n++
        # ten stages in 900 px since the Files stage (user_data): tight pills; the bar wraps in a narrower window (Progress.xaml)
        $pill = New-Object System.Windows.Controls.Border -Property @{ CornerRadius = (New-Object System.Windows.CornerRadius(14)); Padding = (New-Object System.Windows.Thickness(7, 5, 8, 5)); Margin = (New-Object System.Windows.Thickness(0, 1, 1, 1)) }
        $row = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal' }
        $txt = New-Object System.Windows.Controls.TextBlock -Property @{ Text = ('{0} {1}' -f $n, $s.Label); VerticalAlignment = 'Center' }
        switch ($s.State) {
            'done'    { $txt.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush'); $tick = [W11ppiUi.Icons]::NewIcon('check', 13, 'AccentTextBrush'); $tick.Margin = New-Object System.Windows.Thickness(0, 0, 5, 0); [void]$row.Children.Add($tick) }
            'current' { $pill.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'AccentSoftBrush'); $txt.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'AccentTextBrush'); $txt.FontWeight = 'Bold' }
            default   { $txt.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'MutedBrush') }
        }
        [void]$row.Children.Add($txt)
        $pill.Child = $row
        [void]$Ctl.pnlStages.Children.Add($pill)
    }
}

Update-ProgressWindow

if ($SnapshotPath) {
    # render once, without showing the window
    $root = $Window.Content
    $root.Background = $Window.FindResource('BgBrush')
    $w = [int]$Window.Width; $h = [int]$Window.Height
    $root.Measure((New-Object System.Windows.Size($w, $h)))
    $root.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
    $root.UpdateLayout()
    $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($root)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    [void]$enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $fs = [System.IO.File]::Create($SnapshotPath)
    $enc.Save($fs)
    $fs.Close()
    Write-Host "saved $SnapshotPath"
    foreach ($m in (Get-MissingIcons $root)) { Write-Host "NOICON: $m" }   # tests\check.ps1 looks for these lines
    exit 0
}

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(2)
$timer.Add_Tick({ try { Update-ProgressWindow } catch { } })   # a window that cannot refresh once must not take the install down with it
$timer.Start()
[void]$Window.ShowDialog()
