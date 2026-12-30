# Engine\Software.ps1 - the software stage: pinget first, Chocolatey as its backup, scoop, local installers; order, time limits.
# Dot-sourced by Start-Deploy.ps1: only function definitions here, no code that runs. The functions use the script's own
# variables ($Config, $DryRun, $WorkDir, $Failures, ...) and $DeployRoot (the Deploy folder), never $PSScriptRoot, which in a
# dot-sourced file is this folder. Keep this file ASCII only.

$script:PingetExe = $null     # found once per run (see Initialize-Pinget)
$script:PingetTried = $false
$script:ChocoTried = $false

function Confirm-OnPath {
    # Some installers finish without the tool on PATH (the choco python package has done this).
    # For each "ensure_on_path" entry: if the command is not found, locate it and add it to the machine PATH.
    Update-SessionPath
    foreach ($e in @(Get-Opt $Config 'ensure_on_path' @())) {
        $cmd = $e.command
        if (Get-Command $cmd -ErrorAction SilentlyContinue) { Write-Log "on PATH: $cmd"; continue }
        $dir = $null
        foreach ($pattern in @($e.search)) {
            $hit = Get-ChildItem -Path $pattern -Directory -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending |
                Where-Object { Test-Path (Join-Path $_.FullName "$cmd.exe") } |
                Select-Object -First 1
            if ($hit) { $dir = $hit.FullName; break }
        }
        if (-not $dir) {
            Write-Log "$cmd is not on PATH and was not found in the search folders" 'ERROR'
            [void]$script:Failures.Add("$cmd not on PATH")
            continue
        }
        $add = @($dir) + @(@($e.extra_dirs) | Where-Object { $_ } | ForEach-Object { Join-Path $dir $_ } | Where-Object { Test-Path $_ })
        Invoke-Change "add to machine PATH: $($add -join '; ')" {
            $cur = [Environment]::GetEnvironmentVariable('Path', 'Machine')
            foreach ($d in $add) { if (($cur -split ';') -notcontains $d) { $cur = $cur.TrimEnd(';') + ';' + $d } }
            [Environment]::SetEnvironmentVariable('Path', $cur, 'Machine')
        }
        Update-SessionPath
    }
}

function Resolve-LocalPath {
    # "local" installers: a rooted path as is, otherwise relative to the Deploy folder.
    param([string]$Path)
    if ([IO.Path]::IsPathRooted($Path)) { return $Path }
    return (Join-Path $DeployRoot $Path)
}

function Install-LocalPackage {
    # $Minutes: the same limit as every other install (an installer that is still going after that is broken, killed, listed)
    param($Pkg, [int]$Minutes = 5, [string]$PkgLog = '')
    $path  = Resolve-LocalPath $Pkg.id
    $extra = [string](Get-Opt $Pkg 'args' '')
    $ext   = [IO.Path]::GetExtension($path).ToLower()
    if (@('.msix', '.msixbundle', '.appx', '.appxbundle') -contains $ext) {
        # for every account, as Install-PingetPackage does: the deploy account this runs in is deleted at the end. The runner on a
        # finished Windows installs for the user who is signed in.
        if (Test-RunnerMode) { Add-AppxPackage -Path $path } else { [void](Add-AppxProvisionedPackage -Online -PackagePath $path -SkipLicense -ErrorAction Stop) }
        return
    }
    if ($ext -eq '.msi') { $code = Invoke-WithTimeout 'msiexec.exe' @('/i', $path, '/qn', '/norestart') $Minutes -ArgumentString $extra -LogPath $PkgLog }
    else { $code = Invoke-WithTimeout $path @() $Minutes -ArgumentString $extra -LogPath $PkgLog }
    if (@(0, 3010) -notcontains $code) { throw "installer exit code $code$(if ($PkgLog) { " (output: $PkgLog)" })" }
    if ($code -eq 3010) { $script:RebootRequested = $true }
}

function Initialize-Scoop {
    # Machine-wide scoop (the deploy account is deleted at the end, so a per-user scoop would vanish with it).
    # UNTESTED: written from scoop's documented installer options.
    if (Get-Command scoop -ErrorAction SilentlyContinue) { return }
    $root   = Join-Path $env:ProgramData 'scoop'
    $global = Join-Path $env:ProgramData 'scoop-global'
    [Environment]::SetEnvironmentVariable('SCOOP', $root, 'Machine')
    [Environment]::SetEnvironmentVariable('SCOOP_GLOBAL', $global, 'Machine')
    $env:SCOOP = $root
    $env:SCOOP_GLOBAL = $global
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    $installer = Join-Path $WorkDir 'install-scoop.ps1'
    Invoke-WebRequest -UseBasicParsing -Uri 'https://get.scoop.sh' -OutFile $installer
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -RunAsAdmin -ScoopDir $root -ScoopGlobalDir $global
    $shims = Join-Path $root 'shims'
    $cur = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if (($cur -split ';') -notcontains $shims) { [Environment]::SetEnvironmentVariable('Path', ($cur.TrimEnd(';') + ';' + $shims), 'Machine') }
    Update-SessionPath
    if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) { throw 'scoop did not install' }
}

