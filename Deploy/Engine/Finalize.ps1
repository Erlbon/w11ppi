# Engine\Finalize.ps1 - the finalize stage: resume task for a restart, removal of autologon and the deploy account.
# Dot-sourced by Start-Deploy.ps1: only function definitions here, no code that runs. The functions use the script's own
# variables ($Config, $DryRun, $WorkDir, $Failures, ...) and $DeployRoot (the Deploy folder), never $PSScriptRoot, which in a
# dot-sourced file is this folder. Keep this file ASCII only.

function Get-ResumeArguments {
    # The command line the resume task runs after a restart: this same script with the SAME chosen config and work folder
    # (without them it would start from the default config.json and lose every choice made in the wizard).
    $cfg = $(if (Test-Path $ConfigPath) { (Resolve-Path $ConfigPath).Path } else { $ConfigPath })
    $wd  = $(if (Test-Path $WorkDir) { (Resolve-Path $WorkDir).Path } else { $WorkDir })
    return ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -ConfigPath "{1}" -WorkDir "{2}"' -f $EnginePath, $cfg, $wd)
}

function Register-DeployResume {
    # A scheduled task at logon of the deploy account, run level Highest: a Run-key entry starts WITHOUT administrator
    # rights (the engine refuses to run), a task with Highest starts elevated. Autologon (from the answer file) signs the account in.
    $have = Get-ScheduledTask -TaskName $ResumeTaskName -ErrorAction SilentlyContinue
    if ($have -and $have.Actions[0].Arguments -eq (Get-ResumeArguments)) { return }   # this may be the task that runs us now
    $user = $(if ($Config.temp_account) { [string]$Config.temp_account } else { $env:USERNAME })
    $action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument (Get-ResumeArguments)
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $princ   = New-ScheduledTaskPrincipal -UserId ('{0}\{1}' -f $env:COMPUTERNAME, $user) -LogonType Interactive -RunLevel Highest
    $set     = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 6)
    [void](Register-ScheduledTask -TaskName $ResumeTaskName -Action $action -Trigger $trigger -Principal $princ -Settings $set -Force)
}

function Get-CleanupScript {
    # The text of work\cleanup.ps1, run by a SYSTEM task at the next start: it checks again that another administrator is ready, removes
    # the deploy account for real (Remove-DeployAccount: checked, and disabled when it cannot be removed) and only then unregisters
    # its own task. While the account is still there the task stays and tries again at the next start; what happened goes to the log.
    param([string]$Name, [string]$CommonPath, [string]$LogPath, [string]$TaskName)
    $body = @'
$name = '__TEMP__'
. '__COMMON__'
$gate = Test-TempAccountRemovable $name
if (-not $gate.Safe) {
    # the task stays: it tries again at the next start, when somebody has made an administrator
    Add-Content -Path '__LOG__' -Value ('{0} deploy account {1} NOT removed: {2}' -f (Get-Date -Format 's'), $name, $gate.Reason)
    exit 1
}
$r = Remove-DeployAccount $name
if (-not $r.Removed) {
    # the task stays: it tries again at the next start
    Add-Content -Path '__LOG__' -Value ('{0} deploy account {1} NOT removed: {2}{3}' -f (Get-Date -Format 's'), $name, $r.Message, $(if ($r.Disabled) { ' (it is disabled now)' } else { ' (it is still enabled)' }))
    exit 1
}
Add-Content -Path '__LOG__' -Value ('{0} deploy account {1} removed' -f (Get-Date -Format 's'), $name)
Unregister-ScheduledTask -TaskName '__TASK__' -Confirm:$false -ErrorAction SilentlyContinue
'@
    $q = { param($v) $v.Replace("'", "''") }   # the values sit inside single quotes in the script
    return $body.Replace('__TEMP__', (& $q $Name)).Replace('__COMMON__', (& $q $CommonPath)).Replace('__LOG__', (& $q $LogPath)).Replace('__TASK__', (& $q $TaskName))
}

function Show-NoAdministrator {
    # The PC has no administrator of its own: the deploy account must stay, and must not expire, or nobody could ever sign in again.
    # It keeps its network and Remote Desktop ban. A text file on the screen says what to do; the finalize stage waits (the resume
    # task runs it again at every sign-in), so once there is an administrator the deploy ends as usual.
    param([string]$TempAccount, [string]$Reason)
    foreach ($f in @($script:Failures -like 'NOT removing the deploy account*')) { $script:Failures.Remove($f) }   # from an earlier try
    $msg = "NOT removing the deploy account $TempAccount and automatic sign-in: $Reason. Until this is solved, everybody who can touch this PC is an administrator on it"
    Write-Log $msg 'ERROR'
    [void]$script:Failures.Add($msg)
    Invoke-Change "$TempAccount does not expire while it is the only administrator" { Set-LocalUser -Name $TempAccount -AccountNeverExpires }
    $file = Join-Path $WorkDir 'NO ADMINISTRATOR YET.txt'
    $text = @('W11PPI: THIS PC HAS NO ADMINISTRATOR OF ITS OWN YET', '',
        "Why: $Reason.", '',
        "The PC signs in by itself as $TempAccount, an administrator without a password. Everybody who can touch the PC can use",
        'it. It cannot be used over the network or Remote Desktop. Solve this before you leave the PC or give it away.', '',
        'What to do: right-click Start, choose Terminal (Admin), and type these two lines with a name of your own for NAME.',
        'The first one asks for a password (an account that is there already: /active:yes instead of /add).', '',
        '    net user NAME * /add',
        "    Add-LocalGroupMember -SID S-1-5-32-544 -Member NAME", '',
        "Then restart the PC. W11PPI finishes by itself and removes $TempAccount. If it does not, type this in Terminal (Admin):", '',
        "    powershell.exe $(Get-ResumeArguments) -Redo finalize")
    foreach ($l in $text) { if ($l) { Write-Log ('  ' + $l) 'WARN' } }
    Set-Content -LiteralPath $file -Value $text -Encoding ASCII
    Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $file)
}

