<#
Builds a stealth (隐密) Windows client: librustdesk.dll with the `stealth` cargo
feature, brand images and the PE version resource neutralized, then the Flutter
windows runner that bundles it.

Prerequisites: rust + MSVC, vcpkg (VCPKG_ROOT set, libvpx/libyuv/opus/aom installed),
flutter SDK on PATH.  Run from the repo root:

  powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1
  powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1 -Features "flutter,hwcodec,vram"
  powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1 -KeepBranding
  powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1 -App DeskRelay -Org com.deskrelay -PortBase 22116
  powershell -ExecutionPolicy Bypass -File stealth\build-windows.ps1 -Server rs.example.com -Key "PUBKEY==" -Api https://api.example.com -Relay 1.2.3.4:22117

-App/-Org/-PortBase are the build's identity: the exe/service/config/window names, the
firewall rule and the port block all come from them (see stealth/README.md, "Identity").
The -Server/-Key/-Api/-Relay values are baked into the binary (compile time) and are
re-written into the config of every process on every start: the machine talks to that
relay from the first boot on, no GUI needed.  Omit them to configure later with
`--stealth server <id-server> <key> <api> <relay>`.

Output: flutter\build\windows\x64\runner\Release\
#>
param(
    [string]$Features = 'flutter,hwcodec',
    [switch]$KeepBranding,
    # identity of this build ("" = keep upstream's name and ports)
    [string]$App = 'DeskRelay',
    [string]$Org = 'com.deskrelay',
    [string]$PortBase = '22116',
    # documentation host the translated help links point at; '' = none at all
    [string]$Docs = '',
    [string]$Server = '',
    [string]$Key = '',
    [string]$Api = '',
    [string]$Relay = '',
    [switch]$SkipFlutter
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

. (Join-Path $PSScriptRoot 'identity-env.ps1')
Set-StealthIdentity -App $App -Org $Org -PortBase $PortBase -Docs $Docs `
    -Server $Server -Key $Key -Api $Api -Relay $Relay

if (-not $KeepBranding) {
    # the PE version resource follows $App/$Org; blank images come from the same script CI uses
    & (Join-Path $root 'stealth\strip-assets.ps1') -NeutralizeVersionInfo `
        -ProductName $(if ($App) { $App } else { 'Remote' }) -Org $Org
}

$all = "$Features,stealth"
Write-Host "cargo build --release --lib --features $all"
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
Write-Host "one-time authorization (elevated):  $out\rustdesk.exe --silent-install"
Write-Host "                                  then: rustdesk.exe --stealth authorize --password <pw>"
Write-Host "check predefined server:          rustdesk.exe --stealth status"
Write-Host "optional: rename rustdesk.exe to a neutral name before installing (service/shortcut names follow it)"
