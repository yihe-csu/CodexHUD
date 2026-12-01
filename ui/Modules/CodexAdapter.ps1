# GravityHUD visual contract adapted to official Codex account data and the local numeric ledger.
function Read-PanelState {
    $reader = $null
    try {
        $stream = [System.IO.FileStream]::new($statePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
            ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
        $reader = [System.IO.StreamReader]::new($stream)
        return $reader.ReadToEnd()
    } catch { return '' } finally { if ($reader) { $reader.Dispose() } }
}

function Test-StartupEnabled {
    try {
        $task=Get-ScheduledTask -TaskName ('CodexHUD - '+$env:USERNAME) -ErrorAction SilentlyContinue
        return ($null -ne $task -and $task.State -ne 'Disabled')
    } catch {return $false}
}
function Set-StartupEnabled([bool]$enable) {
    try {
        if ($enable) {
            $args='-NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $installRoot 'Manage-Hud.ps1')+'" -Action Install'
            $proc=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $args -WindowStyle Hidden -Wait -PassThru
        } else { Disable-ScheduledTask -TaskName ('CodexHUD - '+$env:USERNAME) -ErrorAction Stop | Out-Null }
    } catch {}
    $menuStartup.IsChecked=Test-StartupEnabled
}

. (Join-Path $scriptDir 'Modules\Money.ps1')
. (Join-Path $scriptDir 'Modules\EstimateUi.ps1')