function Initialize-Pinget {
    # Returns the path of pinget.exe in Program Files, putting it there first (it stays, on the PATH of every account).
    # From the stick (Deploy\Pinget\pinget.exe, Tools\Download-Pinget.ps1 fills it) or, when the stick has none, downloaded from
    # Devolutions' GitHub release ($PingetPin in Common.ps1): the zip must have the pinned SHA256 and pinget.exe a valid signature
    # from Devolutions, or it is not used. Done once, the first time something needs pinget. $null = not available.
    # The runner on someone else's Windows (Install-Programs.ps1, $NoChocolateyBootstrap) leaves nothing behind: it runs pinget from
    # the runner folder (or a download in its work folder) and never copies it to Program Files or touches the PATH.
    if ($script:PingetTried) { return $script:PingetExe }
    $script:PingetTried = $true
    $runner = Test-RunnerMode
    $pgHome = Get-PingetDir
    $dst = Join-Path $pgHome 'pinget.exe'
    # pinget's state (its source index, settings and log) goes into the work folder: the deploy's work\ stays, the runner's is temp
    Use-PingetEnv
    if (-not $runner -and (Test-Path -LiteralPath $dst) -and -not (Test-PingetExe $dst)) { $script:PingetExe = $dst; Write-Log "pinget found: $dst"; return $dst }
    $src = Find-Pinget $DeployRoot
    if (-not $src) {
        $dl = Join-Path $WorkDir 'pinget-download'
        $zip = Join-Path $dl 'pinget-windows-x64.zip'
        Write-Log ("pinget is not on the stick (Deploy\Pinget): downloading pinget {0} from {1} to {2}" -f $PingetPin.Version, $PingetPin.Url, $zip)
        try {
            New-Item -ItemType Directory -Force -Path $dl | Out-Null
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
            Invoke-WebRequest -UseBasicParsing -Uri $PingetPin.Url -OutFile $zip
            $h = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
            if ($h -ne $PingetPin.Sha256) { throw "SHA256 of the download is $h, expected $($PingetPin.Sha256)" }
            Expand-Archive -LiteralPath $zip -DestinationPath $dl -Force
            $src = Join-Path $dl 'pinget.exe'
        } catch {
            Write-Log "pinget could not be downloaded: $($_.Exception.Message)" 'ERROR'
            [void]$script:Failures.Add('pinget not available (download failed)')
            return $null
        }
    }
    $bad = Test-PingetExe $src
    if ($bad) { Write-Log "pinget NOT used: $bad ($src)" 'ERROR'; [void]$script:Failures.Add("pinget not used: $bad"); return $null }
    if ($runner) { $script:PingetExe = $src; Write-Log "pinget: $src (run from here, not installed on this PC)"; return $src }
    Invoke-Change "install pinget $($PingetPin.Version) into $pgHome (from $src) and put it on the PATH of every account" {
        New-Item -ItemType Directory -Force -Path $pgHome | Out-Null
        Copy-Item -LiteralPath $src -Destination $dst -Force
        $cur = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        if (($cur -split ';') -notcontains $pgHome) { [Environment]::SetEnvironmentVariable('Path', ($cur.TrimEnd(';') + ';' + $pgHome), 'Machine') }
    }
    Update-SessionPath
    if (Test-Path -LiteralPath $dst) { $script:PingetExe = $dst } else { Write-Log 'pinget was not installed' 'ERROR' }
    return $script:PingetExe
}

function Get-PingetArgs {
    # The install line for one package, for every account (--scope machine): the deploy account is deleted at the end, so a per-user
    # install would vanish with it. --source winget: the Microsoft Store source (msstore) does not work on LTSC.
    param([string]$Id, [string]$Scope = 'machine')
    return @('install', '--id', $Id, '--exact', '--source', 'winget', '--scope', $Scope, '--silent', '--accept-package-agreements', '--disable-interactivity')
}

function Get-PingetInstaller {
    # What pinget would install for every account: @{ Found; Type } from "pinget show --scope machine". Found = $false when pinget does
    # not know the id at all, or has only a per-user installer for it (Type 'user-only'). Tests may replace this function.
    param([string]$Exe, [string]$Id)
    $o = (& $Exe show --id $Id --exact --source winget --scope machine -a x64 --disable-interactivity 2>&1 | Out-String)
    if ($LASTEXITCODE -eq 0) {
        $t = $(if ($o -match '(?m)^\s+Type:\s*(\S+)') { $Matches[1].ToLower() } else { '' })
        return [pscustomobject]@{ Found = $true; Type = $t }
    }
    & $Exe show --id $Id --exact --source winget --disable-interactivity 2>&1 | Out-Null
    return [pscustomobject]@{ Found = $false; Type = $(if ($LASTEXITCODE -eq 0) { 'user-only' } else { '' }) }
}

