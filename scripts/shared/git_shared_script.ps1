#requires -Version 7.0

function Assert-GitRepositoryRoot {
    [CmdletBinding()]
    param()
    # Git resolves physical paths on macOS; its prefix identifies root vs nested cwd without comparing aliases.
    $prefix = Invoke-CheckedOutput git @('rev-parse', '--show-prefix')
    if ($prefix) { throw 'CLI must belong to the repository root, not to a nested or external directory.' }
}

function Resolve-GitCommitFiles {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProjectDir, [Parameter(Mandatory)][string[]]$Files)
    if ($Files.Count -eq 0) { throw '-Files must contain at least one file.' }
    foreach ($file in $Files) {
        if ([string]::IsNullOrWhiteSpace($file) -or [IO.Path]::IsPathRooted($file)) {
            throw '-Files requires individual repository-relative literal paths.'
        }
        $absolute = [IO.Path]::GetFullPath((Join-Path $ProjectDir $file))
        $relative = [IO.Path]::GetRelativePath($ProjectDir, $absolute).Replace('\', '/')
        if ($relative -eq '.' -or $relative -eq '..' -or $relative.StartsWith('../') -or $relative -match '(^|/)\.git(/|$)') {
            throw "Invalid commit path: $file"
        }
        if (Test-Path -LiteralPath $absolute -PathType Container) { throw "-Files does not accept directories: $file" }
        $ancestor = $absolute
        while ($ancestor -and $ancestor -ne $ProjectDir) {
            if ((Test-Path -LiteralPath $ancestor) -and ((Get-Item -LiteralPath $ancestor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Commit path traverses a reparse point: $file"
            }
            $ancestor = Split-Path -Parent $ancestor
        }
        $tracked = Invoke-CheckedOutput git @('--literal-pathspecs', 'ls-files', '--cached', '--', $relative)
        if (-not (Test-Path -LiteralPath $absolute) -and -not $tracked) {
            $atHead = Invoke-RepositoryProcess git @('cat-file', '-e', "HEAD:$relative") -AllowedExitCodes @(0, 128)
            if ($atHead.ExitCode -ne 0) { throw "Commit path does not exist and is not tracked: $file" }
        }
        $relative
    }
}

function Assert-GitRenameSelection {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Files)
    $result = Invoke-RepositoryProcess git @('diff', '--name-status', '-z', '--find-renames', 'HEAD', '--')
    $parts = $result.Output.Split([char]0)
    for ($index = 0; $index -lt $parts.Count -and $parts[$index];) {
        $status = $parts[$index++]
        $first = $parts[$index++]
        if ($status.StartsWith('R') -or $status.StartsWith('C')) {
            $second = $parts[$index++]
            if (($first -cin $Files) -xor ($second -cin $Files)) {
                throw "Select both rename paths with -Files: '$first' and '$second'."
            }
        }
    }
}

function Set-RepositoryWorkBranch {
    [CmdletBinding()]
    param([string]$Branch, [string]$BranchOrigin, [string]$Base)
    $current = Invoke-CheckedOutput git @('branch', '--show-current')
    if ($current -eq $Branch) { return }
    $local = Invoke-CheckedOutput git @('branch', '--list', $Branch)
    if ($local) {
        $null = Invoke-CheckedOutput git @('switch', $Branch)
        return
    }
    $remote = Invoke-CheckedOutput git @('branch', '--remotes', '--list', "origin/$Branch")
    if ($remote) {
        $null = Invoke-CheckedOutput git @('switch', '--track', '-c', $Branch, "origin/$Branch")
        return
    }
    $origin = $BranchOrigin
    if (-not $origin) {
        $remoteBase = Invoke-CheckedOutput git @('branch', '--remotes', '--list', "origin/$Base")
        $origin = if ($remoteBase) { "origin/$Base" } else { 'HEAD' }
    } else {
        $exists = Invoke-RepositoryProcess git @('rev-parse', '--verify', "$origin^{commit}") -AllowedExitCodes @(0, 128)
        if ($exists.ExitCode -ne 0) {
            $origin = "origin/$BranchOrigin"
            $null = Invoke-CheckedOutput git @('rev-parse', '--verify', "$origin^{commit}")
        }
    }
    $null = Invoke-CheckedOutput git @('switch', '-c', $Branch, $origin)
}

function Submit-RepositoryCommit {
    [CmdletBinding()]
    param([string]$Message, [string[]]$Files, [switch]$AllowEmpty, [string]$ExpectedBranch)
    $current = Invoke-CheckedOutput git @('branch', '--show-current')
    if ($current -eq 'main' -or $current -ne $ExpectedBranch) { throw 'Work branch changed before commit; operation stopped.' }
    $scoped = $Files.Count -gt 0
    $statusArgs = @('status', '--porcelain', '--untracked-files=all')
    if ($scoped) { $statusArgs = @('--literal-pathspecs') + $statusArgs + @('--') + $Files }
    $status = Invoke-CheckedOutput git $statusArgs
    if ($status -and $Message) {
        if ($scoped) {
            $stageFiles = @($Files | Where-Object {
                (Test-Path -LiteralPath $_) -or (Invoke-CheckedOutput git @('--literal-pathspecs', 'ls-files', '--cached', '--', $_))
            })
            if ($stageFiles.Count -gt 0) { $null = Invoke-CheckedOutput git (@('--literal-pathspecs', 'add', '-A', '--') + $stageFiles) }
            $null = Invoke-CheckedOutput git (@('--literal-pathspecs', 'commit', '--only', '-m', $Message, '--') + $Files)
        } else {
            $null = Invoke-CheckedOutput git @('add', '-A')
            $null = Invoke-CheckedOutput git @('commit', '-m', $Message)
        }
    } elseif ($AllowEmpty) {
        # --only also prevents unrelated staged paths entering an empty commit.
        $null = Invoke-CheckedOutput git @('commit', '--only', '--allow-empty', '-m', $Message)
    } elseif ($status -and -not $Message) {
        Write-Host 'No commit requested; existing local changes will remain outside the PR.'
    } else {
        Write-Host 'No new changes in the selected scope; no empty commit created.'
    }
}

function Remove-MergedRepositoryBranch {
    [CmdletBinding()]
    param([string]$Branch, [string]$Base, [string]$Head)
    $status = Invoke-CheckedOutput git @('status', '--porcelain', '--untracked-files=all')
    if ($status) {
        Write-Warning 'Merged remotely; local changes exist, so local and remote work branches were retained.'
        return
    }
    $localHead = Invoke-CheckedOutput git @('rev-parse', "refs/heads/$Branch")
    if ($localHead -ne $Head) { throw 'Work branch moved after CI; cleanup stopped.' }
    $null = Invoke-CheckedOutput git @('switch', $Base)
    $null = Invoke-CheckedOutput git @('pull', '--ff-only', 'origin', $Base)
    $remoteHead = Invoke-CheckedOutput git @('ls-remote', '--heads', 'origin', "refs/heads/$Branch")
    if ($remoteHead -and ($remoteHead -split '\s+')[0] -ne $Head) { throw 'Remote work branch moved; cleanup stopped.' }
    if ($remoteHead) { $null = Invoke-CheckedOutput git @('push', ('--force-with-lease=refs/heads/' + $Branch + ':' + $Head), 'origin', (':refs/heads/' + $Branch)) }
    $null = Invoke-CheckedOutput git @('branch', '-D', $Branch)
}
