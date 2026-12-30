#requires -Version 7.0
$ErrorActionPreference='Stop';Set-StrictMode -Version Latest
$projectDir=Split-Path -Parent $PSScriptRoot
. (Join-Path $projectDir 'scripts/shared/process_shared_script.ps1')
. (Join-Path $projectDir 'scripts/shared/git_shared_script.ps1')
$source=Get-Content -LiteralPath (Join-Path $projectDir 'scripts/flows/weekly_flow_script.ps1') -Raw
if($source -notmatch '\$today=Get-WeeklyLocalDate'){throw 'Weekly flow must use its shared native clock, with fixture-only clock substitution.'}
$script:assertions=0
function Assert-Operation($Actual,$Expected,[string]$Message){$script:assertions++;if($Actual -cne $Expected){throw "$Message Expected=[$Expected], actual=[$Actual]"}}
function Assert-OperationFailure([scriptblock]$Action,[string]$Pattern){$script:assertions++;try{& $Action|Out-Null}catch{if($_.Exception.Message -match $Pattern){return};throw};throw "Expected rejection: $Pattern"}
$parent=[IO.Path]::GetTempPath();$temporary=Join-Path $parent ('weekly-operations-'+[guid]::NewGuid().ToString('N'))
$oldGlobal=$env:GIT_CONFIG_GLOBAL;$oldSystem=$env:GIT_CONFIG_NOSYSTEM
try{
    New-Item -ItemType Directory -Path $temporary|Out-Null
    $env:GIT_CONFIG_GLOBAL=Join-Path $temporary 'gitconfig';[IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL,'');$env:GIT_CONFIG_NOSYSTEM='1'
    $repo=Join-Path $temporary 'fixture';$remote=Join-Path $temporary 'origin.git'
    $null=Invoke-CheckedOutput git @('init','--bare',$remote);$null=Invoke-CheckedOutput git @('init','-b','main',$repo)
    Copy-Item -LiteralPath (Join-Path $projectDir 'scripts') -Destination $repo -Recurse
    $helper=Join-Path $repo 'scripts/shared/weekly_release_shared_script.ps1'
    [IO.File]::AppendAllText($helper,"`nfunction Get-WeeklyLocalDate { [IO.File]::ReadAllText((Join-Path `$PSScriptRoot '../../.git/clock.txt')).Trim() }`n")
    $stub="param([string]`$Branch,[string]`$Base,[switch]`$SkipLocalChecks,[string]`$PrTitle,[string]`$PrBody,[string]`$FlutterSdk,[string]`$DartCommand)`n`$PSBoundParameters | ConvertTo-Json | Set-Content -LiteralPath (Join-Path `$PSScriptRoot '../../.git/promotion.json')"
    [IO.File]::WriteAllText((Join-Path $repo 'scripts/flows/pr_flow_script.ps1'),$stub)
    $flow=Join-Path $repo 'scripts/flows/weekly_flow_script.ps1';$clock=Join-Path $repo '.git/clock.txt';$record=Join-Path $repo '.git/promotion.json'
    function Run-Weekly([string[]]$Options){Invoke-CheckedOutput (Get-Process -Id $PID).Path (@('-NoProfile','-File',$flow)+$Options)}
    Push-Location -LiteralPath $repo
    try{
        foreach($pair in @(@('user.name','Weekly fixture'),@('user.email','weekly@example.invalid'),@('commit.gpgsign','false'),@('core.hooksPath',(Join-Path $temporary 'no-hooks')))){$null=Invoke-CheckedOutput git @('config',$pair[0],$pair[1])}
        $null=Invoke-CheckedOutput git @('add','scripts');$null=Invoke-CheckedOutput git @('commit','-m','Fixture base');$null=Invoke-CheckedOutput git @('remote','add','origin',$remote);$null=Invoke-CheckedOutput git @('push','origin','main')
        $main=Invoke-CheckedOutput git @('rev-parse','main');[IO.File]::WriteAllText($clock,'2026-12-30')
        $null=Run-Weekly @('-Operation','prepare')
        Assert-Operation (Invoke-CheckedOutput git @('branch','--show-current')) 'release/2027-01-04' 'Wednesday prepares Monday'
        Assert-Operation (Invoke-CheckedOutput git @('rev-parse','origin/release/2027-01-04')) $main 'Fresh release starts exactly at main'
        Assert-Operation (Test-Path -LiteralPath $record) $false 'Preparation never opens a main PR'
        [IO.File]::WriteAllText((Join-Path $repo 'value.txt'),'task');$null=Invoke-CheckedOutput git @('add','value.txt');$null=Invoke-CheckedOutput git @('commit','-m','Task fixture');$candidate=Invoke-CheckedOutput git @('rev-parse','HEAD');$null=Invoke-CheckedOutput git @('push','origin','HEAD')
        $null=Run-Weekly @('-Operation','prepare')
        Assert-Operation (Invoke-CheckedOutput git @('rev-parse','HEAD')) $candidate 'Reuse never recuts a release with changes'
        [IO.File]::WriteAllText((Join-Path $repo 'dirty.txt'),'preserve');$null=Invoke-CheckedOutput git @('add','dirty.txt')
        Assert-OperationFailure {Run-Weekly @('-Operation','prepare')} 'pending|staging'
        Assert-Operation ((Invoke-CheckedOutput git @('diff','--cached','--name-only')).Trim()) 'dirty.txt' 'Staging survives rejection'
        $null=Invoke-CheckedOutput git @('reset','--','dirty.txt');Remove-Item -LiteralPath (Join-Path $repo 'dirty.txt')
        Assert-OperationFailure {Run-Weekly @('-Operation','promote')} 'Monday'
        Assert-Operation (Test-Path -LiteralPath $record) $false 'Wednesday never opens main PR'
        [IO.File]::WriteAllText($clock,'2027-01-01')
        Assert-OperationFailure {Run-Weekly @('-Operation','promote')} 'Monday'
        Assert-Operation (Test-Path -LiteralPath $record) $false 'Friday never opens main PR'
        [IO.File]::WriteAllText($clock,'2027-01-04');$null=Run-Weekly @('-Operation','promote')
        $promotion=Get-Content -LiteralPath $record -Raw|ConvertFrom-Json
        Assert-Operation $promotion.Branch 'release/2027-01-04' 'Promotion uses existing release'
        Assert-Operation $promotion.Base 'main' 'Promotion opens main PR'
        Assert-Operation $promotion.SkipLocalChecks.IsPresent $true 'Promotion relies on complete remote CI'
        Assert-Operation ($promotion.PSObject.Properties.Name -contains 'MergeType') $false 'No automatic main merge'
        Assert-Operation (Invoke-CheckedOutput git @('rev-parse','main')) $main 'Main unchanged'
        Remove-Item -LiteralPath $record
        $null=Run-Weekly @('-Operation','prepare','-ReleaseBranch','release/2027-01-11')
        [IO.File]::WriteAllText($clock,'2027-01-11');$null=Run-Weekly @('-Operation','promote','-ReleaseBranch','release/2027-01-11')
        Assert-Operation (Test-Path -LiteralPath $record) $false 'Empty batch skips main PR'
        $null=Run-Weekly @('-Operation','hotfix','-Description','urgent-fixture')
        Assert-Operation (Invoke-CheckedOutput git @('rev-parse','HEAD')) $main 'Hotfix starts at main'
        Assert-Operation (Invoke-CheckedOutput git @('branch','--show-current')) 'hotfix/urgent-fixture' 'Hotfix has dedicated branch'
        Assert-OperationFailure {Run-Weekly @('-Operation','hotfix','-Description','urgent-fixture')} 'exists'
        Assert-Operation (Invoke-CheckedOutput git @('rev-parse','origin/release/2027-01-04')) $candidate 'Other batch never overwritten'
    }finally{Pop-Location}
    Write-Output "Weekly operations: $script:assertions assertions passed; real flow, native temporary Git, fixture-only clock and promotion recorder."
}finally{
    $env:GIT_CONFIG_GLOBAL=$oldGlobal;$env:GIT_CONFIG_NOSYSTEM=$oldSystem
    Remove-OwnedTemporaryDirectory -Path $temporary -Parent $parent
}
