param([ValidateSet('Start','Ensure','Stop','Status','Install','Uninstall')][string]$Action='Status')
$ErrorActionPreference='Stop'
$taskName='CodexHUD - '+$env:USERNAME
$installRoot=$PSScriptRoot
$exe=Join-Path $installRoot 'app\CodexHUD.exe'
$state=Join-Path $installRoot 'local-state'
[void][System.IO.Directory]::CreateDirectory($state)
$paused=Join-Path $state 'paused'
function Get-OwnPanel {
    @(Get-Process -Name 'CodexHUD' -ErrorAction SilentlyContinue | Where-Object {try{$_.Path -eq $exe}catch{$false}})
}
if($Action -eq 'Status') {
    [pscustomobject]@{Running=@(Get-OwnPanel).Count -gt 0;ProcessIds=@(Get-OwnPanel | ForEach-Object {$_.Id});Paused=(Test-Path -LiteralPath $paused);Executable=$exe;Task=(Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue).State}|ConvertTo-Json
    exit 0
}
if($Action -in @('Stop','Uninstall')) {
    [System.IO.File]::WriteAllText($paused,'Paused by user')
    foreach($proc in @(Get-OwnPanel)) {
        $kill=Start-Process -FilePath "$env:SystemRoot\System32\taskkill.exe" -ArgumentList @('/PID',[string]$proc.Id,'/T','/F') -WindowStyle Hidden -Wait -PassThru
        if($kill.ExitCode -ne 0 -and (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue)){throw 'Unable to stop CodexHUD'}
    }
    if($Action -eq 'Uninstall' -and (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue)){Unregister-ScheduledTask -TaskName $taskName -Confirm:$false}
    exit 0
}
if($Action -eq 'Install') {
    if(-not (Test-Path -LiteralPath $exe)){throw 'Build app/CodexHUD.exe first'}
    $identity=[System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $command=New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\wscript.exe" -Argument ('//B //NoLogo "'+(Join-Path $installRoot 'Watch-Hud.vbs')+'"') -WorkingDirectory $installRoot
    $triggers=@((New-ScheduledTaskTrigger -AtLogOn -User $identity),(New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)))
    $principal=New-ScheduledTaskPrincipal -UserId $identity -LogonType Interactive -RunLevel Limited
    $settings=New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Seconds 45)
    Register-ScheduledTask -TaskName $taskName -Action $command -Trigger $triggers -Principal $principal -Settings $settings -Description 'CodexHUD: current-user silent startup and process watchdog.' -Force | Out-Null
    if(Test-Path -LiteralPath $paused){Remove-Item -LiteralPath $paused -Force}
    Start-ScheduledTask -TaskName $taskName
    exit 0
}
if($Action -eq 'Start') {
    if(Test-Path -LiteralPath $paused){Remove-Item -LiteralPath $paused -Force}
    $task=Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if($task -and $task.State -ne 'Disabled'){Start-ScheduledTask -TaskName $taskName;exit 0}
}
if(Test-Path -LiteralPath $paused){exit 0}
if(@(Get-OwnPanel).Count -gt 0){exit 0}
if(-not (Test-Path -LiteralPath $exe)){throw 'Build app/CodexHUD.exe first'}
$proc=Start-Process -FilePath $exe -WorkingDirectory $installRoot -WindowStyle Hidden -PassThru
Add-Content -LiteralPath (Join-Path $state 'launch.log') -Value ((Get-Date -Format s)+' started CodexHUD PID '+$proc.Id)
