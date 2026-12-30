# Installers-Lib.ps1 - functions of Tools\Save-Installers.ps1: read what winget saved, decide whether a saved installer can be run
# silently, choose the programs to save. Functions only (dot-sourced by the script and by tests/check.ps1). ASCII only.

function ConvertFrom-WingetManifest {
    # The manifest (.yaml) that "winget download" saves next to the installer. Only the few fields we need, read with patterns:
    # Windows PowerShell 5.1 has no YAML reader. The first InstallerType in the file is the installer's (the ones after it belong to
    # AppsAndFeaturesEntries).
    param([string]$Yaml)
    $get = { param($pattern) $m = [regex]::Match($Yaml, $pattern); if ($m.Success) { $m.Groups[1].Value.Trim().Trim('"').Trim("'") } else { '' } }
    return [pscustomobject]@{
        Id      = (& $get '(?m)^PackageIdentifier:\s*(.+?)\s*$')
        Version = (& $get '(?m)^PackageVersion:\s*(.+?)\s*$')
        License = (& $get '(?m)^License:\s*(.+?)\s*$')
        Type    = (& $get '(?m)^\s*InstallerType:\s*(\S+)')
        Nested  = (& $get '(?m)^\s*NestedInstallerType:\s*(\S+)')
        Sha256  = (& $get '(?m)^\s+InstallerSha256:\s*(\S+)')
        Url     = (& $get '(?m)^\s+InstallerUrl:\s*(\S+)')
        Silent  = (& $get '(?m)^\s+Silent:\s*(.+?)\s*$')
        Scope   = (& $get '(?m)^[\s-]*Scope:\s*(\S+)')
    }
}

function Get-InstallerSupport {
    # Can the saved file be installed without anyone clicking? Supported = $true with the silent switches the engine passes
    # (Args), or $false with the reason. msi and msix go through the engine's own handling (msiexec /qn, Add-AppxProvisionedPackage).
    param([string]$Type, [string]$Silent, [string]$FileName)
    $t = $Type.ToLower()
    $ext = [IO.Path]::GetExtension($FileName).ToLower()
    $ok = { param($a) [pscustomobject]@{ Supported = $true; Args = $a; Reason = '' } }
    $no = { param($r) [pscustomobject]@{ Supported = $false; Args = ''; Reason = $r } }
    if ($ext -eq '.msi') { return (& $ok '') }
    if ((@('.msix', '.msixbundle', '.appx', '.appxbundle') -contains $ext) -or (@('msix', 'appx') -contains $t)) { return (& $ok '') }
    if ((@('zip', 'portable', 'pwa', 'msstore') -contains $t) -or $ext -eq '.zip') { return (& $no ("an archive or portable program ($t): there is no installer to run, install it online")) }
    if (@('nullsoft', 'nsis') -contains $t) { return (& $ok $(if ($Silent) { $Silent } else { '/S' })) }
    if ($t -eq 'inno') { return (& $ok $(if ($Silent) { $Silent } else { '/VERYSILENT /NORESTART /SP-' })) }
    if ($t -eq 'burn') { return (& $ok $(if ($Silent) { $Silent } else { '/quiet /norestart' })) }
    if ($Silent) { return (& $ok $Silent) }
    return (& $no "no silent switch is known for this installer type ($t)")
}

function Get-InstallerSelection {
    # The programs to save, from the catalog (a flat list of pack packages). Mode 'open' = the open-source ones, 'all' = every one,
    # 'chosen' = the ones in $Keys (the programs ticked in a wizard-made config), 'ids' = just $Keys. A program's depends_on come along.
    param([object[]]$Catalog, [string]$Mode, [string[]]$Keys = @())
    $key = { param($p) [string](Get-Opt $p 'key' $p.id) }
    $picked = @()
    foreach ($p in $Catalog) {
        $take = $(if ($Mode -eq 'all') { $true } elseif ($Mode -eq 'open') { Test-OpenLicense ([string](Get-Opt $p 'license' '')) } else { $Keys -contains (& $key $p) })
        if ($take) { $picked += $p }
    }
    $have = @{}
    foreach ($p in $picked) { $have[(& $key $p)] = $p }
    $added = $true
    while ($added) {
        $added = $false
        foreach ($p in @($have.Values)) {
            foreach ($d in @(Get-Opt $p 'depends_on' @())) {
                if ($d -and -not $have.ContainsKey([string]$d)) {
                    $dp = @($Catalog | Where-Object { (& $key $_) -eq [string]$d })[0]
                    if ($dp) { $have[[string]$d] = $dp; $added = $true }
                }
            }
        }
    }
    return @($Catalog | Where-Object { $have.ContainsKey((& $key $_)) })
}

function Get-WingetLatest {
    # What winget offers now: version and installer type (the type decides whether a download is worth it), $null when winget has no such id.
    # The installer for every account (--scope machine) comes first: the deploy account is deleted at the end, and a per-user install
    # with it. Machine = $false: winget names no such installer, so this is whatever it offers (the manifest then says for whom).
    param([string]$WingetExe, [string]$WingetId)
    $last = $null
    foreach ($machine in $true, $false) {
        $sc = @(if ($machine) { '--scope', 'machine' })
        $o = (& $WingetExe show --id $WingetId --exact --source winget @sc --accept-source-agreements --disable-interactivity 2>&1 | Out-String)
        $ver = [regex]::Match($o, '(?m)^Version:\s*(.+?)\s*$')
        $typ = [regex]::Match($o, '(?m)^\s*Installer Type:\s*(.+?)\s*$')
        if (-not $ver.Success) { continue }
        $last = [pscustomobject]@{ Version = $ver.Groups[1].Value; Type = $(if ($typ.Success) { $typ.Groups[1].Value } else { '' }); Machine = $machine }
        if ($typ.Success) { return $last }
    }
    return $last
}

function Get-InstallerAction {
    # What the tool does with one program, from the saved entry (or $null), the file state and what winget offers now.
    # Returns download | update | repair | current | kept | unsupported | notfound
    param($Entry, [bool]$FileOk, $Latest, [bool]$NoUpdate, [bool]$Force)
    if (-not $Latest) { return 'notfound' }
    if ($Latest.Type -match '(?i)zip|portable|pwa|msstore') { return 'unsupported' }   # nothing to run silently: stays on its online method
    if (-not $Entry) { return 'download' }
    if (-not $FileOk) { return 'repair' }
    if ($Force) { return 'update' }
    if ([string]$Entry.version -ne $Latest.Version) { return $(if ($NoUpdate) { 'kept' } else { 'update' }) }
    return 'current'
}
