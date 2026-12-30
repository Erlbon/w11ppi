# InfoPanel-Lib.ps1 - the wallpaper info panel (Show-Info.ps1): its default settings, and installing and removing it.
# One copy for every caller: Show-Info.ps1 (the defaults), the deploy engine (Install-InfoOverlay in Engine\Desktop.ps1) and
# the standalone Tools\Install-InfoPanel.ps1. Needs Wallpaper-Lib.ps1 dot-sourced too (the per-user task). ASCII only.

function Get-InfoPanelDefaults {
    # What the panel uses for a setting that overlay.json does not have. The look comes from the theme (Get-InfoPanelThemes).
    [ordered]@{ enabled = $true; theme = 'classic'; corner = 'bottomright'; size = 12; refresh_minutes = 10; hide_rows = @() }
}

function Get-InfoPanelThemes {
    # The looks to start from. Any of these keys in overlay.json overrides the theme's value. Colours are #RRGGBB; opacity is
    # the panel background in percent. classic is the panel as it was first drawn (background alpha 185 then, 73% = 186 now).
    [ordered]@{
        classic  = [ordered]@{ font = 'Segoe UI'; value_font = 'Segoe UI Semibold'; background = '#0C1218'; opacity = 73
                               accent = '#5EEAC4'; title = '#5EEAC4'; label = '#96A5AF'; text = '#F0F4F6'; warn = '#FFC45A'; bad = '#FF6E64' }
        northern = [ordered]@{ font = 'Calibri'; value_font = 'Calibri'; background = '#0D1230'; opacity = 82
                               accent = '#5EEAD4'; title = '#7DFFB8'; label = '#8FA3B8'; text = '#E6F4F1'; warn = '#FFC45A'; bad = '#FF6E64' }
        light    = [ordered]@{ font = 'Segoe UI'; value_font = 'Segoe UI Semibold'; background = '#FFFFFF'; opacity = 85
                               accent = '#0F6E56'; title = '#0F6E56'; label = '#5F5E5A'; text = '#2C2C2A'; warn = '#854F0B'; bad = '#A32D2D' }
    }
}

function Get-InfoPanelStyle {
    # The look to draw with: the chosen theme (classic when unknown), with the style keys the settings hold on top.
    param([System.Collections.IDictionary]$Settings)
    $themes = Get-InfoPanelThemes
    $name = [string]$Settings['theme']
    if (-not $themes.Contains($name)) { $name = 'classic' }
    $st = [ordered]@{}
    foreach ($k in $themes[$name].Keys) {
        $v = $Settings[$k]
        $st[$k] = $(if ($null -ne $v -and "$v" -ne '') { $v } else { $themes[$name][$k] })
    }
    $st
}

function Get-InfoPanelRowNames {
    # Every row label Show-Info.ps1 can draw, in its order (hide_rows takes these; the settings window lists them).
    @('Domain / workgroup', 'Signed in as', 'Windows', 'Up for', 'Network', 'Tailscale', 'Remote Desktop', 'Access guard', 'Passwords',
      'Patch window', 'Unexpected restarts', 'Disk errors', 'Drive health', 'Restart pending', 'Memory', 'CPU', 'Graphics', 'Disks', 'Updated')
}

function ConvertTo-PanelColor {
    # '#RRGGBB' -> System.Drawing.Color with the given alpha; $Fallback ('#RRGGBB') when the text is not a colour.
    param([string]$Hex, [string]$Fallback, [int]$Alpha = 255)
    foreach ($h in $Hex, $Fallback) {
        if ($h -match '^#?([0-9A-Fa-f]{6})$') {
            $n = [Convert]::ToInt32($Matches[1], 16)
            return [System.Drawing.Color]::FromArgb($Alpha, ($n -shr 16) -band 255, ($n -shr 8) -band 255, $n -band 255)
        }
    }
    [System.Drawing.Color]::FromArgb($Alpha, 255, 255, 255)
}

function Select-VisibleRows {
    # Drops the rows hide_rows names; a row without a label continues the one above it and goes with it.
    param($Rows, $Hide)
    $hidden = @($Hide | ForEach-Object { [string]$_ })
    $cur = ''
    foreach ($r in $Rows) {
        if ($r.Label) { $cur = $r.Label }
        if ($hidden -notcontains $cur) { $r }
    }
}

function Save-InfoPanelSettings {
    # Writes overlay.json: the settings, with style keys left out when they equal the theme's own value (so changing the theme
    # later changes them too).
    param([System.Collections.IDictionary]$Settings, [string]$Path)
    $themes = Get-InfoPanelThemes
    $name = [string]$Settings['theme']
    $base = $(if ($themes.Contains($name)) { $themes[$name] } else { $themes['classic'] })
    $out = [ordered]@{}
    foreach ($k in @($Settings.Keys)) {
        if ($base.Contains($k) -and "$($Settings[$k])" -eq "$($base[$k])") { continue }
        $out[$k] = $Settings[$k]
    }
    if ($out.Contains('hide_rows')) { $out.hide_rows = @($out.hide_rows) }
    ([pscustomobject]$out) | ConvertTo-Json -Depth 5 | Set-Content -Path $Path -Encoding ASCII
}

