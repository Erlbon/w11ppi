<#
  W11PPI run script "__NAME__", exported __DATE__ from the wizard's last page.
  Double-click Run-__NAME__.cmd (or run this file) on the new machine. It asks for administrator rights, shows what it
  will do (the list below), counts down 30 seconds (Enter starts now, any other key cancels) and then sets the machine up
  with exactly these choices and no more questions.
  The settings are inside this file ($ConfigJson); the list in $Summary is what the wizard's last page showed.
  __PWNOTE__
  -NoCountdown   start at once      -DryRun   only log what would be done      -DeployDir / -WorkDir   other folders
  Keep this file ASCII only.
#>
[CmdletBinding()]
param([switch]$NoCountdown, [switch]$DryRun, [string]$DeployDir = '', [string]$WorkDir = '')
$ErrorActionPreference = 'Stop'

# PLAIN TEXT, the same for every account this script creates (empty = the script asks once, for all accounts).
# Change it after the install; the wallpaper panel reminds you. It is blanked in the copy on the machine when the install is done.
$InitialPassword = '__PASSWORD__'

$Summary = @'
__SUMMARY__
'@

$ConfigJson = @'
__CONFIG__
'@

# ------------------------------------------------------------ administrator rights
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $DryRun -and -not $isAdmin) {
    Write-Host 'Asking for administrator rights...'
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath))
    if ($NoCountdown) { $a += '-NoCountdown' }
    if ($DeployDir) { $a += @('-DeployDir', ('"{0}"' -f $DeployDir)) }
    if ($WorkDir) { $a += @('-WorkDir', ('"{0}"' -f $WorkDir)) }
    try { Start-Process -FilePath 'powershell.exe' -ArgumentList $a -Verb RunAs; exit 0 }
    catch { Write-Host 'Could not get administrator rights. Open PowerShell with "Run as administrator" and run this file again.' -ForegroundColor Red; exit 1 }
}

# ------------------------------------------------------------ where the Deploy folder is
$candidates = @($DeployDir, 'C:\Deploy', (Join-Path $PSScriptRoot '..'), $PSScriptRoot) + @(Get-PSDrive -PSProvider FileSystem | ForEach-Object { Join-Path $_.Root 'Deploy' })
$Deploy = $candidates | Where-Object { $_ -and (Test-Path (Join-Path $_ 'Start-Deploy.ps1')) } | Select-Object -First 1
if (-not $Deploy) { Write-Host 'Cannot find the Deploy folder (C:\Deploy, next to this file, or on a stick).' -ForegroundColor Red; exit 1 }
$Deploy = (Resolve-Path $Deploy).Path
if (-not $WorkDir) { $WorkDir = Join-Path $Deploy 'work' }
. (Join-Path $Deploy 'Common.ps1')   # ConvertTo-AsciiJson, Import-Catalog
$config = $ConfigJson | ConvertFrom-Json

# ------------------------------------------------------------ an App Transfer hand-off on the stick
# Exactly one unused list: its ticked programs are added to these choices, as the wizard would add them. Two or more: none is used
# (the wizard asks which one). Used lists are only used through the wizard's "Open a hand-off...".
$atLine = ''
$atLib = Join-Path $Deploy 'AppTransfer-Lib.ps1'
if (Test-Path $atLib) {
    . $atLib
    try {
        $atSel = Select-AppTransferHandoff @(Find-AppTransferHandoffs)
        if ($atSel.Mode -eq 'apply') {
            $atCat = [pscustomobject]@{}
            Import-Catalog $atCat $Deploy
            $atN = Add-AppTransferToConfig $config $atSel.Handoff $atCat
            $atLine = "$atN programs from $($atSel.Handoff.FromPc) are ticked as well (App Transfer list $($atSel.Handoff.FolderName) on the stick)."
            $udLine = Get-AppTransferUserDataLine (Get-Opt $config 'user_data' $null) (Get-AppTransferDataList $atSel.Handoff.Folder)
            if ($udLine) { $atLine += "`r`n$udLine" }
        } elseif ($atSel.Mode -eq 'ask') { $atLine = "$($atSel.Choices.Count) App Transfer lists on the stick: none is used. Cancel and choose one in the wizard to add its programs and files." }
        foreach ($p in $atSel.Problems) { $atLine += "`r`nApp Transfer list not used: $p" }
    } catch { $atLine = "The App Transfer list could not be read: $($_.Exception.Message)" }
}

# ------------------------------------------------------------ what it will do, and the countdown
Write-Host ''
Write-Host $Summary
if ($atLine) { Write-Host ''; Write-Host $atLine -ForegroundColor Cyan }
Write-Host ''
if (-not $NoCountdown -and -not $DryRun) {
    try {
        for ($s = 30; $s -gt 0; $s--) {
            Write-Host -NoNewline ("`rStarting in {0,2} s.  Enter = start now, any other key = cancel.   " -f $s)
            $t = Get-Date; $go = $false
            while (((Get-Date) - $t).TotalMilliseconds -lt 1000) {
                if ([Console]::KeyAvailable) {
                    $k = [Console]::ReadKey($true)
                    if ($k.Key -eq 'Enter') { $go = $true; break } else { Write-Host "`nCancelled, nothing was changed."; exit 3 }   # 3 = cancelled: the wizard (which starts the default script) then opens normally
                }
                Start-Sleep -Milliseconds 100
            }
            if ($go) { break }
        }
        Write-Host ''
    } catch [System.InvalidOperationException] { }   # no console to read keys from (started unattended): carry on
}

# ------------------------------------------------------------ passwords, config, go
if ((Get-Command Copy-HandoffInstallers -ErrorAction SilentlyContinue) -and (Get-Opt $config 'app_transfer' $null)) {
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    $atFolder = Split-Path ([string]$config.app_transfer.handoff)
    [void](Copy-HandoffInstallers @(Get-Opt $config.software 'app_transfer' @()) $atFolder $WorkDir)   # the stick may be gone by the software stage
}
if ($InitialPassword) {
    if (-not $config.settings.PSObject.Properties['initial_password_in_use']) { Add-Member -InputObject $config.settings -NotePropertyName initial_password_in_use -NotePropertyValue $true }
    else { $config.settings.initial_password_in_use = $true }
}
$pw = $(if ($InitialPassword) { ConvertTo-SecureString $InitialPassword -AsPlainText -Force } else { Read-Host -AsSecureString 'Password for all the accounts' })
$passwords = @{}
foreach ($u in @($config.users)) { $passwords[[string]$u.name] = $pw }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$chosen = Join-Path $WorkDir 'config.chosen.json'
Set-Content -Path $chosen -Value (ConvertTo-AsciiJson $config 10) -Encoding ASCII   # an ASCII file; letters outside ASCII as unicode escapes, read back unchanged
Write-Host "Settings written to $chosen (no passwords in it)."
& (Join-Path $Deploy 'Start-Deploy.ps1') -ConfigPath $chosen -WorkDir $WorkDir -Passwords $passwords -DryRun:$DryRun
exit $LASTEXITCODE
