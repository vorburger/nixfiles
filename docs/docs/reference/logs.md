# Systemd Journal Web Viewer (Grafito)

This repository provides a hardened, read-only web UI for querying `systemd-journald` logs via [Grafito](https://github.com/ralsina/grafito), defined in `modules/services/grafito.nix` and enabled on `titan`.

## Usage

- **Web UI**: <https://logs.home.vorburger.ch> (protected by Passkey SSO via Tinyauth + Pocket ID; see [sso.md](sso.md)).
- **Local endpoint on `titan`**: `http://127.0.0.1:3111` (avoiding `3000` `enola2ui`, `3001` Grafana, `3030` Tinyauth, and `3100` Loki).
- **Filtering & search**: Filter by systemd unit, syslog identifier/tag, hostname, priority, time range, or full-text/regex message search, with live SSE tailing, severity minimap, and event frequency chart.
- **Grafana 1-click drill-down**: When `services.grafito.enable = true`, curated dashboards link straight into Grafito pre-filtered to the selected unit:
  - **Systemd** (`/d/systemd`): **Failed Systemd Units** (`Unit` → `-24h`), **Per-Service Resource Snapshot** (`Service` → `-6h`), and **Scheduled Timers Overview** (`Target Service` → `-24h`).
  - **ZFS & Storage** (`/d/zfs`): **Offsite Backup Repositories** (`Repository` → `backup-offsite-<repo>.service`, `-7d`).

## Security Architecture

Grafito reads system-wide journals, so `modules/services/grafito.nix` enforces defense in depth:

- **Mandatory Passkey SSO**: `modules/services/caddy.nix` wraps `logs.home.vorburger.ch` strictly in `route { import sso_auth; reverse_proxy 127.0.0.1:3111; }` with no unauthenticated fallback. A NixOS assertion fails evaluation if `services.caddy-extra.enable` is true without `services.tinyauth-extra.enable = true`.
- **Loopback-only binding**: Listens strictly on `127.0.0.1:3111`.
- **Read-only log-viewer mode**: Every auxiliary view, settings/onboarding page, mutating action, and MCP/AI surface is disabled at startup:
  - `--dashboard=false`
  - `--compose=false`
  - `--apps=false`
  - `--processes=false`
  - `--homepage=false`
  - `--settings=false`
  - No `--enable-actions`, no `--mcp-token`, and no AI provider credentials.
- **Systemd sandboxing**:
  - `DynamicUser = true` with `SupplementaryGroups = [ "systemd-journal" ]` (read-only access to the journal; no root privileges).
  - `ProtectSystem = "strict"` with zero `ReadWritePaths` (fully read-only filesystem).
  - `ProtectHome = true`, `PrivateTmp = true`, `PrivateDevices = true`, `NoNewPrivileges = true`.
  - `CapabilityBoundingSet = ""`, `AmbientCapabilities = ""`, `LockPersonality = true`, `MemoryDenyWriteExecute = true`.
  - `ProtectKernelTunables = true`, `ProtectKernelModules = true`, `ProtectControlGroups = true`.
  - `RestrictNamespaces = true`, `RestrictRealtime = true`, `RestrictSUIDSGID = true`.
  - `RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ]`, `SystemCallArchitectures = "native"`, `UMask = "0077"`.
- **Pinned static binary**: Packaged from the official `ralsina/grafito` `v1.7.0` static release archive with pinned SHA-256 digests (`x86_64-linux` and `aarch64-linux`), wrapped with `pkgs.systemd` on `PATH` and `TZDIR` pointing to `pkgs.tzdata`.

## Verification

Automated build-time checks live in `checks.grafito-hardening` (asserting NixOS/Caddy SSO invariants and verifying live against Grafito that `/` returns `200` on a read-only `--data-dir` while `/settings`, `/settings/save`, `/settings/onboard`, `/dashboard`, `/compose`, `/processes`, `/homepage`, and `/mcp` all return `404`).

On `titan` after `nh os switch .`:

```bash
journalctl -u grafito -n 50 --no-pager
curl -sI https://logs.home.vorburger.ch | head -n 10
```

Confirm unauthenticated requests redirect to Tinyauth/Pocket ID (`https://auth.home.vorburger.ch/...`), and once signed in, confirm `/settings` returns `404` and clicking a unit in Grafana `/d/systemd` opens Grafito filtered to that unit.
