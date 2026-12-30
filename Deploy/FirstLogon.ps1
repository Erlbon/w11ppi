<#
  FirstLogon.ps1 - installs the programs that belong in ONE user's own account, at that user's sign-in after the deploy
  (Dossier, Claude desktop, the claude command). The deploy engine puts this file, the
  installers and first-logon.json in %ProgramData%\W11PPI\FirstLogon and registers the task W11PPI-FirstLogon (at that user's
  sign-in). Each step runs once: it is marked done in HKCU\Software\W11PPI\FirstLogon. When nothing is left it ends at once,
  without a window; otherwise it opens a window that says what it downloads or runs, from where and to where, and keeps a log in
  %LOCALAPPDATA%\W11PPI\first-logon.log. It never signs in to anything. Keep this file ASCII only.
#>
param(
    [switch]$Visible,          # set when it restarts itself in a window (the task starts it hidden)
    [string]$ListPath = '',    # default first-logon.json next to this script
    [string]$MarkKey = 'HKCU:\Software\W11PPI\FirstLogon',
    [switch]$DryRun            # print what it would do; change and run nothing (the tests)
)
$ErrorActionPreference = 'Stop'
if (-not $ListPath) { $ListPath = Join-Path $PSScriptRoot 'first-logon.json' }
$list = Get-Content -LiteralPath $ListPath -Raw | ConvertFrom-Json
if ([string]$list.user -and $env:USERNAME -ne [string]$list.user -and -not $DryRun) { exit 0 }   # these programs are for one account only

function Test-StepDone { param([string]$Key) try { return [bool](Get-ItemProperty -Path $MarkKey -Name $Key -ErrorAction Stop).$Key } catch { return $false } }
$todo = @($list.steps | Where-Object { -not (Test-StepDone ([string]$_.key)) })
if ($todo.Count -eq 0) { exit 0 }
if (-not $Visible -and -not $DryRun) {
    # the task starts hidden; there is work, so show it
    Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -Visible' -f $PSCommandPath)
    exit 0
}

$logDir = $(if ($DryRun) { Split-Path -Parent $ListPath } else { Join-Path $env:LOCALAPPDATA 'W11PPI' })   # a dry run writes nothing into the profile
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir 'first-logon.log'
function Say { param([string]$m, [string]$Color = 'Gray') Write-Host $m -ForegroundColor $Color; Add-Content -Path $log -Value ('{0} {1}' -f (Get-Date -Format s), $m) }
$host.UI.RawUI.WindowTitle = 'W11PPI: setting up programs for ' + $env:USERNAME
Say ("W11PPI first sign-in of {0}: {1} program(s) to set up in your own account. Nothing here signs in to anything." -f $env:USERNAME, $todo.Count) 'Cyan'

$failed = 0
foreach ($s in $todo) {
    $name = [string]$s.name
    try {
        switch ([string]$s.manager) {
            'local' {
                $file = Join-Path $PSScriptRoot ([string]$s.file)
                if ($s.sha256 -and (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne [string]$s.sha256) { throw "the file $file is not the one the deploy checked (SHA256 differs): not run" }
                Say ("{0}: running {1} {2} (copied from {3} during the deploy, SHA256 {4})" -f $name, $file, $s.args, $s.from, $s.sha256)
                if ($DryRun) { break }
                $sp = @{ FilePath = $file; Wait = $true; PassThru = $true }
                if ([string]$s.args) { $sp.ArgumentList = [string]$s.args }
                $p = Start-Process @sp
                if (@(0, 3010, 1641) -notcontains $p.ExitCode) { throw "installer exit code $($p.ExitCode)" }
            }
            'pinget' {
                $pg = [string]$list.pinget
                $a = @('install', '--id', [string]$s.id, '--exact', '--source', 'winget', '--scope', 'user', '--silent', '--accept-package-agreements', '--disable-interactivity')
                Say ("{0}: {1} {2}   (pinget downloads the installer from the address in winget's manifest, checks its hash and installs it for you only)" -f $name, $pg, ($a -join ' '))
                if ($DryRun) { break }
                & $pg @a
                if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) { throw "pinget exit code $LASTEXITCODE" }
            }
            'command' {
                Say ("{0}: running  {1}" -f $name, [string]$s.id)
                if ($DryRun) { break }
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ([string]$s.id)
                if ($LASTEXITCODE -ne 0) { throw "exit code $LASTEXITCODE" }
            }
            default { throw "unknown install method '$($s.manager)'" }
        }
        if (-not $DryRun) {
            New-Item -Path $MarkKey -Force | Out-Null
            Set-ItemProperty -Path $MarkKey -Name ([string]$s.key) -Value ('done ' + (Get-Date -Format s)) -Type String
        }
        Say ("{0}: done" -f $name) 'Green'
    } catch {
        $failed++
        Say ("{0}: FAILED - {1}. It is tried again at your next sign-in." -f $name, $_.Exception.Message) 'Red'
    }
}
Say ("Finished: {0} done, {1} failed. Log: {2}" -f ($todo.Count - $failed), $failed, $log) $(if ($failed) { 'Yellow' } else { 'Cyan' })
if (-not $DryRun) { Write-Host 'This window closes in 60 seconds.'; Start-Sleep -Seconds 60 }
