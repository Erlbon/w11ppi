<#
  Download-Pinget.ps1 - puts pinget (Devolutions, MIT licence) on the stick, so the deploy does not have to fetch it.
  pinget is a portable winget client: it installs the programs from winget's catalogue on Windows 11 LTSC, which has no winget.
  Run once on a PC with internet. It fills Deploy\Pinget with:
      pinget.exe            the program (about 20 MB)
      pinget-version.txt    version, source address, date and SHA-256 of the zip and of pinget.exe
  The version, address and SHA-256 are pinned in Deploy\Common.ps1 ($PingetPin, the same pin as Ianitor's builder). The zip must
  have that SHA-256 and pinget.exe a valid signature from Devolutions, or nothing is written.
  Deploy\Pinget is not in git (.gitignore): the file is Devolutions', and it is fetched again from the pin.
      .\Download-Pinget.ps1            skip it when the pinned version is already there
      .\Download-Pinget.ps1 -Force     download again
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [string]$Dest = '',    # default Deploy\Pinget next to Tools
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # the progress bar makes Invoke-WebRequest many times slower in Windows PowerShell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
$deployDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'Deploy'
. (Join-Path $deployDir 'Common.ps1')   # $PingetPin, Test-PingetExe
if (-not $Dest) { $Dest = Join-Path $deployDir 'Pinget' }
$exe = Join-Path $Dest 'pinget.exe'
$verFile = Join-Path $Dest 'pinget-version.txt'

if (-not $Force -and (Test-Path $exe) -and (Test-Path $verFile) -and ((Get-Content $verFile -Raw) -match [regex]::Escape("version: $($PingetPin.Version)")) -and -not (Test-PingetExe $exe)) {
    Write-Host "pinget $($PingetPin.Version) is already in $Dest. Use -Force to download again."
    exit 0
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('pinget-dl-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
try {
    $zip = Join-Path $tmp 'pinget-windows-x64.zip'
    Write-Host ("Downloading pinget {0} ({1:n1} MB)`r`n  from {2}`r`n  to   {3}" -f $PingetPin.Version, ($PingetPin.Size / 1MB), $PingetPin.Url, $zip)
    Invoke-WebRequest -UseBasicParsing -Uri $PingetPin.Url -OutFile $zip
    $zipHash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    if ($zipHash -ne $PingetPin.Sha256) { throw "SHA256 of the download is $zipHash, the pin says $($PingetPin.Sha256): not used" }
    Write-Host "  SHA256 matches the pin."
    Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $tmp 'x') -Force
    $got = Join-Path $tmp 'x\pinget.exe'
    $bad = Test-PingetExe $got
    if ($bad) { throw "${bad}: not used" }
    Write-Host "  pinget.exe is signed by Devolutions."
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    Copy-Item -LiteralPath $got -Destination $exe -Force
    $exeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
    @("version: $($PingetPin.Version)", "source: $($PingetPin.Url)", "downloaded: $(Get-Date -Format s)",
      "zip sha256: $zipHash", "pinget.exe sha256: $exeHash", "licence: MIT (Devolutions)") | Set-Content -Path $verFile -Encoding ASCII
    Write-Host "Done: $exe"
} finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
