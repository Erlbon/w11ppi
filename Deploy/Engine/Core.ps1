# Engine\Core.ps1 - shared helpers: log, one logged step, stage state, session PATH, running a program with a time limit.
# Dot-sourced by Start-Deploy.ps1: only function definitions here, no code that runs. The functions use the script's own
# variables ($Config, $DryRun, $WorkDir, $Failures, ...) and $DeployRoot (the Deploy folder), never $PSScriptRoot, which in a
# dot-sourced file is this folder. Keep this file ASCII only.

function Write-Log {
    # The progress window reads the log while it is written. A line that cannot be written is tried again and then waits for the next
    # one: a busy log file must never end a stage or the deploy.
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 's'), $Level, $Message
    Write-Host $line
    $script:LogWaiting = [string]$script:LogWaiting + $line + "`r`n"
    $bytes = [Text.Encoding]::Default.GetBytes($script:LogWaiting)
    for ($try = 1; $try -le 5; $try++) {
        try {
            $fs = [IO.File]::Open($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogPath), 'Append', 'Write', 'ReadWrite')
            try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
            $script:LogWaiting = ''
            return
        } catch { Start-Sleep -Milliseconds 40 }
    }
}

function Start-ProgressWindow {
    # Opens the progress window (Show-Progress.ps1, step 2 of 2) in a process of its own. It only reads the log and state.json, so a
    # window that fails to open, or is closed, never touches the deploy. Not in a dry run (the checks must not open windows), and
    # not when W11PPI_NO_PROGRESS is set.
    if ($DryRun -or $env:W11PPI_NO_PROGRESS) { return }
    try {
        $script = Join-Path $DeployRoot 'Show-Progress.ps1'
        if (-not (Test-Path $script)) { Write-Log 'progress window not started: Show-Progress.ps1 is not in the Deploy folder' 'WARN'; return }
        [void](Start-Process -FilePath 'powershell.exe' -ArgumentList (Get-ProgressWindowArguments $script $WorkDir))
    } catch { Write-Log "progress window not started: $($_.Exception.Message)" 'WARN' }
}

function Invoke-Change {
    # One change = one logged, failure-tolerant step. Nothing runs under -DryRun.
    param([string]$Description, [scriptblock]$Action)
    if ($DryRun) { Write-Log "DRYRUN would: $Description"; return }
    Write-Log "DO: $Description"
    try { & $Action | Out-Null }
    catch {
        Write-Log "FAILED: $Description - $($_.Exception.Message)" 'ERROR'
        [void]$script:Failures.Add($Description)
    }
}

function Get-State {
    # state.json, read once; from then on this copy counts. done: finished stages. stopped: stages ended by an error, one entry per time.
    # waiting: a stage that is tried again at every start. programs: installed by a software stage that is not finished yet.
    # failures: every problem so far, because after a restart the new process starts with an empty list and the final failures.txt
    # must still show what went wrong before.
    if (-not $script:State) {
        $script:State = [pscustomobject]@{}
        if (Test-Path -LiteralPath $StatePath) {
            $script:State = Read-SharedText $StatePath | ConvertFrom-Json
            if (-not $script:State) { throw "$StatePath is empty or damaged. Delete it to run every stage again" }
        }
        foreach ($n in 'done', 'stopped', 'waiting', 'programs', 'failures') {
            Add-Member -InputObject $script:State -NotePropertyName $n -NotePropertyValue @(Get-Opt $script:State $n @() | Where-Object { $_ }) -Force
        }
    }
    return $script:State
}

function Save-State {
    # Through a second file that then takes the place of state.json: a power cut or a reader never leaves half a file. Never throws.
    if ($DryRun) { return }
    $state = Get-State
    $state.failures = @($script:Failures | Select-Object -Unique)
    $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StatePath)
    $bytes = [Text.Encoding]::ASCII.GetBytes((ConvertTo-Json -InputObject $state -Depth 4))
    for ($try = 1; $try -le 20; $try++) {
        try {
            $fs = [IO.File]::Create($path + '.new')
            try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush($true) } finally { $fs.Dispose() }
            if ([IO.File]::Exists($path)) { [IO.File]::Replace($path + '.new', $path, [NullString]::Value) } else { [IO.File]::Move($path + '.new', $path) }
            return
        } catch { $why = $_.Exception.Message; Start-Sleep -Milliseconds 100 }
    }
    Write-Log "could not save ${path}: $why (after a restart the deploy may run a finished stage again)" 'ERROR'
}

