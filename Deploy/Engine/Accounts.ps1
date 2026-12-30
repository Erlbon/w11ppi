# Engine\Accounts.ps1 - the accounts stage: users, groups, pictures, the initial-password note.
# Dot-sourced by Start-Deploy.ps1: only function definitions here, no code that runs. The functions use the script's own
# variables ($Config, $DryRun, $WorkDir, $Failures, ...) and $DeployRoot (the Deploy folder), never $PSScriptRoot, which in a
# dot-sourced file is this folder. Keep this file ASCII only.

function Read-NewPassword {
    param([string]$UserName)
    if ($Passwords.ContainsKey($UserName)) { return $Passwords[$UserName] }
    if ($DryRun) { return (ConvertTo-SecureString 'dry-run-only' -AsPlainText -Force) }
    $min = [Math]::Max(1, (Get-MinPasswordLength $Config.settings))   # never empty: Remote Desktop refuses empty passwords
    while ($true) {
        $a = Read-Host -AsSecureString -Prompt "Password for $UserName"
        $b = Read-Host -AsSecureString -Prompt "Repeat password for $UserName"
        $pa = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($a))
        $pb = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($b))
        if ($pa.Length -ge $min -and $pa -ceq $pb) { return $a }
        Write-Host $(if ($min -le 1) { 'Passwords differ or are empty. Try again.' } else { "Passwords differ or are shorter than $min characters. Try again." })
    }
}

function Grant-ServiceLogonRight {
    param([string]$UserName)
    Add-UserRight 'SeServiceLogonRight' $UserName $WorkDir
}

