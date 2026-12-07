#requires -Version 7.0
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../scripts/shared/publication_shared_script.ps1')
Test-PublicationText -Text 'https://github.com/FarmNote/.github/issues' -Label 'public example'
foreach ($text in @('https://github.com/Example/.github-private/blob/main/docs/private.md','C:/Users/example/private-file',('ghp_'+('x'*24)),('-----BEGIN RSA PRIVATE KEY-----'))) {
    $rejected=$false
    try { Test-PublicationText -Text $text -Label 'synthetic negative example' } catch { $rejected=$true }
    if (-not $rejected) { throw 'Publication counterexample was not rejected.' }
}
Write-Output 'Publication contracts: public link accepted; private link, local path and two synthetic secret patterns rejected.'
