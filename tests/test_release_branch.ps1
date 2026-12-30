#requires -Version 7.0
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$projectDir=Split-Path -Parent $PSScriptRoot
. (Join-Path $projectDir 'scripts/shared/process_shared_script.ps1')
. (Join-Path $projectDir 'scripts/shared/git_shared_script.ps1')
. (Join-Path $projectDir 'scripts/shared/weekly_release_shared_script.ps1')
$script:assertions=0
function Assert-Release($Actual,$Expected,[string]$Message){$script:assertions++;if($Actual -cne $Expected){throw "$Message Expected=[$Expected], actual=[$Actual]"}}
function Assert-ReleaseFailure([scriptblock]$Action,[string]$Pattern){$script:assertions++;try{& $Action|Out-Null}catch{if($_.Exception.Message -match $Pattern){return};throw};throw "Expected rejection: $Pattern"}
# Calendar policy authorized by Oscar on 2026-12-30; runtime guards remain unchanged.
Assert-Release (Test-WeeklyReleaseDate -Date '2027-01-04') $true 'January 4 is the common Monday window'
Assert-Release (Test-WeeklyReleaseDate -Date '2027-01-01') $false 'Friday is not the current promotion window'
Assert-Release (Get-WeeklyReleaseName -Date '2026-12-30') 'release/2027-01-04' 'Wednesday prepares the common Monday batch'
Assert-Release (Get-WeeklyReleaseName -Date '2027-01-04') 'release/2027-01-04' 'Monday resumes its existing batch'
foreach($date in @('2026-12-29','2026-12-30','2026-12-31','2027-01-01','2027-01-02','2027-01-03','2027-01-04')){
    Assert-Release (Get-WeeklyReleaseName -Date $date) 'release/2027-01-04' 'The current week prepares the same Monday'
}
Assert-Release (Get-WeeklyReleaseName -Date '2027-01-05') 'release/2027-01-11' 'Tuesday prepares the next Monday'
Assert-ReleaseFailure {Get-WeeklyReleaseName -Date '2026-02-30'} 'date|calendar'
Assert-Release (Test-WeeklyReleaseBranch 'release/2027-01-04') $true 'Monday release names are valid'
Assert-Release (Test-WeeklyReleaseBranch 'release/2027-01-01') $false 'Non-Monday names are not weekly windows'
Assert-Release (Test-WeeklyReleaseBranch 'release/2026-02-30') $false 'Invalid calendar date'
$flow=Get-Content -LiteralPath (Join-Path $projectDir 'scripts/flows/weekly_flow_script.ps1') -Raw
Assert-Release ($flow -match "'prepare'" -and $flow -match "'promote'") $true 'Prepare and promote are separate intentions'
Assert-Release ($flow -notmatch 'origin/develop') $true 'New batches never silently cut develop'
$native=${function:Invoke-CheckedOutput}
$script:frozen=$false
function Invoke-CheckedOutput {
    param([string]$Command,[string[]]$Arguments)
    if($Command -eq 'gh'){
        if($Arguments[0] -ne 'pr' -or $Arguments[1] -ne 'list'){throw 'Unexpected fake GitHub call'}
        if($script:frozen){return '[{"number":99}]'}
        return '[]'
    }
    & $native $Command $Arguments
}
$parent=[IO.Path]::GetTempPath();$temporary=Join-Path $parent ('weekly-release-'+[guid]::NewGuid().ToString('N'))
$previousGlobal=$env:GIT_CONFIG_GLOBAL;$previousSystem=$env:GIT_CONFIG_NOSYSTEM
try{
    New-Item -ItemType Directory -Path $temporary|Out-Null
    $env:GIT_CONFIG_GLOBAL=Join-Path $temporary 'gitconfig';[IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL,'');$env:GIT_CONFIG_NOSYSTEM='1'
    $repo=Join-Path $temporary 'fixture';$remote=Join-Path $temporary 'origin.git'
    $null=Invoke-CheckedOutput git @('init','--bare',$remote);$null=Invoke-CheckedOutput git @('init','-b','main',$repo)
    Push-Location -LiteralPath $repo
    try{
        foreach($pair in @(@('user.name','Release fixture'),@('user.email','release@example.invalid'),@('commit.gpgsign','false'),@('core.hooksPath',(Join-Path $temporary 'no-hooks')))){$null=Invoke-CheckedOutput git @('config',$pair[0],$pair[1])}
        [IO.File]::WriteAllText((Join-Path $repo 'value.txt'),'base');$null=Invoke-CheckedOutput git @('add','value.txt');$null=Invoke-CheckedOutput git @('commit','-m','Base')
        $null=Invoke-CheckedOutput git @('remote','add','origin',$remote);$null=Invoke-CheckedOutput git @('push','origin','main')
        $main=Invoke-CheckedOutput git @('rev-parse','main')
        Assert-ReleaseFailure {Resolve-WeeklyIntegrationTarget} 'release|prepare'
        $release='release/2027-01-04';$null=Invoke-CheckedOutput git @('push','origin',"main:$release")
        Assert-Release (Resolve-WeeklyIntegrationTarget) $release 'Empty prepared release is a valid integration base'
        Assert-Release (Resolve-WeeklyIntegrationTarget -Requested main) 'main' 'Explicit main keeps remote gate'
        Assert-ReleaseFailure {Resolve-WeeklyIntegrationTarget -Requested develop} 'release|develop|target'
        Assert-ReleaseFailure {Resolve-WeeklyIntegrationTarget -Requested 'release/2027-01-11'} 'exist|prepare|release'
        $null=Invoke-CheckedOutput git @('push','origin','main:release/2027-01-11')
        Assert-ReleaseFailure {Resolve-WeeklyIntegrationTarget} 'ambiguous|multiple|explicit'
        Assert-Release (Resolve-WeeklyIntegrationTarget -Requested $release) $release 'Explicit selection resolves multiple batches'
        $null=Invoke-CheckedOutput git @('push','origin','--delete','release/2027-01-11');$null=Invoke-CheckedOutput git @('fetch','--prune','origin')
        Assert-WeeklyReleaseWritable -Repo synthetic/fixture -Target $release
        $script:frozen=$true
        Assert-ReleaseFailure {Assert-WeeklyReleaseWritable -Repo synthetic/fixture -Target $release} 'frozen|promotion|main'
        $script:frozen=$false
        $null=Invoke-CheckedOutput git @('switch','-c',$release,'main')
        $null=Invoke-CheckedOutput git @('switch','-c','test/task')
        [IO.File]::WriteAllText((Join-Path $repo 'value.txt'),'candidate');$null=Invoke-CheckedOutput git @('commit','-am','Candidate');$head=Invoke-CheckedOutput git @('rev-parse','HEAD')
        $null=Invoke-CheckedOutput git @('push','-u','origin','test/task')
        $null=Invoke-CheckedOutput git @('switch',$release);$null=Invoke-CheckedOutput git @('merge','--no-ff','test/task','-m','Validated merge');$merge=Invoke-CheckedOutput git @('rev-parse','HEAD');$null=Invoke-CheckedOutput git @('push','origin',$release);$null=Invoke-CheckedOutput git @('switch','test/task')
        # Python checker has a stronger, separately tested cleanup/worktree recovery contract.
        if(-not (Get-Command Assert-RepositoryMergedPullRequest -ErrorAction SilentlyContinue)){
            Remove-MergedRepositoryBranch -Branch 'test/task' -Base $release -Head $head
            Assert-Release (Invoke-CheckedOutput git @('branch','--list','test/task')) '' 'Merged local task is removed'
            Assert-Release (Invoke-CheckedOutput git @('ls-remote','--heads','origin','refs/heads/test/task')) '' 'Merged remote task is removed'
            Assert-Release (Invoke-CheckedOutput git @('rev-parse',$release)) $merge 'Release survives cleanup'
        }
        Assert-Release (Invoke-CheckedOutput git @('rev-parse','main')) $main 'Main remains unchanged'
    }finally{Pop-Location}
    Write-Output "Release aggregation: $script:assertions assertions passed; real temporary Git and simulated GitHub."
}finally{
    $env:GIT_CONFIG_GLOBAL=$previousGlobal;$env:GIT_CONFIG_NOSYSTEM=$previousSystem
    Remove-OwnedTemporaryDirectory -Path $temporary -Parent $parent
}
