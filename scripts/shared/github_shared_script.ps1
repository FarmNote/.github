#requires -Version 7.0

function Get-RepositoryPullRequest {
    [CmdletBinding()]
    param([string]$Repo, [string]$Branch, [string]$Base)
    $json = Invoke-CheckedOutput gh @('pr', 'list', '--repo', $Repo, '--head', $Branch, '--base', $Base, '--state', 'open', '--json', 'number')
    $items = @($json | ConvertFrom-Json)
    if ($items.Count -gt 1) { throw 'More than one open PR matches this branch and base.' }
    if ($items.Count -eq 1) { return [string]$items[0].number }
    return ''
}

function Wait-RepositoryPullRequestChecks {
    [CmdletBinding()]
    param([string]$Repo, [string]$Number, [string]$Head, [int]$TimeoutSeconds, [int]$PollSeconds)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $requiredNames = @('documentation')
    while ($timer.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $remaining = [Math]::Max(1, [int][Math]::Ceiling($TimeoutSeconds - $timer.Elapsed.TotalSeconds))
        $stateArgs = @('pr', 'view', $Number, '--repo', $Repo, '--json', 'headRefOid,mergeable,mergeStateStatus,reviewDecision,isDraft,state')
        $state = (Invoke-CheckedOutput gh $stateArgs -TimeoutSeconds $remaining) | ConvertFrom-Json
        if ($state.state -ne 'OPEN') { throw 'PR is no longer open; inspect it before repeating.' }
        if ($state.headRefOid -ne $Head) { throw 'PR head changed; repeat the flow to validate the new commit.' }
        if ($state.mergeable -eq 'CONFLICTING' -or $state.mergeStateStatus -eq 'DIRTY') { throw 'PR has conflicts; synchronize the work branch.' }
        if ($state.mergeStateStatus -eq 'BEHIND') { throw 'PR is behind its destination; synchronize and repeat CI before merging.' }
        if ($state.isDraft) { throw 'PR is a draft. Mark it ready before requesting merge.' }
        if ($state.reviewDecision -eq 'CHANGES_REQUESTED') { throw 'PR review requests changes.' }
        $result = Invoke-RepositoryProcess gh @('pr', 'checks', $Number, '--repo', $Repo, '--json', 'name,bucket,link') -AllowedExitCodes @(0, 1, 8) -TimeoutSeconds $remaining
        try { $checks = @($result.Output | ConvertFrom-Json -ErrorAction Stop) } catch { throw 'Could not read CI checks; retry after resolving the GitHub CLI error.' }
        $checks = @($checks | Where-Object { $null -ne $_ })
        $failed = @($checks | Where-Object { $_.bucket -in @('fail', 'cancel') })
        if ($failed.Count -gt 0) {
            $details = ($failed | ForEach-Object { "$($_.name) [$($_.bucket)] $($_.link)" }) -join '; '
            throw "Remote CI failed or was cancelled; merge blocked. $details"
        }
        $pending = @($checks | Where-Object { $_.bucket -notin @('pass', 'skipping') })
        $missingRequired = @($requiredNames | Where-Object {
            $name = $_
            @($checks | Where-Object { $_.name -eq $name -and $_.bucket -eq 'pass' }).Count -eq 0
        })
        if ($missingRequired.Count -eq 0 -and $pending.Count -eq 0 -and $state.reviewDecision -ne 'REVIEW_REQUIRED') {
            Write-Host "Remote CI passed ($($checks.Count) checks)."
            return
        }
        $remainingMs = [Math]::Max(0, ($TimeoutSeconds - $timer.Elapsed.TotalSeconds) * 1000)
        if ($remainingMs -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Min($PollSeconds * 1000, $remainingMs)) }
    }
    throw "CI did not become green within $TimeoutSeconds seconds (absent, pending or review required). Repeat the flow after resolving the PR."
}
