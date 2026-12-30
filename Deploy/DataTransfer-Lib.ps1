# DataTransfer-Lib.ps1 - user data transfer, slice 1 (files only): find each user's folders on the old PC, measure them, copy them with
# robocopy into the hand-off folder (data\<user>\<key>\), check the copy, and on the new PC put them in a waiting folder and move them
# into place at the user's first sign-in, with a checklist page. The spec is docs\app-transfer-handoff.md, section 9; the decisions
# are in docs\user-data-transfer.md.
# Dot-sourced after Common.ps1, AppTransfer-Lib.ps1 and ThisPc-Lib.ps1 (Open-ThisPcKey, Get-ThisPcValue, Invoke-WithUserHive,
# Get-ThisPcFolderName). Move-In.ps1 dot-sources it with Common.ps1 only, so the functions that run there need nothing else.
# Only function definitions here. Keep this file ASCII only.

$script:DtDataFormat = 1
# never copied: Windows' folder look files, Office's lock files, and Outlook's .ost (only a cache of the mailbox: never moved)
$script:DtSkipFiles = @('desktop.ini', 'thumbs.db', '~$*', '*.ost')
# caches inside a program's AppData folder (caches are left out)
$script:DtCacheDirs = @('Cache', 'Caches', 'Code Cache', 'GPUCache', 'CachedData', 'Crashpad', 'DawnCache', 'ShaderCache', 'GrShaderCache', 'Service Worker', 'blob_storage', 'logs')
# the folders of the machine part of the copy: data\@pc\ (no user can be named so: Get-ThisPcNewName drops the @)
$script:DtPcFolder = '@pc'

# The user's own folders (ticked for every user), and Saved Games (ticked). Name = the value in User Shell Folders.
$script:DtShellFolders = @(
    [pscustomobject]@{ Key = 'desktop';     Label = 'Desktop';     Value = 'Desktop';                                 Default = 'Desktop';     Target = '{Desktop}' }
    [pscustomobject]@{ Key = 'documents';   Label = 'Documents';   Value = 'Personal';                                Default = 'Documents';   Target = '{Documents}' }
    [pscustomobject]@{ Key = 'pictures';    Label = 'Pictures';    Value = 'My Pictures';                             Default = 'Pictures';    Target = '{Pictures}' }
    [pscustomobject]@{ Key = 'music';       Label = 'Music';       Value = 'My Music';                                Default = 'Music';       Target = '{Music}' }
    [pscustomobject]@{ Key = 'videos';      Label = 'Videos';      Value = 'My Video';                                Default = 'Videos';      Target = '{Videos}' }
    [pscustomobject]@{ Key = 'downloads';   Label = 'Downloads';   Value = '{374DE290-123F-4565-9164-39C4925E467B}'; Default = 'Downloads';   Target = '{Downloads}' }
    [pscustomobject]@{ Key = 'favorites';   Label = 'Favorites';   Value = 'Favorites';                               Default = 'Favorites';   Target = '{Favorites}' }
    [pscustomobject]@{ Key = 'saved_games'; Label = 'Saved Games'; Value = '{4C5C32FF-BB9D-43b0-B5B4-2D72E54EAAA4}'; Default = 'Saved Games'; Target = '{SavedGames}' }
)
# folders at the top of a disk that are Windows', programs' or the maker's, never somebody's data
$script:DtSystemRootDirs = @('Windows', 'Windows.old', 'Program Files', 'Program Files (x86)', 'ProgramData', 'Users', 'Documents and Settings',
    'System Volume Information', 'Recovery', 'PerfLogs', 'Config.Msi', 'MSOCache', 'Boot', 'EFI', 'Intel', 'AMD', 'NVIDIA', 'OneDriveTemp',
    'Drivers', 'inetpub', 'ESD', 'SWSetup', 'Dell', 'HP', 'Lenovo', 'XboxGames', 'Deploy', 'w11ppi', 'ianitorpe', 'Temp', 'tmp')
# AppData (Roaming) folders that are not shown per program: Microsoft's are the known places; the browsers are slice 2
$script:DtAppDataSkip = @('Microsoft', 'Mozilla', 'Opera Software', 'Google', 'BraveSoftware', 'Vivaldi')
# folders of a user that hold keys or saved sign-ins: listed with a warning
$script:DtPrivateDirs = @('.ssh', '.gnupg', '.aws', '.azure', '.kube', '.docker', '.config', '.password-store')
# files at the top of a disk that are Windows' own
$script:DtDiskRootFiles = @('pagefile.sys', 'hiberfil.sys', 'swapfile.sys', 'DumpStack*', 'bootmgr', 'BOOTNXT', 'BOOTSECT.BAK')

# ------------------------------------------------------------------ small helpers

function Test-DtNameLike {
    # $true when the name matches one of the wildcard patterns (as robocopy's /XF, /XD and file names do; no case)
    param([string]$Name, [string[]]$Patterns)
    foreach ($p in @($Patterns)) { if ($p -and $Name -like $p) { return $true } }
    return $false
}

