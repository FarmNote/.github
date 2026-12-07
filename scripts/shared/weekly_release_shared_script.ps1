#requires -Version 7.0
# Reference: Pattern 20/21 and Akuadra pr_flow; no effects when dot-sourced.
function Assert-WeeklyCandidateUnchanged {
    param([Parameter(Mandatory)]$Candidate)
    if ((Invoke-CheckedOutput git @('branch','--show-current')) -cne $Candidate.Branch -or
        (Invoke-CheckedOutput git @('rev-parse','HEAD')) -cne $Candidate.Head -or
        (Invoke-CheckedOutput git @('status','--porcelain=v1','--untracked-files=all'))) {
        throw 'Weekly candidate changed; the same clean, committed branch is required.'
    }
}
function Get-WeeklyCandidate {
    param([string]$Branch,[string]$Target)
    $candidate=[pscustomobject]@{
        Branch=$Branch; Target=$Target
        Head=(Invoke-CheckedOutput git @('rev-parse','HEAD'))
        Base=(Invoke-CheckedOutput git @('rev-parse',"refs/remotes/origin/$Target"))
        Tree=(Invoke-CheckedOutput git @('rev-parse','HEAD^{tree}'))
        Result='NOT_VALIDATED'; Command=''; ValidatedAtUtc=''
    }
    Assert-WeeklyCandidateUnchanged -Candidate $candidate
    if ((Invoke-CheckedOutput git @('merge-base',$candidate.Head,$candidate.Base)) -cne $candidate.Base) {
        throw "Update the work branch from origin/$Target before validation; its base must be an ancestor."
    }
    return $candidate
}
function Invoke-WeeklyLocalValidation {
    param([string]$Branch,[string]$Target,[string]$Command,[scriptblock]$Check)
    $candidate=Get-WeeklyCandidate -Branch $Branch -Target $Target
    & $Check | Out-Host
    Assert-WeeklyCandidateUnchanged -Candidate $candidate
    $candidate.Result='PASSED'; $candidate.Command=$Command
    $candidate.ValidatedAtUtc=[DateTimeOffset]::UtcNow.ToString('o')
    return $candidate
}
function Assert-WeeklyPullRequest {
    param([Parameter(Mandatory)]$Candidate,[string]$Repo,[string]$Number,[switch]$RemoteCi,[switch]$EvidenceOnly)
    Assert-WeeklyCandidateUnchanged -Candidate $Candidate
    if (-not $RemoteCi -and $Candidate.Result -cne 'PASSED') { throw 'Complete local checks must be validated before merge.' }
    $remote=(Invoke-CheckedOutput git @('ls-remote','--exit-code','origin',"refs/heads/$($Candidate.Target)")) -split '\s+'
    if ($remote[0] -cne $Candidate.Base) { throw 'Remote base advanced; revalidate before merging.' }
    $pr=Invoke-CheckedOutput gh @('pr','view',$Number,'--repo',$Repo,'--json','body,state,isDraft,headRefName,headRefOid,baseRefName,baseRefOid,mergeable,mergeStateStatus,reviewDecision') | ConvertFrom-Json
    if ($pr.state -cne 'OPEN' -or $pr.headRefOid -cne $Candidate.Head -or
        $pr.headRefName -cne $Candidate.Branch -or $pr.baseRefName -cne $Candidate.Target -or
        $pr.baseRefOid -cne $Candidate.Base) { throw 'PR differs from the validated head/base candidate.' }
    if (-not $EvidenceOnly -and ($pr.isDraft -or $pr.reviewDecision -in @('CHANGES_REQUESTED','REVIEW_REQUIRED'))) { throw 'PR requires review or is a draft.' }
    if (-not $EvidenceOnly -and ($pr.mergeable -cne 'MERGEABLE' -or $pr.mergeStateStatus -in @('DIRTY','BEHIND'))) { throw 'PR mergeability is not confirmed; synchronize and retry.' }
    return $pr
}
function Publish-WeeklyEvidence {
    param([Parameter(Mandatory)]$Candidate,[string]$Repo,[string]$Number)
    $pr=Assert-WeeklyPullRequest -Candidate $Candidate -Repo $Repo -Number $Number -EvidenceOnly
    $marker='<!-- weekly-local-validation -->'; $end='<!-- /weekly-local-validation -->'
    $pattern='(?ms)^'+[regex]::Escape($marker)+'.*?^'+[regex]::Escape($end)+'\r?$'
    $body=([regex]::Replace([string]$pr.body,$pattern,'')).TrimEnd()
    $body+="`n`n$marker`n- Result: PASSED`n- Tested head: $($Candidate.Head)`n- Tested base ($($Candidate.Target)): $($Candidate.Base)`n- Tree: $($Candidate.Tree)`n- Command: $($Candidate.Command)`n- UTC: $($Candidate.ValidatedAtUtc)`n- Platform: $([Runtime.InteropServices.RuntimeInformation]::OSDescription)`n- Remote CI: NOT_VALIDATED; native/other-runtime homologation remains separate.`n$end`n"
    $path=Join-Path ([IO.Path]::GetTempPath()) ('weekly-evidence-'+[guid]::NewGuid().ToString('N')+'.md')
    try {
        [IO.File]::WriteAllText($path,$body.TrimStart(),[Text.UTF8Encoding]::new($false))
        $null=Invoke-CheckedOutput gh @('pr','edit',$Number,'--repo',$Repo,'--body-file',$path)
    } finally { if(Test-Path -LiteralPath $path){Remove-Item -LiteralPath $path} }
    $null=Assert-WeeklyPullRequest -Candidate $Candidate -Repo $Repo -Number $Number -EvidenceOnly
}
function Test-WeeklyReleaseDate {
    param([string]$Date)
    $parsed=[datetime]::MinValue
    return [datetime]::TryParseExact($Date,'yyyy-MM-dd',[cultureinfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$parsed) -and $parsed.DayOfWeek -eq [DayOfWeek]::Friday
}
function Test-WeeklyBatchChanged {
    param([string]$Source,[string]$Destination)
    return (Invoke-CheckedOutput git @('rev-parse',"$Source^{tree}")) -cne (Invoke-CheckedOutput git @('rev-parse',"$Destination^{tree}"))
}

function Test-WeeklyReleaseBranch {
    param([string]$Branch)
    if($Branch -cnotmatch '^release/(\d{4}-\d{2}-\d{2})$'){return $false}
    return Test-WeeklyReleaseDate -Date $Matches[1]
}
function Get-WeeklyReleaseName {
    param([string]$Date)
    $parsed=[datetime]::MinValue
    if(-not [datetime]::TryParseExact($Date,'yyyy-MM-dd',[cultureinfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$parsed)){throw 'Invalid calendar date.'}
    $days=([int][DayOfWeek]::Friday-[int]$parsed.DayOfWeek+7)%7
    return 'release/'+$parsed.AddDays($days).ToString('yyyy-MM-dd')
}
function Resolve-WeeklyIntegrationTarget {
    param([string]$Requested)
    if($Requested -ceq 'main'){return 'main'}
    if($Requested -and -not (Test-WeeklyReleaseBranch $Requested)){throw 'The integration target must be a Friday release/YYYY-MM-DD; develop is historical.'}
    $refs=Invoke-CheckedOutput git @('for-each-ref','--format=%(refname:strip=3)','refs/remotes/origin/release/')
    $main=Invoke-CheckedOutput git @('rev-parse','origin/main')
    $active=@(foreach($ref in @($refs -split '\r?\n')){
        if(-not (Test-WeeklyReleaseBranch $ref)){continue}
        $sha=Invoke-CheckedOutput git @('rev-parse',"origin/$ref")
        if($sha -ne $main -and (Invoke-CheckedOutput git @('merge-base',$sha,$main)) -eq $sha){continue}
        $ref
    })
    if($Requested){if($Requested -cnotin $active){throw 'The requested active release does not exist; prepare it explicitly.'};return $Requested}
    if($active.Count -eq 0){throw 'No active weekly release exists; run weekly_flow -Operation prepare.'}
    if($active.Count -ne 1){throw 'Multiple active releases are ambiguous; provide an explicit Base or BranchMergeFor.'}
    return $active[0]
}
function Assert-WeeklyReleaseWritable {
    param([string]$Repo,[string]$Target)
    if(-not (Test-WeeklyReleaseBranch $Target)){throw 'Select a valid weekly integration release.'}
    $prs=@((Invoke-CheckedOutput gh @('pr','list','--repo',$Repo,'--head',$Target,'--base','main','--state','open','--json','number')) | ConvertFrom-Json)
    if($prs.Count){throw 'This release is frozen by an open main promotion PR; select another batch.'}
}

function Get-WeeklyLocalDate {
    return [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTimeOffset]::UtcNow,'America/Bahia').ToString('yyyy-MM-dd')
}
