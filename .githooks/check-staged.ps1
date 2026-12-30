<#
  check-staged.ps1 - the pre-commit gate (2026-10-20).
  Added after patch scripts turned a backslash-n into a real line break and a backslash-b into a control character in other
  repos. For every staged file:
    .ps1                     must parse (PowerShell parser), and stay ASCII only (Windows PowerShell 5.1 reads BOM-less files as ANSI)
    .ps1 .json .xaml .xml .md .txt .py .gs   no control characters (bytes below 32 except tab, line feed, carriage return)
  Exit code 1 blocks the commit. Keep this file ASCII only.
#>
$ErrorActionPreference = 'Stop'
$files = @(& git diff --cached --name-only --diff-filter=ACM)
$fail = 0
foreach ($f in $files) {
    if (-not (Test-Path -LiteralPath $f)) { continue }
    $ext = [IO.Path]::GetExtension($f).ToLower()
    $bytes = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $f).Path)
    if ($ext -eq '.ps1') {
        $errs = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path -LiteralPath $f).Path, [ref]$null, [ref]$errs)
        if ($errs) { $fail++; Write-Host "pre-commit: syntax error in ${f}: $($errs[0])" }
        $hi = @($bytes | Where-Object { $_ -gt 127 })
        if ($hi.Count -gt 0) { $fail++; Write-Host "pre-commit: $f has $($hi.Count) non-ASCII byte(s); .ps1 files must stay ASCII" }
    }
    if (@('.ps1', '.json', '.xaml', '.xml', '.md', '.txt', '.py', '.gs') -contains $ext) {
        $bad = @($bytes | Where-Object { $_ -lt 32 -and $_ -ne 9 -and $_ -ne 10 -and $_ -ne 13 })
        if ($bad.Count -gt 0) { $fail++; Write-Host "pre-commit: control character in $f (a backslash escape turned into a real character?)" }
    }
}
if ($fail) { exit 1 } else { exit 0 }
