<#
Builds a stealth (隐密) Windows client: hostcore.dll with the `stealth` cargo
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
    # Public endpoints. Every one defaults to "none" here, which is the anti-detection
    # stance: no public STUN, no public IPv6-translation domain, no public api domain -
    # this build only ever dials the relay it is given. Pass values to opt back in
    # ($IceServers is a comma-separated list of stun:host:port).
    [string]$IceServers = '',
    [string]$PunchDomain = '',
    [string]$PublicDomain = '',
    [switch]$SkipFlutter
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

. (Join-Path $PSScriptRoot 'identity-env.ps1')
Set-StealthIdentity -App $App -Org $Org -PortBase $PortBase -Docs $Docs `
    -Server $Server -Key $Key -Api $Api -Relay $Relay `
    -IceServers $IceServers -PunchDomain $PunchDomain -PublicDomain $PublicDomain

# Path hygiene (anti-detection layer 4): a release build still prints the source
# path of every panic site and log call site, and those paths name the machine
# and the project. rustc rewrites them at compile time, and the flag has to be
# set once here so both the cargo leg and the cargo run inside `flutter build
# windows` (CMake inherits our environment) see it.
. (Join-Path $PSScriptRoot 'build-flags.ps1')
Set-StealthRustFlags -Tree $root -Triple 'x86_64-pc-windows-msvc' | Out-Null

# Preflight for the C headers `scrap`/`magnum-opus` bind against. A manifest-mode
# `vcpkg install --triplet <other>` (the android leg) deletes them - it syncs the installed
# tree to that triplet's plan - and the cargo leg then dies five minutes later inside
# bindgen: libs/scrap/src/bindings/vpx_ffi.h:1:10: fatal error: 'vpx/vp8.h' file not found
# (panic at libs/scrap/build.rs:161). Check one second in, before anything in the tree is
# touched, and say what to run. Called with `&`, not dot-sourced: that script's param()
# defaults would land in this scope and clobber our variables.
if ($env:VCPKG_ROOT) {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $global:LASTEXITCODE = 0
    & (Join-Path $PSScriptRoot 'vcpkg-repair.ps1') -Check -VcpkgRoot $env:VCPKG_ROOT 2>&1 |
        ForEach-Object { Write-Host "  vcpkg      | $_" }
    $vcpkgCheck = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    if ($vcpkgCheck -ne 0) {
        throw ('the x64-windows-static vcpkg triplet is missing its headers (another triplet ' +
            'was installed in manifest mode, which prunes this one); run: powershell ' +
            '-NoProfile -ExecutionPolicy Bypass -File stealth\vcpkg-repair.ps1')
    }
}

if (-not $KeepBranding) {
    # the PE version resource follows $App/$Org; blank images come from the same script CI uses
    & (Join-Path $root 'stealth\strip-assets.ps1') -NeutralizeVersionInfo `
        -ProductName $(if ($App) { $App } else { 'Remote' }) -Org $Org
}

# The vcpkg archives were compiled elsewhere on this machine, and their object files
# already contain the paths of that build (`D:\vcpkg\buildtrees\...`, the Visual Studio
# root). rustc's remap cannot reach those; this rewrites them inside the archives, with
# the same neutral prefixes build-flags.ps1 gave the rust side and the same byte length,
# so linking a stealth build leaves no machine path behind. Idempotent.
$py = Resolve-Python
# Same harness note as in the other builders: python reports on stderr, and under
# $ErrorActionPreference=Stop that becomes a terminating error.
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
& $py (Join-Path $PSScriptRoot 'av-archive.py') --apply --dir "$env:VCPKG_ROOT\installed\x64-windows-static" --tree $root 2>&1 |
    ForEach-Object { Write-Host "  archive | $_" }
$archCode = $LASTEXITCODE
$ErrorActionPreference = $prevEap
if ($archCode -ne 0) { throw "av-archive failed (exit $archCode)" }

$all = "$Features,stealth"
Write-Host "cargo build --release --lib --features $all"
cargo build --locked --release --lib --features $all
if ($LASTEXITCODE -ne 0) { throw "cargo build failed" }

if ($SkipFlutter) { return }

# A build tree configured before the project/target was renamed keeps a stale
# `$<TARGET_FILE_DIR:old-name>` in its cache and cmake then dies at the generate
# step. See stealth/cmake-hygiene.ps1 for why this is not visible in the sources.
. (Join-Path $PSScriptRoot 'cmake-hygiene.ps1')
Clear-StaleFlutterCMake -Root $root -Platform windows | Out-Null

# The generated dart bridge is gitignored (CI generates it, see bridge.yml), so a tree
# that has one from before the rename keeps the pre-rename class and FFI symbol names
# and the dart front end fails with ~190 "Type '<new>Impl' not found" errors.
. (Join-Path $PSScriptRoot 'bridge-hygiene.ps1')
[void](Test-StealthBridge -Root $root)

Set-Location (Join-Path $root 'flutter')
flutter pub get
if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed" }
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed" }

$out = Join-Path $root 'flutter\build\windows\x64\runner\Release'

# A flutter plugin compiled from a git checkout, and the dart AOT snapshot, carry their
# own compile-time paths and string literals: `E:\...\flutter\windows\flutter\
# ephemeral\...`, an upstream author's `C:\Users\kingtous\...`, the dart source URI of
# the generated plugin registrant, an upstream default port. rustc's
# `--remap-path-prefix` cannot reach any of those (different compiler), so this
# rewrites them inside the built bundle: same byte length, idempotent.
# See stealth/av-scrub.py for why a length-preserving patch of a binary is safe.
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
& $py (Join-Path $PSScriptRoot 'av-scrub.py') --apply --check --dir $out --tree $root 2>&1 |
    ForEach-Object { Write-Host "  scrub   | $_" }
$scrubCode = $LASTEXITCODE
$ErrorActionPreference = $prevEap
if ($scrubCode -ne 0) { throw "av-scrub failed (exit $scrubCode)" }

Write-Host ""
Write-Host "built: $out"
Write-Host "one-time authorization (elevated):  $out\hostcore.exe --silent-install"
Write-Host "                                  then: hostcore.exe --stealth authorize --password <pw>"
Write-Host "check predefined server:          hostcore.exe --stealth status"
Write-Host "optional: rename hostcore.exe to a neutral name before installing (service/shortcut names follow it)"
