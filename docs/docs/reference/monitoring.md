# Monitoring

This repository provides modular services for system telemetry, monitoring, and alerting.

## Usage

- **Grafana**: <https://grafana.home.vorburger.ch> (protected by Passkey SSO via Tinyauth + Pocket ID; see [Auth](#auth)).
  Opening `/` navigates directly to the curated **Home** dashboard (`/d/home`).
- **Curated Dashboards** (in the `Infrastructure` folder, generated declaratively from `modules/services/_monitoring-dashboards.nix`):
  - **Home** (`/d/home`): Active problems & health strip (firing alerts linking to `/d/alerts`, ZFS pool health, max disk used, max temp, fixable & critical CVEs), CPU, Memory (separating `ZFS ARC` from `Used`, with dashed unfilled `Total` line), Network (`TX (-) / RX (+)`), Disk Throughput & IOPS (HDD vs SSD, `Write (-) / Read (+)`), clean Disk Space Used (`/`, `/boot`, and `bardioc`), and **Uptime & Availability** (current uptime, last boot, reboot count, powered-on percentage, sawtooth uptime timeseries, and powered-on state timeline).
  - **Alerts** (`/d/alerts`): KPI summary strip (firing, critical firing, warning firing, pending alerts, active silences, and notifications sent in the last 24h), tall (`h = 12`) full-width **Active Alerts** (`alertlist`) panel with expanded instance labels, rule annotations, and per-alert drill-down links, stacked **Firing & Pending Alerts Over Time**, **Alertmanager Notifications Over Time** (webhook sent/failed counts), **Alerts Fired in Time Range** history table (status, last started, last seen firing, and firing duration), and **Alert State Timeline** (`state-timeline`) at the end showing pending/firing/resolved episodes per alert with cleaned-up labels. `ntfy` links live exclusively inside panels on this dashboard (**Notifications Sent (24h)** and **Active Alerts**), falling back to `/alerting/list` when `ntfy` is disabled.
  - **Systemd** (`/d/systemd`): System state (`RUNNING`/`DEGRADED`), failed/active/transitioning unit counts, compact (`h = 5`) **Failed Systemd Units** table (combining a `2m` `max_over_time` anti-flapping window with persistent `systemd_unit_failed` tracking across `nh os switch`), unit state counts over time, a **Per-Service Resources (cgroup v2 & systemd)** section with CPU usage, working-set memory, cgroup v2 disk write/read (`io.stat`), network RX/TX (`systemd_exporter` IP accounting), I/O pressure (PSI wait), rolling 24h restart counts, and a unified **Per-Service Resource Snapshot** table sorted by memory, plus a **Systemd Timers** section (**Scheduled Timers Overview** table grouped per host with `Healthy`/`Failed`/`Inactive`/`Running`/`Retrying` status, live **Running For** elapsed duration while actively executing, last run, next run, and human-readable last duration across all loaded timers, paired with **Timer Run Duration Trend** and **Timer Runs Started Over Time**). (The always-empty **Activating & Deactivating Units** table was removed; Grafana panels use fixed `gridPos.h` heights so **Failed Systemd Units** is kept compact at `h = 5`.)
  - **Processes & Disk I/O** (`/d/processes`): Top processes by disk write/read throughput (excluding `systemd` / PID 1 to avoid `/proc/1/io` child-reaping spikes while keeping `systemd-journal` visible), CPU, RSS memory, and open FDs.
  - **Temperatures & AMD GPU** (`/d/hardware`): Simplified CPU temperatures (`Package` and `Core Avg`), AMD GPU, NVMe, and SATA disk temperatures, all available `hwmon` fan speeds (GPU, laptop, NUC, motherboard; AMD GPUs report `0 RPM` at idle due to Zero-RPM mode), plus `nvtop`-style GPU/Memory/VCN busy %, GPU VRAM/KFD/GTT usage (dedicated VRAM vs. total cap, ROCm/KFD subset, and host-RAM GTT spillover), PPT power, clocks, voltage, and active ROCm/KFD compute processes & hardware queues.
  - **ZFS & Storage** (`/d/zfs`): `bardioc` pool health, capacity, ARC size & hit ratio, expanded SMART disk health summary (status, temp, power-on days, NVMe wear/spare/critical warning, media errors, reallocated/pending/offline-uncorrectable sectors, self-test errors), per-vdev `READ`/`WRITE`/`CKSUM` errors table, last scrub age, **ZFS Encryption & Mount Status** table (encryption-root key unlock state and declared dataset mount state), and an **Offsite Backups (Google Drive / Restic)** row with age/size/failure stats, per-repo status table (human-readable last duration), stored vs. logical repository size over time, data added per run, and **Offsite Backup Duration Over Time**.
  - **WireGuard** (`/d/wireguard`): Per-peer handshake age, cumulative bytes, and RX/TX bandwidth labeled with friendly `peer_name` values from `lib/network.nix`.
  - **CVE Security Report** (`/d/cve`): Daily scan age, scanner errors, deduplicated userspace vs. kernel critical counts (with direct links to GitHub Code Scanning), fixable/patched counts, active userspace CVEs by severity & actionability over time, a compact **Vulnerabilities by Target** table (`sum by (target)` filtered by **Target Group**, defaulting to NixOS hosts, sorted by Critical then High), and a filterable **Active Vulnerabilities** table powered by Grafana Infinity (`cve-report-api`) with descriptions, CVSS, fixed versions, affected targets, and clickable NVD/OSV, NixOS Security Tracker, and live GitHub Nixpkgs PR search links. Top-bar filters cover **Scope**, **Severity**, **Actionability**, **Target Group**, and **Search**.
  - **Prometheus** (`/d/prometheus`): TSDB block size vs. the 30 GB retention cap, WAL and head chunk storage footprint, active head series, sample ingest rate, compaction/WAL error counts, and per-target scrape duration and sample counts.
