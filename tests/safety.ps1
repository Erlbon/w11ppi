<#
  safety.ps1 - the dangerous cases of the 18 findings of the review of 29 Dec 2026, on made-up files in a temporary folder and with
  stand-ins for everything that would change a system. Reads no user's files, needs no administrator rights, opens no window.
      .\safety.ps1                          this checkout (check.ps1 runs it too)
      .\safety.ps1 -Root <other checkout>   the same cases against older code, to see them fail
      .\safety.ps1 -OtherDrive E:\Temp      a folder on another disk, for a real move between two disks (else a stand-in refuses to move
                                            a folder, as Windows does then)
  Exit code: the number of cases that fail. Keep this file ASCII only.
#>
param([string]$Root = '', [string]$OtherDrive = '')
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path $PSScriptRoot -Parent }
$Root = (Resolve-Path $Root).Path
$dep = Join-Path $Root 'Deploy'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('w11ppi-safety-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp | Out-Null
$other = Join-Path $(if ($OtherDrive) { $OtherDrive } else { $tmp }) ('w11ppi-safety-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $other | Out-Null
$me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$env:W11PPI_DOSSIER = 'none'; $env:W11PPI_NO_PROGRESS = '1'; $env:W11PPI_HANDOFF_ROOTS = Join-Path $tmp 'no-sticks'; $env:W11PPI_DT_WAITING = Join-Path $tmp 'waiting'

# whatever a case forgets to replace must fail, not change this PC
foreach ($n in 'Register-ScheduledTask', 'Unregister-ScheduledTask', 'Set-LocalUser', 'New-LocalUser', 'Add-LocalGroupMember', 'Set-ItemProperty', 'Remove-ItemProperty', 'Restart-Computer', 'Start-Process', 'Set-Service', 'Set-NetFirewallRule', 'Enable-NetFirewallRule', 'Disable-NetFirewallRule') {
    Set-Item -Path "function:$n" -Value ([scriptblock]::Create("throw 'the test reached $n'"))
}
function Put { param([string]$Path, [string]$Text = 'x') New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null; [IO.File]::WriteAllText($Path, $Text) }
function Get-Rel { param([string]$Dir) @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.Substring($Dir.Length + 1) } | Sort-Object) }
$failed = 0
function Test-Case {
    # $Body returns one line per thing that is wrong; nothing = good
    param([string]$Name, [scriptblock]$Body)
    try { $wrong = @(& $Body | Where-Object { $_ }) } catch { $wrong = @("stopped: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))") }
    if ($wrong.Count) { $script:failed++; Write-Host "FAIL safety $Name"; $wrong | ForEach-Object { Write-Host "       - $_" } } else { Write-Host "ok safety   $Name" }
}