function Test-PingetExitOk {
    # 0 = installed. The installer asked for a restart (3010, 1641, pinget/winget 0x8A150109 "restart required to finish"): installed,
    # and the restart at the end of the deploy covers it. 0x8A15002B "no applicable upgrade": it is already there.
    param([int]$Code)
    if (@(0, 3010, 1641, -1978334967, -1978335189) -notcontains $Code) { return $false }
    if ($Code -ne 0 -and $Code -ne -1978335189) { $script:RebootRequested = $true }
    return $true
}

function Install-PingetPackage {
    # Throws with the reason when it did not install. An MSIX package (Claude, NanaZip, WinDbg) has no installer for "the machine":
    # it is downloaded through pinget (hash checked against the manifest) and PROVISIONED, so Windows adds it to every account at
    # its first sign-in, now and later.
    param([string]$Id, [int]$Minutes, [string]$PkgLog)
    $pg = Initialize-Pinget
    if (-not $pg) { throw 'pinget is not available' }
    $inst = Get-PingetInstaller $pg $Id
    if (-not $inst.Found) { throw $(if ($inst.Type -eq 'user-only') { "pinget has only a per-user installer for $Id" } else { "pinget does not know $Id" }) }
    if (@('msix', 'appx') -contains $inst.Type) {
        $dir = Join-Path (Join-Path $WorkDir 'pinget-msix') ($Id -replace '[^A-Za-z0-9._-]', '_')
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        $code = Invoke-WithTimeout $pg @('download', '--id', $Id, '--exact', '--source', 'winget', '--scope', 'machine', '-a', 'x64', '-d', $dir, '--accept-package-agreements', '--disable-interactivity') $Minutes -LogPath $PkgLog
        if ($code -ne 0) { throw "pinget download exit code $code (output: $PkgLog)" }
        $pkgs = @(Get-ChildItem -LiteralPath $dir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { @('.msix', '.msixbundle', '.appx', '.appxbundle') -contains $_.Extension.ToLower() })
        $main = @($pkgs | Where-Object { $_.DirectoryName -eq $dir })[0]
        if (-not $main) { throw "pinget download left no MSIX package in $dir" }
        $deps = @($pkgs | Where-Object { $_.FullName -ne $main.FullName } | ForEach-Object { $_.FullName })
        Write-Log ("provision for every account: {0}{1}" -f $main.FullName, $(if ($deps.Count) { ' (with ' + ($deps -join ', ') + ')' } else { '' }))
        $pp = @{ Online = $true; PackagePath = $main.FullName; SkipLicense = $true }
        if ($deps.Count) { $pp.DependencyPackagePath = $deps }
        [void](Add-AppxProvisionedPackage @pp -ErrorAction Stop)
        return
    }
    $code = Invoke-WithTimeout $pg (Get-PingetArgs $Id) $Minutes -LogPath $PkgLog
    if (-not (Test-PingetExitOk $code)) { throw "pinget exit code $code (output: $PkgLog)" }
}

function Initialize-Chocolatey {
    # Chocolatey is the backup now: installed (official script) only the first time a package needs it. $true when choco.exe is there.
    if ($script:ChocoTried) { return [bool](Get-Command choco.exe -ErrorAction SilentlyContinue) }
    $script:ChocoTried = $true
    if (Get-Command choco.exe -ErrorAction SilentlyContinue) { return $true }
    if (Test-RunnerMode) { Write-Log 'Chocolatey is not on this PC, and the runner does not install it' 'WARN'; return $false }
    Invoke-Change 'bootstrap Chocolatey (the backup; official install script from community.chocolatey.org)' {
        Set-ExecutionPolicy Bypass -Scope Process -Force
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        Invoke-Expression ((New-Object Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))
    }
    $env:Path += ';' + (Join-Path $env:ProgramData 'chocolatey\bin')
    return [bool](Get-Command choco.exe -ErrorAction SilentlyContinue)
}

function Get-InstallMethods {
    # The ways to install one package, in order: its chosen method first, then Chocolatey as the backup when the chosen method is
    # pinget, the package has a Chocolatey id and settings.choco_backup is not false. Never Chocolatey for Python (settled 6 Dec
    # 2026: "python through choco never turns out right"); its pack has no Chocolatey id, and the key is checked here as well.
    # A program with manager "winget" (an App Transfer hand-off writes winget ids) goes through pinget: pinget ids are winget
    # ids, and winget itself is not used any more. The runner on someone else's Windows never installs Chocolatey: there a
    # Chocolatey program goes through its pinget id when it has one, and has no backup.
    param($Pkg)
    $mgr = [string]$Pkg.manager
    $cid = Get-SourceId $Pkg 'choco'
    if ($mgr -eq 'winget') { $mgr = 'pinget' }
    $id = Get-SourceId $Pkg $mgr
    if ($mgr -eq 'choco' -and (Test-RunnerMode) -and -not (Get-Command choco.exe -ErrorAction SilentlyContinue)) {
        $pid2 = Get-SourceId $Pkg 'pinget'
        if ($pid2) { return @([pscustomobject]@{ Manager = 'pinget'; Id = $pid2 }) }
    }
    $m = @([pscustomobject]@{ Manager = $mgr; Id = $id })
    if ($mgr -eq 'local' -and -not (Test-RunnerMode)) {
        # an installer saved by Tools\Save-Installers.ps1 that fails (an MSIX without its dependencies, for example): online instead
        $s = Get-SavedInstaller $Pkg
        $online = Get-SourceId $Pkg 'pinget'
        if ($s -and $id -eq $s.File -and $online) { $m += [pscustomobject]@{ Manager = 'pinget'; Id = $online } }
    }
    if ($mgr -eq 'pinget' -and $cid -and $ChocoBackup -and -not (Test-RunnerMode) -and (Get-PkgKey $Pkg) -notmatch '^python') { $m += [pscustomobject]@{ Manager = 'choco'; Id = $cid } }
    return @($m)
}

