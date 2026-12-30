<#
  Show-Info.ps1 - draws a panel of machine facts on the wallpaper, like Sysinternals BGInfo.
  Handy for the first logons and for troubleshooting a box you only reach remotely: host name, IP addresses,
  Tailscale address, Remote Desktop state, uptime, pending restart, disk space, access guard status.

  Installed as a task for every user (at sign-in and every few minutes) by Start-Deploy.ps1, or on any Windows 10/11 machine by
  Tools\Install-InfoPanel.ps1; both use InfoPanel-Lib.ps1.
  The clean picture is kept in %LOCALAPPDATA%\W11PPI\base.jpg; the rotator replaces it, this script only adds the panel.
      .\Show-Info.ps1                   draw and apply
      .\Show-Info.ps1 -Out C:\x.png     draw to a file, do not apply (used by the tests)
      .\Show-Info.ps1 -Off              put the clean picture back
  Settings: %ProgramData%\W11PPI\overlay.json (enabled, theme, corner, size, refresh_minutes, hide_rows, and the theme's fonts,
  colours and opacity; InfoPanel-Lib.ps1 has the defaults and themes, Tools\InfoPanel-Settings.ps1 is a window for them).
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [string]$Base = '',        # picture to draw on; default base.jpg, else the current wallpaper, else a plain dark colour
    [string]$Out = '',         # write the result here and do not apply
    [string]$ConfigPath = '',
    [string]$CacheDir = '',
    [string]$CurrentWallpaper = '',   # what Windows has set now; default read from the registry (the tests pass it)
    [string]$RowsOut = '',            # tests: also write the rows of the panel (label, value, level) to this JSON file
    [string]$InitialPasswordsFile = '',   # tests: another marker file than %ProgramData%\W11PPI\initial-passwords.json
    [string]$PasswordDatesFile = '',      # tests: a JSON map name -> "when the password was last set", instead of asking Windows
    [string]$RodaStampFile = '',          # tests: another file than %LOCALAPPDATA%\Roda\info-stamp.json (Test-RodaStampOn)
    [switch]$Off
)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $env:ProgramData 'W11PPI\overlay.json' }
if (-not $CacheDir)   { $CacheDir   = Join-Path $env:LOCALAPPDATA 'W11PPI' }
New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
. (Join-Path $PSScriptRoot 'Wallpaper-Lib.ps1')
. (Join-Path $PSScriptRoot 'InfoPanel-Lib.ps1')   # the default settings
if (Test-InstallWallpaperUser) { exit 0 }   # the deploy account keeps its "Setting up this PC" wallpaper

$cfg = Read-InfoPanelSettings $ConfigPath
function Cfg { param($n) $cfg[$n] }
$basePath = Join-Path $CacheDir 'base.jpg'

# ---------------------------------------------------------------- the base picture
$sigPath = Join-Path $CacheDir 'base.source'
$cur = $(if ($CurrentWallpaper) { $CurrentWallpaper } else { (Get-ItemProperty 'HKCU:\Control Panel\Desktop' -Name WallPaper -ErrorAction SilentlyContinue).WallPaper })
$curIsOurs = [bool]($cur -and $cur.StartsWith($CacheDir, [StringComparison]::OrdinalIgnoreCase))   # our own panel (info-*.png) or a picture the rotator fetched
if ($Base -and (Test-Path $Base)) {
    # the rotator chose a new picture
    Copy-Item -Path $Base -Destination $basePath -Force
    Remove-Item $sigPath -Force -ErrorAction SilentlyContinue
}
elseif ($cur -and (Test-Path $cur) -and -not $curIsOurs) {
    # the wallpaper is not ours: the user set a picture (or this is the first run). Draw on THAT, not on an older saved one.
    # Copy only when it is a different file or has changed, not every ten minutes.
    $fi = Get-Item $cur
    $sig = '{0}|{1}|{2}' -f $cur, $fi.Length, $fi.LastWriteTimeUtc.Ticks
    if (-not (Test-Path $basePath) -or -not (Test-Path $sigPath) -or ((Get-Content $sigPath -Raw).Trim() -ne $sig)) {
        Copy-Item -Path $cur -Destination $basePath -Force
        Set-Content -Path $sigPath -Value $sig -Encoding ASCII
    }
}
if ($Off) {
    if (Test-Path $basePath) { Set-Wallpaper -Path $basePath -Style 'fill' }
    exit 0
}
# Roda draws its own info stamp for this user: the panel steps aside while Roda runs, and if the
# wallpaper is still our old panel picture, the clean picture goes back once. -Out (the tests' drawing) is not affected.
$rodaFile = $(if ($RodaStampFile) { $RodaStampFile } else { Join-Path $env:LOCALAPPDATA 'Roda\info-stamp.json' })
if (-not $Out -and (Test-RodaStampOn -Path $rodaFile)) {
    if ($curIsOurs -and ([IO.Path]::GetFileName($cur) -like 'info-*.png') -and (Test-Path $basePath)) { Set-Wallpaper -Path $basePath -Style 'fill' }
    exit 0
}

