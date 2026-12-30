<#
  Save-Releases.ps1 - saves the installers that come from a GitHub release (not from winget) into Deploy\Installers:
      dossier   dossier-setup.exe   from the newest release of github.com/Erlbon/dossier (installed at the first user's first
                                    sign-in)
      roda      RodaSetup_x64.exe   from the newest pre-release of github.com/Erlbon/roda whose tag starts with "roda-" (the
                                    all-users installer); until there is one, Roda stays greyed out
  Each file is checked against the SHA-256 GitHub publishes for the asset, and Deploy\Installers\releases.json records repo, tag,
  asset, file, SHA-256 and size. The engine checks that SHA-256 again before it runs the file (Test-ReleaseFile in Common.ps1).
  Run it on a PC with internet before you build the stick. Running it again replaces a file only when the release is newer.
      .\Save-Releases.ps1                 both
      .\Save-Releases.ps1 -Only dossier   one of them
      .\Save-Releases.ps1 -Plan           say what would be downloaded, change nothing
  Keep this file ASCII only.
#>
[CmdletBinding()]
param(
    [string]$DeployRoot = '',   # default the Deploy folder next to Tools
    [string[]]$Only = @(),
    [switch]$Force,
    [switch]$Plan
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
if (-not $DeployRoot) { $DeployRoot = Join-Path (Split-Path $PSScriptRoot -Parent) 'Deploy' }
$instDir = Join-Path $DeployRoot 'Installers'
$manPath = Join-Path $instDir 'releases.json'

# what is fetched, and from where. TagLike picks the release; Pre: also pre-releases (Roda publishes only those)
$Wanted = @(
    [pscustomobject]@{ Key = 'dossier'; Repo = 'Erlbon/dossier'; TagLike = '*';      Pre = $false; Asset = 'dossier-setup.exe' },
    [pscustomobject]@{ Key = 'roda';    Repo = 'Erlbon/roda';    TagLike = 'roda-*'; Pre = $true;  Asset = 'RodaSetup_x64.exe' }
)
if ($Only.Count) { $Wanted = @($Wanted | Where-Object { $Only -contains $_.Key }) }
if (-not $Wanted.Count) { throw "nothing to do: -Only takes dossier, roda" }

$entries = New-Object System.Collections.ArrayList
if (Test-Path -LiteralPath $manPath) {
    try { foreach ($e in @((Get-Content -LiteralPath $manPath -Raw -Encoding UTF8 | ConvertFrom-Json).releases)) { [void]$entries.Add($e) } } catch { Write-Host "releases.json is unreadable: it is written anew" -ForegroundColor Yellow }
}
$hdr = @{ 'User-Agent' = 'w11ppi-save-releases'; 'Accept' = 'application/vnd.github+json' }
$problems = 0
foreach ($w in $Wanted) {
    Write-Host ("{0}: looking for {1} in github.com/{2} (tags {3}{4})" -f $w.Key, $w.Asset, $w.Repo, $w.TagLike, $(if ($w.Pre) { ', pre-releases too' } else { '' }))
    # Windows PowerShell 5 passes a JSON array on as ONE object: ForEach-Object unrolls it
    $rels = @(Invoke-RestMethod -Uri "https://api.github.com/repos/$($w.Repo)/releases?per_page=30" -Headers $hdr | ForEach-Object { $_ })
    $rel = @($rels | Where-Object { -not $_.draft -and ($w.Pre -or -not $_.prerelease) -and $_.tag_name -like $w.TagLike -and @($_.assets | Where-Object { $_.name -eq $w.Asset }).Count } |
        Sort-Object { [datetime]$_.published_at } -Descending)[0]
    if (-not $rel) { Write-Host ("  none yet: no release with {0}. Left as it is (the wizard keeps it greyed out)." -f $w.Asset) -ForegroundColor Yellow; continue }
    $asset = @($rel.assets | Where-Object { $_.name -eq $w.Asset })[0]
    $file = 'Installers\' + $w.Asset
    $full = Join-Path $DeployRoot $file
    $old = @($entries | Where-Object { $_.key -eq $w.Key })[0]
    if (-not $Force -and $old -and $old.tag -eq $rel.tag_name -and (Test-Path -LiteralPath $full) -and (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash -eq ([string]$old.sha256).ToUpper()) {
        Write-Host ("  {0} is already saved ({1}). Use -Force to download again." -f $w.Asset, $rel.tag_name); continue
    }
    $want = $(if ($asset.digest -match '^sha256:([0-9a-fA-F]{64})$') { $Matches[1].ToUpper() } else { '' })
    Write-Host ("  {0} {1}: {2:n1} MB from {3}`r`n  to {4}" -f $rel.tag_name, $w.Asset, ($asset.size / 1MB), $asset.browser_download_url, $full)
    if ($Plan) { continue }
    if (-not $want) { Write-Host "  NOT saved: GitHub publishes no SHA-256 for this asset, so it cannot be checked" -ForegroundColor Red; $problems++; continue }
    New-Item -ItemType Directory -Force -Path $instDir | Out-Null
    $part = $full + '.part'
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $asset.browser_download_url -OutFile $part -Headers @{ 'User-Agent' = 'w11ppi-save-releases' }
        $got = (Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash
        if ($got -ne $want) { throw "SHA256 is $got, GitHub says $want" }
        Move-Item -LiteralPath $part -Destination $full -Force
    } catch {
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        Write-Host "  NOT saved: $($_.Exception.Message)" -ForegroundColor Red; $problems++; continue
    }
    if ($old) { [void]$entries.Remove($old) }
    [void]$entries.Add([pscustomobject]@{ key = $w.Key; repo = $w.Repo; tag = [string]$rel.tag_name; asset = $w.Asset; file = $file; sha256 = $want; size = [int64]$asset.size; saved = (Get-Date -Format 'yyyy-MM-dd') })
    Write-Host "  saved, SHA256 matches GitHub's: $want"
}
if (-not $Plan) {
    New-Item -ItemType Directory -Force -Path $instDir | Out-Null
    $json = [pscustomobject]@{ releases = @($entries) } | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText($manPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "Written: $manPath"
} else { Write-Host 'Plan only: nothing was downloaded or changed.' }
if ($problems) { exit 1 }
