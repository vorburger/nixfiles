# Monitoring

This repository provides two modular services for system telemetry and monitoring.

## Usage

- **Grafana**: <https://grafana.home.vorburger.ch> (protected by Passkey SSO via Tinyauth + Pocket ID; see [Auth](#auth)).
  Opening `/` navigates directly to the curated **Home** dashboard (`/d/homelab-home`).
- **Curated Dashboards** (in the `Homelab` folder, generated declaratively from `modules/services/_monitoring-dashboards.nix`):
  - **Home** (`/d/homelab-home`): Active problems & health strip (failed systemd units, firing alerts, ZFS pool health, max temp, critical & fixable CVEs), CPU, Memory, Network, Disk Throughput & IOPS (HDD vs SSD), and clean Disk Space Used (`/`, `/boot`, and `bardioc`).
  - **Processes & Disk I/O** (`/d/homelab-processes`): Top processes by disk write/read throughput, CPU, RSS memory, and open FDs.
  - **Temperatures & AMD GPU** (`/d/homelab-hardware`): All CPU, AMD GPU, NVMe, and SATA disk temperatures, all available `hwmon` fan speeds (GPU, laptop, NUC, motherboard), plus `nvtop`-style GPU busy %, VRAM usage, PPT power, clocks, and voltage.
  - **ZFS & Storage** (`/d/homelab-zfs`): `bardioc` pool health, capacity, ARC size & hit ratio, and SMART disk health summary.
  - **WireGuard** (`/d/homelab-wireguard`): Per-peer handshake age, cumulative bytes, and RX/TX bandwidth labeled with friendly `peer_name` values from `lib/homelab-network.nix`.
  - **CVE Security Report** (`/d/homelab-cve`): Daily scan age, scanner errors, active CVEs by severity & actionability over time, and per-target breakdown (`titan`, `ixo`, `vinea`, etc.).
- **Reference Dashboards** (in the `Reference` folder): Community dashboards Node Exporter Full (`1860`, revision `45`) and SMART Disk Monitoring (`20204`, revision `1`), kept for deep ad-hoc exploration.
- **Local endpoints on `titan`**:
  - Grafana: `http://127.0.0.1:3001` (non-default port to avoid colliding with the `enola2ui` dev server on `3000`).
  - Prometheus: `http://127.0.0.1:9092` (non-default port to avoid colliding with the Firestore Emulator UI on `9090` and Transmission on `9091`).

## Metrics Exporters (`services.metrics-exporter`)

Defined in `modules/services/metrics-exporter.nix`. Enabled by default on all hosts via `modules/hosts/_common.nix`. All exporters bind to `127.0.0.1`.

- **`node-exporter`** (`127.0.0.1:9100`): Host OS metrics with `systemd`, `processes`, and `textfile` collectors enabled by default (plus `hwmon`, `cpu`, `meminfo`, `diskstats`, `netdev`, `filesystem`, `zfs`).
  - Optional `enableDrm = true` (enabled on `titan`): Enables `--collector.drm` for AMD GPU busy % and VRAM metrics (`node_drm_*`).
  - `textfileDir` (default `/var/lib/prometheus-node-exporter/textfile`): Receives `.prom` files from batch jobs such as `services.cve-report`.
- **`smartctl-exporter`** (`127.0.0.1:9633`): S.M.A.R.T disk health, temperature, wear, and error metrics. Optionally set specific devices:

  ```nix
  services.metrics-exporter.smartctlDevices = [ "/dev/nvme0n1" ];
  ```

- **`process-exporter`** (`127.0.0.1:9256`, `enableProcess = true` on `titan`): Per-process CPU, RSS memory, open FDs, and disk read/write bytes grouped by executable (`{{.Comm}}`). Runs non-root with `CAP_DAC_READ_SEARCH` and `CAP_SYS_PTRACE` so `/proc/<pid>/io` is readable across all services.
- **`zfs-exporter`** (`127.0.0.1:9134`, `enableZfs` defaults to `config.services.zfs-extra.enable`): Pool health (`zfs_pool_health`), size, free, and allocated capacity.
- **`wireguard-exporter`** (`127.0.0.1:9586`, `enableWireguard` defaults to `config.services.wireguard.enable`): Per-peer handshake delay (`wireguard_latest_handshake_delay_seconds`) and RX/TX byte counters.
- **`cve-report` textfile integration** (`modules/services/cve-report.nix`): After each scan (including exit code `2` when vulnerabilities are found), `cve-findings-to-prom` atomically writes `cve-report.prom` with severity/actionability counts, per-target counts, patched/whitelisted totals, scanner errors, and scan timestamp. On boot/switch, `cve-report-prom-sync.service` syncs the existing `latest/findings.json` immediately.

