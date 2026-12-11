<#
  SPECTRUM - metadata & artwork fallback
  ---------------------------------------
  Fills in what a launcher did not provide: a game's name, cover art, hero art and basic metadata
  (developer, publisher, genres, release date, description). It never replaces what the launcher gave
  or what the user set; the results live in their own fields (fbName, fbCover, fbHero, fbMeta, ...).

  Sources, in order:
    1. Steam's public store API (no key): appdetails for games with a Steam app id; for other games a
       store search by name, accepted only on a confident name match. Art comes from Steam's CDN.
    2. SteamGridDB, only when settings.json has steamGridDbKey set (Settings > Library & data).

  Cache: <data dir>\artcache\lookups.json holds every lookup, misses included (retried after 7 days),
  and the downloaded images sit next to it. Lookups run one at a time with a pause between requests,
  in their own runspace, so start-up and the UI never wait on the network.

  This file is dot-sourced by spectrum.ps1 (main-side functions) and also loaded into the background
  runspace, where Invoke-ArtResolve runs. It has no top-level side effects.
#>

# ================================================================ shared helpers
function Get-ArtNow { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }

function Get-ArtNorm([string]$s) {
  if (-not $s) { return '' }
  $s = $s.ToLowerInvariant() -replace '[\u00AE\u2122\u00A9]', '' -replace '&', ' and '
  $s = $s.Trim() -replace '^the\s+', ''
  return ($s -replace '[^a-z0-9]', '')
}
# the name without an edition suffix ("Skyrim Special Edition" -> "skyrim")
function Get-ArtBaseName([string]$s) {
  if (-not $s) { return '' }
  $t = $s.ToLowerInvariant() -replace '[\u00AE\u2122\u00A9]', ''
  $t = $t -replace '[\s:\-\u2013\u2014]+((game of the year|goty|definitive|deluxe|complete|enhanced|ultimate|special|anniversary|remastered|gold|director''?s cut)(\s+edition)?|edition)\s*$', ''
  return (Get-ArtNorm $t)
}
function Get-ArtDistance([string]$a, [string]$b) {   # Levenshtein
  $n = $a.Length; $m = $b.Length
  $prev = New-Object int[] ($m + 1); $cur = New-Object int[] ($m + 1)
  for ($j = 0; $j -le $m; $j++) { $prev[$j] = $j }
  for ($i = 1; $i -le $n; $i++) {
    $cur[0] = $i
    for ($j = 1; $j -le $m; $j++) {
      $cost = if ($a[$i - 1] -eq $b[$j - 1]) { 0 } else { 1 }
      $cur[$j] = [math]::Min([math]::Min($prev[$j] + 1, $cur[$j - 1] + 1), $prev[$j - 1] + $cost)
    }
    $t = $prev; $prev = $cur; $cur = $t
  }
  return $prev[$m]
}
# A confident match only: same normalized name, same name without an edition suffix, or one typo in a long name.
function Test-ArtMatch([string]$want, [string]$got, $aliases) {
  $x = Get-ArtNorm $want; $y = Get-ArtNorm $got
  if (-not $x -or -not $y) { return $false }
  if ($x -eq $y) { return $true }
  if ($aliases -and (@($aliases) -contains $y)) { return $true }
  $bx = Get-ArtBaseName $want; $by = Get-ArtBaseName $got
  if ($bx.Length -ge 4 -and $bx -eq $by) { return $true }
  if ($x.Length -ge 10 -and [math]::Abs($x.Length - $y.Length) -le 1 -and (Get-ArtDistance $x $y) -le 1) { return $true }
  return $false
}

