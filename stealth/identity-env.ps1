#requires -Version 5
<#
One place that turns build parameters into the identity/network environment every
stealth build reads:

  * `libs/hostbase/build.rs`  -> APP_NAME, ORG, DOCS, SERVER, KEY, UPDATE_HOST,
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

Some values mean something when they are *empty*: `-Docs ''` is "this build shows no
help link", `-Key ''` / `-UpdateHost ''` / `-VerType ''` / `-Server ''` are "no public
key / no update-check URL or type names / no predefined relay host". Those are written
into the environment as the `none` sentinel, because Windows cannot hold an empty
variable (and `-Docs` additionally spells "not passed at all" as `__unset__`, since an
empty string is meaningful there). Every other empty parameter means "leave it to the
crate default", i.e. upstream's value -- so only pass what you actually mean.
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
        # Public endpoints the upstream build dials without being told to. Passing an
        # empty value means "this build dials none of them": no public STUN server, no
        # public IPv6-translation domain, no public api/cloud domain. `-IceServers` is a
        # comma-separated list of `stun:host:port`.
        [string]$IceServers = '',
        [string]$PunchDomain = '',
        [string]$PublicDomain = '',
        # Android only: the installed package name and the launcher label. Both are
        # derived from -App/-Org by gradle when left empty.
        [string]$AppId = '',
        [string]$AppLabel = '',
        # Android only: file name (without `lib`/`.so`) of the native archive staged
        # into jniLibs; the cargo library keeps its own name.
        [string]$NativeLib = ''
    )
    $map = [ordered]@{
        HOSTCORE_STEALTH_APP_NAME     = $App
        HOSTCORE_STEALTH_ORG          = $Org
        HOSTCORE_STEALTH_PORT_BASE    = $PortBase
        HOSTCORE_STEALTH_API          = $Api
        HOSTCORE_STEALTH_RELAY        = $Relay
        HOSTCORE_STEALTH_APP_ID       = $AppId
        HOSTCORE_STEALTH_APP_LABEL    = $AppLabel
        HOSTCORE_STEALTH_NATIVE_LIB   = $NativeLib
    }
    foreach ($name in $map.Keys) {
        $value = $map[$name]
        if ($value) { Set-Item -Path "Env:$name" -Value $value }
    }

    # Variables where "no value at all" is a meaningful setting. An empty parameter is
    # written as the `none` sentinel, because a Windows environment block cannot hold an
    # empty variable and PowerShell's `$env:X = ''` deletes it: the build scripts could
    # not tell an intentionally empty value from an unset one (unset = keep upstream's
    # name). libs/hostbase/build.rs maps the sentinel back to the empty string.
    # The emptiness only counts when the parameter is named explicitly; `-Docs` spells
    # "not passed at all" as `__unset__` because an empty string is taken there.
    $nullable = [ordered]@{
        HOSTCORE_STEALTH_DOCS          = $Docs
        HOSTCORE_STEALTH_SERVER        = $Server
        HOSTCORE_STEALTH_KEY           = $Key
        HOSTCORE_STEALTH_UPDATE_HOST   = $UpdateHost
        HOSTCORE_STEALTH_VER_TYPE      = $VerType
        HOSTCORE_STEALTH_ICE_SERVERS   = $IceServers
        HOSTCORE_STEALTH_PUNCH_DOMAIN  = $PunchDomain
        HOSTCORE_STEALTH_PUBLIC_DOMAIN = $PublicDomain
    }
    $paramOf = @{
        HOSTCORE_STEALTH_DOCS          = 'Docs'
        HOSTCORE_STEALTH_SERVER        = 'Server'
        HOSTCORE_STEALTH_KEY           = 'Key'
        HOSTCORE_STEALTH_UPDATE_HOST   = 'UpdateHost'
        HOSTCORE_STEALTH_VER_TYPE      = 'VerType'
        HOSTCORE_STEALTH_ICE_SERVERS   = 'IceServers'
        HOSTCORE_STEALTH_PUNCH_DOMAIN  = 'PunchDomain'
        HOSTCORE_STEALTH_PUBLIC_DOMAIN = 'PublicDomain'
    }
    foreach ($name in $nullable.Keys) {
        $value = [string]$nullable[$name]
        if ($value -eq '__unset__') { continue }
        if ($value) {
            Set-Item -Path "Env:$name" -Value $value
        } elseif ($PSBoundParameters.ContainsKey($paramOf[$name])) {
            Set-Item -Path "Env:$name" -Value 'none'
        }
    }

    # A build that renames itself is not the client upstream ships, and it has to be
    # able to say so without spelling upstream's name: `common::is_custom_client()`
    # compares the baked app name against this baked value, so `none` (empty) means
    # "never equal, and no upstream string in the artifact". Set it whenever an app
    # identity was passed, which is exactly the renamed case.
    if ($App) { Set-Item -Path 'Env:HOSTCORE_STEALTH_UPSTREAM_APP_NAME' -Value 'none' }
    if ($Org) { Set-Item -Path 'Env:HOSTCORE_STEALTH_UPSTREAM_ORG' -Value 'none' }

    # What the build is going to look like on the machine, spelled out once so a build
    # log answers "which identity did this artifact carry" without opening the binary.
    $app = if ($App) { $App } else { 'RustDesk (upstream)' }
    $pkg = if ($AppId) { $AppId } elseif ($App -and $Org) { ($Org + '.' + $App).ToLower() } else { 'com.hostapp.core (neutral default)' }
    "identity     : app=$app org=$(if ($Org) { $Org } else { 'com.carriez (upstream)' }) port-base=$(if ($PortBase) { $PortBase } else { '21116 (upstream)' })"
    "identity     : android package=$pkg native=$(if ($NativeLib) { $NativeLib } else { 'hostcore (neutral default)' }) docs=$(if ($Docs -eq '__unset__') { 'upstream' } elseif ($Docs) { $Docs } else { '<none>' })"
}
