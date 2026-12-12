# stealth-hard: replace every brand asset that is still referenced by the build
# with a transparent placeholder, and delete the brand art that nothing reads
# any more. Runs in-place on the `stealth-hard` tree (no backup/restore pair --
# the neutralised bytes ARE the branch). Idempotent.
#
#   powershell -ExecutionPolicy Bypass -File stealth\hard-assets.ps1
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot)
)
$ErrorActionPreference = 'Stop'
$assets = Join-Path $PSScriptRoot 'assets'
foreach ($f in 'blank.ico', 'blank.png', 'blank.icns') {
    if (-not (Test-Path (Join-Path $assets $f))) {
        throw "missing stealth\assets\$f -- run stealth\make-blank-assets.ps1 first"
    }
}

function Copy-Blank([string]$rel, [string]$blank) {
    $dst = Join-Path $Root $rel
    if (-not (Test-Path $dst)) { Write-Host "skip (absent) $rel"; return }
    Copy-Item -Force (Join-Path $assets $blank) $dst
    Write-Host "blanked  $rel  <- $blank"
}

# --- icons compiled into the binaries -----------------------------------------
# flutter/windows/runner/Runner.rc:55  IDI_APP_ICON ICON "resources\app_icon.ico"
# libs/portable/build.rs              winres icon for the portable launcher
# build.py / appimage builders        res/*.png, res/scalable.svg for deb/AppImage
# flutter/pubspec.yaml:134,141        image_path: ../res/icon.png, ../res/mac-icon.png
Copy-Blank 'flutter\windows\runner\resources\app_icon.ico' 'blank.ico'
Copy-Blank 'res\icon.ico'            'blank.ico'
Copy-Blank 'res\tray-icon.ico'       'blank.ico'   # autostart/desktop files still point here
Copy-Blank 'flutter\macos\Runner\AppIcon.icns' 'blank.icns'
foreach ($p in 'res\icon.png', 'res\32x32.png', 'res\64x64.png', 'res\128x128.png',
    'res\128x128@2x.png', 'res\mac-icon.png', 'flutter\assets\scam.png') {
    Copy-Blank $p 'blank.png'
}
# Android: launcher icon + the foreground of the adaptive icon + the notification
# icon (MainService.kt uses R.mipmap.ic_stat_logo).
foreach ($d in 'mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi') {
    foreach ($n in 'ic_launcher', 'ic_launcher_round', 'ic_launcher_foreground', 'ic_stat_logo') {
        Copy-Blank "flutter\android\app\src\main\res\mipmap-$d\$n.png" 'blank.png'
    }
}

# iOS: actool compiles the AppIcon set and wants the pixel size every slot
# declares, so write a proper transparent png per slot instead of copying the
# 1x1 placeholder. The 1024x1024 marketing icon is filled with opaque black:
# App Store submission rejects an app icon with transparent pixels.
function New-BlankPng([string]$dst, [int]$px, [bool]$opaque) {
    try {
        Add-Type -AssemblyName System.Drawing
        $bmp = New-Object System.Drawing.Bitmap $px, $px
        if ($opaque) {
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.Clear([System.Drawing.Color]::FromArgb(255, 0, 0, 0))
            $g.Dispose()
        }
        $bmp.Save($dst, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
        Write-Host "blanked  $dst  (${px}x${px})"
    } catch {
        # No System.Drawing (pwsh on Linux without libgdiplus): a 1x1 png still
        # builds, Xcode only complains about the icon size.
        Copy-Item -Force (Join-Path $assets 'blank.png') $dst
        Write-Host "blanked  $dst  <- assets\blank.png (1x1 fallback)"
    }
}

$appiconset = 'flutter\ios\Runner\Assets.xcassets\AppIcon.appiconset'
$manifest = Join-Path $Root (Join-Path $appiconset 'Contents.json')
if (Test-Path $manifest) {
    foreach ($img in ([IO.File]::ReadAllText($manifest) | ConvertFrom-Json).images) {
        if (-not $img.filename) { continue }
        $rel = Join-Path $appiconset $img.filename
        $dst = Join-Path $Root $rel
        if (-not (Test-Path $dst)) { Write-Host "skip (absent) $rel"; continue }
        $size = [double](($img.size -split 'x')[0])
        $scale = [double](("$($img.scale)" -replace '[^0-9.]', ''))
        $px = [int][Math]::Ceiling($size * $scale)
        New-BlankPng $dst $px ($img.idiom -eq 'ios-marketing')
    }
} else {
    Write-Host 'skip (absent) iOS AppIcon.appiconset'
}

# --- svgs: keep the file, drop the drawing ------------------------------------
$blank = '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1" viewBox="0 0 1 1"></svg>'
foreach ($rel in 'res\scalable.svg', 'flutter\assets\icon.svg') {
    $dst = Join-Path $Root $rel
    if (Test-Path $dst) {
        [IO.File]::WriteAllText($dst, $blank, (New-Object System.Text.UTF8Encoding($false)))
        Write-Host "blanked  $rel"
    }
}

# adaptive-icon background (@color/ic_launcher_background) would otherwise still
# paint a white square behind the (now transparent) foreground.
$bg = Join-Path $Root 'flutter\android\app\src\main\res\values\ic_launcher_background.xml'
if (Test-Path $bg) {
    $t = [IO.File]::ReadAllText($bg)
    $t = $t -replace '(<color name="ic_launcher_background">)#[0-9a-fA-F]+(</color>)', '${1}#00000000${2}'
    [IO.File]::WriteAllText($bg, $t, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host 'adaptive icon background -> #00000000'
}
Write-Host 'done.'
Write-Host @'
Brand art that nothing (code or markdown) references is deleted in the branch with

    git rm res/logo.svg res/design.svg res/rustdesk-banner.svg `
           res/mac-tray-dark-x2.png res/mac-tray-light-x2.png

(res/mac-tray-*.png were only read by the deleted src/tray.rs macOS menu bar icon.)
res/logo-header.svg and res/rustdesk-server-pro-ar.svg are kept on purpose: docs/README*.md
still embeds them, and they never reach a binary.
'@
