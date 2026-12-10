# Generates the neutral (blank) image assets used by stealth builds.
# Run once from the repo root:  powershell -File stealth\make-blank-assets.ps1
#
# Output, all in stealth\assets\:
#   blank.png          32x32 fully transparent png  (generic replacement)
#   blank.ico          32x32 32bpp transparent ico  (windows: app icon, tray icon)
#   blank.icns         mac 128x128 icns wrapping blank.png
#   blank.svg          1x1 empty svg (res/scalable.svg, flutter/assets/icon.svg)
# Write-Host is used so the script is usable interactively.

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'stealth\assets'
New-Item -ItemType Directory -Force -Path $out | Out-Null

Add-Type -AssemblyName System.Drawing

# ---- blank.png (32x32, fully transparent) -----------------------------------
$png = Join-Path $out 'blank.png'
$bmp = New-Object System.Drawing.Bitmap 32, 32
$bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Host "wrote $png"

# ---- blank.ico (32x32, fully transparent) ---------------------------------
# Built with System.Drawing so the container is guaranteed to be valid.
$ico = Join-Path $out 'blank.ico'
$bmpIco = New-Object System.Drawing.Bitmap 32, 32
$hicon = $bmpIco.GetHicon()
$icon = [System.Drawing.Icon]::FromHandle($hicon)
$fsIco = [System.IO.File]::Create($ico)
$icon.Save($fsIco)
$fsIco.Dispose()
$icon.Dispose()
$bmpIco.Dispose()
Write-Host "wrote $ico"

# ---- blank.svg (1x1, nothing to draw) ---------------------------------------
# Same bytes as the hard variant's blanked svgs, so both variants ship identical art.
$svg = Join-Path $out 'blank.svg'
[System.IO.File]::WriteAllText($svg, '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1" viewBox="0 0 1 1"></svg>')
Write-Host "wrote $svg"

# ---- blank.icns (icns container with one ic07 = 128x128 png) ---------------
# mac only accepts ic07..ic13 png entries; 128x128 is enough, the system upscales.
$icns = Join-Path $out 'blank.icns'$bmp2 = New-Object System.Drawing.Bitmap 128, 128
$ms = New-Object System.IO.MemoryStream
$bmp2.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp2.Dispose()
$pngBytes = $ms.ToArray()
$ms.Dispose()
$inner = New-Object System.IO.MemoryStream
$w = [System.IO.BinaryWriter]::new($inner)
foreach ($c in @('i', 'c', '0', '7')) { $w.Write([byte][char]$c) }
$len = 8 + $pngBytes.Length
foreach ($b in @([byte](($len -shr 24) -band 0xFF), [byte](($len -shr 16) -band 0xFF), [byte](($len -shr 8) -band 0xFF), [byte]($len -band 0xFF))) { $w.Write($b) }
$w.Write($pngBytes)
$w.Flush()
$entry = $inner.ToArray()
$w.Dispose()
$fs = [System.IO.File]::Create($icns)
$bw = [System.IO.BinaryWriter]::new($fs)
foreach ($c in @('i', 'c', 'n', 's')) { $bw.Write([byte][char]$c) }
$total = 8 + $entry.Length
foreach ($b in @([byte](($total -shr 24) -band 0xFF), [byte](($total -shr 16) -band 0xFF), [byte](($total -shr 8) -band 0xFF), [byte]($total -band 0xFF))) { $bw.Write($b) }
$bw.Write($entry)
$bw.Dispose()
$fs.Dispose()
Write-Host "wrote $icns"