- **Reference Dashboards** (in the `Reference` folder): Community dashboards Node Exporter Full (`1860`, revision `45`) and SMART Disk Monitoring (`20204`, revision `1`), kept for deep ad-hoc exploration.
- **ntfy**: <https://ntfy.home.vorburger.ch> (LAN and WireGuard only — never exposed to the public internet; token-authenticated with `auth-default-access: deny-all`).
- **Grafito Logs**: <https://logs.home.vorburger.ch> (read-only `systemd-journal` viewer behind Caddy Passkey SSO; see [logs.md](logs.md)). Linked via 1-click Data Links from `/d/systemd` (**Failed Systemd Units**, **Per-Service Resource Snapshot**, **Scheduled Timers Overview**) and `/d/zfs` (**Offsite Backup Repositories**).
- **Local endpoints on `titan`**:
  - Grafana: `http://127.0.0.1:3001` (non-default port to avoid colliding with the `enola2ui` dev server on `3000`).
  - Grafito: `http://127.0.0.1:3111`.
  - `grafana-image-renderer`: `http://127.0.0.1:8081`.
  - Prometheus: `http://127.0.0.1:9092` (non-default port to avoid colliding with the Firestore Emulator UI on `9090` and Transmission on `9091`).
  - Alertmanager: `http://127.0.0.1:9093`.
  - `alertmanager-ntfy`: `http://127.0.0.1:8000`.
  - `ntfy-sh`: `http://127.0.0.1:2586`.

## Metrics Exporters (`services.metrics-exporter`)

Defined in `modules/services/metrics-exporter.nix`. Enabled by default on all hosts via `modules/hosts/_common.nix`. All exporters bind to `127.0.0.1` by default.

- **WireGuard-only remote scraping (`exposeOverWireguard` / `listenAddress`)**: Set `services.metrics-exporter.exposeOverWireguard = true;` on client hosts that should be scraped remotely (enabled on `ixo`). Every enabled exporter binds strictly to that host's `wireguardIpv4` from `lib/network.nix` (`10.25.75.2` on `ixo`), never `0.0.0.0` or LAN/WiFi interfaces, with `openFirewall = false` and no exporter ports in `networking.firewall.allowedTCPPorts`. Only `wg0` is trusted on WireGuard clients (dropping probes on café/hotel WiFi), and `titan`'s `nixos-wg-fwd` chain drops transit traffic from untrusted WireGuard peers. All exposed exporter units declare `after` and `wants = [ "wireguard-<iface>.service" ]` so `wg0`'s address exists before `bind()` even when booting offline. Override `services.metrics-exporter.listenAddress` only if a non-default address is needed.

- **`node-exporter`** (`127.0.0.1:9100`): Host OS metrics with `systemd`, `processes`, and `textfile` collectors enabled by default (plus `hwmon`, `cpu`, `meminfo`, `diskstats`, `netdev`, `filesystem`, `zfs`).
  - Optional `enableDrm = true` (enabled on `titan`): Enables `--collector.drm` for AMD GPU busy %, VRAM, and GTT metrics (`node_drm_*`), and also enables the companion `prometheus-amdgpu-extra` textfile collector described below.
- **`prometheus-amdgpu-extra`** (`enableDrm = true`, enabled on `titan`): Runs `prometheus-amdgpu-extra.service` (as static system user `amdgpu-extra` in group `prometheus-textfile`, no network access via `RestrictAddressFamilies = "none"`, `PrivateDevices = true`) polling read-only sysfs every 15s and atomically writing `amdgpu-extra.prom` to `textfileDir`. Exports:
  - `amdgpu_memory_busy_percent{card}` and `amdgpu_vcn_busy_percent{card}` from `/sys/class/drm/card*/device/{mem_busy_percent,vcn_busy_percent}`
  - `amdgpu_kfd_vram_used_bytes` (sum of `vram_*` across active numeric PIDs under `/sys/class/kfd/kfd/proc/`)
  - `amdgpu_kfd_processes` (count of active numeric PID directories under `/sys/class/kfd/kfd/proc/`)
  - `amdgpu_kfd_queues` (total count of open hardware queues across `/sys/class/kfd/kfd/proc/<pid>/queues/`)
  - `amdgpu_extra_last_scrape_timestamp_seconds`
    When no ROCm process is active (or `/sys/class/kfd/kfd/proc/` is absent/empty), the KFD gauges emit `0` rather than disappearing so Grafana panels render `0` instead of `No data`.
  - `textfileDir` (default `/var/lib/prometheus-node-exporter/textfile`): Receives `.prom` files from batch jobs and collectors (such as `services.cve-report` and `systemd-unit-health`). Owned by `root:prometheus-textfile` with sticky bit mode `1775` so each collector can atomically replace its own `.prom` file without overwriting others.
- **`systemd-unit-health`** (`enableSystemdUnitHealth = true` by default on all hosts): Runs `prometheus-systemd-unit-health.service` (as static system user `systemd-unit-health` in group `prometheus-textfile`) polling systemd every 15s and atomically writing `systemd-unit-health.prom` (`systemd_unit_failed`, `systemd_unit_failed_count`, `systemd_timer_unit_healthy`, `systemd_timer_last_trigger_timestamp_seconds`, `systemd_timer_next_elapse_timestamp_seconds`, `systemd_timer_last_duration_seconds`, `systemd_timer_running_duration_seconds`, `systemd_unit_health_last_scrape_timestamp_seconds`) to `textfileDir`. Tracks failed service invocations by `InvocationID` and detects `failed -> inactive` resets via `StateChangeTimestampMonotonic > InactiveEnterTimestampMonotonic`, preserving failed state across NixOS `switch-to-configuration` (`systemd.reset_failed()`) and long timer reruns until the unit genuinely succeeds (`active` or new `inactive` invocation) or is unloaded/removed. It also detects silent dependency-skipped units (`result 'dependency'`, which systemd leaves `inactive/dead` with `Result=success` instead of `failed`): active timers whose latest trigger in the current boot never ran their target service, and enabled boot services (`WantedBy=multi-user.target` / `graphical.target`) that never started while a hard dependency (`Requires`/`BindsTo`/`Requisite`) is not active. Dependency skips are not persisted in `state.json` so they clear immediately once dependencies recover and the units start. It also cross-references loaded `.timer` units against their target services for schedule (including monotonic `NextElapseUSecMonotonic` timers converted to wall-clock time), 5-state health (`0 = failed`, `1 = healthy`, `2 = inactive`, `3 = running`, `4 = retrying after failure`), live elapsed runtime (`systemd_timer_running_duration_seconds`, distinguishing actively running services from `RemainAfterExit=yes` idle `active/exited` units), and last-run duration tracking (persisted in v2 `state.json` so durations remain visible while a new run is in progress; backward-compatible with legacy v1 state files) on `/d/systemd`.
- **`smartctl-exporter`** (`127.0.0.1:9633`): S.M.A.R.T disk health, temperature, wear, and error metrics. Optionally set specific devices:

  ```nix
  services.metrics-exporter.smartctlDevices = [ "/dev/nvme0n1" ];
  ```

