<#
  SPECTRUM tools: Cleaner and Uninstaller.
  Runs inside a background runspace started by spectrum.ps1 (Start-ToolJob), so the UI and playtime tracking never wait on it.
  The runspace gets:  $State  - synchronized hashtable the UI polls (status, progress, result)
                      $P      - job parameters (kind, ids, data dir, Steam path, library games, ...)
  Safety rules (both tools):
    * only ever touch paths built here from known locations, never paths sent by the UI
    * never follow junctions / symlinks; never delete a cleaner root folder itself
    * never touch Windows, Program Files roots, the user profile root, Documents / Saved Games, other programs' folders,
      or Spectrum's own data
#>

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

function Now { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
function Norm([string]$s) { if (-not $s) { return '' }; return ($s.ToLowerInvariant() -replace '[^a-z0-9]', '') }
function Test-Admin {
  try { return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { return $false }
}
function Full([string]$p) { if (-not $p) { return $null }; try { return [IO.Path]::GetFullPath($p.Trim().Trim('"')).TrimEnd('\') } catch { return $null } }
function Under([string]$child, [string]$parent) {   # true if $child is $parent or inside it
  if (-not $child -or -not $parent) { return $false }
  return ($child -eq $parent -or $child.StartsWith($parent + '\', [StringComparison]::OrdinalIgnoreCase))
}

# ---------------------------------------------------------------- protected locations
function Get-ProtectedPaths {
  $l = New-Object System.Collections.ArrayList
  $sf = [Environment+SpecialFolder]
  foreach ($p in @(
      $env:WINDIR, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramData, $env:APPDATA, $env:LOCALAPPDATA,
      (Join-Path (Split-Path -Parent $env:LOCALAPPDATA) 'LocalLow'), $env:USERPROFILE, $env:PUBLIC, $env:TEMP, $env:TMP,
      "$env:ProgramFiles\Common Files", "${env:ProgramFiles(x86)}\Common Files", "$env:ProgramFiles\WindowsApps",
      [Environment]::GetFolderPath($sf::Desktop), [Environment]::GetFolderPath($sf::CommonDesktopDirectory),
      [Environment]::GetFolderPath($sf::MyDocuments), [Environment]::GetFolderPath($sf::Programs),
      [Environment]::GetFolderPath($sf::CommonPrograms), [Environment]::GetFolderPath($sf::StartMenu),
      [Environment]::GetFolderPath($sf::CommonStartMenu), (Join-Path $env:USERPROFILE 'Saved Games'),
      (Join-Path $env:USERPROFILE 'Downloads'), (Join-Path $env:USERPROFILE 'OneDrive'), $P.dataDir, $P.steam,
      $(if ($P.steam) { Join-Path $P.steam 'steamapps' }), $(if ($P.steam) { Join-Path $P.steam 'steamapps\common' }))) {
    $f = Full $p; if ($f) { [void]$l.Add($f) }
  }
  foreach ($d in [IO.DriveInfo]::GetDrives()) { [void]$l.Add($d.RootDirectory.FullName.TrimEnd('\')) }
  return ,$l
}

# A folder we may delete (as a whole) or empty: not protected, not a parent of something protected, not under Windows,
# not Spectrum's data, and at least two levels below a drive root.
function Test-SafeTarget([string]$path, $protected) {
  $f = Full $path; if (-not $f) { return $false }
  if (($f -split '\\').Count -lt 3) { return $false }
  if (Under $f (Full $env:WINDIR)) { return $false }
  # store library roots (any drive): steamapps, steamapps\common, Epic Games, GOG Games, XboxGames, SteamLibrary
  if ($f -match '(?i)\\steamapps(\\common)?$|\\(Epic Games|GOG Games|GOG Galaxy\\Games|XboxGames|SteamLibrary|Steam|Games)$') { return $false }
  if ($P.dataDir -and (Under $f (Full $P.dataDir) -or Under (Full $P.dataDir) $f)) { return $false }
  foreach ($x in $protected) { if ($f -eq $x -or (Under $x $f)) { return $false } }
  foreach ($x in @((Join-Path $env:USERPROFILE 'Documents'), (Join-Path $env:USERPROFILE 'Saved Games'), [Environment]::GetFolderPath('MyDocuments'))) {
    $x = Full $x; if ($x -and (Under $f $x)) { return $false }
  }
  return $true
}

# ---------------------------------------------------------------- folder walking (never follows reparse points)
$ReparseAttr = [IO.FileAttributes]::ReparsePoint
function Get-TreeStats([string]$root, [string]$filter = '*', [int]$olderDays = 0, [switch]$TopOnly) {
  $r = @{ bytes = [int64]0; files = 0 }
  if (-not $root -or -not [IO.Directory]::Exists($root)) { return $r }
  $cut = if ($olderDays -gt 0) { (Get-Date).AddDays(-$olderDays) } else { $null }
  $stack = New-Object System.Collections.Stack; $stack.Push((New-Object IO.DirectoryInfo $root)); $first = $true
  while ($stack.Count) {
    $d = $stack.Pop()
    $flt = if ($first) { $filter } else { '*' }; $first = $false
    try { $items = $d.EnumerateFileSystemInfos($flt) } catch { $r.denied = $true; continue }
    try {
      foreach ($i in $items) {
        if ($i.Attributes -band $ReparseAttr) { continue }
        if ($i -is [IO.DirectoryInfo]) { if (-not $TopOnly) { $stack.Push($i) } }
        elseif (-not $cut -or $i.LastWriteTime -lt $cut) { $r.bytes += $i.Length; $r.files++ }
      }
    } catch { $r.denied = $true }
  }
  return $r
}

# Deletes the contents of $root (not $root itself unless -IncludeRoot). Files in use are skipped and counted.
function Clear-Tree([string]$root, [string]$filter = '*', [int]$olderDays = 0, $log, [switch]$IncludeRoot, [switch]$TopOnly) {
  $r = @{ bytes = [int64]0; files = 0; skipped = 0 }
  if (-not $root -or -not [IO.Directory]::Exists($root)) { return $r }
  $rootInfo = New-Object IO.DirectoryInfo $root
  if ($rootInfo.Attributes -band $ReparseAttr) { return $r }
  $cut = if ($olderDays -gt 0) { (Get-Date).AddDays(-$olderDays) } else { $null }
  # depth-first: files first, then empty folders bottom-up
  $dirs = New-Object System.Collections.ArrayList
  $stack = New-Object System.Collections.Stack; $stack.Push($rootInfo); $first = $true
  while ($stack.Count) {
    $d = $stack.Pop()
    $flt = if ($first) { $filter } else { '*' }; $first = $false
    try { $items = @($d.EnumerateFileSystemInfos($flt)) } catch { $r.skipped++; continue }
    foreach ($i in $items) {
      if ($i.Attributes -band $ReparseAttr) { continue }                       # never follow junctions / symlinks
      if ($i -is [IO.DirectoryInfo]) { if (-not $TopOnly) { [void]$dirs.Add($i); $stack.Push($i) }; continue }
      if ($cut -and $i.LastWriteTime -ge $cut) { continue }
      try {
        $len = $i.Length
        if ($i.Attributes -band [IO.FileAttributes]::ReadOnly) { $i.Attributes = $i.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly) }
        $i.Delete()
        $r.bytes += $len; $r.files++
        if ($log) { $log.WriteLine("deleted  $($i.FullName)  ($len bytes)") }
      } catch { $r.skipped++ }
    }
  }
  for ($k = $dirs.Count - 1; $k -ge 0; $k--) {
    $d = $dirs[$k]
    try { $d.Refresh(); if (-not @($d.EnumerateFileSystemInfos()).Count) { $d.Delete(); if ($log) { $log.WriteLine("removed  $($d.FullName)\") } } } catch {}
  }
  if ($IncludeRoot) {
    try { $rootInfo.Refresh(); if (-not @($rootInfo.EnumerateFileSystemInfos()).Count) { $rootInfo.Delete(); if ($log) { $log.WriteLine("removed  $root\") } } } catch {}
  }
  return $r
}

function Get-SteamLibraries {
  $libs = New-Object System.Collections.ArrayList
  if (-not $P.steam) { return ,$libs }
  [void]$libs.Add($P.steam)
  $vdf = Join-Path $P.steam 'steamapps\libraryfolders.vdf'
  if (Test-Path -LiteralPath $vdf) {
    foreach ($m in [regex]::Matches([IO.File]::ReadAllText($vdf), '"path"\s+"([^"]+)"')) {
      $p = $m.Groups[1].Value -replace '\\\\', '\'
      if ($p -and [IO.Directory]::Exists($p) -and -not ($libs | Where-Object { (Full $_) -eq (Full $p) })) { [void]$libs.Add($p) }
    }
  }
  return ,$libs
}

# ---------------------------------------------------------------- CLEANER: the categories
# Each target: path (folder whose CONTENTS are cleaned), optional filter for its top-level entries, olderDays, topOnly.
function Get-CleanCategories {
  $L = $env:LOCALAPPDATA; $R = $env:APPDATA
  $cats = New-Object System.Collections.ArrayList
  function T([string]$path, [string]$filter = '*', [int]$older = 0, [switch]$TopOnly) { @{ path = $path; filter = $filter; older = $older; topOnly = [bool]$TopOnly } }

  # browsers: only cache folders inside each profile - never cookies, history, passwords or the profiles themselves
  $browser = New-Object System.Collections.ArrayList
  foreach ($ud in "$L\Google\Chrome\User Data", "$L\Microsoft\Edge\User Data", "$L\BraveSoftware\Brave-Browser\User Data", "$L\Vivaldi\User Data", "$L\Opera Software\Opera Stable") {
    if (-not [IO.Directory]::Exists($ud)) { continue }
    foreach ($c in 'ShaderCache', 'GrShaderCache', 'GraphiteDawnCache') { [void]$browser.Add((T (Join-Path $ud $c))) }
    $profiles = @(Get-ChildItem -LiteralPath $ud -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(Default|Profile \d+|Guest Profile)$' })
    if ($ud -like '*Opera Stable') { $profiles = @(Get-Item -LiteralPath $ud) }
    foreach ($pr in $profiles) { foreach ($c in 'Cache', 'Code Cache', 'GPUCache') { [void]$browser.Add((T (Join-Path $pr.FullName $c))) } }
  }
  foreach ($pr in @(Get-ChildItem -LiteralPath "$L\Mozilla\Firefox\Profiles" -Directory -ErrorAction SilentlyContinue)) {
    foreach ($c in 'cache2', 'startupCache') { [void]$browser.Add((T (Join-Path $pr.FullName $c))) }
  }

  $apps = New-Object System.Collections.ArrayList
  foreach ($c in 'Cache', 'Code Cache', 'GPUCache') {
    foreach ($a in "$R\discord", "$R\discordptb", "$R\discordcanary", "$L\Spotify\Browser") { [void]$apps.Add((T (Join-Path $a $c))) }
  }
  [void]$apps.Add((T "$L\Steam\htmlcache"))
  if ($P.steam) { [void]$apps.Add((T (Join-Path $P.steam 'appcache\httpcache'))) }
  [void]$apps.Add((T "$L\EpicGamesLauncher\Saved\webcache"))
  [void]$apps.Add((T "$L\EpicGamesLauncher\Saved\webcache_4430"))
  [void]$apps.Add((T "$L\EpicGamesLauncher\Saved\webcache_4147"))

  $shader = New-Object System.Collections.ArrayList
  foreach ($p in "$L\D3DSCache", "$L\NVIDIA\DXCache", "$L\NVIDIA\GLCache", "$L\NVIDIA Corporation\NV_Cache", "$env:ProgramData\NVIDIA Corporation\NV_Cache",
                 "$L\AMD\DxCache", "$L\AMD\DxcCache", "$L\AMD\GLCache", "$L\AMD\VkCache", "$L\Intel\ShaderCache") { [void]$shader.Add((T $p)) }

  $crash = New-Object System.Collections.ArrayList
  foreach ($p in "$L\CrashDumps", "$L\Microsoft\Windows\WER\ReportArchive", "$L\Microsoft\Windows\WER\ReportQueue",
                 "$env:ProgramData\Microsoft\Windows\WER\ReportArchive", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue") { [void]$crash.Add((T $p)) }

  $steamCache = New-Object System.Collections.ArrayList
  foreach ($lib in (Get-SteamLibraries)) { foreach ($c in 'steamapps\shadercache', 'steamapps\temp') { [void]$steamCache.Add((T (Join-Path $lib $c))) } }
  if ($P.steam) { [void]$steamCache.Add((T (Join-Path $P.steam 'depotcache'))) }

  $logs = New-Object System.Collections.ArrayList
  if ($P.steam) { [void]$logs.Add((T (Join-Path $P.steam 'logs') '*' 7)); [void]$logs.Add((T (Join-Path $P.steam 'dumps') '*' 7)) }
  [void]$logs.Add((T "$env:WINDIR\Logs\CBS" '*.log' 14 -TopOnly))
  [void]$logs.Add((T "$env:WINDIR\Logs\DISM" '*.log' 14 -TopOnly))

  # recycle bin: each drive's $Recycle.Bin\<your SID> (only your own deleted files)
  $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $recycle = New-Object System.Collections.ArrayList
  foreach ($d in [IO.DriveInfo]::GetDrives()) { if ($d.DriveType -eq 'Fixed' -and $d.IsReady) { [void]$recycle.Add((T (Join-Path $d.RootDirectory.FullName "`$Recycle.Bin\$sid"))) } }

  $add = { param($id, $name, $desc, $rec, $admin, $targets, $kind) [void]$cats.Add(@{ id = $id; name = $name; desc = $desc; recommended = $rec; admin = $admin; targets = $targets; kind = $kind }) }
  & $add 'usertemp'  'Temporary files'          'Your Windows temp folder (%TEMP%). Files still in use are skipped.' $true  $false @((T $env:TEMP)) 'tree'
  & $add 'wintemp'   'Windows temp files'       'C:\Windows\Temp. Usually needs administrator rights.' $true 'auto' @((T "$env:WINDIR\Temp")) 'tree'
  & $add 'recycle'   'Recycle Bin'              'Permanently empties the Recycle Bin on every drive.' $true  $false $recycle 'recycle'
  & $add 'thumbs'    'Thumbnail cache'          'Explorer thumbnail databases; Windows rebuilds them as needed.' $true $false @((T "$L\Microsoft\Windows\Explorer" 'thumbcache_*.db' 0 -TopOnly)) 'tree'
  & $add 'browsers'  'Browser caches'           'Cache, Code Cache and GPU cache of Chrome, Edge, Brave, Opera, Vivaldi and Firefox. Never cookies, history or passwords.' $true $false $browser 'tree'
  & $add 'apps'      'App web caches'           'Discord, Spotify, Steam and Epic launcher web caches (htmlcache, httpcache). Not Spotify downloads.' $true $false $apps 'tree'
  & $add 'shaders'   'GPU shader caches'        'DirectX, NVIDIA, AMD and Intel shader caches. Rebuilt automatically; the first launch of a game may stutter briefly.' $true $false $shader 'tree'
  & $add 'crash'     'Crash dumps & error reports' 'Crash dumps and Windows Error Reporting files.' $true $false $crash 'tree'
  & $add 'steamcache' 'Steam shader & download cache' 'Steam shader pre-caches, download temp files and depot cache. Steam re-downloads them when needed.' $false $false $steamCache 'tree'
  & $add 'logs'      'Old log files'            'Steam logs and dumps older than 7 days; Windows CBS/DISM logs older than 14 days (administrator).' $false $false $logs 'tree'
  & $add 'delivery'  'Delivery Optimization cache' 'Windows update files shared with other PCs. Needs administrator rights.' $false $true @((T "$env:WINDIR\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache")) 'tree'
  & $add 'winupdate' 'Windows Update cache'     'Downloaded update files (SoftwareDistribution\Download). Needs administrator rights.' $false $true @((T "$env:WINDIR\SoftwareDistribution\Download")) 'tree'
  & $add 'prefetch'  'Prefetch'                 'App launch traces; Windows rebuilds them, first launches may be slower. Needs administrator rights.' $false $true @((T "$env:WINDIR\Prefetch" '*.pf' 0 -TopOnly)) 'tree'
  return ,$cats
}

# Cleaner roots are fixed above; this is a second guard against anything outside the known cache locations.
function Test-CleanRoot([string]$path) {
  $f = Full $path; if (-not $f) { return $false }
  if (($f -split '\\').Count -lt 3) { return $false }
  if ($P.dataDir -and (Under $f (Full $P.dataDir) -or Under (Full $P.dataDir) $f)) { return $false }
  foreach ($x in @($env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA, $env:ProgramData, $env:WINDIR, $env:ProgramFiles, ${env:ProgramFiles(x86)},
                   [Environment]::GetFolderPath('MyDocuments'), [Environment]::GetFolderPath('Desktop'), (Join-Path $env:USERPROFILE 'Downloads'))) {
    if ($x -and $f -eq (Full $x)) { return $false }
  }
  return $true
}

function Invoke-CleanScan {
  $admin = Test-Admin
  $cats = Get-CleanCategories
  $State.items = New-Object System.Collections.ArrayList
  foreach ($c in $cats) { [void]$State.items.Add(@{ id = $c.id; name = $c.name; desc = $c.desc; recommended = $c.recommended; admin = $c.admin; state = 'pending'; bytes = 0; files = 0 }) }
  $State.admin = $admin
  for ($i = 0; $i -lt $cats.Count; $i++) {
    if ($State.cancel) { break }
    $c = $cats[$i]; $it = $State.items[$i]; $it.state = 'scanning'
    $bytes = [int64]0; $files = 0; $denied = $false
    foreach ($t in $c.targets) {
      if (-not (Test-CleanRoot $t.path)) { continue }
      $s = Get-TreeStats $t.path $t.filter $t.older -TopOnly:$t.topOnly
      $bytes += $s.bytes; $files += $s.files; if ($s.denied) { $denied = $true }
    }
    $it.bytes = $bytes; $it.files = $files
    $it.needsAdmin = (-not $admin) -and ($c.admin -eq $true -or ($c.admin -eq 'auto' -and $denied))
    $it.state = 'done'
  }
  $State.status = 'done'
}

function Invoke-Clean {
  $admin = Test-Admin
  $ids = @($P.ids)
  $all = Get-CleanCategories; $cats = @($all | Where-Object { $ids -contains $_.id })
  $logDir = Join-Path $P.dataDir 'logs'; New-Item -ItemType Directory -Force -Path $logDir | Out-Null
  $logFile = Join-Path $logDir ("cleaner-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))
  $log = New-Object IO.StreamWriter($logFile, $false, (New-Object Text.UTF8Encoding $false))
  $State.progress = @{ done = 0; total = $cats.Count; current = '' }
  $per = New-Object System.Collections.ArrayList
  $tot = @{ bytes = [int64]0; files = 0; skipped = 0 }
  try {
    $log.WriteLine("Spectrum cleaner  $(Get-Date -Format 's')  admin=$admin  categories=$($ids -join ',')")
    foreach ($c in $cats) {
      if ($State.cancel) { break }
      $State.progress.current = $c.name
      $r = @{ id = $c.id; name = $c.name; bytes = [int64]0; files = 0; skipped = 0; note = '' }
      if ($c.admin -eq $true -and -not $admin) { $r.note = 'Needs administrator rights - skipped' }
      elseif ($c.kind -eq 'recycle') {
        $before = [int64]0; $bf = 0
        foreach ($t in $c.targets) { $s = Get-TreeStats $t.path; $before += $s.bytes; $bf += $s.files }
        try { Clear-RecycleBin -Force -ErrorAction Stop } catch { if ("$_" -notmatch 'empty|cannot find') { $log.WriteLine("recycle bin: $_") } }
        $after = [int64]0; foreach ($t in $c.targets) { $after += (Get-TreeStats $t.path).bytes }
        $r.bytes = [Math]::Max(0, $before - $after); $r.files = $bf
        $log.WriteLine("emptied  Recycle Bin  ($($r.bytes) bytes)")
      } else {
        foreach ($t in $c.targets) {
          if (-not (Test-CleanRoot $t.path)) { $log.WriteLine("refused  $($t.path)"); continue }
          $x = Clear-Tree $t.path $t.filter $t.older $log -TopOnly:$t.topOnly
          $r.bytes += $x.bytes; $r.files += $x.files; $r.skipped += $x.skipped
        }
      }
      $log.WriteLine("== $($c.name): freed $($r.bytes) bytes, $($r.files) files, $($r.skipped) skipped $($r.note)")
      $tot.bytes += $r.bytes; $tot.files += $r.files; $tot.skipped += $r.skipped
      [void]$per.Add($r)
      $State.progress.done++
    }
  } finally { $log.WriteLine("TOTAL freed $($tot.bytes) bytes"); $log.Close() }
  $State.result = @{ bytes = $tot.bytes; files = $tot.files; skipped = $tot.skipped; categories = $per; log = $logFile }
  $State.status = 'done'
}

# ---------------------------------------------------------------- UNINSTALLER: installed programs + store games
$UninstKeys = @(
  @{ hive = 'HKLM'; path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' },
  @{ hive = 'HKLM'; path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' },
  @{ hive = 'HKCU'; path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' }
)

function Split-Cmd([string]$cmd) {   # "C:\x\unins000.exe" /SILENT  ->  exe, args
  if (-not $cmd) { return $null }
  $cmd = $cmd.Trim()
  if ($cmd -match '^"([^"]+)"\s*(.*)$') { return @{ exe = $Matches[1]; args = $Matches[2] } }
  $i = $cmd.IndexOf('.exe', [StringComparison]::OrdinalIgnoreCase)
  if ($i -gt 0) { return @{ exe = $cmd.Substring(0, $i + 4); args = $cmd.Substring($i + 4).Trim() } }
  return @{ exe = $cmd; args = '' }
}

function Get-InstalledPrograms {
  $out = New-Object System.Collections.ArrayList
  $seen = @{}
  foreach ($k in $UninstKeys) {
    foreach ($key in @(Get-ChildItem $k.path -ErrorAction SilentlyContinue)) {
      $v = Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue
      if (-not $v -or -not $v.DisplayName) { continue }
      if ($v.SystemComponent -eq 1 -or $v.ParentKeyName -or $v.ReleaseType -match '(?i)update|hotfix') { continue }
      if ([string]$v.DisplayName -match '(?i)^(Security Update|Update for|Hotfix for)\b|\(KB\d+\)') { continue }
      $un = [string]$v.UninstallString; $q = [string]$v.QuietUninstallString
      if (-not $un -and -not $q) { continue }
      $name = ([string]$v.DisplayName).Trim()
      $dedupe = (Norm $name) + '|' + (Norm ([string]$v.DisplayVersion))
      if ($seen.ContainsKey($dedupe)) { continue }; $seen[$dedupe] = 1
      $loc = Full ([string]$v.InstallLocation)
      if (-not $loc -or -not [IO.Directory]::Exists($loc)) {
        $loc = $null
        $ic = Split-Cmd ((([string]$v.DisplayIcon) -split ',')[0])
        foreach ($cand in @($ic.exe, (Split-Cmd $un).exe)) {
          $c = Full $cand
          # not installer caches (Package Cache, Windows\Installer) - those are not the program's folder
          if ($c -and $c -notmatch '(?i)\\(msiexec|rundll32|cmd|steam)\.exe$|\\Package Cache\\|\\Windows\\Installer\\|\\Installer\\\{' -and [IO.File]::Exists($c)) { $loc = Split-Path -Parent $c; break }
        }
      }
      $size = if ($v.EstimatedSize) { [int64]$v.EstimatedSize * 1024 } else { [int64]0 }
      $kind = 'exe'; $steamId = $null
      if ($key.PSChildName -match '^Steam App (\d+)$') { $kind = 'steam'; $steamId = $Matches[1] }
      elseif ($un -match '(?i)msiexec' -and $key.PSChildName -match '^\{[0-9A-F-]+\}$') { $kind = 'msi' }
      $icon = Full ((([string]$v.DisplayIcon) -split ',')[0])
      if ($icon -and ($icon -notmatch '(?i)\.(exe|ico)$' -or -not [IO.File]::Exists($icon))) { $icon = $null }
      [void]$out.Add(@{
        id = "reg:$($k.hive):$($key.PSChildName)"; name = $name; publisher = [string]$v.Publisher; version = [string]$v.DisplayVersion
        size = $size; sizeEstimated = [bool]$v.EstimatedSize; dir = $loc; kind = $kind; regPath = $key.PSPath; hive = $k.hive
        quiet = [bool]$q; icon = $icon; installDate = [string]$v.InstallDate
        steamAppId = $steamId
      })
    }
  }
  return ,$out
}

function Get-UninstallList {
  $State.progress = @{ phase = 'Reading installed programs' }
  $items = Get-InstalledPrograms
  # link library games, and add store games that have no uninstall entry (Steam, Epic, Xbox)
  $byDir = @{}; foreach ($it in $items) { if ($it.dir) { $byDir[$it.dir.ToLowerInvariant()] = $it } }
  foreach ($g in @($P.games)) {
    if (-not $g -or -not $g.id) { continue }
    $dir = Full ([string]$g.dir)
    $hit = $null
    if ($g.source -eq 'steam' -and $g.id -match '^steam-(\d+)$') { $appid = $Matches[1]; $hit = $items | Where-Object { $_.steamAppId -eq $appid } | Select-Object -First 1 }
    if (-not $hit -and $dir) { $hit = $byDir[$dir.ToLowerInvariant()] }
    if ($hit) { $hit.gameId = $g.id; if ($g.source -eq 'steam') { $hit.kind = 'steam'; if (-not $hit.steamAppId -and $g.id -match '^steam-(\d+)$') { $hit.steamAppId = $Matches[1] } }; continue }
    $it = @{ id = "game:$($g.id)"; gameId = $g.id; name = [string]$(if ($g.customName) { $g.customName } else { $g.name }); publisher = [string]$g.publisher
             version = [string]$g.version; size = [int64]0; dir = $dir; kind = $null }
    switch ($g.source) {
      'steam' { if ($g.id -match '^steam-(\d+)$') { $it.kind = 'steam'; $it.steamAppId = $Matches[1] } }
      'epic'  { $it.kind = 'epic' }
      'xbox'  { $it.kind = 'xbox'; $it.package = ($g.id -replace '^xbox-', '') }
      'gog'   { $it.kind = 'gog' }
      default { $it.kind = 'none' }
    }
    [void]$items.Add($it)
  }
  # sizes: folder size where the uninstall entry has none (biggest first is the point of this list)
  $State.progress = @{ phase = 'Measuring install folders'; done = 0; total = $items.Count }
  $protected = Get-ProtectedPaths
  foreach ($it in $items) {
    if ($State.cancel) { break }
    if ((-not $it.size -or $it.kind -in 'steam', 'epic', 'xbox') -and $it.dir -and [IO.Directory]::Exists($it.dir) -and (Test-SafeTarget $it.dir $protected)) {
      $s = Get-TreeStats $it.dir; if ($s.bytes -gt 0) { $it.size = $s.bytes; $it.sizeEstimated = $false }
    }
    $State.progress.done++
  }
  foreach ($it in $items) { $it.canUninstall = ($it.kind -ne 'none') }
  $State.result = @{ items = $items; admin = (Test-Admin) }
  $State.status = 'done'
}

function Find-UninstallItem([string]$id) {
  if ($id -like 'reg:*') { $all = Get-InstalledPrograms; return ($all | Where-Object { $_.id -eq $id } | Select-Object -First 1) }
  if ($id -like 'game:*') {
    $gid = $id.Substring(5); $g = @($P.games) | Where-Object { $_.id -eq $gid } | Select-Object -First 1
    if (-not $g) { return $null }
    $it = @{ id = $id; gameId = $g.id; name = [string]$g.name; publisher = [string]$g.publisher; dir = (Full ([string]$g.dir)); kind = 'none' }
    if ($g.source -eq 'steam' -and $g.id -match '^steam-(\d+)$') { $it.kind = 'steam'; $it.steamAppId = $Matches[1] }
    elseif ($g.source -eq 'epic') { $it.kind = 'epic' }
    elseif ($g.source -eq 'xbox') { $it.kind = 'xbox'; $it.package = ($g.id -replace '^xbox-', '') }
    return $it
  }
  return $null
}

function Test-StillInstalled($it) {
  if ($it.regPath -and (Test-Path -LiteralPath $it.regPath)) { return $true }
  if ($it.kind -eq 'xbox') { return [bool](Get-AppxPackage -Name $it.package -ErrorAction SilentlyContinue) }
  if ($it.kind -eq 'steam' -and $it.steamAppId) {
    foreach ($lib in (Get-SteamLibraries)) { if ([IO.File]::Exists((Join-Path $lib "steamapps\appmanifest_$($it.steamAppId).acf"))) { return $true } }
    return $false
  }
  if ($it.kind -eq 'epic' -and $it.dir) { return [IO.Directory]::Exists($it.dir) }
  return $false
}

$UninstProcPattern = '^(_iu\w*|_un\w*|un_a|au_|unins\d*|uninst\w*|uninstall\w*|.*uninstaller.*|msiexec)$'
function Invoke-Uninstall {
  $it = Find-UninstallItem ([string]$P.id)
  if (-not $it) { throw 'That program is no longer listed as installed.' }
  $State.snapshot = $it
  $State.progress = @{ phase = 'starting'; message = "Starting the uninstaller for $($it.name)" }
  $t0 = Get-Date
  $waitStore = $false
  switch ($it.kind) {
    'steam' { Start-Process "steam://uninstall/$($it.steamAppId)"; $waitStore = $true; $State.progress.message = 'Confirm the uninstall in Steam' }
    'epic'  { Start-Process 'com.epicgames.launcher://library'; $waitStore = $true; $State.progress.message = "Epic Games Launcher opened: click the ... on $($it.name) and choose Uninstall" }
    'xbox'  {
      $pk = Get-AppxPackage -Name $it.package -ErrorAction SilentlyContinue | Select-Object -First 1
      if (-not $pk) { throw 'The Store package was not found.' }
      if ($pk.NonRemovable) { throw 'Windows marks this package as not removable.' }
      $State.progress.message = 'Removing the Store package'
      Remove-AppxPackage -Package $pk.PackageFullName -ErrorAction Stop
    }
    'none'  { throw 'Spectrum does not know how to uninstall this one. Use its own launcher.' }
    default {
      $v = Get-ItemProperty $it.regPath -ErrorAction Stop
      $cmd = if ($v.QuietUninstallString) { [string]$v.QuietUninstallString } else { [string]$v.UninstallString }
      if ($it.kind -eq 'msi' -or $cmd -match '(?i)msiexec') {
        $guid = if ($cmd -match '(\{[0-9A-Fa-f-]{36}\})') { $Matches[1] } else { $null }
        if (-not $guid) { throw 'Could not read the Windows Installer product code.' }
        $sp = @{ exe = "$env:WINDIR\System32\msiexec.exe"; args = "/x $guid" + $(if ($v.QuietUninstallString) { ' /passive' } else { '' }) }
      } else { $sp = Split-Cmd $cmd }
      if (-not $sp.exe) { throw 'This program has no uninstall command.' }
      if ($sp.exe -notmatch '(?i)\\' -and -not (Get-Command $sp.exe -ErrorAction SilentlyContinue)) { throw "Uninstaller not found: $($sp.exe)" }
      if ($sp.exe -match '(?i)\\' -and -not [IO.File]::Exists($sp.exe)) { throw "Uninstaller not found: $($sp.exe)" }
      $State.progress.message = 'Waiting for the uninstaller to finish'
      $proc = if ($sp.args) { Start-Process -FilePath $sp.exe -ArgumentList $sp.args -PassThru -ErrorAction Stop } else { Start-Process -FilePath $sp.exe -PassThru -ErrorAction Stop }
      while (-not $State.cancel) { try { if ($proc.HasExited) { break } } catch { if (-not (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue)) { break } }; Start-Sleep -Milliseconds 500 }
      # many uninstallers (Inno Setup, NSIS) copy themselves to %TEMP% and run from there: wait for those too
      $deadline = (Get-Date).AddMinutes(60)
      while (-not $State.cancel -and (Get-Date) -lt $deadline) {
        $busy = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match $UninstProcPattern })
        if (-not $busy.Count) { break }
        Start-Sleep -Milliseconds 800
      }
    }
  }
  if ($waitStore) {
    $State.progress.phase = 'waiting-store'
    $deadline = (Get-Date).AddMinutes(60)
    while (-not $State.cancel -and -not $State.proceed -and (Get-Date) -lt $deadline -and (Test-StillInstalled $it)) { Start-Sleep -Seconds 2 }
  }
  Start-Sleep -Seconds 2
  $still = Test-StillInstalled $it
  $State.result = @{ removed = (-not $still); item = $it; seconds = [int]((Get-Date) - $t0).TotalSeconds; cancelled = [bool]$State.cancel }
  $State.status = 'done'
}

# ---------------------------------------------------------------- leftovers
$BroadNames = '^(microsoft|windows|google|apple|adobe|intel|amd|nvidia|nvidiacorporation|realtek|asus|steam|valve|epicgames|epic|gog|gogcom|ubisoft|ea|electronicarts|riot|riotgames|battlenet|blizzard|origin|programs|packages|temp|tmp|cache|common|commonfiles|data|games|game|launcher|app|apps|application|software|users|user|local|roaming|locallow|default|system|tools|mozilla|discord|spotify|oracle|java|python|unity|unitytechnologies|epicgameslauncher|crashdumps|connecteddevicesplatform|d3dscache|virtualstore|publishers|comms|squirreltemp|package cache|packagecache|ssh|npm|nuget)$'

function Get-NameKeys($it) {
  $keys = New-Object System.Collections.ArrayList
  $n = [string]$it.name
  foreach ($cand in @($n, ($n -replace '\s*\(.*?\)\s*', ' '), ($n -replace '\s+v?\d+(\.\d+)+.*$', ''), ($n -replace '(?i)\s+(x64|x86|64-bit|32-bit)$', ''),
                      $(if ($it.dir) { Split-Path -Leaf $it.dir }))) {
    $k = Norm $cand
    if ($k.Length -ge 4 -and $k -notmatch $BroadNames -and -not $keys.Contains($k)) { [void]$keys.Add($k) }
  }
  return ,$keys
}

function Get-OtherInstallDirs($it) {
  $l = New-Object System.Collections.ArrayList
  foreach ($o in (Get-InstalledPrograms)) { if ($o.id -ne $it.id -and $o.dir) { [void]$l.Add($o.dir) } }
  foreach ($g in @($P.games)) { if ($g.id -ne $it.gameId -and $g.dir) { $f = Full ([string]$g.dir); if ($f -and $f -ne $it.dir) { [void]$l.Add($f) } } }
  return ,$l
}

function Invoke-LeftoverScan {
  $it = $P['snapshot']
  if (-not $it) { $it = Find-UninstallItem ([string]$P.id) }
  if (-not $it) { throw 'Unknown program.' }
  $protected = Get-ProtectedPaths
  $others = Get-OtherInstallDirs $it
  $keys = Get-NameKeys $it
  $pubKey = Norm ([string]$it.publisher -replace '(?i)[,.]?\s*(inc|llc|ltd|gmbh|corp|corporation|co|s\.?a|limited|software|games|studios?)\.?$', '')
  $found = New-Object System.Collections.ArrayList
  $seen = @{}
  $State.progress = @{ phase = 'Looking for leftovers' }

  $okFolder = {
    param($path)
    $f = Full $path
    if (-not $f -or $seen.ContainsKey($f.ToLowerInvariant())) { return $false }
    if (-not [IO.Directory]::Exists($f)) { return $false }
    if ((New-Object IO.DirectoryInfo $f).Attributes -band $ReparseAttr) { return $false }
    if (-not (Test-SafeTarget $f $protected)) { return $false }
    foreach ($o in $others) { if ($o -and ((Under $o $f) -or (Under $f $o))) { return $false } }   # shared with another program
    return $true
  }
  $addFolder = {
    param($path, $type, $label, $checked, $note)
    $f = Full $path
    $s = Get-TreeStats $f
    $seen[$f.ToLowerInvariant()] = 1
    [void]$found.Add(@{ id = "lf$($found.Count)"; type = $type; path = $f; label = $label; bytes = $s.bytes; files = $s.files; checked = $checked; note = $note })
  }

  # is the install folder shared with another program? then neither it nor shortcuts into it are this program's
  $dirShared = $false
  if ($it.dir) { foreach ($o in $others) { if ($o -and ((Under $o $it.dir) -or (Under $it.dir $o))) { $dirShared = $true } } }
  if ($dirShared) { $leaf = Norm (Split-Path -Leaf $it.dir); if ($leaf -ne (Norm $it.name)) { $keys.Remove($leaf) } }
  # 1) install folder remnant
  if ($it.dir -and (& $okFolder $it.dir)) { & $addFolder $it.dir 'folder' 'Install folder' $true '' }

  # 2) app-data folders whose name matches the program (or <publisher>\<program>)
  $roots = @($env:APPDATA, $env:LOCALAPPDATA, (Join-Path (Split-Path -Parent $env:LOCALAPPDATA) 'LocalLow'), $env:ProgramData) | Where-Object { $_ -and [IO.Directory]::Exists($_) }
  if ($keys.Count) {
    foreach ($r in $roots) {
      foreach ($d in @(Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue)) {
        $dn = Norm $d.Name
        if ($keys -contains $dn) { if (& $okFolder $d.FullName) { & $addFolder $d.FullName 'appdata' "App data ($(Split-Path -Leaf $r))" $false 'May contain saves or settings' }; continue }
        if ($pubKey.Length -ge 3 -and $dn -eq $pubKey) {
          foreach ($s in @(Get-ChildItem -LiteralPath $d.FullName -Directory -ErrorAction SilentlyContinue)) {
            if ($keys -contains (Norm $s.Name) -and (& $okFolder $s.FullName)) { & $addFolder $s.FullName 'appdata' "App data ($(Split-Path -Leaf $r)\$($d.Name))" $false 'May contain saves or settings' }
          }
        }
      }
    }
  }

  # 3) Start menu and desktop shortcuts pointing into the install folder or named after the program
  $sh = New-Object -ComObject WScript.Shell
  $lnkRoots = @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('CommonPrograms'), [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory')) | Where-Object { $_ }
  foreach ($lr in $lnkRoots) {
    foreach ($l in @(Get-ChildItem -LiteralPath $lr -Recurse -Depth 3 -Include *.lnk, *.url -File -ErrorAction SilentlyContinue)) {
      $target = $null
      if ($l.Extension -eq '.lnk') { try { $target = Full ($sh.CreateShortcut($l.FullName).TargetPath) } catch {} }
      $byTarget = (-not $dirShared) -and $it.dir -and $target -and (Under $target $it.dir)
      $byName = $keys -contains (Norm $l.BaseName)
      if ($byName -and $target -and [IO.File]::Exists($target) -and -not ($it.dir -and (Under $target $it.dir))) { $byName = $false }   # named the same but points at something that still exists elsewhere
      if ($byTarget -or $byName) {
        [void]$found.Add(@{ id = "lf$($found.Count)"; type = 'shortcut'; path = $l.FullName; label = $(if ((Under $l.FullName ([Environment]::GetFolderPath('Desktop'))) -or (Under $l.FullName ([Environment]::GetFolderPath('CommonDesktopDirectory')))) { 'Desktop shortcut' } else { 'Start menu shortcut' }); bytes = $l.Length; files = 1; checked = $true; note = '' })
      }
    }
    # Start menu folder named after the program, once it only holds our shortcuts
    foreach ($d in @(Get-ChildItem -LiteralPath $lr -Directory -ErrorAction SilentlyContinue)) {
      if ($keys -contains (Norm $d.Name)) {
        $rest = @(Get-ChildItem -LiteralPath $d.FullName -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $p = $_.FullName; -not ($found | Where-Object { $_.path -eq $p }) })
        if (-not $rest.Count) { [void]$found.Add(@{ id = "lf$($found.Count)"; type = 'menufolder'; path = $d.FullName; label = 'Start menu folder'; bytes = 0; files = 0; checked = $true; note = '' }) }
      }
    }
  }

  # 4) the program's own uninstall registry entry, if it was left behind
  if ($it.regPath -and (Test-Path -LiteralPath $it.regPath) -and -not $P.dryRun) {
    $v = Get-ItemProperty $it.regPath -ErrorAction SilentlyContinue
    $u = Split-Cmd ([string]$(if ($v.UninstallString) { $v.UninstallString } else { $v.QuietUninstallString }))
    $gone = (-not $u -or -not $u.exe -or ($u.exe -match '\\' -and -not [IO.File]::Exists($u.exe))) -and (-not $it.dir -or -not [IO.Directory]::Exists($it.dir))
    if ($gone) { [void]$found.Add(@{ id = "lf$($found.Count)"; type = 'registry'; path = [string]$it.regPath; label = 'Orphaned uninstall entry'; bytes = 0; files = 0; checked = $true; note = $(if ($it.hive -eq 'HKLM') { 'Needs administrator rights' } else { '' }) }) }
  }

  $State.result = @{ item = $it; items = $found; dryRun = [bool]$P.dryRun }
  $State.status = 'done'
}

function Invoke-LeftoverDelete {
  $protected = Get-ProtectedPaths
  $logDir = Join-Path $P.dataDir 'logs'; New-Item -ItemType Directory -Force -Path $logDir | Out-Null
  $logFile = Join-Path $logDir ("uninstaller-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))
  $log = New-Object IO.StreamWriter($logFile, $false, (New-Object Text.UTF8Encoding $false))
  $res = New-Object System.Collections.ArrayList
  $tot = [int64]0
  try {
    $log.WriteLine("Spectrum uninstaller leftovers  $(Get-Date -Format 's')  program=$($P.name)")
    foreach ($x in @($P.items)) {
      $r = @{ id = $x.id; ok = $false; bytes = [int64]0; error = '' }
      try {
        switch ($x.type) {
          { $_ -in 'folder', 'appdata', 'menufolder' } {
            if (-not (Test-SafeTarget $x.path $protected)) { throw 'protected location' }
            $c = Clear-Tree $x.path '*' 0 $log -IncludeRoot
            $r.bytes = $c.bytes; $r.ok = -not [IO.Directory]::Exists($x.path)
            if (-not $r.ok) { $r.error = "$($c.skipped) file(s) in use" }
          }
          'shortcut' {
            if ($x.path -notmatch '(?i)\.(lnk|url)$') { throw 'not a shortcut' }
            $len = (Get-Item -LiteralPath $x.path -ErrorAction Stop).Length
            Remove-Item -LiteralPath $x.path -Force -ErrorAction Stop; $log.WriteLine("deleted  $($x.path)")
            $r.bytes = $len; $r.ok = $true
          }
          'registry' {
            if ($x.path -notmatch '(?i)\\CurrentVersion\\Uninstall\\[^\\]+$') { throw 'not an uninstall entry' }
            Remove-Item -LiteralPath $x.path -Recurse -Force -ErrorAction Stop; $log.WriteLine("removed  registry $($x.path)"); $r.ok = $true
          }
        }
      } catch { $r.error = "$($_.Exception.Message)"; $log.WriteLine("failed   $($x.path): $($r.error)") }
      $tot += $r.bytes
      [void]$res.Add($r)
    }
  } finally { $log.WriteLine("TOTAL freed $tot bytes"); $log.Close() }
  $State.result = @{ items = $res; bytes = $tot; log = $logFile }
  $State.status = 'done'
}

# ---------------------------------------------------------------- Close all launchers
# Only processes named like the launcher (and its helpers) are touched; never game processes (their ids are passed in),
# anti-cheat, or Windows services. Clean shutdown first, then close windows, then end what is left after ~5 s.
$NeverClose = '^(EasyAntiCheat.*|EAAntiCheat.*|BEService.*|BattlEye.*|vgc|vgtray|vgk|FACEIT.*|PnkBstr.*|mhyprot.*|xigncode.*|nProtect.*|GameGuard.*|ACE-.*)$'
function Get-LauncherProcs($l, $svcPids, $gamePids) {
  $re = "^($($l.names))$"
  $out = @()
  foreach ($p in Get-Process -ErrorAction SilentlyContinue) {
    $n = $p.ProcessName
    if ($n -match $NeverClose -or $gamePids -contains $p.Id -or $p.Id -eq $PID) { continue }
    $hit = $n -match $re
    if (-not $hit -and $l.pathOnly -and $n -match "^($($l.pathOnly))$" -and $l.dir) {
      $path = $null; try { $path = $p.Path } catch {}
      $hit = $path -and $path.StartsWith("$($l.dir)\", [StringComparison]::OrdinalIgnoreCase)
    }
    if (-not $hit) { continue }
    if ($svcPids.ContainsKey($p.Id)) { continue }   # a Windows service: needs admin, leave it
    $out += $p
  }
  return $out
}
function Invoke-CloseLaunchers {
  $svcPids = @{}
  try { foreach ($s in Get-CimInstance Win32_Service -Filter "State='Running'" -ErrorAction Stop) { if ($s.ProcessId) { $svcPids[[int]$s.ProcessId] = $s.Name } } } catch {}
  $gamePids = @($P.gamePids | ForEach-Object { [int]$_ })
  $res = New-Object System.Collections.ArrayList
  foreach ($s in @($P.skipped)) { [void]$res.Add(@{ id = $s.id; name = $s.name; result = 'skipped'; detail = $s.reason }) }
  $list = @($P.launchers)
  $State.progress = @{ done = 0; total = $list.Count; current = '' }
  foreach ($l in $list) {
    $State.progress.current = $l.name
    $procs = @(Get-LauncherProcs $l $svcPids $gamePids)
    if (-not $procs.Count) { [void]$res.Add(@{ id = $l.id; name = $l.name; result = 'notrunning'; detail = '' }); $State.progress.done++; continue }
    $wait = {
      param($sec)
      $end = (Get-Date).AddSeconds($sec)
      while ((Get-Date) -lt $end) { if (-not @(Get-LauncherProcs $l $svcPids $gamePids).Count) { return $true }; Start-Sleep -Milliseconds 400 }
      return $false
    }
    $gone = $false
    if ($l.shutdown -and $l.exe -and [IO.File]::Exists($l.exe)) {   # Steam: its own clean shutdown
      try { Start-Process -FilePath $l.exe -ArgumentList $l.shutdown } catch {}
      $gone = & $wait 10
    }
    if (-not $gone) {
      foreach ($p in @(Get-LauncherProcs $l $svcPids $gamePids)) { try { if ($p.MainWindowHandle -ne [IntPtr]::Zero) { [void]$p.CloseMainWindow() } } catch {} }
      $gone = & $wait 5   # many launchers only hide to the tray when their window closes
    }
    $forced = 0; $failed = 0
    if (-not $gone) {
      foreach ($p in @(Get-LauncherProcs $l $svcPids $gamePids)) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop; $forced++ } catch { $failed++ } }
      Start-Sleep -Milliseconds 600
    }
    $left = @(Get-LauncherProcs $l $svcPids $gamePids).Count
    $r = if (-not $left) { 'closed' } else { 'partial' }
    [void]$res.Add(@{ id = $l.id; name = $l.name; result = $r; detail = $(if ($left) { "$left process(es) would not close" } elseif ($forced) { 'ended its background processes' } else { '' }) })
    $State.progress.done++
  }
  $State.result = @{ launchers = $res }
  $State.status = 'done'
}

# ---------------------------------------------------------------- Free games (Epic + GamerPower + Steam free-to-play)
function Get-Json([string]$url) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  return Invoke-RestMethod -Uri $url -TimeoutSec 25 -UserAgent 'Spectrum-Launcher/1.2' -ErrorAction Stop
}
function Parse-Date([string]$s) {
  if (-not $s -or $s -eq 'N/A') { return [int64]0 }
  $d = [DateTimeOffset]::MinValue
  if ([DateTimeOffset]::TryParse($s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$d)) { return $d.ToUnixTimeMilliseconds() }
  return [int64]0
}
function Invoke-FreeGames {
  $errors = New-Object System.Collections.ArrayList
  $give = New-Object System.Collections.ArrayList     # free to keep, limited time
  $next = New-Object System.Collections.ArrayList     # Epic: coming next
  $f2p  = New-Object System.Collections.ArrayList     # Steam: top free-to-play
  $now = Now

  # Epic Games Store weekly free games
  $State.progress = @{ phase = 'Epic Games Store' }
  try {
    $e = Get-Json 'https://store-site-backend-static.ak.epicgames.com/freeGamesPromotions?locale=en-GB&country=GB&allowCountries=GB'
    foreach ($x in @($e.data.Catalog.searchStore.elements)) {
      $slug = [string]$x.productSlug
      if (-not $slug -or $slug -eq '[]') { $slug = [string](@($x.catalogNs.mappings) | Where-Object { $_.pageSlug } | Select-Object -First 1).pageSlug }
      if (-not $slug) { $slug = [string](@($x.offerMappings) | Where-Object { $_.pageSlug } | Select-Object -First 1).pageSlug }
      $img = (@($x.keyImages) | Where-Object { $_.type -in 'OfferImageWide', 'DieselStoreFrontWide', 'featuredMedia' } | Select-Object -First 1).url
      if (-not $img) { $img = (@($x.keyImages) | Where-Object { $_.type -in 'Thumbnail', 'OfferImageTall' } | Select-Object -First 1).url }
      $worth = if ([int64]$x.price.totalPrice.originalPrice -gt 0) { [string]$x.price.totalPrice.fmtPrice.originalPrice } else { '' }
      $link = if ($slug) { "https://store.epicgames.com/en-US/p/$slug" } else { 'https://store.epicgames.com/en-US/free-games' }
      $cur = @($x.promotions.promotionalOffers | ForEach-Object { $_.promotionalOffers }) | Where-Object { $_.discountSetting.discountPercentage -eq 0 } | Select-Object -First 1
      $up  = @($x.promotions.upcomingPromotionalOffers | ForEach-Object { $_.promotionalOffers }) | Where-Object { $_.discountSetting.discountPercentage -eq 0 } | Select-Object -First 1
      if ($cur -and [int64]$x.price.totalPrice.discountPrice -eq 0) {
        $st = Parse-Date $cur.startDate; $en = Parse-Date $cur.endDate
        if ($st -le $now -and ($en -eq 0 -or $en -gt $now)) {
          [void]$give.Add(@{ title = [string]$x.title; store = 'epic'; storeName = 'Epic Games'; worth = $worth; image = $img; url = $link; ends = $en; users = 0; src = 'epic' })
        }
      } elseif ($up) {
        [void]$next.Add(@{ title = [string]$x.title; store = 'epic'; storeName = 'Epic Games'; worth = $worth; image = $img; url = $link; starts = (Parse-Date $up.startDate); ends = (Parse-Date $up.endDate) })
      }
    }
  } catch { [void]$errors.Add("Epic: $($_.Exception.Message)") }

  # GamerPower: giveaways across Steam, Epic, GOG, itch.io, IndieGala, Ubisoft, Prime Gaming...
  $State.progress = @{ phase = 'GamerPower giveaways' }
  try {
    $raw = Get-Json 'https://www.gamerpower.com/api/giveaways?platform=pc&type=game&sort-by=popularity'
    $gp = @(foreach ($a in @($raw)) { $a })   # Windows PowerShell hands JSON arrays over as one object: flatten
    $rank = 0
    foreach ($x in $gp) {
      $rank++
      if ($x.status -ne 'Active' -or [string]$x.type -ne 'Game') { continue }
      $title = ([string]$x.title -replace '\s*\((Steam|Epic Games|GOG|itch\.io|IndieGala|Ubisoft|Prime Gaming|Amazon|EA|Origin|Stove|Microsoft Store|Battle\.net|Fanatical)\)\s*', ' ' -replace '\s+Giveaway\s*$', '').Trim()
      $pl = [string]$x.platforms
      $store = switch -Regex ($pl) { 'Steam' { 'steam'; break } 'Epic' { 'epic'; break } 'GOG' { 'gog'; break } 'Itch' { 'itch'; break } 'Ubisoft' { 'ubisoft'; break } 'Prime|Amazon' { 'prime'; break } 'Origin|EA ' { 'ea'; break } 'DRM-Free' { 'drmfree'; break } default { 'other' } }
      $storeName = if ([string]$x.title -match '\(([^)]+)\)\s*Giveaway\s*$') { $Matches[1] } else { ($pl -replace '^PC,\s*', '') }
      [void]$give.Add(@{ title = $title; store = $store; storeName = $storeName; worth = $(if ($x.worth -and $x.worth -ne 'N/A') { [string]$x.worth } else { '' }); image = [string]$x.image
        url = [string]$x.open_giveaway_url; ends = (Parse-Date ([string]$x.end_date)); users = [int64]$x.users; rank = $rank; src = 'gamerpower'; gpUrl = [string]$x.gamerpower_url })
    }
  } catch { [void]$errors.Add("GamerPower: $($_.Exception.Message)") }

  # Steam: most popular free-to-play games right now
  $State.progress = @{ phase = 'Steam free-to-play' }
  try {
    $items = @(); foreach ($st in 0, 25) { $s = Get-Json "https://store.steampowered.com/search/results/?query&start=$st&count=25&maxprice=free&filter=topsellers&category1=998&json=1&cc=gb&l=english"; $items += @($s.items) }
    foreach ($x in $items) {
      if ($f2p.Count -ge 30) { break }
      $appid = if ([string]$x.logo -match '/apps/(\d+)/') { $Matches[1] } else { $null }
      if (-not $appid) { continue }
      [void]$f2p.Add(@{ title = [string]$x.name; store = 'steam'; storeName = 'Steam'; appid = $appid; image = "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/$appid/header.jpg"; url = "https://store.steampowered.com/app/$appid/" })
    }
  } catch { [void]$errors.Add("Steam: $($_.Exception.Message)") }

  # merge giveaways: de-duplicate by title (an Epic entry keeps Epic's own store link), limited-time first, then popularity
  $seen = @{}; $merged = New-Object System.Collections.ArrayList
  foreach ($g in ($give | Sort-Object @{ e = { if ($_.src -eq 'epic') { 0 } else { 1 } } })) {
    $k = Norm $g.title; if (-not $k) { continue }
    if ($seen.ContainsKey($k)) {
      $o = $seen[$k]
      if (-not $o.users -and $g.users) { $o.users = $g.users; $o.rank = $g.rank }
      if (-not $o.worth -and $g.worth) { $o.worth = $g.worth }
      if (-not $o.ends -and $g.ends) { $o.ends = $g.ends }
      continue
    }
    $seen[$k] = $g; [void]$merged.Add($g)
  }
  $sorted = @($merged | Sort-Object @{ e = { if ($_.ends) { 0 } else { 1 } } }, @{ e = { if ($_.users) { -$_.users } else { 0 } } }, @{ e = { if ($_.rank) { $_.rank } else { 999 } } })
  $i = 0; foreach ($g in $sorted) { $g.id = "fg$i"; $i++ }
  $j = 0; foreach ($g in $next) { $g.id = "fn$j"; $j++ }
  $k2 = 0; foreach ($g in $f2p) { $g.id = "fp$k2"; $k2++ }
  $data = @{ fetched = $now; top = @($sorted | Select-Object -First 10); more = @($sorted | Select-Object -Skip 10); next = $next; f2p = $f2p; errors = $errors }
  $State.result = $data
  $State.status = 'done'
}

# ---------------------------------------------------------------- entry point
function Invoke-ToolJob {
  try {
    switch ($P.kind) {
      'clean-scan'      { Invoke-CleanScan }
      'clean-run'       { Invoke-Clean }
      'uninst-list'     { Get-UninstallList }
      'uninst-run'      { Invoke-Uninstall }
      'leftover-scan'   { Invoke-LeftoverScan }
      'leftover-delete' { Invoke-LeftoverDelete }
      'close-launchers' { Invoke-CloseLaunchers }
      'free-games'      { Invoke-FreeGames }
      default { throw "Unknown tool job: $($P.kind)" }
    }
  } catch {
    $State.error = "$($_.Exception.Message)"
    $State.status = 'error'
  }
}
