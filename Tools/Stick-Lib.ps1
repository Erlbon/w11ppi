# Stick-Lib.ps1 - W11PPI's own install stick (no Rufus, no Ventoy). Dot-sourced by New-UsbStick.ps1 and tests\check.ps1. ASCII only.
#
# The stick (GPT, built by New-UsbStick.ps1):
#   partition 1  FAT32  W11PPI-BOOT  Windows Boot Manager from the ISO (\EFI\BOOT\bootx64.efi), \boot\boot.sdi, OUR menu
#                                    (\EFI\Microsoft\Boot\BCD, made from the ISO's own menu), and ONE shared WinPE, w11ppi\boot.wim
#   partition 2  NTFS   W11PPI       w11ppi\stick.id, $WinPEDriver$, and one folder per Windows installer:
#                                    win\<name>\  = the ISO unpacked, its answer file, sources\$OEM$\$1\Deploy, w11ppi-name.txt
# The menu line "W11PPI - install Windows" boots w11ppi\boot.wim from the boot partition as a ramdisk (as Microsoft's media do: a
# WIM on the NTFS partition was "not accessible", 0xc000000e, in the first VM run). One shared WinPE keeps the boot partition
# at a fixed size however many installers the stick holds. It is Setup's image of the newest
# ISO's boot.wim with a winpeshl.ini and our start script added. The start script finds the stick, lists the installers in
# win\ (none to choose when there is only one) and runs win\<name>\setup.exe /unattend:win\<name>\autounattend.xml: Setup runs
# from the stick, so $OEM$ (Deploy to C:\Deploy) works as on a plain Rufus stick (proved in the VM run). install.wim stays on
# NTFS (no 4 GB limit). The menu has no timeout: nothing starts by itself. Later the Ianitor rescue WinPE may take the shared
# WinPE's place and run the same start script.

$script:StickMarker = 'w11ppi\stick.id'

function Get-StickImageName {
    # The folder name for an ISO on the stick: its file name in lower case, letters, digits and dashes only, at most 40 characters.
    # A longer name is cut at the last dash before 40, so no word is cut in half:
    # "Windows 11 (25H2) Enterprise LTSC 26200.6584 ESD en-US.iso" -> "windows-11-25h2-enterprise-ltsc-26200"
    param([string]$IsoPath)
    $n = [IO.Path]::GetFileNameWithoutExtension($IsoPath).ToLowerInvariant()
    $n = [regex]::Replace($n, '[^a-z0-9]+', '-').Trim('-')
    if ($n.Length -gt 40) {
        $cut = $n.Substring(0, 41).LastIndexOf('-')
        $n = $(if ($cut -gt 0) { $n.Substring(0, $cut) } else { $n.Substring(0, 40) })
    }
    if (-not $n) { $n = 'windows' }
    return $n
}

$script:StickMenuLine = 'W11PPI - install Windows'   # the boot menu line (ASCII only: the text menu is not trusted with more)
# the line when the stick carries the Ianitor rescue WinPE as its shared WinPE (New-UsbStick -RescuePe)
$script:StickMenuLineRescue = 'IANITOR - WindowsPE Rescue disk and Pre-Installer'

function Get-StickListName {
    # What the installer list in WinPE shows for an ISO: its file name, at most 60 characters, with only letters, digits, space and
    # . _ - ( ) + , kept (anything else becomes _): cmd would read ! % & | < > ^ as commands.
    param([string]$IsoPath)
    $n = [regex]::Replace([IO.Path]::GetFileNameWithoutExtension($IsoPath), '[^A-Za-z0-9 ._()+,-]', '_')
    if ($n.Length -gt 60) { $n = $n.Substring(0, 57) + '...' }
    return $n
}

