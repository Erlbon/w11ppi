# Engine\Desktop.ps1 - the desktop stage: Default-profile settings, wallpaper rotator, info panel.
# Dot-sourced by Start-Deploy.ps1: only function definitions here, no code that runs. The functions use the script's own
# variables ($Config, $DryRun, $WorkDir, $Failures, ...) and $DeployRoot (the Deploy folder), never $PSScriptRoot, which in a
# dot-sourced file is this folder. Keep this file ASCII only.

function Install-WallpaperRotator {
    # Copies Rotate-Wallpaper.ps1 + rotator.json to ProgramData and registers a scheduled task for every
    # user (at sign-in, then every N hours). The wallpaper must be set in the user's own session, hence a task.
    $r = Get-Opt (Get-Opt $Config 'desktop' $null) 'rotator' $null
    if (-not $r -or -not (Get-Opt $r 'enabled' $false)) { Write-Log 'wallpaper rotator off'; return }
    $src = Get-Opt $r 'sources' $null
    $sources = @('chromecast', 'art', 'bing', 'folder' | Where-Object { Get-Opt $src $_ $false })
    if ($sources.Count -eq 0) { Write-Log 'wallpaper rotator has no sources ticked'; return }
    $hours = [int](Get-Opt $r 'interval_hours' 6)
    $dest  = Join-Path $env:ProgramData 'W11PPI'
    $folderSrc = [string](Get-Opt $r 'folder' '')
    $copy = [bool](Get-Opt $r 'copy_folder' $true)
    if ($DryRun) {
        Write-Log ("DRYRUN would install the wallpaper rotator: sources {0}, {1}" -f ($sources -join ', '), $(if ($hours -gt 0) { "every $hours hours" } else { 'at sign-in only' }))
        if ($sources -contains 'folder') { Write-Log ("DRYRUN would {0} the wallpaper folder {1}" -f $(if ($copy) { 'copy' } else { 'use in place' }), $folderSrc) }
        return
    }
    Invoke-Change 'install the wallpaper rotator files' {
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        Copy-Item -Path (Join-Path $DeployRoot 'Rotate-Wallpaper.ps1') -Destination $dest -Force
        Copy-Item -Path (Join-Path $DeployRoot 'Wallpaper-Lib.ps1') -Destination $dest -Force
        $folderUse = $folderSrc
        if ($sources -contains 'folder') {
            $from = $(if ([IO.Path]::IsPathRooted($folderSrc)) { $folderSrc } else { Join-Path $DeployRoot $folderSrc })
            if (-not (Test-Path $from)) { throw "wallpaper folder not found: $from" }
            if ($copy) {
                $folderUse = Join-Path $dest 'Wallpapers'
                & robocopy.exe $from $folderUse /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
                if ($LASTEXITCODE -ge 8) { throw "robocopy exit code $LASTEXITCODE" }
            } else { $folderUse = $from }
        }
        $json = [pscustomobject]@{ sources = $sources; folder = $folderUse; style = [string](Get-Opt (Get-Opt $Config 'desktop' $null) 'wallpaper_style' 'fill') }
        $json | ConvertTo-Json | Set-Content -Path (Join-Path $dest 'rotator.json') -Encoding ASCII
    }
    Invoke-Change 'register the wallpaper rotator task (every user, at sign-in and on a timer)' {
        Register-UserSignInTask -TaskName 'W11PPI-WallpaperRotator' -Script (Join-Path $dest 'Rotate-Wallpaper.ps1') -Every (New-TimeSpan -Hours $hours) -LimitMinutes 10
    }
}

function Install-InfoOverlay {
    # BGInfo-style panel of machine facts drawn on the wallpaper (Show-Info.ps1), refreshed at sign-in and every few minutes.
    # The same code as the standalone Tools\Install-InfoPanel.ps1: InfoPanel-Lib.ps1.
    $d = Get-Opt $Config 'desktop' $null
    if (-not (Get-Opt $d 'info_overlay' $true)) { Write-Log 'info overlay off'; return }
    $mins = [int](Get-Opt $d 'info_refresh_minutes' 10)
    if ($DryRun) { Write-Log "DRYRUN would install the info overlay on the wallpaper (refresh every $mins minutes)"; return }
    $dest = Join-Path $env:ProgramData 'W11PPI'
    Invoke-Change 'install the info overlay files' {
        Install-InfoPanelFiles -SourceDir $DeployRoot -Dest $dest -Settings @{ corner = [string](Get-Opt $d 'info_corner' 'bottomright'); refresh_minutes = $mins }
    }
    Invoke-Change 'register the info overlay task (every user, at sign-in and on a timer)' { Register-InfoPanelTask -Dest $dest -Minutes $mins }
}

