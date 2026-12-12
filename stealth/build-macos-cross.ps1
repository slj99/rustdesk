#requires -Version 5
<#
  Cross-compile check/build of the rustdesk rust core for macOS on this Windows box.
  Nothing here produces a .app (that needs Xcode); this is the "does our code compile
  for darwin, and does it link into a Mach-O dylib" half of the macOS leg.

  Toolchain (no zig on this box, ziglang.org is ~16 KB/s and its mirrors 404):
    C:\Program Files\LLVM\bin        clang/clang++ 15.0.6 + ld64.lld + llvm-ar/llvm-ranlib
    D:\xcompile\sdk\MacOSX13.3.sdk   darwin libc + framework headers/tdbs (joseluisq/macosx-sdks)
    D:\xcompile\{cc,cxx,ld}-arm64-apple.cmd   wrappers baking in --target/-isysroot/-fuse-ld=lld
    rustup 1.81.0 + aarch64/x86_64-apple-darwin  (the workflow's MAC_RUST_VERSION; the
      windows/android legs use 1.75, but rdev's macos path needs >= 1.76)

  Cross-compile fixes this route needs (host os != target os, so build scripts that gate
  on #[cfg(target_os=...)] pick the WRONG platform's C sources):
    build.rs                    windows/mac C glue now dispatches on CARGO_CFG_TARGET_OS
    libs/clipboard/build.rs     same, was compiling src/windows/wf_cliprdr.c for darwin
    libs/scrap/build.rs         cfg=dxgi/quartz/x11 now follow the target, not the host
    machine-uid (git dep)       patched in ~/.cargo/git/checkouts, see D:\xcompile\machine-uid-build.rs

  C libraries: libs/scrap/build.rs::link_vcpkg only prints include/ + lib/ search paths (it
  never checks they exist), so headers are staged into D:\vcpkg\installed\arm64-osx from the
  x64-windows-static copy. A link step needs real arm64 archives there, or the dynamic_lookup
  stub trick that the linker wrapper already enables.

  powershell -NoProfile -ExecutionPolicy Bypass -File build\local-macos-cross.ps1
         [-Arch arm64|x64] [-Profile debug|release] [-Only check|build] [-Features ...]
  First run compiles ~700 crates: expect 15-40 min.
#>
param(
    [ValidateSet('arm64', 'x64')][string]$Arch = 'arm64',
    [ValidateSet('debug', 'release')][string]$Profile = 'debug',
    [ValidateSet('check', 'build')][string]$Only = 'check',
    # drop the cached build-script binaries of the crates whose build.rs we patch by hand
    # (git checkouts under ~/.cargo/git are not mtime-tracked the way path deps are, so an
    # edited build.rs can otherwise stay invisible to cargo)
    [switch]$Clean,
    [string]$Tree = 'E:\work\rustdesk',
    [string]$Features = 'flutter,stealth',
    [string]$Toolchain = '1.81.0',
    # build identity, the same values the windows/android legs use (`''` = upstream's names
    # and ports). Changing them changes the config dir, port block and doc links of the
    # cross-built library, and cargo notices: the identity goes through build.rs, so the
    # whole tree rebuilds after a rename.
    [string]$App = 'DeskRelay',
    [string]$Org = 'com.deskrelay',
    [string]$PortBase = '22116',
    [object]$Docs = '',
    [string]$Server = '',
    [string]$Key = '',
    [string]$UpdateHost = '',
    [string]$VerType = ''
)
$ErrorActionPreference = 'Continue'
$env:RUSTUP_TOOLCHAIN = $Toolchain

. (Join-Path $PSScriptRoot 'identity-env.ps1')
Set-StealthIdentity -App $App -Org $Org -PortBase $PortBase -Docs $Docs `
    -Server $Server -Key $Key -UpdateHost $UpdateHost -VerType $VerType

$target = if ($Arch -eq 'arm64') { 'aarch64-apple-darwin' } else { 'x86_64-apple-darwin' }
$utarget = $target.Replace('-', '_')
$triple = if ($Arch -eq 'arm64') { 'arm64-apple-macos11.0' } else { 'x86_64-apple-macos10.12' }
$triplet = if ($Arch -eq 'arm64') { 'arm64-osx' } else { 'x64-osx' }
$sdk = 'D:\xcompile\sdk\MacOSX13.3.sdk'
$llvm = 'C:\Program Files\LLVM\bin'
$env:VCPKG_ROOT = 'D:\vcpkg'
$env:VCPKG_INSTALLED_ROOT = 'D:\vcpkg\installed'
$env:VCPKG_TARGET_TRIPLET = $triplet
# Path hygiene (anti-detection layer 4), same helper as the other legs. Called
# after the tool roots are in the environment, because those roots are exactly
# what gets remapped away from the artifact.
. (Join-Path $PSScriptRoot 'build-flags.ps1')
Set-StealthRustFlags -Tree (Split-Path -Parent $PSScriptRoot) -Triple $target | Out-Null
# libsodium-sys 0.2.7 picks its prebuilt by the HOST os, so a darwin cross-build gets
# cargo:rustc-link-search=...\msvc\x64\Debug\v142 and "could not find native static library
# sodium" at link time. SODIUM_LIB_DIR overrides that branch; the archive there is a stub
# (make-stub-libs.ps1), so sodium symbols stay undefined in the dylib via dynamic_lookup.
$env:SODIUM_LIB_DIR = "$env:VCPKG_INSTALLED_ROOT\$triplet\lib"
# OpenSSL: the vendored openssl-src build (CI's route on macOS) needs perl + a Unix make +
# cross-prefix compilers, none of which exist for a darwin target on this Windows host, so
# openssl-sys is pointed at the staged triplet dir instead (real arch-neutral headers, and for
# the archives see D:\xcompile\mac-stage-libs.cmd).
$env:OPENSSL_DIR = "$env:VCPKG_INSTALLED_ROOT\$triplet"
$env:OPENSSL_STATIC = '1'
$env:OPENSSL_NO_VENDOR = '1'
$env:OPENSSL_NO_PKG_CONFIG = '1'
$env:OPENSSL_NO_VCPKG = '1'
# Same trap as the android script documents: the host build scripts rustdesk links against also
# see these variables, and rustc bundles the native archives it finds into the rlib. If only
# Mach-O/ELF .a files are in there, the MSVC link of the build script dies with
#   error: linking with `link.exe` failed: exit code: 1107 (LNK1107/LNK1136: invalid or corrupt file)
# The x64-windows-static COFF libraries with the same base names are staged next to them for that.
$hostTriplet = "$env:VCPKG_INSTALLED_ROOT\x64-windows-static\lib"
foreach ($lib in 'libssl.lib', 'libcrypto.lib', 'libsodium.lib') {
    if (-not (Test-Path "$env:VCPKG_INSTALLED_ROOT\$triplet\lib\$lib")) {
        if (Test-Path "$hostTriplet\$lib") { Copy-Item "$hostTriplet\$lib" "$env:VCPKG_INSTALLED_ROOT\$triplet\lib\" }
        else { throw "$lib missing: the host build-script link needs it, run  vcpkg install $($lib -replace '\.lib$','')`:x64-windows-static" }
    }
}

