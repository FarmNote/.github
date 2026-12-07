#requires -Version 7.0
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$projectDir = Split-Path -Parent $PSScriptRoot
& (Join-Path $PSScriptRoot 'test_weekly_flow.ps1')
& (Join-Path $PSScriptRoot 'test_release_branch.ps1')
& (Join-Path $PSScriptRoot 'test_weekly_operations.ps1')
. (Join-Path $projectDir 'scripts/shared/process_shared_script.ps1')
$pwsh = (Get-Process -Id $PID).Path
$cliName = (Get-ChildItem -LiteralPath (Join-Path $projectDir 'scripts') -Filter '*_cli_script.ps1').Name
$temporaryParent = [IO.Path]::GetTempPath()
$temporaryRoot = Join-Path $temporaryParent ('github-public-cli-' + [guid]::NewGuid().ToString('N'))
$repository = Join-Path $temporaryRoot "repository with 'quotes' e acentos"
$repositoryAlias = Join-Path $temporaryRoot 'repository-alias'
$remote = Join-Path $temporaryRoot 'remote.git'
$originalLocation = (Get-Location).Path
$originalPath = $env:PATH
$originalGlobal = $env:GIT_CONFIG_GLOBAL
$originalNoSystem = $env:GIT_CONFIG_NOSYSTEM
$originalState = $env:GITHUB_PUBLIC_CLI_TEST_STATE
$originalTestPwsh = $env:GITHUB_PUBLIC_TEST_PWSH
$originalTestCli = $env:GITHUB_PUBLIC_TEST_CLI
$script:assertions = 0

function Assert-Equal($Actual, $Expected, [string]$Message) {
    $script:assertions++
    if ($Actual -cne $Expected) { throw "$Message Expected=[$Expected], actual=[$Actual]" }
}
function Assert-Throws([scriptblock]$Action, [string]$Pattern) {
    $script:assertions++
    try { & $Action } catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Expected a failure matching: $Pattern"
}
function Write-Fixture([string]$Path, [string]$Value) {
    [IO.File]::WriteAllText($Path, $Value, [Text.UTF8Encoding]::new($false))
}
function Invoke-TestCli([string[]]$Options, [int]$ExpectedExit = 0, [switch]$Profile, [switch]$Alias) {
    $invocationRoot = if ($Alias) { $repositoryAlias } else { $repository }
    $command = @('-NoProfile', '-NonInteractive', '-File', (Join-Path $invocationRoot "scripts/$cliName")) + $Options
    if ($Profile) {
        $profileFile = Join-Path $temporaryRoot 'profile-wrapper.ps1'
        Write-Fixture $profileFile @'
function farmcli { & $env:GITHUB_PUBLIC_TEST_PWSH -NoProfile -NonInteractive -File $env:GITHUB_PUBLIC_TEST_CLI @args }
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
farmcli @args
exit $LASTEXITCODE
'@
        $command = @('-NoProfile', '-NonInteractive', '-File', $profileFile) + $Options
    }
    $result = Invoke-RepositoryProcess $pwsh $command -AllowedExitCodes @(0, 1) -TimeoutSeconds 90
    Assert-Equal $result.ExitCode $ExpectedExit "CLI exit: $($result.Error) $($result.Output)"
    $result
}
function Get-State { Get-Content -LiteralPath $env:GITHUB_PUBLIC_CLI_TEST_STATE -Raw | ConvertFrom-Json }
function Set-State([string]$Mode = 'pass', [bool]$Exists = $true) {
    $state = @{ Mode = $Mode; Exists = $Exists; Calls = @(); Head = (Invoke-CheckedOutput git @('rev-parse', 'HEAD')); Branch = (Invoke-CheckedOutput git @('branch','--show-current')); Base = $script:weeklyTestBase; Body = ''; Merged = $false }
    Write-Fixture $env:GITHUB_PUBLIC_CLI_TEST_STATE ($state | ConvertTo-Json -Depth 12)
}

