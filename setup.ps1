<#
.SYNOPSIS
    callisto-jupyter one-command installer (Windows).

.DESCRIPTION
    Creates a dedicated venv under %ProgramData%\callisto-jupyter\venv, writes the
    config, and installs + starts the service via NSSM when nssm is on PATH. If
    nssm is missing, performs the install + config and prints the remaining steps.
    Re-running is safe (existing config is backed up).

    The agent used to be called callisto-jupiter. An install made under that name
    is stopped and removed (service, venv, config), and its unsent metric buffer
    is kept, so the two never run side by side.

.EXAMPLE
    # Run from an elevated PowerShell, in the repo root:
    .\setup.ps1 "https://ingest.callistosignal.com/servers/<id>" "<token>"

    The DSN and token may also come from $env:CALLISTO_DSN / $env:CALLISTO_TOKEN,
    or you'll be prompted. The token is sent in the X-Callisto-Jupyter-Token
    header, kept separate from the DSN.

.EXAMPLE
    # Remove the service, the venv, the state and the config:
    .\setup.ps1 -Uninstall

    The config holds the push token, so it goes by default; -KeepConfig leaves it.
#>
[CmdletBinding()]
param(
    [string]$Dsn,
    [string]$Token,
    [switch]$Uninstall,
    [switch]$KeepConfig
)

$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir   = Join-Path $env:ProgramData 'callisto-jupyter'
$Venv      = Join-Path $DataDir 'venv'
$Bin       = Join-Path $Venv 'Scripts\callisto-jupyter.exe'
$Config    = Join-Path $DataDir 'config.toml'
# Where an install made before the rename lives.
$LegacyName    = 'callisto-jupiter'
$LegacyDataDir = Join-Path $env:ProgramData $LegacyName

function Say  ($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Ok   ($m) { Write-Host "OK  $m" -ForegroundColor Green }
function Die  ($m) { Write-Host "ERR $m" -ForegroundColor Red; exit 1 }

# Stop and remove a pre-rename install. Its unsent metric buffer moves into
# $KeepBufferIn when given and no buffer is there yet; on uninstall it is dropped.
function Remove-LegacyInstall ([string]$KeepBufferIn) {
    if (Get-Service -Name $LegacyName -ErrorAction SilentlyContinue) {
        Say "Removing the previous agent ($LegacyName)..."
        if (Get-Command nssm -ErrorAction SilentlyContinue) {
            & nssm stop $LegacyName 2>$null
            & nssm remove $LegacyName confirm 2>$null
        } else {
            Stop-Service -Name $LegacyName -Force -ErrorAction SilentlyContinue
            & sc.exe delete $LegacyName | Out-Null
        }
    }
    if (-not (Test-Path $LegacyDataDir)) { return }
    $oldBuffer = Join-Path $LegacyDataDir 'buffer.json'
    if ($KeepBufferIn -and (Test-Path $oldBuffer) -and -not (Test-Path (Join-Path $KeepBufferIn 'buffer.json'))) {
        New-Item -ItemType Directory -Force -Path $KeepBufferIn | Out-Null
        Move-Item $oldBuffer (Join-Path $KeepBufferIn 'buffer.json')
        Ok "Unsent metrics of the previous agent kept."
    }
    Remove-Item -Recurse -Force (Join-Path $LegacyDataDir 'venv') -ErrorAction SilentlyContinue
    foreach ($f in 'buffer.json', 'agent.log', 'agent.err.log') {
        Remove-Item -Force (Join-Path $LegacyDataDir $f) -ErrorAction SilentlyContinue
    }
    # The old config holds the old push token. -KeepConfig keeps it.
    if (-not $KeepConfig) {
        Remove-Item -Force (Join-Path $LegacyDataDir 'config.toml'), (Join-Path $LegacyDataDir 'config.toml.bak') -ErrorAction SilentlyContinue
        if (-not (Get-ChildItem -Force $LegacyDataDir -ErrorAction SilentlyContinue)) {
            Remove-Item -Force $LegacyDataDir -ErrorAction SilentlyContinue
        }
    }
}

# --- admin check -----------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Die "Run this from an elevated PowerShell (Run as Administrator)."
}

# --- uninstall: tear down what this script created, then exit ---------------------
if ($Uninstall) {
    Say "Uninstalling callisto-jupyter..."
    Remove-LegacyInstall
    if (Get-Command nssm -ErrorAction SilentlyContinue) {
        & nssm stop callisto-jupyter 2>$null
        & nssm remove callisto-jupyter confirm 2>$null
    } else {
        Write-Host "    nssm not on PATH — remove the service by hand if it exists." -ForegroundColor Yellow
    }
    Remove-Item -Recurse -Force $Venv -ErrorAction SilentlyContinue
    # Buffer + NSSM logs live in the data directory alongside the config.
    foreach ($f in 'buffer.json', 'agent.log', 'agent.err.log') {
        Remove-Item -Force (Join-Path $DataDir $f) -ErrorAction SilentlyContinue
    }
    if ($KeepConfig) {
        Say "Keeping $Config — it still holds the push token, so delete it (and rotate"
        Say "the token in Callisto) once this server is decommissioned."
    } else {
        Remove-Item -Force $Config, "$Config.bak" -ErrorAction SilentlyContinue
        # Only if nothing else (an operator's own files) is left in there.
        if (-not (Get-ChildItem -Force $DataDir -ErrorAction SilentlyContinue)) {
            Remove-Item -Force $DataDir -ErrorAction SilentlyContinue
        }
    }
    Ok "callisto-jupyter removed."
    exit 0
}

