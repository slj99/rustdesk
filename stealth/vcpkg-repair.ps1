#requires -Version 5
<#
stealth/vcpkg-repair.ps1 - put back the C libraries a build leg needs, without deleting the
other leg's libraries, and check that they are really there.

Why this exists (measured 2026-12-13 on the local two-leg machine):

  * `vcpkg install --triplet <t>` run **from the repo root** is *manifest* mode (rustdesk
    ships vcpkg.json), and manifest mode synchronises the installed tree to that one
    triplet's plan: it removes every package that is not in the plan, including the other
    triplet's. Repairing `x64-windows-static` that way deleted 8 `*:arm64-android` packages
    (404 header files gone), and the android leg then dies in its own C headers. So the two
    legs keep destroying each other's libraries, and the failure shows up minutes later as
        libs/scrap/src/bindings/vpx_ffi.h:1:10: fatal error: 'vpx/vp8.h' file not found
        (panic at libs/scrap/build.rs:161)
    `VCPKG_MANIFEST_PRUNE=0` did not stop that on vcpkg 2026-07-27: the removal plan was
    still printed and executed (`The following packages will be removed: aom:arm64-android`).

  * **classic mode does not prune.** So the repair names the ports it needs and installs
    them from the vcpkg root with `--classic`, which leaves other triplets alone. Measured:
    restoring `x64-windows-static` that way took 23 s with a warm package/binary cache
    (20-40 min cold).

After installing, the script re-runs `stealth/av-archive.py` over the triplet: freshly
installed `.lib`/`.a` archives again contain the paths of *this* machine's vcpkg build (the
object files keep `D:\vcpkg\buildtrees\...`, `C:\Program Files (x86)\...`), which rustc's
`--remap-path-prefix` cannot reach, so the archives themselves are rewritten (same length,
same rule set as the rest of the build). Measured: 20 archives / 606 721 replacements.

Dot-sourcing this file only defines the functions, so a builder can call `Test-VcpkgHeaders`
as a one-second preflight instead of finding out from bindgen five minutes later:

    . (Join-Path $PSScriptRoot 'vcpkg-repair.ps1')
    $miss = Test-VcpkgHeaders -VcpkgRoot $env:VCPKG_ROOT
    if ($miss) { throw "run stealth\vcpkg-repair.ps1" }