function Test-RunnerMode {
    # $true in the runner (Install-Programs.ps1) on someone else's Windows: no Chocolatey bootstrap, nothing left behind
    return [bool](Get-Variable -Name NoChocolateyBootstrap -ValueOnly -ErrorAction SilentlyContinue)
}

function Get-PingetEnv {
    # Pinget keeps its source cache under PINGET_APPROOT; setting it also selects its private source mode (no winget needed). The
    # deploy keeps it in the work folder, the runner in its temp folder (removed at the end).
    return @{ PINGET_APPROOT = (Join-Path $WorkDir 'pinget') }
}

function Use-PingetEnv {
    # sets Pinget's variables for this process, so the programs started from here inherit them
    $pe = Get-PingetEnv
    foreach ($k in $pe.Keys) { Set-Item -Path "Env:\$k" -Value $pe[$k] }
}

function Test-PackageId {
    param([string]$Manager, [string]$Id)
    switch ($Manager) {
        'choco' {
            if (-not (Initialize-Chocolatey)) { return $false }
            $out = & choco.exe search $Id --exact --limit-output 2>$null
            return [bool]($out | Where-Object { $_ -like "$Id|*" })
        }
        'pinget' { return $true }   # checked by Install-PingetPackage itself (pinget show), which also says why
        'local' { return (Test-Path (Resolve-LocalPath $Id)) }
        'scoop' { return $true }   # not checked up front (scoop search is slow); a wrong id fails at install and is reported
        default { return $false }
    }
}

function Install-ByMethod {
    # One install attempt with one method; throws with the reason when it did not work.
    # The package's own log is $PkgLog, never $LogPath: Write-Log reads $LogPath through PowerShell's dynamic scope, so a parameter of
    # that name here (or in Install-PingetPackage / Install-LocalPackage) would send every log line of the install into it.
    param($Pkg, [string]$Manager, [string]$Id, [int]$Minutes, [string]$PkgLog)
    switch ($Manager) {
        'pinget' { Install-PingetPackage $Id $Minutes $PkgLog }
        'choco' {
            if (-not (Initialize-Chocolatey)) { throw 'Chocolatey is not available' }
            $cargs = @('install', $Id, '-y', '--no-progress', '--limit-output')
            $params = [string](Get-Opt $Pkg 'params' '')      # package parameters, e.g. "/InstallDir:D:\Tools"
            if ($params) { $cargs += '--params'; $cargs += $params }
            $code = Invoke-WithTimeout 'choco.exe' $cargs $Minutes -LogPath $PkgLog
            if (@(0, 1641, 3010) -notcontains $code) { throw "choco exit code $code (output: $PkgLog)" }
            if ($code -ne 0) { $script:RebootRequested = $true }
        }
        'scoop' {
            Initialize-Scoop
            & scoop install --global $Id
            if ($LASTEXITCODE -ne 0) { throw "scoop exit code $LASTEXITCODE" }
        }
        'local' {
            $bad = Test-ReleaseFile $Pkg $Id
            if ($bad) { throw $bad }
            $q = $Pkg | Select-Object *
            Set-Prop $q 'id' $Id
            Install-LocalPackage $q $Minutes $PkgLog
        }
        default { throw "unknown install method '$Manager'" }
    }
    Update-SessionPath
}



function Get-PkgKey {
    # the id a package is known by in "depends_on": its default id from the pack file
    param($P)
    return [string](Get-Opt $P 'key' $P.id)
}

function Get-SelectedPackages {
    # every enabled package of every category that is not skipped, tagged with its category
    $skip = @(Get-Opt $Config 'skip_categories' @())
    $all = New-Object System.Collections.ArrayList
    foreach ($cat in $Config.software.PSObject.Properties) {
        if ($skip -contains $cat.Name) { Write-Log "skip category $($cat.Name)"; continue }
        foreach ($p in @($cat.Value)) {
            if (-not (Test-PackageDefaultOn $p $Config)) {
                $why = $(if ((Get-Opt $p 'enabled' $null) -eq $false) { 'disabled' } else { 'tier ' + [string](Get-Opt $p 'tier' '') + ' is not selected' })
                Write-Log "skip ($why) $($p.manager):$($p.id)"; continue
            }
            # a local-only program whose installer is not there (Roda before its pre-release) is greyed out in the wizard; here it is
            # skipped with the same reason, not tried and failed
            $lp = Get-LocalInstallerProblem $p $DeployRoot
            if ($lp) { Write-Log "skip (not available) $($p.manager):$($p.id): $lp" 'WARN'; continue }
            Set-Prop $p 'category' $cat.Name
            [void]$all.Add($p)
        }
    }
    return @($all)
}

