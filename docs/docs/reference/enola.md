# Enola

The `services.enola` module configures a systemd service to run an [Enola](https://enola.dev) Java server fat JAR under a dedicated system user, along with an automated builder service for scheduled continuous deployment of backend and frontend assets, and Caddy reverse proxy integration.

## Architecture

1. **Dedicated Service Daemon (`enola.service`)**:
   - Runs as unprivileged system user `enola:enola` under systemd.
   - Starts via `${cfg.package}/bin/java -jar ${cfg.jarPath} server ${toString cfg.port} ${cfg.extraArgs}`.
   - Default port is **`2609`** (configurable via `services.enola.port`).
   - Java runtime is **`pkgs.openjdk25_headless`**.
   - If the JAR file is missing, the service fails visibly upon start to alert the administrator.

2. **Asset Destinations**:
   - **Backend Server JAR**: `/var/lib/enola/server/enola.jar` (mode `0775`, owned by `enola-builder:enola`).
   - **Frontend Web UI**: `/var/lib/enola/ui/` (mode `0775`, owned by `enola-builder:enola`).
   - **Runtime Data Directory**: `/var/lib/enola/data/` (mode `0700`, owned by `enola:enola` on high-speed NVMe SSD).

3. **Web Serving, Reverse Proxy & Passkey SSO (`vaish.home.vorburger.ch`)**:
   - Caddy serves the frontend Single Page Application (SPA) static files from `/var/lib/enola/ui`, serving `/assets/*` directly without the `/index.html` fallback so missing hashed chunks after deploys return HTTP `404` instead of `200 text/html`.
   - When `services.tinyauth-extra.enable = true`, Caddy protects browser traffic via `(sso_auth)` (Tinyauth + Pocket ID Passkey SSO), stripping any client-supplied `Remote-*` headers before `forward_auth` injects verified `Remote-User`, `Remote-Name`, `Remote-Email`, and `Remote-Sub` headers, and drops `Remote-Groups` (`header_up -Remote-Groups`) before proxying to Enola.
   - API calls to `/v1/*` carrying an `X-API-Key` header bypass interactive `forward_auth` while still stripping all `Remote-*` headers so callers cannot forge proxy identities.
   - Caddy proxies `/v1/*`, `/widget/*`, and `/ws` (Voice WebSocket) to `127.0.0.1:2609` and injects `X-Origin-Secret` (`$ORIGIN_SECRET` from `/run/secrets/enola-origin-secret`) so Enola trusts the proxy headers and rejects unproxied local requests in production mode.
   - `enola.service` runs with `ENOLA_AUTH_MODE=proxy-headers` (default) and `UI_URL=https://vaish.home.vorburger.ch`. Newly provisioned users start with zero roles; bootstrap initial admin/BYOK roles once directly in `/var/lib/enola/data`, then manage roles via the `/users` Admin UI.
   - **Same-Origin API Connection**: Because both the UI and the backend API are served under `https://vaish.home.vorburger.ch`:
     - Browsers will never block requests due to Mixed Content (HTTPS -> HTTP).
     - Cross-Origin Resource Sharing (CORS) issues are eliminated.
     - The UI works seamlessly across all devices on the local network.

4. **Privilege Separation & Builder User (`enola-builder`)**:
   - Assets are owned and deployed by a dedicated system user `enola-builder:enola-builder`.
   - The runtime `enola` daemon only has _read_ access to `/var/lib/enola/server` and `/var/lib/enola/ui`, preventing the running server from modifying its own binaries.
   - User `vorburger` is intentionally excluded from write permissions on the deployment targets to enforce least privilege and prevent accidental manual mutations.
   - The builder user works inside `/var/lib/enola-builder`, completely isolated from `/home/vorburger` (which is `0700`).

5. **Automated Scheduled Builder (`services.enola.builder.enable`)**:
   - When enabled, systemd timer `enola-builder.timer` runs periodically (`OnCalendar = "hourly"` by default).
   - Executes `enola-builder.service`, which fetches `enola2` and `enola2ui` (including tags) and resets local checkouts to `origin/main` (discarding local build artifacts while preserving gitignored caches) only when needed, and exports `API_URL`, `VITE_AUTH_MODE` (`proxy` when `authMode = "proxy-headers"`), and `VITE_AUTH_LOGOUT_URL`.
   - Retries transient `git clone` and `git fetch` failures with backoff (up to 6 attempts over ~60s) so persistent timer catch-up runs fired immediately after waking from suspend succeed once NIC link, DHCP, and DNS come back up.
   - Tracks the last successfully deployed git revision (`HEAD` and `git describe --tags --always`) and UI build-time config (`API_URL`, `VITE_AUTH_MODE`, `VITE_AUTH_LOGOUT_URL`) in `/var/lib/enola-builder/.deploy-state/` (`backend.state` and `ui.state`):
     - When neither repository nor UI build-time config has changed and both deployed artifacts (`/var/lib/enola/server/enola.jar` and `/var/lib/enola/ui/index.html`) exist, it skips `./scripts/deploy` and does not restart `enola.service`.
     - When only `enola2` has changed, it invokes `UI_DIR=/dev/null ./scripts/deploy` to rebuild and deploy only the backend JAR and restart `enola.service`, skipping the `enola2ui` build.
     - When `enola2ui` (or UI build-time config) has changed, it runs `./scripts/deploy` to rebuild and deploy the frontend (while Gradle's incremental cache skips recompiling unchanged backend code) and restarts `enola.service`.

6. **Backup Integration**:
   - Integrated with [`services.backup`](backup.md) on host `titan` to automatically back up `/var/lib/enola/data` daily to `/bardioc/services/enola`.

## Configuration

Enable the service in your host configuration (e.g. `titan.nix`):

```nix
services.enola = {
  enable = true;
  port = 2609;
  # jarPath = "/var/lib/enola/server/enola.jar";
  # uiDir = "/var/lib/enola/ui";
  # dataDir = "/var/lib/enola/data";
  # package = pkgs.openjdk25_headless;
  builder = {
    enable = !vmTest; # enable automated hourly builder on bare metal
    calendar = "hourly";
  };
  environment = {
    # Enola currently requires SMTP & support env vars at startup even when unused
    ENOLA_EMAIL_SMTP_HOST = "smtp.invalid";
    ENOLA_EMAIL_SMTP_PORT = "587";
    ENOLA_EMAIL_SMTP_SENDER = "noreply@vaish.home.vorburger.ch";
    ENOLA_EMAIL_SMTP_PASSWORD = "disabled";
    ENOLA_SUPPORT_EMAIL = "support@vaish.home.vorburger.ch";
  };
};
```

And in `services.backup.jobs`:

```nix
services.backup.jobs.enola = {
  srcDir = "/var/lib/enola/data";
};
```

## Options

- `services.enola.enable`: Whether to enable the Enola server systemd service.
- `services.enola.port`: Port number for the server (defaults to `2609`).
- `services.enola.jarPath`: Filesystem path to the fat JAR (defaults to `/var/lib/enola/server/enola.jar`).
- `services.enola.uiDir`: Filesystem path to the frontend assets (defaults to `/var/lib/enola/ui`).
- `services.enola.dataDir`: Working directory and data directory for the server (defaults to `/var/lib/enola/data`).
- `services.enola.blobStoreUri`: Content-addressable blob store URI passed as `ENOLA_BLOB_STORE_URI` to `enola.service` (defaults to `"file://${cfg.dataDir}/blobs"`, i.e. `/var/lib/enola/data/blobs`, which is pre-created with mode `0700` owned by `enola:enola` and automatically included in `services.backup.jobs.enola` and offsite backups).
- `services.enola.package`: OpenJDK package used to run the JAR (defaults to `pkgs.openjdk25_headless`).
- `services.enola.extraArgs`: List of additional string arguments passed to the server invocation.
- `services.enola.uiUrl`: Public origin URL for the Enola UI (defaults to `"https://vaish.home.vorburger.ch"`), passed as `UI_URL` to `enola.service` and `API_URL` to `enola-builder`.
- `services.enola.authMode`: Authentication mode passed as `ENOLA_AUTH_MODE` (`"proxy-headers"` or `"clerk"`, defaults to `"proxy-headers"`, which sets `VITE_AUTH_MODE=proxy` in `enola-builder`).
- `services.enola.logoutUrl`: Logout URL passed as `VITE_AUTH_LOGOUT_URL` when building `enola2ui` (defaults to `"${config.services.tinyauth-extra.appUrl}/logout"` when `services.tinyauth-extra.enable` is true, or `null` otherwise).
- `services.enola.ollamaHost`: Ollama API base URL passed as `OLLAMA_HOST` to `enola.service` (defaults to `"http://127.0.0.1:<port>"` when `services.ollama.enable` is true, or `null` otherwise). When auto-configured, `enola.service` also orders `after = [ "ollama.service" ]`.
- `services.enola.environment`: Additional attribute set of environment variables passed to `enola.service` (used e.g. for required startup variables `ENOLA_EMAIL_SMTP_HOST`, `ENOLA_EMAIL_SMTP_PORT`, `ENOLA_EMAIL_SMTP_SENDER`, `ENOLA_EMAIL_SMTP_PASSWORD`, and `ENOLA_SUPPORT_EMAIL`, which can use `smtp.invalid` placeholders when email is unused).
- `services.enola.builder.enable`: Whether to enable the automated builder service and timer (defaults to `false`).
- `services.enola.builder.calendar`: Systemd calendar schedule for the builder timer (defaults to `"hourly"`).

## Secrets

1. **Reverse-Proxy Trust Boundary (`enola-origin-secret`)**:
   - Declared via `mkSecret` in `modules/services/enola.nix`.
   - Encrypted file: `secrets/encrypted/enola-origin-secret.age` (`mode = "0400"`, owned by `root:root`), formatted as an `EnvironmentFile` containing `ORIGIN_SECRET=<shared-secret>`.
   - Decrypted at boot into `/run/secrets/enola-origin-secret` and loaded by both `enola.service` and `caddy.service` (systemd reads `EnvironmentFile=` as `root` before dropping privileges), with `restartTriggers` configured on both units.
   - Caddy injects `X-Origin-Secret: {$ORIGIN_SECRET}` on proxied requests to Enola2.

2. **Anonymous Visitor ID Hashing (`enola-anonymous-id-secret`)**:
   - Declared via `mkSecret` in `modules/services/enola.nix`.
   - Encrypted file: `secrets/encrypted/enola-anonymous-id-secret.age` (`mode = "0400"`, owned by `root:root`), formatted as an `EnvironmentFile` containing `ANONYMOUS_ID_SECRET=<64-hex-chars>`.
   - Decrypted at boot into `/run/secrets/enola-anonymous-id-secret` and loaded only by `enola.service` (not `caddy.service`), with `restartTriggers` configured on `enola.service`. Kept independent of `enola-origin-secret` so rotating `ORIGIN_SECRET` does not change anonymous visitor IDs.

3. **Private Repository Builder Token (`enola-github-token`)**:
   - Because `enola2` and `enola2ui` are private GitHub repositories, the scheduled builder requires authentication. To avoid requiring interactive hardware security keys (such as YubiKeys), the service uses `ragenix` to manage an encrypted GitHub Personal Access Token (PAT):
   - Declared via `mkSecret` in `modules/services/enola.nix`.
   - Encrypted file: `secrets/encrypted/enola-github-token.age` (mode `0400`, owned by `enola-builder:enola-builder`).
   - Decrypted at boot time by titan's host key into `/run/secrets/enola-github-token`.
   - Automatically consumed by `enola-builder` purely in-memory via `GIT_CONFIG_COUNT`, `GIT_CONFIG_KEY_0`, and `GIT_CONFIG_VALUE_0` (never persisted to `/var/lib/enola-builder/.gitconfig`) without any interactive prompts. On each run, any legacy persisted `url.https://x-access-token:*@github.com/.insteadOf` entries in `.gitconfig` are purged so PAT rotations take effect immediately.
   - Recommended scope: fine-grained PAT restricted to `enola-dev/enola2` and `enola-dev/enola2ui` with **Contents: Read-only** permission (e.g. 365-day expiration).

To edit any of these secrets:

```bash
ragenix -e secrets/encrypted/enola-origin-secret.age
ragenix -e secrets/encrypted/enola-anonymous-id-secret.age
ragenix -e secrets/encrypted/enola-github-token.age
```

## Service Management & Logs

Check server status:

```bash
systemctl status enola
```

Follow server logs:

```bash
journalctl -u enola -f
```

Trigger a manual run of the builder service:

```bash
sudo systemctl start enola-builder.service
journalctl -u enola-builder -f
```

Force a full rebuild even when git has not changed:

```bash
sudo rm -rf /var/lib/enola-builder/.deploy-state
sudo systemctl start enola-builder.service
```
