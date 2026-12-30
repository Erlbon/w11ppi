<#
  Save-Installers.ps1 - save the installers of the programs to Deploy\Installers, so a deploy can install them from the stick
  without downloading. Run it on a PC with internet before you build the stick (Tools\Build-Usb.ps1 copies the Deploy folder).

  It uses "winget download" (Chocolatey's own download command is a paid feature), so only programs with a winget id in their pack
  can be saved; the rest stay on their online method and are listed at the end. Programs that are only a zip or a portable exe have
  no installer to run and are left alone too.

  Default: every open-source program of the catalog (the "license" field of the packs). Choose differently with
    -Chosen <config.chosen.json>   the programs ticked in a wizard-made config (any licence)
    -Id a,b                        just these (pack ids)
    -All                           every program of the catalog, closed ones too
  A program's depends_on come along. Each saved program gets Installers\<id>\<installer> and an entry in Installers\manifest.json:
  version, SHA256, size, licence and the silent switches. The wizard then starts such a program on the "local" method, and the
  engine installs it from the file after checking the SHA256 again (settings.prefer_saved_installers: false turns that off).

  Running it again updates: a program whose version in winget is newer is downloaded and checked, then replaces the old file;
  a program that is current is left alone; a missing or changed file is fetched again.
    -Plan        show what would happen, download nothing, change nothing
    -NoUpdate    leave programs that are already saved as they are (new ones are still saved)
    -Force       download again whatever is already there

  Keep this file ASCII only: Windows PowerShell 5.1 reads BOM-less files as ANSI.
#>
[CmdletBinding()]
param(
    [string]$DeployDir = '',
    [string]$Chosen = '',
    [string[]]$Id = @(),
    [switch]$All,
    [switch]$Plan,
    [switch]$NoUpdate,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
if (-not $DeployDir) { $DeployDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'Deploy' }
$DeployRoot = (Resolve-Path $DeployDir).Path
. (Join-Path $DeployRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'Installers-Lib.ps1')

# winget: W11PPI_WINGET names one explicitly (the tests point it at a stand-in), otherwise the one on PATH
$wg = $(if ($env:W11PPI_WINGET) { $env:W11PPI_WINGET } else { (Get-Command winget.exe -ErrorAction SilentlyContinue).Source })
if (-not $wg) { throw 'winget was not found on this PC. It comes with Windows 11 (App Installer); install it from the Microsoft Store, then run this again.' }

$Config = Get-Content (Join-Path $DeployRoot 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
Import-Catalog $Config $DeployRoot
$catalog = @($Config.software.PSObject.Properties | ForEach-Object { @($_.Value) })

$mode = 'open'; $keys = @()
if ($Id.Count -gt 0) { $mode = 'ids'; $keys = @($Id | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ }) }
elseif ($Chosen) {
    $mode = 'chosen'
    $cc = Get-Content $Chosen -Raw -Encoding UTF8 | ConvertFrom-Json
    $keys = @($cc.software.PSObject.Properties | ForEach-Object { @($_.Value) } | ForEach-Object { [string](Get-Opt $_ 'key' $_.id) })
}
elseif ($All) { $mode = 'all' }
$selected = @(Get-InstallerSelection $catalog $mode $keys)
if ($keys.Count -gt 0) { foreach ($k in $keys) { if (-not (@($catalog | Where-Object { [string]$_.id -eq $k }).Count)) { Write-Host "note: '$k' is not a program of the catalog" -ForegroundColor Yellow } } }

$instDir = Join-Path $DeployRoot 'Installers'
$manifestPath = Join-Path $instDir 'manifest.json'
$entries = New-Object System.Collections.ArrayList
foreach ($e in @(Read-InstallerManifest $DeployRoot)) { [void]$entries.Add($e) }

function Save-Manifest {
    New-Item -ItemType Directory -Force -Path $instDir | Out-Null
    $body = [pscustomobject]@{ note = 'Written by Tools\Save-Installers.ps1. Do not edit by hand: the engine checks every file against its sha256.'; installers = @($entries) }
    [IO.File]::WriteAllText($manifestPath, ($body | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
}

Write-Host ("{0} program(s) selected ({1}). winget: {2}{3}" -f $selected.Count, $mode, $wg, $(if ($Plan) { '   PLAN ONLY: nothing is downloaded or changed' } else { '' }))
$stats = @{}; $left = New-Object System.Collections.ArrayList; $failed = New-Object System.Collections.ArrayList
function Add-Stat { param($k) $stats[$k] = 1 + [int]$stats[$k] }

foreach ($p in $selected) {
    $key = [string]$p.id
    $wid = Get-SourceId $p 'winget'
    if (-not $wid) { Write-Host ("  [no winget id] {0}" -f $key) -ForegroundColor DarkGray; Add-Stat 'no winget id'; [void]$left.Add("$key (no winget id)"); continue }
    $latest = Get-WingetLatest $wg $wid
    $entry = @($entries | Where-Object { [string]$_.key -eq $key })[0]
    $fileOk = [bool]($entry -and $entry.file -and (Test-Path -LiteralPath (Join-Path $DeployRoot ([string]$entry.file))))
    if ($fileOk -and $entry.sha256) { $fileOk = ((Get-FileHash -LiteralPath (Join-Path $DeployRoot ([string]$entry.file)) -Algorithm SHA256).Hash -eq ([string]$entry.sha256).ToUpper()) }
    $action = Get-InstallerAction $entry $fileOk $latest ([bool]$NoUpdate) ([bool]$Force)
    if ($action -eq 'current' -and -not (Get-Opt $entry 'scope' '') -and -not $NoUpdate) { $action = 'update' }   # saved before the all-accounts check
    $line = switch ($action) {
        'notfound'    { "winget has no $wid" }
        'unsupported' { "$($latest.Type): nothing to run silently" }
        'current'     { "version $($latest.Version) is current" }
        'kept'        { "saved $($entry.version), winget has $($latest.Version); left as it is (-NoUpdate)" }
        'update'      { "saved $($entry.version) -> $($latest.Version)" }
        'repair'      { "the saved file is missing or changed; fetching $($latest.Version) again" }
        default       { "$($latest.Version) ($($latest.Type))" }
    }
    Write-Host ("  [{0}] {1}: {2}" -f $action, $key, $line)
    Add-Stat $action
    if (@('notfound', 'unsupported', 'kept') -contains $action) { [void]$left.Add("$key ($action)"); continue }
    if ($action -eq 'current' -or $Plan) { continue }

    # download into a folder of its own, check it, and only then replace the old files
    $tmp = Join-Path $instDir ($key + '.new')
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        $sc = @(if ($latest.Machine) { '--scope', 'machine' })   # the installer for every account
        $out = & $wg download --id $wid --exact --source winget @sc --download-directory $tmp --skip-dependencies --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) { throw "winget download exited with code $LASTEXITCODE" }
        $yaml = @(Get-ChildItem $tmp -Filter '*.yaml')[0]
        $file = @(Get-ChildItem $tmp -File | Where-Object { $_.Extension -ne '.yaml' } | Sort-Object Length -Descending)[0]
        if (-not $file) { throw 'winget saved no installer file' }
        $m = $(if ($yaml) { ConvertFrom-WingetManifest (Get-Content $yaml.FullName -Raw -Encoding UTF8) } else { ConvertFrom-WingetManifest '' })
        if ($m.Scope -eq 'user') {
            # it would go into the deploy account, which is deleted at the end
            Write-Host '      not saved: its only installer is for one user, not for every account' -ForegroundColor Yellow
            Remove-Item $tmp -Recurse -Force
            [void]$left.Add("$key (only a per-user installer)")
            continue
        }
        $sup = Get-InstallerSupport $m.Type $m.Silent $file.Name
        if (-not $sup.Supported) { throw $sup.Reason }
        $sha = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        if ($m.Sha256 -and $sha -ne $m.Sha256.ToUpper()) { throw "SHA256 of the download ($sha) differs from the one in winget's manifest ($($m.Sha256))" }
        $final = Join-Path $instDir $key
        if (Test-Path $final) { Remove-Item $final -Recurse -Force }
        Move-Item -LiteralPath $tmp -Destination $final
        $rel = 'Installers\{0}\{1}' -f $key, $file.Name
        $new = [pscustomobject]@{
            key = $key; winget = $wid; version = $(if ($m.Version) { $m.Version } else { $latest.Version }); file = $rel; sha256 = $sha; size = [int64]$file.Length
            license = [string](Get-Opt $p 'license' ''); winget_license = $m.License; installer_type = $m.Type; scope = $(if ($latest.Machine) { 'machine' } else { 'not stated' }); args = $sup.Args; saved = (Get-Date -Format 'yyyy-MM-dd')
        }
        for ($i = $entries.Count - 1; $i -ge 0; $i--) { if ([string]$entries[$i].key -eq $key) { $entries.RemoveAt($i) } }
        [void]$entries.Add($new)
        Save-Manifest   # after every program: a stopped run keeps what it got
        Write-Host ("      saved {0} ({1:N1} MB, {2})" -f $rel, ($file.Length / 1MB), $(if ($sup.Args) { "silent: $($sup.Args)" } else { 'silent by the engine' })) -ForegroundColor Green
    } catch {
        Write-Host ("      FAILED {0}: {1}" -f $key, $_.Exception.Message) -ForegroundColor Red
        [void]$failed.Add("$key ($($_.Exception.Message))")
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Write-Host ''
Write-Host ('Summary: ' + ((@($stats.Keys | Sort-Object) | ForEach-Object { '{0} {1}' -f $stats[$_], $_ }) -join ', '))
if ($left.Count -gt 0) { Write-Host ('Left on their online method: ' + ($left -join ', ')) }
if ($failed.Count -gt 0) { Write-Host ('Failed: ' + ($failed -join '; ')) -ForegroundColor Red; exit 1 }
exit 0
