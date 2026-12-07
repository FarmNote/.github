#requires -Version 7.0
<#
.SYNOPSIS
Prepare/reuse a weekly integration branch, promote its existing Friday batch or prepare a hotfix; never merge main or deploy.
.DESCRIPTION
Prepare works any day from fetched main. ReleaseBranch selects a Friday publication date.
Promote (legacy alias release) opens the existing release PR only on Friday America/Bahia.
Existing refs are never reset. Main CI and human integration remain mandatory.
#>
[CmdletBinding(PositionalBinding=$false)]
param(
    [ValidateSet('prepare','promote','release','hotfix')][string]$Operation='prepare',
    [ValidatePattern('^release/\d{4}-\d{2}-\d{2}$')][string]$ReleaseBranch,
    [ValidatePattern('^[a-z0-9]+(?:-[a-z0-9]+)*$')][string]$Description,

    [switch]$Help
)
if($Help){Get-Help $PSCommandPath -Detailed;return}
$ErrorActionPreference='Stop';Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../shared/process_shared_script.ps1')
. (Join-Path $PSScriptRoot '../shared/git_shared_script.ps1')
. (Join-Path $PSScriptRoot '../shared/weekly_release_shared_script.ps1')
if($Operation -eq 'release'){$Operation='promote'}
if($Operation -eq 'hotfix' -and (-not $Description -or $ReleaseBranch)){throw 'Hotfix requires Description and does not accept ReleaseBranch.'}
if($Operation -ne 'hotfix' -and $Description){throw 'Description is only valid for hotfix.'}
if($ReleaseBranch -and -not (Test-WeeklyReleaseBranch $ReleaseBranch)){throw 'ReleaseBranch must name a Friday publication date.'}
$today=Get-WeeklyLocalDate
if($Operation -eq 'promote' -and -not (Test-WeeklyReleaseDate $today)){throw 'Promotion is only prepared on Friday in America/Bahia; no refs were changed.'}
$projectDir=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
Push-Location -LiteralPath $projectDir
try{
    Assert-GitRepositoryRoot
    if(Invoke-CheckedOutput git @('status','--porcelain=v1','--untracked-files=all')){throw 'Preserve pending work and staging before weekly operations.'}
    $null=Invoke-CheckedOutput git @('fetch','--prune','origin')
    $main=Invoke-CheckedOutput git @('rev-parse','origin/main')
    if($Operation -eq 'hotfix'){
        $branch="hotfix/$Description"
        if(Invoke-CheckedOutput git @('branch','--all','--list',$branch,"origin/$branch")){throw 'Hotfix already exists; preserve it and resume explicitly.'}
        $null=Invoke-CheckedOutput git @('switch','-c',$branch,$main)
        Write-Host "Prepared $branch from main $main. Implement/test, open its main PR with complete CI and human merge, then forward by PR to affected weekly releases. No deploy or tag executed."
        return
    }
    $branch=if($ReleaseBranch){$ReleaseBranch}elseif($Operation -eq 'prepare'){Get-WeeklyReleaseName $today}else{Resolve-WeeklyIntegrationTarget}
    $remote=Invoke-CheckedOutput git @('branch','--remotes','--list',"origin/$branch")
    $local=Invoke-CheckedOutput git @('branch','--list',$branch)
    if($Operation -eq 'promote' -and -not $remote){throw 'The integration release does not exist; prepare it before promotion.'}
    if($remote){
        $source=Invoke-CheckedOutput git @('rev-parse',"origin/$branch")
        if((Invoke-CheckedOutput git @('merge-base',$main,$source)) -ne $main){throw 'Reconcile the approved main into this release by a validated task PR; no reset was performed.'}
        if($local){
            $head=Invoke-CheckedOutput git @('rev-parse',$branch)
            if((Invoke-CheckedOutput git @('merge-base',$head,$source)) -ne $head){throw 'Local release has exclusive changes; preserve them and reconcile explicitly.'}
            $null=Invoke-CheckedOutput git @('switch',$branch)
            $null=Invoke-CheckedOutput git @('merge','--ff-only',"origin/$branch")
        }else{$null=Invoke-CheckedOutput git @('switch','--track','-c',$branch,"origin/$branch")}
    }else{
        if($local){throw 'A local-only release already exists; review and push it explicitly instead of replacing it.'}
        $null=Invoke-CheckedOutput git @('switch','-c',$branch,$main)
        $null=Invoke-CheckedOutput git @('push','-u','origin',$branch)
        $source=$main
    }
    if($Operation -eq 'prepare'){
        Write-Host "Prepared/reused $branch at $source. Task branches integrate here with complete local gates and cleanup; no main PR, tag or deploy."
        return
    }
    if(-not (Test-WeeklyBatchChanged -Source $source -Destination $main)){Write-Host 'Empty batch: no main PR created.';return}
    $options=@{Branch=$branch;Base='main';SkipLocalChecks=$true;PrTitle="Promover lote $branch";PrBody="Weekly integration release $branch.`nSource: $source`nMain base: $main`nComplete remote CI and human main merge are mandatory. Publication/deploy is explicit; main is approved code, deployed version is tracked independently."}
    if($PSBoundParameters.ContainsKey('FlutterSdk')){$options.FlutterSdk=$PSBoundParameters['FlutterSdk']}
    if($PSBoundParameters.ContainsKey('DartCommand')){$options.DartCommand=$PSBoundParameters['DartCommand']}
    & (Join-Path $PSScriptRoot 'pr_flow_script.ps1') @options
}finally{Pop-Location}
