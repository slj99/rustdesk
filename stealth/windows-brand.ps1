# Rewrites the Windows desktop version resource (flutter/windows/runner/Runner.rc) with this
# build's identity, the same HOSTCORE_STEALTH_APP_NAME / HOSTCORE_STEALTH_ORG the rust side
# reads. Those six fields are exactly what a file-properties dialog shows for the desktop
# exe: CompanyName ("Purslane Tech Pte. Ltd."), FileDescription and ProductName ("RustDesk
# Remote Desktop" / "RustDesk"), InternalName, OriginalFilename and a LegalCopyright naming
# the upstream company. The rewrite happens at build time, so the tracked file stays as
# upstream wrote it and the stealth patch stays small; -Mode restore puts it back.
param(
    [string]$App = '',
    [string]$Org = '',
    [ValidateSet('apply', 'restore')][string]$Mode = 'apply',
    [string]$Tree = ''
)
$ErrorActionPreference = 'Stop'
if (-not $Tree) { $Tree = Split-Path -Parent $PSScriptRoot }
if (-not $App) { $App = $env:HOSTCORE_STEALTH_APP_NAME }
if (-not $Org) { $Org = $env:HOSTCORE_STEALTH_ORG }
$rc = Join-Path $Tree 'flutter\windows\runner\Runner.rc'
if (-not (Test-Path -LiteralPath $rc)) { throw "no Runner.rc at $rc" }

if ($Mode -eq 'restore') {
    & git -C $Tree checkout -- flutter/windows/runner/Runner.rc 2>&1 | ForEach-Object { "$_" }
    "restored  $rc"
    exit 0
}
if (-not $App) {
    # No identity to apply: an empty `stealth-app` workflow input is a legitimate build that
    # keeps upstream's names, so say so and leave the tracked file alone.
    "::note no -App and no HOSTCORE_STEALTH_APP_NAME, keeping the upstream version resource"
    exit 0
}
if (-not $Org) { $Org = $App }

# LegalCopyright is blanked on purpose: an empty VALUE line compiles, and the entry then
# tells nobody who upstream's company is. Nothing here invents a copyright holder.
$values = [ordered]@{
    CompanyName      = $Org
    FileDescription  = $App
    InternalName     = $App
    LegalCopyright   = ''
    OriginalFilename = "$App.exe"
    ProductName      = $App
}
$text = [IO.File]::ReadAllText($rc, [Text.Encoding]::UTF8)
$changed = 0
foreach ($key in $values.Keys) {
    $value = $values[$key].Replace('$', '$$')
    # matches:            VALUE "CompanyName", "Purslane Tech Pte. Ltd." "\0"
    $pattern = '(?m)^(\s*VALUE\s+"' + $key + '",\s*)"[^"]*"(\s+"\\0"\s*)$'
    $repl = '$1"' + $value + '"$2'
    $rx = [regex]$pattern
    $hits = $rx.Matches($text).Count
    if ($hits -eq 0) {
        Write-Host ("  MISS  {0,-17} (no such VALUE line, leaving as is)" -f $key)
        continue
    }
    $before = $rx.Matches($text)[0].Value.Trim()
    $text = $rx.Replace($text, $repl, 1)
    $changed++
    Write-Host ("  {0,-17} {1}" -f $key, ('"' + $values[$key] + '"'))
    Write-Host ("           was   {0}" -f $before)
}
# the tracked file is UTF-8 without a BOM and carries a code_page(65001) pragma, so write
# it back exactly that way (Encoding.UTF8 would add a BOM and make the whole file a diff)
$utf8NoBom = New-Object Text.UTF8Encoding($false)
[IO.File]::WriteAllText($rc, $text, $utf8NoBom)
"rewrote $changed of $($values.Count) version-resource fields in $rc"