# ---------------------------------------------------------------- the facts
function Try-Get { param([scriptblock]$Code, $Default = '?') try { $r = & $Code; if ($null -eq $r -or "$r" -eq '') { return $Default } else { return $r } } catch { return $Default } }

$rows = New-Object System.Collections.ArrayList
function Add-Row { param([string]$Label, [string]$Value, [string]$Level = '') [void]$rows.Add([pscustomobject]@{ Label = $Label; Value = $Value; Level = $Level }) }

$os = Try-Get { Get-CimInstance Win32_OperatingSystem } $null
$cs = Try-Get { Get-CimInstance Win32_ComputerSystem } $null
$title = [string](Try-Get { $env:COMPUTERNAME } 'this computer')

Add-Row 'Domain / workgroup' ([string](Try-Get { if ($cs.PartOfDomain) { $cs.Domain } else { 'workgroup ' + $cs.Domain } }))
Add-Row 'Signed in as' ("{0}\{1}   ({2})" -f $env:USERDOMAIN, $env:USERNAME, $(if ($env:SESSIONNAME) { $env:SESSIONNAME } else { 'session' }))
if ($os) {
    $ver = Try-Get { (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').DisplayVersion } ''
    Add-Row 'Windows' ("{0} {1}  build {2}" -f ($os.Caption -replace 'Microsoft ', ''), $ver, $os.BuildNumber)
    $up = (Get-Date) - $os.LastBootUpTime
    Add-Row 'Up for' ("{0}d {1}h {2}m   (since {3:yyyy-MM-dd HH:mm})" -f $up.Days, $up.Hours, $up.Minutes, $os.LastBootUpTime)
}

# network: every adapter that is up and has a usable IPv4 address
$netLines = @()
try {
    foreach ($c in @(Get-NetIPConfiguration | Where-Object { $_.NetAdapter.Status -eq 'Up' -and $_.IPv4Address })) {
        $ip = [string]$c.IPv4Address[0].IPAddress
        if ($ip -like '169.254.*') { $netLines += ("{0}: no address yet (169.254)" -f $c.InterfaceAlias); continue }
        $gw = $(if ($c.IPv4DefaultGateway) { '  gw ' + $c.IPv4DefaultGateway.NextHop } else { '' })
        $netLines += ("{0}: {1}{2}" -f $c.InterfaceAlias, $ip, $gw)
    }
} catch { }
if ($netLines.Count -eq 0) { Add-Row 'Network' 'NO NETWORK' 'bad' } else { $i = 0; foreach ($n in ($netLines | Select-Object -First 4)) { Add-Row $(if ($i -eq 0) { 'Network' } else { '' }) $n; $i++ } }

$ts = $null
foreach ($p in @("$env:ProgramFiles\Tailscale\tailscale.exe", "${env:ProgramFiles(x86)}\Tailscale\tailscale.exe")) { if ($p -and (Test-Path $p)) { $ts = $p; break } }
if ($ts) {
    $tip = Try-Get { (& $ts ip -4 2>$null | Select-Object -First 1) } ''
    if ($tip -match '^\d+\.\d+\.\d+\.\d+$') { Add-Row 'Tailscale' $tip } else { Add-Row 'Tailscale' 'installed, not connected' 'warn' }
}

# remote desktop
$deny = Try-Get { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections).fDenyTSConnections } $null
$port = Try-Get { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name PortNumber).PortNumber } 3389
if ($deny -eq 0) { Add-Row 'Remote Desktop' ("on, port {0}" -f $port) } elseif ($deny -eq 1) { Add-Row 'Remote Desktop' 'OFF' 'bad' } else { Add-Row 'Remote Desktop' '?' 'warn' }

