<#
  Green (single-file) inbound-session check on ONE machine.

  Both sides share one config dir (%APPDATA%\<App>, `<App>` = the build identity from
  HOSTCORE_STEALTH_APP_NAME; the dir comes from the Windows Roaming known folder, NOT
  from %APPDATA%, so an env override does not isolate a second instance) => both sides
  have the same id, so a rendezvous connect to your own id is useless. Direct access
  (option direct-server=Y, port = port base + 2) dials an address instead of an id,
  which makes a loopback session possible.

    stealth\test-green-direct.ps1                     # full loopback session
    stealth\test-green-direct.ps1 -SkipSession        # authorize + server only
    stealth\test-green-direct.ps1 -NoDirect           # leave direct-server off
    stealth\test-green-direct.ps1 -App RustDesk -PortBase 21116   # an upstream-identity build

  Everything it does is also written to a log next to this script (logs\).
#>
param(
    [string]$ServerExe = 'E:\work\rustdesk\build\out\stealth-soft-portable-windows-x86_64.exe',
    [string]$ClientExe = 'E:\work\rustdesk\build\out\stealth-hard-portable-windows-x86_64.exe',
    # Name of the payload exe inside the single file (local-portable-pack.ps1 -ExeName),
    # that is also the process name and the extraction dir name.
    [string]$ServerProcName = 'stealth-soft',
    [string]$ClientProcName = 'stealth-hard',
    # Identity (HOSTCORE_STEALTH_APP_NAME) of the CLIENT build. Two variants of the SAME identity
    # cannot pair on one machine: same config dir, same ports and the same named pipe
    # (\\.\pipe\<App>\query), so the client sees the server's pipe and upstream's IPC trust check
    # rejects it (`Rejected untrusted Windows IPC server ... Peer executable path mismatch`), and
    # both sides fight over one desktop capture. Pass the client's own identity here when the two
    # exes were built with different ones, e.g. -App DeskRelay -ClientApp RelayPeer.
    [string]$ClientApp = '',
    # identity of the build under test: config dir %APPDATA%\<App>, direct-access port
    # <PortBase>+2 (see stealth/README.md §2.1)
    [string]$App = 'DeskRelay',
    [int]$PortBase = 22116,
    [string]$Password = '123456',
    [int]$DirectPort = 0,
    [switch]$SkipSession,
    [switch]$NoDirect
)
if (-not $DirectPort) { $DirectPort = $PortBase + 2 }
if (-not $ClientApp) { $ClientApp = $App }
$ErrorActionPreference = 'Continue'
$logdir = Join-Path $PSScriptRoot 'logs'
New-Item -ItemType Directory -Force -Path $logdir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$cfg2 = Join-Path $env:APPDATA "$App\config\${App}2.toml"
$cfg1 = Join-Path $env:APPDATA "$App\config\$App.toml"
$serverStem = $ServerProcName
$clientStem = $ClientProcName
$serverLeaf = (Get-Item $ServerExe).Name
$clientLeaf = (Get-Item $ClientExe).Name
$serverDir = (Get-Item $ServerExe).Directory.FullName
$clientDir = (Get-Item $ClientExe).Directory.FullName