function Test-StickDisk {
    # Reasons this disk must NOT be wiped for a stick; none = it may be. $Disk is a Get-Disk object (or a stand-in with the same
    # properties): only a USB disk that holds neither the running Windows nor its boot files, and is big enough.
    # -AllowVirtual also accepts a mounted virtual disk (VHD/VHDX, bus "File Backed Virtual"): the stick for a Hyper-V test run.
    param($Disk, [int64]$MinBytes = 8GB, [switch]$AllowVirtual)
    $why = @()
    if (-not $Disk) { return @('no such disk') }
    $okBus = @('USB') + $(if ($AllowVirtual) { @('File Backed Virtual') } else { @() })
    if ($okBus -notcontains [string]$Disk.BusType) { $why += "it is not a USB disk (bus: $($Disk.BusType))" }
    if ($Disk.IsBoot) { $why += 'the running Windows started from it' }
    if ($Disk.IsSystem) { $why += 'it holds the running Windows boot files' }
    if ([int64]$Disk.Size -lt $MinBytes) { $why += ('it is too small ({0:n1} GB; at least {1:n0} GB)' -f ([int64]$Disk.Size / 1GB), ($MinBytes / 1GB)) }
    return @($why)
}

function Get-StickDiskVolumes {
    # What is on a disk now, one object per partition (not Windows' small reserved one): Letter, Label, Used and Size (bytes), DriveType, UniqueId, HasFiles ($null = Windows
    # cannot say: encrypted, or made by another system). Only reads.
    param([int]$Number)
    foreach ($p in @(Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Where-Object { $_.Type -ne 'Reserved' })) {
        $v = Get-Volume -Partition $p -ErrorAction SilentlyContinue
        $o = [pscustomobject]@{ Letter = ([string]$p.DriveLetter).Trim([char]0, ' '); Label = [string]$v.FileSystemLabel; Size = [int64]$p.Size; Used = [int64]0
            DriveType = [string]$v.DriveType; UniqueId = [string]$v.UniqueId; HasFiles = $null }
        if ($v -and [int64]$v.Size -gt 0) {
            $o.Size = [int64]$v.Size; $o.Used = [int64]$v.Size - [int64]$v.SizeRemaining
            $root = $(if ($o.Letter) { $o.Letter + ':\' } else { $o.UniqueId })
            try { $o.HasFiles = [bool]@([IO.Directory]::GetFileSystemEntries($root) | Where-Object { @('System Volume Information', '$RECYCLE.BIN') -notcontains (Split-Path $_ -Leaf) }).Count } catch { }
        }
        $o
    }
}

function Get-StickDiskText {
    # The lines that show what a wipe would take, for -ListDisks and the question before the wipe
    param($Volumes)
    if (-not @($Volumes).Count) { return 'no partitions on it' }
    foreach ($v in @($Volumes)) {
        '{0} {1}: {2}' -f $(if ($v.Letter) { $v.Letter + ':' } else { '(no letter)' }), $(if ($v.Label) { "'$($v.Label)'" } else { '(no name)' }),
            $(if ($null -eq $v.HasFiles) { '{0:n1} GB, cannot be read here (encrypted, or made by another system)' -f ($v.Size / 1GB) }
              elseif (-not $v.HasFiles) { '{0:n1} GB, empty' -f ($v.Size / 1GB) }
              else { '{0:n1} GB used of {1:n1} GB' -f ($v.Used / 1GB), ($v.Size / 1GB) })
    }
}

function Get-StickWipeDoubts {
    # Why this disk may not be the stick the user means; none = an empty stick
    param($Volumes)
    if (@($Volumes | Where-Object { $_.HasFiles -ne $false }).Count) { 'there is something on it' }
    if (@($Volumes | Where-Object { $_.DriveType -and $_.DriveType -ne 'Removable' }).Count) { 'Windows calls it a fixed disk (an external hard disk or SSD), not a stick' }
}

function Get-StickInputsOnDisk {
    # Which of the files and folders the build reads are on the disk it would wipe
    param($Volumes, [string[]]$Paths)
    $ids = @($Volumes | ForEach-Object { $_.UniqueId } | Where-Object { $_ })
    foreach ($p in $Paths) { if ($ids -contains [string](Get-Volume -FilePath $p -ErrorAction SilentlyContinue).UniqueId) { $p } }
}

function New-StickWinpeshl {
    # winpeshl.ini for the stick's boot.wim: WinPE starts its devices (wpeinit), then our start script instead of Setup's own start.
    return ("[LaunchApps]`r`n" +
            "%SYSTEMROOT%\System32\wpeinit.exe`r`n" +
            "%SYSTEMROOT%\System32\cmd.exe, /c %SYSTEMROOT%\System32\w11ppi-start.cmd`r`n")
}

function New-StickStartScript {
    # The start script put into the shared WinPE: find the drive with \w11ppi\stick.id (WinPE gives the stick a letter of its own
    # choosing; X: is WinPE itself). With several W11PPI sticks plugged in, the one whose stick.id matches the copy inside this
    # WinPE (System32\w11ppi-stick.id, the same build line; W11PPI_ID overrides the path for the tests) wins, else the first
    # found. List the installers in \win\ (folders with a setup.exe; each shows its w11ppi-name.txt, else
    # the folder name), let the user pick by number (no choice when there is one; Enter alone, a wrong number or anything but
    # digits asks again, so quotes, & or spaces never reach a cmd line; 0 = a command prompt), then run that folder's Setup with that folder's answer file. Nothing starts without a key press when
    # there are several. If Setup ends without restarting, a command prompt stays open; "wpeutil reboot" restarts.
    $lines = @(
        '@echo off',
        'setlocal enabledelayedexpansion',
        'title W11PPI',
        'set STICK=',
        'set FIRST=',
        'set WANT=',
        'if not defined W11PPI_ID set W11PPI_ID=%SYSTEMROOT%\System32\w11ppi-stick.id',
        'if exist "%W11PPI_ID%" set /p WANT=<"%W11PPI_ID%"',
        'for %%d in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if exist %%d:\w11ppi\stick.id (',
        '  if not defined FIRST set FIRST=%%d:',
        '  set HAVE=',
        '  set /p HAVE=<%%d:\w11ppi\stick.id',
        '  if defined WANT if not defined STICK if "!HAVE!"=="!WANT!" set STICK=%%d:',
        ')',
        'if not defined STICK if defined FIRST (',
        '  set STICK=!FIRST!',
        '  if defined WANT echo W11PPI: no drive holds the stick this WinPE came from; using the first W11PPI stick, !FIRST!',
        ')',
        'if not defined STICK goto nostick',
        'set N=0',
        'for /d %%f in (%STICK%\win\*) do if exist "%%f\setup.exe" (',
        '  set /a N+=1',
        '  set "DIR!N!=%%~nxf"',
        '  set "NAME!N!=%%~nxf"',
        '  if exist "%%f\w11ppi-name.txt" set /p NAME!N!=<"%%f\w11ppi-name.txt"',
        ')',
        'if %N%==0 goto noinstaller',
        'set PICK=1',
        'if %N%==1 goto run',
        ':ask',
        'cls',
        'echo.',
        'echo   W11PPI - which Windows to install',
        'echo.',
        'for /l %%i in (1,1,%N%) do echo     %%i   !NAME%%i!',
        'echo.',
        'echo     0   command prompt',
        'echo.',
        'set PICK=',
        'set /p PICK=  Number, then Enter: ',
        'if not defined PICK goto ask',
        'set "PICK=!PICK:"=!"',
        'if not defined PICK goto ask',
        'for /f "delims=0123456789" %%x in ("!PICK!") do goto ask',
        'if "%PICK%"=="0" goto prompt',
        'if not defined DIR%PICK% goto ask',
        ':run',
        'set IMG=!DIR%PICK%!',
        'echo W11PPI: starting Windows Setup from %STICK%\win\!IMG!',
        '%STICK%\win\!IMG!\setup.exe /unattend:%STICK%\win\!IMG!\autounattend.xml',
        'echo.',
        'echo Windows Setup ended without restarting. Type  wpeutil reboot  to restart.',
        'goto prompt',
        ':noinstaller',
        'echo.',
        'echo W11PPI: the stick %STICK% has no installer in \win\ (no folder with a setup.exe).',
        'goto prompt',
        ':nostick',
        'echo.',
        'echo W11PPI: the install stick was not found (no drive has \w11ppi\stick.id).',
        'echo The stick may need a driver this PC lacks, or it was pulled out. Type  wpeutil reboot  to restart.',
        ':prompt',
        'cmd /k'
    )
    return (($lines -join "`r`n") + "`r`n")
}

# The menu is made from the ISO's OWN menu (efi\microsoft\boot\bcd; a menu built from nothing, tried first on 27 Nov 2026,
# showed its line as "W11PPI ramdisk" and did not start): its "Windows Setup" entry is Microsoft's working ramdisk
# entry, with every element the boot manager expects. Each menu line is a COPY of that entry, pointed at its own WIM on the
# boot partition (today one line: the shared WinPE); the original entry leaves the menu. The ramdisk options (boot.sdi) stay as the ISO has them:
# "\boot\boot.sdi on the boot partition", so New-UsbStick.ps1 copies boot\boot.sdi there.

function Get-BcdGuid {
    # The first {GUID} in bcdedit's output (its words are in the PC's language, the GUID is not); $null if none.
    param([string]$Text)
    $m = [regex]::Match([string]$Text, '\{[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\}')
    if ($m.Success) { return $m.Value.ToLowerInvariant() } else { return $null }
}

$script:BcdBootmgrGuid = '{9dea862c-5cdd-4e70-acc1-f32b344d4795}'   # the fixed identifier of {bootmgr}, as /v shows it

function Get-BcdTemplateIds {
    # From "bcdedit /store <iso copy> /enum all /v": the GUID of the entry the boot manager starts by default (the ISO's
    # "Windows Setup") and the ramdisk options it uses. /v prints GUIDs instead of names like {default}; the element names
    # (identifier, default, device) are English in every Windows language, the headings are not, so only those are read.
    # ("/enum {default}" on a stick's store fails with "The specified entry type is invalid": seen 27 Nov 2026.)
    param([string]$Text)
    $blocks = @(([string]$Text) -split "(?:`r?`n){2,}" | Where-Object { $_ -match '(?m)^identifier\s+\{' })
    $mgr = @($blocks | Where-Object { $_ -match ('(?m)^identifier\s+' + [regex]::Escape($script:BcdBootmgrGuid)) })[0]
    if (-not $mgr -or $mgr -notmatch '(?m)^default\s+(\{[^}]+\})') { return $null }
    $def = $Matches[1].ToLowerInvariant()
    $entry = @($blocks | Where-Object { $_ -match ('(?m)^identifier\s+' + [regex]::Escape($def)) })[0]
    if (-not $entry -or $entry -notmatch '(?m)^device\s+ramdisk=.*,(\{[^}]+\})\s*$') { return $null }
    return [pscustomobject]@{ Default = $def; RamdiskOptions = $Matches[1].ToLowerInvariant() }
}

function Get-StickBcdEntryCommands {
    # The bcdedit calls that point one copied entry at its installer's boot.wim (pure, so it can be tested).
    # $RamdiskOptions: the ramdisk options object the ISO's entry uses (its GUID, from the entry's device line).
    # The WIM is read from the partition the boot manager started from ([boot], the FAT32 boot partition), as on Microsoft's own
    # media: pointing at the NTFS data partition instead gave "0xc000000e, a required device isn't connected" (VM run, 27 Nov 2026).
    param([string]$Store, [string]$Guid, [string]$Wim, [string]$RamdiskOptions)
    $s = @('/store', $Store)
    $dev = 'ramdisk=[boot]' + $Wim + ',' + $RamdiskOptions
    return , @(
        ($s + @('/set', $Guid, 'device', $dev)),
        ($s + @('/set', $Guid, 'osdevice', $dev)),
        ($s + @('/set', $Guid, 'bootmenupolicy', 'legacy')),   # the plain text menu, drawn by the boot manager itself
        ($s + @('/displayorder', $Guid, '/addlast'))
    )
}

function Get-StickBcdFinishCommands {
    # After the copies: the ISO's own entry leaves the menu (it would boot \sources\boot.wim, which is not on the boot partition),
    # the first installer is highlighted, the menu is always shown and has NO timeout (the ISO's menu has one: it is removed).
    param([string]$Store, [string]$OriginalGuid, [string]$FirstGuid)
    $s = @('/store', $Store)
    return , @(
        ($s + @('/displayorder', $OriginalGuid, '/remove')),
        ($s + @('/default', $FirstGuid)),
        ($s + @('/set', '{bootmgr}', 'displaybootmenu', 'yes')),
        ($s + @('/deletevalue', '{bootmgr}', 'timeout'))
    )
}

function Invoke-BcdEdit {
    # One bcdedit call; its output, or an error with it. -MayFail: a failure is returned as $null (removing a value that is not there).
    param([string[]]$Arguments, [switch]$MayFail)
    $out = & bcdedit.exe @Arguments 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { if ($MayFail) { return $null }; throw ("bcdedit {0} failed: {1}" -f ($Arguments -join ' '), $out.Trim()) }
    return $out
}

function Write-StickBcd {
    # Makes the stick's menu in $Store, which must already be a copy of the ISO's efi\microsoft\boot\bcd. $Entries: objects with
    # Name (menu text) and Wim (\win\<name>\sources\boot.wim). Returns the new entries' GUIDs. Needs administrator rights.
    param([string]$Store, [object[]]$Entries)
    $all = Invoke-BcdEdit @('/store', $Store, '/enum', 'all', '/v')
    $ids = Get-BcdTemplateIds $all
    if (-not $ids) { throw "the ISO's boot menu has no default ramdisk entry to copy ($Store):`r`n$all" }
    $orig = $ids.Default; $rdo = $ids.RamdiskOptions
    $guids = @()
    foreach ($e in $Entries) {
        $g = Get-BcdGuid (Invoke-BcdEdit @('/store', $Store, '/copy', $orig, '/d', $e.Name))
        if (-not $g) { throw "bcdedit /copy gave no new entry for $($e.Name)" }
        foreach ($a in (Get-StickBcdEntryCommands -Store $Store -Guid $g -Wim $e.Wim -RamdiskOptions $rdo)) { [void](Invoke-BcdEdit $a) }
        $guids += $g
    }
    $fin = Get-StickBcdFinishCommands -Store $Store -OriginalGuid $orig -FirstGuid $guids[0]
    foreach ($a in $fin) { [void](Invoke-BcdEdit $a -MayFail:($a -contains '/deletevalue')) }
    return $guids
}

function Add-StickBootWimFiles {
    # Puts files into X:\Windows\System32 of one image of a boot.wim (DISM: needs administrator rights). $Files: hashtable
    # name -> text. The image is mounted in a fresh folder under the temp folder, and always unmounted again (saved only if
    # every file went in).
    param([string]$WimPath, [int]$Index, [hashtable]$Files)
    $mount = Join-Path ([IO.Path]::GetTempPath()) ('w11ppi-mount-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $mount | Out-Null
    (Get-Item -LiteralPath $WimPath).IsReadOnly = $false   # files copied from an ISO are read-only
    Mount-WindowsImage -ImagePath $WimPath -Index $Index -Path $mount | Out-Null
    $ok = $false
    try {
        $sys = Join-Path $mount 'Windows\System32'
        foreach ($k in $Files.Keys) { [IO.File]::WriteAllText((Join-Path $sys $k), [string]$Files[$k], (New-Object System.Text.ASCIIEncoding)) }
        $ok = $true
    } finally {
        if ($ok) { Dismount-WindowsImage -Path $mount -Save | Out-Null } else { Dismount-WindowsImage -Path $mount -Discard | Out-Null }
        Remove-Item $mount -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-SetupImageIndex {
    # Which image of a Windows boot.wim is Setup (normally 2, "Microsoft Windows Setup"); the last one if none says Setup.
    param([string]$WimPath)
    $imgs = @(Get-WindowsImage -ImagePath $WimPath)
    $setup = @($imgs | Where-Object { $_.ImageName -match 'Setup' })
    if ($setup.Count) { return [int]$setup[0].ImageIndex }
    return [int]$imgs[-1].ImageIndex
}

function Test-SameStickDisk {
    # Reasons the disk now under a number is NOT the one the user confirmed ($Expected, read before the prompt): disk numbers
    # shift when a USB disk is pulled or plugged in while the prompt waits. None = the same disk. Pure, so it can be tested.
    param($Expected, $Now)
    if (-not $Now) { return @('the disk is gone') }
    $why = @()
    foreach ($p in 'UniqueId', 'SerialNumber', 'FriendlyName', 'Size') {
        $a = [string]$Expected.$p; $b = [string]$Now.$p
        if ($a.Trim() -ne $b.Trim()) { $why += ("its {0} changed ('{1}' before the prompt, '{2}' now)" -f $p, $a.Trim(), $b.Trim()) }
    }
    return @($why)
}

function ConvertTo-StickRoot {
    # 'E' -> 'E:'; throws when Windows gave the partition no drive letter (automount off, or no free letters), so nothing is
    # written to a broken path.
    param($Letter, [string]$What)
    $l = ([string]$Letter).Trim([char]0, ' ')
    if ($l -notmatch '^[A-Za-z]$') { throw "the $What partition got no drive letter (is automount off, mountvol /N, or are all letters taken?). Give it one in Disk Management and build again." }
    return "${l}:"
}

function Initialize-StickDisk {
    # Wipes disk $Number and makes the two partitions. Returns @{ Boot = 'B:'; Data = 'N:' } (letters Windows picked).
    # $Expected is the Get-Disk object the user confirmed: the disk is read again and checked again (Test-StickDisk and
    # Test-SameStickDisk) right before the wipe, and nothing is wiped if it is not the same allowed disk. Needs administrator rights.
    param([int]$Number, [int64]$BootBytes = 1GB, [Parameter(Mandatory)]$Expected, [switch]$AllowVirtual)
    $d = Get-Disk -Number $Number -ErrorAction SilentlyContinue
    $why = @(Test-StickDisk $d -AllowVirtual:$AllowVirtual) + @(Test-SameStickDisk $Expected $d)
    if ($why.Count) { throw ("disk {0} was NOT wiped: {1}" -f $Number, ($why -join '; ')) }
    if ($d.PartitionStyle -ne 'RAW') { Clear-Disk -Number $Number -RemoveData -RemoveOEM -Confirm:$false }
    Initialize-Disk -Number $Number -PartitionStyle GPT -ErrorAction SilentlyContinue
    # an empty GPT disk can get a small reserved (MSR) partition of its own: the boot partition still comes first after it
    $p1 = New-Partition -DiskNumber $Number -Size $BootBytes -AssignDriveLetter
    Format-Volume -Partition $p1 -FileSystem FAT32 -NewFileSystemLabel 'W11PPI-BOOT' -Confirm:$false | Out-Null
    $p2 = New-Partition -DiskNumber $Number -UseMaximumSize -AssignDriveLetter
    Format-Volume -Partition $p2 -FileSystem NTFS -NewFileSystemLabel 'W11PPI' -Confirm:$false | Out-Null
    $b = ConvertTo-StickRoot (Get-Partition -DiskNumber $Number -PartitionNumber $p1.PartitionNumber).DriveLetter 'boot (FAT32)'
    $n = ConvertTo-StickRoot (Get-Partition -DiskNumber $Number -PartitionNumber $p2.PartitionNumber).DriveLetter 'data (NTFS)'
    return [pscustomobject]@{ Boot = $b; Data = $n }
}

function Copy-IsoTo {
    # Unpacks an ISO into a folder: mounted read-only with a drive letter, robocopy, dismounted again (also on failure).
    param([string]$IsoPath, [string]$Dest)
    $full = (Resolve-Path -LiteralPath $IsoPath).Path
    $img = Mount-DiskImage -ImagePath $full -Access ReadOnly -StorageType ISO -PassThru
    try {
        $letter = ($img | Get-Volume).DriveLetter
        if (-not $letter) { throw "$IsoPath got no drive letter when mounted" }
        & robocopy.exe "${letter}:\" $Dest /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy of $IsoPath failed with exit code $LASTEXITCODE" }
    } finally { Dismount-DiskImage -ImagePath $full | Out-Null }
}
