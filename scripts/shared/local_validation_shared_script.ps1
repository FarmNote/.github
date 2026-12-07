#requires -Version 7.0

function Assert-RepositoryLocalHead {
    [CmdletBinding()]
    param()
    if (Invoke-CheckedOutput git @('status', '--porcelain', '--untracked-files=all')) {
        throw 'Local validation requires a clean worktree, including staging and untracked files.'
    }
    return Invoke-CheckedOutput git @('rev-parse', 'HEAD')
}

function Write-RepositoryLocalEvidence {
    [CmdletBinding()]
    param([string]$ProjectDir, [string]$Head, [string]$Base, [string]$Target)
    $directory = Join-Path $ProjectDir '.runtime/pr-flow'
    $null = New-Item -ItemType Directory -Path $directory -Force
    $evidence = [ordered]@{
        head = $Head
        base = $Base
        target = $Target
        tree = (Invoke-CheckedOutput git @('rev-parse', 'HEAD^{tree}'))
        validatedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
        platform = [Runtime.InteropServices.RuntimeInformation]::OSDescription
        powershell = $PSVersionTable.PSVersion.ToString()
        command = 'scripts/flows/test_flow_script.ps1'
        result = 'PASSED'
        remoteCi = 'NOT_VALIDATED'
    }
    [IO.File]::WriteAllText((Join-Path $directory ($Head + '.json')), ($evidence | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    Write-Host "Local validation passed for $Head. Evidence: $directory. Other OS/runtime matrix jobs were not executed."
}

function Assert-RepositoryLocalPullRequest {
    [CmdletBinding()]
    param([string]$Repo, [string]$Number, [string]$Head)
    $state = (Invoke-CheckedOutput gh @('pr', 'view', $Number, '--repo', $Repo, '--json', 'headRefOid,mergeable,mergeStateStatus,reviewDecision,isDraft,state')) | ConvertFrom-Json
    if ($state.state -ne 'OPEN' -or $state.headRefOid -ne $Head) { throw 'PR is not open at the locally validated HEAD.' }
    if ($state.mergeable -ne 'MERGEABLE' -or $state.mergeStateStatus -in @('DIRTY', 'BEHIND')) { throw 'PR mergeability is not confirmed or the branch needs synchronization.' }
    if ($state.isDraft -or $state.reviewDecision -in @('CHANGES_REQUESTED', 'REVIEW_REQUIRED')) { throw 'PR still requires review or is a draft.' }
    Write-Host 'Explicit local validation selected. Remote checks remain NOT_VALIDATED; GitHub branch protections still apply.'
}
