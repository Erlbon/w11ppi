# ThisPc-Lib.ps1 - "Read this PC": the user accounts and the installed programs of the RUNNING Windows, written as an App Transfer
# hand-off list (format 1, docs\app-transfer-handoff.md) that W11PPI's wizard and runner already install from.
# The WinPE side (a Windows that is not running) is Ianitor's App Transfer; this reader looks at the running
# Windows only. It is a .cmd on the stick, with no window. Programs are matched with W11PPI's catalogue, then with Pinget's own match.
# The main user (last signed in, unless that is a support account) fills in the wizard's Users page.
# Dot-sourced after Common.ps1 and AppTransfer-Lib.ps1 (it uses Get-Opt, Set-Prop, ConvertTo-MatchName, Invoke-CapturedProcess,
# Find-CatalogPackage, Get-RunnerCmdText). Only function definitions here. Keep this file ASCII only.
#
# The registry is read through .NET RegistryKey objects, each closed when done: a key left open would keep a loaded user hive
# from unloading. Every reading function takes the key to read from, so the checks can hand it a key of their own.

$script:ThisPcHivePrefix = 'W11PPI_READ_'                 # temporary names of the user hives this reader loads under HKLM
$script:ThisPcUnloadFailed = New-Object System.Collections.ArrayList

# ------------------------------------------------------------------ small helpers

function Open-ThisPcKey {
    # a subkey read-only, or $null when it is not there or not readable
    param([Microsoft.Win32.RegistryKey]$Base, [string]$Path)
    if ($null -eq $Base) { return $null }
    try { return $Base.OpenSubKey($Path, $false) } catch { return $null }
}

function Get-ThisPcValue {
    param([Microsoft.Win32.RegistryKey]$Key, [string]$Name, $Default = $null)
    if ($null -eq $Key) { return $Default }
    try { $v = $Key.GetValue($Name, $null) } catch { return $Default }
    if ($null -eq $v) { return $Default }
    return $v
}

function ConvertFrom-ThisPcFileTime {
    # two DWORD halves of a FILETIME (ProfileList's LocalProfileLoadTimeHigh/Low) as a local DateTime, or $null
    param($High, $Low)
    if ($null -eq $High -or $null -eq $Low) { return $null }
    try {
        $h = [uint64][BitConverter]::ToUInt32([BitConverter]::GetBytes([int32]$High), 0)
        $l = [uint64][BitConverter]::ToUInt32([BitConverter]::GetBytes([int32]$Low), 0)
        $ft = [int64](($h -shl 32) -bor $l)
        if ($ft -le 0) { return $null }
        return [DateTime]::FromFileTime($ft)
    } catch { return $null }
}

function Test-ThisPcAdmin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ThisPcRegExe {
    # reg.exe; W11PPI_REG names a stand-in (the checks use one to see that every load is followed by an unload)
    if ($env:W11PPI_REG) { return $env:W11PPI_REG }
    return (Join-Path $env:SystemRoot 'System32\reg.exe')
}

# ------------------------------------------------------------------ user hives: load under a temporary name, always unload

