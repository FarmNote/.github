#requires -Version 7.0
<#
.SYNOPSIS
Validate documentary links, PowerShell syntax and isolated CLI/weekly contracts.
.DESCRIPTION
No remote tools, SDK, deployment, publication or credentials are required.
#>
[CmdletBinding(PositionalBinding=$false)]
param([switch]$CliOnly,[switch]$Help)
if($Help){Get-Help $PSCommandPath -Detailed;return}
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../shared/process_shared_script.ps1')
$projectDir=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
. (Join-Path $PSScriptRoot '../shared/documentation_shared_script.ps1')
Push-Location -LiteralPath $projectDir
try {
    if(-not $CliOnly){
        Test-RepositoryDocumentation -ProjectDir $projectDir
        . (Join-Path $PSScriptRoot '../shared/publication_shared_script.ps1')
        Test-RepositoryPublication -ProjectDir $projectDir
        Invoke-RepositoryCheck (Get-Process -Id $PID).Path @('-NoProfile','-NonInteractive','-File',(Join-Path $projectDir 'tests/test_publication.ps1'))
        Invoke-RepositoryCheck (Get-Process -Id $PID).Path @('-NoProfile','-NonInteractive','-File',(Join-Path $projectDir 'tests/test_documentation.ps1'))
    }
    Invoke-RepositoryCheck (Get-Process -Id $PID).Path @('-NoProfile','-NonInteractive','-File',(Join-Path $projectDir 'tests/test_cli.ps1'))
} finally {Pop-Location}
