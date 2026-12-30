# Common.ps1 - helpers shared by Start-Deploy.ps1 and Start-Wizard.ps1 (dot-sourced). ASCII only.

function Get-Opt {
    param($Object, [string]$Name, $Default = $null)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    return $Default
}

function Test-PackageDefaultOn {
    # Does a catalog package start ticked / get installed when nobody chose? An explicit "enabled" in its pack wins. Otherwise its
    # "tier" decides: core (small, useful on every machine), optional (nice to have) or heavy (large downloads or long installs);
    # the config's "software_tiers" says which tiers are on (default: core only). A package with no tier (a wizard export, one you
    # added yourself) is on, as before.
    param($Package, $Config)
    $en = Get-Opt $Package 'enabled' $null
    if ($null -ne $en) { return [bool]$en }
    $tier = [string](Get-Opt $Package 'tier' '')
    if (-not $tier) { return $true }
    return (@(Get-Opt $Config 'software_tiers' @('core')) -contains $tier)
}

function Get-SourceId {
    # The package id to use with a given manager: its "sources" map first, else the package's own id when that manager is its
    # default. A pack's "id" is the catalog key (what profiles, depends_on and records use: "git", "nanazip"); a pinget package
    # keeps its pinget id in sources.pinget ("Git.Git"). pinget ids are winget ids, so "winget" asks for the same one (Tools\
    # Save-Installers.ps1 still downloads through winget on a PC that has it). For "local" the value is the installer path (an
    # optional "args" string travels with the source). Returns $null when the package has no id for that manager.
    param($Pkg, [string]$Manager)
    $src = Get-Opt $Pkg 'sources' $null
    $val = Get-Opt $src $Manager $null
    if ($null -eq $val -and $Manager -eq 'winget') { $val = Get-Opt $src 'pinget' $null }
    if ($null -eq $val -and $Manager -eq 'pinget') { $val = Get-Opt $src 'winget' $null }
    if ($null -eq $val -and $Pkg.manager -eq $Manager) { return [string]$Pkg.id }
    if ($null -eq $val -and @('winget', 'pinget') -contains $Manager -and @('winget', 'pinget') -contains [string]$Pkg.manager) { return [string]$Pkg.id }
    if ($null -eq $val) {
        if ($Manager -eq 'local') { $saved = Get-SavedInstaller $Pkg; if ($saved) { return $saved.File } }   # a program saved by Tools\Save-Installers.ps1
        return $null
    }
    if ($val -is [string]) { return $val }
    return [string](Get-Opt $val 'path' $null)
}

# pinget (Devolutions, MIT): the portable winget client that installs the programs (pinget first, Chocolatey as backup: settled
# 6 Dec 2026). The same pin as Ianitor's builder (IanitorBuild.ps1, $IbPinget): v0.15.0 was still the newest release on 6 Dec 2026.
# Tools\Download-Pinget.ps1 puts it on the stick (Deploy\Pinget); the engine downloads it itself when the stick has none. Either
# way the zip must have this SHA256 and pinget.exe a valid signature from Devolutions, or it is not used.
$PingetPin = [pscustomobject]@{
    Version = '0.15.0'
    Url     = 'https://github.com/Devolutions/pinget/releases/download/v0.15.0/pinget-windows-x64.zip'
    Sha256  = 'DA186B642024A1213DD83FC749A90CB8F0E195919F728C919D28F99C1C1F278F'
    Size    = 7689071
    Signer  = 'O=DEVOLUTIONS INC.'
}

# WinDirStat (GPL-3.0) for Read this PC's "Look closer..." button (user data transfer); Tools\Download-WinDirStat.ps1 fetches it
$WinDirStatPin = [pscustomobject]@{
    Version = '2.9.3'
    Url     = 'https://github.com/windirstat/windirstat/releases/download/release/v2.9.3/WinDirStat.zip'
    Source  = 'https://github.com/windirstat/windirstat/tree/release/v2.9.3'
    Sha256  = 'C980FEE14389EB3A160415B0A07361900F3630F232501884863FEC40F369A4A4'
    Size    = 3784535
}

function Test-PingetExe {
    # $null when the file is a pinget.exe signed by Devolutions (Authenticode valid, the signer's subject names the company);
    # otherwise why not. Tests may replace this function.
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return "pinget.exe not found: $Path" }
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ([string]$sig.Status -ne 'Valid') { return "pinget.exe has no valid signature ($($sig.Status))" }
    if (-not $sig.SignerCertificate -or $sig.SignerCertificate.Subject -notlike ('*' + $PingetPin.Signer + '*')) { return "pinget.exe is signed, but not by Devolutions ($($sig.SignerCertificate.Subject))" }
    return $null
}

function Get-PingetDir { return (Join-Path $env:ProgramFiles 'pinget') }   # where pinget stays, on the PATH of every account

function Read-ReleaseManifest {
    # Deploy\Installers\releases.json, written by Tools\Save-Releases.ps1: the installers taken from a GitHub release (Dossier, Roda),
    # { "releases": [ { key, repo, tag, asset, file, sha256, size, saved } ] }, "file" relative to the Deploy folder.
    param([string]$Root = $DeployRoot)
    if (-not $Root) { return @() }
    $p = Join-Path $Root 'Installers\releases.json'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    try { return @(Get-Opt (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) 'releases' @()) } catch { return @() }
}

function Test-ReleaseFile {
    # $null when a package's installer file may be run: it is not one of Save-Releases.ps1's files, or it is and its SHA256 is the one
    # recorded when it was downloaded. Otherwise why not (a changed file is never run silently).
    param($Pkg, [string]$RelPath, [string]$Root = $DeployRoot)
    $key = [string](Get-Opt $Pkg 'key' $Pkg.id)
    $e = @(Read-ReleaseManifest $Root | Where-Object { [string]$_.key -eq $key -and [string]$_.file -eq $RelPath })[0]
    if (-not $e) { return $null }
    $full = Join-Path $Root $RelPath
    if (-not (Test-Path -LiteralPath $full)) { return "installer not found: $RelPath" }
    $h = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash
    if ($h -ne ([string]$e.sha256).ToUpper()) { return "$RelPath changed since it was downloaded from $($e.repo) $($e.tag) (SHA256 $h, recorded $($e.sha256)): not run" }
    return $null
}

$script:InstallerManifestCache = @{}

function Read-InstallerManifest {
    # Deploy\Installers\manifest.json, written by Tools\Save-Installers.ps1: { "installers": [ { key, winget, version, file, sha256,
    # size, license, installer_type, args, saved } ] }, "file" relative to the Deploy folder. Missing or unreadable = nothing saved.
    param([string]$Root = $DeployRoot)
    if (-not $Root) { return @() }
    $p = Join-Path $Root 'Installers\manifest.json'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $fi = Get-Item -LiteralPath $p
    $stamp = '{0}|{1}' -f $fi.LastWriteTimeUtc.Ticks, $fi.Length
    if ($script:InstallerManifestCache.ContainsKey($p) -and $script:InstallerManifestCache[$p].Stamp -eq $stamp) { return @($script:InstallerManifestCache[$p].Entries) }
    $entries = @()
    try { $entries = @(Get-Opt (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) 'installers' @()) } catch { $entries = @() }
    $script:InstallerManifestCache[$p] = @{ Stamp = $stamp; Entries = $entries }
    return $entries
}

function Get-SavedInstaller {
    # The saved installer of a program (by its pack id, or the "key" of a package the wizard wrote), or $null when there is none or
    # the file is gone. Does not check the file's contents: Test-SavedInstallerIntact does, once, before it is used.
    param($Package, [string]$Root = $DeployRoot)
    if (-not $Root -or $null -eq $Package) { return $null }
    $key = [string](Get-Opt $Package 'key' $Package.id)
    $e = @(Read-InstallerManifest $Root | Where-Object { [string]$_.key -eq $key })[0]
    if (-not $e -or -not $e.file) { return $null }
    $full = Join-Path $Root ([string]$e.file)
    if (-not (Test-Path -LiteralPath $full)) { return $null }
    return [pscustomobject]@{ Key = $key; File = [string]$e.file; Full = $full; Version = [string](Get-Opt $e 'version' ''); Args = [string](Get-Opt $e 'args' ''); Sha256 = [string](Get-Opt $e 'sha256' '') }
}

function Test-SavedInstallerIntact {
    # the saved file is the one the manifest describes (SHA256); a manifest entry without a hash is not trusted
    param($Saved)
    if (-not $Saved -or -not $Saved.Sha256) { return $false }
    return ((Get-FileHash -LiteralPath $Saved.Full -Algorithm SHA256).Hash -eq $Saved.Sha256.ToUpper())
}

function Test-OpenLicense {
    # A package's "license" is an SPDX-style id (MIT, GPL-3.0, Apache-2.0 ...), "public-domain", "freeware" (free to use, source closed)
    # or "proprietary". The first two kinds are open source. A package without a licence is not counted as open: nobody has said.
    param([string]$License)
    if (-not $License -or -not $License.Trim()) { return $false }
    return (@('freeware', 'proprietary') -notcontains $License.Trim().ToLower())
}

function Get-LicenseLabel {
    # the licence as the Software page shows it: short ("GPL-3.0+" for -or-later), "unknown" when the pack says nothing
    param($Package)
    $l = ([string](Get-Opt $Package 'license' '')).Trim()
    if (-not $l) { return 'unknown' }
    return ($l -replace '-or-later$', '+' -replace '-only$', '')
}

function Test-LocalOnlyPackage {
    # A program that can only be installed from a file you supply: "local_only": true in its pack, or its default manager is
    # "local" and it has no other source (no choco, winget or scoop id to fall back on).
    param($Package)
    if ((Get-Opt $Package 'local_only' $false) -eq $true) { return $true }
    if ([string]$Package.manager -ne 'local') { return $false }
    $src = Get-Opt $Package 'sources' $null
    if ($null -eq $src) { return $true }
    return (@($src.PSObject.Properties | Where-Object { $_.Name -ne 'local' }).Count -eq 0)
}

