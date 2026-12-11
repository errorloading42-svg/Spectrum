# Removes Spectrum (run from Settings > Apps > Installed apps > Spectrum > Uninstall).
# Asks whether to also delete your library and playtime history in %APPDATA%\Spectrum.
param([switch]$Quiet, [switch]$FromTemp, [string]$InstallDir)
$ErrorActionPreference = 'SilentlyContinue'
if (-not $InstallDir) { $InstallDir = $PSScriptRoot }

# Re-run from %TEMP% so the install folder (which holds this script) can be deleted.
if (-not $FromTemp) {
  $tmp = Join-Path $env:TEMP 'spectrum-uninstall.ps1'
  Copy-Item -LiteralPath $PSCommandPath -Destination $tmp -Force
  $a = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$tmp`" -FromTemp -InstallDir `"$InstallDir`""
  if ($Quiet) { $a += ' -Quiet' }
  Start-Process powershell.exe -ArgumentList $a -WindowStyle Hidden
  exit
}

Add-Type -AssemblyName System.Windows.Forms
if (-not $Quiet) {
  $r = [System.Windows.Forms.MessageBox]::Show("Uninstall Spectrum?", 'Spectrum', 'YesNo', 'Question')
  if ($r -ne 'Yes') { exit }
}

# stop it if running
Get-Process Spectrum -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$InstallDir*" } | Stop-Process -Force
foreach ($p in Get-CimInstance Win32_Process -Filter "Name='powershell.exe'") {
  if ($p.CommandLine -and $p.CommandLine -match 'spectrum\.ps1') { Stop-Process -Id $p.ProcessId -Force }
}
foreach ($p in Get-CimInstance Win32_Process -Filter "Name='msedge.exe'") {
  if ($p.CommandLine -and $p.CommandLine -match 'Spectrum\\window') { Stop-Process -Id $p.ProcessId -Force }
}
Start-Sleep -Seconds 1

Remove-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath('Programs')) 'Spectrum') -Recurse -Force
$desk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Spectrum.lnk'
if (Test-Path -LiteralPath $desk) { $t = (New-Object -ComObject WScript.Shell).CreateShortcut($desk).TargetPath; if ($t -like "$InstallDir*") { Remove-Item -LiteralPath $desk -Force } }
Remove-Item -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Spectrum' -Recurse -Force
if ($InstallDir -match '\\Programs\\Spectrum\\?$') { Remove-Item -LiteralPath $InstallDir -Recurse -Force }

$data = Join-Path $env:APPDATA 'Spectrum'
if (-not $Quiet -and (Test-Path -LiteralPath $data)) {
  $r = [System.Windows.Forms.MessageBox]::Show("Spectrum was removed.`n`nAlso delete your library, playtime history and settings?`n($data)`n`nChoose No to keep them for a future reinstall.", 'Spectrum', 'YesNo', 'Question', 'Button2')
  if ($r -eq 'Yes') { Remove-Item -LiteralPath $data -Recurse -Force }
}
Remove-Item -LiteralPath $PSCommandPath -Force
