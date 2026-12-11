# Installs Spectrum for the current user (no admin needed):
#   %LOCALAPPDATA%\Programs\Spectrum  - app files + Spectrum.exe
#   Start menu + desktop shortcuts, and an entry in Settings > Apps > Installed apps (with Uninstall).
# Your library, playtime and settings stay in %APPDATA%\Spectrum and are kept across reinstalls.
param([switch]$NoDesktopShortcut, [switch]$NoLaunch)
$ErrorActionPreference = 'Stop'
$src  = $PSScriptRoot
$dest = Join-Path $env:LOCALAPPDATA 'Programs\Spectrum'
$version = '1.2.0'

Write-Host "Building Spectrum.exe..."
& (Join-Path $src 'installer\Build.ps1')
$out = Join-Path $src 'installer\out'

# stop a running copy so its files can be replaced (the library is saved on every change)
foreach ($p in Get-CimInstance Win32_Process -Filter "Name='powershell.exe'") {
  if ($p.CommandLine -and $p.CommandLine -match 'spectrum\.ps1' -and $p.ProcessId -ne $PID) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
}
Get-Process Spectrum -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dest\*" } | Stop-Process -Force -ErrorAction SilentlyContinue
foreach ($p in Get-CimInstance Win32_Process -Filter "Name='msedge.exe'") {
  if ($p.CommandLine -and $p.CommandLine -match 'Spectrum\\window') { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
}
# wait until nothing runs from the install folder any more (files stay locked until then)
for ($i = 0; $i -lt 40; $i++) {
  # only look at Spectrum's own processes: reading .Path opens a handle, and anti-cheat flags handles to games
  if (-not (Get-Process -Name Spectrum -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dest\*" })) { break }
  Get-Process -Name Spectrum -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dest\*" } | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 250
}

Write-Host "Installing to $dest"
if (Test-Path -LiteralPath (Join-Path $dest 'ui')) { Remove-Item -LiteralPath (Join-Path $dest 'ui') -Recurse -Force }
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item -LiteralPath (Join-Path $src 'spectrum.ps1'), (Join-Path $src 'tools.ps1'), (Join-Path $src 'metadata.ps1'), (Join-Path $src 'README.md') -Destination $dest -Force
Copy-Item -LiteralPath (Join-Path $src 'ui') -Destination $dest -Recurse -Force
# app + bundled Chromium engine; remove files from older versions (WebView2 SDK)
foreach ($old in 'Microsoft.Web.WebView2.Core.dll', 'Microsoft.Web.WebView2.WinForms.dll', 'WebView2Loader.dll') { Remove-Item -LiteralPath (Join-Path $dest $old) -Force -ErrorAction SilentlyContinue }
Get-ChildItem -LiteralPath $out | Where-Object { $_.Name -ne 'Spectrum-256.png' } | Copy-Item -Destination $dest -Recurse -Force
Copy-Item -LiteralPath (Join-Path $src 'installer\Uninstall.ps1') -Destination $dest -Force
$exe = Join-Path $dest 'Spectrum.exe'
$ico = Join-Path $dest 'Spectrum.ico'

# shortcuts
$sh = New-Object -ComObject WScript.Shell
function New-Shortcut([string]$lnk, [string]$arguments, [string]$desc) {
  $s = $sh.CreateShortcut($lnk)
  $s.TargetPath = $exe; $s.Arguments = $arguments; $s.WorkingDirectory = $dest
  $s.IconLocation = "$ico,0"; $s.Description = $desc; $s.Save()
}
$startDir = Join-Path ([Environment]::GetFolderPath('Programs')) 'Spectrum'
New-Item -ItemType Directory -Force $startDir | Out-Null
New-Shortcut (Join-Path $startDir 'Spectrum.lnk') '' 'Spectrum game launcher'
New-Shortcut (Join-Path $startDir 'Spectrum (with log).lnk') '--log' 'Spectrum with the scan / tracking log visible'
$desk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Spectrum.lnk'
if (-not $NoDesktopShortcut) { New-Shortcut $desk '' 'Spectrum game launcher' }

# Settings > Apps entry
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Spectrum'
New-Item -Path $key -Force | Out-Null
$size = [int]((Get-ChildItem -LiteralPath $dest -Recurse -File | Measure-Object Length -Sum).Sum / 1KB)
$vals = @{
  DisplayName = 'Spectrum'; DisplayVersion = $version; Publisher = 'Spectrum'; DisplayIcon = "$ico,0"
  InstallLocation = $dest; InstallDate = (Get-Date -Format 'yyyyMMdd')
  UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$dest\Uninstall.ps1`""
  QuietUninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$dest\Uninstall.ps1`" -Quiet"
}
foreach ($k in $vals.Keys) { Set-ItemProperty -Path $key -Name $k -Value $vals[$k] }
Set-ItemProperty -Path $key -Name EstimatedSize -Value $size -Type DWord
Set-ItemProperty -Path $key -Name NoModify -Value 1 -Type DWord
Set-ItemProperty -Path $key -Name NoRepair -Value 1 -Type DWord

Write-Host "Spectrum $version installed." -ForegroundColor Green
if (-not $NoLaunch) { Start-Process -FilePath $exe -WorkingDirectory $dest }
