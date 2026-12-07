#requires -Version 7.0
function Test-PublicationText {
    param([string]$Text, [string]$Label)
    if ($Text -match '(?i)(github\.com|raw\.githubusercontent\.com)/[^/\s]+/\.github-private|(?<![a-z])[a-z]:[/\\]|-----BEGIN [^-]*PRIVATE KEY-----|gh[pousr]_[a-z0-9]{20,}') {
        throw "Nonpublic reference or secret in public presentation: $Label"
    }
}
function Test-RepositoryPublication {
    param([string]$ProjectDir)
    foreach ($publicFile in Get-ChildItem -LiteralPath (Join-Path $ProjectDir 'docs'),(Join-Path $ProjectDir 'profile'),(Join-Path $ProjectDir 'assets') -Recurse -File -Filter '*.md') {
        Test-PublicationText -Text ([IO.File]::ReadAllText($publicFile.FullName)) -Label $publicFile.Name
    }
    $files=if (Test-Path -LiteralPath (Join-Path $ProjectDir '.git')) { @(git -C $ProjectDir ls-files) } else { @() }
    foreach ($file in $files) {
        if ($file -match '(^|/)(data|planning|build|node_modules|backups|secrets|\.runtime)/|(^|/)\.env($|\.)|\.(db|sqlite|vhdx|zip|apk|pem|key)$') { throw "Nonpublic or generated tracked path: $file" }
    }
    foreach ($relative in @('profile/README.md','docs/README.md','docs/funcionalidades.md','docs/primeiros-passos.md','docs/suporte.md','docs/identidade-visual.md','assets/brand/SOURCES.md','README.md')) {
        $path=Join-Path $ProjectDir $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing public document: $relative" }
        Test-PublicationText -Text ([IO.File]::ReadAllText($path)) -Label $relative
    }
    $manifest=Get-Content -LiteralPath (Join-Path $ProjectDir 'assets/brand/manifest.json') -Raw | ConvertFrom-Json
    foreach ($entry in $manifest.files.PSObject.Properties) {
        if ($entry.Name -notin @('icon.png','logo-light.png','logo-dark.png')) { throw 'Unapproved public brand asset.' }
        $path=Join-Path $ProjectDir ('assets/brand/'+$entry.Name)
        if ((Get-Item -LiteralPath $path).Length -ne $entry.Value.bytes -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $entry.Value.sha256) { throw 'Public asset integrity mismatch.' }
    }
    Write-Output 'Publication: public presentation boundaries and three original brand assets passed.'
}
