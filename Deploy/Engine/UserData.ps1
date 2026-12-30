# Engine\UserData.ps1 - the stage user_data (user data transfer, slice 1): after the software stage, the old PC's files
# that Read this PC copied to the stick go into a waiting folder on C: for each new user (only that user and administrators can open
# it), so the stick can be pulled; the one-time step at each user's first sign-in (Move-In.ps1, task W11PPI-MoveIn) moves them into
# place and opens the checklist page. The old PC's own folders (data\@pc\) go straight to their places. The checklist pages are also
# written to work\checklists (the deploy's report) and to the hand-off folder on the stick (checklists\).
# Reads config.user_data, which the wizard writes (Add-AppTransferConfig, Wizard\Software.ps1):
#   { list, folder, file, handoff, from_pc, map: [ { from, to } ] }
# Dot-sourced by Start-Deploy.ps1 after DataTransfer-Lib.ps1. Only function definitions here. Keep this file ASCII only.

function Find-UserDataList {
    # The .data.json again: at the path the wizard saw, else by its folder and file name on the drives (a restart can give the stick
    # another letter). $null when the stick is gone.
    param($Info)
    $p = [string](Get-Opt $Info 'list' '')
    if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return $p }
    foreach ($r in @(Get-AppTransferRoots)) {
        if (-not (Test-AppTransferDrive $r)) { continue }
        $c = Join-Path $r ('w11ppi\app-transfer\{0}\{1}' -f [string]$Info.folder, [string]$Info.file)
        if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
    }
    return $null
}

function Get-UserDataPreviewMoved {
    # the checklist's "moved" lines before the move (the report's copy): each item of move-in.json with its target named in words
    param($Plan)
    return @(@($Plan.items) | ForEach-Object {
        [pscustomobject]@{ label = [string]$_.label; to = ([string]$_.target -replace '^\{SavedGames\}', 'Saved Games' -replace '^\{Profile\}', 'the user''s folder' -replace '^\{(AppData|LocalAppData)\}', 'the profile''s $1' -replace '^\{([^}]+)\}', '$1'); bytes = [int64]$_.bytes; files = [int]$_.files; renamed = 0; failed = 0 }
    })
}

