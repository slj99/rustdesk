#requires -Version 5
<#
One place that turns "build this workspace for <triple>" into the compile-time
path hygiene every stealth build needs:

  CARGO_ENCODED_RUSTFLAGS = <repo's own .cargo/config.toml rustflags> + --remap-path-prefix...

`stealth/build-flags.py` is the single source of the mapping (which build root
becomes which neutral prefix) and of the merge; this wrapper only puts the
result into the environment of the process that is about to run cargo, and says
what it did so the build log states it.

Why it has to be a merge and not just an extra flag: setting RUSTFLAGS /
CARGO_ENCODED_RUSTFLAGS makes cargo *ignore* the `[target.<triple>] rustflags`
table in `.cargo/config.toml`, and that table carries the
`-Ctarget-feature=+crt-static` the windows binaries need (measured on rustc
1.75 in build/probe-remap-20261212.ps1).

Usage (dot-source, then call):

  . stealth\build-flags.ps1
  Set-StealthRustFlags -Tree E:\work\rustdesk -Triple x86_64-pc-windows-msvc
#>
function Resolve-Python {
    <#
    Picks a python that really runs. On windows `python3` is often the Microsoft
    Store execution alias, which exists on PATH but exits 9009 with a "run
    without arguments to install" message -- so existence is not enough and each
    candidate has to answer `--version`.
    #>
    param([string[]]$Candidates = @('python3', 'python', 'py'))
    foreach ($c in $Candidates) {
        $g = Get-Command $c -EA SilentlyContinue
        if (-not $g) { continue }
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $out = & $c --version 2>&1
        $code = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($code -eq 0 -and ("$out" -match 'Python 3')) {
            if ($g.Source) { return $g.Source }
            return $c
        }
    }
    return ''
}

function Set-StealthRustFlags {
    param(
        [string]$Tree = (Get-Location).Path,
        [string]$Triple = '',
        # escape hatch for debugging a build: keep the config flags, drop the remap
        [switch]$NoRemap
    )
    $script = Join-Path $PSScriptRoot 'build-flags.py'
    if (-not (Test-Path $script)) { throw "missing $script" }
    $py = Resolve-Python
    if (-not $py) { throw 'no working python found (python3 on windows is often the store stub)' }
    $argsList = @($script, '--tree', $Tree, '--print-summary')
    if ($Triple) { $argsList += @('--triple', $Triple) }
    if ($NoRemap) { $argsList += '--no-remap' }
    # the summary goes to stderr, the flags one per line on stdout
    # python's summary goes to stderr; under a caller's $ErrorActionPreference=Stop a
    # stderr line from a native command throws, so relax it just for this call.
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $lines = & $py @argsList 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    if ($code -ne 0) { throw "build-flags.py failed (exit=$code)" }
    $flags = @($lines | Where-Object { $_ -notmatch '^build-flags: ' -and "$_" -ne '' })
    foreach ($l in $lines) { if ("$l" -match '^build-flags: ') { Write-Host ("  " + $l) } }
    # 0x1f is cargo's own separator for this variable, so flags may contain spaces
    # (`C:\Program Files` does).
    $env:CARGO_ENCODED_RUSTFLAGS = ($flags -join [char]0x1f)
    Write-Host ("  CARGO_ENCODED_RUSTFLAGS: {0} flags" -f $flags.Count)
    return $flags
}
