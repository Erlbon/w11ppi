# AppTransfer-Lib.ps1 - App Transfer hand-offs: find them on the stick, read them, turn them into packages, write "used on" back.
# The format is the spec docs\app-transfer-handoff.md (format 1): IanitorPE's App Transfer writes a hand-off,
# W11PPI's wizard, its engine and the runner (Install-Programs.ps1) read it. Dot-sourced after Common.ps1 by Start-Wizard.ps1,
# Start-Deploy.ps1, Install-Programs.ps1 and the run scripts. Only function definitions here. Keep this file ASCII only.
#
# A hand-off is one folder:  <stick>\w11ppi\app-transfer\<PC>-<yyyy-MM-dd>[-<n>]\
#     <PC>-<date>.json            the list (read here)
#     <PC>-<date>.winget.json     the same programs in winget's import format (not read by W11PPI)
#     installers\<file>           installer files picked in the PE
#     Install these programs.cmd  starts the runner

$script:AppTransferFormat = 1          # the newest format this code reads
# "winget" and "pinget" are the same ids (pinget installs winget's catalogue); the engine installs both through pinget
$script:AppTransferManagers = @('choco', 'winget', 'pinget', 'scoop', 'local')

function Test-AppTransferDrive {
    # A drive whose hand-offs are read: a W11PPI drive (Test-W11ppiDrive) or an IanitorPE stick (\ianitorpe\stick.id). The same rule
    # as for SDI: a hand-off can name installers that run as administrator, so a random stick or old disk never gets a say.
    param([string]$Root)
    if (Test-W11ppiDrive $Root) { return $true }
    return (Test-Path -LiteralPath (Join-Path $Root 'ianitorpe\stick.id') -PathType Leaf)
}

function Get-AppTransferRoots {
    # The drives to look on: every ready fixed, removable or optical drive. W11PPI_HANDOFF_ROOTS (folders separated by ;) replaces
    # the list for the tests; the drive mark is still required there.
    if ($env:W11PPI_HANDOFF_ROOTS) { return @($env:W11PPI_HANDOFF_ROOTS -split ';' | Where-Object { $_ }) }
    return @([IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and @('Fixed', 'Removable', 'CDRom') -contains [string]$_.DriveType } | ForEach-Object { $_.RootDirectory.FullName })
}

function Read-AppTransferHandoff {
    # Reads one list file. Never throws. Returns Path, Folder, FolderName, Data (the parsed JSON or $null), Ok, Problem, Unused.
    # Unknown fields are kept and ignored. A format above the one this code knows is refused as a whole (the spec: say so, use nothing).
    param([string]$Path)
    $r = [pscustomobject]@{ Path = $Path; Folder = (Split-Path $Path); FolderName = (Split-Path (Split-Path $Path) -Leaf); Data = $null; Ok = $false; Problem = ''; Unused = $false; FromPc = '' }
    try { $d = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json }
    catch { $r.Problem = "not a readable App Transfer list ($($_.Exception.Message))"; return $r }
    if ($null -eq $d -or -not $d.PSObject.Properties['format']) { $r.Problem = 'not an App Transfer list (it has no "format")'; return $r }
    $f = 0
    if (-not [int]::TryParse([string]$d.format, [ref]$f) -or $f -lt 1) { $r.Problem = "unknown format '$($d.format)'"; return $r }
    if ($f -gt $script:AppTransferFormat) { $r.Problem = "made by a newer App Transfer (format $f); this W11PPI reads format $($script:AppTransferFormat) only, so nothing from it is used"; return $r }
    $r.Data = $d
    $r.FromPc = [string](Get-Opt $d 'from_pc' $r.FolderName)
    $r.Unused = (@(Get-Opt $d 'used_on' @() | Where-Object { $_ }).Count -eq 0)
    $r.Ok = $true
    return $r
}

function Test-AppTransferListName {
    # $true for a program list's file name: a *.json that is not the winget import file (*.winget.json) or the user data list
    # (*.data.json, section 9 of the spec)
    param([string]$Name)
    return ($Name -like '*.json' -and $Name -notlike '*.winget.json' -and $Name -notlike '*.data.json')
}