function Get-InstallOrder {
    # Dependencies first (depth-first), otherwise the order of the pack files. A package whose dependency is not
    # selected, or that sits in a cycle, is reported and left out together with everything that needs it.
    param($Packages)
    $byKey = @{}
    foreach ($p in $Packages) { $byKey[(Get-PkgKey $p)] = $p }
    $order = New-Object System.Collections.ArrayList
    $state = @{}   # 1 = being visited, 2 = placed, 3 = left out
    $visit = $null
    $visit = {
        param($p)
        $k = Get-PkgKey $p
        if ($state[$k] -eq 2) { return $true }
        if ($state[$k] -eq 3) { return $false }
        if ($state[$k] -eq 1) { Write-Log "dependency cycle at $k" 'ERROR'; [void]$script:Failures.Add("dependency cycle at $k"); return $false }
        $state[$k] = 1
        $ok = $true
        foreach ($d in @(Get-Opt $p 'depends_on' @())) {
            if (-not $byKey.ContainsKey($d)) { Write-Log "$k needs $d, which is not selected" 'ERROR'; [void]$script:Failures.Add("$k needs $d"); $ok = $false; continue }
            if (-not (& $visit $byKey[$d])) { $ok = $false }
        }
        if ($ok) { $state[$k] = 2; [void]$order.Add($p) } else { $state[$k] = 3 }
        return $ok
    }
    foreach ($p in $Packages) { [void](& $visit $p) }
    return @($order)
}

function Get-PackageLogPath {
    # work\packages\<manager>-<id>[.suffix].log: one file per install, so a failure can be read afterwards
    param([string]$Label, [string]$Suffix = '')
    $name = ($Label -replace '[^A-Za-z0-9._-]', '_') + $(if ($Suffix) { ".$Suffix" } else { '' }) + '.log'
    return (Join-Path (Join-Path $WorkDir 'packages') $name)
}

function Use-SavedInstallers {
    # A program saved by Tools\Save-Installers.ps1 is installed from the saved file (the "local" method) instead of being downloaded,
    # unless settings.prefer_saved_installers is false. The file must still match the SHA256 in Installers\manifest.json: if it does not,
    # a program that is not already pointing at it stays on its online method (with a warning); one the wizard pointed at it is dropped
    # and listed, since installing a changed file silently is the thing to avoid.
    param([object[]]$Packages)
    if (-not [bool](Get-Opt (Get-Opt $Config 'settings' $null) 'prefer_saved_installers' $true)) { return @($Packages) }
    $out = New-Object System.Collections.ArrayList
    foreach ($p in @($Packages)) {
        $s = Get-SavedInstaller $p
        $label = "$($p.manager):$($p.id)"
        $isSavedLocal = ($p.manager -eq 'local' -and [string]$p.id -eq $s.File)
        if (-not $s -or ($p.manager -eq 'local' -and -not $isSavedLocal)) { [void]$out.Add($p); continue }
        if (-not (Test-SavedInstallerIntact $s)) {
            if ($isSavedLocal) {
                Write-Log "saved installer $($s.File) changed (its SHA256 differs from Installers\manifest.json): not installed" 'ERROR'
                [void]$script:Failures.Add("saved installer $($s.File) changed, not installed")
            } else {
                Write-Log "saved installer for $label changed (its SHA256 differs from Installers\manifest.json): using the online method instead" 'WARN'
                [void]$out.Add($p)
            }
            continue
        }
        if ($isSavedLocal) { [void]$out.Add($p); continue }
        $q = $p | Select-Object *
        Set-Prop $q 'manager' 'local'
        Set-Prop $q 'id' $s.File
        Set-Prop $q 'args' $s.Args
        Set-Prop $q 'key' ([string](Get-Opt $p 'key' $p.id))
        Write-Log "saved installer for ${label}: version $($s.Version), $($s.File)"
        [void]$out.Add($q)
    }
    return @($out)
}

function Test-NeedsYou {
    # a local installer with no known silent switch (App Transfer's "interactive"): someone has to click through it
    param($P)
    return ($P.manager -eq 'local' -and (Get-Opt $P 'interactive' $false) -eq $true)
}