## Monitoring Stack (`services.monitoring`)

Defined in `modules/services/monitoring.nix`. Enabled on `titan` via `modules/hosts/titan.nix`.

- **Prometheus**: Listens on `http://127.0.0.1:9092` (configurable via `services.monitoring.prometheusPort`) with a **`15s` scrape and evaluation interval** (matching Grafana's `timeInterval = "15s"` so `rate(...[$__rate_interval])` panels never show `"No data"`). Scrapes `node`, `smartctl`, and (when enabled) `process`, `zfs`, and `wireguard` exporters. WireGuard targets apply `metric_relabel_configs` generated from `lib/homelab-network.nix` to map `public_key` to `peer_name`.
- **Grafana**: Listens on `http://127.0.0.1:3001` (configurable via `services.monitoring.grafanaPort`), exposed via Caddy at `https://grafana.home.vorburger.ch` (`services.monitoring.hostName`). Provisioned declaratively with the `Prometheus` datasource (`uid: "prometheus"`), the `Homelab` folder (6 curated dashboards), and the `Reference` folder (community dashboards #1860 and #20204).

## Background

### Auth

Grafana uses Caddy's `(homelab_auth)` snippet (Tinyauth `forward_auth` + Pocket ID Passkey SSO) together with Grafana `[auth.proxy]` rather than native Pocket ID OIDC (`auth.generic_oauth`):

- Reuses the exact same Passkey SSO session as `vaish.home.vorburger.ch` and `hello.home.vorburger.ch` (see [sso.md](sso.md)) with zero manual Pocket ID OIDC client setup and zero additional `.age` secrets.
- Caddy strips client-supplied `Remote-*` headers inside `route { import homelab_auth ... }` and injects trusted `Remote-User`, `Remote-Email`, and `Remote-Name` headers.
- Grafana's `[auth.proxy]` only trusts `127.0.0.1, ::1`, auto-provisions the signed-in user as `Admin`, disables Grafana's login form, basic auth, and default initial `admin` user, and redirects sign-out to Tinyauth's `/logout`.
- Native Pocket ID OIDC remains an easy future option if multi-user OIDC group-to-role mapping or direct API/mobile OIDC flows are ever needed.

### Backups

Neither Prometheus TSDB (`/var/lib/prometheus2`) nor Grafana (`/var/lib/grafana`) is currently included in `services.backup` on `titan`. Prometheus configuration and Grafana datasources/dashboards are declaratively provisioned in Nix; revisit backups if stateful UI-created dashboards, UI-managed alerts, or long-term metrics retention become important.

## ToDo

- **Phase 2 — Declarative alerting & sovereign push notifications**:
  - Deploy self-hosted `ntfy-sh` at `https://ntfy.home.vorburger.ch` (LAN & WireGuard only, never exposed to the public internet, with `auth-default-access: deny-all` and Bearer token auth).
  - Enable Prometheus Alertmanager + `alertmanager-ntfy`, wire Alertmanager into Grafana for viewing/silencing, and add `promtool`-validated alert rules:
    - Failed systemd units (`>= 2m`), ZFS pool not `ONLINE`, SMART health failure, scrape target down.
    - Disk free space warning/critical (`< 15%` / `< 5%`) on `/`, `/boot`, and `bardioc` (including `/tmp` monitoring; see [tmp.md](tmp.md)).
    - Sustained high CPU, GPU, NVMe, and HDD temperatures (`>= 5m`).
    - Daily CVE report alerts (see [cve-report.md](cve-report.md)): scan staleness (`> 36h`), scanner errors, day-over-day increase in any Critical CVE, and day-over-day increase in High + `fixable_by_lock_update` CVEs.
  - Record the **Grafana Alerting vs. Prometheus Alertmanager** and **ntfy vs. Gotify vs. Pushover** decision matrices under `## Background`.
- Configure explicit `services.prometheus.exporters.smartctl.devices` where needed (and review other [NixOS Prometheus exporters](https://nixos.org/manual/nixos/stable/#module-services-prometheus-exporters)).
- Multi-host scraping: scrape `ixo` (and other hosts) over WireGuard (`10.25.75.x`).
- Grafana backup: add `services.backup.jobs.grafana` on `titan` if we start storing non-provisioned state (manual dashboards, users, or UI-managed alerts).
- Explore [perses.dev](https://perses.dev) (`services.perses` in `nixpkgs`) as a lightweight, Apache-2.0, Dashboards-as-Code alternative or complement to Grafana on top of the same Prometheus backend.
- Explore future AI-based "self-healing" of alerts (e.g., routing Alertmanager alerts into an automated diagnostic/remediation agent with safe guardrails and human-in-the-loop approval).