function Set-AccountPicture {
    # Windows keeps account pictures per user SID: files under C:\Users\Public\AccountPictures\<SID> and their
    # paths in HKLM\...\AccountPicture\Users\<SID> (Image32 .. Image448). UNTESTED on a real sign-in screen.
    param([string]$UserName, [string]$Picture)
    $src = $(if ([IO.Path]::IsPathRooted($Picture)) { $Picture } else { Join-Path (Join-Path $DeployRoot 'Pictures') $Picture })
    if (-not (Test-Path $src)) { throw "picture not found: $src" }
    $sid   = (Get-LocalUser -Name $UserName).SID.Value
    $files = New-AccountPictureFiles -Source $src -OutDir (Join-Path $env:PUBLIC ('AccountPictures\' + $sid))
    $reg   = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AccountPicture\Users\$sid"
    New-Item -Path $reg -Force | Out-Null
    foreach ($size in $files.Keys) { Set-ItemProperty -Path $reg -Name "Image$size" -Value $files[$size] -Type String }
}

function Get-ReservedUserNames {
    # names no user may take: the deploy account and this computer's names (see Test-UserName)
    $r = @([string]$Config.temp_account, $env:COMPUTERNAME)
    if ($Config.computer_name -and $Config.computer_name -ne '*') { $r += [string]$Config.computer_name }
    return $r
}

function Initialize-Accounts {
    $script:CreatedNow = New-Object System.Collections.ArrayList   # accounts made in this run (only they have the install password)
    # Names that would break the machine are refused here, not created: the deploy account (deleted at the end), the built-in
    # accounts (never given a password here, then switched on by the access guard) and this computer's name.
    $reserved = Get-ReservedUserNames
    $usable = New-Object System.Collections.ArrayList
    foreach ($u in @($Config.users)) {
        $bad = Test-UserName ([string]$u.name) $reserved
        if ($bad) {
            Write-Log "user $($u.name) refused: $bad" 'ERROR'
            [void]$script:Failures.Add("user $($u.name) refused: $bad")
        } else { [void]$usable.Add($u) }
    }
    # Nothing is created or changed unless somebody can sign in afterwards: an administrator among the usable names, or one that
    # is already on this machine. The deploy account then stays (see Complete-Deploy).
    if (-not @($usable | Where-Object { Get-Opt $_ 'admin' $false })) {
        $already = $(if ($DryRun) { $null } else { Test-TempAccountRemovable ([string]$Config.temp_account) })
        if (-not $already -or -not $already.Safe) {
            $msg = 'accounts: no usable administrator in the user list and none ready on this machine: no account was created or changed, the deploy account stays'
            Write-Log $msg 'ERROR'
            [void]$script:Failures.Add($msg)
            return
        }
    }
    foreach ($u in @($usable)) {
        $name = [string]$u.name
        $failuresBefore = $script:Failures.Count
        $neverExpires = [bool](Get-Opt $Config.settings 'password_never_expires' $false)   # off by default: Windows' own password age applies
        $existing = Get-LocalUser -Name $name -ErrorAction SilentlyContinue
        if (-not $existing) {
            $pw = Read-NewPassword $name
            Invoke-Change "create local user $name" {
                New-LocalUser -Name $name -Password $pw -FullName $name -AccountNeverExpires -PasswordNeverExpires:$neverExpires
                [void]$script:CreatedNow.Add([string]$name)
            }
            if ($script:Failures.Count -gt $failuresBefore) {
                Write-Log "user $name was not created: the groups and other steps for it are skipped" 'ERROR'
                continue
            }
        } else {
            Write-Log "user $name already exists"
        }
        if ($neverExpires) {
            Invoke-Change "password never expires for $name" { Set-LocalUser -Name $name -PasswordNeverExpires $true }
        }
        # by the groups' well-known ids (544 Administrators, 545 Users, 555 Remote Desktop Users), not by name: the names are
        # translated on a non-English Windows, and a real failure must show up in the list instead of being silenced
        $isAdmin = [bool](Get-Opt $u 'admin' $false)
        $groupSid  = $(if ($isAdmin) { 'S-1-5-32-544' } else { 'S-1-5-32-545' })
        $groupName = $(if ($isAdmin) { 'Administrators' } else { 'Users' })
        Invoke-Change "add $name to $groupName" { Add-ToLocalGroup $groupSid $name }
        Invoke-Change "add $name to Remote Desktop Users" { Add-ToLocalGroup 'S-1-5-32-555' $name }
        $pic = [string](Get-Opt $u 'picture' '')
        if ($pic) {
            Invoke-Change "account picture for $name" { Set-AccountPicture -UserName $name -Picture $pic }
        }
        if (Get-Opt $u 'service_account' $false) {
            Invoke-Change "grant log-on-as-a-service to $name" { Grant-ServiceLogonRight -UserName $name }
        }
    }
}

function Complete-InitialPasswords {
    # When the accounts were made with the initial password of an exported run script: note which accounts and when their password
    # was set (the wallpaper panel shows a red row until it has changed), and blank the plain-text password in the scripts here.
    if (-not [bool](Get-Opt $Config.settings 'initial_password_in_use' $false)) { return }
    if ($DryRun) { Write-Log 'DRYRUN would note which accounts have the initial password (for the wallpaper panel) and blank it in Deploy\Presets'; return }
    Invoke-Change 'note which accounts have the initial password, and blank it in the scripts on this machine' {
        $rows = @()
        foreach ($n in @($script:CreatedNow)) {
            $lu = Get-LocalUser -Name $n -ErrorAction SilentlyContinue
            if ($lu -and $lu.PasswordLastSet) { $rows += [pscustomobject]@{ name = [string]$n; passwordLastSet = $lu.PasswordLastSet.ToString('s') } }
        }
        $dir = Join-Path $env:ProgramData 'W11PPI'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        ConvertTo-Json -InputObject @($rows) | Set-Content -Path (Join-Path $dir 'initial-passwords.json') -Encoding ASCII
        $cleared = Clear-RunScriptPasswords (Join-Path $DeployRoot 'Presets')
        Write-Log "initial password: $($rows.Count) account(s) noted, plain text blanked in $cleared script(s)"
    }
}
