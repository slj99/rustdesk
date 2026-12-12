#requires -Version 5
<#
Builds a stealth Android client (apk) on this Windows box -- the same two stages the CI
android job uses, only local:

  1. vcpkg C libraries for the ABI        flutter/build_android_deps.sh <abi>
  2. the rust core as a cdylib .so        flutter/ndk_<abi>.sh  (cargo ndk, release)
     -> staged into flutter/android/app/src/main/jniLibs/<abi>/ together with the NDK's
        libc++_shared.so, which the .so needs at runtime
  3. the Flutter apk                      flutter build apk --release --target-platform ...
                                          --split-per-abi

Everything is aligned with .github/workflows/stealth-build.yml's android job:
NDK r28c, cargo-ndk 3.1.2, rust 1.75, flutter 3.24.5, --platform 21, debug signing.

Prerequisites (see stealth/README.md, "Local Android build"):
  Android SDK (platform-tools, platforms;android-36, build-tools;36.0.0), NDK r28c,
  JDK 17, flutter 3.24.5, cargo-ndk 3.1.2, vcpkg, rust 1.75 + the android targets.
  Paths are read from the environment; the defaults below are what this box uses.

  powershell -ExecutionPolicy Bypass -File stealth\build-android.ps1
  powershell -ExecutionPolicy Bypass -File stealth\build-android.ps1 -Only deps
  powershell -ExecutionPolicy Bypass -File stealth\build-android.ps1 -Abi x86_64
  powershell -ExecutionPolicy Bypass -File stealth\build-android.ps1 -Server rs.example.com -Key "PUBKEY==" -Api https://api.example.com -Relay 1.2.3.4:21117

Output: build\out\stealth-<variant>-android-<abi>.apk  (also left where flutter put it)
#>
param(
    [ValidateSet('arm64-v8a', 'armeabi-v7a', 'x86_64')][string]$Abi = 'arm64-v8a',
    [ValidateSet('all', 'deps', 'lib', 'apk')][string]$Only = 'all',
    [string]$Tree = 'E:\work\rustdesk',
    # extra cargo features; the `stealth` feature itself is always added
    [string]$Features = '',
    [switch]$KeepBranding,
    # drop cached build-script binaries / rlibs of the crates whose build.rs or native-library
    # selection we change locally (see the clean step in stage 2)
    [switch]$Clean,
    [string]$Server = '',
    [string]$Key = '',
    [string]$Api = '',
    [string]$Relay = '',
    # Public endpoints, all off by default (the anti-detection stance): no public STUN,
    # no public IPv6-translation domain, no public api domain. Pass values to opt in
    # ($IceServers is a comma-separated list of stun:host:port).
    [string]$IceServers = '',
    [string]$PunchDomain = '',
    [string]$PublicDomain = '',
    # Build identity: the name this build goes by. Same variables the rust half reads
    # (libs/hostbase/build.rs), and flutter/android/app/build.gradle derives the apk's
    # package name, launcher label and deep-link scheme from them.
    [string]$App = 'DeskRelay',
    [string]$Org = 'com.deskrelay',
    # apk package name; empty = <Org>.<app lower>
    [string]$AppId = '',
    # label shown by the launcher; empty = -App
    [string]$AppLabel = '',
    [string]$PortBase = '22116',
    # Documentation links are identity too. The strict stance is to bake *no* docs host
    # (`none` -> the empty value), so no upstream documentation URL ends up in the apk;
    # pass a url to opt back in, or `-Docs __unset__` to keep upstream's.
    [object]$Docs = 'none',
    # name of the native archive staged into jniLibs (the product name must not be a filename)
    [string]$NativeLib = 'hostcore',
    # signing of the apk. The payload entries are rewritten after packaging (see
    # Scrub-Resign-Apk), so the archive has to be signed again afterwards. Empty keystore
    # = the gradle debug keystore, which is also what the patched gradle build uses.
    [string]$Keystore = '',
    [string]$KsAlias = 'androiddebugkey',
    [string]$KsPass = 'android',
    [switch]$SkipGradlePatch
)
$ErrorActionPreference = 'Stop'

# ---- matrix, identical to the workflow's android job (triplet = build_android_deps.sh) --
$matrix = @{
    'arm64-v8a'   = @{ target = 'aarch64-linux-android';    ndklib = 'aarch64-linux-android';  ctriple = 'aarch64-linux-android21';    lib = 'flutter/ndk_arm64.sh'; platform = 'android-arm64'; triplet = 'arm64-android' }
    'armeabi-v7a' = @{ target = 'armv7-linux-androideabi';  ndklib = 'arm-linux-androideabi';  ctriple = 'armv7a-linux-androideabi21'; lib = 'flutter/ndk_arm.sh';   platform = 'android-arm';   triplet = 'arm-neon-android' }
    'x86_64'      = @{ target = 'x86_64-linux-android';     ndklib = 'x86_64-linux-android';   ctriple = 'x86_64-linux-android21';     lib = 'flutter/ndk_x64.sh';   platform = 'android-x64';   triplet = 'x6-android' }
}
$m = $matrix[$Abi]