function Clear-ThisPcStaleHives {
    # a run that was killed may have left a user hive loaded under our prefix: unload it before anything else
    $reg = Get-ThisPcRegExe
    $names = @()
    try { $names = @([Microsoft.Win32.Registry]::LocalMachine.GetSubKeyNames() | Where-Object { $_ -like ($script:ThisPcHivePrefix + '*') }) } catch { }
    foreach ($n in $names) { try { [void](Invoke-CapturedProcess $reg @('unload', ('HKLM\' + $n)) 30) } catch { } }
    return $names.Count
}

function Invoke-WithUserHive {
    # Loads a hive file (a signed-out user's NTUSER.DAT) under HKLM\W11PPI_READ_<random>, runs $Script with the hive's root key
    # (read-only; $null when the stand-in reg loads nothing), and ALWAYS unloads it again, also when $Script throws: the key is
    # closed and the garbage collector run first (an open handle blocks the unload), then the unload is tried up to five times.
    # Returns what $Script returns. Throws when the hive cannot be loaded. A failed unload is remembered in
    # $script:ThisPcUnloadFailed (the reader says so: the PC should be restarted before that user signs in).
    param([string]$File, [scriptblock]$Script)
    $reg = Get-ThisPcRegExe
    $name = $script:ThisPcHivePrefix + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $load = Invoke-CapturedProcess $reg @('load', ('HKLM\' + $name), $File) 60
    if ($load.TimedOut -or $load.ExitCode -ne 0) { throw ('could not open {0} (reg load exit {1})' -f $File, $load.ExitCode) }
    $key = $null
    try {
        $key = Open-ThisPcKey ([Microsoft.Win32.Registry]::LocalMachine) $name
        return (& $Script $key)
    } finally {
        if ($key) { $key.Close() }
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
        $ok = $false
        for ($i = 0; $i -lt 5 -and -not $ok; $i++) {
            if ($i) { Start-Sleep -Milliseconds 400; [GC]::Collect(); [GC]::WaitForPendingFinalizers() }
            try { $u = Invoke-CapturedProcess $reg @('unload', ('HKLM\' + $name)) 30; $ok = (-not $u.TimedOut -and $u.ExitCode -eq 0) } catch { }
        }
        if (-not $ok) { [void]$script:ThisPcUnloadFailed.Add($name) }
    }
}

# ------------------------------------------------------------------ programs

function Get-ThisPcPrograms {
    # The Uninstall entries under a SOFTWARE key (HKLM\SOFTWARE, or a user's ...\Software): the 64-bit list and the 32-bit one
    # (WOW6432Node). Leaves out entries without a name, parts of Windows (SystemComponent), updates hung under a parent program
    # (ParentKeyName) and Windows updates. Key = the key's name (the MSI product code for MSI programs), which Pinget's match uses.
    # $User: $null for the machine's list, else the profile whose own list it is.
    param([Microsoft.Win32.RegistryKey]$Software, [string]$User = $null)
    $out = New-Object System.Collections.ArrayList
    foreach ($sub in 'Microsoft\Windows\CurrentVersion\Uninstall', 'WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') {
        $k = Open-ThisPcKey $Software $sub
        if ($null -eq $k) { continue }
        try {
            foreach ($n in @($k.GetSubKeyNames())) {
                $e = Open-ThisPcKey $k $n
                if ($null -eq $e) { continue }
                try {
                    $name = [string](Get-ThisPcValue $e 'DisplayName' '')
                    if (-not $name.Trim()) { continue }
                    if ([string](Get-ThisPcValue $e 'SystemComponent' 0) -eq '1') { continue }
                    if ([string](Get-ThisPcValue $e 'ParentKeyName' '')) { continue }
                    $rt = [string](Get-ThisPcValue $e 'ReleaseType' '')
                    if ($rt -match '^(Update|Hotfix|Security Update|Service Pack)$') { continue }
                    if ($name -match '\(KB\d{6,}\)|^(Security )?Update for |^Hotfix for ') { continue }
                    [void]$out.Add([pscustomobject]@{
                        Name = $name.Trim(); Version = [string](Get-ThisPcValue $e 'DisplayVersion' ''); Publisher = [string](Get-ThisPcValue $e 'Publisher' '')
                        Key = $n; User = $(if ($User) { $User } else { $null }); Bits = $(if ($sub -like 'WOW6432Node*') { 32 } else { 64 })
                    })
                } finally { $e.Close() }
            }
        } finally { $k.Close() }
    }
    return @($out)
}

function Get-ThisPcStoreApps {
    # Store / MSIX apps per user, from SOFTWARE\...\Appx\AppxAllUserStore\<SID>\<package full name>. They are not moved; the
    # list names them so nobody wonders. Windows' own packages and frameworks are left out.
    # $Sids: SID -> user name (the profiles that count). Returns Name (the package name), Family, User.
    param([Microsoft.Win32.RegistryKey]$Software, [hashtable]$Sids)
    $out = New-Object System.Collections.ArrayList
    $seen = @{}
    $store = Open-ThisPcKey $Software 'Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore'
    if ($null -eq $store) { return @() }
    try {
        foreach ($sid in @($store.GetSubKeyNames())) {
            if (-not $Sids.ContainsKey($sid)) { continue }
            $u = Open-ThisPcKey $store $sid
            if ($null -eq $u) { continue }
            try {
                foreach ($full in @($u.GetSubKeyNames())) {
                    $a = Get-ThisPcStoreAppName $full
                    if (-not $a) { continue }
                    $k2 = $a.Family.ToLowerInvariant() + '|' + $Sids[$sid]
                    if ($seen.ContainsKey($k2)) { continue }
                    $seen[$k2] = $true
                    [void]$out.Add([pscustomobject]@{ Name = $a.Name; Family = $a.Family; User = $Sids[$sid] })
                }
            } finally { $u.Close() }
        }
    } finally { $store.Close() }
    return @($out | Sort-Object Name)
}

function Get-ThisPcStoreAppName {
    # A package full name (Name_Version_Arch_ResourceId_PublisherId) as Name and Family, or $null for Windows' own packages,
    # Microsoft's inbox apps and frameworks
    param([string]$FullName)
    $p = $FullName -split '_'
    if ($p.Count -lt 5) { return $null }
    $pkg = $p[0]; $pub = $p[-1]
    if (@('8wekyb3d8bbwe', 'cw5n1h2txyewy') -contains $pub) { return $null }
    if ($pkg -match '^[0-9a-f]{8}-[0-9a-f]{4}-|Framework|\.VCLibs|\.NET\.|UI\.Xaml|WindowsAppRuntime|^Windows\.|^MicrosoftWindows\.') { return $null }
    return [pscustomobject]@{ Name = $pkg; Family = ($pkg + '_' + $pub) }
}

function Get-ThisPcNotMovedWhy {
    # The spec's "not moved" word for a program that is not moved, or '' for one that is: runtime, driver, maker, update;
    # "other" (Ianitor's addition, readers ignore what they do not know) for what comes with Windows anyway.
    param([string]$Name, [string]$Publisher = '')
    if ($Name -match 'Visual C\+\+ .*(Redistributable|Runtime)|\.NET (Framework|Runtime|Desktop Runtime|Core|Host)|ASP\.NET Core|Windows Desktop Runtime|WebView2 Runtime|DirectX|Visual Studio .*Tools for Office Runtime|Universal CRT|MSXML|Microsoft ODBC Driver|OLE DB Driver|SQL Server .*(Native Client|LocalDB|Shared Management|T-SQL|Types)|Windows Software Development Kit|vs_.*(msi|redist)') { return 'runtime' }
    if ($Name -match '\bdrivers?\b|Chipset|Realtek .*(Audio|Card Reader|Ethernet|Bluetooth)|Intel\(R\) .*(Management Engine|Serial IO|Rapid Storage|Wireless|Bluetooth|Graphics|Network Connections|Optane|Chipset|Dynamic Platform)|NVIDIA (Graphics|PhysX|HD Audio|FrameView|USBC|Display Container)|AMD (Chipset|Install Manager)|Synaptics|ELAN|Precision Touchpad|Thunderbolt') { return 'driver' }
    if (($Name + ' ' + $Publisher) -match 'SupportAssist|Dell (Update|Command|Digital Delivery|Power Manager|Optimizer|Peripheral)|HP (Support|Sure|Wolf|Documentation|System Event|Connection Optimizer|Audio Switch|Smart|Notifications|Easy Clean)|Lenovo (Vantage|System Update|Service Bridge|Hotkeys)|MyASUS|ASUS (Smart|Live Update|System Control)|Armoury Crate|Acer (Care|Quick|Jumpstart)|MSI Center|Dragon Center|Samsung (Settings|Update)|Surface (App|Diagnostic)') { return 'maker' }
    if ($Name -match 'Update Health Tools|PC Health Check|Windows Setup Remediations|Microsoft Edge Update|Google Update Helper') { return 'update' }
    if (($Name + ' ' + $Publisher) -match 'Lenovo (Now|AI Now|Commercial Vantage)|LenovoModelMgr') { return 'maker' }
    if ($Name -match '^Microsoft Edge( WebView2)?$|^Microsoft OneDrive$|Teams Machine-Wide Installer|^Microsoft Teams Meeting Add-in|^Windows Subsystem for Linux Update|Intune Management Extension|Application Compatibility Fix Database|VSS Writer for SQL Server|^Browser for SQL Server|SQL Server .*Setup \(|^Microsoft Visual Studio Installer$') { return 'other' }
    return ''
}

# ------------------------------------------------------------------ users

function Test-ThisPcSupportName {
    # an account named like a support account (Administrator, admin, support, IT, helpdesk, W11PPI's deploy-tmp)
    param([string]$Name)
    $n = ([string]$Name).ToLowerInvariant()
    if ($n -match '^(it|helpdesk|deploy-tmp|tech|technician)\d*$') { return $true }
    return ($n -match '(^|[-_. ])(adm|admin|administrator|administrat\w*|support)\d*([-_. ]|$)')
}

function Get-ThisPcAdminSids {
    # the SIDs in the local Administrators group (found by its well-known SID, so a Norwegian "Administratorer" works too)
    $out = @{}
    try {
        $grp = (New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')).Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
        $g = [ADSI]('WinNT://./' + $grp + ',group')
        foreach ($m in @($g.psbase.Invoke('Members'))) {
            try { $o = [ADSI]$m; $out[(New-Object Security.Principal.SecurityIdentifier($o.objectSid.Value, 0)).Value] = $true } catch { }
        }
    } catch { }
    return $out
}

function Get-ThisPcLocalAccounts {
    # SID -> @{ Name; FullName } for this PC's own accounts
    $out = @{}
    try { foreach ($a in @(Get-CimInstance Win32_UserAccount -Filter 'LocalAccount=True' -ErrorAction Stop)) { $out[[string]$a.SID] = [pscustomobject]@{ Name = [string]$a.Name; FullName = [string]$a.FullName } } } catch { }
    return $out
}

function Get-ThisPcProfiles {
    # The people's profiles in ProfileList (SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList): local and domain accounts
    # (S-1-5-21-...) and work accounts (Entra ID, S-1-12-1-...); service profiles are left out, and so is a profile whose folder is gone.
    # Returns Sid, Folder, Profile (the folder's name), LastUsed (the newest of the profile's load and unload times, else the
    # NTUSER.DAT file's time). -CheckFolders:$false for the checks (their profiles point at folders that need not exist).
    param([Microsoft.Win32.RegistryKey]$Software, [bool]$CheckFolders = $true)
    $out = New-Object System.Collections.ArrayList
    $pl = Open-ThisPcKey $Software 'Microsoft\Windows NT\CurrentVersion\ProfileList'
    if ($null -eq $pl) { return @() }
    try {
        foreach ($sid in @($pl.GetSubKeyNames())) {
            if ($sid -notmatch '^S-1-5-21-|^S-1-12-1-') { continue }
            if ($sid -match '\.bak$') { continue }
            $k = Open-ThisPcKey $pl $sid
            if ($null -eq $k) { continue }
            try {
                $folder = [Environment]::ExpandEnvironmentVariables([string](Get-ThisPcValue $k 'ProfileImagePath' ''))
                if (-not $folder) { continue }
                if ($CheckFolders -and -not (Test-Path -LiteralPath $folder -PathType Container)) { continue }
                $t1 = ConvertFrom-ThisPcFileTime (Get-ThisPcValue $k 'LocalProfileLoadTimeHigh') (Get-ThisPcValue $k 'LocalProfileLoadTimeLow')
                $t2 = ConvertFrom-ThisPcFileTime (Get-ThisPcValue $k 'LocalProfileUnloadTimeHigh') (Get-ThisPcValue $k 'LocalProfileUnloadTimeLow')
                $last = @($t1, $t2 | Where-Object { $_ } | Sort-Object -Descending)[0]
                if (-not $last) { $nt = Join-Path $folder 'NTUSER.DAT'; if (Test-Path -LiteralPath $nt) { try { $last = (Get-Item -LiteralPath $nt -Force).LastWriteTime } catch { } } }
                [void]$out.Add([pscustomobject]@{ Sid = $sid; Folder = $folder; Profile = (Split-Path $folder -Leaf); LastUsed = $last })
            } finally { $k.Close() }
        }
    } finally { $pl.Close() }
    return @($out)
}

function Get-ThisPcLastSignedIn {
    # who Windows remembers as last signed in: Sid and Name, from SOFTWARE\...\Authentication\LogonUI
    param([Microsoft.Win32.RegistryKey]$Software)
    $k = Open-ThisPcKey $Software 'Microsoft\Windows\CurrentVersion\Authentication\LogonUI'
    if ($null -eq $k) { return $null }
    try { return [pscustomobject]@{ Sid = [string](Get-ThisPcValue $k 'LastLoggedOnUserSID' ''); Name = [string](Get-ThisPcValue $k 'LastLoggedOnSAMUser' '') } }
    finally { $k.Close() }
}

function Get-ThisPcWorkAccount {
    # the e-mail of a work account (Entra ID), from SOFTWARE\Microsoft\IdentityStore\Cache\<SID>\IdentityCache\<SID>
    param([Microsoft.Win32.RegistryKey]$Software, [string]$Sid)
    $k = Open-ThisPcKey $Software ('Microsoft\IdentityStore\Cache\{0}\IdentityCache\{0}' -f $Sid)
    if ($null -eq $k) { return $null }
    try { return [pscustomobject]@{ Email = [string](Get-ThisPcValue $k 'UserName' ''); DisplayName = [string](Get-ThisPcValue $k 'DisplayName' '') } }
    finally { $k.Close() }
}

function Get-ThisPcMicrosoftAccount {
    # the e-mail of a Microsoft account signed in to Windows, from a user's Software\Microsoft\IdentityCRL\UserExtendedProperties
    param([Microsoft.Win32.RegistryKey]$UserSoftware)
    $k = Open-ThisPcKey $UserSoftware 'Microsoft\IdentityCRL\UserExtendedProperties'
    if ($null -eq $k) { return '' }
    try { return [string](@($k.GetSubKeyNames() | Where-Object { $_ -match '@' })[0]) } finally { $k.Close() }
}

function Get-ThisPcAccountPicture {
    # The user's account picture: the largest of the files Windows lists in SOFTWARE\...\AccountPicture\Users\<SID> (Image32 ...
    # Image1080, under C:\Users\Public\AccountPictures\<SID>), or '' when the user has none or the file is gone.
    param([Microsoft.Win32.RegistryKey]$Software, [string]$Sid)
    $k = Open-ThisPcKey $Software ('Microsoft\Windows\CurrentVersion\AccountPicture\Users\' + $Sid)
    if ($null -eq $k) { return '' }
    try {
        $best = ''; $bestSize = -1
        foreach ($v in @($k.GetValueNames())) {
            if ($v -notmatch '^Image(\d+)$') { continue }
            $size = [int]$Matches[1]
            $f = [string](Get-ThisPcValue $k $v '')
            if ($size -gt $bestSize -and $f -and (Test-Path -LiteralPath $f -PathType Leaf)) { $best = $f; $bestSize = $size }
        }
        return $best
    } finally { $k.Close() }
}

function Get-ThisPcNewName {
    # the account name the new PC would get: the local account's own name, else the profile folder's name without a ".DOMAIN" or
    # ".000" ending; at most 20 characters, the characters Windows refuses in a user name dropped
    param([string]$LocalName, [string]$Profile)
    $n = $(if ($LocalName) { $LocalName } else { ($Profile -replace '\.[^.]*$', '') })
    if (-not $n) { $n = $Profile }
    $n = ($n -replace '["/\\\[\]:;|=,+*?<>@]', '').Trim().TrimEnd('.')
    if ($n.Length -gt 20) { $n = $n.Substring(0, 20) }
    return $n
}

function Select-ThisPcMainUser {
    # the last one who signed in, unless that account is named like a support account; then the other user whose profile was
    # used most recently (support-named accounts only when there is nobody else). Returns the user object, or $null.
    param([object[]]$Users)
    $u = @($Users | Where-Object { $_ })
    if ($u.Count -eq 0) { return $null }
    $last = @($u | Where-Object { $_.last_signed_in })[0]
    if ($last -and -not (Test-ThisPcSupportName $last.name) -and -not (Test-ThisPcSupportName $last.profile)) { return $last }
    $people = @($u | Where-Object { -not (Test-ThisPcSupportName $_.name) -and -not (Test-ThisPcSupportName $_.profile) })
    $pool = $(if ($people.Count) { $people } else { $u })
    return @($pool | Sort-Object @{ Expression = { if ($_.last_used) { [string]$_.last_used } else { '' } }; Descending = $true }, name)[0]
}

# ------------------------------------------------------------------ the whole read

function Read-ThisPc {
    # Reads the running Windows: the machine's programs, every user's own programs (a signed-in user's from HKEY_USERS, a signed-out
    # user's NTUSER.DAT loaded for a moment, which needs administrator rights), the Store apps, the users and which one is the main
    # user. Never throws for one user's list: it is named in Notes instead.
    #   -Software / -Users: the keys to read instead of HKLM\SOFTWARE and HKEY_USERS (the checks); -NoHiveLoad: never load a hive.
    # Returns Pc, Windows, ManagedBy, Programs, StoreApps, Users, Notes.
    param([Microsoft.Win32.RegistryKey]$Software = $null, [Microsoft.Win32.RegistryKey]$Users = $null, [switch]$NoHiveLoad,
          [hashtable]$LocalAccounts = $null, [hashtable]$AdminSids = $null, [string]$Pc = $env:COMPUTERNAME, [bool]$CheckFolders = $true)
    $ownSoftware = $false
    if ($null -eq $Software) { $Software = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64').OpenSubKey('SOFTWARE', $false); $ownSoftware = $true }
    $ownUsers = ($null -eq $Users)
    if ($ownUsers) { $Users = [Microsoft.Win32.RegistryKey]::OpenBaseKey('Users', 'Registry64') }
    if ($null -eq $LocalAccounts) { $LocalAccounts = Get-ThisPcLocalAccounts }
    if ($null -eq $AdminSids) { $AdminSids = Get-ThisPcAdminSids }
    $isAdmin = Test-ThisPcAdmin
    $r = [pscustomobject]@{ Pc = $Pc; Windows = ''; ManagedBy = $null; Programs = (New-Object System.Collections.ArrayList); StoreApps = @(); Users = (New-Object System.Collections.ArrayList); Notes = (New-Object System.Collections.ArrayList) }
    try {
        $r.Windows = Get-ThisPcWindowsName $Software
        $r.ManagedBy = Get-ThisPcManagedBy $Software
        foreach ($p in @(Get-ThisPcPrograms $Software)) { [void]$r.Programs.Add($p) }
        if (-not $NoHiveLoad -and $isAdmin) { [void](Clear-ThisPcStaleHives) }
        $last = Get-ThisPcLastSignedIn $Software
        $sidNames = @{}
        $taken = @{}
        $skipped = @()
        foreach ($pf in @(Get-ThisPcProfiles $Software $CheckFolders)) {
            $loc = $LocalAccounts[$pf.Sid]
            $acct = ''
            try { $acct = (New-Object Security.Principal.SecurityIdentifier($pf.Sid)).Translate([Security.Principal.NTAccount]).Value } catch { }
            $kind = $(if ($pf.Sid -like 'S-1-12-1-*') { 'work' } elseif ($loc) { 'local' } else { 'domain' })
            # two profiles can give one name (kari and kari.CONTOSO): the second one becomes "kari2", or their programs and files would be mixed
            $plainName = Get-ThisPcNewName $(if ($loc) { $loc.Name } else { '' }) $pf.Profile
            $newName = $plainName
            for ($n = 2; $taken.ContainsKey($newName); $n++) { $newName = $plainName.Substring(0, [Math]::Min($plainName.Length, 18)) + $n }
            $taken[$newName] = $true
            $u = [pscustomobject]@{
                name = $newName; sid = $pf.Sid; full_name = ''; account = $acct; kind = $kind; email = ''
                admin = [bool]$AdminSids[$pf.Sid]; last_signed_in = ($last -and $last.Sid -eq $pf.Sid); main = $false
                last_used = $(if ($pf.LastUsed) { $pf.LastUsed.ToString('s') } else { $null }); profile = $pf.Profile
                picture_file = (Get-ThisPcAccountPicture $Software $pf.Sid)   # copied beside the list when it is saved (Save-ThisPcHandoff)
            }
            if ($loc -and $loc.FullName) { $u.full_name = $loc.FullName }
            if ($kind -eq 'work') { $w = Get-ThisPcWorkAccount $Software $pf.Sid; if ($w) { $u.email = $w.Email; if (-not $u.full_name) { $u.full_name = $w.DisplayName } } }
            $sidNames[$pf.Sid] = $u.name
            # the user's own programs (and a Microsoft account's e-mail): from HKEY_USERS when signed in, else from the file
            $reader = { param($root) if ($null -eq $root) { return $null }; $sw = Open-ThisPcKey $root 'Software'; if ($null -eq $sw) { return $null }
                        try { return [pscustomobject]@{ Programs = @(Get-ThisPcPrograms $sw $u.name); Msa = (Get-ThisPcMicrosoftAccount $sw) } } finally { $sw.Close() } }
            $got = $null
            $loaded = Open-ThisPcKey $Users $pf.Sid
            if ($loaded) { try { $got = & $reader $loaded } finally { $loaded.Close() } }
            else {
                $nt = Join-Path $pf.Folder 'NTUSER.DAT'
                if ($NoHiveLoad -or -not $isAdmin) { $skipped += $u.name }
                elseif (Test-Path -LiteralPath $nt) {
                    try { $got = Invoke-WithUserHive $nt $reader } catch { [void]$r.Notes.Add(('Programs installed for {0} only could not be read: {1}' -f $u.name, $_.Exception.Message)) }
                }
            }
            if ($got) {
                foreach ($p in @($got.Programs)) { [void]$r.Programs.Add($p) }
                if ($got.Msa -and -not $u.email) { $u.email = $got.Msa; if ($kind -eq 'local') { $u.kind = 'microsoft' } }
            }
            [void]$r.Users.Add($u)
        }
        if ($skipped.Count) { [void]$r.Notes.Add(('Programs installed for one user only were not read for {0}: that needs administrator rights.' -f ($skipped -join ', '))) }
        if ($script:ThisPcUnloadFailed.Count) { [void]$r.Notes.Add('A user''s registry file could not be closed again. Restart this PC before that user signs in.') }
        $main = Select-ThisPcMainUser @($r.Users)
        if ($main) { $main.main = $true }
        $r.StoreApps = @(Get-ThisPcStoreApps $Software $sidNames)
    } finally {
        if ($ownSoftware -and $Software) { $Software.Close() }
        if ($ownUsers -and $Users) { $Users.Close() }
    }
    return $r
}

function Get-ThisPcWindowsName {
    # "Windows 11 Pro 24H2": ProductName says "Windows 10" on Windows 11 too, so the build number decides
    param([Microsoft.Win32.RegistryKey]$Software)
    $k = Open-ThisPcKey $Software 'Microsoft\Windows NT\CurrentVersion'
    if ($null -eq $k) { return '' }
    try {
        $n = [string](Get-ThisPcValue $k 'ProductName' 'Windows')
        $b = 0; [void][int]::TryParse([string](Get-ThisPcValue $k 'CurrentBuildNumber' '0'), [ref]$b)
        if ($b -ge 22000) { $n = $n -replace '^Windows 10', 'Windows 11' }
        $v = [string](Get-ThisPcValue $k 'DisplayVersion' (Get-ThisPcValue $k 'ReleaseId' ''))
        return (($n + ' ' + $v).Trim())
    } finally { $k.Close() }
}

function Get-ThisPcManagedBy {
    # the organisation that manages this PC, or $null. A domain the PC is joined to; else the Entra ID organisation it is
    # joined to (SYSTEM\...\CloudDomainJoin\TenantInfo); else a device-management enrolment with a server (SOFTWARE\Microsoft\Enrollments).
    param([Microsoft.Win32.RegistryKey]$Software)
    try { $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop; if ($cs.PartOfDomain -and $cs.Domain) { return [string]$cs.Domain } } catch { }
    try {
        $t = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\CloudDomainJoin\TenantInfo', $false)
        if ($t) {
            try {
                foreach ($id in @($t.GetSubKeyNames())) { $x = Open-ThisPcKey $t $id; if ($x) { try { $dn = [string](Get-ThisPcValue $x 'DisplayName' ''); if ($dn) { return $dn } } finally { $x.Close() } } }
            } finally { $t.Close() }
        }
    } catch { }
    $en = Open-ThisPcKey $Software 'Microsoft\Enrollments'
    if ($en) {
        try {
            foreach ($id in @($en.GetSubKeyNames())) {
                $x = Open-ThisPcKey $en $id
                if ($null -eq $x) { continue }
                try {
                    $upn = [string](Get-ThisPcValue $x 'UPN' ''); $srv = [string](Get-ThisPcValue $x 'DiscoveryServiceFullURL' '')
                    if ($upn -match '@(.+)$') { return $Matches[1] }
                    if ($srv -match '^https?://([^/]+)') { return $Matches[1] }
                } finally { $x.Close() }
            }
        } finally { $en.Close() }
    }
    return $null
}

# ------------------------------------------------------------------ matching and the list

function Get-ThisPcPingetMap {
    # Pinget's own match of this PC's programs ("pinget list", read from the running registry): @{ <uninstall key name, lower case> =
    # <winget id> }. An empty map when Pinget is not there, has no network, or answers nothing in time. The first run downloads
    # winget's index into $AppRoot.
    param([string]$Pinget, [string]$AppRoot, [int]$Seconds = 180)
    $map = @{}
    if (-not $Pinget -or -not (Test-Path -LiteralPath $Pinget -PathType Leaf)) { return $map }
    try {
        $r = Invoke-CapturedProcess $Pinget @('list', '--output', 'json', '--disable-interactivity') $Seconds @{ PINGET_APPROOT = $AppRoot }
        if ($r.TimedOut -or $r.ExitCode -ne 0 -or -not $r.Out.Trim()) { return $map }
        $j = $r.Out | ConvertFrom-Json
    } catch { return $map }
    foreach ($m in @(Get-Opt $j 'Matches' @())) {
        if ($null -eq $m) { continue }
        $id = [string](Get-Opt $m 'Id' '')
        if (-not $id -or $id -like 'ARP\*' -or $id -like 'MSIX\*' -or [string](Get-Opt $m 'SourceName' 'winget') -ne 'winget') { continue }
        $local = [string](Get-Opt $m 'LocalId' '')
        if ($local -like 'ARP\*') { $map[($local -split '\\')[-1].ToLowerInvariant()] = $id }
        foreach ($pc in @(Get-Opt $m 'ProductCodes' @())) { if ($pc) { $map[([string]$pc).ToLowerInvariant()] = $id } }
    }
    return $map
}

function Get-ThisPcCatalogIndex {
    # W11PPI's catalogue by comparable name (ConvertTo-MatchName): name -> the catalogue package. $Config: a config with Packs imported.
    param($Config)
    $ix = @{}
    $soft = Get-Opt $Config 'software' $null
    if ($null -eq $soft) { return $ix }
    foreach ($cat in $soft.PSObject.Properties) {
        if ($cat.Name -eq 'app_transfer') { continue }
        foreach ($p in @($cat.Value)) {
            if ($null -eq $p -or -not $p.id) { continue }
            $n = ConvertTo-MatchName ([string](Get-Opt $p 'name' $p.id))
            if ($n -and -not $ix.ContainsKey($n)) { $ix[$n] = $p }
        }
    }
    return $ix
}

function ConvertTo-ThisPcHandoff {
    # The read PC as a format 1 hand-off list. Each program, in this order:
    #   not moved (runtime, driver, maker, update, other) -> not_moved;
    #   its name is a catalogue program's name -> the catalogue's manager and id, "sure", ticked;
    #   Pinget matched its installer to a winget id -> manager "winget" (a catalogue box ticks through the entry's sources), "likely", unticked;
    #   nothing -> not_matched (W11PPI searches online on the new PC, then "install by hand").
    # Store apps go to not_moved. Adds "users", which readers before this one ignore.
    param($Read, $Config = $null, [hashtable]$PingetMap = @{}, [string]$WrittenBy = 'W11PPI Read this PC', [datetime]$When = (Get-Date))
    $ix = $(if ($Config) { Get-ThisPcCatalogIndex $Config } else { @{} })
    $pk = New-Object System.Collections.ArrayList; $nm = New-Object System.Collections.ArrayList; $nv = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($p in @($Read.Programs | Sort-Object @{ Expression = { if ($_.User) { 1 } else { 0 } } }, Name)) {
        $mn = ConvertTo-MatchName $p.Name
        $dk = $(if ($mn) { $mn } else { $p.Name.ToLowerInvariant() })
        if ($seen.ContainsKey($dk)) { continue }                     # the same program machine-wide and for a user, or 32- and 64-bit
        $seen[$dk] = $true
        $why = Get-ThisPcNotMovedWhy $p.Name $p.Publisher
        if ($why) { [void]$nv.Add([ordered]@{ name = $p.Name; why = $why }); continue }
        $cat = $(if ($mn) { $ix[$mn] } else { $null })
        if ($cat) {
            if ($seen.ContainsKey('id:' + ([string]$cat.id).ToLowerInvariant())) { continue }
            $seen['id:' + ([string]$cat.id).ToLowerInvariant()] = $true
            [void]$pk.Add([ordered]@{ manager = [string]$cat.manager; id = [string]$cat.id; name = $p.Name; was = $p.Version; user = $p.User; match = 'sure'; ticked = $true })
            continue
        }
        $wid = $PingetMap[([string]$p.Key).ToLowerInvariant()]
        if ($wid -and $seen.ContainsKey('id:' + $wid.ToLowerInvariant())) { continue }   # one package, several entries (language editions)
        if ($wid) {
            $seen['id:' + $wid.ToLowerInvariant()] = $true
            $c2 = $(if ($Config) { Find-CatalogPackage $Config 'winget' $wid } else { $null })
            $e = [ordered]@{ manager = 'winget'; id = $wid; name = $p.Name; was = $p.Version; user = $p.User; match = 'likely'; ticked = $false }
            if ($c2 -and [string]$c2.manager -ne 'winget') { $e.sources = [ordered]@{ ([string]$c2.manager) = [string]$c2.id } }
            [void]$pk.Add($e)
            continue
        }
        [void]$nm.Add([ordered]@{ name = $p.Name; publisher = $p.Publisher; was = $p.Version; user = $p.User })
    }
    foreach ($a in @($Read.StoreApps)) { [void]$nv.Add([ordered]@{ name = $a.Name; why = 'other'; detail = 'Store app: install it from the Microsoft Store'; user = $a.User }) }
    $users = @($Read.Users | ForEach-Object { [ordered]@{ name = $_.name; full_name = $_.full_name; account = $_.account; kind = $_.kind; email = $_.email; admin = [bool]$_.admin; last_signed_in = [bool]$_.last_signed_in; main = [bool]$_.main; last_used = $_.last_used; profile = $_.profile; picture = '' } })
    return [ordered]@{
        format = 1; from_pc = $Read.Pc; read_on = $When.ToString('s'); windows = $Read.Windows; managed_by = $Read.ManagedBy; written_by = $WrittenBy
        packages = @($pk); organisation = @(); not_matched = @($nm); not_moved = @($nv); users = $users; notes = @($Read.Notes); used_on = @()
    }
}

function Get-ThisPcFolderName {
    # the spec's <PC>: the computer name, characters outside [A-Za-z0-9_-] replaced by _
    param([string]$Pc)
    $n = ([string]$Pc) -replace '[^A-Za-z0-9_-]', '_'
    if (-not $n) { $n = 'PC' }
    return $n
}

function Save-ThisPcHandoff {
    # Writes <Root>\w11ppi\app-transfer\<PC>-<yyyy-MM-dd>[-<n>]\<PC>-<date>.json (UTF-8 without BOM) and "Install these programs.cmd"
    # (ASCII, CRLF). -<n> only when the folder is already there. With -Read, each user's account picture is copied to
    # users\<name><ext> in that folder and the list's "picture" names it (relative to the folder). Returns the list's path.
    param([string]$Root, $Handoff, [datetime]$When = (Get-Date), $Read = $null)
    $base = (Get-ThisPcFolderName $Handoff.from_pc) + '-' + $When.ToString('yyyy-MM-dd')
    $at = Join-Path ([IO.Path]::GetFullPath($Root)) 'w11ppi\app-transfer'
    $dir = Join-Path $at $base
    $n = 1
    while (Test-Path -LiteralPath $dir) { $n++; $dir = Join-Path $at ($base + '-' + $n) }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if ($Read) {
        foreach ($u in @($Handoff.users)) {
            $src = [string](@($Read.Users | Where-Object { $_.name -eq $u.name })[0].picture_file)
            if (-not $src -or -not (Test-Path -LiteralPath $src -PathType Leaf)) { continue }
            $stem = 'users\' + (Get-ThisPcFolderName $u.name); $ext = [IO.Path]::GetExtension($src).ToLowerInvariant()
            $rel = $stem + $ext
            for ($k = 2; Test-Path -LiteralPath (Join-Path $dir $rel); $k++) { $rel = "$stem-$k$ext" }   # two names can become the same file name
            try {
                New-Item -ItemType Directory -Force -Path (Join-Path $dir 'users') | Out-Null
                Copy-Item -LiteralPath $src -Destination (Join-Path $dir $rel) -Force
                $u.picture = $rel
            } catch { }
        }
    }
    $path = Join-Path $dir ($base + '.json')
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $Handoff -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText((Join-Path $dir 'Install these programs.cmd'), (Get-RunnerCmdText), [Text.Encoding]::ASCII)
    return $path
}

function Write-ThisPcMoveInCmd {
    # A hand-off folder that holds the users' files too starts the runner as "Move in from <PC>.cmd" (programs, then files);
    # it takes the place of "Install these programs.cmd" (the same lines but the rem line). Returns the .cmd's path.
    param([string]$Folder, [string]$Pc)
    $n = Get-ThisPcFolderName $Pc
    $p = Join-Path $Folder ('Move in from ' + $n + '.cmd')
    [IO.File]::WriteAllText($p, (Get-RunnerCmdText $n), [Text.Encoding]::ASCII)
    Remove-Item -LiteralPath (Join-Path $Folder 'Install these programs.cmd') -Force -ErrorAction SilentlyContinue
    return $p
}

function Get-ThisPcResultText {
    # the short result the technician reads: what was read, and where it went
    param($Read, $Handoff, [string]$Path)
    $us = @($Handoff.users | ForEach-Object { $_.name + $(if ($_.main) { ' (main user)' } elseif ($_.last_signed_in) { ' (last signed in)' } else { '' }) })
    $l = @(
        ('W11PPI: read this PC ({0}, {1})' -f $Handoff.from_pc, $Handoff.windows),
        ('  Users     : {0}' -f $(if ($us.Count) { $us -join ', ' } else { 'none found' })),
        ('  Programs  : {0} matched, {1} to search online on the new PC, {2} not moved' -f @($Handoff.packages).Count, @($Handoff.not_matched).Count, @($Handoff.not_moved).Count)
    )
    foreach ($n in @($Read.Notes)) { $l += ('  Note      : ' + $n) }
    if ($Path) { $l += ('Saved to ' + (Split-Path $Path)) }
    return $l
}

function Get-ThisPcTranscriptBody {
    # What a PowerShell transcript holds between its header and its footer (each framed by lines of asterisks). Read-ThisPc.ps1
    # -Wait prints this from the administrator copy's -Log file.
    param([string]$Path)
    $lines = @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue)
    $stars = @(for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\*{10,}$') { $i } })
    if ($stars.Count -lt 3) { return $lines }
    if ($stars[2] - $stars[1] -lt 2) { return @() }
    return @($lines[($stars[1] + 1)..($stars[2] - 1)] | Where-Object { $_ -notmatch '^PS>' })
}

function Get-ReadThisPcCmdText {
    # "Read this PC.cmd" at the stick's \w11ppi\ (ASCII, CRLF). It starts the reader in \w11ppi\runner\ and saves to this stick.
    # "%~d0\." and not "%~d0\": a path ending in a backslash would escape the closing quote.
    $l = @(
        '@echo off',
        'rem W11PPI: reads the users and programs of this running Windows into an App Transfer list on this stick.',
        'set "READER=%~dp0runner\Read-ThisPc.ps1"',
        'if not exist "%READER%" (',
        '  echo The W11PPI reader is not on this stick: \w11ppi\runner\Read-ThisPc.ps1 is missing.',
        '  pause',
        '  exit /b 1',
        ')',
        'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%READER%" -Out "%~d0\."',
        'pause'
    )
    return (($l -join "`r`n") + "`r`n")
}
