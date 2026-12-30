<#
  New-UsbStick.ps1 - makes W11PPI's own install stick from one or more Windows ISO files: no Rufus, no Ventoy.
  Run it in an ADMINISTRATOR PowerShell (it partitions the stick, edits a boot.wim with DISM and writes the boot menu with bcdedit).

      .\New-UsbStick.ps1 -Disk 3 -Iso 'C:\ISO\Win11_LTSC.iso'                    one installer
      .\New-UsbStick.ps1 -Disk 3 -Iso 'C:\ISO\a.iso','C:\ISO\b.iso' -Machine example   two installers, a machine preset
      .\New-UsbStick.ps1 -Disk 3 -Iso ... -Plan                                  show what it would do, change nothing
      .\New-UsbStick.ps1 -ListDisks                                              the USB disks it could use

  -Disk is the disk NUMBER (Get-Disk, or -ListDisks). Only a USB disk that holds neither the running Windows nor its boot files
  is accepted, and it is WIPED: the script shows its name, its size and what is on it, and asks you to type the number again. A disk
  that holds files or is not a stick gets a second question (-Yes skips both). A disk that holds an ISO, the -RescuePe file, the
  -Settings file or W11PPI itself is refused.
  What it does (Tools\Stick-Lib.ps1 has the details):
    1. wipes the disk: GPT, partition 1 FAT32 "W11PPI-BOOT" (-BootSizeGB, default 1), partition 2 NTFS "W11PPI" (the rest)
    2. unpacks each ISO into win\<name>\ on partition 2 (with w11ppi-name.txt, the name the installer list shows)
    3. ONE shared WinPE: Setup's image of the newest ISO's boot.wim, with our start script, goes to w11ppi\boot.wim on
       partition 1; the boot files and the menu come from that ISO too. The menu has one line, "W11PPI - install Windows",
       and no timeout (nothing starts by itself). In WinPE the start script lists the installers (none to choose with one)
       and runs the chosen folder's Setup with its answer file, from the stick, so $OEM$ works.
    4. runs Build-Usb.ps1 for each folder: answer file, Deploy to sources\$OEM$\$1\Deploy, Setup drivers to the stick's
       \$WinPEDriver$ (shared by all), -Settings / -Machine / -Preset / -SkipPinget / -SkipSetupDrivers passed on
  -RescuePe <boot.wim>: a ready rescue WinPE (Ianitor's) becomes the shared WinPE instead of Setup's image in step 3; it is
  copied as it is (no start script added: Ianitor finds the stick and runs the installers itself), and the menu line reads
  "IANITOR - WindowsPE Rescue disk and Pre-Installer". The boot partition must hold it (-BootSizeGB).
  Linux images come later. Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [int]$Disk = -1,
    [string[]]$Iso = @(),
    [string]$Settings = '',
    [string]$Machine = '',
    [string]$Preset = '',
    [int]$BootSizeGB = 1,        # the FAT32 boot partition: boot files, the menu and the one shared WinPE (about 0.55 GB)
    [switch]$SkipPinget,
    [switch]$SkipSetupDrivers,
    [switch]$Plan,
    [switch]$Yes,
    [switch]$ListDisks,
    [switch]$AllowVirtualDisk,   # also accept a mounted VHD/VHDX as the "stick" (a Hyper-V test run); never a real fixed disk
    [string]$RescuePe = '',      # Ianitor's boot.wim as the shared WinPE; the menu line then says Ianitor
    $TestDisk = $null   # the tests pass a stand-in for Get-Disk's answer (with -Plan only)
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Usb-Lib.ps1')     # Test-WindowsIso
. (Join-Path $PSScriptRoot 'Stick-Lib.ps1')

if ($ListDisks) {
    $usb = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' })
    if (-not $usb.Count) { Write-Host 'No USB disk found.'; exit 0 }
    foreach ($d in $usb) {
        $why = @(Test-StickDisk $d)
        Write-Host ("  {0,2}  {1,-40} {2,7:n1} GB   {3}" -f $d.Number, $d.FriendlyName, ($d.Size / 1GB), $(if ($why.Count) { 'not usable: ' + ($why -join '; ') } else { 'usable' }))
        foreach ($t in @(Get-StickDiskText @(Get-StickDiskVolumes $d.Number))) { Write-Host "        $t" }
    }
    exit 0
}

# ------------------------------------------------------------------ checks (nothing is changed until they all pass)
$problems = @()
if ($Disk -lt 0) { $problems += 'give -Disk <number> (see -ListDisks)' }
if (-not $Iso.Count) { $problems += 'give -Iso with at least one Windows ISO file' }
if ($BootSizeGB -lt 1 -or $BootSizeGB -gt 16) { $problems += '-BootSizeGB must be 1 to 16' }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $Plan -and -not $isAdmin) { $problems += 'run this in an ADMINISTRATOR PowerShell (partitioning, DISM and bcdedit need it); -Plan works without' }
$images = @()
foreach ($i in $Iso) {
    if (-not (Test-Path -LiteralPath $i -PathType Leaf)) { $problems += "there is no ISO file $i"; continue }
    $w = Test-WindowsIso $i
    if ($w -ne $true) { $problems += $(if ($w -eq $false) { "$i is not a Windows installer (no sources\boot.wim with an install.wim or install.esd)" } else { "$i could not be opened as an ISO" }); continue }
    $f = (Resolve-Path -LiteralPath $i).Path
    $images += [pscustomobject]@{ Iso = $f; Name = (Get-StickImageName $f); List = (Get-StickListName $f); Bytes = (Get-Item -LiteralPath $f).Length; PeVersion = $null }
}
$dupes = @($images | Group-Object Name | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
if ($dupes.Count) { $problems += ('two ISOs would get the same folder name ({0}): rename one ISO file' -f ($dupes -join ', ')) }

$bootBytes = [int64]$BootSizeGB * 1GB
$menuLine = $script:StickMenuLine
if ($RescuePe) {
    if (-not (Test-Path -LiteralPath $RescuePe -PathType Leaf) -or $RescuePe -notmatch '\.wim$') { $problems += "-RescuePe: there is no WIM file $RescuePe" }
    else {
        $RescuePe = (Resolve-Path -LiteralPath $RescuePe).Path
        $menuLine = $script:StickMenuLineRescue
        # the boot files take about 0.1 GB beside the WinPE; FAT32 holds no file over 4 GB
        $rpBytes = (Get-Item -LiteralPath $RescuePe).Length
        if ($rpBytes + 300MB -gt $bootBytes) { $problems += ('-RescuePe is {0:n0} MB: give -BootSizeGB {1} or more' -f ($rpBytes / 1MB), [int][Math]::Ceiling(($rpBytes + 300MB) / 1GB)) }
    }
}
$d = $null
if ($Disk -ge 0) {
    if ($Plan -and $TestDisk) { $d = $TestDisk } else { $d = Get-Disk -Number $Disk -ErrorAction SilentlyContinue }
    foreach ($w in @(Test-StickDisk $d -AllowVirtual:$AllowVirtualDisk)) { $problems += "disk ${Disk}: $w" }
    $volumes = @(if ($Plan -and $TestDisk) { $TestDisk.Volumes | Where-Object { $_ } } else { Get-StickDiskVolumes $Disk })
    foreach ($p in @(Get-StickInputsOnDisk $volumes (@($images | ForEach-Object { $_.Iso }) + @($RescuePe, $Settings, (Split-Path $PSScriptRoot -Parent) | Where-Object { $_ -and (Test-Path -LiteralPath $_) })))) {
        $problems += "$p is on disk $Disk itself, and the build would erase it: copy it to another disk first"
    }
    $need = [int64](($images | Measure-Object Bytes -Sum).Sum) + $bootBytes + 2GB   # the ISOs unpacked, the boot partition, room for Deploy
    if ($d -and [int64]$d.Size -lt $need) { $problems += ('disk {0} is too small for these ISOs: {1:n1} GB needed, {2:n1} GB there' -f $Disk, ($need / 1GB), ([int64]$d.Size / 1GB)) }
}
if ($problems.Count) { $problems | ForEach-Object { Write-Host "  PROBLEM: $_" -ForegroundColor Red }; exit 1 }

Write-Host ("Disk {0}: {1}, {2:n1} GB  ->  WIPED: FAT32 W11PPI-BOOT ({3} GB) + NTFS W11PPI (the rest)" -f $Disk, $d.FriendlyName, ([int64]$d.Size / 1GB), $BootSizeGB)
Write-Host 'On it now, and gone after this:'
foreach ($t in @(Get-StickDiskText $volumes)) { Write-Host "    $t" }
$doubts = @(Get-StickWipeDoubts $volumes)
if ($doubts.Count) { Write-Host ("  WARNING: {0}." -f ($doubts -join '; ')) -ForegroundColor Yellow }
Write-Host ("Boot menu   : '{0}' (no timeout), one shared WinPE {1}" -f $menuLine, $(if ($RescuePe) { "= $RescuePe (rescue WinPE, as it is)" } else { 'from the newest ISO' }))
Write-Host $(if ($images.Count -gt 1) { 'Installers  (WinPE asks which, by number):' } else { 'Installer   (WinPE starts it, nothing to choose):' })
foreach ($im in $images) { Write-Host ("    {0}   <- {1}  (folder win\{2})" -f $im.List, $im.Iso, $im.Name) }
Write-Host ("Each folder then gets Build-Usb.ps1: answer file, Deploy in sources\`$OEM`$\`$1\Deploy{0}{1}{2}" -f $(if ($Machine) { ", machine $Machine" }), $(if ($Preset) { ", preset $Preset" }), $(if ($SkipSetupDrivers) { ', no Setup drivers' } else { ', Setup drivers in \$WinPEDriver$' }))
if ($Plan) { Write-Host "`nPlan only: nothing was written."; exit 0 }

if (-not $Yes) {
    $typed = Read-Host ("Type the disk number ({0}) to wipe {1} ({2:n1} GB), anything else stops" -f $Disk, $d.FriendlyName, ([int64]$d.Size / 1GB))
    if ($typed.Trim() -ne [string]$Disk) { Write-Host 'Stopped: nothing was changed.'; exit 1 }
    if ($doubts.Count) {
        $typed = Read-Host 'Everything listed above is erased and cannot be brought back. Type ERASE to go on, anything else stops'
        if ($typed.Trim() -cne 'ERASE') { Write-Host 'Stopped: nothing was changed.'; exit 1 }
    }
}

# ------------------------------------------------------------------ do it
Write-Host 'Partitioning...'
$parts = Initialize-StickDisk -Number $Disk -BootBytes $bootBytes -Expected $d -AllowVirtual:$AllowVirtualDisk   # checks the disk again first
$bootRoot = $parts.Boot + '\'
$dataRoot = $parts.Data + '\'
New-Item -ItemType Directory -Force -Path (Join-Path $dataRoot 'w11ppi') | Out-Null
$stickId = 'W11PPI install stick, built ' + (Get-Date -Format 's') + ', ' + [guid]::NewGuid().ToString('N').Substring(0, 8)   # also inside the WinPE: the start script finds THIS stick
Set-Content -Path (Join-Path $dataRoot $script:StickMarker) -Value $stickId -Encoding ASCII

foreach ($im in $images) {
    $dest = Join-Path $dataRoot ('win\' + $im.Name)
    Write-Host "Unpacking $($im.Iso) to $dest ..."
    Copy-IsoTo $im.Iso $dest
    Set-Content -Path (Join-Path $dest 'w11ppi-name.txt') -Value $im.List -Encoding ASCII
    $wim = Join-Path $dest 'sources\boot.wim'
    $idx = Get-SetupImageIndex $wim
    $im.PeVersion = [version](Get-WindowsImage -ImagePath $wim -Index $idx).Version
}

# the shared WinPE: Setup's image of the newest ISO's boot.wim (a newer WinPE runs older Setups; not the other way round, as a rule)
$pe = @($images | Sort-Object PeVersion -Descending)[0]
$peDir = Join-Path $dataRoot ('win\' + $pe.Name)
New-Item -ItemType Directory -Force -Path (Join-Path $bootRoot 'w11ppi') | Out-Null
if ($RescuePe) {
    # the rescue WinPE as it is; the boot files and the menu below still come from the newest ISO
    Write-Host "Shared WinPE: the rescue WinPE $RescuePe"
    Copy-Item -LiteralPath $RescuePe -Destination (Join-Path $bootRoot 'w11ppi\boot.wim') -Force
} else {
    Write-Host "Shared WinPE: from $($pe.Iso) (WinPE $($pe.PeVersion))"
    $tmpWim = Join-Path ([IO.Path]::GetTempPath()) ('w11ppi-pe-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.wim')
    try {
        Copy-Item -LiteralPath (Join-Path $peDir 'sources\boot.wim') -Destination $tmpWim -Force
        Write-Host '  start script into it (DISM)...'
        Add-StickBootWimFiles -WimPath $tmpWim -Index (Get-SetupImageIndex $tmpWim) -Files @{ 'winpeshl.ini' = (New-StickWinpeshl); 'w11ppi-start.cmd' = (New-StickStartScript); 'w11ppi-stick.id' = $stickId }
        Copy-Item -LiteralPath $tmpWim -Destination (Join-Path $bootRoot 'w11ppi\boot.wim') -Force
    } finally { Remove-Item $tmpWim -Force -ErrorAction SilentlyContinue }
}

# Windows Boot Manager, its files and its menu from the same ISO; the menu becomes ours (Write-StickBcd)
& robocopy.exe (Join-Path $peDir 'efi') (Join-Path $bootRoot 'EFI') /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy of the boot files failed with exit code $LASTEXITCODE" }
New-Item -ItemType Directory -Force -Path (Join-Path $bootRoot 'boot') | Out-Null
Copy-Item -Path (Join-Path $peDir 'boot\boot.sdi') -Destination (Join-Path $bootRoot 'boot\boot.sdi') -Force   # where the ISO's ramdisk options look
$bcd = Join-Path $bootRoot 'EFI\Microsoft\Boot\BCD'
Get-ChildItem -Path (Join-Path $bootRoot 'EFI\Microsoft\Boot') -Filter 'BCD*' -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.IsReadOnly = $false }
# the ISO's BCD log files, if any (by name: the wildcard "BCD.*" also matches "BCD" itself, which deleted the menu on 27 Nov 2026)
Get-ChildItem -Path (Join-Path $bootRoot 'EFI\Microsoft\Boot') -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^bcd\.log' } | Remove-Item -Force
if (-not (Test-Path -LiteralPath $bcd)) { throw "the ISO's boot menu (efi\microsoft\boot\bcd) is not on the boot partition" }
Write-Host 'Writing the boot menu from the ISO''s own (bcdedit)...'
[void](Write-StickBcd -Store $bcd -Entries @([pscustomobject]@{ Name = $menuLine; Wim = '\w11ppi\boot.wim' }))

# the existing builder fills each folder; the Setup drivers go once to the stick's root, where Setup looks for them
$bu = Join-Path $PSScriptRoot 'Build-Usb.ps1'
$failed = @()
foreach ($im in $images) {
    $args2 = @{ Out = (Join-Path $dataRoot ('win\' + $im.Name)); SetupDriversTo = (Join-Path $dataRoot '$WinPEDriver$'); NoRunner = $true }   # the runner goes once to the stick's \w11ppi (below)
    if ($Settings) { $args2.Settings = $Settings }
    if ($Machine) { $args2.Machine = $Machine }
    if ($Preset) { $args2.Preset = $Preset }
    if ($SkipPinget) { $args2.SkipPinget = $true }
    if ($SkipSetupDrivers) { $args2.SkipSetupDrivers = $true }
    Write-Host "Build-Usb for win\$($im.Name) ..."
    $global:LASTEXITCODE = 0   # never the code a robocopy above left behind
    & $bu @args2
    if ($LASTEXITCODE -ne 0) { $failed += $im.Name }
}

# the runner for App Transfer hand-offs (\w11ppi\runner\, started by "Install these programs.cmd" in \w11ppi\app-transfer\<PC>-<date>\)
$global:LASTEXITCODE = 0
& (Join-Path $PSScriptRoot 'Copy-Runner.ps1') -Destination (Join-Path $dataRoot 'w11ppi\runner')
$runnerOk = ($LASTEXITCODE -eq 0)

# ------------------------------------------------------------------ check and manifest
$bad = @()
if (-not $runnerOk -or -not (Test-Path (Join-Path $dataRoot 'w11ppi\runner\Install-Programs.ps1'))) { $bad += 'the App Transfer runner (w11ppi\runner) was not copied' }
if (-not (Test-Path (Join-Path $bootRoot 'EFI\BOOT\bootx64.efi'))) { $bad += 'EFI\BOOT\bootx64.efi is missing on the boot partition' }
if (-not (Test-Path $bcd)) { $bad += 'the boot menu (EFI\Microsoft\Boot\BCD) was not written' }
if (-not (Test-Path (Join-Path $bootRoot 'w11ppi\boot.wim'))) { $bad += 'the shared WinPE (w11ppi\boot.wim) is missing on the boot partition' }
foreach ($im in $images) {
    $dir = Join-Path $dataRoot ('win\' + $im.Name)
    foreach ($need in 'setup.exe', 'w11ppi-name.txt', 'autounattend.xml', 'sources\$OEM$\$1\Deploy\Start-Wizard.ps1') { if (-not (Test-Path (Join-Path $dir $need))) { $bad += "win\$($im.Name)\$need is missing" } }
}
foreach ($n in $failed) { $bad += "Build-Usb failed for win\$n (see its output above)" }
$git = ''
try { $git = (& git -C (Split-Path $PSScriptRoot -Parent) rev-parse --short HEAD 2>$null) } catch { }
$manifest = @('W11PPI install stick (own boot menu)', ('built      : {0}' -f (Get-Date -Format 's')), ('commit     : {0}' -f $(if ($git) { $git } else { '(not a git checkout)' })), $(if ($RescuePe) { 'WinPE      : rescue WinPE {0}' -f $RescuePe } else { 'WinPE      : from {0} (WinPE {1})' -f $pe.Iso, $pe.PeVersion }))
$manifest += @($images | ForEach-Object { 'installer  : win\{0}  <- {1}  ("{2}")' -f $_.Name, $_.Iso, $_.List })
$manifest | Set-Content -Path (Join-Path $dataRoot 'w11ppi-manifest.txt') -Encoding ASCII
if ($bad.Count) { $bad | ForEach-Object { Write-Host "  PROBLEM: $_" -ForegroundColor Red }; exit 1 }
Write-Host "`nDone. Boot from the stick (Secure Boot may stay on), pick '$menuLine'. Nothing starts by itself." -ForegroundColor Green