function Get-RunOrder {
    # the install order, with the installers that need someone's clicks moved to the end, so the silent ones are not held
    # up by a window nobody is watching yet. Dependencies are kept: a package that needs a moved one is moved after it.
    param([object[]]$Packages)
    $late = @{}
    foreach ($p in $Packages) {
        if ((Test-NeedsYou $p) -or @(Get-Opt $p 'depends_on' @() | Where-Object { $late.ContainsKey($_) }).Count) { $late[(Get-PkgKey $p)] = $true }
    }
    return @(@($Packages | Where-Object { -not $late.ContainsKey((Get-PkgKey $_)) }) + @($Packages | Where-Object { $late.ContainsKey((Get-PkgKey $_)) }))
}

function Add-PackageResult {
    # one line per package for the runner's result window (and the report): Status installed / failed / skipped, NeedsYou, Detail
    param($P, [string]$Status, [string]$Detail = '')
    [void]$script:PackageResults.Add([pscustomobject]@{ Name = [string](Get-Opt $P 'name' $P.id); Label = "$($P.manager):$($P.id)"; Status = $Status; NeedsYou = (Test-NeedsYou $P); Detail = $Detail })
}

function Write-AppTransferReport {
    # The end of the software stage, when the programs came (partly) from an App Transfer hand-off: what nobody found a package for
    # ("install by hand"), the organisation's programs that were not installed, and the installers that needed someone.
    $at = Get-Opt $Config 'app_transfer' $null
    $needs = @($script:PackageResults | Where-Object { $_.NeedsYou })
    if ($needs.Count) { Write-Log ('needs you: these installers had no silent switches and were run last, on the screen: ' + (@($needs | ForEach-Object { '{0} ({1})' -f $_.Name, $_.Status }) -join ', ')) 'WARN' }
    if (-not $at) { return }
    $from = [string](Get-Opt $at 'from_pc' 'the old PC')
    $hand = @(Get-Opt $at 'by_hand' @() | Where-Object { $_ })
    if ($hand.Count) { Write-Log ("install by hand, from ${from} (no package was found for them): " + ($hand -join ', ')) 'WARN' }
    $org = @(Get-Opt $at 'organisation' @() | Where-Object { $_ })
    if ($org.Count) { Write-Log ("not installed, put on ${from} by $(if (Get-Opt $at 'managed_by' '') { $at.managed_by } else { 'its organisation' }): " + ($org -join ', ')) }
}

function Complete-AppTransfer {
    # After the software stage: "used on" goes into the list on the stick, so the next wizard does not apply it again by itself.
    # The stick may be gone by now (it may have another letter after a restart: Find-AppTransferFile looks again). Never throws.
    $at = Get-Opt $Config 'app_transfer' $null
    if (-not $at) { return }
    $pc = $(if ([string](Get-Opt $Config 'computer_name' '')) { [string]$Config.computer_name } else { $env:COMPUTERNAME })
    if ($DryRun) { Write-Log "DRYRUN would write ""used on $pc"" into the App Transfer list $($at.folder)\$($at.file) on the stick"; return }
    $res = @($script:PackageResults | Where-Object { $_ })
    $noNet = @($res | Where-Object { $_.Detail -like 'no working network*' }).Count
    if ($noNet -or ($res.Count -and -not @($res | Where-Object { $_.Status -eq 'installed' }).Count)) {
        Write-Log "the App Transfer list $($at.folder) is NOT marked as used: $(if ($noNet) { "$noNet program(s) were skipped without a network" } else { 'no program could be installed' }). The wizard offers it again, and -Redo software tries again" 'WARN'
        return
    }
    try {
        $f = Find-AppTransferFile $at
        if (-not $f) { Write-Log "the stick with the App Transfer list $($at.folder) is not plugged in: ""used on"" was not written, so the wizard will offer that list again" 'WARN'; return }
        [void](Add-AppTransferUse $f $pc 'w11ppi')
        Write-Log "App Transfer list $f marked as used on $pc"
    } catch { Write-Log "could not write ""used on"" into the App Transfer list: $($_.Exception.Message)" 'WARN' }
}

