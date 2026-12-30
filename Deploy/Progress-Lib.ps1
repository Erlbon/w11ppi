# Progress-Lib.ps1 - what the engine's progress window shows, worked out from the deploy log and state.json. Only functions here, no
# window and no side effects, so tests/check.ps1 can run them on made-up logs. Dot-sourced by Show-Progress.ps1. ASCII only.

function Read-SharedText {
    # The text of a file that another program may be writing or replacing at this moment, without getting in its way
    param([string]$Path)
    $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete')
    try { return (New-Object IO.StreamReader($fs, [Text.Encoding]::Default)).ReadToEnd() } finally { $fs.Dispose() }
}

function Get-ProgressStageLabels {
    # the label of every engine stage, in the order the engine runs them (check.ps1 makes sure no stage is missing)
    return [ordered]@{
        accounts = 'Accounts'; settings = 'Settings'; drivers_before = 'Drivers 1'; hardening = 'Tweaks'; desktop = 'Desktop'   # Tweaks: the wizard's name for the hardening items
        software = 'Software'; user_data = 'Files'; hardening_late = 'Tweaks 2'; drivers_after = 'Drivers 2'; finalize = 'Finalize'
    }
}

function ConvertFrom-ProgressLog {
    # "2026-10-24T13:53:07 [INFO] DO: install choco:putty" -> Time, Level, Message; lines that do not look like that are dropped
    param([string[]]$Lines)
    foreach ($l in @($Lines)) {
        if ($l -match '^(?<t>\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d) \[(?<lvl>[A-Z]+)\] (?<m>.*)$') {
            [pscustomobject]@{ Time = $Matches['t']; Level = $Matches['lvl']; Message = $Matches['m'] }
        }
    }
}

function Limit-ProgressText {
    param([string]$Text, [int]$Max)
    if ($Text.Length -le $Max) { return $Text }
    return ($Text.Substring(0, $Max - 3) + '...')
}

