$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = Get-Content -LiteralPath (Join-Path $root 'vendor\GravityHUD\overlay.ps1') -Raw -Encoding UTF8
$source = $source.Replace('Google Antigravity', 'OpenAI Codex').Replace('Antigravity', 'Codex').Replace('GravityHUD', 'CodexHUD')
$source = $source.Replace('$m = [Math]::Floor($secs / 60)', '$m = [int][Math]::Floor($secs / 60)')
$source = [regex]::Replace($source, '(?ms)^# Replace any existing overlay instance.*?^\} catch \{\}\r?\n', '# Singleton ownership is managed by CodexHUD.exe.' + "`r`n")
$source = $source.Replace('#Requires -Version 5.1', @'
#Requires -Version 5.1
param([string]$PreviewDirectory = '', [string]$PreviewState = '')
$ErrorActionPreference = 'Stop'
'@)
$source = $source.Replace('$fetchScript = Join-Path $scriptDir "fetch-state.mjs"', @'
$installRoot = if ($env:CODEXHUD_INSTALL_ROOT) { $env:CODEXHUD_INSTALL_ROOT } else { Split-Path -Parent $scriptDir }
$stateRoot = if ($env:CODEXHUD_STATE_DIR) { $env:CODEXHUD_STATE_DIR } else { Join-Path $env:LOCALAPPDATA 'CodexHUD' }
[void][System.IO.Directory]::CreateDirectory($stateRoot)
$statePath = Join-Path $stateRoot 'panel-state.json'
'@)
$source = $source.Replace('$configPath = Join-Path $scriptDir "overlay-config.json"', '$configPath = Join-Path $stateRoot "preferences.json"')
$source = $source.Replace('$defaultOffsetTop = -1.0', '$defaultOffsetTop = -6.0')
$native = [regex]::Match($source, '(?s)Add-Type @"\r?\n(using System;.*?)\r?\n"@')
if (-not $native.Success) { throw 'Upstream native interop block not found' }
$nativeText = $native.Groups[1].Value
$nativeText = $nativeText.Replace('p.ProcessName == "Codex"', 'IsCodexProcess(pid)')
$helper = @'
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool QueryFullProcessImageName(IntPtr process, uint flags, System.Text.StringBuilder path, ref uint size);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW", ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr SetOwner64(IntPtr child, int index, IntPtr owner);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongW", ExactSpelling = true, SetLastError = true)]
    private static extern int SetOwner32(IntPtr child, int index, int owner);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr window, uint command);
    public static bool TrySetOwner(IntPtr child, IntPtr owner) {
        if (!IsWindow(child) || !IsWindow(owner)) return false;
        if (IntPtr.Size == 8) SetOwner64(child, GWL_HWNDPARENT, owner);
        else SetOwner32(child, GWL_HWNDPARENT, owner.ToInt32());
        return GetWindow(child, 4) == owner;
    }
    public static bool IsCodexProcess(uint pid) {
        IntPtr handle = OpenProcess(0x1000, false, pid);
        if (handle == IntPtr.Zero) return false;
        try {
            uint size = 4096; var path = new System.Text.StringBuilder((int)size);
            if (!QueryFullProcessImageName(handle, 0, path, ref size)) return false;
            string value = path.ToString(); string name = System.IO.Path.GetFileName(value);
            return (name.Equals("ChatGPT.exe", StringComparison.OrdinalIgnoreCase) && value.IndexOf("\\WindowsApps\\OpenAI.Codex_", StringComparison.OrdinalIgnoreCase) >= 0)
                || (name.Equals("Codex.exe", StringComparison.OrdinalIgnoreCase) && value.IndexOf("\\OpenAI\\Codex", StringComparison.OrdinalIgnoreCase) >= 0);
        } finally { CloseHandle(handle); }
    }
