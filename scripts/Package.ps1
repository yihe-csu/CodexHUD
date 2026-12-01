param([switch]$IncludeRuntime)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$kind=if($IncludeRuntime){'windows-x64'}else{'source'}
$output=Join-Path $root 'artifacts'
[void][IO.Directory]::CreateDirectory($output)
$stage=Join-Path $output ('package-'+$kind+'-'+[Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($stage)
$paths=@('src/CodexHUD.Core','src/CodexHUD.Host','tests/CodexHUD.Tests','ui','scripts','docs','vendor/GravityHUD')
foreach($relative in $paths) {
    $source=Join-Path $root $relative
    if(-not (Test-Path -LiteralPath $source)){continue}
    foreach($file in Get-ChildItem -LiteralPath $source -File -Recurse) {
        $tail=$file.FullName.Substring($root.Length+1)
        if($tail -match '(^|[\\/])(bin|obj)([\\/]|$)'){continue}
        $destination=Join-Path $stage $tail
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $destination))
        Copy-Item -LiteralPath $file.FullName -Destination $destination
    }
}
foreach($name in @('.gitignore','.gitattributes','CodexHUD.slnx','Directory.Build.props','Build.ps1','Manage-Hud.ps1','LICENSE','NOTICE.md','overlay-config.example.json','Watch-Hud.vbs','start_overlay.vbs','stop_overlay.vbs')){
    Copy-Item -LiteralPath (Join-Path $root $name) -Destination (Join-Path $stage $name)
}
foreach($name in @('README.md','README_ZH.md')){
    if(Test-Path -LiteralPath (Join-Path $root $name)){
        Copy-Item -LiteralPath (Join-Path $root $name) -Destination (Join-Path $stage $name)
    }
}
if($IncludeRuntime) {
    if(-not (Test-Path -LiteralPath (Join-Path $root 'app/CodexHUD.exe'))){throw 'Run Build.ps1 before packaging runtime'}
    Copy-Item -LiteralPath (Join-Path $root 'app') -Destination (Join-Path $stage 'app') -Recurse
}
$archive=Join-Path $output ('CodexHUD-'+$kind+'.zip')
if(Test-Path -LiteralPath $archive){Remove-Item -LiteralPath $archive -Force}
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $archive -CompressionLevel Optimal
# Compress-Archive excludes hidden dotfiles on some PowerShell versions.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip=[IO.Compression.ZipFile]::Open($archive,[IO.Compression.ZipArchiveMode]::Update)
try {
    foreach($name in @('.gitignore','.gitattributes')){
        if(-not $zip.GetEntry($name)){
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,(Join-Path $root $name),$name)
        }
    }
    if(@($zip.Entries | Where-Object {$_.FullName -match '(?i)(provider-cache|token-ledger|panel-state|exchange-rates\.json|preferences\.json|auth\.json|\.codex/|(^|/)local-state/|(^|/)(bin|obj)/)'}).Count) {
        throw 'Package contains a private/generated state path'
    }
} finally {$zip.Dispose()}
Write-Output $archive