function Get-InfoPanelFileNames { @('Show-Info.ps1', 'Wallpaper-Lib.ps1', 'InfoPanel-Lib.ps1') }

function Get-InfoPanelPackageFiles {
    # Everything the standalone tool and its settings window need, relative to the project folder (Install-InfoPanel.ps1 -Package
    # copies these with the same layout, so the scripts find each other the same way as in the repo).
    @(Get-InfoPanelFileNames | ForEach-Object { "Deploy\$_" }) + @(
        'Deploy\Wizard\Ui.ps1', 'Deploy\Wizard\Theme.ps1', 'Deploy\Wizard\Theme.xaml',
        'Tools\Install-InfoPanel.ps1', 'Tools\Install-InfoPanel.cmd', 'Tools\InfoPanel-Settings.ps1', 'Tools\InfoPanel-Settings.cmd',
        'Tools\InfoPanel\Settings.xaml')
}

function Get-InfoPanelTaskName { 'W11PPI-InfoOverlay' }

function Test-RodaStampOn {
    # Roda (a desktop shell) can draw its own info stamp. While it does, it keeps
    # %LOCALAPPDATA%\Roda\info-stamp.json naming its running process, and the panel steps aside for this user only.
    # A file whose process is gone (Roda exited, crashed or was removed) does not count: the panel comes back by itself.
    param([string]$Path = (Join-Path $env:LOCALAPPDATA 'Roda\info-stamp.json'), [string]$ProcessPattern = 'Roda*')
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $false }
    try {
        $m = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        $p = Get-Process -Id ([int]$m.pid) -ErrorAction Stop
        return [bool](($p.ProcessName -eq [string]$m.process) -and ($p.ProcessName -like $ProcessPattern))
    } catch { return $false }
}

function Read-InfoPanelSettings {
    # overlay.json as an ordered table: the defaults, with what the file holds on top (keys the defaults do not know are kept).
    param([string]$Path)
    $s = Get-InfoPanelDefaults
    if ($Path -and (Test-Path $Path)) {
        try { $j = Get-Content $Path -Raw | ConvertFrom-Json; foreach ($p in $j.PSObject.Properties) { $s[$p.Name] = $p.Value } } catch { }
    }
    $s
}

function Install-InfoPanelFiles {
    # Copies the panel's scripts from $SourceDir to $Dest and writes $Dest\overlay.json: what is there already (a user's own
    # settings survive a reinstall), with $Settings on top. Returns the settings written.
    param([string]$SourceDir, [string]$Dest, [System.Collections.IDictionary]$Settings = @{})
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    foreach ($f in Get-InfoPanelFileNames) {
        $from = Join-Path $SourceDir $f
        if (-not (Test-Path $from)) { throw "info panel file not found: $from" }
        if ((Resolve-Path $from).Path -ne (Join-Path (Resolve-Path $Dest).Path $f)) { Copy-Item -Path $from -Destination $Dest -Force }
    }
    $path = Join-Path $Dest 'overlay.json'
    $s = Read-InfoPanelSettings $path
    foreach ($k in @($Settings.Keys)) { $s[$k] = $Settings[$k] }
    $s.enabled = $true
    Save-InfoPanelSettings $s $path
    $s
}

function Register-InfoPanelTask {
    # The task that draws the panel for every user, at sign-in and every refresh_minutes. Needs administrator rights.
    param([string]$Dest, [int]$Minutes = 10)
    Register-UserSignInTask -TaskName (Get-InfoPanelTaskName) -Script (Join-Path $Dest 'Show-Info.ps1') -Every (New-TimeSpan -Minutes $Minutes) -LimitMinutes 5
}

function Uninstall-InfoPanel {
    # Puts the signed-in user's clean picture back, removes the task and the panel's files. Wallpaper-Lib.ps1 stays when the
    # wallpaper rotator (Rotate-Wallpaper.ps1) is installed next to it. Other accounts keep the last panel picture until their
    # wallpaper changes. -NoTask and -KeepWallpaper are for the tests (no administrator rights, no wallpaper change).
    param([string]$Dest, [switch]$NoTask, [switch]$KeepWallpaper)
    $info = Join-Path $Dest 'Show-Info.ps1'
    if (-not $KeepWallpaper -and (Test-Path $info)) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $info -Off 2>&1 | Out-Null }
    if (-not $NoTask) { Unregister-ScheduledTask -TaskName (Get-InfoPanelTaskName) -Confirm:$false -ErrorAction SilentlyContinue }
    $keepLib = Test-Path (Join-Path $Dest 'Rotate-Wallpaper.ps1')
    foreach ($f in @(Get-InfoPanelFileNames) + 'overlay.json') {
        if ($f -eq 'Wallpaper-Lib.ps1' -and $keepLib) { continue }
        Remove-Item -Path (Join-Path $Dest $f) -Force -ErrorAction SilentlyContinue
    }
}
