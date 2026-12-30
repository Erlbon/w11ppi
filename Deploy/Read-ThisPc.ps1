<#
  Read-ThisPc.ps1 - "Read this PC": lists the user accounts and the installed programs of this RUNNING Windows and saves them as an
  App Transfer hand-off list on the stick, the same list (format 1, docs\app-transfer-handoff.md) that W11PPI's wizard and the runner
  install from on the new PC. A Windows that is not running (WinPE) is read by Ianitor's App Transfer instead.

  Started by "Read this PC.cmd" at the stick's \w11ppi\. The programs and users are read with no choices (the ticks are
  changed in the wizard). Then the users' files (user data transfer, slice 1): one window, the size view, shows each
  user's folders and the PC's own with their sizes, ticks, the total and the free space where the copy goes, and "Look closer" opens
  WinDirStat (on the stick when Tools\Download-WinDirStat.ps1 fetched it). "Copy" copies the ticked ones with robocopy into the
  hand-off folder (data\<user>\, and <PC>-<date>.data.json beside the program list; docs\app-transfer-handoff.md section 9), read
  from a shadow copy, then checks the copy: with Dossier's "dossier compare --by content" when a dossier.exe is found, else by
  count and size. "Programs only" saves the list without files.
      powershell.exe -NoProfile -ExecutionPolicy Bypass -File \w11ppi\runner\Read-ThisPc.ps1 -Out E:\.
  It asks for administrator rights (the programs installed for a signed-out user sit in that user's own registry file, which only an
  administrator can open; other users' files and the shadow copy need them too). Said no: it reads the rest and says what it could
  not read.
  Programs are matched to W11PPI's catalogue by name, then by Pinget's own match of the installers (needs Pinget beside it in
  Pinget\ and a network; the first run downloads winget's index into a temp folder, removed at the end).

  -Out <drive or folder>  where \w11ppi\app-transfer\<PC>-<date>\ is written (normally the stick)
  -Probe                  print the list instead of saving it (no files)
  -NoPinget               match by the catalogue only
  -NoElevate              do not ask for administrator rights (the checks)
  -NoData                 programs and users only, no window, no files (Tools\Build-Usb.ps1 -ReadThisPc, the checks)
  -Wait                   the administrator copy runs without a window of its own; this one waits for it and prints what it
                          said (Tools\Build-Usb.ps1 -ReadThisPc, so the result lands in the build's log). Implies -NoData.
  Dot-sourced (. .\Read-ThisPc.ps1) it only loads its libraries and defines Show-DataWindow (the checks render it).
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [string]$Out = '',
    [switch]$Probe,
    [switch]$NoPinget,
    [switch]$NoElevate,
    [switch]$PauseAtEnd,          # set when it restarts itself as administrator in a window of its own
    [switch]$Wait,
    [string]$Log = '',            # set for the administrator copy under -Wait: what it says goes to this file
    [string]$Pc = '',
    [switch]$NoData
)
$ErrorActionPreference = 'Stop'
$DeployRoot = $PSScriptRoot
. (Join-Path $DeployRoot 'Common.ps1')
. (Join-Path $DeployRoot 'AppTransfer-Lib.ps1')
. (Join-Path $DeployRoot 'ThisPc-Lib.ps1')
. (Join-Path $DeployRoot 'DataTransfer-Lib.ps1')

function Find-WinDirStat {
    # WinDirStat (GPL-3.0, portable) beside the reader: WinDirStat\WinDirStat.exe, put there by Tools\Download-WinDirStat.ps1 and
    # Tools\Copy-Runner.ps1. $null when it is not there.
    $f = Join-Path $DeployRoot 'WinDirStat\WinDirStat.exe'
    if (Test-Path -LiteralPath $f -PathType Leaf) { return $f }
    return $null
}

function Show-DataWindow {
    # The size view: one line per user and folder with a tick, a size bar and the size; OneDrive folders with a cloud,
    # not tickable; the PC's own folders at the end, unticked; the ticked total against the free space at $Target; "Look closer"
    # opens WinDirStat on the profiles folder. Returns $true for "Copy", $false for "Programs only" or a closed window.
    # The caller dot-sources Wizard\Ui.ps1 and Wizard\Theme.ps1 first. -SnapshotDir renders the window to a PNG and returns $false.
    param($Data, [string]$Target, [string]$SnapshotDir = '')
    $wd = Join-Path $DeployRoot 'Wizard'
    $w = Read-Xaml (Join-Path $wd 'Runner.xaml')
    $script:ThemeDict = Read-Xaml (Join-Path $wd 'Theme.xaml')
    [void]$w.Resources.MergedDictionaries.Add($script:ThemeDict)
    $script:Window = $w
    Register-Controls $w 'imgLogo', 'lblTitle', 'lblSub', 'body', 'btnTheme', 'btnClose', 'btnInstall', 'lblInfo'
    Set-Theme (Get-SystemTheme)
    $w.Add_SourceInitialized({ Set-TitleBarTheme ($script:ThemeName -eq 'dark') })
    $Ctl.btnTheme.Add_Click({ Set-Theme $(if ($script:ThemeName -eq 'dark') { 'light' } else { 'dark' }) })
    try {
        $dec = [System.Windows.Media.Imaging.BitmapDecoder]::Create([Uri](Join-Path $DeployRoot 'Assets\w11ppi-engine.ico'), 'None', 'OnLoad')
        $big = @($dec.Frames | Sort-Object PixelWidth -Descending)[0]
        $w.Icon = $big; $Ctl.imgLogo.Source = $big
    } catch { }
    $w.Title = 'W11PPI - read this PC: files'
    $Ctl.lblTitle.Text = "The files to take from $($Data.Pc)"
    $Ctl.lblSub.Text = "Tick what goes along; the copy goes to $Target. Folders in OneDrive (cloud) are not copied: they come back when the owner signs in to OneDrive on the new PC."
    $Ctl.btnInstall.Content = 'Copy'
    $Ctl.btnClose.Content = 'Programs only'
    $all = @(Get-DtAllItems $Data)
    $max = [double](@($all | ForEach-Object { [double]$_.bytes } | Measure-Object -Maximum).Maximum)
    if ($max -le 0) { $max = 1 }
    $script:DtRows = New-Object System.Collections.ArrayList
    $addHead = {
        param([string]$Text, [string]$Note, [string]$Icon = '')
        if ($Text) {
            # an H heading (Theme.xaml) with its icon: a user's by hand (any name), the others from their text (Ui.ps1)
            $t = New-Object System.Windows.Controls.TextBlock -Property @{ Text = $Text; Margin = (New-Thickness 0 12 0 2) }
            $t.SetResourceReference([System.Windows.FrameworkElement]::StyleProperty, 'H')
            if ($Icon) { [W11ppiUi.Icons]::SetName($t, $Icon) }
            [void]$Ctl.body.Children.Add($t)
        }
        if ($Note) { $n = New-Object System.Windows.Controls.TextBlock -Property @{ Text = $Note; TextWrapping = 'Wrap'; Margin = (New-Thickness 0 0 0 4) }; $n.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'MutedBrush'); [void]$Ctl.body.Children.Add($n) }
    }
    $addRow = {
        param($Item)
        $g = New-Object System.Windows.Controls.Grid -Property @{ Margin = (New-Thickness 0 2 0 2) }
        foreach ($wid in 26, -1, 170, 90) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $(if ($wid -lt 0) { New-Object System.Windows.GridLength(1, 'Star') } else { New-Object System.Windows.GridLength($wid) }); [void]$g.ColumnDefinitions.Add($cd) }
        $cloud = ($Item.kind -eq 'onedrive')
        $box = New-Object System.Windows.Controls.CheckBox -Property @{ IsChecked = [bool]($Item.ticked -and $Item.can_tick); IsEnabled = [bool]$Item.can_tick; VerticalAlignment = 'Center' }
        if ($cloud) { $box = [W11ppiUi.Icons]::NewIcon('cloud', 16, 'AccentTextBrush'); $box.HorizontalAlignment = 'Left' }   # the family's line icon
        Add-ToGrid $g $box 0 0
        $lbl = New-Object System.Windows.Controls.TextBlock -Property @{ Text = $Item.label; TextTrimming = 'CharacterEllipsis'; VerticalAlignment = 'Center'; ToolTip = ($Item.source + $(if ($Item.why -and -not $Item.ticked) { "`n" + $Item.why } else { '' })) }
        $lbl.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $(if ($cloud) { 'MutedBrush' } else { 'TextBrush' }))
        Add-ToGrid $g $lbl 0 1
        $track = New-Object System.Windows.Controls.Border -Property @{ Height = 10; CornerRadius = (New-Object System.Windows.CornerRadius(5)); Margin = (New-Thickness 8 0 8 0); VerticalAlignment = 'Center' }
        $track.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'LineBrush')
        $bar = New-Object System.Windows.Controls.Border -Property @{ Height = 10; CornerRadius = (New-Object System.Windows.CornerRadius(5)); HorizontalAlignment = 'Left'; Width = [Math]::Max(2, 154 * ([double]$Item.bytes / $max)) }
        $bar.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, $(if ($cloud) { 'LineStrongBrush' } else { 'AccentBrush' }))
        $track.Child = $bar
        Add-ToGrid $g $track 0 2
        $sz = New-Object System.Windows.Controls.TextBlock -Property @{ Text = (Format-DtSize $Item.bytes); HorizontalAlignment = 'Right'; VerticalAlignment = 'Center' }
        $sz.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'MutedBrush')
        Add-ToGrid $g $sz 0 3
        [void]$Ctl.body.Children.Add($g)
        if ($box -is [System.Windows.Controls.CheckBox]) { [void]$script:DtRows.Add([pscustomobject]@{ Box = $box; Item = $Item }) }
    }
    foreach ($u in @($Data.Users)) {
        & $addHead ($u.name + $(if ($u.main) { ' (main user)' } else { '' })) ($u.folder + $(if (-not $u.registry_read) { '  -  its own folder settings could not be read (administrator rights?), so the usual places are shown' } else { '' })) 'user'
        foreach ($i in @($u.items)) { & $addRow $i }
        if (-not @($u.items).Count) { & $addHead '' 'Nothing found.' }
    }
    if (@($Data.PcItems).Count) {
        & $addHead "This PC's own folders" 'Folders at the top of the disks and the Public folders, shared by every user. Not ticked: tick the ones that hold somebody''s files.'
        foreach ($i in @($Data.PcItems)) { & $addRow $i }
    }
    $script:DtTarget = $Target
    $script:DtData = $Data
    $update = {
        foreach ($r in $script:DtRows) { $r.Item.ticked = [bool]$r.Box.IsChecked }
        $t = Get-DtTotals $script:DtData $script:DtTarget
        $Ctl.lblInfo.Text = ('Ticked: {0} in {1:n0} files.  Free at {2}: {3}.' -f (Format-DtSize $t.Bytes), $t.Files, ([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($script:DtTarget))), $(if ($t.Free -ge 0) { Format-DtSize $t.Free } else { 'unknown' })) + $(if (-not $t.Fits) { '  It does not fit: untick some, or use a bigger stick or disk.' } else { '' })
        $Ctl.lblInfo.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $(if ($t.Fits) { 'MutedBrush' } else { 'WarnBrush' }))   # a warning is amber
        $Ctl.btnInstall.IsEnabled = ($t.Fits -and $t.Count -gt 0)
    }
    foreach ($r in $script:DtRows) { $r.Box.Add_Click($update) }
    & $update
    $look = New-Object System.Windows.Controls.Button -Property @{ Content = 'Look closer...'; Padding = (New-Thickness 18 6 18 6); Margin = (New-Thickness 8 0 0 0) }
    $wds = Find-WinDirStat
    $script:DtLookAt = $(if (@($Data.Users).Count) { Split-Path ([string]@($Data.Users)[0].folder) } else { $env:SystemDrive + '\' })
    if ($wds) { $look.ToolTip = "WinDirStat shows what fills $($script:DtLookAt), file by file"; $script:DtWds = $wds; $look.Add_Click({ try { Start-Process -FilePath $script:DtWds -ArgumentList ('"{0}"' -f $script:DtLookAt.TrimEnd('\')) } catch { Show-Msg "WinDirStat did not start: $($_.Exception.Message)" } }) }
    else { $look.IsEnabled = $false; $look.ToolTip = 'WinDirStat is not on this stick (Tools\Download-WinDirStat.ps1 puts it there)' }
    $Ctl.btnInstall.Parent.Children.Insert(0, $look)
    if ($SnapshotDir) { Save-PageSnapshots $w $SnapshotDir @('read-files') { param($k) } 900 640; return $false }
    $script:DtGo = $false
    $Ctl.btnInstall.Add_Click({ $script:DtGo = $true; $script:Window.Close() })
    $Ctl.btnClose.Add_Click({ $script:Window.Close() })
    [void]$w.ShowDialog()
    return [bool]$script:DtGo
}

if ($MyInvocation.InvocationName -eq '.') { return }
if ($Wait -or $Log) { $NoData = $true }   # no window of its own: the files are copied by "Read this PC.cmd" itself

function Exit-Reader([int]$Code) {
    if ($Log) { try { Stop-Transcript | Out-Null } catch { } }
    if ($PauseAtEnd) { Write-Host ''; [void](Read-Host 'Press Enter to close') }
    exit $Code
}
if ($Log) { try { Start-Transcript -LiteralPath $Log -Force | Out-Null } catch { } }

if (-not $Out -and -not $Probe) { Write-Host 'Read-ThisPc.ps1: say where to save the list (-Out <drive>), or -Probe to print it.' -ForegroundColor Red; exit 1 }

# ------------------------------------------------------------------ administrator rights
if (-not $NoElevate -and -not (Test-ThisPcAdmin)) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath), '-PauseAtEnd')
    if ($Out) { $a += @('-Out', ('"{0}"' -f ($Out.TrimEnd('\') + '\.'))) }
    if ($Probe) { $a += '-Probe' }
    if ($NoPinget) { $a += '-NoPinget' }
    if ($NoData) { $a += '-NoData' }
    if ($Pc) { $a += @('-Pc', ('"{0}"' -f $Pc)) }
    Write-Host 'Asking for administrator rights...'
    if ($Wait) {
        # no window of its own: the administrator copy writes what it says to a file, and this copy prints it
        $waitLog = Join-Path ([IO.Path]::GetTempPath()) ('W11PPI-read-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.log')
        $a = @($a | Where-Object { $_ -ne '-PauseAtEnd' }) + @('-Log', ('"{0}"' -f $waitLog))
        $p = $null
        try { $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $a -Verb RunAs -WindowStyle Hidden -PassThru -Wait } catch { }
        if ($p) {
            Get-ThisPcTranscriptBody $waitLog | ForEach-Object { Write-Host $_ }
            Remove-Item -LiteralPath $waitLog -Force -ErrorAction SilentlyContinue
            exit $p.ExitCode
        }
        Write-Host 'No administrator rights: the programs installed for users who are signed out are not read.' -ForegroundColor Yellow
    } else {
        try { Start-Process -FilePath 'powershell.exe' -ArgumentList $a -Verb RunAs; Write-Host 'The result is shown in the new window.'; exit 0 }
        catch { Write-Host 'No administrator rights: the programs installed for users who are signed out are not read.' -ForegroundColor Yellow }
    }
}

# ------------------------------------------------------------------ read, match, save
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('W11PPI-read-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
$code = 0
try {
    Write-Host 'Reading this PC...'
    $read = Read-ThisPc -Pc $(if ($Pc) { $Pc } else { $env:COMPUTERNAME })
    $cfg = [pscustomobject]@{}
    try { Import-Catalog $cfg $DeployRoot } catch { Write-Host "W11PPI's catalogue could not be read: $($_.Exception.Message)" -ForegroundColor Yellow }
    $map = @{}
    $pinget = $(if ($NoPinget) { $null } else { Find-Pinget $DeployRoot })
    if ($pinget) {
        Write-Host 'Asking Pinget which programs it knows (this can take a minute)...'
        $map = Get-ThisPcPingetMap $pinget (Join-Path $tmp 'pinget')
        if ($map.Count -eq 0) { [void]$read.Notes.Add('Pinget gave no answer (no network?): programs were matched by name only.') }
    }
    $ver = ''
    $vf = Join-Path $DeployRoot 'runner-version.txt'
    if (Test-Path -LiteralPath $vf) { $ver = [string](@(Get-Content -LiteralPath $vf | Where-Object { $_ -match '^commit\s*:' })[0] -replace '^commit\s*:\s*', '') }
    $h = ConvertTo-ThisPcHandoff $read $cfg $map ('W11PPI Read this PC' + $(if ($ver) { ' ' + $ver } else { '' }))
    if ($Probe) {
        ConvertTo-Json -InputObject $h -Depth 20
        Get-ThisPcResultText $read $h '' | ForEach-Object { Write-Host $_ }
    } else {
        $root = [IO.Path]::GetFullPath($Out)
        if (-not (Test-AppTransferDrive $root)) { Write-Host "Note: $root is not a W11PPI or Ianitor stick, so W11PPI's wizard will not find the list there by itself." -ForegroundColor Yellow }
        # the users' files: measured, shown in the size view, copied when "Copy" is pressed
        $data = $null; $copy = $false
        if (-not $NoData) {
            if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA' -or -not [Environment]::UserInteractive) {
                [void]$read.Notes.Add('The users'' files were not shown or copied: no window could be opened here.')
            } else {
                Write-Host 'Measuring the users'' folders (this can take a few minutes on a full disk)...'
                $sw = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').OpenSubKey('SOFTWARE', $false)
                try { $profiles = @(Get-ThisPcProfiles $sw) } finally { $sw.Close() }
                $data = Read-DtData $read $profiles -SkipRoot $root -NoHiveLoad:(-not (Test-ThisPcAdmin))
                foreach ($f in 'Ui', 'Theme') { . (Join-Path $DeployRoot "Wizard\$f.ps1") }
                $copy = Show-DataWindow $data $root
                if (-not $copy) { Write-Host 'Programs only: no files are copied.' }
            }
        }
        $path = Save-ThisPcHandoff $root $h (Get-Date) $read
        if ($copy) {
            $isAdmin = Test-ThisPcAdmin
            $dossier = Find-DtDossier
            Write-Host ('Copying the ticked folders with robocopy{0}, then checking the copy {1}...' -f $(if ($isAdmin) { ' (backup mode, from a shadow copy)' } else { '' }), $(if ($dossier) { "with Dossier ($dossier)" } else { 'by count and size' }))
            $dp = Invoke-DtCopyToHandoff $data (Split-Path $path) ([IO.Path]::GetFileNameWithoutExtension($path)) { param($t) Write-Host $t } -Backup $isAdmin -Shadow $isAdmin -Dossier ([string]$dossier) -WrittenBy ([string]$h.written_by)
            $probs = @(Get-DtCopyProblems ([IO.File]::ReadAllText($dp, [Text.Encoding]::UTF8) | ConvertFrom-Json))
            foreach ($p in $probs) { Write-Host ('  Not complete: ' + $p) -ForegroundColor Yellow }
            Write-ThisPcMoveInCmd (Split-Path $path) $h.from_pc
            $t = Get-DtTotals $data
            Write-Host ('  Files     : {0} in {1:n0} files copied to {2}{3}' -f (Format-DtSize $t.Bytes), $t.Files, (Join-Path (Split-Path $path) 'data'), $(if ($probs.Count) { " ($($probs.Count) not complete, see above)" } else { ', checked' }))
            if ($probs.Count) { $code = 2 }
        }
        Get-ThisPcResultText $read $h $path | ForEach-Object { Write-Host $_ }
    }
} catch {
    Write-Host ('Read this PC failed: ' + $_.Exception.Message) -ForegroundColor Red
    $code = 1
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Exit-Reader $code
