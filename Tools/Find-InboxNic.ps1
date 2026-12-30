<#
  Find-InboxNic.ps1 - is a network chip supported by Windows 11 out of the box, or does it need a driver from you?
  There is no official list, but the answer is in the Windows install itself: every inbox driver is an .inf file that names the
  exact PCI or USB ids it supports. This reads them from C:\Windows\INF (files named oem*.inf are drivers added later by a
  maker or Windows Update, so they do NOT count as inbox) and answers from that.

      .\Find-InboxNic.ps1 -Id VEN_10EC&DEV_8125            one or more chip ids (the PCI\ or USB\ prefix and the rest are optional)
      .\Find-InboxNic.ps1 -Id 'PCI\VEN_8086&DEV_125C&SUBSYS_...'
      .\Find-InboxNic.ps1 -Name 'I226'                     search the chip names in the inbox drivers
      .\Find-InboxNic.ps1 -Csv Tools\inbox-net-ids.csv     write the whole inbox list (id, driver file, name)
      .\Find-InboxNic.ps1 -InfDir X:\mount\Windows\INF -Id ...   check a mounted install.wim instead of this PC

  The answer is for the Windows that is reading: use a Windows 11 25H2 PC like the target (the LTSC image differs very little in
  network drivers), or mount the install.wim of the real ISO read-only with dism and pass its Windows\INF folder.
  "Not inbox" means: no driver ships in the box. Windows Update could still offer one when online, but the deploy blocks driver
  updates on purpose (Hardening), so plan to bring that driver yourself (see docs\drivers.md).
  Where to find a chip's id: the deploy names it when the network test fails; on a working PC it is in Device Manager >
  the adapter > Properties > Details > Hardware Ids; a board maker's page names the chip (then use -Name).
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [string[]]$Id = @(),
    [string]$Name = '',
    [string]$Csv = '',
    [string]$InfDir = ''
)
$ErrorActionPreference = 'Stop'
$Id = @($Id | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ })   # "powershell -File" delivers a comma list as ONE string
if (-not $InfDir) { $InfDir = Join-Path $env:SystemRoot 'INF' }
if (-not (Test-Path $InfDir)) { Write-Host "No INF folder at $InfDir" -ForegroundColor Red; exit 1 }

function Get-InboxNetRows {
    param([string]$Dir)
    $rx = [regex]'(?i)(PCI\\VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4}|USB\\VID_[0-9A-F]{4}&PID_[0-9A-F]{4})'
    $rows = New-Object System.Collections.ArrayList
    foreach ($f in @(Get-ChildItem -Path $Dir -Filter '*.inf' -File | Where-Object { $_.Name -notlike 'oem*.inf' })) {
        try { $t = [IO.File]::ReadAllText($f.FullName) } catch { continue }
        if ($t -notmatch '(?im)^\s*Class\s*=\s*Net\b') { continue }
        $strings = @{}
        foreach ($m in [regex]::Matches($t, '(?m)^\s*([A-Za-z0-9_.\-]+)\s*=\s*"([^"\r\n]*)"')) { $strings[$m.Groups[1].Value.ToLower()] = $m.Groups[2].Value }
        # model lines:  %DescToken% = InstallSection, PCI\VEN_xxxx&DEV_yyyy [, more ids]   (or a quoted description)
        foreach ($m in [regex]::Matches($t, '(?im)^\s*(?:%([^%\r\n]+)%|"([^"\r\n]+)")\s*=\s*[^,\r\n;]+,\s*([^\r\n;]*)')) {
            $desc = $(if ($m.Groups[1].Success) { [string]$strings[$m.Groups[1].Value.ToLower()] } else { $m.Groups[2].Value })
            foreach ($h in $rx.Matches($m.Groups[3].Value)) { [void]$rows.Add([pscustomobject]@{ Id = $h.Value.ToUpper(); Inf = $f.Name; Name = $desc }) }
        }
    }
    return @($rows | Sort-Object Id, Inf -Unique)
}

$rows = Get-InboxNetRows $InfDir
$infs = @($rows | Select-Object -ExpandProperty Inf -Unique).Count
Write-Host ("{0}: {1} inbox network driver file(s), {2} chip ids" -f $InfDir, $infs, @($rows | Select-Object -ExpandProperty Id -Unique).Count)

if ($Csv) { $rows | Export-Csv -Path $Csv -NoTypeInformation -Encoding UTF8; Write-Host "Wrote $Csv" }

foreach ($q in $Id) {
    if ($q -notmatch '(?i)(VEN_([0-9A-F]{4})&DEV_([0-9A-F]{4}))|(VID_([0-9A-F]{4})&PID_([0-9A-F]{4}))') { Write-Host ("{0}: not an id (expected VEN_xxxx&DEV_xxxx or VID_xxxx&PID_xxxx)" -f $q) -ForegroundColor Yellow; continue }
    $short = $Matches[0].ToUpper()
    $hit = @($rows | Where-Object { $_.Id.EndsWith($short) })
    if ($hit.Count) { Write-Host ("{0,-22} INBOX  {1} ({2})" -f $short, (($hit | ForEach-Object { $_.Name } | Where-Object { $_ } | Select-Object -Unique -First 1) -join ''), (($hit | ForEach-Object { $_.Inf } | Select-Object -Unique) -join ', ')) -ForegroundColor Green }
    else { Write-Host ("{0,-22} NOT INBOX  no driver for this chip ships with this Windows: bring one (docs\drivers.md)" -f $short) -ForegroundColor Red }
}

if ($Name) {
    $found = @($rows | Where-Object { $_.Name -match [regex]::Escape($Name) } | Sort-Object Name, Id)
    if (-not $found.Count) { Write-Host ("No inbox driver mentions '{0}'. That chip, if it is a network chip, needs a driver from you." -f $Name) -ForegroundColor Red }
    else { $found | Select-Object -First 40 | ForEach-Object { Write-Host ("{0,-22} {1}  ({2})" -f $_.Id, $_.Name, $_.Inf) }; if ($found.Count -gt 40) { Write-Host ("... and {0} more; narrow the name or use -Csv" -f ($found.Count - 40)) } }
}
if (-not $Id.Count -and -not $Name -and -not $Csv) { Write-Host 'Give -Id, -Name or -Csv (see the top of this file).' }
