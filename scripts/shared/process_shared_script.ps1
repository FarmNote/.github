#requires -Version 7.0

function Invoke-RepositoryProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Command,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = (Get-Location).Path,
        [ValidateRange(1, 7200)][int]$TimeoutSeconds = 300,
        [int[]]$AllowedExitCodes = @(0)
    )
    $tool = Get-Command $Command -CommandType Application, ExternalScript -ErrorAction Stop | Select-Object -First 1
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.WorkingDirectory = $WorkingDirectory
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $start.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    if ($tool.CommandType -eq 'ExternalScript') {
        $start.FileName = (Get-Process -Id $PID).Path
        foreach ($value in @('-NoProfile', '-NonInteractive', '-File', $tool.Source)) { $start.ArgumentList.Add($value) }
    } else {
        $start.FileName = $tool.Source
    }
    foreach ($value in $Arguments) { $start.ArgumentList.Add($value) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    try {
        if (-not $process.Start()) { throw "Could not start $Command." }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            $process.Kill($true)
            $process.WaitForExit()
            throw "$Command timed out after $TimeoutSeconds seconds."
        }
        $output = $stdout.GetAwaiter().GetResult()
        $errorText = $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -notin $AllowedExitCodes) {
            $diagnostic = ($errorText + $output).Trim()
            if ($diagnostic.Length -gt 2500) { $diagnostic = $diagnostic.Substring($diagnostic.Length - 2500) }
            throw "$Command failed (exit $($process.ExitCode)). $diagnostic"
        }
        [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $output; Error = $errorText }
    } finally {
        $process.Dispose()
    }
}

function Invoke-CheckedOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Command,
        [string[]]$Arguments = @(),
        [ValidateRange(1, 7200)][int]$TimeoutSeconds = 300
    )
    (Invoke-RepositoryProcess -Command $Command -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds).Output.TrimEnd()
}

function Invoke-RepositoryCheck {
    [CmdletBinding()]
    param([string]$Command, [string[]]$Arguments, [int]$TimeoutSeconds = 900)
    $result = Invoke-RepositoryProcess -Command $Command -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds
    $lines = @((($result.Output + $result.Error).Trim() -split '\r?\n') | Select-Object -Last 8)
    $lines | Write-Host
}

function Remove-OwnedTemporaryDirectory {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Parent)
    $fullParent = [IO.Path]::GetFullPath($Parent).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    $fullPath = [IO.Path]::GetFullPath($Path)
    if (-not $fullPath.StartsWith($fullParent, [StringComparison]::Ordinal) -or $fullPath -eq $fullParent.TrimEnd([IO.Path]::DirectorySeparatorChar)) {
        throw 'Temporary cleanup target is outside its owned parent.'
    }
    if (Test-Path -LiteralPath $fullPath) {
        $item = Get-Item -LiteralPath $fullPath -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Temporary cleanup refuses a reparse point.' }
        $links = @(Get-ChildItem -LiteralPath $fullPath -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint })
        if ($links.Count -gt 0) { throw 'Temporary cleanup refuses nested reparse points.' }
        Remove-Item -LiteralPath $fullPath -Recurse -Force -ErrorAction Stop
    }
}