try {
    $null = New-Item -ItemType Directory -Path $repository
    Copy-Item -LiteralPath (Join-Path $projectDir 'scripts') -Destination $repository -Recurse
    $cli = Join-Path $repository "scripts/$cliName"
    $env:GITHUB_PUBLIC_TEST_PWSH = $pwsh
    $env:GITHUB_PUBLIC_TEST_CLI = $cli
    $env:PATH = ''
    foreach ($repeat in 1..2) {
        foreach ($shared in Get-ChildItem -LiteralPath (Join-Path $repository 'scripts/shared') -Filter '*.ps1') { . $shared.FullName }
    }
    Assert-Equal $env:PATH '' 'Loading shared scripts must not change PATH or require tools'
    Assert-Equal (Get-Location).Path $originalLocation 'Loading shared scripts must not change cwd'
    foreach ($options in @(@('help'), @('pr_flow', '-Help'), @('test', '-Help'), @('weekly_flow', '-Help'))) { $null = Invoke-TestCli $options }
    foreach ($options in @(@('unknown'), @('pr_flow', '-Unknown'), @('pr_flow', '-MergeType', 'invalid'), @('test', '-Unknown'))) { $null = Invoke-TestCli $options 1 }
    $env:PATH = $originalPath
    $flutterShared = Join-Path $repository 'scripts/shared/flutter_shared_script.ps1'
    if (Test-Path -LiteralPath $flutterShared) {
        . $flutterShared
        Assert-Throws { Invoke-FlutterRepositoryChecks -FlutterSdk (Join-Path $temporaryRoot 'missing-sdk') } 'Missing Flutter artifact'
    }
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $repository 'scripts') -Filter '*.ps1' -Recurse) {
        $tokens = $null; $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        Assert-Equal $errors.Count 0 "Parse $($file.Name)"
    }
    $echo = Join-Path $temporaryRoot 'echo.ps1'
    Write-Fixture $echo '[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); $args | ConvertTo-Json -Compress'
    $newline = [char]10
    $echoed = (Invoke-CheckedOutput $pwsh @('-NoProfile', '-File', $echo, 'space [literal]', 'acentos ç', '$(literal)', ("line1"+$newline+"line2"))) | ConvertFrom-Json
    Assert-Equal ($echoed -join '|') ('space [literal]|acentos ç|$(literal)|line1'+$newline+'line2') 'Native argument preservation'
    Assert-Throws { Invoke-CheckedOutput $pwsh @('-NoProfile', '-Command', 'exit 7') } 'exit 7'
    Assert-Throws { Invoke-CheckedOutput $pwsh @('-NoProfile', '-Command', 'Start-Sleep -Seconds 10') -TimeoutSeconds 1 } 'timed out'

    $globalConfig = Join-Path $temporaryRoot 'empty-gitconfig'
    Write-Fixture $globalConfig ''
    $env:GIT_CONFIG_GLOBAL = $globalConfig
    $env:GIT_CONFIG_NOSYSTEM = '1'
    $null = Invoke-CheckedOutput git @('init', '--bare', $remote)
    $null = Invoke-CheckedOutput git @('init', '-b', 'main', $repository)
    Push-Location -LiteralPath $repository
    try {
        foreach ($pair in @(@('user.name', 'github CLI fixture'), @('user.email', 'cli@example.invalid'), @('commit.gpgsign', 'false'), @('core.autocrlf', 'false'), @('core.quotePath', 'false'), @('core.hooksPath', (Join-Path $temporaryRoot 'no-hooks')))) {
            $null = Invoke-CheckedOutput git @('config', $pair[0], $pair[1])
        }
        foreach ($name in @('selected.txt', 'staged.txt', 'old.txt')) { Write-Fixture (Join-Path $repository $name) 'initial' }
        $null = Invoke-CheckedOutput git @('add', '-A')
        $null = Invoke-CheckedOutput git @('commit', '-m', 'Synthetic fixture baseline')
        $null = Invoke-CheckedOutput git @('remote', 'add', 'origin', $remote)
        $null = Invoke-CheckedOutput git @('push', '-u', 'origin', 'main')
        $null = Invoke-CheckedOutput git @('push', 'origin', 'main:release/2026-12-04')
        $mainHead = Invoke-CheckedOutput git @('rev-parse', 'main')
        Assert-GitRepositoryRoot
        $nested = Join-Path $repository 'nested-directory'
        $null = New-Item -ItemType Directory -Path $nested
        Push-Location -LiteralPath $nested
        try { Assert-Throws { Assert-GitRepositoryRoot } 'repository root' } finally { Pop-Location }
        $branch = 'test/contract'
        $commitOptions = @('pr_flow', '-Branch', $branch, '-CommitMessage', 'Selected changes', '-SkipLocalChecks')
        foreach ($options in @(
            @('pr_flow', '-Branch', 'main', '-CommitMessage', 'blocked'),
            @('pr_flow', '-Branch', 'hotfix/check', '-BranchMergeFor', 'main', '-MergeType', 'merge', '-ValidationMode', 'local'),
            @('pr_flow', '-Branch', 'test/task', '-BranchMergeFor', 'release/2026-12-04', '-MergeType', 'squash', '-SkipLocalChecks'),
            @('pr_flow', '-Branch', 'main', '-Base', 'another', '-CommitMessage', 'blocked'),
            @('pr_flow', '-Branch', $branch, '-PrTitle', 'incomplete'),
            @('pr_flow', '-Branch', $branch, '-Files', 'selected.txt'),
            @('pr_flow', '-Branch', $branch, '-AllowEmptyCommit'),
            @('pr_flow', '-Branch', $branch, '-CommitMessage', 'blocked', '-BranchMergeFor', 'main'),
            @('pr_flow', '-Branch', $branch, '-MergeType', 'squash', '-Base', 'other', '-BranchMergeFor', 'main'),
            @('pr_flow', '-Branch', $branch, '-MergeType', 'merge', '-Draft', '-PrTitle', 'title', '-PrBody', 'body')
        )) {
            $null = Invoke-TestCli $options 1
            Assert-Equal (Invoke-CheckedOutput git @('rev-parse', 'HEAD')) $mainHead 'Invalid combination changes HEAD'
        }

        Write-Fixture (Join-Path $repository 'selected.txt') 'selected change'
        Write-Fixture (Join-Path $repository 'staged.txt') 'foreign staged change'
        Write-Fixture (Join-Path $repository 'space [1].txt') 'literal bracket file'
        Write-Fixture (Join-Path $repository 'acentos ç.txt') 'unicode file'
        $null = Invoke-CheckedOutput git @('add', '--', 'staged.txt')
        $staging = Invoke-CheckedOutput git @('diff', '--cached', '--binary')
        # Explicit alias reproduces /var vs /private/var on macOS; a junction works without symlink privileges on Windows.
        $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
        $null = New-Item -ItemType $linkType -Path $repositoryAlias -Target $repository
        $null = Invoke-TestCli ($commitOptions + @('-Files', 'selected.txt', 'space [1].txt', 'acentos ç.txt')) -Alias
        Assert-Equal (Test-Path -LiteralPath (Join-Path $repository '.git')) $true 'Alias keeps its target repository intact'
        $null = Invoke-TestCli ($commitOptions + @('-Files', 'selected.txt', 'space [1].txt', 'acentos ç.txt')) -Profile
        Assert-Equal (Invoke-CheckedOutput git @('branch', '--show-current')) $branch 'Work branch'
        Assert-Throws { Submit-RepositoryCommit -Message 'Must not commit' -Files @('selected.txt') -ExpectedBranch 'different-branch' } 'Work branch changed'
        Assert-Equal (Invoke-CheckedOutput git @('rev-parse', 'main')) $mainHead 'Main must stay unchanged'
        Assert-Equal (Invoke-CheckedOutput git @('diff', '--cached', '--binary')) $staging 'Foreign staging preserved'
        $committed = Invoke-CheckedOutput git @('diff-tree', '--no-commit-id', '--name-only', '-r', 'HEAD')
        Assert-Equal (@($committed -split $newline).Count) 3 'Selected file count'
        $head = Invoke-CheckedOutput git @('rev-parse', 'HEAD')
        $null = Invoke-TestCli ($commitOptions + @('-Files', 'selected.txt'))
        Assert-Equal (Invoke-CheckedOutput git @('rev-parse', 'HEAD')) $head 'No implicit empty commit'
        $null = Invoke-TestCli ($commitOptions + @('-Files', 'selected.txt', '-AllowEmptyCommit'))
        Assert-Equal (Invoke-CheckedOutput git @('diff-tree', '--no-commit-id', '--name-only', '-r', 'HEAD')) '' 'Explicit empty commit excludes unrelated index'
        Assert-Equal (Invoke-CheckedOutput git @('diff', '--cached', '--binary')) $staging 'Empty commit preserves foreign staging'

        $null = Invoke-CheckedOutput git @('mv', '--', 'old.txt', 'renamed.txt')
        $head = Invoke-CheckedOutput git @('rev-parse', 'HEAD')
        $null = Invoke-TestCli ($commitOptions + @('-Files', 'renamed.txt')) 1
        Assert-Equal (Invoke-CheckedOutput git @('rev-parse', 'HEAD')) $head 'Partial rename rejected'
        $null = Invoke-TestCli ($commitOptions + @('-Files', 'old.txt', 'renamed.txt'))
        Assert-Equal (Invoke-CheckedOutput git @('show', 'HEAD:renamed.txt')) 'initial' 'Rename committed'
        Remove-Item -LiteralPath (Join-Path $repository 'selected.txt')
        $null = Invoke-TestCli ($commitOptions + @('-Files', 'selected.txt'))
        $deleted = Invoke-RepositoryProcess git @('cat-file', '-e', 'HEAD:selected.txt') -AllowedExitCodes @(0, 128)
        Assert-Equal $deleted.ExitCode 128 'Deletion committed'
        Assert-Equal (Invoke-CheckedOutput git @('diff', '--cached', '--binary')) $staging 'Removal preserves foreign staging'
        foreach ($path in @('../outside.txt', 'scripts', 'missing.txt', '*.txt', '.git/config')) { $null = Invoke-TestCli ($commitOptions + @('-Files', $path)) 1 }
        $null = Invoke-TestCli ($commitOptions + @('-Files', 'staged.txt', '-Typo')) 1
        $null = Invoke-TestCli $commitOptions
        Assert-Equal (Invoke-CheckedOutput git @('status', '--porcelain')) '' 'Default commit includes all changes'

        $null = Invoke-CheckedOutput git @('push', 'origin', 'HEAD:refs/heads/test/remote')
        $null = Invoke-TestCli @('pr_flow', '-Branch', 'test/remote', '-CommitMessage', 'No changes', '-SkipLocalChecks')
        Assert-Equal (Invoke-CheckedOutput git @('rev-parse', '--abbrev-ref', '@{u}')) 'origin/test/remote' 'Remote branch reused'
        $null = Invoke-CheckedOutput git @('branch', 'origin-local')
        $null = Invoke-TestCli @('pr_flow', '-Branch', 'test/local-origin', '-BranchOrigin', 'origin-local', '-CommitMessage', 'No changes', '-SkipLocalChecks')
        Assert-Equal (Invoke-CheckedOutput git @('rev-parse', 'HEAD')) (Invoke-CheckedOutput git @('rev-parse', 'origin-local')) 'Local origin'
        $null = Invoke-CheckedOutput git @('push', 'origin', 'HEAD:refs/heads/origin-remote')
        $null = Invoke-TestCli @('pr_flow', '-Branch', 'test/remote-origin', '-BranchOrigin', 'origin-remote', '-CommitMessage', 'No changes', '-SkipLocalChecks')
        Assert-Equal (Invoke-CheckedOutput git @('rev-parse', 'HEAD')) (Invoke-CheckedOutput git @('rev-parse', 'origin/origin-remote')) 'Remote origin'

        $fakeBin = Join-Path $temporaryRoot 'fake-bin'
        $null = New-Item -ItemType Directory -Path $fakeBin
        $fakeGh = Join-Path $fakeBin $(if ($IsWindows) { 'gh.ps1' } else { 'gh' })
        Write-Fixture $fakeGh @'
#!/usr/bin/env pwsh
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$ErrorActionPreference = 'Stop'
$arguments = @($args)
$state = Get-Content -LiteralPath $env:GITHUB_PUBLIC_CLI_TEST_STATE -Raw | ConvertFrom-Json -AsHashtable
$state.Calls = @($state.Calls) + ,@($arguments)
function Save-State { [IO.File]::WriteAllText($env:GITHUB_PUBLIC_CLI_TEST_STATE, ($state | ConvertTo-Json -Depth 16), [Text.UTF8Encoding]::new($false)) }
function Emit($Value) { Save-State; $Value | ConvertTo-Json -Depth 12 -Compress }
if ($arguments[0] -eq 'auth') { Save-State; exit 0 }
if ($arguments[0] -eq 'repo') { Save-State; 'github/synthetic'; exit 0 }
switch ($arguments[1]) {
    'list' {
        if ($arguments -contains '--head' -and $arguments[[array]::IndexOf($arguments,'--head')+1] -like 'release/*' -and $arguments[[array]::IndexOf($arguments,'--base')+1] -eq 'main') {
            Save-State
            if ($state.Mode -eq 'frozen') { '[{"number":99}]' } else { '[]' }
            exit 0
        }
        Save-State
        if ($state.Mode -eq 'multiple') { '[{"number":7},{"number":8}]' }
        elseif ($state.Exists) { '[{"number":7}]' } else { '[]' }
    }
    'create' {
        $state.Exists = $true
        $body = $arguments[[array]::IndexOf($arguments, '--body-file') + 1]
        $state.Body = [IO.File]::ReadAllText($body)
        $state.BodyPath = $body
        Save-State
        'https://example.invalid/pull/7'
    }
    'edit' {
        $body = $arguments[[array]::IndexOf($arguments, '--body-file') + 1]
        $state.Body = [IO.File]::ReadAllText($body)
        $state.BodyPath = $body
        Save-State
    }
    'view' {
        $head = if ($state.Mode -eq 'changed') { 'different-head' } else { $state.Head }
        Emit @{ headRefOid=$head; headRefName=$(if($state.Mode -eq 'wrong-branch'){'other'}else{$state.Branch}); baseRefName=$(if($state.Mode -eq 'wrong-base'){'other'}else{$state.Base}); baseRefOid=(& git rev-parse ('origin/'+$state.Base)); body=$state.Body; mergeable=$(if($state.Mode -eq 'conflict'){'CONFLICTING'}else{'MERGEABLE'}); mergeStateStatus=$(if($state.Mode -eq 'behind'){'BEHIND'}else{'CLEAN'}); reviewDecision=$(if($state.Mode -eq 'review'){'REVIEW_REQUIRED'}else{''}); isDraft=($state.Mode -eq 'draft'); state=$(if($state.Mode -eq 'closed'){'CLOSED'}elseif($state.Merged -and $state.Mode -ne 'queued'){'MERGED'}else{'OPEN'}); mergeCommit=@{oid=$state.MergeCommit} }
    }
    'checks' {
        if ($state.Mode -eq 'error') { Save-State; [Console]::Error.WriteLine('synthetic gh failure'); exit 2 }
        if ($state.Mode -eq 'empty') { Save-State; '[]'; exit 0 }
        $bucket = switch ($state.Mode) { 'pending' { 'pending' }; 'fail' { 'fail' }; 'cancel' { 'cancel' }; 'skip' { 'skipping' }; default { 'pass' } }
        Save-State
        $names = @('documentation')
        if ($state.Mode -eq 'partial') { $names = @('application (3.12.1)') }
        $checks = @($names | ForEach-Object { @{ name = $_; bucket = $bucket; link = 'https://example.invalid/check' } })
        ConvertTo-Json -InputObject $checks -Compress
        if ($bucket -eq 'pending') { exit 8 }
        if ($bucket -in @('fail', 'cancel')) { exit 1 }
    }
    'merge' { $state.Merged = $true; Save-State }
    default { throw 'Unexpected fake gh operation' }
}
'@
        if (-not $IsWindows) { $null = Invoke-CheckedOutput chmod @('+x', $fakeGh) }
        $env:PATH = $fakeBin + [IO.Path]::PathSeparator + $originalPath
        $env:GITHUB_PUBLIC_CLI_TEST_STATE = Join-Path $temporaryRoot 'github-state.json'
        Assert-Equal (Get-Command gh).Source $fakeGh 'GitHub stub must shadow any real gh'

        $null = Invoke-CheckedOutput git @('switch', '-c', 'hotfix/synthetic')
        $activeBranch = Invoke-CheckedOutput git @('branch', '--show-current')
        $script:weeklyTestBase = 'main'
        $body = "Synthetic PR"+$newline+$newline+'Unicode: ç; literal: $() and `backticks`'
        Set-State 'pass' $false
        $null = Invoke-TestCli @('pr_flow', '-Branch', $activeBranch, '-PrTitle', 'Synthetic title', '-PrBody', $body, '-Base', 'main', '-SkipLocalChecks')
        $state = Get-State
        Assert-Equal $state.Body $body 'Multiline body survives native and dispatcher boundaries'
        Assert-Equal (Test-Path -LiteralPath $state.BodyPath) $false 'Temporary body removed'
        $null = Invoke-TestCli @('pr_flow', '-Branch', $activeBranch, '-PrTitle', 'Synthetic title', '-PrBody', $body, '-Base', 'main', '-SkipLocalChecks')
        $state = Get-State
        Assert-Equal @($state.Calls | Where-Object { $_[0] -eq 'pr' -and $_[1] -eq 'create' }).Count 1 'PR reuse'
        Assert-Equal @($state.Calls | Where-Object { $_[0] -eq 'pr' -and $_[1] -eq 'merge' }).Count 0 'No implicit merge'

        $merge = @('pr_flow', '-Branch', $activeBranch, '-MergeType', 'squash', '-BranchMergeFor', 'main', '-KeepBranch', '-SkipLocalChecks', '-ChecksTimeoutSeconds', '8', '-ChecksPollSeconds', '1')
        Set-State
        $null = Invoke-TestCli $merge
        $state = Get-State
        Assert-Equal @($state.Calls | Where-Object { $_[0] -eq 'pr' -and $_[1] -eq 'merge' }).Count 1 'Explicit merge dispatched only to fake gh'
        Assert-Equal (Invoke-CheckedOutput git @('rev-parse', 'main')) $mainHead 'Test never performs a real merge'
        foreach ($mode in @('empty', 'partial', 'pending', 'fail', 'cancel', 'skip', 'changed', 'conflict', 'behind', 'review', 'draft', 'error', 'multiple')) {
            Set-State $mode
            $failure = Invoke-TestCli $merge 1
            if ($mode -eq 'fail') {
                Assert-Equal ($failure.Error.Contains('documentation [fail]')) $true 'Failed check name is actionable'
                Assert-Equal ($failure.Error.Contains('https://example.invalid/check')) $true 'Failed check link is reported'
            }
            $state = Get-State
            Assert-Equal @($state.Calls | Where-Object { $_[0] -eq 'pr' -and $_[1] -eq 'merge' }).Count 0 "Merge blocked for $mode"
        }
        Set-State 'queued'
        $null = Invoke-TestCli $merge 1
        Assert-Equal (Invoke-CheckedOutput git @('branch', '--show-current')) $activeBranch 'Unconfirmed merge retains branch'

        $localFlow = Join-Path $repository 'scripts/flows/test_flow_script.ps1'
        $savedFlow = Get-Content -LiteralPath $localFlow -Raw
        Add-Content -LiteralPath (Join-Path $repository '.git/info/exclude') -Value '/.runtime/'
        Write-Fixture $localFlow @'
#requires -Version 7.0
param([switch]$Integration, [switch]$StartTestDatabase)
if ($env:GITHUB_PUBLIC_LOCAL_TEST_FAIL -eq '1') { throw 'Local validation failed' }
[IO.File]::WriteAllText((Join-Path (Get-Location) '.git/local-validation-call'), "$Integration/$StartTestDatabase")
'@
        $null = Invoke-CheckedOutput git @('add', '--all')
        $null = Invoke-CheckedOutput git @('commit', '-m', 'Prepare isolated local validation fixture')
        $script:weeklyTestBase = 'release/2026-12-04'
        Set-State 'empty'
        $localMerge = @('pr_flow', '-Branch', $activeBranch, '-MergeType', 'squash', '-KeepBranch', '-ValidationMode', 'local')
        $null = Invoke-TestCli $localMerge
        $state = Get-State
        Assert-Equal @($state.Calls | Where-Object { $_[1] -eq 'checks' }).Count 0 'Local mode never reports remote checks as passed'
        Assert-Equal @($state.Calls | Where-Object { $_[1] -eq 'merge' }).Count 1 'Local mode still requires explicit merge'
        $evidencePath = Join-Path $repository ('.runtime/pr-flow/' + $state.Head + '.json')
        $evidence = Get-Content -LiteralPath $evidencePath -Raw | ConvertFrom-Json
        Assert-Equal $evidence.head $state.Head 'Evidence binds to the validated commit'
        Assert-Equal $evidence.remoteCi 'NOT_VALIDATED' 'Remote limitation is explicit'
        $null = Invoke-TestCli ($localMerge + @('-SkipLocalChecks')) 1
        $null = Invoke-TestCli ($localMerge + @('-CommitMessage', 'Unvalidated commit')) 1
        foreach ($mode in @('changed', 'conflict', 'behind', 'review', 'draft', 'frozen')) {
            Set-State $mode
            $null = Invoke-TestCli $localMerge 1
            Assert-Equal @((Get-State).Calls | Where-Object { $_[1] -eq 'merge' }).Count 0 "Local merge blocked for $mode"
        }
        Set-State 'empty'
        $env:GITHUB_PUBLIC_LOCAL_TEST_FAIL = '1'
        try { $null = Invoke-TestCli $localMerge 1 } finally { $env:GITHUB_PUBLIC_LOCAL_TEST_FAIL = $null }
        Assert-Equal @((Get-State).Calls | Where-Object { $_[1] -eq 'merge' }).Count 0 'Failed local gate blocks merge'
        Write-Fixture (Join-Path $repository 'dirty.txt') 'Uncommitted'
        $null = Invoke-TestCli $localMerge 1
        Remove-Item -LiteralPath (Join-Path $repository 'dirty.txt')
        Write-Fixture $localFlow $savedFlow


        $null = New-Item -ItemType Directory -Path (Join-Path $repository 'tests') -Force
        Write-Fixture (Join-Path $repository 'tests/test_cli.ps1') "throw 'Injected local check failure'"
        $head = Invoke-CheckedOutput git @('rev-parse', 'HEAD')
        $null = Invoke-TestCli @('pr_flow', '-Branch', $activeBranch, '-CommitMessage', 'Must not commit') 1
        Assert-Equal (Invoke-CheckedOutput git @('rev-parse', 'HEAD')) $head 'Local failure prevents commit'
        Assert-Equal (Get-Location).Path $repository 'cwd restored after failures'
    } finally {
        Pop-Location
    }
    Assert-Equal (Get-Location).Path $originalLocation 'Caller cwd restored'
    $cleanupFixture = Join-Path $temporaryRoot '.hidden-readonly'
    Write-Fixture $cleanupFixture 'owned cleanup fixture'
    if ($IsWindows) { [IO.File]::SetAttributes($cleanupFixture, [IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::ReadOnly) }
    Write-Output "CLI contracts: $script:assertions assertions passed; Git remotes local and GitHub fully simulated."
} finally {
    $env:PATH = $originalPath
    $env:GIT_CONFIG_GLOBAL = $originalGlobal
    $env:GIT_CONFIG_NOSYSTEM = $originalNoSystem
    $env:GITHUB_PUBLIC_CLI_TEST_STATE = $originalState
    $env:GITHUB_PUBLIC_TEST_PWSH = $originalTestPwsh
    $env:GITHUB_PUBLIC_TEST_CLI = $originalTestCli
    if (Test-Path -LiteralPath $repositoryAlias) {
        $link = Get-Item -LiteralPath $repositoryAlias -Force
        if (-not ($link.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Fixture alias cleanup refused a regular directory.' }
        Remove-Item -LiteralPath $repositoryAlias -Force
    }
    Remove-OwnedTemporaryDirectory -Path $temporaryRoot -Parent $temporaryParent
}