function Invoke-TestTransfer {
    # The old PC's copy on a made-up stick, the engine's own stage user_data on it, and the user's first sign-in. $PcTarget: where the
    # folder that was found on D: goes. $Whole: everything came over; else the copy of the user's files has holes.
    param([string]$Name, [string]$PcTarget, [bool]$Whole)
    $dir = Join-Path $tmp $Name; $hand = Join-Path $dir 'OLDPC-2026-12-29'
    Put "$hand\data\@pc\found-Data\loose.txt"; Put "$hand\data\@pc\found-Data\Invoices\2024\invoice.txt" 'invoice'
    Put "$hand\data\@pc\public-documents\shared.txt"
    Put "$hand\data\kari\documents\one.txt"
    $item = { param($k, $l, $t, $n, $ok) [pscustomobject]@{ key = $k; label = $l; kind = 'folder'; target = $t; ticked = $true; bytes = 1; files = $n; why = ''; source = "C:\x\$k"; copied = [pscustomobject]@{ ok = $ok; files = $(if ($ok) { $n } else { 1 }); bytes = 1; detail = 'made up' } } }
    $kari = @(& $item 'documents' 'Documents' '{Documents}' $(if ($Whole) { 1 } else { 900 }) $Whole)
    if (-not $Whole) { $kari += & $item 'pictures' 'Pictures' '{Pictures}' 400 $false }   # not in the copy at all
    $list = [pscustomobject]@{ data_format = 1; from_pc = 'OLDPC'; programs = ''; left_out = @()
        users = @([pscustomobject]@{ name = 'kari'; folder = 'data\kari'; onedrive = @(); mail_accounts = @(); items = $kari })
        pc = [pscustomobject]@{ folder = 'data\@pc'; items = @((& $item 'found-Data' 'D:\Data' $PcTarget 2 $true), (& $item 'public-documents' 'Public Documents' '{Public}\Documents' 1 $true)) } }
    Put "$hand\OLDPC-2026-12-29.data.json" (ConvertTo-Json $list -Depth 8)
    foreach ($l in 'Common', 'AppTransfer-Lib', 'ThisPc-Lib', 'DataTransfer-Lib', 'Progress-Lib', 'Engine\Core', 'Engine\UserData') { . (Join-Path $dep "$l.ps1") }
    if (-not $OtherDrive) {   # Move-DtTree itself, with only its folder move replaced
        function Move-OtherDisk { param($From, $To) if ("$To" -like "$other*") { throw 'Source and destination path must have identical roots.' }; [IO.Directory]::Move($From, $To) }
        Set-Item function:Move-DtTree ([scriptblock]::Create(${function:Move-DtTree}.ToString().Replace('[IO.Directory]::Move($From, $To)', '(Move-OtherDisk $From $To)').Replace('[IO.Directory]::Move($e.FullName, $dest)', '(Move-OtherDisk $e.FullName $dest)')))
    }
    function Get-DtMachineTargets { @{ 'Drive:D' = $other; Public = "$dir\public"; SystemDrive = "$dir\C"; 'Drive:F' = "$dir\a-file" } }
    function Get-DtUserSid { param($Name) $me }
    function Register-DtMoveInTask { }
    New-Item -ItemType Directory -Force -Path "$dir\public", "$dir\work" | Out-Null; Put "$dir\a-file"
    # C:\Deploy is locked, Public is open for everybody
    & icacls.exe "$dir\work" /inheritance:r /grant '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' "*${me}:(OI)(CI)F" /Q | Out-Null
    & icacls.exe "$dir\public" /grant '*S-1-5-32-545:(OI)(CI)M' /Q | Out-Null
    $DryRun = $false; $WorkDir = "$dir\work"; $LogPath = "$dir\work\deploy-test.log"; $DeployRoot = $dep; $StatePath = "$dir\work\state.json"
    $Config = [pscustomobject]@{ user_data = [pscustomobject]@{ list = "$hand\OLDPC-2026-12-29.data.json"; folder = (Split-Path $hand -Leaf); file = 'OLDPC-2026-12-29.data.json'; from_pc = 'OLDPC'; map = @([pscustomobject]@{ from = 'kari'; to = 'kari' }) } }
    $script:Failures = New-Object System.Collections.ArrayList
    Install-UserData 6>$null
    $preview = @(Get-ChildItem "$dir\work\checklists" -Filter *.html -ErrorAction SilentlyContinue | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join ''
    $wait = @(Get-ChildItem $env:W11PPI_DT_WAITING -Directory)[0]
    $r = Invoke-DtMoveIn $wait.FullName (Get-DtUserTargets @{} "$dir\profile") 'HKCU:\none' 'kari'
    Remove-Item -LiteralPath $env:W11PPI_DT_WAITING -Recurse -Force
    [pscustomobject]@{ Dir = $dir; Failures = @($script:Failures); Preview = $preview; Page = [IO.File]::ReadAllText($r.Checklist) }
}
$wipe = 'The copy can be wiped now'

Test-Case '1: a folder for another disk arrives whole, subfolders too' {
    $t = Invoke-TestTransfer 't1' '{Drive:D}\Data' $true
    $have = Get-Rel "$other\Data"
    if (($have -join ',') -ne 'Invoices\2024\invoice.txt,loose.txt') { "on the other disk: [$($have -join ', ')]; left in the work folder: [$(@(Get-Rel $t.Dir | Where-Object { $_ -like 'work\*invoice.txt' }) -join ', ')]" }
    if ($t.Failures.Count) { "failure list: $($t.Failures -join '; ')" }
    if ($t.Page -notmatch $wipe) { 'a whole transfer does not offer to wipe the copy' }
}
Test-Case '1: what cannot be moved stays in the work folder, is in the failure list and on the checklist' {
    $t = Invoke-TestTransfer 't2' '{Drive:F}\Data' $true   # the "disk" is a file: nothing can be put there
    if (-not @(Get-Rel $t.Dir | Where-Object { $_ -like 'work\*invoice.txt' }).Count) { 'the files are gone from the work folder' }
    if (-not @($t.Failures -match 'Data').Count) { "failure list: [$($t.Failures -join '; ')]" }
    foreach ($p in $t.Preview, $t.Page) { if ($p -match $wipe) { 'a checklist offers to wipe the copy' }; if ($p -notmatch 'D:\\Data') { 'a checklist does not name the folder' } }
}
Test-Case '2: missing files are named on the checklist, with the real numbers and without the wipe offer' {
    $t = Invoke-TestTransfer 't3' '{Drive:D}\Data3' $false
    foreach ($p in $t.Preview, $t.Page) {
        if ($p -match $wipe) { 'a checklist offers to wipe the copy' }
        if ($p -notmatch 'Pictures') { 'a checklist does not name the folder that is missing' }
        if ($p -match '900 files, now in') { 'a checklist says that 900 files were moved; it was 1' }
    }
}
Test-Case '3: folders and loose files directly in the profile, in AppData\Local and at the top of a disk are listed, unticked' {
    foreach ($l in 'Common', 'AppTransfer-Lib', 'ThisPc-Lib', 'DataTransfer-Lib') { . (Join-Path $dep "$l.ps1") }
    $p = "$tmp\c3\Users\ola"; foreach ($f in 'Documents\a.txt', 'Projects\b.txt', '.ssh\id', 'loose.txt', 'AppData\Local\SomeApp\c.txt') { Put "$p\$f" }
    Put "$tmp\c3\disk\on-top.txt"
    $d = Read-DtData ([pscustomobject]@{ Pc = 'OLDPC'; Users = @([pscustomobject]@{ name = 'ola'; profile = 'ola'; main = $true }) }) @([pscustomobject]@{ Sid = 'S-1-5-21-0-0-0-1001'; Folder = $p; Profile = 'ola' }) -Registry @{} -Roots @("$tmp\c3\disk") -Public "$tmp\c3\none"
    $all = @(Get-DtAllItems $d)
    foreach ($w in "$p\Projects", "$p\.ssh", $p, "$p\AppData\Local", "$tmp\c3\disk") {
        $i = @($all | Where-Object { $_.source.TrimEnd('\') -eq $w })
        if (-not $i.Count) { "not listed: $($w.Substring($tmp.Length))" } elseif ($i[0].ticked) { "ticked by itself: $($w.Substring($tmp.Length))" }
    }
}
Test-Case '4: two old profiles that get the same name do not share a folder in the copy' {
    foreach ($l in 'Common', 'AppTransfer-Lib', 'ThisPc-Lib', 'DataTransfer-Lib') { . (Join-Path $dep "$l.ps1") }
    $users = foreach ($n in 'kari', 'kari.CONTOSO') { Put "$tmp\c4\Users\$n\Documents\diary.txt" "diary of $n"; [pscustomobject]@{ name = 'kari'; profile = $n; main = $false } }
    $k = 0; $prof = foreach ($n in 'kari', 'kari.CONTOSO') { $k++; [pscustomobject]@{ Sid = "S-1-5-21-0-0-0-100$k"; Folder = "$tmp\c4\Users\$n"; Profile = $n } }
    $d = Read-DtData ([pscustomobject]@{ Pc = 'OLDPC'; Users = @($users) }) @($prof) -Registry @{} -Roots @("$tmp\c4\none") -Public "$tmp\c4\none"
    [void](Invoke-DtCopyToHandoff $d "$tmp\c4\stick" 'list' -WorkDir "$tmp\c4\w")
    $have = @(Get-ChildItem "$tmp\c4\stick\data" -Recurse -Filter diary.txt | Get-Content | Sort-Object)
    if ($have.Count -ne 2) { "diaries in the copy: $($have.Count) of 2 ($($have -join ', '))" }
}

# the stage loop of Start-Deploy.ps1 itself (from reading state.json to the end of the loop) with stand-in stages
$engine = [Management.Automation.Language.Parser]::ParseFile((Join-Path $dep 'Start-Deploy.ps1'), [ref]$null, [ref]$null).EndBlock.Statements
$from = @($engine | Where-Object { $_.Extent.Text -match '^\$(state|done) = \S*Get-State' })[0]; $to = @($engine | Where-Object { $_.Extent.Text -match '^foreach \(\$stage in' })[0]
$loop = [scriptblock]::Create((@($engine | Where-Object { $_.Extent.StartOffset -ge $from.Extent.StartOffset -and $_.Extent.EndOffset -le $to.Extent.EndOffset } | ForEach-Object { $_.Extent.Text }) -join "`r`n").Replace('exit 0', 'return'))
function Invoke-TestEngine {
    param([string]$WorkDir, $stages)
    foreach ($l in 'Common', 'Progress-Lib', 'Engine\Core', 'Engine\Finalize') { . (Join-Path $dep "$l.ps1") }
    function Get-LocalUser { [CmdletBinding()] param($Name) [pscustomobject]@{ Name = $Name } }
    function Register-DeployResume { [void]$script:calls.Add('resume task') }
    function Get-DeployStageNames { @($stages.Keys) }
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    $DryRun = $false; $StatePath = "$WorkDir\state.json"; $LogPath = "$WorkDir\deploy.log"; $DeployRoot = $dep; $Redo = @(); $AllowDeployReboots = $true; $EnginePath = 'C:\x.ps1'; $ConfigPath = 'C:\x.json'; $ResumeTaskName = 'none'
    $Config = [pscustomobject]@{ temp_account = 'deploy-tmp' }
    $script:Failures = New-Object System.Collections.ArrayList; $script:RebootRequested = $false; $script:State = $null; $script:LogWaiting = ''
    . $loop 6>$null
    [IO.File]::ReadAllText($StatePath) | ConvertFrom-Json
}
$script:calls = New-Object System.Collections.ArrayList
Test-Case '5: a log that another program holds for a moment does not stop a stage' {
    $script:calls.Clear()
    [void](Invoke-TestEngine "$tmp\c5a" ([ordered]@{ one = {
        $fs = [IO.File]::Open($LogPath, 'Open', 'Read', 'Read'); try { Write-Log 'line one' } finally { $fs.Dispose() }
        Write-Log 'line two'; [void]$script:calls.Add('one') } }))
    if ($script:calls -notcontains 'one') { 'the stage was cut off by the log' }
    if ([IO.File]::ReadAllText("$tmp\c5a\deploy.log") -notmatch '(?s)line one.*line two') { 'a line is missing in the log' }
}
Test-Case '5: a stage that stopped early is not marked done, the next ones run, and it is tried once more after a restart' {
    $script:calls.Clear()
    $st = [ordered]@{ one = { [void]$script:calls.Add('one'); throw 'made-up error' }; two = { [void]$script:calls.Add('two') } }
    $s = Invoke-TestEngine "$tmp\c5b" $st
    if (@($s.done) -contains 'one') { 'the stopped stage is marked done' }
    if (@($s.done) -notcontains 'two') { 'the next stage did not run' }
    foreach ($i in 1..3) { [void](Invoke-TestEngine "$tmp\c5b" $st) }
    $n = @($script:calls | Where-Object { $_ -eq 'one' }).Count
    if ($n -ne 2) { "the stopped stage ran $n time(s), 2 expected" }
    if (@($script:calls | Where-Object { $_ -eq 'two' }).Count -ne 1) { 'the finished stage ran again' }
}
Test-Case '6: without another administrator the deploy account no longer expires, the last stage waits, and the screen says what to do' {
    foreach ($l in 'Common', 'Progress-Lib', 'Engine\Core', 'Engine\Finalize') { . (Join-Path $dep "$l.ps1") }
    $script:did = New-Object System.Collections.ArrayList
    function Clear-RunScriptPasswords { }
    function Test-TempAccountRemovable { param($Name) [pscustomobject]@{ Safe = $false; Reason = 'there is no other administrator'; Admins = @() } }
    function Set-LocalUser { param($Name, [switch]$AccountNeverExpires) [void]$script:did.Add("$Name never expires: $AccountNeverExpires") }
    function Start-Process { param($FilePath, $ArgumentList) [void]$script:did.Add("open $ArgumentList") }
    $DryRun = $false; $WorkDir = "$tmp\c6"; New-Item -ItemType Directory $WorkDir | Out-Null
    $LogPath = "$WorkDir\deploy.log"; $StatePath = "$WorkDir\state.json"; $DeployRoot = $dep; $EnginePath = 'C:\x.ps1'; $ConfigPath = 'C:\x.json'; $ResumeTaskName = 'none'
    $Config = [pscustomobject]@{ temp_account = 'deploy-tmp' }
    $script:Failures = New-Object System.Collections.ArrayList; $script:StageEnd = 'done'; $script:State = $null
    Complete-Deploy 6>$null
    if ($script:did -notcontains 'deploy-tmp never expires: True') { 'the only administrator still expires after 3 days' }
    if ($script:StageEnd -ne 'waiting') { 'the last stage counts as done, so the account is never removed' }
    if (-not @($script:did -like 'open*').Count) { 'nothing on the screen' }
    if (-not @(Get-ChildItem $WorkDir -Filter *.txt | Get-Content | Where-Object { $_ -match 'net user' }).Count) { 'no text that says what to do' }
    if (-not @($script:Failures -match 'administrator').Count) { 'not in the failure list' }
}
Test-Case '7: after a power cut the deploy goes on, and finished stages are not run again' {
    $script:calls.Clear(); $dir = "$tmp\c7"
    $st = [ordered]@{ one = { [void]$script:calls.Add('one') }; two = { [void]$script:calls.Add('two'); if (-not (Test-Path "$dir\cut")) { New-Item -ItemType Directory "$dir\cut" | Out-Null; Copy-Item $StatePath "$dir\cut\state.json" } } }
    [void](Invoke-TestEngine $dir $st)
    if ($script:calls[0] -ne 'resume task') { "nothing would start the deploy again when the power goes in the first stage (order: $($script:calls -join ', '))" }
    Copy-Item "$dir\cut\state.json" "$dir\state.json" -Force; $script:calls.Clear()   # the power went in stage two
    [void](Invoke-TestEngine $dir $st)
    if ($script:calls -contains 'one') { 'a finished stage ran again' }
    if ($script:calls -notcontains 'two') { 'the stage that was cut off did not run again' }
}
Test-Case '7: programs that were installed before the power cut are not installed again' {
    foreach ($l in 'Common', 'Progress-Lib', 'Engine\Core', 'Engine\Software') { . (Join-Path $dep "$l.ps1") }
    $script:got = New-Object System.Collections.ArrayList
    function Use-SavedInstallers { param($p) $p }
    function Get-SelectedPackages { foreach ($n in 'aaa', 'bbb') { [pscustomobject]@{ manager = 'choco'; id = $n; key = $n; category = 't' } } }
    function Wait-Network { param($s) [pscustomobject]@{ Ok = $true; ChocolateyUp = $true; Level = 'ok'; Detail = '' } }
    function Test-PackageId { $true }
    function Install-ByMethod { param($p, $Manager, $Id) if ($Id -eq 'bbb' -and -not $script:second) { throw 'the power went here' }; [void]$script:got.Add($Id) }
    function Confirm-OnPath { }
    function Register-FirstLogon { }
    $DryRun = $false; $WorkDir = "$tmp\c7b"; New-Item -ItemType Directory $WorkDir | Out-Null; $LogPath = "$WorkDir\deploy.log"; $StatePath = "$WorkDir\state.json"; $DeployRoot = $dep; $ChocoBackup = $true
    $Config = [pscustomobject]@{ settings = [pscustomobject]@{} }
    $script:Failures = New-Object System.Collections.ArrayList; $script:State = $null; $script:second = $false
    Install-Software 6>$null
    $script:State = $null; $script:second = $true
    Install-Software 6>$null
    if (($script:got -join ',') -ne 'aaa,bbb') { "installed: $($script:got -join ', ')" }
}

Test-Case '10: a move-in that no administrator made is not carried out; a real one is' {
    $plan = '{"from_pc":"X","from_user":"x","copy":"","items":[{"key":"x","label":"x","target":"{AppData}\\Startup","replace":false,"bytes":1,"files":1}],"left_out":[],"onedrive":[],"mail_accounts":[],"licences":[],"general_left_out":[]}'
    foreach ($kind in 'planted', 'real') {
        $w = "$tmp\c10\$kind"
        Put "$w\made\x\hello.txt"; Put "$w\made\move-in.json" $plan; New-Item -ItemType Directory "$w\Moving" | Out-Null
        # a file that belongs to another user cannot be made here; a link is refused by the same check
        if ($kind -eq 'planted') { foreach ($n in $me, $env:USERNAME) { New-Item -ItemType Junction -Path "$w\Moving\$n" -Value "$w\made" | Out-Null } }
        else { Move-Item "$w\made" "$w\Moving\$me" }
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dep 'Move-In.ps1') -WaitingRoot "$w\Moving" -ProfileFolder "$w\profile" -LogDir "$w\log" -NoOpen | Out-String
        $code = $LASTEXITCODE
        $arrived = Test-Path "$w\profile\AppData\Roaming\Startup\hello.txt"
        if ($kind -eq 'planted' -and ($arrived -or $code -eq 0)) { "the planted move-in was carried out (exit code $code)" }
        if ($kind -eq 'real' -and (-not $arrived -or $code -ne 0)) { "the real move-in was not carried out (exit code $code): $out" }
        if ($kind -eq 'planted') { foreach ($n in $me, $env:USERNAME) { if (Test-Path "$w\Moving\$n") { [IO.Directory]::Delete("$w\Moving\$n") } } }   # the link only
    }
}
Test-Case '10: the data folder is locked, and what a normal user put there is set aside and not used' {
    foreach ($l in 'Common', 'Hardening-Lib') { . (Join-Path $dep "$l.ps1") }
    $d = "$tmp\c10b\W11PPI"
    Put "$d\hardening-backup-20261201-120000.json" '{"adapter":"x","state":{"smartscreen":{"supported":true,"value":"REAL"}}}'
    Put "$d\hardening-backup-00000000-000000.json" '{"adapter":"x","state":{"smartscreen":{"supported":true,"value":"PLANTED"}}}'
    if (-not (Get-Command Protect-DataFolder -ErrorAction SilentlyContinue)) { "nothing locks the folder; Hardening.ps1 -Undo would restore: $(@(Get-HardeningOriginals $d)[0].value)"; return }
    if ((Test-TrustedOwner "$env:SystemRoot\explorer.exe") -or -not (Test-TrustedOwner $tmp)) { 'the owner check is wrong' }   # Windows' own file belongs to TrustedInstaller
    $real = ${function:Test-TrustedOwner}
    function Test-TrustedOwner { param($Path) if ((Split-Path $Path -Leaf) -match '00000000|planted') { return $false }; & $real $Path }
    # an administrator keeps the right to write; this check runs as a normal user and must be able to move the files aside
    $lock = ${function:New-DeployFolderAcl}
    function New-DeployFolderAcl { $a = & $lock; $a.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((New-Object Security.Principal.SecurityIdentifier($me)), 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))); $a }
    Put "$d\MoveIn\planted.ps1"; Put "$d\Moving\$me\file.txt"
    & icacls.exe "$d\Moving\$me" /inheritance:r /grant "*${me}:(OI)(CI)F" '*S-1-5-32-544:(OI)(CI)F' /Q | Out-Null
    $aside = @(Protect-DataFolder $d -KeepOwner)
    $rules = @((Get-Acl $d).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
    $wait = @((Get-Acl "$d\Moving\$me").GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]))
    $o = @(Get-HardeningOriginals $d)
    if ($o[0].value -ne 'REAL') { "the undo would restore $($o[0].value)" }
    if ($aside.Count -ne 2) { "set aside: $($aside -join ', ')" }
    if (@($rules | Where-Object { @('S-1-5-18', 'S-1-5-32-544', $me) -notcontains $_.IdentityReference.Value -and ([int]$_.FileSystemRights -band 0x116) }).Count) { 'somebody else than an administrator may write there' }   # write data, append, write attributes
    if (-not @($rules | Where-Object { $_.IdentityReference.Value -eq 'S-1-5-32-545' -and $_.FileSystemRights -match 'Read' }).Count) { 'users cannot read it, and their first sign-in step needs that' }
    if (-not @($wait | Where-Object { $_.IdentityReference.Value -eq $me -and $_.FileSystemRights -eq 'FullControl' }).Count) { 'the user lost the right to move the waiting files out' }
    $h = [IO.File]::ReadAllText((Join-Path $dep 'Hardening.ps1')); if ($h.IndexOf('Protect-DataFolder') -lt 0 -or $h.IndexOf('Protect-DataFolder') -gt $h.IndexOf('Get-HardeningOriginals')) { 'Hardening.ps1 -Undo reads the backups before the folder is locked' }
}
Test-Case '10: a pause of the access guard that ends in years does not count' {
    $if = [Management.Automation.Language.Parser]::ParseFile((Join-Path $dep 'Access-Guard.ps1'), [ref]$null, [ref]$null).Find({ param($a) $a -is [Management.Automation.Language.IfStatementAst] -and $a.Clauses[0].Item1.Extent.Text -match '^\$until -and' }, $true)
    $cond = [scriptblock]::Create($if.Clauses[0].Item1.Extent.Text)
    $until = (Get-Date).AddYears(9); if (. $cond) { 'the guard would be silent for nine years' }
    $until = (Get-Date).AddHours(2); if (-not (. $cond)) { 'a normal pause does not work' }
}
Test-Case '11: a driver program at the top of the system drive is never picked; one on the stick is' {
    . (Join-Path $dep 'Common.ps1')
    foreach ($n in 'C', 'stick') { foreach ($f in 'SDI-planted\SDI_x64_R1.exe', 'W11DI-planted\W11DI.exe', 'Deploy\Start-Wizard.ps1') { Put "$tmp\c11\$n\$f" } }
    $was = $env:SystemDrive; $env:SystemDrive = "$tmp\c11\C"
    try {
        foreach ($find in 'Find-DriverInstaller', 'Find-W11di') {
            if (& $find -Roots @("$tmp\c11\C\")) { "$find picks the planted program on the system drive" }
            if (-not (& $find -Roots @("$tmp\c11\stick\"))) { "$find does not find the one on the stick" }
        }
        Put "$tmp\c11\C\Deploy\SDI\SDI_x64_R2.exe"
        if (-not (Find-DriverInstaller -Roots @("$tmp\c11\C\"))) { 'the one in the Deploy folder is not found' }
    } finally { $env:SystemDrive = $was }
}
Test-Case '12: shared folders take the access rights of the place they are put in' {
    $t = Invoke-TestTransfer 't12' '{Drive:D}\Data12' $true
    foreach ($p in 'Documents', 'Documents\shared.txt') {
        $r = @((Get-Acl "$($t.Dir)\public\$p").GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object { $_.IdentityReference.Value -eq 'S-1-5-32-545' })
        if (-not @($r | Where-Object { $_.FileSystemRights -match 'Modify' }).Count) { "normal users cannot change $p" }
    }
}
Test-Case '13: the Remote Desktop rule is not switched on when it did not take the addresses' {
    . (Join-Path $dep 'Firewall-Lib.ps1')
    $script:did = New-Object System.Collections.ArrayList
    function Get-NetFirewallRule { [CmdletBinding()] param($Group) 'rule' }
    function Set-NetFirewallRule { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$Rule, $RemoteAddress) process { if ($script:refuse) { Write-Error 'refused' } else { [void]$script:did.Add('addresses') } } }
    function Enable-NetFirewallRule { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$Rule) process { [void]$script:did.Add('on') } }
    function Disable-NetFirewallRule { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$Rule) process { [void]$script:did.Add('off') } }
    $ErrorActionPreference = 'Continue'   # as the access guard runs
    $script:refuse = $true; try { Set-RdpFirewallRules -Addresses @('LocalSubnet') 2>$null } catch { }
    if ($script:did -contains 'on') { 'the rule was switched on, open to every address' }
    $script:did.Clear(); $script:refuse = $false; Set-RdpFirewallRules -Addresses @('LocalSubnet')
    if (($script:did -join ',') -ne 'addresses,on') { "the good case: $($script:did -join ',')" }
}

Test-Case '8, 9: the stick builder shows what is on the disk, doubts a backup disk and refuses the disk its files are on' {
    . (Join-Path $Root 'Tools\Stick-Lib.ps1')
    $vol = { param($label, $type, $files, $id) [pscustomobject]@{ Letter = 'E'; Label = $label; Size = 2000GB; Used = 1200GB; DriveType = $type; UniqueId = $id; HasFiles = $files } }
    $backup = @(& $vol 'Family backup' 'Fixed' $true 'one'); $stick = @(& $vol 'NEW' 'Removable' $false 'two')
    if ((Get-StickDiskText $backup) -notmatch "E: 'Family backup'.*used of") { "the text: $(Get-StickDiskText $backup)" }
    if (@(Get-StickWipeDoubts $backup).Count -ne 2) { 'a backup disk gives no second question' }
    if (@(Get-StickWipeDoubts $stick).Count) { 'an empty stick gives a second question' }
    if (-not @(Get-StickWipeDoubts @(& $vol '' '' $null '')).Count) { 'an encrypted disk gives no second question' }
    $here = @(& $vol 'x' 'Removable' $true (Get-Volume -FilePath $tmp).UniqueId)
    if (@(Get-StickInputsOnDisk $here @($tmp)).Count -ne 1) { 'a file on the disk itself is not noticed' }
    if (@(Get-StickInputsOnDisk $stick @($tmp)).Count) { 'a file on another disk is refused' }
}
Test-Case '14: only the chosen machine file and its list go on the stick, and both leave the PC at the end' {
    . (Join-Path $Root 'Tools\Usb-Lib.ps1')
    $d = "$tmp\c14\Deploy"
    foreach ($n in 'mine', 'other') {
        Put "$d\Profiles\Machines\$n.json" ('{"name":"' + $n + '","config":{"default_profile":"' + $n + ' PC"}}'); Put "$d\Profiles\Records\$n-list.json" '{}'
        Put "$d\Profiles\$n-pc.json" ('{"name":"' + $n + ' PC","record":"Records\\' + $n + '-list.json"}')
    }
    Put "$d\Profiles\blank.json" '{"name":"blank"}'; Put "$d\Profiles\Machines\example.json" '{}'; Put "$d\config.json" '{}'
    $rel = { param($c) (@($c.Files | ForEach-Object { $_.FullName.Substring($d.Length + 1) } | Where-Object { $_ -match 'mine|other|blank|example' } | Sort-Object) -join ',') }
    $a = & $rel (Get-UsbContents $d '' -Machine 'mine'); $b = & $rel (Get-UsbContents $d '')
    $want = (@('Profiles\blank.json', 'Profiles\Machines\example.json', 'Profiles\Machines\mine.json', 'Profiles\mine-pc.json', 'Profiles\Records\mine-list.json') | Sort-Object) -join ','
    if ($a -ne $want) { "with a machine chosen: $a" }
    if ($b -ne 'Profiles\blank.json,Profiles\Machines\example.json') { "without: $b" }
    foreach ($l in 'Common', 'Engine\Finalize') { . (Join-Path $dep "$l.ps1") }
    $was = $env:SystemDrive; $env:SystemDrive = $tmp
    try { $gone = @(Get-DeployBulkFolders $d | ForEach-Object { Split-Path $_ -Leaf }) } finally { $env:SystemDrive = $was }
    if (($gone -join ',') -ne 'Machines,Records') { "removed at the end: $($gone -join ',')" }
}
Test-Case '15: a run that catches up on a missed window is outside the window' {
    # older code has no stop for a dot-sourced start: loading it would really search for and install updates on this PC
    if ([IO.File]::ReadAllText((Join-Path $dep 'Patch-Window.ps1')) -notmatch "InvocationName -eq '\.'\) \{ return \}") { 'nothing tells a missed window from the window itself'; return }
    . (Join-Path $dep 'Patch-Window.ps1')
    $sun = [datetime]'2026-12-20T03:00:00'
    foreach ($x in @($sun, $true), @($sun.AddMinutes(20), $true), @($sun.AddHours(6), $false), @($sun.AddDays(1), $false), @($sun.AddDays(-7).AddHours(5), $false)) {
        if ((Test-InPatchWindow 'SUN' '03:00' $x[0]) -ne $x[1]) { "$($x[0]): $(-not $x[1])" }
    }
    if (-not (Test-InPatchWindow 'SUN' '23:30' ([datetime]'2026-12-21T00:10:00'))) { 'a window over midnight' }
    if (Test-InPatchWindow '' '') { 'settings without a day and time count as inside the window' }
}
Test-Case '16: no tweaks without a saved backup; an undo gets the full old values, also from an old backup' {
    foreach ($l in 'Common', 'Progress-Lib', 'Engine\Core', 'Hardening-Lib', 'Engine\Settings') { . (Join-Path $dep "$l.ps1") }
    $script:did = New-Object System.Collections.ArrayList
    function Get-HardeningItems { [pscustomobject]@{ id = 'svc'; type = 'service_start'; desc = 'x'; value = 'Disabled' } }
    function Save-HardeningBackup { throw 'the disk is full' }
    function Invoke-HardeningApply { [void]$script:did.Add('applied') }
    $DryRun = $false; $WorkDir = "$tmp\c16"; New-Item -ItemType Directory $WorkDir | Out-Null; $LogPath = "$WorkDir\deploy.log"; $StatePath = "$WorkDir\state.json"; $DeployRoot = $dep
    $Config = [pscustomobject]@{ hardening = [pscustomobject]@{ adapter = 'none' } }; $script:Failures = New-Object System.Collections.ArrayList
    Invoke-Hardening 6>$null
    if ($script:did.Count) { 'the tweaks were applied although nothing was saved' }
    Put "$WorkDir\hardening-backup-20261201-120000.json" '{"adapter":"a","state":{"svc":{"supported":true,"value":"Automatic","raw":"delayed"},"old":{"supported":true,"value":"Manual"}}}'
    $items = @([pscustomobject]@{ id = 'svc' }, [pscustomobject]@{ id = 'old' }); $script:did.Clear()
    [void](Restore-HardeningOriginals @(Get-HardeningOriginals $WorkDir) $items { param($i, $a, $v, $raw) [void]$script:did.Add("$($i.id)=$v/$raw") })
    if (($script:did -join ',') -ne 'svc=Automatic/delayed,old=Manual/') { "restored: $($script:did -join ',')" }
}

Remove-Item Env:\W11PPI_DOSSIER, Env:\W11PPI_NO_PROGRESS, Env:\W11PPI_HANDOFF_ROOTS, Env:\W11PPI_DT_WAITING -ErrorAction SilentlyContinue
foreach ($d in $other, $tmp) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host $(if ($failed) { "$failed case(s) failed" } else { 'safety: all good' })
exit $failed
