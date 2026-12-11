# Builds installer\out\Spectrum.ico and installer\out\Spectrum.exe (no admin, no extra tools: uses the .NET Framework compiler that ships with Windows).
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$out = Join-Path $PSScriptRoot 'out'
New-Item -ItemType Directory -Force $out | Out-Null

# ---- icon: the Spectrum triangle (same as ui/favicon.svg), drawn at each size and packed as a PNG-in-ICO
function New-IconPng([int]$s) {
  $bmp = New-Object System.Drawing.Bitmap $s, $s
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'AntiAlias'; $g.PixelOffsetMode = 'HighQuality'; $g.Clear([System.Drawing.Color]::Transparent)
  $k = $s / 32.0
  # rounded dark tile
  $r = 8 * $k; $p = New-Object System.Drawing.Drawing2D.GraphicsPath
  $p.AddArc(0, 0, 2*$r, 2*$r, 180, 90); $p.AddArc($s-2*$r-0.01, 0, 2*$r, 2*$r, 270, 90)
  $p.AddArc($s-2*$r-0.01, $s-2*$r-0.01, 2*$r, 2*$r, 0, 90); $p.AddArc(0, $s-2*$r-0.01, 2*$r, 2*$r, 90, 90); $p.CloseFigure()
  $g.FillPath((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 13, 15, 23))), $p)
  # pink -> mint -> blue diagonal gradient
  $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush ((New-Object System.Drawing.PointF ([single](4 * $k)), ([single](3 * $k))), (New-Object System.Drawing.PointF ([single](29 * $k)), ([single](29 * $k))), [System.Drawing.Color]::Red, [System.Drawing.Color]::Blue)
  $cb = New-Object System.Drawing.Drawing2D.ColorBlend 3
  $cb.Colors = [System.Drawing.Color[]]@([System.Drawing.Color]::FromArgb(255, 255, 61, 110), [System.Drawing.Color]::FromArgb(255, 61, 255, 176), [System.Drawing.Color]::FromArgb(255, 61, 123, 255))
  $cb.Positions = [single[]]@(0, 0.5, 1); $br.InterpolationColors = $cb
  $pt = { param($x, $y) New-Object System.Drawing.PointF ([single]($x * $k)), ([single]($y * $k)) }
  $pen = New-Object System.Drawing.Pen $br, ([single][Math]::Max(1.4, 2.6 * $k)); $pen.LineJoin = 'Round'
  $g.DrawPolygon($pen, [System.Drawing.PointF[]]@((& $pt 16 5), (& $pt 27 25), (& $pt 5 25)))
  $g.FillPolygon($br, [System.Drawing.PointF[]]@((& $pt 16 13), (& $pt 21 22), (& $pt 11 22)))
  $g.Dispose()
  $ms = New-Object IO.MemoryStream; $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  return ,$ms.ToArray()
}
$sizes = 16, 20, 24, 32, 40, 48, 64, 96, 128, 256
$pngs = foreach ($s in $sizes) { ,(New-IconPng $s) }
$ico = Join-Path $out 'Spectrum.ico'
$fs = [IO.File]::Create($ico); $w = New-Object IO.BinaryWriter $fs
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
  $s = $sizes[$i]; $b = $pngs[$i]
  $w.Write([byte]($s % 256)); $w.Write([byte]($s % 256)); $w.Write([byte]0); $w.Write([byte]0)
  $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$b.Length); $w.Write([uint32]$offset)
  $offset += $b.Length
}
foreach ($b in $pngs) { $w.Write([byte[]]$b) }
$w.Close()
[IO.File]::WriteAllBytes((Join-Path $out 'Spectrum-256.png'), $pngs[-1])

# ---- exe
$csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
$exe = Join-Path $out 'Spectrum.exe'
# Bundled Chromium engine (CEF 158 via CefSharp 158, from nuget.org; see installer\cef)
$cef    = Join-Path $PSScriptRoot 'cef'
$native = Join-Path $cef 'chromiumembeddedframework.runtime.win-x64\runtimes\win-x64\native'
$locs   = Join-Path $cef 'chromiumembeddedframework.runtime.win-x64\CEF\win-x64\locales'
$csx64  = Join-Path $cef 'cefsharp.common\CefSharp\x64'
$cslib  = Join-Path $cef 'cefsharp.common\lib\net462'
$cswf   = Join-Path $cef 'cefsharp.winforms\lib\net462'
if (-not (Test-Path (Join-Path $native 'libcef.dll'))) { throw "Chromium engine files are missing from $cef" }
& $csc /nologo /target:winexe /optimize+ /platform:x64 "/win32icon:$ico" "/win32manifest:$(Join-Path $PSScriptRoot 'Spectrum.manifest')" "/out:$exe" /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Net.dll `
  "/r:$cslib\CefSharp.dll" "/r:$cslib\CefSharp.Core.dll" "/r:$cswf\CefSharp.WinForms.dll" (Join-Path $PSScriptRoot 'SpectrumLauncher.cs')
if ($LASTEXITCODE -ne 0) { throw "Compiling Spectrum.exe failed" }
# engine files next to the exe (dxcompiler.dll is only for WebGPU, which Spectrum doesn't use)
Get-ChildItem $out -File | Where-Object { $_.Name -notin 'Spectrum.exe', 'Spectrum.ico', 'Spectrum-256.png' } | Remove-Item -Force
Get-ChildItem $native -File | Where-Object { $_.Name -ne 'dxcompiler.dll' } | Copy-Item -Destination $out -Force
Copy-Item "$cslib\CefSharp.dll", "$cslib\CefSharp.Core.dll", "$cswf\CefSharp.WinForms.dll", "$csx64\CefSharp.Core.Runtime.dll", "$csx64\CefSharp.BrowserSubprocess.Core.dll" -Destination $out -Force
New-Item -ItemType Directory -Force (Join-Path $out 'locales') | Out-Null
Copy-Item (Join-Path $locs 'en-US.pak') -Destination (Join-Path $out 'locales') -Force
if ($LASTEXITCODE -ne 0) { throw "Compiling Spectrum.exe failed" }
Write-Host "Built $exe"