function Set-StageEnd {
    # How a stage ended: 'done', 'stopped' or 'waiting' (see Get-State)
    param([string]$Stage, [string]$How)
    $state = Get-State
    if ($How -eq 'done') {
        $state.stopped = @($state.stopped | Where-Object { $_ -ne $Stage })
        if ($Stage -eq 'software') { $state.programs = @() }
    }
    $state.waiting = @($state.waiting | Where-Object { $_ -ne $Stage })
    $state.$How = @($state.$How) + $Stage
    Save-State
}

function Update-SessionPath {
    # Re-read PATH from the registry so tools installed a moment ago are found by later steps.
    $m = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $u = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = (@($m, $u) | Where-Object { $_ }) -join ';'
}

function Show-NewLogText {
    # Prints what a running program has written to its log file since the last call ($Offset = bytes already shown).
    param([string]$Path, [ref]$Offset)
    try {
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')   # the program still has it open for writing
        try {
            [void]$fs.Seek($Offset.Value, 'Begin')
            $text = (New-Object IO.StreamReader($fs)).ReadToEnd()
            $Offset.Value = $fs.Position
            if ($text) { Write-Host -NoNewline $text }
        } finally { $fs.Dispose() }
    } catch { }
}

function Invoke-WithTimeout {
    # Runs a program and waits at most $Minutes; on timeout the whole process tree is killed and it throws.
    # $ArgumentList = separate arguments (each one quoted when it has a space); $ArgumentString = a ready-made string added as it is
    # (the switches of a local installer, "/S /D=C:\x", which cannot be split safely).
    # $LogPath: everything the program prints goes into that file (stderr appended under a marker) and is shown on the console
    # as it comes, so a failed install can be read afterwards instead of only watched.
    param([string]$File, [string[]]$ArgumentList = @(), [int]$Minutes = 5, [string]$ArgumentString = '', [string]$LogPath = '', [string]$WorkingDirectory = '')
    $quoted = @($ArgumentList | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } })
    $argLine = ((@($quoted) + @($ArgumentString)) | Where-Object { $_ }) -join ' '
    $sp = @{ FilePath = $File; NoNewWindow = $true; PassThru = $true }
    if ($argLine) { $sp.ArgumentList = $argLine }   # an empty -ArgumentList is an error
    if ($WorkingDirectory) { $sp.WorkingDirectory = $WorkingDirectory }
    $errPath = ''
    if ($LogPath) {
        New-Item -ItemType Directory -Force -Path (Split-Path $LogPath) | Out-Null
        $errPath = $LogPath + '.err'
        $sp.RedirectStandardOutput = $LogPath
        $sp.RedirectStandardError = $errPath
    }
    $proc = Start-Process @sp
    $null = $proc.Handle   # keeps the exit code readable (a Windows PowerShell 5.1 quirk)
    $timedOut = $false
    if ($LogPath) {
        $offOut = 0; $offErr = 0
        $deadline = (Get-Date).AddMinutes($Minutes)
        while (-not $proc.WaitForExit(500)) {
            Show-NewLogText $LogPath ([ref]$offOut); Show-NewLogText $errPath ([ref]$offErr)
            if ((Get-Date) -gt $deadline) { $timedOut = $true; break }
        }
    } else { $timedOut = -not $proc.WaitForExit($Minutes * 60000) }
    if ($timedOut) { & taskkill.exe /PID $proc.Id /T /F | Out-Null; Start-Sleep -Milliseconds 500 } else { $proc.WaitForExit() }
    if ($LogPath) {
        Show-NewLogText $LogPath ([ref]$offOut); Show-NewLogText $errPath ([ref]$offErr)
        try {
            if ((Test-Path $errPath) -and (Get-Item $errPath).Length -gt 0) { Add-Content -Path $LogPath -Value ("`r`n--- stderr ---`r`n" + (Get-Content $errPath -Raw)) }
            Remove-Item $errPath -Force -ErrorAction SilentlyContinue
        } catch { }
    }
    if ($timedOut) { throw ("$File did not finish within $Minutes minutes and was stopped" + $(if ($LogPath) { " (output so far: $LogPath)" } else { '' })) }
    return $proc.ExitCode
}