function Get-AppTransferDataList {
    # The user data list beside a program list (<PC>-<date>.data.json, spec section 9), read. Returns Path and Data, or $null when
    # the folder has none or it cannot be read or is of a newer data_format (then Problem says so).
    param([string]$Folder)
    if (-not $Folder -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $null }
    $f = @(Get-ChildItem -LiteralPath $Folder -Filter '*.data.json' -File -ErrorAction SilentlyContinue | Sort-Object Name)[0]
    if (-not $f) { return $null }
    $r = [pscustomobject]@{ Path = $f.FullName; Data = $null; Problem = '' }
    try { $d = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $r.Problem = "the file list $($f.Name) cannot be read: $($_.Exception.Message)"; return $r }
    $v = 0
    if (-not [int]::TryParse([string](Get-Opt $d 'data_format' ''), [ref]$v) -or $v -lt 1) { $r.Problem = "$($f.Name) is not a user data list (no data_format)"; return $r }
    if ($v -gt 1) { $r.Problem = "$($f.Name) was made by a newer W11PPI (data_format $v): its files are not used"; return $r }
    $r.Data = $d
    return $r
}

function Find-AppTransferHandoffs {
    # Every \w11ppi\app-transfer\*\*.json on the drives (except the *.winget.json import files), read. -Roots replaces the drive list.
    # Returns the hand-offs, newest folder name last; each one as Read-AppTransferHandoff returns it, plus Root.
    param([string[]]$Roots = $null)
    if ($null -eq $Roots) { $Roots = @(Get-AppTransferRoots) }
    $out = New-Object System.Collections.ArrayList
    foreach ($r in $Roots) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        if (-not (Test-AppTransferDrive $r)) { continue }
        $base = Join-Path $r 'w11ppi\app-transfer'
        if (-not (Test-Path -LiteralPath $base)) { continue }
        foreach ($dir in @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
            foreach ($f in @(Get-ChildItem -LiteralPath $dir.FullName -Filter '*.json' -File -ErrorAction SilentlyContinue | Where-Object { Test-AppTransferListName $_.Name } | Sort-Object Name)) {
                $h = Read-AppTransferHandoff $f.FullName
                Add-Member -InputObject $h -NotePropertyName Root -NotePropertyValue $r -Force
                [void]$out.Add($h)
            }
        }
    }
    return @($out)
}

function Select-AppTransferHandoff {
    # What the wizard (and a Presets\default run) does with what was found:
    #   Mode 'apply'  exactly one readable, unused hand-off: Handoff is it
    #   Mode 'ask'    two or more unused: Choices lists them (the wizard asks which one, or none; a run script uses none)
    #   Mode 'none'   no unused one (used ones are opened only on purpose)
    # Problems: one line per list that could not be used (a newer format, a broken file).
    param([object[]]$Found)
    $ok = @($Found | Where-Object { $_.Ok })
    $unused = @($ok | Where-Object { $_.Unused })
    $problems = @($Found | Where-Object { -not $_.Ok } | ForEach-Object { '{0}: {1}' -f $_.FolderName, $_.Problem })
    $mode = $(if ($unused.Count -eq 1) { 'apply' } elseif ($unused.Count -gt 1) { 'ask' } else { 'none' })
    return [pscustomobject]@{ Mode = $mode; Handoff = $(if ($unused.Count -eq 1) { $unused[0] } else { $null }); Choices = $unused; Used = @($ok | Where-Object { -not $_.Unused }); Problems = $problems }
}

