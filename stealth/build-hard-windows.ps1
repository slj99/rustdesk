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
  powershell -ExecutionPolicy Bypass -File stealth\build-hard-windows.ps1 -ProductName RemoteControl -SkipFlutter

-Server/-Key/-Api/-Relay are baked into the binary (option_env! in src/stealth.rs)
and re-written into the config of every process on every start (see README.md §1.1).

NOTE: this branch deletes dependencies, and its Cargo.lock was refreshed to match
(one commit, 18 crates plus their transitive deps dropped), so the build below uses
`--locked`. If you edit Cargo.toml yourself, drop `--locked` and let cargo rewrite
the lock file, then commit it.

Output: flutter\build\windows\x64\runner\Release\
#>
param(
    [string]$Features = 'flutter,hwcodec',
    [switch]$NoStealth,
    [string]$ProductName = '',
    [string]$Server = '',
    [string]$Key = '',
    [string]$Api = '',
    [string]$Relay = '',
    [switch]$SkipFlutter
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

# Optional: re-brand the exe version resource that the flutter runner compiles in
# (flutter\windows\runner\Runner.rc already ships neutralised on this branch, this
# is only to pick a different neutral name).  Leaves the tree dirty on purpose.
if ($ProductName) {
    $rc = Join-Path $root 'flutter\windows\runner\Runner.rc'
    $text = [IO.File]::ReadAllText($rc, [Text.Encoding]::UTF8)
    $map = @{
        CompanyName     = ''
        FileDescription = $ProductName
        InternalName    = $ProductName
        LegalCopyright  = ''
        OriginalFilename = "$ProductName.exe"
        ProductName     = $ProductName
    }
    foreach ($k in $map.Keys) {
        $v = $map[$k]
        $text = [regex]::Replace($text, "(VALUE `"$k`",\s*)`"[^`"]*`"", "`$1`"$v`"")
    }
    [IO.File]::WriteAllText($rc, $text, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "version info: ProductName=$ProductName (Runner.rc rewritten in place)"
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
