<#
Builds the HARD stealth build for Windows: the branch itself has the sciter UI
(src/ui*), tray, whiteboard, delegate and their dependencies physically removed,
and the brand art is already neutral in the tree -- nothing is stripped at build
time and nothing has to be restored afterwards.

Prerequisites: rust + MSVC, vcpkg (VCPKG_ROOT set, libvpx/libyuv/opus/aom installed),
flutter SDK on PATH.  Run from the repo root:

  powershell -ExecutionPolicy Bypass -File stealth\build-hard-windows.ps1
  powershell -ExecutionPolicy Bypass -File stealth\build-hard-windows.ps1 -Features "flutter,hwcodec,vram"
  powershell -ExecutionPolicy Bypass -File stealth\build-hard-windows.ps1 -Server rs.example.com -Key "PUBKEY==" -Api https://api.example.com -Relay 1.2.3.4:21117
  powershell -ExecutionPolicy Bypass -File stealth\build-hard-windows.ps1 -App DeskRelay -Org com.deskrelay -PortBase 22116 -SkipFlutter

-Server/-Key/-Api/-Relay are baked into the binary (option_env! in src/stealth.rs)
and re-written into the config of every process on every start (see README.md SS1.1).
-App/-Org/-PortBase/-Docs decide the build identity (config dir, service name, window
title, uni-link scheme, the four ports, the PE version resource): one environment for
both variants, see stealth/identity-env.ps1. An empty value keeps upstream's name.

NOTE: this branch deletes dependencies, and its Cargo.lock was refreshed to match
(one commit, 18 crates plus their transitive deps dropped), so the build below uses
`--locked`. If you edit Cargo.toml yourself, drop `--locked` and let cargo rewrite
the lock file, then commit it.

Output: flutter\build\windows\x64\runner\Release\
#>
param(
    [string]$Features = 'flutter,hwcodec',
    [switch]$NoStealth,
    # identity of this build ("" = keep upstream's name and ports). Same single source of
    # truth as the soft branch: stealth/identity-env.ps1 -> RUSTDESK_STEALTH_* env vars, read
    # by libs/hbb_common/build.rs, build.rs and libs/portable/build.rs, and by
    # flutter/android/app/build.gradle for the apk package/label.
    [string]$App = 'DeskRelay',
    [string]$Org = 'com.deskrelay',
    [string]$PortBase = '22116',
    # documentation host the translated help links point at; '' = none at all
    [string]$Docs = '',
    [string]$Server = '',
    [string]$Key = '',
    [string]$Api = '',
    [string]$Relay = '',
    [switch]$KeepBranding,
    [switch]$SkipFlutter
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

. (Join-Path $PSScriptRoot 'identity-env.ps1')
Set-StealthIdentity -App $App -Org $Org -PortBase $PortBase -Docs $Docs `
    -Server $Server -Key $Key -Api $Api -Relay $Relay

if (-not $KeepBranding) {
    # On this branch the brand IMAGES are already blank in the tree (stealth/hard-assets.ps1),
    # but the exe's version resource still has to follow the build identity: Runner.rc ships
    # neutralised strings, and this rewrites them from $App/$Org (same script and same code
    # path the soft branch and the CI legs use). It leaves flutter/windows/runner/Runner.rc
    # dirty on purpose; put it back with `stealth\windows-brand.ps1 -Mode restore` (that is
    # what the local build loop does at the end of every run).
    & (Join-Path $root 'stealth\strip-assets.ps1') -NeutralizeVersionInfo `
        -ProductName $(if ($App) { $App } else { 'Remote' }) -Org $Org
}

# read by option_env!() in src/stealth.rs
$env:RUSTDESK_STEALTH_SERVER = $Server
$env:RUSTDESK_STEALTH_KEY = $Key
$env:RUSTDESK_STEALTH_API = $Api
$env:RUSTDESK_STEALTH_RELAY = $Relay
if ($Server) { Write-Host "baked server: $Server (key $(if ($Key) { 'set' } else { 'empty' }))" }

# `flutter` is in the default feature set on this branch; stealth is opt-in here so
# that a plain `cargo build` still gives you a normal (non-stealth) hard build.
$all = $Features
if (-not $NoStealth -and $all -notmatch '(^|,)stealth(,|$)') { $all = "$all,stealth" }
Write-Host "cargo build --locked --release --lib --features $all"
cargo build --locked --release --lib --features $all
if ($LASTEXITCODE -ne 0) { throw "cargo build failed" }

if ($SkipFlutter) { return }

Set-Location (Join-Path $root 'flutter')
flutter pub get
if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed" }
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed" }

$out = Join-Path $root 'flutter\build\windows\x64\runner\Release'
Write-Host ""
Write-Host "built: $out"
Write-Host "no sciter.dll / no tray process / no whiteboard in that folder"
Write-Host "one-time authorization (elevated):  $out\rustdesk.exe --silent-install"
Write-Host "                                  then: rustdesk.exe --stealth authorize --password <pw>"
Write-Host "check predefined server:          rustdesk.exe --stealth status"
Write-Host "optional: rename rustdesk.exe to a neutral name before installing (service/shortcut names follow it)"
