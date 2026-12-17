<#
Makes a CloudDirStat release: checks main, runs the tests, and pushes the next vX.Y.Z tag.
The tag starts the Release workflow, which builds everything and attaches it to a draft
release with generated notes. With -Wait the script then watches that build and offers
to publish the draft; publishing starts the Winget workflow.

Usage: scripts/release.ps1 patch|minor|major|vX.Y.Z [-Wait] [-DryRun|-Dry-Run] [-Yes|-y]
  patch      fixes                       1.2.4 -> 1.2.5
  minor      new features                1.2.4 -> 1.3.0
  major      big or breaking changes     1.2.4 -> 2.0.0
  -Wait      watch the build, then ask to publish the draft
  -DryRun    run every check and the tests, show what would happen, change nothing
  -Yes       don't ask; with -Wait it also publishes once the build succeeds
#>
param(
    [Parameter(Position = 0, Mandatory)][string]$Bump,
    [switch]$Wait,
    [Alias('Dry-Run')][switch]$DryRun,
    [Alias('y')][switch]$Yes
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function Stop-Release([string]$Message) { Write-Host "error: $Message" -ForegroundColor Red; exit 1 }
function Confirm-Step([string]$Question) {
    if ($Yes) { return $true }
    (Read-Host "$Question [y/N]") -match '^[yY]'
}

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { Stop-Release 'needs the GitHub CLI (gh)' }
if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) { $env:PATH = "$HOME\.cargo\bin;$env:PATH" }
Set-Location (git rev-parse --show-toplevel)
$repo = gh repo view --json nameWithOwner --jq .nameWithOwner

# Release exactly what is on GitHub's main, nothing local.
if ((git branch --show-current) -ne 'main') { Stop-Release 'switch to main first' }
if (git status --porcelain) { Stop-Release 'commit or stash your changes first' }
git fetch --quiet --tags origin main
$sha = git rev-parse HEAD
if ($sha -ne (git rev-parse origin/main)) { Stop-Release "main isn't the same as origin/main; pull or push first" }
$short = $sha.Substring(0, 7)

$last = git tag -l 'v*' | Where-Object { $_ -match '^v\d+\.\d+\.\d+$' } |
    Sort-Object { [version]$_.Substring(1) } | Select-Object -Last 1
$current = if ($last) { [version]$last.Substring(1) } else { [version]'0.0.0' }
$tag = switch ($Bump) {
    'patch' { "v$($current.Major).$($current.Minor).$($current.Build + 1)" }
    'minor' { "v$($current.Major).$($current.Minor + 1).0" }
    'major' { "v$($current.Major + 1).0.0" }
    default { $Bump }
}
if ($tag -notmatch '^v\d+\.\d+\.\d+$') { Stop-Release "$tag isn't vX.Y.Z" }
if ($last -and [version]$tag.Substring(1) -le $current) { Stop-Release "$tag isn't newer than $last" }
if (git tag -l $tag) { Stop-Release "tag $tag already exists" }
$range = if ($last) { "$last..HEAD" } else { 'HEAD' }
$count = [int](git rev-list --count --first-parent $range)
if ($count -eq 0) { Stop-Release "nothing new since $last" }

$ci = gh run list --workflow ci.yml --commit $sha --json status,conclusion --jq '.[0] | select(.) | "\(.status) \(.conclusion)"'
# break: a PowerShell switch otherwise runs every matching case, not just the first.
switch -Wildcard ("$ci") {
    'completed success' { break }
    'completed *' { Stop-Release "CI failed on $short; fix main first" }
    '' { Write-Host "warning: no CI run found for $short" -ForegroundColor Yellow; break }
    default { Write-Host "warning: CI is still running on $short" -ForegroundColor Yellow }
}

Write-Host 'Running the tests...'
cargo fmt --all --check
cargo test --workspace --all-features --locked --quiet

Write-Host "`nRelease $tag (last: $(if ($last) { $last } else { 'none' })), main at $short, $count changes:"
git log --oneline --no-decorate --first-parent $range | Select-Object -First 30
Write-Host ''

if ($DryRun) {
    Write-Host "Dry run: would tag $short as $tag and push it, starting the Release workflow."
    if ($Wait) { Write-Host "Then would watch the build and offer to publish the $tag draft." }
    exit 0
}
if (-not (Confirm-Step "Tag $short as $tag and push it?")) { Stop-Release 'stopped; nothing was changed' }
git tag -a $tag -m $tag $sha
git push --quiet origin $tag
Write-Host "Pushed $tag. The Release workflow is building it: https://github.com/$repo/actions/workflows/release.yml"

if (-not $Wait) {
    Write-Host "When it's done, publish the draft on https://github.com/$repo/releases"
    Write-Host "or with: gh release edit $tag --draft=false --latest   (this also submits it to winget)"
    exit 0
}

$run = $null
foreach ($attempt in 1..30) {
    $run = gh run list --workflow release.yml --branch $tag --event push --json databaseId --jq '.[0].databaseId // empty'
    if ($run) { break }
    Start-Sleep -Seconds 5
}
if (-not $run) { Stop-Release "no Release run for $tag yet; check the Actions tab" }
try { gh run watch $run --exit-status --interval 30 | Out-Null }
catch { Stop-Release "the Release build failed; see: gh run view $run --log-failed" }

$assets = @(gh release view $tag --json assets --jq '.assets[].name')
Write-Host "The $tag draft has these files:"
$assets | ForEach-Object { Write-Host "  $_" }
foreach ($arch in 'x64', 'arm64') {
    if ("CloudDirStat-$tag-windows-$arch-setup.exe" -notin $assets) {
        Stop-Release "the $arch Windows installer is missing, so winget would fail; left as a draft"
    }
}

if (-not (Confirm-Step "Publish $tag now? This also submits it to winget.")) {
    Write-Host "Left as a draft. Edit the notes and publish it on https://github.com/$repo/releases"
    exit 0
}
gh release edit $tag --draft=false --latest | Out-Null
Write-Host "Published: https://github.com/$repo/releases/tag/$tag"
Write-Host "Winget: https://github.com/$repo/actions/workflows/winget.yml"
