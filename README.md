# callisto-jupyter

Server-monitoring metrics exporter for the Callisto platform. A small Python
daemon that collects **CPU / RAM / DISK / GPU** utilization (as percentages) and
pushes them to a per-server **ingest DSN** minted by callisto-app and served by
callisto-ingest. Those samples
feed the client-defined alert rules (`CPU > 10%`, …) evaluated by
callisto-scheduler.

**Renamed from callisto-jupiter.** Running `setup.sh` (or `setup.ps1`) on a server
that still has the old agent replaces it: the old service, venv, state directory,
service account and config are removed, and its unsent metric buffer is carried
over. Until then the old agent keeps working: ingest accepts both the
`X-Callisto-Jupyter-Token` header and the old `X-Callisto-Jupiter-Token`, and
this agent sends both. A config left at the old path (`/etc/callisto-jupiter/…`)
is read when the new one does not exist.

## How it fits together

```
callisto-jupyter (this agent)  ──POST samples──▶  callisto-ingest
        on each monitored host                    https://ingest.callistosignal.com/servers/<id>
        (token in X-Callisto-Jupyter-Token)               │ stores server_monitoring_data
                                                          ▼
                                                   callisto-scheduler cron
                                                   evaluates alert rules → notify
```

Each push is `POST {"batch_id": "<uuid>", "samples": [{"metric_name": "cpu", "value": 23.4, "unit": "percent", "labels": {"cpu": "0"}, "collected_at": "..."}, ...]}`.
`batch_id` is derived from the samples themselves, so a batch sent again (a slow
answer, a retry from the buffer) carries the same id and ingest stores it once.
Resource names are `cpu`, `ram`, `disk`, `gpu`. CPU is reported **per logical
core** — one `cpu` sample per core, tagged `labels: {"cpu": "<index>"}`, all
sharing one `collected_at`; consumers average across cores for the overall
percentage. `ram`/`disk`/`gpu` are single, unlabelled samples. The `gpu` sample
is omitted on hosts without an NVIDIA GPU/driver.

The agent also emits per-interface network throughput (`net_rx`/`net_tx`,
`unit: "bytes_per_sec"`, `labels: {"iface": "<name>"}`, loopback excluded) and
process-status counts (`proc`, `unit: "count"`, `labels: {"status": "<state>"}`,
states `running`/`sleeping`/`idle`/`stopped`/`zombie`/`other`). Network rates are
deltas between scrapes, so the very first scrape after start emits no `net_*`
samples.

On a Docker host it also reports **container metrics**, read from the Docker
Engine API on `/var/run/docker.sock` (standard library only, read-only GETs):

| metric | unit | labels | meaning |
|---|---|---|---|
| `container_cpu` | `percent` | `{"container": "<name>"}` | share of the **whole host's** CPU (0–100, same scale as `cpu`; `docker stats` would show one busy core on a 10-core host as 100%, this shows 10%) |
| `container_ram` | `percent` | `{"container": "<name>"}` | memory used against the container's limit (the host's RAM when unlimited), page cache excluded — `docker stats`' MEM % |
| `container_net_rx` / `container_net_tx` | `bytes_per_sec` | `{"container": "<name>"}` | throughput summed over the container's interfaces (absent under `network_mode: host`) |
| `container_count` | `count` | `{"state": "<state>"}` | containers per state (`running`, `exited`, `paused`, …), stopped ones included |

Per-container samples cover up to 100 running containers. CPU and network are
deltas, so a container's first scrape emits only `container_ram`. Hosts without
Docker emit none of these; set `docker_socket = ""` to turn them off.

## Reliability (store-and-forward)

If a push fails (network blip, ingest restart), the agent does **not** drop the
samples: it writes them to a local buffer file and resends them on later cycles,
draining the backlog `flush_batch_size` samples per request. The buffer survives
agent restarts and reboots, and is bounded by `buffer_max_age_seconds` and
`buffer_max_samples` so it can't grow without limit or replay very stale data.
The default buffer path is OS-conventional (`/var/lib/callisto-jupyter/buffer.json`
on Linux); set `buffer_path = ""` for in-memory-only behaviour.

## Install

### Quick (one command)

From the cloned repo, the bundled installer does everything below — venv, config,
service, and a verification cycle — in one shot. Pass the per-server DSN and
token from the server's page in Callisto (it also accepts `CALLISTO_DSN` /
`CALLISTO_TOKEN`, or prompts):