# access guard
$gs = Join-Path $env:ProgramData 'W11PPI\access-guard.status.json'
if (Test-Path $gs) {
    try {
        $g = Get-Content $gs -Raw | ConvertFrom-Json
        $age = [int]((Get-Date) - [datetime]$g.lastRun).TotalMinutes
        if ($g.paused -and [datetime]$g.until -gt (Get-Date)) { Add-Row 'Access guard' ('PAUSED until {0:yyyy-MM-dd HH:mm}' -f [datetime]$g.until) 'warn' }
        else {
            $reportOnly = ($g.mode -ne 'repair')   # a status file from an older guard has no mode and repaired
            if ($g.PSObject.Properties['mode'] -eq $null) { $reportOnly = $false }
            $lvl = $(if ($g.failures -gt 0) { 'bad' } elseif ($age -gt 45 -or ($reportOnly -and $g.found -gt 0)) { 'warn' } else { '' })
            if ($reportOnly) { Add-Row 'Access guard' ("last run {0} min ago, report only: {1} to fix, {2} failures" -f $age, $g.found, $g.failures) $lvl }
            else { Add-Row 'Access guard' ("last run {0} min ago, {1} repairs, {2} failures" -f $age, $g.changes, $g.failures) $lvl }
        }
    } catch { }
}

# accounts that still have the initial password of an exported run script: the deploy noted when each password was set
$ipf = $(if ($InitialPasswordsFile) { $InitialPasswordsFile } else { Join-Path $env:ProgramData 'W11PPI\initial-passwords.json' })
if (Test-Path $ipf) {
    try {
        $fakeDates = $null
        if ($PasswordDatesFile -and (Test-Path $PasswordDatesFile)) { $fakeDates = Get-Content $PasswordDatesFile -Raw | ConvertFrom-Json }
        $still = @()
        # Windows PowerShell 5.1 hands a top-level JSON array back as ONE nested object: the extra ForEach-Object unrolls it
        foreach ($e in @(@(Get-Content $ipf -Raw | ConvertFrom-Json) | ForEach-Object { $_ })) {
            $nm = [string]$e.name
            $set = $null
            if ($fakeDates) { if ($fakeDates.PSObject.Properties[$nm]) { $set = [datetime]$fakeDates.$nm } }
            else { $lu = Get-LocalUser -Name $nm -ErrorAction SilentlyContinue; if ($lu) { $set = $lu.PasswordLastSet } }
            # unchanged = it was last set when the deploy created the account (a couple of minutes of slack)
            if ($set -and $set -le ([datetime]$e.passwordLastSet).AddMinutes(2)) { $still += $nm }
        }
        if ($still.Count) { Add-Row 'Passwords' ('CHANGE the install password of: ' + ($still -join ', ')) 'bad' }
    } catch { }
}

# patch window: when the next one is, and what the last one did (Patch-Window.ps1)
$pwTask = Try-Get { Get-ScheduledTask -TaskName 'W11PPI-PatchWindow' -ErrorAction Stop } $null
if ($pwTask) {
    $bits = @(); $lvl = ''
    $next = Try-Get { (Get-ScheduledTaskInfo -TaskName 'W11PPI-PatchWindow').NextRunTime } $null
    if ($next -and $next -gt (Get-Date)) { $bits += ('next ' + $next.ToString('ddd yyyy-MM-dd HH:mm')) }
    $pst = Join-Path $env:ProgramData 'W11PPI\patch-status.json'
    if (Test-Path $pst) {
        try {
            $s = Get-Content $pst -Raw | ConvertFrom-Json
            $bits += ('last {0:yyyy-MM-dd}: {1} installed' -f [datetime]$s.lastRun, $s.installed)
            if ($s.failed -gt 0 -or $s.error) { $bits += ('{0} FAILED' -f $(if ($s.error) { 'error' } else { $s.failed })); $lvl = 'bad' }
            elseif (((Get-Date) - [datetime]$s.lastRun).TotalDays -gt 45) { $lvl = 'warn' }
        } catch { }
    } else { $bits += 'not run yet' }
    Add-Row 'Patch window' ($bits -join ', ') $lvl
}

