<#
  Start-Deploy.ps1 - first-logon deploy engine for Windows 11 LTSC 2024.

  Launched by autounattend.xml (FirstLogonCommands) from C:\Deploy.
  Stages: accounts -> settings -> software -> finalize. Each stage is recorded
  in work\state.json so the script resumes after a reboot.

  -DryRun logs what would be done and changes nothing (safe on any machine).
  Keep this file ASCII only: Windows PowerShell 5.1 reads BOM-less files as ANSI.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',   # default config.json next to this script (resolved below: $PSScriptRoot is empty in param defaults under -File)
    [string]$WorkDir    = '',   # default work\ next to this script
    [switch]$DryRun,
    [string[]]$Redo = @(),        # stage names to run again although they are marked done (e.g. software after the network was fixed)
    [hashtable]$Passwords = @{}   # user name -> SecureString, handed over by Start-Wizard.ps1 (memory only)
)

$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.json' }
if (-not $WorkDir)    { $WorkDir    = Join-Path $PSScriptRoot 'work' }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$StatePath = Join-Path $WorkDir 'state.json'
$LogPath   = Join-Path $WorkDir ('deploy-{0}.log' -f (Get-Date -Format 'yyyyMMdd'))
$script:Failures        = New-Object System.Collections.ArrayList
$script:RebootRequested = $false
$ResumeTaskName = 'W11PPI-DeployResume'
$EnginePath = $PSCommandPath            # this script's own path, for the resume task

# ---------------------------------------------------------------- the code lives in libraries
# Common.ps1, Hardening-Lib.ps1 and Firewall-Lib.ps1 are shared with the wizard; Engine\*.ps1 is this script's own code, one file per
# concern. They are dot-sourced here, so their functions see this script's variables and use $DeployRoot, not $PSScriptRoot.
$DeployRoot = $PSScriptRoot
. (Join-Path $DeployRoot 'Common.ps1')
. (Join-Path $DeployRoot 'Hardening-Lib.ps1')
. (Join-Path $DeployRoot 'Firewall-Lib.ps1')
. (Join-Path $DeployRoot 'Progress-Lib.ps1')   # the command line of the progress window (Start-ProgressWindow in Engine\Core.ps1)
. (Join-Path $DeployRoot 'Wallpaper-Lib.ps1')   # Register-UserSignInTask (wallpaper rotator, info panel)
. (Join-Path $DeployRoot 'InfoPanel-Lib.ps1')   # Install-InfoPanelFiles, Register-InfoPanelTask (shared with Tools\Install-InfoPanel.ps1)
. (Join-Path $DeployRoot 'AppTransfer-Lib.ps1')  # App Transfer hand-offs: "used on" written back after the software stage
. (Join-Path $DeployRoot 'DataTransfer-Lib.ps1')  # the old PC's files (stage user_data)
foreach ($lib in 'Core', 'Accounts', 'Settings', 'Desktop', 'Software', 'UserData', 'Drivers', 'Finalize') { . (Join-Path $DeployRoot "Engine\$lib.ps1") }

# ------------------------------------------------------------------- main

$Config = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
# A config without its own "software" (the default config.json) takes the catalog from Packs\ and Profiles\.
# A config made by the wizard already holds the chosen packages, so it is used as it is.
if (-not $Config.PSObject.Properties['software']) {
    Import-Catalog $Config $PSScriptRoot
    # a machine preset's "default_profile" (example: "Example PC") decides what is installed when nobody chose in the wizard
    $dp = Use-DefaultProfile $Config
    if ($dp) { Write-Log "no choice from the wizard: the default profile '$dp' decides the programs" }
}
foreach ($need in 'users', 'settings', 'software') {
    if (-not $Config.PSObject.Properties[$need]) { throw "config.json is missing '$need'" }
}
if (-not $DryRun) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { throw 'Run as administrator.' }
}
Write-Log ("start (DryRun={0}) config={1} profile={2}" -f [bool]$DryRun, $ConfigPath, (Get-Opt $Config 'profile' 'none'))
$lockDir = Get-DeployFolderToProtect $DeployRoot   # normally already done when the wizard opened; harmless to repeat
if ($lockDir) { Invoke-Change "only administrators may change $lockDir" { Protect-DeployFolder $lockDir } }
Start-ProgressWindow   # step 2 of 2: a window of its own that shows how far the deploy has got; started again after every restart
# A machine deployed under the project's old name (see Update-LegacyInstall in Common.ps1) is carried over to the W11PPI names first.
if ($DryRun) { Write-Log 'DRYRUN would carry an install made under the project''s old name over to the W11PPI names (folders, scheduled tasks), if there is one' }
else { foreach ($m in @(Update-LegacyInstall)) { Write-Log "old name: $m" $(if ($m -like 'FAILED*') { 'WARN' } else { 'INFO' }) } }
Invoke-Change "only administrators may change $(Join-Path $env:ProgramData 'W11PPI')" {
    foreach ($x in @(Protect-DataFolder)) { Write-Log "$x was not made by an administrator: not used, moved to a set-aside folder there" 'WARN' }
}
if ($Config.temp_account -and (Get-Opt $Config.settings 'lock_temp_account' $true)) {   # false only for VM tests that need Hyper-V's enhanced session (copy and paste)
    # normally already done when the wizard opened; harmless to repeat (also covers starting the engine on its own, and a resume)
    Invoke-Change "lock down the deploy account $($Config.temp_account): no network or Remote Desktop logon, expires in 3 days" {
        [void](Protect-TempAccount ([string]$Config.temp_account) $WorkDir)
    }
}
# the "Setting up this PC" wallpaper, again after every restart (the deploy account only; see Set-InstallWallpaper)
if ($DryRun) { Write-Log 'DRYRUN would show the install wallpaper on the deploy account''s desktop' }
else { try { if (Set-InstallWallpaper ([string]$Config.temp_account) $PSScriptRoot) { Write-Log 'install wallpaper set on the deploy account''s desktop' } } catch { Write-Log "could not set the install wallpaper: $($_.Exception.Message)" 'WARN' } }

