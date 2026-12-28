# CLAUDE.md — callisto-jupyter

Python metrics agent (package `callisto_jupyter`, was `callisto-jupiter` until 2026-12-24) that
runs on monitored servers: collects CPU per core, RAM, disk, NVIDIA GPU, network, process counts
and Docker container metrics, and pushes them to the server's ingest DSN with store-and-forward
buffering. Python ≥ 3.9, `psutil` + `requests` (+ `nvidia-ml-py` for `[gpu]`). The repo is cloned
publicly by customers: never commit anything internal or secret. [README.md](README.md) is the
install and configuration guide.

## Push to `main` is a fleet deploy

Callisto provisions a new VM with `pip install git+https://github.com/papacandco/callisto-jupyter@main`
(callisto-scheduler `system/devops/roles/monitoring_agent`, `monitoring_agent_pip_spec`), and the
dashboard's setup guide clones `main`. **Every commit on `main` reaches the next server installed,
with no CI, no tag and no review gate in between.** Run the tests before committing, and keep
`main` installable on Python 3.9.

## Commands

```bash
python -m venv .venv && . .venv/bin/activate
pip install -e '.[dev]'              # add ,gpu for nvidia-ml-py
pytest tests/
pytest tests/test_collectors.py -k name
callisto-jupyter --once              # one collect + push cycle (needs a real dsn/token)
```

## Layout

| File | Role |
| --- | --- |
| `callisto_jupyter/collectors.py` | host samples: `cpu` (one per core, `labels.cpu`), `ram`, `disk`, `gpu`, `net_rx`/`net_tx`, `proc` |
| `callisto_jupyter/containers.py` | Docker Engine API over the unix socket (read-only GETs, stdlib only): `container_*` |
| `callisto_jupyter/client.py` | the push: `{"batch_id", "samples"}`, both token headers |
| `callisto_jupyter/buffer.py` | store-and-forward file buffer, bounded by age and count |
| `callisto_jupyter/agent.py`, `__main__.py` | the loop, `--once`, exit codes |
| `callisto_jupyter/config.py` | TOML + `CALLISTO_*` env, OS paths, old-path fallback |
| `deploy/` | systemd unit, launchd plist, example config, Windows NSSM notes |
| `setup.sh`, `setup.ps1` | one-command installers (also replace a `callisto-jupiter` install, `--uninstall`) |

## Contracts with callisto-ingest (silent when broken)

- **Metric names** must be in callisto-ingest `ServerMonitoringService::ACCEPTED_METRICS`.
  A new metric ships in ingest first: an unknown name is dropped on the ingest side and the agent
  still sees HTTP 200, so nothing tells you it is lost.
- **Sample shape:** `{"metric_name", "value", "unit", "labels", "collected_at"}`; units
  `percent`, `bytes_per_sec`, `count`. Percent metrics stay 0–100 (`container_cpu` is a share of
  the whole host, not of one core).
- **`batch_id` is derived from the content** so ingest stores a retried batch once. Keep it
  deterministic for the same samples.
- **Both headers:** the agent sends `X-Callisto-Jupyter-Token` and the old
  `X-Callisto-Jupiter-Token`; ingest accepts both for agents installed before the rename. Do not
  drop the old one while such agents may exist.
- The DSN (`https://ingest.callistosignal.com/servers/<id>`) and the token are minted per server
  by callisto-app; the README's "callisto-app ingest endpoint" means callisto-ingest.

## Rules that are easy to break

- **Never log or print the token**, and keep the config `root:callisto-jupyter 0640` in the
  installers (never `644`).
- **Configuration errors exit 78** (`EX_CONFIG`); the systemd unit's `RestartPreventExitStatus=78`
  relies on it to stop instead of crashlooping.
- **Docker is optional and read-only:** no POST to the Engine API; `docker_socket = ""` or
  `--no-docker` turns it off; joining the `docker` group is root-equivalent, which the README says.
- **`--once` succeeds when any batch was accepted** (`2ae3f6a`); keep that for the installers'
  verification cycle.
- **Installers are idempotent** and also migrate a `callisto-jupiter` install (service, venv,
  state, account, buffer). A change there needs a re-run on a box with the old agent.