# health files written by Maintenance.ps1 (only there when the watch items are ticked)
$he = Join-Path $env:ProgramData 'W11PPI\health-events.json'
if (Test-Path $he) {
    try {
        $h = Get-Content $he -Raw | ConvertFrom-Json
        if ($h.unexpected_count -gt 0) {
            $recent = (((Get-Date) - [datetime]$h.last_unexpected).TotalDays -lt 7)
            Add-Row 'Unexpected restarts' ("{0} in 14 days, last {1}" -f $h.unexpected_count, ([datetime]$h.last_unexpected).ToString('yyyy-MM-dd HH:mm')) $(if ($recent) { 'bad' } else { 'warn' })
        } else { Add-Row 'Unexpected restarts' 'none in 14 days' }
        if ($h.disk_error_count -gt 0) { Add-Row 'Disk errors' ("{0} in 14 days, last {1}" -f $h.disk_error_count, ([datetime]$h.last_disk_error).ToString('yyyy-MM-dd HH:mm')) 'bad' }
    } catch { }
}
$hd = Join-Path $env:ProgramData 'W11PPI\health-disks.json'
if (Test-Path $hd) {
    try {
        $dk = Get-Content $hd -Raw | ConvertFrom-Json
        $bad = @($dk.disks | Where-Object { @($_.problems).Count -gt 0 })
        if ($bad.Count -eq 0) { Add-Row 'Drive health' ("{0} drive(s) healthy" -f @($dk.disks).Count) }
        else { foreach ($b in $bad) { Add-Row 'Drive health' ("{0}: {1}" -f $b.name, (@($b.problems) -join ', ')) 'bad' } }
    } catch { }
}

# pending restart
$pend = $false
foreach ($k in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')) { if (Test-Path $k) { $pend = $true } }
if ((Try-Get { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction Stop).PendingFileRenameOperations } $null)) { $pend = $true }
Add-Row 'Restart pending' $(if ($pend) { 'YES (will not restart by itself)' } else { 'no' }) $(if ($pend) { 'warn' } else { '' })