$AllowDeployReboots = [bool](Get-Opt (Get-Opt $Config 'settings' $null) 'allow_deploy_reboots' $true)
$ChocoBackup = [bool](Get-Opt (Get-Opt $Config 'settings' $null) 'choco_backup' $true)   # a package pinget could not install is tried once through Chocolatey (never Python)
$script:RestartLeftToYou = $false

$stages = [ordered]@{
    accounts = { Initialize-Accounts; Complete-InitialPasswords }
    settings = { Initialize-Settings; Install-AccessGuard; Install-PatchWindow }
    drivers_before = { Install-LocalDrivers; Install-W11diDrivers; Install-Drivers 'before_software' }   # first, so Wi-Fi and network drivers exist before any download
    hardening = { Invoke-Hardening }                          # after the driver installer: the network card has its driver now
    desktop  = { Set-DesktopDefaults; Install-WallpaperRotator; Install-InfoOverlay }
    software = { Install-Software; Complete-AppTransfer }
    user_data = { Install-UserData }                          # the old PC's files to the waiting folders; moved in at each user's first sign-in
    hardening_late = { Invoke-Hardening -Late }                # the items for software that did not exist at the first pass (the services of Tailscale, Docker, SSH)
    drivers_after = { Install-Drivers 'after_software' }
    finalize = { Complete-Deploy }
}
$state = Get-State
foreach ($f in $state.failures) { [void]$script:Failures.Add([string]$f) }   # failures from before a restart
$Redo = @($Redo | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ })   # "powershell -File" delivers a comma list as one string
if ((@($stages.Keys) -join ',') -ne ((Get-DeployStageNames) -join ',')) { throw 'internal error: the stage list of Start-Deploy.ps1 differs from Get-DeployStageNames in Common.ps1' }
if ($Redo -contains 'all') { $Redo = @($stages.Keys) }   # -Redo all: every stage again
if ($Redo.Count -gt 0) {
    foreach ($r in $Redo) { if (@($stages.Keys) -notcontains $r) { throw "-Redo: unknown stage '$r' (stages: $(@($stages.Keys) -join ', '))" } }
    foreach ($n in 'done', 'stopped', 'waiting') { $state.$n = @($state.$n | Where-Object { $Redo -notcontains $_ }) }
    if ($Redo -contains 'software') { $state.programs = @() }
    $script:Failures.Clear()   # the earlier run's list is replaced: its "no network" entries would otherwise stay after a good run
    Write-Log "redo: stage(s) $($Redo -join ', ') run again; the failure list of the earlier run is replaced"
    Save-State
}
$done = @($state.done)
$givenUp = @($state.stopped | Group-Object | Where-Object { $_.Count -ge 2 } | ForEach-Object { $_.Name })   # tried again once, after a restart, and stopped again

