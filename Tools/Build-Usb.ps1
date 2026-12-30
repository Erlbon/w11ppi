<#
  Build-Usb.ps1 - puts everything the install needs onto the USB stick that Rufus wrote the Windows ISO to
  (or into a plain folder with -Out, to look at it or to test). Build-Usb-Gui.ps1 is the same thing in a window.

      .\Build-Usb.ps1 -Usb E:                 do it
      .\Build-Usb.ps1 -Usb E: -Plan           show what it would do, change nothing
      .\Build-Usb.ps1 -Out <folder>               a folder instead of a stick (no Windows media check)

  What it does, in order:
    1. checks the stick: it holds a Windows installer (sources\boot.wim), is NTFS (or FAT32 with no file over 4 GB), has room
    2. downloads pinget into Deploy\Pinget when it is missing (Tools\Download-Pinget.ps1; -SkipPinget leaves it out: the deploy then fetches it itself)
    3. writes autounattend.xml to the root: the repo's hand-written autounattend.xml with language, keyboard, time zone,
       product key and computer name replaced from Tools\usb-settings.json (-Settings picks another file)
    4. copies Deploy to sources\$OEM$\$1\Deploy (Setup copies that to C:\Deploy), without work\ and logs; the copy's config.json
       gets the same time zone and computer name
    5. copies the collected network and storage drivers (Deploy\Drivers, made by Export-Drivers.ps1) to $WinPEDriver$ at the
       root, where Setup loads them before it looks for a disk (-SkipSetupDrivers leaves them out)
    6. puts the App Transfer runner in \w11ppi\runner (Tools\Copy-Runner.ps1) and "Read this PC.cmd" in \w11ppi, so the stick
       can read any running Windows' users and programs; -NoRunner leaves them out (New-UsbStick.ps1 copies them once
       for its whole stick)
    7. checks the result and writes w11ppi-manifest.txt (date, git commit, settings, folders, sizes)
    8. with -ReadThisPc: reads the users and programs of the PC it runs on onto the stick, from the stick's own copy of
       "Read this PC". It asks for administrator rights; the result goes into this log. The build window ticks it when the new
       install gets this PC's own name.
  -Machine NAME picks a machine preset from Deploy\Profiles\Machines (the owner's own values kept apart from the neutral defaults):
  its "usb" part replaces settings read from usb-settings.json, its "config" part is laid over the stick's copy of config.json.
  Of your own files in Deploy\Profiles (Machines, Records) only that machine's go on the stick; without -Machine none do.
  -Preset NAME makes the exported script Run-NAME.ps1 (from Deploy\Presets) the one that runs by itself after the install: it is
  copied to Presets\default on the stick and nothing else stays there. -Preset none empties that folder (the wizard opens).
  Without -Preset the stick gets Presets\default as it is in the project.
  Spare exported scripts (Deploy\Presets\<other folder>, loose Run-*.ps1) are NOT copied unless -IncludeSparePresets: they can hold
  an initial password in plain text. A spare an older build left on the stick is removed again.
  A Ventoy stick (a "ventoy" folder or the label Ventoy) is recognised: no unpacked installer is needed, -VentoyIso '/name.iso'
  picks the ISO (not needed when only one is a Windows installer). Every ISO is mounted read-only (no drive letter, no admin
  rights) to see whether it is a Windows installer: Linux and other ISOs, and ISOs that cannot be read, never get the answer
  file, and the list shows for each ISO whether an earlier build gave it the answer file. Then the answer file goes to
  ventoy\w11ppi\autounattend.xml, that ISO gets an auto_install entry in ventoy\ventoy.json (no menu; the old file is saved as
  ventoy.json.bak, every other setting is kept, and a W11PPI answer file an earlier build gave ANOTHER ISO is taken off it,
  so only one ISO installs unattended), and Deploy goes to the stick's ROOT: the answer file's first-logon command copies C:\Deploy from any drive
  holding \Deploy\Start-Wizard.ps1. The stick must stay plugged in until the first sign-in.
  On a Ventoy stick the boot menu also opens on that ISO (no timeout: nothing boots by itself), shows it as -VentoyMenuName, and
  gets the W11PPI theme from Tools\VentoyTheme (copied to ventoy\theme\w11ppi; Tools\New-Artwork.py makes it).
  -NoVentoyTheme leaves the stick's own theme setting alone.
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [string]$Usb = '',
    [string]$Out = '',
    [string]$Settings = '',
    [string]$DriversDir = '',     # default Deploy\Drivers; the tests point it elsewhere
    [string]$DeploySource = '',   # default Deploy next to Tools; the tests point it at a copy
    [string]$VentoyIso = '',      # on a Ventoy stick: which ISO gets the answer file, as the path on the stick (/Win11_LTSC.iso)
    [string]$VentoyMenuName = ('W11PPI ' + [char]0xB7 + ' Windows 11 (unattended)'),   # that ISO's name in the Ventoy menu (keep it under about 40 characters: longer runs off the screen)
    [switch]$NoVentoyTheme,       # leave the Ventoy stick's theme as it is (the menu name and the default entry are still set)
    [string]$Machine = '',        # a machine preset from Deploy\Profiles\Machines (e.g. example): its locale, keyboard and zone go into the answer file, its settings into the stick's config.json
    [string]$Preset = '',         # which exported script runs by itself after the install: its name, or "none" (the wizard opens). Empty = as it is in Deploy\Presets\default
    [switch]$IncludeSparePresets, # also copy the spare exported scripts in Deploy\Presets (they can hold a plain-text password); by default only Presets\default goes
    [switch]$SkipPinget,
    [switch]$SkipSetupDrivers,
    [string]$SetupDriversTo = '', # where the Setup drivers go (default: $WinPEDriver$ at the target's root); New-UsbStick.ps1 puts them at the stick's root for all its installers
    [switch]$NoRunner,            # no \w11ppi\runner and no "Read this PC.cmd" (New-UsbStick.ps1 copies them once for the whole stick)
    [switch]$ReadThisPc,          # after the build, read this PC's users and programs onto the target (App Transfer)
    [switch]$Plan
)
$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$deploySrc = $(if ($DeploySource) { $DeploySource } else { Join-Path $project 'Deploy' })
if (-not $Settings) { $Settings = Join-Path $PSScriptRoot 'usb-settings.json' }
if (-not $DriversDir) { $DriversDir = Join-Path $deploySrc 'Drivers' }
. (Join-Path $PSScriptRoot 'Usb-Lib.ps1')   # New-AnswerFile, Find-Rufus, Get-UsbContents (shared with the window)