function Resolve-HandoffLocalPath {
    # A "local" id is relative to the hand-off folder. Returns the full path, or $null when the id is rooted or climbs out of the
    # folder (..): such a list could make W11PPI run any file on the PC as administrator.
    param([string]$Folder, [string]$Id)
    if (-not $Id -or [IO.Path]::IsPathRooted($Id)) { return $null }
    try {
        $base = [IO.Path]::GetFullPath($Folder).TrimEnd('\') + '\'
        $full = [IO.Path]::GetFullPath((Join-Path $Folder $Id))
    } catch { return $null }
    if (-not $full.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { return $null }
    return $full
}

function Find-CatalogPackage {
    # The catalogue package a hand-off entry stands for: same manager and id, or the id under that manager in its "sources"
    # (App Transfer writes the catalogue's own manager and id; the sources match covers a list made from an older catalogue).
    # The catalogue's packs are manager "pinget" with the id in sources.pinget; a hand-off's "winget" id finds them through
    # Get-SourceId, which treats winget and pinget as the same ids. A hand-off's "choco" id finds sources.choco the same way.
    param($Config, [string]$Manager, [string]$Id)
    if (-not $Id -or $Manager -eq 'local') { return $null }
    $soft = Get-Opt $Config 'software' $null
    if ($null -eq $soft) { return $null }
    foreach ($cat in $soft.PSObject.Properties) {
        if ($cat.Name -eq 'app_transfer') { continue }
        foreach ($p in @($cat.Value)) {
            if ($null -eq $p) { continue }
            if (([string]$p.manager -eq $Manager -and [string]$p.id -eq $Id) -or ([string](Get-SourceId $p $Manager) -eq $Id)) { return $p }
        }
    }
    return $null
}

function Get-AppTransferPlan {
    # Turns a read hand-off into what W11PPI shows and installs. Does not touch the screen or the disk. Returns:
    #   FromPc, ManagedBy, Folder, Path
    #   Catalog      catalogue packages the list ticks (Key = the catalogue id, Ticked, Entry)
    #   Extra        packages not in the catalogue, in pack form: manager, id, name, key, was, user, match, ticked, args,
    #                interactive, sources, from_handoff; a local one has its full path as id, or Problem when the file is
    #                missing or outside the folder
    #   Organisation the organisation's programs (shown, never installed by default)
    #   NotMatched   no package found in the PE (searched online by W11PPI, then "install by hand")
    #   NotMoved     runtimes, drivers, maker's tools (shown folded, never installed)
    #   Skipped      entries this code cannot use (unknown manager, no id), one line each
    param($Handoff, $Config = $null)
    $d = $Handoff.Data
    $plan = [pscustomobject]@{
        FromPc = [string]$Handoff.FromPc; ManagedBy = [string](Get-Opt $d 'managed_by' ''); Folder = $Handoff.Folder; Path = $Handoff.Path
        Catalog = (New-Object System.Collections.ArrayList); Extra = (New-Object System.Collections.ArrayList)
        Organisation = @(Get-Opt $d 'organisation' @() | Where-Object { $_ }); NotMatched = @(Get-Opt $d 'not_matched' @() | Where-Object { $_ })
        NotMoved = @(Get-Opt $d 'not_moved' @() | Where-Object { $_ }); Skipped = (New-Object System.Collections.ArrayList)
        Users = @(Get-Opt $d 'users' @() | Where-Object { $_ })    # the old PC's accounts (Read this PC); lists without them have none
        DataList = (Get-AppTransferDataList $Handoff.Folder)        # the users' files beside the list (spec section 9), or $null
    }
    foreach ($u in $plan.Users) {
        # an account picture copied beside the list (users\<name>.jpg): its full path, or '' when it is missing or outside the folder
        $pic = [string](Get-Opt $u 'picture' '')
        $full = $(if ($pic) { Resolve-HandoffLocalPath $Handoff.Folder $pic } else { $null })
        Add-Member -InputObject $u -NotePropertyName picture_path -NotePropertyValue $(if ($full -and (Test-Path -LiteralPath $full -PathType Leaf)) { $full } else { '' }) -Force
    }
    $seen = @{}
    foreach ($p in @(Get-Opt $d 'packages' @())) {
        if ($null -eq $p) { continue }
        $m = ([string](Get-Opt $p 'manager' '')).ToLower()
        $id = [string](Get-Opt $p 'id' '')
        $name = [string](Get-Opt $p 'name' $id)
        if ($script:AppTransferManagers -notcontains $m -or -not $id) { [void]$plan.Skipped.Add(('{0}: unknown method "{1}" or no id' -f $name, $m)); continue }
        $ticked = ((Get-Opt $p 'ticked' $false) -eq $true)
        $cat = $(if ($Config) { Find-CatalogPackage $Config $m $id } else { $null })
        if ($cat) {
            $k = [string](Get-Opt $cat 'key' $cat.id)
            if ($seen.ContainsKey("cat:$k")) { continue }
            $seen["cat:$k"] = $true
            [void]$plan.Catalog.Add([pscustomobject]@{ Key = $k; Ticked = $ticked; Name = $name; Was = [string](Get-Opt $p 'was' ''); Entry = $cat })
            continue
        }
        $key = 'at-' + $m + '-' + ($id -replace '[^A-Za-z0-9._-]', '_')
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $x = [pscustomobject]@{
            manager = $m; id = $id; name = $name; key = $key; was = [string](Get-Opt $p 'was' ''); user = Get-Opt $p 'user' $null
            match = [string](Get-Opt $p 'match' ''); ticked = $ticked; interactive = ((Get-Opt $p 'interactive' $false) -eq $true)
            from_handoff = $true; problem = ''
        }
        $src = Get-Opt $p 'sources' $null
        if ($src -and @($src.PSObject.Properties).Count) { Add-Member -InputObject $x -NotePropertyName sources -NotePropertyValue $src }
        if ($m -eq 'local') {
            Add-Member -InputObject $x -NotePropertyName args -NotePropertyValue ([string](Get-Opt $p 'args' ''))
            $full = Resolve-HandoffLocalPath $Handoff.Folder $id
            if (-not $full) { $x.problem = "the installer path '$id' is not inside the hand-off folder: not used"; $x.ticked = $false }
            elseif (-not (Test-Path -LiteralPath $full -PathType Leaf)) { $x.problem = "installer not found: $id"; $x.ticked = $false }
            else { $x.id = $full }
            if ($x.interactive) { Add-Member -InputObject $x -NotePropertyName timeout_minutes -NotePropertyValue 30 }   # someone clicks through it
        }
        [void]$plan.Extra.Add($x)
    }
    return $plan
}

function Get-AppTransferTickedCount {
    # "14 programs from OLDPC are ticked": the catalogue programs the list ticks plus its own ticked programs
    param($Plan)
    return (@($Plan.Catalog | Where-Object { $_.Ticked }).Count + @($Plan.Extra | Where-Object { $_.ticked -and -not $_.problem }).Count)
}

function ConvertTo-HandoffPackage {
    # A hand-off program as the engine installs it (the pack form the wizard writes into config.chosen.json)
    param($X)
    $o = [pscustomobject]@{ manager = $X.manager; id = $X.id; name = $X.name; key = $X.key; from_handoff = $true }
    foreach ($extra in 'args', 'interactive', 'timeout_minutes', 'sources', 'was') {
        $v = Get-Opt $X $extra $null
        if ($null -ne $v -and -not ($v -is [bool] -and -not $v)) { Set-Prop $o $extra $v }
    }
    return $o
}

function New-AppTransferInfo {
    # The "app_transfer" block of a chosen config: where the list came from (to write "used on" back), and what the engine reports
    # at the end ("install by hand", the organisation's programs).
    param($Plan, [string[]]$StillUnmatched = $null)
    $nm = $(if ($null -ne $StillUnmatched) { @($StillUnmatched) } else { @($Plan.NotMatched | ForEach-Object { [string]$_.name }) })
    return [pscustomobject]@{
        handoff = $Plan.Path; folder = (Split-Path $Plan.Folder -Leaf); file = (Split-Path $Plan.Path -Leaf); from_pc = $Plan.FromPc
        managed_by = $Plan.ManagedBy; by_hand = @($nm | Where-Object { $_ }); organisation = @($Plan.Organisation | ForEach-Object { [string]$_.name })
    }
}

function Copy-HandoffInstallers {
    # The hand-off's local installers, copied into the work folder so the install does not depend on the stick still being
    # there after a restart. Changes the packages' ids to the copies. Returns the folder it copied to ($null when nothing was copied).
    param([object[]]$Packages, [string]$SourceFolder, [string]$WorkDir)
    $locals = @($Packages | Where-Object { $_.manager -eq 'local' -and (Get-Opt $_ 'from_handoff' $false) })
    if ($locals.Count -eq 0) { return $null }
    $dest = Join-Path $WorkDir 'app-transfer'
    $srcBase = [IO.Path]::GetFullPath($SourceFolder).TrimEnd('\') + '\'
    foreach ($p in $locals) {
        $full = [IO.Path]::GetFullPath([string]$p.id)
        if (-not $full.StartsWith($srcBase, [StringComparison]::OrdinalIgnoreCase)) { continue }   # a file picked in the wizard stays where it is
        $to = Join-Path $dest $full.Substring($srcBase.Length)
        New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
        Copy-Item -LiteralPath $full -Destination $to -Force
        $p.id = $to
    }
    return $dest
}

function New-AppTransferUserData {
    # The "user_data" block of a config for a run without the wizard (the wizard writes its own, New-UserDataInfo): the old PC's files
    # go to the new account of the same name (or the one the wizard made from that old user, "from_old"). $null when the list has no
    # files that can be used. Left = the old users whose files no account receives.
    param($Plan, [object[]]$Users)
    $dl = $Plan.DataList
    if (-not $dl -or -not $dl.Data -or $dl.Problem) { return $null }
    $map = @(); $left = @()
    foreach ($o in @(Get-Opt $dl.Data 'users' @() | Where-Object { $_ } | ForEach-Object { [string]$_.name })) {
        $to = @(@($Users | Where-Object { $_ -and [string](Get-Opt $_ 'from_old' '') -eq $o }) + @($Users | Where-Object { $_ -and -not (Get-Opt $_ 'from_old' '') -and [string]$_.name -eq $o }))[0]
        if ($to) { $map += [pscustomobject]@{ from = $o; to = [string]$to.name } } else { $left += $o }
    }
    return [pscustomobject]@{ list = $dl.Path; folder = (Split-Path $Plan.Folder -Leaf); file = (Split-Path $dl.Path -Leaf); handoff = $Plan.Path; from_pc = $Plan.FromPc; map = $map; left = $left }
}

function Get-AppTransferUserDataLine {
    # the line about the old PC's files that a run without the wizard shows before it starts; '' when the list has none
    param($UserData, $DataList)
    if ($DataList -and $DataList.Problem) { return "WARNING: the files from the old PC are NOT moved: $($DataList.Problem)" }
    if (-not $UserData) { return '' }
    $l = $(if (@($UserData.map).Count) { "Files from $($UserData.from_pc): " + ((@($UserData.map) | ForEach-Object { $_.from + ' -> ' + $_.to }) -join ', ') + ' (moved in at each user''s first sign-in).' } else { '' })
    if (@($UserData.left).Count) { $l = ($l + "`r`nWARNING: files NOT moved, no account has that name: " + (@($UserData.left) -join ', ') + '. They stay on the stick. Cancel and use the wizard to choose who gets them.').Trim() }
    return $l
}

function Add-AppTransferToConfig {
    # A run without the wizard (a Presets\default script): the hand-off's ticked programs are added to the chosen config the way
    # the wizard adds them. A catalogue program already in the config is left as it is; one that is not is added from the catalogue
    # ($Catalog: a config with Packs\ imported); the others go into software.app_transfer. Sets config.app_transfer,
    # and config.user_data when the list has the users' files.
    # Returns how many programs were added.
    param($Config, $Handoff, $Catalog, [string]$WorkDir = '')
    $plan = Get-AppTransferPlan $Handoff $Catalog
    if (-not $Config.PSObject.Properties['software']) { Set-Prop $Config 'software' ([pscustomobject]@{}) }
    $have = @{}
    foreach ($cat in $Config.software.PSObject.Properties) { foreach ($p in @($cat.Value)) { if ($p) { $have[[string](Get-Opt $p 'key' $p.id)] = $true; $have[[string]$p.id] = $true } } }
    $add = New-Object System.Collections.ArrayList
    $n = 0
    foreach ($c in @($plan.Catalog | Where-Object { $_.Ticked })) {
        if ($have.ContainsKey($c.Key)) { continue }
        $e = $c.Entry
        $o = [pscustomobject]@{ manager = [string]$e.manager; id = [string]$e.id; name = [string](Get-Opt $e 'name' $e.id); key = $c.Key }
        foreach ($extra in 'depends_on', 'params', 'args', 'post', 'timeout_minutes', 'sources') { $v = Get-Opt $e $extra $null; if ($null -ne $v) { Set-Prop $o $extra $v } }
        [void]$add.Add($o); $n++
    }
    foreach ($x in @($plan.Extra | Where-Object { $_.ticked -and -not $_.problem })) { [void]$add.Add((ConvertTo-HandoffPackage $x)); $n++ }
    $pk = @($add)
    if ($WorkDir) { [void](Copy-HandoffInstallers $pk $plan.Folder $WorkDir) }
    Set-Prop $Config.software 'app_transfer' (@(Get-Opt $Config.software 'app_transfer' @()) + $pk)
    Set-Prop $Config 'app_transfer' (New-AppTransferInfo $plan)
    $ud = New-AppTransferUserData $plan @(Get-Opt $Config 'users' @())
    if ($ud) { Set-Prop $Config 'user_data' $ud }
    return $n
}

function Add-AppTransferUse {
    # Appends { pc, date, by } to "used_on" in the list file and writes it back, UTF-8 without BOM, every other field kept.
    # Returns $true when written. Throws when the file cannot be read or written.
    param([string]$Path, [string]$Pc, [ValidateSet('w11ppi', 'runner')][string]$By, [datetime]$When = (Get-Date))
    $d = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $use = [pscustomobject]@{ pc = $Pc; date = $When.ToString('s'); by = $By }
    Set-Prop $d 'used_on' (@(Get-Opt $d 'used_on' @() | Where-Object { $_ }) + $use)
    [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $d -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    return $true
}

function Find-AppTransferFile {
    # The list file again, at the end of a deploy: at the path it had, else by its folder and file name on the drives (a restart can
    # give the stick another letter). $null when the stick is gone.
    param($Info, [string[]]$Roots = $null)
    $p = [string](Get-Opt $Info 'handoff' '')
    if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return $p }
    if ($null -eq $Roots) { $Roots = @(Get-AppTransferRoots) }
    foreach ($r in $Roots) {
        if (-not (Test-AppTransferDrive $r)) { continue }
        $c = Join-Path $r ('w11ppi\app-transfer\{0}\{1}' -f [string]$Info.folder, [string]$Info.file)
        if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
    }
    return $null
}

function Get-RunnerCmdText {
    # "Install these programs.cmd", as App Transfer writes it into each hand-off folder (ASCII, CRLF). It starts the runner two
    # folders up (\w11ppi\runner\) with this folder; the runner asks for administrator rights itself. "%~dp0." because a path
    # ending in a backslash would escape the closing quote.
    # -Pc: "Move in from <PC>.cmd", for a folder that holds the users' files too: the same lines, only the rem line differs.
    # $Pc must be a folder-safe name (Get-ThisPcFolderName), as it goes into the file.
    param([string]$Pc = '')
    $l = @(
        '@echo off',
        $(if ($Pc) { "rem W11PPI runner: moves in the programs and files from $Pc that Read this PC put in this folder." } else { 'rem W11PPI runner: installs the programs App Transfer listed in this folder. Written by App Transfer.' }),
        'set "RUNNER=%~dp0..\..\runner\Install-Programs.ps1"',
        'if not exist "%RUNNER%" (',
        '  echo The W11PPI runner is not on this stick: \w11ppi\runner\Install-Programs.ps1 is missing.',
        '  pause',
        '  exit /b 1',
        ')',
        'powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%RUNNER%" -Handoff "%~dp0."',
        'if errorlevel 1 pause'
    )
    return (($l -join "`r`n") + "`r`n")
}

# ------------------------------------------------------------------ online search for the "no match" names

function ConvertTo-MatchName {
    # A program name made comparable: lower case, no "(x64)" or other brackets, no version numbers, no edition words, single spaces
    param([string]$Name)
    $n = $Name.ToLower() -replace '\([^)]*\)', ' ' -replace '\[[^\]]*\]', ' '
    $n = $n -replace '\b(x64|x86|64-bit|32-bit|amd64|arm64)\b', ' ' -replace '\bv?\d+(\.\d+)+\b', ' '
    return (($n -replace '[^a-z0-9]+', ' ').Trim() -replace '\s+', ' ')
}

function Invoke-CapturedProcess {
    # Runs a program with a time limit and returns ExitCode, Out (stdout), TimedOut. For the quick search calls only (installs go
    # through Invoke-WithTimeout). $Env: extra environment variables for the child.
    param([string]$File, [string[]]$ArgumentList = @(), [int]$Seconds = 30, [hashtable]$Env = @{})
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $File
    $psi.Arguments = (@($ArgumentList | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ')
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    foreach ($k in $Env.Keys) { $psi.EnvironmentVariables[$k] = [string]$Env[$k] }
    $res = [pscustomobject]@{ ExitCode = -1; Out = ''; TimedOut = $false }
    $p = [System.Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($Seconds * 1000)) { try { & taskkill.exe /PID $p.Id /T /F | Out-Null } catch { }; $res.TimedOut = $true; return $res }
    $p.WaitForExit()
    $res.ExitCode = $p.ExitCode; $res.Out = $o.Result
    return $res
}

function ConvertFrom-WingetTable {
    # winget's search table ("Name  Id  Version  Source", a line of dashes, then rows) as Name, Id, Version. The columns are found
    # from the header, as winget lines them up; rows it shortened with an ellipsis are dropped (their id would be wrong).
    param([string]$Text)
    $lines = @($Text -split "`r?`n")
    $out = @()
    for ($i = 0; $i -lt $lines.Count - 1; $i++) {
        $h = $lines[$i] -replace '^.*\r', ''   # winget draws its spinner and then a carriage return: the table starts after the last one
        if ($h -notmatch '^Name\s+Id\s+Version' -or $lines[$i + 1] -notmatch '^-{5,}') { continue }
        $cId = $h.IndexOf(' Id ') + 1; $cVer = $h.IndexOf(' Version') + 1
        for ($j = $i + 2; $j -lt $lines.Count; $j++) {
            $l = $lines[$j]
            if ($l.Length -le $cVer -or -not $l.Trim()) { continue }
            $name = $l.Substring(0, $cId).Trim(); $id = $l.Substring($cId, $cVer - $cId).Trim()
            $rest = $l.Substring($cVer).Trim() -split '\s+'
            if ($id -match [char]0x2026 -or $name -match [char]0x2026 -or $id -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*$') { continue }
            $out += [pscustomobject]@{ Name = $name; Id = $id; Version = [string]$rest[0] }
        }
        break
    }
    return $out
}

function Search-PackageOnline {
    # Looks a program name up in the winget source: Pinget's JSON output first, else winget's table. Returns Name, Id, Version per
    # hit (at most 10); an empty list when nothing answers. $Pinget / $Winget: the programs to use ($null = not there).
    param([string]$Name, [string]$Pinget = $null, [string]$Winget = $null, [int]$Seconds = 30, [hashtable]$Env = @{})
    if ($Pinget) {
        try {
            $r = Invoke-CapturedProcess $Pinget @('search', '--name', $Name, '--source', 'winget', '--count', '10', '--output', 'json', '--disable-interactivity') $Seconds $Env
            if (-not $r.TimedOut -and $r.ExitCode -eq 0 -and $r.Out.Trim()) {
                $j = $r.Out | ConvertFrom-Json
                $items = $(if ($j -is [array]) { $j } else { @(Get-Opt $j 'Matches' @()) })
                return @($items | Where-Object { $_ -and (Get-Opt $_ 'Id' '') } | ForEach-Object { [pscustomobject]@{ Name = [string](Get-Opt $_ 'Name' ''); Id = [string]$_.Id; Version = [string](Get-Opt $_ 'Version' '') } } | Select-Object -First 10)
            }
        } catch { }
    }
    if ($Winget) {
        try {
            $r = Invoke-CapturedProcess $Winget @('search', '--name', $Name, '--source', 'winget', '--count', '10', '--accept-source-agreements', '--disable-interactivity') $Seconds
            if (-not $r.TimedOut -and $r.ExitCode -eq 0) { return @(ConvertFrom-WingetTable $r.Out | Select-Object -First 10) }
        } catch { }
    }
    return @()
}

function Find-OnlineMatch {
    # The one hit whose name is the program's name (ConvertTo-MatchName on both sides), or $null. A close name is not enough: what the
    # search finds is offered unticked, but a wrong guess should not even be offered.
    param([string]$Name, [object[]]$Hits)
    $want = ConvertTo-MatchName $Name
    if (-not $want) { return $null }
    return (@($Hits | Where-Object { (ConvertTo-MatchName ([string]$_.Name)) -eq $want }) | Select-Object -First 1)
}