if (@($stages.Keys | Where-Object { $done -notcontains $_ -and $givenUp -notcontains $_ }).Count -eq 0) {
    # Without this the run below says "stage X already done" nine times and ends with "finished without problems": it looks as if
    # the deploy had just run. It did nothing.
    Write-Log ("nothing was run: every stage is already marked done in $StatePath$(if ($givenUp.Count) { ' or was stopped twice by an error (' + ($givenUp -join ', ') + ')' }) (this computer has been deployed). To run stages again: -Redo <stage names> (" + ((Get-DeployStageNames) -join ', ') + ") or -Redo all; to start from nothing, delete that file.") 'WARN'
    exit 0
}

# From here on a power cut or a crash is no end: the deploy account is signed in by itself after the start, and this task goes on.
if ($DryRun) { Write-Log "DRYRUN would register the resume task ($ResumeTaskName), so that the deploy goes on after a power cut" }
elseif ($Config.temp_account -and (Get-LocalUser -Name ([string]$Config.temp_account) -ErrorAction SilentlyContinue)) {
    Invoke-Change "register the resume task ($ResumeTaskName): the deploy goes on after a power cut" { Register-DeployResume }
}

foreach ($stage in $stages.Keys) {
    if ($done -contains $stage) { Write-Log "stage $stage already done"; continue }
    if ($givenUp -contains $stage) { Write-Log "stage $stage was stopped twice by an error and is not tried again by itself" 'ERROR'; continue }
    Write-Log "stage $stage"
    foreach ($f in @($script:Failures -like "stage $stage stopped by*")) { $script:Failures.Remove($f) }   # from the first try
    $script:StageEnd = 'done'
    try {
        if ($env:W11PPI_TEST_THROW_STAGE -eq $stage) { throw 'test error (W11PPI_TEST_THROW_STAGE)' }   # lets the checks prove an error does not stop the deploy
        & $stages[$stage]
    } catch {
        # Anything not inside Invoke-Change (a missing command, a bad config value) would otherwise end the whole script here:
        # no failure list, no finalize, autologon and the deploy account left behind. Log it, count it, carry on.
        $script:StageEnd = 'stopped'
        $msg = "stage $stage stopped by an unexpected error: $($_.Exception.Message). It is not finished; to run it again, in an administrator PowerShell: powershell.exe $(Get-ResumeArguments) -Redo $stage"
        Write-Log $msg 'ERROR'
        Write-Log ('  at ' + (($_.ScriptStackTrace -replace "`r?`n", ' | '))) 'ERROR'
        [void]$script:Failures.Add($msg)
    }
    Set-StageEnd $stage $script:StageEnd
    if ($script:RebootRequested -and $stage -ne 'finalize' -and -not $AllowDeployReboots) {
        Write-Log "a restart is needed after stage $stage but 'never restart by itself' is on: carrying on without it" 'WARN'
        $script:RebootRequested = $false; $script:RestartLeftToYou = $true
    }
    if ($script:RebootRequested -and $stage -ne 'finalize') {
        if ($DryRun) {
            Write-Log ("DRYRUN would: register the resume task ($ResumeTaskName) and restart: powershell.exe " + (Get-ResumeArguments))
            $script:RebootRequested = $false
        } else {
            Write-Log ("DO: register the resume task ($ResumeTaskName) and restart: powershell.exe " + (Get-ResumeArguments))
            $rr = Invoke-ResumeRestart { Register-DeployResume } { Restart-Computer -Force }
            if ($rr.Restarted) { exit 0 }
            # No resume task (or no restart): ending here would leave autologon on and the later stages undone, with exit code 0.
            # Say so, list it, and carry on with the remaining stages in this session; the restart is left to the owner.
            $msg = "after stage ${stage}: $($rr.Error). The deploy carries on without restarting; restart by hand when it has finished"
            Write-Log $msg 'ERROR'
            [void]$script:Failures.Add($msg)
            $script:RebootRequested = $false; $script:RestartLeftToYou = $true
        }
    }
}

$problems = @($script:Failures | Select-Object -Unique)   # a stage that was tried again may have listed a problem twice
if ($problems.Count -gt 0) {
    Write-Log ("{0} problem(s):" -f $problems.Count) 'ERROR'
    $problems | ForEach-Object { Write-Log " - $_" 'ERROR' }
    if (-not $DryRun) { $problems | Set-Content -Path (Join-Path $WorkDir 'failures.txt') }
} else {
    Write-Log 'finished without problems'
}
if ($script:RebootRequested -and -not $AllowDeployReboots) { $script:RestartLeftToYou = $true }
elseif ($script:RebootRequested) {
    Invoke-Change 'final reboot' { Restart-Computer -Force }
}
if ($script:RestartLeftToYou) { Write-Log 'RESTART NEEDED: some changes only apply after a restart. Not done, because the deploy is set to never restart by itself. Restart when it suits you.' 'WARN' }
