#requires -Version 5
<#
CMake hygiene for the flutter desktop legs.

Dot-source this and call `Clear-StaleFlutterCMake -Root <repo>` before
`flutter build windows` / `flutter build linux`.

Why: the flutter templates write the bundle directory into the CMake cache as a
generator expression -- `CMAKE_INSTALL_PREFIX = $<TARGET_FILE_DIR:<BINARY_NAME>>` --
but only when the prefix is *initialised to its default*
(flutter/windows/CMakeLists.txt:81-83). A re-run over an existing build tree keeps
whatever the cache holds. So after a build-level rename of the project / target name
(`project(...)`, `set(BINARY_NAME ...)`) an old `flutter/build/windows` tree keeps the
old name, and cmake fails at the *generate* step:

    CMake Error: Error evaluating generator expression:
      $<TARGET_FILE_DIR:rustdesk>
      No target "rustdesk"

That reads like a missing target in the sources, but nothing in the sources refers to
it any more -- the string only lives in the generated `cmake_install.cmake` files and
the cache. Measured 2026-12-12: five such legs failed in 7 s with that message while
`flutter/windows/CMakeLists.txt` already said `hostcore`.

The check compares the cached prefix against what the CMakeLists says today, so it is
a no-op on a fresh checkout (CI) and on every build whose name did not change.
#>

function Clear-StaleFlutterCMake {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        # which desktop leg's build tree to check
        [ValidateSet('windows', 'linux')][string]$Platform = 'windows',
        # "" = do not check the generator. A CMake cache remembers the generator of the
        # first configure, so a tree that was once configured by a different VS ("the
        # VS 2026 mapping" on this machine) dies with "generator ... Does not match the
        # generator used previously".
        [string]$ExpectGenerator = ''
    )
    $tree = Join-Path $Root "flutter\build\$Platform"
    # the cache is not at the tree root: `flutter build windows` configures per target
    # platform (`flutter\build\windows\x64\CMakeCache.txt`), and `flutter build linux`
    # puts it in a subdirectory too. Find it instead of guessing.
    $cache = Get-ChildItem $tree -Recurse -Filter CMakeCache.txt -File -EA SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $cache) { return $false }

    $stale = @()

    if ($ExpectGenerator) {
        $m = [regex]::Match((Get-Content $cache -Raw), '(?m)^CMAKE_GENERATOR:INTERNAL=(.*)$')
        if ($m.Success -and $m.Groups[1].Value.Trim() -ne $ExpectGenerator) {
            $stale += "generator '$($m.Groups[1].Value.Trim())' (want '$ExpectGenerator')"
        }
    }

    $lists = Join-Path $Root "flutter\$Platform\CMakeLists.txt"
    if (Test-Path $lists) {
        $m = [regex]::Match((Get-Content $lists -Raw), 'set\(BINARY_NAME "([^"]+)"\)')
        if ($m.Success) {
            $want = '$<TARGET_FILE_DIR:' + $m.Groups[1].Value + '>'
            $line = Get-Content $cache | Where-Object { $_ -like 'CMAKE_INSTALL_PREFIX:*' } | Select-Object -First 1
            if ($line -and -not $line.Contains($want)) {
                $stale += "bundle dir $(($line -split '=', 2)[1].Trim()) (want $want)"
            }
        }
    }

    if (-not $stale) { return $false }
    foreach ($s in $stale) { Write-Host "  cmake    : stale cache: $s" }
    Write-Host "  cmake    : removing $tree"
    Remove-Item $tree -Recurse -Force -EA SilentlyContinue
    return $true
}