# What a game is missing, and the cache key to look it up under. $null when it has everything.
function Get-ArtRequest($g) {
  if (-not $g) { return $null }
  $needName  = -not $g.name -and -not $g.customName
  $needCover = -not $g.coverUrl -and -not $g.appId -and -not $g.customCover
  $needMeta  = -not $g.publisher -or -not $g.description
  if (-not ($needName -or $needCover -or $needMeta)) { return $null }
  if ($g.appId) {   # Steam game: the UI already shows Steam's art; only name/metadata can be missing
    if (-not ($needName -or $needMeta)) { return $null }
    return @{ key = "app:$($g.appId)"; appId = [string]$g.appId; term = [string]$g.name; steam = $true; cover = $false }
  }
  if ($g.mc) {      # Minecraft instance: the instance name is the user's own, so look up Minecraft itself (cover only)
    if (-not $needCover) { return $null }
    return @{ key = 'name:minecraft'; term = 'Minecraft'; steam = $false; cover = $true; aliases = @('minecraftjavaedition', 'minecraftjavaandbedrockedition') }
  }
  if (-not $g.name) { return $null }
  if (-not ($needCover -or $needMeta)) { return $null }
  $n = Get-ArtNorm $g.name
  if ($n.Length -lt 2) { return $null }
  return @{ key = "name:$n"; term = [string]$g.name; steam = $true; cover = $needCover }
}

# Does this request still need the network, given what the cache holds?
function Test-ArtPending($r, $e, [bool]$haveKey, [int64]$now) {
  if (-not $e) { return $true }
  if ($e.status -eq 'miss') { return ($now -ge [int64]$e.retryAt) -or ($r.cover -and $haveKey -and -not $e.sgdbAt) }
  if ($r.cover -and -not $e.cover -and $haveKey -and -not $e.sgdbAt) { return $true }
  return $false
}

# ================================================================ main side (spectrum.ps1)
# These run inside spectrum.ps1 and use its $DataDir, $Root, $script:Games, $script:Settings, Read-Store, Log.
function Initialize-ArtFallback {
  $script:ArtDir       = Join-Path $DataDir 'artcache'
  $script:ArtCacheFile = Join-Path $script:ArtDir 'lookups.json'
  $script:ArtScript    = Join-Path $Root 'metadata.ps1'
  $script:ArtCache     = @{}
  $script:ArtJob       = $null
  $script:ArtNextRun   = (Get-ArtNow) + 20000   # first run once the UI has loaded
  $script:ArtApplied   = 0
  $script:ArtLastApply = 0
  New-Item -ItemType Directory -Force -Path $script:ArtDir | Out-Null
  if ($null -eq $script:Settings.steamGridDbKey) { $script:Settings.steamGridDbKey = ''; try { Save-Settings } catch {} }   # empty until the user adds a key
  Read-ArtCache
  Set-ArtFields
}
function Read-ArtCache {
  try { $c = Read-Store $script:ArtCacheFile; if ($c -and $c.entries) { $script:ArtCache = $c.entries } } catch { Log "Artwork cache unreadable: $_" }
}
function Get-ArtKey { return ([string]$script:Settings.steamGridDbKey -replace '[^A-Za-z0-9]', '') }

# Copies cached results onto the games as fb* fields (never touching the launcher's own fields).
function Set-ArtFields {
  foreach ($g in $script:Games) {
    foreach ($k in 'fbName', 'fbCover', 'fbCoverWide', 'fbHero', 'fbAppId', 'fbMeta', 'fbSource') { if ($g.ContainsKey($k)) { $g.Remove($k) } }
    $r = Get-ArtRequest $g; if (-not $r) { continue }
    $e = $script:ArtCache[$r.key]; if (-not $e -or $e.status -ne 'hit') { continue }
    if (-not $g.name -and -not $g.customName -and $e.name) { $g.fbName = [string]$e.name }
    if ($r.cover -and $e.cover) { $g.fbCover = [string]$e.cover; $g.fbSource = [string]$e.coverSrc; if ($e.coverWide) { $g.fbCoverWide = $true } }
    if (-not $g.appId -and -not $g.coverUrl -and -not $g.customCover -and $e.hero) { $g.fbHero = [string]$e.hero }
    if (-not $g.appId -and $e.appId) { $g.fbAppId = [string]$e.appId }
    if ($e.meta) { $g.fbMeta = $e.meta }
  }
}