- **`process-exporter`** (`127.0.0.1:9256`, `enableProcess = true` by default on all hosts): Per-process CPU, RSS memory, open FDs, and disk read/write bytes grouped by executable (`{{.Comm}}`). Runs non-root with `CAP_DAC_READ_SEARCH` and `CAP_SYS_PTRACE` so `/proc/<pid>/io` is readable across all services, and passes `-threads=false` to keep active series cardinality low.
- **`systemd-exporter`** (`127.0.0.1:9558`, `enableSystemd = true` by default on all hosts): Exports per-service IP ingress/egress traffic (`--systemd.collector.enable-ip-accounting`), restart counts (`--systemd.collector.enable-restart-count`), and timer metrics, scoped to `--systemd.collector.unit-include=.+\.(service|timer)`.
- **`cadvisor`** (`127.0.0.1:9280`, `enableCadvisor = true`, `cadvisorPort = 9280` avoiding `8080` used by `services.hello`): Exports cgroup v2 per-service CPU, working-set memory, swap, block-layer disk I/O (`io.stat`), OOM events, and Pressure Stall Information (PSI). Trimmed with `--enable_metrics=cpu,memory,diskIO,oom_event,pressure`, `--housekeeping_interval=15s`, `--max_housekeeping_interval=30s`, `--store_container_labels=false`, and `--raw_cgroup_prefix_whitelist=/system.slice`, plus Prometheus `metric_relabel_configs` keeping only `/system.slice/*.service` and extracting the `unit` label to avoid transient `user.slice` / UUID scope cardinality bloat. Note the OpenZFS `io.stat` caveat: `container_fs_reads_bytes_total` tracks both `ext4`/NVMe and synchronous OpenZFS reads accurately, whereas async OpenZFS writes flush via kernel `txg_sync` threads in the root cgroup and report `0` in `io.stat` (use **Processes & Disk I/O** for ZFS writes and **I/O Pressure (PSI Wait)** for ZFS stall visibility).
- **`zfs-exporter`** (`127.0.0.1:9134`, `enableZfs` defaults to `config.services.zfs-extra.enable`): Pool health (`zfs_pool_health`), read-only state (`zfs_pool_readonly`), size, free, and allocated capacity.
- **`prometheus-zfs-status`** (`enableZfs`): Runs `prometheus-zfs-status.service` (as static system user `zfs-status` in group `prometheus-textfile`, `DeviceAllow = [ "/dev/zfs rw" ]`) polling `zpool status -j --json-int` and `zfs list -Ho name,encryption,keystatus,keylocation,mounted -t filesystem` every 60s and atomically writing `zfs-status.prom` (`zfs_pool_error_count`, `zfs_vdev_errors`, `zfs_vdev_state`, `zfs_pool_scrub_in_progress`, `zfs_pool_scrub_errors`, `zfs_pool_scrub_end_timestamp_seconds`, `zfs_dataset_key_loaded`, `zfs_dataset_mounted`, and `zfs_status_last_scrape_timestamp_seconds`) to `textfileDir`. Declared `fsType = "zfs"` datasets from `config.fileSystems` are passed via `--expected-mounted` so unmounted or missing datasets report `0`.
- **`wireguard-exporter`** (`127.0.0.1:9586`, `enableWireguard` defaults to `config.services.wireguard.enable`): Per-peer handshake delay (`wireguard_latest_handshake_delay_seconds`) and RX/TX byte counters.
- **`cve-report` textfile integration** (`modules/services/cve-report.nix`): After each scan (including exit code `2` when vulnerabilities are found), `cve-findings-to-prom` atomically writes `cve-report.prom` with cross-channel deduplicated (unique `(vuln_id, package)`) counts split by `scope="userspace"` vs. `scope="kernel"` (`linux`), per-target counts labeled with `target_kind` (`host`/`flake`/`package`/`devShell`), patched/whitelisted totals, scanner errors, and scan timestamp. On boot/switch, `cve-report-prom-sync.service` syncs the existing `latest/findings.json` immediately. Alongside Prometheus metrics, `cve-report-api.service` serves enriched CVE JSON on `http://127.0.0.1:9199` for Grafana's `yesoreyeram-infinity-datasource` plugin (`uid: "infinity"`).

## Monitoring Stack (`services.monitoring`)

Defined in `modules/services/monitoring.nix`. Enabled on `titan` via `modules/hosts/titan.nix`.