function Install-Software {
    $script:PackageResults = New-Object System.Collections.ArrayList
    # Get-RunOrder: installers that need someone's clicks (App Transfer's "interactive") go last
    $all = @(Get-RunOrder @(Use-SavedInstallers @(Get-InstallOrder @(Get-SelectedPackages))))
    # "first_logon": true = installed later, by the user named in settings.first_logon_user at that user's first sign-in (Dossier,
    # the claude command). They are handed to Register-FirstLogon, not installed here.
    $later = @($all | Where-Object { (Get-Opt $_ 'first_logon' $false) -eq $true })
    $ordered = @($all | Where-Object { (Get-Opt $_ 'first_logon' $false) -ne $true })
    Write-Log ("software: {0} program(s) to install" -f $ordered.Count)   # the progress window counts "n of N" from this line
    if ($DryRun) {
        $havePg = Test-Path (Join-Path $DeployRoot 'Pinget\pinget.exe')
        Write-Log ("DRYRUN would test the network first; no network = online packages are skipped at once. pinget first (on the stick in Deploy\Pinget: {0}), into {1} and on the PATH; Chocolatey as backup {2}" -f $(if ($havePg) { 'yes' } else { 'no, downloaded from ' + $PingetPin.Url }), (Get-PingetDir), $(if ($ChocoBackup) { 'on' } else { 'off' }))
        foreach ($p in $ordered) {
            $dep = @(Get-Opt $p 'depends_on' @())
            $ms = @(Get-InstallMethods $p | ForEach-Object { $_.Manager + ':' + $_.Id })
            Write-Log ("DRYRUN would install [{0}] {1}{2}{3}" -f $p.category, ($ms -join ' else '), $(if ($dep.Count) { '   (after ' + ($dep -join ', ') + ')' } else { '' }), $(if (Test-NeedsYou $p) { '   (needs you: no silent switch, run last)' } else { '' }))
            Add-PackageResult $p 'skipped' 'dry run'
        }
        Register-FirstLogon $later
        Write-AppTransferReport
        return
    }

    # Without a network every download would sit out its 5-minute limit. Wait a little (DHCP and Wi-Fi can be slow after a
    # start), then fail the online packages at once with the reason; local installers still run.
    $net = Wait-Network 60
    $online = $net.Ok
    if ($online -and -not $net.ChocolateyUp) { Write-Log "network test passed, but: $($net.Detail)" 'WARN' }
    elseif ($online) { Write-Log "network test passed: $($net.Detail)" }
    else { Write-Log "NO WORKING NETWORK ($($net.Level): $($net.Detail)): only local installers will run. Fix the network (a driver?), then in an administrator PowerShell: powershell.exe -File C:\Deploy\Start-Deploy.ps1 -ConfigPath C:\Deploy\work\config.chosen.json -Redo software" 'ERROR'; Write-MissingDriverReport }
    if ($online -and @($ordered | Where-Object { @('pinget', 'winget') -contains $_.manager }).Count) { [void](Initialize-Pinget) }   # first, so its PATH entry is there even if nothing else needs it

    $failedKeys = @{}
    foreach ($p in $ordered) {
        $key = Get-PkgKey $p
        $methods = @(Get-InstallMethods $p)
        $label = "$($methods[0].Manager):$($methods[0].Id)"
        if ($StatePath -and (Get-State).programs -contains $key) {   # no $StatePath in the runner: it has no restarts
            Write-Log "$label was installed before the restart"
            Add-PackageResult $p 'installed'
            continue
        }
        $blocked = @(Get-Opt $p 'depends_on' @() | Where-Object { $failedKeys.ContainsKey($_) })
        if ($blocked.Count -gt 0) {
            Write-Log "skipping ${label}: it needs $($blocked -join ', '), which failed" 'ERROR'
            [void]$script:Failures.Add("$label skipped, needs $($blocked -join ', ')")
            $failedKeys[$key] = $true
            Add-PackageResult $p 'skipped' "needs $($blocked -join ', '), which failed"
            continue
        }
        if (-not $online -and $p.manager -ne 'local') {
            Write-Log "skipping ${label}: no working network ($($net.Level))" 'ERROR'
            [void]$script:Failures.Add("$label skipped, no network ($($net.Level))")
            $failedKeys[$key] = $true
            Add-PackageResult $p 'skipped' "no working network ($($net.Level))"
            continue
        }
        $limit = [int](Get-Opt $p 'timeout_minutes' 5)   # the rule: an install that takes more than 5 minutes is broken, killed and listed as a failure. Only the few giants say more in their pack file.
        $why = @()
        $done = $false
        if (Test-NeedsYou $p) { Write-Log "needs you: $([string](Get-Opt $p 'name' $label)) has no silent switches, so its installer opens on the screen now: click through it (at most $limit minutes)" 'WARN' }
        foreach ($m in $methods) {
            $mLabel = "$($m.Manager):$($m.Id)"
            if (-not $m.Id) { $why += "${mLabel}: no id"; continue }
            if (-not $online -and $m.Manager -ne 'local') { $why += "${mLabel}: no working network"; continue }
            if ($m.Manager -eq 'choco' -and -not $net.ChocolateyUp) { $why += 'Chocolatey: community.chocolatey.org does not answer'; continue }
            if ($why.Count) { Write-Log ("{0} did not install ({1}): trying {2}" -f $label, ($why[-1]), $mLabel) 'WARN' }
            if (-not (Test-PackageId $m.Manager $m.Id)) { $why += "${mLabel}: package not found or manager unavailable"; continue }
            Write-Log "DO: install $mLabel"
            try {
                Install-ByMethod $p $m.Manager $m.Id $limit (Get-PackageLogPath $mLabel)   # everything the installer printed, one file per package (work\packages)
                $done = $true
                if ($m.Manager -ne $methods[0].Manager) { Write-Log "installed $key through the backup $mLabel" 'WARN' }
                break
            } catch { $why += "${mLabel}: $($_.Exception.Message)" }
        }
        if (-not $done) {
            $msg = "install $label" + $(if ($methods.Count -gt 1) { ' (and the backup)' } else { '' })
            Write-Log ("FAILED: $msg - " + ($why -join ' | ') + $(if ($p.manager -eq 'pinget' -and $methods.Count -eq 1) { $(if (-not $ChocoBackup) { ' (the Chocolatey backup is off)' } elseif ($key -match '^python') { ' (never through Chocolatey)' } else { ' (no Chocolatey id, so no backup)' }) } else { '' })) 'ERROR'
            [void]$script:Failures.Add($msg)
            $failedKeys[$key] = $true
            Add-PackageResult $p 'failed' ($why -join ' | ')
            continue
        }
        $post = [string](Get-Opt $p 'post' '')                       # an extra PowerShell command line to run after a good install
        if ($post) {
            $failuresBefore = $script:Failures.Count
            Invoke-Change "after-install command for $label" {
                # -EncodedCommand: the command may contain quotes, which do not survive being passed as one argument
                $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($post))
                $plog = Get-PackageLogPath $label 'post'
                $pc = Invoke-WithTimeout 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc) $limit -LogPath $plog
                if ($pc -ne 0) { throw "after-install command exit code $pc (output: $plog)" }
            }
            if ($script:Failures.Count -gt $failuresBefore) { $failedKeys[$key] = $true }
        }
        if ($failedKeys.ContainsKey($key)) { Add-PackageResult $p 'failed' ([string]$script:Failures[$script:Failures.Count - 1]) }
        else {
            Add-PackageResult $p 'installed'
            if ($StatePath) { $st = Get-State; $st.programs = @($st.programs) + $key; Save-State }
        }
    }
    Confirm-OnPath
    Register-FirstLogon $later
    Write-AppTransferReport
}

