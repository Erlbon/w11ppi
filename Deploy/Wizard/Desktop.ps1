# Desktop.ps1 - appearance defaults, fixed wallpaper, wallpaper rotator.

$script:RotHours = @(0, 1, 3, 6, 12, 24)
$script:RotLabels = @('at sign-in only', 'every hour', 'every 3 hours', 'every 6 hours', 'every 12 hours', 'every 24 hours')
# Start menu folders: tick box -> the name in config.json (desktop.start_folders, see $StartFolderGuids in Common.ps1), in page order
$script:StartFolderBoxes = [ordered]@{ chkSfSettings = 'settings'; chkSfExplorer = 'file_explorer'; chkSfNetwork = 'network'; chkSfDocuments = 'documents'
    chkSfDownloads = 'downloads'; chkSfPictures = 'pictures'; chkSfMusic = 'music'; chkSfVideos = 'videos'; chkSfPersonal = 'personal_folder' }

function Get-StartFolderChoice {
    # the ticked Start folders as config names, in page order
    return @($StartFolderBoxes.Keys | Where-Object { Test-Ticked $Ctl[$_] } | ForEach-Object { $StartFolderBoxes[$_] })
}

function Initialize-DesktopPage {
    Register-Controls $Pages.Desktop (@('chkDark', 'chkExt', 'chkHidden', 'chkLeft', 'chkClassic', 'chkWidgets', 'chkTaskV', 'chkInfo',
        'chkTbSmall', 'chkTbNever', 'chkTbWhere',
        'txtWall', 'btnWall', 'cmbStyle', 'chkRot', 'chkRotCast', 'chkRotArt', 'chkRotBing', 'chkRotFolder', 'txtRotFolder',
        'btnRotFolder', 'chkRotCopy', 'cmbRotInt') + @($StartFolderBoxes.Keys))
    $d = Get-Opt $Config 'desktop' $null
    $sf = @(Get-Opt $d 'start_folders' @())
    foreach ($k in $StartFolderBoxes.Keys) { Set-Check $Ctl[$k] ($sf -contains $StartFolderBoxes[$k]) }
    Set-Check $Ctl.chkDark    ([bool](Get-Opt $d 'dark_mode' $false))
    Set-Check $Ctl.chkExt     ([bool](Get-Opt $d 'show_file_extensions' $true))
    Set-Check $Ctl.chkHidden  ([bool](Get-Opt $d 'show_hidden_files' $false))
    Set-Check $Ctl.chkLeft    ([bool](Get-Opt $d 'taskbar_left' $false))
    Set-Check $Ctl.chkClassic ([bool](Get-Opt $d 'classic_context_menu' $false))
    Set-Check $Ctl.chkWidgets ([bool](Get-Opt $d 'hide_widgets' $false))
    Set-Check $Ctl.chkTaskV   ([bool](Get-Opt $d 'hide_task_view' $false))
    Set-Check $Ctl.chkInfo    ([bool](Get-Opt $d 'info_overlay' $true))
    Set-Check $Ctl.chkTbSmall ([bool](Get-Opt $d 'taskbar_small_buttons' $false))
    Set-Check $Ctl.chkTbNever ([bool](Get-Opt $d 'taskbar_never_combine' $false))
    Set-Check $Ctl.chkTbWhere ([bool](Get-Opt $d 'taskbar_apps_where_open' $false))

    $Ctl.txtWall.Text = [string](Get-Opt $d 'wallpaper' '')
    $styles = @('fill', 'fit', 'stretch', 'tile', 'center', 'span')
    Set-Items $Ctl.cmbStyle $styles ([Math]::Max(0, [array]::IndexOf($styles, [string](Get-Opt $d 'wallpaper_style' 'fill'))))
    $Ctl.btnWall.Add_Click({
        $f = Select-FilePath 'Images (*.jpg;*.jpeg;*.png;*.bmp)|*.jpg;*.jpeg;*.png;*.bmp'
        if ($f) { $Ctl.txtWall.Text = $f }
    })

    $r = Get-Opt $d 'rotator' $null
    $rs = Get-Opt $r 'sources' $null
    Set-Check $Ctl.chkRot       ([bool](Get-Opt $r 'enabled' $false))
    Set-Check $Ctl.chkRotCast   ([bool](Get-Opt $rs 'chromecast' $true))
    Set-Check $Ctl.chkRotArt    ([bool](Get-Opt $rs 'art' $true))
    Set-Check $Ctl.chkRotBing   ([bool](Get-Opt $rs 'bing' $false))
    Set-Check $Ctl.chkRotFolder ([bool](Get-Opt $rs 'folder' $false))
    Set-Check $Ctl.chkRotCopy   ([bool](Get-Opt $r 'copy_folder' $false))
    $Ctl.txtRotFolder.Text = [string](Get-Opt $r 'folder' 'Wallpapers')
    Set-Items $Ctl.cmbRotInt $RotLabels ([Math]::Max(0, [array]::IndexOf($RotHours, [int](Get-Opt $r 'interval_hours' 6))))
    $Ctl.btnRotFolder.Add_Click({
        $f = Select-FolderPath
        if ($f) { $Ctl.txtRotFolder.Text = $f }
    })
}

