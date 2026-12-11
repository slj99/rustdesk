#requires -Version 5
<#
One place that turns build parameters into the identity/network environment every
stealth build reads:

  * `libs/hbb_common/build.rs`  -> APP_NAME, ORG, DOCS, SERVER, KEY, UPDATE_HOST,
                                   PORT_BASE, VER_TYPE           (rust half)
  * `build.rs` (root)           -> BUILD_APP_NAME, BUILD_ORG    (window titles, uni
                                   link scheme, service names)
  * `libs/portable/build.rs`    -> BUILD_APP_NAME               (single-file packer)
  * `flutter/android/app/build.gradle` -> APP_ID, APP_LABEL, NATIVE_LIB (apk identity)

Setting them here instead of in each build script keeps a Windows build, an apk and a
cross-built mac library from drifting apart: the same values have to produce the same
names, or the payload and the packer disagree about where the config lives.

Usage (dot-source, then call):

  . stealth\identity-env.ps1
  Set-StealthIdentity -App DeskRelay -Org com.deskrelay -PortBase 22116 -Docs ''

`-Docs` is special: an empty value is meaningful (no documentation host at all, so the
translated help links render as nothing), which is why "not passed" is spelled by the
sentinel `__unset__` instead of an empty string. Everything else: an empty value means
"leave it to the crate default", i.e. upstream's value.
#>
function Set-StealthIdentity {
    param(
        [string]$App = '',
        [string]$Org = '',
        [string]$PortBase = '',
        [object]$Docs = '__unset__',
        [string]$Server = '',
        [string]$Key = '',
        [string]$Api = '',
        [string]$Relay = '',
        [string]$UpdateHost = '',
        [string]$VerType = '',
        # Android only: the installed package name and the launcher label. Both are
        # derived from -App/-Org by gradle when left empty.
        [string]$AppId = '',
        [string]$AppLabel = '',
        # Android only: file name (without `lib`/`.so`) of the native archive staged
        # into jniLibs; the cargo library keeps its own name.
        [string]$NativeLib = ''
    )
    $map = [ordered]@{
        RUSTDESK_STEALTH_APP_NAME     = $App
        RUSTDESK_STEALTH_ORG          = $Org
        RUSTDESK_STEALTH_PORT_BASE    = $PortBase
        RUSTDESK_STEALTH_SERVER       = $Server
        RUSTDESK_STEALTH_KEY          = $Key
        RUSTDESK_STEALTH_API          = $Api
        RUSTDESK_STEALTH_RELAY        = $Relay
        RUSTDESK_STEALTH_UPDATE_HOST  = $UpdateHost
        RUSTDESK_STEALTH_VER_TYPE     = $VerType
        RUSTDESK_STEALTH_APP_ID       = $AppId
        RUSTDESK_STEALTH_APP_LABEL    = $AppLabel
        RUSTDESK_STEALTH_NATIVE_LIB   = $NativeLib
    }
    foreach ($name in $map.Keys) {
        $value = $map[$name]
        if ($value) { Set-Item -Path "Env:$name" -Value $value }
    }
    if ($Docs -ne '__unset__') { Set-Item -Path 'Env:RUSTDESK_STEALTH_DOCS' -Value $Docs }

    # What the build is going to look like on the machine, spelled out once so a build
    # log answers "which identity did this artifact carry" without opening the binary.
    $app = if ($App) { $App } else { 'RustDesk (upstream)' }
    $pkg = if ($AppId) { $AppId } elseif ($App -and $Org) { ($Org + '.' + $App).ToLower() } else { 'com.hostapp.core (neutral default)' }
    "identity     : app=$app org=$(if ($Org) { $Org } else { 'com.carriez (upstream)' }) port-base=$(if ($PortBase) { $PortBase } else { '21116 (upstream)' })"
    "identity     : android package=$pkg native=$(if ($NativeLib) { $NativeLib } else { 'rustdesk (upstream)' }) docs=$(if ($Docs -eq '__unset__') { 'upstream' } elseif ($Docs) { $Docs } else { '<none>' })"
}