function Get-FirstLogonUser {
    # Who gets the first_logon programs: settings.first_logon_user, else the first administrator of the user list.
    $u = [string](Get-Opt $Config.settings 'first_logon_user' '')
    if ($u) { return $u }
    return [string](@($Config.users | Where-Object { Get-Opt $_ 'admin' $false })[0].name)
}

function Register-FirstLogon {
    # The programs that install at one user's first sign-in, in that user's own account (Dossier's installer is per user, the claude
    # command lives in the user's profile). Their files are copied out of the Deploy folder (Finalize deletes Installers\) into
    # %ProgramData%\W11PPI\FirstLogon with FirstLogon.ps1 and a list; a task runs it at every sign-in of that user, and it does each
    # step once, in a window that says what it downloads or runs and from where (it stays hidden when nothing is left to do).
    param([object[]]$Packages)
    $Packages = @($Packages)
    if ($Packages.Count -eq 0) { return }
    $user = Get-FirstLogonUser
    $dest = Join-Path $env:ProgramData 'W11PPI\FirstLogon'
    $names = ($Packages | ForEach-Object { [string](Get-Opt $_ 'name' $_.id) }) -join ', '
    if (-not $user) { Write-Log "first-logon programs ($names): no user to give them to" 'ERROR'; [void]$script:Failures.Add('first-logon programs: no user'); return }
    if ($DryRun) { Write-Log "DRYRUN would set up the first sign-in of ${user}: $names (in $dest, task W11PPI-FirstLogon)"; return }
    Invoke-Change "set up the first sign-in of ${user}: $names (task W11PPI-FirstLogon, files in $dest)" {
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        $steps = New-Object System.Collections.ArrayList
        foreach ($p in $Packages) {
            $s = [ordered]@{ key = (Get-PkgKey $p); name = [string](Get-Opt $p 'name' $p.id); manager = [string]$p.manager; id = (Get-SourceId $p ([string]$p.manager)); args = [string](Get-Opt $p 'args' '') }
            if ($p.manager -eq 'local') {
                $src = Resolve-LocalPath $s.id
                if (-not (Test-Path -LiteralPath $src)) { throw "installer not found: $src" }
                $bad = Test-ReleaseFile $p $s.id
                if ($bad) { throw $bad }
                Copy-Item -LiteralPath $src -Destination $dest -Force
                $s.file = Split-Path $src -Leaf
                $s.sha256 = (Get-FileHash -LiteralPath (Join-Path $dest $s.file) -Algorithm SHA256).Hash
                $s.from = $src
            }
            [void]$steps.Add([pscustomobject]$s)
        }
        Copy-Item -Path (Join-Path $DeployRoot 'FirstLogon.ps1') -Destination $dest -Force
        [pscustomobject]@{ user = $user; pinget = (Join-Path (Get-PingetDir) 'pinget.exe'); steps = @($steps) } | ConvertTo-Json -Depth 5 | Set-Content -Path (Join-Path $dest 'first-logon.json') -Encoding ASCII
        $action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $dest 'FirstLogon.ps1'))
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
        $princ   = New-ScheduledTaskPrincipal -UserId ('{0}\{1}' -f $env:COMPUTERNAME, $user) -LogonType Interactive -RunLevel Limited
        $set     = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 2)
        [void](Register-ScheduledTask -TaskName 'W11PPI-FirstLogon' -Action $action -Trigger $trigger -Principal $princ -Settings $set -Force)
    }
}
