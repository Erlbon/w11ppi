# Firewall-Lib.ps1 - firewall address handling shared by Start-Deploy.ps1, Start-Wizard.ps1 and Access-Guard.ps1 (dot-sourced).
# Copied next to Access-Guard.ps1 by the deploy, because the guard runs from C:\ProgramData\W11PPI. Keep this file ASCII only.

function ConvertTo-FirewallAddress {
    # Windows reads an IPv4 range given as 100.64.0.0/10 back as 100.64.0.0/255.192.0.0 (checked against the built-in rules,
    # e.g. 127.0.0.0/255.0.0.0), so comparing the configured text with what Get-NetFirewallAddressFilter returns never matched and
    # the guard rewrote the rule every 15 minutes. Both sides go through this before they are compared.
    param([string]$Address)
    if ($Address -match '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,2})$' -and [int]$Matches[2] -le 32) {
        $len = [int]$Matches[2]
        $all32 = [uint64]4294967295   # not 0xFFFFFFFF: PowerShell reads that literal as the Int32 -1
        $mask = [uint32]($all32 -band ($all32 -shl (32 - $len)))
        $b = [BitConverter]::GetBytes($mask); [array]::Reverse($b)
        return ('{0}/{1}' -f $Matches[1], ([System.Net.IPAddress]::new($b)).ToString())
    }
    return $Address
}

function Test-IpLiteral {
    # 'v4' or 'v6' for a plain IP address in its usual spelling, otherwise $null (no shortcuts like 10.1 or 1)
    param([string]$Text)
    if ($Text -match '^\d{1,3}(\.\d{1,3}){3}$') {
        foreach ($o in $Text.Split('.')) { if ([int]$o -gt 255) { return $null } }
        return 'v4'
    }
    if ($Text -match '^[0-9A-Fa-f:.]+$' -and $Text.Contains(':')) {
        $ip = $null
        if ([System.Net.IPAddress]::TryParse($Text, [ref]$ip) -and $ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) { return 'v6' }
    }
    return $null
}

function Format-FirewallAddress {
    # The address in the form Set-NetFirewallRule takes, or $null when it is not one. Accepted: LocalSubnet, Any, an IPv4 or IPv6
    # address, a range (first-last) and a network (address/length, or IPv4 address/mask). Anything else is a typo and must never be
    # passed on: a rule that fails to take a new list stays open to Any.
    param([string]$Address)
    $a = ([string]$Address).Trim()
    if ($a -ieq 'LocalSubnet') { return 'LocalSubnet' }
    if ($a -ieq 'Any') { return 'Any' }
    if ($a.Contains('-')) {
        $p = $a.Split('-')
        if ($p.Count -ne 2) { return $null }
        $f1 = Test-IpLiteral $p[0]; $f2 = Test-IpLiteral $p[1]
        if ($f1 -and $f1 -eq $f2) { return $a }
        return $null
    }
    if ($a.Contains('/')) {
        $p = $a.Split('/')
        if ($p.Count -ne 2) { return $null }
        $fam = Test-IpLiteral $p[0]
        if (-not $fam) { return $null }
        if ($p[1] -match '^\d{1,3}$') { if ([int]$p[1] -le $(if ($fam -eq 'v4') { 32 } else { 128 })) { return $a } else { return $null } }
        if ($fam -eq 'v4' -and (Test-IpLiteral $p[1]) -eq 'v4') {
            $bits = (($p[1].Split('.') | ForEach-Object { [Convert]::ToString([int]$_, 2).PadLeft(8, '0') }) -join '')
            if ($bits -match '^1*0*$') { return $a }   # a netmask: ones, then zeros
        }
        return $null
    }
    if (Test-IpLiteral $a) { return $a }
    return $null
}

function Get-FirewallAddressList {
    # The list of allowed addresses in the form the firewall takes. THROWS on an empty list or on the first entry that is not an
    # address (naming it), so the caller stops before it touches a rule.
    param($List)
    $items = @(@($List) | Where-Object { $null -ne $_ -and ([string]$_).Trim() -ne '' })
    if ($items.Count -eq 0) { throw 'the list of addresses allowed to connect is empty: nobody would be allowed in' }
    $out = @()
    foreach ($i in $items) {
        $f = Format-FirewallAddress ([string]$i)
        if (-not $f) { throw "'$i' is not an address Windows Firewall can use (write LocalSubnet, an address such as 192.168.1.20, a range such as 10.0.0.1-10.0.0.9 or a network such as 192.168.1.0/24)" }
        $out += $f
    }
    return @($out)
}

function Test-FirewallAddressAny {
    # $true for every spelling of "any address" (the rule would be open to the whole internet)
    param([string]$Address)
    $a = ([string]$Address).Trim()
    return ($a -ieq 'Any') -or (@('0.0.0.0/0', '::/0', '0.0.0.0/0.0.0.0', '0.0.0.0-255.255.255.255') -contains $a)
}

function Test-FirewallRuleState {
    # $true when a firewall rule is in order: enabled and open to exactly the wanted addresses (as Windows reads them back, see
    # ConvertTo-FirewallAddress). The rule's network profile is deliberately not part of this: it is the owner's choice.
    param([bool]$Enabled, $Addresses, $Want)
    if (-not $Enabled) { return $false }
    $have = @(@($Addresses) | ForEach-Object { ConvertTo-FirewallAddress ([string]$_) } | Sort-Object)
    $wanted = @(@($Want) | ForEach-Object { ConvertTo-FirewallAddress ([string]$_) } | Sort-Object)
    return (($have -join ',') -eq ($wanted -join ','))
}

function Set-RdpFirewallRules {
    # Opens the Remote Desktop firewall rules to $Addresses: the list is checked first (a typo throws before any rule is touched),
    # the addresses are set while the rules are still off, and only then are they enabled. If anything fails on the way the rules are
    # switched off again: a rule that did not take the new addresses must not stay on, because it would be open to Any.
    # The script blocks can be replaced (tests); by default they use the NetSecurity cmdlets, with -ErrorAction Stop because the access
    # guard runs with 'Continue', where a refused address would not stop the enabling. The group id is language neutral.
    param(
        [string[]]$Addresses,
        [scriptblock]$GetRules   = { Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752' -ErrorAction Stop },
        [scriptblock]$SetAddress = { param($rules, $addr) $rules | Set-NetFirewallRule -RemoteAddress $addr -ErrorAction Stop },
        [scriptblock]$Enable     = { param($rules) $rules | Enable-NetFirewallRule -ErrorAction Stop },
        [scriptblock]$Disable    = { param($rules) $rules | Disable-NetFirewallRule -ErrorAction Stop }
    )
    $list = @(Get-FirewallAddressList $Addresses)
    $rules = @(& $GetRules)
    if ($rules.Count -eq 0) { throw 'no Remote Desktop firewall rules were found' }
    try { & $SetAddress $rules $list; & $Enable $rules }
    catch { try { & $Disable $rules } catch { }; throw }
}
