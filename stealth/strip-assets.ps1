<#
Replaces every brand image (logo / app icon / tray icon / notification icon) with
the neutral images in stealth\assets.  Run from the repo root:

  powershell -ExecutionPolicy Bypass -File stealth\strip-assets.ps1            # blank them
  powershell -ExecutionPolicy Bypass -File stealth\strip-assets.ps1 -Restore   # put them back

Originals are kept in stealth\backup\ (that folder is not meant to be committed).
Add -NeutralizeVersionInfo to also rewrite the Windows version resource strings.
#>
param(
    [switch]$Restore,
    [switch]$KeepLauncherIcons,
    [switch]$NeutralizeVersionInfo,
    [string]$ProductName = 'Remote'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$assets = Join-Path $root 'stealth\assets'
$backup = Join-Path $root 'stealth\backup'

function Ensure-Assets() {
    if (-not (Test-Path (Join-Path $assets 'blank.ico'))) {
        & (Join-Path $root 'stealth\make-blank-assets.ps1') | Out-Null
    }
}

function Replace-File([string]$rel, [string]$with) {
    $target = Join-Path $root $rel
    if (-not (Test-Path $target)) { return }
    $bak = Join-Path $backup $rel
    if ($Restore) {
        if (Test-Path $bak) {
            Copy-Item -Force $bak $target
            Write-Host "restored  $rel"
        }
        return
    }
    New-Item -ItemType Directory -Force -Path (Split-Path $bak) | Out-Null
    if (-not (Test-Path $bak)) {
        Copy-Item $target $bak
    }
    Copy-Item -Force (Join-Path $assets $with) $target
    Write-Host "blanked   $rel  <- $with"
}

# repo-wide, harmless when a file does not exist for the current platform
$mapIco = @(
    'res\icon.ico',
    'res\tray-icon.ico',
    'flutter\windows\runner\resources\app_icon.ico'
)
$mapPng = @(
    'res\icon.png',
    'res\mac-icon.png',
    'res\mac-tray-dark-x2.png',
    'res\mac-tray-light-x2.png',
    'res\32x32.png',
    'res\64x64.png',
    'res\128x128.png',
    'res\128x128@2x.png',
    'flutter\assets\scam.png',
    'flutter\ios\Runner\Assets.xcassets\LaunchImage.imageset\LaunchImage.png'
    'flutter\ios\Runner\Assets.xcassets\LaunchImage.imageset\LaunchImage@2x.png'
    'flutter\ios\Runner\Assets.xcassets\LaunchImage.imageset\LaunchImage@3x.png'
)
# flutter\assets is copied verbatim into the app bundle (pubspec `assets: - assets/`), so
# icon.svg here is what the shipped bundle shows. There is no flutter\assets\icon.png in the
# tree; common.dart falls back to assets/icon.svg.
$mapSvg = @(
    'flutter\assets\icon.svg',
    'res\logo.svg',
    'res\design.svg',
    'res\rustdesk-banner.svg',
    'res\scalable.svg'
)
$mapIcns = @(
    'flutter\macos\Runner\AppIcon.icns'
)

if ($Restore) {
    Ensure-Assets | Out-Null
    foreach ($f in $mapIco) { Replace-File $f 'blank.ico' }
    foreach ($f in $mapPng) { Replace-File $f 'blank.png' }
    foreach ($f in $mapSvg) { Replace-File $f 'blank.svg' }
    foreach ($f in $mapIcns) { Replace-File $f 'blank.icns' }
    # launcher / notification icons
    Get-ChildItem -Path (Join-Path $root 'flutter\android\app\src\main\res') -Recurse -Include 'ic_launcher*.png', 'ic_stat_logo.png' -ErrorAction SilentlyContinue |
        ForEach-Object {
            $rel = $_.FullName.Substring($root.Length + 1)
            Replace-File $rel 'blank.png'
        }
    # ios app icons
    $iosIconSet = Join-Path $root 'flutter\ios\Runner\Assets.xcassets\AppIcon.appiconset'
    if (Test-Path $iosIconSet) {
        Get-ChildItem -Path $iosIconSet -Include 'Icon-App-*.png' -Recurse | ForEach-Object {
            $rel = $_.FullName.Substring($root.Length + 1)
            Replace-File $rel 'blank.png'
        }
    }
    # the version resource is backed up by the -NeutralizeVersionInfo branch below, so
    # a restore that left it rewritten would leave the tree dirtier than it found it
    $bakRc = Join-Path $backup 'flutter\windows\runner\Runner.rc'
    if (Test-Path $bakRc) {
        Copy-Item -Force $bakRc (Join-Path $root 'flutter\windows\runner\Runner.rc')
        Write-Host 'restored  flutter\windows\runner\Runner.rc'
    }
    Write-Host 'restore done'
    return
}

Ensure-Assets
New-Item -ItemType Directory -Force -Path $backup | Out-Null
foreach ($f in $mapIco) { Replace-File $f 'blank.ico' }
foreach ($f in $mapPng) { Replace-File $f 'blank.png' }
foreach ($f in $mapSvg) { Replace-File $f 'blank.svg' }
foreach ($f in $mapIcns) { Replace-File $f 'blank.icns' }

# Android: the notification icon is always blanked; the launcher icons are optional.
$res = Join-Path $root 'flutter\android\app\src\main\res'
if (Test-Path $res) {
    $patterns = if ($KeepLauncherIcons) { @('ic_stat_logo.png') } else { @('ic_launcher*.png', 'ic_stat_logo.png') }
    Get-ChildItem -Path $res -Recurse -Include $patterns -ErrorAction SilentlyContinue |
        ForEach-Object {
            $rel = $_.FullName.Substring($root.Length + 1)
            Replace-File $rel 'blank.png'
        }
}

# iOS app icons (blank = no recognisable icon on the home screen)
$iosIconSet = Join-Path $root 'flutter\ios\Runner\Assets.xcassets\AppIcon.appiconset'
if (Test-Path $iosIconSet) {
    Get-ChildItem -Path $iosIconSet -Include 'Icon-App-*.png' -Recurse | ForEach-Object {
        $rel = $_.FullName.Substring($root.Length + 1)
        Replace-File $rel 'blank.png'
    }
}

if ($NeutralizeVersionInfo) {
    $rc = Join-Path $root 'flutter\windows\runner\Runner.rc'
    if (Test-Path $rc) {
        $bakRc = Join-Path $backup 'flutter\windows\runner\Runner.rc'
        New-Item -ItemType Directory -Force -Path (Split-Path $bakRc) | Out-Null
        if (-not (Test-Path $bakRc)) { Copy-Item $rc $bakRc }
        $text = Get-Content -Raw $rc
        foreach ($k in @('ProductName', 'FileDescription', 'CompanyName', 'InternalName', 'OriginalFilename')) {
            $text = $text -replace "(VALUE `"$k`",\s*)`"[^`"]*`"", "`$1`"$ProductName`""
        }
        $text = $text -replace '(VALUE "LegalCopyright",\s*)`"[^`"]*`"', '`$1`" `" "'
        $text = $text -replace '(VALUE "OriginalFilename",\s*)`"[^`"]*`"', "`$1`"$ProductName.exe`""
        Set-Content -NoNewline -Path $rc -Value $text
        Write-Host "neutralized version info in flutter\windows\runner\Runner.rc (ProductName=$ProductName)"
    }
}

# Self-check, mirrors the one in stealth/strip-assets.sh: Replace-File silently skips paths that
# do not exist, which once hid the fact that this list named flutter\assets\icon.png (there is no
# such file) while the real flutter\assets\icon.svg and the 640 KB scam.png screenshot stayed
# branded in the shipped bundle.
$critical = @(
    'flutter\assets\icon.svg',
    'flutter\assets\scam.png',
    'res\icon.png',
    'res\icon.ico',
    'res\logo.svg'
)
foreach ($f in $critical) {
    $p = Join-Path $root $f
    if (-not (Test-Path $p)) { continue }
    $n = (Get-Item $p).Length
    if ($n -gt 4096) {
        throw "strip-assets: $f is still $n bytes -- it was not blanked, the artifact stays branded"
    }
}

Write-Host 'strip done'
