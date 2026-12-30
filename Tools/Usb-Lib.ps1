# Usb-Lib.ps1 - what Build-Usb.ps1 (command line) and Build-Usb-Gui.ps1 (window) share. Dot-sourced by both. ASCII only.

function New-AnswerFile {
    # The template with the values from the settings file. Only these elements change; everything else (the temporary
    # account, the first-logon commands, the comments) stays as written, so the template remains the file to read and test.
    param([string]$TemplatePath, $S, [string]$OutPath)
    # CultureInfo.GetCultureInfo("anything") succeeds on current Windows (it makes up a culture), so compare with the real list
    $known = @([System.Globalization.CultureInfo]::GetCultures([System.Globalization.CultureTypes]::AllCultures) | ForEach-Object { $_.Name } | Where-Object { $_ })
    if ($S.keyboard -notmatch '^[0-9A-Fa-f]{4}:[0-9A-Fa-f]{8}$' -and $known -notcontains [string]$S.keyboard) { throw "keyboard '$($S.keyboard)' is neither a layout id like 0414:00000414 nor a language tag like nb-NO" }
    foreach ($k in 'ui_language', 'system_locale', 'user_locale') {
        if ($known -notcontains [string]$S.$k) { throw "$k '$($S.$k)' is not a language/region name such as en-US or nb-NO" }
    }
    try { [void][TimeZoneInfo]::FindSystemTimeZoneById([string]$S.time_zone) } catch { throw "time_zone '$($S.time_zone)' is not a Windows time zone id (see tzutil /l)" }
    if ($S.product_key -and $S.product_key -notmatch '^([A-Za-z0-9]{5}-){4}[A-Za-z0-9]{5}$') { throw "product_key '$($S.product_key)' is not 5 groups of 5 characters (or empty, then Setup asks for it)" }
    if ($S.computer_name -ne '*' -and $S.computer_name -notmatch '^[A-Za-z0-9-]{1,15}$') { throw "computer_name '$($S.computer_name)' must be * (let Windows choose) or 1-15 letters, digits or dashes" }
    $xml = New-Object System.Xml.XmlDocument
    $xml.PreserveWhitespace = $true
    $xml.Load($TemplatePath)
    $set = {
        param($name, $value)
        $nodes = @($xml.SelectNodes("//*[local-name()='$name']"))
        if ($nodes.Count -eq 0) { throw "the template has no <$name> element to fill" }
        foreach ($n in $nodes) { $n.InnerText = [string]$value }
    }
    & $set 'UILanguage' $S.ui_language          # both the Setup UI language and the installed one
    & $set 'SystemLocale' $S.system_locale
    & $set 'UserLocale' $S.user_locale
    & $set 'InputLocale' $S.keyboard
    & $set 'TimeZone' $S.time_zone
    & $set 'ComputerName' $S.computer_name
    $pk = @($xml.SelectNodes("//*[local-name()='ProductKey']"))
    if (-not $S.product_key) { foreach ($n in $pk) { [void]$n.ParentNode.RemoveChild($n) } }
    else { foreach ($n in $pk) { foreach ($c in $n.ChildNodes) { if ($c.LocalName -eq 'Key') { $c.InnerText = [string]$S.product_key } } } }
    # plain UTF-8 without a byte-order mark: Windows Setup reads either, Ventoy asks for UTF-8 templates
    $ws = New-Object System.Xml.XmlWriterSettings
    $ws.Encoding = New-Object System.Text.UTF8Encoding($false)
    $w = [System.Xml.XmlWriter]::Create($OutPath, $ws)
    try { $xml.Save($w) } finally { $w.Close() }
}