function Test-DtUnder {
    # $true when $Path is $Parent or inside it
    param([string]$Path, [string]$Parent)
    if (-not $Path -or -not $Parent) { return $false }
    $a = $Path.TrimEnd('\') + '\'; $b = $Parent.TrimEnd('\') + '\'
    return $a.StartsWith($b, [StringComparison]::OrdinalIgnoreCase)
}

function Format-DtSize {
    # 1536 -> "1.5 KB"; for people, not for files
    param([double]$Bytes)
    if ($Bytes -ge 1TB) { return ('{0:0.0} TB' -f ($Bytes / 1TB)) }
    if ($Bytes -ge 1GB) { return ('{0:0.0} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:0.0} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:0} KB' -f ($Bytes / 1KB)) }
    return ('{0:0} bytes' -f $Bytes)
}

function Format-DtCount {
    # 1, 'folder' -> "1 folder"; 3 -> "3 folders" (docs\STYLE.md: no "folder(s)" in text people read). $Many when the plural is not +s.
    param([int64]$Count, [string]$One, [string]$Many = '')
    if ($Count -eq 1) { return "1 $One" }
    return ('{0} {1}' -f $Count, $(if ($Many) { $Many } else { $One + 's' }))
}

function Get-DtFreeName {
    # $Name, or "$Name-2", "$Name-3" when $Taken (a hashtable: no case, as folder names) has it already; the answer goes into $Taken.
    # Two names can become the same folder name (kari and kari.CONTOSO, or two names with letters that are not A to Z).
    param([string]$Name, [hashtable]$Taken)
    $n = 1; $free = $Name
    while ($Taken.ContainsKey($free)) { $n++; $free = "$Name-$n" }
    $Taken[$free] = $true
    return $free
}

function Resolve-DtShellPath {
    # A User Shell Folders value as a path on the PC it was read on: %USERPROFILE% becomes that user's own profile folder (a value read
    # from another user's registry must not take the reader's own), other variables as this PC has them. Empty = the default folder.
    param([string]$Raw, [string]$ProfileFolder, [string]$Default)
    if (-not $Raw) { return (Join-Path $ProfileFolder $Default) }
    $p = $Raw
    $i = $p.IndexOf('%USERPROFILE%', [StringComparison]::OrdinalIgnoreCase)
    if ($i -ge 0) { $p = $p.Substring(0, $i) + $ProfileFolder.TrimEnd('\') + $p.Substring($i + 13) }
    return [Environment]::ExpandEnvironmentVariables($p)
}

function New-DtItem {
    # One line of the size view and of the .data.json: a folder (or some files of it) that can be copied
    param([string]$Key, [string]$Kind, [string]$Label, [string]$Source, [string]$Target, [bool]$Ticked, [string]$Why = '',
          [string[]]$Only = @(), [string[]]$SkipDirs = @(), [string[]]$SkipFiles = @(), [bool]$Replace = $false, [bool]$CanTick = $true)
    return [pscustomobject]@{
        key = $Key; kind = $Kind; label = $Label; source = $Source; target = $Target; ticked = $Ticked; can_tick = $CanTick; why = $Why
        only = @($Only | Where-Object { $_ }); skip_dirs = @($SkipDirs | Where-Object { $_ }); skip_files = @($SkipFiles | Where-Object { $_ }); replace = $Replace; bytes = [int64]0; files = 0; unreadable = 0
    }
}

# ------------------------------------------------------------------ the registry of one user (User Shell Folders, OneDrive, mail)

function Read-DtUserKeys {
    # From a user's registry root (HKEY_USERS\<SID>, or a loaded NTUSER.DAT): the User Shell Folders values as they are written (not
    # expanded: %USERPROFILE% must become that user's folder, not ours), the OneDrive accounts (shown, not copied) and the mail
    # accounts of Outlook's profiles (they cannot move, the checklist names them). Returns Shell (hashtable), OneDrive, Mail.
    param([Microsoft.Win32.RegistryKey]$Root)
    $r = [pscustomobject]@{ Shell = @{}; OneDrive = @(); Mail = @() }
    if ($null -eq $Root) { return $r }
    $sf = Open-ThisPcKey $Root 'Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
    if ($sf) {
        try { foreach ($n in @($sf.GetValueNames())) { try { $r.Shell[$n] = [string]$sf.GetValue($n, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } catch { } } }
        finally { $sf.Close() }
    }
    $od = Open-ThisPcKey $Root 'Software\Microsoft\OneDrive\Accounts'
    if ($od) {
        try {
            $list = New-Object System.Collections.ArrayList
            foreach ($a in @($od.GetSubKeyNames())) {
                $k = Open-ThisPcKey $od $a
                if ($null -eq $k) { continue }
                try {
                    $folder = [string](Get-ThisPcValue $k 'UserFolder' '')
                    if ($folder) { [void]$list.Add([pscustomobject]@{ account = [string](Get-ThisPcValue $k 'UserEmail' $a); folder = $folder; kind = $(if ($a -like 'Business*') { 'work' } else { 'personal' }) }) }
                } finally { $k.Close() }
            }
            $r.OneDrive = @($list)
        } finally { $od.Close() }
    }
    $mail = New-Object System.Collections.ArrayList
    foreach ($v in '16.0', '15.0') {
        $pr = Open-ThisPcKey $Root ('Software\Microsoft\Office\{0}\Outlook\Profiles' -f $v)
        if ($null -eq $pr) { continue }
        try {
            foreach ($pn in @($pr.GetSubKeyNames())) {
                $acc = Open-ThisPcKey $pr ($pn + '\9375CFF0413111d3B88A00104B2A6676')
                if ($null -eq $acc) { continue }
                try {
                    foreach ($an in @($acc.GetSubKeyNames())) {
                        $k = Open-ThisPcKey $acc $an
                        if ($null -eq $k) { continue }
                        try {
                            $raw = Get-ThisPcValue $k 'Account Name' $null
                            $name = $(if ($raw -is [byte[]]) { [Text.Encoding]::Unicode.GetString($raw).Trim([char]0).Trim() } else { [string]$raw })
                            if ($name -and -not ($mail -contains "$name (Outlook)")) { [void]$mail.Add("$name (Outlook)") }
                        } finally { $k.Close() }
                    }
                } finally { $acc.Close() }
            }
        } finally { $pr.Close() }
    }
    $r.Mail = @($mail)
    return $r
}

function Get-DtUserRegistry {
    # Read-DtUserKeys for one profile: from HKEY_USERS when the user is signed in, else the NTUSER.DAT loaded for a moment
    # (administrator rights; always unloaded, Invoke-WithUserHive). $null when it cannot be read (the default folders are used then).
    param([string]$Sid, [string]$Folder, [Microsoft.Win32.RegistryKey]$Users = $null, [switch]$NoHiveLoad)
    $own = ($null -eq $Users)
    if ($own) { $Users = [Microsoft.Win32.RegistryKey]::OpenBaseKey('Users', 'Registry64') }
    try {
        $loaded = Open-ThisPcKey $Users $Sid
        if ($loaded) { try { return (Read-DtUserKeys $loaded) } finally { $loaded.Close() } }
        $nt = Join-Path $Folder 'NTUSER.DAT'
        if ($NoHiveLoad -or -not (Test-Path -LiteralPath $nt)) { return $null }
        try { return (Invoke-WithUserHive $nt { param($root) Read-DtUserKeys $root }) } catch { return $null }
    } finally { if ($own -and $Users) { $Users.Close() } }
}

# ------------------------------------------------------------------ what is there: per user, and for the PC

function Get-DtUserItems {
    # The lines of one user: the own folders (ticked; one inside a OneDrive folder is shown with a cloud and not
    # copied), the OneDrive folders themselves (not copied), the known places (ticked), each program's AppData folder (unticked), and
    # every other folder and the loose files at the top of the profile (unticked).
    # $Registry: Read-DtUserKeys' result, or $null (then the default folders). Only folders that exist. Not measured here.
    param([string]$ProfileFolder, $Registry = $null, [string]$Pc = 'the old PC')
    $items = New-Object System.Collections.ArrayList
    $keys = @{}
    $shell = $(if ($Registry) { $Registry.Shell } else { @{} })
    $oneDrive = @($(if ($Registry) { @($Registry.OneDrive) } else { @() }) | Where-Object { $_ -and $_.folder })
    $seen = @{}
    foreach ($f in $script:DtShellFolders) {
        $path = Resolve-DtShellPath ([string]$shell[$f.Value]) $ProfileFolder $f.Default
        if (-not (Test-Path -LiteralPath $path -PathType Container)) { continue }
        $k = $path.TrimEnd('\').ToLowerInvariant()
        if ($seen.ContainsKey($k)) { continue }            # two of them in one folder (Downloads set to Documents): once
        $seen[$k] = $true
        $od = @($oneDrive | Where-Object { Test-DtUnder $path $_.folder })[0]
        if ($od) { [void]$items.Add((New-DtItem $f.Key 'onedrive' $f.Label $path $f.Target $false ('in OneDrive (' + $od.account + '): sign in to OneDrive on the new PC') -CanTick $false)); continue }
        [void]$items.Add((New-DtItem $f.Key 'folder' $f.Label $path $f.Target $true))
    }
    $n = 0
    foreach ($o in $oneDrive) {
        if (-not (Test-Path -LiteralPath $o.folder -PathType Container)) { continue }
        $n++
        [void]$items.Add((New-DtItem ('onedrive' + $(if ($n -gt 1) { "-$n" } else { '' })) 'onedrive' ('OneDrive (' + $o.account + ')') $o.folder '' $false 'OneDrive: sign in on the new PC and the files come back from the cloud' -CanTick $false))
    }
    # the known places. Documents is the old PC's real Documents (it may be elsewhere than the profile).
    $docs = Resolve-DtShellPath ([string]$shell['Personal']) $ProfileFolder 'Documents'
    $appData = Resolve-DtShellPath ([string]$shell['AppData']) $ProfileFolder 'AppData\Roaming'
    $local = Resolve-DtShellPath ([string]$shell['Local AppData']) $ProfileFolder 'AppData\Local'
    $pstDirs = @((Join-Path $local 'Microsoft\Outlook'))
    if (-not (Test-DtUnder (Join-Path $docs 'Outlook Files') $ProfileFolder) -or -not ($items | Where-Object { $_.key -eq 'documents' -and $_.kind -eq 'folder' })) { $pstDirs += (Join-Path $docs 'Outlook Files') }
    $n = 0
    foreach ($d in $pstDirs) {
        if (-not (Test-Path -LiteralPath $d -PathType Container)) { continue }
        if (-not @(Get-ChildItem -LiteralPath $d -Filter '*.pst' -File -Force -ErrorAction SilentlyContinue).Count) { continue }
        $n++
        [void]$items.Add((New-DtItem ('outlook' + $(if ($n -gt 1) { "-$n" } else { '' })) 'known' 'Outlook data files (.pst)' $d '{Documents}\Outlook Files' $true -Only @('*.pst')))
    }
    $known = @(
        @('signatures', 'Mail signatures (Outlook)', (Join-Path $appData 'Microsoft\Signatures'), '{AppData}\Microsoft\Signatures', $false, @()),
        @('templates', 'Office templates and Normal.dotm', (Join-Path $appData 'Microsoft\Templates'), '{AppData}\Microsoft\Templates', $false, @()),
        @('proofing', 'Office dictionary', (Join-Path $appData 'Microsoft\UProof'), '{AppData}\Microsoft\UProof', $false, @()),
        @('fonts', 'Fonts installed for this user', (Join-Path $local 'Microsoft\Windows\Fonts'), '{LocalAppData}\Microsoft\Windows\Fonts', $false, @()),
        @('sticky_notes', 'Sticky Notes', (Join-Path $local 'Packages\Microsoft.MicrosoftStickyNotes_8wekyb3d8bbwe\LocalState'), ('{Documents}\From ' + $Pc + '\Sticky Notes'), $false, @()),
        @('quick_access', 'Quick Access (pinned folders)', (Join-Path $appData 'Microsoft\Windows\Recent\AutomaticDestinations'), '{AppData}\Microsoft\Windows\Recent\AutomaticDestinations', $true, @('f01b4d95cf55d32a.automaticDestinations-ms'))
    )
    foreach ($k in $known) {
        if (-not (Test-Path -LiteralPath $k[2] -PathType Container)) { continue }
        if ($k[5].Count -and -not (Test-Path -LiteralPath (Join-Path $k[2] $k[5][0]) -PathType Leaf)) { continue }
        if (-not @(Get-ChildItem -LiteralPath $k[2] -Force -ErrorAction SilentlyContinue | Select-Object -First 1).Count) { continue }
        [void]$items.Add((New-DtItem $k[0] 'known' $k[1] $k[2] $k[3] $true -Only $k[5] -Replace $k[4]))
    }
    # each program's own folder in AppData (Roaming), by name, unticked, caches left out
    if (Test-Path -LiteralPath $appData -PathType Container) {
        foreach ($d in @(Get-ChildItem -LiteralPath $appData -Directory -Force -ErrorAction SilentlyContinue | Sort-Object Name)) {
            if (($d.Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Test-DtNameLike $d.Name $script:DtAppDataSkip)) { continue }
            $key = Get-DtFreeName ('appdata-' + ($d.Name -replace '[^A-Za-z0-9_.-]', '_')) $keys
            [void]$items.Add((New-DtItem $key 'appdata' ($d.Name + ' (program settings)') $d.FullName ('{AppData}\' + $d.Name) $false 'not ticked' -SkipDirs $script:DtCacheDirs))
        }
    }
    if (Test-Path -LiteralPath $local -PathType Container) {
        [void]$items.Add((New-DtItem 'appdata-local' 'profile' 'Programs'' own data in AppData\Local (without caches)' $local '' $false 'not copied by W11PPI: some programs keep real files here. Look, and copy those by hand' -SkipDirs $script:DtCacheDirs -CanTick $false))
    }
    # the rest of the profile: unticked, but shown here and named on the checklist, so nobody wipes the old PC believing it was all taken
    [void]$items.Add((New-DtItem (Get-DtFreeName 'profile-files' $keys) 'profile' "Files directly in $ProfileFolder" $ProfileFolder '{Profile}' $false 'not ticked; can hold saved sign-ins (such as .git-credentials)' -SkipDirs @('*') -SkipFiles @('ntuser.*')))
    foreach ($d in @(Get-ChildItem -LiteralPath $ProfileFolder -Directory -Force -ErrorAction SilentlyContinue | Sort-Object Name)) {
        if ($d.LinkType -or $d.Name -eq 'AppData' -or $seen.ContainsKey($d.FullName.ToLowerInvariant())) { continue }   # LinkType: Windows' own links (Cookies, My Documents)
        if (@($oneDrive | Where-Object { $_.folder.TrimEnd('\') -eq $d.FullName }).Count) { continue }
        $key = Get-DtFreeName ('profile-' + ($d.Name -replace '[^A-Za-z0-9_.-]', '_')) $keys
        if ($d.Name -like 'OneDrive*') { [void]$items.Add((New-DtItem $key 'onedrive' $d.Name $d.FullName '' $false 'looks like a OneDrive folder: check that its files are in the cloud, or copy it by hand' -CanTick $false)); continue }
        $private = (Test-DtNameLike $d.Name $script:DtPrivateDirs)
        [void]$items.Add((New-DtItem $key 'profile' ($d.Name + $(if ($private) { ' (private: keys or sign-ins)' } else { '' })) $d.FullName ('{Profile}\' + $d.Name) $false $(if ($private) { 'not ticked: private. Everybody who has the stick can open the copy' } else { 'not ticked' })))
    }
    return @($items)
}

function Get-DtPcItems {
    # The machine part: folders and loose files found at the top of each internal disk, and Public's own folders. Shown with
    # their size, unticked. $Roots: the disks' roots (default: every fixed disk except $SkipRoot, the stick or disk the copy goes to);
    # $Public: C:\Users\Public. A hidden or system folder, and the folders of Windows, programs and makers, are left out.
    param([string[]]$Roots = $null, [string]$Public = '', [string]$SkipRoot = '', [string]$Pc = 'the old PC')
    if ($null -eq $Roots) {
        $Roots = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and [string]$_.DriveType -eq 'Fixed' } | ForEach-Object { $_.RootDirectory.FullName })
    }
    if (-not $Public) { $Public = [Environment]::GetEnvironmentVariable('PUBLIC') }
    $items = New-Object System.Collections.ArrayList
    $keys = @{}
    $skip = $(if ($SkipRoot) { [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($SkipRoot)) } else { '' })
    foreach ($r in $Roots) {
        if ($skip -and ($r.TrimEnd('\') -eq $skip.TrimEnd('\'))) { continue }
        foreach ($d in @(Get-ChildItem -LiteralPath $r -Directory -Force -ErrorAction SilentlyContinue | Sort-Object Name)) {
            if ($d.Attributes -band ([IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System -bor [IO.FileAttributes]::ReparsePoint)) { continue }
            if ($d.Name.StartsWith('$') -or (Test-DtNameLike $d.Name $script:DtSystemRootDirs)) { continue }
            $letter = ([IO.Path]::GetPathRoot($d.FullName)).Substring(0, 1).ToUpperInvariant()
            $key = Get-DtFreeName ('found-' + $letter + '-' + ($d.Name -replace '[^A-Za-z0-9_.-]', '_')) $keys
            [void]$items.Add((New-DtItem $key 'found' ($d.FullName) $d.FullName ('{Drive:' + $letter + '}\' + $d.Name) $false 'not ticked'))
        }
        if (@(Get-ChildItem -LiteralPath $r -File -Force -ErrorAction SilentlyContinue | Where-Object { -not (Test-DtNameLike $_.Name ($script:DtDiskRootFiles + $script:DtSkipFiles)) }).Count) {
            $letter = ([IO.Path]::GetPathRoot($r)).Substring(0, 1).ToUpperInvariant()
            [void]$items.Add((New-DtItem (Get-DtFreeName "found-$letter-files" $keys) 'found' "Files directly in $r" $r ('{Drive:' + $letter + '}\Files from ' + (Get-ThisPcFolderNameSafe $Pc)) $false 'not ticked' -SkipDirs @('*') -SkipFiles $script:DtDiskRootFiles))
        }
    }
    if ($Public -and (Test-Path -LiteralPath $Public -PathType Container)) {
        foreach ($n in 'Desktop', 'Documents', 'Downloads', 'Music', 'Pictures', 'Videos') {
            $p = Join-Path $Public $n
            if (-not (Test-Path -LiteralPath $p -PathType Container)) { continue }
            if (-not @(Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | Select-Object -First 1).Count) { continue }
            [void]$items.Add((New-DtItem ('public-' + $n.ToLowerInvariant()) 'public' ('Public ' + $n + ' (shared by every user)') $p ('{Public}\' + $n) $false 'not ticked'))
        }
    }
    return @($items)
}

function Measure-DtFolder {
    # Size and file count of what robocopy would copy from $Path: files matching $Only (all when empty), never $script:DtSkipFiles or $SkipFiles,
    # not inside folders named like $SkipDirs, and no junctions or links (robocopy /XJ). Never throws: Unreadable counts the folders
    # that could not be listed. Also counts a OneDrive folder's online-only files by their size (it reads no file).
    param([string]$Path, [string[]]$Only = @(), [string[]]$SkipDirs = @(), [string[]]$SkipFiles = @())
    $r = [pscustomobject]@{ Bytes = [int64]0; Files = 0; Unreadable = 0 }
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Container)) { return $r }
    $only = @($Only | Where-Object { $_ })
    $stack = New-Object System.Collections.Stack
    $stack.Push((New-Object IO.DirectoryInfo($Path)))
    while ($stack.Count) {
        $d = $stack.Pop()
        try { $entries = $d.GetFileSystemInfos() } catch { $r.Unreadable++; continue }
        foreach ($e in $entries) {
            if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) { if ($e -is [IO.FileInfo] -and ($e.Attributes -band 0x400000)) { } else { continue } }   # 0x400000 = online-only (OneDrive): counted
            if ($e -is [IO.DirectoryInfo]) { if (-not (Test-DtNameLike $e.Name $SkipDirs)) { $stack.Push($e) }; continue }
            if (Test-DtNameLike $e.Name ($script:DtSkipFiles + $SkipFiles)) { continue }
            if ($only.Count -and -not (Test-DtNameLike $e.Name $only)) { continue }
            $r.Bytes += $e.Length; $r.Files++
        }
    }
    return $r
}

function Read-DtData {
    # Everything the size view shows, for the users Read-ThisPc found ($Read.Users with profile; $Profiles: Sid,
    # Folder, Profile from Get-ThisPcProfiles, matched by SID and profile folder name). $Registry: profile folder name -> Read-DtUserKeys
    # result, to use instead of reading the registry (the checks). -NoMeasure leaves sizes at 0.
    # Returns Pc, Users (name, profile, folder, copy_folder, onedrive, mail, items) and PcItems. copy_folder: the user's own folder in the
    # copy, never the same for two users.
    param($Read, [object[]]$Profiles, [hashtable]$Registry = $null, [string[]]$Roots = $null, [string]$Public = '', [string]$SkipRoot = '',
          [switch]$NoHiveLoad, [switch]$NoMeasure)
    $pc = [string]$Read.Pc
    $out = [pscustomobject]@{ Pc = $pc; Users = (New-Object System.Collections.ArrayList); PcItems = @() }
    $folders = @{}
    foreach ($u in @($Read.Users)) {
        $sid = [string](Get-Opt $u 'sid' '')
        $pf = @($Profiles | Where-Object { $_.Profile -eq $u.profile -and (-not $sid -or $_.Sid -eq $sid) })[0]
        if (-not $pf) { continue }
        $reg = $(if ($null -ne $Registry) { $Registry[$u.profile] } else { Get-DtUserRegistry $pf.Sid $pf.Folder -NoHiveLoad:$NoHiveLoad })
        $items = @(Get-DtUserItems $pf.Folder $reg $pc)
        [void]$out.Users.Add([pscustomobject]@{
            name = [string]$u.name; profile = [string]$u.profile; folder = $pf.Folder; copy_folder = (Get-DtFreeName (Get-ThisPcFolderNameSafe $u.name) $folders); main = [bool]$u.main
            onedrive = @($(if ($reg) { @($reg.OneDrive) } else { @() }) | Where-Object { $_ }); mail = @($(if ($reg) { @($reg.Mail) } else { @() }) | Where-Object { $_ })
            items = $items; registry_read = [bool]$reg
        })
    }
    $out.PcItems = @(Get-DtPcItems $Roots $Public $SkipRoot $pc)
    if (-not $NoMeasure) {
        foreach ($i in @(Get-DtAllItems $out)) { Update-DtItemSize $i }
        foreach ($u in $out.Users) { $u.items = @($u.items | Where-Object { $_.kind -ne 'profile' -or $_.files -or $_.unreadable }) }   # an empty one is only noise
    }
    return $out
}

function Get-DtAllItems { param($Data) return @(@($Data.Users | ForEach-Object { @($_.items) }) + @($Data.PcItems) | Where-Object { $_ }) }

function Update-DtItemSize {
    param($Item)
    $m = Measure-DtFolder $Item.source $Item.only $Item.skip_dirs $Item.skip_files
    $Item.bytes = $m.Bytes; $Item.files = $m.Files; $Item.unreadable = $m.Unreadable
}

function Get-DtTotals {
    # The size view's sums: the ticked bytes and files, and the free space where the copy goes ($Target: a folder on that drive)
    param($Data, [string]$Target = '')
    $t = @(Get-DtAllItems $Data | Where-Object { $_.ticked -and $_.can_tick })
    $free = [int64]-1
    if ($Target) { try { $free = [int64](New-Object IO.DriveInfo([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Target)))).AvailableFreeSpace } catch { } }
    $bytes = [int64]0; foreach ($i in $t) { $bytes += [int64]$i.bytes }
    $files = 0; foreach ($i in $t) { $files += [int]$i.files }
    return [pscustomobject]@{ Bytes = $bytes; Files = $files; Count = $t.Count; Free = $free; Fits = ($free -lt 0 -or $bytes -lt ($free - 64MB)) }
}

# ------------------------------------------------------------------ copying (robocopy from our own script)

function Get-DtRobocopyArgs {
    # robocopy's arguments for one item: every file (or $Only's), file times and attributes, restartable (/Z; /ZB = backup mode too,
    # which reads every user's files: administrators only), two tries, no junctions, every file logged (/UNILOG+).
    param([string]$Source, [string]$Dest, $Item, [string]$Log, [bool]$Backup = $false)
    $a = @($Source.TrimEnd('\'), $Dest.TrimEnd('\')) + @($Item.only)
    $a += @($(if (@($Item.only).Count) { '/S' } else { '/E' }), '/COPY:DAT', '/DCOPY:DAT', $(if ($Backup) { '/ZB' } else { '/Z' }), '/R:2', '/W:2', '/XJ', '/NP', '/NDL', '/FP', '/BYTES')
    if ($Log) { $a += ('/UNILOG+:' + $Log) }
    $a += @('/XF') + $script:DtSkipFiles + @($Item.skip_files | Where-Object { $_ })
    if (@($Item.skip_dirs).Count) { $a += @('/XD') + @($Item.skip_dirs) }
    return $a
}

function Invoke-DtProcess {
    # Runs a program to the end (robocopy, dossier) without a window and returns its exit code. No time limit: a big copy takes hours.
    param([string]$File, [string[]]$ArgumentList)
    $line = (@($ArgumentList | ForEach-Object { if ($_ -match '[\s"]' -or $_ -eq '') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ')
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $File; $psi.Arguments = $line; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    [void]$o.Result; [void]$e.Result
    return $p.ExitCode
}

function Get-DtRobocopy { if ($env:W11PPI_ROBOCOPY) { return $env:W11PPI_ROBOCOPY }; return (Join-Path $env:SystemRoot 'System32\robocopy.exe') }

function Find-DtDossier {
    # Dossier's dossier.exe, for the check after the copy (it compares every byte). It is not on the W11PPI stick. Looked for: W11PPI_DOSSIER (the checks; "none" = not there), IanitorPE's own
    # (X:\Program Files\Dossier), an Ianitor stick's copy (\ianitorpe\Dossier\ on any drive with \ianitorpe\stick.id), an
    # installed Dossier, and the PATH. $null when there is none.
    param([string[]]$Roots = $null)
    if ($env:W11PPI_DOSSIER) { if ($env:W11PPI_DOSSIER -eq 'none') { return $null }; if (Test-Path -LiteralPath $env:W11PPI_DOSSIER -PathType Leaf) { return $env:W11PPI_DOSSIER }; return $null }
    $c = @('X:\Program Files\Dossier\dossier.exe')
    if ($null -eq $Roots) { try { $Roots = @(Get-AppTransferRoots) } catch { $Roots = @() } }
    foreach ($r in $Roots) { if (Test-Path -LiteralPath (Join-Path $r 'ianitorpe\stick.id') -PathType Leaf) { $c += (Join-Path $r 'ianitorpe\Dossier\dossier.exe') } }
    foreach ($b in @($env:ProgramFiles, $env:LOCALAPPDATA) | Where-Object { $_ }) { $c += (Join-Path $b 'Dossier\dossier.exe'); $c += (Join-Path $b 'Programs\Dossier\dossier.exe') }
    foreach ($f in $c) { if (Test-Path -LiteralPath $f -PathType Leaf) { return $f } }
    try { return (Get-Command dossier.exe -ErrorAction Stop).Source } catch { return $null }
}

function Invoke-DtDossierCheck {
    # dossier compare <source> <copy> --by content --json --output <file> (docs\cli.md in Dossier: reads both sides, lists each file
    # that is missing or different; exit 0 = compared, 1 = partly failed, 2 = a wrong path). Files the copy leaves out on purpose
    # (the item's skipped folders and files, only-left) are not counted. Returns Ok, ExitCode, Differences, Detail.
    param([string]$Dossier, [string]$Source, [string]$Copy, $Item, [string]$WorkDir)
    $out = Join-Path $WorkDir ('dossier-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.json')
    $r = [pscustomobject]@{ Ok = $false; ExitCode = -1; Differences = -1; Detail = '' }
    try { $r.ExitCode = Invoke-DtProcess $Dossier @('compare', $Source.TrimEnd('\'), $Copy.TrimEnd('\'), '--by', 'content', '--json', '--output', $out) }
    catch { $r.Detail = 'dossier did not run: ' + $_.Exception.Message; return $r }
    $j = $null
    try { $j = [IO.File]::ReadAllText($out, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { }
    Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
    if ($null -eq $j) { $r.Detail = "dossier compare gave no result (exit $($r.ExitCode))"; return $r }
    # without --same Dossier lists only differences (only-left, only-right, left-newer, right-newer, different, type-differs); a row
    # of files that are alike is never one
    $rows = @(Get-Opt $j 'results' @() | Where-Object { $_ -and @('same', 'identical', 'alike') -notcontains [string](Get-Opt $_ 'status' '') })
    $bad = @($rows | Where-Object {
        $p = [string](Get-Opt $_ 'path' ''); $leaf = Split-Path $p -Leaf
        $parts = @($p -split '[\\/]' | Where-Object { $_ })
        $skipped = ((Test-DtNameLike $leaf $script:DtSkipFiles) -or @($parts | Where-Object { Test-DtNameLike $_ @($Item.skip_dirs) }).Count)
        -not ($skipped -and [string](Get-Opt $_ 'status' '') -eq 'only-left')
    })
    $r.Differences = $bad.Count
    $errs = @(Get-Opt $j 'errors' @() | Where-Object { $_ })
    $r.Ok = ($r.ExitCode -eq 0 -and $bad.Count -eq 0 -and $errs.Count -eq 0)
    $r.Detail = $(if ($r.Ok) { 'dossier compare --by content: every file alike' } else { 'dossier compare --by content: ' + $(if ($bad.Count) { "$(Format-DtCount $bad.Count 'file') missing or different (" + ((@($bad | Select-Object -First 5 | ForEach-Object { [string]$_.status + ' ' + [string]$_.path })) -join ', ') + ')' } else { "exit $($r.ExitCode)" + $(if ($errs.Count) { ': ' + ($errs -join '; ') } else { '' }) }) })
    return $r
}

function Test-DtCopyCounts {
    # Our own check when there is no Dossier: the copy has the same number of files and the same bytes as the source (with the item's
    # own filters). Returns Ok, Detail.
    param([string]$Source, [string]$Copy, $Item)
    $a = Measure-DtFolder $Source $Item.only $Item.skip_dirs $Item.skip_files
    $b = Measure-DtFolder $Copy $Item.only $Item.skip_dirs $Item.skip_files
    $ok = ($a.Files -eq $b.Files -and $a.Bytes -eq $b.Bytes -and -not $a.Unreadable)
    return [pscustomobject]@{ Ok = $ok; Files = $b.Files; Bytes = $b.Bytes; Detail = $(if ($ok) { "count and size: $($b.Files) files, $($b.Bytes) bytes, as the source" } else { "count and size differ: source $($a.Files) files / $($a.Bytes) bytes, copy $($b.Files) files / $($b.Bytes) bytes" + $(if ($a.Unreadable) { " ($(Format-DtCount $a.Unreadable 'source folder') could not be read)" } else { '' }) }) }
}

function Copy-DtItem {
    # One item: robocopy $Source -> $Dest, then the check (Dossier's when $Dossier is given, else count and size). Fills $Item.copied:
    # robocopy (exit code; 8 or more = failed), check ("dossier" / "count-and-size"), ok, files, bytes, detail. Returns $Item.copied.
    param($Item, [string]$Source, [string]$Dest, [string]$Log, [string]$Dossier = '', [bool]$Backup = $false, [string]$WorkDir = '')
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    $rc = -1
    try { $rc = Invoke-DtProcess (Get-DtRobocopy) (Get-DtRobocopyArgs $Source $Dest $Item $Log $Backup) } catch { }
    $c = [pscustomobject]@{ robocopy = $rc; check = ''; ok = $false; files = 0; bytes = [int64]0; detail = '' }
    $useDossier = ($Dossier -and @($Item.only).Count -eq 0 -and @($Item.skip_dirs) -notcontains '*')   # a copy of some files only is checked by count and size
    if ($useDossier) {
        $d = Invoke-DtDossierCheck $Dossier $Source $Dest $Item $(if ($WorkDir) { $WorkDir } else { Split-Path $Dest })
        $c.check = 'dossier'; $c.ok = $d.Ok; $c.detail = $d.Detail
        $m = Measure-DtFolder $Dest $Item.only $Item.skip_dirs $Item.skip_files; $c.files = $m.Files; $c.bytes = $m.Bytes
    } else {
        $t = Test-DtCopyCounts $Source $Dest $Item
        $c.check = 'count-and-size'; $c.ok = $t.Ok; $c.detail = $t.Detail; $c.files = $t.Files; $c.bytes = $t.Bytes
    }
    if ($rc -lt 0 -or $rc -ge 8) { $c.ok = $false; $c.detail = "robocopy exit $rc (some files were not copied; see the log). " + $c.detail }
    Add-Member -InputObject $Item -NotePropertyName copied -NotePropertyValue $c -Force
    return $c
}

# ------------------------------------------------------------------ shadow copies (files in use, read on the old PC)

function New-DtShadowCopy {
    # A shadow copy of one volume ("C:\"), made through WMI (administrator rights), and a folder link to it under $LinkRoot, so robocopy
    # reads files that are in use (an open Outlook .pst). Returns Id, Volume, Link; $null when it cannot be made (then the files are read
    # as they are, and a file in use is skipped and named by the check). VERIFY in the VM.
    param([string]$Volume, [string]$LinkRoot)
    try {
        $r = Invoke-CimMethod -ClassName Win32_ShadowCopy -MethodName Create -Arguments @{ Volume = $Volume; Context = 'ClientAccessible' } -ErrorAction Stop
        if ($r.ReturnValue -ne 0) { return $null }
        $sc = Get-CimInstance Win32_ShadowCopy -Filter ("ID='{0}'" -f $r.ShadowID) -ErrorAction Stop
        $link = Join-Path $LinkRoot ('shadow-' + $Volume.Substring(0, 1))
        if (Test-Path -LiteralPath $link) { [IO.Directory]::Delete($link) }
        New-Item -ItemType Directory -Force -Path $LinkRoot | Out-Null
        $out = & cmd.exe /c mklink /d "$link" "$($sc.DeviceObject)\" 2>&1
        if (-not (Test-Path -LiteralPath $link)) { try { $sc | Remove-CimInstance } catch { }; return $null }
        return [pscustomobject]@{ Id = [string]$r.ShadowID; Volume = $Volume; Link = $link }
    } catch { return $null }
}

function Remove-DtShadowCopy {
    param($Shadow)
    if (-not $Shadow) { return }
    try { if (Test-Path -LiteralPath $Shadow.Link) { [IO.Directory]::Delete($Shadow.Link) } } catch { }
    try { Get-CimInstance Win32_ShadowCopy -Filter ("ID='{0}'" -f $Shadow.Id) -ErrorAction Stop | Remove-CimInstance } catch { }
}

function Get-DtShadowPath {
    # $Path as it is seen in its volume's shadow copy, or $Path itself when there is none
    param([string]$Path, [object[]]$Shadows)
    $root = [IO.Path]::GetPathRoot($Path)
    $s = @($Shadows | Where-Object { $_ -and $_.Volume.TrimEnd('\') -eq $root.TrimEnd('\') })[0]
    if (-not $s) { return $Path }
    return (Join-Path $s.Link $Path.Substring($root.Length))
}

# ------------------------------------------------------------------ the list (.data.json) and the copy into the hand-off folder

function ConvertTo-DtDataList {
    # The .data.json of the spec (docs\app-transfer-handoff.md section 9): its own format, the users, each item with its source,
    # size, file count, ticked or not and why, where it goes, and what was left out and why.
    param($Data, [string]$WrittenBy = 'W11PPI Read this PC', [datetime]$When = (Get-Date), [string]$ProgramsList = '')
    $conv = { param($i) $o = [ordered]@{ key = $i.key; kind = $i.kind; label = $i.label; source = $i.source; target = $i.target; ticked = [bool]($i.ticked -and $i.can_tick); why = $i.why
                                         bytes = [int64]$i.bytes; files = [int]$i.files; replace = [bool]$i.replace }
              if (@($i.only).Count) { $o.only = @($i.only) }
              if (@($i.skip_dirs).Count) { $o.skip_dirs = @($i.skip_dirs) }
              if (@($i.skip_files).Count) { $o.skip_files = @($i.skip_files) }
              if ($i.unreadable) { $o.unreadable = [int]$i.unreadable }
              $cp = Get-Opt $i 'copied' $null
              if ($cp) { $o.copied = [ordered]@{ robocopy = $cp.robocopy; check = $cp.check; ok = [bool]$cp.ok; files = [int]$cp.files; bytes = [int64]$cp.bytes; detail = $cp.detail } }
              return $o }
    $users = @($Data.Users | ForEach-Object {
        $u = $_
        [ordered]@{ name = $u.name; profile = $u.profile; folder = ('data\' + $u.copy_folder); main = [bool]$u.main
                    onedrive = @($u.onedrive | ForEach-Object { [ordered]@{ account = $_.account; folder = $_.folder; kind = $_.kind } })
                    mail_accounts = @($u.mail); items = @($u.items | ForEach-Object { & $conv $_ }) }
    })
    $left = New-Object System.Collections.ArrayList
    foreach ($w in @('Outlook .ost files: only a copy of the mailbox, which Outlook fetches again', 'Caches inside programs'' AppData folders',
                     'Programs'' own data in AppData\Local and AppData\LocalLow',
                     'Folders at the top of a disk that are hidden, or named as Windows, a program or a maker names its own (such as Temp, Drivers, HP)',
                     'Browsers (bookmarks, history, extensions): slice 2', 'Store apps and their data', 'Passwords and secrets: slice 2')) { [void]$left.Add([ordered]@{ what = $w; why = 'not moved by this version' }) }
    return [ordered]@{
        data_format = $script:DtDataFormat; from_pc = $Data.Pc; read_on = $When.ToString('s'); written_by = $WrittenBy; programs = $ProgramsList
        copied_with = 'robocopy'; shadow_copy = [bool](Get-Opt $Data 'ShadowUsed' $false); check = [string](Get-Opt $Data 'CheckKind' '')
        dossier = [string](Get-Opt $Data 'Dossier' ''); users = $users
        pc = [ordered]@{ folder = ('data\' + $script:DtPcFolder); items = @($Data.PcItems | ForEach-Object { & $conv $_ }) }
        left_out = @($left); notes = @(Get-Opt $Data 'Notes' @() | Where-Object { $_ })
    }
}

function Invoke-DtCopyToHandoff {
    # The reader's copy: every ticked item into <hand-off folder>\data\<user>\<key>\ (machine items into data\@pc\<key>\),
    # read through shadow copies when they can be made, checked after each item, and the .data.json written beside the program list.
    # $Say: a scriptblock that is told what happens (one line each). Returns the path of the .data.json.
    param($Data, [string]$Folder, [string]$ListName, [scriptblock]$Say = { param($t) }, [string]$WrittenBy = 'W11PPI Read this PC',
          [bool]$Backup = $false, [bool]$Shadow = $false, [string]$Dossier = '', [string]$WorkDir = '')
    if (-not $WorkDir) { $WorkDir = Join-Path ([IO.Path]::GetTempPath()) ('W11PPI-data-' + [guid]::NewGuid().ToString('N').Substring(0, 8)) }
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    $logDir = Join-Path $Folder 'data'
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    $log = Join-Path $logDir 'robocopy.log'
    $todo = New-Object System.Collections.ArrayList
    foreach ($u in @($Data.Users)) { foreach ($i in @($u.items | Where-Object { $_.ticked -and $_.can_tick })) { [void]$todo.Add([pscustomobject]@{ Item = $i; Dest = (Join-Path $Folder ('data\' + $u.copy_folder + '\' + $i.key)) }) } }
    foreach ($i in @($Data.PcItems | Where-Object { $_.ticked -and $_.can_tick })) { [void]$todo.Add([pscustomobject]@{ Item = $i; Dest = (Join-Path $Folder ('data\' + $script:DtPcFolder + '\' + $i.key)) }) }
    $shadows = @()
    if ($Shadow -and $todo.Count) {
        foreach ($v in @($todo | ForEach-Object { [IO.Path]::GetPathRoot($_.Item.source) } | Sort-Object -Unique)) {
            & $Say "Making a shadow copy of $v (files that are in use can then be read)..."
            $s = New-DtShadowCopy $v $WorkDir
            if ($s) { $shadows += $s } else { & $Say "  no shadow copy of ${v}: files in use there are skipped, and the check names them" }
        }
    }
    Add-Member -InputObject $Data -NotePropertyName ShadowUsed -NotePropertyValue ([bool]$shadows.Count) -Force
    Add-Member -InputObject $Data -NotePropertyName CheckKind -NotePropertyValue $(if ($Dossier) { 'dossier' } else { 'count-and-size' }) -Force
    Add-Member -InputObject $Data -NotePropertyName Dossier -NotePropertyValue $Dossier -Force
    try {
        $n = 0
        foreach ($t in $todo) {
            $n++
            & $Say ("[{0}/{1}] {2} ({3})" -f $n, $todo.Count, $t.Item.source, (Format-DtSize $t.Item.bytes))
            $src = Get-DtShadowPath $t.Item.source $shadows
            $c = Copy-DtItem $t.Item $src $t.Dest $log $Dossier $Backup $WorkDir
            & $Say ('        ' + $(if ($c.ok) { 'ok: ' } else { 'not ok: ' }) + $c.detail)
        }
    } finally { foreach ($s in $shadows) { Remove-DtShadowCopy $s } }
    $path = Join-Path $Folder ($ListName + '.data.json')
    $list = ConvertTo-DtDataList $Data $WrittenBy (Get-Date) ($ListName + '.json')
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $list -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    return $path
}

function Get-DtCopyProblems {
    # the items whose copy is not ok, as lines for the technician
    param($List)
    $out = @()
    foreach ($u in @(Get-Opt $List 'users' @())) { foreach ($i in @($u.items)) { $c = Get-Opt $i 'copied' $null; if ($c -and -not $c.ok) { $out += ('{0}: {1}: {2}' -f $u.name, $i.label, $c.detail) } } }
    foreach ($i in @((Get-Opt $List 'pc' $null).items)) { $c = Get-Opt $i 'copied' $null; if ($c -and -not $c.ok) { $out += ('this PC: {0}: {1}' -f $i.label, $c.detail) } }
    return $out
}

# ------------------------------------------------------------------ the new PC: the waiting folder

function Get-DtWaitingRoot {
    # where the copy waits for its user's first sign-in: %ProgramData%\W11PPI\Moving\<SID>\ (W11PPI_DT_WAITING for the checks)
    if ($env:W11PPI_DT_WAITING) { return $env:W11PPI_DT_WAITING }
    return (Join-Path $env:ProgramData 'W11PPI\Moving')
}

function Set-DtWaitingAcl {
    # The waiting folder can be opened by its user and administrators only: inheritance cut, SYSTEM, Administrators and the
    # user with full control (the user must be able to move the files out), owned by Administrators. $UserSid: the user's SID.
    param([string]$Folder, [string]$UserSid)
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $inh = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544', $UserSid)) {
        $id = New-Object System.Security.Principal.SecurityIdentifier($sid)
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($id, 'FullControl', $inh, 'None', 'Allow')))
    }
    try { $acl.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544'))) } catch { }
    try { Set-Acl -LiteralPath $Folder -AclObject $acl } catch {
        # setting the owner needs administrator rights: without them (the checks), set the access list alone
        $acl2 = New-Object System.Security.AccessControl.DirectorySecurity
        $acl2.SetAccessRuleProtection($true, $false)
        foreach ($r in $acl.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])) { $acl2.AddAccessRule($r) }
        Set-Acl -LiteralPath $Folder -AclObject $acl2
    }
}

function Get-DtUserSid {
    # the SID of a local account on this PC, or '' when there is none
    param([string]$Name)
    try { return (New-Object System.Security.Principal.NTAccount($env:COMPUTERNAME, $Name)).Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { }
    try { return (New-Object System.Security.Principal.NTAccount($Name)).Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { return '' }
}

function Get-DtCopyDoubt {
    # Why an item's copy from the old PC cannot be trusted to be whole, or '' when it was checked and complete
    param($Item)
    $cp = Get-Opt $Item 'copied' $null
    if (-not $cp) { return 'the copy was never checked on the old PC' }
    if (-not $cp.ok) { return "the copy on the old PC was not complete ($($cp.detail))" }
    return ''
}

function Copy-DtToWaiting {
    # The engine stage and the runner: one old user's copy (data\<from>\ in the hand-off folder) into the waiting folder
    # of the new user (<waiting root>\<SID>\), checked by count and size, with move-in.json: what goes where, with what really arrived,
    # and in "problems" everything that did not come over whole, for the checklist page. $PcProblems: the same for the old PC's own
    # folders (Copy-DtPcItems). $List: the parsed .data.json; $Handoff: the program list (for the licences to release), or $null.
    # Returns Ok, Folder, Problems, Plan (what move-in.json holds; $null when nothing was put there).
    param($List, [string]$HandoffFolder, [string]$From, [string]$To, [string]$UserSid, [string]$WaitingRoot = '', $Handoff = $null,
          [string]$Log = '', [string]$CopyFolder = '', [string[]]$PcProblems = @())
    if (-not $WaitingRoot) { $WaitingRoot = Get-DtWaitingRoot }
    $u = @(Get-Opt $List 'users' @() | Where-Object { $_.name -eq $From })[0]
    $r = [pscustomobject]@{ Ok = $false; Folder = (Join-Path $WaitingRoot $UserSid); Problems = @(); Plan = $null }
    if (-not $u) { $r.Problems = @("the copy has no user $From"); return $r }
    $planFile = Join-Path $r.Folder 'move-in.json'
    if (Test-Path -LiteralPath $planFile) {
        $old = [IO.File]::ReadAllText($planFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($old.from_user -ne $From -or $old.from_pc -ne [string]$List.from_pc) {
            $r.Problems = @("not copied: the files of $($old.from_user) from $($old.from_pc) still wait for $To, and two people's files must not be mixed. Let $To sign in first, then do this again")
            return $r
        }
    }
    $src = Join-Path $HandoffFolder ([string]$u.folder)
    New-Item -ItemType Directory -Force -Path $r.Folder | Out-Null
    Set-DtWaitingAcl $r.Folder $UserSid
    $items = New-Object System.Collections.ArrayList
    $say = New-Object System.Collections.ArrayList   # the problems in the words of the checklist
    foreach ($i in @($u.items | Where-Object { $_.ticked })) {
        $itemCopy = Join-Path $src $i.key   # not $from: PowerShell's names ignore case, and that would overwrite the parameter $From
        if (-not (Test-Path -LiteralPath $itemCopy -PathType Container)) {
            $r.Problems += "$($i.label): not in the copy ($itemCopy)"
            [void]$say.Add("$($i.label): not on this PC at all ($(Format-DtCount $i.files 'file'))")
            continue
        }
        $plain = [pscustomobject]@{ only = @(); skip_dirs = @() }   # the copy holds only what was meant: everything of it goes
        $c = Copy-DtItem $plain $itemCopy (Join-Path $r.Folder $i.key) $Log '' $false
        $doubt = Get-DtCopyDoubt $i
        if (-not $c.ok) { $r.Problems += "$($i.label): $($c.detail)" }
        if ($doubt) { $r.Problems += "$($i.label): $doubt" }
        $want = $(if ($doubt) { [int]$i.files } else { [int]$i.copied.files })   # what the check on the old PC counted, when it was complete
        if ($c.files -lt $want) { [void]$say.Add("$($i.label): only $($c.files) of $want files came over") }
        elseif (-not $c.ok -or $doubt) { [void]$say.Add("$($i.label): some files may be missing or damaged") }
        [void]$items.Add([ordered]@{ key = $i.key; label = $i.label; kind = $i.kind; target = $i.target; replace = [bool](Get-Opt $i 'replace' $false); bytes = $c.bytes; files = $c.files; source = $i.source })
    }
    foreach ($p in $PcProblems) { [void]$say.Add($p) }
    $r.Plan = [pscustomobject][ordered]@{
        from_pc = [string]$List.from_pc; from_user = $From; user = $To; copy = $(if ($CopyFolder) { $CopyFolder } else { $HandoffFolder }); items = @($items | ForEach-Object { [pscustomobject]$_ }); problems = @($say)
        left_out = @(@($u.items) + @((Get-Opt $List 'pc' $null).items) | Where-Object { $_ -and -not $_.ticked } | ForEach-Object { [pscustomobject][ordered]@{ label = $_.label; kind = $_.kind; why = $_.why; bytes = [int64]$_.bytes } })
        onedrive = @($u.onedrive); mail_accounts = @($u.mail_accounts); licences = @(Get-DtLicencePrograms $Handoff); general_left_out = @($List.left_out | ForEach-Object { $_.what })
    }
    [IO.File]::WriteAllText($planFile, (ConvertTo-Json -InputObject $r.Plan -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
    # Move-In.ps1 looks at the owner. It needs administrator rights to set (not in the checks, where the file is the user's own)
    try { $acl = [IO.File]::GetAccessControl($planFile); $acl.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544'))); [IO.File]::SetAccessControl($planFile, $acl) } catch { }
    $r.Ok = ($r.Problems.Count -eq 0)
    return $r
}

function Copy-DtPcItems {
    # The machine part (data\@pc\): put straight into place by the engine or the runner (administrator), each folder merged into its
    # target with " (from <PC>)" for a name that is taken. It goes through a folder pc-<key> in $WorkDir, which is left there, with
    # what is in it, when something could not be moved. Returns Lines (what went where) and Problems (for the failure list and the checklist).
    param($List, [string]$HandoffFolder, [string]$WorkDir, [hashtable]$Targets = $null)
    $pcPart = Get-Opt $List 'pc' $null
    $r = [pscustomobject]@{ Lines = @(); Problems = @() }
    if (-not $pcPart) { return $r }
    if ($null -eq $Targets) { $Targets = Get-DtMachineTargets }
    foreach ($i in @($pcPart.items | Where-Object { $_.ticked })) {
        $from = Join-Path $HandoffFolder ([string]$pcPart.folder + '\' + $i.key)
        if (-not (Test-Path -LiteralPath $from -PathType Container)) { $r.Problems += "$($i.label): not in the copy, so not on this PC at all"; continue }
        $stage = Join-Path $WorkDir ('pc-' + $i.key)
        try {
            $to = Resolve-DtTarget $i.target $Targets
            $c = Copy-DtItem ([pscustomobject]@{ only = @(); skip_dirs = @() }) $from $stage '' '' $false
            if (-not $c.ok) { $r.Problems += "$($i.label): not put in place, because it could not be read whole from the copy ($($c.detail))"; continue }
            $m = Move-DtTree $stage $to ([string]$List.from_pc) -OwnRights
        } catch { $r.Problems += "$($i.label): not put in place ($($_.Exception.Message))"; continue }
        $doubt = Get-DtCopyDoubt $i
        if ($doubt) { $r.Problems += "$($i.label): $doubt" }
        if ($m.Failed.Count) {
            $r.Problems += "$($i.label): $(Format-DtCount $m.Failed.Count 'file or folder' 'files or folders') could not be moved to $to and $(if ($m.Failed.Count -eq 1) { 'is' } else { 'are' }) still in $stage"
            foreach ($f in $m.Failed) { $r.Lines += "not moved: $f" }
        }
        $r.Lines += ('{0} -> {1} ({2} files{3})' -f $i.label, $to, $m.Moved, $(if ($m.Renamed.Count) { ', ' + $m.Renamed.Count + ' renamed "(from ' + $List.from_pc + ')"' } else { '' }))
    }
    return $r
}

# ------------------------------------------------------------------ the new PC: where things go, and the move (first sign-in)

function Get-DtMachineTargets {
    # {Public}, {SystemDrive} and {Drive:X} for the machine part
    return @{ Public = $(if ($env:PUBLIC) { $env:PUBLIC } else { Join-Path $env:SystemDrive 'Users\Public' }); SystemDrive = ($env:SystemDrive + '\') }
}

function Get-DtUserTargets {
    # The new user's folders, from their own User Shell Folders values ($Shell; empty = the defaults) and profile folder: Desktop,
    # Documents, Pictures, Music, Videos, Downloads, Favorites, SavedGames, AppData, LocalAppData, and Profile itself.
    param([hashtable]$Shell, [string]$ProfileFolder)
    if ($null -eq $Shell) { $Shell = @{} }
    $t = Get-DtMachineTargets
    $t['Profile'] = $ProfileFolder
    $map = @{ Desktop = @('Desktop', 'Desktop'); Documents = @('Personal', 'Documents'); Pictures = @('My Pictures', 'Pictures'); Music = @('My Music', 'Music')
              Videos = @('My Video', 'Videos'); Downloads = @('{374DE290-123F-4565-9164-39C4925E467B}', 'Downloads'); Favorites = @('Favorites', 'Favorites')
              SavedGames = @('{4C5C32FF-BB9D-43b0-B5B4-2D72E54EAAA4}', 'Saved Games'); AppData = @('AppData', 'AppData\Roaming'); LocalAppData = @('Local AppData', 'AppData\Local') }
    foreach ($k in $map.Keys) { $t[$k] = Resolve-DtShellPath ([string]$Shell[$map[$k][0]]) $ProfileFolder $map[$k][1] }
    return $t
}

function Get-DtTargetsForSid {
    # Get-DtUserTargets for a user who has a profile on this PC, read by an administrator (the runner, for the user who is signed in):
    # the profile folder from ProfileList, the folders from HKEY_USERS\<SID>. $null when the user has no profile here yet.
    param([string]$Sid)
    $folder = ''
    try { $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$Sid", $false); if ($k) { try { $folder = [Environment]::ExpandEnvironmentVariables([string]$k.GetValue('ProfileImagePath', '')) } finally { $k.Close() } } } catch { }
    if (-not $folder -or -not (Test-Path -LiteralPath $folder -PathType Container)) { return $null }
    $shell = @{}
    try {
        $k = [Microsoft.Win32.Registry]::Users.OpenSubKey("$Sid\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders", $false)
        if ($k) { try { foreach ($n in $k.GetValueNames()) { $shell[$n] = [string]$k.GetValue($n, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } } finally { $k.Close() } }
    } catch { }
    return (Get-DtUserTargets $shell $folder)
}

function Resolve-DtTarget {
    # "{Documents}\Outlook Files" -> the folder on this PC. {Drive:D} is drive D: when this PC has it as a fixed disk, else the
    # system drive. Throws on a target that names nothing it knows.
    param([string]$Target, [hashtable]$Targets)
    if ($Target -notmatch '^\{([^}]+)\}(.*)$') { throw "unknown target '$Target'" }
    $name = $Matches[1]; $rest = $Matches[2].TrimStart('\')
    if ($name -match '^Drive:([A-Za-z])$') {
        $l = $Matches[1].ToUpperInvariant() + ':\'
        $base = $(if ($Targets.ContainsKey('Drive:' + $Matches[1].ToUpperInvariant())) { $Targets['Drive:' + $Matches[1].ToUpperInvariant()] }
                  elseif (@([IO.DriveInfo]::GetDrives() | Where-Object { $_.Name -eq $l -and $_.IsReady -and [string]$_.DriveType -eq 'Fixed' }).Count) { $l }
                  else { $Targets['SystemDrive'] })
    } else {
        if (-not $Targets.ContainsKey($name)) { throw "unknown target '{$name}'" }
        $base = $Targets[$name]
    }
    if (-not $rest) { return $base.TrimEnd('\') }
    return (Join-Path $base $rest)
}

function Get-DtClashName {
    # "report.docx" in a folder that has one already -> "report (from OLDPC).docx", then "(from OLDPC 2)"; a folder the same way
    param([string]$Folder, [string]$Name, [string]$Pc, [bool]$IsFolder = $false)
    $stem = $(if ($IsFolder) { $Name } else { [IO.Path]::GetFileNameWithoutExtension($Name) })
    $ext = $(if ($IsFolder) { '' } else { [IO.Path]::GetExtension($Name) })
    for ($n = 1; $n -lt 1000; $n++) {
        $c = '{0} (from {1}{2}){3}' -f $stem, $Pc, $(if ($n -gt 1) { " $n" } else { '' }), $ext
        if (-not (Test-Path -LiteralPath (Join-Path $Folder $c))) { return $c }
    }
    return ('{0} (from {1} {2}){3}' -f $stem, $Pc, [guid]::NewGuid().ToString('N').Substring(0, 6), $ext)
}

function Move-DtFile {
    # A rename on the same disk. To another disk: a copy, read back and compared, and only then is the original deleted.
    # -OwnRights: see Move-DtTree (a copy has the rights of its new place by itself).
    param([string]$From, [string]$To, [switch]$OwnRights)
    if ([IO.Path]::GetPathRoot($From) -eq [IO.Path]::GetPathRoot($To)) {
        [IO.File]::Move($From, $To)
        if ($OwnRights) { Reset-DtRights $To $false }
        return
    }
    [IO.File]::Copy($From, $To, $false)
    if ((Get-FileHash -LiteralPath $From).Hash -ne (Get-FileHash -LiteralPath $To).Hash) { [IO.File]::Delete($To); throw "the copy $To was not the same as the original" }
    [IO.File]::SetAttributes($From, 'Normal')   # a read-only file cannot be deleted
    [IO.File]::Delete($From)
}

function Test-DtSameFile {
    param([string]$A, [string]$B)
    if ((Test-Path -LiteralPath $B -PathType Container) -or (New-Object IO.FileInfo($A)).Length -ne (New-Object IO.FileInfo($B)).Length) { return $false }
    return (Get-FileHash -LiteralPath $A).Hash -eq (Get-FileHash -LiteralPath $B).Hash
}

function Reset-DtRights {
    # Gives a moved file or folder the access rights of the folder it is in now: a rename keeps those of the folder it came from
    param([string]$Path, [bool]$IsFolder)
    $acl = $(if ($IsFolder) { New-Object System.Security.AccessControl.DirectorySecurity } else { New-Object System.Security.AccessControl.FileSecurity })
    $acl.SetAccessRuleProtection($false, $false)
    if ($IsFolder) { [IO.Directory]::SetAccessControl($Path, $acl) } else { [IO.File]::SetAccessControl($Path, $acl) }
}

function Move-DtTree {
    # Moves everything in $From into $To: a folder that is not there yet is moved whole (a rename on the same disk, so it takes
    # seconds), or, when Windows refuses that (another disk, a file in use), made there and filled file by file; one that is there is
    # merged into, and a name that is taken gets " (from <PC>)" (never overwritten). $Replace: a file that is there is replaced
    # (Quick Access: the new profile's own list is empty). -OwnRights: what is moved takes the access rights of its new place (the shared
    # folders). $From is removed when it is empty. Returns Moved (files and folders moved), Renamed (the new names), Failed (lines):
    # what is in Failed is still in $From.
    param([string]$From, [string]$To, [string]$Pc, [bool]$Replace = $false, [switch]$OwnRights)
    $r = [pscustomobject]@{ Moved = 0; Renamed = (New-Object System.Collections.ArrayList); Failed = (New-Object System.Collections.ArrayList) }
    if (-not (Test-Path -LiteralPath $From -PathType Container)) { return $r }
    if (-not (Test-Path -LiteralPath $To)) {
        [void][IO.Directory]::CreateDirectory((Split-Path $To))
        $whole = $false
        try { [IO.Directory]::Move($From, $To); $whole = $true } catch { [void][IO.Directory]::CreateDirectory($To) }
        if ($whole) { $r.Moved++; if ($OwnRights) { Reset-DtRights $To $true }; return $r }
    }
    foreach ($e in @(Get-ChildItem -LiteralPath $From -Force -ErrorAction SilentlyContinue)) {
        $dest = Join-Path $To $e.Name
        try {
            if ($e.PSIsContainer) {
                if (Test-Path -LiteralPath $dest -PathType Leaf) { $dest = Join-Path $To (Get-DtClashName $To $e.Name $Pc $true); [void]$r.Renamed.Add($dest) }
                $new = -not (Test-Path -LiteralPath $dest)
                $look = $e.Attributes; $date = $e.LastWriteTime
                $sub = Move-DtTree $e.FullName $dest $Pc $Replace -OwnRights:$OwnRights
                $r.Moved += $sub.Moved; foreach ($x in $sub.Renamed) { [void]$r.Renamed.Add($x) }; foreach ($x in $sub.Failed) { [void]$r.Failed.Add($x) }
                if ($new) { $d = New-Object IO.DirectoryInfo($dest); $d.LastWriteTime = $date; $d.Attributes = $look }
            } else {
                if ($Replace -and (Test-Path -LiteralPath $dest -PathType Leaf)) { [IO.File]::Delete($dest) }
                $taken = Test-Path -LiteralPath $dest
                if ($taken -and (Test-DtSameFile $e.FullName $dest)) { $e.Attributes = 'Normal'; $e.Delete(); $r.Moved++; continue }   # it got there in an earlier run
                if ($taken) { $dest = Join-Path $To (Get-DtClashName $To $e.Name $Pc $false) }
                Move-DtFile $e.FullName $dest -OwnRights:$OwnRights
                $r.Moved++
                if ($taken) { [void]$r.Renamed.Add($dest) }
            }
        } catch { [void]$r.Failed.Add(('{0}: {1}' -f $e.FullName, $_.Exception.Message)) }
    }
    if (-not $r.Failed.Count) {
        try { if (@([IO.Directory]::GetFileSystemEntries($From)).Count) { throw 'not everything in it could be read' } }
        catch { [void]$r.Failed.Add(('{0}: {1}' -f $From, $_.Exception.Message)); return $r }
        try { (New-Object IO.DirectoryInfo($From)).Attributes = 'Directory'; [IO.Directory]::Delete($From) } catch { }   # an empty folder that is in use may stay
    }
    return $r
}

function Register-DtUserFonts {
    # The fonts moved into the user's own Fonts folder are registered for that user (HKCU ...\Fonts), as Windows does when a user
    # installs a font for their own account. $Key: the registry key to write (the checks give one of their own).
    param([string]$FontFolder, [string]$Key = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts')
    $n = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $FontFolder -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(ttf|ttc|otf|fon|fnt)$' })) {
        if (-not (Test-Path $Key)) { New-Item -Path $Key -Force | Out-Null }
        $kind = $(if ($f.Extension -eq '.otf') { ' (OpenType)' } else { ' (TrueType)' })
        Set-ItemProperty -Path $Key -Name ($f.BaseName + $kind) -Value $f.FullName -Type String
        $n++
    }
    return $n
}

function Invoke-DtMoveIn {
    # The one-time step at a user's first sign-in, in that user's own session: each item of <waiting>\move-in.json is
    # moved into place, the user's fonts are registered, and the checklist page is written to the desktop (and a copy left beside
    # the log). The waiting folder is removed when everything left it. $Targets: Get-DtUserTargets for this user.
    # Returns Done (lines), Failed (lines), Checklist (its path), Renamed (count).
    # The checklist names what is not here, so that nobody wipes the old PC or the copy too early.
    param([string]$Waiting, [hashtable]$Targets, [string]$FontKey = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts', [string]$User = $env:USERNAME)
    $plan = [IO.File]::ReadAllText((Join-Path $Waiting 'move-in.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    $pc = [string]$plan.from_pc
    $res = [pscustomobject]@{ Done = (New-Object System.Collections.ArrayList); Failed = (New-Object System.Collections.ArrayList); Checklist = ''; Renamed = 0; Moved = (New-Object System.Collections.ArrayList) }
    foreach ($i in @($plan.items)) {
        $from = Join-Path $Waiting $i.key
        try {
            $to = Resolve-DtTarget ([string]$i.target) $Targets
            if (-not (Test-Path -LiteralPath $from)) {   # moved at an earlier sign-in that stopped half way
                [void]$res.Moved.Add([pscustomobject]@{ label = [string]$i.label; to = $to; bytes = [int64]$i.bytes; files = [int]$i.files; renamed = 0; failed = 0 })
                continue
            }
            $m = Move-DtTree $from $to $pc ([bool]$i.replace)
            $res.Renamed += $m.Renamed.Count
            foreach ($f in $m.Failed) { [void]$res.Failed.Add($f) }
            if ($i.key -eq 'fonts') { [void](Register-DtUserFonts $to $FontKey) }
            [void]$res.Done.Add(('{0} -> {1}' -f $i.label, $to))
            [void]$res.Moved.Add([pscustomobject]@{ label = [string]$i.label; to = $to; bytes = [int64]$i.bytes; files = [int]$i.files; renamed = $m.Renamed.Count; failed = $m.Failed.Count })
        } catch { [void]$res.Failed.Add(('{0}: {1}' -f $i.label, $_.Exception.Message)) }
    }
    $html = New-DtChecklistHtml $plan @($res.Moved) $User @($res.Failed)
    $desk = $(if ($Targets.ContainsKey('Desktop')) { $Targets['Desktop'] } else { $Waiting })
    New-Item -ItemType Directory -Force -Path $desk | Out-Null
    $res.Checklist = Join-Path $desk (Get-DtChecklistName $pc)
    [IO.File]::WriteAllText($res.Checklist, $html, (New-Object System.Text.UTF8Encoding($false)))
    $left = @(Get-ChildItem -LiteralPath $Waiting -Directory -Force -ErrorAction SilentlyContinue)
    if (-not $left.Count -and -not $res.Failed.Count) { try { Remove-Item -LiteralPath $Waiting -Recurse -Force } catch { } }
    return $res
}

# ------------------------------------------------------------------ the checklist page

function Get-DtChecklistName { param([string]$Pc) return ('From {0} - what to do now.html' -f (Get-ThisPcFolderNameSafe $Pc)) }

function Get-ThisPcFolderNameSafe {
    # Get-ThisPcFolderName without needing ThisPc-Lib.ps1 (Move-In.ps1 does not load it)
    param([string]$Pc)
    $n = ([string]$Pc) -replace '[^A-Za-z0-9_-]', '_'
    if (-not $n) { $n = 'PC' }
    return $n
}

function Get-DtLicencePrograms {
    # The programs of the old PC whose licence is tied to it and should be released there after the check: Office, Adobe,
    # antivirus, iTunes and the like, from the program list ($Handoff: its parsed JSON).
    param($Handoff)
    if (-not $Handoff) { return @() }
    $names = @(@(Get-Opt $Handoff 'packages' @()) + @(Get-Opt $Handoff 'not_matched' @()) | Where-Object { $_ } | ForEach-Object { [string](Get-Opt $_ 'name' '') })
    $pat = 'Microsoft Office|Microsoft 365|Office 20\d\d|Visio|Project Professional|Adobe (Acrobat|Photoshop|Lightroom|Premiere|Illustrator|InDesign|Creative Cloud)|Norton|McAfee|Kaspersky|ESET|Bitdefender|Avast|AVG|F-Secure|Trend Micro|Sophos|iTunes|Autodesk|AutoCAD|CorelDRAW|Nero|Parallels|VMware Workstation'
    return @($names | Where-Object { $_ -match $pat } | Sort-Object -Unique)
}

function ConvertTo-DtHtml { param([string]$Text) return [System.Net.WebUtility]::HtmlEncode([string]$Text) }

function New-DtChecklistHtml {
    # "From <PC>: what to do now": what was moved and where it is now, what was left out and why, what cannot move (sign-ins,
    # mail accounts, OneDrive...), "change nothing on the old PC until you have checked", the licences to release on the old PC, tick
    # boxes kept in the browser, and after "All checked" the offer to wipe the copy. One self-contained page, light and dark.
    # What did not come over whole ($Plan.problems) or could not be moved ($Failed) is at the top, and then the copy must be kept.
    param($Plan, [object[]]$Moved, [string]$User, [string[]]$Failed = @())
    $e = { param($t) ConvertTo-DtHtml $t }
    $pc = [string]$Plan.from_pc
    $missing = @(@(Get-Opt $Plan 'problems' @()) + @($Failed | ForEach-Object { "Could not be moved: $_" }) | Where-Object { $_ })
    # the time is in it: the ticks go by line number, so a page written later must not take over those of an earlier one
    $key = 'w11ppi-checklist-' + (Get-ThisPcFolderNameSafe $pc) + '-' + (Get-ThisPcFolderNameSafe $User) + (Get-Date -Format '-yyyyMMddHHmmss')
    $box = { param($text) $script:DtBoxN++; '<li><label><input type="checkbox" data-k="c' + $script:DtBoxN + '"> ' + $text + '</label></li>' }
    $script:DtBoxN = 0
    $h = New-Object System.Text.StringBuilder
    [void]$h.Append('<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">')
    [void]$h.Append('<title>From ' + (& $e $pc) + ': what to do now</title><style>')
    [void]$h.Append(':root{color-scheme:light dark;--bg:#f6f7f9;--card:#fff;--text:#1d2330;--muted:#5d6675;--line:#dde1e8;--accent:#2f6fde;--ok:#1d7f43;--bad:#b91c1c}')
    [void]$h.Append('@media (prefers-color-scheme:dark){:root{--bg:#16181d;--card:#1f2229;--text:#e6e8ec;--muted:#9aa3b2;--line:#323743;--accent:#7aa7ff;--ok:#5fcf8a;--bad:#ff8a8a}}')
    [void]$h.Append('body{margin:0;background:var(--bg);color:var(--text);font:15px/1.5 "Segoe UI",system-ui,sans-serif}main{max-width:820px;margin:0 auto;padding:24px 18px 60px}')
    [void]$h.Append('h1{font-size:24px;margin:0 0 4px}h2{font-size:17px;margin:0 0 8px}.sub{color:var(--muted);margin:0 0 18px}')
    [void]$h.Append('section{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px 18px;margin:0 0 14px}ul{margin:0;padding-left:20px}li{margin:3px 0}')
    [void]$h.Append('.warn{border-left:4px solid #d08a00}.bad{border-left:4px solid var(--bad)}.bad h2{color:var(--bad)}.muted{color:var(--muted)}label{cursor:pointer}input[type=checkbox]{margin-right:6px}')
    [void]$h.Append('button{font:inherit;padding:7px 16px;border-radius:7px;border:1px solid var(--accent);background:var(--accent);color:#fff;cursor:pointer}#wipe{display:none;border-left:4px solid var(--ok)}')
    [void]$h.Append('</style></head><body><main>')
    [void]$h.Append('<h1>From ' + (& $e $pc) + ': what to do now</h1>')
    if ($missing.Count) {
        [void]$h.Append('<section class="bad"><h2>&#9888; Not everything is on this PC</h2><p>These files did not come over whole. Do not wipe ' + (& $e $pc) + ' or the copy (<b>' + (& $e $Plan.copy) + '</b>): show this list to the person who set up this PC.</p><ul>')
        foreach ($m in $missing) { [void]$h.Append('<li>' + (& $e $m) + '</li>') }
        [void]$h.Append('</ul></section>')
    }
    [void]$h.Append('<p class="sub">' + $(if ($missing.Count) { 'The other files' } else { 'The files that were chosen' }) + ' from ' + (& $e $pc) + ' (' + (& $e $Plan.from_user) + ') are on this PC now. What was not chosen is under "Left on ' + (& $e $pc) + '". Go through this list and tick each line when it is done. The ticks are kept in this browser.</p>')
    [void]$h.Append('<section class="warn"><h2>First</h2><ul>' + (& $box ('Change nothing on ' + (& $e $pc) + ' until you have checked this PC: do not wipe it, sell it or give it away yet.')) + '</ul></section>')
    [void]$h.Append('<section><h2>Moved to this PC</h2><ul>')
    foreach ($m in @($Moved)) {
        [void]$h.Append((& $box ((& $e $m.label) + ': ' + (& $e (Format-DtSize $m.bytes)) + ', ' + $m.files + ' files, now in <b>' + (& $e $m.to) + '</b>' + $(if ($m.renamed) { '. ' + $m.renamed + ' had a name that was taken here and end in "(from ' + (& $e $pc) + ')".' } else { '' }) + $(if ($m.failed) { ' <b>' + $m.failed + ' could not be moved</b>: ask the person who set up this PC.' } else { '' }) + ' Open a few files to see that they work.')))
    }
    if (-not @($Moved).Count) { [void]$h.Append('<li class="muted">Nothing was moved.</li>') }
    [void]$h.Append('</ul></section>')
    $od = @($Plan.onedrive | Where-Object { $_ })
    $mail = @($Plan.mail_accounts | Where-Object { $_ })
    [void]$h.Append('<section><h2>Set up again: these cannot move</h2><ul>')
    foreach ($o in $od) { [void]$h.Append((& $box ('Sign in to OneDrive as <b>' + (& $e $o.account) + '</b>. Your OneDrive files were not copied: they come back from the cloud.'))) }
    foreach ($a in $mail) { [void]$h.Append((& $box ('Set up the mail account <b>' + (& $e $a) + '</b> again. Its password stays behind. Your saved mail files (.pst) and signatures were moved, if there were any.'))) }
    foreach ($t in @('Sign in again to the websites and programs you use: saved passwords and sign-ins do not move.',
                     'Set up two-step sign-in (authenticator) apps again if they were on the old PC.',
                     'Pair Bluetooth devices (mouse, headphones, phone) again: pairings belong to the old PC.',
                     'Set up Windows Hello (face, fingerprint, PIN) again: it belongs to the old PC.',
                     'Check that your printers work on this PC.')) { [void]$h.Append((& $box (& $e $t))) }
    [void]$h.Append('</ul></section>')
    $left = @($Plan.left_out | Where-Object { $_ })
    $gen = @($Plan.general_left_out | Where-Object { $_ })
    if ($left.Count -or $gen.Count) {
        [void]$h.Append('<section><h2>Left on ' + (& $e $pc) + '</h2><p class="muted">These were not copied. They are only on the old PC: look through this list before anybody wipes it.</p><ul>')
        foreach ($l in $left) { [void]$h.Append('<li>' + (& $e $l.label) + ' (' + (& $e (Format-DtSize $l.bytes)) + '): ' + (& $e $l.why) + '</li>') }
        foreach ($g in $gen) { [void]$h.Append('<li>' + (& $e $g) + '</li>') }
        [void]$h.Append('</ul></section>')
    }
    $lic = @($Plan.licences | Where-Object { $_ })
    if ($lic.Count) {
        [void]$h.Append('<section><h2>After the check: release licences on ' + (& $e $pc) + '</h2><p class="muted">Some programs count the PCs they are on. Sign out of them, or deactivate them, on the old PC once this one works.</p><ul>')
        foreach ($l in $lic) { [void]$h.Append((& $box (& $e $l))) }
        [void]$h.Append('</ul></section>')
    }
    [void]$h.Append('<section><button id="all">All checked</button> <span class="muted" id="left"></span></section>')
    if ($missing.Count) { [void]$h.Append('<section id="wipe" class="bad"><h2>Keep the copy</h2><p>Some files are not on this PC (see the top of this page), so do not wipe <b>' + (& $e $Plan.copy) + '</b> or ' + (& $e $pc) + ' yet.</p></section>') }
    else { [void]$h.Append('<section id="wipe"><h2>The copy can be wiped now</h2><p>Everything is checked. The copy of your files that was used to move them, <b>' + (& $e $Plan.copy) + '</b>, is not needed any more. Delete that folder on the stick or disk, so your files are not left lying around.</p></section>') }
    [void]$h.Append('<script>(function(){var K="' + $key + '";var s={};try{s=JSON.parse(localStorage.getItem(K)||"{}")}catch(e){}')
    [void]$h.Append('var b=document.querySelectorAll("input[type=checkbox]");function upd(){var n=0;for(var i=0;i<b.length;i++){if(!b[i].checked)n++}document.getElementById("left").textContent=n?(n+" not ticked yet"):"";document.getElementById("all").disabled=n>0;if(!n&&s.all){document.getElementById("wipe").style.display="block"}}')
    [void]$h.Append('for(var i=0;i<b.length;i++){b[i].checked=!!s[b[i].getAttribute("data-k")];b[i].addEventListener("change",function(){s[this.getAttribute("data-k")]=this.checked;if(!this.checked)s.all=false;try{localStorage.setItem(K,JSON.stringify(s))}catch(e){}upd()})}')
    [void]$h.Append('document.getElementById("all").addEventListener("click",function(){s.all=true;try{localStorage.setItem(K,JSON.stringify(s))}catch(e){}upd()});upd()})();</script>')
    [void]$h.Append('<p class="muted">Written by W11PPI on ' + (Get-Date -Format 'yyyy-MM-dd HH:mm') + '.</p></main></body></html>')
    return $h.ToString()
}

# ------------------------------------------------------------------ the first-sign-in task

function Register-DtMoveInTask {
    # The one-time step: Move-In.ps1 and its libraries are copied to %ProgramData%\W11PPI\MoveIn, and a task runs it at every
    # user's sign-in, in that user's own session (never deploy-tmp's). It ends at once for a user with nothing waiting.
    # The W11PPI folder is locked first: a normal user must not be able to add a move-in for somebody else.
    # $Dir: the folder with these files (the Deploy or runner folder).
    param([string]$Dir, [string]$Dest = '')
    if (-not $Dest) { [void](Protect-DataFolder); $Dest = Join-Path $env:ProgramData 'W11PPI\MoveIn' }
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    foreach ($f in 'Move-In.ps1', 'DataTransfer-Lib.ps1', 'Common.ps1') { Copy-Item -LiteralPath (Join-Path $Dir $f) -Destination (Join-Path $Dest $f) -Force }
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $Dest 'Move-In.ps1'))
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 2)
    [void](Register-ScheduledTask -TaskName 'W11PPI-MoveIn' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force)
    return $Dest
}
