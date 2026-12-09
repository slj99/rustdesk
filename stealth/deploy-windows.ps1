<#
First authorization + background activation on the target Windows machine.
This is the only moment anything may appear on screen; after it the machine is
headless: no window, no tray icon, no taskbar entry, no logo.

  powershell -ExecutionPolicy Bypass -File stealth\deploy-windows.ps1 -Password S3cret-pw
  ... -Exe "C:\Program Files\RustDesk\rustdesk.exe" -Id 123456789 -Server rustdesk.example.com -Task

-Password  permanent password the controller must type (required)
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
    [string]$Id = '',
    [string]$Server = '',
    [string]$Key = '',
    [string]$Api = '',
    [string]$Relay = '',
    [string]$ProductName = 'rustdesk',
    [switch]$Task,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $elevated) {
    throw 'Run this script from an elevated (Administrator) PowerShell.'
}

if (-not $Exe) {
    $candidate = Join-Path $env:ProgramFiles "$ProductName\$ProductName.exe"
    if (-not (Test-Path $candidate)) {
        $candidate = Join-Path $env:ProgramFiles "RustDesk\rustdesk.exe"
    }
    if (-not (Test-Path $candidate)) {
        # not installed yet: use the freshly built one if it exists
        $built = Join-Path $root 'flutter\build\windows\x64\runner\Release\rustdesk.exe'
        if (Test-Path $built) { $candidate = $built }
    }
    $Exe = $candidate
}
if (-not (Test-Path $Exe)) { throw "rustdesk.exe not found: $Exe (pass -Exe)" }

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
if (-not (Get-Service -Name $ProductName -ErrorAction SilentlyContinue)) {
    Invoke-Rd @('--silent-install')
    Start-Sleep -Seconds 3
    # from now on talk to the installed copy (the CLI requires the installed config)
    $installed = Join-Path $env:ProgramFiles "$ProductName\$ProductName.exe"
    if (Test-Path $installed) { $Exe = $installed }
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
    $taskName = "$ProductName-stealth"
    schtasks /Create /TN $taskName /TR "`"$Exe`" --server" /SC ONLOGON /RL HIGHEST /F | Out-Null
    Write-Host "scheduled task created: $taskName"
}

Write-Host ''
Write-Host '=== stealth state ==='
Invoke-Rd @('--stealth', 'status')
Write-Host '=== id (give this to the controller) ==='
Invoke-Rd @('--get-id')
Write-Host ''
Write-Host 'Nothing else will ever open on this screen. Connect with:'
Write-Host "  rustdesk <id>   password: $Password"