# cc-rs / cmake pick these up per target; both the dashed and underscore spelling are set
# because the cc crate prefers target-dashed names while older versions read underscores.
$ccW = 'D:\xcompile\cc-arm64-apple.cmd'
$cxxW = 'D:\xcompile\cxx-arm64-apple.cmd'
if ($Arch -ne 'arm64') { "  note: only arm64 wrappers exist, $Arch falls back to them" }
foreach ($n in "CC_$target", "CC_$utarget", "CXX_$target", "CXX_$utarget") {
    Set-Item -Path "Env:$n" -Value $(if ($n.StartsWith('CC')) { $ccW } else { $cxxW })
}
foreach ($base in 'AR', 'RANLIB', 'NM', 'STRIP', 'OBJCOPY') {
    $exe = Join-Path $llvm "llvm-$($base.ToLower()).exe"
    if (-not (Test-Path $exe)) { $exe = Join-Path $llvm "$($base.ToLower()).exe" }
    if (Test-Path $exe) {
        foreach ($n in "$base`_$target", "$base`_$utarget") { Set-Item -Path "Env:$n" -Value $exe }
    }
}
# bindgen in scrap / hwcodec / coreaudio-sys / magnum-opus parses C headers through libclang.
# Two non-obvious requirements, both learned from clang's own "-v" include dump:
#  * the sysroot path MUST use forward slashes: libclang eats the backslashes of a Windows
#    path ("-isysroot D:\xcompile\..." became "D:xcompilesdkMacOSX13.3.sdk", so headers from
#    the SDK and its .framework dirs silently vanished),
#  * the clang builtin include dir must be given explicitly: libclang loaded from
#    "C:\Program Files\LLVM\bin" resolves it as the RELATIVE "lib\clang\15.0.6\include",
#    which does not exist -> <stdint.h>/<stdbool.h> not found. The 8.3 short path is used so
#    bindgen's whitespace splitting still works.
$env:LIBCLANG_PATH = $llvm
$sdkFwd = $sdk.Replace('\', '/')
$llvmRoot = Split-Path -Parent $llvm
$llvmVer = (Get-ChildItem "$llvmRoot\lib\clang" -Directory -EA SilentlyContinue | Sort-Object Name | Select-Object -Last 1).Name
$resDir = "C:/PROGRA~1/LLVM/lib/clang/$llvmVer"
if (-not $llvmVer -or -not (Test-Path "$resDir/include/stdbool.h")) { "  WARNING: clang builtin headers not found under $llvmRoot\lib\clang" }
$clangargs = "--target=$triple -isysroot $sdkFwd -resource-dir $resDir"
foreach ($n in "BINDGEN_EXTRA_CLANG_ARGS", "BINDGEN_EXTRA_CLANG_ARGS_$utarget", "BINDGEN_EXTRA_CLANG_ARGS_$target") {
    Set-Item -Path "Env:$n" -Value $clangargs
}
# hwcodec's checkout build.rs was patched to read RUSTDESK_XCOMPILE_CLANG_ARGS and feed it to
# bindgen as .clang_arg() (see D:\xcompile\hwcodec-build.rs) instead of relying on the env var.
$env:RUSTDESK_XCOMPILE_CLANG_ARGS = $clangargs
# some cc-rs versions only look up bare `ar`/`ranlib` on PATH -> llvm-ar/llvm-ranlib copies
$env:PATH = "D:\xcompile\bin;$env:PATH"
$env:MACOSX_DEPLOYMENT_TARGET = if ($Arch -eq 'arm64') { '11.0' } else { '10.12' }
$archUp = if ($Arch -eq 'arm64') { 'AARCH64' } else { 'X86_64' }
# The darwin linker is the clang driver, given to rustc as a plain .exe: a .cmd wrapper breaks
# on big link invocations (cargo passes one argument per rlib -> cmd.exe truncates at 8191
# characters and the link fails with a bare "exit code: 1" and no message). The --target /
# -isysroot / -fuse-ld flags therefore come in as -C link-arg below, not baked into a wrapper.
Set-Item -Path "Env:CARGO_TARGET_${archUp}_APPLE_DARWIN_LINKER" -Value 'C:\Program Files\LLVM\bin\clang.exe'
# .cargo/config.toml adds, for cfg(target_os="macos"):
#   -C link-args=-sectcreate __CGPreLoginApp __cgpreloginapp /dev/null
# (rustc DOES whitespace-split the plural `link-args`, so this becomes four real linker args.)
# CARGO_TARGET_<TRIPLE>_RUSTFLAGS does not replace that table -- cargo joins the cfg-table
# rustflags with the target ones -- so the literal `/dev/null` always reaches ld64.lld, which on
# Windows fails with   error: cannot open /dev/null: no such file or directory
# `/dev/null` is a drive-relative Win32 path: it resolves to <cwd drive>:\dev\null. Cargo runs
# rustc with the crate's own directory as cwd, so the drives that need it are the one the
# workspace lives on and the one the cargo registry/git checkouts live on. Creating an empty
# <drive>:\dev\null satisfies it without touching a tracked file (verified against ld64.lld).
$drives = @(([IO.Path]::GetPathRoot($Tree)), 'C:\') | Select-Object -Unique
foreach ($root in $drives) {
    $dn = Join-Path (Join-Path $root 'dev') 'null'
    if (-not (Test-Path $dn)) {
        New-Item -ItemType Directory -Force -Path (Split-Path $dn) | Out-Null
        [IO.File]::WriteAllText($dn, '')
        "  /dev/null  : created $dn"
    }
}
# NOTE: cargo whitespace-splits env rustflags, so the array form's single element
# "link-args=-sectcreate a b c" would leak "a", "b" and "c" to rustc as *input files*
# ("multiple input filenames provided (first two filenames are '-' and __CGPreLoginApp)").
# Repeat `-C link-arg=<one token>` instead; rustc accumulates them. The -sectcreate section
# itself comes from the config table above, so it is not repeated here.
Set-Item -Path "Env:CARGO_TARGET_${archUp}_APPLE_DARWIN_RUSTFLAGS" `
    -Value ("-C link-arg=--target=$triple -C link-arg=-isysroot -C link-arg=$($sdk.Replace('\','/')) " +
           "-C link-arg=-fuse-ld=lld -C link-arg=-Wl,-undefined,dynamic_lookup")
$env:CARGO_NET_RETRY = '5'

$log = Join-Path $Tree 'build\logs'
New-Item -ItemType Directory -Path $log -Force | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$flag = if ($Profile -eq 'release') { '--release' } else { '' }

"toolchain   : " + ((& "C:\Users\hiim\.cargo\bin\rustc.exe" --version) -join ' ')
"target      : $target   profile: $Profile   only: $Only   features: $Features"
"clang       : " + ((& "$llvm\clang.exe" --version 2>&1 | Select-Object -First 1))
"wrapper cc  : " + (Get-Content 'D:\xcompile\cc-arm64-apple.cmd' | Select-Object -Last 1)
"sdk         : $sdk  include=$(Test-Path "$sdk\usr\include")  frameworks=$(Test-Path "$sdk\System\Library\Frameworks")"
"vcpkg stage : $env:VCPKG_INSTALLED_ROOT\$triplet\include  headers=$((Get-ChildItem "$env:VCPKG_INSTALLED_ROOT\$triplet\include" -Recurse -File -EA SilentlyContinue | Measure-Object).Count)"
"linker env  : CARGO_TARGET_${archUp}_APPLE_DARWIN_LINKER=C:\Program Files\LLVM\bin\clang.exe  rustflags=$(Get-Item Env:CARGO_TARGET_${archUp}_APPLE_DARWIN_RUSTFLAGS).Value"

$step = "macos-cross-$Only-$Arch-$Profile-$stamp.log"
Push-Location $Tree
if ($Clean) {
    # cargo caches build-script binaries; for crates whose build.rs we patch inside
    # ~/.cargo/git/checkouts (or the registry) that cache can outlive the edit, so drop it.
    foreach ($p in 'keepawake', 'hwcodec', 'machine-uid', 'scrap', 'clipboard', 'libsodium-sys', 'coreaudio-sys', 'rustdesk') {
        & cmd.exe /c "cargo clean -p $p >nul 2>&1" | Out-Null
        "  cleaned -p $p (exit=$LASTEXITCODE)"
    }
}
& cmd.exe /c "cargo $Only --lib --target $target --features $Features $flag --message-format short > `"$log\$step`" 2>&1"
$code = $LASTEXITCODE
Pop-Location
"   exit=$code log=$log\$step"
Get-Content "$log\$step" | Select-String -Pattern "^error|error\[|error:|cannot find|No such file|fatal|panic|finished|Finished" |
    Select-Object -First 40 | ForEach-Object { "  | " + $_.Line }
if ($Only -eq 'build') {
    $out = Join-Path $Tree "target\$target\$(if ($Profile -eq 'release') { 'release' } else { 'debug' })\libhostcore.dylib"
    if (Test-Path $out) {
        Get-Item $out | ForEach-Object {
            $b = [IO.File]::ReadAllBytes($_.FullName)[0..3]
            "  artifact: " + $_.FullName + "  " + $_.Length + " B  magic=" + (($b | ForEach-Object { $_.ToString('X2') }) -join ' ')
        }
    }
}
exit $code