# ---- tool locations (environment wins) -------------------------------------------------
function EnvOr([string]$name, [string]$fallback) {
    $v = (Get-Item -Path "Env:$name" -EA SilentlyContinue).Value
    if ($v) { return $v }
    if (Test-Path $fallback) { return $fallback }
    return ''
}
$java    = EnvOr 'JAVA_HOME'       'D:\java\jdk-17.0.13+11'
$sdk     = EnvOr 'ANDROID_HOME'    'D:\Android'
$ndk     = EnvOr 'ANDROID_NDK_HOME' 'D:\Android\ndk\android-ndk-r28c'
$flutter = EnvOr 'FLUTTER_ROOT'    'D:\flutter\flutter'
$vcpkg   = EnvOr 'VCPKG_ROOT'      'D:\vcpkg'
$bash    = 'C:\Program Files\Git\bin\bash.exe'

$missing = @()
foreach ($p in @(@('JAVA_HOME', $java, "$java\bin\javac.exe"),
                 @('ANDROID_HOME', $sdk, "$sdk\platforms\android-36\android.jar"),
                 @('ANDROID_NDK_HOME', $ndk, "$ndk\ndk-build.cmd"),
                 @('FLUTTER_ROOT', $flutter, "$flutter\bin\flutter.bat"),
                 @('VCPKG_ROOT', $vcpkg, "$vcpkg\vcpkg.exe"),
                 @('bash', $bash, $bash))) {
    if (-not (Test-Path $p[2])) { $missing += ($p[0] + ' -> ' + $p[2]) }
}
if ($missing) { throw "missing prerequisite(s):`n  " + ($missing -join "`n  ") }

foreach ($n in 'JAVA_HOME', 'ANDROID_HOME', 'ANDROID_SDK_ROOT', 'ANDROID_NDK_HOME', 'ANDROID_NDK_ROOT', 'FLUTTER_ROOT', 'VCPKG_ROOT') {
    $val = switch ($n) {
        'JAVA_HOME' { $java } 'ANDROID_HOME' { $sdk } 'ANDROID_SDK_ROOT' { $sdk }
        'ANDROID_NDK_HOME' { $ndk } 'ANDROID_NDK_ROOT' { $ndk } 'FLUTTER_ROOT' { $flutter }
        default { $vcpkg }
    }
    Set-Item -Path "Env:$n" -Value $val
}
# Where vcpkg puts this ABI's cross-built C libraries (headers + archives).
$tripletDir = Join-Path $vcpkg "installed\$($m.triplet)"

$env:RUSTUP_TOOLCHAIN = '1.75.0'      # = the workflow's RUST_VERSION for the android leg
$env:CARGO_NET_RETRY = '5'
$env:CARGO_HTTP_MULTIPLEXING = 'false'
$env:PATH = "$java\bin;$sdk\platform-tools;$flutter\bin;$ndk;$env:PATH"

# Windows-host cargo-ndk quirk: on Linux cargo-ndk points CC/CXX at the NDK's per-API wrappers
# (aarch64-linux-android21-clang++), which bake in `--target=<triple><api>`. On Windows it
# generates its own cc.exe/cxx.exe shims and cc-rs only passes a bare `--target=<triple>`, so
# clang defines NO __ANDROID_API__ at all. The bionic headers then hide every API-gated symbol
# while libc++ headers still use them, e.g. compiling oboe fails with
#   .../sysroot/usr/include/c++/v1/__condition_variable/condition_variable.h:226:14: error:
#   use of undeclared identifier 'pthread_cond_clockwait'
# Pin the API level to the same value cargo-ndk is asked for (--platform 21).
$api = '21'
$apiFlag = "-D__ANDROID_API__=$api"
$targUnd = $m.target.Replace('-', '_')
foreach ($n in "CFLAGS_$targUnd", "CXXFLAGS_$targUnd", "CFLAGS_$($targUnd.ToUpper())", "CXXFLAGS_$($targUnd.ToUpper())") {
    Set-Item -Path "Env:$n" -Value $apiFlag
}
"api level    : __ANDROID_API__=$api (cc/cxx flags, matches cargo-ndk --platform $api)"