function Start-ArtResolve {
  if ($script:ArtJob) { return }
  if (-not (Test-Path -LiteralPath $script:ArtScript)) { return }
  $key = Get-ArtKey; $now = Get-ArtNow
  $reqs = [ordered]@{}
  foreach ($g in $script:Games) {
    $r = Get-ArtRequest $g; if (-not $r) { continue }
    if (-not (Test-ArtPending $r $script:ArtCache[$r.key] ([bool]$key) $now)) { continue }
    if ($reqs.Contains($r.key)) { if ($r.cover) { $reqs[$r.key].cover = $true } } else { $reqs[$r.key] = $r }
  }
  if (-not $reqs.Count) { return }
  $st = [hashtable]::Synchronized(@{ status = 'running'; saved = 0; done = 0; hits = 0; misses = 0 })
  $p = @{ cacheFile = $script:ArtCacheFile; artDir = $script:ArtDir; sgdbKey = $key; requests = @($reqs.Values); max = 150; delayMs = 1200 }
  $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
  $rs.SessionStateProxy.SetVariable('State', $st); $rs.SessionStateProxy.SetVariable('P', $p)
  $ps = [powershell]::Create(); $ps.Runspace = $rs
  [void]$ps.AddScript([IO.File]::ReadAllText($script:ArtScript) + "`nInvoke-ArtResolve")
  $script:ArtJob = @{ ps = $ps; rs = $rs; handle = $ps.BeginInvoke(); state = $st }
  Log "Artwork: looking up $($reqs.Count) game(s) with missing art or details"
}
function Update-ArtFromCache {
  Read-ArtCache; Set-ArtFields
  $script:ArtLastApply = Get-ArtNow
  $script:Rev++   # the UI reloads the library when rev changes
}
# Called every few seconds from the main loop.
function Step-ArtResolve {
  $j = $script:ArtJob
  if ($j) {
    $saved = [int]$j.state.saved; $finished = $j.handle.IsCompleted
    if ($finished) { try { [void]$j.ps.EndInvoke($j.handle) } catch { $j.state.error = $_.Exception.Message } }
    if ($saved -ne $script:ArtApplied -and ($finished -or (Get-ArtNow) - $script:ArtLastApply -ge 20000)) {
      $script:ArtApplied = $saved
      if ([int]$j.state.hits -gt 0) { Update-ArtFromCache } else { Read-ArtCache }
    }
    if ($finished) {
      $s = $j.state
      if ($j.ps.Streams.Error.Count -and -not $s.error) { $s.error = "$($j.ps.Streams.Error[0])" }
      Log "Artwork: $($s.done) looked up, $($s.hits) found, $($s.misses) not found$(if ($s.netError) { " - stopped: $($s.netError)" })$(if ($s.sgdbError) { " - SteamGridDB: $($s.sgdbError)" })$(if ($s.error) { " - error: $($s.error)" })"
      try { $j.ps.Dispose(); $j.rs.Dispose() } catch {}
      $script:ArtJob = $null; $script:ArtApplied = 0
      # network trouble: try again in 30 min; otherwise look again in 10 min (new games, more than 150 pending)
      $script:ArtNextRun = (Get-ArtNow) + $(if ($s.netError -or $s.error) { 1800000 } else { 600000 })
    }
    return
  }
  if ((Get-ArtNow) -ge $script:ArtNextRun) { $script:ArtNextRun = (Get-ArtNow) + 600000; Start-ArtResolve }
}
# After a scan or a settings change: refresh the fields now and look up anything new shortly.
function Request-ArtResolve {
  Set-ArtFields
  if ((Get-ArtNow) + 3000 -lt $script:ArtNextRun) { $script:ArtNextRun = (Get-ArtNow) + 3000 }
}
# GET /api/art?id=<game id>&k=cover|hero  - only files named in the cache, never a path from the request
function Send-ArtImage($ctx, $req) {
  $g = Find-Game ([string]$req.QueryString['id'])
  $k = if ([string]$req.QueryString['k'] -eq 'hero') { 'fbHero' } else { 'fbCover' }
  $f = if ($g) { [string]$g[$k] } else { '' }
  $path = if ($f -match '^[\w.-]+\.(jpg|jpeg|png|webp)$') { Join-Path $script:ArtDir $f } else { $null }
  if ($path -and (Test-Path -LiteralPath $path)) {
    $type = switch -Regex ($f) { '\.png$' { 'image/png' } '\.webp$' { 'image/webp' } default { 'image/jpeg' } }
    $ctx.Response.Headers['Cache-Control'] = 'max-age=86400'
    Send $ctx 200 ([IO.File]::ReadAllBytes($path)) $type
  } else { Send $ctx 404 ([byte[]]@()) 'image/png' }
}

