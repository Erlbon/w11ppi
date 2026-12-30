<#
  New-TestVm.ps1 - builds a Hyper-V test machine that installs Windows from the LTSC ISO with this project's
  autounattend.xml and Deploy folder, so the whole thing can be tried without touching real hardware.
  Run it from an ELEVATED PowerShell (Hyper-V needs administrator rights).

      .\New-TestVm.ps1 -IsoPath '<path to the official Windows 11 Enterprise LTSC 2024 .iso>'
      .\New-TestVm.ps1 -Remove        delete the VM and its files again

  How the answer file and the Deploy folder get in: a second virtual DVD (label LTSCSRC, built here from this project) holds
  autounattend.xml at its root and the Deploy folder. Windows Setup only looks for autounattend.xml on REMOVABLE media (USB
  stick, DVD), never on a fixed disk, so a DVD it is. The first logon command copies C:\Deploy from that DVD.
  Setup still asks which edition and which disk to use. Everything lives in %TEMP%\w11ppi-vm (-Root changes it). Keep this file ASCII only.
#>
param(
    [string]$IsoPath = '',
    [string]$Name = 'w11ppi-test',
    [string]$Root = (Join-Path ([IO.Path]::GetTempPath()) 'w11ppi-vm'),
    [int]$StartupGB = 4,     # Windows 11 Setup needs at least 4 GB to start
    [int]$MemoryGB = 6,      # the most the VM may grow to (dynamic memory; it gives back what it does not use)
    [int]$DiskGB = 80,
    [int]$Cpus = 4,
    [string]$Switch = 'Default Switch',
    [switch]$Remove,
    [switch]$RefreshDvd,     # keep the running VM, only replace the files on its answer-file DVD
    [string]$Machine = '',   # a machine preset from Deploy\Profiles\Machines (e.g. example): its values go into the answer file and the staged config.json, as Build-Usb.ps1 -Machine does
    [string]$ComputerName = '',   # test copy of config.json gets this computer name (the answer file keeps *), so the deploy renames the machine and resumes after the restart
    [string]$InitialPassword = '',  # unattended run: a Run script with this password (plain text, test VM only) is put in Presets\default and starts by itself after its 30 s countdown
    [string]$TempPassword = '',   # test VM only: give deploy-tmp this password in the staged answer file (the repo's has none), so PowerShell Direct can sign in as it; Windows refuses that for a blank password
    [switch]$NoConnect,      # do not open the vmconnect window
    [switch]$KeepLockDown    # leave the deploy account's lock-down ON (the real configuration); the enhanced session then does not work, so drive the VM through PowerShell Direct
)
$ErrorActionPreference = 'Stop'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host 'Run this from an elevated PowerShell (Run as administrator).' -ForegroundColor Red; exit 1 }
$project = Split-Path $PSScriptRoot -Parent

if ($Remove) {
    $vm = Get-VM -Name $Name -ErrorAction SilentlyContinue
    if ($vm) { Stop-VM -Name $Name -TurnOff -Force -ErrorAction SilentlyContinue; Remove-VM -Name $Name -Force }
    Remove-Item $Root -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "Removed $Name and $Root"
    exit 0
}

if (-not $RefreshDvd) {
    if (-not $IsoPath -or -not (Test-Path $IsoPath)) { Write-Host "Give -IsoPath with the LTSC .iso file (not found: '$IsoPath')." -ForegroundColor Red; exit 1 }
    if (Get-VM -Name $Name -ErrorAction SilentlyContinue) { Write-Host "A VM called $Name already exists. Run with -Remove first (or -RefreshDvd to only update the files in it)." -ForegroundColor Red; exit 1 }
}
New-Item -ItemType Directory -Force -Path $Root | Out-Null

