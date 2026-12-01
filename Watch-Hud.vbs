Set fso = CreateObject("Scripting.FileSystemObject")
root = fso.GetParentFolderName(WScript.ScriptFullName)
Set shell = CreateObject("WScript.Shell")
code = shell.Run("powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & root & "\Manage-Hud.ps1"" -Action Ensure", 0, True)
WScript.Quit code
