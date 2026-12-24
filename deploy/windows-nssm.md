# Running callisto-jupyter as a Windows service (NSSM)

[NSSM](https://nssm.cc/) (the Non-Sucking Service Manager) runs any executable as
a Windows service with automatic restart and start-on-boot — no extra Python
dependency in the agent.

## 1. Install the agent

```powershell
py -m pip install "callisto-jupyter[gpu]"   # or without [gpu] on non-NVIDIA hosts
```

Find the interpreter that has it installed (used below):

```powershell
py -c "import sys; print(sys.executable)"
# e.g. C:\Users\you\AppData\Local\Programs\Python\Python312\python.exe
```

## 2. Configure

Create `C:\ProgramData\callisto-jupyter\config.toml` (the Windows default path):

```toml
dsn = "https://ingest.callistosignal.com/servers/REPLACE-ID"
token = "REPLACE-TOKEN"
interval_seconds = 60
disk_path = "C:\\"
```

(Or skip the file and set `CALLISTO_DSN` + `CALLISTO_TOKEN` as service env vars — see step 3.)

## 3. Install + start the service

```powershell
# Download nssm.exe from https://nssm.cc/download and put it on PATH.
nssm install callisto-jupyter "C:\path\to\python.exe" "-m" "callisto_jupyter"
nssm set callisto-jupyter AppDirectory "C:\ProgramData\callisto-jupyter"
nssm set callisto-jupyter Start SERVICE_AUTO_START
nssm set callisto-jupyter AppStdout "C:\ProgramData\callisto-jupyter\agent.log"
nssm set callisto-jupyter AppStderr "C:\ProgramData\callisto-jupyter\agent.err.log"

# Optional: configure via env instead of config.toml (space-separated KEY=VALUE pairs)
nssm set callisto-jupyter AppEnvironmentExtra CALLISTO_DSN=https://ingest.callistosignal.com/servers/REPLACE-ID CALLISTO_TOKEN=REPLACE-TOKEN

nssm start callisto-jupyter
```

## Manage

```powershell
nssm status  callisto-jupyter
nssm restart callisto-jupyter
nssm stop    callisto-jupyter
nssm remove  callisto-jupyter confirm
```

NSSM stops the service by terminating the process; the agent's interruptible
sleep means in-flight cycles end promptly. GPU metrics work on Windows NVIDIA
hosts (install the `[gpu]` extra); the `gpu` sample is omitted otherwise.