$script:WindowsIsoCache = @{}
function Test-WindowsIso {
    # Is this ISO file a Windows installer? It is mounted read-only WITHOUT a drive letter (no administrator rights needed, nothing
    # is written, Explorer does not pop up) and must hold sources\boot.wim plus sources\install.wim, .esd or .swm.
    # $true / $false, or $null when the file could not be opened as an ISO (damaged, not an ISO, mounting blocked).
    # An ISO someone already has open in Explorer is read where it is and left mounted. A mount takes about two seconds, so the
    # answer is remembered per file (path, size and time) for as long as the script runs.
    param([string]$Path)
    $f = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if (-not $f) { return $null }
    $key = '{0}|{1}|{2}' -f $f.FullName, $f.Length, $f.LastWriteTimeUtc.Ticks
    if ($script:WindowsIsoCache.ContainsKey($key)) { return $script:WindowsIsoCache[$key] }
    $res = $null; $mounted = $false
    try {
        $img = Get-DiskImage -ImagePath $f.FullName -ErrorAction Stop
        if (-not $img.Attached) { $img = Mount-DiskImage -ImagePath $f.FullName -Access ReadOnly -StorageType ISO -NoDriveLetter -PassThru -ErrorAction Stop; $mounted = $true }
        $vp = [string](@($img | Get-Volume -ErrorAction Stop)[0].Path)
        if ($vp) {
            $src = $vp.TrimEnd('\') + '\sources\'
            $res = [IO.File]::Exists($src + 'boot.wim') -and (@('install.wim', 'install.esd', 'install.swm') | Where-Object { [IO.File]::Exists($src + $_) }).Count -gt 0
        }
    } catch { $res = $null }
    finally { if ($mounted) { Dismount-DiskImage -ImagePath $f.FullName -ErrorAction SilentlyContinue | Out-Null } }
    if ($null -ne $res) { $script:WindowsIsoCache[$key] = $res }
    return $res
}

function New-IsoImage {
    # Writes the folder $SourceDir as an ISO file (ISO 9660 + Joliet, long names) with Windows' own IMAPI: no ADK needed.
    # tests\New-TestVm.ps1 makes its answer-file DVD with it, tests\check.ps1 small Windows-like and Linux-like ISOs.
    param([string]$SourceDir, [string]$Path, [string]$VolumeName = 'W11PPI')
    if (-not ('W11ppiIsoWriter' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
public class W11ppiIsoWriter {
    public static void Write(object stream, string path) {
        IStream s = (IStream)stream;
        System.Runtime.InteropServices.ComTypes.STATSTG st;
        s.Stat(out st, 1);
        long left = st.cbSize;
        byte[] buf = new byte[1024 * 1024];
        IntPtr pRead = Marshal.AllocHGlobal(4);
        try {
            using (FileStream fs = File.Create(path)) {
                while (left > 0) {
                    int n = (int)Math.Min((long)buf.Length, left);
                    s.Read(buf, n, pRead);
                    int got = Marshal.ReadInt32(pRead);
                    if (got <= 0) break;
                    fs.Write(buf, 0, got);
                    left -= got;
                }
            }
        } finally { Marshal.FreeHGlobal(pRead); }
    }
}
'@
    }
    $img = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
    $img.FileSystemsToCreate = 3     # ISO 9660 + Joliet (long names)
    $img.VolumeName = $VolumeName
    $img.Root.AddTree($SourceDir, $false)
    $res = $img.CreateResultImage()
    [W11ppiIsoWriter]::Write($res.ImageStream, $Path)
}

function Get-VentoyIsos {
    # The ISO files on a Ventoy stick (Ventoy lists every .iso below the root), as the paths ventoy.json wants: "/dir/name.iso".
    # Each says what it is: IsWindows ($true / $false / $null = could not be read, see Test-WindowsIso), and HasAnswerFile
    # (ventoy.json already hands it W11PPI's answer file: an earlier build modified its Ventoy entry).
    param([string]$Root)
    $ours = @(Get-VentoyAnswerFileImages (Join-Path $Root 'ventoy\ventoy.json'))
    $out = @()
    foreach ($f in @(Get-ChildItem -Path $Root -Filter '*.iso' -File -Recurse -Depth 4 -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '[\\/]ventoy[\\/]' })) {
        $rel = $f.FullName.Substring($Root.TrimEnd('\').Length).Replace('\', '/')
        $out += [pscustomobject]@{ Path = $rel; SizeGB = [math]::Round($f.Length / 1GB, 1); IsWindows = (Test-WindowsIso $f.FullName)
            HasAnswerFile = [bool](@($ours | Where-Object { $_.ToLower() -eq $rel.ToLower() }).Count) }
    }
    return @($out | Sort-Object Path)
}

function Get-IsoNote {
    # One ISO from Get-VentoyIsos in words, for lists: "Windows installer, has the W11PPI answer file"
    param($Iso)
    $kind = $(if ($Iso.IsWindows -eq $true) { 'Windows installer' } elseif ($Iso.IsWindows -eq $false) { 'not a Windows installer' } else { 'could not be read' })
    return $kind + $(if ($Iso.HasAnswerFile) { ', has the W11PPI answer file' } else { '' })
}

$script:VentoyTemplateMark = '/ventoy/w11ppi/'
function Get-VentoyAnswerFileImages {
    # The ISOs that ventoy.json hands a W11PPI answer file (a template under /ventoy/w11ppi/). Missing or broken file = none.
    param([string]$JsonPath)
    if (-not (Test-Path $JsonPath)) { return @() }
    try { $j = Get-Content $JsonPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return @() }
    if (-not $j -or -not $j.PSObject.Properties['auto_install']) { return @() }
    return @(@($j.auto_install) | Where-Object { $_ -and @(@($_.template) | Where-Object { ([string]$_).StartsWith($script:VentoyTemplateMark, [StringComparison]::OrdinalIgnoreCase) }).Count } | ForEach-Object { [string]$_.image })
}

function Set-VentoyAutoInstall {
    # Makes Ventoy hand an answer file to ONE ISO: adds or replaces its entry in the "auto_install" list of ventoy.json, removes the
    # W11PPI answer file (and the W11PPI menu name) from any other ISO an earlier build gave it to and returns those ISOs, keeps every
    # other setting in the file, saves the old file as ventoy.json.bak first, and writes plain UTF-8 (a byte-order mark would break
    # Ventoy's JSON reader). autosel 1 with no timeout = no menu, the template is used straight away.
    # The ISO is also the entry the boot menu opens on (control VTOY_DEFAULT_IMAGE, no timeout set: nothing boots by itself, so a
    # Setup restart that lands on the stick again does not start a second install). -MenuName shows it under that name
    # (menu_alias); -ThemeDir (the theme folder on the stick, "/ventoy/theme/w11ppi") with -Fonts (its .pf2 files) sets the theme.
    param([string]$JsonPath, [string]$Image, [string]$Template, [string]$MenuName = '', [string]$ThemeDir = '', [string[]]$Fonts = @())
    $j = [pscustomobject]@{}
    if (Test-Path $JsonPath) {
        $raw = Get-Content $JsonPath -Raw -Encoding UTF8   # 5.1 reads ANSI by default and would garble a menu name with a middle dot
        if ($raw.Trim()) { try { $j = $raw | ConvertFrom-Json } catch { throw "ventoy.json is not valid JSON, left untouched: $($_.Exception.Message)" } }
        Copy-Item -Path $JsonPath -Destination ($JsonPath + '.bak') -Force
    } else { New-Item -ItemType Directory -Force -Path (Split-Path $JsonPath) | Out-Null }
    $keep = @(); $dropped = @()
    if ($j.PSObject.Properties['auto_install']) {
        # this ISO's old entry goes (it is written again below); so does a W11PPI answer file on any OTHER ISO (an earlier build
        # for another ISO), else two ISOs would install unattended. Entries with other templates are someone else's: kept.
        foreach ($e in @(@($j.auto_install) | Where-Object { $_ })) {
            $img = [string]$e.image
            $isOurs = @(@($e.template) | Where-Object { ([string]$_).StartsWith($script:VentoyTemplateMark, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
            if ($img.ToLower() -eq $Image.ToLower()) { continue }
            if ($isOurs) { $dropped += $img; continue }
            $keep += $e
        }
    }
    $entry = [pscustomobject]@{ image = $Image; template = @($Template); autosel = 1 }
    Add-Member -InputObject $j -NotePropertyName auto_install -NotePropertyValue (@($keep) + @($entry)) -Force
    $ctl = @()
    if ($j.PSObject.Properties['control']) { $ctl = @(@($j.control) | Where-Object { $_ -and -not $_.PSObject.Properties['VTOY_DEFAULT_IMAGE'] }) }
    Add-Member -InputObject $j -NotePropertyName control -NotePropertyValue (@($ctl) + @([pscustomobject]@{ VTOY_DEFAULT_IMAGE = $Image })) -Force
    if ($MenuName) {
        $aliases = @()
        # the W11PPI name goes from the ISOs that lost the answer file; other names stay
        $droppedLower = @($dropped | ForEach-Object { $_.ToLower() })
        if ($j.PSObject.Properties['menu_alias']) {
            foreach ($a in @(@($j.menu_alias) | Where-Object { $_ })) {
                $img = ([string]$a.image).ToLower()
                if ($img -eq $Image.ToLower()) { continue }
                if ($droppedLower -contains $img -and [string]$a.alias -eq $MenuName) { continue }
                $aliases += $a
            }
        }
        Add-Member -InputObject $j -NotePropertyName menu_alias -NotePropertyValue (@($aliases) + @([pscustomobject]@{ image = $Image; alias = $MenuName })) -Force
    }
    if ($ThemeDir) {
        # the theme is drawn for 1920x1080; the Ventoy version line goes bottom left in a quiet colour
        $theme = [pscustomobject]@{ file = "$ThemeDir/theme.txt"; gfxmode = '1920x1080'; display_mode = 'GUI'; ventoy_left = '5%'; ventoy_top = '95%'; ventoy_color = '#4A5578'; fonts = @($Fonts | ForEach-Object { "$ThemeDir/$_" }) }
        Add-Member -InputObject $j -NotePropertyName theme -NotePropertyValue $theme -Force
    }
    $text = ConvertTo-Json -InputObject $j -Depth 10
    # PowerShell 5.1 writes some characters as \uXXXX (the middle dot in a menu name, & and '): write them as plain UTF-8, as
    # Ventoy's examples do. Quote, backslash and control characters stay escaped.
    $text = [regex]::Replace($text, '\\u([0-9a-fA-F]{4})', { param($m) $c = [Convert]::ToInt32($m.Groups[1].Value, 16); if ($c -lt 0x20 -or $c -eq 0x22 -or $c -eq 0x5C) { $m.Value } else { [string][char]$c } })
    [IO.File]::WriteAllText($JsonPath, $text, (New-Object System.Text.UTF8Encoding($false)))
    return @($dropped)   # the other ISOs that had the W11PPI answer file and lost it
}

function Get-UsbUserFile {
    # per user, outside the repo: where the tools remember things (the Rufus path, the window's defaults). A file left under the old
    # name (LtscDeploy, until 2026-10-20) is copied over once.
    $new = Join-Path $env:APPDATA 'W11PPI\build-usb.json'
    $old = Join-Path $env:APPDATA 'LtscDeploy\build-usb.json'
    if (-not (Test-Path $new) -and (Test-Path $old)) { try { New-Item -ItemType Directory -Force -Path (Split-Path $new) | Out-Null; Copy-Item $old $new } catch { } }
    return $new
}

function Test-RufusExe {
    # Is this file Rufus? By its name (rufus*.exe, also the portable "rufus-4.5p.exe") or by what its version info says.
    param([string]$Path)
    if (-not $Path -or -not (Test-Path $Path -PathType Leaf)) { return $false }
    if ((Split-Path $Path -Leaf) -match '^rufus.*\.exe$') { return $true }
    try { $v = (Get-Item $Path).VersionInfo; return [bool](($v.ProductName + ' ' + $v.FileDescription + ' ' + $v.OriginalFilename) -match 'Rufus') } catch { return $false }
}

function Save-RufusPath {
    # Remembers where the user said Rufus is, so nobody has to search the disk. Returns $false (and saves nothing) when the file is not Rufus.
    param([string]$Path, [string]$UserFile = '')
    if (-not (Test-RufusExe $Path)) { return $false }
    if (-not $UserFile) { $UserFile = Get-UsbUserFile }
    New-Item -ItemType Directory -Force -Path (Split-Path $UserFile) | Out-Null
    $j = [pscustomobject]@{}
    if (Test-Path $UserFile) { try { $j = Get-Content $UserFile -Raw | ConvertFrom-Json } catch { } }
    Add-Member -InputObject $j -NotePropertyName rufus_path -NotePropertyValue ([string]$Path) -Force
    $j | ConvertTo-Json | Set-Content -Path $UserFile -Encoding ASCII
    return $true
}

function Find-Rufus {
    # Rufus is one portable exe (no installer needed). The path the user pointed at comes first, then PATH and the places
    # people leave it; no search of the disk. $null = not found (the window then offers "Locate Rufus...").
    param([string]$UserFile = '')
    if (-not $UserFile) { $UserFile = Get-UsbUserFile }
    if (Test-Path $UserFile) {
        try { $saved = [string](Get-Content $UserFile -Raw | ConvertFrom-Json).rufus_path; if (Test-RufusExe $saved) { return $saved } } catch { }
    }
    $c = Get-Command rufus.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($d in @((Join-Path $env:USERPROFILE 'Downloads'), (Join-Path $env:USERPROFILE 'Desktop'), (Join-Path $env:ProgramFiles 'Rufus'), (Join-Path ${env:ProgramFiles(x86)} 'Rufus'), (Join-Path $env:LOCALAPPDATA 'Programs\Rufus'))) {
        $f = Get-ChildItem -Path $d -Filter 'rufus*.exe' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($f) { return $f.FullName }
    }
    return $null
}

function Get-UsbSticks {
    # Removable drives with a drive letter, plus USB-attached disks that call themselves fixed (some sticks and USB SSDs do).
    # One object each: Letter, Label, FileSystem, SizeGB, FreeGB, HasWindows (a Windows installer is on it: sources\boot.wim, or on a
    # Ventoy stick at least one Windows ISO), IsVentoy, Isos (Get-VentoyIsos).
    $vols = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Removable' })
    try {
        foreach ($d in @(Get-Disk -ErrorAction Stop | Where-Object { $_.BusType -eq 'USB' })) {
            foreach ($p in @(Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter })) {
                $v = Get-Volume -DriveLetter $p.DriveLetter -ErrorAction SilentlyContinue
                if ($v -and (@($vols | ForEach-Object { $_.DriveLetter }) -notcontains $v.DriveLetter)) { $vols += $v }
            }
        }
    } catch { }   # Get-Disk can need administrator rights: the removable volumes above still work
    $out = @()
    foreach ($v in @($vols | Sort-Object DriveLetter)) {
        $root = '{0}:\' -f $v.DriveLetter
        $isVentoy = [bool](($v.FileSystemLabel -eq 'Ventoy') -or (Test-Path (Join-Path $root 'ventoy') -PathType Container))
        $isos = $(if ($isVentoy) { @(Get-VentoyIsos $root) } else { @() })
        # a Ventoy stick holds ISO files instead of an unpacked installer: it is "ready" when at least one of them is a Windows installer
        $out += [pscustomobject]@{ Letter = [string]$v.DriveLetter; Label = [string]$v.FileSystemLabel; FileSystem = [string]$v.FileSystem
            SizeGB = [math]::Round($v.Size / 1GB, 1); FreeGB = [math]::Round($v.SizeRemaining / 1GB, 1)
            IsVentoy = $isVentoy; Isos = $isos
            HasWindows = [bool]($(if ($isVentoy) { @($isos | Where-Object { $_.IsWindows -eq $true }).Count -gt 0 } else { Test-Path (Join-Path $root 'sources\boot.wim') })) }
    }
    return @($out)
}

function Get-RunScripts {
    # The exported scripts (Run-<name>.ps1) in Deploy\Presets: Name (without Run- and .ps1), Path, Where ("default" = the one that starts
    # by itself, otherwise the folder it is in), HasPassword (an initial password in plain text is in it).
    param([string]$DeploySource)
    $dir = Join-Path $DeploySource 'Presets'
    $out = @()
    if (-not (Test-Path $dir)) { return @() }
    foreach ($f in @(Get-ChildItem -Path $dir -Filter 'Run-*.ps1' -File -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName)) {
        $t = [IO.File]::ReadAllText($f.FullName)
        $has = [bool]($t -match "(?m)^\`$InitialPassword\s*=\s*'(?!')")
        $rel = (Split-Path $f.FullName -Parent).Substring($dir.Length).Trim('\')
        $out += [pscustomobject]@{ Name = ($f.BaseName -replace '^Run-', ''); Path = $f.FullName; Where = $(if ($rel) { $rel } else { 'Presets' }); HasPassword = $has }
    }
    return @($out)
}

$script:ShippedProfileFiles = @('example.json', 'EXAMPLE-PC-2026-12-06.json')   # the examples in Profiles\Machines and Profiles\Records
function Get-PrivateProfileFiles {
    # The owner's own files under Deploy\Profiles that stay off this stick (full paths): every machine file but the chosen one, every list of
    # what a PC had but the one the chosen machine's default profile points at, and the profiles that point at a list left out (without
    # it they would install next to nothing). They name accounts, networks and PCs, and C:\Deploy can be read by every user of the PC.
    param([string]$DeploySource, [string]$Machine)
    $dir = Join-Path $DeploySource 'Profiles'
    $read = { param($f) if (Test-Path -LiteralPath $f -PathType Leaf) { Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json } }
    $default = [string](& $read (Join-Path $DeploySource 'config.json')).default_profile
    $m = $(if ($Machine) { & $read (Join-Path $dir "Machines\$Machine.json") })
    if ($m.config.default_profile) { $default = [string]$m.config.default_profile }
    $keep = $script:ShippedProfileFiles + @("$Machine.json")
    $left = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $p = & $read $f.FullName
        if (-not $p.record) { continue }
        $rec = Split-Path ([string]$p.record) -Leaf
        if ([string]$p.name -eq $default) { $keep += $rec } elseif ($script:ShippedProfileFiles -notcontains $rec) { $left += $f.FullName }
    }
    return @($left) + @(foreach ($sub in 'Machines', 'Records') { Get-ChildItem -LiteralPath (Join-Path $dir $sub) -File -Force -ErrorAction SilentlyContinue | Where-Object { $keep -notcontains $_.Name } | ForEach-Object { $_.FullName } })
}

function Get-UsbContents {
    # What would go on the stick: the Deploy files (without work\ and logs), whether pinget.exe is there, and the
    # driver folders for Setup itself (network and storage classes only; they are named <Class>-<inf> by Export-Drivers.ps1).
    # Spare exported scripts (everything in Presets except default\ and the README) are left out: they can hold a plain-text password.
    # So are the owner's own files of other machines (.Private, see Get-PrivateProfileFiles).
    param([string]$DeploySource, [string]$DriversDir, [switch]$IncludeSparePresets, [string]$Machine = '')
    $private = @(Get-PrivateProfileFiles $DeploySource $Machine)
    $exclude = @('work', '__pycache__')
    $files = @(Get-ChildItem -Path $DeploySource -Recurse -File -Force | Where-Object {
        $rel = $_.FullName.Substring($DeploySource.Length + 1); $parts = $rel -split '\\'
        $spare = ($parts[0] -eq 'Presets') -and ($parts.Count -ge 2) -and ($parts[1] -ne 'default') -and -not (($parts.Count -eq 2) -and ($parts[1] -like 'README*'))
        $parts[0] -notin $exclude -and $_.Extension -ne '.log' -and ($IncludeSparePresets -or -not $spare) -and $private -notcontains $_.FullName })
    $setup = @()
    if ($DriversDir -and (Test-Path $DriversDir)) {
        foreach ($m in @(Get-ChildItem -Path $DriversDir -Directory)) {
            foreach ($p in @(Get-ChildItem -Path $m.FullName -Directory | Where-Object { $_.Name -match '^(Net|SCSIAdapter|HDC)-' })) { $setup += [pscustomobject]@{ Machine = $m.Name; Package = $p.Name; Path = $p.FullName } }
        }
    }
    return [pscustomobject]@{
        Files = $files
        Private = $private
        Bytes = [int64](($files | Measure-Object Length -Sum).Sum)
        Biggest = ($files | Sort-Object Length -Descending | Select-Object -First 1)
        PingetPresent = [bool](Test-Path (Join-Path $DeploySource 'Pinget\pinget.exe'))
        SetupDrivers = @($setup)
    }
}