# ================================================================ background runspace
# Inputs: $P (cacheFile, artDir, sgdbKey, requests, max, delayMs) and $State (synchronized progress).
$script:ArtLastReq = 0
function Wait-ArtTurn {   # one request at a time, at least delayMs apart
  $gap = [int]$P.delayMs - ((Get-ArtNow) - $script:ArtLastReq)
  if ($gap -gt 0) { Start-Sleep -Milliseconds $gap }
  $script:ArtLastReq = Get-ArtNow
}
function Get-ArtStatus($err) {
  $r = $err.Exception.Response
  if (-not $r -and $err.Exception.InnerException) { $r = $err.Exception.InnerException.Response }
  if ($r) { try { return [int]$r.StatusCode } catch {} }
  return 0
}
# JSON GET. Network failures and 429/5xx throw 'TRANSIENT: ...' (stop for now, record nothing).
function Invoke-ArtJson([string]$url, $headers) {
  Wait-ArtTurn
  try {
    if ($headers) { return Invoke-RestMethod -Uri $url -Headers $headers -TimeoutSec 20 -UserAgent 'Spectrum-Launcher/1.2' -ErrorAction Stop }
    return Invoke-RestMethod -Uri $url -TimeoutSec 20 -UserAgent 'Spectrum-Launcher/1.2' -ErrorAction Stop
  } catch {
    $code = Get-ArtStatus $_
    if ($code -eq 0 -or $code -eq 429 -or $code -ge 500) { throw "TRANSIENT: $url -> $(if ($code) { "HTTP $code" } else { $_.Exception.Message })" }
    throw "HTTP $code"
  }
}
# Downloads the first URL that answers with an image. Returns the cached file name, or $null.
function Save-ArtImage($urls, [string]$base, $headers) {
  foreach ($u in $urls) {
    if (-not $u) { continue }
    $ext = if ($u -match '\.(png|webp|jpe?g)(\?|$)') { $Matches[1] -replace 'jpeg', 'jpg' } else { 'jpg' }
    $name = "$base.$ext"; $dest = Join-Path $P.artDir $name; $tmp = "$dest.part"
    Wait-ArtTurn
    try {
      $resp = Invoke-WebRequest -Uri $u -OutFile $tmp -PassThru -UseBasicParsing -TimeoutSec 30 -UserAgent 'Spectrum-Launcher/1.2' -ErrorAction Stop
      $type = [string]$resp.Headers['Content-Type']
      if ((Get-Item -LiteralPath $tmp).Length -gt 2048 -and ($type -like 'image/*' -or -not $type)) {
        Move-Item -LiteralPath $tmp -Destination $dest -Force
        return $name
      }
    } catch {}
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
  }
  return $null
}
function Get-ArtFileBase([string]$key) { return ($key -replace '[^\w-]', '_') }