# --- resolve DSN + token: param -> env -> prompt ----------------------------------
if (-not $Dsn) { $Dsn = $env:CALLISTO_DSN }
if (-not $Dsn) { $Dsn = Read-Host "Paste the server DSN (from the server page in Callisto)" }
if ($Dsn -notmatch '^https://') {
    Die "DSN looks wrong. Expected: https://ingest.callistosignal.com/servers/<id>"
}

if (-not $Token) { $Token = $env:CALLISTO_TOKEN }
if (-not $Token) { $Token = Read-Host "Paste the server token (from the server page in Callisto)" }
if (-not $Token) {
    Die "Token is required (sent in the X-Callisto-Jupyter-Token header)."
}

# --- require python 3.9+ ---------------------------------------------------------
$py = Get-Command py -ErrorAction SilentlyContinue
if (-not $py) { $py = Get-Command python -ErrorAction SilentlyContinue }
if (-not $py) { Die "Python not found. Install Python 3.9+ first." }
& $py.Source -c "import sys; sys.exit(0 if sys.version_info >= (3,9) else 1)"
if ($LASTEXITCODE -ne 0) { Die "Python 3.9+ required." }

# --- previous agent: stop it, keep its unsent buffer ------------------------------
# Only now, once the DSN, token and Python are known good, so a run that stops
# early never leaves the server with no agent at all.
Remove-LegacyInstall $DataDir

# --- venv + install (GPU autodetect) ---------------------------------------------
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
Say "Creating virtualenv at $Venv ..."
& $py.Source -m venv $Venv
$Pip = Join-Path $Venv 'Scripts\pip.exe'
& $Pip install --quiet --upgrade pip

if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
    Say "NVIDIA GPU detected — installing with GPU support (nvidia-ml-py)..."
    # Drop the deprecated `pynvml` distribution if an older install left it behind:
    # it owns the same pynvml.py that nvidia-ml-py ships, and it warns on every import.
    & $Pip uninstall --quiet --yes pynvml 2>$null
    & $Pip install --quiet "$ScriptDir[gpu]"
} else {
    Say "No NVIDIA GPU detected — installing core (CPU/RAM/DISK)..."
    & $Pip install --quiet "$ScriptDir"
}

# --- write config (back up any existing one) -------------------------------------
if (Test-Path $Config) {
    Say "Existing config found — backing up to $Config.bak"
    Copy-Item $Config "$Config.bak" -Force
}
@"
# callisto-jupyter configuration — generated by setup.ps1
# The token is the secret push credential (sent in the X-Callisto-Jupyter-Token
# header); keep this file private.
dsn = "$Dsn"
token = "$Token"
interval_seconds = 60
disk_path = "C:\\"
timeout_seconds = 10
"@ | Set-Content -Path $Config -Encoding UTF8
Ok "Config written to $Config"

# --- install + start service via NSSM --------------------------------------------
$nssm = Get-Command nssm -ErrorAction SilentlyContinue
if ($nssm) {
    Say "Installing service via NSSM..."
    & nssm install callisto-jupyter $Bin
    & nssm set callisto-jupyter AppDirectory $DataDir
    & nssm set callisto-jupyter Start SERVICE_AUTO_START
    & nssm set callisto-jupyter AppStdout (Join-Path $DataDir 'agent.log')
    & nssm set callisto-jupyter AppStderr (Join-Path $DataDir 'agent.err.log')
    & nssm start callisto-jupyter
    Ok "Service 'callisto-jupyter' installed and started."
    Write-Host "    Status: nssm status callisto-jupyter"
} else {
    Say "nssm not found on PATH — install + config done; finish the service step manually:"
    Write-Host "    Download nssm.exe from https://nssm.cc/download, put it on PATH, then:" -ForegroundColor Yellow
    Write-Host "    nssm install callisto-jupyter `"$Bin`""
    Write-Host "    nssm set callisto-jupyter AppDirectory `"$DataDir`""
    Write-Host "    nssm set callisto-jupyter Start SERVICE_AUTO_START"
    Write-Host "    nssm start callisto-jupyter"
    Write-Host "    (see deploy\windows-nssm.md for details)"
}

# --- verify ----------------------------------------------------------------------
Say "Verifying with one collect + push cycle..."
& $Bin --once
if ($LASTEXITCODE -eq 0) {
    Ok "callisto-jupyter verified."
} else {
    Die "Test cycle failed — check the DSN and network."
}
