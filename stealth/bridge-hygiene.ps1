#requires -Version 5
<#
Bridge hygiene for the flutter legs.

Dot-source this and call `Test-StealthBridge -Root <repo>` before `flutter pub get` /
`flutter build <platform>`.

`flutter/lib/generated_bridge.dart` (the flutter_rust_bridge generated dart API) is
gitignored - upstream generates it in CI (`.github/workflows/bridge.yml`, downloaded by
`build.py`) rather than checking it in. So a rename that changes the library name does
not touch it: `[lib] name = "hostcore"` decides the generated class name
(`RustdeskImpl` -> `HostcoreImpl`) and the four `rustdesk_*`/`get_rustdesk_app_name` FFI
symbols the dart side looks up *by string* in the dll. A stale copy of the file:

  * fails the build at the dart front end - `error G5FE39F1E: Type 'HostcoreImpl' not
    found` in five files, because the checked-in dart callers were renamed and the
    bridge still declares the old class. Measured 2026-12-12 on the second tree: the
    whole `flutter build windows` leg died in 22 s with ~190 such lines; and
  * if it ever got past that, the FFI strings would not resolve at run time, since the
    renamed dll exports `hostcore_core_main`.

The file is gitignored, so it is also *not* part of a delivered patch series: on CI the
bridge is regenerated from the renamed crate and matches automatically. Only local
multi-tree builds have to carry it along, which is what `-From` does.
#>

function Test-StealthBridge {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        # optional: another checkout whose bridge was already generated/renamed, e.g. the
        # sibling soft tree when building the hard variant. Copied only if it is itself valid.
        [string]$From = '',
        # the dart impl class the sources expect: `<native lib name>Impl`, from the
        # compile-time identity (HOSTCORE_STEALTH_NATIVE_LIB)
        [string]$ExpectClass = ''
    )
    $bridge = Join-Path $Root 'flutter\lib\generated_bridge.dart'
    if (-not $ExpectClass) {
        # frb names the impl class after the library name in PascalCase: the crate
        # `hostcore` generates `HostcoreImpl` (upstream: `rustdesk` -> `RustdeskImpl`)
        $lib = if ($env:HOSTCORE_STEALTH_NATIVE_LIB) { $env:HOSTCORE_STEALTH_NATIVE_LIB } else { 'hostcore' }
        $ExpectClass = $lib.Substring(0, 1).ToUpper() + $lib.Substring(1) + 'Impl'
    }
    function Read-Bridge([string]$p) {
        if (-not (Test-Path $p)) { return $null }
        # the file is one huge generated blob; reading it whole is fine (452 KB)
        return [IO.File]::ReadAllText($p)
    }
    function Test-BridgeText([string]$txt) {
        $txt -ne $null -and $txt.Contains("class $ExpectClass implements")
    }

    $txt = Read-Bridge $bridge
    if (Test-BridgeText $txt) {
        Write-Host "  bridge  : ok, $bridge declares $ExpectClass"
        return $bridge
    }

    if ($From) {
        $srcBridge = Join-Path $From 'flutter\lib\generated_bridge.dart'
        if (Test-BridgeText (Read-Bridge $srcBridge)) {
            Copy-Item $srcBridge $bridge -Force
            Write-Host "  bridge  : copied from $From (gitignored, so a branch switch does not bring it over)"
            return $bridge
        }
    }
    $why = if ($txt -eq $null) { 'the file is missing' }
    else { "it does not declare 'class $ExpectClass implements' - i.e. it is the pre-rename bridge" }
    throw "stale or missing flutter bridge: $bridge ($why)`n" +
          "It is gitignored, so it does not follow a branch switch and the rename does not edit it. Fix: regenerate it from this tree's rust sources (the generate_bridge job of .github/workflows/bridge.yml), or copy a valid one in with Test-StealthBridge -Root $Root -From <a checkout that built>"
}
