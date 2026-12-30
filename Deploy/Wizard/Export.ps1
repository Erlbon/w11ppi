# Export.ps1 - "Export script" on the wizard's last page: everything the page lists, as a script that runs the install again with no
# questions (see Run-Template.ps1 for what the script does). The exported script IS the preset: there is no separate loader.

function Export-RunScript {
    # Writes Run-<name>.ps1 (and the double-click launcher Run-<name>.cmd next to it) and returns both paths.
    # $Password = '' keeps the script asking once; otherwise it is written in PLAIN TEXT, on purpose, and the caller must have warned.
    param([string]$Path, $Config, [string]$Summary, [string]$Password = '', [string]$TemplatePath)
    if ($Password -match "[\r\n]") { throw 'The password may not contain a line break.' }
    $name = ([IO.Path]::GetFileNameWithoutExtension($Path)) -replace '^Run-', ''
    if ($name -notmatch '^[A-Za-z0-9._-]{1,40}$') { throw "The name '$name' may only use letters, digits, dot, dash and underscore (1-40)." }
    # The script is a plain ASCII file (Windows PowerShell 5.1 reads one without a byte-order mark as ANSI), so a password with a letter
    # outside ASCII cannot be stored: it used to become a question mark, and the account got a password nobody had typed. Refuse it.
    if ($Password -match '[^\x20-\x7E]') { throw 'The initial password may only use plain ASCII characters (no letters with accents or other national letters): the script is an ASCII file and such a letter would turn into a question mark, so the account would get a different password than the one you typed. Use another password, or untick the box so the script asks once.' }
    $nonAscii = '[^\x00-\x7F]'
    $json = ConvertTo-AsciiJson $Config 10   # letters outside ASCII (computer name, paths) become \u escapes and read back unchanged
    $sum = ($Summary -replace $nonAscii, '?') -replace "(?m)^'@", " '@"        # a line '@ would end the here-string
    $json = $json -replace "(?m)^'@", " '@"
    $pwNote = $(if ($Password) { 'THIS FILE HOLDS AN INITIAL PASSWORD IN PLAIN TEXT: keep it off shared places, change the password after the install.' } else { 'No password is stored: the script asks once for the password of the accounts.' })
    $t = [IO.File]::ReadAllText($TemplatePath)
    $t = $t.Replace('__NAME__', $name).Replace('__DATE__', (Get-Date -Format 'yyyy-MM-dd HH:mm')).Replace('__PWNOTE__', $pwNote)
    $t = $t.Replace('__PASSWORD__', $Password.Replace("'", "''")).Replace('__SUMMARY__', $sum).Replace('__CONFIG__', $json)
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    [IO.File]::WriteAllText($Path, $t, (New-Object System.Text.ASCIIEncoding))
    $cmd = [IO.Path]::ChangeExtension($Path, '.cmd')
    $leaf = Split-Path $Path -Leaf
    $cmdText = "@echo off`r`nrem W11PPI: runs $leaf (double-click this file). It asks for administrator rights and counts down 30 seconds first.`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0$leaf`"`r`npause`r`n"
    [IO.File]::WriteAllText($cmd, $cmdText, (New-Object System.Text.ASCIIEncoding))
    return @($Path, $cmd)
}

function Get-DefaultRunScript {
    # The script the first start runs by itself: Deploy\Presets\default\Run-*.ps1 (the newest, if there are several). $null = none.
    param([string]$DeployRoot)
    $dir = Join-Path $DeployRoot 'Presets\default'
    if (-not (Test-Path $dir)) { return $null }
    return (Get-ChildItem -Path $dir -Filter 'Run-*.ps1' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
}

function Initialize-ExportPanel {
    Register-Controls $Pages.Review 'txtRunName', 'chkRunPw', 'txtRunPw', 'btnExport', 'lblExport'
    $Ctl.txtRunName.Text = 'my-machine'
    $Ctl.txtRunPw.IsEnabled = $false
    $Ctl.chkRunPw.Add_Click({ $Ctl.txtRunPw.IsEnabled = (Test-Ticked $Ctl.chkRunPw) })
    $Ctl.btnExport.Add_Click({
        $nm = $Ctl.txtRunName.Text.Trim()
        if ($nm -notmatch '^[A-Za-z0-9._-]{1,40}$') { Show-Msg 'Give the script a short name: letters, digits, dot, dash or underscore.'; return }
        $pw = $(if (Test-Ticked $Ctl.chkRunPw) { $Ctl.txtRunPw.Text } else { '' })
        if ((Test-Ticked $Ctl.chkRunPw) -and -not $pw) { Show-Msg 'Type the initial password, or untick the box (the script then asks once).'; return }
        if ($pw -and $pw.Length -lt $MinPw) { Show-Msg "The initial password needs at least $MinPw characters (the same rule as on the Users page)."; return }
        $dir = Join-Path $DeployRoot 'Presets\default'   # "default" is the folder the first start looks in: save elsewhere to keep a spare
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $d = New-Object Microsoft.Win32.SaveFileDialog
        $d.Filter = 'PowerShell script (*.ps1)|*.ps1'; $d.InitialDirectory = $dir; $d.FileName = "Run-$nm.ps1"; $d.Title = 'Export script'
        if (-not $d.ShowDialog()) { return }
        try {
            $paths = Export-RunScript -Path $d.FileName -Config (Get-ChosenConfig) -Summary (Get-Summary) -Password $pw -TemplatePath (Join-Path $WizardDir 'Run-Template.ps1')
            $inDefault = ((Split-Path $paths[0] -Parent) -like '*\Presets\default')
            $Ctl.lblExport.Text = "Saved: $($paths[0])   and   $($paths[1]).  " + $(if ($inDefault) { "It is in a folder called default: the next start from this Deploy folder runs it by itself (countdown first). Copy the files into the project's Deploy\Presets\default so every stick you build gets it." } else { 'Copy both into the project''s Deploy\Presets\default (the script that runs by itself) or Deploy\Presets (a spare); on the next machine double-click the .cmd.' })
        } catch { Show-Msg ("Could not export: " + $_.Exception.Message) }
    })
}