- **Prometheus**: Listens on `http://127.0.0.1:9092` (configurable via `services.monitoring.prometheusPort`) with a **`15s` scrape and evaluation interval** (matching Grafana's `timeInterval = "15s"` so `rate(...[$__rate_interval])` panels never show `"No data"`), bounded to **`1y` / `30GB`** persisted TSDB blocks (`services.monitoring.prometheusRetentionTime` and `services.monitoring.prometheusRetentionSize`). Runs with `enableReload = true` and mounts alert rules at the stable path `/etc/prometheus/rules/alerts.yaml` (with `systemd.services.prometheus-config-reload.restartTriggers` set to the rules derivation and `checkConfig = false`, keeping full `promtool check config --syntax-only` and `promtool check rules` validation in `checks.prometheus-alerts`), so `nh os switch` triggers in-place `SIGHUP` reloads without changing Prometheus's `GroupKey(file, name)` or dropping active alert state. Also sets `--rules.alert.for-grace-period=1m` so full restarts (reboots, upgrades, flag changes) restore `ALERTS_FOR_STATE` for every rule (`for >= 2m`) instead of skipping rules below Prometheus's `10m` default (which otherwise resets firing alerts to `Pending` past Alertmanager's `4m` `ValidUntil` window and flaps `RESOLVED` -> `FIRING`). Scrapes `prometheus` and `alertmanager` alongside `node`, `smartctl`, and (when enabled) `process`, `systemd`, `cadvisor`, `zfs`, and `wireguard` exporters. Remote hosts are declared via `services.monitoring.remoteHosts.<name>` (defaulting to each host's `wireguardIpv4` in `lib/network.nix`, keeping `titan`'s local `127.0.0.1:*` targets unlabeled to preserve existing TSDB history). On `titan`, `remoteHosts.ixo.ephemeral = true;` scrapes `ixo` over WireGuard (`10.25.75.2`) across `node`, `smartctl`, `process`, `systemd`, `cadvisor`, and `wireguard` (skipping `zfs`) with `host="ixo"` and `ephemeral="true"`, so `ScrapeTargetDown` ignores `ixo` when asleep/offline while all other alerts remain active and display `ixo` via `{{ or $labels.host $labels.instance }}`. The `cadvisor` job applies `metric_relabel_configs` to retain only `/system.slice/*.service` cgroups and extract the `unit` label, and WireGuard targets apply `metric_relabel_configs` generated from `lib/network.nix` to map `public_key` to `peer_name`.
- **Alert Rules** (`modules/services/_monitoring-alerts.nix`): Six declarative rule groups (`infrastructure`, `smart`, `temperatures`, `cve-report`, `prometheus-tsdb`, and `backup-offsite`), validated and unit-tested at build time via `checks.prometheus-alerts` (`promtool check rules` and `promtool test rules`). Every rule sets Grafana `__dashboardUid__` and `__panelId__` annotations for drill-down links in Grafana and `ntfy`. `infrastructure` includes early-warning ZFS rules (`ZfsPoolUnhealthy`, `ZfsPoolNotImported`, `ZfsDatasetKeyLocked`, `ZfsDatasetNotMounted`, `ZfsPoolReadOnly`, `ZfsPoolDataErrors`, `ZfsVdevErrors`, `ZfsScrubErrors`, `ZfsScrubStale`), `smart` monitors overall health plus `Reallocated_Sector_Ct`, `Current_Pending_Sector`, `Offline_Uncorrectable`, NVMe critical warnings/media errors/spare/wear, and `smartctl_device_self_test_log_error_count`, and `backup-offsite` alerts on stale/failed offsite backups and integrity checks (`BackupOffsiteStale`, `BackupOffsiteFailed`, `BackupOffsiteCheckStale`, `BackupOffsiteCheckFailed`). `SystemdUnitFailed` combines `node_systemd_unit_state{state="failed"}` and `systemd_unit_failed` normalized by `{instance, job, name}` (so Alertmanager fingerprints remain stable across `nh os switch`) and sets `keep_firing_for = "2m"` (paired with a `2m` `max_over_time` + `systemd_unit_failed` query on the **Systemd** dashboard's `/d/systemd` **Failed Units** stat and **Failed Systemd Units** table) so failing timer-triggered or restarting services do not flap during brief `activating`/`deactivating` transitions or after `switch-to-configuration` resets. `SystemdServiceCrashLooping` complements it by monitoring `systemd_service_restart_total` (from `systemd_exporter`) across all `.service` units on all hosts (`>= 3` restarts in `15m`, `for = "2m"`, `keep_firing_for = "2m"`, linking to `/d/systemd` panel `18`) to catch crash-looping services whose restart cycle exceeds systemd's default `StartLimitIntervalSec` and therefore stay cycling in `activating` without ever remaining in `state="failed"`.
- **Alertmanager**: Listens on `http://127.0.0.1:9093` (`services.monitoring.alertmanagerPort`), validated by `amtool check-config`. Routes alerts to `alertmanager-ntfy` once `secrets/encrypted/alertmanager-ntfy.age` is provisioned (otherwise falls back cleanly to the `null` receiver while still exposing firing alerts in Grafana).
- **`alertmanager-ntfy`**: Listens on `http://127.0.0.1:8000` (`services.monitoring.alertmanagerNtfyPort`) and publishes Alertmanager webhooks to local `ntfy-sh` topic `alerts` (`services.monitoring.ntfyTopic`), mapping `critical` alerts to `urgent` priority, attaching `X-Click` (`templates.headers.X-Click`) linking directly to each alert's `__dashboardUid__` dashboard (falling back to `https://grafana.home.vorburger.ch/d/alerts`), and setting `X-Sequence-ID` (`{{ .Fingerprint }}-{{ .StartsAt.Unix }}`) so repeat and `Resolved:` notifications update in place per alert episode on supported `ntfy` clients.
- **`ntfy` (`services.ntfy`)**: Defined in `modules/services/ntfy.nix` and enabled on `titan`. Runs `services.ntfy-sh` on `http://127.0.0.1:2586`, exposed via Caddy at `https://ntfy.home.vorburger.ch` (LAN and WireGuard only, `behind-proxy = true`, `auth-default-access = "deny-all"`, `enable-signup = false`).
- **Grafana**: Listens on `http://127.0.0.1:3001` (configurable via `services.monitoring.grafanaPort`), exposed via Caddy at `https://grafana.home.vorburger.ch` (`services.monitoring.hostName`). Declares `services.grafana.declarativePlugins` with both `pkgs.grafanaPlugins.prometheus` and `pkgs.grafanaPlugins.yesoreyeram-infinity-datasource` (required on Grafana 13+, where `prometheus` is an external plugin rather than a bundled core datasource). Provisioned declaratively with the `Prometheus` datasource (`uid: "prometheus"`), the `Alertmanager` datasource (`uid: "alertmanager"`), the `Infinity` datasource (`uid: "infinity"`), the `Infrastructure` folder (9 curated dashboards with the **Alerts** chip placed right after **Home** and before **Systemd** in the top navigation bar; `ntfy` external links are scoped exclusively to the **Notifications Sent (24h)** and **Active Alerts** panels on `/d/alerts`, falling back to `/alerting/list` when `ntfy` is disabled), and the `Reference` folder (community dashboards #1860 and #20204).
- **`grafana-image-renderer`**: Enabled by default via `services.monitoring.enableImageRenderer = true` and listens on `http://127.0.0.1:8081` (`services.monitoring.grafanaImageRendererPort`). Uses NixOS's hardened `services.grafana-image-renderer` module (v5 standalone HTTP rendering service, rather than the Grafana plugin catalog zip which ships non-NixOS FHS binaries). Wired into Grafana via `provisionGrafana = true` (`[rendering]` `server_url` and `callback_url`), using NixOS-packaged `pkgs.chromium` and inheriting `config.time.timeZone` (`Europe/Zurich`). `grafana-image-renderer-token.service` generates an ephemeral per-boot `X-Auth-Token` in `/run/grafana-image-renderer-token/` (`tmpfs`), passed to Grafana via `$__file{/run/grafana-image-renderer-token/token}` (`0440 root:grafana`) and to `grafana-image-renderer` via systemd `EnvironmentFile` (`0400 root:root`), satisfying Grafana's production `renderer_token` requirement with no static secrets in Git or `/nix/store`. Because `callback_url` points directly to `http://127.0.0.1:3001`, headless Chromium bypasses Caddy and Tinyauth on loopback and authenticates via Grafana's internal short-lived `renderKey` cookie (which runs before `[auth.proxy]`).

## Alerting & Push Setup (on `titan`)

Until the two encrypted secrets below exist, `ntfy-sh` runs in `deny-all` mode without users and Alertmanager routes alerts to its `null` receiver (firing alerts are still visible in Grafana).

Because `ntfy-sh` runs with `auth-default-access: deny-all`, it uses **two accounts** for least privilege:

| Account        | Role / Access                                    | Who Uses It                                                                                                                    | How It Authenticates                                                                          |
| :------------- | :----------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------- |
| `vorburger`    | `admin` (full access)                            | You, in the web UI (`https://ntfy.home.vorburger.ch`) and F-Droid `ntfy` phone app, to subscribe to `alerts` and manage topics | Username + password (stored in your password manager), or an optional personal `tk_...` token |
| `alertmanager` | `user`, ACL `alerts:wo` (write-only to `alerts`) | `alertmanager-ntfy` on `titan`, to publish alerts (cannot read alerts or touch other topics)                                   | Bearer token (`tk_...`) only                                                                  |

Note that `ntfy user hash` and `ntfy token generate` are **pure stateless helper commands**: they simply print a bcrypt hash (`$2a$10$...`) or a random token (`tk_...`) to stdout and do **not** modify any database or server state. `ntfy-sh` applies the users, ACLs, and tokens declaratively from `/run/secrets/ntfy-env` on startup (no manual `ntfy user add` needed).

1. **Generate two password hashes** (run `ntfy user hash` twice):
   - **First run (`vorburger`):** Enter the password you want to use when logging into the web UI and phone app. Save that password in your password manager and copy the printed `$2a$10$...` hash.
   - **Second run (`alertmanager`):** Enter any throwaway random password and copy the printed `$2a$10$...` hash. You can discard the plaintext — `alertmanager-ntfy` authenticates with a Bearer token, not a password, and `NTFY_AUTH_USERS` simply requires a bcrypt hash field for every declared user.

   ```bash
   ntfy user hash   # 1st: password for `vorburger` (keep in password manager)
   ntfy user hash   # 2nd: throwaway random string for `alertmanager` (discard plaintext)
   ```

2. **Generate a Bearer token for `alertmanager-ntfy`**:

   ```bash
   ntfy token generate
   ```

   Copy the printed `tk_...` value. _(Optional: run it a second time if you also prefer logging in to your phone app with a personal token for `vorburger` instead of your password.)_

3. **Create `secrets/encrypted/ntfy-env.age`**:

   ```bash
   ragenix -e secrets/encrypted/ntfy-env.age
   ```

   Paste the following (use single `$` signs inside systemd `EnvironmentFile`, unlike Docker Compose):

   ```env
   NTFY_AUTH_USERS=vorburger:<vorburger-bcrypt-hash>:admin,alertmanager:<alertmanager-throwaway-bcrypt-hash>:user
   NTFY_AUTH_ACCESS=alertmanager:alerts:wo
   NTFY_AUTH_TOKENS=alertmanager:<alertmanager-token>:alertmanager
   ```

   - `NTFY_AUTH_USERS`: Declares both accounts (`<username>:<bcrypt-hash>:<role>`).
   - `NTFY_AUTH_ACCESS`: Restricts `alertmanager` to write-only (`wo`) on the `alerts` topic (`admin` already has full access).
   - `NTFY_AUTH_TOKENS`: Provisions the `tk_...` Bearer token for `alertmanager`. _(If you generated an optional phone token for `vorburger`, append `,vorburger:<vorburger-token>:phone`.)_

4. **Create `secrets/encrypted/alertmanager-ntfy.age`**:

   ```bash
   ragenix -e secrets/encrypted/alertmanager-ntfy.age
   ```

   Paste the **same** `<alertmanager-token>` (`tk_...`) from Step 2:

   ```yaml
   ntfy:
     auth:
       token: "<alertmanager-token>"
   ```

5. **Commit both encrypted secrets and switch `titan`**:

   ```bash
   nh os switch .
   ```

   Verify services are active with `journalctl -u ntfy-sh -u alertmanager -u alertmanager-ntfy -n 30 --no-pager`.

6. **Subscribe on your phone (over WireGuard)**:
   - Install **ntfy** from F-Droid (no Google Play Services / FCM needed; uses WebSockets and doubles as a UnifiedPush distributor).
   - Set default server to `https://ntfy.home.vorburger.ch`, sign in as `vorburger` with your password (or optional personal token), and subscribe to topic `alerts`.

7. **Send a test notification**:

   ```bash
   curl -H "Authorization: Bearer <alertmanager-token>" -d "test alert from titan" https://ntfy.home.vorburger.ch/alerts
   ```

## Background

### Dashboard Design Conventions

All curated dashboards in `modules/services/_monitoring-dashboards.nix` follow these conventions:

- **Constant capacity & ceiling reference lines:** Always render static totals/caps (such as Memory `Total`, ZFS `ARC Max`, GPU VRAM `Total`, and Prometheus `Retention cap`) as unfilled (`fillOpacity = 0`), thicker (`lineWidth = 3`), dashed, non-stacked reference lines via `capacityLineOverride` so they never wash out or obscure live usage series underneath.
- **Bidirectional mirrored I/O series:** Keep PromQL expressions positive (`rate(...)`), invert the mirrored direction using Grafana's `custom.transform = "negative-Y"` (`negativeYOverride`) so hover tooltips keep clean positive magnitudes, and always set an explicit Y-axis label (`axisLabel`, e.g., `TX (-) / RX (+)` or `Write (-) / Read (+)`).
- **Consistent top bar:** Include the `Host` (`instanceVar`) template variable on every curated dashboard so navigation never shifts the header layout. Query `query_result(max by (instance, nodename) (last_over_time(node_uname_info[30d])))` with Grafana's key/value capture regex (`/instance="(?<value>(?:\[[^\]]+\]|[^:"]+)):[0-9]+",nodename="(?<text>[^"]+)"/`) so friendly hostnames (e.g., `titan`, `ixo`) remain selectable even while a laptop is asleep/offline, default to `titan` (`127.0.0.1`), and filter every host-scoped exporter port via `` instance=~`${instance:regex}:.*` `` (backtick raw string literal so PromQL accepts Grafana's single-backslash `:regex` escapes such as `\.`) without splitting Prometheus TSDB history. Keep `keepTime = true` and `includeVars = true` on all `dashboardLinks`, and use a unified default time range (`now-6h`).
- **Summary-first sensor charts & `hwmon` quirks:**
  - Summarize multi-core CPU temperatures as `Package` (die hotspot) and `Core Avg` rather than plotting every individual core line (the `HighCpuTemp` alert rule still evaluates all sensors, and Reference dashboard #1860 exposes per-core values when needed).
  - Do **not** join `node_hwmon_freq_freq_mhz` with `node_hwmon_sensor_label`: `node_exporter` already replaces `sensor` with `sclk`/`mclk` on frequency metrics while `node_hwmon_sensor_label` retains `freq1`/`freq2`.
  - Modern AMD GPUs use Zero-RPM fan stop and report `0 RPM` at idle until ~55–60°C under sustained load.
- **Interpreting the AMD GPU panels (`/d/hardware`)**:
  - **GPU Busy % vs. Memory Busy % vs. VCN Busy %**: Real LLM inference drives both `node_drm_gpu_busy_percent` and `amdgpu_memory_busy_percent` up (token generation is VRAM-bandwidth bound). Jellyfin hardware transcoding drives `amdgpu_vcn_busy_percent`. Seeing `GPU Busy %` pinned near `100%` while both `Memory Busy %` and `VCN Busy %` stay near `0%` indicates an idle-stuck ROCm/MES hardware queue (see [ollama.md](ollama.md)).
  - **VRAM Used vs. ROCm/KFD VRAM vs. GTT Used**: `node_drm_memory_vram_used_bytes` shows total dedicated VRAM across desktop (GNOME/browser) and compute workloads; `amdgpu_kfd_vram_used_bytes` isolates the ROCm/KFD subset (e.g. Ollama, bypassing the `ollama ps` under-reporting bug on Gemma 4); `node_drm_memory_gtt_used_bytes` shows host RAM mapped into the GPU when dedicated VRAM overflows.
  - **ROCm/KFD Compute Processes & Hardware Queues**: Tracks active KFD PIDs and open hardware queues so piled-up model runners or excessive queues are immediately visible. No Prometheus alert rule is configured for the MES idle-busy signature by choice.
- **`process-exporter` `/proc/1/io` reaping quirk:**
  - In Linux `kernel/exit.c` (`wait_task_zombie()`), whenever a parent process reaps an exited child, `task_io_accounting_add(&psig->ioac, ...)` adds the dead child's entire lifetime `/proc/<pid>/io` (`read_bytes`/`write_bytes`) directly into the parent's own counters. Unlike `/proc/<pid>/stat` (which separates a process's own `utime`/`stime` from reaped children's `cutime`/`cstime`), `/proc/<pid>/io` does not keep child I/O separate.
  - Because `systemd` (PID 1) reaps all services (and orphaned subprocesses), stopping or restarting a long-running, I/O-heavy daemon (e.g., `transmission.service` after weeks of uptime during `nh os switch`) dumps weeks of cumulative I/O onto `/proc/1/io` in a single scrape. Dividing that backlog over a `1m`–`5m` `rate()` window produces impossible multi-GB/s or TB/s synthetic spikes that flatten real traffic on the graph.
  - The **Processes & Disk I/O** dashboard filters `groupname!="systemd"` on the **Top 12 Processes — Disk Write** and **Disk Read** panels (and the `Write/s` / `Read/s` targets of the snapshot table) so these false spikes never hide real disk activity. Real journal writes remain visible under `groupname="systemd-journal"`, and `systemd` itself remains visible for CPU, RSS memory, process count, and open FDs.
- **Merged table `__name__` safety:** In multi-target Grafana tables using the `merge` transformation, wrap every instant query in `sum by (...)` or `max by (...)` so Prometheus strips `__name__` and extra labels (`instance`, `job`, `memtype`, etc.) before merging. Leaving bare selectors in some targets leaves distinct `__name__` values, which prevents Grafana from joining those columns onto the same row (producing split rows filled with `No data` and leaking a `__name__` column).

### Fast Dashboard Iteration (`nix run .#grafana-wip`)

To preview edits to `modules/services/_monitoring-dashboards.nix` in live Grafana without running `nh os switch .`:

```bash
# Push a single dashboard into the editable "WIP" folder (UID: cve-wip)
nix run .#grafana-wip -- cve

# Or push all curated dashboards (rewriting internal /d/<uid> links to /d/<uid>-wip)
nix run .#grafana-wip

# Remove all WIP dashboards and the WIP folder when done
nix run .#grafana-wip -- --clean
```

`grafana-wip` talks only to Grafana's local HTTP API (`http://127.0.0.1:3001`) using `[auth.proxy]` (`Remote-User: vorburger`) and never touches provisioned files or requires `sudo`.

### Auth

Grafana uses Caddy's `(sso_auth)` snippet (Tinyauth `forward_auth` + Pocket ID Passkey SSO) together with Grafana `[auth.proxy]` rather than native Pocket ID OIDC (`auth.generic_oauth`):

- Reuses the exact same Passkey SSO session as `vaish.home.vorburger.ch` and `hello.home.vorburger.ch` (see [sso.md](sso.md)) with zero manual Pocket ID OIDC client setup and zero additional `.age` secrets.
- Caddy strips client-supplied `Remote-*` headers inside `route { import sso_auth ... }` and injects trusted `Remote-User`, `Remote-Email`, and `Remote-Name` headers.
- Grafana's `[auth.proxy]` only trusts `127.0.0.1, ::1`, auto-provisions the signed-in user as `Admin`, disables Grafana's login form, basic auth, and default initial `admin` user, and redirects sign-out to Tinyauth's `/logout`.
- Native Pocket ID OIDC remains an easy future option if multi-user OIDC group-to-role mapping or direct API/mobile OIDC flows are ever needed.

### Alerting & Notifications

#### Alerting Engine: Prometheus Rules + Alertmanager vs. Grafana Unified Alerting

| Aspect                                | Prometheus Rules + Alertmanager                                                                                         | Grafana Unified Alerting                                                             |
| :------------------------------------ | :---------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------- |
| **Declarative Nix / Git**             | Compact (~8 lines of PromQL YAML per rule).                                                                             | Verbose (~40–60 lines of internal `A/B/C` query pipeline YAML per rule).             |
| **Build-time validation**             | Statically checked at build time by `promtool check rules`.                                                             | Not syntax-checked at Nix build time.                                                |
| **UI & silencing**                    | Grafana still shows firing alerts (`ALERTS{alertstate="firing"}`) and manages silences via the Alertmanager datasource. | Everything lives natively inside Grafana; no extra daemon.                           |
| **Future `perses.dev` compatibility** | Completely UI-independent — works with Grafana now and Perses later.                                                    | Tied to Grafana (Perses has no built-in alerting engine).                            |
| **Notification receivers**            | Native SMTP, Telegram, Discord, Slack, Pushover, webhook (`alertmanager-ntfy` bridge for `ntfy`).                       | Native SMTP, Telegram, Discord, Slack, Pushover, direct webhooks (including `ntfy`). |

**Decision:** Use **Prometheus alert rules + Alertmanager** for declarative `promtool`-validated rules and UI independence (ready for `perses.dev` later), while surfacing firing alerts on the Grafana Home dashboard and integrating Alertmanager as a Grafana datasource.

#### Push Notifications: `ntfy` vs. Gotify vs. Pushover

| Criterion                                 | **`ntfy`** (`services.ntfy-sh`)                                                                                                   | **Gotify** (`services.gotify-server`)                                                            | **Pushover**                                                      |
| :---------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------------- | :---------------------------------------------------------------- |
| **Open Source & Cost**                    | Fully FOSS (Apache 2.0 / GPLv2), free.                                                                                            | Fully FOSS (MIT), free.                                                                          | Proprietary, closed-source; ~\$5 one-time per platform.           |
| **Self-Hosted & Sovereign**               | Yes — self-host on `titan` (`ntfy.home.vorburger.ch`) or use hosted `ntfy.sh`.                                                    | Yes — self-hosted only.                                                                          | No — cloud-only; all payloads traverse Pushover's servers.        |
| **Android & Google Independence**         | **Excellent.** F-Droid app uses direct WebSocket (zero Google FCM) and acts as a **UnifiedPush distributor** for other FOSS apps. | **Very good.** F-Droid app uses a persistent WebSocket (zero Google FCM); no native UnifiedPush. | Requires Google Play Services (FCM).                              |
| **iOS Support**                           | Official app (self-hosted uses an opaque APNs wake-up ping and fetches payload directly from your server).                        | No official iOS app (third-party apps only).                                                     | Official app with native APNs & Do-Not-Disturb Critical Alerts.   |
| **Prometheus / Alertmanager Integration** | First-class NixOS module `services.prometheus.alertmanager-ntfy` (priorities, tags, titles).                                      | First-class NixOS module `services.prometheus.alertmanager-gotify-bridge`.                       | Built directly into Alertmanager (`pushover_configs`, no bridge). |
| **Reuse for CLI / Scripts**               | Trivial — single `curl -d "msg" https://.../topic` with Bearer token, plus attachments and actions.                               | Simple REST POST, requires pre-created per-app tokens in web UI.                                 | Simple REST POST with user + app API keys.                        |

Key trade-offs:

- **"Who watches the watchman?"** A self-hosted `ntfy` server on `titan` handles all live `titan` alerts (failed systemd units, ZFS/SMART errors, high temps, disk full, CVE escalations) with full sovereignty; if `titan` itself loses power or internet, dead-man's-switch detection would require a separate external check.
- **Network exposure:** `https://ntfy.home.vorburger.ch` stays reachable **only over LAN and WireGuard** (never exposed to the public internet) and enforces `auth-default-access: deny-all` with Bearer token auth so untrusted WireGuard peers cannot read or publish topics.

**Decision:** Self-hosted **`ntfy`** (`services.ntfy-sh` + `services.prometheus.alertmanager-ntfy`).

### Retention & Long-Term Storage

Prometheus defaults to `15d` retention with no size cap when neither retention flag is set. `services.monitoring` now configures **both** `retentionTime = "1y"` and `--storage.tsdb.retention.size=30GB` (whichever threshold is reached first prunes the oldest full TSDB blocks).

- **Why `30GB` (with headroom):** `--storage.tsdb.retention.size` caps persisted TSDB blocks only (binary base-2 suffixes: `B`, `KB`, `MB`, `GB`, `TB`, `PB`, `EB`) and excludes the Write-Ahead Log (`wal/`), `chunks_head/`, and temporary compaction overlap. Leave ~15–20% headroom, so a `30GB` cap peaks around ~`36GB` on disk.
- **Sizing math at `15s` scrape interval:** Prometheus Gorilla/XOR compression stores ~1.5–2 bytes/sample (including index overhead). With ~3,000–5,000 active series on `titan` (5,760 samples/series/day), raw `15s` retention consumes ~45 MB/day (~1.4 GB/month, ~10–17 GB/year after compaction). A `30GB` cap leaves room for ~1 full year even after adding `ixo` and another host (~30–40 GB/year total).
- **Why NVMe SSD instead of `bardioc` ZFS HDDs:** Live TSDB stays on `titan`'s NVMe root drive (`/var/lib/prometheus2`, `ext4`) rather than the `bardioc` HDD mirror because Prometheus writes WAL segments continuously every 15s (keeping spinning drives busy), and `bardioc` is encrypted with `keylocation=prompt` and mounted `nofail` (`neededForBoot = false`), so keeping Prometheus on `/` keeps monitoring boot-independent.

#### Long-Term Retention & Downsampling Comparison

| Option                                           | Native Auto-Downsampling (FOSS)? | Fit & Trade-Offs                                                                                                                                                                                                                                                                                  |
| :----------------------------------------------- | :------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Vanilla Prometheus** (`services.prometheus`)   | No (drops oldest raw blocks)     | Simplest option with zero extra daemons; bounded `1y` / `30GB` raw retention comfortably covers current needs.                                                                                                                                                                                    |
| **Thanos** (`services.thanos`)                   | **Yes (Apache 2.0)**             | Monarch-style tiered downsampling (`raw` → `5m` after 40h → `1h` after 10d with independent per-tier retention). Supports local `FILESYSTEM` store (marked experimental) or S3-compatible object storage (e.g., Garage/MinIO); adds 4 extra daemons (Sidecar, Compactor, Store Gateway, Querier). |
| **VictoriaMetrics** (`services.victoriametrics`) | **No (Enterprise-only)**         | Single binary with low RAM and ~2–4× tighter raw compression, but automatic downsampling (`-downsampling.period`) requires a commercial Enterprise license (not open source).                                                                                                                     |
| **Grafana Mimir** (`services.mimir`)             | Yes                              | Built for multi-tenant SaaS scale; heavy RAM/CPU overkill for a single-node deployment.                                                                                                                                                                                                           |

**Decision:** Keep vanilla **Prometheus** on NVMe SSD with bounded `1y` / `30GB` retention and self-monitoring (`/d/prometheus`) now; use **Thanos** (not VictoriaMetrics) if Monarch-style multi-year downsampling is ever needed.

### Backups

Prometheus TSDB (`/var/lib/prometheus2/data`) is backed up daily via `services.backup.jobs.prometheus` (see [backup.md](backup.md)) to `/bardioc/services/prometheus/files` using the Prometheus TSDB Snapshot API (`--web.enable-admin-api` enabled via `services.monitoring.prometheusEnableAdminApi = true`, bound strictly to `127.0.0.1`). Grafana (`/var/lib/grafana`) is still excluded since datasources and dashboards are declaratively provisioned in Nix.

Do **not** back up a live Prometheus TSDB directory with plain `rsync`: active WAL and head files change mid-copy and risk crash-inconsistent backups. The backup job triggers `POST /api/v1/admin/tsdb/snapshot`, syncs the consistent hardlinked snapshot, and deletes the temporary snapshot via an `EXIT` trap so compacted blocks do not leak NVMe space.

`bardioc/services/prometheus` uses the `daily-only` Sanoid snapshot template (`45` daily, `12` weekly, `0` frequent/hourly, `0` monthly/yearly — ~3-month undo window) in `modules/services/zfs-extra.nix`:

- **Two layers of protection:**
  - **Daily backup to `bardioc`** protects against single-SSD failure (`/` is a non-redundant `ext4` NVMe drive; `bardioc` is a mirrored, checksummed, scrubbed ZFS pool) and sets up future off-site `syncoid` replication.
  - **ZFS snapshots on top of the backup** protect against `rsync --delete` silently propagating mistakes or corruption (e.g., an accidental Nix refactor reverting `retentionTime` to `15d`, a Prometheus TSDB bug / `ext4` corruption, or a botched migration), giving a ~3-month undo window via `zfs rollback` or `.zfs/snapshot/`.
- **Why `daily-only` prevents snapshot bloat (compaction math):**
  - Prometheus compacts immutable blocks exponentially (`2h → 6h → 18h → 54h → ~7d → max 31d`). Once a block reaches `31d`, it is never rewritten until pruned at `1y` (or the `30GB` cap) and is shared zero-copy across ZFS snapshots.
  - The `default` Sanoid template (`frequently=8, hourly=48, monthly=24, yearly=100`) would take 56 pointless sub-day snapshots on a daily-updated dataset, pin intermediate compaction generations for months, and keep pruned >1-year-old blocks forever (`yearly=100`), defeating the `1y` / `30GB` cap.
  - With `daily-only` (`daily = 45`, `weekly = 12`), only the active compaction tiers plus ~3 months of pruned tail blocks are ever pinned (~9–12 GB overhead on `titan` alone, ~17–21 GB at the full `30GB` multi-host cap — ~0.2% of the 8 TB `bardioc` pool, comfortably inside `quota=80G`).

One-time ZFS dataset setup on `titan` (`quota=80G` = `30GB` TSDB cap + ~17–21 GB worst-case snapshot overhead across 45 daily + 12 weekly snapshots + safety margin):

```bash
sudo zfs create -p -o quota=80G bardioc/services/prometheus
sudo zfs set mountpoint=legacy bardioc/services/prometheus
sudo chattr -i /bardioc/services
sudo mkdir -p /bardioc/services/prometheus
sudo chattr +i /bardioc/services
```

Manual backup test:

```bash
sudo systemctl start backup-prometheus.service
journalctl -u backup-prometheus.service -n 30 --no-pager
```

To restore:

```bash
sudo systemctl stop prometheus.service
sudo rsync -a --delete /bardioc/services/prometheus/files/ /var/lib/prometheus2/data/
sudo chown -R prometheus:prometheus /var/lib/prometheus2/data
sudo systemctl start prometheus.service
```

## ToDo

- **Long-term Monarch-style downsampling with Thanos**:
  - Revisit if multi-year/decade history or additional hosts outgrow the `30GB` NVMe block cap.
  - Deploy NixOS `services.thanos` (`sidecar`, `compact` with `--retention.resolution-raw=30d`, `--retention.resolution-5m=1y`, `--retention.resolution-1h=0d`, `store`, and `query` with `--query.auto-downsampling`) backed by a local `FILESYSTEM` store or S3-compatible object storage (e.g., Garage/MinIO) on `bardioc`.
  - Do **not** use VictoriaMetrics OSS for downsampling, since its automatic downsampling feature is Enterprise-only.
- Add an Intel PMU GPU exporter (e.g., `drm-exporter`, not yet packaged in `nixpkgs`) for ThinkPad (`ixo`) and Intel NUC (`vinea`) integrated GPUs.
- Add a myStrom Power Meter scraper/exporter and Grafana dashboard for tracking server power consumption (watts / kWh).
- Configure explicit `services.prometheus.exporters.smartctl.devices` where needed (and review other [NixOS Prometheus exporters](https://nixos.org/manual/nixos/stable/#module-services-prometheus-exporters)).
- Grafana backup: add `services.backup.jobs.grafana` on `titan` if we start storing non-provisioned state (manual dashboards, users, or UI-managed alerts).
- Explore [perses.dev](https://perses.dev) (`services.perses` in `nixpkgs`) as a lightweight, Apache-2.0, Dashboards-as-Code alternative or complement to Grafana on top of the same Prometheus backend.
- Explore `ebpf_exporter` (`services.prometheus.exporters.ebpf` in `nixpkgs`) if true per-unit OpenZFS async write attribution (bypassing cgroup v2 `io.stat`'s `txg_sync` blind spot) or block I/O latency histograms (`biolatency`) are ever needed.
- Explore future AI-based "self-healing" of alerts (e.g., routing Alertmanager alerts into an automated diagnostic/remediation agent with safe guardrails and human-in-the-loop approval).
