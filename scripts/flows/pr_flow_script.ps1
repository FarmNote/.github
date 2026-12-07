#requires -Version 7.0
<#
.SYNOPSIS
Validate, commit and push a work branch; optionally create a PR and explicitly merge after green CI.
.DESCRIPTION
Without -Files a requested commit includes all nonignored changes, including preexisting staged files.
-Files selects individual literal paths and preserves unrelated staging; include both paths of a rename.
Commit-only mode pushes to origin but does not use GitHub CLI. An unchanged scope does not create a commit.
-PrTitle and -PrBody create or update a PR. -MergeType defaults to none. -BranchMergeFor explicitly names
the merge destination. Task PRs resolve the active weekly release with full local checks bound to head/base; main always requires remote CI.
-ValidationMode local explicitly runs the complete local gate on an existing clean commit;
it records evidence by SHA and does not certify remote CI or bypass GitHub branch protections.
-Help does not invoke Git or tools. ProjectDir is derived from this script, never from the caller's cwd.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._/-]*$')][string]$Branch,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._/-]*$')][string]$BranchOrigin,
    [string]$CommitMessage,
    [ValidateNotNullOrEmpty()][string[]]$Files,
    [string]$PrTitle,
    [string]$PrBody,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._/-]*$')][string]$Base,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._/-]*$')][string]$BranchMergeFor,
    [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')][string]$Repo,
    [ValidateSet('none', 'squash', 'merge', 'rebase')][string]$MergeType = 'none',
    [switch]$Draft,
    [switch]$SkipLocalChecks,
    [ValidateSet('remote', 'local')][string]$ValidationMode = 'remote',
    [switch]$AllowEmptyCommit,
    [switch]$KeepBranch,
    [ValidateRange(1, 7200)][int]$ChecksTimeoutSeconds = 900,
    [ValidateRange(1, 60)][int]$ChecksPollSeconds = 5,
    [switch]$Help
)
if ($Help) { Get-Help $PSCommandPath -Detailed; return }
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Semantic validation precedes branch changes, fetch, authentication and checks.
$commitRequested = -not [string]::IsNullOrWhiteSpace($CommitMessage)
$metadata = -not [string]::IsNullOrWhiteSpace($PrTitle)
$bodyProvided = -not [string]::IsNullOrWhiteSpace($PrBody)
$mergeRequested = $MergeType -ne 'none'
$prRequested = $metadata -or $mergeRequested
if ($ValidationMode -eq 'local' -and ($SkipLocalChecks -or $commitRequested)) {
    throw 'Local validation requires an existing clean commit and cannot use -SkipLocalChecks or -CommitMessage.'
}
$target = if ($BranchMergeFor) { $BranchMergeFor } else { $Base }

$weeklyLocal = $prRequested -and ($target -ne 'main')
if ($weeklyLocal) {
    if ($SkipLocalChecks -or $commitRequested) { throw 'Weekly release PRs require a complete local gate on a clean committed branch; no skips or in-flow commit.' }
    $ValidationMode = 'local'
}
if ($prRequested -and $target -eq 'main') {
    if ($ValidationMode -eq 'local') { throw 'Main requires complete remote CI; local-only integration is forbidden.' }
    if ($Branch -notmatch '^(release/\d{4}-\d{2}-\d{2}|hotfix/[a-z0-9]+(?:-[a-z0-9]+)*)$') { throw 'Main PRs must use release/YYYY-MM-DD or hotfix/description.' }
}
if (($Branch -eq 'develop' -or $Branch.StartsWith('release/')) -and $commitRequested) { throw 'Do not commit directly to integration branches; use a task branch.' }
if ($target -and $target -ne 'main' -and $target -cnotmatch '^release/\d{4}-\d{2}-\d{2}$') { throw 'Task integration targets a weekly release, never develop.' }

