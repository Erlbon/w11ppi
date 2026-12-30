<#
  Move-In.ps1 - the one-time step at a user's first sign-in after the old PC's files came over (user data transfer).
  The engine (stage user_data) or the runner ("Move in from <PC>") puts each user's files in a waiting folder,
  %ProgramData%\W11PPI\Moving\<SID>\, that only that user and administrators can open, copies this script with Common.ps1
  and DataTransfer-Lib.ps1 to %ProgramData%\W11PPI\MoveIn and registers the task W11PPI-MoveIn, which runs this at every user's sign-in, in that user's own
  session (never in deploy-tmp's). For a user with nothing waiting it ends at once, without a window. Otherwise it opens a console
  window that says what it does, moves the folders into the profile (a rename on the same disk, so it takes seconds; a name that is taken gets
  " (from <PC>)"), writes "From <PC> - what to do now.html" to the desktop and opens it. Log: %LOCALAPPDATA%\W11PPI\move-in.log.
  Keep this file ASCII only.
#>
param(
    [switch]$Visible,            # set when it restarts itself in a window (the task starts it hidden)
    [string]$WaitingRoot = '',   # default %ProgramData%\W11PPI\Moving (the checks give their own)
    [string]$ProfileFolder = '', # default this user's profile (the checks give their own)
    [string]$FontKey = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts',
    [string]$LogDir = '',
    [switch]$NoOpen              # do not open the checklist page or wait (the checks)
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'DataTransfer-Lib.ps1')
if (-not $WaitingRoot) { $WaitingRoot = Get-DtWaitingRoot }
$waiting = Join-Path $WaitingRoot ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
if (-not (Test-Path -LiteralPath $waiting)) { $waiting = Join-Path $WaitingRoot (Get-ThisPcFolderNameSafe $env:USERNAME) }   # files put there before 30 Dec 2026 wait under the user's name
$planFile = Join-Path $waiting 'move-in.json'
if (-not (Test-Path -LiteralPath $planFile -PathType Leaf)) { exit 0 }   # nothing waits for this user
if (-not $LogDir) { $LogDir = Join-Path $env:LOCALAPPDATA 'W11PPI' }
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$log = Join-Path $LogDir 'move-in.log'
function Say { param([string]$m, [string]$Color = 'Gray') Write-Host $m -ForegroundColor $Color; Add-Content -Path $log -Value ('{0} {1}' -f (Get-Date -Format s), $m) }
if (-not ((Test-TrustedOwner $waiting) -and (Test-TrustedOwner $planFile))) {
    Say ("Nothing was moved: $waiting was not made by an administrator of this PC. Show this to the person who set up this PC.") 'Red'
    exit 1
}
if (-not $Visible -and -not $NoOpen) {
    Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -Visible' -f $PSCommandPath)
    exit 0
}
$ownProfile = -not $ProfileFolder   # a profile folder given (the checks): its default folders, never this user's own settings
if (-not $ProfileFolder) { $ProfileFolder = $env:USERPROFILE }
try { $host.UI.RawUI.WindowTitle = 'W11PPI: moving your files in' } catch { }
$pc = ''
try { $pc = [string](([IO.File]::ReadAllText($planFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).from_pc) } catch { }
Say ("Moving your files from {0} into place for {1}. This takes a moment; please wait." -f $pc, $env:USERNAME) 'Cyan'

# the user's own folders, from this user's User Shell Folders (the new profile may have moved one)
$shell = @{}
if ($ownProfile) { try {
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders', $false)
    if ($k) { try { foreach ($n in $k.GetValueNames()) { $shell[$n] = [string]$k.GetValue($n, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } } finally { $k.Close() } }
} catch { } }
$targets = Get-DtUserTargets $shell $ProfileFolder
$code = 0
try {
    $r = Invoke-DtMoveIn $waiting $targets $FontKey $env:USERNAME
    foreach ($d in $r.Done) { Say ('  ' + $d) }
    if ($r.Renamed) { Say ("  {0} had a name that was taken and now {1} in ""(from {2})""." -f $(if ($r.Renamed -eq 1) { '1 file or folder' } else { "$($r.Renamed) files or folders" }), $(if ($r.Renamed -eq 1) { 'ends' } else { 'end' }), $pc) 'Yellow' }
    foreach ($f in $r.Failed) { Say ('  Not moved: ' + $f) 'Red' }
    Say ('The list of what to do now is on your desktop: ' + $r.Checklist) 'Green'
    if (-not $NoOpen) { try { Start-Process -FilePath $r.Checklist } catch { } }
    if ($r.Failed.Count) { $code = 1; Say ('Some files are still in ' + $waiting + '. Ask the person who set up this PC.') 'Yellow' }
} catch {
    $code = 1
    Say ('Moving the files failed: ' + $_.Exception.Message + '. They are still in ' + $waiting + '; it is tried again at your next sign-in.') 'Red'
}
if (-not $NoOpen) { Write-Host 'This window closes in 30 seconds.'; Start-Sleep -Seconds 30 }
exit $code
