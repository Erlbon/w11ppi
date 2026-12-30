<#
  Access-Guard.ps1 - keeps remote access working on a machine that only has remote access.
  Installed by Start-Deploy.ps1 as the scheduled task "W11PPI-AccessGuard" (SYSTEM, at start-up and every 15 minutes).
  By default it only REPORTS: what is off is written to the log and the status file, nothing is changed. It repairs only when
  access-guard.json says "repair": true (the deploy writes that when the config has rdp.access_guard = "repair").
  Each run checks, and with repair on puts right, when something is off:
    1. Remote Desktop service: not disabled, automatic, running
    2. Remote Desktop switched on (fDenyTSConnections = 0) and the network level authentication setting as configured
    3. The Remote Desktop firewall rules: enabled and open to the configured addresses (their network profile is left alone)
    4. The network profile: a Public one is noted (a Public profile can hide a rule after a reboot); it is only changed to
       Private when access-guard.json has "make_network_private": true and repair is on
    5. Each configured account: exists, enabled, not locked, password does not expire, not "must change password at
       next sign-in" (that blocks RDP with NLA), member of Administrators (when an admin) and Remote Desktop Users
    6. The account lockout threshold, as configured
    7. The Tailscale service, when it is installed
  -Check  only report what would be changed (a run without repair on does that too, but logs it).
  -Pause 2h   stop repairing for a while (m = minutes, h = hours, d = days, at most 7d), for example while you disable an
              account or close a firewall rule on purpose. The pause ends by itself; nothing is repaired meanwhile.
  -Resume     end a pause now.
  -Forget NAME   take an account out of the list the guard keeps alive (you removed it on purpose).
  Log: %ProgramData%\W11PPI\access-guard.log (only changes and failures); last run: access-guard.status.json.
  Settings: access-guard.json next to this script. Keep this file ASCII only.
#>
param(
    [string]$ConfigPath = '',
    [switch]$Check,
    [string]$Pause = '',
    [switch]$Resume,
    [string]$Forget = ''
)
$ErrorActionPreference = 'Continue'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'access-guard.json' }
$dir = Split-Path $ConfigPath
$logPath = Join-Path $dir 'access-guard.log'
$script:changes = 0     # repairs made
$script:found = 0       # things that were off
$script:failures = 0
$script:RepairAllowed = $false   # set from the config below; nothing is repaired unless the owner asked for it

function Say {
    param([string]$Message, [switch]$Quiet)
    $line = '{0} {1}' -f (Get-Date -Format 's'), $Message
    if ($Check -or -not $Quiet) { Write-Host $line }
    if (-not $Check) { try { Add-Content -Path $logPath -Value $line } catch { } }
}

function Fix {
    # $Test returns $true when all is well; otherwise $Repair runs (not under -Check)
    param([string]$What, [scriptblock]$Test, [scriptblock]$Repair)
    $ok = $true
    try { $ok = [bool](& $Test) } catch { $ok = $false }
    if ($ok) { return }
    $script:found++
    if ($Check) { Say "would fix: $What"; return }
    if (-not $script:RepairAllowed) { Say "needs fixing (report only, nothing was changed): $What"; return }
    try { & $Repair | Out-Null; $script:changes++; Say "fixed: $What" }
    catch { $script:failures++; Say "FAILED: $What - $($_.Exception.Message)" }
}

. (Join-Path $PSScriptRoot 'Firewall-Lib.ps1')   # address checks (Format-FirewallAddress, Test-FirewallRuleState, ...), copied next to this file

function Invoke-NetworkProfileStep {
    # A Public network can hide the Remote Desktop rule after a reboot. That is only noted here: the owner may have made the
    # network Public on purpose (a laptop in a cafe). It is switched to Private only when the config says make_network_private AND
    # the guard is allowed to repair.
    param($Profiles, [bool]$MakePrivate, [scriptblock]$SetPrivate = { param($p) Set-NetConnectionProfile -InterfaceIndex $p.InterfaceIndex -NetworkCategory Private })
    foreach ($p in @($Profiles | Where-Object { $_.NetworkCategory -eq 'Public' })) {
        $np = $p
        if ($MakePrivate) {
            Fix "network profile '$($np.Name)' is Public" { $false } { & $SetPrivate $np }
        } else {
            Say "note: network '$($np.Name)' is Public; Remote Desktop firewall rules may not apply on it (the guard leaves it as it is)" -Quiet
        }
    }
}

