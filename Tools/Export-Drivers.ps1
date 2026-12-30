<#
  Export-Drivers.ps1 - collects the drivers of a computer that already works, so the deploy can install them offline
  on the next fresh install of THE SAME machine, before it needs the network.
  Run it (as administrator) on the computer while its old Windows still runs, or on any working install of the same hardware.

      .\Export-Drivers.ps1 -List                     show what would be exported, change nothing
      .\Export-Drivers.ps1                           export network, storage controller drivers (the ones the deploy cannot do without)
      .\Export-Drivers.ps1 -Class Net,SCSIAdapter,HDC,Bluetooth,Media
      .\Export-Drivers.ps1 -AllClasses               every third-party driver (bigger; graphics drivers are better left to the package manager)
      .\Export-Drivers.ps1 -Name 'MediaServer'       folder name (default: the board or model name)

  What it exports: only drivers a vendor added (Get-WindowsDriver -Online). Windows' own drivers are not listed because every
  fresh install already has them. Each driver package goes through "pnputil /export-driver" into
  Deploy\Drivers\<Name>\<Class>-<inf name>\, and machine.json (maker, model, board) says which computer the folder belongs to,
  so the deploy installs it only there. Copy Deploy\Drivers to the USB with the rest of Deploy.
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [string]$Name = '',
    [string[]]$Class = @('Net', 'SCSIAdapter', 'HDC'),   # Net = Ethernet and Wi-Fi, SCSIAdapter/HDC = storage controllers (RAID, NVMe, SATA)
    [switch]$AllClasses,
    [switch]$List,
    [string]$Dest = ''
)
$ErrorActionPreference = 'Stop'
$deployDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'Deploy'
. (Join-Path $deployDir 'Common.ps1')
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host 'Run this from an elevated PowerShell (Run as administrator): the driver store cannot be read otherwise.' -ForegroundColor Red; exit 1 }

$id = Get-MachineIdentity
$all = @(Get-WindowsDriver -Online)   # without -All this is only the drivers added from outside Windows
$pick = @($all | Where-Object { $AllClasses -or ($Class -contains $_.ClassName) } | Sort-Object ClassName, ProviderName)
Write-Host ("This computer: {0} / {1} / board {2}" -f $id.manufacturer, $id.model, $id.board)
Write-Host ("{0} third-party driver package(s) installed, {1} match the classes: {2}" -f $all.Count, $pick.Count, $(if ($AllClasses) { 'all' } else { $Class -join ', ' }))
$pick | Select-Object @{n = 'Package'; e = { $_.Driver } }, ClassName, ProviderName, Version, @{n = 'Date'; e = { ([datetime]$_.Date).ToString('yyyy-MM-dd') } }, @{n = 'Original'; e = { Split-Path $_.OriginalFileName -Leaf } } | Format-Table -AutoSize
if ($List) { Write-Host 'Nothing exported (-List).'; exit 0 }
if ($pick.Count -eq 0) { Write-Host 'Nothing to export. Try -AllClasses, or -List to see what is installed.' -ForegroundColor Yellow; exit 0 }

if (-not $Name) { $Name = $(if (-not (Test-GenericName $id.board)) { $id.board } elseif (-not (Test-GenericName $id.model)) { "$($id.manufacturer) $($id.model)" } else { $env:COMPUTERNAME }) }
$Name = ($Name -replace '[\\/:*?"<>|]', '_').Trim()
if (-not $Dest) { $Dest = Join-Path $deployDir 'Drivers' }
$target = Join-Path $Dest $Name
New-Item -ItemType Directory -Force -Path $target | Out-Null

$manifest = @()
foreach ($d in $pick) {
    $sub = Join-Path $target ('{0}-{1}' -f $d.ClassName, [IO.Path]::GetFileNameWithoutExtension($d.OriginalFileName))
    New-Item -ItemType Directory -Force -Path $sub | Out-Null
    [void](Invoke-Native 'pnputil.exe' @('/export-driver', $d.Driver, $sub))
    $manifest += ('{0}  {1}  {2}  {3}  {4}' -f $d.ClassName, $d.ProviderName, $d.Version, ([datetime]$d.Date).ToString('yyyy-MM-dd'), $d.OriginalFileName)
    Write-Host ("  exported {0} ({1}, {2})" -f $d.Driver, $d.ClassName, $d.ProviderName)
}
[pscustomobject]@{ manufacturer = $id.manufacturer; model = $id.model; board = $id.board; exported = (Get-Date -Format s); classes = $(if ($AllClasses) { 'all' } else { $Class }) } |
    ConvertTo-Json | Set-Content -Path (Join-Path $target 'machine.json') -Encoding ASCII
$manifest | Set-Content -Path (Join-Path $target 'drivers.txt') -Encoding ASCII
$mb = [math]::Round((Get-ChildItem $target -Recurse -File | Measure-Object Length -Sum).Sum / 1MB, 1)
Write-Host ("`nDone: {0} package(s), {1} MB in {2}" -f $pick.Count, $mb, $target)
if (Test-GenericName $id.board) { Write-Host 'Note: this computer has no usable board name, so the folder is matched by maker and model.' -ForegroundColor Yellow }