'@
$nativeText = $nativeText.Replace('    public static IntPtr FindCodexWindow()', $helper + "`r`n    public static IntPtr FindCodexWindow()")
Set-Content -LiteralPath (Join-Path $root 'ui\Native\WindowInterop.cs') -Value $nativeText -Encoding UTF8
$source = $source.Replace($native.Value, 'Add-Type -Path (Join-Path $scriptDir "Native\WindowInterop.cs")')
$source = [regex]::Replace($source, '\[OverlayNative\]::SetOwner\(\$script:overlayHwnd, \$script:targetHwnd\)\s*\$script:ownedHwnd = \$script:targetHwnd', 'if ([OverlayNative]::TrySetOwner($script:overlayHwnd, $script:targetHwnd)) { $script:ownedHwnd = $script:targetHwnd }')
$source = $source.Replace('$proc.ProcessName -eq "Codex"', '[OverlayNative]::IsCodexProcess([uint32]$fgPid)')
$xaml = [regex]::Match($source, '(?s)\[xml\]\$xaml = @"\r?\n(.*?)\r?\n"@')
if (-not $xaml.Success) { throw 'Upstream XAML not found' }
$view = $xaml.Groups[1].Value.Replace('<Border x:Name="MainPill"', '<Border x:Name="MainPill" MinWidth="360" Height="32"')
$view = $view.Replace('Padding="11,4,12,4"', 'Padding="11,0,12,0"').Replace('Margin="0,0,0,2.5"', 'Margin="0"')
$view = $view.Replace('Visibility="Collapsed" Height="30"', 'Visibility="Collapsed" Height="28"')
$view = $view.Replace('<!-- Model Group 1: Gemini -->', '<!-- Model Group 1: Primary Codex Pool -->').Replace('Text="Gemini Models"', 'Text="Codex"')
$view = $view.Replace('<!-- Model Group 2: Claude &amp; GPT -->', '<!-- Model Group 2: Secondary Pool -->').Replace('<!-- Model Group 2: Claude & GPT -->', '<!-- Model Group 2: Secondary Pool -->').Replace('Text="Claude and GPT models"', 'Text="Secondary Pool"')
$view = $view.Replace('简体中文 (CNY ¥)', '简体中文').Replace('繁體中文 (TWD NT$)', '繁體中文').Replace('English (USD $)', 'English (US)').Replace('English (EUR €)', 'English (EU)').Replace('日本語 (JPY ¥)', '日本語').Replace('한국어 (KRW ₩)', '한국어')
Set-Content -LiteralPath (Join-Path $root 'ui\Views\MainWindow.xaml') -Value $view -Encoding UTF8
$source = $source.Replace($xaml.Value, '[xml]$xaml = Get-Content -LiteralPath (Join-Path $scriptDir "Views\MainWindow.xaml") -Raw -Encoding UTF8')
# The Codex provider writes atomic JSON; the UI never launches an account request per animation/poll.
$source = [regex]::Replace($source, '(?ms)^function Get-TranscriptSignature \{.*?^\}', @'
function Get-TranscriptSignature {
    try { $info = New-Object System.IO.FileInfo($statePath); if ($info.Exists) { return "$($info.Length):$($info.LastWriteTimeUtc.Ticks)" } } catch {}
    return ''
}
'@)
$source = [regex]::Replace($source, '(?ms)^function Start-DataFetch \{.*?^\}', @'
function Start-DataFetch {
    param([switch]$Force)
    if ($Force) { try { [System.IO.File]::WriteAllText((Join-Path $stateRoot 'refresh.request'), 'refresh') } catch {} }
    $script:lastTranscriptSig = Get-TranscriptSignature
    $script:lastFetchUtc = [DateTime]::UtcNow
    $json = Read-PanelState
    if ($json) { Apply-StateJson $json }
}
'@)
$source = $source.Replace('$v = if ($null -ne $d.totalTokens) { [double]$d.totalTokens } else { 0.0 }', '$v = if ($null -ne $d.accountTokens) { [double]$d.accountTokens } else { 0.0 }')
$source = $source.Replace('$raw = Format-Tokens $v' + "`r`n    } elseif (" + '$cfg.tokenView -eq "costToday")', '$raw = if ($null -ne $d.todayTokens) { Format-Tokens $v } else { "--" }' + "`r`n    } elseif (" + '$cfg.tokenView -eq "costToday")')
$source = $source.Replace('$raw = if ($v -gt 0) { Format-Tokens $v } else { "--" }', '$raw = if ($null -ne $d.accountTokens) { Format-Tokens $v } else { "--" }')
$source = $source.Replace('if ($sumParts -le 0 -and $tAll -gt 0) { $tCache = $tAll; $sumParts = $tAll }', '# Unknown breakdown is never assigned to cache.')
$source = $source.Replace('if ($tAll -gt 0) { Format-CompactCenter $tAll } else { "--" }', 'if ($d.dataAvailable) { Format-CompactCenter $tAll } else { "--" }')
$source = $source.Replace('$sparkCalloutTxt.Text = if ($v -gt 0) { "$($item.date) · $(Format-Tokens $v) · $(Format-Currency $u)" } else { "$($item.date) · 0" }', '$sparkCalloutTxt.Text = Format-PanelDayCallout $item')
$source = $source.Replace('    Update-WorkModeFromState $d', '    Apply-CodexStateLabels $d' + "`r`n    Update-WorkModeFromState " + '$d')
$source = $source.Replace('$lastStatePath = Join-Path $scriptDir "last-state.json"', '$lastStatePath = $statePath')
$source = $source.Replace('# Apply language, theme & preload cached state immediately before ShowDialog', @'
. (Join-Path $scriptDir 'Modules\CodexAdapter.ps1')
if ($PreviewDirectory) {
    . (Join-Path $scriptDir 'Modules\RenderPreview.ps1')
    Invoke-PanelPreview -Output $PreviewDirectory -StateFile $PreviewState
    return
}
# Apply language, theme & preload cached state immediately before ShowDialog
'@)
$source = $source.Replace('$menuExit.Add_Click({' + "`r`n    " + '$window.Close()', '$menuExit.Add_Click({' + "`r`n    " + 'try { [System.IO.File]::WriteAllText((Join-Path $installRoot "local-state\paused"), "Paused by user") } catch {}' + "`r`n    " + '$window.Close()')
$source = $source.Replace('$script:brainDir = Join-Path $env:USERPROFILE ".gemini\antigravity\brain"', '$script:brainDir = $stateRoot')
$source = $source.Replace('$script:finalElapsedSec = $elapsed', '$script:finalElapsedSec = if ($null -ne $ct.elapsedSeconds) { [int]$ct.elapsedSeconds } else { $elapsed }')
$source = $source.Replace('return if ($l.dec -eq 0) { "$($l.currSym)0" } else { "$($l.currSym)0.00" }', 'if ($l.dec -eq 0) { return "$($l.currSym)0" } else { return "$($l.currSym)0.00" }')
$source = [regex]::Replace($source, '(?m)\$workCostTxt\.Text\s*=\s*Format-Currency ([^\r\n]+)', '$workCostTxt.Text = if ($script:lastTurnObj -and $null -ne $script:lastTurnObj.costUsd) { Format-Currency $1 } else { "--" }')
[System.IO.File]::WriteAllText((Join-Path $root 'ui\GravityShell.ps1'), $source, [System.Text.UTF8Encoding]::new($true))
foreach($module in Get-ChildItem -LiteralPath (Join-Path $root 'ui\Modules') -Filter '*.ps1') {
    $text=[System.IO.File]::ReadAllText($module.FullName)
    [System.IO.File]::WriteAllText($module.FullName,$text,[System.Text.UTF8Encoding]::new($true))
}
$errors = $null; $tokens = $null
[void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'ui\GravityShell.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
Write-Output 'Imported GravityHUD WPF shell, XAML, and native interop with Codex adapter hooks.'
