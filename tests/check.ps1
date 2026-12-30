<#
  check.ps1 - safe checks, changes nothing on this machine.
  1. every .ps1 parses   2. autounattend.xml and config.json are valid
  3. dry run of the engine, with its work folder under a temporary folder of its own (removed at the end)
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$fail = 0
# An unexpected error in one check must not end the whole run with a stack trace: it counts as a problem, says where, and the run goes on.
trap { $script:fail++; Write-Host ("UNEXPECTED ERROR at line {0}: {1}" -f $_.InvocationInfo.ScriptLineNumber, $_.Exception.Message) -ForegroundColor Red; continue }
$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ('w11ppi-check-' + [guid]::NewGuid().ToString('N'))   # fixtures of the newer checks; removed at the end
New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null
# App Transfer hand-offs are looked for on every drive: no check may read this PC's own drives (a real stick could be plugged in),
# so the drive list is a folder of the check's own that holds nothing. The App Transfer checks at the end point it at their fixture.
$env:W11PPI_HANDOFF_ROOTS = Join-Path $tmpRoot 'no-sticks'

foreach ($f in Get-ChildItem $root -Recurse -Filter *.ps1) {
    $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errs)
    if ($errs) { $fail++; $errs | ForEach-Object { Write-Host "SYNTAX $($f.Name): $_" } }
    else { Write-Host "ok syntax   $($f.Name)" }
}

try { [xml](Get-Content (Join-Path $root 'autounattend.xml') -Raw) | Out-Null; Write-Host 'ok xml      autounattend.xml' }
catch { $fail++; Write-Host "XML autounattend.xml: $_" }

try {
    $cfg = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
    Write-Host ('ok json     config.json ({0} users)' -f @($cfg.users).Count)
    $xml = [xml](Get-Content (Join-Path $root 'autounattend.xml') -Raw)
    $names = $xml.SelectNodes('//*[local-name()="LocalAccount"]/*[local-name()="Name"]') | ForEach-Object { $_.InnerText }
    if ($names -notcontains $cfg.temp_account) { $fail++; Write-Host "temp_account '$($cfg.temp_account)' does not match autounattend.xml ($names)" }
    else { Write-Host 'ok match    temp_account' }
} catch { $fail++; Write-Host "JSON config.json: $_" }

$wizIcon = Join-Path $root 'Deploy\Assets\w11ppi-wizard.ico'   # the wizard's window icon is a copy of the 1/2 logo (Deploy must carry its own files); the two must not drift apart
if ((Test-Path $wizIcon) -and ((Get-FileHash $wizIcon).Hash -eq (Get-FileHash (Join-Path $root 'assets\w11ppi-1of2.ico')).Hash) -and ((Get-Content (Join-Path $root 'Deploy\Start-Wizard.ps1') -Raw) -match 'Assets\\w11ppi-wizard\.ico')) { Write-Host 'ok icon     the wizard window uses Deploy\Assets\w11ppi-wizard.ico, identical to assets\w11ppi-1of2.ico' }
else { $fail++; Write-Host 'ICON Deploy\Assets\w11ppi-wizard.ico is missing, differs from assets\w11ppi-1of2.ico or Start-Wizard.ps1 does not use it' }

$work = (Join-Path $tmpRoot 'w11ppi-test')
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
$allTiersCfg = Join-Path $tmpRoot 'all-tiers.json'   # the heavy tier (the C++ Build Tools) is off by default: this check wants every package
$allTiersObj = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
$allTiersObj.software_tiers = @('core', 'optional', 'heavy')
$allTiersObj | ConvertTo-Json -Depth 10 | Set-Content -Path $allTiersCfg -Encoding ASCII
& (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $allTiersCfg -WorkDir $work
if ($LASTEXITCODE -ne $null -and $LASTEXITCODE -ne 0) { $fail++ }
$log = Get-Content (Get-ChildItem $work -Filter 'deploy-*.log' | Select-Object -First 1).FullName
$installLines = @($log | Where-Object { $_ -match 'would install' })
$posA = -1; $posB = -1
for ($i = 0; $i -lt $installLines.Count; $i++) {
    if ($installLines[$i] -match 'choco:visualstudio2026buildtools') { $posA = $i }
    if ($installLines[$i] -match 'choco:visualstudio2026-workload-vctools') { $posB = $i }
}
if ($posA -lt 0 -or $posB -lt 0 -or $posA -gt $posB) { $fail++; Write-Host 'engine: the C++ workload must be installed after the Build Tools it depends on' } else { Write-Host 'ok engine   dependencies install first' }
foreach ($want in 'stage accounts', 'stage settings', 'stage desktop', 'stage software', 'stage user_data', 'user data: no files from an old PC', 'stage drivers_before', 'stage hardening', 'stage drivers_after', 'stage finalize', 'finished without problems') {
    if (-not ($log -match [regex]::Escape($want))) { $fail++; Write-Host "dry run log lacks: $want" }
}
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue

# engine started the way Windows starts it (-File, no config argument): the default paths must resolve
$ework = (Join-Path $tmpRoot 'w11ppi-engine-file-test')
Remove-Item $ework -Recurse -Force -ErrorAction SilentlyContinue
$eout = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -WorkDir $ework 2>&1
if ($LASTEXITCODE -ne 0 -or -not ($eout -match 'finished without problems')) { $fail++; Write-Host 'engine via -File failed:'; $eout | Select-Object -First 8 | ForEach-Object { Write-Host "  $_" } }
else { Write-Host 'ok engine   started via -File with default config path' }
Remove-Item $ework -Recurse -Force -ErrorAction SilentlyContinue

# wizard: build the window without showing it, drive the four pages, dry-run deploy
$wwork = (Join-Path $tmpRoot 'w11ppi-wizard-test')
Remove-Item $wwork -Recurse -Force -ErrorAction SilentlyContinue
# the wizard's starting values come from a fixture (two users, a zone), not from whatever config.json holds
$wfixCfg = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
$wfixCfg.users = @([pscustomobject]@{ name = 'alice'; admin = $true; password = 'prompt'; service_account = $false }, [pscustomobject]@{ name = 'bob'; admin = $true; password = 'prompt'; service_account = $true })
$wfixCfg.timezone = 'Pacific Standard Time'
$wfixCfg.settings.PSObject.Properties.Remove('allow_deploy_reboots')   # a config without the key: the wizard's own default decides
$wfixCfg.settings.PSObject.Properties.Remove('patch_window')            # same for the patch window
$nonAsciiName = 'D' + [char]0xE6 + 'sk-' + [char]0xE9   # a computer name with letters outside ASCII, written as UTF-8 like an editor would save it
$wfixCfg.computer_name = $nonAsciiName
$wfixCfg.desktop.rotator.enabled = $true   # the shipped default is off (checked below); the fixture ticks it to see the choice carried through
$wfix = Join-Path $tmpRoot 'wizard-fixture-config.json'
[IO.File]::WriteAllText($wfix, ($wfixCfg | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Deploy\Start-Wizard.ps1') -SelfTest -ConfigPath $wfix -WorkDir $wwork 2>&1
if ($LASTEXITCODE -ne 0 -or -not ($out -match 'SELFTEST OK')) { $fail++; Write-Host 'wizard self-test failed:'; $out | Select-Object -Last 15 | ForEach-Object { Write-Host "  $_" } }
else { Write-Host 'ok wizard   self-test' }
$chosenPath = Join-Path $wwork 'config.chosen.json'
if (Test-Path $chosenPath) {
    $chosen = Get-Content $chosenPath -Raw | ConvertFrom-Json
    $devIds = @($chosen.software.development | ForEach-Object { $_.id })
    $orig = Get-Content $wfix -Raw -Encoding UTF8 | ConvertFrom-Json
    . (Join-Path $root 'Deploy\Common.ps1')
    Import-Catalog $orig (Join-Path $root 'Deploy')
    $startsTicked = @($orig.software.development | Where-Object { Test-PackageDefaultOn $_ $orig }).Count
    if ($devIds.Count -ne $startsTicked - 1) { $fail++; Write-Host "wizard: unchecking one package did not remove exactly one ($($devIds.Count) left)" }
    else { Write-Host 'ok wizard   unchecked package removed' }
    $names = (@($chosen.users | ForEach-Object { $_.name }) -join ',')
    if ($names -ne 'alice,extra-user') { $fail++; Write-Host "wizard: expected users 'alice,extra-user' (second default unticked, one added), got '$names'" }
    else { Write-Host 'ok wizard   deselect + add user' }
    $nana = @($chosen.software.system_tools | Where-Object { $_.name -eq 'NanaZip' }) | Select-Object -First 1
    if (-not $nana -or $nana.manager -ne 'choco' -or $nana.id -ne 'nanazip') { $fail++; Write-Host 'wizard: the install-method dropdown did not switch NanaZip from pinget to choco' }
    else { Write-Host 'ok wizard   install method per package' }
    if (-not $chosen.desktop -or $chosen.desktop.dark_mode -ne $true) { $fail++; Write-Host 'wizard: desktop options missing from the chosen config' }
    else { Write-Host 'ok wizard   desktop options' }
    $rotc = $chosen.desktop.rotator
    if (-not $rotc -or $rotc.enabled -ne $true -or $rotc.sources.folder -ne $true -or $rotc.interval_hours -ne 6 -or -not ($out -match 'wallpaper rotator')) { $fail++; Write-Host 'wizard/engine: wallpaper rotator options not carried through' }
    else { Write-Host 'ok wizard   wallpaper rotator options' }
    # the rotator downloads pictures from third-party sites on every machine, so it is opt-in: off in the shipped config, on only where a machine preset asks for it
    $shipRot = (Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json).desktop.rotator
    $ownerRot = (Get-Content (Join-Path $root 'Deploy\Profiles\Machines\example.json') -Raw | ConvertFrom-Json).config.desktop.rotator
    if ($shipRot.enabled -ne $false -or -not $ownerRot -or $ownerRot.enabled -ne $true) { $fail++; Write-Host "rotator: config.json must ship it off (got '$($shipRot.enabled)') and the example preset must turn it on (got '$($ownerRot.enabled)')" }
    else { Write-Host 'ok wizard   wallpaper rotator is off by default, on in the example preset' }
    if ($chosen.settings.allow_deploy_reboots -ne $true) { $fail++; Write-Host 'wizard: untouched, the deploy must be allowed its restarts (the same default as the engine), otherwise it never finishes cleanly' } else { Write-Host 'ok wizard   restarts allowed by default, the same as the engine' }
    if ($chosen.computer_name -ne $nonAsciiName) { $fail++; Write-Host "wizard: a computer name with non-ASCII letters did not survive the chosen config (got '$($chosen.computer_name)')" } else { Write-Host 'ok wizard   non-ASCII computer name survives into the chosen config' }
    if ($chosen.timezone -ne $orig.timezone) { $fail++; Write-Host "wizard: time zone dropdown changed '$($orig.timezone)' to '$($chosen.timezone)' without being touched" }
    else { Write-Host 'ok wizard   time zone dropdown keeps the configured zone' }
    if ("$($chosen.drivers.snappy_driver_installer.exe)" -notlike '*SDI_R9999.exe') { $fail++; Write-Host 'wizard: the browsed SDI program was not saved in the chosen config' }
    else { Write-Host 'ok wizard   browse for SDI' }
    if ($chosen.drivers.snappy_driver_installer.run_when -ne 'auto') { $fail++; Write-Host 'wizard: the driver installer should decide by the network test (run_when auto) by default' }
    else { Write-Host 'ok wizard   driver installer: automatic (network test decides)' }
    if ($null -eq $chosen.drivers.w11di -or $chosen.drivers.w11di.enabled -ne $false -or $chosen.drivers.w11di.mode -ne 'Default' -or -not ($out -match 'W11DI is off in config')) { $fail++; Write-Host 'wizard/engine: W11DI must reach the chosen config as off, mode Default, and the dry run must say it is off' }
    else { Write-Host 'ok wizard   W11DI off by default (mode Default), and the engine says so' }
    $ffChosen = @($chosen.software.PSObject.Properties | ForEach-Object { $_.Value } | ForEach-Object { $_ } | Where-Object { $_.key -eq 'firefox' })
    if ($ffChosen.Count -ne 1 -or $ffChosen[0].manager -ne 'pinget' -or $ffChosen[0].id -ne 'Mozilla.Firefox' -or $ffChosen[0].sources.choco -ne 'firefox') { $fail++; Write-Host 'wizard: Firefox should go to pinget Mozilla.Firefox and keep its Chocolatey id (sources) for the backup' } else { Write-Host 'ok wizard   chosen packages go to pinget and keep their Chocolatey ids for the backup' }
    if ($chosen.settings.choco_backup -ne $true -or -not ($out -match 'Chocolatey as backup on')) { $fail++; Write-Host 'wizard/engine: the Chocolatey backup did not reach the chosen config and the dry run' } else { Write-Host 'ok wizard   Chocolatey backup on by default' }
    if (-not ($out -match 'would install \[development\] pinget:Python\.Python\.3\.\d+(\s|$)') -or ($out -match 'pinget:Python\.Python[^\r\n]* else choco')) { $fail++; Write-Host 'engine: Python must come from pinget with no Chocolatey backup (dry run)' } else { Write-Host 'ok engine   Python through pinget only, never Chocolatey' }
    if (-not ($out -match 'test the network; if it fails run Snappy Driver Installer first')) { $fail++; Write-Host 'engine: no network-test step for the driver installer in the dry run' } else { Write-Host 'ok engine   network test decides when the drivers run' }
    . (Join-Path $root 'Deploy\Hardening-Lib.ps1')
    $hItemsAll = @(Get-HardeningItems (Join-Path $root 'Deploy'))
    $hOnByDefault = @($hItemsAll | Where-Object { (Test-HardeningDefaultOn $_) -and -not $_.check_only }).Count
    if (@($hItemsAll | Where-Object { -not (Test-HardeningDefaultOn $_) }).Count -lt 1) { $fail++; Write-Host 'hardening: no item is off by default (the Windows Update one should be)' }
    if (@($chosen.hardening.items) -contains 'wu-install-on-request' -or $out -match 'never installed on their own') { $fail++; Write-Host 'hardening: the "updates never install" item must not be applied unless ticked on purpose' } else { Write-Host 'ok hardening updates-never-install is off by default' }
    if (@($chosen.hardening.items).Count -ne $hOnByDefault - 1 -or $chosen.hardening.adapter -ne 'auto' -or -not ($out -match 'DRYRUN would harden')) { $fail++; Write-Host 'wizard/engine: the hardening choice did not reach the chosen config and the dry run' } else { Write-Host 'ok wizard   hardening choice (one off, adapter auto)' }
    if ($chosen.settings.rdp.access_guard -ne 'report' -or -not ($out -match 'would install the access guard in report-only mode')) { $fail++; Write-Host 'wizard/engine: the access guard did not reach the chosen config and the dry run as report-only' } else { Write-Host 'ok wizard   access guard report-only by default' }
    # Start menu folders: the default three reach the chosen config (in page order) and the dry run writes them as VisiblePlaces
    $sfWant = '86087352AA5143429F7B2776584659D4' + 'BC248A140CD68942A0806ED9BBA24882' + '448175FE0D08AE428BDA34ED97B66394'
    if ((@($chosen.desktop.start_folders) -join ',') -ne 'settings,file_explorer,network' -or -not ($out -match ('VisiblePlaces = ' + $sfWant))) { $fail++; Write-Host "wizard: Start menu folders did not reach the chosen config and the dry run: $(@($chosen.desktop.start_folders) -join ',')" } else { Write-Host 'ok wizard   Start menu folders (Settings, File Explorer, Network) reach the config and the dry run' }
    # taskbar: small buttons, never combine (main and other screens), other screens show only their own windows
    $tbVals = @('IconSizePreference = 0', 'TaskbarGlomLevel = 2', 'MMTaskbarGlomLevel = 2', 'MMTaskbarMode = 2')
    $tbMissing = @($tbVals | Where-Object { -not ($out -match [regex]::Escape($_)) })
    if (-not ($chosen.desktop.taskbar_small_buttons -and $chosen.desktop.taskbar_never_combine -and $chosen.desktop.taskbar_apps_where_open) -or $tbMissing.Count) { $fail++; Write-Host "wizard: taskbar settings did not reach the config and the dry run (missing: $($tbMissing -join ', '))" } else { Write-Host 'ok wizard   taskbar: small buttons, never combine, other screens only their own windows reach the config and the dry run' }
    if ($chosen.settings.rdp.enabled -ne $true -or $chosen.settings.min_password_length -ne 1 -or $chosen.settings.disable_account_lockout -ne $false -or $chosen.settings.password_never_expires -ne $false) { $fail++; Write-Host 'wizard: the defaults (lockout on, passwords expire, minimum 1 = not empty) did not reach the chosen config' } else { Write-Host 'ok wizard   safe password and lockout defaults reach the chosen config' }
    $pwc = $chosen.settings.patch_window
    if (-not $pwc -or $pwc.enabled -ne $true -or $pwc.week -ne 'third' -or $pwc.day -ne 'SUN' -or $pwc.time -ne '03:00') { $fail++; Write-Host 'wizard: the patch window choice did not reach the chosen config' } else { Write-Host 'ok wizard   patch window (third Sunday 03:00 by default)' }
    $af = @($chosen.settings.rdp.allowed_from)
    if (($af -join ',') -ne 'LocalSubnet,100.64.0.0/10') { $fail++; Write-Host "wizard: RDP allowed_from expected 'LocalSubnet,100.64.0.0/10', got '$($af -join ',')'" }
    else { Write-Host 'ok wizard   RDP allowed-from tick boxes' }
    $erl = @($chosen.users) | Where-Object { $_.name -eq 'alice' } | Select-Object -First 1
    if (-not $erl -or -not $erl.picture) { $fail++; Write-Host 'wizard: the account picture is missing from the chosen config' }
    elseif (-not ($out -match 'account picture for alice')) { $fail++; Write-Host 'engine: no account picture step in the dry run' }
    else { Write-Host 'ok wizard   account picture' }
    $leak = Get-ChildItem $wwork -Recurse -File | Select-String -Pattern 'selftest-pw-1' -SimpleMatch
    if ($leak) { $fail++; Write-Host 'wizard: password found on disk!' } else { Write-Host 'ok wizard   no password on disk' }
} else { $fail++; Write-Host 'wizard: config.chosen.json was not written' }
Remove-Item $wwork -Recurse -Force -ErrorAction SilentlyContinue

# rotator: folder source end to end (no network, wallpaper not applied)
Add-Type -AssemblyName System.Drawing
$rdir = (Join-Path $tmpRoot 'w11ppi-rotator-test')
Remove-Item $rdir -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $rdir 'pics\sub') | Out-Null
foreach ($n in 'pics\a.jpg', 'pics\sub\b.jpg') {
    $bm = New-Object System.Drawing.Bitmap(64, 64)
    $bm.Save((Join-Path $rdir $n), [System.Drawing.Imaging.ImageFormat]::Jpeg)
    $bm.Dispose()
}
([pscustomobject]@{ sources = @('folder'); folder = (Join-Path $rdir 'pics'); style = 'fill' } | ConvertTo-Json) | Set-Content (Join-Path $rdir 'rotator.json') -Encoding ASCII
$rout = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Rotate-Wallpaper.ps1') -ConfigPath (Join-Path $rdir 'rotator.json') -CacheDir (Join-Path $rdir 'cache') -NoApply 2>&1
$m = $rout | Where-Object { "$_" -match '^PICKED: (.+?) \|' } | Select-Object -First 1
if (-not $m -or -not (Test-Path ([regex]::Match("$m", '^PICKED: (.+?) \|').Groups[1].Value))) { $fail++; Write-Host 'rotator: folder source did not pick a picture'; $rout | Select-Object -First 6 | ForEach-Object { Write-Host "  $_" } }
else { Write-Host 'ok rotator  folder source picks a picture' }
Remove-Item $rdir -Recurse -Force -ErrorAction SilentlyContinue

# info overlay: render the panel to a file (no wallpaper change) and check it is a real, screen-sized picture
$odir = (Join-Path $tmpRoot 'w11ppi-overlay-test')
Remove-Item $odir -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $odir | Out-Null
$oout = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Show-Info.ps1') -Out (Join-Path $odir 'panel.png') -CacheDir (Join-Path $odir 'cache') -ConfigPath (Join-Path $odir 'none.json') 2>&1
$png = Join-Path $odir 'panel.png'
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $png) -or (Get-Item $png).Length -lt 5000) { $fail++; Write-Host 'info overlay: the panel was not drawn'; $oout | Select-Object -First 6 | ForEach-Object { Write-Host "  $_" } }
else { Write-Host ('ok overlay  panel drawn ({0})' -f (($oout | Select-Object -Last 1) -join ' ')) }
Remove-Item $odir -Recurse -Force -ErrorAction SilentlyContinue

# Roda's info stamp: the panel steps aside only while the file names a running Roda process
. (Join-Path $root 'Deploy\InfoPanel-Lib.ps1')
$rsd = Join-Path $tmpRoot 'w11ppi-roda-stamp'
New-Item -ItemType Directory -Force -Path $rsd | Out-Null
$rsf = Join-Path $rsd 'info-stamp.json'
$me = Get-Process -Id $PID
$rsBad = @()
if (Test-RodaStampOn -Path $rsf) { $rsBad += 'no file counted as on' }
Set-Content -Path $rsf -Value 'not json' -Encoding ASCII
if (Test-RodaStampOn -Path $rsf) { $rsBad += 'a broken file counted as on' }
(@{ pid = $PID; process = $me.ProcessName } | ConvertTo-Json) | Set-Content -Path $rsf -Encoding ASCII
if (Test-RodaStampOn -Path $rsf) { $rsBad += 'a process not named Roda counted as on' }
if (-not (Test-RodaStampOn -Path $rsf -ProcessPattern $me.ProcessName)) { $rsBad += 'a running process named in the file did not count' }
(@{ pid = 999999; process = 'Roda' } | ConvertTo-Json) | Set-Content -Path $rsf -Encoding ASCII
if (Test-RodaStampOn -Path $rsf) { $rsBad += 'a process that is gone counted as on' }
$siText = Get-Content (Join-Path $root 'Deploy\Show-Info.ps1') -Raw
if ($siText -notmatch 'info-stamp\.json' -or $siText.IndexOf('Test-RodaStampOn') -gt $siText.IndexOf('# ---------------------------------------------------------------- the facts')) { $rsBad += 'Show-Info.ps1 does not step aside before drawing' }
Remove-Item $rsd -Recurse -Force -ErrorAction SilentlyContinue
if ($rsBad.Count) { $fail++; Write-Host ('roda stamp: ' + ($rsBad -join '; ')) } else { Write-Host 'ok overlay  steps aside only while Roda draws its stamp for this user' }

if (-not ($log -match 'would install the info overlay')) { $fail++; Write-Host 'engine: no info overlay step in the dry run' } else { Write-Host 'ok engine   info overlay step' }

# the standalone info panel installer: install into a temporary folder (no task, no wallpaper change), reinstall keeps a user's
# own settings, remove takes the files away (Wallpaper-Lib.ps1 stays for an installed rotator)
$ipd = Join-Path $tmpRoot 'infopanel'
$ipTool = Join-Path $root 'Tools\Install-InfoPanel.ps1'
$ipRun = { param($extra) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ipTool -Dest $ipd -NoTask -NoDraw @extra 2>&1 | Out-String }
$ipOut1 = & $ipRun @()
$ipFiles = @('Show-Info.ps1', 'Wallpaper-Lib.ps1', 'InfoPanel-Lib.ps1', 'overlay.json' | Where-Object { -not (Test-Path (Join-Path $ipd $_)) })
$ipJ = $(try { Get-Content (Join-Path $ipd 'overlay.json') -Raw | ConvertFrom-Json } catch { $null })
$ipDefaults = $ipJ -and $ipJ.enabled -and $ipJ.corner -eq 'bottomright' -and $ipJ.size -eq 12 -and $ipJ.refresh_minutes -eq 10
$ipJ | Add-Member -NotePropertyName mine -NotePropertyValue 'kept' -Force; $ipJ | ConvertTo-Json | Set-Content (Join-Path $ipd 'overlay.json') -Encoding ASCII
$ipOut2 = & $ipRun @('-Corner', 'topleft', '-RefreshMinutes', '5')
$ipJ2 = $(try { Get-Content (Join-Path $ipd 'overlay.json') -Raw | ConvertFrom-Json } catch { $null })
$ipReinstall = $ipJ2 -and $ipJ2.corner -eq 'topleft' -and $ipJ2.refresh_minutes -eq 5 -and $ipJ2.mine -eq 'kept' -and $ipJ2.size -eq 12
Set-Content (Join-Path $ipd 'Rotate-Wallpaper.ps1') -Value '# stand-in rotator' -Encoding ASCII
$ipOut3 = & $ipRun @('-Remove')
$ipGone = -not (@('Show-Info.ps1', 'InfoPanel-Lib.ps1', 'overlay.json') | Where-Object { Test-Path (Join-Path $ipd $_) }) -and (Test-Path (Join-Path $ipd 'Wallpaper-Lib.ps1'))
Remove-Item (Join-Path $ipd 'Rotate-Wallpaper.ps1') -Force
$ipOut4 = & $ipRun @('-Remove')
$ipAllGone = -not (Test-Path (Join-Path $ipd 'Wallpaper-Lib.ps1'))
if ($ipFiles.Count -or -not ($ipDefaults -and $ipReinstall -and $ipGone -and $ipAllGone)) {
    $fail++; Write-Host "info panel installer: missing=$($ipFiles -join ',') defaults=$ipDefaults reinstallKeepsOwnSettings=$ipReinstall removeKeepsRotatorLib=$ipGone removeAll=$ipAllGone"
    ($ipOut1 + $ipOut2 + $ipOut3 + $ipOut4) -split "`n" | Select-Object -First 8 | ForEach-Object { Write-Host "  $_" }
} else { Write-Host 'ok overlay  Install-InfoPanel.ps1 installs with the default settings, a reinstall keeps your own, -Remove cleans up' }
# the per-user task both installers register: every user, at sign-in, repeated every refresh_minutes, runs the given script
. (Join-Path $root 'Deploy\Wallpaper-Lib.ps1')
$ipTask = New-UserSignInTask -Script 'C:\x\Show-Info.ps1' -Every (New-TimeSpan -Minutes 7)
$ipTaskOk = ($ipTask.Principal.GroupId -match 'Users$') -and ($ipTask.Trigger.Repetition.Interval -eq 'PT7M') -and ($ipTask.Action.Arguments -match '-File "C:\\x\\Show-Info\.ps1"') -and ($ipTask.Principal.RunLevel -eq 'Limited')
$ipOnce = New-UserSignInTask -Script 'C:\x\r.ps1'
if (-not $ipTaskOk -or $ipOnce.Trigger.Repetition.Interval) { $fail++; Write-Host "per-user task: repeated task right=$ipTaskOk, sign-in-only task repeats=$($ipOnce.Trigger.Repetition.Interval)" } else { Write-Host 'ok overlay  per-user task: BUILTIN\Users, limited, at sign-in and on the timer' }
# one copy of the install code: the engine and the standalone tool both go through InfoPanel-Lib.ps1, and only Wallpaper-Lib.ps1
# registers the per-user tasks
$ipEngine = Get-Content (Join-Path $root 'Deploy\Engine\Desktop.ps1') -Raw
$ipToolSrc = Get-Content $ipTool -Raw
$ipShared = @(
    $(if ($ipEngine -notmatch 'Install-InfoPanelFiles' -or $ipEngine -notmatch 'Register-InfoPanelTask') { 'engine does not use InfoPanel-Lib' })
    $(if ($ipToolSrc -notmatch 'Install-InfoPanelFiles' -or $ipToolSrc -notmatch 'Register-InfoPanelTask' -or $ipToolSrc -notmatch 'Uninstall-InfoPanel') { 'tool does not use InfoPanel-Lib' })
    $(if ($ipEngine -match 'Register-ScheduledTask|New-ScheduledTaskPrincipal' -or $ipToolSrc -match 'Register-ScheduledTask|New-ScheduledTaskPrincipal|ConvertTo-Json' -or (Get-Content (Join-Path $root 'Tools\InfoPanel-Settings.ps1') -Raw) -match 'ConvertTo-Json|Register-ScheduledTask') { 'a second copy of the task or settings code' })
    $(if ((Get-Content (Join-Path $root 'Deploy\Start-Deploy.ps1') -Raw) -notmatch "'InfoPanel-Lib\.ps1'") { 'Start-Deploy.ps1 does not load InfoPanel-Lib.ps1' })
    $(if ((Get-Content (Join-Path $root 'Deploy\Show-Info.ps1') -Raw) -notmatch 'Read-InfoPanelSettings') { 'Show-Info.ps1 has its own defaults' })
) | Where-Object { $_ }
if ($ipShared.Count) { $fail++; Write-Host ('info panel shared code: ' + ($ipShared -join '; ')) } else { Write-Host 'ok overlay  engine, Install-InfoPanel.ps1 and Show-Info.ps1 share InfoPanel-Lib.ps1 (one copy of the install code and the defaults)' }

# the panel's look: settings reach the drawn picture, no settings draw it as before (classic), hidden rows go with their
# continuation lines, and every row Show-Info.ps1 draws is one the settings window can hide
. (Join-Path $root 'Deploy\InfoPanel-Lib.ps1')
Add-Type -AssemblyName System.Drawing
$lk = Join-Path $tmpRoot 'infopanel-look'
New-Item -ItemType Directory -Force -Path $lk | Out-Null
$wb = New-Object System.Drawing.Bitmap(640, 360); $wg = [System.Drawing.Graphics]::FromImage($wb); $wg.Clear([System.Drawing.Color]::White); $wg.Dispose(); $wb.Save((Join-Path $lk 'white.png'), [System.Drawing.Imaging.ImageFormat]::Png); $wb.Dispose()
$lkDraw = { param($name, $cfgJson)
    $cp = Join-Path $lk "$name.json"; if ($cfgJson) { Set-Content -Path $cp -Value $cfgJson -Encoding ASCII }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Show-Info.ps1') -Base (Join-Path $lk 'white.png') -Out (Join-Path $lk "$name.png") -CacheDir (Join-Path $lk "cache-$name") -ConfigPath $cp -RowsOut (Join-Path $lk "$name-rows.json") 2>&1 | Out-Null
    $b = New-Object System.Drawing.Bitmap (Join-Path $lk "$name.png")
    $m = [int](12 * 2.2 * $b.Height / 1080); $tb = [int](48 * $b.Height / 1080)
    $r = @{ TopLeft = $b.GetPixel($m + 8, $m + 3); TopLeftBar = $b.GetPixel($m + 1, $m + 12); BottomRight = $b.GetPixel($b.Width - $m - 3, $b.Height - $m - $tb - 3)
            Rows = @(Get-Content (Join-Path $lk "$name-rows.json") -Raw | ConvertFrom-Json | ForEach-Object { $_ }) }
    $b.Dispose(); $r }
$near = { param($c, $r, $g, $bl) [math]::Abs($c.R - $r) -le 3 -and [math]::Abs($c.G - $g) -le 3 -and [math]::Abs($c.B - $bl) -le 3 }
$lkDef = & $lkDraw 'default' ''
# today's look: background #0C1218 at alpha 186 over white (it was 185 before opacity became a percent: one step, not visible)
$lkDefOk = (& $near $lkDef.BottomRight 78 82 87) -and (& $near $lkDef.TopLeft 255 255 255)
$lkSet = & $lkDraw 'set' '{ "corner": "topleft", "background": "#FF0000", "opacity": 100, "accent": "#0000FF", "hide_rows": ["CPU", "Disks"] }'
$lkSetOk = (& $near $lkSet.TopLeft 255 0 0) -and (& $near $lkSet.TopLeftBar 0 0 255) -and (& $near $lkSet.BottomRight 255 255 255)
$lkHideOk = -not ($lkSet.Rows | Where-Object { $_.Label -in 'CPU', 'Disks' }) -and ($lkSet.Rows.Count -lt $lkDef.Rows.Count) -and ($lkSet.Rows[-1].Label -eq 'Updated')
$lkCont = @(Select-VisibleRows @([pscustomobject]@{ Label = 'Network' }, [pscustomobject]@{ Label = '' }, [pscustomobject]@{ Label = 'Disks' }, [pscustomobject]@{ Label = '' }, [pscustomobject]@{ Label = 'Updated' }) @('Disks') | ForEach-Object { $_.Label })
$lkContOk = ($lkCont -join '|') -eq 'Network||Updated'
$lkBadColor = & $lkDraw 'badcolor' '{ "theme": "nosuch", "background": "red", "opacity": 100 }'   # unknown theme = classic, a bad colour = the classic colour
$lkBadOk = & $near $lkBadColor.BottomRight 12 18 24
$lkNames = Get-InfoPanelRowNames
$lkDrawn = @([regex]::Matches((Get-Content (Join-Path $root 'Deploy\Show-Info.ps1') -Raw), "Add-Row (?:\`$\(if \([^)]*\) \{ )?'([^']+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
$lkMissing = @($lkDrawn | Where-Object { $lkNames -notcontains $_ })
if (-not ($lkDefOk -and $lkSetOk -and $lkHideOk -and $lkContOk -and $lkBadOk) -or $lkMissing.Count -or $lkDrawn.Count -lt 15) {
    $fail++; Write-Host "info panel look: defaultsAsBefore=$lkDefOk ($($lkDef.BottomRight)) settingsReachPanel=$lkSetOk ($($lkSet.TopLeft), $($lkSet.TopLeftBar)) rowsHidden=$lkHideOk continuationGoes=$lkContOk badValuesFallBack=$lkBadOk rowsNotInList=$($lkMissing -join ',') rowsFound=$($lkDrawn.Count)"
} else { Write-Host 'ok overlay  look: no settings = classic as before; corner, colours, opacity and hidden rows reach the panel; bad values fall back' }
# the settings window: drives itself without showing (theme fills the fields, only changes are saved, a bad colour is refused),
# renders, and the package holds everything the tool and window need (it installs from the package copy)
Set-Content -Path (Join-Path $lk 'win.json') -Value '{ "mine": "kept" }' -Encoding ASCII
$lkWin = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Tools\InfoPanel-Settings.ps1') -SelfTest -ConfigPath (Join-Path $lk 'win.json') 2>&1 | Out-String
$lkWinOk = ($LASTEXITCODE -eq 0) -and ($lkWin -match 'SELFTEST OK')
$lkSnapOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Tools\InfoPanel-Settings.ps1') -SnapshotDir (Join-Path $lk 'snap') -ConfigPath (Join-Path $lk 'none.json') 2>&1 | Out-String
$lkSnap = Join-Path $lk 'snap\1-infopanel-settings.png'
$lkSnapOk = (Test-Path $lkSnap) -and (Get-Item $lkSnap).Length -gt 20000 -and ($lkSnapOut -notmatch 'NOICON:')   # every button and heading has an icon
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ipTool -Package (Join-Path $lk 'pkg') 2>&1
$lkPkgMissing = @(Get-InfoPanelPackageFiles | Where-Object { -not (Test-Path (Join-Path $lk "pkg\$_")) -or -not (Test-Path (Join-Path $root $_)) })
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $lk 'pkg\Tools\Install-InfoPanel.ps1') -Dest (Join-Path $lk 'pkg-dest') -NoTask -NoDraw 2>&1
$lkPkgOk = (-not $lkPkgMissing.Count) -and (Test-Path (Join-Path $lk 'pkg-dest\overlay.json'))
if (-not ($lkWinOk -and $lkSnapOk -and $lkPkgOk)) {
    $fail++; Write-Host "info panel settings window: selfTest=$lkWinOk snapshot=$lkSnapOk package=$lkPkgOk missing=$($lkPkgMissing -join ',')"
    ($lkWin -split "`n" | Select-Object -Last 6) | ForEach-Object { Write-Host "  $_" }
} else { Write-Host 'ok overlay  settings window: theme fills the fields, only changes are saved, bad colours refused; renders; -Package carries it and installs' }

# maintenance jobs that only read: they must write their health file (output redirected to a temp folder)
$mdir = (Join-Path $tmpRoot 'w11ppi-maint-test')
Remove-Item $mdir -Recurse -Force -ErrorAction SilentlyContinue
foreach ($mj in @(@('EventWatch', 'health-events.json'), @('DiskHealth', 'health-disks.json'))) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Maintenance.ps1') -Job $mj[0] -OutDir $mdir 2>&1 | Out-Null
    if (-not (Test-Path (Join-Path $mdir $mj[1]))) { $fail++; Write-Host "maintenance: job $($mj[0]) wrote no $($mj[1])" } else { Write-Host "ok maint    $($mj[0])" }
}
Remove-Item $mdir -Recurse -Force -ErrorAction SilentlyContinue

# the network test returns a well-formed answer (its verdict depends on this machine, so only the shape is checked) and the
# pinget's install line; Download-Pinget.ps1 is syntax-checked above, pinget.exe itself is not required
$nt = Test-Network 15
if ($null -eq $nt.Ok -or @('ok', 'no-link', 'no-ip', 'no-dns', 'no-internet') -notcontains $nt.Level -or -not $nt.Detail) { $fail++; Write-Host 'network test: answer has the wrong shape' } else { Write-Host ("ok network  test answers: {0} ({1})" -f $nt.Level, $nt.Detail) }
$engineSrc = (@(Join-Path $root 'Deploy\Start-Deploy.ps1') + @(Get-ChildItem (Join-Path $root 'Deploy\Engine') -Filter '*.ps1' | ForEach-Object { $_.FullName }) | ForEach-Object { Get-Content $_ -Raw }) -join "`n"   # the engine's source: entry script and its libraries (for the few source checks below)
# the engine's own libraries, loaded the way the engine loads them (dot-sourced, with $DeployRoot): its functions are tested as they are, not cut out of the source
$DeployRoot = Join-Path $root 'Deploy'
foreach ($lib in 'Core', 'Accounts', 'Settings', 'Desktop', 'Software', 'Drivers', 'Finalize') { . (Join-Path $DeployRoot ("Engine\$lib.ps1")) }
$wa = (Get-PingetArgs 'Some.Id') -join ' '
$wu = (Get-PingetArgs 'Some.Id' 'user') -join ' '
if ($wa -notmatch '--id Some\.Id --exact --source winget --scope machine --silent' -or $wu -notmatch '--scope user') { $fail++; Write-Host "engine: pinget arguments wrong: $wa" } else { Write-Host 'ok engine   pinget arguments (--source winget --scope machine; user scope at first logon)' }
$pgOk = (Test-PingetExitOk 0) -and (Test-PingetExitOk 3010) -and (Test-PingetExitOk -1978335189) -and -not (Test-PingetExitOk 1) -and ((Get-PingetDir) -eq (Join-Path $env:ProgramFiles 'pinget')) -and ((Test-PingetExe (Join-Path $tmpRoot 'no-such-pinget.exe')) -match 'not found')
if (-not $pgOk) { $fail++; Write-Host 'engine: pinget exit codes, its folder or the signature check are wrong' } else { Write-Host 'ok engine   pinget exit codes, Program Files folder, an unsigned or missing pinget.exe is refused' }

# -Redo: a stage marked done runs again (the others stay done), the old failure list is replaced, an unknown stage is refused
$rwork = (Join-Path $tmpRoot 'w11ppi-redo-test')
Remove-Item $rwork -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $rwork | Out-Null
([pscustomobject]@{ done = @('accounts', 'settings', 'drivers_before', 'hardening', 'desktop', 'software', 'drivers_after', 'finalize'); failures = @('old: choco:vlc skipped, no network (no-link)') } | ConvertTo-Json) | Set-Content (Join-Path $rwork 'state.json')
$rout = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -WorkDir $rwork -Redo 'software,drivers_after' 2>&1 | Out-String
$prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'   # Windows PowerShell 5.1 turns a program's stderr (the refusal message) into a terminating error under 'Stop'
$rbad = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -WorkDir $rwork -Redo 'nonsense' 2>&1 | Out-String
$ErrorActionPreference = $prevEap
# The verdict on the -Redo output. Written with explicit parentheses: -and and -or have EQUAL precedence in PowerShell, so the one-line
# version of this test ("A -or B -or C -or D -and E -or F") evaluated left to right and could miss a stage that ran again.
$redoWrong = {
    param($out, $refusal)
    ($out -notmatch 'stage accounts already done') -or
    ($out -notmatch '(?m)\[INFO\] stage software\r?$') -or
    ($out -notmatch 'would install') -or
    (($out -match 'stage hardening\r?\n') -and ($out -notmatch 'stage hardening already done')) -or
    ($out -match 'old: choco:vlc') -or
    ($refusal -notmatch "unknown stage 'nonsense'")
}
# negative controls: the verdict must flag each of these broken outputs (a check that cannot fail proves nothing)
$redoControls = @(
    @{ n = 'accounts ran again';          bad = ($rout -replace 'stage accounts already done', 'stage accounts');          ref = $rbad },
    @{ n = 'hardening ran again';         bad = ($rout -replace 'stage hardening already done', 'stage hardening');        ref = $rbad },
    @{ n = 'old failure list kept';       bad = ($rout + "`n old: choco:vlc skipped");                                    ref = $rbad },
    @{ n = 'unknown stage not refused';   bad = $rout;                                                                    ref = 'all went well' },
    @{ n = 'software did not run again';  bad = ($rout -replace '(?m)\[INFO\] stage software\r?$', '[INFO] stage x');     ref = $rbad })
$redoMissed = @($redoControls | Where-Object { -not (& $redoWrong $_.bad $_.ref) } | ForEach-Object { $_.n })
if ($redoMissed.Count) { $fail++; Write-Host ('engine: the -Redo check itself cannot see: ' + ($redoMissed -join ', ')) }
if (& $redoWrong $rout $rbad) { $fail++; Write-Host 'engine: -Redo wrong (done stages stay done, the named ones run again, old failures replaced, unknown refused)'; ($rout -split "`n" | Select-Object -First 14) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok engine   -Redo runs the named stages again and refuses unknown ones' }
Remove-Item $rwork -Recurse -Force -ErrorAction SilentlyContinue

# an unexpected error in one stage must not stop the deploy: the later stages still run, the error is listed as a problem
$twork = (Join-Path $tmpRoot 'w11ppi-throw-test')
Remove-Item $twork -Recurse -Force -ErrorAction SilentlyContinue
$env:W11PPI_TEST_THROW_STAGE = 'desktop'
$tout = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -WorkDir $twork 2>&1 | Out-String
Remove-Item Env:\W11PPI_TEST_THROW_STAGE
if ($tout -notmatch 'stage desktop stopped by an unexpected error' -or $tout -notmatch 'stage software' -or $tout -notmatch 'stage finalize' -or $tout -notmatch '1 problem\(s\)') { $fail++; Write-Host 'engine: an error in one stage stopped the deploy or was not listed'; $tout -split "`n" | Select-Object -Last 8 | ForEach-Object { Write-Host "  $_" } }
else { Write-Host 'ok engine   an unexpected error in one stage does not stop the deploy' }
Remove-Item $twork -Recurse -Force -ErrorAction SilentlyContinue

# the patch window: schtasks arguments for every kind of schedule, bad values refused, wizard choice carried to the dry run
if (-not (Get-Command Get-PatchWindowArgs -ErrorAction SilentlyContinue)) { $fail++; Write-Host 'engine: Get-PatchWindowArgs not found' }
else {
    $p1 = (Get-PatchWindowArgs ([pscustomobject]@{ week = 'first'; day = 'SUN'; time = '03:00' }) 'C:\p\Patch-Window.ps1') -join ' '
    $p2 = (Get-PatchWindowArgs ([pscustomobject]@{ week = 'every'; day = 'Wednesday'; time = '22:30' }) 'C:\p\Patch-Window.ps1') -join ' '
    $p3 = (Get-PatchWindowArgs ([pscustomobject]@{ week = 'last'; day = 'FRI'; time = '04:15' }) 'C:\p\Patch-Window.ps1') -join ' '
    $okp = ($p1 -match '/sc MONTHLY /mo FIRST /d SUN' -and $p1 -match '/st 03:00' -and $p1 -match '/ru SYSTEM /rl HIGHEST') -and ($p2 -match '/sc WEEKLY /d WED' -and $p2 -notmatch '/mo') -and ($p3 -match '/mo LAST /d FRI')
    $refused = 0
    foreach ($bad in @(@{ week = 'first'; day = 'SUN'; time = '25:00' }, @{ week = 'first'; day = 'SUN'; time = '3:00' }, @{ week = 'fifth'; day = 'SUN'; time = '03:00' }, @{ week = 'first'; day = 'XYZ'; time = '03:00' })) {
        try { [void](Get-PatchWindowArgs ([pscustomobject]$bad) 'C:\p\x.ps1') } catch { $refused++ }
    }
    if (-not $okp -or $refused -ne 4) { $fail++; Write-Host "patch window: schtasks arguments wrong (ok=$okp, refused=$refused of 4): $p1 | $p2 | $p3" } else { Write-Host 'ok patch    schedules turn into the right schtasks arguments, bad values are refused' }
}
if (-not ($log -match 'DRYRUN would install the patch window: third SUN at 03:00')) { $fail++; Write-Host 'engine: no patch window step in the dry run' } else { Write-Host 'ok engine   patch window step' }
# code lines only: the comment in the engine that explains why is allowed to name it
if ($engineSrc -match '(?m)^[^#\r\n]*Set-ScheduledTask\s+-InputObject') { $fail++; Write-Host 'engine: Set-ScheduledTask -InputObject fails on a monthly schtasks trigger; use -TaskName ... -Settings' } else { Write-Host 'ok patch    task settings set without rewriting the trigger' }
$pwd = Get-Content (Join-Path $root 'Deploy\Patch-Window.ps1') -Raw
if ($pwd -notmatch "Type='Software'" -or $pwd -notmatch 'restartAllowed') { $fail++; Write-Host 'patch window: must leave drivers out and honour the restart setting' } else { Write-Host 'ok patch    drivers left out, restart follows the setting' }

# collected drivers: which folder belongs to which computer (the board name decides; "System Product Name" never matches)
$now = [pscustomobject]@{ manufacturer = 'ASUS'; model = 'System Product Name'; board = 'ROG STRIX B550-F' }
$mk = { param($mf, $md, $bd) [pscustomobject]@{ manufacturer = $mf; model = $md; board = $bd } }
$mcases = @(
    @{ n = 'same board'; saved = (& $mk 'ASUS' 'System Product Name' 'ROG STRIX B550-F'); want = $true },
    @{ n = 'other board, both models placeholder'; saved = (& $mk 'ASUS' 'System Product Name' 'PRIME Z790'); want = $false },
    @{ n = 'maker+model, board placeholder'; saved = (& $mk 'ASUS' 'System Product Name' 'Default string'); want = $false },
    @{ n = 'branded model matches'; saved = (& $mk 'Dell Inc.' 'OptiPlex 7090' ''); want = $false }
)
$nowBranded = [pscustomobject]@{ manufacturer = 'Dell Inc.'; model = 'OptiPlex 7090'; board = '0ABC12' }
$bad = @($mcases | Where-Object { (Test-MachineMatch $_.saved $now) -ne $_.want } | ForEach-Object { $_.n })
if (-not (Test-MachineMatch (& $mk 'Dell Inc.' 'OptiPlex 7090' 'OTHERBOARD') $nowBranded)) { $bad += 'branded: same maker+model, other board text' }
if ($bad.Count) { $fail++; Write-Host ('driver folders: machine matching wrong for: ' + ($bad -join '; ')) } else { Write-Host 'ok drivers  machine matching (board name first, placeholders never match)' }
$droot = (Join-Path $tmpRoot 'w11ppi-drivers-test')
Remove-Item $droot -Recurse -Force -ErrorAction SilentlyContinue
foreach ($p in 'A\net', 'B\net', 'C\x', 'D') { New-Item -ItemType Directory -Force -Path (Join-Path $droot "Drivers\$p") | Out-Null }
foreach ($f in 'A\net\a.inf', 'B\net\b.inf', 'C\x\c.inf') { Set-Content -Path (Join-Path $droot "Drivers\$f") -Value '[Version]' }
($now | ConvertTo-Json) | Set-Content (Join-Path $droot 'Drivers\A\machine.json')
([pscustomobject]@{ manufacturer = 'ASUS'; model = 'System Product Name'; board = 'PRIME Z790' } | ConvertTo-Json) | Set-Content (Join-Path $droot 'Drivers\B\machine.json')
$fl = @(Get-LocalDriverFolders $droot $now)
$used = (@($fl | Where-Object Included | ForEach-Object { $_.Name }) -join ',')
if ($fl.Count -ne 3 -or $used -ne 'A,C') { $fail++; Write-Host "driver folders: expected A and C used, B skipped, empty D ignored; got $($fl.Count) folders, used '$used'" } else { Write-Host 'ok drivers  folders: own machine and generic used, other machine skipped, empty ignored' }
Remove-Item $droot -Recurse -Force -ErrorAction SilentlyContinue
if (-not ($log -match 'driver folders|driver package\(s\) in Deploy\\Drivers\\|driver folder .* skipped')) { $fail++; Write-Host 'engine: no local driver step in the dry run' } else { Write-Host 'ok engine   local driver step' }

# "Export script" on the wizard's last page: the script carries the choices and the password (quotes survive), a .cmd launcher comes
# with it, it runs (dry run) against this Deploy folder and writes the chosen config, and the plain-text password can be blanked afterwards
# the wizard's export functions and Common.ps1, dot-sourced (the functions are tested as they are, not cut out of the source)
. (Join-Path $root 'Deploy\Common.ps1')
. (Join-Path $root 'Deploy\Wizard\Export.ps1')
$ed = (Join-Path $tmpRoot 'w11ppi-export-test')
Remove-Item $ed -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $ed | Out-Null
$chosenCfg = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
Import-Catalog $chosenCfg (Join-Path $root 'Deploy')
$exPaths = Export-RunScript -Path (Join-Path $ed 'Run-testbox.ps1') -Config $chosenCfg -Summary "USERS`n  alice: admin`n'@ tricky line" -Password "it's a 'test'" -TemplatePath (Join-Path $root 'Deploy\Wizard\Run-Template.ps1')
$exErr = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($exPaths[0], [ref]$null, [ref]$exErr)
$exText = Get-Content $exPaths[0] -Raw
$prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$exOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $exPaths[0] -NoCountdown -DryRun -DeployDir (Join-Path $root 'Deploy') -WorkDir (Join-Path $ed 'work') 2>&1 | Out-String
$exCode = $LASTEXITCODE
$ErrorActionPreference = $prevEap
$wrote = Get-Content (Join-Path $ed 'work\config.chosen.json') -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
$cleared = Clear-RunScriptPasswords $ed
$exAfter = Get-Content $exPaths[0] -Raw
$exOk = (-not $exErr) -and $exText.Contains("`$InitialPassword = 'it''s a ''test'''") -and (Test-Path $exPaths[1]) -and ((Get-Content $exPaths[1] -Raw) -match 'Run-testbox\.ps1') `
    -and ($exCode -eq 0) -and ($exOut -match 'finished without problems') -and ($exOut -match 'alice: admin') -and $wrote -and ($wrote.settings.initial_password_in_use -eq $true) -and ($exOut -match 'DRYRUN would note which accounts have the initial password') `
    -and ($cleared -eq 1) -and ($exAfter -notmatch "it''s") -and ($exAfter -match "(?m)^\`$InitialPassword = ''") -and (@(Get-Content $exPaths[0] | Select-String 'blanked after the install').Count -ge 1)
if (-not $exOk) { $fail++; Write-Host "Export script: parses=$(-not $exErr) passwordWritten=$($exText.Contains("it''s a ''test''")) cmd=$(Test-Path $exPaths[1]) dryRunExit=$exCode config=$([bool]$wrote) flag=$($wrote.settings.initial_password_in_use) cleared=$cleared"; ($exOut -split "`n" | Select-Object -Last 6) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok wizard   Export script: runs, carries the choices and the password, launcher made, password blanked afterwards' }
Remove-Item $ed -Recurse -Force -ErrorAction SilentlyContinue
# the wallpaper panel: a red row for accounts whose password is still the one set at install, none once it has changed; no row without a marker
$pd = (Join-Path $tmpRoot 'w11ppi-pwpanel-test')
Remove-Item $pd -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $pd 'cache') | Out-Null
$setAt = '2026-10-20T10:00:00'
([pscustomobject]@{ name = 'alice'; passwordLastSet = $setAt }, [pscustomobject]@{ name = 'bob'; passwordLastSet = $setAt } | ConvertTo-Json) | Set-Content (Join-Path $pd 'marker.json')
([pscustomobject]@{ alice = '2026-10-20T10:00:30'; 'bob' = '2026-10-21T09:15:00' } | ConvertTo-Json) | Set-Content (Join-Path $pd 'dates.json')   # alice unchanged (30 s later), bob changed the next day
$panel = { param($marker) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Show-Info.ps1') -Out (Join-Path $pd 'o.png') -CacheDir (Join-Path $pd 'cache') -ConfigPath (Join-Path $pd 'none.json') -RowsOut (Join-Path $pd 'rows.json') -InitialPasswordsFile $marker -PasswordDatesFile (Join-Path $pd 'dates.json') 2>&1 | Out-Null; ,@(Get-Content (Join-Path $pd 'rows.json') -Raw | ConvertFrom-Json) }
$rowsA = & $panel (Join-Path $pd 'marker.json')
$pwRow = @($rowsA | Where-Object { $_.Label -eq 'Passwords' })
$rowsB = & $panel (Join-Path $pd 'no-such-marker.json')
$redOk = ($pwRow.Count -eq 1) -and ($pwRow[0].Level -eq 'bad') -and ($pwRow[0].Value -match 'alice') -and ($pwRow[0].Value -notmatch 'bob')
$noRow = (@($rowsB | Where-Object { $_.Label -eq 'Passwords' }).Count -eq 0)
if (-not ($redOk -and $noRow)) { $fail++; Write-Host "password reminder row: red for the unchanged account only=$redOk, no row without a marker=$noRow ($($pwRow | ForEach-Object { $_.Value }))" } else { Write-Host 'ok overlay  red "change the install password" row for unchanged accounts only, none without a marker' }
Remove-Item $pd -Recurse -Force -ErrorAction SilentlyContinue

# the default folder: the newest Run-*.ps1 in Presets\default is the one the first start runs; none = $null; cancelling the countdown is exit code 3
$dd = (Join-Path $tmpRoot 'w11ppi-default-test')
Remove-Item $dd -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $dd 'Presets\default'), (Join-Path $dd 'Presets\spare') | Out-Null
$noDef = $null -eq (Get-DefaultRunScript $dd)
Set-Content (Join-Path $dd 'Presets\spare\Run-spare.ps1') 'x'
$spareIgnored = $null -eq (Get-DefaultRunScript $dd)
Set-Content (Join-Path $dd 'Presets\default\Run-old.ps1') 'x'; (Get-Item (Join-Path $dd 'Presets\default\Run-old.ps1')).LastWriteTime = (Get-Date).AddDays(-2)
Set-Content (Join-Path $dd 'Presets\default\Run-new.ps1') 'x'
$pickedNew = (Get-DefaultRunScript $dd).Name -eq 'Run-new.ps1'
$tpl = Get-Content (Join-Path $root 'Deploy\Wizard\Run-Template.ps1') -Raw
$wizSrc2 = Get-Content (Join-Path $root 'Deploy\Start-Wizard.ps1') -Raw
if (-not ($noDef -and $spareIgnored -and $pickedNew) -or $tpl -notmatch 'exit 3' -or $wizSrc2 -notmatch 'LASTEXITCODE -ne 3') { $fail++; Write-Host "default folder: none=$noDef spareIgnored=$spareIgnored newestPicked=$pickedNew cancelCode3InScript=$($tpl -match 'exit 3') wizardHandlesIt=$($wizSrc2 -match 'LASTEXITCODE -ne 3')" } else { Write-Host 'ok wizard   Presets\default: the newest script is the one that starts by itself, a spare is ignored, cancelling opens the wizard' }
Remove-Item $dd -Recurse -Force -ErrorAction SilentlyContinue

# Find-InboxNic.ps1 answers from the INF files of the Windows that runs it: a chip that has shipped in Windows for a decade is
# inbox, an id that does not exist is not, a non-id is refused (this PC's own Windows must have an INF folder for that)
$fin = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Find-InboxNic.ps1') -Id 'VEN_10EC&DEV_8168,VEN_FFFF&DEV_FFFF,garbage' 2>&1 | Out-String   # one string: -File passes a spaced list as separate arguments
if ($fin -notmatch 'VEN_10EC&DEV_8168\s+INBOX' -or $fin -notmatch 'VEN_FFFF&DEV_FFFF\s+NOT INBOX' -or $fin -notmatch 'garbage: not an id') { $fail++; Write-Host 'Find-InboxNic: wrong answers'; $fin -split "`n" | Select-Object -First 8 | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok drivers  Find-InboxNic tells inbox chips from missing ones' }

# which network chip lacks a driver: the PCI/USB ids in, vendor/device and a lookup link out
$l1 = ConvertTo-DeviceLookup @('PCI\VEN_10EC&DEV_8125&SUBSYS_86771043&REV_05', 'PCI\VEN_10EC&DEV_8125&CC_020000')
$l2 = ConvertTo-DeviceLookup @('USB\VID_0bda&PID_8153&REV_3000')
$l3 = ConvertTo-DeviceLookup @('ACPI\PNP0A08', 'garbage')
if ($l1.Short -ne 'VEN_10EC&DEV_8125' -or $l1.Url -ne 'https://pci-ids.ucw.cz/read/PC/10ec/8125' -or $l2.Kind -ne 'USB' -or $l2.Short -ne 'VID_0BDA&PID_8153' -or $null -ne $l3) { $fail++; Write-Host 'device lookup: ids are not turned into vendor/device and a link correctly' } else { Write-Host 'ok drivers  missing network chip: PCI and USB ids become vendor/device and a lookup link' }
$null = Get-MissingNetworkDrivers; Write-Host 'ok drivers  Get-MissingNetworkDrivers runs'

# Rufus is found by the path the user pointed at (remembered per user), a non-Rufus file is refused, a stale path is ignored
. (Join-Path $root 'Tools\Usb-Lib.ps1')   # Rufus lookup and the answer-file builder, dot-sourced as the builder window and Build-Usb.ps1 load them
$rdir = (Join-Path $tmpRoot 'w11ppi-rufus-test')
Remove-Item $rdir -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $rdir | Out-Null
$fakeRufus = Join-Path $rdir 'rufus-4.5p.exe'; Copy-Item "$env:SystemRoot\System32\find.exe" $fakeRufus      # the NAME says Rufus: accepted
$notRufus = Join-Path $rdir 'notepad-copy.exe'; Copy-Item "$env:SystemRoot\System32\find.exe" $notRufus      # not Rufus by name or version info: refused
$uf = Join-Path $rdir 'user.json'
$savedBad = Save-RufusPath $notRufus $uf
$savedOk = Save-RufusPath $fakeRufus $uf
$found = Find-Rufus $uf
Remove-Item $fakeRufus -Force; $afterGone = Find-Rufus $uf     # the remembered file is gone: not returned (PATH or the usual folders may still find a real one)
if ($savedBad -or -not $savedOk -or $found -ne $fakeRufus -or $afterGone -eq $fakeRufus -or (Test-Path (Join-Path $rdir 'x')) ) { $fail++; Write-Host "Rufus locate: refusedNonRufus=$(-not $savedBad) saved=$savedOk found=$($found -eq $fakeRufus) staleIgnored=$($afterGone -ne $fakeRufus)" } else { Write-Host 'ok usb      Rufus: the path you point at is remembered, a non-Rufus file is refused, a stale path is ignored' }
Remove-Item $rdir -Recurse -Force -ErrorAction SilentlyContinue

# Build-Usb.ps1: the answer file gets the settings (and refuses bad ones), the stick layout is right
if (-not (Get-Command New-AnswerFile -ErrorAction SilentlyContinue)) { $fail++; Write-Host 'Build-Usb: New-AnswerFile not found' }
else {
    $bt = (Join-Path $tmpRoot 'w11ppi-buildusb-test')
    Remove-Item $bt -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $bt | Out-Null
    $good = [pscustomobject]@{ ui_language = 'en-GB'; system_locale = 'de-DE'; user_locale = 'sv-SE'; keyboard = '0407:00000407'; time_zone = 'W. Europe Standard Time'; product_key = 'AAAAA-BBBBB-CCCCC-DDDDD-EEEEE'; computer_name = 'SERVER1' }
    New-AnswerFile (Join-Path $root 'autounattend.xml') $good (Join-Path $bt 'a.xml')
    $ax = [xml](Get-Content (Join-Path $bt 'a.xml') -Raw)
    $vals = @{ UILanguage = 'en-GB'; SystemLocale = 'de-DE'; UserLocale = 'sv-SE'; InputLocale = '0407:00000407'; TimeZone = 'W. Europe Standard Time'; ComputerName = 'SERVER1'; Key = 'AAAAA-BBBBB-CCCCC-DDDDD-EEEEE' }
    $wrong = @($vals.Keys | Where-Object { $n = @($ax.SelectNodes("//*[local-name()='$_']")); $n.Count -eq 0 -or @($n | Where-Object { $_.InnerText -ne $vals[$_.LocalName] }).Count -gt 0 })
    $orig = Get-Content (Join-Path $root 'autounattend.xml') -Raw
    $keepsRest = ((Get-Content (Join-Path $bt 'a.xml') -Raw) -match 'deploy-tmp') -and ((Get-Content (Join-Path $bt 'a.xml') -Raw) -match 'FirstLogonCommands') -and ($orig -match 'M7XTQ')
    New-AnswerFile (Join-Path $root 'autounattend.xml') ([pscustomobject]@{ ui_language = 'en-US'; system_locale = 'nb-NO'; user_locale = 'nb-NO'; keyboard = 'nb-NO'; time_zone = 'UTC'; product_key = ''; computer_name = '*' }) (Join-Path $bt 'b.xml')
    $noKey = ((Get-Content (Join-Path $bt 'b.xml') -Raw) -notmatch 'ProductKey')
    $refused = 0
    foreach ($badS in @(@{ keyboard = 'xx' }, @{ ui_language = 'not-a-culture-zz9' }, @{ time_zone = 'Mars Standard Time' }, @{ product_key = '12345' }, @{ computer_name = 'THIS-NAME-IS-WAY-TOO-LONG' })) {
        $bs = $good.PSObject.Copy(); foreach ($k in $badS.Keys) { $bs.$k = $badS[$k] }
        try { New-AnswerFile (Join-Path $root 'autounattend.xml') $bs (Join-Path $bt 'c.xml') } catch { $refused++ }
    }
    if ($wrong.Count -or -not $keepsRest -or -not $noKey -or $refused -ne 5) { $fail++; Write-Host ("Build-Usb answer file: wrong elements [{0}], keepsRest=$keepsRest, emptyKeyRemovesElement=$noKey, refused $refused of 5 bad settings" -f ($wrong -join ',')) } else { Write-Host 'ok usb      answer file takes the settings, keeps the rest, refuses bad values' }

    # the whole build into a folder, from a COPY of Deploy that has things that must not travel, and fake collected drivers
    $dcopy = Join-Path $bt 'DeployCopy'
    Copy-Item -Path (Join-Path $root 'Deploy') -Destination $dcopy -Recurse -Force
    New-Item -ItemType Directory -Force -Path (Join-Path $dcopy 'work') | Out-Null
    Set-Content (Join-Path $dcopy 'work\secret-state.json') 'x'; Set-Content (Join-Path $dcopy 'junk.log') 'x'
    $drv = Join-Path $bt 'drv'
    foreach ($p in 'M1\Net-lan', 'M1\SCSIAdapter-raid', 'M1\Bluetooth-bt') { New-Item -ItemType Directory -Force -Path (Join-Path $drv $p) | Out-Null; Set-Content (Join-Path $drv "$p\x.inf") '[Version]' }
    $usb = Join-Path $bt 'usb'
    $bout = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out $usb -SkipPinget -DeploySource $dcopy -DriversDir $drv 2>&1 | Out-String
    $dd = Join-Path $usb 'sources\$OEM$\$1\Deploy'
    $okb = (Test-Path (Join-Path $usb 'autounattend.xml')) -and (Test-Path (Join-Path $dd 'Start-Wizard.ps1')) -and -not (Test-Path (Join-Path $dd 'work')) -and -not (Test-Path (Join-Path $dd 'junk.log')) `
        -and (Test-Path (Join-Path $usb '$WinPEDriver$\M1\Net-lan\x.inf')) -and (Test-Path (Join-Path $usb '$WinPEDriver$\M1\SCSIAdapter-raid\x.inf')) -and -not (Test-Path (Join-Path $usb '$WinPEDriver$\M1\Bluetooth-bt')) `
        -and (Test-Path (Join-Path $usb 'w11ppi-manifest.txt')) -and ((Get-Content (Join-Path $dd 'config.json') -Raw | ConvertFrom-Json).timezone -eq 'UTC') `
        -and (Test-Path -LiteralPath (Join-Path $usb 'w11ppi\Read this PC.cmd')) -and (Test-Path (Join-Path $usb 'w11ppi\runner\Install-Programs.ps1')) -and -not (Test-Path (Join-Path $usb 'w11ppi\app-transfer'))
    if (-not $okb -or $LASTEXITCODE -ne 0) { $fail++; Write-Host 'Build-Usb: the folder build is wrong (answer file, Deploy without work/logs, network+storage drivers only, manifest, config, \w11ppi runner and "Read this PC.cmd")'; $bout -split "`n" | Select-Object -Last 8 | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok usb      build: answer file, Deploy (no work or logs), Setup drivers (network+storage only), manifest, \w11ppi runner and "Read this PC.cmd"' }
    # -SkipSetupDrivers leaves $WinPEDriver$ out
    $usb2 = Join-Path $bt 'usb-nodrv'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out $usb2 -SkipPinget -SkipSetupDrivers -DeploySource $dcopy -DriversDir $drv 2>&1 | Out-Null
    if (Test-Path (Join-Path $usb2 '$WinPEDriver$')) { $fail++; Write-Host 'Build-Usb: -SkipSetupDrivers still wrote $WinPEDriver$' } else { Write-Host 'ok usb      -SkipSetupDrivers leaves the Setup drivers out' }

    # ===== STICK: W11PPI's own stick (New-UsbStick.ps1 + Stick-Lib.ps1). Nothing here partitions, mounts a WIM or runs bcdedit:
    # the pure parts are checked, and the script itself only with -Plan and a stand-in disk.
    . (Join-Path $root 'Tools\Stick-Lib.ps1')
    $stBad = @()
    # one installer folder of the stick: Build-Usb -Out into win\<name>, the Setup drivers to the stick's root (-SetupDriversTo)
    $sroot = Join-Path $bt 'ownstick'
    $sdir = Join-Path $sroot 'win\ltsc'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out $sdir -SetupDriversTo (Join-Path $sroot '$WinPEDriver$') -SkipPinget -DeploySource $dcopy -DriversDir $drv -NoRunner 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $sdir 'autounattend.xml')) -or -not (Test-Path (Join-Path $sdir 'sources\$OEM$\$1\Deploy\Start-Wizard.ps1')) -or -not (Test-Path (Join-Path $sroot '$WinPEDriver$\M1\Net-lan\x.inf')) -or (Test-Path (Join-Path $sdir '$WinPEDriver$'))) { $stBad += 'Build-Usb -SetupDriversTo: the folder or the drivers are not where they belong' }
    if (Test-Path (Join-Path $sdir 'w11ppi')) { $stBad += 'Build-Usb -NoRunner (as New-UsbStick calls it) still put a runner in the installer folder' }
    # folder and menu names
    if ((Get-StickImageName 'C:\x\Windows 11 (25H2) Enterprise LTSC 26200.6584 ESD en-US.iso') -ne 'windows-11-25h2-enterprise-ltsc-26200') { $stBad += "folder name: $(Get-StickImageName 'C:\x\Windows 11 (25H2) Enterprise LTSC 26200.6584 ESD en-US.iso')" }
    if ((Get-StickImageName 'C:\x\(((.iso') -ne 'windows') { $stBad += 'folder name of a name with no letters' }
    $mn = Get-StickListName ('C:\x\' + ('a' * 80) + '.iso')
    if ($mn.Length -gt 60) { $stBad += "list name too long: $mn" }
    if ((Get-StickListName 'C:\x\Win 11 (25H2) 100%!&x.iso') -ne 'Win 11 (25H2) 100___x') { $stBad += "list name keeps characters cmd would run: $(Get-StickListName 'C:\x\Win 11 (25H2) 100%!&x.iso')" }
    # which disks may be wiped
    $mkD = { param($bus, $boot, $sys, $gb) [pscustomobject]@{ Number = 7; FriendlyName = 'Test stick'; BusType = $bus; IsBoot = $boot; IsSystem = $sys; Size = [int64]$gb * 1GB } }
    if (@(Test-StickDisk (& $mkD 'USB' $false $false 32)).Count) { $stBad += 'a plain 32 GB USB stick was refused' }
    if (-not @(Test-StickDisk (& $mkD 'NVMe' $false $false 512)).Count) { $stBad += 'an NVMe disk was accepted' }
    if (-not @(Test-StickDisk (& $mkD 'USB' $true $false 500)).Count) { $stBad += 'the USB disk Windows runs from was accepted' }
    if (-not @(Test-StickDisk (& $mkD 'USB' $false $true 500)).Count) { $stBad += 'the USB disk with the boot files was accepted' }
    if (-not @(Test-StickDisk (& $mkD 'USB' $false $false 4)).Count) { $stBad += 'a 4 GB stick was accepted' }
    if (-not @(Test-StickDisk $null).Count) { $stBad += 'no disk was accepted' }
    if (-not @(Test-StickDisk (& $mkD 'File Backed Virtual' $false $false 32)).Count) { $stBad += 'a VHD was accepted without -AllowVirtual' }
    if (@(Test-StickDisk (& $mkD 'File Backed Virtual' $false $false 32) -AllowVirtual).Count) { $stBad += 'a VHD was refused with -AllowVirtual' }
    if (-not @(Test-StickDisk (& $mkD 'SATA' $false $false 500) -AllowVirtual).Count) { $stBad += 'a SATA disk was accepted with -AllowVirtual' }
    # right before the wipe the disk under that number must still be the one the user confirmed (numbers shift on replug)
    $idD = { param($uid, $gb) [pscustomobject]@{ UniqueId = $uid; SerialNumber = 'S1'; FriendlyName = 'Test stick'; Size = [int64]$gb * 1GB } }
    if (@(Test-SameStickDisk (& $idD 'U1' 32) (& $idD 'U1' 32)).Count) { $stBad += 'the same disk was called a different one' }
    if (-not @(Test-SameStickDisk (& $idD 'U1' 32) (& $idD 'U2' 32)).Count) { $stBad += 'another disk under the same number (UniqueId) was accepted' }
    if (-not @(Test-SameStickDisk (& $idD 'U1' 32) (& $idD 'U1' 64)).Count) { $stBad += 'another disk under the same number (size) was accepted' }
    if (-not @(Test-SameStickDisk (& $idD 'U1' 32) $null).Count) { $stBad += 'a disk that is gone was accepted' }
    $initSrc = (Get-Command Initialize-StickDisk).Definition
    if ($initSrc.IndexOf('Test-SameStickDisk') -lt 0 -or $initSrc.IndexOf('Test-StickDisk') -lt 0 -or $initSrc.IndexOf('Test-SameStickDisk') -gt $initSrc.IndexOf('Clear-Disk')) { $stBad += 'Initialize-StickDisk does not check the disk again before Clear-Disk' }
    # a partition without a drive letter stops the build instead of writing to ":\"
    if ((ConvertTo-StickRoot ([char]'E') 'boot') -ne 'E:') { $stBad += 'drive letter E did not become E:' }
    foreach ($noL in @([char]0, '', $null, ' ')) { $thrown = $false; try { [void](ConvertTo-StickRoot $noL 'boot') } catch { $thrown = $true }; if (-not $thrown) { $stBad += "no drive letter ('$noL') was accepted" } }
    # Build-Usb says success with exit code 0 even when its last program did not (no git on PATH: robocopy's 1 was left behind)
    $sysOnly = Join-Path $env:SystemRoot 'System32'
    $noGitCode = & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "`$env:PATH = '$sysOnly;$sysOnly\WindowsPowerShell\v1.0'; & '$(Join-Path $root 'Tools\Build-Usb.ps1')' -Out '$(Join-Path $bt 'nogit')' -SkipPinget -SkipSetupDrivers -DeploySource '$dcopy' -DriversDir '$drv' *> `$null; exit `$LASTEXITCODE" 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $bt 'nogit\autounattend.xml'))) { $stBad += "Build-Usb without git on PATH: exit code $LASTEXITCODE (expected 0)" }
    # what goes into boot.wim: WinPE starts its devices first, then our script, which finds the stick (never X:) and runs Setup from the folder
    $pe = New-StickWinpeshl
    if ($pe -notmatch '(?s)^\[LaunchApps\]\s+%SYSTEMROOT%\\System32\\wpeinit\.exe\s+.*w11ppi-start\.cmd') { $stBad += 'winpeshl.ini: wpeinit first, then w11ppi-start.cmd' }
    $sc = New-StickStartScript
    if ($sc -notmatch 'w11ppi\\stick\.id' -or $sc -notmatch '%STICK%\\win\\!IMG!\\setup\.exe /unattend:%STICK%\\win\\!IMG!\\autounattend\.xml' -or $sc -match 'in \([^)]*\bX\b') { $stBad += 'start script: stick lookup (without X:) or the Setup line is wrong' }
    if (@($sc.ToCharArray() | Where-Object { [int]$_ -gt 126 }).Count) { $stBad += 'start script is not ASCII' }
    # the start script RUN against a fake stick: a free drive letter (subst) on a temp folder with stick.id and three folders in
    # win\ (two with a setup.exe that is a renamed findstr.exe: it only complains about its arguments). Skipped when a real drive
    # already has \w11ppi\stick.id (a W11PPI stick is plugged in: the script would find that one).
    $realStick = @(Get-PSDrive -PSProvider FileSystem | Where-Object { Test-Path (Join-Path $_.Root 'w11ppi\stick.id') })
    $freeLs = @([char[]](81..90) | ForEach-Object { [string]$_ } | Where-Object { -not (Test-Path "${_}:\") })   # Q..Z
    if ($realStick.Count -or $freeLs.Count -lt 2) { Write-Host 'skip stick  start script run: a W11PPI stick is plugged in, or fewer than two free drive letters Q-Z' }
    else {
        $freeL = $freeLs[0]; $freeL2 = $freeLs[1]   # stick A on the lower letter, stick B (a second W11PPI stick) on the higher
        $fs = Join-Path $tmpRoot 'fakestick'
        foreach ($p in 'w11ppi', 'win\aaa', 'win\bbb', 'win\ccc') { New-Item -ItemType Directory -Force -Path (Join-Path $fs $p) | Out-Null }
        Set-Content (Join-Path $fs 'w11ppi\stick.id') 'W11PPI install stick, built A' -Encoding ASCII
        foreach ($p in 'aaa', 'bbb') { Copy-Item "$env:SystemRoot\System32\findstr.exe" (Join-Path $fs "win\$p\setup.exe") }
        Set-Content (Join-Path $fs 'win\aaa\w11ppi-name.txt') 'Alpha ISO' -Encoding ASCII; Set-Content (Join-Path $fs 'win\bbb\w11ppi-name.txt') 'Beta ISO' -Encoding ASCII
        $fs2 = Join-Path $tmpRoot 'fakestick2'
        foreach ($p in 'w11ppi', 'win\zzz') { New-Item -ItemType Directory -Force -Path (Join-Path $fs2 $p) | Out-Null }
        Set-Content (Join-Path $fs2 'w11ppi\stick.id') 'W11PPI install stick, built B' -Encoding ASCII
        Copy-Item "$env:SystemRoot\System32\findstr.exe" (Join-Path $fs2 'win\zzz\setup.exe')
        $scFile = Join-Path $tmpRoot 'w11ppi-start.cmd'; [IO.File]::WriteAllText($scFile, $sc, (New-Object System.Text.ASCIIEncoding))
        $idF = Join-Path $tmpRoot 'w11ppi-stick.id'   # stands in for the copy inside the WinPE (W11PPI_ID points the script at it)
        $runSc = { param($keys, $id = '') Remove-Item $idF -Force -ErrorAction SilentlyContinue; if ($id) { [IO.File]::WriteAllText($idF, $id) }
                   $inF = Join-Path $tmpRoot 'sc-in.txt'; [IO.File]::WriteAllText($inF, ($keys -join "`r`n") + "`r`nexit`r`n")
                   (& cmd.exe /c "set `"W11PPI_ID=$idF`"&& `"$scFile`" < `"$inF`"" 2>&1 | Out-String) }
        & subst.exe "${freeL}:" $fs | Out-Null
        try {
            $o2 = & $runSc @('2')          # pick the second
            $o9 = & $runSc @('9', '', '1')  # a wrong number and an empty line ask again; then the first
            $oX = & $runSc @('1 2', '"', '&echo PWNED', 'x1', '1"')   # anything but digits asks again (4 times); nothing typed runs; '1"' is 1
            & subst.exe "${freeL2}:" $fs2 | Out-Null
            try {
                $oA = & $runSc @('1') 'W11PPI install stick, built A'   # this WinPE came from A (the lower letter)
                $oB = & $runSc @() 'W11PPI install stick, built B'      # from B (the higher letter, one installer)
                $oN = & $runSc @('1')                                   # no build id in the WinPE: the first stick
            } finally { & subst.exe "${freeL2}:" /d | Out-Null }
            Remove-Item (Join-Path $fs 'win\bbb\setup.exe')
            $o1 = & $runSc @()             # one installer left: started without a question
        } finally { & subst.exe "${freeL}:" /d | Out-Null }
        if ($o2 -notmatch '1\s+Alpha ISO' -or $o2 -notmatch '2\s+Beta ISO' -or $o2 -match 'ccc' -or $o2 -notmatch "starting Windows Setup from ${freeL}:\\win\\bbb") { $stBad += 'start script run: the list or the choice of 2 is wrong' }
        if ($o9 -notmatch "starting Windows Setup from ${freeL}:\\win\\aaa" -or $o9 -match 'win\\bbb') { $stBad += 'start script run: a wrong number did not ask again' }
        if ($oX -notmatch "starting Windows Setup from ${freeL}:\\win\\aaa" -or $oX -match 'PWNED' -or $oX -match 'win\\bbb' -or ([regex]::Matches($oX, 'Number, then Enter')).Count -ne 5) { $stBad += "start script run: input that is not a number was used instead of asking again: $oX" }
        if ($oA -notmatch "starting Windows Setup from ${freeL}:\\win\\aaa") { $stBad += 'start script run: with two sticks, the one the WinPE came from (A, lower letter) was not used' }
        if ($oB -notmatch "starting Windows Setup from ${freeL2}:\\win\\zzz") { $stBad += 'start script run: with two sticks, the one the WinPE came from (B, higher letter) was not used' }
        if ($oN -notmatch "starting Windows Setup from ${freeL}:\\win\\aaa") { $stBad += 'start script run: with no build id, the first stick was not used' }
        if ($o1 -match 'Number, then Enter' -or $o1 -notmatch "starting Windows Setup from ${freeL}:\\win\\aaa") { $stBad += 'start script run: one installer should start without a question' }
    }
    # the boot menu (copies of the ISO's own entry): every call names the stick's store, each copy boots its own boot.wim with the
    # ISO's ramdisk options, the ISO's entry leaves the menu, the first copy is the default, the ISO's timeout is removed
    $st = 'B:\EFI\Microsoft\Boot\BCD'; $g1 = '{11111111-1111-1111-1111-111111111111}'; $go = '{7619dcc9-fafe-11d9-b411-000476eba25f}'; $rd = '{7619dcc8-fafe-11d9-b411-000476eba25f}'
    $flat = @((Get-StickBcdEntryCommands -Store $st -Guid $g1 -Wim '\images\one\boot.wim' -RamdiskOptions $rd) + (Get-StickBcdFinishCommands -Store $st -OriginalGuid $go -FirstGuid $g1) | ForEach-Object { $_ -join ' ' })
    $want = @(
        "/store $st /set $g1 device ramdisk=[boot]\images\one\boot.wim,$rd",
        "/store $st /set $g1 osdevice ramdisk=[boot]\images\one\boot.wim,$rd",
        "/store $st /set $g1 bootmenupolicy legacy",
        "/store $st /displayorder $g1 /addlast",
        "/store $st /displayorder $go /remove",
        "/store $st /default $g1",
        "/store $st /set {bootmgr} displaybootmenu yes",
        "/store $st /deletevalue {bootmgr} timeout")
    if (($flat -join '|') -ne ($want -join '|')) { $stBad += ('bcd calls differ: ' + ($flat -join ' | ')) }
    if ((Get-BcdGuid "Oppfoeringen ble kopiert til {AB12CD34-0000-1111-2222-333344445555}.") -ne '{ab12cd34-0000-1111-2222-333344445555}' -or $null -ne (Get-BcdGuid 'no guid here')) { $stBad += 'Get-BcdGuid does not read the GUID out of bcdedit output' }
    # the ISO's menu as "bcdedit /enum all /v" prints it (Norwegian headings: only the English element names may be read)
    $enumV = "Windows Boot Manager (nb)`r`n--------------------`r`nidentifier              {9dea862c-5cdd-4e70-acc1-f32b344d4795}`r`ndescription             Windows Boot Manager`r`ndefault                 {7619DCC9-FAFE-11D9-B411-000476EBA25F}`r`ntimeout                 30`r`n`r`n" +
             "Oppstartslaster`r`n---------------`r`nidentifier              {7619dcc9-fafe-11d9-b411-000476eba25f}`r`ndevice                  ramdisk=[boot]\sources\boot.wim,{7619dcc8-fafe-11d9-b411-000476eba25f}`r`npath                    \windows\system32\boot\winload.efi`r`n`r`n" +
             "Ramdisk`r`n-------`r`nidentifier              {7619dcc8-fafe-11d9-b411-000476eba25f}`r`nramdisksdidevice        boot`r`n"
    $tid = Get-BcdTemplateIds $enumV
    if (-not $tid -or $tid.Default -ne $go -or $tid.RamdiskOptions -ne $rd) { $stBad += "Get-BcdTemplateIds: $($tid.Default) / $($tid.RamdiskOptions)" }
    if ($null -ne (Get-BcdTemplateIds ($enumV -replace '(?m)^default.*$', ''))) { $stBad += 'Get-BcdTemplateIds: a menu with no default entry must give nothing' }
    if ($stBad.Count) { $fail++; Write-Host ('own stick: ' + ($stBad -join '; ')) } else { Write-Host 'ok stick    own stick: installer folder + shared Setup drivers, safe disk choice, start script, boot menu without timeout' }
    # ===== end STICK (New-UsbStick -Plan follows below, once the test ISOs exist)
    # a Ventoy stick (fake: a folder with a ventoy folder and two ISO files): the other ventoy.json settings and entries stay, this ISO
    # gets exactly one auto_install entry (also after a second run), Deploy lands at the root, nothing is written with a byte-order mark
    # Small real ISOs (IMAPI, New-IsoImage): a Windows-like one (sources\boot.wim + install.wim), a Linux-like one, and a file that
    # is not an ISO at all. Test-WindowsIso mounts them read-only and must leave nothing mounted.
    $isoSrc = Join-Path $bt 'iso-src'
    foreach ($p in 'win\sources', 'linux\casper', 'linux\boot\grub') { New-Item -ItemType Directory -Force -Path (Join-Path $isoSrc $p) | Out-Null }
    Set-Content (Join-Path $isoSrc 'win\sources\boot.wim') 'x'; Set-Content (Join-Path $isoSrc 'win\sources\install.wim') 'x'; Set-Content (Join-Path $isoSrc 'win\setup.exe') 'x'
    Set-Content (Join-Path $isoSrc 'linux\casper\vmlinuz') 'x'; Set-Content (Join-Path $isoSrc 'linux\boot\grub\grub.cfg') 'x'
    $winIso = Join-Path $bt 'win.iso'; $linIso = Join-Path $bt 'linux.iso'; $junkIso = Join-Path $bt 'junk.iso'
    New-IsoImage -SourceDir (Join-Path $isoSrc 'win') -Path $winIso -VolumeName 'WINTEST'
    New-IsoImage -SourceDir (Join-Path $isoSrc 'linux') -Path $linIso -VolumeName 'LINUXTEST'
    Set-Content $junkIso 'x'
    $kinds = @((Test-WindowsIso $winIso), (Test-WindowsIso $linIso), (Test-WindowsIso $junkIso))
    $stillMounted = @($winIso, $linIso | Where-Object { (Get-DiskImage -ImagePath $_ -ErrorAction SilentlyContinue).Attached })
    if ($kinds[0] -ne $true -or $kinds[1] -ne $false -or $null -ne $kinds[2] -or $stillMounted.Count) { $fail++; Write-Host "Test-WindowsIso: windows=$($kinds[0]) linux=$($kinds[1]) junk=$($kinds[2]) (expected True/False/null) stillMounted=$($stillMounted -join ',')" } else { Write-Host 'ok usb      Test-WindowsIso: a Windows ISO yes, a Linux ISO no, a damaged one unknown; nothing left mounted' }
    $vt = Join-Path $bt 'ventoystick'
    New-Item -ItemType Directory -Force -Path (Join-Path $vt 'ventoy') | Out-Null
    Copy-Item $winIso (Join-Path $vt 'Win11.iso'); Copy-Item $winIso (Join-Path $vt 'Other.iso'); Copy-Item $linIso (Join-Path $vt 'Linux.iso')
    [IO.File]::WriteAllText((Join-Path $vt 'ventoy\ventoy.json'), '{ "control": [ { "VTOY_DEFAULT_SEARCH_ROOT": "/" } ], "auto_install": [ { "image": "/Other.iso", "template": ["/x/other.xml"] }, { "image": "/win11.iso", "template": ["/old.xml"] } ] }', (New-Object System.Text.UTF8Encoding($false)))
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $vAmbig = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Usb $vt -SkipPinget -DeploySource $dcopy -DriversDir $drv 2>&1 | Out-String
    $ambigCode = $LASTEXITCODE
    $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Usb $vt -VentoyIso '/Win11.iso' -SkipPinget -DeploySource $dcopy -DriversDir $drv 2>&1
    $v1 = $LASTEXITCODE
    $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Usb $vt -VentoyIso 'Win11.iso' -SkipPinget -DeploySource $dcopy -DriversDir $drv 2>&1
    $v2 = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    $vj = Get-Content (Join-Path $vt 'ventoy\ventoy.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $mine = @($vj.auto_install | Where-Object { $_.image -eq '/Win11.iso' }); $other = @($vj.auto_install | Where-Object { $_.image -eq '/Other.iso' })
    $jbytes = [IO.File]::ReadAllBytes((Join-Path $vt 'ventoy\ventoy.json')); $xbytes = [IO.File]::ReadAllBytes((Join-Path $vt 'ventoy\w11ppi\autounattend.xml'))
    $noBom = -not ($jbytes[0] -eq 0xEF -and $jbytes[1] -eq 0xBB) -and -not ($xbytes[0] -eq 0xEF -and $xbytes[1] -eq 0xBB)
    $vOk = ($ambigCode -ne 0 -and $vAmbig -match 'several Windows ISO') -and $v1 -eq 0 -and $v2 -eq 0 -and $mine.Count -eq 1 -and $mine[0].autosel -eq 1 -and @($mine[0].template)[0] -eq '/ventoy/w11ppi/autounattend.xml' `
        -and $other.Count -eq 1 -and $vj.control[0].VTOY_DEFAULT_SEARCH_ROOT -eq '/' -and (Test-Path (Join-Path $vt 'ventoy\ventoy.json.bak')) -and $noBom `
        -and (Test-Path (Join-Path $vt 'Deploy\Start-Wizard.ps1')) -and -not (Test-Path (Join-Path $vt 'sources')) -and (Test-Path (Join-Path $vt '$WinPEDriver$\M1\Net-lan\x.inf')) -and -not (Test-Path (Join-Path $vt 'autounattend.xml'))
    # the boot menu: opens on that ISO with no timeout, shows it under the W11PPI name (the middle dot as plain UTF-8, not as a JSON u00b7 escape),
    # the theme and every font it names are on the stick, and each font name in theme.txt is the NAME inside one of those .pf2 files
    $dotName = 'W11PPI ' + [char]0xB7 + ' Windows 11 (unattended)'
    $alias = @(@($vj.menu_alias) | Where-Object { $_.image -eq '/Win11.iso' })
    $defImg = @(@($vj.control) | Where-Object { $_.PSObject.Properties['VTOY_DEFAULT_IMAGE'] })
    $jText = [Text.Encoding]::UTF8.GetString($jbytes)
    $pf2Names = @(@($vj.theme.fonts) | ForEach-Object {
        $fb = [IO.File]::ReadAllBytes((Join-Path $vt $_.TrimStart('/').Replace('/', '\')))
        $nl = ($fb[16] -shl 24) + ($fb[17] -shl 16) + ($fb[18] -shl 8) + $fb[19]
        if ([Text.Encoding]::ASCII.GetString($fb, 0, 12) -eq ('FILE' + [char]0 + [char]0 + [char]0 + [char]4 + 'PFF2') -and [Text.Encoding]::ASCII.GetString($fb, 12, 4) -eq 'NAME') { [Text.Encoding]::ASCII.GetString($fb, 20, $nl - 1) } })
    $themeFonts = @([regex]::Matches((Get-Content (Join-Path $vt 'ventoy\theme\w11ppi\theme.txt') -Raw), 'font = "([^"]+)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    $menuOk = $alias.Count -eq 1 -and $alias[0].alias -eq $dotName -and $jText.Contains($dotName) -and -not $jText.Contains([string][char]92 + 'u00b7') `
        -and $defImg.Count -eq 1 -and $defImg[0].VTOY_DEFAULT_IMAGE -eq '/Win11.iso' -and $jText -notmatch 'VTOY_MENU_TIMEOUT' `
        -and $vj.theme.file -eq '/ventoy/theme/w11ppi/theme.txt' -and (Test-Path (Join-Path $vt 'ventoy\theme\w11ppi\background.png')) `
        -and $pf2Names.Count -ge 1 -and $pf2Names.Count -eq @($vj.theme.fonts).Count -and $themeFonts.Count -ge 1 -and @($themeFonts | Where-Object { $pf2Names -notcontains $_ }).Count -eq 0
    if (-not $menuOk) { $fail++; Write-Host "Ventoy menu: alias=$($alias.Count) dotPlain=$($jText.Contains($dotName)) defaultImage=$($defImg.Count) theme=$($vj.theme.file) pf2=$($pf2Names -join '|') themeFonts=$($themeFonts -join '|')" } else { Write-Host 'ok usb      Ventoy menu: opens on the W11PPI ISO with no timeout, W11PPI name in plain UTF-8, theme and its fonts on the stick and matching' }
    # -NoVentoyTheme leaves a theme the stick already has alone
    $vt4 = Join-Path $bt 'ventoystick4'
    New-Item -ItemType Directory -Force -Path (Join-Path $vt4 'ventoy') | Out-Null
    Copy-Item $winIso (Join-Path $vt4 'Win11.iso')
    [IO.File]::WriteAllText((Join-Path $vt4 'ventoy\ventoy.json'), '{ "theme": { "file": "/ventoy/theme/mine/theme.txt" } }', (New-Object System.Text.UTF8Encoding($false)))
    $ErrorActionPreference = 'Continue'
    $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Usb $vt4 -NoVentoyTheme -SkipPinget -DeploySource $dcopy -DriversDir $drv 2>&1
    $v4 = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    $vj4 = Get-Content (Join-Path $vt4 'ventoy\ventoy.json') -Raw | ConvertFrom-Json
    if ($v4 -ne 0 -or $vj4.theme.file -ne '/ventoy/theme/mine/theme.txt' -or (Test-Path (Join-Path $vt4 'ventoy\theme\w11ppi'))) { $fail++; Write-Host "Ventoy -NoVentoyTheme: exit=$v4 theme=$($vj4.theme.file)" } else { Write-Host 'ok usb      Ventoy -NoVentoyTheme keeps the stick''s own theme' }
    # only a Windows ISO gets the answer file: a Linux ISO and a damaged one are refused with the reason and nothing on the stick
    # changes; building for another ISO takes the W11PPI answer file and menu name off the first (another tool's entries stay);
    # each ISO is listed as what it is, and whether it has the answer file, in Get-VentoyIsos and the manifest
    $vt5 = Join-Path $bt 'ventoystick5'
    New-Item -ItemType Directory -Force -Path (Join-Path $vt5 'ventoy') | Out-Null
    Copy-Item $winIso (Join-Path $vt5 'A.iso'); Copy-Item $winIso (Join-Path $vt5 'B.iso'); Copy-Item $linIso (Join-Path $vt5 'Linux.iso'); Copy-Item $junkIso (Join-Path $vt5 'Broken.iso')
    [IO.File]::WriteAllText((Join-Path $vt5 'ventoy\ventoy.json'), '{ "auto_install": [ { "image": "/Linux.iso", "template": ["/x/linux.cfg"] } ], "menu_alias": [ { "image": "/Linux.iso", "alias": "My Linux" } ] }', (New-Object System.Text.UTF8Encoding($false)))
    $jBefore = Get-Content (Join-Path $vt5 'ventoy\ventoy.json') -Raw
    $run5 = { param($iso) $ErrorActionPreference = 'Continue'; $o = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Usb $vt5 -VentoyIso $iso -SkipPinget -DeploySource $dcopy -DriversDir $drv 2>&1 | Out-String; [pscustomobject]@{ Code = $LASTEXITCODE; Out = $o } }
    $rLin = & $run5 '/Linux.iso'; $rBad = & $run5 '/Broken.iso'
    $untouched = ((Get-Content (Join-Path $vt5 'ventoy\ventoy.json') -Raw) -eq $jBefore) -and -not (Test-Path (Join-Path $vt5 'Deploy')) -and -not (Test-Path (Join-Path $vt5 'ventoy\w11ppi'))
    $rA = & $run5 '/A.iso'; $rB = & $run5 '/B.iso'
    $vj5 = Get-Content (Join-Path $vt5 'ventoy\ventoy.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $ours5 = @(Get-VentoyAnswerFileImages (Join-Path $vt5 'ventoy\ventoy.json'))
    $aliasA = @(@($vj5.menu_alias) | Where-Object { $_.image -eq '/A.iso' }).Count
    $linKept = (@(@($vj5.auto_install) | Where-Object { $_.image -eq '/Linux.iso' -and @($_.template)[0] -eq '/x/linux.cfg' }).Count -eq 1) -and (@(@($vj5.menu_alias) | Where-Object { $_.image -eq '/Linux.iso' -and $_.alias -eq 'My Linux' }).Count -eq 1)
    $fl = @{}; foreach ($i in @(Get-VentoyIsos $vt5)) { $fl[$i.Path] = '{0}/{1}' -f $(if ($null -eq $i.IsWindows) { 'null' } else { $i.IsWindows }), $i.HasAnswerFile }
    $flagsOk = $fl['/A.iso'] -eq 'True/False' -and $fl['/B.iso'] -eq 'True/True' -and $fl['/Linux.iso'] -eq 'False/False' -and $fl['/Broken.iso'] -eq 'null/False'
    $man5 = Get-Content (Join-Path $vt5 'w11ppi-manifest.txt') -Raw
    $isoOk = ($rLin.Code -ne 0) -and ($rLin.Out -match 'not a Windows installer') -and ($rBad.Code -ne 0) -and ($rBad.Out -match 'could not be opened') -and $untouched `
        -and ($rA.Code -eq 0) -and ($rB.Code -eq 0) -and ($rB.Out -match 'Took the W11PPI answer file off /A\.iso') -and ($ours5.Count -eq 1) -and ($ours5[0] -eq '/B.iso') -and ($aliasA -eq 0) -and $linKept -and $flagsOk `
        -and ($man5 -match '/B\.iso \(Windows installer, has the W11PPI answer file\)') -and ($man5 -match '/Linux\.iso \(not a Windows installer\)')
    if (-not $isoOk) { $fail++; Write-Host "Ventoy ISO checks: linuxRefused=$($rLin.Code -ne 0) brokenRefused=$($rBad.Code -ne 0) untouched=$untouched buildA=$($rA.Code) buildB=$($rB.Code) answerFileOn=[$($ours5 -join ',')] aliasLeftOnA=$aliasA otherToolKept=$linKept flags=[$(($fl.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' ')]"; ($rB.Out -split "`n" | Select-Object -Last 6) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok usb      Ventoy ISOs: Linux and damaged ISOs refused (stick untouched), answer file moves to one ISO only, other tools'' entries kept, ISOs flagged in the list and manifest' }
    # -Preset: the chosen exported script (and only it) ends up in Presets\default on the stick; none empties it; unset leaves it as in the project; unknown name refused
    foreach ($p in 'default', 'spare') { New-Item -ItemType Directory -Force -Path (Join-Path $dcopy "Presets\$p") | Out-Null }
    Set-Content (Join-Path $dcopy 'Presets\default\Run-old.ps1') "`$InitialPassword = ''"
    Set-Content (Join-Path $dcopy 'Presets\default\Run-old.cmd') 'x'
    Set-Content (Join-Path $dcopy 'Presets\spare\Run-media.ps1') "`$InitialPassword = 'secret'"
    Set-Content (Join-Path $dcopy 'Presets\spare\Run-media.cmd') 'x'
    $runB = { param($pre, $dest) $ErrorActionPreference = 'Continue'; $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'Tools\Build-Usb.ps1'), '-Out', $dest, '-SkipPinget', '-DeploySource', $dcopy, '-DriversDir', $drv); if ($pre) { $a += @('-Preset', $pre) }; $o = & powershell.exe @a 2>&1 | Out-String; [pscustomobject]@{ Code = $LASTEXITCODE; Out = $o } }
    $r0 = & $runB '' (Join-Path $bt 'p0'); $r1 = & $runB 'media' (Join-Path $bt 'p1'); $r2 = & $runB 'none' (Join-Path $bt 'p2'); $r3 = & $runB 'nosuch' (Join-Path $bt 'p3')
    $names = { param($d) (@(Get-ChildItem (Join-Path $d 'sources\$OEM$\$1\Deploy\Presets\default') -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) | Sort-Object) -join ',' }
    $unset = & $names (Join-Path $bt 'p0'); $chosen = & $names (Join-Path $bt 'p1'); $none = & $names (Join-Path $bt 'p2')
    $presetOk = ($r0.Code -eq 0) -and ($unset -eq 'Run-old.cmd,Run-old.ps1') -and ($r1.Code -eq 0) -and ($chosen -eq 'Run-media.cmd,Run-media.ps1') -and ($r1.Out -match 'PLAIN TEXT') `
        -and ($r2.Code -eq 0) -and ($none -eq '') -and ($r3.Code -ne 0) -and ($r3.Out -match 'no exported script called') -and -not (Test-Path (Join-Path $bt 'p1\sources\$OEM$\$1\Deploy\Presets\spare\Run-media.ps1'))
    if (-not $presetOk) { $fail++; Write-Host "Build-Usb -Preset: unset='$unset' chosen='$chosen' none='$none' codes=$($r0.Code)/$($r1.Code)/$($r2.Code)/$($r3.Code)"; ($r1.Out -split "`n" | Select-Object -Last 5) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok usb      -Preset: the chosen script (alone) runs by itself on the stick, none empties it, unset keeps the project default, unknown refused' }
    # a folder called Deploy that is not ours is never overwritten
    $vt2 = Join-Path $bt 'ventoystick2'
    New-Item -ItemType Directory -Force -Path (Join-Path $vt2 'ventoy'), (Join-Path $vt2 'Deploy') | Out-Null
    Copy-Item $winIso (Join-Path $vt2 'Win11.iso'); Set-Content (Join-Path $vt2 'Deploy\precious.txt') 'mine'
    $ErrorActionPreference = 'Continue'
    $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Usb $vt2 -SkipPinget -DeploySource $dcopy -DriversDir $drv 2>&1
    $v3 = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    $safe = ($v3 -ne 0) -and (Test-Path (Join-Path $vt2 'Deploy\precious.txt')) -and -not (Test-Path (Join-Path $vt2 'Deploy\Start-Wizard.ps1'))
    if (-not ($vOk -and $safe)) { $fail++; Write-Host "Ventoy: pickRequiredWhenSeveral=$($ambigCode -ne 0) build1=$v1 build2=$v2 oneEntry=$($mine.Count) otherEntryKept=$($other.Count) otherSettingsKept=$($vj.control[0].VTOY_DEFAULT_SEARCH_ROOT) bak=$(Test-Path (Join-Path $vt 'ventoy\ventoy.json.bak')) noBom=$noBom deployAtRoot=$(Test-Path (Join-Path $vt 'Deploy\Start-Wizard.ps1')) foreignDeployProtected=$safe" } else { Write-Host 'ok usb      Ventoy stick: one auto_install entry for the chosen ISO, other settings kept, Deploy at the root, a foreign Deploy folder protected' }
    # New-UsbStick.ps1 -Plan with a stand-in disk: a Windows ISO is planned, a Linux ISO and a fixed disk are refused, nothing is written
    $nus = Join-Path $root 'Tools\New-UsbStick.ps1'
    $p1 = & $nus -Plan -Disk 7 -Iso $winIso -TestDisk (& $mkD 'USB' $false $false 32) 6>&1 | Out-String; $c1 = $LASTEXITCODE
    $p2 = & $nus -Plan -Disk 7 -Iso $linIso -TestDisk (& $mkD 'USB' $false $false 32) 6>&1 | Out-String; $c2 = $LASTEXITCODE
    $p3 = & $nus -Plan -Disk 7 -Iso $winIso -TestDisk (& $mkD 'SATA' $false $false 500) 6>&1 | Out-String; $c3 = $LASTEXITCODE
    $npBad = @()
    if ($c1 -ne 0 -or $p1 -notmatch 'W11PPI - install Windows' -or $p1 -notmatch '(?m)^\s+win\s+<-' -or $p1 -notmatch 'Plan only') { $npBad += "a Windows ISO is not planned (exit $c1)" }
    if ($c2 -eq 0 -or $p2 -notmatch 'not a Windows installer') { $npBad += 'a Linux ISO was not refused' }
    if ($c3 -eq 0 -or $p3 -notmatch 'not a USB disk') { $npBad += 'a SATA disk was not refused' }
    # -RescuePe (Ianitor's WinPE as the shared WinPE): the menu line says Ianitor; a missing WIM is refused
    $rpWim = Join-Path $bt 'rescue-test.wim'; [IO.File]::WriteAllText($rpWim, 'not a real wim')
    $p4 = & $nus -Plan -Disk 7 -Iso $winIso -RescuePe $rpWim -TestDisk (& $mkD 'USB' $false $false 32) 6>&1 | Out-String; $c4 = $LASTEXITCODE
    $p5 = & $nus -Plan -Disk 7 -Iso $winIso -RescuePe (Join-Path $bt 'no-such.wim') -TestDisk (& $mkD 'USB' $false $false 32) 6>&1 | Out-String; $c5 = $LASTEXITCODE
    if ($c4 -ne 0 -or $p4 -notmatch 'IANITOR - WindowsPE Rescue disk and Pre-Installer' -or $p4 -notmatch 'rescue WinPE') { $npBad += "-RescuePe is not planned with the Ianitor line (exit $c4)" }
    if ($c5 -eq 0 -or $p5 -notmatch 'no WIM file') { $npBad += '-RescuePe with a missing WIM was not refused' }
    if ($npBad.Count) { $fail++; Write-Host ('New-UsbStick -Plan: ' + ($npBad -join '; ')) } else { Write-Host 'ok stick    New-UsbStick -Plan: a Windows ISO is planned; a Linux ISO and a SATA disk are refused; -RescuePe gives the Ianitor line, a missing WIM is refused' }
    $planDir = Join-Path $bt 'plan-only'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out $planDir -Plan -SkipPinget -DeploySource $dcopy -DriversDir $drv 2>&1 | Out-Null
    if (Test-Path $planDir) { $fail++; Write-Host 'Build-Usb: -Plan created something' } else { Write-Host 'ok usb      -Plan changes nothing' }
    $nostick = Join-Path $bt 'notastick'
    New-Item -ItemType Directory -Force -Path $nostick | Out-Null
    $nsOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Usb $nostick -SkipPinget 2>&1 | Out-String
    # a stick without Windows on it is refused with the Rufus hint (for a folder path -Usb behaves like a stick: the media check applies)
    if ($LASTEXITCODE -eq 0 -or $nsOut -notmatch 'Rufus') { $fail++; Write-Host 'Build-Usb: a target without a Windows installer must be refused with the Rufus hint' } else { Write-Host 'ok usb      no Windows installer on the target: refused, with the Rufus hint' }
    Remove-Item $bt -Recurse -Force -ErrorAction SilentlyContinue
}

# local groups are addressed by well-known SID, never by (translatable) name; the SIDs resolve on this Windows (read-only look)
$groupSrc = $engineSrc + (Get-Content (Join-Path $root 'Deploy\Access-Guard.ps1') -Raw)
$nameUse = @([regex]::Matches($groupSrc, "(?m)^[^#\r\n]*(Add|Get)-LocalGroupMember\s+-Group\s")).Count
$sidsOk = $true
foreach ($sid in 'S-1-5-32-544', 'S-1-5-32-545', 'S-1-5-32-555') { try { [void]@(Get-LocalGroupMember -SID $sid -ErrorAction Stop) } catch { if ($_.FullyQualifiedErrorId -notlike 'PrincipalNotFound*') { $sidsOk = $false; Write-Host "group SID $sid : $($_.Exception.Message)" } } }
$tg = $false; try { Add-ToLocalGroup 'S-1-5-32-545' '' } catch { $tg = $true }   # an empty member is a real error and must not be swallowed
if ($nameUse -gt 0 -or -not $sidsOk -or -not $tg) { $fail++; Write-Host "groups: $nameUse call(s) still use a group name, SIDs resolve=$sidsOk, errors thrown=$tg" } else { Write-Host 'ok engine   local groups are addressed by well-known SID; real errors are not swallowed' }

# the info panel draws on a wallpaper the user set by hand (and stops using an older saved one), keeps its own base when the
# current wallpaper is its own panel, and takes a new rotator picture; every run draws a real picture
$ic = (Join-Path $tmpRoot 'w11ppi-infobase-test')
Remove-Item $ic -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $ic 'cache') | Out-Null
Add-Type -AssemblyName System.Drawing
$mkimg = { param($path, $color) $b = New-Object System.Drawing.Bitmap(320, 200); $g = [System.Drawing.Graphics]::FromImage($b); $g.Clear($color); $g.Dispose(); $b.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $b.Dispose() }
& $mkimg (Join-Path $ic 'older.png') ([System.Drawing.Color]::DarkRed)
& $mkimg (Join-Path $ic 'mine.png') ([System.Drawing.Color]::SteelBlue)
& $mkimg (Join-Path $ic 'rotator.png') ([System.Drawing.Color]::SeaGreen)
Copy-Item (Join-Path $ic 'older.png') (Join-Path $ic 'cache\base.jpg')
$info = Join-Path $root 'Deploy\Show-Info.ps1'
$runInfo = { param($extra) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $info -Out (Join-Path $ic 'out.png') -CacheDir (Join-Path $ic 'cache') -ConfigPath (Join-Path $ic 'none.json') @extra 2>&1 | Out-Null }
$h = { param($p) (Get-FileHash $p -Algorithm SHA256).Hash }
& $runInfo @('-CurrentWallpaper', (Join-Path $ic 'mine.png'))
$adopted = (& $h (Join-Path $ic 'cache\base.jpg')) -eq (& $h (Join-Path $ic 'mine.png'))
$ours = Join-Path $ic 'cache\info-20260101000000.png'; Copy-Item (Join-Path $ic 'older.png') $ours
& $runInfo @('-CurrentWallpaper', $ours)
$kept = (& $h (Join-Path $ic 'cache\base.jpg')) -eq (& $h (Join-Path $ic 'mine.png'))
& $runInfo @('-Base', (Join-Path $ic 'rotator.png'))
$rot = (& $h (Join-Path $ic 'cache\base.jpg')) -eq (& $h (Join-Path $ic 'rotator.png')) -and -not (Test-Path (Join-Path $ic 'cache\base.source'))
$drawn = (Test-Path (Join-Path $ic 'out.png')) -and (Get-Item (Join-Path $ic 'out.png')).Length -gt 5000
if (-not ($adopted -and $kept -and $rot -and $drawn)) { $fail++; Write-Host "info panel base picture: adoptsManualWallpaper=$adopted keepsBaseWhenCurrentIsOurPanel=$kept takesRotatorPicture=$rot drawn=$drawn" } else { Write-Host 'ok overlay  panel adopts a wallpaper you set by hand, keeps its base otherwise, takes the rotator picture' }
Remove-Item $ic -Recurse -Force -ErrorAction SilentlyContinue

# the USB builder window: drives its four pages headless and builds into a temporary folder; renders its pages; and the deploy
# wizard still renders all its pages (both use the shared Save-PageSnapshots)
$gout = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Tools\Build-Usb-Gui.ps1') -SelfTest 2>&1 | Out-String
if ($LASTEXITCODE -ne 0 -or $gout -notmatch 'SELFTEST OK') { $fail++; Write-Host 'Build-Usb-Gui self-test failed:'; ($gout -split "`n" | Select-Object -Last 8) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok usb      the builder window runs through its four pages and builds' }
$snapA = (Join-Path $tmpRoot 'w11ppi-snap-usbgui'); $snapB = (Join-Path $tmpRoot 'w11ppi-snap-wizard')
Remove-Item $snapA, $snapB -Recurse -Force -ErrorAction SilentlyContinue
$snapOutA = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Tools\Build-Usb-Gui.ps1') -SnapshotDir $snapA -DemoStick 2>&1 | Out-String
$snapOutB = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Deploy\Start-Wizard.ps1') -DryRun -SnapshotDir $snapB -WorkDir (Join-Path $snapB 'work') 2>&1 | Out-String
$nA = @(Get-ChildItem $snapA -Filter '*.png' -ErrorAction SilentlyContinue | Where-Object { $_.Length -gt 5000 }).Count
$nB = @(Get-ChildItem $snapB -Filter '*.png' -ErrorAction SilentlyContinue | Where-Object { $_.Length -gt 5000 }).Count
if ($nA -ne 4 -or $nB -ne 7) { $fail++; Write-Host "page snapshots: builder window $nA of 4, deploy wizard $nB of 7" } else { Write-Host 'ok usb      page snapshots render for the builder window (4) and the deploy wizard (7)' }
# every button and every section heading has a drawn icon (the renderer lists the ones that found none, see Ui.ps1)
$noIcon = @([regex]::Matches($snapOutA + $snapOutB, 'NOICON: ([^\r\n]+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
if ($noIcon.Count) { $fail++; Write-Host ("icons: no icon for these buttons or headings (add a rule in Deploy\Wizard\Ui.ps1): " + ($noIcon -join ' | ')) } else { Write-Host 'ok look     every button and section heading of the builder and the wizard has an icon' }
Remove-Item $snapA, $snapB -Recurse -Force -ErrorAction SilentlyContinue

# Invoke-WithTimeout: exit code back, a raw argument string reaches the program, a program that runs too long is killed, and
# with -LogPath everything it printed (stdout, stderr) is in the log file, also after a kill
if (-not (Get-Command Invoke-WithTimeout -ErrorAction SilentlyContinue) -or -not (Get-Command Show-NewLogText -ErrorAction SilentlyContinue)) { $fail++; Write-Host 'engine: Invoke-WithTimeout or Show-NewLogText not found' }
else {
    $lg = (Join-Path $tmpRoot 'w11ppi-logtest\pkg.log')
    Remove-Item (Split-Path $lg) -Recurse -Force -ErrorAction SilentlyContinue
    $cl = Invoke-WithTimeout 'cmd.exe' @('/c', 'echo to-stdout & echo to-stderr 1>&2 & exit 3') 1 -LogPath $lg
    $logTxt = Get-Content $lg -Raw
    $lgOk = ($cl -eq 3) -and ($logTxt -match 'to-stdout') -and ($logTxt -match '--- stderr ---') -and ($logTxt -match 'to-stderr') -and -not (Test-Path ($lg + '.err'))
    $lg2 = (Join-Path $tmpRoot 'w11ppi-logtest\killed.log'); $k2 = $false
    try { [void](Invoke-WithTimeout 'cmd.exe' @('/c', 'echo before-kill & ping -n 30 127.0.0.1 >nul') 0 -LogPath $lg2) } catch { $k2 = ($_.Exception.Message -match 'did not finish') -and ($_.Exception.Message -match 'killed.log') }
    $lgOk = $lgOk -and $k2 -and (Test-Path $lg2)
    Remove-Item (Split-Path $lg) -Recurse -Force -ErrorAction SilentlyContinue
    if (-not $lgOk) { $fail++; Write-Host "Invoke-WithTimeout -LogPath: exit=$cl log has stdout and stderr and no leftover .err, kill message names the log: $lgOk" } else { Write-Host 'ok engine   installer output is saved per package (stdout and stderr), also when it is killed' }
    $t0 = Join-Path $tmpRoot 'w11ppi-timeout-test.txt'
    Remove-Item $t0 -ErrorAction SilentlyContinue
    $c1 = Invoke-WithTimeout 'cmd.exe' @('/c') 1 -ArgumentString "echo raw switches /S /D=C:\x > $t0 & exit 4"
    $raw = (Test-Path $t0) -and ((Get-Content $t0 -Raw) -match 'raw switches /S /D=C:\\x')
    Remove-Item $t0 -ErrorAction SilentlyContinue
    $killed = $false; $sw = [Diagnostics.Stopwatch]::StartNew()
    try { [void](Invoke-WithTimeout 'cmd.exe' @('/c', 'ping -n 30 127.0.0.1 >nul') 0) } catch { $killed = ($_.Exception.Message -match 'did not finish') }
    if ($c1 -ne 4 -or -not $raw -or -not $killed -or $sw.Elapsed.TotalSeconds -gt 10) { $fail++; Write-Host "Invoke-WithTimeout: exit=$c1 (want 4) rawString=$raw killedOnTimeout=$killed" } else { Write-Host 'ok engine   Invoke-WithTimeout: exit code, raw argument string, kill on timeout' }
}
$bareStart = @([regex]::Matches($engineSrc, '(?m)^[^#\r\n]*(Start-Process[^\r\n]*-Wait|Wait\s*=\s*\$true)')).Count
$bareCmd = @([regex]::Matches($engineSrc, '(?m)^[^#\r\n]*&\s*powershell\.exe[^\r\n]*-Command \$post')).Count
if ($bareStart -gt 0 -or $bareCmd -gt 0) { $fail++; Write-Host "engine: $bareStart installer(s) started with Start-Process -Wait and $bareCmd after-install command(s) run without the time limit" } else { Write-Host 'ok engine   local installers and after-install commands also obey the 5-minute rule' }

# Invoke-Native: a failing program must throw (with its output), a program that only writes to stderr must not
$ok1 = $true; try { [void](Invoke-Native 'cmd.exe' @('/c', 'exit 0')) } catch { $ok1 = $false }
$ok2 = $false; $msg2 = ''; try { [void](Invoke-Native 'cmd.exe' @('/c', 'echo boom & exit 5')) } catch { $ok2 = $true; $msg2 = $_.Exception.Message }
$ok3 = $true; try { [void](Invoke-Native 'cmd.exe' @('/c', 'echo only on stderr 1>&2 & exit 0')) } catch { $ok3 = $false }
$ok4 = $true; try { [void](Invoke-Native 'cmd.exe' @('/c', 'exit 3') @(0, 3)) } catch { $ok4 = $false }
if (-not $ok1 -or -not $ok2 -or $msg2 -notmatch 'exit code 5' -or $msg2 -notmatch 'boom' -or -not $ok3 -or -not $ok4) { $fail++; Write-Host "Invoke-Native misbehaves (ok0=$ok1 throws5=$ok2 msg='$msg2' stderr=$ok3 okcodes=$ok4)" } else { Write-Host 'ok engine   Invoke-Native throws on a failing program, with its output' }
$stillBare = @([regex]::Matches($engineSrc, '(?m)^\s*(powercfg\.exe|net\.exe|sc\.exe)\s')).Count
if ($stillBare -gt 0) { $fail++; Write-Host "engine: $stillBare bare powercfg/net/sc call(s) left in Start-Deploy.ps1: use Invoke-Native so a failure is seen" } else { Write-Host 'ok engine   no unchecked powercfg/net/sc calls in the engine' }

# event 41 and 6008 come in pairs seconds apart for ONE crash: they must count once (the real pairs seen on a laptop: 13 s apart)
. (Join-Path $root 'Deploy\Maintenance.ps1') -Job EventWatch   # dot-sourced: stops after its functions, nothing is written
if (-not (Get-Command Get-Incidents -ErrorAction SilentlyContinue)) { $fail++; Write-Host 'maintenance: Get-Incidents not found' }
else {
    $t0 = Get-Date '2026-10-02T08:12:39'
    $evs = @([pscustomobject]@{ TimeCreated = $t0 }, [pscustomobject]@{ TimeCreated = $t0.AddSeconds(13) },
             [pscustomobject]@{ TimeCreated = $t0.AddDays(3) }, [pscustomobject]@{ TimeCreated = $t0.AddDays(3).AddSeconds(9) })
    $inc = @(Get-Incidents $evs)
    if ($inc.Count -ne 2 -or $inc[0].TimeCreated -ne $t0.AddDays(3)) { $fail++; Write-Host ("maintenance: 4 events (2 pairs) should be 2 incidents, newest first; got {0}" -f $inc.Count) } else { Write-Host 'ok maint    paired events 41/6008 count as one incident' }
    if (@(Get-Incidents @()).Count -ne 0) { $fail++; Write-Host 'maintenance: no events should be no incidents' }
}

# the access guard can be paused (it then changes NOTHING), resumed, and told an account is gone on purpose
$gd = (Join-Path $tmpRoot 'w11ppi-guardpause-test')
Remove-Item $gd -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $gd | Out-Null
$gcfg = Join-Path $gd 'access-guard.json'
([pscustomobject]@{ users = @([pscustomobject]@{ name = 'nobody-w11ppi-test'; admin = $true }, [pscustomobject]@{ name = 'keep-me'; admin = $false }); allowed_from = @('LocalSubnet'); nla = $true; lockout_off = $false; password_never_expires = $false } | ConvertTo-Json -Depth 5) | Set-Content $gcfg
$gscript = Join-Path $root 'Deploy\Access-Guard.ps1'
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $gscript -ConfigPath $gcfg -Pause 2h
$pf = Join-Path $gd 'access-guard.pause'
$pausedOk = (Test-Path $pf) -and ([datetime](Get-Content $pf -Raw).Trim() -gt (Get-Date).AddHours(1)) -and ([datetime](Get-Content $pf -Raw).Trim() -lt (Get-Date).AddHours(3))
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $gscript -ConfigPath $gcfg    # a real (not -Check) run while paused: it must stop before touching anything
$st = Get-Content (Join-Path $gd 'access-guard.status.json') -Raw | ConvertFrom-Json
$noChange = ($st.paused -eq $true) -and ($st.changes -eq 0)
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $gscript -ConfigPath $gcfg -Forget 'nobody-w11ppi-test'
$forgot = (@((Get-Content $gcfg -Raw | ConvertFrom-Json).users | ForEach-Object { $_.name }) -join ',') -eq 'keep-me'
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $gscript -ConfigPath $gcfg -Resume
$resumed = -not (Test-Path $pf)
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $gscript -ConfigPath $gcfg -Pause '99d'
$capped = ([datetime](Get-Content $pf -Raw).Trim() -lt (Get-Date).AddDays(8))
if (-not ($pausedOk -and $noChange -and $forgot -and $resumed -and $capped)) { $fail++; Write-Host "access guard pause: paused=$pausedOk idle=$noChange forget=$forgot resume=$resumed capped=$capped" } else { Write-Host 'ok guard    pause stops all repairs, resume and forget work, a pause is capped at 7 days' }
Remove-Item $gd -Recurse -Force -ErrorAction SilentlyContinue

# the access guard compares firewall addresses the way Windows reads them back (100.64.0.0/10 comes back as 100.64.0.0/255.192.0.0)
if (-not (Test-Path (Join-Path $root 'Deploy\Firewall-Lib.ps1'))) { $fail++; Write-Host 'guard: Deploy\Firewall-Lib.ps1 not found' }
else {
    . (Join-Path $root 'Deploy\Firewall-Lib.ps1')
    $cases = @{ '100.64.0.0/10' = '100.64.0.0/255.192.0.0'; '192.168.1.0/24' = '192.168.1.0/255.255.255.0'; '10.0.0.0/8' = '10.0.0.0/255.0.0.0'; '127.0.0.0/255.0.0.0' = '127.0.0.0/255.0.0.0'; 'LocalSubnet' = 'LocalSubnet'; 'Any' = 'Any'; 'fe80::/64' = 'fe80::/64'; '10.1.2.3' = '10.1.2.3' }
    $badc = @($cases.Keys | Where-Object { (ConvertTo-FirewallAddress $_) -ne $cases[$_] })
    if ($badc.Count) { $fail++; Write-Host ('guard: address normalisation wrong for: ' + ($badc -join ', ')) } else { Write-Host 'ok guard    firewall addresses compare the way Windows reads them' }
}

# the deploy account is locked down by the wizard (before anything else) and by the engine; both go through one shared function
$wizSrc = Get-Content (Join-Path $root 'Deploy\Start-Wizard.ps1') -Raw
$commonSrc = Get-Content (Join-Path $root 'Deploy\Common.ps1') -Raw
if ($wizSrc -notmatch 'Protect-TempAccount' -or $engineSrc -notmatch 'Protect-TempAccount' -or $commonSrc -notmatch 'SeDenyNetworkLogonRight' -or $commonSrc -notmatch 'SeDenyRemoteInteractiveLogonRight' -or $commonSrc -notmatch '-AccountExpires') { $fail++; Write-Host 'the deploy account is not locked down (remote logon denied + expiry) in both wizard and engine' }
else { Write-Host 'ok account  deploy account: remote logon denied and expires (wizard and engine)' }
if (-not ($log -match 'lock down the deploy account')) { $fail++; Write-Host 'engine: no lock-down step for the deploy account in the dry run' } else { Write-Host 'ok engine   lock-down step for the deploy account' }

# the resume command line must carry the chosen config and work folder (and be run by an elevated task, not a Run key)
if (-not (Get-Command Get-ResumeArguments -ErrorAction SilentlyContinue)) { $fail++; Write-Host 'engine: Get-ResumeArguments not found' }
else {
    $ConfigPath = 'C:\x\config.chosen.json'; $WorkDir = 'C:\x\work'; $EnginePath = 'C:\x\Start-Deploy.ps1'
    $ra = Get-ResumeArguments
    if ($ra -notmatch '-ConfigPath "C:\\x\\config.chosen.json"' -or $ra -notmatch '-WorkDir "C:\\x\\work"' -or $ra -notmatch '-File "C:\\x\\Start-Deploy.ps1"') { $fail++; Write-Host "engine: the resume command line lacks config or work folder: $ra" } else { Write-Host 'ok engine   resume command line carries config and work folder' }
}
if ($engineSrc -notmatch '-RunLevel Highest' -or $engineSrc -match 'Set-ItemProperty -Path \$RunKeyPath') { $fail++; Write-Host 'engine: the resume must be an elevated scheduled task, not a Run key' } else { Write-Host 'ok engine   resume is an elevated scheduled task' }

# every Windows zone id in the IANA table must exist on Windows (catches typos)
. (Join-Path $root 'Deploy\Common.ps1')
$known = @([TimeZoneInfo]::GetSystemTimeZones() | ForEach-Object { $_.Id })
if ($script:IanaToWindows.Count -lt 40) { $fail++; Write-Host 'time zone table did not load' }
$badZ = @($script:IanaToWindows.Values | Sort-Object -Unique | Where-Object { $known -notcontains $_ })
if ($badZ.Count -gt 0) { $fail++; Write-Host ("time zone table has unknown Windows ids: " + ($badZ -join ', ')) } else { Write-Host 'ok timezone IANA table ids exist' }

# every package a profile names must exist in the software list (catches typos)
$cfgAll = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
Import-Catalog $cfgAll (Join-Path $root 'Deploy')
$allIds = @($cfgAll.software.PSObject.Properties | ForEach-Object { @($_.Value) } | ForEach-Object { $_.id })
$licOf = @{}   # id -> licence, for the open-source-alternative rule below
foreach ($pp in @($cfgAll.software.PSObject.Properties | ForEach-Object { @($_.Value) })) { $licOf[[string]$pp.id] = [string]$pp.license }

# Python never comes from Chocolatey (settled 6 Dec 2026): no Python package has a choco id or uses choco as its method
$pyChoco = @($cfgAll.software.PSObject.Properties | ForEach-Object { @($_.Value) } | Where-Object { ([string]$_.id) -match '^python' -and ($_.manager -eq 'choco' -or (Get-Opt (Get-Opt $_ 'sources' $null) 'choco' $null)) } | ForEach-Object { $_.id })
if ($pyChoco.Count) { $fail++; Write-Host ('packs: Python must not come from Chocolatey: ' + ($pyChoco -join ', ')) } else { Write-Host 'ok packs    no Python package has a Chocolatey id' }

# every pack is well formed: known manager, an id and a name, unique ids, and depends_on that points at a real package
$packProblems = @()
$seen = @{}
foreach ($f in @(Get-ChildItem (Join-Path $root 'Deploy\Packs') -Filter '*.json' | Where-Object { $_.Name -notlike '_*' })) {
    $pk = Get-Content $f.FullName -Raw | ConvertFrom-Json
    if (-not $pk.category) { $packProblems += "$($f.Name): no category" }
    foreach ($p in @($pk.packages)) {
        if (@('pinget', 'choco', 'scoop', 'local', 'command') -notcontains $p.manager) { $packProblems += "$($f.Name): $($p.id) has manager '$($p.manager)'" }
        if (-not $p.id -or -not $p.name) { $packProblems += "$($f.Name): a package without id or name" }
        if ($p.PSObject.Properties['tier'] -and @('core', 'optional', 'heavy') -notcontains $p.tier) { $packProblems += "$($f.Name): $($p.id) has tier '$($p.tier)' (core, optional or heavy)" }
        if (-not $p.genre -or -not ([string]$p.genre).Trim()) { $packProblems += "$($f.Name): $($p.id) has no genre (the Software page groups by it)" }
        $lic = ([string]$p.license).Trim()
        if (-not $lic) { $packProblems += "$($f.Name): $($p.id) has no license (an SPDX id, public-domain, freeware or proprietary)" }
        elseif ($lic -notmatch '^[A-Za-z0-9][A-Za-z0-9.+-]*$') { $packProblems += "$($f.Name): $($p.id) has license '$lic' (one token: an SPDX id such as MIT or GPL-3.0-or-later, public-domain, freeware or proprietary)" }
        if ($lic -and -not (Test-OpenLicense $lic)) {   # a closed program names an open-source alternative from the catalog, or says there is none and why
            $alt = ([string]$p.open_alternative).Trim()
            if (-not $alt) { $packProblems += "$($f.Name): $($p.id) is $lic and names no open_alternative (a catalog id, or none with a license_note)" }
            elseif ($alt -eq 'none') { if (-not $p.license_note) { $packProblems += "$($f.Name): $($p.id) says no open alternative exists but gives no license_note about it" } }
            elseif ($allIds -notcontains $alt) { $packProblems += "$($f.Name): $($p.id) names open_alternative '$alt', which is not in the catalog" }
            elseif (-not (Test-OpenLicense $licOf[$alt])) { $packProblems += "$($f.Name): $($p.id) names open_alternative '$alt', which is not open source itself" }
        }
        if ($seen.ContainsKey($p.id)) { $packProblems += "$($f.Name): id $($p.id) is also in $($seen[$p.id])" }
        $seen[$p.id] = $f.Name
        foreach ($d in @($p.depends_on)) { if ($d -and $allIds -notcontains $d) { $packProblems += "$($f.Name): $($p.id) depends on unknown '$d'" } }
    }
}
if ($packProblems.Count -gt 0) { $fail++; Write-Host ('pack problems: ' + ($packProblems -join '; ')) } else { Write-Host ('ok packs    {0} packages, all well formed' -f $allIds.Count) }
$badP = @()
foreach ($p in @($cfgAll.profiles)) { foreach ($i in @($p.packages)) { if ($allIds -notcontains $i) { $badP += ('{0}: {1}' -f $p.name, $i) } } }
if ($badP.Count -gt 0) { $fail++; Write-Host ('profiles name unknown packages: ' + ($badP -join '; ')) } else { Write-Host 'ok profiles only name packages that exist' }

# hardening items: well formed, unique ids, known types and the fields each type needs
. (Join-Path $root 'Deploy\Hardening-Lib.ps1')
$hItems = @(Get-HardeningItems (Join-Path $root 'Deploy'))
$hBad = @(); $hSeen = @{}; $hTargets = @{}
$hNeeds = @{ nic_property = @('name', 'value'); nic_power_mgmt = @('value'); powercfg = @('subgroup', 'setting', 'value'); registry = @('path', 'name', 'value'); task_state = @('taskpath', 'taskname', 'value'); service_start = @('service', 'value'); service_recovery = @('service', 'value'); defender_exclusion = @('paths', 'value'); maintenance_task = @('taskname', 'job', 'schedule', 'value'); event_log_size = @('log', 'value'); event_log_channel = @('log', 'value'); pagefile = @('value'); system_restore = @('value'); windows_feature = @('features', 'value'); defender_preference = @('name', 'value'); asr_rule = @('rule', 'value'); smb_server = @('name', 'value'); security_state = @('name', 'value') }
foreach ($i in $hItems) {
    if ($hSeen.ContainsKey($i.id)) { $hBad += "duplicate id $($i.id)" }
    $hSeen[$i.id] = $true
    if (-not $hNeeds.ContainsKey($i.type)) { $hBad += "$($i.id): unknown type $($i.type)"; continue }
    foreach ($f in $hNeeds[$i.type]) { if ($null -eq $i.$f) { $hBad += "$($i.id): missing $f" } }
    if (-not $i.desc) { $hBad += "$($i.id): no desc" }
    # one owner per setting: the fields that say WHAT an item changes (not to what) must be unique
    $target = "$($i.type)|" + (@(@('path', 'name', 'subgroup', 'setting', 'taskpath', 'taskname', 'service', 'log', 'rule', 'paths', 'features') | ForEach-Object { [string]$i.$_ }) -join '|')
    if ($hTargets.ContainsKey($target)) { $hBad += "$($i.id): changes the same setting as $($hTargets[$target])" }
    $hTargets[$target] = $i.id
}
if ($hBad.Count -gt 0 -or $hItems.Count -lt 5) { $fail++; Write-Host ('hardening items: ' + ($hBad -join '; ') + " ($($hItems.Count) items)") } else { Write-Host ('ok hardening {0} items, all well formed' -f $hItems.Count) }

# Hardening.ps1 -Check is read-only and must work (no admin, any adapter)
$hOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Hardening.ps1') -Check 2>&1 | ForEach-Object { "$_" }
if ($LASTEXITCODE -ne 0 -or -not ($hOut -match 'fast-startup-off')) { $fail++; Write-Host 'Hardening.ps1 -Check failed:'; $hOut | Select-Object -First 8 | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok hardening -Check runs and lists every item' }

$hSec = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Hardening.ps1') -Check -Goal security 2>&1 | ForEach-Object { "$_" }
if ($LASTEXITCODE -ne 0 -or -not ($hSec -match '^defender-pua ') -or -not ($hSec -match '^check-bitlocker ') -or ($hSec -match '^(sleep-never|smartscreen-off) ')) { $fail++; Write-Host 'Hardening.ps1 -Check -Goal security must list the security items and nothing made for the server:'; $hSec | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok hardening -Goal security leaves the always-on machine settings out' }

# Access-Guard.ps1 -Check reports, changes nothing, and notices a missing account
$gdir = (Join-Path $tmpRoot 'w11ppi-guard-test')
Remove-Item $gdir -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $gdir | Out-Null
([pscustomobject]@{ users = @([pscustomobject]@{ name = 'no-such-user-w11ppi-test'; admin = $true }); allowed_from = @('LocalSubnet'); nla = $true; lockout_off = $true; password_never_expires = $true } | ConvertTo-Json -Depth 4) | Set-Content (Join-Path $gdir 'access-guard.json') -Encoding ASCII
$gOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Access-Guard.ps1') -Check -ConfigPath (Join-Path $gdir 'access-guard.json') 2>&1 | ForEach-Object { "$_" }
if ($LASTEXITCODE -ne 0 -or -not ($gOut -match 'no-such-user-w11ppi-test does not exist') -or -not ($gOut -match 'done:') -or (Test-Path (Join-Path $gdir 'access-guard.log'))) { $fail++; Write-Host 'Access-Guard.ps1 -Check misbehaved:'; $gOut | Select-Object -First 8 | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok guard    -Check reports without changing anything' }
Remove-Item $gdir -Recurse -Force -ErrorAction SilentlyContinue

# account picture resizing (image work only, no account or registry)
. (Join-Path $root 'Deploy\Common.ps1')
Add-Type -AssemblyName System.Drawing
$pdir = (Join-Path $tmpRoot 'w11ppi-picture-test')
Remove-Item $pdir -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $pdir | Out-Null
$bm = New-Object System.Drawing.Bitmap(300, 200)
$bm.Save((Join-Path $pdir 'src.png'), [System.Drawing.Imaging.ImageFormat]::Png)
$bm.Dispose()
$pf = New-AccountPictureFiles -Source (Join-Path $pdir 'src.png') -OutDir (Join-Path $pdir 'out')
$bad = 0
foreach ($size in $pf.Keys) {
    $im = [System.Drawing.Image]::FromFile($pf[$size])
    if ($im.Width -ne $size -or $im.Height -ne $size) { $bad++ }
    $im.Dispose()
}
if ($pf.Count -ne 8 -or $bad -gt 0) { $fail++; Write-Host "account picture sizes wrong ($($pf.Count) files, $bad off)" } else { Write-Host 'ok picture  8 square sizes' }
Remove-Item $pdir -Recurse -Force -ErrorAction SilentlyContinue

# ===== F-01: the deploy must never leave the machine without a working administrator (tests below use a temp folder of their own)
. (Join-Path $root 'Deploy\Common.ps1')

# user names: the deploy account, the built-in accounts and this computer's name are refused, ordinary names pass
$reserved = @('deploy-tmp', 'PC-ONE')
$badNames = @('deploy-tmp', 'Deploy-TMP', 'Administrator', 'administrator', 'Guest', 'DefaultAccount', 'pc-one', 'bad name!', '', '.hidden', 'ends.', ('x' * 21))
$goodNames = @('alice', 'Bob_2', 'a-b.c')
$wrongNames = @($badNames | Where-Object { -not (Get-Command Test-UserName -ErrorAction SilentlyContinue) -or -not (Test-UserName $_ $reserved) })
$wrongNames += @($goodNames | Where-Object { (Get-Command Test-UserName -ErrorAction SilentlyContinue) -and (Test-UserName $_ $reserved) })
if (-not (Get-Command Test-UserName -ErrorAction SilentlyContinue) -or $wrongNames.Count) { $fail++; Write-Host ("user names: wrong verdict for: '{0}'" -f ($wrongNames -join "', '")) } else { Write-Host 'ok accounts user names: deploy account, built-ins and the computer name are refused, ordinary names pass' }

# the gate in front of the removal of the deploy account: another enabled administrator with a password must exist
$mkAdmin = { param($n, $enabled = $true, $pw = $true, $expired = $false) [pscustomobject]@{ Name = $n; Enabled = $enabled; PasswordSet = $pw; Expired = $expired } }
$gateCases = @(
    @{ n = 'only the deploy account';              acc = @(& $mkAdmin 'deploy-tmp');                                               want = $false },
    @{ n = 'other admin disabled';                 acc = @((& $mkAdmin 'deploy-tmp'), (& $mkAdmin 'alice' $false));                 want = $false },
    @{ n = 'other admin without a password set';   acc = @((& $mkAdmin 'deploy-tmp'), (& $mkAdmin 'alice' $true $false));           want = $false },
    @{ n = 'other admin expired';                  acc = @((& $mkAdmin 'deploy-tmp'), (& $mkAdmin 'alice' $true $true $true));      want = $false },
    @{ n = 'no administrators at all';             acc = @();                                                                      want = $false },
    @{ n = 'a good other admin';                   acc = @((& $mkAdmin 'deploy-tmp'), (& $mkAdmin 'alice'));                        want = $true },
    @{ n = 'good admin, name in other case';       acc = @((& $mkAdmin 'DEPLOY-TMP'), (& $mkAdmin 'Alice'));                        want = $true },
    @{ n = 'deploy account is not an admin any more'; acc = @(& $mkAdmin 'alice');                                                  want = $true }
)
$haveGate = [bool](Get-Command Test-TempAccountRemovable -ErrorAction SilentlyContinue)
$gateWrong = @($gateCases | Where-Object { -not $haveGate -or (Test-TempAccountRemovable 'deploy-tmp' -Accounts $_.acc).Safe -ne $_.want } | ForEach-Object { $_.n })
$gateBoom = $haveGate -and -not (Test-TempAccountRemovable 'deploy-tmp' -Query { throw 'boom' }).Safe -and ((Test-TempAccountRemovable 'deploy-tmp' -Query { throw 'boom' }).Reason -match 'boom')
if (-not $haveGate -or $gateWrong.Count -or -not $gateBoom) { $fail++; Write-Host ("deploy account removal gate: wrong for: '{0}'; a failing admin query must block the removal and say why: $gateBoom" -f ($gateWrong -join "', '")) } else { Write-Host 'ok accounts the deploy account is only removable when another enabled admin with a password exists (a failed check blocks it)' }

$realGate = Test-TempAccountRemovable 'no-such-deploy-account-w11ppi-test'   # reads this machine's Administrators group, changes nothing
if ($realGate.Safe -isnot [bool] -or $realGate.Reason -match 'could not read') { $fail++; Write-Host "deploy account removal gate: reading the real Administrators group failed: $($realGate.Reason)" } else { Write-Host 'ok accounts the gate can read this machine''s Administrators group' }

# the engine (dry run): a user called like the deploy account, a built-in account or this computer is refused and listed, the others still go ahead
$f01cfg = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
$f01cfg.users = @(
    [pscustomobject]@{ name = 'deploy-tmp'; admin = $true; password = 'prompt' },
    [pscustomobject]@{ name = 'Administrator'; admin = $true; password = 'prompt' },
    [pscustomobject]@{ name = $env:COMPUTERNAME; admin = $true; password = 'prompt' },
    [pscustomobject]@{ name = 'alice'; admin = $true; password = 'prompt' })
$f01cfgPath = Join-Path $tmpRoot 'f01-config.json'
$f01cfg | ConvertTo-Json -Depth 10 | Set-Content -Path $f01cfgPath -Encoding ASCII
$f01out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $f01cfgPath -WorkDir (Join-Path $tmpRoot 'f01-work') 2>&1 | Out-String
$f01ok = ($f01out -match 'create local user alice') -and ($f01out -notmatch 'create local user deploy-tmp') -and ($f01out -notmatch 'create local user Administrator') -and ($f01out -notmatch ('create local user ' + [regex]::Escape($env:COMPUTERNAME))) `
    -and ($f01out -match '\[ERROR\][^\r\n]*deploy-tmp') -and ($f01out -match '3 problem\(s\)') -and ($f01out -notmatch 'finished without problems')
if (-not $f01ok) { $fail++; Write-Host 'engine: a user name that collides with the deploy account, a built-in account or the computer was not refused and listed'; ($f01out -split "`n" | Select-Object -First 14) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok engine   users called like the deploy account, a built-in account or the computer are refused and listed' }
# ===== end F-01

# ===== F-05: safe defaults for someone who just clicks through; the access guard reports by default and repairs only when opted in
. (Join-Path $root 'Deploy\Common.ps1')
$f05run = {   # the engine, dry run, on config.json with one edit; returns its log text
    param($edit)
    $c = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
    if ($edit) { & $edit $c }
    $p = Join-Path $tmpRoot ('f05-' + [guid]::NewGuid().ToString('N') + '.json')
    $c | ConvertTo-Json -Depth 10 | Set-Content -Path $p -Encoding ASCII
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $p -WorkDir (Join-Path $tmpRoot ('w-' + [guid]::NewGuid().ToString('N'))) 2>&1 | Out-String
}
$d0 = & $f05run $null
$defOk = ($d0 -notmatch 'enable Remote Desktop') -and ($d0 -match 'account lockout threshold 10') -and ($d0 -notmatch 'maximum password age unlimited') -and ($d0 -notmatch 'password never expires for')
if (-not $defOk) { $fail++; Write-Host 'defaults: a plain config.json must leave Remote Desktop off, set an account lockout threshold of 10 and not switch password expiry off'; ($d0 -split "`n" | Select-String 'Remote Desktop|lockout|password' | Select-Object -First 6) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok defaults Remote Desktop off, lockout threshold 10, passwords expire as Windows decides' }
$d1 = & $f05run { param($c) $c.settings.rdp.enabled = $true }
$d1ok = ($d1 -match 'enable Remote Desktop') -and ($d1 -match 'access guard in report-only mode') -and ($d1 -notmatch 'no idle, disconnect or connection time limits')
if (-not $d1ok) { $fail++; Write-Host 'defaults: with Remote Desktop switched on the access guard must be report-only and sessions keep Windows time limits'; ($d1 -split "`n" | Select-String 'guard|time limits' | Select-Object -First 4) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok defaults access guard is report-only and sessions time out as Windows decides unless asked' }
$modes = @(@{ v = 'repair'; want = 'access guard in repair mode' }, @{ v = $true; want = 'access guard in repair mode' }, @{ v = 'report'; want = 'access guard in report-only mode' }, @{ v = $false; want = 'access guard is off' }, @{ v = 'nonsense'; want = 'access guard in report-only mode' })
$badModes = @()
foreach ($mc in $modes) {
    $dm = & $f05run { param($c) $c.settings.rdp.enabled = $true; Set-Prop $c.settings.rdp 'access_guard' $mc.v }
    if ($dm -notmatch [regex]::Escape($mc.want)) { $badModes += ("{0} -> expected '{1}'" -f $mc.v, $mc.want) }
}
if ($badModes.Count) { $fail++; Write-Host ('access guard mode from config: ' + ($badModes -join '; ')) } else { Write-Host 'ok guard    config mode: repair (or true) repairs, report and unknown values only report, false is off' }
$dl0 = & $f05run { param($c) Set-Prop $c.settings 'disable_account_lockout' $true }
$dl5 = & $f05run { param($c) Set-Prop $c.settings 'account_lockout_threshold' 5 }
if ($dl0 -notmatch 'account lockout threshold 0\b' -or $dl5 -notmatch 'account lockout threshold 5\b') { $fail++; Write-Host 'lockout: disable_account_lockout must give threshold 0 and account_lockout_threshold its own number' } else { Write-Host 'ok defaults lockout threshold follows the settings' }
$haveLt = [bool](Get-Command Get-LockoutThreshold -ErrorAction SilentlyContinue)
$ltCases = @(@{ s = $null; w = 10 }, @{ s = [pscustomobject]@{ disable_account_lockout = $true }; w = 0 }, @{ s = [pscustomobject]@{ account_lockout_threshold = 5 }; w = 5 }, @{ s = [pscustomobject]@{ account_lockout_threshold = 'x' }; w = 10 }, @{ s = [pscustomobject]@{ account_lockout_threshold = 5; disable_account_lockout = $true }; w = 0 }, @{ s = [pscustomobject]@{ account_lockout_threshold = 5000 }; w = 10 }, @{ s = [pscustomobject]@{ disable_account_lockout = $false }; w = 10 })
$ltBad = @($ltCases | Where-Object { -not $haveLt -or (Get-LockoutThreshold $_.s) -ne $_.w } | ForEach-Object { 'want ' + $_.w })
if (-not $haveLt -or $ltBad.Count) { $fail++; Write-Host ('Get-LockoutThreshold wrong: ' + ($ltBad -join '; ')) } else { Write-Host 'ok defaults Get-LockoutThreshold: 10 by default, 0 only when asked, nonsense falls back to 10' }
# the minimum password length is Windows policy too (net accounts /minpwlen), not only a rule of the wizard and the Run script:
# an account created later or a password changed later by hand is held to it as well
$dp0 = & $f05run $null
$dp12 = & $f05run { param($c) Set-Prop $c.settings 'min_password_length' 12 }
$dp1 = & $f05run { param($c) Set-Prop $c.settings 'min_password_length' 1 }
if ($dp0 -notmatch 'minimum password length 1\b' -or $dp12 -notmatch 'minimum password length 12\b' -or $dp1 -notmatch 'minimum password length 1\b') { $fail++; Write-Host 'password policy: the settings stage must set the Windows minimum password length from min_password_length (1 by default)' } else { Write-Host 'ok defaults Windows minimum password length follows min_password_length' }
$haveMp = [bool](Get-Command Get-MinPasswordLength -ErrorAction SilentlyContinue)
$mpCases = @(@{ s = $null; w = 1 }, @{ s = [pscustomobject]@{ min_password_length = 12 }; w = 12 }, @{ s = [pscustomobject]@{ min_password_length = 8 }; w = 8 }, @{ s = [pscustomobject]@{ min_password_length = 0 }; w = 0 }, @{ s = [pscustomobject]@{ min_password_length = 20 }; w = 14 }, @{ s = [pscustomobject]@{ min_password_length = 'x' }; w = 1 }, @{ s = [pscustomobject]@{ min_password_length = -3 }; w = 1 })
$mpBad = @($mpCases | Where-Object { -not $haveMp -or (Get-MinPasswordLength $_.s) -ne $_.w } | ForEach-Object { 'want ' + $_.w })
if (-not $haveMp -or $mpBad.Count) { $fail++; Write-Host ('Get-MinPasswordLength wrong: ' + ($mpBad -join '; ')) } else { Write-Host 'ok defaults Get-MinPasswordLength: 1 by default (not empty), at most 14 (what Windows takes), nonsense falls back to 1' }
# Start menu folders: each GUID gives exactly the 16 bytes the NTLite forum list shows (thread 6190), and an unknown name is refused
$sfBytes = [ordered]@{ settings = '86087352AA5143429F7B2776584659D4'; file_explorer = 'BC248A140CD68942A0806ED9BBA24882'; network = '448175FE0D08AE428BDA34ED97B66394'
    documents = 'CED5342D5AFA434582F222E6EAF7773C'; downloads = '2FB367E3DE895543BFCE61F37B18A937'; music = '20060BB0517F324CAA1E34CC547F7315'
    pictures = 'A0073F380AE8804CB05A86DB845DBC4D'; videos = 'C5A5B342867DF44280A493FACA7A88B5'; personal_folder = '4AB0BD744AF9684F8BD64398071DA8BC' }
$sfBad = @($sfBytes.Keys | Where-Object { (Get-StartFolderHex @($_)) -ne $sfBytes[$_] })
$sfRefused = $false; try { [void](Get-StartFolderHex @('nosuch')) } catch { $sfRefused = $true }
if ($sfBad.Count -or -not $sfRefused) { $fail++; Write-Host "Start folders: wrong bytes for $($sfBad -join ', '); unknown refused=$sfRefused" } else { Write-Host 'ok desktop  Start menu folder IDs match the documented bytes, an unknown name is refused' }
# the "Setting up this PC" wallpaper: only on the deploy account's desktop, the picture is there at 1920x1080, the engine says so in a dry run
$iwSet = @()
$iwMine = Set-InstallWallpaper 'deploy-tmp' (Join-Path $root 'Deploy') 'deploy-tmp' { param($p) $script:iwSet += $p }
$iwOther = Set-InstallWallpaper 'deploy-tmp' (Join-Path $root 'Deploy') 'Owner' { param($p) $script:iwSet += $p }
$iwNone = Set-InstallWallpaper '' (Join-Path $root 'Deploy') 'deploy-tmp' { param($p) $script:iwSet += $p }
Add-Type -AssemblyName System.Drawing
$iwPic = Join-Path $root 'Deploy\install-wallpaper.png'
$iwSize = $(if (Test-Path $iwPic) { $b = [System.Drawing.Image]::FromFile($iwPic); '{0}x{1}' -f $b.Width, $b.Height; $b.Dispose() } else { 'missing' })
if (-not $iwMine -or $iwOther -or $iwNone -or $iwSet.Count -ne 1 -or $iwSize -ne '1920x1080' -or $dp0 -notmatch 'would show the install wallpaper') { $fail++; Write-Host "install wallpaper: deployAccount=$iwMine otherUser=$iwOther noTempAccount=$iwNone set=$($iwSet.Count) picture=$iwSize dryRunSays=$($dp0 -match 'would show the install wallpaper')" } else { Write-Host 'ok desktop  install wallpaper: only on the deploy account, picture 1920x1080, named in the dry run' }
# the rotator and the info panel stand down on the marked deploy account (a throwaway key, removed again)
. (Join-Path $root 'Deploy\Wallpaper-Lib.ps1')
$iwKey = 'HKCU:\Software\W11PPI-check-' + [guid]::NewGuid().ToString('N')
$iwBefore = Test-InstallWallpaperUser $iwKey
New-Item -Path $iwKey -Force | Out-Null; Set-ItemProperty -Path $iwKey -Name InstallWallpaper -Value 1 -Type DWord
$iwAfter = Test-InstallWallpaperUser $iwKey
Remove-Item -Path $iwKey -Recurse -Force
$iwScripts = @('Rotate-Wallpaper.ps1', 'Show-Info.ps1' | Where-Object { (Get-Content (Join-Path $root "Deploy\$_") -Raw) -notmatch 'if \(Test-InstallWallpaperUser\) \{ exit 0 \}' })
if ($iwBefore -or -not $iwAfter -or $iwScripts.Count) { $fail++; Write-Host "install wallpaper mark: unmarked=$iwBefore marked=$iwAfter scriptsNotChecking=$($iwScripts -join ',')" } else { Write-Host 'ok desktop  the wallpaper rotator and the info panel leave the deploy account''s install wallpaper alone' }
$haveGm = [bool](Get-Command Get-GuardMode -ErrorAction SilentlyContinue)
$gmCases = @(@{ v = $null; w = 'report' }, @{ v = $true; w = 'repair' }, @{ v = $false; w = 'off' }, @{ v = 'repair'; w = 'repair' }, @{ v = 'REPORT'; w = 'report' }, @{ v = 'off'; w = 'off' }, @{ v = 'maybe'; w = 'report' })
$gmBad = @($gmCases | Where-Object { -not $haveGm -or (Get-GuardMode $_.v) -ne $_.w } | ForEach-Object { "$($_.v) -> $($_.w)" })
if (-not $haveGm -or $gmBad.Count) { $fail++; Write-Host ('Get-GuardMode wrong for: ' + ($gmBad -join '; ')) } else { Write-Host 'ok guard    Get-GuardMode: report unless repair is asked for' }

# the access guard itself: without the owner's opt-in a failed check is reported and NOTHING is repaired (the guard script is
# dot-sourced in a child scope: it stops after its function definitions, so only the test's own script blocks run)
$gdir5 = Join-Path $tmpRoot 'guard5'
New-Item -ItemType Directory -Force -Path $gdir5 | Out-Null
$grScript = Join-Path $gdir5 'probe.ps1'
Set-Content -Path $grScript -Encoding ASCII -Value @'
param([string]$Guard, [string]$Cfg)
. $Guard -ConfigPath $Cfg
$script:RepairAllowed = $false
$ran = [ref]0
Fix 'something is off' { $false } { $ran.Value++ }
$whenOff = $ran.Value
$script:RepairAllowed = $true
Fix 'something is off' { $false } { $ran.Value++ }
Fix 'all is well' { $true } { $ran.Value += 100 }
'RESULT {0} {1}' -f $whenOff, $ran.Value
'@
$grOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $grScript -Guard (Join-Path $root 'Deploy\Access-Guard.ps1') -Cfg (Join-Path $gdir5 'none.json') 2>&1 | Out-String
if ($grOut -notmatch '(?m)^RESULT 0 1\s*$') { $fail++; Write-Host "access guard: without the opt-in nothing may be repaired, with it exactly the failed check: $($grOut.Trim())" } else { Write-Host 'ok guard    reports by default, repairs only when the owner opted in' }
# ===== end F-05

# ===== F-04: the RDP firewall restricts addresses before the rules are enabled; a typo fails closed; the guard leaves profiles alone
$fwLib = Join-Path $root 'Deploy\Firewall-Lib.ps1'
$haveFw = Test-Path $fwLib
if ($haveFw) { . $fwLib }
$haveFmt = $haveFw -and [bool](Get-Command Get-FirewallAddressList -ErrorAction SilentlyContinue)
# what is accepted (and in which spelling) and what is refused: a refused entry must never reach Set-NetFirewallRule
$fwGood = @(@('LocalSubnet', 'LocalSubnet'), @('localsubnet', 'LocalSubnet'), @(' Any ', 'Any'), @('192.168.1.0/24', '192.168.1.0/24'), @('100.64.0.0/10', '100.64.0.0/10'), @('10.0.0.5', '10.0.0.5'),
            @('10.0.0.1-10.0.0.9', '10.0.0.1-10.0.0.9'), @('192.168.0.0/255.255.0.0', '192.168.0.0/255.255.0.0'), @('fe80::/64', 'fe80::/64'), @('2001:db8::1', '2001:db8::1'))
$fwBad = @('', ' ', 'ocalSubnet', 'Local Subnet', '192.168.1.0/33', '192.168.1/24', '300.1.1.1', '10.0.0.0/8;10.1.0.0/16', '*', 'any thing', '192.168.0.0/255.0.255.0', '1.2.3', 'fe80::/129', '1.2.3.4-', '10.0.0.1-fe80::1', 'localhost', '10.0.0.0/', '/24', '10.0.0.0/8/8')
$fwWrong = @()
foreach ($k in $fwGood) { if (-not $haveFmt -or (Format-FirewallAddress $k[0]) -ne $k[1]) { $fwWrong += "accept '$($k[0])'" } }
foreach ($k in $fwBad) { if (-not $haveFmt -or $null -ne (Format-FirewallAddress $k)) { $fwWrong += "refuse '$k'" } }
$listNotThrown = @()
if ($haveFmt) {
    foreach ($l in @(@{ n = 'empty'; v = @() }, @{ n = 'blank entry'; v = @('') }, @{ n = 'one typo'; v = @('LocalSubnet', 'ocalSubnet') }, @{ n = 'null'; v = $null })) {
        $threw = $false; try { [void](Get-FirewallAddressList $l.v) } catch { $threw = $true }
        if (-not $threw) { $listNotThrown += $l.n }
    }
}
$anyOk = $haveFmt -and ((@('Any', '0.0.0.0/0', '::/0', '0.0.0.0/0.0.0.0', '0.0.0.0-255.255.255.255') | Where-Object { -not (Test-FirewallAddressAny $_) }).Count -eq 0) -and -not (Test-FirewallAddressAny 'LocalSubnet') -and -not (Test-FirewallAddressAny '10.0.0.0/8')
if (-not $haveFmt -or $fwWrong.Count -or $listNotThrown.Count -or -not $anyOk) { $fail++; Write-Host ("firewall addresses: wrong verdicts: {0}; empty/bad lists that did not throw: {1}; Any detection ok: $anyOk" -f ($fwWrong -join ' | '), ($listNotThrown -join ', ')) } else { Write-Host 'ok firewall address text is checked: good forms pass, typos and look-alikes are refused, Any is recognised' }

# the rules are restricted BEFORE they are enabled, and when the restriction fails they are not left enabled
$fwCalls = New-Object System.Collections.ArrayList
$fakeGet = { 'rule1', 'rule2' }
$fakeSet = { param($r, $a) [void]$fwCalls.Add('set:' + ($a -join ',')) }
$fakeEnable = { param($r) [void]$fwCalls.Add('enable') }
$fakeDisable = { param($r) [void]$fwCalls.Add('disable') }
$ord = $false; $closed = $false; $badStop = $false
if ($haveFw -and (Get-Command Set-RdpFirewallRules -ErrorAction SilentlyContinue)) {
    Set-RdpFirewallRules -Addresses @('LocalSubnet', '10.0.0.0/8') -GetRules $fakeGet -SetAddress $fakeSet -Enable $fakeEnable -Disable $fakeDisable
    $ord = ($fwCalls -join ' ') -eq 'set:LocalSubnet,10.0.0.0/8 enable'
    $fwCalls.Clear()
    try { Set-RdpFirewallRules -Addresses @('LocalSubnet') -GetRules $fakeGet -SetAddress { param($r, $a) throw 'refused' } -Enable $fakeEnable -Disable $fakeDisable } catch { $closed = ($fwCalls -join ' ') -eq 'disable' -and $_.Exception.Message -eq 'refused' }
    $fwCalls.Clear()
    try { Set-RdpFirewallRules -Addresses @('ocalSubnet') -GetRules $fakeGet -SetAddress $fakeSet -Enable $fakeEnable -Disable $fakeDisable } catch { $badStop = ($fwCalls.Count -eq 0) }
}
if (-not ($ord -and $closed -and $badStop)) { $fail++; Write-Host "RDP firewall: addresses first then enable=$ord, rules disabled again when the restriction fails=$closed, a typo touches nothing=$badStop" } else { Write-Host 'ok firewall RDP rules: addresses are set before they are enabled; a failure disables them again; a typo touches nothing' }

# a rule is "in order" by being enabled and open to the wanted addresses (as Windows reads them back); its network profile does not matter
$haveSt = $haveFw -and [bool](Get-Command Test-FirewallRuleState -ErrorAction SilentlyContinue)
$stCases = @(
    @{ n = 'enabled, same addresses'; e = $true; a = @('LocalSubnet'); w = @('LocalSubnet'); r = $true },
    @{ n = 'range read back as mask'; e = $true; a = @('100.64.0.0/255.192.0.0', 'LocalSubnet'); w = @('LocalSubnet', '100.64.0.0/10'); r = $true },
    @{ n = 'disabled'; e = $false; a = @('LocalSubnet'); w = @('LocalSubnet'); r = $false },
    @{ n = 'open to Any'; e = $true; a = @('Any'); w = @('LocalSubnet'); r = $false },
    @{ n = 'extra address'; e = $true; a = @('LocalSubnet', '10.0.0.0/255.0.0.0'); w = @('LocalSubnet'); r = $false })
$stBad = @($stCases | Where-Object { -not $haveSt -or (Test-FirewallRuleState $_.e $_.a $_.w) -ne $_.r } | ForEach-Object { $_.n })
if (-not $haveSt -or $stBad.Count) { $fail++; Write-Host ('guard: firewall rule check wrong for: ' + ($stBad -join '; ')) } else { Write-Host 'ok guard    a rule is in order when enabled and open to the wanted addresses, whatever its network profile' }

# the guard never switches a network to Private by itself (only when asked for AND repairing), and it refuses an unusable address list
$g4 = Join-Path $tmpRoot 'guard4'
New-Item -ItemType Directory -Force -Path $g4 | Out-Null
Set-Content -Path (Join-Path $g4 'probe.ps1') -Encoding ASCII -Value @'
param([string]$Guard, [string]$Cfg)
. $Guard -ConfigPath $Cfg
$pub = @([pscustomobject]@{ Name = 'Net1'; InterfaceIndex = 7; NetworkCategory = 'Public' }, [pscustomobject]@{ Name = 'Net2'; InterfaceIndex = 8; NetworkCategory = 'Private' })
$n = [ref]0
$set = { param($p) $n.Value++ }
$script:RepairAllowed = $true;  Invoke-NetworkProfileStep $pub $false $set; $a = $n.Value
$script:RepairAllowed = $false; Invoke-NetworkProfileStep $pub $true $set;  $b = $n.Value
$script:RepairAllowed = $true;  Invoke-NetworkProfileStep $pub $true $set;  $c = $n.Value
'RESULT {0} {1} {2}' -f $a, $b, $c
'@
$g4out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $g4 'probe.ps1') -Guard (Join-Path $root 'Deploy\Access-Guard.ps1') -Cfg (Join-Path $g4 'none.json') 2>&1 | Out-String
if ($g4out -notmatch '(?m)^RESULT 0 0 1\s*$') { $fail++; Write-Host "guard: a Public network may only be switched to Private when asked for and repairing (want 'RESULT 0 0 1'): $($g4out.Trim())" } else { Write-Host 'ok guard    a Public network is only noted, switched to Private only when asked for and repairing' }
([pscustomobject]@{ users = @(); allowed_from = @('ocalSubnet'); nla = $true; password_never_expires = $false } | ConvertTo-Json -Depth 4) | Set-Content (Join-Path $g4 'access-guard.json') -Encoding ASCII
$g4chk = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Access-Guard.ps1') -Check -ConfigPath (Join-Path $g4 'access-guard.json') 2>&1 | Out-String
if ($g4chk -notmatch 'allowed_from is not usable' -or $g4chk -match 'would fix: firewall rule') { $fail++; Write-Host 'guard: an address list with a typo must be refused and the firewall rules left alone'; ($g4chk -split "`n" | Select-Object -First 6) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok guard    an address list with a typo is refused, the firewall rules are left alone' }

# the engine (dry run): a typo in the address list keeps Remote Desktop OFF and is listed; Any is warned about; the firewall step comes first
$f04run = {
    param($edit)
    $c = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
    $c.settings.rdp.enabled = $true
    & $edit $c
    $p = Join-Path $tmpRoot ('f04-' + [guid]::NewGuid().ToString('N') + '.json')
    $c | ConvertTo-Json -Depth 10 | Set-Content -Path $p -Encoding ASCII
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $p -WorkDir (Join-Path $tmpRoot ('w-' + [guid]::NewGuid().ToString('N'))) 2>&1 | Out-String
}
$e1 = & $f04run { param($c) $c.settings.rdp.allowed_from = @('ocalSubnet') }
$e1ok = ($e1 -notmatch 'enable Remote Desktop') -and ($e1 -notmatch 'RDP firewall rules') -and ($e1 -match '\[ERROR\][^\r\n]*ocalSubnet') -and ($e1 -match '1 problem\(s\)') -and ($e1 -notmatch 'would install the access guard')
$e2 = & $f04run { param($c) $c.settings.rdp.allowed_from = @() }
$e2ok = ($e2 -notmatch 'enable Remote Desktop') -and ($e2 -match '\[ERROR\][^\r\n]*empty')
$e3 = & $f04run { param($c) $c.settings.rdp.allowed_from = @('Any') }
$e3ok = ($e3 -match '\[WARN\][^\r\n]*ANY address') -and ($e3 -match 'enable Remote Desktop')
$e4 = & $f04run { param($c) $c.settings.rdp.allowed_from = @('LocalSubnet', '192.168.1.0/24') }
$posFw = $e4.IndexOf('RDP firewall rules'); $posOn = $e4.IndexOf('enable Remote Desktop')
$e4ok = ($posFw -ge 0) -and ($posOn -gt $posFw) -and ($e4 -notmatch '\[ERROR\]') -and ($e4 -notmatch 'ANY address')
if (-not ($e1ok -and $e2ok -and $e3ok -and $e4ok)) { $fail++; Write-Host "engine RDP: typo fails closed=$e1ok, empty list refused=$e2ok, Any warned=$e3ok, firewall step before enabling=$e4ok"; ($e1 -split "`n" | Select-String 'RDP|Remote|ERROR|problem' | Select-Object -First 6) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok engine   RDP: a typo in the address list leaves it off and is listed, Any is warned about, the firewall is restricted before RDP is switched on' }
# ===== end F-04

# ===== F-14: neutral defaults; the owner's own values live in Deploy\Profiles\Machines\example.json and are picked on purpose
. (Join-Path $root 'Deploy\Common.ps1')
$f14run = {   # the engine, dry run, on a config file (the default config.json when none is given); returns its log text
    param($cfgPath)
    if (-not $cfgPath) { $cfgPath = Join-Path $root 'Deploy\config.json' }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $cfgPath -WorkDir (Join-Path $tmpRoot ('w-' + [guid]::NewGuid().ToString('N'))) 2>&1 | Out-String
}
# a stranger's first run: no author names, no author zone, no Tailscale range, no driver installer to untick
$neutral = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
$neutral.settings.rdp.enabled = $true
$neutralPath = Join-Path $tmpRoot 'f14-neutral.json'
$neutral | ConvertTo-Json -Depth 10 | Set-Content -Path $neutralPath -Encoding ASCII
$n0 = & $f14run $neutralPath
$n0 = $n0.Replace($tmpRoot, '<tmp>').Replace($env:USERPROFILE, '<profile>')   # this PC's own paths may carry the author's name
$neutralOk = ($n0 -notmatch 'owner-backend') -and ($n0 -notmatch 'time zone ') -and ($n0 -notmatch '100\.64\.') -and ($n0 -match 'driver installer disabled in config') -and ($n0 -match 'RDP firewall rules: open only to LocalSubnet \(') -and ($n0 -match 'finished without problems')
if (-not $neutralOk) { $fail++; Write-Host 'defaults: config.json still carries the author''s users, time zone, Tailscale range or driver installer'; ($n0 -split "`n" | Select-String 'owner-backend|time zone|100\.64|driver installer|RDP firewall' | Select-Object -First 6) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok defaults config.json is neutral: no author users, zone or Tailscale range, driver installer off' }
$f14usb = Join-Path $tmpRoot 'f14-usb'
$f14o = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out $f14usb -SkipPinget -SkipSetupDrivers 2>&1 | Out-String
$ax14 = $null; try { $ax14 = [xml](Get-Content (Join-Path $f14usb 'autounattend.xml') -Raw) } catch { }
$loc14 = @{}; if ($ax14) { foreach ($e in 'SystemLocale', 'UserLocale', 'InputLocale', 'TimeZone') { $loc14[$e] = @($ax14.SelectNodes("//*[local-name()='$e']") | ForEach-Object { $_.InnerText } | Sort-Object -Unique) -join ',' } }
$cfg14 = $null; try { $cfg14 = Get-Content (Join-Path $f14usb 'sources\$OEM$\$1\Deploy\config.json') -Raw | ConvertFrom-Json } catch { }
if (-not $ax14 -or $loc14.SystemLocale -ne 'en-US' -or $loc14.UserLocale -ne 'en-US' -or $loc14.InputLocale -ne '0409:00000409' -or $loc14.TimeZone -ne 'UTC' -or -not $cfg14 -or $cfg14.timezone -ne 'UTC') { $fail++; Write-Host ("defaults: the stick's answer file is not neutral (en-US, US keyboard, UTC): {0}" -f (($loc14.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ')) } else { Write-Host 'ok defaults the answer file and usb-settings.json are neutral: en-US, US keyboard, UTC' }

# overlays: objects merge key by key, arrays and values are replaced, the base object is the one returned
$haveMerge = [bool](Get-Command Merge-ConfigOverlay -ErrorAction SilentlyContinue)
$mergeOk = $false
if ($haveMerge) {
    $b = '{ "a": 1, "o": { "x": 1, "y": 2, "deep": { "p": 1 } }, "list": [1, 2, 3], "keep": "k" }' | ConvertFrom-Json
    $ov = '{ "a": 2, "o": { "y": 3, "deep": { "q": 9 }, "z": 4 }, "list": [9], "new": { "n": 1 } }' | ConvertFrom-Json
    $r = Merge-ConfigOverlay $b $ov
    $mergeOk = ($r.a -eq 2) -and ($r.o.x -eq 1) -and ($r.o.y -eq 3) -and ($r.o.z -eq 4) -and ($r.o.deep.p -eq 1) -and ($r.o.deep.q -eq 9) -and (@($r.list) -join ',' -eq '9') -and ($r.keep -eq 'k') -and ($r.new.n -eq 1)
}
if (-not $haveMerge -or -not $mergeOk) { $fail++; Write-Host 'Merge-ConfigOverlay: objects must merge key by key, arrays and values be replaced' } else { Write-Host 'ok profiles overlays merge key by key, arrays and values are replaced' }

# the owner's machine file: picked by name, refused when unknown, and it carries everything that used to be the default
$haveMp = [bool](Get-Command Get-MachinePreset -ErrorAction SilentlyContinue)
$mp = $null; $mpBad = $false
if ($haveMp) {
    $mp = Get-MachinePreset 'example' (Join-Path $root 'Deploy')
    try { [void](Get-MachinePreset 'no-such-machine' (Join-Path $root 'Deploy')) } catch { $mpBad = $true }
}
$merged = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
if ($mp) { [void](Merge-ConfigOverlay $merged $mp.config) }
$mergedNames = @($merged.users | ForEach-Object { $_.name }) -join ','
$mpOk = $haveMp -and $mp -and $mpBad -and ($mergedNames -eq 'Owner,owner-backend') -and ($merged.timezone -eq 'W. Europe Standard Time') -and (@($merged.settings.rdp.allowed_from) -join ',' -eq 'LocalSubnet,100.64.0.0/10') `
    -and ($merged.settings.rdp.enabled -eq $true) -and ($merged.settings.rdp.access_guard -eq 'repair') -and ($merged.drivers.snappy_driver_installer.enabled -eq $false) -and ($merged.drivers.w11di.enabled -eq $true) `
    -and ($mp.usb.system_locale -eq 'nb-NO') -and ($mp.usb.keyboard -eq '0414:00000414') -and ($mp.usb.time_zone -eq 'W. Europe Standard Time')
if (-not $mpOk) { $fail++; Write-Host "machine preset example: found=$([bool]$mp) unknownRefused=$mpBad users='$mergedNames' zone=$($merged.timezone)" } else { Write-Host 'ok profiles Machines\example.json: users, nb-NO, Tailscale range and W11DI (SDI off, answer 10) come back when it is picked; an unknown name is refused' }
if ($mp) {
    $mergedPath = Join-Path $tmpRoot 'f14-merged.json'
    $merged | ConvertTo-Json -Depth 10 | Set-Content -Path $mergedPath -Encoding ASCII
    $m0 = & $f14run $mergedPath
    if ($m0 -notmatch 'create local user Owner' -or $m0 -notmatch 'create local user owner-backend' -or $m0 -notmatch 'RDP firewall rules: open only to LocalSubnet, 100\.64\.0\.0/10' -or $m0 -notmatch 'access guard in repair mode' -or $m0 -notmatch 'W11DI headless' -or $m0 -notmatch 'finished without problems') { $fail++; Write-Host 'engine: the owner''s machine preset does not give its two machines their setup in a dry run'; ($m0 -split "`n" | Select-Object -Last 8) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok engine   with the owner''s preset the dry run sets up his accounts, Tailscale access, repairing guard and driver installer' }
    $w11Line = @($m0 -split "`n" | Where-Object { $_ -match 'DRYRUN would run W11DI headless \(mode Default' })
    $w11Pos = $m0.IndexOf('DRYRUN would run W11DI headless'); $sdiPos = $m0.IndexOf('test the network; if it fails run Snappy Driver Installer first')
    if ($w11Line.Count -ne 1 -or $w11Pos -lt 0 -or ($sdiPos -ge 0 -and $w11Pos -gt $sdiPos)) { $fail++; Write-Host 'engine: with the owner''s preset the dry run must run W11DI headless once, before the network test that decides on SDI' }
    else { Write-Host 'ok engine   owner''s preset: W11DI runs headless in the first driver stage, before the network test' }
}
# Build-Usb -Machine: its locale and keyboard go into the answer file, its config into the stick's Deploy\config.json; unknown refused
$f14usb2 = Join-Path $tmpRoot 'f14-usb-example'
$prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out $f14usb2 -SkipPinget -SkipSetupDrivers -Machine example 2>&1
$bm1 = $LASTEXITCODE
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out (Join-Path $tmpRoot 'f14-usb-bad') -SkipPinget -SkipSetupDrivers -Machine no-such-machine 2>&1
$bm2 = $LASTEXITCODE
$ErrorActionPreference = $prevEap
$axE = $null; try { $axE = [xml](Get-Content (Join-Path $f14usb2 'autounattend.xml') -Raw) } catch { }
$cfgE = $null; try { $cfgE = Get-Content (Join-Path $f14usb2 'sources\$OEM$\$1\Deploy\config.json') -Raw | ConvertFrom-Json } catch { }
$bmOk = ($bm1 -eq 0) -and ($bm2 -ne 0) -and $axE -and (@($axE.SelectNodes("//*[local-name()='SystemLocale']") | ForEach-Object { $_.InnerText } | Sort-Object -Unique) -join ',' -eq 'nb-NO') -and $cfgE -and ((@($cfgE.users | ForEach-Object { $_.name }) -join ',') -eq 'Owner,owner-backend') -and ($cfgE.timezone -eq 'W. Europe Standard Time')
if (-not $bmOk) { $fail++; Write-Host "Build-Usb -Machine: build=$bm1 unknownRefused=$($bm2 -ne 0) answerFileNb=$([bool]$axE) configUsers=$(if ($cfgE) { (@($cfgE.users | ForEach-Object { $_.name }) -join ',') })" } else { Write-Host 'ok usb      -Machine example: its locale and keyboard in the answer file, its accounts and zone in the stick''s config.json; unknown refused' }
# the wizard with -Machine example starts from its values (self-test: second user unticked, one added, driver installer ticked)
$wm = Join-Path $tmpRoot 'wizard-machine'
$wmOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Deploy\Start-Wizard.ps1') -SelfTest -Machine example -WorkDir $wm 2>&1 | Out-String
$wmCfg = $null; try { $wmCfg = Get-Content (Join-Path $wm 'config.chosen.json') -Raw | ConvertFrom-Json } catch { }
$wmOk = ($wmOut -match 'SELFTEST OK') -and $wmCfg -and ((@($wmCfg.users | ForEach-Object { $_.name }) -join ',') -eq 'Owner,extra-user') -and ($wmCfg.drivers.w11di.enabled -eq $true) -and ($wmCfg.timezone -eq 'W. Europe Standard Time')
$wmBad = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Deploy\Start-Wizard.ps1') -SelfTest -Machine no-such-machine -WorkDir (Join-Path $tmpRoot 'wizard-machine-bad') 2>&1 | Out-String
if (-not $wmOk -or $wmBad -match 'SELFTEST OK' -or $wmBad -notmatch 'no machine preset') { $fail++; Write-Host "wizard -Machine: starts from the owner's values=$wmOk, unknown name refused=$($wmBad -notmatch 'SELFTEST OK')"; ($wmOut -split "`n" | Select-Object -Last 5) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok wizard   -Machine example starts from its values; an unknown name is refused' }
# ===== end F-14

# ===== F-13: a restart that cannot be prepared must not end the deploy silently
. (Join-Path $root 'Deploy\Common.ps1')
$haveRr = [bool](Get-Command Invoke-ResumeRestart -ErrorAction SilentlyContinue)
$rrCalls = New-Object System.Collections.ArrayList
$rrOk = { [void]$rrCalls.Add('register') }
$rrGo = { [void]$rrCalls.Add('restart') }
$rrCases = @(
    @{ n = 'both work';           reg = $rrOk;                        rst = $rrGo;                    calls = 'register restart'; restarted = $true;  err = '' },
    @{ n = 'registration fails';  reg = { throw 'no such user' };     rst = $rrGo;                    calls = '';                 restarted = $false; err = 'no such user' },
    @{ n = 'the restart fails';   reg = $rrOk;                        rst = { throw 'access denied' }; calls = 'register';         restarted = $false; err = 'access denied' })
$rrBad = @()
foreach ($c in $rrCases) {
    $rrCalls.Clear()
    $r = $null
    if ($haveRr) { $r = Invoke-ResumeRestart -Register $c.reg -Restart $c.rst }
    if (-not $r -or $r.Restarted -ne $c.restarted -or ($rrCalls -join ' ') -ne $c.calls -or ($c.err -and $r.Error -notmatch [regex]::Escape($c.err)) -or (-not $c.err -and $r.Error)) { $rrBad += $c.n }
}
if (-not $haveRr -or $rrBad.Count) { $fail++; Write-Host ('resume restart: wrong for: ' + ($rrBad -join '; ') + ' (a failed registration must not restart, and must be reported, not swallowed)') } else { Write-Host 'ok engine   a restart is only done when the resume task is registered; a failure of either step comes back as an error to list' }
# ===== end F-13

# ===== F-06: letters outside ASCII are never turned into question marks behind the owner's back
. (Join-Path $root 'Deploy\Common.ps1')
$ae = [char]0xE6; $oe = [char]0xF8; $eacute = [char]0xE9
$nonAsciiName = 'D' + $ae + 'sk-' + $eacute
$haveAj = [bool](Get-Command ConvertTo-AsciiJson -ErrorAction SilentlyContinue)
$ajOk = $false
if ($haveAj) {
    $o = [pscustomobject]@{ name = $nonAsciiName; path = ('C:\' + $oe + 'lv\' + $ae); face = [char]::ConvertFromUtf32(0x1F600); plain = 'abc' }
    $j = ConvertTo-AsciiJson $o 5
    $back = $j | ConvertFrom-Json
    $ajOk = ($j -cnotmatch '[^\x00-\x7F]') -and ($back.name -ceq $o.name) -and ($back.path -ceq $o.path) -and ($back.face -ceq $o.face) -and ($back.plain -ceq 'abc')
}
if (-not $haveAj -or -not $ajOk) { $fail++; Write-Host 'ConvertTo-AsciiJson: must give pure ASCII JSON that reads back to exactly the same text' } else { Write-Host 'ok engine   config JSON can be written as plain ASCII and reads back unchanged (non-ASCII letters become \u escapes)' }

# the export: a password with such a letter is refused (the script file is ASCII, the account would get a different password); the config keeps the letters
$ex6 = Join-Path $tmpRoot 'export6'
New-Item -ItemType Directory -Force -Path $ex6 | Out-Null
$exRes = & {
    . (Join-Path $root 'Deploy\Wizard\Export.ps1')
    $cfg6 = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
    $cfg6.computer_name = $nonAsciiName
    $tpl = Join-Path $root 'Deploy\Wizard\Run-Template.ps1'
    $refused = $false; $msg = ''
    try { [void](Export-RunScript -Path (Join-Path $ex6 'Run-badpw.ps1') -Config $cfg6 -Summary 'x' -Password ('P' + $ae + 'ssord123') -TemplatePath $tpl) } catch { $refused = $true; $msg = $_.Exception.Message }
    $paths = Export-RunScript -Path (Join-Path $ex6 'Run-ok.ps1') -Config $cfg6 -Summary 'x' -Password 'Plain-Pass-123' -TemplatePath $tpl
    [pscustomobject]@{ Refused = $refused; Msg = $msg; Paths = $paths; Cfg = $cfg6 }
}
$badFile = Test-Path (Join-Path $ex6 'Run-badpw.ps1')
$okText = Get-Content (Join-Path $ex6 'Run-ok.ps1') -Raw
$asciiOnly = ($okText -cnotmatch '[^\x00-\x7F]') -and ($okText -notmatch 'D\?sk')
$prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $ex6 'Run-ok.ps1') -NoCountdown -DryRun -DeployDir (Join-Path $root 'Deploy') -WorkDir (Join-Path $ex6 'work') 2>&1
$ErrorActionPreference = $prevEap
$chosen6 = $null; try { $chosen6 = Get-Content (Join-Path $ex6 'work\config.chosen.json') -Raw | ConvertFrom-Json } catch { }
if (-not $exRes.Refused -or $exRes.Msg -notmatch 'ASCII' -or $badFile -or -not $asciiOnly -or -not $chosen6 -or $chosen6.computer_name -ne $nonAsciiName) { $fail++; Write-Host "export: non-ASCII password refused=$($exRes.Refused) (msg: $($exRes.Msg)), no script written for it=$(-not $badFile), script is ASCII without '?' for the name=$asciiOnly, name after the run='$($chosen6.computer_name)'" } else { Write-Host 'ok wizard   export: a password with non-ASCII letters is refused with a message; the computer name with them survives the exported script' }

# an editor saves config.json as UTF-8: the engine must read it as UTF-8 (the dry run logs the rename)
$cfg6e = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
$cfg6e.computer_name = $nonAsciiName
$cfg6ePath = Join-Path $tmpRoot 'utf8-config.json'
[IO.File]::WriteAllText($cfg6ePath, ($cfg6e | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
$eng6 = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $cfg6ePath -WorkDir (Join-Path $tmpRoot 'w6') 2>&1 | Out-String
$engName = [regex]::Match($eng6, 'rename computer to (\S+)').Groups[1].Value
if ($engName.Length -ne $nonAsciiName.Length) { $fail++; Write-Host "engine: a UTF-8 config.json was read as ANSI (the name came out as '$engName', $($engName.Length) characters instead of $($nonAsciiName.Length))" } else { Write-Host 'ok engine   config.json is read as UTF-8' }
# ===== end F-06

# ===== F-10: spare presets (they can hold a plain-text password) stay off the stick unless asked for
$d10 = Join-Path $tmpRoot 'deploy10'
& robocopy.exe (Join-Path $root 'Deploy') $d10 /E /XD work Pinget /NFL /NDL /NJH /NJS /NP | Out-Null
foreach ($p in 'default', 'spare') { New-Item -ItemType Directory -Force -Path (Join-Path $d10 "Presets\$p") | Out-Null }
Set-Content (Join-Path $d10 'Presets\default\Run-main.ps1') "`$InitialPassword = ''"
Set-Content (Join-Path $d10 'Presets\spare\Run-media.ps1') "`$InitialPassword = 'secret'"
Set-Content (Join-Path $d10 'Presets\spare\Run-media.cmd') 'x'
Set-Content (Join-Path $d10 'Presets\Run-loose.ps1') "`$InitialPassword = 'secret2'"
$drv10 = Join-Path $tmpRoot 'drv10'; New-Item -ItemType Directory -Force -Path $drv10 | Out-Null
$build10 = { param($dest, [string[]]$extra = @()) $ErrorActionPreference = 'Continue'; $o = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out $dest -SkipPinget -SkipSetupDrivers -DeploySource $d10 -DriversDir $drv10 @extra 2>&1 | Out-String; [pscustomobject]@{ Code = $LASTEXITCODE; Out = $o } }
$pr = { param($dest, $rel) Test-Path (Join-Path $dest ('sources\$OEM$\$1\Deploy\Presets\' + $rel)) }
$b1 = & $build10 (Join-Path $tmpRoot 'p10a')
$a1 = (& $pr (Join-Path $tmpRoot 'p10a') 'default\Run-main.ps1') -and -not (& $pr (Join-Path $tmpRoot 'p10a') 'spare\Run-media.ps1') -and -not (& $pr (Join-Path $tmpRoot 'p10a') 'spare\Run-media.cmd') -and -not (& $pr (Join-Path $tmpRoot 'p10a') 'Run-loose.ps1') -and (& $pr (Join-Path $tmpRoot 'p10a') 'README.txt')
$b2 = & $build10 (Join-Path $tmpRoot 'p10b') @('-IncludeSparePresets')
$a2 = (& $pr (Join-Path $tmpRoot 'p10b') 'spare\Run-media.ps1') -and (& $pr (Join-Path $tmpRoot 'p10b') 'Run-loose.ps1')
# a stick built by an older version already holds a spare: the new build takes it off again
$old = Join-Path $tmpRoot 'p10c'
New-Item -ItemType Directory -Force -Path (Join-Path $old 'sources\$OEM$\$1\Deploy\Presets\spare') | Out-Null
Set-Content (Join-Path $old 'sources\$OEM$\$1\Deploy\Presets\spare\Run-old.ps1') "`$InitialPassword = 'old'"
$b3 = & $build10 $old
$a3 = -not (& $pr $old 'spare\Run-old.ps1') -and -not (& $pr $old 'spare\Run-media.ps1')
# -Preset media: that script (alone) runs by itself, the spare copy stays off
$b4 = & $build10 (Join-Path $tmpRoot 'p10d') @('-Preset', 'media')
$a4 = (& $pr (Join-Path $tmpRoot 'p10d') 'default\Run-media.ps1') -and -not (& $pr (Join-Path $tmpRoot 'p10d') 'spare\Run-media.ps1')
if (-not ($b1.Code -eq 0 -and $b2.Code -eq 0 -and $b3.Code -eq 0 -and $b4.Code -eq 0 -and $a1 -and $a2 -and $a3 -and $a4)) { $fail++; Write-Host "Build-Usb spare presets: only default+README by default=$a1 (exit $($b1.Code)), -IncludeSparePresets keeps them=$a2 (exit $($b2.Code)), an old spare on the stick is removed=$a3 (exit $($b3.Code)), -Preset media without the spare copy=$a4 (exit $($b4.Code))"; ($b1.Out -split "`n" | Select-Object -Last 4) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok usb      spare presets (plain-text passwords) stay off the stick unless -IncludeSparePresets; an older spare on the stick is removed' }
# ===== end F-10

# ===== RENAME: Ltsc* became W11PPI; an install made under the old names is carried over, not left half working
. (Join-Path $root 'Deploy\Common.ps1')
$haveUl = [bool](Get-Command Update-LegacyInstall -ErrorAction SilentlyContinue)
$ul = Join-Path $tmpRoot 'legacy'
$pd1 = Join-Path $ul 'ProgramData'; $us1 = Join-Path $ul 'Users'
New-Item -ItemType Directory -Force -Path (Join-Path $pd1 'LtscDeploy'), (Join-Path $us1 'anna\AppData\Local\LtscDeploy'), (Join-Path $us1 'bob\AppData\Local') | Out-Null
Set-Content (Join-Path $pd1 'LtscDeploy\initial-passwords.json') '[{"name":"anna"}]'
Set-Content (Join-Path $pd1 'LtscDeploy\hardening-backup-1.json') 'backup'
Set-Content (Join-Path $us1 'anna\AppData\Local\LtscDeploy\base.jpg') 'picture'
$store = @{}
$legacyXml = '<Task><RegistrationInfo><URI>\{0}</URI></RegistrationInfo><Actions><Exec><Arguments>-File "C:\ProgramData\LtscDeploy\{0}.ps1"</Arguments></Exec></Actions></Task>'
foreach ($n in 'LtscAccessGuard', 'LtscPatchWindow', 'LtscWallpaperRotator', 'LtscEventWatch') { $store[$n] = ($legacyXml -f $n) }
$log = New-Object System.Collections.ArrayList
$runRemoved = New-Object System.Collections.ArrayList
$getX = { param($n) $store[$n] }
$regX = { param($n, $xml) [void]$log.Add("register $n"); $store[$n] = $xml }
$remX = { param($n) [void]$log.Add("remove $n"); $store.Remove($n) }
$runX = { param($v) [void]$runRemoved.Add($v) }
$res1 = $null
if ($haveUl) { $res1 = Update-LegacyInstall -ProgramDataRoot $pd1 -UsersRoot $us1 -GetTaskXml $getX -RegisterTask $regX -RemoveTask $remX -RemoveRunValue $runX }
$ulOk = $haveUl -and -not (Test-Path (Join-Path $pd1 'LtscDeploy')) -and ((Get-Content (Join-Path $pd1 'W11PPI\initial-passwords.json') -Raw) -match 'anna') -and (Test-Path (Join-Path $pd1 'W11PPI\hardening-backup-1.json')) `
    -and -not (Test-Path (Join-Path $us1 'anna\AppData\Local\LtscDeploy')) -and ((Get-Content (Join-Path $us1 'anna\AppData\Local\W11PPI\base.jpg') -Raw) -match 'picture') `
    -and ($store.Keys -contains 'W11PPI-AccessGuard') -and ($store.Keys -contains 'W11PPI-PatchWindow') -and ($store.Keys -contains 'W11PPI-WallpaperRotator') -and ($store.Keys -contains 'W11PPI-EventWatch') `
    -and -not ($store.Keys | Where-Object { $_ -like 'Ltsc*' }) -and ($store['W11PPI-AccessGuard'] -match 'C:\\ProgramData\\W11PPI\\LtscAccessGuard\.ps1') -and ($store['W11PPI-AccessGuard'] -notmatch 'LtscDeploy') `
    -and ($log.IndexOf('register W11PPI-AccessGuard') -ge 0) -and ($log.IndexOf('register W11PPI-AccessGuard') -lt $log.IndexOf('remove LtscAccessGuard')) -and ($runRemoved -contains 'LtscDeploy') -and (@($res1).Count -gt 0)
# a second run finds nothing to do; a task that cannot be registered under the new name keeps its old one; an existing new task only loses the stale old one
$log.Clear()
$res2 = $null; if ($haveUl) { $res2 = @(Update-LegacyInstall -ProgramDataRoot $pd1 -UsersRoot $us1 -GetTaskXml $getX -RegisterTask $regX -RemoveTask $remX -RemoveRunValue $runX) }
$store['LtscNetChange'] = ($legacyXml -f 'LtscNetChange'); $store['LtscInfoOverlay'] = ($legacyXml -f 'LtscInfoOverlay'); $store['W11PPI-InfoOverlay'] = 'already new'
$regFail = { param($n, $xml) if ($n -eq 'W11PPI-NetChange') { throw 'access denied' }; [void]$log.Add("register $n"); $store[$n] = $xml }
$res3 = $null; $threw = $false
if ($haveUl) { try { $res3 = @(Update-LegacyInstall -ProgramDataRoot $pd1 -UsersRoot $us1 -GetTaskXml $getX -RegisterTask $regFail -RemoveTask $remX -RemoveRunValue $runX) } catch { $threw = $true } }
$ul2Ok = $haveUl -and (@($res2).Count -eq 0) -and -not $threw -and ($store.Keys -contains 'LtscNetChange') -and -not ($store.Keys -contains 'W11PPI-NetChange') -and (@($res3) -join ' ' -match 'NetChange') `
    -and -not ($store.Keys -contains 'LtscInfoOverlay') -and ($store['W11PPI-InfoOverlay'] -eq 'already new') -and ($log -notcontains 'register W11PPI-InfoOverlay')
# both folders exist: files that are only in the old one are copied, a file the new one has is not overwritten
New-Item -ItemType Directory -Force -Path (Join-Path $pd1 'LtscDeploy') | Out-Null
Set-Content (Join-Path $pd1 'LtscDeploy\initial-passwords.json') 'OLD'; Set-Content (Join-Path $pd1 'LtscDeploy\only-old.txt') 'old only'
if ($haveUl) { [void](Update-LegacyInstall -ProgramDataRoot $pd1 -UsersRoot $us1 -GetTaskXml $getX -RegisterTask $regX -RemoveTask $remX -RemoveRunValue $runX) }
$mergeOk = $haveUl -and -not (Test-Path (Join-Path $pd1 'LtscDeploy')) -and ((Get-Content (Join-Path $pd1 'W11PPI\initial-passwords.json') -Raw) -match 'anna') -and ((Get-Content (Join-Path $pd1 'W11PPI\only-old.txt') -Raw) -match 'old only')
if (-not ($ulOk -and $ul2Ok -and $mergeOk)) { $fail++; Write-Host "legacy install: moved folders, tasks and per-user folders=$ulOk, second run quiet / failed registration keeps the old task / existing new task kept=$ul2Ok, merge without overwriting=$mergeOk" } else { Write-Host 'ok engine   an install made under the old Ltsc names is carried over: folders moved, tasks re-registered (and only then removed), nothing overwritten' }

# every name the project puts on a machine is a W11PPI name: the old spelling survives only in the migration table, the VM test's own names and the note on the old names (docs\rules.md, moved there from the README)
$oldNames = @()
foreach ($f in Get-ChildItem $root -Recurse -File -Include '*.ps1', '*.json', '*.xml', '*.xaml', '*.md', '*.txt', 'pre-*' | Where-Object { $_.FullName -notmatch '\\\.git\\|\\Winget\\|\\SDI-themes\\' }) {
    if ($f.Name -in 'New-TestVm.ps1', 'check.ps1', 'README.md') { continue }
    if ($f.FullName -like (Join-Path $root 'docs\rules.md')) { continue }
    $hits = @(Select-String -Path $f.FullName -Pattern 'Ltsc(?!Test)[A-Za-z]|ltsc-(deploy|prepush|usb|check)|ltsc_task|LTSC_TEST' -CaseSensitive | Where-Object { $_.Path -notmatch 'Common\.ps1$|Usb-Lib\.ps1$' })
    if ($hits.Count) { $oldNames += $f.Name }
}
if ($oldNames.Count) { $fail++; Write-Host ('old Ltsc names still in: ' + (($oldNames | Sort-Object -Unique) -join ', ')) } else { Write-Host 'ok engine   no Ltsc name is left outside the migration table' }
# ===== end RENAME

# ===== F-11: the driver installer is waited for with a time limit, then closed, instead of for ever
. (Join-Path $root 'Deploy\Common.ps1')
$DeployRoot = Join-Path $root 'Deploy'
foreach ($lib in 'Core', 'Drivers') { . (Join-Path $DeployRoot ("Engine\$lib.ps1")) }
$haveWm = [bool](Get-Command Get-SdiWaitMinutes -ErrorAction SilentlyContinue)
$wmCases = @(@{ s = $null; w = 60 }, @{ s = [pscustomobject]@{ enabled = $true }; w = 60 }, @{ s = [pscustomobject]@{ wait_minutes = 90 }; w = 90 }, @{ s = [pscustomobject]@{ wait_minutes = 0 }; w = 60 },
             @{ s = [pscustomobject]@{ wait_minutes = 'soon' }; w = 60 }, @{ s = [pscustomobject]@{ wait_minutes = 5000 }; w = 60 }, @{ s = [pscustomobject]@{ wait_minutes = -3 }; w = 60 })
$wmBad = @($wmCases | Where-Object { -not $haveWm -or (Get-SdiWaitMinutes $_.s) -ne $_.w } | ForEach-Object { "wanted $($_.w)" })
if (-not $haveWm -or $wmBad.Count) { $fail++; Write-Host ('Get-SdiWaitMinutes wrong: ' + ($wmBad -join '; ')) } else { Write-Host 'ok drivers  the driver installer is waited for 60 minutes unless wait_minutes says otherwise (1 to 720)' }
# a program started in its own folder (SDI needs that)
$wd = Join-Path $tmpRoot 'wd11\sub folder'
New-Item -ItemType Directory -Force -Path $wd | Out-Null
$cwdFile = Join-Path $tmpRoot 'wd11\cwd.txt'
$cwdOk = $false
try { [void](Invoke-WithTimeout 'cmd.exe' @('/c') 1 -ArgumentString ('cd > "' + $cwdFile + '"') -WorkingDirectory $wd); $cwdOk = ((Get-Content $cwdFile -Raw).Trim() -eq $wd) } catch { }
# a "driver installer" that stays open is closed after the limit and reported; one that ends by itself is not a problem
$haveSd = [bool](Get-Command Start-DriverInstaller -ErrorAction SilentlyContinue)
$sdOk = $false; $sdMsg = ''; $sdFast = $false
if ($haveSd) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try { Start-DriverInstaller 'cmd.exe' @('/c', 'ping -n 30 127.0.0.1 >nul') 0 } catch { $sdMsg = $_.Exception.Message }
    $sdFast = $sw.Elapsed.TotalSeconds -lt 15
    $sdQuiet = $true; try { Start-DriverInstaller 'cmd.exe' @('/c', 'exit 0') 1 } catch { $sdQuiet = $false }
    $sdOk = ($sdMsg -match 'Snappy Driver Installer was still open after 0 minutes') -and $sdFast -and $sdQuiet
}
if (-not $cwdOk -or -not $sdOk) { $fail++; Write-Host "driver installer wait: runs in the folder it is given=$cwdOk, closed after the limit with a message=$sdOk (message '$sdMsg', fast=$sdFast)" } else { Write-Host 'ok drivers  an installer that stays open is closed after the limit and reported; one that ends by itself is fine; started in its own folder' }
# ===== end F-11

# ===== F-16: the deploy account is removed for real, or the failure is kept in view and the account is switched off
. (Join-Path $root 'Deploy\Common.ps1')
$DeployRoot = Join-Path $root 'Deploy'
. (Join-Path $DeployRoot 'Engine\Finalize.ps1')
$haveRd = [bool](Get-Command Remove-DeployAccount -ErrorAction SilentlyContinue)
$rdCalls = New-Object System.Collections.ArrayList
$present = @{ v = $true }
$rdUserExists = { param($n) $present.v }
$rdProfile = { param($n) [void]$rdCalls.Add('profile') }
$rdCases = @(
    @{ n = 'removed';                    rm = { param($n) [void]$rdCalls.Add('remove'); $present.v = $false };  dis = { param($n) [void]$rdCalls.Add('disable') };                    removed = $true;  disabled = $false; calls = 'profile remove';          msg = '' },
    @{ n = 'already gone';               rm = { param($n) throw 'no such user' };                                dis = { param($n) [void]$rdCalls.Add('disable') };                    removed = $true;  disabled = $false; calls = 'profile';                 msg = ''; gone = $true },
    @{ n = 'removal refused';            rm = { param($n) throw 'in use' };                                       dis = { param($n) [void]$rdCalls.Add('disable') };                    removed = $false; disabled = $true;  calls = 'profile disable';         msg = 'in use' },
    @{ n = 'removal silently did nothing'; rm = { param($n) [void]$rdCalls.Add('remove') };                       dis = { param($n) [void]$rdCalls.Add('disable') };                    removed = $false; disabled = $true;  calls = 'profile remove disable';  msg = 'still there' },
    @{ n = 'cannot even disable';        rm = { param($n) throw 'in use' };                                       dis = { param($n) throw 'access denied' };                            removed = $false; disabled = $false; calls = 'profile';                 msg = 'access denied' })
$rdBad = @()
foreach ($c in $rdCases) {
    $rdCalls.Clear(); $present.v = -not [bool]$c.gone
    $r = $null
    if ($haveRd) { $r = Remove-DeployAccount 'deploy-tmp' -RemoveProfile $rdProfile -RemoveUser $c.rm -UserExists $rdUserExists -DisableUser $c.dis }
    if (-not $r -or $r.Removed -ne $c.removed -or $r.Disabled -ne $c.disabled -or ($rdCalls -join ' ') -ne $c.calls -or ($c.msg -and $r.Message -notmatch [regex]::Escape($c.msg)) -or (-not $c.msg -and $r.Message)) { $rdBad += $c.n }
}
if (-not $haveRd -or $rdBad.Count) { $fail++; Write-Host ('Remove-DeployAccount wrong for: ' + ($rdBad -join '; ')) } else { Write-Host 'ok accounts the deploy account is removed for real; when it cannot be, the reason is returned and the account is disabled' }
# the cleanup script the finalize stage writes: it parses, every placeholder is filled in, and it only unregisters its own task after a real removal
$haveCs = [bool](Get-Command Get-CleanupScript -ErrorAction SilentlyContinue)
$csText = ''; $csErrs = $null
if ($haveCs) {
    $csText = Get-CleanupScript -Name "o'brien-tmp" -CommonPath 'C:\x y\Common.ps1' -LogPath 'C:\x y\work\cleanup.log' -TaskName 'W11PPI-Test-Cleanup'
    [void][System.Management.Automation.Language.Parser]::ParseInput($csText, [ref]$null, [ref]$csErrs)
}
$csUnreg = if ($csText) { $csText.IndexOf('Unregister-ScheduledTask') } else { -1 }
$csGuard = if ($csText) { $csText.IndexOf('if (-not $r.Removed)') } else { -1 }
if (-not $haveCs -or $csErrs -or $csText -match '__[A-Z]+__' -or $csText -notmatch "o''brien-tmp" -or $csText -notmatch 'W11PPI-Test-Cleanup' -or $csGuard -lt 0 -or $csUnreg -lt $csGuard) { $fail++; Write-Host "cleanup script: parses=$(-not $csErrs) placeholdersFilled=$($csText -notmatch '__[A-Z]+__') failureCheckBeforeUnregister=$($csGuard -ge 0 -and $csUnreg -gt $csGuard)" } else { Write-Host 'ok accounts the cleanup script parses, is filled in, and unregisters its task only after the account is really gone' }
# ===== end F-16

# ===== the Deploy folder: only SYSTEM and Administrators may change it
$pdBad = @()
if ((Get-DeployFolderToProtect 'C:\Deploy' 'C:') -ne 'C:\Deploy' -or (Get-DeployFolderToProtect 'c:\deploy\' 'C:') -ne 'c:\deploy') { $pdBad += 'C:\Deploy is not locked' }
foreach ($x in 'E:\Deploy', 'C:\Work\Deploy', 'C:\Deploy\Engine', 'C:\', '') { if (Get-DeployFolderToProtect $x 'C:') { $pdBad += "'$x' would be locked" } }
$pdDir = Join-Path $tmpRoot 'lock-deploy'
New-Item -ItemType Directory -Force -Path (Join-Path $pdDir 'Engine') | Out-Null
Set-Content -Path (Join-Path $pdDir 'Engine\a.ps1') -Value 'x'
$pdRights = { param($p) @((Get-Acl -LiteralPath $p).GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]) | ForEach-Object { '{0}={1}' -f $_.IdentityReference.Value, (([int]$_.FileSystemRights -band 0x50156) -ne 0) } | Sort-Object -Unique) -join ';' }   # True = may write, delete or change the rights
$pdWant = 'S-1-5-18=True;S-1-5-32-544=True;S-1-5-32-545=False'
try {
    # a file with rights of its own (Everyone: full) loses them too
    & icacls.exe (Join-Path $pdDir 'Engine\a.ps1') /grant '*S-1-1-0:F' /Q | Out-Null
    Protect-DeployFolder $pdDir -KeepOwner
    foreach ($p in $pdDir, (Join-Path $pdDir 'Engine'), (Join-Path $pdDir 'Engine\a.ps1')) { $r = & $pdRights $p; if ($r -ne $pdWant) { $pdBad += "$p has $r" } }
} catch { $pdBad += $_.Exception.Message }
# give it back, so the checks can delete it
$pdMe = '*' + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
& icacls.exe $pdDir /grant ($pdMe + ':(OI)(CI)F') /Q 2>&1 | Out-Null
# a link in the folder: refused, nothing changed
$pdLink = Join-Path $tmpRoot 'lock-link'; $pdOut = Join-Path $tmpRoot 'lock-outside'
New-Item -ItemType Directory -Force -Path $pdLink, $pdOut | Out-Null
New-Item -ItemType Junction -Path (Join-Path $pdLink 'j') -Value $pdOut | Out-Null
$pdRefused = $false; $pdBefore = & $pdRights $pdOut
try { Protect-DeployFolder $pdLink -KeepOwner } catch { $pdRefused = ($_.Exception.Message -match 'is a link') }
[IO.Directory]::Delete((Join-Path $pdLink 'j'))
if (-not $pdRefused -or (& $pdRights $pdOut) -ne $pdBefore) { $pdBad += 'a link in the folder was followed or not refused' }
if ($pdBad.Count) { $fail++; Write-Host ('Deploy folder lock: ' + ($pdBad -join ' | ')) } else { Write-Host 'ok accounts the Deploy folder on C: can only be changed by SYSTEM and Administrators; no other folder is touched, a link is refused' }

# ===== F-08: -Undo puts back what the machine had BEFORE the first apply, however many applies came after
. (Join-Path $root 'Deploy\Hardening-Lib.ps1')
$u8 = Join-Path $tmpRoot 'undo8'
New-Item -ItemType Directory -Force -Path $u8 | Out-Null
$items8 = @([pscustomobject]@{ id = 'sleep-never'; type = 'powercfg' }, [pscustomobject]@{ id = 'recover-tailscale'; type = 'service_recovery' }, [pscustomobject]@{ id = 'fast-startup-off'; type = 'registry' })
$fake8 = @{ 'sleep-never' = @{ Supported = $true; Value = '1800' }; 'recover-tailscale' = @{ Supported = $false; Value = $null }; 'fast-startup-off' = @{ Supported = $true; Value = '1' } }
function Get-HardeningState { param($Item, [string]$Adapter) [pscustomobject]@{ Supported = $fake8[[string]$Item.id].Supported; Value = $fake8[[string]$Item.id].Value } }   # a machine, as a table
$haveOrig = [bool](Get-Command Get-HardeningOriginals -ErrorAction SilentlyContinue)
# first apply: backup, then the items are hardened; Tailscale is installed later; a second apply (a rerun, -Redo hardening) backs up the hardened state
Save-HardeningBackup $items8 'Ethernet' (Join-Path $u8 'hardening-backup-20261001-100000.json')
$fake8['sleep-never'].Value = '0'; $fake8['fast-startup-off'].Value = '0'
$fake8['recover-tailscale'] = @{ Supported = $true; Value = 'None' }
Save-HardeningBackup $items8 'Wi-Fi' (Join-Path $u8 'hardening-backup-20261002-100000.json')
$fake8['recover-tailscale'].Value = 'Restart'
Save-HardeningBackup $items8 'Wi-Fi' (Join-Path $u8 'hardening-backup-20261003-100000.json')
$orig = @(); if ($haveOrig) { $orig = @(Get-HardeningOriginals $u8) }
$byId = @{}; foreach ($o in $orig) { $byId[$o.id] = $o }
$origOk = $haveOrig -and ($orig.Count -eq 3) -and ($byId['sleep-never'].value -eq '1800') -and ($byId['fast-startup-off'].value -eq '1') -and ($byId['sleep-never'].adapter -eq 'Ethernet') `
    -and ($byId['recover-tailscale'].supported -eq $true) -and ($byId['recover-tailscale'].value -eq 'None') -and ($byId['recover-tailscale'].adapter -eq 'Wi-Fi')
# the restore: every item goes back to that original, items that were not supported are left alone, a failing item does not stop the others
$setCalls = New-Object System.Collections.ArrayList
$setter = { param($item, $adapter, $value) if ($item.id -eq 'fast-startup-off') { throw 'refused' }; [void]$setCalls.Add(('{0}={1}@{2}' -f $item.id, $value, $adapter)) }
$haveRest = [bool](Get-Command Restore-HardeningOriginals -ErrorAction SilentlyContinue)
$restLines = @(); if ($haveRest -and $haveOrig) { $restLines = @(Restore-HardeningOriginals (Get-HardeningOriginals $u8) $items8 -Setter $setter) }
$restOk = $haveRest -and (($setCalls -join ' ') -eq 'sleep-never=1800@Ethernet recover-tailscale=None@Wi-Fi') -and (($restLines -join "`n") -match 'fast-startup-off: FAILED refused') -and (($restLines -join "`n") -match 'sleep-never: restored to 1800')
if (-not ($origOk -and $restOk)) { $fail++; Write-Host "hardening undo: originals come from the earliest backup in which an item was supported=$origOk ($($orig.Count) items), restore uses them and survives a failing item=$restOk (calls: $($setCalls -join ' '))" } else { Write-Host 'ok hardening -Undo restores the values from before the first apply, however many backups came after' }
Remove-Item Function:\Get-HardeningState -ErrorAction SilentlyContinue
# ===== end F-08

# ===== F-07: tweaks for services that only exist after the software stage are applied after it
. (Join-Path $root 'Deploy\Hardening-Lib.ps1')
$have7 = [bool](Get-Command Get-PendingHardening -ErrorAction SilentlyContinue)
$items7 = @([pscustomobject]@{ id = 'sleep-never'; type = 'powercfg'; value = 0 }, [pscustomobject]@{ id = 'recover-tailscale'; type = 'service_recovery'; value = 'Restart' }, [pscustomobject]@{ id = 'recover-docker'; type = 'service_recovery'; value = 'Restart' }, [pscustomobject]@{ id = 'time-poll'; type = 'registry'; value = 3600 })
$st7 = @{ 'sleep-never' = @{ Supported = $true; Value = '0' }; 'recover-tailscale' = @{ Supported = $true; Value = 'None' }; 'recover-docker' = @{ Supported = $false; Value = $null }; 'time-poll' = @{ Supported = $true; Value = '32768' } }
$getS = { param($item, $adapter) [pscustomobject]@{ Supported = $st7[[string]$item.id].Supported; Value = $st7[[string]$item.id].Value } }
$pend = @(); if ($have7) { $pend = @(Get-PendingHardening $items7 'Ethernet' -GetState $getS | ForEach-Object { $_.id }) }
if (-not $have7 -or ($pend -join ',') -ne 'recover-tailscale,time-poll') { $fail++; Write-Host "pending hardening: expected the supported items that are not yet right (recover-tailscale, time-poll), got '$($pend -join ',')'" } else { Write-Host 'ok hardening items that are supported now and not yet right are the ones still to apply (already right and not-on-this-machine ones are not)' }
# Windows before 24H2 has no minimum SMB dialect: the item is "not on this machine", not a value of 0 to be changed
function Get-SmbServerConfiguration { [pscustomobject]@{ EnableSMB1Protocol = $false } }
$smbOld = Get-HardeningState ([pscustomobject]@{ id = 'smb-min-3'; type = 'smb_server'; name = 'Smb2DialectMin' }) 'Ethernet'
Remove-Item Function:\Get-SmbServerConfiguration
if ($smbOld.Supported) { $fail++; Write-Host "hardening: a missing SMB setting counts as supported (value $($smbOld.Value))" } else { Write-Host 'ok hardening a missing SMB setting is not on this machine' }
# audit mode must never weaken a protection that is already enforced
$itemsA = @([pscustomobject]@{ id = 'was-block'; type = 'asr_rule'; value = 'AuditMode' }, [pscustomobject]@{ id = 'was-unset'; type = 'asr_rule'; value = 'AuditMode' }, [pscustomobject]@{ id = 'smb-newer'; type = 'smb_server'; value = 768 }, [pscustomobject]@{ id = 'block-audited'; type = 'asr_rule'; value = 'Enabled' }, [pscustomobject]@{ id = 'folders-disk-block'; type = 'defender_preference'; value = 'AuditMode' })
$stA = @{ 'was-block' = 'Enabled'; 'was-unset' = 'NotConfigured'; 'smb-newer' = 785; 'block-audited' = 'AuditMode'; 'folders-disk-block' = 3 }
$setA = New-Object System.Collections.ArrayList
function Get-HardeningState { param($Item, [string]$Adapter) [pscustomobject]@{ Supported = $true; Value = $stA[[string]$Item.id] } }
function Set-HardeningState { param($Item, [string]$Adapter, $Value) [void]$setA.Add([string]$Item.id) }
Invoke-HardeningApply $itemsA 'Ethernet' { param($m) }
if (($setA -join ',') -ne 'was-unset,block-audited') { $fail++; Write-Host "hardening: expected to change only was-unset and block-audited (never to weaken), changed '$($setA -join ',')'" } else { Write-Host 'ok hardening an enforced rule is not turned back into audit, nor a newer SMB minimum lowered' }
Remove-Item Function:\Get-HardeningState, Function:\Set-HardeningState -ErrorAction SilentlyContinue
# the engine (dry run) has the second hardening pass, after the software stage and before the final steps
$o7 = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -WorkDir (Join-Path $tmpRoot 'w7') 2>&1 | Out-String
$pSoft = $o7.IndexOf('stage software'); $pLate = $o7.IndexOf('stage hardening_late'); $pFin = $o7.IndexOf('stage finalize')
if ($pLate -lt 0 -or $pLate -lt $pSoft -or $pLate -gt $pFin -or $o7 -notmatch 'DRYRUN would: apply the tweaks that were not possible before the software was installed') { $fail++; Write-Host "engine: no second hardening pass after the software stage (software at $pSoft, late pass at $pLate, finalize at $pFin)" } else { Write-Host 'ok engine   a second hardening pass runs after the software stage' }
# ===== end F-07

# ===== F-09: starting the deploy on a machine that is already deployed says so instead of "finished without problems"
. (Join-Path $root 'Deploy\Common.ps1')
$names9 = @(if (Get-Command Get-DeployStageNames -ErrorAction SilentlyContinue) { Get-DeployStageNames })
$w9 = Join-Path $tmpRoot 'done9'
New-Item -ItemType Directory -Force -Path $w9 | Out-Null
$stateFile = Join-Path $w9 'state.json'
$haveAd = [bool](Get-Command Test-DeployAllDone -ErrorAction SilentlyContinue)
$allDone = ([pscustomobject]@{ done = $names9; failures = @() } | ConvertTo-Json)
$partial = ([pscustomobject]@{ done = @($names9 | Select-Object -First 3); failures = @() } | ConvertTo-Json)
$adOk = $haveAd -and ($names9.Count -ge 8)
if ($haveAd) {
    $adOk = $adOk -and -not (Test-DeployAllDone $w9)                                  # no state file: a fresh machine
    Set-Content $stateFile $partial; $adOk = $adOk -and -not (Test-DeployAllDone $w9)  # some stages done
    Set-Content $stateFile $allDone; $adOk = $adOk -and (Test-DeployAllDone $w9)       # all of them
}
# the question the wizard asks: only when everything is done, 'Yes' = run all again, 'No' = leave, nothing asked on a fresh machine
$haveRa = [bool](Get-Command Resolve-AlreadyDeployed -ErrorAction SilentlyContinue)
$asked = New-Object System.Collections.ArrayList
$raOk = $haveRa
if ($haveRa) {
    $yes = { param($t) [void]$asked.Add($t); $true }; $no = { param($t) [void]$asked.Add($t); $false }
    Set-Content $stateFile $allDone
    $raOk = $raOk -and ((Resolve-AlreadyDeployed $w9 $yes) -eq 'redo') -and ((Resolve-AlreadyDeployed $w9 $no) -eq 'cancel') -and ($asked.Count -eq 2) -and ($asked[0] -match 'already been deployed')
    $asked.Clear(); Set-Content $stateFile $partial
    $raOk = $raOk -and ((Resolve-AlreadyDeployed $w9 $yes) -eq 'normal') -and ($asked.Count -eq 0)
}
# the engine on such a machine: a clear notice, no "finished without problems", nothing run; -Redo all runs every stage again
$e9 = Join-Path $tmpRoot 'engine9'
New-Item -ItemType Directory -Force -Path $e9 | Out-Null
Set-Content (Join-Path $e9 'state.json') $allDone
$prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$o9 = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -WorkDir $e9 2>&1 | Out-String
$c9 = $LASTEXITCODE
$r9 = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -WorkDir $e9 -Redo all 2>&1 | Out-String
$ErrorActionPreference = $prevEap
$noticeOk = ($o9 -match 'every stage is already marked done') -and ($o9 -match '-Redo') -and ($o9 -notmatch 'finished without problems') -and ($c9 -eq 0)
$redoAll = (@($names9 | Where-Object { $r9 -match ('(?m)\[INFO\] stage ' + $_ + '\r?$') }).Count -eq $names9.Count) -and ($r9 -notmatch 'already done')
# the stage list the wizard asks about is the engine's own: the dry run goes through exactly these stages, in this order
$order = @([regex]::Matches($r9, '(?m)\[INFO\] stage (\w+)\r?$') | ForEach-Object { $_.Groups[1].Value })
if (-not ($adOk -and $raOk -and $noticeOk -and $redoAll -and (($order -join ',') -eq ($names9 -join ',')))) { $fail++; Write-Host "already deployed: all-done detection=$adOk, the question and its answers=$raOk, engine notice instead of 'finished'=$noticeOk, -Redo all runs every stage=$redoAll, stage list matches the engine=$((($order -join ',') -eq ($names9 -join ',')))" } else { Write-Host 'ok engine   a machine that is already deployed gets a clear notice (and the wizard asks); -Redo all runs every stage again' }
# ===== end F-09

# ===== F-15: when C:\Deploy cannot be found at first logon the person at the screen is told, in a window that stays
$xml15 = [xml](Get-Content (Join-Path $root 'autounattend.xml') -Raw)
$cmds15 = @($xml15.SelectNodes("//*[local-name()='SynchronousCommand']") | ForEach-Object { [pscustomobject]@{ Order = [int]$_.Order; Line = [string]$_.CommandLine } } | Sort-Object Order)
$wiz15 = @($cmds15 | Where-Object { $_.Line -match 'Start-Wizard\.ps1' -and $_.Line -notmatch 'robocopy' }) | Select-Object -First 1
$d15 = Join-Path $tmpRoot 'first15'
New-Item -ItemType Directory -Force -Path $d15 | Out-Null
$missing = $null; $present = $null
if ($wiz15) {
    $run15 = { param($deployDir)   # the first-logon command with C:\Deploy replaced by another folder; the Windows "pause" reads from NUL
        $line = $wiz15.Line.Replace('C:\Deploy', $deployDir)
        $bat = Join-Path $d15 ('run-' + [guid]::NewGuid().ToString('N') + '.cmd')
        Set-Content -Path $bat -Encoding ASCII -Value ('@echo off' + [Environment]::NewLine + $line + ' < NUL')
        $o = & cmd.exe /d /c $bat 2>&1 | Out-String
        [pscustomobject]@{ Out = $o; Code = $LASTEXITCODE } }
    $missing = & $run15 (Join-Path $d15 'no-such-deploy')
    $startedWhenMissing = Test-Path (Join-Path $d15 'started.txt')   # the wizard must not have run
    $fake = Join-Path $d15 'Deploy'
    New-Item -ItemType Directory -Force -Path $fake | Out-Null
    Set-Content (Join-Path $fake 'Start-Wizard.ps1') -Encoding ASCII -Value "Set-Content -Path '$d15\\started.txt' -Value ('sta=' + [System.Threading.Thread]::CurrentThread.GetApartmentState())"
    $present = & $run15 $fake
}
$startedTxt = Join-Path $d15 'started.txt'
$msgOk = $missing -and ($missing.Out -match 'Deploy folder was not found') -and ($missing.Out -match 'Start-Wizard\.ps1') -and ($missing.Out -match 'USB') -and -not $startedWhenMissing
$startOk = $present -and (Test-Path $startedTxt) -and ((Get-Content $startedTxt -Raw) -match 'sta=STA')
if (-not $wiz15 -or -not $msgOk -or -not $startOk) { $fail++; Write-Host "first-logon command: found=$([bool]$wiz15), tells the person when the Deploy folder is missing=$msgOk, still starts the wizard (STA) when it is there=$startOk"; if ($missing) { ($missing.Out -split "`n" | Select-Object -First 4) | ForEach-Object { Write-Host "  $_" } } } else { Write-Host 'ok engine   the first-logon command says what to do when C:\Deploy is missing (and waits), and still starts the wizard when it is there' }
# ===== end F-15

# ===== F-17: adding an account to a user right keeps every other right and member of a machine with non-default rights
. (Join-Path $root 'Deploy\Common.ps1')
$crlf = "`r`n"
$inf17 = @('[Unicode]', 'Unicode=yes', '[Version]', 'signature="$CHICAGO$"', 'Revision=1', '[Privilege Rights]',
    'SeNetworkLogonRight = *S-1-1-0,*S-1-5-32-544,*S-1-5-32-545',
    'SeDenyNetworkLogonRight = Guest',
    'SeDenyRemoteInteractiveLogonRight = ',
    'SeServiceLogonRight = *S-1-5-80-0,*S-1-5-83-0,vagrant',
    'SeCreateSymbolicLinkPrivilege = *S-1-5-32-544,*S-1-5-83-0', '') -join $crlf   # a Docker / Hyper-V host: virtual accounts, a name instead of a SID, an empty list
$resolve17 = { param($n) if ($n -eq 'vagrant') { 'S-1-5-21-1-2-3-1001' } elseif ($n -eq 'Guest') { 'S-1-5-21-1-2-3-501' } else { $null } }
$mine = 'S-1-5-21-1-2-3-1005'
$have17 = [bool](Get-Command Add-SidToUserRightText -ErrorAction SilentlyContinue)
$bad17 = @()
if ($have17) {
    $other = { param($text, $right) @($text -split "`r?`n" | Where-Object { $_ -notmatch ('^' + $right + '\s*=') }) -join '|' }
    $r1 = Add-SidToUserRightText $inf17 'SeDenyNetworkLogonRight' $mine $resolve17
    if (-not $r1.Changed -or $r1.Text -notmatch ('(?m)^SeDenyNetworkLogonRight = Guest,\*' + $mine + '\r$') -or (& $other $r1.Text 'SeDenyNetworkLogonRight') -ne (& $other $inf17 'SeDenyNetworkLogonRight') -or -not $r1.Text.Contains($crlf) -or $r1.Text -match '(?<!\r)\n') { $bad17 += 'append to a list, rest and CRLF untouched' }
    $r2 = Add-SidToUserRightText $inf17 'SeDenyRemoteInteractiveLogonRight' $mine $resolve17
    if (-not $r2.Changed -or $r2.Text -notmatch ('(?m)^SeDenyRemoteInteractiveLogonRight = \*' + $mine + '\r$')) { $bad17 += 'empty list gets no leading comma' }
    $r3 = Add-SidToUserRightText $inf17 'SeNetworkLogonRight' 'S-1-5-32-544' $resolve17
    if ($r3.Changed -or $r3.Text -ne $inf17) { $bad17 += 'a SID already listed changes nothing' }
    $r4 = Add-SidToUserRightText $inf17 'SeServiceLogonRight' 'S-1-5-21-1-2-3-1001' $resolve17
    if ($r4.Changed -or $r4.Text -ne $inf17) { $bad17 += 'an account listed by name changes nothing' }
    $r5 = Add-SidToUserRightText $inf17 'SeServiceLogonRight' 'S-1-5-80' $resolve17
    if (-not $r5.Changed -or $r5.Text -notmatch '(?m)^SeServiceLogonRight = \*S-1-5-80-0,\*S-1-5-83-0,vagrant,\*S-1-5-80\r$') { $bad17 += 'a SID that is the start of a listed one is still added' }
    $r6 = Add-SidToUserRightText $inf17 'SeDebugPrivilege' $mine $resolve17
    if (-not $r6.Changed -or $r6.Text -notmatch ('(?m)^\[Privilege Rights\]\r\nSeDebugPrivilege = \*' + $mine + '\r\n')) { $bad17 += 'a missing right is added under [Privilege Rights]' }
    $lf = $inf17.Replace($crlf, "`n")
    $r7 = Add-SidToUserRightText $lf 'SeDenyNetworkLogonRight' $mine $resolve17
    if ($r7.Text -match "`r" -or $r7.Text -notmatch ('(?m)^SeDenyNetworkLogonRight = Guest,\*' + $mine + '$')) { $bad17 += 'LF text stays LF' }
    if (-not (Test-SidInUserRightText $r1.Text 'SeDenyNetworkLogonRight' $mine $resolve17) -or (Test-SidInUserRightText $inf17 'SeDenyNetworkLogonRight' $mine $resolve17)) { $bad17 += 'membership check' }
}
if (-not $have17 -or $bad17.Count) { $fail++; Write-Host ('user rights text: ' + ($(if (-not $have17) { 'Add-SidToUserRightText not found' } else { 'wrong: ' + ($bad17 -join '; ') }))) } else { Write-Host 'ok accounts a user right is extended without touching other rights, members, line endings or an empty list' }
# the real export of this Windows reads as expected (secedit /export only writes a file; it needs elevation, so it is skipped without)
$isAdm17 = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdm17) {
    $exp17 = Join-Path $tmpRoot 'secpol17.inf'
    & secedit.exe /export /cfg $exp17 /areas USER_RIGHTS | Out-Null
    $t17 = Get-Content $exp17 -Raw
    if ($LASTEXITCODE -ne 0 -or $t17 -notmatch '(?m)^\[Privilege Rights\]' -or -not $have17 -or -not (Test-SidInUserRightText $t17 'SeBackupPrivilege' 'S-1-5-32-544' $resolve17)) { $fail++; Write-Host 'user rights: this machine''s secedit export could not be read the way Add-UserRight reads it' } else { Write-Host 'ok accounts the real secedit export of this machine reads the way Add-UserRight reads it' }
} else { Write-Host 'skip user rights export (not elevated)' }
# ===== end F-17

# ===== F-18: one unreachable download site must not skip the packages that do not need it
. (Join-Path $root 'Deploy\Common.ps1')
$haveTh = [bool](Get-Command Test-InternetHosts -ErrorAction SilentlyContinue)
$bad18 = @()
if ($haveTh) {
    $probe18 = { param($uri) if ($script:up18 -notcontains $uri) { throw 'no answer' } }
    $script:up18 = @('https://community.chocolatey.org', 'https://github.com')
    $all = Test-InternetHosts -Probe $probe18
    if (-not ($all.Ok -and $all.ChocolateyUp)) { $bad18 += 'both reachable' }
    $script:up18 = @('https://github.com')
    $chocoDown = Test-InternetHosts -Probe $probe18
    if (-not ($chocoDown.Ok -and -not $chocoDown.ChocolateyUp -and $chocoDown.Detail -match 'community.chocolatey.org does not answer' -and $chocoDown.Detail -match 'pinget, scoop and local')) { $bad18 += 'Chocolatey site down, GitHub up: still online, Chocolatey marked down' }
    $script:up18 = @('https://community.chocolatey.org')
    $ghDown = Test-InternetHosts -Probe $probe18
    if (-not ($ghDown.Ok -and $ghDown.ChocolateyUp)) { $bad18 += 'only GitHub down: online' }
    $script:up18 = @()
    $none = Test-InternetHosts -Probe $probe18
    if ($none.Ok -or $none.ChocolateyUp) { $bad18 += 'nothing answers: not online' }
}
if (-not $haveTh -or $bad18.Count) { $fail++; Write-Host ('network hosts: ' + $(if (-not $haveTh) { 'Test-InternetHosts not found' } else { 'wrong: ' + ($bad18 -join '; ') })) } else { Write-Host 'ok engine   the network counts as working when the Chocolatey site or GitHub answers; a dead Chocolatey site no longer skips pinget, scoop and local packages' }
# ===== end F-18

# ===== DRVSRC: driver sources other than SDI: SDIO is found like SDI, and a vendor driver pack (a Dell model, say) used as a folder works
. (Join-Path $root 'Deploy\Common.ps1')
. (Join-Path $root 'Tools\Usb-Lib.ps1')
$haveFd = [bool](Get-Command Find-DriverInstallerExe -ErrorAction SilentlyContinue)
$fdCases = @(
    @{ files = @('SDI_R9999.exe', 'SDI_x64_R9999.exe'); want = 'SDI_x64_R9999.exe' },
    @{ files = @('SDIO_R789.exe'); want = 'SDIO_R789.exe' },
    @{ files = @('SDIO_R789.exe', 'SDIO_x64_R789.exe'); want = 'SDIO_x64_R789.exe' },
    @{ files = @('SDI-drv.exe', 'SDI64-drv.exe'); want = 'SDI64-drv.exe' },
    @{ files = @('setup64.exe', 'readme.txt'); want = $null },
    @{ files = @(); want = $null })
$fdBad = @()
foreach ($c in $fdCases) {
    $d = Join-Path $tmpRoot ('fd-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    foreach ($f in $c.files) { Set-Content -Path (Join-Path $d $f) -Value 'x' }
    $got = $null; if ($haveFd) { $got = Find-DriverInstallerExe $d }
    $gotName = $(if ($got) { Split-Path $got -Leaf } else { $null })
    if (-not $haveFd -or $gotName -ne $c.want) { $fdBad += ('{0} -> {1}' -f ($c.files -join '+'), $gotName) }
}
if (-not $haveFd -or $fdBad.Count) { $fail++; Write-Host ('driver installer exe: ' + $(if (-not $haveFd) { 'Find-DriverInstallerExe not found' } else { 'wrong: ' + ($fdBad -join '; ') })) } else { Write-Host 'ok drivers  the driver installer is found as SDI or SDIO, the 64-bit build first' }
# Find-DriverInstaller: browsed exe, then the configured folder, then \Deploy\SDI, \SDI*, \install\SDI*, \Tools\SDI* on each drive
# (folders stand in for drives); a browsed exe that is gone (another drive letter after a restart) falls through to the search;
# a copy with driver packs beats a newer one without; nothing found = $null
. (Join-Path $root 'Deploy\Common.ps1')
$fdr = Join-Path $tmpRoot 'find-sdi'
$mk = { param($rel, [switch]$Packs) $d = Join-Path $fdr $rel; New-Item -ItemType Directory -Force -Path $d | Out-Null; $n = 'SDI_x64_R' + ([regex]::Match($rel, 'R(\d+)').Groups[1].Value) + '.exe'; Set-Content (Join-Path $d $n) 'x'; if ($Packs) { New-Item -ItemType Directory -Force -Path (Join-Path $d 'drivers') | Out-Null; Set-Content (Join-Path $d 'drivers\DP_LAN.7z') 'x' }; Join-Path $d $n }
$cfgExe = & $mk 'configured\SDI_R1000'
$d1Exe = & $mk 'drive1\install\SDI_R3000'
$d2Exe = & $mk 'drive2\install\SDI_R2601' -Packs
$d3Exe = & $mk 'drive3\Tools\SDI_R2500' -Packs
$null = & $mk 'drive3\deep\er\SDI_R9000' -Packs   # not one of the places: never found
$drives = @((Join-Path $fdr 'drive1'), (Join-Path $fdr 'drive2'), (Join-Path $fdr 'drive3'))
foreach ($dr in $drives) { Set-Content (Join-Path $dr 'w11ppi-manifest.txt') 'W11PPI USB manifest' }   # W11PPI drives: only those are searched
$foreign = Join-Path $fdr 'foreign'   # another stick: the newest SDI with driver packs, but no W11PPI mark
$null = & $mk 'foreign\install\SDI_R9999' -Packs
$ownStick = Join-Path $fdr 'ownstick'   # W11PPI's own stick: marked by w11ppi\stick.id alone
$osExe = & $mk 'ownstick\install\SDI_R2700' -Packs
New-Item -ItemType Directory -Force -Path (Join-Path $ownStick 'w11ppi') | Out-Null; Set-Content (Join-Path $ownStick 'w11ppi\stick.id') 'x'
$fdrBad = @()
$h = Find-DriverInstaller -Exe $d1Exe -Folder (Split-Path $cfgExe) -Roots $drives; if ($h.Exe -ne $d1Exe -or $h.How -ne 'browsed') { $fdrBad += "browsed: $($h.Exe) $($h.How)" }
$h = Find-DriverInstaller -Exe (Join-Path $fdr 'gone\SDI_x64_R1.exe') -Folder (Split-Path $cfgExe) -Roots $drives; if ($h.Exe -ne $cfgExe -or $h.How -ne 'configured folder') { $fdrBad += "configured: $($h.Exe) $($h.How)" }
$h = Find-DriverInstaller -Exe (Join-Path $fdr 'gone\SDI_x64_R1.exe') -Folder (Join-Path $fdr 'nothing-here') -Roots $drives; if ($h.Exe -ne $d2Exe -or $h.How -notlike 'found on*' -or $h.Packs -ne 1 -or $h.Release -ne 2601) { $fdrBad += "drives (packs, then newest): $($h.Exe) $($h.How) packs=$($h.Packs) rel=$($h.Release)" }
$h = Find-DriverInstaller -Folder (Join-Path $fdr 'nothing-here') -Roots @((Join-Path $fdr 'drive3')); if ($h.Exe -ne $d3Exe) { $fdrBad += "Tools\SDI* place: $($h.Exe)" }
$h = Find-DriverInstaller -Folder (Join-Path $fdr 'nothing-here') -Roots @((Join-Path $fdr 'nothing-here')); if ($null -ne $h) { $fdrBad += "nothing should be found: $($h.Exe)" }
$h = Find-DriverInstaller -Folder (Join-Path $fdr 'nothing-here') -Roots @($foreign); if ($null -ne $h) { $fdrBad += "a drive without a W11PPI mark was searched: $($h.Exe)" }
$h = Find-DriverInstaller -Folder (Join-Path $fdr 'nothing-here') -Roots (@($foreign) + $drives); if ($h.Exe -ne $d2Exe) { $fdrBad += "the unmarked drive's newer SDI won: $($h.Exe)" }
$h = Find-DriverInstaller -Folder (Join-Path $fdr 'nothing-here') -Roots @($ownStick); if ($h.Exe -ne $osExe) { $fdrBad += "own stick (w11ppi\stick.id) not searched: $($h.Exe)" }
if ($fdrBad.Count) { $fail++; Write-Host ('Find-DriverInstaller wrong: ' + ($fdrBad -join '; ')) } else { Write-Host 'ok drivers  SDI lookup: browsed, then the folder, then \install\SDI* and the other places on W11PPI drives only; driver packs, then the newest release, win' }
# Find-W11di: configured exe, then W11DI.exe in the configured folder, then \Deploy\W11DI, \W11DI*, \install\W11DI*, \Tools\W11DI* on
# W11PPI drives only. Get-W11diPacks: its own packs folder when it holds packs, else the drivers folder of the SDI copy found.
$wd = Join-Path $tmpRoot 'find-w11di'
$wmk = { param($rel) $d = Join-Path $wd $rel; New-Item -ItemType Directory -Force -Path $d | Out-Null; $e = Join-Path $d 'W11DI.exe'; Set-Content $e 'x'; $e }
$wCfgExe = & $wmk 'configured'
$wStickExe = & $wmk 'stick\install\W11DI'
$null = & $wmk 'foreign\install\W11DI'
Set-Content (Join-Path $wd 'stick\w11ppi-manifest.txt') 'W11PPI USB manifest'
$wBad = @()
$h = Find-W11di -Exe $wCfgExe -Folder (Join-Path $wd 'nothing') -Roots @(); if ($h.Exe -ne $wCfgExe -or $h.How -ne 'configured exe') { $wBad += "exe: $($h.Exe) $($h.How)" }
$h = Find-W11di -Folder (Split-Path $wCfgExe) -Roots @(); if ($h.Exe -ne $wCfgExe -or $h.How -ne 'configured folder') { $wBad += "folder: $($h.Exe) $($h.How)" }
$h = Find-W11di -Exe (Join-Path $wd 'gone\W11DI.exe') -Folder (Join-Path $wd 'nothing') -Roots @((Join-Path $wd 'foreign'), (Join-Path $wd 'stick')); if ($h.Exe -ne $wStickExe -or $h.How -notlike 'found on*') { $wBad += "stick: $($h.Exe) $($h.How)" }
$h = Find-W11di -Folder (Join-Path $wd 'nothing') -Roots @((Join-Path $wd 'foreign')); if ($null -ne $h) { $wBad += "a drive without a W11PPI mark was searched: $($h.Exe)" }
$ownPacks = Join-Path $wd 'packs'; New-Item -ItemType Directory -Force -Path $ownPacks | Out-Null
$p = Get-W11diPacks ([pscustomobject]@{ packs = $ownPacks }) ([pscustomobject]@{ folder = (Split-Path $d2Exe) }) -Roots @(); if ($p -ne (Join-Path (Split-Path $d2Exe) 'drivers')) { $wBad += "empty own packs folder should fall back to SDI's: $p" }
Set-Content (Join-Path $ownPacks 'DP_Test.7z') 'x'
$p = Get-W11diPacks ([pscustomobject]@{ packs = $ownPacks }) ([pscustomobject]@{ folder = (Split-Path $d2Exe) }) -Roots @(); if ($p -ne $ownPacks) { $wBad += "own packs folder should win: $p" }
$p = Get-W11diPacks ([pscustomobject]@{ packs = '' }) ([pscustomobject]@{ folder = (Split-Path $cfgExe) }) -Roots @(); if ($null -ne $p) { $wBad += "an SDI copy without packs gives no packs: $p" }
$shipW = (Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json).drivers.w11di
$ownerW = (Get-Content (Join-Path $root 'Deploy\Profiles\Machines\example.json') -Raw | ConvertFrom-Json).config.drivers.w11di
if ($null -eq $shipW -or $shipW.enabled -ne $false -or $shipW.folder -ne 'C:\Deploy\W11DI' -or $null -eq $ownerW -or $ownerW.enabled -ne $true) { $wBad += 'config.json must ship W11DI off (folder C:\Deploy\W11DI) and the example preset must turn it on' }
if ($wBad.Count) { $fail++; Write-Host ('W11DI lookup wrong: ' + ($wBad -join '; ')) } else { Write-Host 'ok drivers  W11DI lookup: exe, folder, then W11PPI drives only; packs from its own folder or the SDI copy; off by default, on in the example preset' }

# W11DI must end by itself between two driver packages (-StopAfter) well before the deploy kills it, also with the smallest limit; its
# exit codes: 0 fine, 3010 restart, 1 and 2 a failure
$wsBad = @()
foreach ($case in @(@{ min = 1; code = 0; fail = '' }, @{ min = 30; code = 3010; fail = '' }, @{ min = 30; code = 1; fail = 'did not install every driver' }, @{ min = 30; code = 2; fail = 'too old' })) {
    $r = & {
        $DryRun = $false; $WorkDir = Join-Path $tmpRoot 'w11di-stop'; $LogPath = Join-Path $tmpRoot 'w11di-stop.log'
        $Config = [pscustomobject]@{ drivers = [pscustomobject]@{ w11di = [pscustomobject]@{ enabled = $true; wait_minutes = $case.min } } }
        . (Join-Path $root 'Deploy\Engine\Core.ps1')
        . (Join-Path $root 'Deploy\Engine\Drivers.ps1')
        $script:Failures = New-Object System.Collections.ArrayList; $script:RebootRequested = $false; $script:wsCall = $null
        function Find-W11di { [pscustomobject]@{ Exe = 'W11DI.exe'; How = 'stand-in' } }
        function Get-W11diPacks { 'C:\packs' }
        function Invoke-WithTimeout { param([string]$File, [string[]]$ArgumentList = @(), [int]$Minutes = 5, [string]$LogPath = '')
            $script:wsCall = [pscustomobject]@{ Stop = [int]$ArgumentList[[array]::IndexOf($ArgumentList, '-StopAfter') + 1]; Kill = $Minutes }; $case.code }
        Remove-Item $LogPath -Force -ErrorAction SilentlyContinue
        Install-W11diDrivers | Out-Null
        [pscustomobject]@{ Call = $script:wsCall; Failures = $script:Failures.Count; Log = (Get-Content $LogPath -Raw); Reboot = $script:RebootRequested }
    }
    $failOk = $(if ($case.fail) { $r.Failures -eq 1 -and $r.Log -match $case.fail } else { $r.Failures -eq 0 })
    if ($r.Call.Stop -ne $case.min -or $r.Call.Kill -lt $case.min + 10 -or -not $failOk -or $r.Reboot -ne ($case.code -eq 3010)) {
        $wsBad += "minutes=$($case.min) exit=$($case.code): stop=$($r.Call.Stop) kill=$($r.Call.Kill) reboot=$($r.Reboot) failures=$($r.Failures)"
    }
}
$script:Failures = New-Object System.Collections.ArrayList; $script:RebootRequested = $false
if ($wsBad.Count) { $fail++; Write-Host ('W11DI time limit wrong: ' + ($wsBad -join '; ')) } else { Write-Host 'ok drivers  W11DI stops by itself between two drivers, well before the deploy kills it; its exit codes are told apart' }
# a vendor pack unpacked into Deploy\Drivers\<name>\ with a machine.json (the README's Dell example)
$dr = Join-Path $tmpRoot 'dell-drivers'
$pack = Join-Path $dr 'Drivers\Dell-OptiPlex-7090'
New-Item -ItemType Directory -Force -Path (Join-Path $pack 'Net-Intel-I219'), (Join-Path $pack 'Storage-RST\x64') | Out-Null
Set-Content (Join-Path $pack 'Net-Intel-I219\e1d.inf') '[Version]'; Set-Content (Join-Path $pack 'Storage-RST\x64\iaStorVD.inf') '[Version]'
([pscustomobject]@{ manufacturer = 'Dell Inc.'; model = 'OptiPlex 7090'; board = '' } | ConvertTo-Json) | Set-Content (Join-Path $pack 'machine.json')
$mkId = { param($mf, $md, $bd) [pscustomobject]@{ manufacturer = $mf; model = $md; board = $bd } }
$here = @(Get-LocalDriverFolders $dr (& $mkId 'Dell Inc.' 'OptiPlex 7090' '0ABC12'))
$other = @(Get-LocalDriverFolders $dr (& $mkId 'Dell Inc.' 'Latitude 5440' '0XYZ99'))
$setup = @((Get-UsbContents (Join-Path $dr '') (Join-Path $dr 'Drivers')).SetupDrivers)
$dellOk = ($here.Count -eq 1) -and $here[0].Included -and ($here[0].InfCount -eq 2) -and ($other.Count -eq 1) -and -not $other[0].Included -and ($other[0].Reason -match 'another computer') -and ($setup.Count -eq 1) -and ($setup[0].Package -eq 'Net-Intel-I219') -and ($setup[0].Machine -eq 'Dell-OptiPlex-7090')
if (-not $dellOk) { $fail++; Write-Host "vendor pack folder: used on the matching model=$($here.Count -eq 1 -and $here[0].Included), skipped on another model=$($other.Count -eq 1 -and -not $other[0].Included), only the Net- folder goes to Setup=$($setup.Count -eq 1)" } else { Write-Host 'ok drivers  a vendor pack folder with machine.json is used on its model only, and its Net-/SCSIAdapter-/HDC- folders also go to Setup' }
# ===== end DRVSRC

# ===== F-03: the default patch window falls after Patch Tuesday (the second Tuesday), every month
. (Join-Path $root 'Deploy\Common.ps1')
$missed = @(); $third = @()
foreach ($i in 0..35) {
    $m = (Get-Date -Year 2026 -Month 1 -Day 1).AddMonths($i)
    $days = 1..[DateTime]::DaysInMonth($m.Year, $m.Month) | ForEach-Object { Get-Date -Year $m.Year -Month $m.Month -Day $_ }
    $patchTuesday = @($days | Where-Object { $_.DayOfWeek -eq 'Tuesday' })[1]
    $firstSun = @($days | Where-Object { $_.DayOfWeek -eq 'Sunday' })[0]
    $thirdSun = @($days | Where-Object { $_.DayOfWeek -eq 'Sunday' })[2]
    if ($thirdSun.Day -le $patchTuesday.Day) { $third += $m.ToString('yyyy-MM') }
    if ($firstSun.Day -le $patchTuesday.Day) { $missed += $m.ToString('yyyy-MM') }
}
$f03cfg = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
Set-Prop $f03cfg.settings 'patch_window' ([pscustomobject]@{ enabled = $true })   # no week, day or time given: the engine's own defaults
$f03path = Join-Path $tmpRoot 'f03.json'
$f03cfg | ConvertTo-Json -Depth 10 | Set-Content -Path $f03path -Encoding ASCII
$f03out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $f03path -WorkDir (Join-Path $tmpRoot 'w03') 2>&1 | Out-String
$cfgDefault = (Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json).settings.patch_window
if ($third.Count -or $missed.Count -ne 36 -or $f03out -notmatch 'would install the patch window: third SUN at 03:00' -or $cfgDefault.week -ne 'third') { $fail++; Write-Host "patch window default: third Sunday misses Patch Tuesday in [$($third -join ',')], first Sunday misses it in $($missed.Count) of 36 months; engine default and config.json say third=$($f03out -match 'patch window: third SUN') / '$($cfgDefault.week)'" } else { Write-Host 'ok patch    default window is the third Sunday: after Patch Tuesday in every month (the first Sunday was before it in all of them)' }
# ===== end F-03

# ===== VMRUN-1: the widgets button is hidden by policy; the per-user TaskbarDa value is refused by Windows 11 ("Access is denied" in the VM run)
$vr1cfg = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
$vr1cfg.desktop.hide_widgets = $true
$vr1path = Join-Path $tmpRoot 'vmrun1.json'
$vr1cfg | ConvertTo-Json -Depth 10 | Set-Content -Path $vr1path -Encoding ASCII
$vr1out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $vr1path -WorkDir (Join-Path $tmpRoot 'w-vmrun1') 2>&1 | Out-String
if ($vr1out -match 'TaskbarDa' -or $vr1out -notmatch 'hide the widgets by policy[^\r\n]*AllowNewsAndInterests = 0') { $fail++; Write-Host 'desktop: hide_widgets must be done by the Allow-widgets policy, not by the protected per-user TaskbarDa value'; ($vr1out -split "`n" | Select-String 'idget|TaskbarDa' | Select-Object -First 4) | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'ok desktop  hide_widgets uses the Allow-widgets policy (the per-user TaskbarDa value is protected by Windows)' }
# ===== end VMRUN-1

# ===== VMRUN-2: a gateway that does not answer ping (Hyper-V Default Switch) must not make a harmless network card tweak look like a lost network
. (Join-Path $root 'Deploy\Hardening-Lib.ps1')
$vr2up   = { param($n) [pscustomobject]@{ Up = $true; Gateway = '192.0.2.1' } }
$vr2down = { param($n) [pscustomobject]@{ Up = $false; Gateway = '' } }
$vr2a = $null; $vr2b = $null; $vr2c = $null; $vr2d = $null
try {
    $vr2a = Test-NetworkBack 'x' 2 -Probe $vr2up -Ping { param($ip) $false } -Internet { $true }     # no ping answer, internet works: back
    $vr2b = Test-NetworkBack 'x' 1 -Probe $vr2up -Ping { param($ip) $false } -Internet { $false }    # nothing answers: not back
    $vr2c = Test-NetworkBack 'x' 2 -Probe $vr2up -Ping { param($ip) $true } -Internet { $false }     # the gateway answers: back
    $vr2d = Test-NetworkBack 'x' 1 -Probe $vr2down -Ping { param($ip) $true } -Internet { $true }    # link down: not back
} catch { Write-Host "  Test-NetworkBack: $($_.Exception.Message)" }
if ($vr2a -ne $true -or $vr2b -ne $false -or $vr2c -ne $true -or $vr2d -ne $false) { $fail++; Write-Host "hardening: Test-NetworkBack with a gateway that ignores ping but a working internet=$vr2a (want True), nothing answering=$vr2b (False), gateway ping ok=$vr2c (True), link down=$vr2d (False)" } else { Write-Host 'ok harden   a card change counts as back when the link is up and the gateway OR the internet answers' }
# ===== end VMRUN-2

# ===== VMRUN-3: packages that failed in the VM run (no Chocolatey package / vendor link answers 404) are not part of the default selection
$vr3out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -WorkDir (Join-Path $tmpRoot 'w-vmrun3') 2>&1 | Out-String
foreach ($vr3id in @('aimp')) {
    if ($vr3out -match "would install[^\r\n]*choco:$vr3id\b" -or $vr3out -notmatch "skip \(disabled\) (choco|pinget):$vr3id\b") { $fail++; Write-Host "software: choco:$vr3id failed in the VM run and must be off by default (enabled: false in its pack)" } else { Write-Host "ok software choco:$vr3id is off by default (failed in the VM run)" }
}
# ===== end VMRUN-3

# ===== VMRUN-4: the plain-text initial password is blanked in an exported script that is read-only (a Deploy folder copied off a DVD or ISO)
. (Join-Path $root 'Deploy\Common.ps1')
$vr4dir = Join-Path $tmpRoot 'vmrun4\Presets\default'
New-Item -ItemType Directory -Force -Path $vr4dir | Out-Null
$vr4file = Join-Path $vr4dir 'Run-ro.ps1'
[IO.File]::WriteAllText($vr4file, "`$InitialPassword = 'Secret-Pw-2026'`r`n`$x = 1`r`n", (New-Object System.Text.ASCIIEncoding))
Set-ItemProperty -Path $vr4file -Name IsReadOnly -Value $true
$vr4n = Clear-RunScriptPasswords (Join-Path $tmpRoot 'vmrun4\Presets')
$vr4text = [IO.File]::ReadAllText($vr4file)
if ($vr4n -ne 1 -or $vr4text -match 'Secret-Pw-2026') { $fail++; Write-Host "password: a read-only exported script kept its plain-text password (blanked $vr4n file(s), password still there: $($vr4text -match 'Secret-Pw-2026'))" } else { Write-Host 'ok password a read-only exported script (Deploy copied off a DVD) is blanked too' }
Set-ItemProperty -Path $vr4file -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue
# ===== end VMRUN-4

# ===== TIERS: the software catalog has tiers; by default only the core tier is installed, software_tiers adds more, an explicit enabled:false wins
. (Join-Path $root 'Deploy\Common.ps1')
$tierRun = {
    param($tiers)
    $c = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
    if ($null -ne $tiers) { Set-Prop $c 'software_tiers' @($tiers) }
    $p = Join-Path $tmpRoot ('tier-' + [guid]::NewGuid().ToString('N') + '.json')
    $c | ConvertTo-Json -Depth 10 | Set-Content -Path $p -Encoding ASCII
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $p -WorkDir (Join-Path $tmpRoot ('w-' + [guid]::NewGuid().ToString('N'))) 2>&1 | Out-String
}
$t0 = & $tierRun $null
$t1 = & $tierRun @('core', 'optional', 'heavy')
$t0ok = ($t0 -match 'would install[^\r\n]*choco:git\b') -and ($t0 -match 'would install[^\r\n]*choco:vlc\b') -and ($t0 -notmatch 'would install[^\r\n]*choco:calibre\b') -and ($t0 -notmatch 'would install[^\r\n]*choco:visualstudio2026buildtools') -and ($t0 -match 'skip \(tier heavy is not selected\) (choco|pinget):calibre')
$t1ok = ($t1 -match 'would install[^\r\n]*choco:calibre\b') -and ($t1 -match 'would install[^\r\n]*choco:visualstudio2026-workload-vctools') -and ($t1 -match 'skip \(disabled\) choco:filezilla\.server') -and ($t1 -notmatch 'would install[^\r\n]*choco:filezilla\.server')
$tierProblems = @()
$tierSeen = 0
# not -Filter '[0-9]*.json': a file-system filter has no character classes, it matches nothing and this loop would check no package at all
foreach ($pf in @(Get-ChildItem (Join-Path $root 'Deploy\Packs') | Where-Object { $_.Name -match '^\d.*\.json$' })) {
    foreach ($pp in @((Get-Content $pf.FullName -Raw | ConvertFrom-Json).packages)) {
        $tierSeen++
        if (-not $pp.PSObject.Properties['tier'] -and (Get-Opt $pp 'enabled' $true) -ne $false) { $tierProblems += "$($pf.Name): $($pp.id)" }
    }
}
if ($tierSeen -lt 10) { $tierProblems += "only $tierSeen packages were looked at" }
$noTier = [pscustomobject]@{ manager = 'choco'; id = 'x' }
$cfgT = [pscustomobject]@{ software_tiers = @('core') }
$explicit = [pscustomobject]@{ manager = 'choco'; id = 'y'; tier = 'heavy'; enabled = $true }
$unitOk = (Test-PackageDefaultOn $noTier $cfgT) -and (Test-PackageDefaultOn $explicit $cfgT) -and -not (Test-PackageDefaultOn ([pscustomobject]@{ id = 'z'; tier = 'optional' }) $cfgT) -and (Test-PackageDefaultOn ([pscustomobject]@{ id = 'z'; tier = 'optional' }) ([pscustomobject]@{ software_tiers = @('core', 'optional') }))
if (-not $t0ok -or -not $t1ok -or $tierProblems.Count -or -not $unitOk) { $fail++; Write-Host "software tiers: default run installs core only=$t0ok, all tiers on installs everything but disabled=$t1ok, every enabled pack package has a tier=$($tierProblems.Count -eq 0) ($($tierProblems -join ', ')), rule=$unitOk" } else { Write-Host 'ok software the catalog has tiers: core is installed by default, optional and heavy only when software_tiers says so, enabled:false always wins' }
# ===== end TIERS

# ===== LICENSES and LOCAL-ONLY: licence helpers, the local-only rule, and the wizard with two local-only fixture programs (one installer missing, one present)
$presentFile = Join-Path $tmpRoot 'zz-local-present.exe'
Set-Content -Path $presentFile -Value 'x'
$lo1 = [pscustomobject]@{ manager = 'local'; id = 'Installers\nope.exe' }
$lo2 = [pscustomobject]@{ manager = 'local'; id = 'Installers\nope.exe'; sources = [pscustomobject]@{ winget = 'A.B' } }
$lo3 = [pscustomobject]@{ manager = 'choco'; id = 'x'; local_only = $true; sources = [pscustomobject]@{ local = 'Installers\nope.exe' } }
$lo4 = [pscustomobject]@{ manager = 'choco'; id = 'x' }
$lo5 = [pscustomobject]@{ manager = 'local'; id = $presentFile }
$licOk = (Test-OpenLicense 'MIT') -and (Test-OpenLicense 'public-domain') -and (Test-OpenLicense 'GPL-3.0-or-later') -and -not (Test-OpenLicense 'freeware') -and -not (Test-OpenLicense 'Proprietary') -and -not (Test-OpenLicense '') `
    -and ((Get-LicenseLabel ([pscustomobject]@{ license = 'GPL-3.0-or-later' })) -eq 'GPL-3.0+') -and ((Get-LicenseLabel ([pscustomobject]@{ license = 'GPL-2.0-only' })) -eq 'GPL-2.0') -and ((Get-LicenseLabel ([pscustomobject]@{ id = 'x' })) -eq 'unknown')
$localOk = (Test-LocalOnlyPackage $lo1) -and -not (Test-LocalOnlyPackage $lo2) -and (Test-LocalOnlyPackage $lo3) -and -not (Test-LocalOnlyPackage $lo4) `
    -and ((Get-LocalInstallerProblem $lo1 $tmpRoot) -match 'installer not found') -and ($null -eq (Get-LocalInstallerProblem $lo2 $tmpRoot)) -and ((Get-LocalInstallerProblem $lo3 $tmpRoot) -match 'installer not found') `
    -and ($null -eq (Get-LocalInstallerProblem $lo4 $tmpRoot)) -and ($null -eq (Get-LocalInstallerProblem $lo5 $tmpRoot))
$lf = Get-Content $wfix -Raw -Encoding UTF8 | ConvertFrom-Json
$lf | Add-Member -NotePropertyName software -NotePropertyValue ([pscustomobject]@{ local_test = @(
    [pscustomobject]@{ manager = 'local'; id = 'zz-missing-installer.exe'; name = 'Local missing'; desc = 'test'; genre = 'Test'; license = 'MIT'; tier = 'optional' },
    [pscustomobject]@{ manager = 'local'; id = $presentFile; name = 'Local present'; desc = 'test'; genre = 'Test'; license = 'MIT'; tier = 'optional' }) }) -Force
$lfPath = Join-Path $tmpRoot 'wizard-local-fixture-config.json'
[IO.File]::WriteAllText($lfPath, ($lf | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
$lout = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Deploy\Start-Wizard.ps1') -SelfTest -ConfigPath $lfPath -WorkDir (Join-Path $tmpRoot 'wizard-local-work') 2>&1 | Out-String
$wizLocalOk = ($lout -match 'SELFTEST OK') -and ($lout -match 'SELFTEST local-only ok')
if (-not $licOk -or -not $localOk -or -not $wizLocalOk) { $fail++; Write-Host "licences / local-only: licence helpers=$licOk, local-only rule=$localOk, wizard greys out a missing installer=$wizLocalOk"; if (-not $wizLocalOk) { ($lout -split "`n" | Select-Object -Last 8) | ForEach-Object { Write-Host "  $_" } } }
else { Write-Host 'ok software licences are classified (open, freeware, proprietary), a local-only program without its installer is greyed out in the wizard and skipped by the tier tick boxes' }
# ===== end LICENSES and LOCAL-ONLY

# ===== PROGRESS: the engine's progress window (step 2 of 2): what it shows is worked out from the log and state.json, it is started by the engine
# (never in a dry run) and carries the 2/2 logo
. (Join-Path $root 'Deploy\Progress-Lib.ps1')
$pl = {
    param([string[]]$Msgs)   # "LEVEL|message" -> log lines one second apart
    $t = Get-Date '2026-10-24T13:50:00'
    $i = 0
    foreach ($m in $Msgs) { $lvl, $txt = $m.Split('|', 2); $i++; '{0} [{1}] {2}' -f $t.AddSeconds($i).ToString('s'), $lvl, $txt }
}
$stageKeys = @((Get-DeployStageNames))
$labelKeys = @((Get-ProgressStageLabels).Keys)
$labelsOk = (($stageKeys -join ',') -eq ($labelKeys -join ','))   # every engine stage has a label, in the engine's order
# a: just started
$va = Get-ProgressView @(& $pl @('INFO|start (DryRun=False) config=x profile=none')) $null
$aOk = ($va.Current -eq 'accounts') -and ($va.StageNo -eq 1) -and ($va.Percent -eq 0) -and ($va.Step -eq 'Starting...') -and -not $va.Finished
# b: in the software stage, 14 of 38, one error on the way
$bm = @('INFO|start (DryRun=False) config=x profile=none') + @($stageKeys[0..4] | ForEach-Object { "INFO|stage $_" }) + @('INFO|stage software', 'INFO|software: 38 program(s) to install') + @(1..14 | ForEach-Object { "INFO|DO: install choco:pkg$_" }) + @('ERROR|choco exit code 1 for pkg9')
$vb = Get-ProgressView @(& $pl $bm) ([pscustomobject]@{ done = @($stageKeys[0..4]); failures = @() })
$bOk = ($vb.Current -eq 'software') -and ($vb.StageNo -eq 6) -and ($vb.Step -eq 'Installing pkg14 (14 of 38 programs)') -and ($vb.Percent -eq [Math]::Round(100.0 * (5 + 13 / 38) / $stageKeys.Count)) -and ($vb.ProblemCount -eq 1) -and ($vb.Problems -match 'pkg9') `
    -and (@($vb.Stages | Where-Object { $_.State -eq 'done' }).Count -eq 5) -and (@($vb.Stages | Where-Object { $_.State -eq 'current' }).Key -eq 'software') -and ($vb.Log.Count -eq 5) -and ($vb.Heading -eq ('Stage 6 of {0}: Software' -f $stageKeys.Count))
# c: about to restart
$vc = Get-ProgressView @(& $pl @('INFO|start (DryRun=False) config=x profile=none', 'INFO|stage accounts', 'INFO|DO: rename the computer', 'INFO|DO: register the resume task (W11PPI-DeployResume) and restart: powershell.exe -File x')) ([pscustomobject]@{ done = @('accounts'); failures = @() })
$cOk = $vc.Restarting -and ($vc.Step -match '^Restarting the computer') -and -not $vc.Finished
# d: after the restart only the newest run counts; an earlier run's error is not shown as new, state.json still remembers what failed before the restart
$dm = @('INFO|start (DryRun=False) config=x profile=none', 'INFO|stage accounts', 'ERROR|old run error', 'INFO|start (DryRun=False) config=x profile=none', 'INFO|stage accounts already done', 'INFO|stage settings', 'INFO|DO: lock down the deploy account')
$vd = Get-ProgressView @(& $pl $dm) ([pscustomobject]@{ done = @('accounts'); failures = @('package choco:old from before the restart') })
$dOk = ($vd.Current -eq 'settings') -and ($vd.Step -eq 'Lock down the deploy account') -and ($vd.ProblemCount -eq 1) -and ($vd.Problems -match 'before the restart') -and ($vd.Problems -notmatch 'old run error')
# e: finished with two problems: the engine's own summary lines are not counted a second time
$em = @('INFO|start (DryRun=False) config=x profile=none', 'INFO|stage finalize', 'ERROR|2 problem(s):', 'ERROR| - package choco:a', 'ERROR| - package choco:b', 'INFO|DO: final reboot')
$ve = Get-ProgressView @(& $pl $em) ([pscustomobject]@{ done = @($stageKeys); failures = @('package choco:a', 'package choco:b') })
$eOk = $ve.Finished -and ($ve.Percent -eq 100) -and ($ve.ProblemCount -eq 2) -and (@($ve.Stages | Where-Object { $_.State -eq 'done' }).Count -eq $stageKeys.Count) -and $ve.Restarting
# f: a dry-run log is read too (the lines say DRYRUN would ...)
$fm = @('INFO|start (DryRun=True) config=x profile=none', 'INFO|stage software', 'INFO|software: 2 program(s) to install', 'INFO|DRYRUN would install [development] choco:git   (after x)', 'INFO|DRYRUN would install [development] choco:python')
$vf = Get-ProgressView @(& $pl $fm) $null
$fOk = ($vf.Step -eq 'Installing python (2 of 2 programs)')
$pargs = @(Get-ProgressWindowArguments 'C:\x y\Show-Progress.ps1' 'C:\x y\work')
$argsOk = ($pargs -contains '-STA') -and ($pargs -contains '-WindowStyle') -and ($pargs -contains 'Hidden') -and ($pargs -contains '"C:\x y\Show-Progress.ps1"') -and ($pargs -contains '"C:\x y\work"')
# the engine starts the window: not in a dry run, not with W11PPI_NO_PROGRESS, otherwise once with the script and the work folder (Start-Process is replaced by a recorder)
$launch = {
    param($dry, $noProgress)
    $calls = New-Object System.Collections.ArrayList
    & {
        $DryRun = $dry
        $DeployRoot = Join-Path $root 'Deploy'
        $WorkDir = Join-Path $tmpRoot 'progress-work'
        $LogPath = Join-Path $tmpRoot 'progress-engine.log'
        function Start-Process { param($FilePath, $ArgumentList) [void]$calls.Add([pscustomobject]@{ File = $FilePath; Args = @($ArgumentList) }) }
        if ($noProgress) { $env:W11PPI_NO_PROGRESS = '1' } else { Remove-Item Env:\W11PPI_NO_PROGRESS -ErrorAction SilentlyContinue }
        . (Join-Path $root 'Deploy\Engine\Core.ps1')
        Start-ProgressWindow
        Remove-Item Env:\W11PPI_NO_PROGRESS -ErrorAction SilentlyContinue
    }
    return @($calls)
}
$l1 = @(& $launch $true $false); $l2 = @(& $launch $false $true); $l3 = @(& $launch $false $false)
$launchOk = ($l1.Count -eq 0) -and ($l2.Count -eq 0) -and ($l3.Count -eq 1) -and ($l3[0].File -eq 'powershell.exe') -and (($l3[0].Args -join ' ') -match 'Show-Progress\.ps1') -and (($l3[0].Args -join ' ') -match 'progress-work')
$srcDeploy = Get-Content (Join-Path $root 'Deploy\Start-Deploy.ps1') -Raw
$wiredOk = ($srcDeploy -match '(?s)Write-Log \("start \(DryRun=.*?\r?\n\s*Start-ProgressWindow') -and ($t0 -match 'software: \d+ program\(s\) to install')   # called right after the start line; the software stage says how many programs there are
# the 2/2 logo: the window carries Deploy\Assets\w11ppi-engine.ico, an identical copy of assets\w11ppi-2of2.ico
$engIcon = Join-Path $root 'Deploy\Assets\w11ppi-engine.ico'
$iconOk = (Test-Path $engIcon) -and ((Get-FileHash $engIcon).Hash -eq (Get-FileHash (Join-Path $root 'assets\w11ppi-2of2.ico')).Hash) -and ((Get-Content (Join-Path $root 'Deploy\Show-Progress.ps1') -Raw) -match 'Assets\\w11ppi-engine\.ico')
# the window renders from a work folder (made-up log in the 14 of 38 state above) to a picture
$pw = Join-Path $tmpRoot 'progress-snap-work'
New-Item -ItemType Directory -Force -Path $pw | Out-Null
Set-Content -Path (Join-Path $pw 'deploy-20261024.log') -Value @(& $pl $bm) -Encoding ASCII
Set-Content -Path (Join-Path $pw 'state.json') -Value (([pscustomobject]@{ done = @($stageKeys[0..4]); failures = @() }) | ConvertTo-Json) -Encoding ASCII
$png = Join-Path $tmpRoot 'progress-window.png'
$sout = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Deploy\Show-Progress.ps1') -WorkDir $pw -SnapshotPath $png -Theme dark 2>&1 | Out-String
$snapOk = (Test-Path $png) -and ((Get-Item $png).Length -gt 5000) -and ($sout -notmatch 'NOICON:')   # and every heading has its icon
if (-not ($labelsOk -and $aOk -and $bOk -and $cOk -and $dOk -and $eOk -and $fOk -and $argsOk -and $launchOk -and $wiredOk -and $iconOk -and $snapOk)) {
    $fail++
    Write-Host "progress window: stage labels=$labelsOk started=$aOk software 14/38=$bOk restart=$cOk newest run only=$dOk finished=$eOk dry-run log=$fOk args=$argsOk launch rules=$launchOk wired into the engine=$wiredOk 2/2 icon=$iconOk snapshot=$snapOk"
    if (-not $snapOk) { Write-Host "  $sout" }
} else { Write-Host 'ok engine   progress window: reads the log and state.json (stages, n of N programs, restart, problems, newest run only), is started by the engine but not in a dry run, carries the 2/2 logo and renders' }
# ===== end PROGRESS

# ===== SAVED INSTALLERS: Tools\Save-Installers.ps1 (winget download into Deploy\Installers + manifest.json), and the wizard and engine using the saved file.
# Everything runs offline: winget is replaced by a stand-in (W11PPI_WINGET) that answers show and writes a download.
. (Join-Path $root 'Tools\Installers-Lib.ps1')
$yamlSample = @'
PackageIdentifier: Open-Shell.Open-Shell-Menu
PackageVersion: 4.4.198
License: MIT
Installers:
- Architecture: x64
  InstallerType: exe
  InstallerSha256: a4d2d4459de55b5e962ba2a14f7bb794170511649138173dfa72949837b48c3f
  InstallerUrl: https://example.invalid/OpenShellSetup.exe
  AppsAndFeaturesEntries:
  - InstallerType: wix
  InstallerSwitches:
    Silent: /quiet /norestart
    SilentWithProgress: /passive /norestart
'@
$ym = ConvertFrom-WingetManifest $yamlSample
$ymOk = ($ym.Id -eq 'Open-Shell.Open-Shell-Menu') -and ($ym.Version -eq '4.4.198') -and ($ym.License -eq 'MIT') -and ($ym.Type -eq 'exe') -and ($ym.Silent -eq '/quiet /norestart') -and ($ym.Scope -eq '') -and ((ConvertFrom-WingetManifest "Installers:`n- Scope: user").Scope -eq 'user') -and ($ym.Sha256 -eq 'a4d2d4459de55b5e962ba2a14f7bb794170511649138173dfa72949837b48c3f')
$s1 = Get-InstallerSupport 'nullsoft' '' 'a.exe'; $s2 = Get-InstallerSupport 'inno' '' 'a.exe'; $s3 = Get-InstallerSupport 'exe' '/quiet' 'a.exe'; $s4 = Get-InstallerSupport 'exe' '' 'a.exe'
$s5 = Get-InstallerSupport 'zip' '' 'a.zip'; $s6 = Get-InstallerSupport 'wix' '/quiet' 'a.msi'; $s7 = Get-InstallerSupport 'msix' '' 'a.msix'; $s8 = Get-InstallerSupport 'burn' '' 'a.exe'
$supOk = $s1.Supported -and $s1.Args -eq '/S' -and $s2.Supported -and $s2.Args -match '/VERYSILENT' -and $s3.Supported -and $s3.Args -eq '/quiet' -and -not $s4.Supported -and -not $s5.Supported -and $s6.Supported -and $s6.Args -eq '' -and $s7.Supported -and $s8.Args -match '/quiet'
$cat = @(
    [pscustomobject]@{ id = 'a'; license = 'MIT' }, [pscustomobject]@{ id = 'b'; license = 'freeware' }, [pscustomobject]@{ id = 'c'; license = 'GPL-3.0'; depends_on = @('b') }, [pscustomobject]@{ id = 'd'; license = 'proprietary' }
)
$selOk = ((@(Get-InstallerSelection $cat 'open') | ForEach-Object { $_.id }) -join ',') -eq 'a,b,c' `
    -and ((@(Get-InstallerSelection $cat 'all') | ForEach-Object { $_.id }) -join ',') -eq 'a,b,c,d' `
    -and ((@(Get-InstallerSelection $cat 'ids' @('d')) | ForEach-Object { $_.id }) -join ',') -eq 'd' `
    -and ((@(Get-InstallerSelection $cat 'chosen' @('a')) | ForEach-Object { $_.id }) -join ',') -eq 'a'   # (c needs b, so the open selection above has b although b is closed)
$latest = [pscustomobject]@{ Version = '2.0'; Type = 'exe' }
$ent = [pscustomobject]@{ version = '1.0' }
$actOk = ((Get-InstallerAction $null $false $latest $false $false) -eq 'download') -and ((Get-InstallerAction $ent $false $latest $false $false) -eq 'repair') -and ((Get-InstallerAction $ent $true $latest $false $false) -eq 'update') `
    -and ((Get-InstallerAction $ent $true $latest $true $false) -eq 'kept') -and ((Get-InstallerAction ([pscustomobject]@{ version = '2.0' }) $true $latest $false $false) -eq 'current') -and ((Get-InstallerAction ([pscustomobject]@{ version = '2.0' }) $true $latest $false $true) -eq 'update') `
    -and ((Get-InstallerAction $null $false $null $false $false) -eq 'notfound') -and ((Get-InstallerAction $null $false ([pscustomobject]@{ Version = '1'; Type = 'portable (zip)' }) $false $false) -eq 'unsupported')

# runtime: manifest, saved file, hash check, "local" id of a saved program
$sr = Join-Path $tmpRoot 'saved-root'
New-Item -ItemType Directory -Force -Path (Join-Path $sr 'Installers\fakeapp') | Out-Null
$sf = Join-Path $sr 'Installers\fakeapp\fake_1.0_x64.exe'
[IO.File]::WriteAllText($sf, 'fake installer bytes')
$sh = (Get-FileHash $sf -Algorithm SHA256).Hash
$smf = Join-Path $sr 'Installers\manifest.json'
[IO.File]::WriteAllText($smf, ([pscustomobject]@{ installers = @([pscustomobject]@{ key = 'fakeapp'; version = '1.0'; file = 'Installers\fakeapp\fake_1.0_x64.exe'; sha256 = $sh; args = '/S' }, [pscustomobject]@{ key = 'nohash'; version = '1'; file = 'Installers\fakeapp\fake_1.0_x64.exe'; sha256 = '' }, [pscustomobject]@{ key = 'gone'; version = '1'; file = 'Installers\gone.exe'; sha256 = 'AA' }) } | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
$pkgSaved = [pscustomobject]@{ manager = 'choco'; id = 'fakeapp' }
$sv = Get-SavedInstaller $pkgSaved $sr
$rtOk = $sv -and ($sv.File -eq 'Installers\fakeapp\fake_1.0_x64.exe') -and ($sv.Args -eq '/S') -and (Test-SavedInstallerIntact $sv) `
    -and ($null -eq (Get-SavedInstaller ([pscustomobject]@{ manager = 'choco'; id = 'gone' }) $sr)) -and ($null -eq (Get-SavedInstaller ([pscustomobject]@{ manager = 'choco'; id = 'other' }) $sr)) `
    -and -not (Test-SavedInstallerIntact (Get-SavedInstaller ([pscustomobject]@{ manager = 'choco'; id = 'nohash' }) $sr)) `
    -and ((Get-SavedInstaller ([pscustomobject]@{ manager = 'choco'; id = 'x'; key = 'fakeapp' }) $sr).Key -eq 'fakeapp')
$deployRootBefore = $DeployRoot
$DeployRoot = $sr   # Get-SourceId finds the manifest through $DeployRoot, as in the wizard and the engine
$rtOk = $rtOk -and ((Get-SourceId $pkgSaved 'local') -eq 'Installers\fakeapp\fake_1.0_x64.exe') -and ($null -eq (Get-SourceId ([pscustomobject]@{ manager = 'choco'; id = 'other' }) 'local')) -and ((Get-SourceId $pkgSaved 'choco') -eq 'fakeapp')
$DeployRoot = $deployRootBefore
# engine: Use-SavedInstallers converts a program to the saved file, refuses a changed file, obeys prefer_saved_installers
$script:Failures = New-Object System.Collections.ArrayList
$useRun = {
    param($pkg, $prefer)
    & {
        $DryRun = $true
        $DeployRoot = $sr
        $WorkDir = $tmpRoot
        $LogPath = Join-Path $tmpRoot 'use-saved.log'
        $Config = [pscustomobject]@{ settings = [pscustomobject]@{ prefer_saved_installers = $prefer } }
        . (Join-Path $root 'Deploy\Engine\Core.ps1')
        . (Join-Path $root 'Deploy\Engine\Software.ps1')
        @(Use-SavedInstallers @($pkg))
    }
}
$u1 = @(& $useRun $pkgSaved $true)
$u2 = @(& $useRun $pkgSaved $false)
$u3 = @(& $useRun ([pscustomobject]@{ manager = 'local'; id = 'Installers\own.exe' }) $true)   # a local installer of its own is left alone
$u4 = @(& $useRun ([pscustomobject]@{ manager = 'choco'; id = 'unrelated' }) $true)
$useOk = ($u1.Count -eq 1) -and ($u1[0].manager -eq 'local') -and ($u1[0].id -eq 'Installers\fakeapp\fake_1.0_x64.exe') -and ($u1[0].args -eq '/S') -and ($u1[0].key -eq 'fakeapp') -and ($u2[0].manager -eq 'choco') -and ($u3[0].id -eq 'Installers\own.exe') -and ($u4[0].manager -eq 'choco')
Add-Content -Path $sf -Value 'tampered'   # the file no longer matches the manifest: online programs stay online, one the wizard pointed at the file is dropped and listed
$script:Failures.Clear()
$u5 = @(& $useRun $pkgSaved $true)
$u6 = @(& $useRun ([pscustomobject]@{ manager = 'local'; id = 'Installers\fakeapp\fake_1.0_x64.exe'; key = 'fakeapp' }) $true)
$useOk = $useOk -and ($u5[0].manager -eq 'choco') -and ($u6.Count -eq 0) -and ($script:Failures.Count -eq 1) -and ((Get-Content (Join-Path $tmpRoot 'use-saved.log') -Raw) -match 'changed')
[IO.File]::WriteAllText($sf, 'fake installer bytes')   # back to what the manifest says

# pinget first, Chocolatey as backup (6 Dec 2026): a real (not dry) software stage with stand-ins for the network, pinget and choco.
# pinget fails every install here: a package with a Chocolatey id goes on to choco, Python never does (it has one in this fixture on
# purpose), one with no Chocolatey id fails with the reason; an MSIX package is downloaded and provisioned; a first_logon package
# is not installed but handed to Register-FirstLogon
$script:fbCalls = New-Object System.Collections.ArrayList
$script:fbLater = @()
$script:fbProv = @()
$script:Failures = New-Object System.Collections.ArrayList
$fbLog = Join-Path $tmpRoot 'fallback.log'
& {
    $DryRun = $false; $DeployRoot = $sr; $WorkDir = Join-Path $tmpRoot 'fallback'; $LogPath = $fbLog; $ChocoBackup = $true
    $Config = [pscustomobject]@{ settings = [pscustomobject]@{ prefer_saved_installers = $false } }
    . (Join-Path $root 'Deploy\Engine\Core.ps1')
    . (Join-Path $root 'Deploy\Engine\Software.ps1')
    function Get-SelectedPackages { @(
        [pscustomobject]@{ manager = 'pinget'; id = 'broken'; key = 'broken'; category = 't'; sources = [pscustomobject]@{ pinget = 'Broken.App'; choco = 'broken' } },
        [pscustomobject]@{ manager = 'pinget'; id = 'python3'; key = 'python3'; category = 't'; sources = [pscustomobject]@{ pinget = 'Python.Python.3.15'; choco = 'python' } },
        [pscustomobject]@{ manager = 'pinget'; id = 'noid'; key = 'noid'; category = 't'; sources = [pscustomobject]@{ pinget = 'No.Choco' } },
        [pscustomobject]@{ manager = 'pinget'; id = 'zipper'; key = 'zipper'; category = 't'; sources = [pscustomobject]@{ pinget = 'Zip.Msix' } },
        [pscustomobject]@{ manager = 'pinget'; id = 'later'; key = 'later'; category = 't'; first_logon = $true; sources = [pscustomobject]@{ pinget = 'Later.App' } }) }
    function Wait-Network { param($s) [pscustomobject]@{ Ok = $true; ChocolateyUp = $true; Level = 'ok'; Detail = 'stand-in' } }
    function choco.exe { }   # so Get-Command finds a choco and nothing is bootstrapped
    function Test-PackageId { param($Manager, $Id) $true }
    function Initialize-Pinget { 'fakepinget.exe' }
    function Get-PingetInstaller { param($Exe, $Id) [pscustomobject]@{ Found = $true; Type = $(if ($Id -eq 'Zip.Msix') { 'msix' } else { 'exe' }) } }
    function Add-AppxProvisionedPackage { [CmdletBinding()] param([switch]$Online, $PackagePath, [switch]$SkipLicense, $DependencyPackagePath) $script:fbProv += $PackagePath }
    function Register-FirstLogon { param($Packages) $script:fbLater = @($Packages) }
    function Update-SessionPath { }
    function Invoke-WithTimeout { param([string]$File, [string[]]$ArgumentList = @(), [int]$Minutes = 5, [string]$ArgumentString = '', [string]$LogPath = '', [string]$WorkingDirectory = '')
        [void]$script:fbCalls.Add(('{0} {1}' -f $File, ($ArgumentList -join ' ')))
        if ($ArgumentList[0] -eq 'download') { $d = $ArgumentList[[array]::IndexOf($ArgumentList, '-d') + 1]; New-Item -ItemType Directory -Force -Path $d | Out-Null; Set-Content -Path (Join-Path $d 'Zip.msixbundle') -Value 'x'; return 0 }
        $(if ($File -eq 'choco.exe') { 0 } else { 1 }) }
    Install-Software
}
$fbText = $(if (Test-Path $fbLog) { Get-Content $fbLog -Raw } else { '' })
$fbPg = @($script:fbCalls | Where-Object { $_ -like 'fakepinget.exe install*' })
$fbCh = @($script:fbCalls | Where-Object { $_ -like 'choco.exe install*' })
$fbOk = ($fbPg.Count -eq 3) -and ($fbPg[0] -match '--id Broken\.App .*--scope machine') -and ($fbCh.Count -eq 1) -and ($fbCh[0] -match '^choco\.exe install broken ') `
    -and ($fbText -match 'installed broken through the backup choco:broken') -and ($script:Failures.Count -eq 2) `
    -and ($fbText -match 'pinget:Python\.Python\.3\.15[^\r\n]*never through Chocolatey') -and ($fbText -match 'pinget:No\.Choco[^\r\n]*no Chocolatey id, so no backup') `
    -and ($script:fbProv.Count -eq 1) -and ($script:fbProv[0] -like '*Zip.msixbundle') -and -not (@($script:fbCalls) -match 'Later\.App') -and ($script:fbLater.Count -eq 1) -and ($script:fbLater[0].id -eq 'later')
if (-not $fbOk) { $fail++; Write-Host ("pinget + Chocolatey backup: calls=[{0}] failures=[{1}] provisioned=[{2}] later=[{3}]" -f (@($script:fbCalls) -join ' | '), (@($script:Failures) -join ' | '), ($script:fbProv -join ', '), (@($script:fbLater | ForEach-Object { $_.id }) -join ', ')) }
else { Write-Host 'ok software pinget first, Chocolatey as backup (never for Python, reason logged without a choco id); MSIX provisioned for every account; first-logon programs left for the user' }
$script:Failures = New-Object System.Collections.ArrayList

# a saved MSIX goes to every account (provisioned) in a deploy, to the signed-in user in the runner; a saved installer that fails goes
# on to pinget
$msixBad = @()
& {
    $DryRun = $false; $DeployRoot = $sr; $WorkDir = Join-Path $tmpRoot 'msix'; $LogPath = Join-Path $tmpRoot 'msix.log'; $ChocoBackup = $true
    $Config = [pscustomobject]@{ settings = [pscustomobject]@{} }
    . (Join-Path $root 'Deploy\Engine\Core.ps1')
    . (Join-Path $root 'Deploy\Engine\Software.ps1')
    $script:msixCalls = @()
    function Add-AppxProvisionedPackage { [CmdletBinding()] param([switch]$Online, $PackagePath, [switch]$SkipLicense) $script:msixCalls += "all:$PackagePath" }
    function Add-AppxPackage { [CmdletBinding()] param($Path) $script:msixCalls += "user:$Path" }
    Install-LocalPackage ([pscustomobject]@{ manager = 'local'; id = 'C:\x\a.msixbundle' })
    & { $NoChocolateyBootstrap = $true; Install-LocalPackage ([pscustomobject]@{ manager = 'local'; id = 'C:\x\b.msix' }) }
    if (($script:msixCalls -join ',') -ne 'all:C:\x\a.msixbundle,user:C:\x\b.msix') { $script:msixBad += "calls: $($script:msixCalls -join ',')" }
    $ms = @(Get-InstallMethods ([pscustomobject]@{ manager = 'local'; id = 'Installers\fakeapp\fake_1.0_x64.exe'; key = 'fakeapp'; sources = [pscustomobject]@{ pinget = 'Fake.App' } }) | ForEach-Object { $_.Manager + ':' + $_.Id }) -join ','
    if ($ms -ne 'local:Installers\fakeapp\fake_1.0_x64.exe,pinget:Fake.App') { $script:msixBad += "methods: $ms" }
    $mo = @(Get-InstallMethods ([pscustomobject]@{ manager = 'local'; id = 'Installers\own.exe'; sources = [pscustomobject]@{ pinget = 'Own.App' } })).Count
    if ($mo -ne 1) { $script:msixBad += 'an installer of your own got an online backup' }
}
if ($msixBad.Count) { $fail++; Write-Host ('saved MSIX and backup: ' + ($msixBad -join ' | ')) } else { Write-Host 'ok software a saved MSIX is provisioned for every account (the runner: the signed-in user); a saved installer that fails goes on to pinget' }

# the tool, against a made-up Deploy folder and a stand-in for winget
$tf = Join-Path $tmpRoot 'tool-deploy'
New-Item -ItemType Directory -Force -Path $tf | Out-Null
Copy-Item (Join-Path $root 'Deploy\Common.ps1') (Join-Path $tf 'Common.ps1')
$tcfg = [pscustomobject]@{ software = [pscustomobject]@{ t = @(
    [pscustomobject]@{ manager = 'choco'; id = 'fakeapp'; name = 'Fake'; license = 'MIT'; sources = [pscustomobject]@{ winget = 'Fake.App' } },
    [pscustomobject]@{ manager = 'choco'; id = 'zipapp'; name = 'Zip'; license = 'MIT'; sources = [pscustomobject]@{ winget = 'Zip.Pkg' } },
    [pscustomobject]@{ manager = 'choco'; id = 'noid'; name = 'No id'; license = 'MIT' },
    [pscustomobject]@{ manager = 'choco'; id = 'closedapp'; name = 'Closed'; license = 'freeware'; sources = [pscustomobject]@{ winget = 'Closed.App' } }) } }
[IO.File]::WriteAllText((Join-Path $tf 'config.json'), ($tcfg | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
$fw = Join-Path $tmpRoot 'fakewinget.ps1'
Set-Content -Path $fw -Encoding ASCII -Value @'
$a = $args
$cmd = $a[0]
Add-Content -Path ($PSCommandPath + '.calls') -Value ($a -join ' ')
$id = $a[[array]::IndexOf($a, '--id') + 1]
$ver = $(if ($env:FAKE_VERSION) { $env:FAKE_VERSION } else { '1.2.3' })
$type = $(if ($id -eq 'Zip.Pkg') { 'portable (zip)' } else { 'exe' })
if ($cmd -eq 'show' -and $env:FAKE_USER_ONLY -and ($a -contains '--scope')) { "Found Fake [$id] Version $ver"; "Version: $ver"; '  No applicable installer found'; exit 0 }
if ($cmd -eq 'show') { "Found Fake [$id] Version $ver"; "Version: $ver"; "  Installer Type: $type"; exit 0 }
if ($cmd -eq 'download') {
    $dir = $a[[array]::IndexOf($a, '--download-directory') + 1]
    $f = Join-Path $dir ("fake_${ver}_x64.exe")
    [IO.File]::WriteAllText($f, "fake installer $id $ver")
    $sha = (Get-FileHash $f -Algorithm SHA256).Hash
    Set-Content (Join-Path $dir "fake_${ver}_x64.yaml") @("PackageIdentifier: $id", "PackageVersion: $ver", 'License: MIT', 'Installers:', '- Architecture: x64', '  InstallerType: exe', $(if ($env:FAKE_USER_ONLY) { '  Scope: user' } else { '  Scope: machine' }), "  InstallerSha256: $sha", '  InstallerSwitches:', '    Silent: /S')
    exit 0
}
exit 2
'@
$fwCmd = Join-Path $tmpRoot 'fakewinget.cmd'
Set-Content -Path $fwCmd -Encoding ASCII -Value ('@powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}" %*' -f $fw)
$env:W11PPI_WINGET = $fwCmd
$tool = Join-Path $root 'Tools\Save-Installers.ps1'
$runTool = { param($extra) (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $tool -DeployDir $tf @extra 2>&1 | Out-String) }
$tPlan = & $runTool @('-Plan')
$planOk = ($tPlan -match '\[download\] fakeapp') -and ($tPlan -match '\[unsupported\] zipapp') -and ($tPlan -match '\[no winget id\] noid') -and ($tPlan -notmatch 'closedapp') -and -not (Test-Path (Join-Path $tf 'Installers\manifest.json'))
$tReal = & $runTool @()
$tm = $(if (Test-Path (Join-Path $tf 'Installers\manifest.json')) { Get-Content (Join-Path $tf 'Installers\manifest.json') -Raw | ConvertFrom-Json } else { $null })
$te = @($tm.installers | Where-Object { $_.key -eq 'fakeapp' })[0]
$realOk = $te -and ($te.version -eq '1.2.3') -and ($te.args -eq '/S') -and ($te.license -eq 'MIT') -and ($te.installer_type -eq 'exe') -and (Test-Path (Join-Path $tf $te.file)) -and ((Get-FileHash (Join-Path $tf $te.file) -Algorithm SHA256).Hash -eq $te.sha256) -and (@($tm.installers).Count -eq 1) -and ($tReal -match 'saved Installers')
$realOk = $realOk -and ($te.scope -eq 'machine') -and (@(Get-Content ($fw + '.calls') | Where-Object { $_ -like 'download *' -and $_ -match '--scope machine' }).Count -eq 1)
# a program with only a per-user installer is left on its online method, nothing of it is kept, and that is no failure
$env:FAKE_USER_ONLY = '1'; $env:FAKE_VERSION = '9.0.0'
$tUser = & $runTool @('-Id', 'closedapp')
$userRc = $LASTEXITCODE
Remove-Item Env:\FAKE_USER_ONLY, Env:\FAKE_VERSION
$realOk = $realOk -and ($userRc -eq 0) -and ($tUser -match 'closedapp \(only a per-user installer\)') -and -not (Test-Path (Join-Path $tf 'Installers\closedapp')) -and -not (Test-Path (Join-Path $tf 'Installers\closedapp.new'))
$tAgain = & $runTool @()
$againOk = ($tAgain -match '\[current\] fakeapp')
$env:FAKE_VERSION = '2.0.0'
$tKeep = & $runTool @('-NoUpdate')
$keepOk = ($tKeep -match '\[kept\] fakeapp') -and ((Get-Content (Join-Path $tf 'Installers\manifest.json') -Raw | ConvertFrom-Json).installers[0].version -eq '1.2.3')
$tUpd = & $runTool @()
$tm2 = Get-Content (Join-Path $tf 'Installers\manifest.json') -Raw | ConvertFrom-Json
$updOk = ($tUpd -match '\[update\] fakeapp: saved 1.2.3 -> 2.0.0') -and ($tm2.installers[0].version -eq '2.0.0') -and (Test-Path (Join-Path $tf $tm2.installers[0].file)) -and -not (Test-Path (Join-Path $tf 'Installers\fakeapp\fake_1.2.3_x64.exe'))
Remove-Item Env:\FAKE_VERSION
Add-Content -Path (Join-Path $tf $tm2.installers[0].file) -Value 'x'   # a changed file is fetched again
$tFix = & $runTool @()
$tm3 = Get-Content (Join-Path $tf 'Installers\manifest.json') -Raw | ConvertFrom-Json   # the repair fetched what winget offers now (1.2.3 again), so the file has another name
$fixOk = ($tFix -match '\[repair\] fakeapp') -and (Test-Path (Join-Path $tf $tm3.installers[0].file)) -and ((Get-FileHash (Join-Path $tf $tm3.installers[0].file) -Algorithm SHA256).Hash -eq $tm3.installers[0].sha256)
$tAll = & $runTool @('-All', '-Plan')
$allOk = ($tAll -match '\[download\] closedapp') -and ($tAll -match 'fakeapp')
Remove-Item Env:\W11PPI_WINGET

# the engine and the wizard, in a copy of the Deploy folder that holds a saved installer for BleachBit (a made-up file)
$cp = Join-Path $tmpRoot 'saved-copy'
& robocopy (Join-Path $root 'Deploy') (Join-Path $cp 'Deploy') /E /XD Pinget Wallpapers Drivers SDI-themes work Installers /NFL /NDL /NJH /NJS /NP | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $cp 'Deploy\Installers\bleachbit') | Out-Null
$bf = Join-Path $cp 'Deploy\Installers\bleachbit\BleachBit_9.9_x86_nullsoft.exe'
[IO.File]::WriteAllText($bf, 'made-up bleachbit installer')
[IO.File]::WriteAllText((Join-Path $cp 'Deploy\Installers\manifest.json'), ([pscustomobject]@{ installers = @([pscustomobject]@{ key = 'bleachbit'; winget = 'BleachBit.BleachBit'; version = '9.9'; file = 'Installers\bleachbit\BleachBit_9.9_x86_nullsoft.exe'; sha256 = (Get-FileHash $bf -Algorithm SHA256).Hash; args = '/S' }) } | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
$ccfg = Get-Content (Join-Path $root 'Deploy\config.json') -Raw | ConvertFrom-Json
$ccfg.software_tiers = @('core', 'optional', 'heavy')
$ccPath = Join-Path $cp 'cfg.json'
[IO.File]::WriteAllText($ccPath, ($ccfg | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
$eng1 = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $cp 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $ccPath -WorkDir (Join-Path $cp 'work1') 2>&1 | Out-String
$engOk = ($eng1 -match 'saved installer for (choco|pinget):bleachbit: version 9\.9') -and ($eng1 -match 'DRYRUN would install \[system_tools\] local:Installers\\bleachbit\\BleachBit_9\.9_x86_nullsoft\.exe')
$wiz1 = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $cp 'Deploy\Start-Wizard.ps1') -SelfTest -ConfigPath $ccPath -WorkDir (Join-Path $cp 'wwork') 2>&1 | Out-String
$chosenCp = $(if (Test-Path (Join-Path $cp 'wwork\config.chosen.json')) { Get-Content (Join-Path $cp 'wwork\config.chosen.json') -Raw | ConvertFrom-Json } else { $null })
$bleach = $(if ($chosenCp) { @($chosenCp.software.PSObject.Properties | ForEach-Object { @($_.Value) } | Where-Object { $_.key -eq 'bleachbit' })[0] } else { $null })
$wizSavedOk = ($wiz1 -match 'SELFTEST OK') -and $bleach -and ($bleach.manager -eq 'local') -and ($bleach.id -eq 'Installers\bleachbit\BleachBit_9.9_x86_nullsoft.exe') -and ($bleach.args -eq '/S')
Add-Content -Path $bf -Value 'tampered'
$eng2 = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $cp 'Deploy\Start-Deploy.ps1') -DryRun -ConfigPath $ccPath -WorkDir (Join-Path $cp 'work2') 2>&1 | Out-String
$engBadOk = ($eng2 -match 'saved installer for (choco|pinget):bleachbit changed') -and ($eng2 -match 'DRYRUN would install \[system_tools\] pinget:BleachBit\.BleachBit else choco:bleachbit')
if (-not ($ymOk -and $supOk -and $selOk -and $actOk -and $rtOk -and $useOk -and $planOk -and $realOk -and $againOk -and $keepOk -and $updOk -and $fixOk -and $allOk -and $engOk -and $wizSavedOk -and $engBadOk)) {
    $fail++
    Write-Host "saved installers: winget manifest=$ymOk silent switches=$supOk selection=$selOk actions=$actOk manifest and hash=$rtOk engine conversion=$useOk | tool: plan=$planOk save=$realOk current=$againOk noupdate=$keepOk update=$updOk repair=$fixOk all=$allOk | engine uses it=$engOk wizard starts on local=$wizSavedOk engine refuses a changed file=$engBadOk"
} else { Write-Host 'ok software saved installers: Save-Installers.ps1 plans, saves (SHA256, silent switches), updates, repairs and keeps; the wizard starts a saved program on local and the engine installs it from the file, but not a changed one' }
# ===== end SAVED INSTALLERS

# ===== PINGET AND APPS (6 Dec 2026): Licence mover records as profiles, the default profile, first-logon programs, release files,
# the bulk folders removed at the end, missing disks, hardening on/off from a preset
. (Join-Path $root 'Deploy\Common.ps1')
$recCfg = [pscustomobject]@{ settings = [pscustomobject]@{}; software = [pscustomobject]@{ apps = @(
    [pscustomobject]@{ manager = 'pinget'; id = 'git'; name = 'Git'; sources = [pscustomobject]@{ pinget = 'Git.Git'; choco = 'git' } },
    [pscustomobject]@{ manager = 'pinget'; id = 'firefox'; name = 'Firefox'; sources = [pscustomobject]@{ pinget = 'Mozilla.Firefox'; choco = 'firefox' } },
    [pscustomobject]@{ manager = 'pinget'; id = 'vlc'; name = 'VLC media player'; sources = [pscustomobject]@{ pinget = 'VideoLAN.VLC' } }) } }
$recDir = Join-Path $tmpRoot 'record'
New-Item -ItemType Directory -Force -Path $recDir | Out-Null
$recList = Join-Path $recDir 'PC1-2026-12-06.json'
[ordered]@{ format = 1; from_pc = 'PC1'; read_on = '2026-12-06'; packages = @(
    [ordered]@{ manager = 'winget'; id = 'Git.Git'; name = 'Git'; ticked = $true },
    [ordered]@{ manager = 'choco'; id = 'firefox'; name = 'Mozilla Firefox'; ticked = $true },
    [ordered]@{ manager = 'pinget'; id = 'VideoLAN.VLC'; name = 'VLC'; ticked = $false },
    [ordered]@{ manager = 'winget'; id = 'New.App'; name = 'New App'; ticked = $true },
    [ordered]@{ manager = 'winget'; id = 'Maybe.App'; name = 'Maybe App'; ticked = $false },
    [ordered]@{ manager = 'winget'; id = 'Microsoft.WSL'; name = 'WSL'; ticked = $true },
    [ordered]@{ manager = 'msstore'; id = '9NKSQGP7F2NH'; name = 'Store App'; ticked = $true })
  not_matched = @([ordered]@{ name = 'Old Thing'; was = '1.0' }); used_on = @() } | ConvertTo-Json -Depth 5 | Set-Content -Path $recList -Encoding ASCII
$recProf = [pscustomobject]@{ name = 'T'; record = $recList; add = @('extra-key'); skip = [pscustomobject]@{ 'Microsoft.WSL' = 'a settings item' } }
$rr = Resolve-RecordProfile $recCfg $recProf (Join-Path $root 'Deploy\Profiles')
$rrHand = @($rr.by_hand | ForEach-Object { $_.name })
$rrExtra = @(Get-Opt $recCfg.software 'from_record' @())
$recOk = ((@($rr.packages) -join ',') -eq 'git,firefox,at-winget-New.App,extra-key') -and ((@($rr.guesses) -join ',') -eq 'vlc') -and ($rrExtra.Count -eq 2) `
    -and (@($rrExtra | Where-Object { $_.key -eq 'at-winget-Maybe.App' -and $_.id -eq 'at-winget-Maybe.App' -and $_.manager -eq 'pinget' -and $_.sources.pinget -eq 'Maybe.App' -and $_.enabled -eq $false }).Count -eq 1) -and (@($rr.unknown_keys).Count -eq 1) `
    -and ($rrHand -contains 'Old Thing') -and ($rrHand -contains 'WSL') -and (@($rr.by_hand | Where-Object { $_.name -eq 'WSL' })[0].note -eq 'a settings item') -and ($rr.record.computer -eq 'PC1')
$recMiss = Resolve-RecordProfile $recCfg ([pscustomobject]@{ name = 'M'; record = (Join-Path $recDir 'none.json'); add = @('git') }) (Join-Path $root 'Deploy\Profiles')
$recOk = $recOk -and (Get-Opt $recMiss 'record_problem' '') -and ((@($recMiss.packages) -join ',') -eq 'git')
Set-Content -Path (Join-Path $recDir 'newer.json') -Value '{ "format": 2, "from_pc": "X", "packages": [] }' -Encoding ASCII
$recBad = $false; try { [void](Resolve-RecordProfile $recCfg ([pscustomobject]@{ name = 'N'; record = (Join-Path $recDir 'newer.json') }) (Join-Path $root 'Deploy\Profiles')) } catch { $recBad = $true }
if (-not ($recOk -and $recBad)) { $fail++; Write-Host ("records: packages=[{0}] guesses=[{1}] extras=[{2}] by hand=[{3}] unknown=[{4}] refuses a newer format={5}" -f (@($rr.packages) -join ','), (@($rr.guesses) -join ','), (@($rrExtra | ForEach-Object { $_.key }) -join ','), ($rrHand -join ','), (@($rr.unknown_keys) -join ' | '), $recBad) }
else { Write-Host 'ok profiles a record (App Transfer list, read by App Transfer''s reader): winget, pinget and choco ids find the catalog, extras ticked, unticked rows are guesses, skips and not_matched by hand' }

# the real thing: config.json with the example preset opens on "Example PC", and without the wizard that profile decides what is installed
$erCfg = Get-Content (Join-Path $root 'Deploy\config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
[void](Merge-ConfigOverlay $erCfg (Get-MachinePreset 'example' (Join-Path $root 'Deploy')).config)
Import-Catalog $erCfg (Join-Path $root 'Deploy')
$erProf = Get-DefaultProfile $erCfg
$erName = Use-DefaultProfile $erCfg
$erAll = @($erCfg.software.PSObject.Properties | ForEach-Object { @($_.Value) })
$erOn = @($erAll | Where-Object { (Get-Opt $_ 'enabled' $null) -eq $true } | ForEach-Object { [string](Get-Opt $_ 'key' $_.id) })
$erWant = @('claude', 'claude-code', 'dossier', 'roda', 'firefox', 'blender', 'windbg', 'crystaldiskinfo')
$erMiss = @($erWant | Where-Object { $erOn -notcontains $_ })
$erOk = $erProf -and ($erName -eq 'Example PC') -and -not (Get-Opt $erProf 'record_problem' '') -and ($erMiss.Count -eq 0) -and ($erOn -notcontains 'whatsapp') -and ($erOn.Count -eq @($erProf.packages).Count)
if (-not $erOk) { $fail++; Write-Host ("example preset: default profile '{0}', problem '{1}', {2} ticked, missing [{3}]" -f $erName, (Get-Opt $erProf 'record_problem' ''), $erOn.Count, ($erMiss -join ', ')) }
else { Write-Host ("ok profiles example opens on 'Example PC' from its record: {0} programs ticked, {1} by hand, {2} guesses left unticked" -f $erOn.Count, @($erProf.by_hand).Count, @($erProf.guesses).Count) }
$fl = @($erAll | Where-Object { (Get-Opt $_ 'first_logon' $false) -eq $true } | ForEach-Object { $_.id } | Sort-Object)
if (($fl -join ',') -ne 'claude,claude-code,dossier') { $fail++; Write-Host "first logon: expected claude, claude-code, dossier, got $($fl -join ', ')" } else { Write-Host 'ok packs    Claude, the claude command and Dossier wait for the first user''s first sign-in' }

# FirstLogon.ps1 -DryRun: says what it would run for each step, checks a local file's SHA256, writes nothing into the profile
$flDir = Join-Path $tmpRoot 'firstlogon'
New-Item -ItemType Directory -Force -Path $flDir | Out-Null
Copy-Item (Join-Path $root 'Deploy\FirstLogon.ps1') $flDir
[IO.File]::WriteAllText((Join-Path $flDir 'setup.exe'), 'made-up installer')
$flList = [pscustomobject]@{ user = 'someone-else'; pinget = 'C:\Program Files\pinget\pinget.exe'; steps = @(
    [pscustomobject]@{ key = 'dossier'; name = 'Dossier'; manager = 'local'; file = 'setup.exe'; args = '/VERYSILENT /CURRENTUSER'; sha256 = (Get-FileHash (Join-Path $flDir 'setup.exe') -Algorithm SHA256).Hash; from = 'Installers\dossier-setup.exe' },
    [pscustomobject]@{ key = 'claude'; name = 'Claude'; manager = 'pinget'; id = 'Anthropic.Claude' },
    [pscustomobject]@{ key = 'claude-code'; name = 'Claude Code'; manager = 'command'; id = 'Write-Output hello' }) }
[IO.File]::WriteAllText((Join-Path $flDir 'first-logon.json'), ($flList | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
$flOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $flDir 'FirstLogon.ps1') -DryRun -MarkKey 'HKCU:\Software\W11PPI\FirstLogon-check-does-not-exist' 2>&1 | Out-String
$flOk = ($flOut -match 'Dossier: running .*setup\.exe /VERYSILENT /CURRENTUSER') -and ($flOut -match 'Claude: .*pinget\.exe install --id Anthropic\.Claude .*--scope user') -and ($flOut -match 'Claude Code: running  Write-Output hello') `
    -and ($flOut -match 'Finished: 3 done, 0 failed') -and (Test-Path (Join-Path $flDir 'first-logon.log')) -and -not (Test-Path 'HKCU:\Software\W11PPI\FirstLogon-check-does-not-exist')
Add-Content -Path (Join-Path $flDir 'setup.exe') -Value 'tampered'
$flBad = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $flDir 'FirstLogon.ps1') -DryRun -MarkKey 'HKCU:\Software\W11PPI\FirstLogon-check-does-not-exist' 2>&1 | Out-String
$flOk = $flOk -and ($flBad -match 'Dossier: FAILED - the file .*\(SHA256 differs\)') -and ($flBad -match 'Finished: 2 done, 1 failed')
if (-not $flOk) { $fail++; Write-Host "FirstLogon.ps1 -DryRun:`n$flOut`n$flBad" } else { Write-Host 'ok firstlogon dry run: local (SHA256 checked, a changed file refused), pinget user scope, command; nothing written to the profile' }

# the claude command's first-sign-in line: claude lands on the user's PATH once, and nothing installed stays a failure
$ccDir = Join-Path $tmpRoot 'claude-code'
New-Item -ItemType Directory -Force -Path (Join-Path $ccDir 'home\.local\bin') | Out-Null
$ccLine = ([string]@($erAll | Where-Object { $_.id -eq 'claude-code' })[0].sources.command).Replace('[Environment]', '[FakeEnv]')
$ccHead = @"
Remove-Item Alias:irm -Force
function irm { 'Set-StrictMode -Version Latest; `$ErrorActionPreference = "Stop"' }
Add-Type -TypeDefinition 'public static class FakeEnv { public static string Path = @"C:\one"; public static int Writes; public static string GetEnvironmentVariable(string n, string t) { return Path; } public static void SetEnvironmentVariable(string n, string v, string t) { Path = v; Writes++; } }'
`$env:USERPROFILE = '$(Join-Path $ccDir 'home')'
"@
Set-Content -Path (Join-Path $ccDir 'run.ps1') -Encoding ASCII -Value @($ccHead, $ccLine, $ccLine, 'Write-Output ([FakeEnv]::Path + " writes=" + [FakeEnv]::Writes)')
$ccNone = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $ccDir 'run.ps1') 2>&1 | Out-String
$ccNoneCode = $LASTEXITCODE
Set-Content -Path (Join-Path $ccDir 'home\.local\bin\claude.exe') -Value 'made-up'
$ccOut = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $ccDir 'run.ps1') 2>&1 | Out-String).Trim()
$ccWant = 'C:\one;' + (Join-Path $ccDir 'home\.local\bin') + ' writes=1'
if ($ccNoneCode -ne 1 -or $ccNone -match 'writes=' -or $ccOut -ne $ccWant) { $fail++; Write-Host "claude command: without claude.exe exit $ccNoneCode (want 1); with it '$ccOut' (want '$ccWant')" }
else { Write-Host 'ok firstlogon the claude command ends up on the user''s PATH once; a failed install stays a failure' }

# release files (Save-Releases.ps1): a recorded file runs only with its recorded SHA256; files that are not in releases.json are not affected
$relRoot = Join-Path $tmpRoot 'rel'
New-Item -ItemType Directory -Force -Path (Join-Path $relRoot 'Installers') | Out-Null
[IO.File]::WriteAllText((Join-Path $relRoot 'Installers\dossier-setup.exe'), 'release bytes')
$relEntry = [pscustomobject]@{ key = 'dossier'; repo = 'Erlbon/dossier'; tag = 'v1'; asset = 'dossier-setup.exe'; file = 'Installers\dossier-setup.exe'; sha256 = (Get-FileHash (Join-Path $relRoot 'Installers\dossier-setup.exe') -Algorithm SHA256).Hash.ToLower(); size = 13 }
[IO.File]::WriteAllText((Join-Path $relRoot 'Installers\releases.json'), ([pscustomobject]@{ releases = @($relEntry) } | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
$relPkg = [pscustomobject]@{ id = 'dossier'; manager = 'local' }
$relOk = (-not (Test-ReleaseFile $relPkg 'Installers\dossier-setup.exe' $relRoot)) -and (-not (Test-ReleaseFile ([pscustomobject]@{ id = 'other' }) 'Installers\dossier-setup.exe' $relRoot))
Add-Content -Path (Join-Path $relRoot 'Installers\dossier-setup.exe') -Value 'x'
$relOk = $relOk -and ((Test-ReleaseFile $relPkg 'Installers\dossier-setup.exe' $relRoot) -match 'changed since it was downloaded from Erlbon/dossier v1')
if (-not $relOk) { $fail++; Write-Host 'release files: Test-ReleaseFile does not accept the recorded file or does not refuse a changed one' } else { Write-Host 'ok software release files run only with the SHA256 recorded at download' }

# the bulk folders: only for a Deploy folder on the system drive
$bulkRoot = Join-Path $tmpRoot 'bulk\Deploy'
foreach ($n in 'SDI', 'Installers', 'Pinget', 'work') { New-Item -ItemType Directory -Force -Path (Join-Path $bulkRoot $n) | Out-Null }
. (Join-Path $root 'Deploy\Engine\Finalize.ps1')
$bk = @(Get-DeployBulkFolders $bulkRoot | ForEach-Object { Split-Path $_ -Leaf })
$bkOther = @(Get-DeployBulkFolders 'Z:\Deploy')
$bulkOk = $(if ($tmpRoot.StartsWith($env:SystemDrive, [StringComparison]::OrdinalIgnoreCase)) { ($bk -join ',') -eq 'SDI,Installers,Pinget' } else { $true }) -and ($bkOther.Count -eq 0)
if (-not $bulkOk) { $fail++; Write-Host "bulk folders: got [$($bk -join ',')] on the system drive, [$($bkOther -join ',')] elsewhere" } else { Write-Host 'ok finalize the driver pack, installers and pinget copy are removed from C:\Deploy at the end; work\ stays; never on the stick' }

# missing disks: a non-USB disk the last run saw is listed as Missing with when it was last seen; a pulled USB stick is not
. (Join-Path $root 'Deploy\Maintenance.ps1') -Job DiskHealth
$mdPrev = [pscustomobject]@{ checked = '2026-12-01T10:00:00'; disks = @(
    [pscustomobject]@{ name = 'Samsung 990'; serial = 'S1'; bus = 'NVMe'; health = 'Healthy' },
    [pscustomobject]@{ name = 'Old HDD'; serial = 'H1'; bus = 'SATA'; health = 'Healthy' },
    [pscustomobject]@{ name = 'Stick'; serial = 'U1'; bus = 'USB'; health = 'Healthy' }) }
$mdRows = @(Add-MissingDisks @([ordered]@{ name = 'Samsung 990'; serial = 'S1'; bus = 'NVMe'; health = 'Healthy' }) $mdPrev '2026-12-06T10:00:00')
$mdMiss = @($mdRows | Where-Object { $_.health -eq 'Missing' })
$mdOk = ($mdRows.Count -eq 2) -and ($mdMiss.Count -eq 1) -and ($mdMiss[0].serial -eq 'H1') -and ($mdMiss[0].last_seen -eq '2026-12-01T10:00:00') -and (Test-DiskEvent ([pscustomobject]@{ Id = 129 })) -and -not (Test-DiskEvent ([pscustomobject]@{ Id = 1 }))
if (-not $mdOk) { $fail++; Write-Host "missing disks: $($mdRows.Count) rows, missing [$(@($mdMiss | ForEach-Object { $_.serial }) -join ',')]" } else { Write-Host 'ok maint    a missing disk is listed with when it was last seen; a pulled USB stick is not' }

# hardening on/off from a config: "off" wins over "on", "on" over the item's default
$hwOff = [pscustomobject]@{ id = 'x1'; default = $false }
$hwOn = [pscustomobject]@{ id = 'x2' }
$hwOk = (Test-HardeningWanted $hwOff ([pscustomobject]@{ on = @('x1') })) -and -not (Test-HardeningWanted $hwOff $null) -and (Test-HardeningWanted $hwOn $null) `
    -and -not (Test-HardeningWanted $hwOn ([pscustomobject]@{ off = @('x2') })) -and -not (Test-HardeningWanted $hwOff ([pscustomobject]@{ on = @('x1'); off = @('x1') }))
if (-not $hwOk) { $fail++; Write-Host 'hardening: on/off from the config are not applied as off > on > default' } else { Write-Host 'ok hardening a preset turns items on or off (off wins)' }
# ===== end PINGET AND APPS

# ===== APP TRANSFER: hand-offs written by IanitorPE's App Transfer (spec docs\app-transfer-handoff.md), read by the wizard, the
# engine and the runner. Everything below works on a made-up stick in the check's own temp folder.
. (Join-Path $root 'Deploy\Common.ps1')
. (Join-Path $root 'Deploy\AppTransfer-Lib.ps1')
$utf8 = New-Object System.Text.UTF8Encoding($false)
function New-HandoffList {
    # one hand-off folder <stick>\w11ppi\app-transfer\<Name>\<Name>.json; returns the list's path
    param([string]$Stick, [string]$Name, $Data)
    $d = Join-Path $Stick ('w11ppi\app-transfer\' + $Name)
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    $p = Join-Path $d ($Name + '.json')
    [IO.File]::WriteAllText($p, (ConvertTo-Json -InputObject $Data -Depth 8), $utf8)
    return $p
}
$atStick = Join-Path $tmpRoot 'at-stick'          # a W11PPI stick (w11ppi\stick.id)
$atLoose = Join-Path $tmpRoot 'at-unmarked'       # a drive without a mark: never read
New-Item -ItemType Directory -Force -Path (Join-Path $atStick 'w11ppi'), $atLoose | Out-Null
Set-Content -Path (Join-Path $atStick 'w11ppi\stick.id') -Value 'test stick' -Encoding ASCII
$atOldData = [ordered]@{
    format = 1; from_pc = 'OLDPC'; read_on = '2026-12-04T14:10:00'; windows = 'Windows 10 Pro 22H2'; managed_by = 'Example AS'
    written_by = 'check.ps1'; a_field_from_the_future = @{ x = 1 }
    packages = @(
        [ordered]@{ manager = 'choco'; id = 'googlechrome'; name = 'Google Chrome'; was = '131.0'; user = $null; match = 'sure'; ticked = $true; sources = [ordered]@{ winget = 'Google.Chrome' } },
        [ordered]@{ manager = 'winget'; id = 'Mozilla.Firefox'; name = 'Firefox'; was = '120'; match = 'likely'; ticked = $false },
        [ordered]@{ manager = 'winget'; id = 'Zoom.Zoom'; name = 'Zoom Workplace'; was = '6.2'; user = 'Kari'; match = 'likely'; ticked = $false },
        [ordered]@{ manager = 'winget'; id = 'Some.Tool'; name = 'Some tool'; was = '1.0'; match = 'sure'; ticked = $true },
        [ordered]@{ manager = 'local'; id = 'installers\LabelSetup.cmd'; name = 'Label printer tool'; was = '5.1'; match = 'picked'; ticked = $true; args = ''; interactive = $true },
        [ordered]@{ manager = 'local'; id = '..\..\..\escape.cmd'; name = 'Escape'; match = 'picked'; ticked = $true },
        [ordered]@{ manager = 'msstore'; id = '9NBLGGH4NNS1'; name = 'A Store app'; ticked = $true })
    organisation = @([ordered]@{ name = 'Company VPN client'; publisher = 'Example AS'; was = '4.0' })
    not_matched = @([ordered]@{ name = 'Accounting program 2024'; publisher = 'Example AS'; was = '2024.3'; user = $null }, [ordered]@{ name = 'Old scanner tool'; was = '1.0' })
    not_moved = @([ordered]@{ name = 'Microsoft Visual C++ 2015-2022 Redistributable (x64)'; why = 'runtime' })
    users = @([ordered]@{ name = 'Kari'; full_name = 'Kari Nordmann'; kind = 'microsoft'; email = 'kari@example.com'; admin = $false; last_signed_in = $false; main = $true; picture = 'users\Kari.png' },
              [ordered]@{ name = 'Ola'; kind = 'local'; admin = $true; last_signed_in = $true; main = $false; picture = '..\..\escape.png' })
    used_on = @()
}
$atOld = New-HandoffList $atStick 'OLDPC-2026-12-04' $atOldData
New-Item -ItemType Directory -Force -Path (Join-Path (Split-Path $atOld) 'installers') | Out-Null
Set-Content -Path (Join-Path (Split-Path $atOld) 'installers\LabelSetup.cmd') -Value '@exit /b 0' -Encoding ASCII
Add-Type -AssemblyName System.Drawing
New-Item -ItemType Directory -Force -Path (Join-Path (Split-Path $atOld) 'users') | Out-Null
$kariBmp = New-Object System.Drawing.Bitmap(48, 48)   # Kari's account picture beside the list; Ola's climbs out of the folder and is refused
$kariBmp.Save((Join-Path (Split-Path $atOld) 'users\Kari.png'), [System.Drawing.Imaging.ImageFormat]::Png); $kariBmp.Dispose()
[IO.File]::WriteAllText((Join-Path (Split-Path $atOld) 'OLDPC-2026-12-04.winget.json'), '{ "Sources": [] }', $utf8)   # the import file: never read as a list
$atOther = New-HandoffList $atStick 'OTHER-2026-12-03' ([ordered]@{ format = 1; from_pc = 'OTHER'; packages = @([ordered]@{ manager = 'winget'; id = 'Other.App'; name = 'Other'; ticked = $true }); used_on = @() })
$atUsed = New-HandoffList $atStick 'USED-2026-11-01' ([ordered]@{ format = 1; from_pc = 'USEDPC'; packages = @(); users = @([ordered]@{ name = 'Ola'; main = $true }, [ordered]@{ name = 'Per' }); used_on = @([ordered]@{ pc = 'NEWPC1'; date = '2026-11-02T10:00:00'; by = 'w11ppi' }) })
$atNew = New-HandoffList $atStick 'NEW-2026-12-05' ([ordered]@{ format = 2; from_pc = 'FUTURE'; packages = @(); used_on = @() })
[void](New-HandoffList $atLoose 'LOOSE-2026-12-04' ([ordered]@{ format = 1; from_pc = 'LOOSE'; packages = @(); used_on = @() }))
$atOldHash = (Get-FileHash $atOld).Hash

# the library: finding, reading, choosing, the plan, paths that climb out, "used on", the run-script path, the search helpers
$found = @(Find-AppTransferHandoffs @($atStick, $atLoose, (Join-Path $tmpRoot 'not-there')))
$selAsk = Select-AppTransferHandoff $found
$selOne = Select-AppTransferHandoff @($found | Where-Object { $_.FromPc -ne 'OTHER' })
$selNone = Select-AppTransferHandoff @($found | Where-Object { -not $_.Unused -or -not $_.Ok })
$findOk = ($found.Count -eq 4) -and -not @($found | Where-Object { $_.FromPc -eq 'LOOSE' -or $_.Path -like '*.winget.json' }).Count -and ($selAsk.Mode -eq 'ask') -and ($selAsk.Choices.Count -eq 2) `
    -and ($selOne.Mode -eq 'apply') -and ($selOne.Handoff.FromPc -eq 'OLDPC') -and ($selNone.Mode -eq 'none') -and ($selNone.Used.Count -eq 1) -and (@($selAsk.Problems) -match 'NEW-2026-12-05: made by a newer App Transfer \(format 2\)')
$readOk = (Read-AppTransferHandoff $atOld).Ok -and -not (Read-AppTransferHandoff $atNew).Ok -and ((Read-AppTransferHandoff (Join-Path (Split-Path $atOld) 'OLDPC-2026-12-04.winget.json')).Problem -match 'no "format"')
$hOld = Read-AppTransferHandoff $atOld
$atCat = [pscustomobject]@{}
Import-Catalog $atCat (Join-Path $root 'Deploy')
$plan = Get-AppTransferPlan $hOld $atCat
$xNames = @($plan.Extra | ForEach-Object { $_.name })
$lbl = @($plan.Extra | Where-Object { $_.name -eq 'Label printer tool' })[0]
$esc = @($plan.Extra | Where-Object { $_.name -eq 'Escape' })[0]
$planOk = (@($plan.Catalog | ForEach-Object { $_.Key }) -join ',') -eq 'googlechrome,firefox' -and (@($plan.Catalog | Where-Object { $_.Ticked }).Count -eq 1) `
    -and (($xNames -join ',') -eq 'Zoom Workplace,Some tool,Label printer tool,Escape') -and ($lbl.id -eq (Join-Path (Split-Path $atOld) 'installers\LabelSetup.cmd')) -and $lbl.interactive `
    -and ($esc.problem -match 'not inside the hand-off folder') -and -not $esc.ticked -and ($plan.Skipped.Count -eq 1) -and ((Get-AppTransferTickedCount $plan) -eq 3) `
    -and ($plan.ManagedBy -eq 'Example AS') -and ($plan.NotMatched.Count -eq 2) -and ($plan.Organisation.Count -eq 1)
$pathOk = ($null -eq (Resolve-HandoffLocalPath $atStick '..\x.exe')) -and ($null -eq (Resolve-HandoffLocalPath $atStick 'C:\Windows\notepad.exe')) -and ((Resolve-HandoffLocalPath $atStick 'installers\a.exe') -eq (Join-Path $atStick 'installers\a.exe'))
# "used on": appended, every other field kept (also one the reader does not know), UTF-8 without BOM, a non-ASCII name intact
$useCopy = Join-Path $tmpRoot 'used-copy.json'
$nonAsciiPc = 'KONTOR-' + [char]0xC5 + [char]0xD8
[IO.File]::WriteAllText($useCopy, ([IO.File]::ReadAllText($atOld, $utf8)).Replace('"OLDPC"', '"' + $nonAsciiPc + '"'), $utf8)
[void](Add-AppTransferUse $useCopy 'NEWPC' 'runner')
[void](Add-AppTransferUse $useCopy 'NEWPC2' 'w11ppi')
$uBytes = [IO.File]::ReadAllBytes($useCopy)
$uData = [IO.File]::ReadAllText($useCopy, $utf8) | ConvertFrom-Json
$useOk = ($uBytes[0] -ne 0xEF) -and (@($uData.used_on).Count -eq 2) -and ($uData.used_on[0].pc -eq 'NEWPC') -and ($uData.used_on[1].by -eq 'w11ppi') -and ($uData.from_pc -eq $nonAsciiPc) `
    -and ($uData.a_field_from_the_future.x -eq 1) -and (@($uData.packages).Count -eq 7) -and -not (Read-AppTransferHandoff $useCopy).Unused
# the list found again by its folder after the stick got another letter; gone = $null
$info = New-AppTransferInfo $plan
Set-Prop $info 'handoff' (Join-Path $tmpRoot 'old-letter\w11ppi\app-transfer\OLDPC-2026-12-04\OLDPC-2026-12-04.json')
$againOk = ((Find-AppTransferFile $info @($atLoose, $atStick)) -eq $atOld) -and ($null -eq (Find-AppTransferFile $info @($atLoose)))
# a run without the wizard (Presets\default): a catalogue program comes from the catalogue, one already chosen is not doubled, the
# list's own programs go into software.app_transfer and its installer file is copied into the work folder
$pcfg = [pscustomobject]@{ software = [pscustomobject]@{ user_programs = @([pscustomobject]@{ manager = 'choco'; id = 'googlechrome'; name = 'Google Chrome' }) } }
$pN = Add-AppTransferToConfig $pcfg $hOld $atCat (Join-Path $tmpRoot 'preset-work')
$pAt = @($pcfg.software.app_transfer)
$pLbl = @($pAt | Where-Object { $_.name -eq 'Label printer tool' })[0]
$presetOk = ($pN -eq 2) -and (($pAt | ForEach-Object { $_.name }) -join ',') -eq 'Some tool,Label printer tool' -and ($pLbl.id -eq (Join-Path $tmpRoot 'preset-work\app-transfer\installers\LabelSetup.cmd')) -and (Test-Path $pLbl.id) `
    -and ($pcfg.app_transfer.from_pc -eq 'OLDPC') -and ((@($pcfg.app_transfer.by_hand) -join ',') -eq 'Accounting program 2024,Old scanner tool') -and ($pcfg.app_transfer.folder -eq 'OLDPC-2026-12-04')
$pcfg2 = [pscustomobject]@{ software = [pscustomobject]@{ user_programs = @() } }
[void](Add-AppTransferToConfig $pcfg2 $hOld $atCat)
$presetOk = $presetOk -and (@($pcfg2.software.app_transfer | Where-Object { $_.id -eq 'googlechrome' -and (Get-SourceId $_ 'winget') -eq 'Google.Chrome' }).Count -eq 1)
# ... and the users' files: to the account of the same name (or the one made from that old user); the others are named, not skipped silently
$udPlan = [pscustomobject]@{ Folder = 'E:\w11ppi\app-transfer\OLDPC-2026-12-04'; Path = 'E:\x.json'; FromPc = 'OLDPC'; DataList = [pscustomobject]@{ Path = 'E:\x.data.json'; Problem = ''; Data = [pscustomobject]@{ users = @([pscustomobject]@{ name = 'Kari' }, [pscustomobject]@{ name = 'Ola' }, [pscustomobject]@{ name = 'Per' }) } } }
$ud1 = New-AppTransferUserData $udPlan @([pscustomobject]@{ name = 'kari' }, [pscustomobject]@{ name = 'boss'; from_old = 'Ola' })
$udL = Get-AppTransferUserDataLine $ud1 $udPlan.DataList
$presetOk = $presetOk -and ((@($ud1.map | ForEach-Object { $_.from + '>' + $_.to }) -join ',') -eq 'Kari>kari,Ola>boss') -and ((@($ud1.left) -join ',') -eq 'Per') -and ($udL -match 'Kari -> kari') -and ($udL -match 'NOT moved[^\r\n]*Per') `
    -and ((Get-AppTransferUserDataLine $null ([pscustomobject]@{ Problem = 'broken' })) -match 'NOT moved: broken') -and ($null -eq $pcfg.PSObject.Properties['user_data'])
# the search helpers: the exact name only (brackets, versions and case aside), winget's table read by its header
$hits = @([pscustomobject]@{ Name = 'Accounting Pro'; Id = 'A.Pro' }, [pscustomobject]@{ Name = 'Accounting Program 2024 (x64)'; Id = 'A.Prog' })
$wRow = { param($a, $b, $c) $a.PadRight(26) + $b.PadRight(20) + $c.PadRight(9) + 'winget' }   # winget's columns: Name, Id, Version, Source
$table = (@(("   - `r" + (& $wRow 'Name' 'Id' 'Version')).Replace('winget', 'Source'), ('-' * 61), (& $wRow 'Accounting Program 2024' 'Example.Accounting' '2024.3'),
    (& $wRow ('Accounting Pro Suite Ul' + [char]0x2026) ('Example.AccSuit' + [char]0x2026) '1.0')) -join "`r`n") + "`r`n"
$tRows = @(ConvertFrom-WingetTable $table)
$searchOk = ((Find-OnlineMatch 'Accounting program 2024' $hits).Id -eq 'A.Prog') -and ($null -eq (Find-OnlineMatch 'Accounting' $hits)) -and ((ConvertTo-MatchName 'Foo Bar 1.2.3 (x64)') -eq 'foo bar') `
    -and ($tRows.Count -eq 1) -and ($tRows[0].Id -eq 'Example.Accounting') -and ($tRows[0].Name -eq 'Accounting Program 2024') -and ($tRows[0].Version -eq '2024.3')
# "Install these programs.cmd": ASCII, CRLF, starts the runner two folders up with this folder, the quote not escaped by a backslash
$cmdText = Get-RunnerCmdText
$cmdOk = ($cmdText -notmatch '[^\x00-\x7F]') -and ($cmdText -match "`r`n") -and $cmdText.Contains('%~dp0..\..\runner\Install-Programs.ps1') -and $cmdText.Contains('-STA -File "%RUNNER%" -Handoff "%~dp0."')
if (-not ($findOk -and $readOk -and $planOk -and $pathOk -and $useOk -and $againOk -and $presetOk -and $searchOk -and $cmdOk)) {
    $fail++
    Write-Host "app transfer library: find+choose=$findOk read=$readOk plan=$planOk paths=$pathOk used_on=$useOk found-again=$againOk preset=$presetOk search=$searchOk cmd=$cmdOk"
} else { Write-Host 'ok apptrans library: lists found only on marked drives, one unused applied, two asked, newer format refused; plan, path escape, used_on (fields kept), preset run, search, the .cmd' }

# the engine: a hand-off's winget id goes through pinget (winget itself is gone, 6 Dec 2026), with Chocolatey as backup in the
# deploy; the runner on someone else's PC never uses Chocolatey and sends a choco program through its pinget id
$script:wgCalls = New-Object System.Collections.ArrayList
$fakePinget = Join-Path $tmpRoot 'fake-pinget\pinget.exe'
New-Item -ItemType Directory -Force -Path (Split-Path $fakePinget) | Out-Null
Set-Content -Path $fakePinget -Value 'not a real program' -Encoding ASCII
$env:W11PPI_PINGET = $fakePinget
$script:Failures = New-Object System.Collections.ArrayList
$engRes = & {
    $DryRun = $false; $DeployRoot = $tmpRoot; $WorkDir = Join-Path $tmpRoot 'at-engine'; $LogPath = (Join-Path $tmpRoot 'apptransfer-engine.log'); $ChocoBackup = $true
    $Config = [pscustomobject]@{ settings = [pscustomobject]@{ prefer_saved_installers = $false } }
    . (Join-Path $root 'Deploy\Engine\Core.ps1')
    . (Join-Path $root 'Deploy\Engine\Software.ps1')
    $show = { param($p) @(Get-InstallMethods $p | ForEach-Object { $_.Manager + ':' + $_.Id }) -join ' else ' }
    $r = @{}
    $r.winget = & $show ([pscustomobject]@{ manager = 'winget'; id = 'Google.Chrome'; key = 'at-chrome'; sources = [pscustomobject]@{ choco = 'googlechrome' } })
    $r.pinget = & $show ([pscustomobject]@{ manager = 'pinget'; id = 'firefox'; sources = [pscustomobject]@{ pinget = 'Mozilla.Firefox'; choco = 'firefox' } })
    $NoChocolateyBootstrap = $true
    $r.runnerWinget = & $show ([pscustomobject]@{ manager = 'winget'; id = 'Google.Chrome'; key = 'at-chrome'; sources = [pscustomobject]@{ choco = 'googlechrome' } })
    function Get-Command { [CmdletBinding()] param([Parameter(Position = 0)]$Name) if ([string]$Name -eq 'choco.exe') { return $null }; Microsoft.PowerShell.Core\Get-Command $Name -ErrorAction SilentlyContinue }
    $r.runnerChoco = & $show ([pscustomobject]@{ manager = 'choco'; id = 'googlechrome'; sources = [pscustomobject]@{ winget = 'Google.Chrome' } })
    $r.runnerNoBoot = Initialize-Chocolatey
    function Test-PingetExe { param($Path) $null }
    $r.runnerPinget = Initialize-Pinget
    $r
}
$pa = (Get-PingetArgs 'X.Y') -join ' '
$pinOk = ($engRes.winget -eq 'pinget:Google.Chrome else choco:googlechrome') -and ($engRes.pinget -eq 'pinget:Mozilla.Firefox else choco:firefox') `
    -and ($engRes.runnerWinget -eq 'pinget:Google.Chrome') -and ($engRes.runnerChoco -eq 'pinget:Google.Chrome') -and ($engRes.runnerNoBoot -eq $false) `
    -and ($engRes.runnerPinget -eq $fakePinget) -and ($pa -like 'install --id X.Y --exact --source winget --scope machine*') -and ($pa -notmatch 'accept-source')
if (-not $pinOk) { $fail++; Write-Host ("pinget: winget=[{0}] pinget=[{1}] runner winget=[{2}] runner choco=[{3}] runner bootstraps choco={4} runner pinget={5}" -f $engRes.winget, $engRes.pinget, $engRes.runnerWinget, $engRes.runnerChoco, $engRes.runnerNoBoot, $engRes.runnerPinget) }
else { Write-Host 'ok apptrans engine: a winget id goes through pinget, Chocolatey as backup; the runner runs pinget from the stick, never installs Chocolatey, sends a choco program through its pinget id' }

# the software stage with a hand-off's programs, as the runner runs it (no Chocolatey on the PC, and it is not installed): a choco
# id with a winget id goes through winget, one without is "install by hand"; the installer that needs clicks runs last; "used on"
# is written back after the stage, and a stick that is gone only gives a warning
$useTarget = Join-Path $tmpRoot 'used-by-engine\OLDPC-2026-12-04.json'
New-Item -ItemType Directory -Force -Path (Split-Path $useTarget) | Out-Null
Copy-Item $atOld $useTarget
$script:Failures = New-Object System.Collections.ArrayList
$script:wgCalls = New-Object System.Collections.ArrayList
$stLog = Join-Path $tmpRoot 'apptransfer-stage.log'
$stRes = & {
    $DryRun = $false; $DeployRoot = $tmpRoot; $WorkDir = Join-Path $tmpRoot 'at-stage'; $LogPath = $stLog; $NoChocolateyBootstrap = $true
    $Config = [pscustomobject]@{ settings = [pscustomobject]@{ prefer_saved_installers = $false }; computer_name = 'NEWPC'
        software = [pscustomobject]@{ app_transfer = @(
            [pscustomobject]@{ manager = 'local'; id = (Join-Path (Split-Path $atOld) 'installers\LabelSetup.cmd'); name = 'Label printer tool'; key = 'at-label'; interactive = $true; timeout_minutes = 30 },
            [pscustomobject]@{ manager = 'winget'; id = 'Some.Tool'; name = 'Some tool'; key = 'at-some' },
            [pscustomobject]@{ manager = 'choco'; id = 'googlechrome'; name = 'Google Chrome'; key = 'googlechrome'; sources = [pscustomobject]@{ winget = 'Google.Chrome' } },
            [pscustomobject]@{ manager = 'choco'; id = 'chocoonly'; name = 'Choco only'; key = 'chocoonly' }) }
        app_transfer = [pscustomobject]@{ handoff = $useTarget; folder = 'OLDPC-2026-12-04'; file = 'OLDPC-2026-12-04.json'; from_pc = 'OLDPC'; managed_by = 'Example AS'; by_hand = @('Old scanner tool'); organisation = @('Company VPN client') } }
    . (Join-Path $root 'Deploy\Engine\Core.ps1')
    . (Join-Path $root 'Deploy\Engine\Software.ps1')
    function Get-Command { [CmdletBinding()] param([Parameter(Position = 0)]$Name) if ([string]$Name -eq 'choco.exe') { return $null }; Microsoft.PowerShell.Core\Get-Command $Name -ErrorAction SilentlyContinue }   # no Chocolatey here, whatever this PC has
    function Wait-Network { param($s) [pscustomobject]@{ Ok = $true; ChocolateyUp = $true; Level = 'ok'; Detail = 'stand-in' } }
    function Test-PackageId { param($Manager, $Id) $true }
    function Test-PingetExe { param($Path) $null }
    function Get-PingetInstaller { param($Exe, $Id) [pscustomobject]@{ Found = $true; Type = 'exe' } }
    function Update-SessionPath { }
    function Confirm-OnPath { }
    function Invoke-WithTimeout { param([string]$File, [string[]]$ArgumentList = @(), [int]$Minutes = 5, [string]$ArgumentString = '', [string]$LogPath = '', [string]$WorkingDirectory = '')
        [void]$script:wgCalls.Add(('{0} {1} [{2} min]' -f (Split-Path $File -Leaf), ($ArgumentList -join ' '), $Minutes)); 0 }
    Install-Software
    Complete-AppTransfer
    $keepRes = $script:PackageResults
    foreach ($case in @(@('installed', 'failed', ''), @('skipped', '', 'no working network (none)'), @('failed', '', 'x'))) {
        # network missing, or nothing installed: the list stays unused (the first case, one installed, marks it: the second use below)
        $script:PackageResults = @([pscustomobject]@{ Name = 'a'; Status = $case[0]; Detail = $case[2]; NeedsYou = $false }, [pscustomobject]@{ Name = 'b'; Status = 'failed'; Detail = ''; NeedsYou = $false })
        Complete-AppTransfer
    }
    $script:PackageResults = $keepRes
    $Config.app_transfer.handoff = Join-Path $tmpRoot 'gone\x.json'; $Config.app_transfer.folder = 'NOT-THERE'
    Complete-AppTransfer   # the stick is gone: a warning, nothing thrown
    @($script:PackageResults)
}
$stText = $(if (Test-Path $stLog) { Get-Content $stLog -Raw } else { '' })
$stUsed = [IO.File]::ReadAllText($useTarget, $utf8) | ConvertFrom-Json
$stCalls = @($script:wgCalls)
$stOk = ($stCalls.Count -eq 3) -and ($stCalls[0] -like 'pinget.exe install --id Some.Tool*') -and ($stCalls[1] -like 'pinget.exe install --id Google.Chrome*') -and ($stCalls[2] -like 'LabelSetup.cmd *[[]30 min[]]') `
    -and (@($stRes | Where-Object { $_.Status -eq 'installed' }).Count -eq 3) -and (@($stRes | Where-Object { $_.Status -eq 'failed' -and $_.Name -eq 'Choco only' }).Count -eq 1) -and (@($stRes | Where-Object { $_.NeedsYou }).Count -eq 1) `
    -and ($stText -match 'needs you: Label printer tool has no silent switches') -and ($stText -match 'install by hand, from OLDPC \(no package was found for them\): Old scanner tool') -and ($stText -match 'put on OLDPC by Example AS: Company VPN client') `
    -and ($stText -match 'DO: install pinget:Google\.Chrome') -and (@($stUsed.used_on).Count -eq 2) -and ([regex]::Matches($stText, 'is NOT marked as used').Count -eq 2) -and ($stUsed.used_on[0].pc -eq 'NEWPC') -and ($stUsed.used_on[0].by -eq 'w11ppi') `
    -and ($stText -match 'the stick with the App Transfer list NOT-THERE is not plugged in')
if (-not $stOk) { $fail++; Write-Host ("app transfer stage: calls=[{0}] results=[{1}]" -f ($stCalls -join ' | '), (@($stRes | ForEach-Object { "$($_.Name)=$($_.Status)" }) -join ', ')) }
else { Write-Host 'ok apptrans stage: no Chocolatey = the pinget id or "install by hand"; the installer that needs clicks runs last (30 min); report lines; used_on written, a missing stick only warns' }
Remove-Item Env:\W11PPI_PINGET
Remove-Item Env:\PINGET_APPROOT -ErrorAction SilentlyContinue   # set for the stand-in Pinget calls above
$script:Failures = New-Object System.Collections.ArrayList

# the wizard with the made-up stick: two unused lists (offered on the Users page, none applied until one is picked), one
# used, one of a newer format; the self-test picks OLDPC, imports and undoes its users, drives the card, and checks
# the card without a list; Start deploy then writes its programs and copies its installer
$env:W11PPI_HANDOFF_ROOTS = $atStick + ';' + $atLoose
$atw = Join-Path $tmpRoot 'wizard-apptransfer'
$atOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $root 'Deploy\Start-Wizard.ps1') -SelfTest -WorkDir $atw 2>&1 | Out-String
$env:W11PPI_HANDOFF_ROOTS = Join-Path $tmpRoot 'no-sticks'
$atChosen = $(if (Test-Path (Join-Path $atw 'config.chosen.json')) { Get-Content (Join-Path $atw 'config.chosen.json') -Raw | ConvertFrom-Json } else { $null })
$atOwn = $(if ($atChosen) { @($atChosen.software.app_transfer) } else { @() })
$atLblC = @($atOwn | Where-Object { $_.name -eq 'Label printer tool' })[0]
$atInstallLines = @($atOut -split "`r?`n" | Where-Object { $_ -match 'DRYRUN would install' })
$atLastLine = $(if ($atInstallLines.Count) { $atInstallLines[$atInstallLines.Count - 1] } else { '' })
$wizAtOk = ($atOut -match 'SELFTEST app transfer ok') -and ($atOut -match 'SELFTEST OK') -and $atChosen -and ((@($atOwn | ForEach-Object { $_.name }) -join ',') -eq 'Some tool,Label printer tool') `
    -and ($atLblC.id -eq (Join-Path $atw 'app-transfer\installers\LabelSetup.cmd')) -and (Test-Path $atLblC.id) -and ($atChosen.app_transfer.from_pc -eq 'OLDPC') `
    -and ((@($atChosen.app_transfer.by_hand) -join ',') -eq 'Accounting program 2024,Old scanner tool') -and (@($atChosen.software.PSObject.Properties | ForEach-Object { @($_.Value) } | Where-Object { $_.key -eq 'googlechrome' -or $_.id -eq 'googlechrome' }).Count -eq 1) `
    -and ($atLastLine -match 'LabelSetup\.cmd.*needs you') -and ($atOut -match 'DRYRUN would write "used on') -and ((Get-FileHash $atOld).Hash -eq $atOldHash)
if (-not $wizAtOk) { $fail++; Write-Host 'wizard app transfer failed:'; $atOut -split "`r?`n" | Where-Object { $_ -match 'self-test|SELFTEST|ERROR|app_transfer|LabelSetup' } | Select-Object -Last 12 | ForEach-Object { Write-Host "  $_" } }
else { Write-Host 'ok apptrans wizard: the Users page offers two unused lists and waits for a pick and the import choice (old users imported, undone, made passable), refuses a newer format, ticks on top of the profile, the From card, online search, pick an installer, a used list on purpose; Start deploy copies the installer and the list is not changed by a dry run' }

# the runner: copied with Tools\Copy-Runner.ps1 (its file list must be complete: the self-test runs from the copy), then its self-test
$rdir = Join-Path $tmpRoot 'stick-runner\w11ppi\runner'
$cpOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Copy-Runner.ps1') -Destination $rdir 2>&1 | Out-String
$cpOk = ($LASTEXITCODE -eq 0) -and (Test-Path (Join-Path $rdir 'Install-Programs.ps1')) -and (Test-Path (Join-Path $rdir 'Engine\Software.ps1')) -and (Test-Path (Join-Path $rdir 'runner-version.txt'))
$rOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $rdir 'Install-Programs.ps1') -SelfTest -Handoff ((Split-Path $atOld) + '\.') -WorkDir (Join-Path $tmpRoot 'runner-work') 2>&1 | Out-String
$rLines = @($rOut -split "`r?`n" | Where-Object { $_ -like 'RUNNER *' })
$rOk = ($rOut -match 'RUNNER OK') -and ($rOut -match 'RUNNER skipped\s+Some tool: dry run') -and ($rOut -match 'RUNNER by hand\s+Accounting program 2024') -and ($rOut -match 'RUNNER by hand\s+Old scanner tool') `
    -and ($rLines.Count -ge 3) -and ($rLines[2] -match 'Label printer tool \(needed you\)') -and ($rOut -notmatch 'Escape|Zoom') -and ((Get-FileHash $atOld).Hash -eq $atOldHash) -and (Test-Path (Join-Path $tmpRoot 'runner-work\runner.log'))
$rNew = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $rdir 'Install-Programs.ps1') -SelfTest -Handoff (Split-Path $atNew) -WorkDir (Join-Path $tmpRoot 'runner-work2') 2>&1 | Out-String
$rNewOk = ($LASTEXITCODE -eq 1) -and ($rNew -match 'made by a newer App Transfer \(format 2\)')
$rNone = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $rdir 'Install-Programs.ps1') -SelfTest -Handoff $atLoose -WorkDir (Join-Path $tmpRoot 'runner-work3') 2>&1 | Out-String
$rNoneOk = ($LASTEXITCODE -eq 1) -and ($rNone -match 'No App Transfer list was found')
if (-not ($cpOk -and $rOk -and $rNewOk -and $rNoneOk)) { $fail++; Write-Host "runner: copy=$cpOk selftest=$rOk newer-format=$rNewOk no-list=$rNoneOk"; ($rOut -split "`r?`n") | Select-Object -Last 10 | ForEach-Object { Write-Host "  $_" } }
else { Write-Host 'ok apptrans runner: Copy-Runner.ps1 makes a complete \w11ppi\runner (its self-test runs from the copy): ticks as listed, the one that needs you last, by-hand list; a newer format and a folder without a list are refused' }

# ----- READ THIS PC: the users and programs of the running Windows as a hand-off list (Deploy\ThisPc-Lib.ps1, Read-ThisPc.ps1).
# It only READS this PC's registry (no hive is loaded here: -NoHiveLoad, and the load/unload pair is checked with a stand-in reg).
. (Join-Path $root 'Deploy\ThisPc-Lib.ps1')
$rtp = Join-Path $tmpRoot 'read-this-pc'
New-Item -ItemType Directory -Force -Path $rtp | Out-Null
# names: support accounts and the account name the new PC would get
$supOk = (Test-ThisPcSupportName 'Administrator') -and (Test-ThisPcSupportName 'admin2') -and (Test-ThisPcSupportName 'kari-admin') -and (Test-ThisPcSupportName 'IT') -and (Test-ThisPcSupportName 'deploy-tmp') `
    -and -not (Test-ThisPcSupportName 'Kari') -and -not (Test-ThisPcSupportName 'Admiral') -and -not (Test-ThisPcSupportName 'Edith') `
    -and ((Get-ThisPcNewName '' 'kari.CONTOSO') -eq 'kari') -and ((Get-ThisPcNewName 'Ola' 'ola.000') -eq 'Ola') -and ((Get-ThisPcNewName '' 'a-very-long-profile-folder-name') -eq 'a-very-long-profile-') -and ((Get-ThisPcNewName '' 'x[1]') -eq 'x1')
# the main user: the last one signed in; a support account signed in last gives way to the most recently used other profile
$mu = { param($u) [string](Select-ThisPcMainUser $u).name }
$uK = [pscustomobject]@{ name = 'Kari'; profile = 'Kari'; last_signed_in = $false; last_used = '2026-11-30T10:00:00' }
$uO = [pscustomobject]@{ name = 'Ola'; profile = 'Ola'; last_signed_in = $false; last_used = '2026-10-01T10:00:00' }
$uA = [pscustomobject]@{ name = 'Administrator'; profile = 'Administrator'; last_signed_in = $true; last_used = '2026-12-07T10:00:00' }
$uO2 = [pscustomobject]@{ name = 'Ola'; profile = 'Ola'; last_signed_in = $true; last_used = '2026-10-01T10:00:00' }
$mainOk = ((& $mu @($uK, $uO, $uA)) -eq 'Kari') -and ((& $mu @($uK, $uO2)) -eq 'Ola') -and ((& $mu @($uA)) -eq 'Administrator') -and ($null -eq (Select-ThisPcMainUser @()))
# what is not moved, and which Store apps are named
$whyOk = ((Get-ThisPcNotMovedWhy 'Microsoft Visual C++ 2015-2022 Redistributable (x64)') -eq 'runtime') -and ((Get-ThisPcNotMovedWhy 'NVIDIA Graphics Driver 551.23') -eq 'driver') `
    -and ((Get-ThisPcNotMovedWhy 'Dell SupportAssist') -eq 'maker') -and ((Get-ThisPcNotMovedWhy 'Microsoft Edge') -eq 'other') -and ((Get-ThisPcNotMovedWhy 'Google Chrome') -eq '') -and ((Get-ThisPcNotMovedWhy '7-Zip 24.08 (x64)') -eq '') `
    -and ((Get-ThisPcStoreAppName 'SpotifyAB.SpotifyMusic_1.2.3.0_x64__zpdnekdrzrea0').Name -eq 'SpotifyAB.SpotifyMusic') -and ($null -eq (Get-ThisPcStoreAppName 'Microsoft.WindowsCalculator_11.2.0.0_x64__8wekyb3d8bbwe')) `
    -and ($null -eq (Get-ThisPcStoreAppName 'Microsoft.VCLibs.140.00_14.0.0.0_x64__abc')) -and ($null -eq (Get-ThisPcStoreAppName 'not-a-package'))
# FILETIME halves as ProfileList keeps them (a negative low half is a large unsigned one)
$ftWant = [DateTime]::new(2026, 12, 1, 8, 30, 0, [DateTimeKind]::Local)
$ftRaw = $ftWant.ToFileTime()
$ftHigh = [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]($ftRaw -shr 32)), 0); $ftLow = [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]($ftRaw -band 0xFFFFFFFFL)), 0)
$ftOk = ((ConvertFrom-ThisPcFileTime $ftHigh $ftLow) -eq $ftWant) -and ($null -eq (ConvertFrom-ThisPcFileTime $null 1)) -and ($null -eq (ConvertFrom-ThisPcFileTime 0 0))
# a user hive is always unloaded: a stand-in reg.exe logs its calls; the reading throws, and the unload of the same name still follows
$stubLog = Join-Path $rtp 'reg-calls.txt'
$stubReg = Join-Path $rtp 'reg-stub.cmd'
Set-Content -Path $stubReg -Encoding ASCII -Value @('@echo off', ('echo %*>>"' + $stubLog + '"'), 'if /i "%1"=="load" exit /b %W11PPI_STUB_LOAD%', 'exit /b 0')
$env:W11PPI_REG = $stubReg
$env:W11PPI_STUB_LOAD = '0'
$hiveThrew = $false
try { [void](Invoke-WithUserHive (Join-Path $rtp 'NTUSER.DAT') { param($k) throw 'reading failed' }) } catch { $hiveThrew = ($_.Exception.Message -match 'reading failed') }
$calls1 = @(Get-Content -LiteralPath $stubLog)
$hiveRet = Invoke-WithUserHive (Join-Path $rtp 'NTUSER.DAT') { param($k) 'read' }
$env:W11PPI_STUB_LOAD = '1'
Remove-Item -LiteralPath $stubLog -Force
$loadFailed = $false
try { [void](Invoke-WithUserHive (Join-Path $rtp 'NTUSER.DAT') { param($k) 'never' }) } catch { $loadFailed = ($_.Exception.Message -match 'could not open') }
$calls2 = @(Get-Content -LiteralPath $stubLog)
Remove-Item Env:\W11PPI_REG, Env:\W11PPI_STUB_LOAD
$hiveName = $(if ($calls1.Count) { ($calls1[0] -split ' ')[1] } else { '' })
$hiveOk = $hiveThrew -and ($calls1.Count -eq 2) -and ($calls1[0] -match '^load HKLM\\W11PPI_READ_[0-9a-f]{8} .*NTUSER\.DAT') -and ($calls1[1] -eq ('unload ' + $hiveName)) -and ($hiveRet -eq 'read') `
    -and $loadFailed -and ($calls2.Count -eq 1) -and ($calls2[0] -like 'load *') -and ($script:ThisPcUnloadFailed.Count -eq 0)
# Pinget's own match: "pinget list" from a stand-in; ids by uninstall key and installer code; local-only rows (ARP\...) are not ids
$plJson = Join-Path $rtp 'pinget-list.json'
$plData = [ordered]@{ Matches = @(
    [ordered]@{ Name = '7-Zip 24.08 (x64)'; Id = '7zip.7zip'; LocalId = 'ARP\Machine\X64\7-Zip'; SourceName = 'winget'; ProductCodes = @('7-zip') },
    [ordered]@{ Name = 'Some MSI'; Id = 'Some.Msi'; LocalId = 'ARP\Machine\X64\{11111111-2222-3333-4444-555555555555}'; SourceName = 'winget'; ProductCodes = @('{11111111-2222-3333-4444-555555555555}') },
    [ordered]@{ Name = 'Unknown'; Id = 'ARP\Machine\X64\Unknown'; LocalId = 'ARP\Machine\X64\Unknown'; SourceName = ''; ProductCodes = @('unknown') }) }
[IO.File]::WriteAllText($plJson, (ConvertTo-Json -InputObject $plData -Depth 5), $utf8)
$stubPinget = Join-Path $rtp 'pinget-stub.cmd'
Set-Content -Path $stubPinget -Encoding ASCII -Value @('@echo off', ('if /i "%1"=="list" type "' + $plJson + '"'))
$pmap = Get-ThisPcPingetMap $stubPinget (Join-Path $rtp 'pinget-root')
$pmapNone = Get-ThisPcPingetMap (Join-Path $rtp 'no-pinget.exe') (Join-Path $rtp 'pinget-root')
$pmapOk = ($pmap['7-zip'] -eq '7zip.7zip') -and ($pmap['{11111111-2222-3333-4444-555555555555}'] -eq 'Some.Msi') -and -not $pmap.ContainsKey('unknown') -and ($pmapNone.Count -eq 0)
# the list from a made-up read: catalogue name first (sure, ticked), then Pinget (likely, unticked, the catalogue's own id in sources),
# the same program once, runtimes and Store apps not moved, the rest to search online; the users and notes along
$fakeRead = [pscustomobject]@{
    Pc = 'OLD PC'; Windows = 'Windows 11 Pro 24H2'; ManagedBy = $null; Notes = @('Programs installed for one user only were not read for Ola: that needs administrator rights.')
    Programs = @(
        [pscustomobject]@{ Name = 'Google Chrome'; Version = '131.0'; Publisher = 'Google LLC'; Key = 'Google Chrome'; User = $null },
        [pscustomobject]@{ Name = 'Google Chrome'; Version = '131.0'; Publisher = 'Google LLC'; Key = 'Google Chrome'; User = 'Kari' },
        [pscustomobject]@{ Name = '7-Zip 24.08 (x64)'; Version = '24.08'; Publisher = 'Igor Pavlov'; Key = '7-Zip'; User = $null },
        [pscustomobject]@{ Name = 'Some MSI'; Version = '1.0'; Publisher = 'Some'; Key = '{11111111-2222-3333-4444-555555555555}'; User = 'Kari' },
        [pscustomobject]@{ Name = 'Some MSI (German)'; Version = '1.0'; Publisher = 'Some'; Key = '{11111111-2222-3333-4444-555555555555}'; User = $null },
        [pscustomobject]@{ Name = 'Microsoft Visual C++ 2015-2022 Redistributable (x64)'; Version = '14.40'; Publisher = 'Microsoft Corporation'; Key = '{vc}'; User = $null },
        [pscustomobject]@{ Name = 'Accounting program 2024'; Version = '2024.3'; Publisher = 'Example AS'; Key = 'acct'; User = $null })
    StoreApps = @([pscustomobject]@{ Name = 'SpotifyAB.SpotifyMusic'; Family = 'SpotifyAB.SpotifyMusic_zpdnekdrzrea0'; User = 'Kari' })
    Users = @([pscustomobject]@{ name = 'Kari'; full_name = 'Kari Nordmann'; account = 'OLDPC\Kari'; kind = 'microsoft'; email = 'kari@example.com'; admin = $true; last_signed_in = $true; main = $true; last_used = '2026-12-01T08:00:00'; profile = 'Kari' })
}
$rcat = [pscustomobject]@{}
Import-Catalog $rcat (Join-Path $root 'Deploy')
$rcat.software.system_tools = @($rcat.software.system_tools) + @([pscustomobject]@{ manager = 'choco'; id = 'some-msi'; name = 'Some installer'; sources = [pscustomobject]@{ winget = 'Some.Msi' } })
$rh = ConvertTo-ThisPcHandoff $fakeRead $rcat @{ '7-zip' = '7zip.7zip'; '{11111111-2222-3333-4444-555555555555}' = 'Some.Msi' } 'check.ps1' ([datetime]'2026-12-07T09:00:00')
$rpk = @($rh.packages)
$rChrome = @($rpk | Where-Object { $_.id -eq 'googlechrome' }); $r7 = @($rpk | Where-Object { $_.id -eq '7zip.7zip' })[0]; $rMsi = @($rpk | Where-Object { $_.id -eq 'Some.Msi' })
$listOk = ($rh.format -eq 1) -and ($rh.from_pc -eq 'OLD PC') -and ($rChrome.Count -eq 1) -and ($rChrome[0].manager -eq 'pinget') -and ($rChrome[0].match -eq 'sure') -and $rChrome[0].ticked -and ($null -eq $rChrome[0].user) `
    -and $r7 -and ($r7.manager -eq 'winget') -and ($r7.match -eq 'likely') -and -not $r7.ticked -and ($rMsi.Count -eq 1) -and ($rMsi[0].sources.choco -eq 'some-msi') `
    -and (@($rh.not_matched | ForEach-Object { $_.name }) -join ',') -eq 'Accounting program 2024' -and (@($rh.not_moved | Where-Object { $_.why -eq 'runtime' }).Count -eq 1) `
    -and (@($rh.not_moved | Where-Object { $_.name -eq 'SpotifyAB.SpotifyMusic' -and $_.why -eq 'other' -and $_.user -eq 'Kari' }).Count -eq 1) -and (@($rh.users).Count -eq 1) -and $rh.users[0].main -and ($rh.users[0].email -eq 'kari@example.com') `
    -and (@($rh.notes).Count -eq 1) -and (@($rh.used_on).Count -eq 0)
# saved: <root>\w11ppi\app-transfer\OLD_PC-2026-12-07\ (then -2), UTF-8 without BOM, the runner's .cmd beside it; W11PPI's own reader takes it,
# the catalogue box through its id, the users into the plan
$rStick = Join-Path $rtp 'stick'
New-Item -ItemType Directory -Force -Path (Join-Path $rStick 'w11ppi') | Out-Null
Set-Content -Path (Join-Path $rStick 'w11ppi\stick.id') -Value 'read test stick' -Encoding ASCII
$rp1 = Save-ThisPcHandoff $rStick $rh ([datetime]'2026-12-07T09:00:00')
$rp2 = Save-ThisPcHandoff $rStick $rh ([datetime]'2026-12-07T09:00:00')
$rRead = Read-AppTransferHandoff $rp1
$rPlan = Get-AppTransferPlan $rRead $rcat
$saveOk = ($rp1 -eq (Join-Path $rStick 'w11ppi\app-transfer\OLD_PC-2026-12-07\OLD_PC-2026-12-07.json')) -and ($rp2 -eq (Join-Path $rStick 'w11ppi\app-transfer\OLD_PC-2026-12-07-2\OLD_PC-2026-12-07.json')) `
    -and ([IO.File]::ReadAllBytes($rp1)[0] -ne 0xEF) -and ([IO.File]::ReadAllText((Join-Path (Split-Path $rp1) 'Install these programs.cmd')) -eq (Get-RunnerCmdText)) `
    -and $rRead.Ok -and $rRead.Unused -and (@($rPlan.Catalog | Where-Object { $_.Key -eq 'googlechrome' -and $_.Ticked }).Count -eq 1) -and (@($rPlan.Catalog | Where-Object { $_.Key -eq 'some-msi' -and -not $_.Ticked }).Count -eq 1) `
    -and (@($rPlan.Users).Count -eq 1) -and ($rPlan.Users[0].name -eq 'Kari') -and (@(Find-AppTransferHandoffs @($rStick)).Count -eq 2)
# "Read this PC.cmd": written beside the copied runner, ASCII, CRLF, the quote not escaped by a backslash
$rcmd = Join-Path $tmpRoot 'stick-runner\w11ppi\Read this PC.cmd'
$rcmdText = Get-ReadThisPcCmdText
$rcmdOk = (Test-Path -LiteralPath $rcmd) -and ([IO.File]::ReadAllText($rcmd) -eq $rcmdText) -and ($rcmdText -notmatch '[^\x00-\x7F]') -and ($rcmdText -match "`r`n") `
    -and $rcmdText.Contains('%~dp0runner\Read-ThisPc.ps1') -and $rcmdText.Contains('-Out "%~d0\."') -and (Test-Path (Join-Path $rdir 'ThisPc-Lib.ps1')) -and (Test-Path (Join-Path $rdir 'Packs\20-user_programs.json'))
# the real thing on THIS running Windows, from the copied runner, without administrator rights and without Pinget: a list on the stick
Set-Content -Path (Join-Path $tmpRoot 'stick-runner\w11ppi\stick.id') -Value 'runner test stick' -Encoding ASCII
$liveOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $rdir 'Read-ThisPc.ps1') -Out (Join-Path $tmpRoot 'stick-runner') -NoElevate -NoPinget -NoData 2>&1 | Out-String
$liveCode = $LASTEXITCODE
$liveFound = @(Find-AppTransferHandoffs @((Join-Path $tmpRoot 'stick-runner')))
$liveData = $(if ($liveFound.Count -eq 1) { $liveFound[0].Data } else { $null })
$liveOk = ($liveCode -eq 0) -and ($liveOut -match 'Saved to ') -and $liveData -and ($liveData.from_pc -eq $env:COMPUTERNAME) -and ($liveData.windows -match '^Windows') `
    -and ((@($liveData.packages).Count + @($liveData.not_matched).Count + @($liveData.not_moved).Count) -gt 0) -and (@($liveData.users | Where-Object { $_.main }).Count -le 1) `
    -and (Test-Path (Join-Path $liveFound[0].Folder 'Install these programs.cmd')) -and (@(Get-AppTransferPlan $liveFound[0] $rcat).Count -eq 1) `
    -and -not @($liveData.users | Where-Object { $_.picture -and -not (Test-Path -LiteralPath (Join-Path $liveFound[0].Folder $_.picture) -PathType Leaf) }).Count
# reading this PC in the check's own process: never loads a hive, never throws, the main user is one of its users
$selfRead = Read-ThisPc -NoHiveLoad
$selfOk = ($selfRead.Programs.Count -gt 0) -and ($selfRead.Windows) -and (@($selfRead.Users | Where-Object { $_.main }).Count -le 1) -and -not @([Microsoft.Win32.Registry]::LocalMachine.GetSubKeyNames() | Where-Object { $_ -like 'W11PPI_READ_*' }).Count
if (-not ($supOk -and $mainOk -and $whyOk -and $ftOk -and $hiveOk -and $pmapOk -and $listOk -and $saveOk -and $rcmdOk -and $liveOk -and $selfOk)) {
    $fail++
    Write-Host "read this pc: names=$supOk main-user=$mainOk not-moved=$whyOk filetime=$ftOk hive-unload=$hiveOk pinget=$pmapOk list=$listOk save=$saveOk cmd=$rcmdOk live=$liveOk in-process=$selfOk"
    if (-not $hiveOk) { Write-Host ("  reg calls: [{0}] then [{1}]" -f ($calls1 -join ' | '), ($calls2 -join ' | ')) }
    if (-not $liveOk) { ($liveOut -split "`r?`n") | Select-Object -Last 8 | ForEach-Object { Write-Host "  $_" } }
} else { Write-Host ('ok readpc   Read this PC: main user (support accounts skipped), not moved, hive always unloaded, Pinget match, the list W11PPI reads, "Read this PC.cmd"; this PC: {0} programs, {1} users' -f $selfRead.Programs.Count, $selfRead.Users.Count) }
# W11PPI 1 reads this PC while it builds the stick: Build-Usb.ps1 -ReadThisPc runs the stick's own copy of the reader and its
# result is in the build's log; -NoRunner (New-UsbStick's folders) cannot read. W11PPI_READPC_TEST: no administrator prompt, no Pinget.
$w1Dir = Join-Path $tmpRoot 'w1-read'
$env:W11PPI_READPC_TEST = '1'
try {
    $w1Out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out $w1Dir -SkipPinget -SkipSetupDrivers -DeploySource $d10 -DriversDir $drv10 -ReadThisPc 2>&1 | Out-String
    $w1Code = $LASTEXITCODE
    $w1Bad = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Build-Usb.ps1') -Out (Join-Path $tmpRoot 'w1-bad') -SkipPinget -SkipSetupDrivers -DeploySource $d10 -DriversDir $drv10 -ReadThisPc -NoRunner 2>&1 | Out-String
    $w1BadCode = $LASTEXITCODE
} finally { Remove-Item Env:\W11PPI_READPC_TEST -ErrorAction SilentlyContinue }
$w1Found = @(Find-AppTransferHandoffs @($w1Dir))
$w1Ok = ($w1Code -eq 0) -and ($w1Out -match 'Reading this PC') -and ($w1Out -match 'Saved to ') -and (Test-Path -LiteralPath (Join-Path $w1Dir 'w11ppi\Read this PC.cmd')) `
    -and (Test-Path (Join-Path $w1Dir 'w11ppi\runner\Read-ThisPc.ps1')) -and ($w1Found.Count -eq 1) -and ($w1Found[0].Data.from_pc -eq $env:COMPUTERNAME) `
    -and ((Get-Content (Join-Path $w1Dir 'w11ppi-manifest.txt') -Raw) -match 'App Transfer: \\w11ppi\\runner') -and ($w1BadCode -ne 0) -and ($w1Bad -match 'ReadThisPc needs the runner') -and -not (Test-Path (Join-Path $tmpRoot 'w1-bad\w11ppi'))
# -Wait: the administrator copy writes what it says to a -Log file (a transcript) and the waiting copy prints its body
$w1Log = Join-Path $tmpRoot 'w1-read.log'
$null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Read-ThisPc.ps1') -Probe -NoElevate -NoPinget -Log $w1Log 2>&1
$w1Body = @(Get-ThisPcTranscriptBody $w1Log)
$w1LogOk = ($w1Body.Count -gt 0) -and (($w1Body -join "`n") -match 'Reading this PC') -and -not @($w1Body | Where-Object { $_ -match '^\*{10,}$' -or $_ -match 'transcript (start|end)' }).Count
if (-not ($w1Ok -and $w1LogOk)) {
    $fail++
    Write-Host "read this pc from W11PPI 1: build=$w1Ok (exit $w1Code, found $($w1Found.Count), -NoRunner refused: exit $w1BadCode) log=$w1LogOk"
    ($w1Out -split "`r?`n") | Select-Object -Last 8 | ForEach-Object { Write-Host "  $_" }
} else { Write-Host 'ok readpc   W11PPI 1: Build-Usb -ReadThisPc puts the runner, "Read this PC.cmd" and this PC''s list on the stick; -NoRunner cannot read; the administrator copy''s log is shown' }

# ----- USER DATA: the users' files, slice 1 (Deploy\DataTransfer-Lib.ps1, Move-In.ps1, Engine\UserData.ps1; spec section 9 of
# docs\app-transfer-handoff.md). Fake profiles, disks and waiting folders in the check's own temp folder: nothing reads or writes
# this PC's own profiles, drives, ProgramData or scheduled tasks. Robocopy is the real one; Dossier is a stand-in.
. (Join-Path $root 'Deploy\DataTransfer-Lib.ps1')
$ud = Join-Path $tmpRoot 'user-data'
$udPut = { param([string]$p, [string]$t) New-Item -ItemType Directory -Force -Path (Split-Path $p) | Out-Null; [IO.File]::WriteAllText($p, $t) }
$udKari = Join-Path $ud 'old\Users\kari'
& $udPut (Join-Path $udKari 'Desktop\note.txt') 'old note'
& $udPut (Join-Path $udKari 'Desktop\desktop.ini') 'x'
& $udPut (Join-Path $udKari 'Documents\report.docx') 'report'
& $udPut (Join-Path $udKari 'OneDrive\Pictures\cloud.jpg') 'jpg'
& $udPut (Join-Path $udKari 'Saved Games\game.sav') 'save'
& $udPut (Join-Path $udKari 'AppData\Local\Microsoft\Outlook\archive.pst') 'archive'
& $udPut (Join-Path $udKari 'AppData\Local\Microsoft\Outlook\kari.ost') 'never moved'
& $udPut (Join-Path $udKari 'AppData\Roaming\Microsoft\Signatures\Kari.htm') '<p>Kari</p>'
& $udPut (Join-Path $udKari 'AppData\Roaming\SomeApp\settings.ini') 'a=1'
& $udPut (Join-Path $udKari 'AppData\Roaming\SomeApp\Cache\big.bin') 'cache, left out'
& $udPut (Join-Path $udKari 'AppData\Roaming\Mozilla\Firefox\profiles.ini') 'browsers are slice 2'
$udDisk = Join-Path $ud 'old\disk-d'
& $udPut (Join-Path $udDisk 'Photos 2019\a.jpg') 'photo'
& $udPut (Join-Path $udDisk 'Program Files\x.dll') 'not data'
$udPublic = Join-Path $ud 'old\Users\Public'
& $udPut (Join-Path $udPublic 'Documents\shared.txt') 'shared'
$udReg = @{ kari = [pscustomobject]@{ Shell = @{ 'My Pictures' = '%USERPROFILE%\OneDrive\Pictures'; 'Personal' = '%USERPROFILE%\Documents' }
                                      OneDrive = @([pscustomobject]@{ account = 'kari@example.com'; folder = (Join-Path $udKari 'OneDrive'); kind = 'personal' }); Mail = @('kari@example.com (Outlook)') } }
$udRead = [pscustomobject]@{ Pc = 'OLD PC'; Users = @([pscustomobject]@{ name = 'kari'; profile = 'kari'; main = $true }) }
$udData = Read-DtData $udRead @([pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1001'; Folder = $udKari; Profile = 'kari' }) -Registry $udReg -Roots @($udDisk) -Public $udPublic
$udItems = @($udData.Users[0].items)
$udI = { param($k) @($udItems + @($udData.PcItems) | Where-Object { $_.key -like $k })[0] }
# the finder: own folders ticked, one in OneDrive and OneDrive itself shown and not copied, the known places
# ticked (.pst only, never .ost), each program's AppData folder unticked with its caches left out, Microsoft's and the browsers' not
# listed; the disk's own folder and Public's unticked, Windows' and programs' folders never
$udFindOk = (& $udI 'desktop').ticked -and ((& $udI 'desktop').files -eq 1) -and ((& $udI 'desktop').bytes -eq 8) -and (& $udI 'documents').ticked -and (& $udI 'saved_games').ticked `
    -and ((& $udI 'pictures').kind -eq 'onedrive') -and -not (& $udI 'pictures').can_tick -and ((& $udI 'onedrive').kind -eq 'onedrive') `
    -and (& $udI 'outlook').ticked -and ((& $udI 'outlook').files -eq 1) -and ((@((& $udI 'outlook').only)) -join ',') -eq '*.pst' -and (& $udI 'signatures').ticked `
    -and -not (& $udI 'appdata-SomeApp').ticked -and ((& $udI 'appdata-SomeApp').files -eq 1) -and ((& $udI 'appdata-SomeApp').bytes -eq 3) -and -not (& $udI 'appdata-Mozilla') -and -not (& $udI 'appdata-Microsoft') `
    -and ((& $udI 'found-*-Photos_2019').target -like '{Drive:?}\Photos 2019') -and -not (& $udI 'found-*-Photos_2019').ticked -and -not (& $udI 'found-*-Program_Files') `
    -and ((& $udI 'public-documents').target -eq '{Public}\Documents') -and ($udData.Users[0].mail -contains 'kari@example.com (Outlook)') `
    -and ((Resolve-DtShellPath '%USERPROFILE%\Docs' 'C:\Users\ola' 'Documents') -eq 'C:\Users\ola\Docs') -and ((Resolve-DtShellPath '' 'C:\Users\ola' 'Documents') -eq 'C:\Users\ola\Documents')
# the size view's sums: ticked and tickable items only, the free space of the drive the copy goes to
(& $udI 'appdata-SomeApp').ticked = $true; (& $udI 'found-*-Photos_2019').ticked = $true
$udTot = Get-DtTotals $udData $ud
$udWant = [int64]0; foreach ($i in @(Get-DtAllItems $udData | Where-Object { $_.ticked -and $_.can_tick })) { $udWant += $i.bytes }
$udTotOk = ($udTot.Bytes -eq $udWant) -and ($udTot.Count -eq @(Get-DtAllItems $udData | Where-Object { $_.ticked -and $_.can_tick }).Count) -and ($udTot.Free -gt 0) -and $udTot.Fits `
    -and ((Format-DtSize 1536) -eq ('{0:0} KB' -f 1.5)) -and ((Format-DtSize 10) -eq '10 bytes')
# the copy into a hand-off folder (robocopy, then the count-and-size check; no Dossier), the .data.json beside the program list, and
# "Move in from <PC>.cmd" in place of "Install these programs.cmd"
$udStick = Join-Path $ud 'stick'
New-Item -ItemType Directory -Force -Path (Join-Path $udStick 'w11ppi') | Out-Null
Set-Content -Path (Join-Path $udStick 'w11ppi\stick.id') -Value 'user data test stick' -Encoding ASCII
$udList = Save-ThisPcHandoff $udStick $rh ([datetime]'2026-12-08T09:00:00')
$udHand = Split-Path $udList
$env:W11PPI_DOSSIER = 'none'
$udDl = Invoke-DtCopyToHandoff $udData $udHand ([IO.Path]::GetFileNameWithoutExtension($udList)) -WorkDir (Join-Path $ud 'copy-work')
Remove-Item Env:\W11PPI_DOSSIER
$udCmd = Write-ThisPcMoveInCmd $udHand 'OLD PC'
$udJ = [IO.File]::ReadAllText($udDl, [Text.Encoding]::UTF8) | ConvertFrom-Json
$udDK = Join-Path $udHand 'data\kari'
$udCopyOk = ($udDl -eq ($udList -replace '\.json$', '.data.json')) -and ($udJ.data_format -eq 1) -and ($udJ.check -eq 'count-and-size') -and ($udJ.programs -eq (Split-Path $udList -Leaf)) `
    -and (Test-Path (Join-Path $udDK 'desktop\note.txt')) -and -not (Test-Path (Join-Path $udDK 'desktop\desktop.ini')) -and (Test-Path (Join-Path $udDK 'outlook\archive.pst')) -and -not (Test-Path (Join-Path $udDK 'outlook\kari.ost')) `
    -and (Test-Path (Join-Path $udDK 'appdata-SomeApp\settings.ini')) -and -not (Test-Path (Join-Path $udDK 'appdata-SomeApp\Cache')) -and -not (Test-Path (Join-Path $udDK 'pictures')) `
    -and @(Get-ChildItem (Join-Path $udHand 'data\@pc') -Directory | Where-Object { $_.Name -like 'found-*-Photos_2019' }).Count -and (Test-Path (Join-Path $udHand 'data\robocopy.log')) `
    -and (@(Get-DtCopyProblems $udJ).Count -eq 0) -and -not @($udJ.users[0].items | Where-Object { $_.ticked -and -not $_.copied.ok }).Count -and ($udJ.users[0].folder -eq 'data\kari') `
    -and (Test-Path -LiteralPath (Join-Path $udHand 'Move in from OLD_PC.cmd')) -and -not (Test-Path (Join-Path $udHand 'Install these programs.cmd')) `
    -and ([IO.File]::ReadAllText($udCmd) -eq (Get-RunnerCmdText 'OLD_PC')) -and ((Get-RunnerCmdText 'OLD_PC') -match 'moves in the programs and files from OLD_PC') -and ((Get-RunnerCmdText) -eq (Get-RunnerCmdText '')) `
    -and -not (Test-AppTransferListName 'X-2026-12-08.data.json') -and (Test-AppTransferListName 'X-2026-12-08.json') -and (@(Find-AppTransferHandoffs @($udStick)).Count -eq 1) `
    -and ((Get-AppTransferDataList $udHand).Data.from_pc -eq 'OLD PC')
# a newer data_format is refused, and a program list is not a data list
$udNewer = Join-Path $ud 'newer'
New-Item -ItemType Directory -Force -Path $udNewer | Out-Null
[IO.File]::WriteAllText((Join-Path $udNewer 'X-2026-12-08.data.json'), '{"data_format":2}')
$udFmtOk = ((Get-AppTransferDataList $udNewer).Problem -match 'newer W11PPI \(data_format 2\)') -and -not (Get-AppTransferDataList $udNewer).Data
# Dossier's check (a stand-in dossier.exe that writes the JSON it is given to --output): every file alike; a file the item leaves out
# on purpose (its cache) is not a difference; a different file is; and where dossier.exe is looked for
$udDos = Join-Path $ud 'dossier'
New-Item -ItemType Directory -Force -Path $udDos | Out-Null
$udDosExe = Join-Path $udDos 'dossier-stub.cmd'
Set-Content -Path $udDosExe -Encoding ASCII -Value @('@echo off', 'type "%W11PPI_STUB_DOSSIER_JSON%" > "%~8"', 'exit /b %W11PPI_STUB_DOSSIER_EXIT%')
$udDosRun = { param([string]$json, [int]$code, $item)
    [IO.File]::WriteAllText((Join-Path $udDos 'answer.json'), $json); $env:W11PPI_STUB_DOSSIER_JSON = (Join-Path $udDos 'answer.json'); $env:W11PPI_STUB_DOSSIER_EXIT = [string]$code
    Invoke-DtDossierCheck $udDosExe (Join-Path $udKari 'AppData\Roaming\SomeApp') (Join-Path $udDK 'appdata-SomeApp') $item $udDos }
$udApp = & $udI 'appdata-SomeApp'
$udD1 = & $udDosRun '{"results":[{"path":"settings.ini","status":"same"}],"differences":0,"errors":[]}' 0 $udApp
$udD2 = & $udDosRun '{"results":[{"path":"Cache\\big.bin","status":"only-left"}],"differences":1,"errors":[]}' 0 $udApp
$udD3 = & $udDosRun '{"results":[{"path":"settings.ini","status":"different"}],"differences":1,"errors":[]}' 0 $udApp
$udD4 = & $udDosRun '{"results":[],"differences":0,"errors":["cannot read x"]}' 1 $udApp
$udItemD = [pscustomobject]@{ only = @(); skip_dirs = @() }
$env:W11PPI_STUB_DOSSIER_JSON = (Join-Path $udDos 'answer.json'); [IO.File]::WriteAllText($env:W11PPI_STUB_DOSSIER_JSON, '{"results":[],"differences":0,"errors":[]}'); $env:W11PPI_STUB_DOSSIER_EXIT = '0'
$udCD = Copy-DtItem $udItemD (Join-Path $udKari 'Desktop') (Join-Path $ud 'dossier-copy') '' $udDosExe
Remove-Item Env:\W11PPI_STUB_DOSSIER_JSON, Env:\W11PPI_STUB_DOSSIER_EXIT
$udIan = Join-Path $ud 'ianitor-stick'
New-Item -ItemType Directory -Force -Path (Join-Path $udIan 'ianitorpe\Dossier') | Out-Null
Set-Content -Path (Join-Path $udIan 'ianitorpe\stick.id') -Value 'ianitor' -Encoding ASCII
Set-Content -Path (Join-Path $udIan 'ianitorpe\Dossier\dossier.exe') -Value 'stand-in' -Encoding ASCII
$env:W11PPI_DOSSIER = $udDosExe; $udF1 = Find-DtDossier @($udIan)
$env:W11PPI_DOSSIER = 'none'; $udF2 = Find-DtDossier @($udIan)
Remove-Item Env:\W11PPI_DOSSIER
$udF3 = Find-DtDossier @($udIan)
$udDosOk = $udD1.Ok -and $udD2.Ok -and -not $udD3.Ok -and ($udD3.Differences -eq 1) -and ($udD3.Detail -match 'different settings\.ini') -and -not $udD4.Ok -and ($udD4.Detail -match 'cannot read x') `
    -and ($udCD.check -eq 'dossier') -and $udCD.ok -and ($udCD.files -eq 1) -and ($udF1 -eq $udDosExe) -and ($null -eq $udF2) -and (($udF3 -eq (Join-Path $udIan 'ianitorpe\Dossier\dossier.exe')) -or ($udF3 -like 'X:\*'))
# the count-and-size check catches a copy that lost a file; robocopy's own failure (exit 8 or more) fails the item
$udShort = Join-Path $ud 'short-copy'
Copy-Item -LiteralPath (Join-Path $udKari 'Documents') -Destination $udShort -Recurse
& $udPut (Join-Path $udKari 'Documents\later.txt') 'added after the copy'
$udCnt = Test-DtCopyCounts (Join-Path $udKari 'Documents') $udShort $udItemD
Remove-Item -LiteralPath (Join-Path $udKari 'Documents\later.txt')
$udRcStub = Join-Path $ud 'robocopy-stub.cmd'
Set-Content -Path $udRcStub -Encoding ASCII -Value @('@echo off', 'exit /b 16')
$env:W11PPI_ROBOCOPY = $udRcStub
$udRc = Copy-DtItem ([pscustomobject]@{ only = @(); skip_dirs = @() }) (Join-Path $udKari 'Desktop') (Join-Path $ud 'rc-fail') '' ''
Remove-Item Env:\W11PPI_ROBOCOPY
$udArgs = Get-DtRobocopyArgs 'C:\a' 'D:\b' ([pscustomobject]@{ only = @('*.pst'); skip_dirs = @('Cache') }) 'D:\log.txt' $true
$udChkOk = -not $udCnt.Ok -and ($udCnt.Detail -match 'differ') -and -not $udRc.ok -and ($udRc.detail -match 'robocopy exit 16') `
    -and (($udArgs -join ' ') -match '^C:\\a D:\\b \*\.pst /S /COPY:DAT /DCOPY:DAT /ZB .*/XJ .*/UNILOG\+:D:\\log\.txt /XF desktop\.ini thumbs\.db ~\$\* \*\.ost /XD Cache$')
# the waiting folder: only that user, SYSTEM and Administrators, inheritance cut; move-in.json says what goes where
$udWait = Join-Path $ud 'waiting'
$env:W11PPI_DT_WAITING = $udWait
$udMe = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$udW = Copy-DtToWaiting $udJ $udHand 'kari' $env:USERNAME $udMe -Handoff $rh
Remove-Item Env:\W11PPI_DT_WAITING
$udAcl = Get-Acl -LiteralPath $udW.Folder
$udSids = @($udAcl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]) | ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique)
$udPlan = [IO.File]::ReadAllText((Join-Path $udW.Folder 'move-in.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
$udWaitOk = $udW.Ok -and ($udW.Folder -eq (Join-Path $udWait $udMe)) -and $udAcl.AreAccessRulesProtected `
    -and (($udSids -join ',') -eq ((@('S-1-5-18', 'S-1-5-32-544', $udMe) | Sort-Object -Unique) -join ',')) -and -not @($udAcl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]) | Where-Object { $_.FileSystemRights -ne 'FullControl' }).Count `
    -and (Test-Path (Join-Path $udW.Folder 'desktop\note.txt')) -and ($udPlan.from_pc -eq 'OLD PC') -and ($udPlan.from_user -eq 'kari') -and (@($udPlan.items | Where-Object { $_.key -eq 'desktop' -and $_.target -eq '{Desktop}' }).Count -eq 1) `
    -and ($udPlan.mail_accounts -contains 'kari@example.com (Outlook)') -and (@($udPlan.left_out | Where-Object { $_.kind -eq 'onedrive' }).Count -ge 1)
# the first sign-in (Move-In.ps1, as the task starts it but without opening the page): into a new profile that has a note.txt of its
# own already (kept; the old one becomes "note (from OLD PC).txt"), Documents moved whole, the checklist on the desktop, the waiting
# folder gone. A user with nothing waiting: it ends at once.
$udNew = Join-Path $ud 'new\Users\me'
& $udPut (Join-Path $udNew 'Desktop\note.txt') 'new note'
$udMiOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Move-In.ps1') -WaitingRoot $udWait -ProfileFolder $udNew -LogDir (Join-Path $ud 'move-in-log') -NoOpen 2>&1 | Out-String
$udMiCode = $LASTEXITCODE
$udChk = Join-Path $udNew ('Desktop\' + (Get-DtChecklistName 'OLD PC'))
$udHtml = $(if (Test-Path -LiteralPath $udChk) { [IO.File]::ReadAllText($udChk) } else { '' })
$udNone = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Deploy\Move-In.ps1') -WaitingRoot (Join-Path $ud 'nothing-waits') -ProfileFolder $udNew -NoOpen 2>&1 | Out-String
$udNoneCode = $LASTEXITCODE
$udMoveOk = ($udMiCode -eq 0) -and ([IO.File]::ReadAllText((Join-Path $udNew 'Desktop\note.txt')) -eq 'new note') -and ([IO.File]::ReadAllText((Join-Path $udNew 'Desktop\note (from OLD PC).txt')) -eq 'old note') `
    -and (Test-Path (Join-Path $udNew 'Documents\report.docx')) -and (Test-Path (Join-Path $udNew 'Documents\Outlook Files\archive.pst')) -and (Test-Path (Join-Path $udNew 'AppData\Roaming\Microsoft\Signatures\Kari.htm')) `
    -and -not (Test-Path -LiteralPath $udW.Folder) -and (Test-Path (Join-Path $ud 'move-in-log\move-in.log')) -and ($udMiOut -match 'renamed|from OLD PC') `
    -and ($udNoneCode -eq 0) -and -not $udNone.Trim() -and ((Get-DtClashName (Join-Path $udNew 'Desktop') 'note.txt' 'OLD PC') -eq 'note (from OLD PC 2).txt')
$udHtmlOk = ($udHtml -match 'Change nothing on OLD PC until you have checked') -and ($udHtml -match 'Sign in to OneDrive as <b>kari@example\.com</b>') -and ($udHtml -match 'Set up the mail account <b>kari@example\.com \(Outlook\)</b>') `
    -and ($udHtml -match 'All checked') -and ($udHtml -match 'id="wipe"') -and ($udHtml -match ('w11ppi-checklist-OLD_PC-' + [regex]::Escape((Get-ThisPcFolderNameSafe $env:USERNAME)))) -and ($udHtml -match 'Desktop') `
    -and ($udHtml -notmatch '[^\x00-\x7F]') -and ((Get-DtChecklistName 'OLD PC') -eq 'From OLD_PC - what to do now.html')
# the runner, "Move in from <PC>": its self-test from the copied runner, with this PC's users and the signed-in one set
$env:W11PPI_RUNNER_USERS = 'kari;someone'; $env:W11PPI_RUNNER_SIGNEDIN = 'someone'
$udROut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $rdir 'Install-Programs.ps1') -SelfTest -Handoff $udHand -WorkDir (Join-Path $ud 'runner-work') 2>&1 | Out-String
Remove-Item Env:\W11PPI_RUNNER_USERS, Env:\W11PPI_RUNNER_SIGNEDIN
# the dropdowns' start (in a process of its own: the runner's functions stay out of this one): the old main user without an
# account of the same name goes to the signed-in user; with no such user, to nobody
$udMapCmd = '$ErrorActionPreference = ''Stop''; . ''{0}''; $j = [IO.File]::ReadAllText(''{1}'') | ConvertFrom-Json; ''MAP='' + (Get-RunnerDataMap $j @(''someone'', ''other'') ''someone'')[0].To + ''|'' + (Get-RunnerDataMap $j @(''other'') ''nobody'')[0].To' -f (Join-Path $root 'Deploy\Install-Programs.ps1'), $udDl
$udMapOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command $udMapCmd 2>&1 | Out-String
$udRunOk = ($udROut -match 'RUNNER OK') -and ($udROut -match 'RUNNER files\s+kari -> kari: .*at their next sign-in') -and ($udROut -match 'RUNNER files\s+this PC: .*Photos 2019 -> \{Drive:.\}\\Photos 2019') `
    -and (Test-Path (Join-Path $rdir 'DataTransfer-Lib.ps1')) -and (Test-Path (Join-Path $rdir 'Move-In.ps1')) -and ($udMapOut -match 'MAP=someone\|\s*$') -and (Test-Path -LiteralPath (Join-Path $udDK 'desktop\note.txt'))
# the engine stage user_data, as a dry run: what it would copy for whom, from this config.user_data (the wizard writes it)
$udLog = New-Object System.Collections.ArrayList
& {
    function Write-Log { param([string]$m, [string]$l = 'INFO') [void]$udLog.Add("[$l] $m") }
    $Config = [pscustomobject]@{ user_data = [pscustomobject]@{ list = $udDl; folder = (Split-Path $udHand -Leaf); file = (Split-Path $udDl -Leaf); handoff = $udList; from_pc = 'OLD PC'; map = @([pscustomobject]@{ from = 'kari'; to = 'kari' }) } }
    $DryRun = $true; $WorkDir = Join-Path $ud 'engine-work'
    . (Join-Path $root 'Deploy\Engine\UserData.ps1')
    Install-UserData
}
$udEngOk = (($udLog -join "`n") -match "DRYRUN would copy kari's files from OLD PC to the waiting folder .*W11PPI\\Moving \(only kari and administrators") -and (($udLog -join "`n") -match 'DRYRUN would put the ticked folders of OLD PC itself') `
    -and -not (($udLog -join "`n") -match 'not on a plugged-in stick') -and ((Get-DeployStageNames) -join ',') -match 'software,user_data,hardening_late'
# the size view renders (in a window of its own process, never shown)
$udSnap = Join-Path $ud 'snap'
$udSnapPs = Join-Path $ud 'snap.ps1'
Set-Content -Path $udSnapPs -Encoding ASCII -Value @(
    '# the names differ from Read-ThisPc.ps1''s own parameters: dot-sourcing it sets those',
    'param($SnapRoot, $SnapKari, $SnapDisk, $SnapPublic, $SnapOut)',
    '. (Join-Path $SnapRoot ''Deploy\Read-ThisPc.ps1'')',
    'foreach ($f in ''Ui'', ''Theme'') { . (Join-Path $SnapRoot (''Deploy\Wizard\'' + $f + ''.ps1'')) }',
    '$reg = @{ kari = [pscustomobject]@{ Shell = @{}; OneDrive = @(); Mail = @() } }',
    '$d = Read-DtData ([pscustomobject]@{ Pc = ''OLD PC''; Users = @([pscustomobject]@{ name = ''kari''; profile = ''kari''; main = $true }) }) @([pscustomobject]@{ Sid = ''S-1-5-21-0''; Folder = $SnapKari; Profile = ''kari'' }) -Registry $reg -Roots @($SnapDisk) -Public $SnapPublic',
    '[void](Show-DataWindow $d $SnapOut $SnapOut)')
$udSnapOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File $udSnapPs -SnapRoot $root -SnapKari $udKari -SnapDisk $udDisk -SnapPublic $udPublic -SnapOut $udSnap 2>&1 | Out-String
# and the runner's "Move in from <PC>" window, from the copied runner; both with an icon on every button and heading
$env:W11PPI_RUNNER_USERS = 'kari;someone'; $env:W11PPI_RUNNER_SIGNEDIN = 'someone'
$udSnapOut += & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $rdir 'Install-Programs.ps1') -Handoff $udHand -WorkDir (Join-Path $ud 'runner-snap-work') -SnapshotDir $udSnap -Theme light 2>&1 | Out-String
Remove-Item Env:\W11PPI_RUNNER_USERS, Env:\W11PPI_RUNNER_SIGNEDIN
$udSnapOk = (Test-Path (Join-Path $udSnap '1-read-files.png')) -and ((Get-Item (Join-Path $udSnap '1-read-files.png')).Length -gt 5000) `
    -and (Test-Path (Join-Path $udSnap '1-runner.png')) -and ((Get-Item (Join-Path $udSnap '1-runner.png')).Length -gt 5000) -and ($udSnapOut -notmatch 'NOICON:')
if (-not ($udFindOk -and $udTotOk -and $udCopyOk -and $udFmtOk -and $udDosOk -and $udChkOk -and $udWaitOk -and $udMoveOk -and $udHtmlOk -and $udRunOk -and $udEngOk -and $udSnapOk)) {
    $fail++
    Write-Host "user data: finder=$udFindOk totals=$udTotOk copy=$udCopyOk data_format=$udFmtOk dossier=$udDosOk checks=$udChkOk waiting=$udWaitOk move-in=$udMoveOk checklist=$udHtmlOk runner=$udRunOk engine=$udEngOk window=$udSnapOk"
    if (-not $udFindOk) { $udItems + @($udData.PcItems) | ForEach-Object { Write-Host ("  item {0} {1} ticked={2} files={3} bytes={4}" -f $_.key, $_.kind, $_.ticked, $_.files, $_.bytes) } }
    if (-not $udMoveOk) { ($udMiOut -split "`r?`n") | Select-Object -Last 8 | ForEach-Object { Write-Host "  $_" } }
    if (-not $udRunOk) { ($udROut -split "`r?`n") | Where-Object { $_ -match 'RUNNER|ERROR' } | Select-Object -Last 8 | ForEach-Object { Write-Host "  $_" } }
    if (-not $udEngOk) { $udLog | ForEach-Object { Write-Host "  $_" } }
    if (-not $udSnapOk) { ($udSnapOut -split "`r?`n") | Where-Object { $_ -match 'NOICON|rror|saved' } | Select-Object -Last 8 | ForEach-Object { Write-Host "  $_" } }
    if (-not $udRunOk) { Write-Host "  map: $udMapOut" }
} else { Write-Host 'ok userdata USER DATA: the finder (own folders, OneDrive not copied, known places, AppData unticked without caches, found folders), sizes and totals; robocopy and the count-and-size check into data\<user>\, the .data.json and "Move in from <PC>.cmd"; Dossier''s check (stand-in) and where it is looked for; the waiting folder''s access list; the first sign-in with a name clash and the checklist; the runner''s file lines; the engine stage; the size view renders' }
# ===== end APP TRANSFER

# the dangerous cases (files lost, a stage skipped, a lock-out, planted files): a script of its own, so that it can also run against older code
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'safety.ps1') | ForEach-Object { Write-Host $_ }
$fail += $LASTEXITCODE

Remove-Item Env:\W11PPI_HANDOFF_ROOTS -ErrorAction SilentlyContinue
Remove-Item $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
if ($fail) { Write-Host "$fail problem(s)"; exit 1 } else { Write-Host 'ALL OK'; exit 0 }
