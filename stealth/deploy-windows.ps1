<#
First authorization + background activation on the target Windows machine.
This is the only moment anything may appear on screen; after it the machine is
headless: no window, no tray icon, no taskbar entry, no logo.

  powershell -ExecutionPolicy Bypass -File stealth\deploy-windows.ps1 -Password S3cret-pw
  ... -App DeskRelay -Exe "C:\Program Files\DeskRelay\DeskRelay.exe" -Id 123456789 -Server rs.example.com -Task

-Password  permanent password the controller must type (required)
-App       identity of this build: the install directory (%ProgramFiles%\<App>) and the
           Windows service name both come from HOSTCORE_STEALTH_APP_NAME (stealth/README.md
           2.1). `-ProductName` is the old spelling of this parameter and still works.
-Id        fixed remote id (optional, otherwise the id is generated)
-Server    self-hosted rendezvous/relay host (optional)
-Key       public key of that server (optional, the relay handshake needs it)
-Api       api server url (optional)
-Relay     explicit relay server host:port (optional)
-Task      also register an "at logon" scheduled task running --server (belt and braces)
-Status    only print the current stealth state and the id
#>
param(
    [string]$Exe = '',
    [Parameter(Mandatory = $false)][string]$Password = '',
    [Alias('ProductName')][string]$App = 'rustdesk',
    [string]$Id = '',
    [string]$Server = '',
    [string]$Key = '',
    [string]$Api = '',
    [string]$Relay = '',
    [switch]$Task,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $elevated) {
    throw 'Run this script from an elevated (Administrator) PowerShell.'
}

# The installed copy, wherever this build put it: the directory is named after the
# build, the file inside it is not necessarily (a flutter build ships `hostcore.exe`
# whatever the identity says, see stealth/README.md §7).
function Find-InstalledExe {
    param([string]$Dir)
    foreach ($name in @("$App.exe", 'hostcore.exe')) {
        $p = Join-Path $Dir $name
        if (Test-Path $p) { return $p }
    }
    Get-ChildItem -Path $Dir -Filter '*.exe' -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
}

$installDir = Join-Path $env:ProgramFiles $App
if (-not $Exe) {
    $candidate = Find-InstalledExe -Dir $installDir
    if (-not $candidate -and $App -ne 'rustdesk') {
        # an older build of this script's tree installed under the upstream name
        $candidate = Find-InstalledExe -Dir (Join-Path $env:ProgramFiles 'RustDesk')
    }
    if (-not $candidate) {
        # not installed yet: use the freshly built one if it exists
        $built = Join-Path $root 'flutter\build\windows\x64\runner\Release'
        $candidate = Find-InstalledExe -Dir $built
    }
    $Exe = $candidate
}
if (-not $Exe) { throw "no executable found for app '$App' (pass -Exe)" }
if (-not (Test-Path $Exe)) { throw "executable not found: $Exe (pass -Exe)" }

function Invoke-Rd([string[]]$args) {
    Write-Host "> `"$Exe`" $($args -join ' ')"
    & $Exe @args
}

if ($Status) {
    Invoke-Rd @('--stealth', 'status')
    Invoke-Rd @('--get-id')
    return
}

if (-not $Password) { throw '-Password is required (the permanent password used to connect)' }

# 1. install (silent, no UI) + boot service
if (-not (Get-Service -Name $App -ErrorAction SilentlyContinue)) {
    Invoke-Rd @('--silent-install')
    Start-Sleep -Seconds 3
    # from now on talk to the installed copy (the CLI requires the installed config)
    $installed = Find-InstalledExe -Dir $installDir
    if ($installed) { $Exe = $installed }
}

# 2. self-hosted rendezvous/relay server + its public key, optional.
#    A build made with `-Server/-Key` already has these baked in; passing them
#    here re-writes them (and pushes them to the service config).
if ($Server -or $Key -or $Api -or $Relay) {
    $pos = @(
        $(if ($Server) { $Server } else { '-' }),
        $(if ($Key) { $Key } else { '-' }),
        $(if ($Api) { $Api } else { '-' }),
        $(if ($Relay) { $Relay } else { '-' })
    )
    Invoke-Rd (@('--stealth', 'server') + $pos)
    if (-not $Key) {
        Write-Host 'WARNING: -Key <public key of that server> was not given, the relay handshake may fail'
    }
}

# 3. id, optional
if ($Id) {
    Invoke-Rd @('--set-id', $Id)
}

# 4. password-only access + permanent password + service + "authorized" marker
Invoke-Rd @('--stealth', 'authorize', '--password', $Password)

# 5. belt and braces: also start the background server at every logon
if ($Task) {
    $taskName = "$App-stealth"
    schtasks /Create /TN $taskName /TR "`"$Exe`" --server" /SC ONLOGON /RL HIGHEST /F | Out-Null
    Write-Host "scheduled task created: $taskName"
}

Write-Host ''
Write-Host '=== stealth state ==='
Invoke-Rd @('--stealth', 'status')
Write-Host '=== watchdogs (two processes that watch each other) ==='
Invoke-Rd @('--stealth', 'guard', 'status')
Write-Host '=== id (give this to the controller) ==='
Invoke-Rd @('--get-id')
Write-Host ''
Write-Host 'Nothing else will ever open on this screen. Connect with:'
$idText = if ($Id) { $Id } else { '<the id printed above>' }
Write-Host "  <controller> $idText   password: $Password"