function Get-ProgressView {
    # LogLines: the deploy log (any length; only the newest engine run counts). State: the parsed state.json (done, failures) or $null.
    # TailCount: how many of the newest log lines come back in Log (the window shows as many as fit).
    param([string[]]$LogLines, $State, [int]$TailCount = 5)
    $labels = Get-ProgressStageLabels
    $keys = @($labels.Keys)
    $all = @(ConvertFrom-ProgressLog $LogLines)
    $startAt = -1
    for ($i = 0; $i -lt $all.Count; $i++) { if ($all[$i].Message -like 'start (DryRun=*') { $startAt = $i } }
    $run = $(if ($startAt -ge 0) { @($all[$startAt..($all.Count - 1)]) } else { $all })
    $done = @($(if ($State) { @($State.done) } else { @() }) | Where-Object { $_ })
    $notDone = @($(if ($State) { @($State.stopped) + @($State.waiting) } else { @() }) | Where-Object { $_ })   # ended, but not finished

    # the stage in progress: the last "stage X" line of this run whose stage is not recorded as done
    $current = ''
    $markerAt = -1
    for ($i = 0; $i -lt $run.Count; $i++) {
        if ($run[$i].Message -match '^stage (?<s>\S+)$' -and $keys -contains $Matches['s'] -and $done -notcontains $Matches['s']) { $current = $Matches['s']; $markerAt = $i }
    }
    if (-not $current) { $current = [string](@($keys | Where-Object { $done -notcontains $_ })[0]) }
    $inStage = $(if ($markerAt -ge 0 -and $markerAt + 1 -lt $run.Count) { @($run[($markerAt + 1)..($run.Count - 1)]) } else { @() })

    $finished = [bool](@($run | Where-Object { $_.Message -eq 'finished without problems' -or $_.Message -match '^\d+ problem\(s\):$' }).Count)
    $last = $(if ($run.Count) { $run[$run.Count - 1].Message } else { '' })
    $restarting = ($last -like 'DO: register the resume task*' -or $last -eq 'DO: final reboot')

    $stages = foreach ($k in $keys) {
        [pscustomobject]@{ Key = $k; Label = [string]$labels[$k]; State = $(if ($done -contains $k -or ($finished -and $k -ne $current -and $notDone -notcontains $k)) { 'done' } elseif ($k -eq $current -and -not $finished) { 'current' } else { 'waiting' }) }
    }
    $stages = @($stages)
    $doneCount = @($stages | Where-Object { $_.State -eq 'done' }).Count
    $no = $(if ($current) { [Array]::IndexOf($keys, $current) + 1 } else { $keys.Count })

    # what is going on inside the stage, and how far the stage has got (0 to 1)
    $step = 'Starting...'
    $fraction = 0.0
    $steps = @($inStage | Where-Object { $_.Message -like 'DO: *' -or $_.Message -like 'DRYRUN would*' })
    if ($current -eq 'software') {
        $total = 0
        foreach ($e in $inStage) { if ($e.Message -match '^software: (?<n>\d+) program\(s\) to install$') { $total = [int]$Matches['n'] } }
        $installs = @($inStage | Where-Object { $_.Message -match '^DO: install (?<id>\S+)$' -or $_.Message -match '^DRYRUN would install \[[^\]]*\] (?<id>\S+)' })
        if ($installs.Count -gt 0) {
            $lastInstall = $installs[$installs.Count - 1].Message
            if ($lastInstall -match '^DO: install (?<id>\S+)$') { } elseif ($lastInstall -match '^DRYRUN would install \[[^\]]*\] (?<id>\S+)') { }
            $id = $Matches['id'] -replace '^[a-z]+:', ''
            $step = $(if ($total -gt 0) { 'Installing {0} ({1} of {2} programs)' -f $id, [Math]::Min($installs.Count, $total), $total } else { "Installing $id" })
            if ($total -gt 0) { $fraction = [Math]::Min(1.0, [Math]::Max(0, $installs.Count - 1) / $total) }
        } elseif ($total -gt 0) { $step = "Getting ready to install $total programs" }
        elseif ($steps.Count) { $step = ($steps[$steps.Count - 1].Message -replace '^(DO|DRYRUN would): ?', '') }
    } elseif ($steps.Count) {
        $step = ($steps[$steps.Count - 1].Message -replace '^(DO: |DRYRUN would: ?)', '')
        $step = $step.Substring(0, 1).ToUpper() + $step.Substring(1)
    }
    $heading = "Stage $no of $($keys.Count): $($labels[$current])"
    if ($finished) {
        $heading = 'All stages have run.'
        $step = $(if (@($run | Where-Object { $_.Message -like 'NOT removing the deploy account*' }).Count) { 'This PC has no administrator of its own yet: read the text file that opened (NO ADMINISTRATOR YET.txt).' }
            elseif (@($run | Where-Object { $_.Message -like 'RESTART NEEDED*' }).Count) { 'Finished. A restart is needed: do it when it suits you.' } else { 'Finished. The computer restarts by itself in a moment.' })
    }
    if ($restarting) { $step = 'Restarting the computer. This window comes back after the restart if the deploy is not finished.' }
    $percent = $(if ($finished) { 100 } else { [Math]::Round(100.0 * ($doneCount + $fraction) / $keys.Count) })

    # problems: every ERROR line of this run (not the summary the engine prints at the very end), and what state.json remembers from before a restart
    $problems = New-Object System.Collections.ArrayList
    foreach ($f in @($(if ($State) { @($State.failures) } else { @() }))) { if ($f -and -not $problems.Contains([string]$f)) { [void]$problems.Add([string]$f) } }
    foreach ($e in $run) {
        if ($e.Level -eq 'ERROR' -and $e.Message -notmatch '^\s+at ' -and $e.Message -notmatch '^ - ' -and $e.Message -notmatch '^\d+ problem\(s\):$' -and -not $problems.Contains($e.Message)) { [void]$problems.Add($e.Message) }
    }
    $problemText = $(if ($problems.Count -eq 0) { '' } else { '{0} so far. Last: {1}' -f $(if ($problems.Count -eq 1) { '1 problem' } else { "$($problems.Count) problems" }), (Limit-ProgressText $problems[$problems.Count - 1] 150) })

    $tail = @($run | Select-Object -Last $TailCount | ForEach-Object { '{0}  {1}' -f $_.Time.Substring(11, 8), (Limit-ProgressText $_.Message 100) })
    return [pscustomobject]@{
        Stages = $stages; StageNo = $no; StageCount = $keys.Count; Current = $current; Heading = $heading; Step = $step
        Percent = [int]$percent; Log = $tail; Problems = $problemText; ProblemCount = $problems.Count; Finished = $finished; Restarting = $restarting
    }
}

function Get-ProgressWindowArguments {
    # the command line that opens the progress window in a process of its own (hidden console, STA for WPF)
    param([string]$ScriptPath, [string]$WorkDir)
    return @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $ScriptPath), '-WorkDir', ('"{0}"' -f $WorkDir))
}