# ------------------------------------------------------------------ the target
if (-not $Usb -and -not $Out) { Write-Host 'Give -Usb E: (the stick Rufus wrote) or -Out <folder>.' -ForegroundColor Red; exit 1 }
$isStick = [bool]$Usb
if ($isStick) {
    $root = $(if ($Usb -match '^[A-Za-z]:?\\?$') { $Usb.Substring(0, 1).ToUpper() + ':\' } else { $Usb })
} else { $root = $Out }
if ($isStick -and -not (Test-Path $root)) { Write-Host "Cannot find $root" -ForegroundColor Red; exit 1 }
if (-not $isStick -and -not $Plan) { New-Item -ItemType Directory -Force -Path $root | Out-Null }
if (Test-Path $root) { $root = (Resolve-Path $root).Path }

$problems = @()
$s = Get-Content $Settings -Raw | ConvertFrom-Json
$machineConfig = $null
if ($Machine) {
    . (Join-Path $deploySrc 'Common.ps1')   # Get-MachinePreset, Merge-ConfigOverlay
    try { $mp = Get-MachinePreset $Machine $deploySrc }
    catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
    if ($mp.PSObject.Properties['usb']) { [void](Merge-ConfigOverlay $s $mp.usb) }
    if ($mp.PSObject.Properties['config']) { $machineConfig = $mp.config }
}
# the answer file first: a bad setting stops everything before anything is copied
$tmpXml = Join-Path ([IO.Path]::GetTempPath()) ('autounattend-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.xml')
New-AnswerFile (Join-Path $project 'autounattend.xml') $s $tmpXml

$contents = Get-UsbContents $deploySrc $(if ($SkipSetupDrivers) { '' } else { $DriversDir }) -IncludeSparePresets:$IncludeSparePresets -Machine $Machine

# the exported script that starts by itself after the install (Presets\default on the stick); checked before anything is copied
$presetScript = $null
if ($Preset -and $Preset -ne 'none') {
    $wanted = $Preset -replace '^Run-', '' -replace '\.ps1$', ''
    $presetScript = @(Get-RunScripts $deploySrc | Where-Object { $_.Name -eq $wanted }) | Select-Object -First 1
    if (-not $presetScript) {
        Write-Host "There is no exported script called '$Preset' in $deploySrc\Presets. The ones there:" -ForegroundColor Red
        @(Get-RunScripts $deploySrc) | ForEach-Object { Write-Host ("    {0}   ({1})" -f $_.Name, $_.Where) }
        exit 1
    }
}

$vol = $null
if ($isStick) { $vol = Get-Volume -DriveLetter $root.Substring(0, 1) -ErrorAction SilentlyContinue }
# A Ventoy stick holds ISO files, not an unpacked installer; Ventoy boots the ISO you pick and hands it the answer file named
# in ventoy\ventoy.json. The Deploy folder then sits at the stick's root: the answer file's first-logon command copies
# C:\Deploy from any drive that holds \Deploy\Start-Wizard.ps1, and Ventoy's big data partition is such a drive.
$isVentoy = [bool]($isStick -and ((Test-Path (Join-Path $root 'ventoy') -PathType Container) -or ($vol -and $vol.FileSystemLabel -eq 'Ventoy')))
if ($isVentoy) {
    # every ISO is opened read-only to see whether it is a Windows installer: only a Windows ISO may get the answer file
    $isos = @(Get-VentoyIsos $root)
    $winIsos = @($isos | Where-Object { $_.IsWindows -eq $true })
    $showIsos = { $isos | ForEach-Object { Write-Host ("    {0}   ({1} GB)   {2}" -f $_.Path, $_.SizeGB, (Get-IsoNote $_)) } }
    if (-not $VentoyIso) {
        if ($winIsos.Count -eq 1) { $VentoyIso = $winIsos[0].Path }
        else {
            Write-Host $(if ($isos.Count -eq 0) { "$root is a Ventoy stick with no .iso file on it: copy the Windows ISO onto it first." }
                         elseif ($winIsos.Count -eq 0) { "$root is a Ventoy stick, but none of its ISO files is a Windows installer: copy the Windows ISO onto it first." }
                         else { "$root is a Ventoy stick with several Windows ISO files: say which one with -VentoyIso '/name.iso':" }) -ForegroundColor Red
            & $showIsos
            exit 1
        }
    }
    $VentoyIso = '/' + ([string]$VentoyIso).TrimStart('/', '\').Replace('\', '/')
    if (-not (Test-Path (Join-Path $root $VentoyIso.TrimStart('/').Replace('/', '\')))) { Write-Host "There is no $VentoyIso on the Ventoy stick $root." -ForegroundColor Red; exit 1 }
    $picked = @($isos | Where-Object { $_.Path.ToLower() -eq $VentoyIso.ToLower() })[0]
    if (-not $picked -or $picked.IsWindows -ne $true) {
        Write-Host $(if ($picked -and $picked.IsWindows -eq $false) { "$VentoyIso is not a Windows installer (no sources\boot.wim with an install.wim or install.esd in it): it does not get the answer file." }
                     else { "$VentoyIso could not be opened to check that it is a Windows installer (damaged, not an ISO, or mounting is blocked here): it does not get the answer file." }) -ForegroundColor Red
        & $showIsos
        exit 1
    }
    $VentoyIso = $picked.Path   # the spelling on the stick, so ventoy.json matches Ventoy's own list
}
if ($isStick -and -not $isVentoy) {
    if (-not (Test-Path (Join-Path $root 'sources\boot.wim'))) {
        Write-Host "$root has no Windows installer on it (no sources\boot.wim). Writing the ISO to the stick is Rufus's job, and Rufus cannot be driven from here:" -ForegroundColor Red
        $rf = Find-Rufus
        if ($rf) { Write-Host "  1. Open Rufus: $rf" } else { Write-Host '  1. Get Rufus (one portable exe, no install): https://rufus.ie  or  winget install Rufus.Rufus' }
        Write-Host '  2. Pick this stick, SELECT the Windows ISO, partition scheme GPT, target UEFI, then START. Its "Windows User Experience" ticks are optional: this script replaces the autounattend.xml Rufus would write.'
        Write-Host "  3. Run this script again: .\Build-Usb.ps1 -Usb $($root.Substring(0, 2))"
        exit 1
    }
}
if ($isStick -and $vol) {
    if ($vol.FileSystem -eq 'FAT32' -and $contents.Biggest -and $contents.Biggest.Length -ge 4GB) { $problems += "the stick is FAT32 and $($contents.Biggest.Name) is over 4 GB: format it NTFS (or exFAT)" }
    if ($vol.SizeRemaining -lt ($contents.Bytes + 200MB)) { $problems += ("not enough room: {0:n0} MB needed, {1:n0} MB free" -f (($contents.Bytes + 200MB) / 1MB), ($vol.SizeRemaining / 1MB)) }
    Write-Host ("Stick {0} ({1}, {2:n1} GB free){3}" -f $root, $vol.FileSystem, ($vol.SizeRemaining / 1GB), $(if ($isVentoy) { ", Ventoy, answer file for $VentoyIso" } else { '' }))
}
$dstDeploy = $(if ($isVentoy) { Join-Path $root 'Deploy' } else { Join-Path $root 'sources\$OEM$\$1\Deploy' })
$answerDst = $(if ($isVentoy) { Join-Path $root 'ventoy\w11ppi\autounattend.xml' } else { Join-Path $root 'autounattend.xml' })
# Deploy at a Ventoy root is mirrored (files that are no longer in the source go): never over a folder that is not ours
if ($isVentoy -and (Test-Path $dstDeploy) -and -not (Test-Path (Join-Path $dstDeploy 'Start-Wizard.ps1'))) { $problems += "$dstDeploy already exists and is not this project's Deploy folder: rename or remove it" }
$themeSrc = Join-Path $PSScriptRoot 'VentoyTheme'
$themeDst = Join-Path $root 'ventoy\theme\w11ppi'
$useTheme = $isVentoy -and -not $NoVentoyTheme
if ($useTheme -and -not (Test-Path (Join-Path $themeSrc 'theme.txt'))) { $problems += "$themeSrc\theme.txt is missing: run Tools\New-Artwork.py, or build with -NoVentoyTheme" }
if ($isVentoy -and $VentoyMenuName.Length -gt 44) { $problems += "-VentoyMenuName is $($VentoyMenuName.Length) characters: keep it to 44 or fewer, a longer name runs off the menu" }
if ($ReadThisPc -and $NoRunner) { $problems += '-ReadThisPc needs the runner on the target: leave out -NoRunner' }
if ($problems.Count) { $problems | ForEach-Object { Write-Host "  PROBLEM: $_" -ForegroundColor Red }; exit 1 }
$runnerDst = Join-Path $root 'w11ppi\runner'

# pinget installs the programs. Without it on the stick the deploy downloads the same pinned file itself, so a failed download is a warning
$pingetNote = 'present'
if (-not $contents.PingetPresent) {
    if ($SkipPinget) { $pingetNote = 'skipped (-SkipPinget): the deploy downloads it' }
    elseif ($Plan) { $pingetNote = 'would be downloaded (Tools\Download-Pinget.ps1, about 8 MB from github.com/Devolutions/pinget)' }
    else {
        Write-Host 'pinget is missing: downloading it (about 8 MB, Tools\Download-Pinget.ps1)...'
        try { & (Join-Path $PSScriptRoot 'Download-Pinget.ps1'); $pingetNote = 'downloaded now' }
        catch { $pingetNote = 'MISSING (download failed: ' + $_.Exception.Message + ')'; Write-Host "  WARNING: $pingetNote. The deploy downloads it itself when it has internet." -ForegroundColor Yellow }
    }
    $contents = Get-UsbContents $deploySrc $(if ($SkipSetupDrivers) { '' } else { $DriversDir }) -IncludeSparePresets:$IncludeSparePresets -Machine $Machine
}
$deployFiles = $contents.Files
$deployBytes = $contents.Bytes
$winPeFolders = @($contents.SetupDrivers)

$dstDrivers = $(if ($SetupDriversTo) { $SetupDriversTo } else { Join-Path $root '$WinPEDriver$' })
Write-Host ("Settings : {0}" -f $Settings)
Write-Host ("  language {0}, regional formats {1}/{2}, keyboard {3}, time zone {4}, computer name {5}, product key {6}" -f $s.ui_language, $s.system_locale, $s.user_locale, $s.keyboard, $s.time_zone, $s.computer_name, $(if ($s.product_key) { $s.product_key } else { '(none: Setup will ask)' }))
Write-Host ("Answer file : {0}" -f $answerDst)
if ($isVentoy) {
    Write-Host ("Ventoy      : ventoy\ventoy.json gets an auto_install entry for {0} (no menu; the old file is saved as ventoy.json.bak)" -f $VentoyIso)
    Write-Host 'ISO files   :'
    & $showIsos
    $losing = @($isos | Where-Object { $_.HasAnswerFile -and $_.Path.ToLower() -ne $VentoyIso.ToLower() })
    foreach ($l in $losing) { Write-Host ("  {0} has the W11PPI answer file from an earlier build: it is taken off (one ISO only)" -f $l.Path) -ForegroundColor Yellow }
    Write-Host ("Ventoy menu : opens on it, shown as '{0}'; theme {1}" -f $VentoyMenuName, $(if ($useTheme) { 'W11PPI (Tools\VentoyTheme -> ventoy\theme\w11ppi)' } else { 'left as it is (-NoVentoyTheme)' }))
    $vjOld = Join-Path $root 'ventoy\ventoy.json'
    if ((Test-Path $vjOld) -and ((Get-Content $vjOld -Raw) -match 'VTOY_MENU_TIMEOUT')) { Write-Host '  WARNING: ventoy.json sets VTOY_MENU_TIMEOUT: the menu will start the install by itself after that time, also when Setup restarts from the stick. Remove it from ventoy.json to avoid a second install.' -ForegroundColor Yellow }
}
Write-Host ("Deploy      : {0} files, {1:n1} MB  ->  {2}" -f $deployFiles.Count, ($deployBytes / 1MB), $dstDeploy)
$afterNote = $(if ($Preset -eq 'none') { 'none: the wizard opens (Presets\default is emptied on the stick)' }
               elseif ($presetScript) { "$($presetScript.Name) runs by itself (copied to Presets\default on the stick)$(if ($presetScript.HasPassword) { '; it holds an initial password in PLAIN TEXT' })" }
               else { $d = Get-RunScripts $deploySrc | Where-Object { $_.Where -eq 'default' } | Select-Object -First 1; $(if ($d) { "as in Presets\default now: $($d.Name)$(if ($d.HasPassword) { ' (holds a plain-text password)' })" } else { 'nothing: the wizard opens' }) })
if ($contents.Private.Count) { Write-Host ("Left out    : {0} of your own files in Deploy\Profiles (other machines, lists of what a PC had){1}" -f $contents.Private.Count, $(if (-not $Machine) { '; -Machine NAME takes the ones of that machine along' })) }
Write-Host ("After install: {0}" -f $afterNote)
Write-Host ("pinget      : {0}" -f $pingetNote)
Write-Host ("Setup drivers: {0} package(s) from {1} machine folder(s)  ->  {2}" -f $winPeFolders.Count, @($winPeFolders | Select-Object -ExpandProperty Machine -Unique).Count, $dstDrivers)
Write-Host ("App Transfer: {0}" -f $(if ($NoRunner) { 'no runner here (-NoRunner)' } else { "runner -> $runnerDst, and `"Read this PC.cmd`" beside it" }))
Write-Host ("This PC     : {0}" -f $(if ($ReadThisPc) { "$env:COMPUTERNAME's users and programs are read onto the target after the build (asks for administrator rights)" } else { 'not read (-ReadThisPc reads it)' }))
if ($Plan) { Remove-Item $tmpXml -Force -ErrorAction SilentlyContinue; Write-Host "`nPlan only: nothing was written."; exit 0 }

# ------------------------------------------------------------------ do it
if ((Test-Path $answerDst) -and -not $isVentoy) { Write-Host 'Replacing the autounattend.xml already on the stick (Rufus writes one when its Windows User Experience options are ticked).' }
New-Item -ItemType Directory -Force -Path (Split-Path $answerDst) | Out-Null
Copy-Item -Path $tmpXml -Destination $answerDst -Force
Remove-Item $tmpXml -Force -ErrorAction SilentlyContinue
if ($isVentoy) {
    $fonts = @()
    if ($useTheme) {
        & robocopy.exe $themeSrc $themeDst /MIR /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy of the Ventoy theme failed with exit code $LASTEXITCODE" }
        $fonts = @(Get-ChildItem -Path $themeSrc -Filter '*.pf2' -File | Sort-Object Name | ForEach-Object { $_.Name })
    }
    $taken = @(Set-VentoyAutoInstall (Join-Path $root 'ventoy\ventoy.json') $VentoyIso '/ventoy/w11ppi/autounattend.xml' -MenuName $VentoyMenuName -ThemeDir $(if ($useTheme) { '/ventoy/theme/w11ppi' } else { '' }) -Fonts $fonts)
    foreach ($t in $taken) { Write-Host "Took the W11PPI answer file off $t (it now goes to $VentoyIso only)." }
}
New-Item -ItemType Directory -Force -Path $dstDeploy | Out-Null
# Spare exported scripts can hold a plain-text password: they stay off the stick (never written, and an older one on the stick is
# removed again) unless -IncludeSparePresets. Presets\default and the README always go.
$spareDirs = @(); $spareFiles = @()
$presetsSrc = Join-Path $deploySrc 'Presets'
if (-not $IncludeSparePresets -and (Test-Path $presetsSrc)) {
    $spareDirs = @(Get-ChildItem -Path $presetsSrc -Directory -Force | Where-Object { $_.Name -ne 'default' } | ForEach-Object { $_.FullName })
    $spareFiles = @(Get-ChildItem -Path $presetsSrc -File -Force | Where-Object { $_.Name -notlike 'README*' } | ForEach-Object { $_.FullName })
}
& robocopy.exe $deploySrc $dstDeploy /MIR /XD (@('work', '__pycache__') + $spareDirs) /XF (@('*.log') + $spareFiles + $contents.Private) /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy of Deploy failed with exit code $LASTEXITCODE" }
foreach ($p in $contents.Private) { $old = Join-Path $dstDeploy $p.Substring($deploySrc.Length); if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force } }   # from an earlier build
if (-not $IncludeSparePresets) {
    $presetsDst = Join-Path $dstDeploy 'Presets'
    if (Test-Path $presetsDst) {
        @(Get-ChildItem -Path $presetsDst -Directory -Force | Where-Object { $_.Name -ne 'default' }) | ForEach-Object { Remove-Item $_.FullName -Recurse -Force }
        @(Get-ChildItem -Path $presetsDst -File -Force | Where-Object { $_.Name -notlike 'README*' }) | ForEach-Object { Remove-Item $_.FullName -Force }
    }
}
# which exported script starts by itself: exactly the one asked for in Presets\default on the stick (the source Deploy is not touched)
if ($Preset) {
    $defDir = Join-Path $dstDeploy 'Presets\default'
    if (Test-Path $defDir) { Remove-Item $defDir -Recurse -Force }
    if ($presetScript) {
        New-Item -ItemType Directory -Force -Path $defDir | Out-Null
        Copy-Item -Path $presetScript.Path -Destination $defDir -Force
        $cmdSrc = [IO.Path]::ChangeExtension($presetScript.Path, '.cmd')
        if (Test-Path $cmdSrc) { Copy-Item -Path $cmdSrc -Destination $defDir -Force }
    }
}
# the copy's own config.json agrees with the answer file (the wizard shows these as its starting values)
$cfgPath = Join-Path $dstDeploy 'config.json'
$cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($machineConfig) { . (Join-Path $deploySrc 'Common.ps1'); [void](Merge-ConfigOverlay $cfg $machineConfig) }
Add-Member -InputObject $cfg -NotePropertyName timezone -NotePropertyValue $s.time_zone -Force
Add-Member -InputObject $cfg -NotePropertyName computer_name -NotePropertyValue $s.computer_name -Force
$cfg | ConvertTo-Json -Depth 20 | Set-Content -Path $cfgPath -Encoding UTF8
if ($winPeFolders.Count -gt 0) {
    foreach ($f in $winPeFolders) {
        $to = Join-Path (Join-Path $dstDrivers $f.Machine) $f.Package
        New-Item -ItemType Directory -Force -Path $to | Out-Null
        & robocopy.exe $f.Path $to /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy of $($f.Package) failed with exit code $LASTEXITCODE" }
    }
}
# App Transfer: the runner and "Read this PC.cmd", from the same Deploy that went onto the stick
$runnerOk = $true
if (-not $NoRunner) {
    $global:LASTEXITCODE = 0
    & (Join-Path $PSScriptRoot 'Copy-Runner.ps1') -Destination $runnerDst -DeployDir $deploySrc
    $runnerOk = ($LASTEXITCODE -eq 0)
}

# ------------------------------------------------------------------ check and manifest
$bad = @()
if (-not $NoRunner -and (-not $runnerOk -or -not (Test-Path (Join-Path $runnerDst 'Read-ThisPc.ps1')) -or -not (Test-Path (Join-Path $root 'w11ppi\Read this PC.cmd')))) { $bad += 'the App Transfer runner or "Read this PC.cmd" was not copied to \w11ppi' }
try { [void][xml](Get-Content $answerDst -Raw) } catch { $bad += 'autounattend.xml is not valid XML' }
if ($isVentoy) {
    try {
        $vj = Get-Content (Join-Path $root 'ventoy\ventoy.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $mine = @(@($vj.auto_install) | Where-Object { $_.image -eq $VentoyIso -and @($_.template) -contains '/ventoy/w11ppi/autounattend.xml' })
        if ($mine.Count -ne 1) { $bad += "ventoy.json has $($mine.Count) auto_install entries for $VentoyIso (expected 1)" }
        $others = @(Get-VentoyAnswerFileImages (Join-Path $root 'ventoy\ventoy.json') | Where-Object { $_.ToLower() -ne $VentoyIso.ToLower() })
        if ($others.Count) { $bad += "ventoy.json still hands the W11PPI answer file to $($others -join ', ')" }
        if (@(@($vj.menu_alias) | Where-Object { $_.image -eq $VentoyIso -and $_.alias -eq $VentoyMenuName }).Count -ne 1) { $bad += "ventoy.json has no single menu name for $VentoyIso" }
        if (@(@($vj.control) | Where-Object { $_.VTOY_DEFAULT_IMAGE -eq $VentoyIso }).Count -ne 1) { $bad += "ventoy.json does not open the menu on $VentoyIso" }
        if ($useTheme) {
            foreach ($p in @($vj.theme.file) + @($vj.theme.fonts)) { if (-not (Test-Path (Join-Path $root $p.TrimStart('/').Replace('/', '\')))) { $bad += "the Ventoy theme file $p is not on the stick" } }
        }
    } catch { $bad += 'ventoy.json is not valid JSON after the change' }
}
foreach ($need in 'Start-Wizard.ps1', 'Start-Deploy.ps1', 'Common.ps1', 'config.json') { if (-not (Test-Path (Join-Path $dstDeploy $need))) { $bad += "Deploy\$need is missing on the target" } }
try { [void](Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $bad += 'the copied config.json is not valid JSON' }
$copied = @(Get-ChildItem -Path $dstDeploy -Recurse -File -Force)
$expected = $deployFiles.Count
if ($Preset) {
    # the default folder was rebuilt: count what it should hold instead of what the source had there
    $srcDef = @(Get-ChildItem -Path (Join-Path $deploySrc 'Presets\default') -Recurse -File -Force -ErrorAction SilentlyContinue).Count
    $dstDef = @(Get-ChildItem -Path (Join-Path $dstDeploy 'Presets\default') -Recurse -File -Force -ErrorAction SilentlyContinue).Count
    $expected = $expected - $srcDef + $dstDef
    if ($presetScript -and -not (Test-Path (Join-Path $dstDeploy ('Presets\default\Run-{0}.ps1' -f $presetScript.Name)))) { $bad += 'the chosen script is not in Presets\default on the target' }
}
if ($copied.Count -ne $expected) { $bad += ("file count differs: {0} copied, {1} expected" -f $copied.Count, $deployFiles.Count) }
$git = ''
try { $git = (& git -C $project rev-parse --short HEAD 2>$null) } catch { }
$manifest = @(
    "W11PPI USB manifest",
    ("built      : {0}" -f (Get-Date -Format 's')),
    ("commit     : {0}" -f $(if ($git) { $git } else { '(not a git checkout)' })),
    ("answer file: sha256 {0}" -f (Get-FileHash $answerDst -Algorithm SHA256).Hash),
    ("target     : {0}" -f $(if ($isVentoy) { "Ventoy stick, answer file for $VentoyIso, Deploy at the root, menu theme $(if ($useTheme) { 'W11PPI' } else { 'unchanged' })" } else { 'unpacked Windows installer (Rufus)' })),
    $(if ($isVentoy) { "ISO files  : " + ((@(Get-VentoyIsos $root) | ForEach-Object { '{0} ({1})' -f $_.Path, (Get-IsoNote $_) }) -join '; ') }),
    ("settings   : " + ($s | ConvertTo-Json -Compress)),
    ("Deploy     : {0} files, {1:n1} MB" -f $copied.Count, (($copied | Measure-Object Length -Sum).Sum / 1MB)),
    ("after install: {0}" -f $afterNote),
    ("pinget     : {0}" -f $pingetNote),
    ("Setup drivers ({0}): {1}" -f $winPeFolders.Count, (($winPeFolders | ForEach-Object { "$($_.Machine)\$($_.Package)" }) -join ', ')),
    ("App Transfer: {0}" -f $(if ($NoRunner) { 'no runner (-NoRunner)' } else { '\w11ppi\runner and \w11ppi\Read this PC.cmd' })),
    ("Collected drivers for the deploy (Deploy\Drivers): " + ((Get-ChildItem (Join-Path $dstDeploy 'Drivers') -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) -join ', '))
)
$manifest = @($manifest | Where-Object { $null -ne $_ })   # the ISO line is only there for a Ventoy stick
$manifest | Set-Content -Path (Join-Path $root 'w11ppi-manifest.txt') -Encoding ASCII
$manifest | ForEach-Object { Write-Host $_ }
if ($bad.Count) { $bad | ForEach-Object { Write-Host "  PROBLEM: $_" -ForegroundColor Red }; exit 1 }
if ($ReadThisPc) {
    # this PC's users and programs, read by the stick's own copy, the same one "Read this PC.cmd" starts. -Wait keeps the
    # administrator copy without a window of its own and brings its result into this log. W11PPI_READPC_TEST (the tests): no
    # administrator prompt and no Pinget.
    Write-Host "`nReading this PC ($env:COMPUTERNAME) onto the target..."
    $ra = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $runnerDst 'Read-ThisPc.ps1'), '-Out', ($root.TrimEnd('\') + '\.'), '-Wait', '-NoData')   # the users' files: "Read this PC.cmd" copies them, after showing them
    if ($env:W11PPI_READPC_TEST) { $ra += @('-NoElevate', '-NoPinget') }
    $global:LASTEXITCODE = 0
    & powershell.exe @ra
    if ($LASTEXITCODE -ne 0) { Write-Host "  PROBLEM: the stick is built, but reading this PC failed (see above). Run \w11ppi\Read this PC.cmd from the stick to try again." -ForegroundColor Red; exit 1 }
    Write-Host "`nWARNING: the stick has the list of this PC's users and programs, NOT their files. If you install Windows over this PC, all its files are lost. Copy them first: run \w11ppi\Read this PC.cmd on the stick, or make your own backup." -ForegroundColor Yellow
}
Write-Host $(if ($isVentoy) { "`nDone. Boot from the stick and pick $VentoyIso. KEEP THE STICK PLUGGED IN until the first sign-in: the install copies C:\Deploy from it." } else { "`nDone. Eject the stick safely, then boot the machine from it." }) -ForegroundColor Green
exit 0   # said outright: New-UsbStick.ps1 reads the exit code, and without this it is the last program's (git's 128 outside a checkout)