if (-not $Branch) { throw '-Branch is required.' }
if ($Branch -eq 'main' -or $Branch -eq $target) { throw 'Direct commits to main or the PR destination are blocked; select a work branch.' }
if ($metadata -xor $bodyProvided) { throw '-PrTitle and -PrBody must be provided together.' }
if (-not $commitRequested -and -not $prRequested) { throw 'Provide -CommitMessage or PR parameters.' }
if ($PSBoundParameters.ContainsKey('Files') -and -not $commitRequested) { throw '-Files requires -CommitMessage.' }
if ($AllowEmptyCommit -and -not $commitRequested) { throw '-AllowEmptyCommit requires -CommitMessage.' }
if ($Draft -and (-not $metadata -or $mergeRequested)) { throw '-Draft requires PR metadata and cannot be combined with merge.' }
if ($BranchMergeFor -and -not $mergeRequested) { throw '-BranchMergeFor requires an explicit -MergeType.' }
if ($BranchMergeFor -and $PSBoundParameters.ContainsKey('Base') -and $Base -ne $BranchMergeFor) { throw '-Base and -BranchMergeFor must match.' }
if ($BranchOrigin -eq $Branch) { throw '-BranchOrigin must differ from -Branch.' }

. (Join-Path $PSScriptRoot '../shared/process_shared_script.ps1')
. (Join-Path $PSScriptRoot '../shared/git_shared_script.ps1')
. (Join-Path $PSScriptRoot '../shared/github_shared_script.ps1')
. (Join-Path $PSScriptRoot '../shared/local_validation_shared_script.ps1')
. (Join-Path $PSScriptRoot '../shared/weekly_release_shared_script.ps1')
$projectDir = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$temporaryDir = $null
Push-Location -LiteralPath $projectDir
try {
    Assert-GitRepositoryRoot
    foreach ($ref in @($Branch, $target, $BranchOrigin) | Where-Object { $_ }) { $null = Invoke-CheckedOutput git @('check-ref-format', '--branch', $ref) }
    $selectedFiles = @()
    if ($PSBoundParameters.ContainsKey('Files')) {
        $selectedFiles = @(Resolve-GitCommitFiles -ProjectDir $projectDir -Files $Files | Select-Object -Unique)
        Assert-GitRenameSelection -Files $selectedFiles
    }
    $null = Invoke-CheckedOutput git @('remote', 'get-url', 'origin')
    $resolvedRepo = $Repo
    if ($prRequested) {
        $null = Invoke-CheckedOutput gh @('auth', 'status')
        $configuredRepo = Invoke-CheckedOutput gh @('repo', 'view', '--json', 'nameWithOwner', '--jq', '.nameWithOwner')
        if ($resolvedRepo -and $resolvedRepo -ne $configuredRepo) { throw '-Repo differs from the GitHub repository configured for this clone.' }
        $resolvedRepo = $configuredRepo
    }

    Write-Host 'Fetching and pruning origin refs.'
    $null = Invoke-CheckedOutput git @('fetch', '--prune', 'origin')
    $target = Resolve-WeeklyIntegrationTarget -Requested $target
    if ($Branch -eq $target) { throw 'Select a task branch, not its integration destination.' }
    if ($weeklyLocal) { Assert-WeeklyReleaseWritable -Repo $resolvedRepo -Target $target }
    Write-Host "PR flow: $projectDir | branch=$Branch | destination=$target | merge=$MergeType"
    Write-Host 'Selecting the work branch.'
    Set-RepositoryWorkBranch -Branch $Branch -BranchOrigin $BranchOrigin -Base $target
    if ((Invoke-CheckedOutput git @('branch', '--show-current')) -ne $Branch) { throw 'Work branch selection failed.' }
    $validatedHead = $null
    $weeklyCandidate = $null
    if ($ValidationMode -eq 'local') {
        $weeklyCandidate = Invoke-WeeklyLocalValidation -Branch $Branch -Target $target -Command 'scripts/flows/test_flow_script.ps1' -Check {
            & (Join-Path $PSScriptRoot 'test_flow_script.ps1')
        }
        $validatedHead = $weeklyCandidate.Head
        Write-RepositoryLocalEvidence -ProjectDir $projectDir -Head $validatedHead -Base $weeklyCandidate.Base -Target $target
    } elseif ($SkipLocalChecks) {
        Write-Host 'Local checks explicitly skipped; remote CI remains mandatory before merge.'
    } else {
        & (Join-Path $PSScriptRoot 'test_flow_script.ps1')
    }
    $message = if ($commitRequested) { $CommitMessage } else { '' }
    Write-Host 'Checking the requested commit scope.'
    Submit-RepositoryCommit -Message $message -Files $selectedFiles -AllowEmpty:$AllowEmptyCommit -ExpectedBranch $Branch
    $head = Invoke-CheckedOutput git @('rev-parse', 'HEAD')
    Write-Host 'Pushing the work branch to origin.'
    $null = Invoke-CheckedOutput git @('push', '-u', 'origin', $Branch)
    if (-not $prRequested) { Write-Host 'Commit-only completed; branch pushed, no PR requested.'; return }
    $number = Get-RepositoryPullRequest -Repo $resolvedRepo -Branch $Branch -Base $target
    if (-not $number -and -not $metadata) { throw 'No open PR exists; provide -PrTitle and -PrBody.' }
    if ($metadata) {
        $temporaryDir = Join-Path ([IO.Path]::GetTempPath()) ('dart-pattern-tests-pr-' + [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $temporaryDir
        $bodyFile = Join-Path $temporaryDir 'body.md'
        [IO.File]::WriteAllText($bodyFile, $PrBody, [Text.UTF8Encoding]::new($false))
        if ($number) {
            $null = Invoke-CheckedOutput gh @('pr', 'edit', $number, '--repo', $resolvedRepo, '--title', $PrTitle, '--body-file', $bodyFile)
        } else {
            $create = @('pr', 'create', '--repo', $resolvedRepo, '--head', $Branch, '--base', $target, '--title', $PrTitle, '--body-file', $bodyFile)
            if ($Draft) { $create += '--draft' }
            $null = Invoke-CheckedOutput gh $create
            $number = Get-RepositoryPullRequest -Repo $resolvedRepo -Branch $Branch -Base $target
        }
    }
    if (-not $number) { throw 'PR was not found after creation; inspect GitHub before repeating.' }
    if ($weeklyCandidate) { Publish-WeeklyEvidence -Candidate $weeklyCandidate -Repo $resolvedRepo -Number $number }
    Write-Host "PR #$number in $resolvedRepo ($Branch -> $target)."
    if (-not $mergeRequested) { Write-Host 'PR ready for review; no merge requested.'; return }
    if ($weeklyCandidate) {
        $null = Assert-WeeklyPullRequest -Candidate $weeklyCandidate -Repo $resolvedRepo -Number $number
    } else {
        $weeklyCandidate = Get-WeeklyCandidate -Branch $Branch -Target $target
        Wait-RepositoryPullRequestChecks -Repo $resolvedRepo -Number $number -Head $head -TimeoutSeconds $ChecksTimeoutSeconds -PollSeconds $ChecksPollSeconds
        $null = Assert-WeeklyPullRequest -Candidate $weeklyCandidate -Repo $resolvedRepo -Number $number -RemoteCi
    }
    $null = Invoke-CheckedOutput gh @('pr', 'merge', $number, '--repo', $resolvedRepo, "--$MergeType", '--match-head-commit', $head)
    $state = (Invoke-CheckedOutput gh @('pr', 'view', $number, '--repo', $resolvedRepo, '--json', 'state')) | ConvertFrom-Json
    if ($state.state -ne 'MERGED') { throw 'Merge was queued or not confirmed; branches retained. Inspect the PR before cleanup.' }
    if (-not $KeepBranch) { Remove-MergedRepositoryBranch -Branch $Branch -Base $target -Head $head }
    Write-Host 'Remote merge confirmed.'
} finally {
    try {
        if ($temporaryDir) { Remove-OwnedTemporaryDirectory -Path $temporaryDir -Parent ([IO.Path]::GetTempPath()) }
    } catch { Write-Warning "Could not remove the owned temporary PR body: $($_.Exception.Message)" }
    Pop-Location
}