function Get-LocalInstallerProblem {
    # Why a local-only program cannot be installed right now ($null when it can, or when it is not local-only): its installer
    # file is not there. The path is the one the engine uses (rooted as it is, otherwise relative to the Deploy folder).
    param($Package, [string]$DeployRoot)
    if (-not (Test-LocalOnlyPackage $Package)) { return $null }
    $path = Get-SourceId $Package 'local'
    if (-not $path) { return 'no installer path is given for it in the pack' }
    $full = $(if ([IO.Path]::IsPathRooted($path)) { $path } else { Join-Path $DeployRoot $path })
    if (Test-Path -LiteralPath $full) { return (Test-ReleaseFile $Package $path $DeployRoot) }
    # "missing_reason" in the pack says why the file is not there yet (Roda: no pre-release with an all-users installer yet)
    $why = [string](Get-Opt $Package 'missing_reason' '')
    return ('installer not found: ' + $path + $(if ($why) { ' - ' + $why } else { ' (put the file there, next to the other Deploy files)' }))
}

function Clear-RunScriptPasswords {
    # The plain-text initial password of an exported run script is only needed while the accounts are created. Blank it in every
    # Run-*.ps1 below a folder (the copy on the machine; the one on the stick stays yours). Returns how many files were changed.
    param([string]$Dir)
    $n = 0
    if (-not (Test-Path $Dir)) { return 0 }
    foreach ($f in @(Get-ChildItem -Path $Dir -Filter 'Run-*.ps1' -File -Recurse -ErrorAction SilentlyContinue)) {
        try {
            $t = [IO.File]::ReadAllText($f.FullName)
            $new = [regex]::Replace($t, "(?m)^(\`$InitialPassword\s*=\s*)'(?:[^']|'')*'", '$1''''  # blanked after the install')
            # files copied off a DVD or ISO are read-only (seen in a VM run: the password was never blanked, the error was swallowed)
            if ($new -ne $t -and ($f.Attributes -band [IO.FileAttributes]::ReadOnly)) { $f.Attributes = ($f.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)) }
            if ($new -ne $t) { [IO.File]::WriteAllText($f.FullName, $new, (New-Object System.Text.ASCIIEncoding)); $n++ }
        } catch { }   # still open or locked: the next call (the end of the deploy) tries again
    }
    return $n
}

function Add-ToLocalGroup {
    # Adds an account to a local group given by its well-known SID (S-1-5-32-544 Administrators, -545 Users, -555 Remote Desktop
    # Users). Already a member is fine; every other error is thrown, so it lands in the failure list.
    param([string]$GroupSid, [string]$Member)
    try { Add-LocalGroupMember -SID $GroupSid -Member $Member -ErrorAction Stop }
    catch { if ($_.FullyQualifiedErrorId -notlike '*MemberExists*') { throw } }
}

function ConvertTo-AsciiJson {
    # ConvertTo-Json whose result is pure ASCII: every character outside ASCII becomes a backslash-u escape, which any JSON reader
    # turns back into the same letter. Files written Set-Content -Encoding ASCII (the config of a run) otherwise turned them into '?'.
    param($InputObject, [int]$Depth = 10)
    $json = ConvertTo-Json -InputObject $InputObject -Depth $Depth
    return [regex]::Replace($json, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

function Remove-DeployAccount {
    # Removes the deploy account (and its profile, best effort) and CHECKS that it is gone: Remove-LocalUser with its errors silenced
    # used to leave a known-password administrator behind without a trace. When it cannot be removed the reason is returned and the
    # account is disabled instead. Never throws. Returns Removed, Disabled and Message (empty when removed). The steps can be
    # replaced (tests); by default they use the local-account and CIM cmdlets.
    param(
        [string]$Name,
        [scriptblock]$RemoveProfile = { param($n) Get-CimInstance Win32_UserProfile | Where-Object { $_.LocalPath -like "*\$n" } | Remove-CimInstance -ErrorAction Stop },
        [scriptblock]$RemoveUser    = { param($n) Remove-LocalUser -Name $n -ErrorAction Stop },
        [scriptblock]$UserExists    = { param($n) [bool](Get-LocalUser -Name $n -ErrorAction SilentlyContinue) },
        [scriptblock]$DisableUser   = { param($n) Disable-LocalUser -Name $n -ErrorAction Stop }
    )
    $res = [pscustomobject]@{ Removed = $false; Disabled = $false; Message = '' }
    try { [void](& $RemoveProfile $Name) } catch { }
    try { [void](& $RemoveUser $Name) } catch { $res.Message = "Remove-LocalUser failed: $($_.Exception.Message)" }
    if (-not [bool](& $UserExists $Name)) { $res.Removed = $true; $res.Message = ''; return $res }
    if (-not $res.Message) { $res.Message = 'the account is still there after Remove-LocalUser' }
    try { [void](& $DisableUser $Name); $res.Disabled = $true } catch { $res.Message += "; it could not be disabled either: $($_.Exception.Message)" }
    return $res
}

function Get-DeployStageNames {
    # The stages of the engine, in the order it runs them (Start-Deploy.ps1 refuses to start when its own list differs from this one).
    return @('accounts', 'settings', 'drivers_before', 'hardening', 'desktop', 'software', 'user_data', 'hardening_late', 'drivers_after', 'finalize')
}

function Test-DeployAllDone {
    # $true when the work folder's state.json says that every stage has had its turn (done, stopped by an error, or waiting for an
    # administrator): this computer has been deployed already, and starting the deploy again would run next to nothing.
    param([string]$WorkDir)
    $f = Join-Path $WorkDir 'state.json'
    if (-not (Test-Path $f)) { return $false }
    try { $st = Get-Content -Path $f -Raw | ConvertFrom-Json } catch { return $false }
    $had = @(Get-Opt $st 'done' @()) + @(Get-Opt $st 'stopped' @()) + @(Get-Opt $st 'waiting' @())
    foreach ($s in Get-DeployStageNames) { if ($had -notcontains $s) { return $false } }
    return $true
}

function Resolve-AlreadyDeployed {
    # What the wizard does when it is started on a computer that has been deployed already: 'normal' (not deployed, no question),
    # 'redo' (the person said run every stage again) or 'cancel' (leave, nothing changed). $Ask takes the text and returns $true for yes.
    param([string]$WorkDir, [scriptblock]$Ask)
    if (-not (Test-DeployAllDone $WorkDir)) { return 'normal' }
    $text = "This computer has already been deployed: every stage has run ($WorkDir" + [char]92 + "state.json), so starting the deploy now would run nothing, or only what an error stopped.`n`nRun every stage again (the old problem list is replaced)?`n`nYes = run everything again.  No = close the wizard, nothing is changed."
    if (& $Ask $text) { return 'redo' } else { return 'cancel' }
}

function Invoke-ResumeRestart {
    # The restart in the middle of a deploy: the resume task is registered FIRST, and only when that worked is the computer
    # restarted (without the task nothing would continue after the restart). Never throws: Restarted says whether the restart
    # was issued, Error says which step failed so the caller can list it and carry on without restarting.
    param([scriptblock]$Register, [scriptblock]$Restart)
    $res = [pscustomobject]@{ Restarted = $false; Error = '' }
    try { [void](& $Register) } catch { $res.Error = "the resume task could not be registered: $($_.Exception.Message)"; return $res }
    try { [void](& $Restart) } catch { $res.Error = "the restart failed: $($_.Exception.Message)"; return $res }
    $res.Restarted = $true
    return $res
}

# The project was called "ltsc-deploy" until 2026-10-20: its scheduled tasks were named Ltsc*, its folder was LtscDeploy. These are
# the old names, the only place they live on; Update-LegacyInstall carries an install made under them over to the W11PPI names.
$script:LegacyTasks = [ordered]@{
    'LtscAccessGuard' = 'W11PPI-AccessGuard'; 'LtscDeployResume' = 'W11PPI-DeployResume'; 'LtscDeployCleanup' = 'W11PPI-DeployCleanup'
    'LtscInfoOverlay' = 'W11PPI-InfoOverlay'; 'LtscNetChange' = 'W11PPI-NetChange'; 'LtscPatchWindow' = 'W11PPI-PatchWindow'
    'LtscRunAsSystem' = 'W11PPI-RunAsSystem'; 'LtscWallpaperRotator' = 'W11PPI-WallpaperRotator'
    'LtscEventWatch' = 'W11PPI-EventWatch'; 'LtscDiskHealth' = 'W11PPI-DiskHealth'; 'LtscCleanCache' = 'W11PPI-CleanCache'
}
$script:LegacyFolder = 'LtscDeploy'

function Move-LegacyFolder {
    # $Old becomes $New: renamed when $New does not exist, otherwise the files only $Old has are copied over (nothing in $New is
    # overwritten) and $Old is removed. Returns $true when something was done.
    param([string]$Old, [string]$New)
    if (-not (Test-Path -LiteralPath $Old)) { return $false }
    if (-not (Test-Path -LiteralPath $New)) {
        New-Item -ItemType Directory -Force -Path (Split-Path $New) | Out-Null
        Move-Item -LiteralPath $Old -Destination $New
        return $true
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $Old -Recurse -File -Force)) {
        $to = Join-Path $New $f.FullName.Substring($Old.Length).TrimStart('\')
        if (-not (Test-Path -LiteralPath $to)) {
            New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
            Copy-Item -LiteralPath $f.FullName -Destination $to
        }
    }
    Remove-Item -LiteralPath $Old -Recurse -Force
    return $true
}

function Update-LegacyInstall {
    # Carries an install made under the old Ltsc names over to W11PPI, so a machine deployed earlier keeps working:
    #   - C:\ProgramData\LtscDeploy (logs, backups for -Undo, the initial-password note, the installed scripts) -> W11PPI
    #   - each user's %LOCALAPPDATA%\LtscDeploy (wallpaper cache) -> W11PPI
    #   - each scheduled task Ltsc* is registered again under its W11PPI name, its paths pointing at the new folder, and only
    #     then removed (a task that cannot be registered keeps its old name); a W11PPI task that already exists wins
    #   - the old Run-key value of the very first versions
    # Never throws; returns what it did (an empty list when there was nothing to do). The installed scripts are replaced by the
    # next run of the stages that install them (-Redo settings,hardening,desktop).
    param(
        [string]$ProgramDataRoot = $env:ProgramData,
        [string]$UsersRoot = (Join-Path $env:SystemDrive 'Users'),
        [scriptblock]$GetTaskXml     = { param($n) try { Export-ScheduledTask -TaskName $n -ErrorAction Stop } catch { $null } },
        [scriptblock]$RegisterTask   = { param($n, $xml) [void](Register-ScheduledTask -TaskName $n -Xml $xml -Force) },
        [scriptblock]$RemoveTask     = { param($n) Unregister-ScheduledTask -TaskName $n -Confirm:$false },
        [scriptblock]$RemoveRunValue = { param($name) Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name $name -ErrorAction SilentlyContinue }
    )
    $did = New-Object System.Collections.ArrayList
    try { if (Move-LegacyFolder (Join-Path $ProgramDataRoot $script:LegacyFolder) (Join-Path $ProgramDataRoot 'W11PPI')) { [void]$did.Add('folder ProgramData\LtscDeploy moved to ProgramData\W11PPI') } }
    catch { [void]$did.Add("FAILED to move ProgramData\LtscDeploy: $($_.Exception.Message)") }
    if (Test-Path -LiteralPath $UsersRoot) {
        foreach ($u in @(Get-ChildItem -LiteralPath $UsersRoot -Directory -ErrorAction SilentlyContinue)) {
            $local = Join-Path $u.FullName 'AppData\Local'
            try { if (Move-LegacyFolder (Join-Path $local $script:LegacyFolder) (Join-Path $local 'W11PPI')) { [void]$did.Add("folder $($u.Name)\AppData\Local\LtscDeploy moved to W11PPI") } }
            catch { [void]$did.Add("FAILED to move the LtscDeploy folder of $($u.Name): $($_.Exception.Message)") }
        }
    }
    foreach ($old in @($script:LegacyTasks.Keys)) {
        $new = $script:LegacyTasks[$old]
        try {
            $oldXml = & $GetTaskXml $old
            if (-not $oldXml) { continue }
            if (& $GetTaskXml $new) { & $RemoveTask $old; [void]$did.Add("task $old removed ($new already exists)"); continue }
            & $RegisterTask $new ([string]$oldXml).Replace($script:LegacyFolder, 'W11PPI')
            & $RemoveTask $old
            [void]$did.Add("task $old is now $new")
        } catch { [void]$did.Add("FAILED to rename task ${old}: $($_.Exception.Message) (it keeps its old name)") }
    }
    try { & $RemoveRunValue $script:LegacyFolder } catch { }
    return @($did)
}

function Merge-ConfigOverlay {
    # Lays $Overlay (parsed JSON) over $Base: objects merge key by key, everything else (values, arrays) is replaced.
    # Returns $Base, changed in place.
    param($Base, $Overlay)
    foreach ($p in $Overlay.PSObject.Properties) {
        $cur = $Base.PSObject.Properties[$p.Name]
        if ($cur -and $cur.Value -is [System.Management.Automation.PSCustomObject] -and $p.Value -is [System.Management.Automation.PSCustomObject]) {
            [void](Merge-ConfigOverlay $cur.Value $p.Value)
        } else { Set-Prop $Base $p.Name $p.Value }
    }
    return $Base
}

function Get-MachinePreset {
    # Deploy\Profiles\Machines\<name>.json: the values of one particular owner's machines, kept apart from the neutral defaults.
    #   { "name": "...", "usb": { ...overlay for Tools\usb-settings.json }, "config": { ...overlay for Deploy\config.json } }
    # Picked on purpose (Start-Wizard.ps1 -Machine, Build-Usb.ps1 -Machine). Throws when there is no such file.
    param([string]$Name, [string]$DeployRoot)
    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { throw "'$Name' is not a valid machine preset name" }
    $dir = Join-Path (Join-Path $DeployRoot 'Profiles') 'Machines'
    $file = Join-Path $dir "$Name.json"
    if (-not (Test-Path $file)) {
        $have = @(Get-ChildItem -Path $dir -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName })
        throw "no machine preset called '$Name' in $dir (there is: $(if ($have.Count) { $have -join ', ' } else { 'none' }))"
    }
    try { return (Get-Content -Path $file -Raw | ConvertFrom-Json) }
    catch { throw "machine preset $Name.json is not valid JSON: $($_.Exception.Message)" }
}

function Find-DriverInstallerExe {
    # The driver installer program in a folder: Snappy Driver Installer (SDI_R####.exe, SDI_x64_R####.exe, SDI-drv.exe, SDI64-drv.exe)
    # or Snappy Driver Installer Origin (SDIO_R####.exe, SDIO_x64_R####.exe); all match SDI*.exe. The 64-bit one first. $null when none.
    # Used by the engine and by the wizard, so both pick the same file.
    param([string]$Folder)
    if (-not $Folder -or -not (Test-Path $Folder)) { return $null }
    $found = @(Get-ChildItem -Path $Folder -Filter 'SDI*.exe' -File -ErrorAction SilentlyContinue)
    $pick = (@($found | Where-Object { $_.Name -match '64' }) + $found) | Select-Object -First 1
    if ($pick) { return $pick.FullName }
    return $null
}

$script:SdiDrivePlaces = @('Deploy\SDI', 'SDI*', 'install\SDI*', 'Tools\SDI*')
# What makes a drive a W11PPI drive (the install stick of any kind, or the installed PC's C: with C:\Deploy). Only those drives
# are searched for SDI: the engine runs the program it finds as administrator, so a random stick or old disk never gets a say.
$script:W11ppiDriveMarks = @('w11ppi-manifest.txt', 'w11ppi\stick.id', 'Deploy\Start-Wizard.ps1', 'sources\$OEM$\$1\Deploy\Start-Wizard.ps1')
function Test-W11ppiDrive {
    param([string]$Root)
    foreach ($m in $script:W11ppiDriveMarks) { if (Test-Path -LiteralPath (Join-Path $Root $m) -PathType Leaf) { return $true } }
    return $false
}
function Get-DriverPlaces {
    # The places to look in on one drive: on the drive Windows runs from only the locked Deploy folder (the first place)
    param([string]$Root, [string[]]$Places)
    if ($Root.TrimEnd('\') -eq $env:SystemDrive) { return $Places[0] }
    return $Places
}
function Find-DriverInstaller {
    # Where Snappy Driver Installer (or SDIO) is, the same answer for the wizard and the engine. In this order:
    #   1. $Exe, the program picked with "Browse for SDI...", while it still exists
    #   2. the configured $Folder (default C:\Deploy\SDI)
    #   3. a fixed set of places on every local W11PPI drive (Test-W11ppiDrive: the install stick, or C: with C:\Deploy; USB,
    #      internal disk, DVD or mounted ISO; never network drives, never a drive without a W11PPI mark):
    #      \Deploy\SDI, \SDI*, \install\SDI*, \Tools\SDI*. No search of the disk. On the drive Windows runs from only \Deploy\SDI:
    #      every user may make a folder at the top of it. A drive letter that changed since the wizard (a restart) is found again this way.
    # Among several found on drives: the one with driver packs (drivers\*.7z) first, then the newest release (R#### in the name).
    # Returns $null, or Exe, Folder, How ('browsed' / 'configured folder' / 'found on D:'), Packs (driver pack count), Release.
    # -Roots replaces the drive list (the tests use folders).
    param([string]$Exe = '', [string]$Folder = '', [string[]]$Roots = $null)
    $describe = {
        param($exePath, $how)
        $dir = Split-Path $exePath
        $packs = @(Get-ChildItem -Path (Join-Path $dir 'drivers') -Filter '*.7z' -File -ErrorAction SilentlyContinue).Count
        $rel = 0; if ((Split-Path $exePath -Leaf) -match 'R(\d{3,5})' -or (Split-Path $dir -Leaf) -match 'R(\d{3,5})') { $rel = [int]$Matches[1] }
        [pscustomobject]@{ Exe = $exePath; Folder = $dir; How = $how; Packs = $packs; Release = $rel }
    }
    if ($Exe -and (Test-Path -LiteralPath $Exe -PathType Leaf)) { return (& $describe $Exe 'browsed') }
    $inFolder = Find-DriverInstallerExe $Folder
    if ($inFolder) { return (& $describe $inFolder 'configured folder') }
    if ($null -eq $Roots) {
        $Roots = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and @('Fixed', 'Removable', 'CDRom') -contains [string]$_.DriveType } | ForEach-Object { $_.RootDirectory.FullName })
    }
    $found = @()
    foreach ($r in $Roots) {
        if (-not (Test-W11ppiDrive $r)) { continue }
        foreach ($place in @(Get-DriverPlaces $r $script:SdiDrivePlaces)) {
            foreach ($d in @(Get-Item -Path (Join-Path $r $place) -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer })) {
                $e = Find-DriverInstallerExe $d.FullName
                if ($e -and -not @($found | Where-Object { $_.Exe -eq $e }).Count) { $found += (& $describe $e ('found on ' + ([string]$r).TrimEnd('\'))) }
            }
        }
    }
    return (@($found | Sort-Object @{ Expression = { $_.Packs -gt 0 }; Descending = $true }, @{ Expression = { $_.Release }; Descending = $true }) | Select-Object -First 1)
}

$script:W11diDrivePlaces = @('Deploy\W11DI', 'W11DI*', 'install\W11DI*', 'Tools\W11DI*')
function Find-W11di {
    # W11DI.exe, the careful driver installer (its own repo; Tools\Publish.ps1 there makes the folder: W11DI.exe with
    # 7z.exe and 7z.dll beside it). In this order: the configured exe, W11DI.exe in the configured folder (default C:\Deploy\W11DI),
    # then \Deploy\W11DI, \W11DI*, \install\W11DI*, \Tools\W11DI* on every local W11PPI drive (the same rules as SDI: only marked
    # drives, and on the drive Windows runs from only \Deploy\W11DI).
    # Returns $null, or Exe, Folder, How. -Roots replaces the drive list (the tests use folders).
    param([string]$Exe = '', [string]$Folder = '', [string[]]$Roots = $null)
    $mk = { param($e, $how) [pscustomobject]@{ Exe = $e; Folder = (Split-Path $e); How = $how } }
    if ($Exe -and (Test-Path -LiteralPath $Exe -PathType Leaf)) { return (& $mk $Exe 'configured exe') }
    if ($Folder) { $f = Join-Path $Folder 'W11DI.exe'; if (Test-Path -LiteralPath $f -PathType Leaf) { return (& $mk $f 'configured folder') } }
    if ($null -eq $Roots) {
        $Roots = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and @('Fixed', 'Removable', 'CDRom') -contains [string]$_.DriveType } | ForEach-Object { $_.RootDirectory.FullName })
    }
    foreach ($r in $Roots) {
        if (-not (Test-W11ppiDrive $r)) { continue }
        foreach ($place in @(Get-DriverPlaces $r $script:W11diDrivePlaces)) {
            foreach ($d in @(Get-Item -Path (Join-Path $r $place) -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer })) {
                $f = Join-Path $d.FullName 'W11DI.exe'
                if (Test-Path -LiteralPath $f -PathType Leaf) { return (& $mk $f ('found on ' + ([string]$r).TrimEnd('\'))) }
            }
        }
    }
    return $null
}

function Get-W11diPacks {
    # The driver packs W11DI reads: drivers.w11di.packs when that folder exists, otherwise the drivers folder of the Snappy Driver
    # Installer copy that Find-DriverInstaller finds (so the packs are on the stick only once). $null when there are none.
    # W11DI keeps its index next to them (W11DI-index), built beforehand on the computer that made the stick.
    param($W11diCfg, $SdiCfg, [string[]]$Roots = $null)
    $own = [string](Get-Opt $W11diCfg 'packs' '')
    if ($own -and @(Get-ChildItem -Path $own -Filter '*.7z' -File -ErrorAction SilentlyContinue).Count) { return $own }
    $hit = Find-DriverInstaller -Exe ([string](Get-Opt $SdiCfg 'exe' '')) -Folder ([string](Get-Opt $SdiCfg 'folder' 'C:\Deploy\SDI')) -Roots $Roots
    if ($hit -and $hit.Packs -gt 0) { return (Join-Path $hit.Folder 'drivers') }
    return $null
}

function Get-LockoutThreshold {
    # Wrong sign-ins before an account locks. 10 unless the settings say otherwise; 0 (never locks) only when asked for with
    # disable_account_lockout or account_lockout_threshold = 0. A value that is not a number from 0 to 999 falls back to the safe 10.
    param($Settings)
    if ([bool](Get-Opt $Settings 'disable_account_lockout' $false)) { return 0 }
    $n = 0
    if ([int]::TryParse([string](Get-Opt $Settings 'account_lockout_threshold' 10), [ref]$n) -and $n -ge 0 -and $n -le 999) { return $n }
    return 10
}

function Get-WizardMinPassword {
    # The shortest password the wizard's Users page takes. A dry run changes nothing, so it takes any password, even none: you can
    # click through every page to look at it. A real run keeps the configured minimum.
    param([int]$Configured, [bool]$DryRun)
    if ($DryRun) { return 0 }
    return $Configured
}

function Get-MinPasswordLength {
    # The Windows minimum password length (net accounts /minpwlen) from min_password_length: 1 (any password that is not empty;
    # Remote Desktop refuses accounts with an empty one) unless the settings say otherwise, at most 14 (what Windows takes there;
    # the wizard may ask for longer). A value that is not a number from 0 up falls back to 1.
    param($Settings)
    $n = 0
    if ([int]::TryParse([string](Get-Opt $Settings 'min_password_length' 1), [ref]$n) -and $n -ge 0) { return [Math]::Min($n, 14) }
    return 1
}

# The folders Windows 11 can show on Start next to the power button (Settings > Personalization > Start > Folders), by the names
# config.json uses. Stored per user as REG_BINARY VisiblePlaces (HKCU\Software\Microsoft\Windows\CurrentVersion\Start): the
# 16-byte GUIDs one after another, in any order. GUIDs from the NTLite forum thread 6190 (community-sourced; not documented by
# Microsoft), checked byte for byte in check.ps1.
$script:StartFolderGuids = [ordered]@{
    settings        = '52730886-51AA-4243-9F7B-2776584659D4'
    file_explorer   = '148A24BC-D60C-4289-A080-6ED9BBA24882'
    network         = 'FE758144-080D-42AE-8BDA-34ED97B66394'
    documents       = '2D34D5CE-FA5A-4543-82F2-22E6EAF7773C'
    downloads       = 'E367B32F-89DE-4355-BFCE-61F37B18A937'
    music           = 'B00B0620-7F51-4C32-AA1E-34CC547F7315'
    pictures        = '383F07A0-E80A-4C80-B05A-86DB845DBC4D'
    videos          = '42B3A5C5-7D86-42F4-80A4-93FACA7A88B5'
    personal_folder = '74BDB04A-F94A-4F68-8BD6-4398071DA8BC'
}

function Get-StartFolderHex {
    # The VisiblePlaces value for these folder names, as the hex text reg.exe takes for REG_BINARY. Unknown names are an error.
    param([string[]]$Names)
    $hex = ''
    foreach ($n in $Names) {
        if (-not $script:StartFolderGuids.Contains($n)) { throw "unknown Start folder '$n' (known: $($script:StartFolderGuids.Keys -join ', '))" }
        $hex += -join ([guid]$script:StartFolderGuids[$n]).ToByteArray().ForEach({ $_.ToString('X2') })
    }
    return $hex
}

function Set-InstallWallpaper {
    # While the install runs, the deploy account's desktop says "Setting up this PC" (install-wallpaper.png, made by
    # Tools\New-Artwork.py), so nobody takes the half-made desktop for the finished one. Only for the deploy account itself: the
    # wizard run from a real account leaves its wallpaper alone. "fit" on the picture's navy, so the text on the left is never
    # cut off on a 16:10 or 4:3 screen. Returns $true when it set the wallpaper. -Setter is for the self-test.
    param([string]$TempAccount, [string]$DeployDir, [string]$UserName = $env:USERNAME, [scriptblock]$Setter = $null)
    if (-not $TempAccount -or $UserName -ne $TempAccount) { return $false }
    $pic = Join-Path $DeployDir 'install-wallpaper.png'
    if (-not (Test-Path $pic)) { return $false }
    if ($Setter) { & $Setter $pic; return $true }
    Set-ItemProperty -Path 'HKCU:\Control Panel\Colors' -Name Background -Value '13 18 48' -Type String
    # the mark that keeps the wallpaper rotator and the info panel off this desktop (Test-InstallWallpaperUser)
    New-Item -Path 'HKCU:\Software\W11PPI' -Force | Out-Null
    Set-ItemProperty -Path 'HKCU:\Software\W11PPI' -Name InstallWallpaper -Value 1 -Type DWord
    . (Join-Path $DeployDir 'Wallpaper-Lib.ps1')
    Set-Wallpaper $pic 'fit'
    return $true
}

function Get-GuardMode {
    # What the access guard does: 'report' (default: look and log, change nothing), 'repair' (put things back, only when the owner
    # asked: access_guard = "repair", or true as older configs said) or 'off' (not installed). Anything else is the safe 'report'.
    param($Value)
    if ($null -eq $Value) { return 'report' }
    if ($Value -is [bool]) { return $(if ($Value) { 'repair' } else { 'off' }) }
    switch (([string]$Value).Trim().ToLower()) { 'repair' { return 'repair' } 'off' { return 'off' } default { return 'report' } }
}

function Test-UserName {
    # $null when the name can be created as a local account by the deploy, otherwise the reason. $Reserved = names that must not be
    # taken (the deploy account, this computer's name). The built-in accounts are always refused: "Administrator" would be found,
    # never given a password and then enabled by the access guard; a name equal to the deploy account would be deleted at the end.
    param([string]$Name, [string[]]$Reserved = @())
    $n = $Name.Trim()
    if ($n -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,19}$' -or $n.EndsWith('.')) {
        return "'$Name' is not a valid user name. Use letters, digits, dot, dash or underscore (max 20, no spaces)."
    }
    foreach ($b in 'Administrator', 'Guest', 'DefaultAccount', 'WDAGUtilityAccount', 'defaultuser0') {
        if ($n -eq $b) { return "'$n' is a built-in Windows account and cannot be used as a new user name." }
    }
    foreach ($r in @($Reserved | Where-Object { $_ })) {
        if ($n -eq $r) { return "'$n' is taken: it is the name of the deploy account or of this computer." }
    }
    return $null
}

function Get-LocalAdminAccounts {
    # The local user accounts in Administrators (group by its well-known SID): Name, Enabled, PasswordSet, Expired.
    # Throws when the group cannot be read; the caller must treat that as "not safe".
    $out = New-Object System.Collections.ArrayList
    foreach ($m in @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop)) {
        if ($m.ObjectClass -ne 'User' -or $m.PrincipalSource -ne 'Local') { continue }
        $short = ($m.Name -split '\\')[-1]
        $u = Get-LocalUser -Name $short -ErrorAction Stop
        [void]$out.Add([pscustomobject]@{
            Name        = [string]$u.Name
            Enabled     = [bool]$u.Enabled
            PasswordSet = [bool]$u.PasswordLastSet
            Expired     = [bool]($u.AccountExpires -and $u.AccountExpires -lt (Get-Date))
        })
    }
    return @($out)
}

function Test-TempAccountRemovable {
    # The gate in front of the removal of the deploy account (and of autologon): at least one OTHER administrator must be enabled,
    # not expired and have a password set, otherwise removing it would leave nobody who can sign in. $Accounts = a list shaped like
    # Get-LocalAdminAccounts (for tests); $Query reads it from the machine. Any error is "not safe".
    # Returns Safe (bool), Admins (the usable names) and Reason (why not).
    param([string]$TempAccount, $Accounts = $null, [scriptblock]$Query = { Get-LocalAdminAccounts })
    $res = [pscustomobject]@{ Safe = $false; Admins = @(); Reason = '' }
    try { if ($null -eq $Accounts) { $Accounts = @(& $Query) } }
    catch { $res.Reason = "could not read the Administrators group: $($_.Exception.Message)"; return $res }
    $others = @($Accounts | Where-Object { $_.Name -ne $TempAccount })
    $ready = @($others | Where-Object { $_.Enabled -and $_.PasswordSet -and -not $_.Expired })
    $res.Admins = @($ready | ForEach-Object { [string]$_.Name })
    if ($ready.Count -gt 0) { $res.Safe = $true; return $res }
    $why = @($others | ForEach-Object { '{0} ({1})' -f $_.Name, $(if (-not $_.Enabled) { 'disabled' } elseif ($_.Expired) { 'expired' } else { 'no password set' }) })
    $res.Reason = 'no administrator other than ' + $TempAccount + ' is enabled with a password set' + $(if ($why.Count) { ' (found: ' + ($why -join ', ') + ')' } else { ' (none found)' })
    return $res
}

function Invoke-Native {
    # Runs a command-line program and THROWS when its exit code is not an accepted one, with its output in the message.
    # Without this a failed powercfg, net.exe or sc.exe is silent: PowerShell only raises errors for cmdlets, a program just
    # sets $LASTEXITCODE, and the deploy would log "DO: ..." for something that never happened.
    param([string]$File, [string[]]$Arguments = @(), [int[]]$OkCodes = @(0))
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'   # Windows PowerShell 5.1 turns a program's stderr text into a terminating error under 'Stop'
    try { $out = (& $File @Arguments 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE } finally { $ErrorActionPreference = $prev }
    if ($OkCodes -notcontains $code) { throw ("{0} {1} failed with exit code {2}{3}" -f $File, ($Arguments -join ' '), $code, $(if ($out) { ": $out" } else { '' })) }
    return $out
}

function Get-UserRightMembers {
    # The members listed for one right in a secedit export ("SeServiceLogonRight = *S-1-5-80-0,vagrant"): SIDs with a leading *,
    # accounts that resolve as names. $null when the right has no line; an empty array when its list is empty.
    param([string]$Text, [string]$Right)
    foreach ($line in @($Text -split "`r?`n")) {
        $m = [regex]::Match($line, ('^\s*' + [regex]::Escape($Right) + '\s*=\s*(.*?)\s*$'))
        if ($m.Success) { return @($m.Groups[1].Value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    }
    return $null
}

function Test-SidInUserRightText {
    # $true when the SID is one of the members of the right. A member must match exactly (S-1-5-80 is not S-1-5-80-0), and an
    # account listed by NAME counts when it resolves to the SID. $Resolve turns a name into a SID string (replaceable for tests).
    param([string]$Text, [string]$Right, [string]$Sid,
          [scriptblock]$Resolve = { param($n) try { (New-Object System.Security.Principal.NTAccount($n)).Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { $null } })
    $members = Get-UserRightMembers $Text $Right
    if ($null -eq $members) { return $false }   # no line for this right, or an empty list
    foreach ($member in @($members)) {
        if ($member -eq ('*' + $Sid) -or $member -eq $Sid) { return $true }
        if (-not $member.StartsWith('*') -and (& $Resolve $member) -eq $Sid) { return $true }
    }
    return $false
}

function Add-SidToUserRightText {
    # The text of a secedit USER_RIGHTS export with one SID added to one right, and nothing else changed: other rights, other members
    # (virtual service accounts, names), the line endings and the rest of the file stay as they were. An empty list gets the SID
    # without a leading comma; a right with no line is added under [Privilege Rights]. Returns Text and Changed ($false = it was there).
    param([string]$Text, [string]$Right, [string]$Sid, [scriptblock]$Resolve = $null)
    if ($Resolve) { $listed = Test-SidInUserRightText $Text $Right $Sid $Resolve } else { $listed = Test-SidInUserRightText $Text $Right $Sid }
    if ($listed) { return [pscustomobject]@{ Text = $Text; Changed = $false } }
    $nl = $(if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" })
    $lines = @($Text -split "`r?`n")
    $at = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match ('^\s*' + [regex]::Escape($Right) + '\s*=')) { $at = $i; break } }
    if ($at -ge 0) {
        $m = [regex]::Match($lines[$at], ('^(\s*' + [regex]::Escape($Right) + '\s*=\s*)(.*?)\s*$'))
        $lines[$at] = $m.Groups[1].Value + $(if ($m.Groups[2].Value) { $m.Groups[2].Value + ',*' + $Sid } else { '*' + $Sid })
    } else {
        $head = -1
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -eq '[Privilege Rights]') { $head = $i; break } }
        if ($head -ge 0) { $lines = @($lines[0..$head]) + @("$Right = *$Sid") + @($(if ($head + 1 -lt $lines.Count) { $lines[($head + 1)..($lines.Count - 1)] })) }
        else { $tail = $(if ($lines.Count -gt 0 -and $lines[-1] -eq '') { 1 } else { 0 }); $lines = @($lines[0..($lines.Count - 1 - $tail)]) + @('[Privilege Rights]', "$Right = *$Sid") + @($(if ($tail) { '' })) }
    }
    return [pscustomobject]@{ Text = ($lines -join $nl); Changed = $true }
}

function Add-UserRight {
    # Adds one account to one user right (a Se...Right name, e.g. SeServiceLogonRight) with secedit and keeps everyone already listed.
    # secedit can only write the whole USER_RIGHTS area back from an export, so on a machine with non-default rights (a Docker or
    # Hyper-V host: virtual service accounts, accounts listed by name) this must change that one line and nothing else
    # (Add-SidToUserRightText, tested on such a file). The export as it was is kept next to the work files (secpol-<right>.orig.inf)
    # and the right is exported again afterwards: if the account is not in it, this throws instead of reporting success.
    param([string]$Right, [string]$UserName, [string]$TempDir)
    $sid = (New-Object System.Security.Principal.NTAccount($UserName)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    New-Item -ItemType Directory -Force -Path $TempDir | Out-Null
    $inf = Join-Path $TempDir "secpol-$Right.inf"
    $sdb = Join-Path $TempDir "secpol-$Right.sdb"
    & secedit.exe /export /cfg $inf /areas USER_RIGHTS | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "secedit /export exit code $LASTEXITCODE" }
    $text = Get-Content $inf -Raw
    $r = Add-SidToUserRightText $text $Right $sid
    if (-not $r.Changed) { return }
    Copy-Item -Path $inf -Destination (Join-Path $TempDir "secpol-$Right.orig.inf") -Force
    Set-Content -Path $inf -Value $r.Text -Encoding Unicode
    & secedit.exe /configure /db $sdb /cfg $inf /areas USER_RIGHTS | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "secedit /configure exit code $LASTEXITCODE" }
    $check = Join-Path $TempDir "secpol-$Right.check.inf"
    & secedit.exe /export /cfg $check /areas USER_RIGHTS | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-SidInUserRightText (Get-Content $check -Raw) $Right $sid)) { throw "$UserName is not in $Right after secedit /configure (the previous export is in $TempDir)" }
}

function Get-DeployFolderToProtect {
    # The Deploy folder that Protect-DeployFolder may lock: the one Setup or the first sign-in copied to the top of the system drive
    # (C:\Deploy). '' for any other place: a stick, a network share, a git checkout, somebody's own folder.
    param([string]$Root, [string]$SystemDrive = $env:SystemDrive)
    if (-not $Root) { return '' }
    $full = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    if ($full -ieq ($SystemDrive + '\Deploy')) { return $full }
    return ''
}

function New-DeployFolderAcl {
    # SYSTEM and Administrators: everything. Users: read and run only. Nothing inherited.
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $inh = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    foreach ($r in @(@('S-1-5-18', 'FullControl'), @('S-1-5-32-544', 'FullControl'), @('S-1-5-32-545', 'ReadAndExecute'))) {
        $id = New-Object System.Security.Principal.SecurityIdentifier($r[0])
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($id, $r[1], $inh, 'None', 'Allow')))
    }
    return $acl
}

function Protect-DeployFolder {
    # A folder made at the top of C:\ can be changed by every signed-in user (Windows' own default), and administrators and the SYSTEM
    # start-up task W11PPI-DeployCleanup run scripts from C:\Deploy. So only SYSTEM and Administrators may change it and everything
    # in it. Runs before the first ordinary user is made. Throws when it did not work.
    # $KeepOwner: for the checks, which have no right to give files to Administrators.
    param([string]$Folder, [switch]$KeepOwner)
    # a link in the folder could lead icacls /T out of it: look first, level by level, without going into one
    $todo = New-Object System.Collections.Queue
    $todo.Enqueue((Get-Item -LiteralPath $Folder -Force))
    while ($todo.Count) {
        $d = $todo.Dequeue()
        if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$($d.FullName) is a link: the access rights of $Folder were not changed" }
        foreach ($c in @(Get-ChildItem -LiteralPath $d.FullName -Force)) {
            if ($c.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$($c.FullName) is a link: the access rights of $Folder were not changed" }
            if ($c.PSIsContainer) { $todo.Enqueue($c) }
        }
    }
    $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
    (Get-Item -LiteralPath $Folder -Force).SetAccessControl((New-DeployFolderAcl))
    $todoArgs = New-Object System.Collections.ArrayList
    if (-not $KeepOwner) { [void]$todoArgs.Add(@($Folder, '/setowner', '*S-1-5-32-544', '/T', '/L', '/Q')) }
    if (@(Get-ChildItem -LiteralPath $Folder -Force).Count) { [void]$todoArgs.Add(@((Join-Path $Folder '*'), '/reset', '/T', '/L', '/Q')) }   # what is in it takes the folder's rights and no others
    foreach ($a in $todoArgs) {
        $o = (& $icacls @a | Out-String)
        if ($LASTEXITCODE -ne 0) { throw "icacls $($a -join ' ') ended with code ${LASTEXITCODE}: $($o.Trim())" }
    }
}

function Test-TrustedOwner {
    # $true when SYSTEM, the administrators or this very user made the file or folder, and it is not a link. What another user made is
    # not believed: a move-in, say, could put a program into this user's Startup folder.
    param([string]$Path)
    if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
    $owner = (Get-Acl -LiteralPath $Path).GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    return (@('S-1-5-18', 'S-1-5-32-544', [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value) -contains $owner)
}

function Protect-DataFolder {
    # %ProgramData%\W11PPI holds what SYSTEM tasks, administrators and every user's sign-in step run and believe: scripts, settings, the
    # backups for -Undo, the files that wait for a user. Windows lets every user add files under ProgramData, so the folder is locked
    # like C:\Deploy: only SYSTEM and Administrators may change it, users may read. What somebody else put there before is not believed
    # and not deleted: it goes into a folder set-aside-<time>. The folders in Moving keep their own rights (Set-DtWaitingAcl).
    # Returns the names of what was set aside. Throws when the folder could not be locked. $KeepOwner: see Protect-DeployFolder.
    param([string]$Folder = (Join-Path $env:ProgramData 'W11PPI'), [switch]$KeepOwner)
    $icacls = { param([string[]]$a) $o = (& (Join-Path $env:SystemRoot 'System32\icacls.exe') @a | Out-String); if ($LASTEXITCODE -ne 0) { throw "icacls $($a -join ' ') ended with code ${LASTEXITCODE}: $($o.Trim())" } }
    New-Item -ItemType Directory -Force -Path $Folder | Out-Null
    $top = Get-Item -LiteralPath $Folder -Force
    if ($top.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$Folder is a link: it was not locked" }
    if (-not $KeepOwner) { & $icacls @($Folder, '/setowner', '*S-1-5-32-544', '/L', '/Q') }
    $top.SetAccessControl((New-DeployFolderAcl))   # first the lock, then the look: from here on nobody can add anything
    $moving = Join-Path $Folder 'Moving'
    $strange = New-Object System.Collections.ArrayList
    $todo = New-Object System.Collections.Queue
    $todo.Enqueue($Folder)
    while ($todo.Count) {
        $dir = $todo.Dequeue()
        foreach ($c in @(Get-ChildItem -LiteralPath $dir -Force)) {
            if ($c.Name -like 'set-aside-*' -and $dir -eq $Folder) { continue }
            if (-not (Test-TrustedOwner $c.FullName)) { [void]$strange.Add($c.FullName) }
            elseif ($c.PSIsContainer -and $dir -ne $moving) { $todo.Enqueue($c.FullName) }
        }
    }
    $aside = Join-Path $Folder ('set-aside-{0:yyyyMMdd-HHmmss}' -f (Get-Date))
    $n = 0
    foreach ($s in $strange) {
        New-Item -ItemType Directory -Force -Path $aside | Out-Null
        $n++; [IO.Directory]::Move($s, (Join-Path $aside ('{0}-{1}' -f $n, (Split-Path $s -Leaf))))   # moves a file or a link too
    }
    foreach ($c in @(Get-ChildItem -LiteralPath $Folder -Force | Where-Object { $_.Name -notlike 'set-aside-*' })) {
        $deep = $(if ($c.FullName -eq $moving) { @() } else { @('/T') })
        if (-not $KeepOwner) { & $icacls (@($c.FullName, '/setowner', '*S-1-5-32-544') + $deep + @('/L', '/Q')) }
        & $icacls (@($c.FullName, '/reset') + $deep + @('/L', '/Q'))
    }
    return @($strange)
}

function Protect-TempAccount {
    # The deploy account is an administrator whose password is printed in autounattend.xml on the USB stick. From the moment
    # the wizard opens until the deploy deletes it, it must be useless to anyone but the local autologon:
    #   - no network logon and no Remote Desktop logon (user rights SeDenyNetworkLogonRight, SeDenyRemoteInteractiveLogonRight)
    #   - the account expires by itself after $ExpireDays, even if the deploy dies half way (autologon stops, nobody can use it)
    # (A random password was the first idea, but autologon needs it stored where every local user can read it.)
    param([string]$Name, [string]$TempDir, [int]$ExpireDays = 3)
    if (-not $Name -or -not (Get-LocalUser -Name $Name -ErrorAction SilentlyContinue)) { return $false }
    Add-UserRight 'SeDenyNetworkLogonRight' $Name $TempDir
    Add-UserRight 'SeDenyRemoteInteractiveLogonRight' $Name $TempDir
    Set-LocalUser -Name $Name -AccountExpires (Get-Date).AddDays($ExpireDays)
    return $true
}

function Get-MachineIdentity {
    # What identifies this computer's hardware: maker and model from the BIOS, and the motherboard product name. A home-built PC
    # reports useless maker/model text ("System Product Name"), so the board name is the key that counts for those.
    $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
    $bb = Get-CimInstance Win32_BaseBoard -ErrorAction SilentlyContinue
    return [pscustomobject]@{ manufacturer = [string]$cs.Manufacturer; model = [string]$cs.Model; board = [string]$bb.Product }
}

function Test-GenericName {
    param([string]$Text)
    return (-not $Text) -or ($Text.Trim() -match '^(system product name|system manufacturer|to be filled by o\.e\.m\.|default string|not applicable|none|system version|type1productconfigid|o\.e\.m\.)$')
}

function Test-MachineMatch {
    # $Saved = a machine.json written by Tools\Export-Drivers.ps1, $Now = Get-MachineIdentity. The board name decides when it
    # means something; otherwise maker plus model. Generic placeholder text never matches (two different home-built PCs would).
    param($Saved, $Now)
    if (-not (Test-GenericName $Saved.board) -and $Saved.board -eq $Now.board) { return $true }
    if (-not (Test-GenericName $Saved.model) -and $Saved.model -eq $Now.model -and $Saved.manufacturer -eq $Now.manufacturer) { return $true }
    return $false
}

function Get-LocalDriverFolders {
    # Each sub-folder of <Root>\Drivers that holds .inf files. One with a machine.json belongs to ONE computer and is used only
    # when that file matches this one; one without is generic and always used. Returns Name, Path, InfCount, Included, Reason.
    param([string]$Root, $Identity = $null)
    $dir = Join-Path $Root 'Drivers'
    if (-not (Test-Path $dir)) { return @() }
    if (-not $Identity) { $Identity = Get-MachineIdentity }
    $out = New-Object System.Collections.ArrayList
    foreach ($d in @(Get-ChildItem -Path $dir -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $count = @(Get-ChildItem -Path $d.FullName -Recurse -Filter '*.inf' -File -ErrorAction SilentlyContinue).Count
        if ($count -eq 0) { continue }
        $mj = Join-Path $d.FullName 'machine.json'
        $inc = $true; $why = 'generic (no machine.json): used on every computer'
        if (Test-Path $mj) {
            try {
                $saved = Get-Content $mj -Raw | ConvertFrom-Json
                $inc = Test-MachineMatch $saved $Identity
                $why = $(if ($inc) { "made for this computer ($($saved.board) / $($saved.model))" } else { "made for another computer ($($saved.board) / $($saved.model))" })
            } catch { $inc = $false; $why = 'machine.json is not valid JSON' }
        }
        [void]$out.Add([pscustomobject]@{ Name = $d.Name; Path = $d.FullName; InfCount = $count; Included = $inc; Reason = $why })
    }
    return @($out)
}

function ConvertTo-DeviceLookup {
    # From a device's hardware ids (PCI\VEN_10EC&DEV_8125&SUBSYS_..., USB\VID_0BDA&PID_8153&REV_...) the vendor and device numbers
    # and a page where they can be looked up on another computer. $null when no id has the PCI or USB shape.
    param([string[]]$HardwareIds)
    foreach ($id in @($HardwareIds)) {
        if ($id -match '^PCI\\VEN_([0-9A-Fa-f]{4})&DEV_([0-9A-Fa-f]{4})') {
            return [pscustomobject]@{ Kind = 'PCI'; Vendor = $Matches[1].ToUpper(); Device = $Matches[2].ToUpper(); Short = ('VEN_{0}&DEV_{1}' -f $Matches[1].ToUpper(), $Matches[2].ToUpper()); Url = ('https://pci-ids.ucw.cz/read/PC/{0}/{1}' -f $Matches[1].ToLower(), $Matches[2].ToLower()) }
        }
        if ($id -match '^USB\\VID_([0-9A-Fa-f]{4})&PID_([0-9A-Fa-f]{4})') {
            return [pscustomobject]@{ Kind = 'USB'; Vendor = $Matches[1].ToUpper(); Device = $Matches[2].ToUpper(); Short = ('VID_{0}&PID_{1}' -f $Matches[1].ToUpper(), $Matches[2].ToUpper()); Url = ('https://devicehunt.com/view/type/usb/vendor/{0}/device/{1}' -f $Matches[1].ToUpper(), $Matches[2].ToUpper()) }
        }
    }
    return $null
}

function Get-MissingNetworkDrivers {
    # Network devices that are present but have no working driver (device manager's yellow mark, code 28 and friends): the
    # PCI and USB ids say exactly which Ethernet or Wi-Fi chip it is, so the right driver can be fetched on another computer.
    $out = New-Object System.Collections.ArrayList
    try {
        foreach ($d in @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object { $_.Status -eq 'Error' -or $_.Status -eq 'Unknown' } | Where-Object { $_.InstanceId -match '^(PCI|USB)\\' })) {
            $ids = @()
            foreach ($key in 'DEVPKEY_Device_HardwareIds', 'DEVPKEY_Device_CompatibleIds') {
                try { $ids += @((Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName $key -ErrorAction Stop).Data) } catch { }
            }
            $name = [string]$(if ($d.FriendlyName) { $d.FriendlyName } else { $d.Name })
            # a network device by its PCI class code (CC_02xx = network controller), or by what it calls itself
            $isNet = ($d.Class -eq 'Net') -or (@($ids | Where-Object { $_ -match 'CC_02' }).Count -gt 0) -or ($name -match 'Ethernet|Network|Wi-?Fi|Wireless|WLAN|LAN\b|802\.11')
            if (-not $isNet) { continue }
            $look = ConvertTo-DeviceLookup $ids
            if (-not $look) { $look = ConvertTo-DeviceLookup @($d.InstanceId) }
            [void]$out.Add([pscustomobject]@{ Name = $name; InstanceId = $d.InstanceId; Short = $(if ($look) { $look.Short } else { '' }); Url = $(if ($look) { $look.Url } else { '' }) })
        }
    } catch { }
    return @($out)
}

function Test-InternetHosts {
    # HTTPS reachability of the two sites the software comes from: community.chocolatey.org (Chocolatey and its packages) and github.com
    # (pinget's and winget's files, scoop). The network counts as working when EITHER answers: with only the Chocolatey site down the packages that
    # do not come from it (winget, scoop, local installers) must not be skipped with it. Returns Ok, ChocolateyUp and Detail.
    # $Probe takes a URL and throws when it does not answer (replaceable for tests).
    param([int]$TimeoutSec = 20, [scriptblock]$Probe = { param($uri) [void](Invoke-WebRequest -UseBasicParsing -Method Head -Uri $uri -TimeoutSec $TimeoutSec) })
    $res = [pscustomobject]@{ Ok = $false; ChocolateyUp = $false; Detail = '' }
    try { & $Probe 'https://community.chocolatey.org'; $res.Ok = $true; $res.ChocolateyUp = $true; return $res }
    catch { $chocoWhy = $_.Exception.Message }
    try { & $Probe 'https://github.com'; $res.Ok = $true }
    catch { $res.Detail = 'community.chocolatey.org does not answer: ' + $chocoWhy; return $res }
    $res.Detail = 'community.chocolatey.org does not answer (' + $chocoWhy + ') but github.com does: Chocolatey packages will fail, pinget, scoop and local ones are tried'
    return $res
}

function Test-Network {
    # Does the machine have a working internet connection? Steps, in order, stopping at the first that fails:
    #   no-link      no network adapter is up (often a missing driver: the detail names devices without a driver)
    #   no-ip        an adapter is up but has no usable IPv4 address (DHCP not answered, or only 169.254.x.x)
    #   no-dns       an address, but names cannot be looked up
    #   no-internet  names resolve, but neither community.chocolatey.org nor github.com (where the software comes from) answers over HTTPS
    #   ok           (ChocolateyUp says whether the Chocolatey site itself answered)
    # Returns @{ Ok; Level; ChocolateyUp; Detail }. Never throws.
    param([int]$TimeoutSec = 20)
    $res = [pscustomobject]@{ Ok = $false; Level = 'no-link'; ChocolateyUp = $false; Detail = '' }
    try {
        $up = @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' -and -not $_.Virtual })
        if ($up.Count -eq 0) {
            $noDrv = @(Get-MissingNetworkDrivers)
            $res.Detail = 'no network adapter is up' + $(if ($noDrv.Count) { '; no working driver for: ' + (($noDrv | ForEach-Object { if ($_.Short) { '{0} ({1})' -f $_.Name, $_.Short } else { $_.Name } }) -join ', ') } else { '' })
            return $res
        }
        $cfg = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object { $_.NetAdapter.Status -eq 'Up' -and $_.IPv4Address -and $_.IPv4Address[0].IPAddress -notlike '169.254.*' })
        if ($cfg.Count -eq 0) { $res.Level = 'no-ip'; $res.Detail = 'the adapter ' + $up[0].Name + ' has no IPv4 address (no answer from DHCP?)'; return $res }
        $named = $false
        foreach ($h in 'community.chocolatey.org', 'github.com') { try { [void][System.Net.Dns]::GetHostAddresses($h); $named = $true; break } catch { } }
        if (-not $named) { $res.Level = 'no-dns'; $res.Detail = 'cannot look up community.chocolatey.org or github.com'; return $res }
        $hosts = Test-InternetHosts $TimeoutSec
        if (-not $hosts.Ok) { $res.Level = 'no-internet'; $res.Detail = $hosts.Detail; return $res }
        $res.Ok = $true; $res.Level = 'ok'; $res.ChocolateyUp = $hosts.ChocolateyUp
        $res.Detail = $(if ($hosts.ChocolateyUp) { 'adapter ' + $up[0].Name + ' works' } else { $hosts.Detail })
    } catch { $res.Level = 'no-link'; $res.Detail = 'the network test itself failed: ' + $_.Exception.Message }
    return $res
}

function Wait-Network {
    # Test-Network until it is ok or $Seconds have passed (DHCP and Wi-Fi can take a minute after a start). Returns the last result.
    param([int]$Seconds = 60)
    $end = (Get-Date).AddSeconds($Seconds)
    do { $r = Test-Network 10; if ($r.Ok) { return $r }; Start-Sleep -Seconds 5 } while ((Get-Date) -lt $end)
    return $r
}

function Import-Catalog {
    # The software catalog lives in small files so anyone can add to it without touching the engine:
    #   Packs\*.json     one category each: { "category": "dev", "title": "Development", "packages": [ ... ] }
    #   Profiles\*.json  one profile each:  { "name": "Workstation", "packages": [ "git", "python", ... ] }
    # Files are read in name order (prefix them 10-, 20- to order the categories); files starting with _ are ignored.
    # A package with the same id as an earlier one replaces it, so a pack can override a default.
    param($Config, [string]$Root)
    if (-not $Config.PSObject.Properties['software']) { Set-Prop $Config 'software' ([pscustomobject]@{}) }
    if (-not $Config.PSObject.Properties['category_titles']) { Set-Prop $Config 'category_titles' ([pscustomobject]@{}) }
    $packDir = Join-Path $Root 'Packs'
    if (Test-Path $packDir) {
        foreach ($f in @(Get-ChildItem -Path $packDir -Filter '*.json' | Where-Object { $_.Name -notlike '_*' } | Sort-Object Name)) {
            try { $pack = Get-Content -Path $f.FullName -Raw | ConvertFrom-Json } catch { throw "pack $($f.Name) is not valid JSON: $($_.Exception.Message)" }
            $cat = [string](Get-Opt $pack 'category' '')
            if (-not $cat) { throw "pack $($f.Name) has no 'category'" }
            $list = New-Object System.Collections.ArrayList
            foreach ($p in @(Get-Opt $Config.software $cat @()) + @(Get-Opt $pack 'packages' @())) {
                for ($i = $list.Count - 1; $i -ge 0; $i--) { if ($list[$i].id -eq $p.id) { $list.RemoveAt($i) } }
                [void]$list.Add($p)
            }
            Set-Prop $Config.software $cat @($list)
            $title = [string](Get-Opt $pack 'title' '')
            if ($title) { Set-Prop $Config.category_titles $cat $title }
        }
    }
    $profDir = Join-Path $Root 'Profiles'
    $profiles = New-Object System.Collections.ArrayList
    foreach ($p in @(Get-Opt $Config 'profiles' @())) { [void]$profiles.Add($p) }
    if (Test-Path $profDir) {
        foreach ($f in @(Get-ChildItem -Path $profDir -Filter '*.json' | Where-Object { $_.Name -notlike '_*' } | Sort-Object Name)) {
            try { $p = Get-Content -Path $f.FullName -Raw | ConvertFrom-Json } catch { throw "profile $($f.Name) is not valid JSON: $($_.Exception.Message)" }
            if (-not (Get-Opt $p 'name' '')) { throw "profile $($f.Name) has no 'name'" }
            if (Get-Opt $p 'record' '') { $p = Resolve-RecordProfile $Config $p $profDir }
            [void]$profiles.Add($p)
        }
    }
    Set-Prop $Config 'profiles' @($profiles)
}

function Get-DefaultProfile {
    # The profile named by "default_profile" in the config (a machine preset sets it), or $null.
    param($Config)
    $n = [string](Get-Opt $Config 'default_profile' '')
    if (-not $n) { return $null }
    return @(Get-Opt $Config 'profiles' @() | Where-Object { [string]$_.name -eq $n })[0]
}

function Use-DefaultProfile {
    # Without the wizard (a Run script, the engine on its own) the default profile ticks exactly its packages: every catalog package
    # gets "enabled" true or false, so the tiers no longer decide. Returns the profile's name, or $null when there is none.
    param($Config)
    $prof = Get-DefaultProfile $Config
    if (-not $prof) { return $null }
    $ids = @($prof.packages)
    foreach ($cat in @($Config.software.PSObject.Properties)) {
        foreach ($p in @($cat.Value)) { Set-Prop $p 'enabled' ($ids -contains [string](Get-Opt $p 'key' $p.id)) }
    }
    Set-Prop $Config 'profile' ([string]$prof.name)
    return [string]$prof.name
}

function Get-CatalogKeys {
    param($Config)
    return @(foreach ($cat in @($Config.software.PSObject.Properties)) { foreach ($p in @($cat.Value)) { [string](Get-Opt $p 'key' $p.id) } })
}

function Add-RecordExtras {
    # The extras of a record (programs with a pinget/winget id and no catalog entry) join the catalog in their own category, unticked
    # ("enabled": false): only a profile that names them ticks them. An extra already there (same key) is not added twice.
    param($Config, [object[]]$Extras)
    if (@($Extras).Count -eq 0) { return }
    $have = @(Get-CatalogKeys $Config)
    $list = New-Object System.Collections.ArrayList
    foreach ($p in @(Get-Opt $Config.software 'from_record' @())) { [void]$list.Add($p) }
    foreach ($e in @($Extras)) {
        $k = [string](Get-Opt $e 'key' $e.id)
        if ($have -contains $k) { continue }
        $q = $e | Select-Object *
        Set-Prop $q 'enabled' $false
        Set-Prop $q 'timeout_minutes' 20   # nothing is known about its size (the Unity editor is several GB): more than the usual 5 minutes
        [void]$list.Add($q); $have += $k
    }
    Set-Prop $Config.software 'from_record' @($list)
    if (-not $Config.PSObject.Properties['category_titles']) { Set-Prop $Config 'category_titles' ([pscustomobject]@{}) }
    Set-Prop $Config.category_titles 'from_record' 'From the record (not in the catalog)'
}

function Resolve-RecordProfile {
    # A profile file that points at a list of what a PC had: { "name": "Example PC", "record": "Records\\EXAMPLE-PC-2026-12-06.json",
    # "add": [ keys ticked as well ], "skip": { "<catalog key or winget id>": "why not" } }. The list is an App Transfer list
    # (format 1, docs\app-transfer-handoff.md) and is read by App Transfer's own reader (Read-AppTransferHandoff, Get-AppTransferPlan):
    # the catalogue programs it ticks become the profile's packages, the ones it leaves unticked are "guesses" (unticked), its
    # programs outside the catalogue join the catalog in their own category (Add-RecordExtras; ticked), and its not_matched
    # rows and the skipped ones stay on the profile as "by hand" for the end report. A missing list leaves the profile with its
    # "add" list only and says why in "record_problem" (the wizard shows it).
    param($Config, $Profile, [string]$ProfDir)
    if (-not (Get-Command Get-AppTransferPlan -ErrorAction SilentlyContinue)) { . (Join-Path (Split-Path $ProfDir) 'AppTransfer-Lib.ps1') }
    $rel = [string]$Profile.record
    $path = $(if ([IO.Path]::IsPathRooted($rel)) { $rel } else { Join-Path $ProfDir $rel })
    $add = @(Get-Opt $Profile 'add' @())
    $settings = Get-Opt $Config 'settings' $null
    if (-not (Test-Path -LiteralPath $path)) {
        Set-Prop $Profile 'packages' @($add)
        Set-Prop $Profile 'record_problem' "the list $rel is not there (an App Transfer list, format 1)"
        return $Profile
    }
    $h = Read-AppTransferHandoff $path
    if (-not $h.Ok) { throw "record $rel (profile $($Profile.name)): $($h.Problem)" }
    $skip = @{}
    $sk = Get-Opt $Profile 'skip' $null
    if ($sk) { foreach ($pr in $sk.PSObject.Properties) { $skip[$pr.Name] = [string]$pr.Value } }
    $plan = Get-AppTransferPlan $h $Config
    $tickExtras = [bool](Get-Opt $settings 'record_tick_extras' $true)
    $tickGuesses = [bool](Get-Opt $settings 'record_tick_guesses' $false)
    $pk = New-Object System.Collections.ArrayList; $gs = New-Object System.Collections.ArrayList
    $ex = New-Object System.Collections.ArrayList; $bh = New-Object System.Collections.ArrayList
    foreach ($c in $plan.Catalog) {
        if ($skip.ContainsKey($c.Key)) { [void]$bh.Add([pscustomobject]@{ name = $c.Name; version = $c.Was; publisher = ''; note = $skip[$c.Key] }); continue }
        if ($c.Ticked -or $tickGuesses) { if ($pk -notcontains $c.Key) { [void]$pk.Add($c.Key) } }
        else { [void]$gs.Add($c.Key) }
    }
    foreach ($x in $plan.Extra) {
        if ($skip.ContainsKey([string]$x.id)) { [void]$bh.Add([pscustomobject]@{ name = $x.name; version = $x.was; publisher = ''; note = $skip[[string]$x.id] }); continue }
        if ($x.problem) { [void]$bh.Add([pscustomobject]@{ name = $x.name; version = $x.was; publisher = ''; note = $x.problem }); continue }
        # in the catalog form: id = key (the wizard and the profiles tick by it), the package id in sources (pinget for a
        # winget/pinget id), so the wizard's dropdown and the engine find it like any pack entry
        $q = ConvertTo-HandoffPackage $x
        $mgr = $(if (@('winget', 'pinget') -contains [string]$x.manager) { 'pinget' } else { [string]$x.manager })
        $src = [pscustomobject]@{}
        foreach ($sp in @((Get-Opt $q 'sources' ([pscustomobject]@{})).PSObject.Properties)) { Set-Prop $src $sp.Name $sp.Value }
        Set-Prop $src $mgr ([string]$x.id)
        $q.manager = $mgr; $q.id = [string]$q.key
        Set-Prop $q 'sources' $src
        foreach ($n in 'desc', 'license', 'genre') { Set-Prop $q $n '' }
        $q.desc = ('From the record: ' + $x.name + ' ' + $x.was).Trim()
        $q.genre = 'From the record'
        [void]$ex.Add($q)
        if ($tickExtras -and ($x.ticked -or $tickGuesses)) { [void]$pk.Add([string]$q.key) }
    }
    foreach ($n in $plan.NotMatched) { [void]$bh.Add([pscustomobject]@{ name = [string]$n.name; version = [string](Get-Opt $n 'was' ''); publisher = [string](Get-Opt $n 'publisher' ''); note = [string](Get-Opt $n 'note' '') }) }
    Add-RecordExtras $Config @($ex)
    foreach ($k in $add) { if ($k -and $pk -notcontains $k) { [void]$pk.Add($k) } }
    Set-Prop $Profile 'packages' @($pk)
    Set-Prop $Profile 'guesses' @($gs)
    Set-Prop $Profile 'by_hand' @($bh)
    Set-Prop $Profile 'unknown_keys' @($plan.Skipped)
    Set-Prop $Profile 'record' ([pscustomobject]@{ computer = $plan.FromPc; date = [string](Get-Opt $h.Data 'read_on' ''); windows = [string](Get-Opt $h.Data 'windows' '') })
    Set-Prop $Profile 'record_path' $path
    return $Profile
}

function New-AccountPictureFiles {
    # Square-crops an image around its centre and writes the sizes Windows keeps for an account picture.
    # Returns size -> file path. No registry or account access, so it can be tested anywhere.
    param([string]$Source, [string]$OutDir)
    Add-Type -AssemblyName System.Drawing
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $img = [System.Drawing.Image]::FromFile($Source)
    $files = [ordered]@{}
    try {
        $side = [Math]::Min($img.Width, $img.Height)
        $srcRect = New-Object System.Drawing.Rectangle([int](($img.Width - $side) / 2), [int](($img.Height - $side) / 2), $side, $side)
        foreach ($size in 32, 40, 48, 96, 192, 208, 240, 448) {
            $bmp = New-Object System.Drawing.Bitmap($size, $size)
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            try {
                $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                $g.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                $g.DrawImage($img, (New-Object System.Drawing.Rectangle(0, 0, $size, $size)), $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
            } finally { $g.Dispose() }
            $file = Join-Path $OutDir ('Image{0}.png' -f $size)
            $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
            $bmp.Dispose()
            $files[[string]$size] = $file   # string keys: an int key on an ordered dictionary means "position"
        }
    } finally { $img.Dispose() }
    return $files
}

# IANA time zone (what IP lookups return) -> Windows zone id. Common zones only; others fall back to the UTC offset.
$script:IanaToWindows = @{
    'Europe/Oslo' = 'W. Europe Standard Time'; 'Europe/Stockholm' = 'W. Europe Standard Time'; 'Europe/Berlin' = 'W. Europe Standard Time'
    'Europe/Amsterdam' = 'W. Europe Standard Time'; 'Europe/Rome' = 'W. Europe Standard Time'; 'Europe/Vienna' = 'W. Europe Standard Time'
    'Europe/Zurich' = 'W. Europe Standard Time'; 'Europe/Copenhagen' = 'Romance Standard Time'; 'Europe/Paris' = 'Romance Standard Time'
    'Europe/Madrid' = 'Romance Standard Time'; 'Europe/Brussels' = 'Romance Standard Time'; 'Europe/Prague' = 'Central Europe Standard Time'
    'Europe/Budapest' = 'Central Europe Standard Time'; 'Europe/Belgrade' = 'Central Europe Standard Time'; 'Europe/Warsaw' = 'Central European Standard Time'
    'Europe/London' = 'GMT Standard Time'; 'Europe/Dublin' = 'GMT Standard Time'; 'Europe/Lisbon' = 'GMT Standard Time'
    'Atlantic/Reykjavik' = 'Greenwich Standard Time'; 'Europe/Helsinki' = 'FLE Standard Time'; 'Europe/Kiev' = 'FLE Standard Time'
    'Europe/Kyiv' = 'FLE Standard Time'; 'Europe/Riga' = 'FLE Standard Time'; 'Europe/Tallinn' = 'FLE Standard Time'
    'Europe/Vilnius' = 'FLE Standard Time'; 'Europe/Athens' = 'GTB Standard Time'; 'Europe/Bucharest' = 'GTB Standard Time'
    'Europe/Istanbul' = 'Turkey Standard Time'; 'Europe/Moscow' = 'Russian Standard Time'
    'America/New_York' = 'Eastern Standard Time'; 'America/Toronto' = 'Eastern Standard Time'; 'America/Chicago' = 'Central Standard Time'
    'America/Denver' = 'Mountain Standard Time'; 'America/Phoenix' = 'US Mountain Standard Time'; 'America/Los_Angeles' = 'Pacific Standard Time'
    'America/Vancouver' = 'Pacific Standard Time'; 'America/Anchorage' = 'Alaskan Standard Time'; 'America/Mexico_City' = 'Central Standard Time (Mexico)'
    'America/Sao_Paulo' = 'E. South America Standard Time'; 'America/Argentina/Buenos_Aires' = 'Argentina Standard Time'
    'Asia/Tokyo' = 'Tokyo Standard Time'; 'Asia/Seoul' = 'Korea Standard Time'; 'Asia/Shanghai' = 'China Standard Time'
    'Asia/Hong_Kong' = 'China Standard Time'; 'Asia/Singapore' = 'Singapore Standard Time'; 'Asia/Kolkata' = 'India Standard Time'
    'Asia/Dubai' = 'Arabian Standard Time'; 'Asia/Bangkok' = 'SE Asia Standard Time'; 'Asia/Jakarta' = 'SE Asia Standard Time'
    'Australia/Sydney' = 'AUS Eastern Standard Time'; 'Australia/Melbourne' = 'AUS Eastern Standard Time'; 'Australia/Brisbane' = 'E. Australia Standard Time'
    'Australia/Perth' = 'W. Australia Standard Time'; 'Pacific/Auckland' = 'New Zealand Standard Time'
    'Africa/Johannesburg' = 'South Africa Standard Time'; 'Africa/Cairo' = 'Egypt Standard Time'
    'Africa/Lagos' = 'W. Central Africa Standard Time'; 'Africa/Nairobi' = 'E. Africa Standard Time'
}

function Get-WindowsTimeZoneId {
    # Windows zone id for an IANA name, or $null when it is not in the table.
    param([string]$Iana)
    if ($script:IanaToWindows.ContainsKey($Iana)) { return $script:IanaToWindows[$Iana] }
    return $null
}

function Find-Pinget {
    # pinget.exe on the stick: <Deploy or runner folder>\Pinget\pinget.exe, put there by Tools\Download-Pinget.ps1. W11PPI_PINGET
    # names another file (the tests use a stand-in). Never PATH: what runs as administrator comes from our own folder or the pinned
    # download (Initialize-Pinget checks the signature either way). $null = not on the stick.
    param([string]$Root = $DeployRoot)
    if ($env:W11PPI_PINGET) { if (Test-Path -LiteralPath $env:W11PPI_PINGET -PathType Leaf) { return $env:W11PPI_PINGET } else { return $null } }
    if (-not $Root) { return $null }
    $p = Join-Path $Root 'Pinget\pinget.exe'
    if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    return $null
}

function Set-Prop {
    # Set a property on a PSCustomObject from ConvertFrom-Json, creating it when missing.
    param($Object, [string]$Name, $Value)
    if ($Object.PSObject.Properties[$Name]) { $Object.$Name = $Value }
    else { Add-Member -InputObject $Object -MemberType NoteProperty -Name $Name -Value $Value }
}