function Test-DesktopPage {
    $w = $Ctl.txtWall.Text.Trim()
    if ($w -and -not $SelfTest -and -not (Test-Path $w)) { return "The wallpaper file was not found on this machine: $w" }
    if ((Test-Ticked $Ctl.chkRot) -and (Test-Ticked $Ctl.chkRotFolder) -and -not $SelfTest) {
        $rf = $Ctl.txtRotFolder.Text.Trim()
        $full = $(if ([System.IO.Path]::IsPathRooted($rf)) { $rf } else { Join-Path $DeployRoot $rf })
        if (-not $rf -or -not (Test-Path $full)) { return "The wallpaper folder was not found on this machine: $full" }
    }
    return $null
}

function Get-DesktopSummary {
    $l = New-Object System.Collections.ArrayList
    [void]$l.Add('Desktop')
    foreach ($p in @(@('Dark mode', 'chkDark'), @('Show file extensions', 'chkExt'), @('Show hidden files', 'chkHidden'), @('Taskbar on the left', 'chkLeft'),
                     @('Classic right-click menu', 'chkClassic'), @('Hide Widgets button', 'chkWidgets'), @('Hide Task View button', 'chkTaskV'), @('Computer info on the wallpaper', 'chkInfo'),
                     @('Small taskbar buttons', 'chkTbSmall'), @('Never combine taskbar windows', 'chkTbNever'), @('Other screens show only the windows open there', 'chkTbWhere'))) {
        [void]$l.Add((Get-SummaryLine $p[0] $Ctl[$p[1]]))
    }
    $sfNames = @($StartFolderBoxes.Keys | Where-Object { Test-Ticked $Ctl[$_] } | ForEach-Object { [string]$Ctl[$_].Content })
    [void]$l.Add(('  Start menu folders: {0}' -f $(if ($sfNames.Count) { $sfNames -join ', ' } else { "none (Windows' own)" })))
    [void]$l.Add(('  Wallpaper: {0} ({1})' -f $(if ($Ctl.txtWall.Text.Trim()) { $Ctl.txtWall.Text.Trim() } else { 'unchanged' }), $Ctl.cmbStyle.SelectedItem))
    if (Test-Ticked $Ctl.chkRot) {
        $src = @(@('chkRotCast', 'chromecast'), @('chkRotArt', 'art'), @('chkRotBing', 'bing'), @('chkRotFolder', 'folder') |
            Where-Object { Test-Ticked $Ctl[$_[0]] } | ForEach-Object { $_[1] })
        [void]$l.Add(('  Rotator: {0}, {1}' -f ($src -join ' + '), $Ctl.cmbRotInt.SelectedItem))
    } else { [void]$l.Add('  Rotator: off') }
    return @($l)
}

function Set-DesktopConfig {
    param($c)
    $rot = [pscustomobject]@{
        enabled = (Test-Ticked $Ctl.chkRot)
        sources = [pscustomobject]@{ chromecast = (Test-Ticked $Ctl.chkRotCast); art = (Test-Ticked $Ctl.chkRotArt); bing = (Test-Ticked $Ctl.chkRotBing); folder = (Test-Ticked $Ctl.chkRotFolder) }
        folder = $Ctl.txtRotFolder.Text.Trim(); copy_folder = (Test-Ticked $Ctl.chkRotCopy); interval_hours = [int]$RotHours[$Ctl.cmbRotInt.SelectedIndex]
    }
    $desk = [pscustomobject]@{
        dark_mode = (Test-Ticked $Ctl.chkDark); show_file_extensions = (Test-Ticked $Ctl.chkExt); show_hidden_files = (Test-Ticked $Ctl.chkHidden)
        taskbar_left = (Test-Ticked $Ctl.chkLeft); classic_context_menu = (Test-Ticked $Ctl.chkClassic)
        hide_widgets = (Test-Ticked $Ctl.chkWidgets); hide_task_view = (Test-Ticked $Ctl.chkTaskV); info_overlay = (Test-Ticked $Ctl.chkInfo)
        taskbar_small_buttons = (Test-Ticked $Ctl.chkTbSmall); taskbar_never_combine = (Test-Ticked $Ctl.chkTbNever); taskbar_apps_where_open = (Test-Ticked $Ctl.chkTbWhere)
        start_folders = @(Get-StartFolderChoice)
        wallpaper = $Ctl.txtWall.Text.Trim(); wallpaper_style = [string]$Ctl.cmbStyle.SelectedItem; rotator = $rot
    }
    Set-Prop $c 'desktop' $desk
}
