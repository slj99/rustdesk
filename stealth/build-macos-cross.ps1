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
    [string]$Tree = 'E:\work\rustdesk',
    [string]$Features = 'flutter,stealth',
    [string]$Toolchain = '1.81.0'
)
$ErrorActionPreference = 'Continue'
$env:RUSTUP_TOOLCHAIN = $Toolchain

$target = if ($Arch -eq 'arm64') { 'aarch64-apple-darwin' } else { 'x86_64-apple-darwin' }
$utarget = $target.Replace('-', '_')
$triple = if ($Arch -eq 'arm64') { 'arm64-apple-macos11.0' } else { 'x86_64-apple-macos10.12' }
$triplet = if ($Arch -eq 'arm64') { 'arm64-osx' } else { 'x64-osx' }
$sdk = 'D:\xcompile\sdk\MacOSX13.3.sdk'
$llvm = 'C:\Program Files\LLVM\bin'
$env:VCPKG_ROOT = 'D:\vcpkg'
$env:VCPKG_INSTALLED_ROOT = 'D:\vcpkg\installed'
$env:VCPKG_TARGET_TRIPLET = $triplet
# libsodium-sys 0.2.7 picks its prebuilt by the HOST os, so a darwin cross-build gets
# cargo:rustc-link-search=...\msvc\x64\Debug\v142 and "could not find native static library
# sodium" at link time. SODIUM_LIB_DIR overrides that branch; the archive there is a stub
# (make-stub-libs.ps1), so sodium symbols stay undefined in the dylib via dynamic_lookup.
$env:SODIUM_LIB_DIR = "$env:VCPKG_INSTALLED_ROOT\$triplet\lib"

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
# bindgen in scrap / hwcodec / magnum-opus parses C headers through libclang; without the
# SDK it resolves stdint/stdlib against the host MSVC headers and dies. Note the spelling:
# bindgen 0.59's arg splitter wants `-isysroot <sdk>` (the `--sysroot=<sdk>` form was
# ignored by libclang for a darwin target and gave "stdint.h file not found").
$env:LIBCLANG_PATH = $llvm
$clangargs = "--target=$triple -isysroot $sdk"
foreach ($n in "BINDGEN_EXTRA_CLANG_ARGS", "BINDGEN_EXTRA_CLANG_ARGS_$utarget", "BINDGEN_EXTRA_CLANG_ARGS_$target") {
    Set-Item -Path "Env:$n" -Value $clangargs
}
# hwcodec (git dep) ignores BINDGEN_EXTRA_CLANG_ARGS: its checkout build.rs was patched to
# read RUSTDESK_XCOMPILE_CLANG_ARGS and feed it to bindgen as .clang_arg() (see
# D:\xcompile\hwcodec-build.rs). Without it libclang resolves <stdint.h> on the host.
$env:RUSTDESK_XCOMPILE_CLANG_ARGS = $clangargs
# some cc-rs versions only look up bare `ar`/`ranlib` on PATH -> llvm-ar/llvm-ranlib copies
$env:PATH = "D:\xcompile\bin;$env:PATH"
$env:MACOSX_DEPLOYMENT_TARGET = if ($Arch -eq 'arm64') { '11.0' } else { '10.12' }
$archUp = if ($Arch -eq 'arm64') { 'AARCH64' } else { 'X86_64' }
Set-Item -Path "Env:CARGO_TARGET_${archUp}_APPLE_DARWIN_LINKER" -Value 'D:\xcompile\ld-arm64-apple.cmd'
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
"linker env  : CARGO_TARGET_*_APPLE_DARWIN_LINKER=D:\xcompile\ld-arm64-apple.cmd"

$step = "macos-cross-$Only-$Arch-$Profile-$stamp.log"
Push-Location $Tree
& cmd.exe /c "cargo $Only --lib --target $target --features $Features $flag --message-format short > `"$log\$step`" 2>&1"
$code = $LASTEXITCODE
Pop-Location
"   exit=$code log=$log\$step"
Get-Content "$log\$step" | Select-String -Pattern "^error|error\[|error:|cannot find|No such file|fatal|panic|finished|Finished" |
    Select-Object -First 40 | ForEach-Object { "  | " + $_.Line }
if ($Only -eq 'build') {
    $out = Join-Path $Tree "target\$target\$(if ($Profile -eq 'release') { 'release' } else { 'debug' })\liblibrustdesk.dylib"
    if (Test-Path $out) {
        Get-Item $out | ForEach-Object {
            $b = [IO.File]::ReadAllBytes($_.FullName)[0..3]
            "  artifact: " + $_.FullName + "  " + $_.Length + " B  magic=" + (($b | ForEach-Object { $_.ToString('X2') }) -join ' ')
        }
    }
}
exit $code
