# Monitoring

This repository provides two modular services for system telemetry and monitoring.

## Usage

- **Grafana**: <https://grafana.home.vorburger.ch> (protected by Passkey SSO via Tinyauth + Pocket ID; see [Auth](#auth)).
- **Local endpoints on `titan`**:
  - Grafana: `http://127.0.0.1:3001` (non-default port to avoid colliding with the `enola2ui` dev server on `3000`).
  - Prometheus: `http://127.0.0.1:9092` (non-default port to avoid colliding with the Firestore Emulator UI on `9090` and Transmission on `9091`).

## Metrics Exporters (`services.metrics-exporter`)

Defined in `modules/services/metrics-exporter.nix`. Enabled by default on all hosts via `modules/hosts/_common.nix`.

- **`node-exporter`**: Exposes host OS system metrics (CPU, RAM, disk, systemd unit health) on `http://127.0.0.1:9100/metrics`.
- **`smartctl-exporter`**: Exposes S.M.A.R.T disk statistics and health metrics on `http://127.0.0.1:9633/metrics`.

Optionally, specific devices can be set using:

```nix
services.metrics-exporter.smartctlDevices = [ "/dev/nvme0n1" ];
```

## Monitoring Stack (`services.monitoring`)

Defined in `modules/services/monitoring.nix`. Enabled on `titan` via `modules/hosts/titan.nix`.

- **Prometheus**: Listens on `http://127.0.0.1:9092` (configurable via `services.monitoring.prometheusPort`) and scrapes `node` and `smartctl` exporter targets.
- **Grafana**: Listens on `http://127.0.0.1:3001` (configurable via `services.monitoring.grafanaPort`), exposed via Caddy at `https://grafana.home.vorburger.ch` (`services.monitoring.hostName`). Provisioned declaratively with the local Prometheus datasource and two dashboards:
  - Node Exporter Full (`1860`, revision `45`)
  - SMART Disk Monitoring (`20204`, revision `1`)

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

- Add more exporters on `titan` (and other hosts):
  - ZFS exporter (`services.prometheus.exporters.zfs` / <https://github.com/pdf/zfs_exporter>) for the `bardioc` pool.
  - WireGuard exporter ([`services.prometheus.exporters.wireguard.*`](https://search.nixos.org/options?channel=26.05&query=services.prometheus.exporters.wireguard&type=options), `pkgs.prometheus-wireguard-exporter` for <https://github.com/MindFlavor/prometheus_wireguard_exporter>).
  - Verify CPU/disk temperatures and fan speeds via `node_exporter` `hwmon` (and review other [NixOS Prometheus exporters](https://nixos.org/manual/nixos/stable/#module-services-prometheus-exporters)).
  - Configure explicit `services.prometheus.exporters.smartctl.devices` where needed.
- Set up alerting and notifications (and choose a notification channel such as email, ntfy, Alertmanager, or Grafana alerting):
  - Monitor and alert on `/tmp` and root `/` free space, since mid-uptime `/tmp` cleanup is disabled (see [tmp.md](tmp.md)).
  - Monitor and alert on CPU/disk temperatures and fan speeds across hosts, SMART health, ZFS pool health, and failed systemd units.
  - Set up notifications / alerting for daily CVE scan results from `services.cve-report` on `titan` (see [cve-report.md](cve-report.md)): decide between `services.cve-report.postHook` or Prometheus/Grafana alerting, and optionally pass `--baseline-findings` across runs.
- Multi-host scraping: scrape `ixo` (and other hosts) over WireGuard (`10.25.75.x`).
- Grafana backup: add `services.backup.jobs.grafana` on `titan` if we start storing non-provisioned state (manual dashboards, users, or UI-managed alerts).
- Explore [perses.dev](https://perses.dev) (`services.perses` in `nixpkgs`) as a lightweight, Apache-2.0, Dashboards-as-Code alternative or complement to Grafana on top of the same Prometheus backend.