```bash
git clone https://github.com/papacandco/callisto-jupyter
cd callisto-jupyter
sudo ./setup.sh "https://ingest.callistosignal.com/servers/<id>" "<token>"   # Linux / macOS
```

On Windows, run the PowerShell companion from an elevated prompt:

```powershell
.\setup.ps1 "https://ingest.callistosignal.com/servers/<id>" "<token>"
```

`setup.sh` auto-detects Linux vs macOS, adds NVIDIA GPU support when `nvidia-smi`
is present, writes the config to the OS-conventional path, installs + starts the
service, and runs one collect+push cycle to confirm it works. Re-running is safe.
To remove it again, `sudo ./setup.sh --uninstall` — see [Uninstall](#uninstall).

### Manual

Prefer the steps yourself? Install into a dedicated virtualenv at a fixed path
(robust across distros — avoids PEP 668 "externally-managed-environment" errors
and gives the service a known binary path). Requires Python 3.9+.

```bash
git clone https://github.com/papacandco/callisto-jupyter
cd callisto-jupyter
sudo python3 -m venv /opt/callisto-jupyter
sudo /opt/callisto-jupyter/bin/pip install .          # core (CPU/RAM/DISK)
sudo /opt/callisto-jupyter/bin/pip install '.[gpu]'   # add NVIDIA GPU support (nvidia-ml-py)
```

`pip` installs the `callisto_jupyter` package into the venv and creates the
`callisto-jupyter` executable at `/opt/callisto-jupyter/bin/callisto-jupyter`
— that's the path the systemd unit / launchd plist run. You do not copy the
Python code anywhere by hand.

## Configure

Copy the example config and fill in the DSN and token from the server's page in
Callisto (server-monitoring → show). Put it at the OS-conventional path (or
override with `CALLISTO_CONFIG` / env vars):

| OS | Default config path |
|---|---|
| Linux | `/etc/callisto-jupyter/config.toml` |
| macOS | `/Library/Application Support/callisto-jupyter/config.toml` |
| Windows | `%PROGRAMDATA%\callisto-jupyter\config.toml` |

```bash
# Linux example
sudo mkdir -p /etc/callisto-jupyter
sudo cp deploy/config.example.toml /etc/callisto-jupyter/config.toml
sudo nano /etc/callisto-jupyter/config.toml      # set dsn = "https://ingest.callistosignal.com/servers/<id>" and token = "<token>"
```

Settings (file keys / env overrides):

| Key | Env | Default | Meaning |
|---|---|---|---|
| `dsn` | `CALLISTO_DSN` | — (required) | per-server ingest DSN |
| `token` | `CALLISTO_TOKEN` | — (required) | push credential, sent in `X-Callisto-Jupyter-Token` |
| `interval_seconds` | `CALLISTO_INTERVAL` | `60` | collect/push cadence |
| `disk_path` | `CALLISTO_DISK_PATH` | `/` (Unix), `C:\` (Windows) | filesystem reported as `disk` |
| `timeout_seconds` | `CALLISTO_TIMEOUT` | `10` | per-request HTTP timeout |
| `buffer_path` | `CALLISTO_BUFFER_PATH` | OS state path | store-and-forward buffer file; empty = in-memory only |
| `buffer_max_age_seconds` | `CALLISTO_BUFFER_MAX_AGE` | `3600` | drop buffered samples older than this |
| `buffer_max_samples` | `CALLISTO_BUFFER_MAX_SAMPLES` | `10000` | max buffered samples (oldest dropped first) |
| `flush_batch_size` | `CALLISTO_FLUSH_BATCH` | `500` | samples per HTTP request when draining the buffer |
| `docker_socket` | `CALLISTO_DOCKER_SOCKET` | `/var/run/docker.sock` (Unix), empty (Windows) | Docker Engine socket for container metrics; empty = off |
| _config file_ | `CALLISTO_CONFIG` | OS path above | full path to the config file |

## Run

Use the venv's executable (`/opt/callisto-jupyter/bin/callisto-jupyter`), or
activate the venv / put it on PATH:

```bash
/opt/callisto-jupyter/bin/callisto-jupyter            # daemon loop
/opt/callisto-jupyter/bin/callisto-jupyter --once     # one collect+push cycle (handy for testing)
```

The agent itself is the same plain process on every OS. Run it under your
platform's service manager:

### Linux — systemd

```bash
# The unit runs as a dedicated unprivileged account; setup.sh creates it for you.
sudo useradd --system --no-create-home --home-dir /var/lib/callisto-jupyter \
    --shell /usr/sbin/nologin callisto-jupyter
sudo cp deploy/callisto-jupyter.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now callisto-jupyter
journalctl -u callisto-jupyter -f
```

**File ownership matters.** The service runs as `callisto-jupyter`, so anything
root writes for it must be group-readable by that account:

```bash
sudo chown root:callisto-jupyter /etc/callisto-jupyter/config.toml
sudo chmod 640 /etc/callisto-jupyter/config.toml      # secret from other users,
                                                      # readable by the service
sudo chown -R callisto-jupyter:callisto-jupyter /var/lib/callisto-jupyter
```

A root-owned `0600` config is the classic failure here: the agent exits with
`configuration error: cannot read config file …: Permission denied` on every
start. Never fix that with `chmod 644` — that publishes your push token to every
user on the box. Fix the group instead.

The unit sets `StateDirectory=callisto-jupyter`, giving the service a writable
`/var/lib/callisto-jupyter` (owned by `User=`) for the store-and-forward buffer
even under `ProtectSystem=strict`. The agent honors the resulting
`$STATE_DIRECTORY`, so the buffer persists across restarts out of the box. Note
that `StateDirectory=` only sets ownership on a directory systemd creates — if a
root `--once` run created it first, chown it as above.

**Docker.** The Docker socket only opens for root and the `docker` group, so
where Docker is installed `setup.sh` adds `callisto-jupyter` to `docker`. That
membership is root-equivalent on the host (anyone who can talk to the daemon can
start a privileged container), even though the agent only reads. To refuse it,
install with `--no-docker`, which also writes `docker_socket = ""`. By hand:
`sudo usermod -aG docker callisto-jupyter && sudo systemctl restart callisto-jupyter`.
Without the group the agent logs `docker metrics unavailable … Permission denied`
once and carries on with host metrics.

Configuration errors exit `78` (`EX_CONFIG`) and the unit sets
`RestartPreventExitStatus=78`, so a bad config stops the service with one clear
journal entry instead of crashlooping every `RestartSec` indefinitely. After
fixing the config, `sudo systemctl start callisto-jupyter`.

### macOS — launchd

```bash
sudo cp deploy/com.callistosignal.jupyter.plist /Library/LaunchDaemons/
sudo chown root:wheel /Library/LaunchDaemons/com.callistosignal.jupyter.plist
# Modern API (macOS 10.11+). `launchctl load` is deprecated and fails with a
# "try launchctl bootstrap" hint.
sudo launchctl bootout system/com.callistosignal.jupyter 2>/dev/null  # if already loaded (avoids "Bootstrap failed: 5")
sudo launchctl bootstrap system /Library/LaunchDaemons/com.callistosignal.jupyter.plist
sudo launchctl kickstart -k system/com.callistosignal.jupyter   # start now
# logs: /var/log/callisto-jupyter.log
# stop/remove: sudo launchctl bootout system/com.callistosignal.jupyter
```

(Adjust the binary path in the plist if the venv lives elsewhere.)

### Windows — NSSM

See [deploy/windows-nssm.md](deploy/windows-nssm.md) — installs the agent as an
auto-start Windows service via NSSM.

## Uninstall

```bash
sudo ./setup.sh --uninstall                 # remove everything, config included
sudo ./setup.sh --uninstall --keep-config   # leave /etc/callisto-jupyter/config.toml
```

```powershell
.\setup.ps1 -Uninstall          # add -KeepConfig to leave the config behind
```

It stops and removes the service (systemd unit, launchd daemon, or NSSM service),
deletes the venv at `/opt/callisto-jupyter`, the state directory
`/var/lib/callisto-jupyter` (including the `/var/lib/private/…` copy older
`DynamicUser` installs left behind), and the `callisto-jupyter` system account.

The config goes too, because it holds the push token — `--keep-config` keeps it,
in which case delete it yourself once the server is decommissioned. Anything else
you put in the config directory is left alone, and the directory itself is only
removed if that emptied it. On macOS the logs under `/var/log/callisto-jupyter*.log`
are left in place.

**Rotate the server's token in Callisto afterwards** if the box is being
decommissioned or handed to someone else — uninstalling doesn't invalidate it.

## Develop

```bash
python -m venv .venv && . .venv/bin/activate
pip install -e '.[dev,gpu]'
pytest
```
