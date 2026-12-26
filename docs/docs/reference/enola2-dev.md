# Enola2 Dev Reverse Proxy (`enola2-dev`)

The `services.enola2-dev` module configures Caddy HTTPS virtual hosts (`https://enola2-dev.home.vorburger.ch` for the main UI and `https://enola2-demo-dev.home.vorburger.ch` for the standalone demo site) in front of locally running frontend (`uiPort`, default `3000`), demo site (`demoPort`, default `3002`), and backend (`apiPort`, default `7070`) development servers, without opening raw development ports in the firewall.

## Difference from `services.enola`

Unlike [`services.enola`](enola.md) (`https://vaish.home.vorburger.ch`), which manages an automated systemd service and builder, `services.enola2-dev` starts **no** systemd services of its own:

- It is solely a Caddy reverse proxy in front of locally started development processes on `127.0.0.1:3000`, `127.0.0.1:3002`, and `127.0.0.1:7070`.
- `npm run dev` in `enola2ui` (and `./ui` in `enola2`) starts both `127.0.0.1:3000` and `127.0.0.1:3002` automatically (both bound strictly to loopback), while `./dev` in `enola2` starts `127.0.0.1:7070`.
- When those local development servers are not running, Caddy returns `502 Bad Gateway` for those virtual hosts.
- Keeping it in a separate module keeps interactive development configuration decoupled from `vaish.home.vorburger.ch`.

## Architecture & Security

1. **Same-Origin HTTPS Routing**:
   - NixOS `security.acme` (`lego` with Google Cloud DNS) obtains the wildcard Let's Encrypt certificate (`home.vorburger.ch` / `*.home.vorburger.ch`), and Caddy terminates TLS on port `443`.
   - On `enola2-dev.home.vorburger.ch`, `/v1/*`, `/widget/*`, and `/ws` are proxied to `127.0.0.1:7070` (`apiPort`), and all other requests (including WebSocket upgrades) go to `127.0.0.1:3000` (`uiPort`) with `X-Demo-Site-Origin: https://<demoHostName>` set for local cross-linking.
   - On `enola2-demo-dev.home.vorburger.ch`, `/v1/*`, `/widget/*`, and `/ws` go to `127.0.0.1:7070` (`apiPort`), widget and Vite dev assets (`/widget.js`, `/widget`, `/demos/*`, `/src/*`, `/components/*`, `/lib/*`, `/@*`, `/node_modules/*`, `/assets/*`, `/favicon*`, `/images/*`) go to `127.0.0.1:3000` (`uiPort`), and demo site pages go to `127.0.0.1:3002` (`demoPort`) with `X-UI-Origin: https://<hostName>` set for local cross-linking.
   - Because access goes through Caddy over HTTPS (`80`/`443`), it works across home WiFi and [WireGuard](wireguard.md) (including restricted peers permitted only ports `80`/`443`) without exposing development ports directly.

2. **Passkey SSO Protection (`requireAuth = true`)**:
   - By default, both virtual hosts are gated by Tinyauth + Pocket ID Passkey SSO ([sso.md](sso.md)) inside Caddy `route { ... }` blocks.
   - `import strip_remote_headers` removes any client-supplied `Remote-*` headers before `forward_auth` validates the Tinyauth session cookie (`127.0.0.1:3030`) and copies verified `Remote-User`, `Remote-Name`, `Remote-Email`, and `Remote-Sub` identity headers upstream (omitting `Remote-Groups`, which is stripped by `strip_remote_headers`).
   - `header_up -Authorization` is applied on the `forward_auth` sub-request so upstream `Authorization` headers do not collide with Tinyauth while still passing through untouched to the local backend.
   - NixOS assertions fail evaluation if `services.caddy-extra.enable` is `false`, or if `requireAuth = true` while `services.tinyauth-extra.enable` is `false`.

## Configuration

Enable in host configuration (e.g. `titan.nix`):

```nix
services.enola2-dev.enable = true;
```

## Options

- `services.enola2-dev.enable`: Whether to enable the Caddy reverse proxy vhosts for local Enola2 development (defaults to `false`).
- `services.enola2-dev.hostName`: Caddy virtual host name for the main dev UI (defaults to `"enola2-dev.home.vorburger.ch"`).
- `services.enola2-dev.uiPort`: Local frontend dev server port (defaults to `3000`).
- `services.enola2-dev.apiPort`: Local backend dev server port (defaults to `7070`).
- `services.enola2-dev.demoHostName`: Caddy virtual host name for the local demo site (defaults to `"enola2-demo-dev.home.vorburger.ch"`).
- `services.enola2-dev.demoPort`: Local demo site dev server port (defaults to `3002`).
- `services.enola2-dev.requireAuth`: Whether to gate access via Tinyauth + Pocket ID Passkey SSO (defaults to `true`).