# 1. the answer-file DVD: autounattend.xml at the root plus the Deploy folder, written with Windows' own IMAPI (no ADK needed)
$stage = Join-Path $Root 'source'
Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $stage | Out-Null
& robocopy.exe (Join-Path $project 'Deploy') (Join-Path $stage 'Deploy') /E /XD '.git' 'work' /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy exit code $LASTEXITCODE" }
. (Join-Path $project 'Deploy\Common.ps1')   # Get-MachinePreset, Merge-ConfigOverlay, ConvertTo-AsciiJson
. (Join-Path $project 'Tools\Usb-Lib.ps1')   # New-AnswerFile, New-IsoImage
$machineConfig = $null
if ($Machine) {
    # the same overlay Build-Usb.ps1 -Machine applies: "usb" over Tools\usb-settings.json (answer file), "config" over config.json
    $mp = Get-MachinePreset $Machine (Join-Path $project 'Deploy')
    $usbSettings = Get-Content (Join-Path $project 'Tools\usb-settings.json') -Raw | ConvertFrom-Json
    if ($mp.PSObject.Properties['usb']) { [void](Merge-ConfigOverlay $usbSettings $mp.usb) }
    if ($mp.PSObject.Properties['config']) { $machineConfig = $mp.config }
    New-AnswerFile (Join-Path $project 'autounattend.xml') $usbSettings (Join-Path $stage 'autounattend.xml')
} else {
    Copy-Item -Path (Join-Path $project 'autounattend.xml') -Destination $stage -Force
}
if ($TempPassword) {
    # the account's password and the autologon password, in the staged copy only
    $ua = Join-Path $stage 'autounattend.xml'
    [xml]$ux = Get-Content $ua -Raw -Encoding UTF8
    $ns = New-Object System.Xml.XmlNamespaceManager $ux.NameTable
    $ns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
    $pwNodes = @($ux.SelectNodes('//u:LocalAccount[u:Name="deploy-tmp"]/u:Password/u:Value | //u:AutoLogon/u:Password/u:Value', $ns))
    if ($pwNodes.Count -ne 2) { throw "expected 2 deploy-tmp password fields in the answer file, found $($pwNodes.Count)" }
    foreach ($n in $pwNodes) { $n.InnerText = $TempPassword }
    $ux.Save($ua)
}
# The deploy denies the deploy account every Remote Desktop logon (a safety measure); Hyper-V's enhanced session (copy and
# paste into the VM) IS a Remote Desktop logon, so only in this test copy of the config the lock-down is switched off.
$stageCfg = Join-Path $stage 'Deploy\config.json'
$cfgObj = Get-Content $stageCfg -Raw -Encoding UTF8 | ConvertFrom-Json
if ($machineConfig) { [void](Merge-ConfigOverlay $cfgObj $machineConfig) }
if ($ComputerName) { Add-Member -InputObject $cfgObj -NotePropertyName computer_name -NotePropertyValue $ComputerName -Force }
if (-not $KeepLockDown) { Add-Member -InputObject $cfgObj.settings -NotePropertyName lock_temp_account -NotePropertyValue $false -Force }
$cfgObj | ConvertTo-Json -Depth 20 | Set-Content -Path $stageCfg -Encoding UTF8
if ($InitialPassword) {
    # unattended: the saved answer to every wizard question (Presets\default\Run-*.ps1 starts by itself); the test VM's password is in plain text on purpose
    . (Join-Path $project 'Deploy\Wizard\Export.ps1')
    [void](Export-RunScript -Path (Join-Path $stage 'Deploy\Presets\default\Run-vmtest.ps1') -Config $cfgObj -Summary 'W11PPI test VM run (tests\New-TestVm.ps1 -InitialPassword)' -Password $InitialPassword -TemplatePath (Join-Path $project 'Deploy\Wizard\Run-Template.ps1'))
}
# the stick marker: the answer file's first-logon command only takes \Deploy from a drive that has it
Set-Content -Path (Join-Path $stage 'w11ppi-manifest.txt') -Value ('w11ppi test VM answer-file DVD, built {0:s} by tests\New-TestVm.ps1' -f (Get-Date)) -Encoding ASCII
$srcIso = Join-Path $Root ('source-{0:HHmmss}.iso' -f (Get-Date))
New-IsoImage -SourceDir $stage -Path $srcIso -VolumeName 'LTSCSRC'   # Tools\Usb-Lib.ps1
if (-not (Test-Path $srcIso) -or (Get-Item $srcIso).Length -lt 100KB) { throw "the answer-file DVD was not written: $srcIso" }
Write-Host ("Answer-file DVD: {0} ({1} MB)" -f $srcIso, [int]((Get-Item $srcIso).Length / 1MB))

if ($RefreshDvd) {
    # swap the files in the running VM: its second DVD drive gets the fresh image
    $drive2 = @(Get-VMDvdDrive -VMName $Name)[1]
    Set-VMDvdDrive -VMName $Name -ControllerNumber $drive2.ControllerNumber -ControllerLocation $drive2.ControllerLocation -Path $srcIso
    Write-Host "Done. In the VM, in an administrator PowerShell:  robocopy D:\Deploy C:\Deploy /E   (use the DVD's drive letter), then start the wizard again:"
    Write-Host '  powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File C:\Deploy\Start-Wizard.ps1'
    exit 0
}

# 2. the machine: generation 2, TPM and secure boot like real hardware, boots the Windows ISO first
$osVhd = Join-Path $Root 'os.vhdx'
New-VHD -Path $osVhd -SizeBytes ($DiskGB * 1GB) -Dynamic | Out-Null
$vm = New-VM -Name $Name -Generation 2 -MemoryStartupBytes ($StartupGB * 1GB) -VHDPath $osVhd -SwitchName $Switch -Path $Root
Set-VMProcessor -VMName $Name -Count $Cpus
Set-VMMemory -VMName $Name -DynamicMemoryEnabled $true -MinimumBytes 2GB -StartupBytes ($StartupGB * 1GB) -MaximumBytes ($MemoryGB * 1GB)
Add-VMDvdDrive -VMName $Name -Path $IsoPath
$winDvd = Get-VMDvdDrive -VMName $Name | Select-Object -First 1
Set-VMFirmware -VMName $Name -FirstBootDevice $winDvd
Add-VMDvdDrive -VMName $Name -Path $srcIso
Set-VMKeyProtector -VMName $Name -NewLocalKeyProtector
Enable-VMTPM -VMName $Name
Set-VM -Name $Name -CheckpointType Standard -AutomaticCheckpointsEnabled $false

Start-VM -Name $Name
if (-not $NoConnect) { Start-Process vmconnect.exe -ArgumentList 'localhost', $Name }
Write-Host "`nVM $Name started. Press a key quickly if it says 'Press any key to boot from CD or DVD'."
Write-Host "Setup should now run without the language and account questions; it only asks for the edition and the disk ($DiskGB GB)."
Write-Host "If it asks the language and region questions, Setup did not find the answer file (check that the second DVD is attached and labelled LTSCSRC)."
Write-Host "Remove everything afterwards with: .\New-TestVm.ps1 -Remove"