function Get-LockoutThresholdNow {
    # LockoutBadCount from the local security policy (the same in every language, unlike the text of "net accounts");
    # $null when it cannot be read (not elevated, secedit failed).
    $tmp = Join-Path $env:TEMP ('guard-secpol-' + [guid]::NewGuid().ToString('N') + '.inf')
    try {
        & secedit.exe /export /cfg $tmp /areas SECURITYPOLICY | Out-Null
        if ($LASTEXITCODE -ne 0) { return $null }
        $m = [regex]::Match((Get-Content -Path $tmp -Raw), '(?m)^\s*LockoutBadCount\s*=\s*(\d+)')
        if ($m.Success) { return [int]$m.Groups[1].Value }
    } catch { } finally { Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue }
    return $null
}

# dot-sourced (tests): stop after the function definitions
if ($MyInvocation.InvocationName -eq '.') { return }

if (-not (Test-Path $ConfigPath)) { Say "no config at $ConfigPath, nothing to guard"; exit 0 }
$cfg = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
$pausePath = Join-Path $dir 'access-guard.pause'
if ($Resume) { Remove-Item $pausePath -Force -ErrorAction SilentlyContinue; Say 'resumed: the guard repairs again from now on'; exit 0 }
if ($Pause) {
    if ($Pause -notmatch '^(\d{1,3})\s*([mhd])$') { Write-Host "-Pause wants a length like 30m, 2h or 1d (got '$Pause')" -ForegroundColor Red; exit 1 }
    $n = [int]$Matches[1]
    $span = $(switch ($Matches[2]) { 'm' { New-TimeSpan -Minutes $n } 'h' { New-TimeSpan -Hours $n } default { New-TimeSpan -Days $n } })
    if ($span.TotalDays -gt 7) { $span = New-TimeSpan -Days 7 }   # a pause nobody remembers is how access gets lost
    $until = (Get-Date) + $span
    Set-Content -Path $pausePath -Value $until.ToString('s') -Encoding ASCII
    Say ("paused until {0}: nothing is repaired meanwhile (-Resume ends it)" -f $until.ToString('yyyy-MM-dd HH:mm'))
    exit 0
}
if ($Forget) {
    $keep = @($cfg.users | Where-Object { [string]$_.name -ne $Forget })
    if ($keep.Count -eq @($cfg.users).Count) { Write-Host "No account called '$Forget' in the guard's list." -ForegroundColor Yellow; exit 1 }
    $cfg.users = $keep
    $cfg | ConvertTo-Json -Depth 6 | Set-Content -Path $ConfigPath -Encoding ASCII
    Say "forgot account ${Forget}: the guard no longer keeps it alive"
    exit 0
}
if (Test-Path $pausePath) {
    $until = $null
    try { $until = [datetime](Get-Content $pausePath -Raw).Trim() } catch { }
    if ($until -and $until -gt (Get-Date) -and $until -le (Get-Date).AddDays(7)) {   # -Pause never makes a longer one
        if (-not $Check) { [pscustomobject]@{ lastRun = (Get-Date -Format s); changes = 0; failures = 0; paused = $true; until = $until.ToString('s') } | ConvertTo-Json | Set-Content -Path (Join-Path $dir 'access-guard.status.json') -Encoding ASCII }
        Say ("paused until {0}: nothing checked" -f $until.ToString('yyyy-MM-dd HH:mm')) -Quiet
        exit 0
    }
    Remove-Item $pausePath -Force -ErrorAction SilentlyContinue   # an unreadable, past or too long pause ends here
    Say 'the pause is over: the guard repairs again'
}
$script:RepairAllowed = (-not $Check) -and ($cfg.repair -eq $true)
$from = @($cfg.allowed_from)
$nla = $(if ($null -ne $cfg.nla) { [int][bool]$cfg.nla } else { 1 })

# 1. the service
$svc = Get-Service -Name TermService -ErrorAction SilentlyContinue
if ($svc) {
    Fix 'Remote Desktop service start type' { (Get-CimInstance Win32_Service -Filter "Name='TermService'").StartMode -eq 'Auto' } { Set-Service -Name TermService -StartupType Automatic }
    Fix 'Remote Desktop service running' { (Get-Service -Name TermService).Status -eq 'Running' } { Start-Service -Name TermService }
    foreach ($n in 'SessionEnv', 'UmRdpService') {
        Fix "service $n not disabled" { (Get-CimInstance Win32_Service -Filter "Name='$n'").StartMode -ne 'Disabled' } { Set-Service -Name $n -StartupType Manual }
    }
}

# 2. switched on, and NLA as configured
$ts = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
Fix 'Remote Desktop switched on' { (Get-ItemProperty -Path $ts -Name fDenyTSConnections).fDenyTSConnections -eq 0 } { Set-ItemProperty -Path $ts -Name fDenyTSConnections -Value 0 -Type DWord }
Fix 'network level authentication setting' { (Get-ItemProperty -Path "$ts\WinStations\RDP-Tcp" -Name UserAuthentication).UserAuthentication -eq $nla } { Set-ItemProperty -Path "$ts\WinStations\RDP-Tcp" -Name UserAuthentication -Value $nla -Type DWord }