# Steam store: appdetails for a known app id, or a store search by name (confident matches only).
function Resolve-ArtSteam($r, $e) {
  $appId = [string]$r.appId; $name = $null
  if (-not $appId) {
    $s = Invoke-ArtJson "https://store.steampowered.com/api/storesearch/?term=$([uri]::EscapeDataString($r.term))&cc=us&l=en"
    foreach ($it in @($s.items)) {
      if ($it -and $it.type -in @('app', 'game', $null) -and (Test-ArtMatch $r.term ([string]$it.name) $r.aliases)) { $appId = [string]$it.id; $name = [string]$it.name; break }
    }
    if (-not $appId) { return }
  }
  $meta = $null; $headerImg = $null
  try {
    $d = Invoke-ArtJson "https://store.steampowered.com/api/appdetails?appids=$appId&cc=us&l=english"
    $x = $d.$appId
    if ($x -and $x.success -and $x.data) {
      $v = $x.data; $name = [string]$v.name; $headerImg = [string]$v.header_image
      $meta = @{ steamAppId = $appId }
      if ($v.developers) { $meta.developer = (@($v.developers) -join ', ') }
      if ($v.publishers) { $meta.publisher = (@($v.publishers | Where-Object { $_ }) -join ', ') }
      if ($v.genres) { $meta.genres = (@($v.genres | ForEach-Object { [string]$_.description } | Where-Object { $_ }) -join ', ') }
      if ($v.release_date -and $v.release_date.date) { $meta.released = [string]$v.release_date.date }
      if ($v.short_description) { $meta.description = [Net.WebUtility]::HtmlDecode(([string]$v.short_description -replace '<[^>]+>', ' ')).Trim() -replace '\s{2,}', ' ' }
      if ($v.website) { $meta.website = [string]$v.website }
      foreach ($k in @($meta.Keys)) { if (-not $meta[$k]) { $meta.Remove($k) } }
    }
  } catch { if ("$_" -like 'TRANSIENT:*') { throw }; if ($r.appId) { return } }   # a search match keeps its art even without details
  if ($name) { $e.name = $name }
  if ($meta) { $e.meta = $meta }
  if (-not $r.appId) {   # a non-Steam game matched on Steam: keep its art locally
    $e.appId = $appId
    $base = Get-ArtFileBase $e.key
    $cdn = "https://cdn.cloudflare.steamstatic.com/steam/apps/$appId"; $shared = "https://shared.cloudflare.steamstatic.com/store_item_assets/steam/apps/$appId"
    $cover = Save-ArtImage @("$cdn/library_600x900_2x.jpg", "$cdn/library_600x900.jpg", "$shared/library_600x900_2x.jpg") "$base-cover"
    if ($cover) { $e.cover = $cover; $e.coverSrc = 'steam'; $e.Remove('coverWide') }
    else {
      $wide = Save-ArtImage @("$cdn/header.jpg", $headerImg) "$base-cover"
      if ($wide) { $e.cover = $wide; $e.coverSrc = 'steam'; $e.coverWide = $true }
    }
    $hero = Save-ArtImage @("$cdn/library_hero.jpg", "$shared/library_hero.jpg") "$base-hero"
    if ($hero) { $e.hero = $hero }
  }
}

# SteamGridDB: search by name, then a 600x900 grid. Needs an API key.
function Resolve-ArtGrid($r, $e) {
  $h = @{ Authorization = "Bearer $($P.sgdbKey)" }
  try {
    $s = Invoke-ArtJson "https://www.steamgriddb.com/api/v2/search/autocomplete/$([uri]::EscapeDataString($r.term))" $h
  } catch {
    if ("$_" -like 'TRANSIENT:*') { throw }
    if ("$_" -match 'HTTP 40[13]') { $State.sgdbOff = $true; $State.sgdbError = 'the API key was rejected' }
    return $false
  }
  $hit = $null
  foreach ($it in @($s.data)) { if ($it -and (Test-ArtMatch $r.term ([string]$it.name) $r.aliases)) { $hit = $it; break } }
  if (-not $hit) { return $true }
  $e.sgdbId = [string]$hit.id
  if (-not $e.name) { $e.name = [string]$hit.name }
  try { $gr = Invoke-ArtJson "https://www.steamgriddb.com/api/v2/grids/game/$($hit.id)?dimensions=600x900&nsfw=false&humor=false" $h }
  catch { if ("$_" -like 'TRANSIENT:*') { throw }; return $true }
  $urls = @(@($gr.data) | Where-Object { $_ -and $_.url -and -not $_.nsfw -and -not $_.humor } | Select-Object -First 2 | ForEach-Object { [string]$_.url })
  $f = Save-ArtImage $urls "$(Get-ArtFileBase $e.key)-grid"
  if ($f) { $e.cover = $f; $e.coverSrc = 'steamgriddb'; $e.Remove('coverWide') }
  return $true
}

