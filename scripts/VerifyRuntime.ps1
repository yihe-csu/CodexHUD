$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Add-Type @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class HudProcessSnapshot {
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  struct Entry { public uint size, usage, id; public UIntPtr heap; public uint module, threads, parent; public int priority; public uint flags; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=260)] public string name; }
  public sealed class Record { public uint Id, Parent; public string Name; }
  [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr CreateToolhelp32Snapshot(uint flags,uint id);
  [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern bool Process32FirstW(IntPtr h,ref Entry e);
  [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern bool Process32NextW(IntPtr h,ref Entry e);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  public static Record[] Read() {
    var result=new List<Record>(); var h=CreateToolhelp32Snapshot(2,0);
    if(h==new IntPtr(-1))throw new Exception("Process snapshot unavailable");
    try {var e=new Entry {size=(uint)Marshal.SizeOf(typeof(Entry))}; if(Process32FirstW(h,ref e)) do {result.Add(new Record {Id=e.id,Parent=e.parent,Name=e.name});}while(Process32NextW(h,ref e));}
    finally {CloseHandle(h);} return result.ToArray();
  }
}
'@
$env:CODEXHUD_STATE_DIR=Join-Path $root 'artifacts\runtime-verify'
[void][IO.Directory]::CreateDirectory($env:CODEXHUD_STATE_DIR)
$exe=Join-Path $root 'app\CodexHUD.exe'
$panel=Start-Process -FilePath $exe -WorkingDirectory $root -WindowStyle Hidden -PassThru
try {
    Start-Sleep -Seconds 9
    if($panel.HasExited){throw "Host exited early: $($panel.ExitCode)"}
    $processes=[HudProcessSnapshot]::Read()
    $children=@($processes|Where-Object {$_.Parent -eq $panel.Id})
    $descendants=@($children)
    foreach($child in $children){$descendants+=@($processes|Where-Object {$_.Parent -eq $child.Id})}
    if(@($children|Where-Object {$_.Name -eq 'powershell.exe'}).Count -ne 1){throw 'Expected one WPF UI child'}
    $ids=@($descendants|ForEach-Object {$_.Id})
    Stop-Process -Id $panel.Id -Force
    Start-Sleep -Seconds 2
    if(@($ids|Where-Object {Get-Process -Id $_ -ErrorAction SilentlyContinue}).Count){throw 'Host crash left orphan descendants'}
    Write-Output ("PASS: crash cleaned "+$ids.Count+" owned processes.")
} finally {if(-not $panel.HasExited){Stop-Process -Id $panel.Id -Force}}
$probe=Start-Process -FilePath $exe -ArgumentList '--probe' -WorkingDirectory $root -WindowStyle Hidden -PassThru
if(-not $probe.WaitForExit(25000)){Stop-Process -Id $probe.Id -Force;throw 'Probe did not shut down'}
if($probe.ExitCode -ne 0){throw "Probe failed: $($probe.ExitCode)"}
$data=Get-Content -LiteralPath (Join-Path $env:CODEXHUD_STATE_DIR 'panel-state.json') -Raw -Encoding UTF8|ConvertFrom-Json
if(-not $data.ok -or -not $data.dataAvailable){throw 'Live quota/local sources unavailable'}
if($null -eq $data.totalCostUsd -or $data.totalTokens -ne $data.accountTokens -or ($data.totalInput+$data.totalCache+$data.totalOutput) -ne $data.accountTokens){throw 'Pricing/account scope invariant failed'}
Write-Output ("PASS: live RPC, local statistics, normal shutdown. Account="+$data.accountTokens+"; local="+$data.totalTokens)
