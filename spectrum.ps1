<#
  SPECTRUM  -  all-in-one game launcher (backend)
  ------------------------------------------------
  * Scans Steam, Epic, GOG, Ubisoft Connect, EA app, Battle.net, Xbox / Microsoft Store, itch.io and any folders you choose for game executables
  * Pulls metadata (version info, publisher, engine, install size, Steam lifetime playtime)
  * Launches games and tracks playtime by watching running processes
  * Serves the UI on http://localhost:<port>/ and opens it in a chromeless Edge app window

  Run:  powershell -NoProfile -ExecutionPolicy Bypass -File spectrum.ps1
#>
param(
  [int]$Port = 47821,
  [switch]$NoWindow,
  [switch]$Hosted,      # started by Spectrum.exe, which shows the UI in its own window
  [string]$DataDir = (Join-Path $env:APPDATA 'Spectrum')
)

# Pure string path join: the built-in Join-Path fails for drives that aren't connected (e.g. an unplugged Steam library).
function Join-Path([string]$Path, [string]$ChildPath) { [IO.Path]::Combine($Path, $ChildPath.TrimStart('\')) }

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'
Add-Type -AssemblyName System.Web.Extensions, System.Drawing, System.Windows.Forms
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------------------------------------------------------------- paths & state
$Root        = $PSScriptRoot
$UiDir       = Join-Path $Root 'ui'
$IconDir     = Join-Path $DataDir 'icons'
$EdgeProfile = Join-Path $DataDir 'window'
$LibFile     = Join-Path $DataDir 'library.json'
$SessFile    = Join-Path $DataDir 'sessions.json'
$SetFile     = Join-Path $DataDir 'settings.json'
New-Item -ItemType Directory -Force -Path $DataDir, $IconDir | Out-Null

$Utf8  = New-Object System.Text.UTF8Encoding $false
$Json  = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$Json.MaxJsonLength  = [int]::MaxValue
$Json.RecursionLimit = 64
$Token = [guid]::NewGuid().ToString('N')
# background work never competes with a game for CPU (requests are tiny, so the UI stays just as quick)
try { [Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch {}

function Now { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
function Log($m) { Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $m) }

# ---------------------------------------------------------------- shell thumbnails (256px icons with alpha)
Add-Type -ReferencedAssemblies System.Drawing, ([psobject].Assembly.Location) -TypeDefinition @'
using System;
using System.Collections;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Management.Automation;
using System.Runtime.InteropServices;
public static class SpectrumJson {
  // Unwraps PowerShell PSObject wrappers so JavaScriptSerializer sees plain .NET data.
  public static object Clean(object o) {
    PSObject p = o as PSObject;
    if (p != null) o = p.BaseObject;
    if (o == null) return null;
    if (o is string || o.GetType().IsPrimitive || o is decimal) return o;
    IDictionary d = o as IDictionary;
    if (d != null) {
      var r = new Dictionary<string, object>();
      foreach (DictionaryEntry e in d) r[Convert.ToString(e.Key)] = Clean(e.Value);
      return r;
    }
    IEnumerable en = o as IEnumerable;
    if (en != null) { var l = new List<object>(); foreach (object x in en) l.Add(Clean(x)); return l; }
    return Convert.ToString(o);
  }
}
// Minimal reader over Windows' built-in SQLite (winsqlite3.dll) - used for GOG Galaxy's playtime database.
public static class SpectrumSqlite {
  [DllImport("winsqlite3.dll", EntryPoint = "sqlite3_open_v2")] static extern int Open(byte[] f, out IntPtr db, int flags, IntPtr vfs);
  [DllImport("winsqlite3.dll", EntryPoint = "sqlite3_prepare_v2")] static extern int Prepare(IntPtr db, byte[] sql, int n, out IntPtr st, IntPtr tail);
  [DllImport("winsqlite3.dll", EntryPoint = "sqlite3_step")] static extern int Step(IntPtr st);
  [DllImport("winsqlite3.dll", EntryPoint = "sqlite3_column_count")] static extern int ColCount(IntPtr st);
  [DllImport("winsqlite3.dll", EntryPoint = "sqlite3_column_text")] static extern IntPtr ColText(IntPtr st, int i);
  [DllImport("winsqlite3.dll", EntryPoint = "sqlite3_column_bytes")] static extern int ColBytes(IntPtr st, int i);
  [DllImport("winsqlite3.dll", EntryPoint = "sqlite3_finalize")] static extern int Finalize(IntPtr st);
  [DllImport("winsqlite3.dll", EntryPoint = "sqlite3_close")] static extern int Close(IntPtr db);
  [DllImport("winsqlite3.dll", EntryPoint = "sqlite3_errmsg")] static extern IntPtr ErrMsg(IntPtr db);
  static byte[] U(string s) { return System.Text.Encoding.UTF8.GetBytes(s + "\0"); }
  public static List<string[]> Query(string path, string sql) { return Run(path, sql, 1); }          // read-only
  public static List<string[]> Exec(string path, string sql)  { return Run(path, sql, 2 | 4); }      // read-write + create
  static List<string[]> Run(string path, string sql, int flags) {
    IntPtr db;
    if (Open(U(path), out db, flags, IntPtr.Zero) != 0) { Close(db); throw new Exception("Cannot open " + path); }
    try {
      IntPtr st;
      if (Prepare(db, U(sql), -1, out st, IntPtr.Zero) != 0) throw new Exception(Marshal.PtrToStringAnsi(ErrMsg(db)));
      var rows = new List<string[]>();
      try {
        while (Step(st) == 100) {
          int n = ColCount(st); var r = new string[n];
          for (int i = 0; i < n; i++) {
            IntPtr t = ColText(st, i); int len = ColBytes(st, i);
            if (t == IntPtr.Zero) continue;
            byte[] b = new byte[len]; Marshal.Copy(t, b, 0, len); r[i] = System.Text.Encoding.UTF8.GetString(b);
          }
          rows.Add(r);
        }
      } finally { Finalize(st); }
      return rows;
    } finally { Close(db); }
  }
}
// Process list for playtime tracking that never opens a handle to another process (anti-cheat software such as
// Easy Anti-Cheat / BattlEye watches for handles opened to the game). Everything comes from the kernel's process
// list (NtQuerySystemInformation): names, parent ids and start times from SystemProcessInformation, full image
// paths from SystemProcessIdInformation - the same handle-free route Task Manager-style tools use for protected
// processes. Paths are cached per process (id + start time).
public static class SpectrumProcs {
  [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int ret);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern int QueryDosDevice(string dev, System.Text.StringBuilder target, int max);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lp);
  [DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
  delegate bool EnumProc(IntPtr h, IntPtr lp);
  static Dictionary<string, string[]> cache = new Dictionary<string, string[]>();
  static Dictionary<string, string> devices = null;

  static string ToDosPath(string nt) {
    if (nt == null) return null;
    if (nt.StartsWith(@"\??\")) return nt.Substring(4);
    for (int pass = 0; pass < 2; pass++) {
      if (devices == null || pass == 1) {
        devices = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        for (char c = 'A'; c <= 'Z'; c++) {
          var sb = new System.Text.StringBuilder(512);
          if (QueryDosDevice(c + ":", sb, sb.Capacity) > 0) devices[sb.ToString()] = c + ":";
        }
      }
      foreach (var kv in devices) if (nt.StartsWith(kv.Key + @"\", StringComparison.OrdinalIgnoreCase)) return kv.Value + nt.Substring(kv.Key.Length);
    }
    return null;
  }
  // SystemProcessIdInformation (88): the kernel returns the image path for a process id, no handle involved
  static string ImagePath(int pid) {
    if (pid <= 4 || IntPtr.Size != 8) return null;
    int chars = 1024;
    for (int attempt = 0; attempt < 2; attempt++) {
      IntPtr strBuf = Marshal.AllocHGlobal(chars * 2), info = Marshal.AllocHGlobal(24);
      try {
        Marshal.WriteInt64(info, 0, pid);                          // ProcessId
        Marshal.WriteInt16(info, 8, 0);                            // ImageName.Length
        Marshal.WriteInt16(info, 10, (short)Math.Min(chars * 2, 65534)); // ImageName.MaximumLength
        Marshal.WriteInt64(info, 16, strBuf.ToInt64());            // ImageName.Buffer
        int ret; int st = NtQuerySystemInformation(88, info, 24, out ret);
        if (st == unchecked((int)0xC0000004)) { chars = (ushort)Marshal.ReadInt16(info, 10) / 2 + 1; continue; }
        if (st != 0) return null;
        int len = (ushort)Marshal.ReadInt16(info, 8);
        return ToDosPath(Marshal.PtrToStringUni(strBuf, len / 2));
      } finally { Marshal.FreeHGlobal(strBuf); Marshal.FreeHGlobal(info); }
    }
    return null;
  }
  // rows of { pid, name with extension, full path or null, parent pid, start time (FILETIME ticks) }
  public static List<object[]> Snapshot() {
    var rows = new List<object[]>();
    if (IntPtr.Size != 8) {   // 32-bit PowerShell: names only (still handle-free)
      foreach (var p in System.Diagnostics.Process.GetProcesses()) { try { rows.Add(new object[] { p.Id, p.ProcessName + ".exe", null, 0, 0L }); } catch { } finally { p.Dispose(); } }
      return rows;
    }
    int size = 1 << 20; IntPtr buf = IntPtr.Zero;
    try {
      for (;;) {
        buf = Marshal.AllocHGlobal(size); int ret;
        int st = NtQuerySystemInformation(5, buf, size, out ret);       // SystemProcessInformation
        if (st == 0) break;
        Marshal.FreeHGlobal(buf); buf = IntPtr.Zero;
        if (st != unchecked((int)0xC0000004) || size > (64 << 20)) return rows;
        size = Math.Max(size * 2, ret + 65536);
      }
      var next = new Dictionary<string, string[]>();
      long off = 0;
      for (;;) {
        IntPtr e = new IntPtr(buf.ToInt64() + off);
        long create = Marshal.ReadInt64(e, 32);
        int nameLen = (ushort)Marshal.ReadInt16(e, 56); IntPtr namePtr = Marshal.ReadIntPtr(e, 64);
        int pid = (int)Marshal.ReadInt64(e, 80), parent = (int)Marshal.ReadInt64(e, 88);
        string name = namePtr == IntPtr.Zero ? (pid == 0 ? "Idle" : "System") : Marshal.PtrToStringUni(namePtr, nameLen / 2);
        string key = pid + ":" + create; string[] c;
        if (!cache.TryGetValue(key, out c)) c = new string[] { ImagePath(pid) };
        next[key] = c;
        rows.Add(new object[] { pid, name, c[0], parent, create });
        int nextOff = Marshal.ReadInt32(e, 0);
        if (nextOff == 0) break;
        off += nextOff;
      }
      cache = next;
    } finally { if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf); }
    return rows;
  }
  [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(int access, bool inherit, int pid);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr h, int cls, IntPtr buf, int len, out int ret);
  // Command line of ONE process. This does open a (query-limited) handle, so PowerShell only calls it for
  // java.exe / javaw.exe (Minecraft) and, without Spectrum.exe, the browser window - never for a game exe.
  public static string CommandLine(int pid) {
    IntPtr h = OpenProcess(0x1000, false, pid);   // PROCESS_QUERY_LIMITED_INFORMATION
    if (h == IntPtr.Zero) return null;
    try {
      int len = 16384;
      for (int attempt = 0; attempt < 2; attempt++) {
        IntPtr buf = Marshal.AllocHGlobal(len);
        try {
          int ret; int st = NtQueryInformationProcess(h, 60, buf, len, out ret);   // ProcessCommandLineInformation
          if (st == unchecked((int)0xC0000004) || st == unchecked((int)0x80000005)) { len = Math.Max(ret, len * 2); continue; }
          if (st != 0) return null;
          return Marshal.PtrToStringUni(Marshal.ReadIntPtr(buf, IntPtr.Size), (ushort)Marshal.ReadInt16(buf, 0) / 2);
        } finally { Marshal.FreeHGlobal(buf); }
      }
      return null;
    } finally { CloseHandle(h); }
  }
  // Asks a process's visible top-level windows to close (WM_CLOSE, like clicking X). Window messages only:
  // no handle is opened to the process. Returns how many windows were asked.
  public static int CloseWindows(int[] pids) {
    var set = new HashSet<int>(pids); int n = 0;
    EnumWindows((h, lp) => {
      int pid; GetWindowThreadProcessId(h, out pid);
      if (set.Contains(pid) && IsWindowVisible(h) && GetWindow(h, 4) == IntPtr.Zero) { if (PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero)) n++; }
      return true;
    }, IntPtr.Zero);
    return n;
  }
}
public static class SpectrumThumb {
  [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface IShellItemImageFactory { [PreserveSig] int GetImage(SIZE size, int flags, out IntPtr phbm); }
  [StructLayout(LayoutKind.Sequential)] public struct SIZE { public int cx; public int cy; }
  [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
  static extern void SHCreateItemFromParsingName(string path, IntPtr pbc, [MarshalAs(UnmanagedType.LPStruct)] Guid riid,
      [MarshalAs(UnmanagedType.Interface)] out IShellItemImageFactory ppv);
  [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr h);
  public static bool SavePng(string path, int size, string outFile) {
    IShellItemImageFactory f;
    SHCreateItemFromParsingName(path, IntPtr.Zero, typeof(IShellItemImageFactory).GUID, out f);
    SIZE s; s.cx = size; s.cy = size;
    IntPtr hb;
    if (f.GetImage(s, 0x4, out hb) != 0) return false;   // SIIGBF_ICONONLY
    try {
      using (Bitmap b = Image.FromHbitmap(hb)) {
        if (Image.GetPixelFormatSize(b.PixelFormat) < 32) { b.Save(outFile, ImageFormat.Png); return true; }
        Rectangle r = new Rectangle(0, 0, b.Width, b.Height);
        BitmapData d = b.LockBits(r, ImageLockMode.ReadOnly, b.PixelFormat);
        try {
          using (Bitmap a = new Bitmap(d.Width, d.Height, d.Stride, PixelFormat.Format32bppArgb, d.Scan0))
          using (Bitmap copy = new Bitmap(a)) { copy.Save(outFile, ImageFormat.Png); }
        } finally { b.UnlockBits(d); }
      }
      return true;
    } finally { DeleteObject(hb); }
  }
}
'@

# ---------------------------------------------------------------- JSON persistence
function ConvertTo-Native($o) {
  if ($null -eq $o) { return $null }
  if ($o -is [System.Collections.IDictionary]) {
    $h = @{}; foreach ($k in $o.Keys) { $h[$k] = ConvertTo-Native $o[$k] }; return $h
  }
  if ($o -is [System.Collections.IEnumerable] -and $o -isnot [string]) {
    $l = New-Object System.Collections.ArrayList
    foreach ($x in $o) { [void]$l.Add((ConvertTo-Native $x)) }
    return ,$l
  }
  return $o
}
function Read-Store($path) {
  if (Test-Path -LiteralPath $path) {
    try { return (ConvertTo-Native ($Json.DeserializeObject([IO.File]::ReadAllText($path, $Utf8)))) } catch { Log "Could not read $path : $_" }
  }
  return $null
}
function Write-Store($path, $obj) {
  $tmp = "$path.tmp"
  [IO.File]::WriteAllText($tmp, $Json.Serialize([SpectrumJson]::Clean($obj)), $Utf8)
  Move-Item -LiteralPath $tmp -Destination $path -Force
}
# Copies a launcher's SQLite database (+ -wal/-shm) so its lock never gets in the way - but only when it changed:
# copies keep the source's timestamps, and some of these files are hundreds of MB (Modrinth's was ~200 MB per sync).
function Copy-Db([string]$db, [string]$copy) {
  $same = $true
  foreach ($x in '', '-wal') {
    $s = New-Object IO.FileInfo "$db$x"; $c = New-Object IO.FileInfo "$copy$x"
    if ($s.Exists -ne $c.Exists -or ($s.Exists -and ($s.Length -ne $c.Length -or $s.LastWriteTimeUtc -ne $c.LastWriteTimeUtc))) { $same = $false; break }
  }
  if ($same) { return }
  Copy-Item -LiteralPath $db -Destination $copy -Force
  foreach ($x in '-wal', '-shm') { if (Test-Path -LiteralPath "$db$x") { Copy-Item -LiteralPath "$db$x" -Destination "$copy$x" -Force } else { Remove-Item -LiteralPath "$copy$x" -ErrorAction SilentlyContinue } }
}
function To-List($x) { $l =New-Object System.Collections.ArrayList; if ($null -ne $x) { foreach ($i in $x) { [void]$l.Add($i) } }; return ,$l }

$script:Settings = Read-Store $SetFile
if (-not $script:Settings) { $script:Settings = @{} }
if ($null -eq $script:Settings.folders) {   # first run only: an emptied list stays empty
  $defaults = New-Object System.Collections.ArrayList
  foreach ($d in 'C','D','E','F','G') { foreach ($n in 'Games','Program Files\Games') { $p = "${d}:\$n"; if (Test-Path -LiteralPath $p) { [void]$defaults.Add($p) } } }
  foreach ($p in "$env:USERPROFILE\Games", "$env:ProgramFiles\EA Games", "${env:ProgramFiles(x86)}\Origin Games", "$env:ProgramFiles\Rockstar Games", "$env:ProgramFiles\Riot Games", "C:\XboxGames") {
    if (Test-Path -LiteralPath $p) { [void]$defaults.Add((Resolve-Path -LiteralPath $p).ProviderPath) }
  }
  $script:Settings.folders = $defaults
}
$script:Settings.folders = To-List $script:Settings.folders
$script:Settings.ignored = To-List $script:Settings.ignored
if ($null -eq $script:Settings.stores) { $script:Settings.stores = @{ steam = $true; epic = $true; gog = $true; ubisoft = $true; ea = $true; battlenet = $true; xbox = $true; itch = $true } }

$lib = Read-Store $LibFile
$script:Games = To-List $(if ($lib) { $lib.games })
$ses = Read-Store $SessFile
$script:Sessions = To-List $(if ($ses) { $ses.sessions })

# Sessions of the same game that restart within 3 minutes (Spectrum restarted, a helper process came and went) are one
# session; tracked sessions under 20 s are noise. Imported launcher sessions (src) are left alone.
function Merge-Sessions($list) {
  $out = New-Object System.Collections.ArrayList
  $last = @{}
  foreach ($x in @($list | Sort-Object { [int64]$_.start })) {
    if (-not $x.src) {
      $p = $last[$x.id]
      if ($p -and [int64]$x.start - [int64]$p.end -lt 180000) { if ([int64]$x.end -gt [int64]$p.end) { $p.end = [int64]$x.end }; continue }
      [void]$out.Add($x); $last[$x.id] = $x
    } else { [void]$out.Add($x) }
  }
  foreach ($x in @($out)) { if (-not $x.src -and [int64]$x.end - [int64]$x.start -lt 20000) { $out.Remove($x) } }
  return ,$out
}
$script:Sessions = Merge-Sessions $script:Sessions

function Save-Library  { Write-Store $LibFile  @{ version = 1; games = $script:Games } }
function Save-Sessions { Write-Store $SessFile @{ version = 1; sessions = $script:Sessions } }
function Save-Settings { Write-Store $SetFile  $script:Settings }

# ---------------------------------------------------------------- metadata helpers
$JunkExe = '^(unins.*|uninstall.*|setup.*|install(er)?|.*redist.*|vc_?redist.*|dxsetup|dxwebsetup|directx.*|.*crash.*|ue[0-9]?prereq.*|.*prereq.*|dotnet.*|ndp\d+.*|oalinst|physx.*|easyanticheat.*|eac.*|battleye.*|be.?service.*|.*helper.*|.*updater.*|update|patcher|cef.*|.*subprocess.*|notification_helper|quicksfv|7z.*|touchup|cleanup|.*errorreport.*|bugreport.*|.*reporter.*|activation.*|register.*|python[w0-9.]*|javaw?|node|ffmpeg|.*dedicated.*server.*|.*server|zfgamebrowser|unitycrashhandler(32|64)?|dowser|vrmonitor|vrserver|.*benchmark.*tool|.*_?config(uration)?_?tool|wmplayer|explorer|steam|epicgameslauncher|galaxyclient|upc|eadesktop|battle\.net.*|itch|uplaywebcore|createdump|.*sandbox.*|.*\.vshost|dxdiag)$'
$JunkDir = '(?i)\\(_?commonredist|redist|redistributables?|directx|vcredist|__installer|installers?|support|thirdparty|easyanticheat|battleye|prereq\w*|dotnet\w*|_redist|tools?|sdk|crashreport\w*|ue4prereq\w*|mono\\bin|launcher\\cef)\\'
$JunkProduct = '^(|unity|unityplayer|unity player|unreal engine|unrealgame|ue4game|bootstrappackagedgame|godot engine|electron|nw\.js|microsoft.*|java.*|python|game|launcher|application|unknown)$'

# Never a launch target, for any store: uninstallers, installers, updaters, crash handlers.
# (Uninstall registry DisplayIcon values often point at unins000.exe - e.g. GOG Galaxy.)
$NotLaunchExe = '(?i)^(unins.*|.*uninstall.*|.*setup.*|install(er)?|.*updat(e|er).*|patcher|.*crash.*|.*reporter.*|.*errorreport.*|bugreport.*|createdump)$'
function Test-LaunchExe([string]$p) {
  if (-not $p) { return $false }
  return ([IO.Path]::GetFileNameWithoutExtension(($p.Trim().Trim('"'))) -notmatch $NotLaunchExe)
}

function Norm([string]$s) { if (-not $s) { return '' }; return ($s.ToLowerInvariant() -replace '[^a-z0-9]', '') }

function Find-BestExe([string]$dir, [string]$hint) {
  if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { return $null }
  $h = Norm $hint
  # acronym of the title, e.g. "Counter-Strike 2" -> "cs2", "Grand Theft Auto V" -> "gtav"
  $acr = ''
  if ($hint) { $acr = -join (($hint -split '[^A-Za-z0-9]+' | Where-Object { $_ }) | ForEach-Object { if ($_ -match '^\d+$') { $_ } else { $_.Substring(0, 1) } }); $acr = $acr.ToLowerInvariant() }
  $best = $null; $bestScore = [double]::MinValue
  $baseDepth = ($dir.TrimEnd('\') -split '\\').Count
  foreach ($f in Get-ChildItem -LiteralPath $dir -Recurse -Depth 3 -Filter *.exe -File -ErrorAction SilentlyContinue) {
    if ($f.BaseName -match $JunkExe -or $f.FullName -match $JunkDir -or -not (Test-LaunchExe $f.Name)) { continue }
    $depth = ($f.DirectoryName.TrimEnd('\') -split '\\').Count - $baseDepth
    $n = Norm $f.BaseName
    $score = 100 - $depth * 14
    if ($h) {
      if ($n -eq $h) { $score += 90 }
      elseif ($n.Length -ge 3 -and ($h.Contains($n) -or $n.Contains($h))) { $score += 55 }
      elseif ($acr.Length -ge 2 -and ($n -eq $acr -or $n.StartsWith($acr))) { $score += 70 }
      elseif ($n.Length -ge 3 -and $h.Length -ge 3 -and $n.Substring(0,3) -eq $h.Substring(0,3)) { $score += 15 }
    }
    if ($n -match '^(vconsole\d*|.*editor|.*tool(s|kit)?|.*sdk|hammer|crashpad.*|.*diagnostic.*|.*overlay.*)$') { $score -= 80 }
    if ($f.Name -match '-Win64-Shipping\.exe$') { $score += 25 }
    if ($f.FullName -match '(?i)\\(x64|win64|bin64)\\') { $score += 6 }
    if ($n -match 'launcher') { $score -= 12 }
    $score += [math]::Min(40, [math]::Log($f.Length / 1MB + 1) * 9)
    if ($score -gt $bestScore) { $bestScore = $score; $best = $f.FullName }
  }
  return $best
}

function Get-ExeMeta([string]$exe) {
  $m = @{}
  if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { return $m }
  try {
    $v = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe)
    $m.product     = [string]$v.ProductName
    $m.publisher   = [string]$v.CompanyName
    $m.description = [string]$v.FileDescription
    $m.version     = [string]$v.ProductVersion
    $m.copyright   = [string]$v.LegalCopyright
    $fi = New-Object IO.FileInfo $exe
    $m.exeSize     = [int64]$fi.Length
    $m.exeModified = [int64]([DateTimeOffset]$fi.LastWriteTimeUtc).ToUnixTimeMilliseconds()
  } catch {}
  foreach ($k in @($m.Keys)) { if ($m[$k] -is [string]) { $m[$k] = $m[$k].Trim() } }
  return $m
}

function Get-Engine([string]$dir, [string]$exe) {
  if (-not $dir) { return $null }
  $e = [WildcardPattern]::Escape($dir)
  if (Test-Path -LiteralPath (Join-Path $dir 'UnityPlayer.dll')) { return 'Unity' }
  if (Test-Path -Path "$e\*_Data\Managed") { return 'Unity' }
  if ($exe -match '-Win64-Shipping\.exe$' -or (Test-Path -LiteralPath (Join-Path $dir 'Engine\Binaries'))) { return 'Unreal Engine' }
  if (Test-Path -Path "$e\*.pck") { return 'Godot' }
  if (Test-Path -LiteralPath (Join-Path $dir 'data.win')) { return 'GameMaker' }
  if (Test-Path -LiteralPath (Join-Path $dir 'renpy')) { return "Ren'Py" }
  if ((Test-Path -LiteralPath (Join-Path $dir 'www\js\rpg_core.js')) -or (Test-Path -LiteralPath (Join-Path $dir 'js\rmmz_core.js'))) { return 'RPG Maker' }
  if (Test-Path -Path "$e\Game.rgss*") { return 'RPG Maker' }
  if ((Test-Path -LiteralPath (Join-Path $dir 'bin\engine.dll')) -or (Test-Path -LiteralPath (Join-Path $dir 'game\bin\win64\engine2.dll'))) { return 'Source' }
  if (Test-Path -LiteralPath (Join-Path $dir 'MonoGame.Framework.dll')) { return 'MonoGame' }
  if (Test-Path -LiteralPath (Join-Path $dir 'FNA.dll')) { return 'FNA' }
  if (Test-Path -LiteralPath (Join-Path $dir 'love.dll')) { return 'LOVE' }
  if (Test-Path -LiteralPath (Join-Path $dir 'resources\app.asar')) { return 'Electron' }
  if (Test-Path -LiteralPath (Join-Path $dir 'nw.dll')) { return 'NW.js' }
  if (Test-Path -Path "$e\*.pak") { return 'Custom (PAK)' }
  return $null
}

function Pretty-Name([string]$s) {
  $s = $s -replace '[_]+', ' ' -replace '\s{2,}', ' '
  return $s.Trim()
}

function Hash([string]$s) {
  $md5 = [Security.Cryptography.MD5]::Create()
  $b = $md5.ComputeHash($Utf8.GetBytes($s.ToLowerInvariant()))
  return (-join ($b[0..5] | ForEach-Object { $_.ToString('x2') }))
}

function New-Game {
  param([string]$Id, [string]$Name, [string]$Source, [string]$Exe, [string]$Dir, [hashtable]$Launch, [bool]$MatchDir = $true)
  $meta = Get-ExeMeta $Exe
  $g = @{
    id = $Id; name = $Name; source = $Source; exe = $Exe; dir = $Dir; matchDir = $MatchDir
    launch = $Launch; engine = (Get-Engine $Dir $Exe)
    publisher = $meta.publisher; version = $meta.version; description = $meta.description
    copyright = $meta.copyright; exeSize = $meta.exeSize; exeModified = $meta.exeModified; product = $meta.product
  }
  return $g
}

# ---------------------------------------------------------------- store scanners
# ---------------------------------------------------------------- launcher playtime (what Steam / GOG Galaxy record themselves)
function Get-SteamPath {
  $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
  if (-not $steam) { $steam = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam' -ErrorAction SilentlyContinue).InstallPath }
  if (-not $steam) { return $null }
  $steam = ([string]$steam) -replace '/', '\'
  if (-not (Test-Path -LiteralPath $steam)) { return $null }
  return $steam
}

# game id -> @{ minutes; twoWeeks; lastPlayed (ms); src }   from every local Steam profile's localconfig.vdf
function Get-SteamPlaytime([string]$steam) {
  $res = @{}
  if (-not $steam) { return $res }
  foreach ($cfg in Get-ChildItem -LiteralPath (Join-Path $steam 'userdata') -Directory -ErrorAction SilentlyContinue) {
    $lc = Join-Path $cfg.FullName 'config\localconfig.vdf'
    if (-not (Test-Path -LiteralPath $lc)) { continue }
    $txt = [IO.File]::ReadAllText($lc)
    foreach ($m in [regex]::Matches($txt, '"(\d+)"\s*\{((?:[^{}]|\{[^{}]*\})*)\}')) {
      $body = $m.Groups[2].Value
      $pm = [regex]::Match($body, '"Playtime"\s+"(\d+)"')
      if (-not $pm.Success) { continue }
      $id = "steam-$($m.Groups[1].Value)"; $v = [int64]$pm.Groups[1].Value
      if ($res.ContainsKey($id) -and $res[$id].minutes -ge $v) { continue }
      $r = @{ minutes = $v; src = 'steam'; twoWeeks = [int64]0; lastPlayed = [int64]0 }
      $tw = [regex]::Match($body, '"Playtime2wks"\s+"(\d+)"'); if ($tw.Success) { $r.twoWeeks = [int64]$tw.Groups[1].Value }
      $lp = [regex]::Match($body, '"LastPlayed"\s+"(\d+)"'); if ($lp.Success) { $r.lastPlayed = [int64]$lp.Groups[1].Value * 1000 }
      $res[$id] = $r
    }
  }
  return $res
}

# GOG Galaxy 2 keeps playtime in a SQLite database (it also covers Epic games linked through Galaxy)
function Get-GalaxyPlaytime {
  $res = @{}
  $db = Join-Path $env:ProgramData 'GOG.com\Galaxy\storage\galaxy-2.0.db'
  if (-not (Test-Path -LiteralPath $db)) { return $res }
  $copy = Join-Path $DataDir 'galaxy-copy.db'          # read a copy so Galaxy's lock never gets in the way
  Copy-Db $db $copy
  $last = @{}
  try { foreach ($r in [SpectrumSqlite]::Query($copy, 'SELECT gameReleaseKey, lastPlayedDate FROM LastPlayedDates')) { $last[[string]$r[0]] = $r[1] } } catch {}
  foreach ($r in [SpectrumSqlite]::Query($copy, 'SELECT releaseKey, minutesInGame FROM GameTimes')) {
    $key = [string]$r[0]; $min = [int64]0; [void][int64]::TryParse([string]$r[1], [ref]$min)
    if ($key -match '^gog_(\d+)$') { $id = "gog-$($Matches[1])" } elseif ($key -match '^epic_(.+)$') { $id = "epic-$($Matches[1])" } else { continue }
    $lp = [int64]0; $d = [DateTime]::MinValue
    if ($last[$key] -and [DateTime]::TryParse([string]$last[$key], [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$d)) { $lp = ([DateTimeOffset]$d).ToUnixTimeMilliseconds() }
    if (-not $res.ContainsKey($id) -or $res[$id].minutes -lt $min) { $res[$id] = @{ minutes = $min; lastPlayed = $lp; src = 'gog' } }
  }
  return $res
}

<#
  Epic Games playtime. Epic keeps playtime only on its servers, so this needs the user's Epic sign-in:
  Settings > App > "Connect Epic account" opens Epic's own sign-in page in the browser (the same authorization-code
  flow open-source launchers such as Legendary and Heroic use); the user pastes the code it shows back into Spectrum.
  Spectrum never sees the password, never reads the Epic launcher's own stored login, and keeps only the refresh token,
  encrypted for this Windows user (DPAPI), in %APPDATA%\Spectrum\epic-auth.bin. "Disconnect" deletes it.
#>
Add-Type -AssemblyName System.Security
$EpicAuthFile  = Join-Path $DataDir 'epic-auth.bin'
$EpicClient    = '34a02cf8f4414e29b15921876da36f9a'
$EpicSecret    = 'daafbccc737745039dffe53d94fc76cf'
$EpicLoginUrl  = "https://www.epicgames.com/id/login?redirectUrl=https%3A%2F%2Fwww.epicgames.com%2Fid%2Fapi%2Fredirect%3FclientId%3D$EpicClient%26responseType%3Dcode"
$script:EpicToken = $null
function Read-EpicAuth {
  if (-not (Test-Path -LiteralPath $EpicAuthFile)) { return $null }
  try { $b = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($EpicAuthFile), $null, 'CurrentUser'); return $Json.DeserializeObject($Utf8.GetString($b)) } catch { return $null }
}
function Save-EpicAuth($a) {
  $b = [Security.Cryptography.ProtectedData]::Protect($Utf8.GetBytes($Json.Serialize($a)), $null, 'CurrentUser')
  [IO.File]::WriteAllBytes($EpicAuthFile, $b)
}
function Invoke-EpicToken([hashtable]$form) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $basic = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${EpicClient}:$EpicSecret"))
  $body = ($form.GetEnumerator() | ForEach-Object { "$($_.Key)=$([Uri]::EscapeDataString([string]$_.Value))" }) -join '&'
  try {
    $r = Invoke-RestMethod -Method Post -Uri 'https://account-public-service-prod03.ol.epicgames.com/account/api/oauth/token' -Headers @{ Authorization = "basic $basic" } -ContentType 'application/x-www-form-urlencoded' -Body $body -TimeoutSec 20 -ErrorAction Stop
  } catch {
    $msg = $_.Exception.Message
    try { $e = $_.ErrorDetails.Message | ConvertFrom-Json; if ($e.errorMessage) { $msg = $e.errorMessage } } catch {}
    throw "Epic sign-in failed: $msg"
  }
  $script:EpicToken = @{ access = [string]$r.access_token; expires = (Now) + ([int64]$r.expires_in - 60) * 1000; account = [string]$r.account_id }
  Save-EpicAuth @{ refresh = [string]$r.refresh_token; account = [string]$r.account_id; name = [string]$r.displayName; connected = (Now) }
  return $r
}
function Connect-Epic([string]$code) {
  $code = $code.Trim()
  if ($code -match '"authorizationCode"\s*:\s*"([0-9a-f]{32})"') { $code = $Matches[1] }   # the whole JSON page pasted
  if ($code -notmatch '^[0-9a-f]{32}$') { throw 'That is not an Epic authorization code. Copy the 32-character code after "authorizationCode" on the page Epic shows after signing in.' }
  [void](Invoke-EpicToken @{ grant_type = 'authorization_code'; code = $code; token_type = 'eg1' })
  return Get-EpicStatus
}
function Get-EpicStatus { $a = Read-EpicAuth; if ($a) { @{ connected = $true; name = $a['name']; since = $a['connected'] } } else { @{ connected = $false } } }
function Get-EpicAccess {
  if ($script:EpicToken -and $script:EpicToken.expires -gt (Now)) { return $script:EpicToken }
  $a = Read-EpicAuth; if (-not $a -or -not $a['refresh']) { return $null }
  try { [void](Invoke-EpicToken @{ grant_type = 'refresh_token'; refresh_token = $a['refresh']; token_type = 'eg1' }); return $script:EpicToken }
  catch { Log "Epic: $_"; if ("$_" -match 'invalid|expired|not found') { Remove-Item -LiteralPath $EpicAuthFile -Force -ErrorAction SilentlyContinue }; return $null }
}
# game id -> @{ minutes; src }   (Epic returns seconds played per game, keyed by the game's AppName / artifactId)
function Get-EpicPlaytime {
  $res = @{}
  $t = Get-EpicAccess; if (-not $t) { return $res }
  $rows = Invoke-RestMethod -Uri "https://library-service.live.use1a.on.epicgames.com/library/api/public/playtime/account/$($t.account)/all" -Headers @{ Authorization = "bearer $($t.access)" } -TimeoutSec 20 -ErrorAction Stop
  foreach ($r in @(foreach ($x in @($rows)) { $x })) {
    if (-not $r.artifactId) { continue }
    $res["epic-$($r.artifactId)"] = @{ minutes = [int64][math]::Floor([double]$r.totalTime / 60); src = 'epic' }
  }
  return $res
}

# Settings > App > "Start Spectrum with Windows": runs Spectrum.exe --tray at sign-in (hidden in the tray, tracking)
function Set-StartWithWindows([bool]$on) {
  $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
  $exe = Join-Path $Root 'Spectrum.exe'
  if ($on) {
    if (-not (Test-Path -LiteralPath $exe)) { throw 'Start with Windows needs the installed Spectrum app.' }
    Set-ItemProperty -Path $key -Name 'Spectrum' -Value "`"$exe`" --tray"
  } else { Remove-ItemProperty -Path $key -Name 'Spectrum' -ErrorAction SilentlyContinue }
}
function Get-StartWithWindows { [bool](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Spectrum' -ErrorAction SilentlyContinue) }

<#
  Sync launcher playtime into Spectrum.
  - Every game gets the launcher's lifetime total (storeMinutes / storeTwoWeeks / storeLastPlayed).
  - From the first sync on, any growth in the launcher's total that Spectrum did NOT see itself
    (played while Spectrum was closed, or on another PC) becomes a real session in the heatmap,
    placed so it ends at the launcher's "last played" time.
#>
$script:Rev = 0
$script:LastSync = 0
function Sync-StorePlaytime {
  $rec = @{}
  try { $sp = Get-SteamPlaytime (Get-SteamPath); foreach ($k in $sp.Keys) { $rec[$k] = $sp[$k] } } catch { Log "Steam playtime read failed: $_" }
  try { $mp = Get-MinecraftPlaytime; foreach ($k in $mp.Keys) { $rec[$k] = $mp[$k] } } catch { Log "Minecraft playtime read failed: $_" }
  try { $ip = Get-ItchPlaytime; foreach ($k in $ip.Keys) { $rec[$k] = $ip[$k] } } catch { Log "itch.io playtime read failed: $_" }
  try { $gp = Get-GalaxyPlaytime; foreach ($k in $gp.Keys) { if (-not $rec.ContainsKey($k)) { $rec[$k] = $gp[$k] } } } catch { Log "GOG Galaxy playtime read failed: $_" }
  try { $ep = Get-EpicPlaytime; foreach ($k in $ep.Keys) { if (-not $rec.ContainsKey($k) -or $rec[$k].minutes -lt $ep[$k].minutes) { if ($rec[$k] -and $rec[$k].lastPlayed) { $ep[$k].lastPlayed = $rec[$k].lastPlayed }; $rec[$k] = $ep[$k] } } } catch { Log "Epic playtime read failed: $_" }
  $now = Now; $imported = 0; $importedMs = [int64]0; $synced = 0; $changed = $false
  foreach ($g in $script:Games) {
    $r = $rec[$g.id]; if (-not $r) { continue }
    if (-not (Test-Tracked $g)) { $g.storeSync = $null; continue }   # software: no imported playtime; re-baselined if turned on later
    $synced++
    if ($g.storeMinutes -ne $r.minutes -or ($r.lastPlayed -and $g.storeLastPlayed -ne $r.lastPlayed) -or ($null -ne $r.twoWeeks -and $g.storeTwoWeeks -ne $r.twoWeeks)) { $changed = $true }
    $g.storeSource = $r.src; $g.storeMinutes = $r.minutes
    if ($null -ne $r.twoWeeks) { $g.storeTwoWeeks = $r.twoWeeks }
    if ($r.lastPlayed) { $g.storeLastPlayed = $r.lastPlayed }
    $sync = $g.storeSync
    if (-not $sync) { $g.storeSync = @{ minutes = $r.minutes; at = $now }; continue }   # baseline: history before this point stays a lifetime total
    if ($script:Running.ContainsKey($g.id)) { continue }                                 # settle once the game has exited
    $delta = [int64]$r.minutes - [int64]$sync.minutes
    if ($delta -gt 0) {
      $tracked = [int64]0
      foreach ($s in $script:Sessions) { if ($s.id -eq $g.id -and $s.end -gt $sync.at) { $tracked += $s.end - [math]::Max([int64]$s.start, [int64]$sync.at) } }
      $untracked = $delta * 60000 - $tracked
      if ($untracked -ge 120000) {
        $end = if ($r.lastPlayed -and $r.lastPlayed -gt $sync.at) { [int64]$r.lastPlayed } else { $now }
        [void]$script:Sessions.Add(@{ id = $g.id; start = $end - $untracked; end = $end; src = $r.src })
        $imported++; $importedMs += $untracked
        Log "Imported $([math]::Round($untracked / 60000)) min of $($r.src) playtime for $($g.name)"
      }
    }
    $g.storeSync = @{ minutes = $r.minutes; at = $now }
  }
  if ($synced) { Save-Library }
  if ($imported) { Save-Sessions }
  $script:LastSync = $now
  if ($changed -or $imported) { $script:Rev++ }
  return @{ synced = $synced; imported = $imported; minutes = [math]::Round($importedMs / 60000) }
}

function Scan-Steam {
  $out = New-Object System.Collections.ArrayList
  $steam = Get-SteamPath
  if (-not $steam) { return ,$out }
  $steamPlay = Get-SteamPlaytime $steam

  $libs = New-Object System.Collections.ArrayList
  [void]$libs.Add($steam)
  $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
  if (Test-Path -LiteralPath $vdf) {
    foreach ($m in [regex]::Matches([IO.File]::ReadAllText($vdf), '"path"\s+"([^"]+)"')) { [void]$libs.Add(($m.Groups[1].Value -replace '\\\\', '\')) }
  }
  $seenLib = @{}
  foreach ($lib in $libs) {
    $key = $lib.TrimEnd('\').ToLowerInvariant(); if ($seenLib[$key]) { continue }; $seenLib[$key] = 1
    $apps = Join-Path $lib 'steamapps'
    if (-not (Test-Path -LiteralPath $apps)) { Log "Steam library not available: $lib"; continue }
    foreach ($acf in Get-ChildItem -LiteralPath $apps -Filter 'appmanifest_*.acf' -File -ErrorAction SilentlyContinue) {
      $t = [IO.File]::ReadAllText($acf.FullName)
      $kv = @{}
      foreach ($m in [regex]::Matches($t, '"(\w+)"\s+"([^"]*)"')) { $k = $m.Groups[1].Value; if (-not $kv.ContainsKey($k)) { $kv[$k] = $m.Groups[2].Value } }
      $name = $kv['name']; $appid = $kv['appid']
      if (-not $appid -or $name -match '(?i)redistributable|steamworks|steamvr|proton|steam linux runtime|dedicated server|\bsdk\b|soundtrack') { continue }
      $dir = Join-Path $apps ("common\" + $kv['installdir'])
      if (-not (Test-Path -LiteralPath $dir)) { continue }
      $exe = Find-BestExe $dir $name
      $g = New-Game -Id "steam-$appid" -Name $name -Source 'steam' -Exe $exe -Dir $dir -Launch @{ type = 'uri'; target = "steam://rungameid/$appid" }
      $g.appId = $appid
      $size = [int64]0; [void][int64]::TryParse([string]$kv['SizeOnDisk'], [ref]$size); $g.sizeBytes = $size
      if ($kv['LastUpdated']) { $g.updated = [int64]$kv['LastUpdated'] * 1000 }
      if ($kv['LastPlayed'] -and $kv['LastPlayed'] -ne '0') { $g.storeLastPlayed = [int64]$kv['LastPlayed'] * 1000 }
      $sp = $steamPlay["steam-$appid"]
      if ($sp) { $g.storeMinutes = $sp.minutes; $g.storeTwoWeeks = $sp.twoWeeks; $g.storeSource = 'steam'; if ($sp.lastPlayed) { $g.storeLastPlayed = $sp.lastPlayed } }
      [void]$out.Add($g)
    }
  }
  return ,$out
}

function Scan-Epic {
  $out = New-Object System.Collections.ArrayList
  $mdir = Join-Path $env:ProgramData 'Epic\EpicGamesLauncher\Data\Manifests'
  foreach ($f in Get-ChildItem -LiteralPath $mdir -Filter *.item -File -ErrorAction SilentlyContinue) {
    try { $j = ConvertTo-Native ($Json.DeserializeObject([IO.File]::ReadAllText($f.FullName))) } catch { continue }
    if (-not $j.InstallLocation -or $j.AppName -like 'UE_*' -or -not (Test-Path -LiteralPath $j.InstallLocation)) { continue }
    if ($j.bIsIncompleteInstall) { continue }
    $exe = $null
    if ($j.LaunchExecutable) { $c = Join-Path $j.InstallLocation $j.LaunchExecutable; if (Test-Path -LiteralPath $c) { $exe = $c } }
    if (-not $exe) { $exe = Find-BestExe $j.InstallLocation $j.DisplayName }
    $uri = "com.epicgames.launcher://apps/$($j.CatalogNamespace)%3A$($j.CatalogItemId)%3A$($j.AppName)?action=launch&silent=true"
    $g = New-Game -Id "epic-$($j.AppName)" -Name $j.DisplayName -Source 'epic' -Exe $exe -Dir $j.InstallLocation -Launch @{ type = 'uri'; target = $uri }
    $g.sizeBytes = [int64]$j.InstallSize
    $g.version = if ($j.AppVersionString) { [string]$j.AppVersionString } else { $g.version }
    [void]$out.Add($g)
  }

  # New Epic Games app ("eglv2", per-user install): installs live in an append-only installations.jsonl,
  # names come from the uninstall entries it registers (EpicAppId = namespace:itemId:artifactId).
  $have = @{}; foreach ($g in $out) { $have[$g.id] = 1 }
  $names = @{}; $icons = @{}
  foreach ($u in Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue) {
    if ($u.EpicAppId) { $names[[string]$u.EpicAppId] = ([string]$u.DisplayName -replace '[\u00AE\u2122]', '').Trim(); $icons[[string]$u.EpicAppId] = $u }
  }
  $egl = (Get-ItemProperty 'HKCU:\Software\Epic Games\EpicGamesLauncher' -ErrorAction SilentlyContinue).AppDataPath
  if (-not $egl) { $egl = Join-Path $env:LOCALAPPDATA 'com.epicgames.eglv2' }
  $lastPlayed = @{}
  try { $lp = ConvertTo-Native ($Json.DeserializeObject([IO.File]::ReadAllText((Join-Path $egl 'last-played.json')))); foreach ($acct in $lp.Values) { foreach ($k in $acct.Keys) { $v = Parse-Ms $acct[$k]; if ($v -gt [int64]$lastPlayed[$k]) { $lastPlayed[$k] = $v } } } } catch {}
  $inst = [ordered]@{}
  $jl = Join-Path $egl 'installations.jsonl'
  if (Test-Path -LiteralPath $jl) {
    foreach ($line in [IO.File]::ReadAllLines($jl)) {   # later lines supersede earlier ones for the same installation
      if (-not $line.Trim()) { continue }
      try { $j = ConvertTo-Native ($Json.DeserializeObject($line)) } catch { continue }
      if ($j.installationId) { $inst[[string]$j.installationId] = $j }
    }
  }
  $seen = @{}
  foreach ($j in $inst.Values) {
    if (-not $j.complete -or -not $j.dir -or -not (Test-Path -LiteralPath $j.dir)) { continue }
    $appId = "$($j.namespace):$($j.itemId):$($j.artifactId)"; $seen[$appId] = 1
    $id = "epic-$($j.artifactId)"; if ($have[$id]) { continue }; $have[$id] = 1
    $name = if ($names[$appId]) { $names[$appId] } else { Pretty-Name (Split-Path -Leaf $j.dir) }
    $exe = $null
    if ($j.launchExecutable) { $c = Join-Path $j.dir ($j.launchExecutable -replace '/', '\'); if (Test-Path -LiteralPath $c) { $exe = $c } }
    if (-not $exe) { $exe = Find-BestExe $j.dir $name }
    $uri = "com.epicgames.launcher://apps/$($j.namespace)%3A$($j.itemId)%3A$($j.artifactId)?action=launch&silent=true"
    $g = New-Game -Id $id -Name $name -Source 'epic' -Exe $exe -Dir $j.dir -Launch @{ type = 'uri'; target = $uri }
    if ($j.version) { $g.version = ([string]$j.version -replace '^\+\+\w+\+', '') }
    if ($icons[$appId] -and $icons[$appId].EstimatedSize) { $g.sizeBytes = [int64]$icons[$appId].EstimatedSize * 1024 }
    if ($lastPlayed[$appId]) { $g.storeLastPlayed = $lastPlayed[$appId] }
    [void]$out.Add($g)
  }
  # Anything else Epic registered for uninstall (covers launcher versions whose data we can't read)
  foreach ($appId in $icons.Keys) {
    if ($seen[$appId]) { continue }
    $u = $icons[$appId]; $parts = $appId -split ':'; if ($parts.Count -lt 3) { continue }
    $dir = ([string]$u.InstallLocation).Trim('"'); if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }
    $id = "epic-$($parts[2])"; if ($have[$id]) { continue }; $have[$id] = 1
    $exe = Resolve-Exe $u.DisplayIcon; if (-not $exe) { $exe = Find-BestExe $dir $names[$appId] }
    $uri = "com.epicgames.launcher://apps/$($parts[0])%3A$($parts[1])%3A$($parts[2])?action=launch&silent=true"
    $g = New-Game -Id $id -Name $names[$appId] -Source 'epic' -Exe $exe -Dir $dir -Launch @{ type = 'uri'; target = $uri }
    if ($u.EstimatedSize) { $g.sizeBytes = [int64]$u.EstimatedSize * 1024 }
    if ($lastPlayed[$appId]) { $g.storeLastPlayed = $lastPlayed[$appId] }
    [void]$out.Add($g)
  }
  return ,$out
}

# GOG Galaxy's real client exe, from HKLM\...\GOG.com\GalaxyClient\paths (client + clientExecutable)
function Get-GalaxyClientExe {
  foreach ($k in 'HKLM:\SOFTWARE\WOW6432Node\GOG.com\GalaxyClient', 'HKLM:\SOFTWARE\GOG.com\GalaxyClient') {
    $dir = (Get-ItemProperty "$k\paths" -ErrorAction SilentlyContinue).client
    $name = (Get-ItemProperty $k -ErrorAction SilentlyContinue).clientExecutable
    if (-not $name) { $name = 'GalaxyClient.exe' }
    if ($dir) { $x = Join-Path ([string]$dir) ([string]$name); if ((Test-LaunchExe $x) -and (Test-Path -LiteralPath $x)) { return $x } }
  }
  foreach ($x in "$env:ProgramFiles\GOG Galaxy\GalaxyClient.exe", "${env:ProgramFiles(x86)}\GOG Galaxy\GalaxyClient.exe") { if (Test-Path -LiteralPath $x) { return $x } }
  return $null
}

# How to start a GOG game: the primary play task in goggame-<id>.info, else the registry exe, else the best exe in
# the folder, else through Galaxy. Never an uninstaller/setup/updater.
function Get-GogLaunch([string]$gameId, [string]$dir, [string]$regExe, [string]$launchArgs, [string]$workDir, [string]$name) {
  $exe = $null; $a = $launchArgs; $wd = $workDir
  $info = Join-Path $dir "goggame-$gameId.info"
  if ($gameId -and (Test-Path -LiteralPath $info)) {
    try {
      $j = $Json.DeserializeObject([IO.File]::ReadAllText($info))
      foreach ($t in @($j['playTasks'])) {
        if (-not $t -or -not $t['isPrimary'] -or $t['type'] -ne 'FileTask' -or -not $t['path']) { continue }
        $x = Join-Path $dir ([string]$t['path'])
        if ((Test-LaunchExe $x) -and (Test-Path -LiteralPath $x)) {
          $exe = $x; $a = [string]$t['arguments']
          $wd = if ($t['workingDir']) { Join-Path $dir ([string]$t['workingDir']) } else { Split-Path -Parent $x }
          break
        }
      }
    } catch { Log "Could not read $info : $_" }
  }
  if (-not $exe -and $regExe -and (Test-LaunchExe $regExe) -and (Test-Path -LiteralPath $regExe)) { $exe = $regExe }
  if (-not $exe) { $exe = Find-BestExe $dir $name; $a = '' ; $wd = $null }
  if ($exe) { if (-not $wd) { $wd = Split-Path -Parent $exe }; return @{ exe = $exe; launch = @{ type = 'exe'; target = $exe; args = $a; cwd = $wd } } }
  $gal = Get-GalaxyClientExe
  if ($gal -and $gameId) { return @{ exe = $null; launch = @{ type = 'exe'; target = $gal; args = "/command=runGame /gameId=$gameId /path=`"$dir`""; cwd = (Split-Path -Parent $gal) } } }
  return @{ exe = $null; launch = @{ type = 'none' } }
}

function Scan-Gog {
  $out = New-Object System.Collections.ArrayList
  foreach ($root in 'HKLM:\SOFTWARE\WOW6432Node\GOG.com\Games', 'HKLM:\SOFTWARE\GOG.com\Games') {
    foreach ($k in Get-ChildItem $root -ErrorAction SilentlyContinue) {
      $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
      if (-not $p -or -not $p.path -or -not (Test-Path -LiteralPath $p.path)) { continue }
      $r = Get-GogLaunch ([string]$p.gameID) ([string]$p.path) ([string]$p.exe) ([string]$p.launchParam) ([string]$p.workingDir) ([string]$p.gameName)
      $g = New-Game -Id "gog-$($p.gameID)" -Name ([string]$p.gameName) -Source 'gog' -Exe $r.exe -Dir ([string]$p.path) -Launch $r.launch
      $g.gogId = [string]$p.gameID
      [void]$out.Add($g)
    }
  }
  return ,$out
}

# Repair saved entries whose launch target is an uninstaller/setup/updater (from older versions of Spectrum).
function Repair-GameLaunch($g) {
  $l = $g.launch
  if (-not $l -or $l.type -ne 'exe' -or (Test-LaunchExe ([string]$l.target))) { return $false }
  $old = [string]$l.target
  if ($g.source -eq 'gog' -and $g.dir) {
    $r = Get-GogLaunch ([string]$g.gogId) ([string]$g.dir) $null $null $null ([string]$g.name)
  } else {
    $x = if ($g.dir) { Find-BestExe ([string]$g.dir) ([string]$g.name) }
    $r = if ($x) { @{ exe = $x; launch = @{ type = 'exe'; target = $x; cwd = (Split-Path -Parent $x) } } } else { @{ exe = $null; launch = @{ type = 'none' } } }
  }
  $g.launch = $r.launch
  if ($g.exe -and -not (Test-LaunchExe ([string]$g.exe))) { $g.exe = $r.exe }
  Log "Repaired launch for $($g.name): was $old, now $(if ($r.launch.target) { $r.launch.target } else { 'none' })"
  return $true
}
$repaired = 0; foreach ($g in $script:Games) { try { if (Repair-GameLaunch $g) { $repaired++ } } catch { Log "Launch repair failed for $($g.name): $_" } }
if ($repaired) { Save-Library }

# Uninstall entries from every hive, read once per scan (EA, Battle.net and Ubisoft register their games here)
function Get-UninstallEntries {
  if ($null -eq $script:ScanUninst) {
    $script:ScanUninst = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
      Where-Object { $_.DisplayName } | Select-Object DisplayName, DisplayIcon, InstallLocation, UninstallString, Publisher, EstimatedSize, PSChildName)
  }
  return $script:ScanUninst
}
function Clean-Name([string]$s) { return (($s -replace '[\u00AE\u2122\u00A9]', '') -replace '\s{2,}', ' ').Trim() }

function Scan-Ubisoft {
  $out = New-Object System.Collections.ArrayList
  $names = @{}; $sizes = @{}
  foreach ($u in Get-UninstallEntries) { if ($u.PSChildName -match '^Uplay Install (\d+)$') { $names[$Matches[1]] = Clean-Name $u.DisplayName; if ($u.EstimatedSize) { $sizes[$Matches[1]] = [int64]$u.EstimatedSize * 1024 } } }
  foreach ($k in Get-ChildItem 'HKLM:\SOFTWARE\WOW6432Node\Ubisoft\Launcher\Installs' -ErrorAction SilentlyContinue) {
    $dir = (Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue).InstallDir
    if (-not $dir) { continue }
    $dir = ([string]$dir -replace '/', '\').TrimEnd('\')
    if (-not (Test-Path -LiteralPath $dir)) { continue }
    $uid = $k.PSChildName
    $name = if ($names[$uid]) { $names[$uid] } else { Pretty-Name (Split-Path -Leaf $dir) }
    $exe = Find-BestExe $dir $name
    $g = New-Game -Id "ubi-$uid" -Name $name -Source 'ubisoft' -Exe $exe -Dir $dir -Launch @{ type = 'uri'; target = "uplay://launch/$uid/0" }
    $g.ubiId = $uid
    if ($sizes[$uid]) { $g.sizeBytes = $sizes[$uid] }
    [void]$out.Add($g)
  }
  return ,$out
}

# EA app (and leftover Origin installs): games carry __Installer\installerdata.xml with their offer ids and launch exe
function Scan-EA {
  $out = New-Object System.Collections.ArrayList
  $seen = @{}
  foreach ($u in Get-UninstallEntries) {
    $us = [string]$u.UninstallString
    if ($us -notmatch '(?i)EAInstaller|\\Origin\\|EA Desktop|\\__Installer\\' -and [string]$u.Publisher -notmatch '(?i)^Electronic Arts') { continue }
    $dir = ([string]$u.InstallLocation).Trim().Trim('"').TrimEnd('\')
    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }
    if ($dir -match '(?i)\\(EA Desktop|Origin)$' -or $dir -match '(?i)\\steamapps\\' -or $seen[$dir.ToLowerInvariant()]) { continue }
    $xmlPath = Join-Path $dir '__Installer\installerdata.xml'
    if (-not (Test-Path -LiteralPath $xmlPath)) { continue }        # the EA app's own marker; skips EA tools and non-game entries
    $seen[$dir.ToLowerInvariant()] = 1
    $name = Clean-Name $u.DisplayName
    $ids = @(); $exe = $null
    try {
      [xml]$x = [IO.File]::ReadAllText($xmlPath)
      $ids = @($x.SelectNodes('//contentIDs/contentID') | ForEach-Object { $_.InnerText.Trim() } | Where-Object { $_ })
      foreach ($fp in $x.SelectNodes('//runtime/launcher/filePath')) {
        $rel = ($fp.InnerText -replace '^\[[^\]]*\]', '').Trim().Trim('\')
        if ($rel -and $rel -match '\.exe$') { $c = Join-Path $dir $rel; if (Test-Path -LiteralPath $c) { $exe = $c; break } }
      }
      if (-not $name) { $n = $x.SelectSingleNode('//gameTitles/gameTitle'); if ($n) { $name = Clean-Name $n.InnerText } }
    } catch {}
    if (-not $exe) { $exe = Resolve-Exe $u.DisplayIcon; if ($exe -and -not $exe.StartsWith("$dir\", [StringComparison]::OrdinalIgnoreCase)) { $exe = $null } }
    if (-not $exe) { $exe = Find-BestExe $dir $name }
    if (-not $name) { $name = Pretty-Name (Split-Path -Leaf $dir) }
    $launch = if ($ids.Count) { @{ type = 'uri'; target = "origin2://game/launch?offerIds=$($ids -join ',')&autoDownload=1" } }
              elseif ($exe) { @{ type = 'exe'; target = $exe; cwd = (Split-Path -Parent $exe) } } else { @{ type = 'none' } }
    $id = if ($ids.Count) { "ea-$($ids[0])" } else { 'ea-' + (Hash $dir) }
    $g = New-Game -Id $id -Name $name -Source 'ea' -Exe $exe -Dir $dir -Launch $launch
    if ($ids.Count) { $g.eaOfferIds = $ids -join ',' }
    if ($u.EstimatedSize) { $g.sizeBytes = [int64]$u.EstimatedSize * 1024 }
    [void]$out.Add($g)
  }
  return ,$out
}

# Battle.net: games register an uninstall entry that runs "Blizzard Uninstaller.exe --uid=<product>".
# Battle.net.exe --exec="launch <code>" starts a game through the client (needed for login / anti-cheat).
$BnetCodes = @{
  prometheus = 'Pro'; wow = 'WoW'; wow_classic = 'WoWC'; wow_classic_era = 'WoWC'; diablo3 = 'D3'; fenris = 'Fen'; osi = 'OSI'
  hero = 'Hero'; s1 = 'S1'; s2 = 'S2'; hs_beta = 'WTCG'; w3 = 'W3'; viper = 'VIPR'; odin = 'ODIN'; lazarus = 'LAZR'
  zeus = 'ZEUS'; fore = 'FORE'; auks = 'AUKS'; wlby = 'WLBY'; rtro = 'RTRO'; anbs = 'ANBS'; gryphon = 'GRY'
}
function Get-BattleNetExe {
  foreach ($p in "${env:ProgramFiles(x86)}\Battle.net\Battle.net.exe", "$env:ProgramFiles\Battle.net\Battle.net.exe") { if (Test-Path -LiteralPath $p) { return $p } }
  return $null
}
function Scan-BattleNet {
  $out = New-Object System.Collections.ArrayList
  $bnet = Get-BattleNetExe
  foreach ($u in Get-UninstallEntries) {
    $us = [string]$u.UninstallString
    if ($us -notmatch '(?i)Blizzard Uninstaller|Battle\.net\\Agent') { continue }
    $um = [regex]::Match($us, '--uid=("?)([^"\s]+)\1'); if (-not $um.Success) { continue }
    $uid = $um.Groups[2].Value.ToLowerInvariant()
    if ($uid -match '^(battle\.net|bna|agent)') { continue }
    $dir = ([string]$u.InstallLocation).Trim().Trim('"').TrimEnd('\')
    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }
    $name = Clean-Name $u.DisplayName
    $exe = Find-BestExe $dir $name
    if (-not $exe) { $exe = Resolve-Exe $u.DisplayIcon }
    $code = $BnetCodes[($uid -replace '_(beta|ptr|test)$', '')]
    $launch = if ($bnet -and $code) { @{ type = 'exe'; target = $bnet; args = "--exec=`"launch $code`"" } }
              elseif ($exe) { @{ type = 'exe'; target = $exe; cwd = (Split-Path -Parent $exe) } } else { @{ type = 'none' } }
    $g = New-Game -Id "bnet-$uid" -Name $name -Source 'battlenet' -Exe $exe -Dir $dir -Launch $launch
    $g.bnetUid = $uid
    if ($u.EstimatedSize) { $g.sizeBytes = [int64]$u.EstimatedSize * 1024 }
    [void]$out.Add($g)
  }
  return ,$out
}

# Xbox app / Microsoft Store: PC Game Pass and Store games are packages that ship a MicrosoftGame.config (GDK)
function Find-AppxImage([string]$root, [string]$rel) {
  if (-not $rel) { return $null }
  $rel = $rel -replace '/', '\'
  $c = Join-Path $root $rel; if (Test-Path -LiteralPath $c) { return $c }
  $dir = Join-Path $root (Split-Path -Parent $rel); $base = [IO.Path]::GetFileNameWithoutExtension($rel)
  return (Get-ChildItem -LiteralPath $dir -Filter "$base*.png" -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 1 -ExpandProperty FullName)
}
function Scan-Xbox {
  $out = New-Object System.Collections.ArrayList
  $pkgs = @()
  try { $pkgs = @(Get-AppxPackage -ErrorAction Stop | Where-Object { -not $_.IsFramework -and $_.InstallLocation }) } catch { Log "Xbox scan: Get-AppxPackage failed: $_"; return ,$out }
  foreach ($p in $pkgs) { try {
    if ($p.Name -match '^Microsoft\.(GamingApp|GamingServices|Xbox.*|4297127D64EC6|WindowsStore)$') { continue }   # Xbox app itself; the Minecraft Launcher is in the Launchers tab
    $loc = [string]$p.InstallLocation
    $cfgPath = Join-Path $loc 'MicrosoftGame.config'
    if (-not (Test-Path -LiteralPath $cfgPath)) { continue }
    try { [xml]$x = [IO.File]::ReadAllText($cfgPath) } catch { continue }
    $game = $x.Game
    $sv = $game.ShellVisuals
    $name = [string]$sv.DefaultDisplayName
    if (-not $name -or $name -match '^ms-resource') { $name = if ($loc -match '(?i)\\XboxGames\\([^\\]+)\\') { $Matches[1] } else { [string]$p.Name } }
    $name = Clean-Name $name
    $exe = $null; $appId = $null
    foreach ($e in @($game.ExecutableList.Executable)) {
      if (-not $e -or -not $e.Name) { continue }
      $c = Join-Path $loc ([string]$e.Name)
      if (-not $appId -and $e.Id) { $appId = [string]$e.Id }
      if ($c -notmatch '(?i)\\gamelaunchhelper\.exe$' -and (Test-Path -LiteralPath $c)) { $exe = $c; if ($e.Id) { $appId = [string]$e.Id }; break }
    }
    if (-not $appId) { try { $appId = [string](@((Get-AppxPackageManifest $p).Package.Applications.Application)[0].Id) } catch {} }
    if (-not $appId) { $appId = 'Game' }
    if (-not $exe) { $exe = Find-BestExe $loc $name }
    $aumid = "$($p.PackageFamilyName)!$appId"
    $g = New-Game -Id "xbox-$($p.Name)" -Name $name -Source 'xbox' -Exe $exe -Dir $loc -Launch @{ type = 'exe'; target = "$env:WINDIR\explorer.exe"; args = "shell:AppsFolder\$aumid" }
    $g.aumid = $aumid
    if ($sv.PublisherDisplayName -and [string]$sv.PublisherDisplayName -notmatch '^ms-resource') { $g.publisher = [string]$sv.PublisherDisplayName }
    if ($p.Version) { $g.version = [string]$p.Version }
    if ($game.StoreId) { $g.storeId = [string]$game.StoreId }
    $logo = $null
    foreach ($attr in 'Square480x480Logo', 'Square150x150Logo', 'StoreLogo', 'Square44x44Logo') { $logo = Find-AppxImage $loc ([string]$sv.$attr); if ($logo) { break } }
    if ($logo) { $g.iconFile = $logo }
    [void]$out.Add($g)
  } catch { Log "Xbox scan: skipped $($p.Name): $_" } }
  return ,$out
}

# itch.io app: everything lives in butler's SQLite database (installs = "caves", with the app's own playtime)
function Read-ItchDb {
  $res = New-Object System.Collections.ArrayList
  $db = Join-Path $env:APPDATA 'itch\db\butler.db'
  if (-not (Test-Path -LiteralPath $db)) { return ,$res }
  $copy = Join-Path $DataDir 'itch-copy.db'
  Copy-Db $db $copy
  $cols = @{}
  foreach ($t in 'caves', 'games', 'install_locations') { $cols[$t] = @([SpectrumSqlite]::Query($copy, "PRAGMA table_info($t)") | ForEach-Object { $_[1] }) }
  if (-not $cols.caves.Count) { return ,$res }
  $locs = @{}; foreach ($r in [SpectrumSqlite]::Query($copy, 'SELECT id, path FROM install_locations')) { $locs[[string]$r[0]] = [string]$r[1] }
  $games = @{}
  if ($cols.games.Count) {
    foreach ($r in [SpectrumSqlite]::Query($copy, 'SELECT * FROM games')) { $h = @{}; for ($i = 0; $i -lt $cols.games.Count; $i++) { $h[$cols.games[$i]] = $r[$i] }; $games[[string]$h.id] = $h }
  }
  foreach ($r in [SpectrumSqlite]::Query($copy, 'SELECT * FROM caves')) {
    $c = @{}; for ($i = 0; $i -lt $cols.caves.Count; $i++) { $c[$cols.caves[$i]] = $r[$i] }
    $dir = $null
    if ([string]$c.custom_install_folder -match '[\\/]') { $dir = [string]$c.custom_install_folder }
    elseif ($c.install_folder_name -and $locs[[string]$c.install_location_id]) { $dir = Join-Path $locs[[string]$c.install_location_id] ([string]$c.install_folder_name) }
    $verdict = $null; if ($c.verdict) { try { $verdict = ConvertTo-Native ($Json.DeserializeObject([string]$c.verdict)) } catch {} }
    if (-not $dir -and $verdict -and $verdict.basePath) { $dir = [string]$verdict.basePath }
    if ($dir) { $dir = ($dir -replace '/', '\').TrimEnd('\') }
    $secs = [int64]0; foreach ($k in 'seconds_run', 'local_seconds_run') { $v = [int64]0; if ([int64]::TryParse([string]$c[$k], [ref]$v) -and $v -gt $secs) { $secs = $v } }
    $lp = [int64]0; foreach ($k in 'last_touched_at', 'local_last_run_at') { $v = Parse-Ms $c[$k]; if ($v -gt $lp) { $lp = $v } }
    [void]$res.Add(@{ cave = [string]$c.id; gameId = [string]$c.game_id; dir = $dir; verdict = $verdict; seconds = $secs; lastPlayed = $lp; game = $games[[string]$c.game_id] })
  }
  return ,$res
}
function Scan-Itch {
  $out = New-Object System.Collections.ArrayList
  $have = @{}
  $caves = @(); try { $caves = Read-ItchDb } catch { Log "itch.io scan failed: $_"; return ,$out }
  foreach ($c in $caves) {
    if (-not $c.gameId -or -not $c.dir -or -not (Test-Path -LiteralPath $c.dir)) { continue }
    $id = "itch-$($c.gameId)"; if ($have[$id]) { continue }; $have[$id] = 1
    $gm = $c.game
    $name = if ($gm -and $gm.title) { Clean-Name $gm.title } else { Pretty-Name (Split-Path -Leaf $c.dir) }
    $exe = $null
    if ($c.verdict -and $c.verdict.candidates) {
      foreach ($cand in @($c.verdict.candidates)) {
        if (-not $cand.path -or $cand.path -notmatch '(?i)\.exe$') { continue }
        $p = Join-Path $c.dir (([string]$cand.path) -replace '/', '\'); if (Test-Path -LiteralPath $p) { $exe = $p; break }
      }
    }
    if (-not $exe) { $exe = Find-BestExe $c.dir $name }
    $g = New-Game -Id $id -Name $name -Source 'itch' -Exe $exe -Dir $c.dir -Launch @{ type = 'uri'; target = "itch://caves/$($c.cave)/launch" }
    $g.itchCave = $c.cave
    if ($gm) {
      $cover = if ($gm.still_cover_url) { $gm.still_cover_url } else { $gm.cover_url }
      if ($cover) { $g.coverUrl = [string]$cover }
      if ($gm.short_text -and -not $g.description) { $g.description = [string]$gm.short_text }
      if ($gm.url) { $g.storeUrl = [string]$gm.url }
    }
    if ($c.verdict -and $c.verdict.totalSize) { $g.sizeBytes = [int64]$c.verdict.totalSize }
    if ($c.seconds) { $g.storeMinutes = [int64][math]::Floor($c.seconds / 60); $g.storeSource = 'itch' }
    if ($c.lastPlayed) { $g.storeLastPlayed = $c.lastPlayed }
    [void]$out.Add($g)
  }
  return ,$out
}
function Get-ItchPlaytime {
  $res = @{}
  foreach ($c in Read-ItchDb) {
    if (-not $c.gameId -or -not $c.seconds) { continue }
    $id = "itch-$($c.gameId)"; $min = [int64][math]::Floor($c.seconds / 60)
    if (-not $res.ContainsKey($id) -or $res[$id].minutes -lt $min) { $res[$id] = @{ minutes = $min; lastPlayed = $c.lastPlayed; src = 'itch' } }
  }
  return $res
}

function Scan-Folder([string]$root, $claimed) {
  $out = New-Object System.Collections.ArrayList
  if (-not (Test-Path -LiteralPath $root)) { return ,$out }
  $candidates = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)
  foreach ($d in $candidates) {
    $lp = $d.FullName.ToLowerInvariant().TrimEnd('\')
    $skip = $false
    foreach ($c in $claimed) { if ($lp -eq $c -or $lp.StartsWith("$c\") -or $c.StartsWith("$lp\")) { $skip = $true; break } }
    if ($skip -or $d.Name -match '^(\$|_?commonredist|redist|steamapps|steamlibrary|epic games|gog galaxy|ubisoft|ea desktop|battle\.net|directx|downloads?)$') { continue }
    $exe = Find-BestExe $d.FullName $d.Name
    if (-not $exe) { continue }
    $meta = Get-ExeMeta $exe
    $name = if ($meta.product -and ($meta.product -notmatch $JunkProduct) -and $meta.product.Length -lt 60 -and $meta.product -notmatch '(?i)^\d') { $meta.product } else { Pretty-Name $d.Name }
    $g = New-Game -Id ("local-" + (Hash $exe)) -Name $name -Source 'local' -Exe $exe -Dir $d.FullName -Launch @{ type = 'exe'; target = $exe; cwd = (Split-Path -Parent $exe) }
    $g.folderName = $d.Name
    [void]$out.Add($g)
  }
  # the root itself may be a single game folder
  foreach ($f in Get-ChildItem -LiteralPath $root -Filter *.exe -File -ErrorAction SilentlyContinue) {
    if ($f.BaseName -match $JunkExe) { continue }
    $meta = Get-ExeMeta $f.FullName
    $name = if ($meta.product -and ($meta.product -notmatch $JunkProduct)) { $meta.product } else { Pretty-Name $f.BaseName }
    $g = New-Game -Id ("local-" + (Hash $f.FullName)) -Name $name -Source 'local' -Exe $f.FullName -Dir $root -Launch @{ type = 'exe'; target = $f.FullName; cwd = $root } -MatchDir $false
    [void]$out.Add($g)
  }
  return ,$out
}

# ---------------------------------------------------------------- launchers (Launchers tab)
$LauncherDefs = @(
  @{ id = 'steam';      name = 'Steam';               kind = 'store';     color = '#66c0f4'; sources = @('steam');      procs = 'steam';                      match = '^Steam$';                 paths = @('{steam}\steam.exe') }
  @{ id = 'epic';       name = 'Epic Games Launcher'; kind = 'store';     color = '#e8e8e8'; sources = @('epic');       procs = 'EpicGamesLauncher';          match = '^Epic Games Launcher$';   paths = @("${env:ProgramFiles(x86)}\Epic Games\Launcher\Portal\Binaries\Win64\EpicGamesLauncher.exe", "$env:LOCALAPPDATA\Epic Games\Launcher\EpicGamesLauncher.exe") }
  @{ id = 'gog';        name = 'GOG Galaxy';          kind = 'store';     color = '#b57cff'; sources = @('gog');        procs = 'GalaxyClient';               match = '^GOG GALAXY';             paths = @('{galaxy}', "$env:ProgramFiles\GOG Galaxy\GalaxyClient.exe", "${env:ProgramFiles(x86)}\GOG Galaxy\GalaxyClient.exe") }
  @{ id = 'ubisoft';    name = 'Ubisoft Connect';     kind = 'store';     color = '#3d8bff'; sources = @('ubisoft');    procs = 'UbisoftConnect|upc';         match = '^Ubisoft Connect';        paths = @("${env:ProgramFiles(x86)}\Ubisoft\Ubisoft Game Launcher\UbisoftConnect.exe", "${env:ProgramFiles(x86)}\Ubisoft\Ubisoft Game Launcher\upc.exe") }
  @{ id = 'ea';         name = 'EA app';              kind = 'store';     color = '#ff4b4b'; sources = @('ea');         procs = 'EADesktop';                  match = '^EA app$';                paths = @("$env:ProgramFiles\Electronic Arts\EA Desktop\EA Desktop\EADesktop.exe") }
  @{ id = 'battlenet';  name = 'Battle.net';          kind = 'store';     color = '#148eff'; sources = @('battlenet');  procs = 'Battle\.net';                match = '^Battle\.net$';           paths = @("${env:ProgramFiles(x86)}\Battle.net\Battle.net Launcher.exe") }
  @{ id = 'riot';       name = 'Riot Client';         kind = 'store';     color = '#ff4655'; sources = @();             procs = 'RiotClientServices|Riot Client'; match = '^Riot';              paths = @('C:\Riot Games\Riot Client\RiotClientServices.exe') }
  @{ id = 'rockstar';   name = 'Rockstar Games Launcher'; kind = 'store'; color = '#fcaf17'; sources = @();             procs = 'RockstarService';            match = '^Rockstar Games Launcher'; paths = @("$env:ProgramFiles\Rockstar Games\Launcher\Launcher.exe") }
  @{ id = 'xbox';       name = 'Xbox';                kind = 'store';     color = '#3dd13d'; sources = @('xbox');       procs = 'XboxPcApp';                  appx = 'Microsoft.GamingApp';      paths = @() }
  @{ id = 'itch';       name = 'itch';                kind = 'store';     color = '#fa5c5c'; sources = @('itch');       procs = 'itch';                       match = '^itch$';                  paths = @('{itch}') }
  @{ id = 'minecraft';  name = 'Minecraft Launcher';  kind = 'minecraft'; color = '#7cbd4a'; sources = @('minecraft');  procs = 'Minecraft|MinecraftLauncher'; appx = 'Microsoft.4297127D64EC6'; match = '^Minecraft Launcher'; paths = @("${env:ProgramFiles(x86)}\Minecraft Launcher\MinecraftLauncher.exe", 'C:\XboxGames\Minecraft Launcher\Content\Minecraft.exe') }
  @{ id = 'curseforge'; name = 'CurseForge';          kind = 'minecraft'; color = '#f16436'; sources = @('curseforge'); procs = 'CurseForge';                 match = '^CurseForge$';            paths = @("$env:LOCALAPPDATA\Programs\CurseForge Windows\CurseForge.exe") }
  @{ id = 'modrinth';   name = 'Modrinth App';        kind = 'minecraft'; color = '#1bd96a'; sources = @('modrinth');   procs = 'Modrinth App';               match = '^Modrinth App';           paths = @("$env:LOCALAPPDATA\Modrinth App\Modrinth App.exe", "$env:ProgramFiles\Modrinth App\Modrinth App.exe") }
  @{ id = 'prism';      name = 'Prism Launcher';      kind = 'minecraft'; color = '#a3d36b'; sources = @('prism');      procs = 'prismlauncher';              match = '^Prism Launcher';         paths = @("$env:LOCALAPPDATA\Programs\PrismLauncher\prismlauncher.exe") }
)
$script:AppxCache = @{}
$script:Launchers = $null

# itch: older installs have a stub itch.exe in the install folder; current ones (installed by itch-setup) only have
# app-<version>\itch.exe. Install folder from the uninstall entry (HKCU ...\Uninstall\itch), else %LOCALAPPDATA%\itch.
function Get-ItchExe {
  $roots = New-Object System.Collections.ArrayList
  foreach ($k in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\itch', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\itch') {
    $loc = (Get-ItemProperty $k -ErrorAction SilentlyContinue).InstallLocation
    if ($loc) { [void]$roots.Add(([string]$loc).Trim('"').TrimEnd('\')) }
  }
  [void]$roots.Add("$env:LOCALAPPDATA\itch")
  foreach ($r in $roots) {
    if (-not (Test-Path -LiteralPath $r)) { continue }
    $stub = Join-Path $r 'itch.exe'; if (Test-Path -LiteralPath $stub) { return $stub }
    $best = Get-ChildItem -LiteralPath $r -Directory -Filter 'app-*' -ErrorAction SilentlyContinue |
      Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'itch.exe') } |
      Sort-Object { $v = $null; if ([version]::TryParse(($_.Name -replace '^app-', ''), [ref]$v)) { $v } else { [version]'0.0' } } -Descending | Select-Object -First 1
    if ($best) { return (Join-Path $best.FullName 'itch.exe') }
  }
  return $null
}
function Resolve-Exe([string]$s) {
  if (-not $s) { return $null }
  $s = ($s -replace ',\s*-?\d+\s*$', '').Trim().Trim('"') -replace '\\\\', '\'
  if ($s -match '\.exe$' -and (Test-LaunchExe $s) -and (Test-Path -LiteralPath $s)) { return $s }
  return $null
}
function Get-AppxInfo([string]$name) {
  if ($script:AppxCache.ContainsKey($name)) { return $script:AppxCache[$name] }
  $info = $null
  try {
    $p = Get-AppxPackage -Name $name -ErrorAction Stop | Select-Object -First 1
    if ($p) {
      $m = Get-AppxPackageManifest $p
      $app = @($m.Package.Applications.Application)[0]
      $logo = $null
      $lp = [string]$m.Package.Properties.Logo
      if ($lp) {
        $dir = Join-Path $p.InstallLocation (Split-Path -Parent $lp)
        $base = [IO.Path]::GetFileNameWithoutExtension($lp)
        $logo = Get-ChildItem -LiteralPath $dir -Filter "$base*.png" -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 1 -ExpandProperty FullName
      }
      $info = @{ aumid = "$($p.PackageFamilyName)!$($app.Id)"; dir = [string]$p.InstallLocation; logo = $logo }
    }
  } catch {}
  $script:AppxCache[$name] = $info
  return $info
}

function Get-Launchers {
  if (-not $script:UninstCache -or (Now) - $script:UninstAt -gt 300000) {
    $script:UninstCache = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
      Where-Object { $_.DisplayName } | Select-Object DisplayName, DisplayIcon, InstallLocation, PSChildName)
    $script:UninstAt = Now
  }
  $uninst = $script:UninstCache
  $procNames = @{}; foreach ($p in Get-Process) { $procNames[$p.ProcessName] = 1 }
  $steam = Get-SteamPath
  $out = New-Object System.Collections.ArrayList
  foreach ($d in $LauncherDefs) {
    $exe = $null; $launch = $null; $iconFile = $null
    foreach ($p in $d.paths) {
      if ($p -like '{steam}*') { if (-not $steam) { continue }; $p = $p.Replace('{steam}', $steam) }
      if ($p -eq '{galaxy}') { $p = Get-GalaxyClientExe; if (-not $p) { continue } }
      if ($p -eq '{itch}') { $p = Get-ItchExe; if (-not $p) { continue } }
      if ((Test-LaunchExe $p) -and (Test-Path -LiteralPath $p)) { $exe = $p; break }
    }
    if (-not $exe -and $d.match) {
      foreach ($u in $uninst) {
        if ($u.DisplayName -notmatch $d.match) { continue }
        if ($u.PSChildName -match '^Overwolf_(\w+)$') {            # Overwolf-hosted app (CurseForge)
          $ow = "${env:ProgramFiles(x86)}\Overwolf\OverwolfLauncher.exe"
          if (Test-Path -LiteralPath $ow) { $exe = $ow; $launch = @{ type = 'exe'; target = $ow; args = "-launchapp $($Matches[1]) -from-desktop" } }
          $ico = ([string]$u.DisplayIcon).Trim('"'); if ($ico -and (Test-Path -LiteralPath $ico)) { $iconFile = $ico }
          break
        }
        $exe = Resolve-Exe $u.DisplayIcon
        if (-not $exe -and $u.InstallLocation) { $c = Get-ChildItem -LiteralPath ([string]$u.InstallLocation).Trim('"') -Filter *.exe -ErrorAction SilentlyContinue | Where-Object { (Test-LaunchExe $_.Name) -and $_.BaseName -notmatch '(?i)helper' } | Sort-Object Length -Descending | Select-Object -First 1; if ($c) { $exe = $c.FullName } }
        if ($exe -and -not (Test-LaunchExe $exe)) { $exe = $null }
        if ($exe) { break }
      }
    }
    $appx = if ($d.appx) { Get-AppxInfo $d.appx }
    if ($appx) { $launch = @{ type = 'exe'; target = "$env:WINDIR\explorer.exe"; args = "shell:AppsFolder\$($appx.aumid)" }; if (-not $exe -and $appx.logo) { $iconFile = $appx.logo } }
    if (-not $launch -and $exe) { $launch = @{ type = 'exe'; target = $exe } }
    $running = $false; foreach ($n in $procNames.Keys) { if ($n -match "^($($d.procs))$") { $running = $true; break } }
    $dir = if ($exe -and $exe -notmatch '(?i)\\overwolf\\') { Split-Path -Parent $exe } elseif ($appx) { $appx.dir } else { $null }
    [void]$out.Add(@{
      id = $d.id; name = $d.name; kind = $d.kind; color = $d.color; sources = $d.sources
      installed = [bool]$launch; running = ($running -and [bool]$launch); exe = $exe; dir = $dir; launch = $launch; iconFile = $iconFile
    })
  }
  $script:Launchers = $out
  return ,$out
}
function Find-Launcher([string]$id) { if (-not $script:Launchers) { [void](Get-Launchers) }; foreach ($l in $script:Launchers) { if ($l.id -eq $id) { return $l } }; return $null }

# ---------------------------------------------------------------- Minecraft instances (CurseForge, Modrinth, Prism, official launcher)
function Get-ModCount([string]$dir) { @(Get-ChildItem -LiteralPath (Join-Path $dir 'mods') -Filter *.jar -File -ErrorAction SilentlyContinue).Count }
function Parse-Ms($v) {
  if (-not $v) { return [int64]0 }
  $d = [DateTimeOffset]::MinValue
  if ([DateTimeOffset]::TryParse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$d)) { if ($d.Year -gt 1971) { return $d.ToUnixTimeMilliseconds() } }
  return [int64]0
}
function Split-Loader([string]$s) {   # "fabric-0.19.5-26.1.2" -> Fabric 0.19.5
  if ($s -match '^(fabric|forge|neoforge|quilt)-([^-]+)') { return (Get-Culture).TextInfo.ToTitleCase($Matches[1]) + ' ' + $Matches[2] }
  return $s
}

# Returns a list of instance records (one per modpack / profile) with the launcher's own playtime.
function Get-MinecraftData {
  $out = New-Object System.Collections.ArrayList
  # CurseForge
  $cfRoot = Join-Path $env:USERPROFILE 'curseforge\minecraft\Instances'
  foreach ($d in Get-ChildItem -LiteralPath $cfRoot -Directory -ErrorAction SilentlyContinue) {
    $f = Join-Path $d.FullName 'minecraftinstance.json'
    if (-not (Test-Path -LiteralPath $f)) { continue }
    try { $j = $Json.DeserializeObject([IO.File]::ReadAllText($f)) } catch { continue }   # raw dictionary: these files are large
    $r = @{ id = 'cf-' + (Hash $d.FullName); name = $(if ($j.name) { [string]$j.name } else { $d.Name }); src = 'curseforge'; launcher = 'curseforge'; dir = $d.FullName
      minutes = [int64]([double]$j.timePlayed / 60000); lastPlayed = (Parse-Ms $j.lastPlayed); sessions = $j.playedCount
      mc = @{ version = [string]$j.gameVersion; loader = (Split-Loader ([string]$j.baseModLoader.name)); mods = @($j.installedAddons).Count; pack = $(if ($j.installedModpack) { [string]$j.installedModpack.name }) } }
    if ($j.installedModpack -and $j.installedModpack.thumbnailUrl) { $r.coverUrl = [string]$j.installedModpack.thumbnailUrl }
    if ($j.profileImagePath -and (Test-Path -LiteralPath ([string]$j.profileImagePath))) { $r.iconFile = [string]$j.profileImagePath }
    [void]$out.Add($r)
  }
  # Modrinth App (SQLite: new "instances" schema, older "profiles" schema)
  foreach ($root in (Join-Path $env:APPDATA 'ModrinthApp'), (Join-Path $env:APPDATA 'com.modrinth.theseus')) {
    $db = Join-Path $root 'app.db'
    if (-not (Test-Path -LiteralPath $db)) { continue }
    try {
      $copy = Join-Path $DataDir 'modrinth-copy.db'
      Copy-Db $db $copy
      $tables = @([SpectrumSqlite]::Query($copy, "SELECT name FROM sqlite_master WHERE type='table'") | ForEach-Object { $_[0] })
      $t = if ($tables -contains 'instances') { 'instances' } elseif ($tables -contains 'profiles') { 'profiles' } else { $null }
      if (-not $t) { continue }
      $cols = @([SpectrumSqlite]::Query($copy, "PRAGMA table_info($t)") | ForEach-Object { $_[1] })
      $sets = @{}   # new schema: version + loader live in the applied content set
      if ($tables -contains 'instance_content_sets') { foreach ($cs in [SpectrumSqlite]::Query($copy, 'SELECT id, game_version, loader, loader_version FROM instance_content_sets')) { $sets[[string]$cs[0]] = $cs } }
      foreach ($row in [SpectrumSqlite]::Query($copy, "SELECT * FROM $t")) {
        $h = @{}; for ($i = 0; $i -lt $cols.Count; $i++) { $h[$cols[$i]] = $row[$i] }
        if (-not $h.path) { continue }
        $dir = Join-Path $root "profiles\$($h.path)"
        $secs = [int64]0; foreach ($k in 'submitted_time_played', 'recent_time_played') { $v = [int64]0; if ([int64]::TryParse([string]$h[$k], [ref]$v)) { $secs += $v } }
        $lp = [int64]0; [void][int64]::TryParse([string]$h.last_played, [ref]$lp)
        $r = @{ id = 'mr-' + (Hash $dir); name = $(if ($h.name) { $h.name } else { $h.path }); src = 'modrinth'; launcher = 'modrinth'; dir = $dir
          minutes = [int64]($secs / 60); lastPlayed = $lp * 1000
          mc = @{ version = [string]$h.game_version; loader = $(if ($h.mod_loader) { (Get-Culture).TextInfo.ToTitleCase([string]$h.mod_loader) }); mods = (Get-ModCount $dir) } }
        if ($h.icon_path -and (Test-Path -LiteralPath $h.icon_path)) { $r.iconFile = $h.icon_path }
        $cs = if ($h.applied_content_set_id) { $sets[[string]$h.applied_content_set_id] }
        if ($cs) {
          if ($cs[1]) { $r.mc.version = [string]$cs[1] }
          if ($cs[2]) { $r.mc.loader = ((Get-Culture).TextInfo.ToTitleCase([string]$cs[2]) + ' ' + [string]$cs[3]).Trim() -replace '^Vanilla.*', 'Vanilla' }
        }
        if (-not $r.mc.version -and $h.path -match '^\d+\.\d+(\.\d+)?$') { $r.mc.version = $h.path }
        [void]$out.Add($r)
      }
    } catch { Log "Modrinth read failed: $_" }
  }
  # Prism Launcher (and MultiMC-style instance.cfg)
  $prismRoot = Join-Path $env:APPDATA 'PrismLauncher'
  foreach ($d in Get-ChildItem -LiteralPath (Join-Path $prismRoot 'instances') -Directory -ErrorAction SilentlyContinue) {
    $cfg = Join-Path $d.FullName 'instance.cfg'
    if (-not (Test-Path -LiteralPath $cfg)) { continue }
    $kv = @{}; foreach ($line in [IO.File]::ReadAllLines($cfg)) { if ($line -match '^([^=\[]+)=(.*)$') { $kv[$Matches[1].Trim()] = $Matches[2] } }
    $ver = $null; $loader = $null
    $pack = Join-Path $d.FullName 'mmc-pack.json'
    if (Test-Path -LiteralPath $pack) {
      try {
        foreach ($c in (ConvertTo-Native ($Json.DeserializeObject([IO.File]::ReadAllText($pack)))).components) {
          switch ($c.uid) {
            'net.minecraft' { $ver = $c.version }
            'net.fabricmc.fabric-loader' { $loader = "Fabric $($c.version)" }
            'net.minecraftforge' { $loader = "Forge $($c.version)" }
            'net.neoforged' { $loader = "NeoForge $($c.version)" }
            'org.quiltmc.quilt-loader' { $loader = "Quilt $($c.version)" }
          }
        }
      } catch {}
    }
    $secs = [int64]0; [void][int64]::TryParse([string]$kv.totalTimePlayed, [ref]$secs)
    $lp = [int64]0; [void][int64]::TryParse([string]$kv.lastLaunchTime, [ref]$lp)
    $gameDir = if (Test-Path -LiteralPath (Join-Path $d.FullName 'minecraft')) { Join-Path $d.FullName 'minecraft' } else { Join-Path $d.FullName '.minecraft' }
    $r = @{ id = 'prism-' + (Hash $d.FullName); name = $(if ($kv.name) { $kv.name } else { $d.Name }); src = 'prism'; launcher = 'prism'; dir = $d.FullName; prismId = $d.Name
      minutes = [int64]($secs / 60); lastPlayed = $lp; mc = @{ version = $ver; loader = $loader; mods = (Get-ModCount $gameDir) } }
    if ($kv.iconKey) { $ic = Join-Path $prismRoot "icons\$($kv.iconKey).png"; if (Test-Path -LiteralPath $ic) { $r.iconFile = $ic } }
    [void]$out.Add($r)
  }
  # Official launcher: vanilla Java Edition in %APPDATA%\.minecraft
  $mcDir = Join-Path $env:APPDATA '.minecraft'
  $lpf = Join-Path $mcDir 'launcher_profiles.json'
  if (Test-Path -LiteralPath $lpf) {
    $last = [int64]0
    try { $j = ConvertTo-Native ($Json.DeserializeObject([IO.File]::ReadAllText($lpf))); foreach ($p in $j.profiles.Values) { $v = Parse-Ms $p.lastUsed; if ($v -gt $last) { $last = $v } } } catch {}
    [void]$out.Add(@{ id = 'mc-java'; name = 'Minecraft: Java Edition'; src = 'minecraft'; launcher = 'minecraft'; dir = $mcDir; lastPlayed = $last
      mc = @{ version = 'Latest release'; loader = 'Vanilla'; mods = (Get-ModCount $mcDir) } })
  }
  return ,$out
}

function Scan-Minecraft {
  $out = New-Object System.Collections.ArrayList
  [void](Get-Launchers)
  $mcData = Get-MinecraftData; foreach ($r in $mcData) {
    $l = Find-Launcher $r.launcher
    $launch = if ($r.prismId -and $l -and $l.exe) { @{ type = 'exe'; target = $l.exe; args = "--launch `"$($r.prismId)`"" } }
              elseif ($l -and $l.launch) { $x = $l.launch.Clone(); $x.hint = "Press Play on '$($r.name)' in $($l.name)"; $x }
              else { @{ type = 'none' } }
    $g = @{ id = $r.id; name = $r.name; source = $r.src; dir = $r.dir; matchDir = $false; cmdMatch = $r.dir; launch = $launch; launcher = $r.launcher
            engine = 'Minecraft (Java)'; mc = $r.mc; publisher = $(if ($l) { $l.name }); iconExe = $(if ($l) { $l.exe }) }
    foreach ($k in 'iconFile', 'coverUrl') { if ($r[$k]) { $g[$k] = $r[$k] } }
    if ($r.lastPlayed) { $g.storeLastPlayed = $r.lastPlayed }
    if ($null -ne $r.minutes) { $g.storeMinutes = $r.minutes; $g.storeSource = $r.src }
    [void]$out.Add($g)
  }
  return ,$out
}

function Get-MinecraftPlaytime {
  $res = @{}
  $mcData = Get-MinecraftData; foreach ($r in $mcData) { if ($null -ne $r.minutes) { $res[$r.id] = @{ minutes = $r.minutes; lastPlayed = $r.lastPlayed; src = $r.src } } }
  return $res
}

# ---------------------------------------------------------------- scan jobs (run one at a time so the UI gets real progress)
$script:ScanBuffer = $null
function Get-ScanJobs {
  $jobs = New-Object System.Collections.ArrayList
  $s = $script:Settings.stores
  if ($s.steam -ne $false)     { [void]$jobs.Add(@{ key = 'steam';     label = 'Steam library' }) }
  if ($s.epic -ne $false)      { [void]$jobs.Add(@{ key = 'epic';      label = 'Epic Games' }) }
  if ($s.gog -ne $false)       { [void]$jobs.Add(@{ key = 'gog';       label = 'GOG Galaxy' }) }
  if ($s.ubisoft -ne $false)   { [void]$jobs.Add(@{ key = 'ubisoft';   label = 'Ubisoft Connect' }) }
  if ($s.ea -ne $false)        { [void]$jobs.Add(@{ key = 'ea';        label = 'EA app' }) }
  if ($s.battlenet -ne $false) { [void]$jobs.Add(@{ key = 'battlenet'; label = 'Battle.net' }) }
  if ($s.xbox -ne $false)      { [void]$jobs.Add(@{ key = 'xbox';      label = 'Xbox / Microsoft Store' }) }
  if ($s.itch -ne $false)      { [void]$jobs.Add(@{ key = 'itch';      label = 'itch.io' }) }
  if ($s.minecraft -ne $false) { [void]$jobs.Add(@{ key = 'minecraft'; label = 'Minecraft (CurseForge, Modrinth, Prism, official)' }) }
  foreach ($f in $script:Settings.folders) { [void]$jobs.Add(@{ key = "folder:$f"; label = $f }) }
  $script:ScanBuffer = New-Object System.Collections.ArrayList
  $script:ScanUninst = $null
  return ,$jobs
}
function Invoke-ScanJob([string]$key) {
  if ($null -eq $script:ScanBuffer) { $script:ScanBuffer = New-Object System.Collections.ArrayList }
  $found = switch -Regex ($key) {
    '^steam$'   { Scan-Steam }
    '^epic$'    { Scan-Epic }
    '^gog$'     { Scan-Gog }
    '^ubisoft$' { Scan-Ubisoft }
    '^ea$'        { Scan-EA }
    '^battlenet$' { Scan-BattleNet }
    '^xbox$'      { Scan-Xbox }
    '^itch$'      { Scan-Itch }
    '^minecraft$' { Scan-Minecraft }
    '^folder:(.+)$' {
      $root = $Matches[1]   # capture now: launcher detection below runs its own -match and overwrites $Matches
      $claimed = @($script:ScanBuffer | Where-Object { $_.source -ne 'local' -and $_.dir } | ForEach-Object { $_.dir.ToLowerInvariant().TrimEnd('\') })
      # launchers themselves (e.g. C:\XboxGames\Minecraft Launcher) live in the Launchers tab, not the library
      if (-not $script:Launchers) { [void](Get-Launchers) }
      $claimed += @($script:Launchers | Where-Object { $_.exe -and $_.exe -notmatch '(?i)\\overwolf\\' } | ForEach-Object { (Split-Path -Parent $_.exe).ToLowerInvariant().TrimEnd('\') })
      Scan-Folder $root $claimed
    }
  }
  $names = New-Object System.Collections.ArrayList
  $n = 0
  foreach ($g in @($found)) {
    if (-not $g -or -not $g.id) { continue }
    if ($script:ScanBuffer | Where-Object { $_.id -eq $g.id }) { continue }
    # one install folder = one game: an EA game bought on Steam is already listed by the Steam scan
    if ($g.dir -and $g.source -ne 'local') { $gd = $g.dir.ToLowerInvariant().TrimEnd('\'); if ($script:ScanBuffer | Where-Object { $_.dir -and $_.dir.ToLowerInvariant().TrimEnd('\') -eq $gd }) { continue } }
    [void]$script:ScanBuffer.Add($g); $n++
    if ($names.Count -lt 6) { [void]$names.Add($g.name) }
  }
  return @{ found = $n; names = $names }
}
function Complete-Scan {
  $old = @{}; foreach ($g in $script:Games) { $old[$g.id] = $g }
  $new = New-Object System.Collections.ArrayList
  $added = 0
  $now = Now
  foreach ($g in $script:ScanBuffer) {
    if ($script:Settings.ignored -contains $g.id) { continue }
    $o = $old[$g.id]
    if ($o) {
      foreach ($k in 'favorite', 'hidden', 'customName', 'addedAt', 'customCover', 'notes', 'storeSync', 'trackPlaytime') { if ($null -ne $o[$k]) { $g[$k] = $o[$k] } }
      $old.Remove($g.id)
    } else { $g.addedAt = $now; $added++ }
    [void]$new.Add($g)
  }
  # keep manually added games that still exist on disk
  foreach ($o in @($old.Values)) { if ($o.source -eq 'manual' -and $o.exe -and (Test-Path -LiteralPath $o.exe)) { [void]$new.Add($o); $old.Remove($o.id) } }
  $removed = $old.Count
  $script:Games = $new
  $script:ScanBuffer = $null
  $script:Settings.lastScan = $now
  Save-Library; Save-Settings; Rebuild-Index
  if ($script:ArtDir) { try { Request-ArtResolve } catch { Log "Artwork: $_" } }   # metadata.ps1: fill missing names/art/details
  try { [void](Sync-StorePlaytime) } catch { Log "Playtime sync failed: $_" }
  return @{ added = $added; removed = $removed; total = $new.Count }
}

# ---------------------------------------------------------------- playtime tracking
$script:Running   = @{}   # id -> live session hashtable
$script:Launching = @{}   # id -> launch timestamp
$script:ExeIndex  = @{}
$script:DirIndex  = @{}
$script:EdgeMiss  = 0
$script:LastSave  = 0
$script:Alive     = $true
$script:Started   = Now
$script:AppWindow = $false
$script:RunPids   = @{}   # id -> process ids matched to the game on the last tick (used by "Close game")
$script:Closing   = @{}   # id -> @{ at; procs; forced; failed } while a close request is in progress
$script:Missing   = @{}   # id -> when a running game's processes were first missing (stop is debounced)
$script:Detected  = @{}   # id -> $true when the game was already running / started outside Spectrum
$script:NameIndex = @{}   # exe base name -> id, fallback when a process's path can't be read (elevated / protected)
# launchers, platform services and helpers: never counted as a game when matched by folder or by name
$NotGameProc = '^(steam|steamwebhelper|steamservice|steamerrorreporter.*|gameoverlayui.*|epicgameslauncher|epicwebhelper|epiconlineservices.*|eosoverlayrenderer.*|galaxyclient.*|gogalaxy.*|upc|ubisoftconnect|uplaywebcore|ubisoftgamelauncher.*|uplayservice|eadesktop|eabackgroundservice|ealocalhostsvc|eaconnect.*|origin.*|battle\.net.*|blizzard.*|agent|riotclient.*|rockstarservice|socialclubhelper|playgtav|itch|minecraftlauncher|curseforge|overwolf.*|modrinth app|prismlauncher|xboxpcapp|gamingservices.*|gamebar.*|unitycrashhandler(32|64)?|crashreportclient|crashpad_handler|.*crashhandler.*|easyanticheat.*|eac_?launcher|beservice.*|battleye.*|vc_?redist.*|dxsetup|unins.*|msedge|msedgewebview2|spectrum|powershell|pwsh|cmd|conhost|explorer)$'

# Background tools and non-games (Wallpaper Engine, SteamVR, soundtracks, SDKs, dedicated servers) are "software":
# listed, but not tracked as playtime unless "Track playtime" is turned on for them (trackPlaytime overrides).
$SoftwareAppIds = @('431960', '993090', '250820', '1070560', '228980', '1391110', '1628350', '1493710')
$SoftwareName = '(?i)(wallpaper engine|lossless scaling|steamvr|soundtrack|\bost\b|dedicated server|\bsdk\b|redistributable|steamworks common|benchmark|\bmod tools?\b)'
function Test-Software($g) { return [bool](($g.appId -and $SoftwareAppIds -contains [string]$g.appId) -or ([string]$g.name -match $SoftwareName)) }
function Test-Tracked($g) { if ($null -ne $g.trackPlaytime) { return [bool]$g.trackPlaytime }; return -not $g.software }
function Get-VisibleSessions {
  $off = @{}; foreach ($g in $script:Games) { if (-not (Test-Tracked $g)) { $off[$g.id] = $true } }
  if (-not $off.Count) { return $script:Sessions }
  return ,@($script:Sessions | Where-Object { -not $off.ContainsKey($_.id) })
}

function Rebuild-Index {
  foreach ($g in $script:Games) { $g.software = Test-Software $g }
  $script:ExeIndex = @{}; $script:DirIndex = @{}
  $names = @{}
  foreach ($g in $script:Games) {
    if (-not $g.exe -or -not (Test-Tracked $g)) { continue }
    $n = [IO.Path]::GetFileNameWithoutExtension([string]$g.exe).ToLowerInvariant()
    if ($n.Length -lt 4 -or $n -match '^(game|launcher|start|play|main|app|client|run|win64|x64|setup)$' -or $n -match $NotGameProc) { continue }
    if ($names.ContainsKey($n)) { $names[$n] = $null } else { $names[$n] = $g.id }   # ambiguous names are not used
  }
  $script:NameIndex = @{}; foreach ($k in $names.Keys) { if ($names[$k]) { $script:NameIndex[$k] = $names[$k] } }
  $cmd = New-Object System.Collections.ArrayList
  foreach ($g in $script:Games) { if ($g.cmdMatch -and (Test-Tracked $g)) { $n = (([string]$g.cmdMatch).ToLowerInvariant().TrimEnd('\') -replace '/', '\'); [void]$cmd.Add(@{ needle = $n; id = $g.id }) } }
  $script:CmdIndex = @($cmd | Sort-Object { $_.needle.Length } -Descending)
  foreach ($g in $script:Games) {
    if (-not (Test-Tracked $g)) { continue }
    if ($g.exe) { $script:ExeIndex[$g.exe.ToLowerInvariant()] = $g.id }
    if ($g.dir -and $g.matchDir) {
      $d = $g.dir.ToLowerInvariant().TrimEnd('\')
      if (($d -split '\\').Count -ge 3) { $script:DirIndex[$d] = $g.id }   # never index a drive root or top-level folder
    }
  }
}

# pid -> command line, ONLY for processes with the given names (Java / browser). Read once per process, directly
# from that process - no WMI, which opens every process on the system to answer a query.
$script:CmdCache = @{}
function Get-CommandLines($procs, $names) {
  $res = @{}
  if (-not $names) { $script:CmdCache = @{}; return $res }
  $next = @{}
  foreach ($r in $procs) {
    if ($names -notcontains [string]$r[1]) { continue }
    $key = "$([int]$r[0]):$([int64]$r[4])"
    $cl = if ($script:CmdCache.ContainsKey($key)) { $script:CmdCache[$key] } else { [string][SpectrumProcs]::CommandLine([int]$r[0]) }
    $next[$key] = $cl; $res[[int]$r[0]] = $cl
  }
  $script:CmdCache = $next
  return $res
}

function Update-Tracking {
  $now = Now
  $seen = @{}
  $pids = @{}
  $edgeAlive = $false
  # One process list per tick covers everything: games Spectrum launched, games that were already running when
  # Spectrum started, and games started outside Spectrum while it is open (all matched by path, so no double-tracking).
  # (a fast native snapshot: the old WMI query with command lines took 0.5-1.2 s per tick and blocked the UI's requests)
  $procs = [SpectrumProcs]::Snapshot()
  # command lines are only needed for Java (Minecraft instances) and, without Spectrum.exe, the Edge app window
  $want = @()
  if ($script:CmdIndex) { $want += 'javaw.exe', 'java.exe' }
  if ($script:AppWindow -and -not $Hosted) { $want += 'msedge.exe', 'chrome.exe' }
  $cmd = Get-CommandLines $procs $want
  foreach ($row in $procs) {
    $p = @{ ProcessId = [int]$row[0]; Name = [string]$row[1]; ExecutablePath = $row[2]; CommandLine = $cmd[[int]$row[0]] }
    if ($Hosted -and $p.Name -eq 'Spectrum.exe') { $edgeAlive = $true }
    if ($script:AppWindow -and $p.Name -eq 'msedge.exe' -and $p.CommandLine -and $p.CommandLine.Contains($EdgeProfile)) { $edgeAlive = $true }
    $id = $null
    if ($script:CmdIndex -and $p.Name -match '^javaw?\.exe$' -and $p.CommandLine) {   # Minecraft: match the instance folder in the JVM command line
      $cl = $p.CommandLine.ToLowerInvariant() -replace '/', '\'
      foreach ($c in $script:CmdIndex) { if ($cl.Contains($c.needle)) { $id = $c.id; break } }
    }
    if (-not $id) {
      $path = $p.ExecutablePath
      if ($path) {
        $lp = $path.ToLowerInvariant()
        $id = $script:ExeIndex[$lp]                                  # exact game exe always counts
        if (-not $id -and [IO.Path]::GetFileNameWithoutExtension($lp) -notmatch $NotGameProc) {
          $d = [IO.Path]::GetDirectoryName($lp)
          for ($i = 0; $i -lt 8 -and $d; $i++) { $id = $script:DirIndex[$d]; if ($id) { break }; $d = [IO.Path]::GetDirectoryName($d) }
        }
      } elseif ($p.Name -and $p.ProcessId -gt 4) {
        # path not readable (elevated / anti-cheat protected): fall back to a unique exe name
        $id = $script:NameIndex[[IO.Path]::GetFileNameWithoutExtension([string]$p.Name).ToLowerInvariant()]
      }
    }
    if ($id) {
      $seen[$id] = $true
      if (-not $pids.ContainsKey($id)) { $pids[$id] = New-Object System.Collections.ArrayList }
      [void]$pids[$id].Add([int]$p.ProcessId)
    }
  }
  $script:RunPids = $pids
  $dirty = $false
  foreach ($id in @($seen.Keys)) {
    $script:Missing.Remove($id)
    if ($script:Running.ContainsKey($id)) { $script:Running[$id].end = $now }
    else {
      # back within 3 minutes (Spectrum restarted, or the game swapped processes): continue that session, no new toast
      $prev = $null
      foreach ($x in $script:Sessions) { if ($x.id -eq $id -and -not $x.src -and $now - [int64]$x.end -lt 180000 -and (-not $prev -or $x.end -gt $prev.end)) { $prev = $x } }
      if ($prev) { $prev.end = $now; $script:Running[$id] = $prev; $script:Launching.Remove($id); Log "Resumed tracking $id"; continue }
      $s = @{ id = $id; start = $now; end = $now }
      [void]$script:Sessions.Add($s); $script:Running[$id] = $s; $dirty = $true
      $ext = -not $script:Launching.ContainsKey($id)
      if ($ext) { $script:Detected[$id] = $true }
      $script:Launching.Remove($id)
      Log ("Started tracking $id" + $(if ($ext) { ' (already running / started outside Spectrum)' } else { '' }))
    }
  }
  foreach ($id in @($script:Running.Keys)) {
    if (-not $seen.ContainsKey($id)) {
      # only ends after its processes have been gone for 20 s: games swap processes while loading / restarting
      if (-not $script:Missing.ContainsKey($id)) { $script:Missing[$id] = $now }
      if ($now - $script:Missing[$id] -lt 20000) { continue }
      $script:Missing.Remove($id)
      $s = $script:Running[$id]; $script:Running.Remove($id); $script:Detected.Remove($id)
      if (($s.end - $s.start) -lt 20000) { $script:Sessions.Remove($s) }
      $dirty = $true
      Log "Stopped tracking $id ($([math]::Round(($s.end - $s.start)/60000,1)) min)"
      $script:LastSync = [math]::Min($script:LastSync, $now - 270000)   # launchers write playtime on exit: re-sync in ~30 s
    }
  }
  foreach ($id in @($script:Launching.Keys)) { if ($now - $script:Launching[$id] -gt 90000) { $script:Launching.Remove($id) } }
  if ($dirty -or ($script:Running.Count -gt 0 -and $now - $script:LastSave -gt 60000)) { Save-Sessions; $script:LastSave = $now }

  # quit once the window has been closed and nothing is being tracked
  if ($script:AppWindow -and ($now - $script:Started) -gt 20000) {
    if ($edgeAlive) { $script:EdgeMiss = 0 } else { $script:EdgeMiss++ }
    if ($script:EdgeMiss -ge 2 -and $script:Running.Count -eq 0) { Log 'Window closed - exiting.'; $script:Alive = $false }
  }
}

# ---------------------------------------------------------------- actions
function Find-Game([string]$id) { foreach ($g in $script:Games) { if ($g.id -eq $id) { return $g } }; return $null }

function Start-Game($g) {
  if (Repair-GameLaunch $g) { Save-Library }
  $l = $g.launch
  if ($l.type -eq 'none') { throw "No launcher found to start $($g.name)" }
  if ($l.type -eq 'uri') { Start-Process $l.target }
  else {
    $wd = if ($l.cwd) { $l.cwd } else { Split-Path -Parent $l.target }
    if ($l.args) { Start-Process -FilePath $l.target -ArgumentList $l.args -WorkingDirectory $wd }
    else { Start-Process -FilePath $l.target -WorkingDirectory $wd }
  }
  $script:Launching[$g.id] = Now
  Log "Launched $($g.name)"
}

# ---------------------------------------------------------------- closing a running game
# The game's processes (as matched by Update-Tracking) plus everything they started, from the handle-free snapshot.
# Entries are @{ pid; start; name } - the start time guards against a process id being reused by something else.
function Get-ProcessTree($roots) {
  $kids = @{}; $info = @{}
  foreach ($r in [SpectrumProcs]::Snapshot()) {
    $procId = [int]$r[0]; $pp = [int]$r[3]
    $info[$procId] = @{ pid = $procId; name = [string]$r[1]; start = [int64]$r[4] }
    if (-not $kids.ContainsKey($pp)) { $kids[$pp] = New-Object System.Collections.ArrayList }
    [void]$kids[$pp].Add($procId)
  }
  $all = New-Object System.Collections.ArrayList; $q = New-Object System.Collections.Queue; $seen = @{}
  foreach ($r in $roots) { $r = [int]$r; if (-not $seen.ContainsKey($r)) { $seen[$r] = 1; $q.Enqueue($r) } }
  while ($q.Count) {
    $x = $q.Dequeue()
    if ($x -gt 4 -and $x -ne $PID -and $info.ContainsKey($x)) { [void]$all.Add($info[$x]) }
    if ($kids.ContainsKey($x)) { foreach ($c in $kids[$x]) { if ($c -ne $x -and -not $seen.ContainsKey($c)) { $seen[$c] = 1; $q.Enqueue($c) } } }
  }
  return ,$all
}
# Which of these processes are still running (same id AND same start time), from the handle-free snapshot.
function Get-AliveProcs($procs) {
  $now = @{}; foreach ($r in [SpectrumProcs]::Snapshot()) { $now["$([int]$r[0]):$([int64]$r[4])"] = 1 }
  return @($procs | Where-Object { $now.ContainsKey("$($_.pid):$($_.start)") })
}
# Games protected by anti-cheat (Easy Anti-Cheat, BattlEye, Vanguard, ...): Spectrum never opens a handle to them,
# so it can only ask them to close through their windows - never force-close.
$AntiCheatDirs = '^(EasyAntiCheat.*|BattlEye|BEService|EAC|EasyAntiCheat_EOS|AntiCheatExpert|ACE|nProtect|GameGuard|XignCode.*|Vanguard|PunkBuster|mhyprot.*|FACEIT)$'
function Test-AntiCheat($g) {
  if ($null -ne $g.antiCheat) { return [bool]$g.antiCheat }
  $ac = $false
  if ($g.source -eq 'battlenet') { $ac = $true }   # Blizzard games are protected by Warden
  if (-not $ac -and $g.dir -and (Test-Path -LiteralPath $g.dir)) {
    foreach ($d in Get-ChildItem -LiteralPath $g.dir -Directory -Recurse -Depth 3 -ErrorAction SilentlyContinue) { if ($d.Name -match $AntiCheatDirs) { $ac = $true; break } }
    if (-not $ac) { foreach ($f in Get-ChildItem -LiteralPath $g.dir -Filter *.exe -File -Recurse -Depth 3 -ErrorAction SilentlyContinue) { if ($f.BaseName -match '(?i)^(start_protected_game|EasyAntiCheat.*|BEService.*|BattlEye.*|vgc|vgtray)$') { $ac = $true; break } } }
  }
  $g.antiCheat = $ac
  return $ac
}
# Step 1: ask the game's windows to close (WM_CLOSE, like clicking X) - window messages only, no process handle.
function Request-CloseGame([string]$id) {
  if ($script:Closing.ContainsKey($id) -and -not $script:Closing[$id].failed) { return }
  $roots = @($script:RunPids[$id])
  if (-not $roots.Count) { throw 'That game is not running.' }
  $g = Find-Game $id
  $procs = Get-ProcessTree $roots
  $asked = [SpectrumProcs]::CloseWindows([int[]]@($procs | ForEach-Object { $_.pid }))
  $ac = $g -and (Test-AntiCheat $g)
  $script:Closing[$id] = @{ at = (Now); procs = $procs; forced = $false; failed = $null; antiCheat = $ac }
  Log "Closing $id - asked $asked window(s) to close ($($procs.Count) process(es))$(if ($ac) { ', anti-cheat game: no force-close' })"
}
# Step 2 (from the main loop): once everything has exited the next tracking tick finalises the session.
# Ordinary games still running after 5 s are force-closed (this does open a handle, so never for anti-cheat games);
# anti-cheat games just get a message after 12 s to close the game from inside it.
function Update-Closing {
  $now = Now
  foreach ($id in @($script:Closing.Keys)) {
    $c = $script:Closing[$id]
    if ($c.failed) { if ($now - $c.at -gt 15000) { $script:Closing.Remove($id) }; continue }
    $alive = Get-AliveProcs $c.procs
    if (-not $alive.Count) { $script:Closing.Remove($id); $script:lastTick = 0; Log "Closed $id"; continue }
    if ($c.antiCheat) {
      if ($now - $c.at -ge 12000) {
        $c.failed = 'This game uses anti-cheat, so Spectrum only asks it to close and never force-closes it. Close it from inside the game (it may be showing an "Are you sure?" prompt).'
        $c.at = $now; Log "Anti-cheat game $id did not close on request"
      }
      continue
    }
    if (-not $c.forced -and $now - $c.at -ge 5000) {
      $c.forced = $true; $c.forcedAt = $now
      $errs = New-Object System.Collections.ArrayList
      foreach ($e in $alive) { try { Stop-Process -Id $e.pid -Force -ErrorAction Stop } catch { [void]$errs.Add("$($e.name): $($_.Exception.Message)") } }
      Log "Force-closing $id ($($alive.Count) process(es) still running)$(if ($errs.Count) { ' - ' + ($errs -join '; ') })"
      $script:lastTick = 0
    } elseif ($c.forced -and $now - $c.forcedAt -ge 5000) {
      $c.failed = 'Windows would not let Spectrum close it. It may be running as administrator - close it from the game itself.'
      $c.at = $now
      Log "Could not close $id"
    }
  }
}

function Show-OwnerForm {
  $f = New-Object System.Windows.Forms.Form
  $f.TopMost = $true; $f.ShowInTaskbar = $false; $f.Opacity = 0; $f.StartPosition = 'CenterScreen'; $f.Size = '1,1'
  $f.Show(); $f.Activate()
  return $f
}
function Pick-Folder {
  $owner = Show-OwnerForm
  try {
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = 'Choose a folder that contains your games (each game in its own sub-folder)'
    $d.ShowNewFolderButton = $false
    if ($d.ShowDialog($owner) -eq 'OK') { return $d.SelectedPath }
  } finally { $owner.Close() }
  return $null
}
function Pick-Exe {
  $owner = Show-OwnerForm
  try {
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Title = 'Add a game'
    $d.Filter = 'Games and shortcuts (*.exe;*.lnk)|*.exe;*.lnk|All files (*.*)|*.*'
    if ($d.ShowDialog($owner) -eq 'OK') { return $d.FileName }
  } finally { $owner.Close() }
  return $null
}
function Add-ManualGame([string]$file) {
  if ($file -match '\.lnk$') { $file = (New-Object -ComObject WScript.Shell).CreateShortcut($file).TargetPath }
  if (-not $file -or -not (Test-Path -LiteralPath $file)) { throw 'That shortcut does not point to a file.' }
  $dir = Split-Path -Parent $file
  $meta = Get-ExeMeta $file
  $name = if ($meta.product -and ($meta.product -notmatch $JunkProduct)) { $meta.product } else { Pretty-Name ([IO.Path]::GetFileNameWithoutExtension($file)) }
  $matchDir = (Split-Path -Leaf $dir) -notmatch '^(Desktop|Downloads|Documents|bin|Program Files.*)$'
  $id = 'manual-' + (Hash $file)
  $g = Find-Game $id
  if (-not $g) {
    $g = New-Game -Id $id -Name $name -Source 'manual' -Exe $file -Dir $dir -Launch @{ type = 'exe'; target = $file; cwd = $dir } -MatchDir $matchDir
    $g.addedAt = Now
    [void]$script:Games.Add($g)
    $script:Settings.ignored.Remove($id)
    Save-Library; Save-Settings; Rebuild-Index
  }
  return $g
}

function Get-IconFile($g) {
  $png = Join-Path $IconDir "$($g.id -replace '[^\w-]', '_').png"
  if (Test-Path -LiteralPath $png) { return $png }
  if ($g.iconFile -and (Test-Path -LiteralPath $g.iconFile)) {
    try { $img = [System.Drawing.Image]::FromFile($g.iconFile); $bmp = New-Object System.Drawing.Bitmap $img; $img.Dispose(); $bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose(); return $png } catch {}
    try { $ico = New-Object System.Drawing.Icon $g.iconFile, 256, 256; $b = $ico.ToBitmap(); $b.Save($png, [System.Drawing.Imaging.ImageFormat]::Png); $b.Dispose(); $ico.Dispose(); return $png } catch {}
  }
  $src = if ($g.exe -and (Test-Path -LiteralPath $g.exe)) { $g.exe } elseif ($g.iconExe -and (Test-Path -LiteralPath $g.iconExe)) { $g.iconExe } else { $null }
  if (-not $src) { return $null }
  try { if ([SpectrumThumb]::SavePng($src, 256, $png)) { return $png } } catch {}
  try {
    $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($src)
    $bmp = $ico.ToBitmap(); $bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose(); $ico.Dispose()
    return $png
  } catch {}
  return $null
}

# ---------------------------------------------------------------- HTTP
function Send($ctx, [int]$status, [byte[]]$bytes, [string]$type) {
  $r = $ctx.Response
  $r.StatusCode = $status
  $r.ContentType = $type
  $r.Headers['Cache-Control'] = 'no-store'
  $r.Headers['X-Content-Type-Options'] = 'nosniff'
  $r.ContentLength64 = $bytes.Length
  $r.OutputStream.Write($bytes, 0, $bytes.Length)
  $r.OutputStream.Close()
}
function Send-Json($ctx, $obj, [int]$status = 200) { Send $ctx $status ($Utf8.GetBytes($Json.Serialize([SpectrumJson]::Clean($obj)))) 'application/json; charset=utf-8' }
function Read-Body($ctx) {
  $sr = New-Object IO.StreamReader($ctx.Request.InputStream, $Utf8)
  $t = $sr.ReadToEnd(); $sr.Close()
  if (-not $t) { return @{} }
  return (ConvertTo-Native ($Json.DeserializeObject($t)))
}
# Discord: stable, then PTB, then Canary (Squirrel installs under %LOCALAPPDATA%); discord:// protocol as fallback
function Find-Discord {
  foreach ($v in @(@('Discord', 'Discord.exe', 'Discord'), @('DiscordPTB', 'DiscordPTB.exe', 'Discord PTB'), @('DiscordCanary', 'DiscordCanary.exe', 'Discord Canary'))) {
    $upd = Join-Path $env:LOCALAPPDATA "$($v[0])\Update.exe"
    if (Test-Path -LiteralPath $upd) { return @{ installed = $true; name = $v[2]; update = $upd; exe = $v[1] } }
  }
  if (Test-Path 'Registry::HKEY_CLASSES_ROOT\discord\shell\open\command') { return @{ installed = $true; name = 'Discord'; protocol = $true } }
  return @{ installed = $false }
}

# Spotify: desktop install under %APPDATA%, else the Store app / spotify: protocol. Starting it again focuses the open window.
function Find-Spotify {
  foreach ($p in @("$env:APPDATA\Spotify\Spotify.exe", "$env:LOCALAPPDATA\Spotify\Spotify.exe")) {
    if (Test-Path -LiteralPath $p) { return @{ installed = $true; name = 'Spotify'; exe = $p } }
  }
  $repo = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages'
  if (Get-ChildItem $repo -Name -ErrorAction SilentlyContinue | Where-Object { $_ -like 'SpotifyAB.SpotifyMusic_*' } | Select-Object -First 1) {
    return @{ installed = $true; name = 'Spotify'; appx = 'shell:AppsFolder\SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify' }
  }
  if (Test-Path 'Registry::HKEY_CLASSES_ROOT\spotify\shell\open\command') { return @{ installed = $true; name = 'Spotify'; protocol = $true } }
  return @{ installed = $false }
}

function Find-UninstallExe($namePattern, $exeName) {
  $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
  foreach ($e in (Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match $namePattern })) {
    $cands = @()
    if ($e.DisplayIcon) { $cands += (($e.DisplayIcon -split ',')[0]).Trim('"') }
    if ($e.InstallLocation) { $cands += (Join-Path $e.InstallLocation.Trim('"') $exeName) }
    foreach ($c in $cands) { if ($c -like "*$exeName" -and (Test-Path -LiteralPath $c)) { return $c } }
  }
  return $null
}

# OBS Studio must start with its bin folder as the working directory
function Find-Obs {
  $dirs = @()
  foreach ($k in 'HKLM:\SOFTWARE\OBS Studio', 'HKLM:\SOFTWARE\WOW6432Node\OBS Studio') { $v = (Get-ItemProperty $k -ErrorAction SilentlyContinue).'(default)'; if ($v) { $dirs += $v } }
  $dirs += "$env:ProgramFiles\obs-studio"
  foreach ($d in $dirs) { $x = Join-Path $d 'bin\64bit\obs64.exe'; if (Test-Path -LiteralPath $x) { return @{ installed = $true; name = 'OBS Studio'; exe = $x } } }
  $x = Find-UninstallExe '^OBS Studio' 'obs64.exe'
  if ($x) { return @{ installed = $true; name = 'OBS Studio'; exe = $x } }
  return @{ installed = $false; name = 'OBS Studio' }
}

function Find-Streamlabs {
  foreach ($x in @("$env:ProgramFiles\Streamlabs OBS\Streamlabs OBS.exe", "$env:LOCALAPPDATA\Programs\Streamlabs OBS\Streamlabs OBS.exe", "$env:LOCALAPPDATA\Programs\streamlabs-obs\Streamlabs OBS.exe")) {
    if (Test-Path -LiteralPath $x) { return @{ installed = $true; name = 'Streamlabs'; exe = $x } }
  }
  $x = Find-UninstallExe '^Streamlabs' 'Streamlabs OBS.exe'
  if ($x) { return @{ installed = $true; name = 'Streamlabs'; exe = $x } }
  return @{ installed = $false; name = 'Streamlabs' }
}

# cached for 2 minutes: finding OBS / Streamlabs reads every uninstall entry in the registry (seconds on a busy PC),
# far too slow for every page load
$script:SideApps = $null; $script:SideAppsAt = 0
function Get-SideApps([switch]$Fresh) {
  if ($Fresh -or -not $script:SideApps -or (Now) - $script:SideAppsAt -gt 120000) {
    $script:SideApps = @{ discord = (Find-Discord); spotify = (Find-Spotify); youtube = @{ installed = $true; name = 'YouTube' }; obs = (Find-Obs); streamlabs = (Find-Streamlabs) }
    $script:SideAppsAt = Now
  }
  return $script:SideApps
}

# Opens a sidebar app. Never opens handles to other processes: "already running" is read from the handle-free snapshot.
function Open-SideApp($id) {
  switch ($id) {
    'discord' {
      $d = Find-Discord; if (-not $d.installed) { throw 'Discord is not installed' }
      # --processStart starts Discord, or focuses the window if it is already running
      if ($d.update) { Start-Process -FilePath $d.update -ArgumentList @('--processStart', $d.exe) } else { Start-Process 'discord://' }
      return $d.name
    }
    'spotify' {
      $s = Find-Spotify; if (-not $s.installed) { throw 'Spotify is not installed' }
      # through Explorer so Spotify doesn't inherit the hidden backend's environment (a direct child exits straight away)
      if ($s.exe) { Start-Process explorer.exe "`"$($s.exe)`"" } elseif ($s.appx) { Start-Process explorer.exe $s.appx } else { Start-Process 'spotify:' }
      return 'Spotify'
    }
    'youtube' { Start-Process explorer.exe 'https://www.youtube.com/'; return 'YouTube' }
    { $_ -in 'obs', 'streamlabs' } {
      $a = if ($id -eq 'obs') { Find-Obs } else { Find-Streamlabs }
      if (-not $a.installed) { throw "$($a.name) is not installed" }
      $leaf = [IO.Path]::GetFileName($a.exe)
      foreach ($r in [SpectrumProcs]::Snapshot()) { if ($r[1] -eq $leaf) { return "$($a.name)|running" } }
      Start-Process -FilePath $a.exe -WorkingDirectory (Split-Path $a.exe)
      return $a.name
    }
    default { throw 'Unknown app' }
  }
}
function Live-State {
  $run = @{}; foreach ($k in $script:Running.Keys) { $run[$k] = $script:Running[$k].start }
  $lau = @{}; foreach ($k in $script:Launching.Keys) { $lau[$k] = $script:Launching[$k] }
  $det = @{}; foreach ($k in $script:Detected.Keys) { if ($script:Running.ContainsKey($k)) { $det[$k] = $true } }
  $clo = @{}
  foreach ($k in $script:Closing.Keys) {
    $c = $script:Closing[$k]
    $clo[$k] = if ($c.failed) { 'failed:' + $c.failed } elseif ($c.forced) { 'forcing' } else { 'closing' }
  }
  return @{ running = $run; launching = $lau; detected = $det; closing = $clo; now = (Now); rev = $script:Rev; syncAt = $script:LastSync }
}

# ---------------------------------------------------------------- tools (Cleaner, Uninstaller)
# The work runs in tools.ps1 inside its own runspace, so requests and playtime tracking keep going meanwhile.
# The UI only ever sends category ids, program ids and ids of leftovers found by an earlier scan - never paths.
$ToolsFile = Join-Path $Root 'tools.ps1'
$script:ToolJobs = @{}
function Start-ToolJob([string]$kind, [hashtable]$params) {
  if (-not (Test-Path -LiteralPath $ToolsFile)) { throw 'tools.ps1 is missing - reinstall Spectrum.' }
  # one cleaner run / uninstall / leftover delete at a time
  if ($kind -in 'clean-run', 'uninst-run', 'leftover-delete') {
    foreach ($j in $script:ToolJobs.Values) { if ($j.kind -in 'clean-run', 'uninst-run', 'leftover-delete' -and $j.state.status -eq 'running') { throw 'Another clean or uninstall is still running.' } }
  }
  $id = [guid]::NewGuid().ToString('N').Substring(0, 12)
  $st = [hashtable]::Synchronized(@{ id = $id; kind = $kind; status = 'running'; started = (Now) })
  $p = @{ kind = $kind; dataDir = $DataDir; steam = (Get-SteamPath) }
  $p.games = @($script:Games | ForEach-Object { @{ id = $_.id; name = $_.name; customName = $_.customName; source = $_.source; dir = $_.dir; publisher = $_.publisher; version = $_.version } })
  foreach ($k in $params.Keys) { $p[$k] = $params[$k] }
  $rs = [runspacefactory]::CreateRunspace(); $rs.ApartmentState = 'STA'; $rs.Open()
  $rs.SessionStateProxy.SetVariable('State', $st); $rs.SessionStateProxy.SetVariable('P', $p)
  $ps = [powershell]::Create(); $ps.Runspace = $rs
  [void]$ps.AddScript([IO.File]::ReadAllText($ToolsFile) + "`nInvoke-ToolJob")
  $h = $ps.BeginInvoke()
  $script:ToolJobs[$id] = @{ id = $id; kind = $kind; ps = $ps; rs = $rs; handle = $h; state = $st; at = (Now) }
  Log "Tool job $kind started ($id)"
  return $id
}
function Update-ToolJobs {
  foreach ($j in @($script:ToolJobs.Values)) {
    if ($j.ps -and $j.handle.IsCompleted) {
      try { [void]$j.ps.EndInvoke($j.handle) } catch { if ($j.state.status -eq 'running') { $j.state.error = $_.Exception.Message } }
      if ($j.ps.Streams.Error.Count -and $j.state.status -eq 'running') { $j.state.error = "$($j.ps.Streams.Error[0])" }
      if ($j.state.status -eq 'running') { $j.state.status = if ($j.state.error) { 'error' } else { 'done' } }
      if ($j.state.error) { Log "Tool job $($j.kind) failed: $($j.state.error)" } else { Log "Tool job $($j.kind) finished" }
      try { $j.ps.Dispose(); $j.rs.Dispose() } catch {}
      $j.ps = $null; $j.rs = $null; $j.at = Now
    }
    elseif (-not $j.ps -and (Now) - $j.at -gt 3600000) { $script:ToolJobs.Remove($j.id) }   # keep finished results for an hour
  }
}
function Get-ToolJobView([string]$id) {
  Update-ToolJobs
  $j = $script:ToolJobs[$id]; if (-not $j) { return $null }
  for ($try = 0; $try -lt 5; $try++) {   # the job may be writing while we copy: retry
    try { return [SpectrumJson]::Clean($j.state) } catch { Start-Sleep -Milliseconds 30 }
  }
  return @{ id = $id; kind = $j.kind; status = 'running' }
}

# ---------------------------------------------------------------- Close all launchers
# Each launcher's own processes plus its helpers (user level; Windows services are skipped in tools.ps1).
# 'pathOnly' names are too generic to match by name alone, so they must also live under the launcher's folder.
$LauncherProcs = @{
  steam      = @{ names = 'steam|steamwebhelper'; shutdown = '-shutdown' }
  epic       = @{ names = 'EpicGamesLauncher|EpicWebHelper|EpicOnlineServicesUserHelper' }
  gog        = @{ names = 'GalaxyClient|GalaxyClient Helper|GOG Galaxy Notifications Renderer' }
  ubisoft    = @{ names = 'UbisoftConnect|upc|UplayWebCore|UbisoftGameLauncher|UbisoftGameLauncher64|UplayService' }
  ea         = @{ names = 'EADesktop|EALauncher|EACefSubProcess|EABackgroundService|EAConnect_microsoft' }
  battlenet  = @{ names = 'Battle\.net|Battle\.net Helper|Battle\.net Launcher' }
  riot       = @{ names = 'RiotClientServices|RiotClientUx|RiotClientUxRender|Riot Client|RiotClientCrashHandler'; games = 'VALORANT.*|LeagueClient.*|League of Legends|LoR|Legends of Runeterra|2XKO.*' }
  rockstar   = @{ names = 'RockstarService|SocialClubHelper|LauncherPatcher'; pathOnly = 'Launcher'; games = 'GTA5|GTA5_Enhanced|PlayGTAV|RDR2|GTAIV|LANoire|Max Payne 3' }
  xbox       = @{ names = 'XboxPcApp|XboxPcAppFT|XboxPcTray' }
  itch       = @{ names = 'itch|butler' }
  minecraft  = @{ names = 'MinecraftLauncher|Minecraft' }
  curseforge = @{ names = 'CurseForge' }
  modrinth   = @{ names = 'Modrinth App' }
  prism      = @{ names = 'prismlauncher' }
}
function Get-LauncherClosePlan {
  $ls = Get-Launchers
  $procNames = @{}; foreach ($p in Get-Process) { $procNames[$p.ProcessName] = 1 }
  $out = New-Object System.Collections.ArrayList
  foreach ($l in $ls) {
    if (-not $l.installed -or -not $l.running -or -not $LauncherProcs.ContainsKey($l.id)) { continue }
    $games = New-Object System.Collections.ArrayList
    foreach ($gid in @($script:Running.Keys)) {
      $g = Find-Game $gid
      if ($g -and $l.sources -contains $g.source) { [void]$games.Add($(if ($g.customName) { $g.customName } else { $g.name })) }
    }
    $lp = $LauncherProcs[$l.id]
    if ($lp.games) { foreach ($n in $procNames.Keys) { if ($n -match "^($($lp.games))$") { [void]$games.Add($n) } } }
    [void]$out.Add(@{ id = $l.id; name = $l.name; color = $l.color; exe = $l.exe; dir = $l.dir; games = @($games | Select-Object -Unique) })
  }
  return ,$out
}

# ---------------------------------------------------------------- metadata & artwork fallback (metadata.ps1)
# Fills in missing names, covers and details from Steam's store (and SteamGridDB with a key), cached in <data>\artcache.
$script:ArtDir = $null
if (Test-Path -LiteralPath (Join-Path $Root 'metadata.ps1')) {
  try { . (Join-Path $Root 'metadata.ps1'); Initialize-ArtFallback } catch { Log "Artwork fallback unavailable: $_"; $script:ArtDir = $null }
}

$Static = @{
  '/'            = @('index.html',  'text/html; charset=utf-8')
  '/app.css'     = @('app.css',     'text/css; charset=utf-8')
  '/themes.css'  = @('themes.css',  'text/css; charset=utf-8')
  '/app.js'      = @('app.js',      'text/javascript; charset=utf-8')
  '/favicon.svg' = @('favicon.svg', 'image/svg+xml')
}

function Handle($ctx) {
  $req = $ctx.Request
  $path = $req.Url.AbsolutePath
  $hostOk = $req.Headers['Host'] -in @("localhost:$Port", "127.0.0.1:$Port")
  if (-not $hostOk) { Send $ctx 403 ($Utf8.GetBytes('forbidden')) 'text/plain'; return }

  if ($Static.ContainsKey($path)) {
    $f = Join-Path $UiDir $Static[$path][0]
    $bytes = [IO.File]::ReadAllBytes($f)
    if ($path -eq '/') { $bytes = $Utf8.GetBytes(($Utf8.GetString($bytes)).Replace('__SPECTRUM_TOKEN__', $Token)) }
    Send $ctx 200 $bytes $Static[$path][1]; return
  }
  if ($path -eq '/api/ping') { Send $ctx 200 ($Utf8.GetBytes('spectrum')) 'text/plain'; return }

  $tok = $req.Headers['X-Spectrum-Token']; if (-not $tok) { $tok = $req.QueryString['t'] }
  if ($tok -ne $Token) { Send-Json $ctx @{ error = 'bad token' } 401; return }

  switch ($path) {
    '/api/state' {
      Send-Json $ctx @{ games = $script:Games; sessions = (Get-VisibleSessions); settings = $script:Settings; live = (Live-State); dataDir = $DataDir; apps = (Get-SideApps) }
    }
    '/api/sideapp/open' {
      $b = Read-Body $ctx
      try {
        $r = Open-SideApp ([string]$b.id); $nm, $st = "$r" -split '\|'
        Log "Opened $nm"; Send-Json $ctx @{ ok = $true; name = $nm; running = ($st -eq 'running') }
      } catch { Send-Json $ctx @{ error = $_.Exception.Message } 404 }
    }
    '/api/live' { Send-Json $ctx (Live-State) }
    '/api/icon' {
      $g = Find-Game $req.QueryString['id']
      $f = if ($g) { Get-IconFile $g }
      if ($f) { $ctx.Response.Headers['Cache-Control'] = 'max-age=86400'; Send $ctx 200 ([IO.File]::ReadAllBytes($f)) 'image/png' }
      else { Send $ctx 404 ([byte[]]@()) 'image/png' }
    }
    '/api/art' { if ($script:ArtDir) { Send-ArtImage $ctx $req } else { Send $ctx 404 ([byte[]]@()) 'image/png' } }
    '/api/scan/jobs'   { Send-Json $ctx @{ jobs = (Get-ScanJobs) } }
    '/api/scan/run'    { $b = Read-Body $ctx; Send-Json $ctx (Invoke-ScanJob $b.key) }
    '/api/scan/commit' { $r = Complete-Scan; $r.games = $script:Games; Send-Json $ctx $r }
    '/api/launch' {
      $b = Read-Body $ctx; $g = Find-Game $b.id
      if (-not $g) { Send-Json $ctx @{ error = 'Game not found' } 404; return }
      try { Start-Game $g; Send-Json $ctx (Live-State) } catch { Send-Json $ctx @{ error = $_.Exception.Message } 500 }
    }
    '/api/close' {
      $b = Read-Body $ctx; $id = [string]$b.id
      if (-not $script:Running.ContainsKey($id)) { Send-Json $ctx @{ error = 'That game is not running.' } 409; return }
      try { Request-CloseGame $id; Send-Json $ctx (Live-State) } catch { Send-Json $ctx @{ error = $_.Exception.Message } 500 }
    }
    '/api/game' {
      $b = Read-Body $ctx; $g = Find-Game $b.id
      if (-not $g) { Send-Json $ctx @{ error = 'Game not found' } 404; return }
      foreach ($k in 'favorite', 'hidden', 'customName', 'notes', 'trackPlaytime') { if ($b.ContainsKey($k)) { $g[$k] = $b[$k] } }
      if ($b.ContainsKey('trackPlaytime')) { Rebuild-Index; $script:Rev++ }
      Save-Library; Send-Json $ctx $g
    }
    '/api/remove' {
      $b = Read-Body $ctx; $g = Find-Game $b.id
      if ($g) { $script:Games.Remove($g); if ($script:Settings.ignored -notcontains $g.id) { [void]$script:Settings.ignored.Add($g.id) }; Save-Library; Save-Settings; Rebuild-Index }
      Send-Json $ctx @{ ok = $true }
    }
    '/api/openfolder' {
      $b = Read-Body $ctx; $g = Find-Game $b.id
      if ($g -and $g.exe -and (Test-Path -LiteralPath $g.exe)) { Start-Process explorer.exe "/select,`"$($g.exe)`"" }
      elseif ($g -and $g.dir) { Start-Process explorer.exe "`"$($g.dir)`"" }
      Send-Json $ctx @{ ok = $true }
    }
    '/api/folders/add' {
      $p = Pick-Folder
      if ($p -and $script:Settings.folders -notcontains $p) { [void]$script:Settings.folders.Add($p); Save-Settings }
      Send-Json $ctx @{ settings = $script:Settings; added = $p }
    }
    '/api/folders/remove' {
      $b = Read-Body $ctx; $script:Settings.folders.Remove($b.path); Save-Settings
      Send-Json $ctx @{ settings = $script:Settings }
    }
    '/api/settings' {
      $b = Read-Body $ctx
      if ($b.stores) { foreach ($k in @($b.stores.Keys)) { $script:Settings.stores[$k] = [bool]$b.stores[$k] } }
      if ($b.ContainsKey('restore')) { $script:Settings.ignored = New-Object System.Collections.ArrayList }
      if ($b.ContainsKey('closeToTray')) { $script:Settings.closeToTray = [bool]$b.closeToTray }
      if ($b.ContainsKey('steamGridDbKey')) {   # SteamGridDB API key for the artwork fallback (letters and digits only)
        $script:Settings.steamGridDbKey = ([string]$b.steamGridDbKey -replace '[^A-Za-z0-9]', '')
        if ($script:ArtDir) { Request-ArtResolve }
      }
      Save-Settings; Send-Json $ctx @{ settings = $script:Settings }
    }
    '/api/addexe' {
      $f = Pick-Exe
      if (-not $f) { Send-Json $ctx @{ cancelled = $true }; return }
      try { $g = Add-ManualGame $f; Send-Json $ctx @{ game = $g; games = $script:Games } } catch { Send-Json $ctx @{ error = $_.Exception.Message } 400 }
    }
    '/api/launchers' { Send-Json $ctx @{ launchers = (Get-Launchers) } }
    '/api/epic' {   # Epic account for playtime: status / login (opens Epic's sign-in page) / connect {code} / disconnect
      $b = Read-Body $ctx; $do = [string]$b.action
      if ($do -eq 'login') { Start-Process $EpicLoginUrl; Send-Json $ctx @{ ok = $true }; return }
      if ($do -eq 'disconnect') { Remove-Item -LiteralPath $EpicAuthFile -Force -ErrorAction SilentlyContinue; $script:EpicToken = $null; Send-Json $ctx (Get-EpicStatus); return }
      if ($do -eq 'connect') {
        try { $st = Connect-Epic ([string]$b.code) } catch { Send-Json $ctx @{ error = "$($_.Exception.Message)" } 400; return }
        try { $sy = Sync-StorePlaytime; $st.synced = $sy } catch { Log "Epic sync: $_" }
        Send-Json $ctx $st; return
      }
      Send-Json $ctx (Get-EpicStatus)
    }
    '/api/startup' {
      $b = Read-Body $ctx
      if ($b.ContainsKey('on')) { try { Set-StartWithWindows ([bool]$b.on) } catch { Send-Json $ctx @{ error = "$($_.Exception.Message)" } 400; return } }
      Send-Json $ctx @{ on = (Get-StartWithWindows) }
    }
    '/api/licon' {
      $l = Find-Launcher $req.QueryString['id']
      $f = $null
      if ($l) { $f = Get-IconFile @{ id = "launcher-$($l.id)"; exe = $l.exe; iconFile = $l.iconFile } }
      if (-not $f -and $l) {
        $def = $LauncherDefs | Where-Object { $_.id -eq $l.id }
        if ($def.appx) { $ax = Get-AppxInfo $def.appx; if ($ax -and $ax.logo) { $f = Get-IconFile @{ id = "launcher-$($l.id)-appx"; iconFile = $ax.logo } } }
      }
      if ($f) { $ctx.Response.Headers['Cache-Control'] = 'max-age=86400'; Send $ctx 200 ([IO.File]::ReadAllBytes($f)) 'image/png' }
      else { Send $ctx 404 ([byte[]]@()) 'image/png' }
    }
    '/api/launcher/open' {
      $b = Read-Body $ctx; $l = Find-Launcher $b.id
      if (-not $l -or -not $l.launch) { Send-Json $ctx @{ error = 'Launcher not installed' } 404; return }
      if (-not (Test-LaunchExe ([string]$l.launch.target))) { Log "Refused to open $($l.name): $($l.launch.target) is not a launch target"; Send-Json $ctx @{ error = "Could not find $($l.name)'s program file" } 404; return }
      if ($l.launch.args) { Start-Process -FilePath $l.launch.target -ArgumentList $l.launch.args } else { Start-Process -FilePath $l.launch.target }
      Log "Opened launcher $($l.name)"
      Send-Json $ctx @{ ok = $true }
    }
    '/api/launcher/folder' {
      $b = Read-Body $ctx; $l = Find-Launcher $b.id
      if ($l -and $l.exe -and (Test-Path -LiteralPath $l.exe)) { Start-Process explorer.exe "/select,`"$($l.exe)`"" }
      elseif ($l -and $l.dir) { Start-Process explorer.exe "`"$($l.dir)`"" }
      Send-Json $ctx @{ ok = $true }
    }
    '/api/sync' { $r = Sync-StorePlaytime; $r.rev = $script:Rev; $r.games = $script:Games; $r.sessions = (Get-VisibleSessions); Send-Json $ctx $r }
    '/api/opendata' { Start-Process explorer.exe "`"$DataDir`""; Send-Json $ctx @{ ok = $true } }
    '/api/tools/start' {
      $b = Read-Body $ctx; $kind = [string]$b.kind
      try {
        $prm = @{}
        switch ($kind) {
          'clean-scan'  { }
          'uninst-list' { }
          'clean-run'   { $prm.ids = @($b.ids | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^[a-z]+$' }); if (-not $prm.ids.Count) { throw 'Nothing selected.' } }
          'uninst-run'  { $prm.id = [string]$b.id; if ($prm.id -notmatch '^(reg|game):') { throw 'Unknown program.' } }
          'leftover-scan' {
            if ($b.job) {   # after an uninstall: scan for what that program left behind, using the details read before it ran
              $u = $script:ToolJobs[[string]$b.job]
              if (-not $u -or $u.kind -ne 'uninst-run' -or -not $u.state.snapshot) { throw 'Unknown uninstall.' }
              $prm.snapshot = $u.state.snapshot
            } else { $prm.id = [string]$b.id; $prm.dryRun = $true }   # preview for a program that is still installed
          }
          'leftover-delete' {
            $sj = $script:ToolJobs[[string]$b.scan]
            if (-not $sj -or $sj.kind -ne 'leftover-scan' -or $sj.state.status -ne 'done' -or $sj.state.result.dryRun) { throw 'Scan for leftovers first.' }
            $want = @($b.ids | ForEach-Object { [string]$_ })
            $prm.items = @($sj.state.result.items | Where-Object { $want -contains $_.id })
            $prm.name = [string]$sj.state.result.item.name
            if (-not $prm.items.Count) { throw 'Nothing selected.' }
          }
          default { throw 'Unknown tool.' }
        }
        $jid = Start-ToolJob $kind $prm
        Send-Json $ctx @{ id = $jid }
      } catch { Send-Json $ctx @{ error = $_.Exception.Message } 400 }
    }
    '/api/launchers/closeplan' {
      $plan = Get-LauncherClosePlan
      Send-Json $ctx @{ launchers = $plan; gamesRunning = @($script:Running.Keys | ForEach-Object { $g = Find-Game $_; if ($g) { $g.name } }) }
    }
    '/api/launchers/closeall' {
      $b = Read-Body $ctx; $include = @($b.include | ForEach-Object { [string]$_ })
      $items = New-Object System.Collections.ArrayList; $skipped = New-Object System.Collections.ArrayList
      foreach ($l in (Get-LauncherClosePlan)) {
        if ($l.games.Count -and $include -notcontains $l.id) { [void]$skipped.Add(@{ id = $l.id; name = $l.name; reason = "$($l.games -join ', ') is running" }); continue }
        $lp = $LauncherProcs[$l.id]
        [void]$items.Add(@{ id = $l.id; name = $l.name; names = $lp.names; pathOnly = $lp.pathOnly; shutdown = $lp.shutdown; exe = $l.exe; dir = $l.dir })
      }
      $gamePids = @(); if ($script:RunPids) { foreach ($v in $script:RunPids.Values) { $gamePids += @($v) } }
      try { $jid = Start-ToolJob 'close-launchers' @{ launchers = $items; skipped = $skipped; gamePids = $gamePids }; Send-Json $ctx @{ id = $jid } }
      catch { Send-Json $ctx @{ error = $_.Exception.Message } 400 }
    }
    '/api/free' {   # Free games tab: cached for an hour; a refresh runs in the background (tools.ps1)
      $freeFile = Join-Path $DataDir 'freegames.json'
      if (-not $script:FreeData -and (Test-Path -LiteralPath $freeFile)) { $script:FreeData = Read-Store $freeFile }
      $fj = if ($script:FreeJob) { $script:ToolJobs[$script:FreeJob] } else { $null }
      if ($fj -and $fj.state.status -ne 'running') {
        if ($fj.state.status -eq 'done' -and $fj.state.result) {
          $script:FreeData = ConvertTo-Native ([SpectrumJson]::Clean($fj.state.result))
          if ((@($script:FreeData.top).Count + @($script:FreeData.f2p).Count) -gt 0) { Write-Store $freeFile $script:FreeData }
        }
        $script:FreeJob = $null; $fj = $null
      }
      $stale = -not $script:FreeData -or ((Now) - [int64]$script:FreeData.fetched) -gt 3600000
      if (($stale -or $req.QueryString['refresh']) -and -not $fj) { try { $script:FreeJob = Start-ToolJob 'free-games' @{} } catch { Log "Free games: $_" } }
      Send-Json $ctx @{ data = $script:FreeData; loading = [bool]$script:FreeJob }
    }
    '/api/free/open' {
      $b = Read-Body $ctx; $id = [string]$b.id; $hit = $null
      if ($id -eq 'gamerpower') { Start-Process 'https://www.gamerpower.com/'; Send-Json $ctx @{ ok = $true }; return }
      if ($script:FreeData) { foreach ($k in 'top', 'more', 'next', 'f2p') { foreach ($g in @($script:FreeData[$k])) { if ($g -and $g.id -eq $id) { $hit = $g } } } }
      if ($hit -and [string]$hit.url -match '^https://') { Start-Process ([string]$hit.url); Send-Json $ctx @{ ok = $true } }
      else { Send-Json $ctx @{ error = 'Unknown offer' } 404 }
    }
    '/api/tools/job' {
      $v = Get-ToolJobView ([string]$req.QueryString['id'])
      if ($v) { Send-Json $ctx $v } else { Send-Json $ctx @{ error = 'Unknown job' } 404 }
    }
    '/api/tools/signal' {
      $b = Read-Body $ctx; $j = $script:ToolJobs[[string]$b.id]
      if ($j) { if ($b.cancel) { $j.state.cancel = $true }; if ($b.proceed) { $j.state.proceed = $true } }
      Send-Json $ctx @{ ok = [bool]$j }
    }
    '/api/tools/forget' {   # an uninstalled game leaves the library (not added to the ignore list: reinstalling brings it back)
      $b = Read-Body $ctx; $g = Find-Game ([string]$b.id)
      if ($g) { $script:Games.Remove($g); Save-Library; Rebuild-Index; Log "Removed uninstalled $($g.name) from the library" }
      Send-Json $ctx @{ ok = $true; games = $script:Games }
    }
    '/api/tools/openlog' {
      $b = Read-Body $ctx; $f = [string]$b.path; $logs = Join-Path $DataDir 'logs'
      if ($f -and $f.StartsWith("$logs\", [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $f)) { Start-Process notepad.exe "`"$f`"" }
      Send-Json $ctx @{ ok = $true }
    }
    '/api/quit' { Send-Json $ctx @{ ok = $true }; Save-Sessions; $script:Alive = $false }
    default { Send-Json $ctx @{ error = 'not found' } 404 }
  }
}

# ---------------------------------------------------------------- window
function Open-Window([int]$p) {
  $url = "http://localhost:$p/"
  if ($Hosted) { $script:AppWindow = $true; return }   # Spectrum.exe owns the window
  if ($NoWindow) { return }
  $edge = @("${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
  if (-not $edge) { $edge = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1 }
  if ($edge) {
    Start-Process -FilePath $edge -ArgumentList @(
      "--app=$url", "--user-data-dir=`"$EdgeProfile`"", '--window-size=1480,920', '--no-first-run', '--no-default-browser-check',
      '--disable-sync', '--disable-features=msEdgeStartupBoost,msImplicitSignin,msEdgeSidebarV2,msHubApps', '--disable-background-mode')
    $script:AppWindow = $true
  } else {
    Start-Process $url
  }
}

# ---------------------------------------------------------------- main
$listener = $null
for ($try = 0; $try -lt 10; $try++) {
  $p = $Port + $try
  # Take the port first: probing a free port with a request costs ~4 s on Windows (connection refused is retried).
  try {
    $listener = New-Object Net.HttpListener
    $listener.Prefixes.Add("http://localhost:$p/")
    $listener.Start(); $Port = $p; break
  } catch { $listener = $null }
  # port taken: if it's Spectrum already running, just bring up a window
  try {
    $wc = New-Object Net.WebClient
    if ($wc.DownloadString("http://localhost:$p/api/ping") -eq 'spectrum') { Log "Spectrum already running on $p"; $Port = $p; Open-Window $p; $script:AppWindow = $false; exit }
  } catch {}
}
if (-not $listener) { Log 'Could not open a local port.'; exit 1 }

Rebuild-Index
Log "Spectrum running on http://localhost:$Port/  (data: $DataDir)"
Open-Window $Port

$lastTick = 0
$lastClose = 0
$firstSyncAt = (Now) + 15000
$task = $listener.GetContextAsync()
try {
  while ($script:Alive) {
    $ready = $false
    try { $ready = $task.Wait(200) } catch { Log "Listener error: $($_.Exception.InnerException.Message)"; $task = $listener.GetContextAsync() }
    if ($ready) {
      $ctx = $task.Result
      try { Handle $ctx } catch {
        Log "Request error: $($_.Exception.Message) @ $($_.ScriptStackTrace -replace '\r?\n', ' <- ')"
        try { Send-Json $ctx @{ error = $_.Exception.Message } 500 } catch {}
      }
      $task = $listener.GetContextAsync()
    }
    if ($script:Closing.Count -and (Now) - $lastClose -ge 500) {
      try { Update-Closing } catch { Log "Close error: $_" }
      $lastClose = Now
    }
    # every 4 s: also picks up games that were already running at start-up or were started outside Spectrum
    if ((Now) - $lastTick -ge 4000) {
      try { Update-Tracking } catch { Log "Tracking error: $_" }
      if ($script:ToolJobs.Count) { try { Update-ToolJobs } catch { Log "Tool job error: $_" } }
      if ($script:ArtDir) { try { Step-ArtResolve } catch { Log "Artwork error: $_" } }
      $lastTick = Now
    }
    # pull launcher playtime every 5 minutes (sooner after a game closes); the first sync waits until the UI
    # has had time to load, because the loop can't answer requests while it reads the launchers' databases
    if ((Now) -ge $firstSyncAt -and (Now) - $script:LastSync -ge 300000) {
      try { [void](Sync-StorePlaytime) } catch { Log "Playtime sync failed: $_"; $script:LastSync = Now }
    }
  }
} finally {
  foreach ($s in $script:Running.Values) { $s.end = Now }
  Save-Sessions
  $listener.Stop()
}