function Install-UserData {
    $ud = Get-Opt $Config 'user_data' $null
    if (-not $ud) { Write-Log 'user data: no files from an old PC'; return }
    $pc = [string](Get-Opt $ud 'from_pc' 'the old PC')
    $map = @(Get-Opt $ud 'map' @() | Where-Object { $_ -and [string]$_.to -and [string]$_.from })
    foreach ($x in @(Get-Opt $ud 'left' @() | Where-Object { $_ })) { Write-Log "user data: ${x}'s files from $pc are NOT moved (no account receives them): they stay on the stick" 'WARN' }
    $listPath = Find-UserDataList $ud
    if ($DryRun) {
        foreach ($m in $map) { Write-Log ("DRYRUN would copy {0}'s files from {1} to the waiting folder {2} (only {3} and administrators can open it), and move them in at {3}'s first sign-in (task W11PPI-MoveIn, Move-In.ps1), with the checklist page" -f $m.from, $pc, (Get-DtWaitingRoot), $m.to) }
        Write-Log ("DRYRUN would put the ticked folders of {0} itself (data\@pc) in their places, and write the checklist pages to {1}" -f $pc, (Join-Path $WorkDir 'checklists'))
        if (-not $listPath) { Write-Log "DRYRUN the file list $($ud.folder)\$($ud.file) is not on a plugged-in stick now" 'WARN' }
        return
    }
    if (-not $listPath) {
        $msg = "user data: the stick with the files from $pc ($($ud.folder)\$($ud.file)) is not plugged in: no files were moved. Plug it in and run: powershell.exe -File C:\Deploy\Start-Deploy.ps1 -ConfigPath C:\Deploy\work\config.chosen.json -Redo user_data"
        Write-Log $msg 'ERROR'; [void]$script:Failures.Add("user data: the stick with the files from $pc is not plugged in"); return
    }
    $folder = Split-Path $listPath
    $dl = Get-AppTransferDataList $folder
    if (-not $dl -or $dl.Problem) { Write-Log ('user data: ' + $(if ($dl) { $dl.Problem } else { 'no file list' })) 'ERROR'; [void]$script:Failures.Add('user data: the file list cannot be used'); return }
    $list = $dl.Data
    $handoff = $null
    try { $hp = Join-Path $folder ([string](Get-Opt $list 'programs' '')); if ((Get-Opt $list 'programs' '') -and (Test-Path -LiteralPath $hp)) { $handoff = [IO.File]::ReadAllText($hp, [Text.Encoding]::UTF8) | ConvertFrom-Json } } catch { }
    $reportDir = Join-Path $WorkDir 'checklists'
    $stickDir = Join-Path $folder 'checklists'
    $log = Join-Path $WorkDir 'user-data-robocopy.log'
    $waiting = 0
    # the PC's own folders first: what goes wrong with them is on every user's checklist too
    $pcPart = [pscustomobject]@{ Problems = @() }
    Invoke-Change "put the folders of $pc itself in their places (data\@pc)" {
        $stage = Join-Path $WorkDir 'user-data-pc'
        $got = Copy-DtPcItems $list $folder $stage
        $pcPart.Problems = $got.Problems
        foreach ($l in $got.Lines) { Write-Log ('user data: ' + $l) $(if ($l -like 'not moved: *') { 'WARN' } else { 'INFO' }) }
        foreach ($p in $got.Problems) { Write-Log ('user data: ' + $p) 'ERROR'; [void]$script:Failures.Add('user data: ' + $p) }
        if (-not $got.Problems.Count) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }   # else it may hold files that are nowhere else on this PC
    }
    foreach ($m in $map) {
        Invoke-Change ("copy {0}'s files from {1} to the waiting folder of {2}" -f $m.from, $pc, $m.to) {
            $sid = Get-DtUserSid ([string]$m.to)
            if (-not $sid) { throw "there is no account $($m.to) on this PC" }
            $w = Copy-DtToWaiting $list $folder ([string]$m.from) ([string]$m.to) $sid '' $handoff $log -PcProblems $pcPart.Problems
            foreach ($p in $w.Problems) { Write-Log ("user data: {0}: {1}" -f $m.from, $p) 'WARN' }
            if (-not $w.Ok) { [void]$script:Failures.Add(("user data: {0}'s copy is not complete ({1}, see the log)" -f $m.from, (Format-DtCount $w.Problems.Count 'problem'))) }
            # the checklist as it will be, for the report and the stick (the real one is written at the move, with where things went)
            if (-not $w.Plan) { return }
            $html = New-DtChecklistHtml $w.Plan @(Get-UserDataPreviewMoved $w.Plan) ([string]$m.to)
            foreach ($d in $reportDir, $stickDir) {
                try { New-Item -ItemType Directory -Force -Path $d | Out-Null; [IO.File]::WriteAllText((Join-Path $d ((Get-ThisPcFolderNameSafe $m.to) + ' - ' + (Get-DtChecklistName $pc))), $html, (New-Object System.Text.UTF8Encoding($false))) }
                catch { Write-Log "user data: the checklist could not be written to ${d}: $($_.Exception.Message)" 'WARN' }
            }
            Write-Log ("user data: {0}'s files wait in {1} for {2}'s first sign-in" -f $m.from, $w.Folder, $m.to)
        }
        $waiting++
    }
    if ($waiting) {
        Invoke-Change 'set up the one-time step at each user''s first sign-in (task W11PPI-MoveIn: moves the files in, opens the checklist)' {
            [void](Register-DtMoveInTask $DeployRoot)
        }
    }
}
