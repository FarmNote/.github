#requires -Version 7.0
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0)][ValidateSet('help', 'weekly_flow', 'pr_flow', 'pr-flow', 'test')][string]$Command = 'help',
    [switch]$Help
)
dynamicparam {
    $targets = @{ weekly_flow = 'flows/weekly_flow_script.ps1'; pr_flow = 'flows/pr_flow_script.ps1'; 'pr-flow' = 'flows/pr_flow_script.ps1'; test = 'flows/test_flow_script.ps1' }
    $parameters = [Management.Automation.RuntimeDefinedParameterDictionary]::new()
    if ($targets.ContainsKey($Command)) {
        $target = Get-Command (Join-Path $PSScriptRoot $targets[$Command])
        foreach ($parameter in $target.Parameters.Values) {
            if ($parameter.Name -in [Management.Automation.PSCmdlet]::CommonParameters -or $parameter.Name -eq 'Help') { continue }
            $attributes = [Collections.ObjectModel.Collection[Attribute]]::new()
            $attributes.Add([Management.Automation.ParameterAttribute]::new())
            foreach ($attribute in $parameter.Attributes) {
                if ($attribute -is [Management.Automation.ValidateArgumentsAttribute] -or $attribute -is [Management.Automation.AliasAttribute]) { $attributes.Add($attribute) }
            }
            $parameters.Add($parameter.Name, [Management.Automation.RuntimeDefinedParameter]::new($parameter.Name, $parameter.ParameterType, $attributes))
        }
        if ($Command -in @('pr_flow', 'pr-flow')) {
            $attributes = [Collections.ObjectModel.Collection[Attribute]]::new()
            $remaining = [Management.Automation.ParameterAttribute]::new()
            $remaining.ValueFromRemainingArguments = $true
            $remaining.DontShow = $true
            $attributes.Add($remaining)
            $parameters.Add('RemainingFiles', [Management.Automation.RuntimeDefinedParameter]::new('RemainingFiles', [string[]], $attributes))
        }
    }
    $parameters
}
end {
    $ErrorActionPreference = 'Stop'
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    try {
        if ($Command -eq 'help') {
            Write-Output 'github repository CLI (PowerShell 7): weekly_flow, pr_flow, test. Use <command> -Help for options.'
            return
        }
        if ($Help) {
            Get-Help (Join-Path $PSScriptRoot $targets[$Command]) -Detailed
            return
        }
        $forward = @{}
        foreach ($key in $PSBoundParameters.Keys) {
            if ($parameters.ContainsKey($key) -and $key -ne 'RemainingFiles') { $forward[$key] = $PSBoundParameters[$key] }
        }
        if ($PSBoundParameters.ContainsKey('RemainingFiles')) {
            $rest = @($PSBoundParameters['RemainingFiles'])
            if (-not $forward.ContainsKey('Files') -or @($rest | Where-Object { $_.StartsWith('-') }).Count -gt 0) {
                throw 'Unexpected argument or option. Check parameter names; -Files accepts only literal file paths.'
            }
            $forward['Files'] = @($forward['Files']) + $rest
        }
        & (Join-Path $PSScriptRoot $targets[$Command]) @forward
    } catch {
        [Console]::Error.WriteLine("github CLI failed: $($_.Exception.Message)")
        exit 1
    }
}