function Complete-Deploy {
    $tmp = $Config.temp_account
    try { [void](Clear-RunScriptPasswords (Join-Path $DeployRoot 'Presets')) } catch { }   # belt and braces: the accounts stage already did it
    $atCopy = Join-Path $WorkDir 'app-transfer'   # the installers the wizard copied from an App Transfer hand-off: not needed any more
    if (Test-Path -LiteralPath $atCopy) { Invoke-Change 'remove the copied App Transfer installers (work\app-transfer)' { Remove-Item -LiteralPath $atCopy -Recurse -Force } }
    # Never take the last way in away: autologon and the deploy account go only when another enabled administrator with a password
    # exists (and the cleanup task checks again before it deletes the account). Otherwise: loud, listed, everything stays.
    if ($tmp -and $DryRun) {
        Write-Log "DRYRUN would check that an administrator other than $tmp is enabled with a password set; if not, $tmp and autologon stay and the problem is listed"
    } elseif ($tmp) {
        $gate = Test-TempAccountRemovable ([string]$tmp)
        if (-not $gate.Safe) {
            Show-NoAdministrator ([string]$tmp) $gate.Reason
            $script:StageEnd = 'waiting'
            return
        }
        Write-Log "administrator(s) ready to take over: $($gate.Admins -join ', ')"
        foreach ($f in @($script:Failures -like 'NOT removing the deploy account*')) { $script:Failures.Remove($f) }   # solved since an earlier try
    }
    Invoke-Change 'remove autologon and the resume entries' {
        $wl = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
        Set-ItemProperty -Path $wl -Name AutoAdminLogon -Value '0' -Type String
        Remove-ItemProperty -Path $wl -Name DefaultPassword -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $ResumeTaskName -Confirm:$false -ErrorAction SilentlyContinue
    }
    if ($tmp) {
        Invoke-Change "schedule removal of $tmp at next startup" {
            $script = Join-Path $WorkDir 'cleanup.ps1'
            $body = Get-CleanupScript -Name ([string]$tmp) -CommonPath (Join-Path $DeployRoot 'Common.ps1') -LogPath (Join-Path $WorkDir 'cleanup.log') -TaskName 'W11PPI-DeployCleanup'
            Set-Content -Path $script -Value $body -Encoding ASCII
            $action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $script)
            $trigger = New-ScheduledTaskTrigger -AtStartup
            Register-ScheduledTask -TaskName 'W11PPI-DeployCleanup' -Action $action -Trigger $trigger -User 'SYSTEM' -RunLevel Highest -Force
        }
    }
    Remove-DeployBulk
    $script:RebootRequested = $true
}

function Get-DeployBulkFolders {
    # The big folders of the copied Deploy folder that nothing needs once the deploy is done: the driver
    # pack, the saved installers, pinget's copy (it is in Program Files now) and an old stick's winget files. So are the owner's machine files and
    # lists of what a PC had: they name accounts and networks, and every user can read this folder. work\ (logs, state,
    # the chosen config) and the scripts stay. Only for a Deploy folder on the system drive: the stick keeps its originals.
    param([string]$Root = $DeployRoot)
    if (-not $Root -or -not ([IO.Path]::GetFullPath($Root)).StartsWith(($env:SystemDrive + '\'), [StringComparison]::OrdinalIgnoreCase)) { return @() }
    return @(foreach ($n in 'SDI', 'Installers', 'Pinget', 'Winget', 'Profiles\Machines', 'Profiles\Records') { $p = Join-Path $Root $n; if (Test-Path -LiteralPath $p) { $p } })
}

function Remove-DeployBulk {
    $bulk = @(Get-DeployBulkFolders)
    if ($bulk.Count -eq 0) { return }
    if ($DryRun) { Write-Log ('DRYRUN would delete ' + ($bulk -join ', ') + ' (keeps work\ and the logs)'); return }
    foreach ($p in $bulk) {
        $mb = [int]((@(Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue) | Measure-Object Length -Sum).Sum / 1MB)
        Invoke-Change "delete $p ($mb MB; the stick keeps the original)" { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction Stop }
    }
}
