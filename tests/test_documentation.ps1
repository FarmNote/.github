#requires -Version 7.0
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../scripts/shared/process_shared_script.ps1')
. (Join-Path $PSScriptRoot '../scripts/shared/documentation_shared_script.ps1')
$parent=[IO.Path]::GetTempPath()
$root=Join-Path $parent ('docs-contract-'+[guid]::NewGuid().ToString('N'))
function Assert-DocumentationFailure([scriptblock]$Check,[string]$Pattern){
    try{& $Check | Out-Null}catch{if($_.Exception.Message -match $Pattern){return};throw}
    throw "Expected documentation rejection: $Pattern"
}
try{
    foreach($name in @('docs','profile','scripts','tests')){New-Item -ItemType Directory -Path (Join-Path $root $name) -Force | Out-Null}
    $guide=Join-Path $root 'docs/guide.md';$readme=Join-Path $root 'profile/README.md'
    [IO.File]::WriteAllText($guide,"# Ação válida`n")
    [IO.File]::WriteAllText($readme,"[Owner](../docs/guide.md#ação-válida)`n``````text`n[Ignored](missing.md)`n```````n")
    Test-RepositoryDocumentation -ProjectDir $root
    [IO.File]::WriteAllText($readme,'[Broken](../docs/missing.md)')
    Assert-DocumentationFailure {Test-RepositoryDocumentation -ProjectDir $root} 'Broken documentation link'
    [IO.File]::WriteAllText($readme,'[Broken](../docs/guide.md#missing)')
    Assert-DocumentationFailure {Test-RepositoryDocumentation -ProjectDir $root} 'Broken documentation anchor'
    [IO.File]::WriteAllText($readme,'[Owner](../docs/guide.md)')
    [IO.File]::WriteAllText((Join-Path $root 'scripts/broken.ps1'),'function Broken {')
    Assert-DocumentationFailure {Test-RepositoryDocumentation -ProjectDir $root} 'Invalid script syntax'
    Write-Output 'Documentation contracts: valid Unicode/fenced links and three counterexamples passed.'
}finally{Remove-OwnedTemporaryDirectory -Path $root -Parent $parent}