# The packer exits right after spawning the payload, so CLI output arrives from a
# grandchild: poll the redirected files for a marker. Do NOT wait for the process: when the
# command spawns a background one (`authorize` starts `--server`), that grandchild inherits
# the stdout handle and a wait never ends. Start-Process with explicit redirect files keeps
# the quoting intact (cmd /c "..." strips outer quotes only when no redirection metacharacter
# is inside).
function Invoke-StealthCli($dir, $leaf, [string[]]$cliArgs, [string]$tag, [string]$marker) {
    $out = Join-Path $logdir "dg-$tag-$stamp.log"
    $err = Join-Path $logdir "dg-$tag-$stamp.err"
    Remove-Item $out, $err -Force -ErrorAction SilentlyContinue
    $p = Start-Process -FilePath (Join-Path $dir $leaf) -ArgumentList $cliArgs -WorkingDirectory $dir `
        -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    $found = $false
    for ($i = 0; $i -lt 60; $i++) {
        $raw = ((Get-Content $out, $err -Raw -ErrorAction SilentlyContinue) -join '')
        if ($raw -match $marker) { $found = $true; break }
        Start-Sleep -Milliseconds 500
    }
    Write-Host "  [$tag] found=$found  pid=$($p.Id)"
    Get-Content $out, $err -ErrorAction SilentlyContinue | Where-Object { $_ -notmatch '^skip ' } |
        ForEach-Object { Write-Host "      | $_" }
    return $out
}

function Show-Procs([string]$stem) {
    $p = Get-CimInstance Win32_Process -Filter "Name='$stem.exe'"
    if (-not $p) { "    (no $stem.exe process)" }
    $p | ForEach-Object { "    pid=$($_.ProcessId)  cmd=$($_.CommandLine)" }
}

function Show-Logs([string]$stem, [string[]]$pattern, [int]$n = 8, [string]$app = $App) {
    $root = Join-Path $env:APPDATA "$app\log"
    Get-ChildItem $root -Recurse -File -Filter "*$stem*" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 3 | ForEach-Object {
        $hits = Select-String -Path $_.FullName -Pattern $pattern -ErrorAction SilentlyContinue | Select-Object -Last $n
        "      $($_.FullName.Replace($root, 'log'))  lines=$((Get-Content $_.FullName).Count)  hits=$($hits.Count)"
        $hits | ForEach-Object { "        " + $_.Line.Trim() }
    }
}

"==== 0) kill both variants"
Get-Process $serverStem, $clientStem -ErrorAction SilentlyContinue | ForEach-Object {
    "  kill $($_.ProcessName) pid=$($_.Id)"; taskkill /PID $_.Id /F 2>&1 | Out-Null
}
Start-Sleep -Seconds 1

"==== 1) authorize on the single file"
Invoke-StealthCli $serverDir $serverLeaf @('--stealth', 'authorize', '--password', $Password) 'authorize' 'Stealth authorized|Usage:|Failed|Install first|privileges' | Out-Null

"==== 2) status"
$out2 = Invoke-StealthCli $serverDir $serverLeaf @('--stealth', 'status') 'status' 'stealth: build='
$all2 = ((Get-Content $out2, ($out2 -replace '\.log$', '.err') -Raw -ErrorAction SilentlyContinue) -join '')
$id = ([regex]'id=(\d+)').Match($all2).Groups[1].Value
"  server id = $id"

"==== 3) config on disk (what authorize actually wrote)"
"  $App.toml   password=... : " + ((Select-String -Path $cfg1 -Pattern "^password = '([^']{0,20})" | ForEach-Object { $_.Matches[0].Groups[1].Value.Length }) -join '') + " chars written"
"  ${App}2.toml  [options]:"
(Get-Content $cfg2 | Select-String -Pattern "^\s*[a-z0-9-]+ = ").Line | Select-Object -Skip 0 | ForEach-Object { "      " + $_.Trim() }

"==== 4) background process started by authorize"
Show-Procs $serverStem

if (-not $NoDirect) {
    "==== 5) enable direct access (option direct-server=Y), restart the server"
    $txt = Get-Content $cfg2 -Raw
    if ($txt -notmatch "direct-server = 'Y'") {
        $txt = $txt -replace '\[options\]', "[options]`r`ndirect-server = 'Y'`r`ndirect-access-port = '$DirectPort'"
        Set-Content -Path $cfg2 -Value $txt -NoNewline -Encoding UTF8
        "  patched $cfg2"
    }
    Get-Process $serverStem -ErrorAction SilentlyContinue | ForEach-Object { taskkill /PID $_.Id /F 2>&1 | Out-Null }
    Start-Sleep -Seconds 1
    Start-Process -FilePath (Join-Path $serverDir $serverLeaf) -ArgumentList '--server' -WindowStyle Hidden -WorkingDirectory $serverDir | Out-Null
    Start-Sleep -Seconds 20
    Show-Procs $serverStem
    "  direct listener:"
    Get-NetTCPConnection -State Listen -LocalPort $DirectPort -ErrorAction SilentlyContinue |
        ForEach-Object { "    listening $($_.LocalAddress):$($_.LocalPort) owning-pid=$($_.OwningProcess)" }
    "  server log:"
    Show-Logs $serverStem @('Direct server listening', 'direct access from', 'Registered', 'rendezvous', 'relay') 6
}

if (-not $SkipSession) {
    "==== 6) client: allow outgoing first (a stealth build blocks --connect by default), then connect"
    Invoke-StealthCli $clientDir $clientLeaf @('--stealth', 'allow-client') 'allow-client' 'allow-client|stealth:' | Out-Null
    Invoke-StealthCli $clientDir $clientLeaf @('--connect', "127.0.0.1:$DirectPort", '--password', $Password) 'connect' '.' | Out-Null
    "  waiting 20 s for the handshake..."
    Start-Sleep -Seconds 20
    Show-Procs $clientStem
    Show-Procs $serverStem
    "==== 7) server side session evidence"
    Show-Logs $serverStem @('direct access from', 'new connection', 'connection is ready', 'relay type', 'permanent', 'auth', 'accepted', 'failed', 'closed') 12
    "==== 8) client side session evidence"
    Show-Logs $clientStem @('direct access', 'connected', 'connection is ready', 'relay', 'auth', 'failed', 'error') 12 $ClientApp
    "==== 9) cleanup: kill the client, keep the server running"
    Get-Process $clientStem -ErrorAction SilentlyContinue | ForEach-Object { taskkill /PID $_.Id /F 2>&1 | Out-Null }
}
"`nDONE $(Get-Date -Format s)"