# 3. the firewall rules (the group id is the same in every language): enabled and open to the configured addresses only.
# An address list that is empty or has a typo is refused and the rules are left alone: a rule that cannot take the list stays open to Any.
$fromProblem = $null
try { $from = @(Get-FirewallAddressList $from) } catch { $fromProblem = $_.Exception.Message }
if ($fromProblem) {
    $script:failures++
    Say "FAILED: allowed_from is not usable ($fromProblem): the firewall rules are left alone"
} else {
    foreach ($rule in @(Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752' -ErrorAction SilentlyContinue)) {
        $r = $rule
        Fix "firewall rule '$($r.DisplayName)' (on, allowed addresses)" {
            Test-FirewallRuleState ($r.Enabled -eq 'True') @(($r | Get-NetFirewallAddressFilter).RemoteAddress) $from
        } { Set-RdpFirewallRules -Addresses $from -GetRules { $r } }   # addresses first, then enabled; the rule's profile is not touched
    }
}

# 4. a Public network profile: noted, changed only when asked for
Invoke-NetworkProfileStep @(Get-NetConnectionProfile -ErrorAction SilentlyContinue) ($cfg.make_network_private -eq $true)

# 5. the accounts
foreach ($u in @($cfg.users)) {
    $name = [string]$u.name
    $lu = Get-LocalUser -Name $name -ErrorAction SilentlyContinue
    if (-not $lu) { $script:failures++; Say "FAILED: account $name does not exist"; continue }
    Fix "account $name enabled" { (Get-LocalUser -Name $name).Enabled } { Enable-LocalUser -Name $name }
    $adsi = [ADSI]"WinNT://./$name,user"
    Fix "account $name not locked out" { -not $adsi.IsAccountLocked } { $adsi.IsAccountLocked = $false; $adsi.SetInfo() }
    if ($cfg.password_never_expires) {
        Fix "account $name password never expires" { $null -eq (Get-LocalUser -Name $name).PasswordExpires } { Set-LocalUser -Name $name -PasswordNeverExpires $true }
    }
    Fix "account $name not forced to change the password at next sign-in" { -not [bool]$adsi.PasswordExpired } { $adsi.PasswordExpired = 0; $adsi.SetInfo() }
    if ($u.admin) {
        # groups by their well-known SID (544 Administrators, 555 Remote Desktop Users): their names are translated on other languages
        Fix "account $name in Administrators" { @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*\$name" }).Count -gt 0 } { Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $name }
    }
    Fix "account $name in Remote Desktop Users" { @(Get-LocalGroupMember -SID 'S-1-5-32-555' -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*\$name" }).Count -gt 0 } { Add-LocalGroupMember -SID 'S-1-5-32-555' -Member $name }
}

# 6. lockout policy
$lockWant = $null
if ($null -ne $cfg.lockout_threshold) { $lockWant = [int]$cfg.lockout_threshold } elseif ($cfg.lockout_off) { $lockWant = 0 }   # lockout_off: older config files
if ($null -ne $lockWant) {
    Fix "account lockout threshold is $lockWant" {
        $cur = Get-LockoutThresholdNow
        if ($null -eq $cur) { -not $script:RepairAllowed } else { $cur -eq $lockWant }   # unreadable: set it again when repairing, say nothing otherwise
    } { [void](& net.exe accounts "/lockoutthreshold:$lockWant"); if ($LASTEXITCODE -ne 0) { throw "net accounts exit code $LASTEXITCODE" } }
}

# 7. Tailscale
$ts2 = Get-Service -Name 'Tailscale' -ErrorAction SilentlyContinue
if ($ts2) {
    Fix 'Tailscale service start type' { (Get-CimInstance Win32_Service -Filter "Name='Tailscale'").StartMode -eq 'Auto' } { Set-Service -Name Tailscale -StartupType Automatic }
    Fix 'Tailscale service running' { (Get-Service -Name Tailscale).Status -eq 'Running' } { Start-Service -Name Tailscale }
}

# bookkeeping: a small status file, and the log never grows past about 500 KB
if (-not $Check) {
    [pscustomobject]@{ lastRun = (Get-Date -Format s); mode = $(if ($script:RepairAllowed) { 'repair' } else { 'report' }); found = $script:found; changes = $script:changes; failures = $script:failures } | ConvertTo-Json | Set-Content -Path (Join-Path $dir 'access-guard.status.json') -Encoding ASCII
    try { if ((Get-Item $logPath -ErrorAction SilentlyContinue).Length -gt 512KB) { Get-Content $logPath -Tail 300 | Set-Content $logPath } } catch { }
}
Say ("done: {0} found, {1} repaired, {2} failed ({3})" -f $script:found, $script:changes, $script:failures, $(if ($script:RepairAllowed) { 'repair on' } else { 'report only' })) -Quiet