A builder that has its own `$Tree`/`$Triplet` variables should not dot-source this file (a
dot-sourced `param()` block writes its defaults into the caller's scope); it calls
`& vcpkg-repair.ps1 -Check ...` instead, which runs in its own scope:

  powershell -NoProfile -ExecutionPolicy Bypass -File stealth\vcpkg-repair.ps1
  powershell ... -File stealth\vcpkg-repair.ps1 -Triplet arm64-android
  powershell ... -File stealth\vcpkg-repair.ps1 -Check          # headers only, no install
  powershell ... -File stealth\vcpkg-repair.ps1 -Manifest       # manifest mode (prunes others)
#>
[CmdletBinding()]
param(
    [string]$Triplet = 'x64-windows-static',
    [string]$VcpkgRoot = 'D:\vcpkg',
    # repo root: the tree whose remap prefixes av-archive.py rewrites archives with
    [string]$Tree = 'E:\work\rustdesk',
    # ports to (re)install. Empty => the default set for this triplet.
    [string[]]$Ports = @(),
    # use the repo's manifest instead of naming ports (what upstream CI does; prunes others)
    [switch]$Manifest,
    [switch]$SkipArchive,
    # look, do not touch: prints the missing header files, exit 1 when anything is missing
    [switch]$Check
)

# What our build scripts actually dials into, by triplet: `libs/scrap` (bindgen + link) and
# `magnum-opus`. ffmpeg / mfx-dispatch / amd-amf only matter for the `hwcodec`/`vram` cargo
# features, which the stealth profile does not enable, so they are not in the default set.
function Get-VcpkgDefaultPorts([string]$Triplet) {
    @{
        'x64-windows-static' = @('aom', 'libvpx', 'libyuv', 'opus', 'libjpeg-turbo',
            'mfx-dispatch', 'libsodium', 'openssl')
        'x64-windows'        = @('aom', 'libvpx', 'libyuv', 'opus', 'libjpeg-turbo')
        'arm64-android'      = @('aom', 'libvpx', 'libyuv', 'opus', 'libjpeg-turbo',
            'mfx-dispatch', 'cpu-features', 'libsodium', 'openssl')
    }[$Triplet]
}

# The files whose presence proves a triplet is usable by our build scripts. Missing any of
# these is what a pruned triplet looks like: `scrap` bindgens against vpx/aom/libyuv,
# `magnum-opus` against opus.
function Test-VcpkgHeaders {
    param(
        [string]$VcpkgRoot = 'D:\vcpkg',
        [string]$Triplet = 'x64-windows-static'
    )
    $inc = Join-Path $VcpkgRoot "installed\$Triplet\include"
    @('vpx\vp8.h', 'aom\aom.h', 'opus\opus_multistream.h', 'libyuv.h') |
        ForEach-Object { Join-Path $inc $_ } |
        Where-Object { -not (Test-Path $_) }
}

function Invoke-VcpkgRepair {
    param(
        [string]$Triplet = 'x64-windows-static',
        [string]$VcpkgRoot = 'D:\vcpkg',
        [string]$Tree = 'E:\work\rustdesk',
        [string[]]$Ports = @(),
        [switch]$Manifest,
        [switch]$SkipArchive
    )
    $installedRoot = Join-Path $VcpkgRoot 'installed'
    $tripletDir = Join-Path $installedRoot $Triplet
    if (-not $Ports -or $Ports.Count -eq 0) {
        $Ports = @(Get-VcpkgDefaultPorts $Triplet)
        if (-not $Ports) { throw "no default port set for $Triplet" }
    }

    function Count-Tree([string]$dir) {
        if (-not (Test-Path $dir)) { return '<none>' }
        (Get-ChildItem $dir -Recurse -File -EA SilentlyContinue | Measure-Object).Count
    }
    # any triplet dir (one dash: `arm64-android`, two: `x64-windows-static`) -- the whole
    # point of this listing is to see whether another triplet got pruned by this install
    $triplets = @(Get-ChildItem $installedRoot -Directory -EA SilentlyContinue |
        Where-Object { $_.Name -like '*-*' } | ForEach-Object { $_.Name })
    Write-Host 'before:'
    foreach ($t in $triplets) { Write-Host ("  {0,-22} files={1}" -f $t, (Count-Tree (Join-Path $installedRoot $t))) }

    Write-Host "vcpkg      : $((cmd /c "`"$VcpkgRoot\vcpkg.exe`" --version 2>&1" | Select-Object -First 1))"
    Write-Host "triplet    : $Triplet   ports: $($Ports -join ' ')"

    if ($Manifest) {
        # set for the manifest path, but not trusted to stop pruning (see the header note)
        $env:VCPKG_MANIFEST_PRUNE = '0'
        $cmd = "cd /d `"$Tree`" && `"$VcpkgRoot\vcpkg.exe`" install --triplet $Triplet --x-install-root=`"$installedRoot`""
    } else {
        Remove-Item Env:VCPKG_MANIFEST_PRUNE -EA SilentlyContinue
        $spec = ($Ports | ForEach-Object { "$_`:$Triplet" }) -join ' '
        # run from the vcpkg root so nothing can pick up the repo manifest, and say --classic
        # as well: an older/newer vcpkg could otherwise still walk up to a vcpkg.json
        $cmd = "cd /d `"$VcpkgRoot`" && `"$VcpkgRoot\vcpkg.exe`" install --classic $spec --x-install-root=`"$installedRoot`""
    }
    Write-Host "command    : $cmd"
    $prev = $LASTEXITCODE
    $global:LASTEXITCODE = 0
    cmd /c $cmd
    $code = if ($null -eq $LASTEXITCODE) { 0 } else { $LASTEXITCODE }
    $global:LASTEXITCODE = $prev
    Write-Host "vcpkg exit : $code"

    Write-Host 'after:'
    foreach ($t in $triplets) { Write-Host ("  {0,-22} files={1}" -f $t, (Count-Tree (Join-Path $installedRoot $t))) }

    $missing = @(Test-VcpkgHeaders -VcpkgRoot $VcpkgRoot -Triplet $Triplet)
    if ($missing) {
        Write-Host 'MISSING (the build would still die on these):'
        $missing | ForEach-Object { Write-Host "  $_" }
        return 1
    }
    Write-Host 'headers    : all present (4 checked)'

    # The archives we are about to link were just compiled (or restored) on this machine and
    # their object files keep this machine's build paths. Rewrite them with the same neutral
    # prefixes the rust side uses. Idempotent, and a no-op when nothing changed.
    if (-not $SkipArchive) {
        $arch = Join-Path $PSScriptRoot 'av-archive.py'
        if (-not (Test-Path $arch)) { throw "missing $arch" }
        $py = 'python'
        $probe = & python3 -c "import sys;sys.stdout.write(sys.executable)" 2>$null
        if ($probe) { $py = 'python3' }
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & $py $arch --apply --dir $tripletDir --tree $Tree 2>&1 |
            ForEach-Object { "  archive | $_" } | ForEach-Object { Write-Host $_ }
        $archCode = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($archCode -ne 0) { Write-Host "av-archive failed (exit $archCode)"; return 1 }
    }
    Write-Host 'VCPKG-REPAIR: OK'
    return 0
}

# Dot-sourced (` . stealth\vcpkg-repair.ps1 `) means "give me the functions": a builder that
# dot-sources this must not trigger an install. When the file is *run* as a script,
# $MyInvocation.InvocationName is the script path (or 'source'), never '.'.
if ($MyInvocation.InvocationName -eq '.') { return }

if ($Check) {
    $missing = @(Test-VcpkgHeaders -VcpkgRoot $VcpkgRoot -Triplet $Triplet)
    if ($missing.Count -gt 0) {
        Write-Host "headers    : missing in ${Triplet}: $($missing.Count)"
        $missing | ForEach-Object { Write-Host "  $_" }
        Write-Host 'VCPKG-REPAIR: CHECK FAILED -- run this file without -Check to repair'
        exit 1
    }
    Write-Host "headers    : all present ($Triplet, 4 checked)"
    exit 0
}

exit (Invoke-VcpkgRepair -Triplet $Triplet -VcpkgRoot $VcpkgRoot -Tree $Tree `
    -Ports $Ports -Manifest:$Manifest -SkipArchive:$SkipArchive)
