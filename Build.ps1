param([string]$DotnetPath='dotnet',[switch]$Offline,[string]$PackageCache='')
$ErrorActionPreference='Stop'
$root=$PSScriptRoot
$env:DOTNET_CLI_TELEMETRY_OPTOUT='1'
$env:DOTNET_NOLOGO='1'
$options=@('-p:UseSharedCompilation=false')
if($PackageCache){$env:NUGET_PACKAGES=$PackageCache}
if($Offline){if(-not $PackageCache){throw 'Offline build requires -PackageCache'};$options+=@('-p:NuGetAudit=false',('-p:RestoreSources='+$PackageCache))}
& $DotnetPath run --project (Join-Path $root 'tests\CodexHUD.Tests\CodexHUD.Tests.csproj') -c Release @options
if($LASTEXITCODE -ne 0){throw 'Tests failed'}
& $DotnetPath publish (Join-Path $root 'src\CodexHUD.Host\CodexHUD.Host.csproj') -c Release -r win-x64 --self-contained true -o (Join-Path $root 'app') @options
if($LASTEXITCODE -ne 0){throw 'Publish failed'}
foreach($script in Get-ChildItem -LiteralPath (Join-Path $root 'ui') -Filter '*.ps1' -Recurse){
    $errors=$null;$tokens=$null
    [void][System.Management.Automation.Language.Parser]::ParseFile($script.FullName,[ref]$tokens,[ref]$errors)
    if($errors.Count){throw ($errors|Out-String)}
}
Write-Output 'Build and checks passed. Launch start_overlay.vbs.'