# bindgen (hwcodec, scrap): NDK r28 ships no libclang.dll any more, so libclang comes from the
# LLVM install on PATH. libclang defaults to the HOST triple, which makes it fail on the very
# first system header (common.h:4: 'stdint.h' file not found). Spell out the android target,
# the NDK sysroot and the API level. Paths must use forward slashes: libclang on Windows does
# not accept backslash-separated paths.
$llvmBin = ''
foreach ($c in 'C:\Program Files\LLVM\bin', 'C:\PROGRA~1\LLVM\bin') {
    if (Test-Path (Join-Path $c 'libclang.dll')) { $llvmBin = $c; break }
}
if (-not $llvmBin) { throw "libclang.dll not found: hwcodec/scrap bindgen needs an LLVM install (NDK r28 has none)" }
Set-Item -Path Env:LIBCLANG_PATH -Value $llvmBin
$sysroot = "$ndk\toolchains\llvm\prebuilt\windows-x86_64\sysroot".Replace('\', '/')
# libclang does not compute the driver's builtin-header (-resource-dir) path reliably, and the
# clang builtin headers (stddef.h, stdbool.h, ...) are what bionic's own headers include. Point
# at them explicitly, in 8.3 form: the value must not contain spaces, because hwcodec's patched
# build.rs feeds this string to bindgen whitespace-split as individual .clang_arg() tokens.
$llvmVer = (Get-ChildItem (Join-Path $llvmBin '..\lib\clang') -Directory -EA SilentlyContinue |
    Sort-Object Name | Select-Object -Last 1).Name
if (-not $llvmVer) { throw "clang builtin headers not found under $llvmBin\..\lib\clang" }
$resRaw = Join-Path (Join-Path $llvmBin '..\lib\clang') $llvmVer
if (-not (Test-Path (Join-Path $resRaw 'include\stddef.h'))) { throw "stddef.h missing under $resRaw\include" }
$resDir = ((& cmd.exe /c "for %A in (`"$resRaw`") do @echo %~sA") -join '').Trim().Replace('\', '/')
$clangargs = "--target=$($m.ctriple) --sysroot=$sysroot -resource-dir $resDir -D__ANDROID_API__=$api"
$vinc = Join-Path $vcpkg "installed\$($m.triplet)\include"
if (Test-Path $vinc) { $clangargs += " -I $($vinc.Replace('\', '/'))" }
foreach ($n in "BINDGEN_EXTRA_CLANG_ARGS", "BINDGEN_EXTRA_CLANG_ARGS_$($m.target)", "BINDGEN_EXTRA_CLANG_ARGS_$($m.target.Replace('-', '_'))") {
    Set-Item -Path "Env:$n" -Value $clangargs
}
# hwcodec's own bindgen call ignores those env vars; its checkout build.rs was patched to read
# RUSTDESK_XCOMPILE_CLANG_ARGS and pass every token as .clang_arg() (copy at D:\xcompile\hwcodec-build.rs)
$env:RUSTDESK_XCOMPILE_CLANG_ARGS = $clangargs
"bindgen      : $llvmBin  [$clangargs]"

# Windows-host build-script trap: the same env vars below are seen by the build scripts that
# cargo compiles *for the host* (rustdesk's own build.rs links libsodiumoxide/openssl-sys).
# For an MSVC host rustc bundles the native static archives a sys crate points at straight into
# the rlib, so pointing OPENSSL_DIR / SODIUM_LIB_DIR at an arm64 ELF archive embeds an ELF
# member into a COFF link ->
#   error: linking with `link.exe` failed: exit code: 1136 (LNK1136: invalid or corrupt file)
#   (the 1107 seen on the darwin leg is the same thing with a Mach-O member)
# Fix: keep the cross archives (lib<name>.a, used by the target link) but also drop the x64
# Windows COFF import/static libraries of the same base names next to them, so the host link
# resolves against those:
#   vcpkg install libsodium:x64-windows-static openssl:x64-windows-static
$hostTriplet = Join-Path $vcpkg 'installed\x64-windows-static\lib'
if ($Only -in @('all', 'lib')) {
    foreach ($lib in 'libssl.lib', 'libcrypto.lib', 'libsodium.lib') {
        $srcLib = Join-Path $hostTriplet $lib
        $dstLib = Join-Path (Join-Path $tripletDir 'lib') $lib
        if ((Test-Path $srcLib) -and -not (Test-Path $dstLib)) { Copy-Item $srcLib $dstLib }
        if (-not (Test-Path $dstLib)) {
            throw "$lib missing in $tripletDir\lib -- the host build-script link needs it (see the comment above): run  vcpkg install $($lib -replace '\.lib$', ':x64-windows-static')"
        }
    }
    "  host libs : $hostTriplet (COFF copies staged into the cross triplet lib dir)"
}

# Second Windows-host build-script trap, this one about the *linker program*: rustc links every
# host artifact (the proc-macro2 / serde / winapi / typenum build scripts and procs) with a bare
# `link.exe` looked up on PATH, and the lib step below runs through Git bash, whose /usr/bin holds
# the coreutils hardlink(1) under the same name. That shadow turns into
#   error: linking with `link.exe` failed: exit code: 1
#   note: `link.exe` returned an unexpected error      (/usr/bin/link: extra operand '...rcgu.o')
# on every host build script at once. Fix: name the real MSVC linker for the host triple. cargo
# honours CARGO_TARGET_<HOST_TRIPLE>_LINKER for host artifacts even while cross-compiling, and an
# absolute path cannot be shadowed by PATH. CI does not need this (its host is Linux).
if ($Only -in @('all', 'lib')) {
    if (-not (Get-Item -Path 'Env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER' -EA SilentlyContinue)) {
        $msvcLink = ''
        $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
        if (Test-Path $vswhere) {
            $ip = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath |
                Select-Object -First 1
            if ($ip) {
                $msvcLink = (Get-ChildItem (Join-Path $ip 'VC\Tools\MSVC\*\bin\Hostx64\x64\link.exe') -EA SilentlyContinue |
                    Sort-Object FullName -Descending | Select-Object -First 1).FullName
            }
        }
        if (-not $msvcLink) {
            $msvcLink = (Get-Command link.exe -EA SilentlyContinue |
                Where-Object { $_.Source -notmatch '\\Git\\' } | Select-Object -First 1).Source
        }
        if (-not $msvcLink) {
            throw "no MSVC link.exe for the host triple -- install the VC++ build tools, or set CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER yourself"
        }
        $env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER = $msvcLink
    }
    "host linker  : $env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER"
}

# OpenSSL + libsodium: the CI android legs compile them from source (openssl-sys `vendored`
# / openssl-src, libsodium-sys' own build), which on a Windows host wants perl, a Unix
# `make` AND a `<target>-cc` program prefix -- none of which the NDK/this box provide on
# PATH (measured: openssl-src dies in `./Configure` with `Can't locate
# Locale/Maketext/Simple.pm`). So point both crates at the vcpkg builds instead:
#   vcpkg install openssl:arm64-android libsodium:arm64-android --overlay-triplets=...
# (run from the vcpkg root, so the repo's vcpkg.json manifest is not involved and the CI
# dependency set stays untouched).
function Set-NativeLibraryEnv {
    $ok = $true
    if (Test-Path (Join-Path $tripletDir 'lib\libssl.a')) {
        $env:OPENSSL_DIR = $tripletDir
        $env:OPENSSL_STATIC = '1'
        $env:OPENSSL_NO_VENDOR = '1'
        $env:OPENSSL_NO_PKG_CONFIG = '1'
        $env:OPENSSL_NO_VCPKG = '1'
        [void](Write-Host "  openssl    : $tripletDir (vcpkg, static)")
    }
    else {
        $ok = $false
        [void](Write-Host "  openssl    : vendored build (needs perl + make + a compiler prefix; CI's route)")
    }
    # libsodium: same story, libsodium-sys' fallback compiles it from source (a Unix configure).
    # Note the doubled file name: libsodium-sys chooses the library *name* with a HOST cfg
    # (cfg!(target_env = "msvc") -> "libsodium"), so from a Windows host rustc asks the target
    # linker for `liblibsodium.a` while the archive vcpkg builds is `libsodium.a`.
    if (Test-Path (Join-Path $tripletDir 'lib\libsodium.a')) {
        if (-not (Test-Path (Join-Path $tripletDir 'lib\liblibsodium.a'))) {
            Copy-Item (Join-Path $tripletDir 'lib\libsodium.a') (Join-Path $tripletDir 'lib\liblibsodium.a')
        }
        $env:SODIUM_LIB_DIR = Join-Path $tripletDir 'lib'
        "  libsodium  : $env:SODIUM_LIB_DIR (vcpkg, static)"
    }
    else {
        $ok = $false
    }
    return $ok
}
[void](Set-NativeLibraryEnv)

# ---- variant (soft / hard) and the stealth feature set ---------------------------------
Push-Location $Tree
$branch = (& git rev-parse --abbrev-ref HEAD 2>$null) -join ''
$variant = if ($branch -eq 'stealth-hard') { 'hard' } else { 'soft' }
if (-not $KeepBranding) {
    & (Join-Path $Tree 'stealth\strip-assets.ps1') | Out-Null
}
$env:HOSTCORE_CARGO_EXTRA_FEATURES = 'stealth'
# Identity + baked server, through the one helper every stealth build uses: the rust
# crates read these in their build.rs, and gradle reads the same names
# (flutter/android/app/build.gradle), so the apk package, the launcher label, the
# deep-link scheme and the .so file name all come from the same values.
. (Join-Path $PSScriptRoot 'identity-env.ps1')
Set-StealthIdentity -App $App -Org $Org -PortBase $PortBase -Docs $Docs `
    -Server $Server -Key $Key -Api $Api -Relay $Relay `
    -IceServers $IceServers -PunchDomain $PunchDomain -PublicDomain $PublicDomain `
    -AppId $AppId -AppLabel $AppLabel -NativeLib $NativeLib

# Path hygiene (anti-detection layer 4): the .so keeps the source path of every
# panic site and `file!()` call site, NDK and cargo-registry roots included -
# `strip` does not touch them, they are plain rodata the log macros print. The
# cargo ndk runs happen in bash scripts under flutter/, and they inherit this.
. (Join-Path $PSScriptRoot 'build-flags.ps1')
Set-StealthRustFlags -Tree $Tree -Triple $m.target | Out-Null

$logdir = Join-Path $Tree 'build\logs'
New-Item -ItemType Directory -Force -Path $logdir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
function Step([string]$name, [string]$cmd) {
    $log = Join-Path $logdir "android-$name-$Abi-$stamp.log"
    "  -> $name"
    & cmd.exe /c "$cmd > `"$log`" 2>&1" | Out-Null
    $code = $LASTEXITCODE
    "     exit=$code  log=$log"
    if ($code -ne 0) {
        Get-Content $log | Select-String -Pattern '^error|error\[|error:|fatal|FAILED|failed with' |
            Select-Object -First 20 | ForEach-Object { "     | " + $_.Line }
        throw "$name failed (exit $code)"
    }
    return $log
}

"variant      : $variant  (branch $branch)"
"abi          : $Abi  target=$($m.target)  platform=$($m.platform)"
"toolchain    : rust " + ((& "$env:USERPROFILE\.cargo\bin\rustc.exe" --version) -join ' ') +
              "  flutter " + ((& "$flutter\bin\flutter.bat" --version 2>&1 | Select-Object -First 1))
"sdk/ndk      : $sdk / $ndk"
"vcpkg        : $vcpkg"

# ---- 1. vcpkg C libraries (aom, libvpx, opus, libyuv, ffmpeg, ...) for this ABI ---------
if ($Only -in @('all', 'deps')) {
    $triplet = $m.triplet
    # On a Windows host the assembler problem below needs the local triplet copy; when it is
    # not present (e.g. a Linux host) use upstream's script unchanged.
    $overlayDir = 'D:\xcompile\triplets'
    if (Test-Path (Join-Path $overlayDir "$triplet.cmake")) {
        # Same command build_android_deps.sh runs, plus --overlay-triplets: aom's
        # enable_language(ASM) makes CMake look for a bare `as` on PATH, and the NDK ships
        # clang/llvm-as only. The local triplet pins CMAKE_ASM_COMPILER to the NDK clang.
        #
        # VCPKG_MANIFEST_PRUNE=0 is not cosmetic: from the repo root this is *manifest mode*
        # (rustdesk ships a vcpkg.json), and manifest mode removes everything installed that is
        # not in the manifest plan for the active triplet -- including the `x64-windows-static`
        # copies the Windows desktop leg links against (opus/libvpx/aom/libyuv/libjpeg-turbo).
        # Seen on 2026-12-12: the android leg ran first, the next Windows build then died in
        # magnum-opus' build.rs with `fatal error: 'opus/opus_multistream.h' file not found`,
        # after the very same tree built hostcore.exe fine two hours earlier. (`--no-prune` is
        # not a switch of `vcpkg install`; only this environment variable turns pruning off.)
        $env:VCPKG_MANIFEST_PRUNE = '0'
        [void](Step 'deps' "$vcpkg\vcpkg.exe install --triplet $triplet --x-install-root=$vcpkg\installed --overlay-triplets=$overlayDir")
        Remove-Item Env:VCPKG_MANIFEST_PRUNE -ErrorAction SilentlyContinue
        # Local-only extras, run from the vcpkg root (classic mode, so the repo manifest is not
        # consulted and the CI dependency set stays as it is): the ports the rust build would
        # otherwise compile from source itself (openssl, libsodium), plus the x64-windows-static
        # COFF copies the host build-script link needs.
        Push-Location $vcpkg
        [void](Step 'deps-extra' "vcpkg.exe install openssl:$triplet libsodium:$triplet openssl:x64-windows-static libsodium:x64-windows-static --overlay-triplets=$overlayDir")
        Pop-Location
    }
    else {
        [void](Step 'deps' "call `"$bash`" -c ""cd '$($Tree.Replace('\','/'))' && ./flutter/build_android_deps.sh $Abi""")
    }
    $inc = Join-Path $tripletDir 'include'
    "  vcpkg stage: $inc  files=$((Get-ChildItem $inc -Recurse -File -EA SilentlyContinue | Measure-Object).Count)"
    # The deps step installs in manifest mode, and that prunes other triplets' packages: the
    # next Windows leg would then die minutes later in scrap's bindgen ('vpx/vp8.h' file not
    # found). Say it here, where the damage happens, and name the tool that undoes it.
    if ($vcpkg) {
        # `&`, not dot-source: that script's param() defaults would land in this scope
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = 0
        & (Join-Path $PSScriptRoot 'vcpkg-repair.ps1') -Check -VcpkgRoot $vcpkg `
            -Triplet 'x64-windows-static' 2>&1 | Out-Null
        $hostCheck = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($hostCheck -ne 0) {
            Write-Host '  vcpkg      : note, x64-windows-static now misses its headers'
            Write-Host '               (manifest mode pruned them) -- before the next windows leg run:'
            Write-Host '                 powershell -NoProfile -ExecutionPolicy Bypass -File stealth\vcpkg-repair.ps1'
        }
    }
    # Decide the openssl/libsodium environment *again*: the block above ran before these
    # installs, and a previous leg (a Windows build in manifest mode) can have pruned this
    # triplet's packages, which would otherwise send openssl-sys down the vendored path and
    # die in perl. Re-running it here means a cold vcpkg triplet still builds.
    if (-not (Set-NativeLibraryEnv)) {
        throw "openssl/libsodium archives are still missing under $tripletDir\lib after the deps step"
    }
}

# The C libraries this build links were compiled by vcpkg on this machine, and
# `--remap-path-prefix` cannot reach a path that is already inside their object files:
# measured in the apk of 2026-12-12, 117 distinct `D:/vcpkg/buildtrees/...` runs inside
# libhostcore.so came from these archives, not from our own compile. Patch them in place
# before linking -- the replacement is length preserving, so the archives and their index
# stay valid, and a second run reports nothing to do.
if ($Only -in @('all', 'lib', 'apk')) {
    # python writes its report to stderr; under $ErrorActionPreference=Stop the first
    # stderr line from a native command is a terminating error, so relax it for this call
    # and judge the helper by its exit code.
    $py = Resolve-Python
    $arch = Join-Path $PSScriptRoot 'av-archive.py'
    "  archive path patch: $tripletDir"
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & $py $arch --apply --dir $tripletDir --tree $Tree 2>&1 |
        ForEach-Object { "     | $_" }
    $archCode = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    if ($archCode -ne 0) { throw "av-archive failed (exit $archCode)" }
}

# Rewrites the staged native libraries in place (stealth/av-scrub.py, same tool and the
# same reason as on the desktop legs): the rust side is already path-remapped by
# build-flags.py, but crates that compile C with the `cc` crate bake their own compile
# lines into DWARF -- measured in the 2026-12-12 21:02 apk, `libhostcore.so` carried
# `C:\Users\<user>\.cargo\git\checkouts\kcp-sys-.../kcp/ikcp.c`. It has to happen here, on
# the loose files, because an apk entry has a CRC and the archive is covered by the
# signature, so nothing can be rewritten after gradle packed it.
#
# The function is called from both stage 2 and stage 3: the scrub rules themselves change
# between runs (the `.cargo` form was added on 2026-12-13), and `-Only apk` re-runs the
# gradle step over libraries that were staged by an earlier run of this script. The
# rewrite is idempotent -- a rule that no longer matches is simply a no-op.
function Scrub-JniLibs([string]$jni) {
    if (-not (Test-Path "$PSScriptRoot\av-scrub.py")) {
        "  ::note no stealth/av-scrub.py next to this script, the staged .so files keep their baked-in build paths"
        return
    }
    $py = Resolve-Python
    if (-not $py) {
        "  ::note no working python, the staged .so files keep their baked-in build paths"
        return
    }
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & $py "$PSScriptRoot\av-scrub.py" --apply --check --tree $Tree --dir $jni 2>&1 |
        ForEach-Object { "  scrub   | $_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    if ($code -ne 0) { throw "av-scrub failed (exit $code)" }
}

# ---- 2. the rust core, then stage the .so where the android build picks it up ----------
if ($Only -in @('all', 'lib')) {
    if ($Clean) {
        # cargo caches build-script binaries and the rlibs they produce; the crates whose build.rs
        # we patch inside ~/.cargo/git/checkouts, and whose native-archive selection changes with
        # the env above, can otherwise keep a stale (or ELF-contaminated) artifact.
        foreach ($p in 'keepawake', 'hwcodec', 'machine-uid', 'scrap', 'clipboard', 'libsodium-sys', 'openssl-sys', 'magnum-opus', 'kcp-sys', 'rustdesk') {
            # NOTE the --release: `cargo clean -p x` only touches the debug profile unless told
            # otherwise, and the android leg builds with --release (cargo ndk ... release).
            & cmd.exe /c "cargo clean -p $p --release >nul 2>&1" | Out-Null
            "  cleaned -p $p --release (exit=$LASTEXITCODE)"
        }
    }
    [void](Step 'lib' "call `"$bash`" -c ""cd '$($Tree.Replace('\','/'))' && ./$($m.lib)""")
    $so = Join-Path $Tree "target\$($m.target)\release\libhostcore.so"
    if (-not (Test-Path $so)) { throw "cargo ndk finished but $so is missing" }
    $jni = Join-Path $Tree "flutter\android\app\src\main\jniLibs\$Abi"
    New-Item -ItemType Directory -Force -Path $jni | Out-Null
    # The cargo library keeps its own name (the desktop builds link against it), but the
    # archive inside the apk must not be called after the product: `ffi.kt` loads whatever
    # `BuildConfig.NATIVE_LIB` says, which gradle takes from HOSTCORE_STEALTH_NATIVE_LIB.
    # Any earlier name is dropped, or it gets packaged next to the new one.
    Get-ChildItem $jni -Filter '*.so' -EA SilentlyContinue |
        Where-Object { $_.Name -ne "libc++_shared.so" -and $_.Name -ne "lib$NativeLib.so" } |
        Remove-Item -Force
    Copy-Item -Force $so (Join-Path $jni "lib$NativeLib.so")
    $cxx = Join-Path $ndk "toolchains\llvm\prebuilt\windows-x86_64\sysroot\usr\lib\$($m.ndklib)\libc++_shared.so"
    if (-not (Test-Path $cxx)) { throw "NDK libc++_shared.so not found: $cxx" }
    Copy-Item -Force $cxx $jni
    Scrub-JniLibs $jni
    Get-ChildItem $jni | ForEach-Object { "  jniLibs: " + $_.Name + "  " + $_.Length + " B" }
}

# Rewrites the payload entries *inside* the apk and re-signs it.
#
# Two shipped blobs are produced by flutter, not by our cargo step, and are not in
# jniLibs, so stage 2's scrub never sees them: `lib/arm64-v8a/libapp.so` (the dart AOT
# snapshot) carries strings the dart compiler bakes by itself. Measured on the apk built
# 2026-12-13 01:19, three gate hits were left, all in that one entry:
#   build-path-ws + brand-rustdesk  file:///E:/work/rustdesk/flutter/.dart_tool/...
#                                   (a source URI the registrant keeps)
#   upstream-ports                  the `21118` hintText of the server-setting field
# An apk entry has a CRC and the archive is covered by the signature, so the only way to
# change it is: rewrite the entry (same length, so no offset moves), re-align, re-sign.
# The signing certificate is the debug key, which is what the patched gradle step already
# used (`signingConfigs.debug`), so this does not change which certificate the apk carries.
function Scrub-Resign-Apk([string]$apk) {
    $py = Resolve-Python
    if (-not $py) { throw "no working python, cannot rewrite the apk payload entries of $apk" }
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & $py "$PSScriptRoot\av-scrub.py" --apply --check --tree $Tree --zip $apk 2>&1 |
        ForEach-Object { "  scrub   | $_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    if ($code -ne 0) { throw "av-scrub --zip failed (exit $code)" }

    $bt = Get-ChildItem (Join-Path $sdk 'build-tools') -Directory -EA SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1
    if (-not $bt) { throw "no build-tools under $sdk\build-tools, cannot re-sign $apk" }
    $align = Join-Path $bt.FullName 'zipalign.exe'
    $signer = Join-Path $bt.FullName 'apksigner.bat'
    if (-not (Test-Path $signer)) { throw "missing $signer" }

    $tmp = "$apk.aligned"
    Remove-Item $tmp -Force -EA SilentlyContinue
    & cmd.exe /c "`"$align`" -p -f 4 `"$apk`" `"$tmp`"" 2>&1 | ForEach-Object { "  align   | $_" }
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $tmp)) { throw "zipalign failed on $apk" }
    Move-Item -Force $tmp $apk

    $ks = $Keystore
    if (-not $ks) { $ks = Join-Path $env:USERPROFILE '.android\debug.keystore' }
    if (-not (Test-Path $ks)) {
        throw "no keystore ($ks). Either let gradle create the debug keystore by building once, or pass -Keystore <path> -KsAlias <alias> -KsPass <pass>"
    }
    & cmd.exe /c "`"$signer`" sign --ks `"$ks`" --ks-key-alias $KsAlias --ks-pass pass:$KsPass --key-pass pass:$KsPass `"$apk`"" 2>&1 |
        ForEach-Object { "  sign    | $_" }
    if ($LASTEXITCODE -ne 0) { throw "apksigner sign failed (exit $LASTEXITCODE)" }
    & cmd.exe /c "`"$signer`" verify `"$apk`"" 2>&1 | ForEach-Object { "  verify  | $_" }
    if ($LASTEXITCODE -ne 0) { throw "apksigner verify failed after re-signing $apk" }
    "  resign  : entries rewritten, aligned, signed with $ks (alias $KsAlias)"
}

# ---- 3. gradle settings + apk ----------------------------------------------------------
if ($Only -in @('all', 'apk')) {
    if ($Only -eq 'apk') {
        # `-Only apk` re-packs libraries staged by an earlier run. Scrub them again: the
        # rule table changes between runs (the `\.cargo` form was added on 2026-12-13),
        # and this is the last point where a rewrite is still possible.
        $jni = Join-Path $Tree "flutter\android\app\src\main\jniLibs\$Abi"
        if (Test-Path $jni) { Scrub-JniLibs $jni }
    }
    if (-not $SkipGradlePatch) {
        # same three edits as the workflow's android leg: bigger gradle heap, debug signing
        # (sideload without a keystore) and repository download retries.
        #
        # Careful: `$t -notmatch 'x'` on an ARRAY returns the non-matching elements, and a
        # non-empty array is truthy -- so a multi-line file re-appended the block on every
        # run (three copies piled up locally). Test the file as one string.
        $p = Join-Path $Tree 'flutter\android\gradle.properties'
        $t = Get-Content $p
        $t = $t -replace 'org\.gradle\.jvmargs=-Xmx1024M', 'org.gradle.jvmargs=-Xmx3g'
        if ((Get-Content $p -Raw) -notmatch 'systemProp\.org\.gradle\.internal\.repository\.max\.retries') {
            $t += @(
                'systemProp.org.gradle.internal.http.connectionTimeout=120000',
                'systemProp.org.gradle.internal.http.readTimeout=120000',
                'systemProp.org.gradle.internal.repository.max.tentatives=5',
                'systemProp.org.gradle.internal.repository.max.retries=5',
                'systemProp.org.gradle.internal.repository.initial.backoff=1000'
            )
        }
        Set-Content -Path $p -Value $t -Encoding ASCII
        $g = Join-Path $Tree 'flutter\android\app\build.gradle'
        Set-Content -Path $g -Value ((Get-Content $g) -replace 'signingConfigs\.release', 'signingConfigs.debug') -Encoding ASCII
        "  gradle: heap + debug signing + download retries patched"
    }
    # gitignored generated dart API: on a fresh tree it comes from CI's generate_bridge
    # job, on a local tree it can be a leftover from before the rename. See
    # stealth/bridge-hygiene.ps1.
    . (Join-Path $PSScriptRoot 'bridge-hygiene.ps1')
    [void](Test-StealthBridge -Root $Tree)
    Push-Location (Join-Path $Tree 'flutter')
    [void](Step 'pubget' "call `"$flutter\bin\flutter.bat`" pub get --enforce-lockfile")
    [void](Step 'apk' "call `"$flutter\bin\flutter.bat`" build apk --release --target-platform $($m.platform) --split-per-abi")
    Pop-Location

    $apk = Join-Path $Tree "flutter\build\app\outputs\flutter-apk\app-$Abi-release.apk"
    if (-not (Test-Path $apk)) { throw "flutter build apk finished but $apk is missing" }
    if (-not $SkipGradlePatch) {
        # put the two gradle files back (the CI checkout is throwaway, this tree is not: the
        # patch pack is generated from it, and drift here looks like a product change)
        & git -C $Tree checkout -- flutter/android/gradle.properties flutter/android/app/build.gradle
        "  gradle: gradle.properties + app/build.gradle restored"
    }
    $outDir = Join-Path $Tree 'build\out'
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    $dst = Join-Path $outDir "stealth-$variant-android-$Abi.apk"
    Copy-Item -Force $apk $dst
    Scrub-Resign-Apk $dst
    $sha = (Get-FileHash $dst -Algorithm SHA256).Hash
    Get-Item $dst | ForEach-Object {
        "  artifact: " + $_.FullName
        "            " + $_.Length + " B  sha256=$sha"
    }
}
Pop-Location