function ConvertTo-ArtNative($o) {
  if ($null -eq $o) { return $null }
  $o = $o.PSObject.BaseObject   # pipeline output is wrapped in PSObject, which the serializer can't handle
  if ($o -is [System.Collections.IDictionary]) {
    $h = @{}; foreach ($k in $o.Keys) { $v = ConvertTo-ArtNative $o[$k]; if ($null -ne $v) { $v = $v.PSObject.BaseObject }; $h[[string]$k] = $v }; return $h
  }
  if ($o -is [System.Collections.IEnumerable] -and $o -isnot [string]) {
    $l = New-Object System.Collections.ArrayList
    foreach ($x in $o) { $v = ConvertTo-ArtNative $x; if ($null -ne $v) { $v = $v.PSObject.BaseObject }; [void]$l.Add($v) }
    return ,$l
  }
  return $o
}
function Save-ArtCache($ser, $cache) {
  $tmp = "$($P.cacheFile).tmp"
  [IO.File]::WriteAllText($tmp, $ser.Serialize((ConvertTo-ArtNative @{ version = 1; entries = $cache })), (New-Object System.Text.UTF8Encoding $false))
  Move-Item -LiteralPath $tmp -Destination $P.cacheFile -Force
  $State.saved = [int]$State.saved + 1
}

function Invoke-ArtResolve {
  $ErrorActionPreference = 'Continue'; $ProgressPreference = 'SilentlyContinue'
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $ser.MaxJsonLength = [int]::MaxValue
    New-Item -ItemType Directory -Force -Path $P.artDir | Out-Null
    $cache = @{}
    if (Test-Path -LiteralPath $P.cacheFile) {
      try { $d = ConvertTo-ArtNative ($ser.DeserializeObject([IO.File]::ReadAllText($P.cacheFile, [Text.Encoding]::UTF8))); if ($d.entries) { $cache = $d.entries } } catch {}
    }
    $haveKey = [bool]$P.sgdbKey
    $unsaved = 0
    foreach ($r in @($P.requests)) {
      if ($State.cancel -or [int]$State.done -ge [int]$P.max) { break }
      $now = Get-ArtNow
      $e = $cache[$r.key]
      if (-not (Test-ArtPending $r $e $haveKey $now)) { continue }
      $e = if ($e) { $e.Clone() } else { @{ key = $r.key } }   # work on a copy: a transient failure leaves the cache as it was
      $retry = ($e.status -eq 'miss' -and $now -ge [int64]$e.retryAt)
      $State.current = if ($r.term) { $r.term } else { "app $($r.appId)" }
      try {
        if ($r.steam -and (-not $e.steamAt -or $retry)) { Resolve-ArtSteam $r $e; $e.steamAt = Get-ArtNow }
        if ($r.cover -and -not $e.cover -and $haveKey -and -not $State.sgdbOff -and (-not $e.sgdbAt -or $retry)) {
          if (Resolve-ArtGrid $r $e) { $e.sgdbAt = Get-ArtNow }
        }
      } catch {
        if ("$_" -like 'TRANSIENT:*') { $State.netError = ("$_" -replace '^TRANSIENT:\s*', ''); break }
        $State.lastError = "$_"
      }
      if ($e.appId -or $e.cover -or $e.name -or $e.meta) { $e.status = 'hit'; $e.Remove('retryAt'); $State.hits = [int]$State.hits + 1 }
      else { $e.status = 'miss'; $e.retryAt = (Get-ArtNow) + 7 * 86400000; $State.misses = [int]$State.misses + 1 }
      $e.at = Get-ArtNow
      $cache[$r.key] = $e
      $State.done = [int]$State.done + 1; $unsaved++
      if ($unsaved -ge 5) { Save-ArtCache $ser $cache; $unsaved = 0 }
    }
    if ($unsaved) { Save-ArtCache $ser $cache }
    $State.status = 'done'
  } catch {
    $State.error = "$($_.Exception.Message)"; $State.status = 'error'
  }
}