# hardware
if ($cs -and $os) {
    $tot = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
    $free = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
    Add-Row 'Memory' ("{0} GB used of {1} GB" -f [math]::Round($tot - $free, 1), $tot)
}
Add-Row 'CPU' ([string](Try-Get { (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim() }))
$gpu = Try-Get { (Get-CimInstance Win32_VideoController | Where-Object { $_.Name -notmatch 'Basic|Remote|Mirror' } | Select-Object -First 1).Name } ''
if ($gpu) { Add-Row 'Graphics' ([string]$gpu) }
try {
    $first = $true
    foreach ($d in @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3')) {
        $pc = $(if ($d.Size) { [int](100 * $d.FreeSpace / $d.Size) } else { 0 })
        Add-Row $(if ($first) { 'Disks' } else { '' }) ("{0}  {1} GB free of {2} GB  ({3}%)" -f $d.DeviceID, [math]::Round($d.FreeSpace / 1GB), [math]::Round($d.Size / 1GB), $pc) $(if ($pc -lt 10) { 'warn' } else { '' })
        $first = $false
    }
} catch { }
Add-Row 'Updated' (Get-Date -Format 'yyyy-MM-dd HH:mm') ''
$rows = @(Select-VisibleRows $rows (Cfg 'hide_rows'))

if ($RowsOut) { ConvertTo-Json -InputObject @($rows | ForEach-Object { [pscustomobject]@{ Label = $_.Label; Value = $_.Value; Level = $_.Level } }) | Set-Content -Path $RowsOut -Encoding ASCII }

# ---------------------------------------------------------------- draw
$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$W = $(if ($bounds.Width -ge 800) { $bounds.Width } else { 1920 }); $H = $(if ($bounds.Height -ge 600) { $bounds.Height } else { 1080 })
$bmp = New-Object System.Drawing.Bitmap $W, $H
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'ClearTypeGridFit'; $g.InterpolationMode = 'HighQualityBicubic'
if (Test-Path $basePath) {
    $img = [System.Drawing.Image]::FromFile($basePath)
    try {
        $s = [math]::Max($W / $img.Width, $H / $img.Height)   # "fill": cover the screen, crop the overflow
        $dw = $img.Width * $s; $dh = $img.Height * $s
        $g.DrawImage($img, [single](($W - $dw) / 2), [single](($H - $dh) / 2), [single]$dw, [single]$dh)
    } finally { $img.Dispose() }
} else { $g.Clear([System.Drawing.Color]::FromArgb(20, 28, 34)) }

$st = Get-InfoPanelStyle $cfg   # theme + the style keys of overlay.json
$size = [single]((Cfg 'size') * $H / 1080)
$fLab = New-Object System.Drawing.Font([string]$st.font, $size)
$fVal = New-Object System.Drawing.Font([string]$st.value_font, $size)
$fTit = New-Object System.Drawing.Font([string]$st.value_font, [single]($size * 1.7))
$lh = [single]($fVal.Height * 1.12); $pad = [single]($size * 1.4)
$labW = 0; $valW = 0
foreach ($r in $rows) { $labW = [math]::Max($labW, $g.MeasureString($r.Label, $fLab).Width); $valW = [math]::Max($valW, $g.MeasureString($r.Value, $fVal).Width) }
$titW = $g.MeasureString($title, $fTit).Width
$boxW = [single]([math]::Max($labW + $valW + $pad * 3, $titW + $pad * 2)); $boxH = [single]($fTit.Height + $rows.Count * $lh + $pad * 2.2)
$margin = [single]($size * 2.2); $taskbar = [single](48 * $H / 1080)
$corner = [string](Cfg 'corner')
$x = $(if ($corner -like '*left') { $margin } else { $W - $boxW - $margin })
$y = $(if ($corner -like 'top*') { $margin } else { $H - $boxH - $margin - $taskbar })

$cl = (Get-InfoPanelThemes)['classic']   # the fallback for a colour that is not #RRGGBB
$alpha = [int][math]::Round([math]::Min(100, [math]::Max(0, [double]$st.opacity)) * 2.55)
$bg = New-Object System.Drawing.SolidBrush (ConvertTo-PanelColor $st.background $cl.background $alpha)
$g.FillRectangle($bg, $x, $y, $boxW, $boxH)
$accent = New-Object System.Drawing.SolidBrush (ConvertTo-PanelColor $st.accent $cl.accent)
$g.FillRectangle($accent, $x, $y, [single]4, $boxH)
$bTit = New-Object System.Drawing.SolidBrush (ConvertTo-PanelColor $st.title $cl.title)
$bLab = New-Object System.Drawing.SolidBrush (ConvertTo-PanelColor $st.label $cl.label)
$bVal = New-Object System.Drawing.SolidBrush (ConvertTo-PanelColor $st.text $cl.text)
$bWarn = New-Object System.Drawing.SolidBrush (ConvertTo-PanelColor $st.warn $cl.warn)
$bBad = New-Object System.Drawing.SolidBrush (ConvertTo-PanelColor $st.bad $cl.bad)
$g.DrawString($title, $fTit, $bTit, [single]($x + $pad), [single]($y + $pad * 0.6))
$ty = $y + $pad * 0.6 + $fTit.Height + $pad * 0.5
foreach ($r in $rows) {
    $b = $(switch ($r.Level) { 'bad' { $bBad } 'warn' { $bWarn } default { $bVal } })
    $g.DrawString($r.Label, $fLab, $bLab, [single]($x + $pad), [single]$ty)
    $g.DrawString($r.Value, $fVal, $b, [single]($x + $pad * 2 + $labW), [single]$ty)
    $ty += $lh
}
$g.Dispose()

if ($Out) { $bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose(); Write-Host "Wrote $Out ($($rows.Count) lines)"; exit 0 }

$final = Join-Path $CacheDir ('info-{0}.png' -f (Get-Date -Format 'yyyyMMddHHmmss'))
$bmp.Save($final, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
Set-Wallpaper -Path $final -Style 'fill'
Get-ChildItem -Path $CacheDir -Filter 'info-*.png' | Where-Object { $_.FullName -ne $final } | Remove-Item -Force -ErrorAction SilentlyContinue
