# Creates a "Spectrum" shortcut on your desktop that starts the launcher without a console window.
$dir = $PSScriptRoot
$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Spectrum.lnk'
$s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$s.TargetPath = "$env:WINDIR\System32\wscript.exe"
$s.Arguments = "`"$dir\Spectrum.vbs`""
$s.WorkingDirectory = $dir
$s.IconLocation = "$env:WINDIR\System32\imageres.dll,186"
$s.Description = 'Spectrum game launcher'
$s.Save()
Write-Host "Shortcut created: $lnk"
