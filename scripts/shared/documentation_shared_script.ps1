#requires -Version 7.0
function Test-RepositoryDocumentation {
    param([string]$ProjectDir)
    $paths=@(Get-ChildItem -LiteralPath (Join-Path $ProjectDir 'docs'),(Join-Path $ProjectDir 'profile') -File -Filter '*.md' -Recurse)
    $checked=0
    foreach($path in $paths){
        $text=[IO.File]::ReadAllText($path.FullName)
        if($text.Contains([char]0xfffd)){throw "Invalid UTF-8 text: $($path.FullName)"}
        $text=[regex]::Replace($text,'(?ms)^\s*(`{3,}|~{3,})[^\n]*\n.*?^\s*\1\s*$','')
        foreach($link in [regex]::Matches($text,'\[[^\]]+\]\(([^)]+)\)')){
            $value=$link.Groups[1].Value.Trim('<','>')
            if($value -match '^[a-zA-Z][a-zA-Z0-9+.-]*:'){continue}
            $parts=$value.Split('#',2)
            $target=if($parts[0]){[IO.Path]::GetFullPath((Join-Path $path.DirectoryName ([Uri]::UnescapeDataString($parts[0]))))}else{$path.FullName}
            if(-not (Test-Path -LiteralPath $target -PathType Leaf)){throw "Broken documentation link: $($path.FullName) -> $value"}
            if($parts.Count -eq 2 -and $parts[1] -and [IO.Path]::GetExtension($target) -eq '.md'){
                $anchors=@([regex]::Matches([IO.File]::ReadAllText($target),'(?m)^#{1,6}\s+(.+?)\s*#*\s*$') | ForEach-Object {
                    ([regex]::Replace($_.Groups[1].Value.ToLowerInvariant(),'[^\w\- ]','')).Replace(' ','-')
                })
                if([Uri]::UnescapeDataString($parts[1]) -notin $anchors){throw "Broken documentation anchor: $($path.FullName) -> $value"}
            }
            $checked++
        }
    }
    foreach($script in Get-ChildItem -LiteralPath (Join-Path $ProjectDir 'scripts'),(Join-Path $ProjectDir 'tests') -Recurse -Filter '*.ps1'){
        $tokens=$null;$errors=$null
        $null=[Management.Automation.Language.Parser]::ParseFile($script.FullName,[ref]$tokens,[ref]$errors)
        if($errors.Count){throw "Invalid script syntax: $($script.FullName)"}
    }
    Write-Output "Documentation: $($paths.Count) Markdown files, $checked local links/anchors and PowerShell syntax passed."
}
