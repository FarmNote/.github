#requires -Version 7.0
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$projectDir = Split-Path -Parent $PSScriptRoot
$flow = Get-Content -LiteralPath (Join-Path $projectDir 'scripts/flows/pr_flow_script.ps1') -Raw
$script:weeklyAssertions = 0
function Assert-WeeklyTest($Value, [string]$Message) {
    $script:weeklyAssertions++
    if (-not $Value) { throw $Message }
}
function Assert-WeeklyFailure([scriptblock]$Action, [string]$Pattern) {
    $script:weeklyAssertions++
    try { & $Action | Out-Null } catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Expected rejection: $Pattern"
}
Assert-WeeklyTest ($flow -match 'Resolve-WeeklyIntegrationTarget' -and $flow -notmatch "\`$Base = 'develop'") 'Task PRs resolve the active release, never default to develop.'
. (Join-Path $projectDir 'scripts/shared/process_shared_script.ps1')
. (Join-Path $projectDir 'scripts/shared/weekly_release_shared_script.ps1')
$nativeWeeklyInvoke = ${function:Invoke-CheckedOutput}
$script:weeklyBody = "Reviewed body`nUnicode: ç; literal: `$()"
$script:weeklyPrMode = ''
function Invoke-CheckedOutput {
    param([string]$Executable, [string[]]$Arguments)
    if ($Executable -ne 'gh') { return & $nativeWeeklyInvoke $Executable $Arguments }
    if ($Arguments[0] -ne 'pr') { throw 'Unexpected fake GitHub command.' }
    if ($Arguments[1] -eq 'edit') {
        $script:weeklyBody = [IO.File]::ReadAllText($Arguments[[array]::IndexOf($Arguments,'--body-file')+1])
        return ''
    }
    if ($Arguments[1] -ne 'view') { throw 'Unexpected fake PR command.' }
    return @{
        state=$(if($script:weeklyPrMode -eq 'closed'){'CLOSED'}else{'OPEN'})
        headRefOid=$(if($script:weeklyPrMode -eq 'head'){'bad'}else{$candidate.Head})
        headRefName=$candidate.Branch
        baseRefName=$(if($script:weeklyPrMode -eq 'target'){'main'}else{$candidate.Target})
        baseRefOid=$(if($script:weeklyPrMode -eq 'base'){'bad'}else{$candidate.Base})
        isDraft=($script:weeklyPrMode -eq 'draft')
        reviewDecision=$(if($script:weeklyPrMode -eq 'review'){'REVIEW_REQUIRED'}else{''})
        mergeable=$(if($script:weeklyPrMode -eq 'conflict'){'CONFLICTING'}else{'MERGEABLE'})
        mergeStateStatus='CLEAN'; body=$script:weeklyBody
    } | ConvertTo-Json -Compress
}
$parent=[IO.Path]::GetTempPath()
$temporary=Join-Path $parent ('farmnote-weekly-' + [guid]::NewGuid().ToString('N'))
$previousGlobal=$env:GIT_CONFIG_GLOBAL
$previousSystem=$env:GIT_CONFIG_NOSYSTEM
try {
    New-Item -ItemType Directory -Path $temporary | Out-Null
    $env:GIT_CONFIG_GLOBAL=Join-Path $temporary 'gitconfig'
    [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL,'')
    $env:GIT_CONFIG_NOSYSTEM='1'
    $fixture=Join-Path $temporary 'fixture'
    $remote=Join-Path $temporary 'remote.git'
    $null=Invoke-CheckedOutput git @('init','--bare',$remote)
    $null=Invoke-CheckedOutput git @('init','-b','main',$fixture)
    Push-Location -LiteralPath $fixture
    try {
        foreach($pair in @(@('user.name','Weekly fixture'),@('user.email','weekly@example.invalid'),@('commit.gpgsign','false'),@('core.hooksPath',(Join-Path $temporary 'no-hooks')))) {
            $null=Invoke-CheckedOutput git @('config',$pair[0],$pair[1])
        }
        [IO.File]::WriteAllText((Join-Path $fixture 'state.txt'),'base')
        $null=Invoke-CheckedOutput git @('add','state.txt')
        $null=Invoke-CheckedOutput git @('commit','-m','Baseline')
        $null=Invoke-CheckedOutput git @('remote','add','origin',$remote)
        $null=Invoke-CheckedOutput git @('push','origin','main','main:release/2027-01-04')
        $null=Invoke-CheckedOutput git @('switch','-c','test/weekly')
        [IO.File]::WriteAllText((Join-Path $fixture 'state.txt'),'candidate')
        $null=Invoke-CheckedOutput git @('commit','-am','Candidate')
        $candidate=Get-WeeklyCandidate -Branch 'test/weekly' -Target release/2027-01-04
        $baseline=Invoke-CheckedOutput git @('rev-parse','origin/release/2027-01-04')
        Assert-WeeklyTest ($candidate.Base -eq $baseline) 'Candidate binds to release/2027-01-04 base.'
        Assert-WeeklyTest ($candidate.Head -eq (Invoke-CheckedOutput git @('rev-parse','HEAD'))) 'Candidate binds to head.'
        Assert-WeeklyFailure { Assert-WeeklyPullRequest -Candidate $candidate -Repo synthetic/fixture -Number 7 } 'checks|result|validated'
        $candidate=Invoke-WeeklyLocalValidation -Branch 'test/weekly' -Target release/2027-01-04 -Command 'test complete' -Check { $script:completeGateRan=$true }
        Assert-WeeklyTest $script:completeGateRan 'Complete gate executes.'
        Publish-WeeklyEvidence -Candidate $candidate -Repo synthetic/fixture -Number 7
        Publish-WeeklyEvidence -Candidate $candidate -Repo synthetic/fixture -Number 7
        Assert-WeeklyTest ($script:weeklyBody.Contains('Unicode: ç; literal: $()')) 'Preserves body and literal text.'
        Assert-WeeklyTest (([regex]::Matches($script:weeklyBody,'<!-- weekly-local-validation -->')).Count -eq 1) 'Evidence is idempotent.'
        Assert-WeeklyTest ($script:weeklyBody.Contains($candidate.Head) -and $script:weeklyBody.Contains($candidate.Base)) 'PR contains both validated SHAs.'
        Assert-WeeklyTest ($script:weeklyBody.Contains('test complete') -and $script:weeklyBody.Contains('PASSED')) 'PR contains actual gate and result.'
        foreach($mode in @('head','base','target','draft','review','closed','conflict')) {
            $script:weeklyPrMode=$mode
            Assert-WeeklyFailure { Assert-WeeklyPullRequest -Candidate $candidate -Repo synthetic/fixture -Number 7 } 'PR|review|merge|candidate'
        }
        $script:weeklyPrMode=''
        [IO.File]::WriteAllText((Join-Path $fixture 'foreign.txt'),'preserve')
        $null=Invoke-CheckedOutput git @('add','foreign.txt')
        $before=Invoke-CheckedOutput git @('diff','--cached','--binary')
        Assert-WeeklyFailure { Get-WeeklyCandidate -Branch 'test/weekly' -Target release/2027-01-04 } 'clean|committed'
        Assert-WeeklyTest ($before -eq (Invoke-CheckedOutput git @('diff','--cached','--binary'))) 'Foreign staging remains intact.'
        $null=Invoke-CheckedOutput git @('restore','--staged','foreign.txt')
        Remove-Item -LiteralPath (Join-Path $fixture 'foreign.txt')
        Assert-WeeklyFailure { Invoke-WeeklyLocalValidation -Branch 'test/weekly' -Target release/2027-01-04 -Command test -Check { throw 'Gate failed' } } 'Gate failed'
        Assert-WeeklyFailure { Invoke-WeeklyLocalValidation -Branch 'test/weekly' -Target release/2027-01-04 -Command test -Check { [IO.File]::AppendAllText((Join-Path $fixture 'state.txt'),'drift') } } 'clean|changed'
        $null=Invoke-CheckedOutput git @('restore','state.txt')
        $null=Invoke-CheckedOutput git @('push','origin','HEAD:release/2027-01-04')
        Assert-WeeklyFailure { Assert-WeeklyPullRequest -Candidate $candidate -Repo synthetic/fixture -Number 7 } 'advanced|changed|base'
        $null=Invoke-CheckedOutput git @('fetch','origin')
        $null=Invoke-CheckedOutput git @('switch','-c','test/behind','main')
        Assert-WeeklyFailure { Get-WeeklyCandidate -Branch 'test/behind' -Target release/2027-01-04 } 'Update|ancestor|base'
        Assert-WeeklyTest (Test-WeeklyReleaseDate -Date '2027-01-04') 'Monday is a regular window in America/Bahia.'
        Assert-WeeklyTest (-not (Test-WeeklyReleaseDate -Date '2027-01-01')) 'Friday is not a regular window.'
        Assert-WeeklyTest (-not (Test-WeeklyReleaseDate -Date '2026-12-01')) 'Tuesday is not a regular window.'
        Assert-WeeklyTest (-not (Test-WeeklyReleaseDate -Date '2026-02-30')) 'Invalid calendar date rejected.'
        $null=Invoke-CheckedOutput git @('switch','test/weekly')
        Assert-WeeklyTest (-not (Test-WeeklyBatchChanged -Source HEAD -Destination origin/release/2027-01-04)) 'Identical content skips empty window.'
        Assert-WeeklyTest (Test-WeeklyBatchChanged -Source HEAD -Destination main) 'Changed batch is detected.'
    } finally { Pop-Location }
    $workflow=Get-Content -LiteralPath (Join-Path $projectDir '.github/workflows/tests.yml') -Raw
    Assert-WeeklyTest ($workflow -notmatch '(?m)^  push:') 'Full suite must not repeat on push.'
    Assert-WeeklyTest ($workflow -match '(?ms)  pull_request:\s*\n    branches: \[main\]') 'Full remote CI targets main promotion.'
    Assert-WeeklyTest ($workflow -match 'edited' -and $workflow -match 'ready_for_review') 'Retarget and ready events are validated.'
    Assert-WeeklyTest ($workflow -notmatch '(?m)^    if:') 'Required jobs never turn skipped edits into a false green.'
    Assert-WeeklyTest ($workflow -match '_cli_script\.ps1.* test') 'CI reuses the public test CLI.'
    Write-Output "Weekly contracts: $script:weeklyAssertions assertions passed; Git local and GitHub simulated."
} finally {
    $env:GIT_CONFIG_GLOBAL=$previousGlobal
    $env:GIT_CONFIG_NOSYSTEM=$previousSystem
    Remove-OwnedTemporaryDirectory -Path $temporary -Parent $parent
}