function Set-DesktopDefaults {
    # Writes desktop preferences into the Default user profile, so every account created afterwards gets them
    # at first sign-in. Only options set to true are written; false leaves Windows' own default alone.
    $d = Get-Opt $Config 'desktop' $null
    if (-not $d) { Write-Log 'no desktop settings in config'; return }
    $adv  = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    $pers = 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    $entries = New-Object System.Collections.ArrayList
    $add = { param($k, $n, $v, $t) [void]$entries.Add(@{ Key = $k; Name = $n; Value = $v; Type = $t }) }
    if (Get-Opt $d 'dark_mode' $false)            { & $add $pers 'AppsUseLightTheme' 0 'DWord'; & $add $pers 'SystemUsesLightTheme' 0 'DWord' }
    if (Get-Opt $d 'show_file_extensions' $false) { & $add $adv 'HideFileExt' 0 'DWord' }
    if (Get-Opt $d 'show_hidden_files' $false)    { & $add $adv 'Hidden' 1 'DWord' }
    if (Get-Opt $d 'taskbar_left' $false)         { & $add $adv 'TaskbarAl' 0 'DWord' }
    # The per-user value TaskbarDa is protected on current Windows 11 (reg.exe: "Access is denied", seen in a VM run), so the widgets
    # button is switched off with the machine policy "Allow widgets" instead.
    if (Get-Opt $d 'hide_widgets' $false) {
        if ($DryRun) { Write-Log 'DRYRUN would hide the widgets by policy (HKLM\SOFTWARE\Policies\Microsoft\Dsh AllowNewsAndInterests = 0)' }
        else {
            Invoke-Change 'hide the widgets by policy (Allow widgets = off)' {
                $key = 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh'
                if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
                New-ItemProperty -Path $key -Name 'AllowNewsAndInterests' -Value 0 -PropertyType DWord -Force | Out-Null
            }
        }
    }
    if (Get-Opt $d 'hide_task_view' $false)       { & $add $adv 'ShowTaskViewButton' 0 'DWord' }
    # Taskbar behaviours (Settings > Personalization > Taskbar > Taskbar behaviors). TaskbarGlomLevel/MMTaskbarGlomLevel 2 = never
    # combine (main and other screens; widely documented). IconSizePreference 0 = "Show smaller taskbar buttons: Always" and
    # MMTaskbarMode 2 = "show my taskbar apps on: taskbar where window is open" come from community pages that disagree in places:
    # NOT yet confirmed on a 25H2 install.
    if (Get-Opt $d 'taskbar_small_buttons' $false)   { & $add $adv 'IconSizePreference' 0 'DWord' }
    if (Get-Opt $d 'taskbar_never_combine' $false)   { & $add $adv 'TaskbarGlomLevel' 2 'DWord'; & $add $adv 'MMTaskbarGlomLevel' 2 'DWord' }
    if (Get-Opt $d 'taskbar_apps_where_open' $false) { & $add $adv 'MMTaskbarMode' 2 'DWord' }
    if (Get-Opt $d 'classic_context_menu' $false) { & $add 'Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32' '' '' 'String' }
    # folders on Start next to the power button (no list = Windows' own choice); the user can still switch them in Settings
    $folders = @(Get-Opt $d 'start_folders' @() | Where-Object { $_ })
    if ($folders.Count) { & $add 'Software\Microsoft\Windows\CurrentVersion\Start' 'VisiblePlaces' (Get-StartFolderHex $folders) 'Binary' }

    $wall = [string](Get-Opt $d 'wallpaper' '')
    $target = $null
    if ($wall) {
        $wallDir = Join-Path $env:ProgramData 'W11PPI\Wallpaper'
        $src = $(if ([IO.Path]::IsPathRooted($wall)) { $wall } else { Join-Path (Join-Path $DeployRoot 'Wallpapers') $wall })
        $target = Join-Path $wallDir (Split-Path $src -Leaf)
        $styles = @{ fill = @('10', '0'); fit = @('6', '0'); stretch = @('2', '0'); tile = @('0', '1'); center = @('0', '0'); span = @('22', '0') }
        $st = $styles[[string](Get-Opt $d 'wallpaper_style' 'fill')]
        if (-not $st) { $st = $styles['fill'] }
        & $add 'Control Panel\Desktop' 'Wallpaper' $target 'String'
        & $add 'Control Panel\Desktop' 'WallpaperStyle' $st[0] 'String'
        & $add 'Control Panel\Desktop' 'TileWallpaper' $st[1] 'String'
    }
    if ($entries.Count -eq 0) { Write-Log 'no desktop options selected'; return }
    if ($DryRun) {
        foreach ($x in $entries) { Write-Log ("DRYRUN would set Default profile HKCU\{0} {1} = {2}" -f $x.Key, $(if ($x.Name) { $x.Name } else { '(default)' }), $x.Value) }
        if ($wall) { Write-Log "DRYRUN would copy wallpaper $src to $target" }
        return
    }
    if ($wall) {
        Invoke-Change "copy wallpaper to $target" {
            New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
            Copy-Item -Path $src -Destination $target -Force
        }
    }
    Invoke-Change 'desktop settings in the Default profile (for new users)' {
        $hive = Join-Path $env:SystemDrive 'Users\Default\NTUSER.DAT'
        & reg.exe load 'HKU\W11PPIDefault' $hive | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'could not load the Default profile registry hive' }
        try {
            # reg.exe, one entry at a time: it creates missing keys itself and says exactly which entry was refused
            $bad = @()
            foreach ($x in $entries) {
                $full = 'HKU\W11PPIDefault\' + $x.Key
                $regArgs = $(if ($x.Name -eq '') { @('add', $full, '/ve', '/d', [string]$x.Value, '/f') }
                             else { @('add', $full, '/v', $x.Name, '/t', $(switch ($x.Type) { 'DWord' { 'REG_DWORD' } 'Binary' { 'REG_BINARY' } default { 'REG_SZ' } }), '/d', [string]$x.Value, '/f') })
                $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
                $out = (& reg.exe @regArgs 2>&1 | Out-String).Trim()
                $code = $LASTEXITCODE; $ErrorActionPreference = $prev
                if ($code -ne 0) { $bad += ("{0} {1}: {2}" -f $x.Key, $x.Name, $out); Write-Log ("  refused: {0} {1} = {2} ({3})" -f $x.Key, $x.Name, $x.Value, $out) 'ERROR' }
                else { Write-Log ("  set: {0} {1} = {2}" -f $x.Key, $(if ($x.Name) { $x.Name } else { '(default)' }), $x.Value) }
            }
            if ($bad.Count -gt 0) { throw ("{0} Default profile setting(s) refused" -f $bad.Count) }
        } finally {
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            & reg.exe unload 'HKU\W11PPIDefault' | Out-Null
        }
    }
}
