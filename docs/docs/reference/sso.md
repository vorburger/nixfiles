# Passkey SSO (Pocket ID + Tinyauth + Caddy)

This document describes the self-hosted Passkey (WebAuthn) Single Sign-On stack for `*.home.vorburger.ch`, configured via `modules/services/pocket-id-extra.nix`, `modules/services/tinyauth-extra.nix`, and `modules/services/caddy.nix`.

## Architecture

1. **Pocket ID (`services.pocket-id-extra`, `https://id.home.vorburger.ch`)**:
   - Passkey-only OpenID Connect (OIDC) identity provider (`127.0.0.1:1411`).
   - State is stored in SQLite under `/var/lib/pocket-id/data/pocket-id.db`.
   - Encryption key is loaded via systemd `LoadCredential` (`credentials.ENCRYPTION_KEY`) from `/run/secrets/pocket-id-encryption-key` (`secrets/encrypted/pocket-id-encryption-key.age`).
   - Apps that natively support OIDC (such as Grafana) can connect directly to Pocket ID.

2. **Tinyauth (`services.tinyauth-extra`, `https://auth.home.vorburger.ch`)**:
   - Lightweight Caddy `forward_auth` proxy (`127.0.0.1:3030`, avoiding port `3000` used by Grafana).
   - Configured with `AUTH_SECURECOOKIE = true`, `AUTH_TRUSTEDPROXIES = "127.0.0.1/32,::1/128"`, and `OAUTH_AUTOREDIRECT = "pocketid"` so unauthenticated browser visits jump directly to Pocket ID Passkey sign-in.
   - OIDC client credentials are loaded via systemd `EnvironmentFile` from `/run/secrets/tinyauth-env` (`secrets/encrypted/tinyauth-env.age`).

3. **Caddy `(sso_auth)` Snippet & Protected Virtual Hosts**:
   - Caddy defines reusable `(strip_remote_headers)` and `(sso_auth)` snippets when `services.tinyauth-extra.enable = true`.
   - `https://hello.home.vorburger.ch` is protected by `(sso_auth)` and echoes `"hello, caddy!"` along with the injected `Remote-User`, `Remote-Name`, `Remote-Email`, `Remote-Groups`, and `Remote-Sub` headers so the full Passkey + `forward_auth` flow can be verified independently.
   - `https://vaish.home.vorburger.ch` is protected by `(sso_auth)` (with `/v1/*` `X-API-Key` requests bypassing interactive browser SSO while still stripping forged `Remote-*` headers) and passes `X-Origin-Secret` from `/run/secrets/enola-origin-secret` to Enola2 (see [enola.md](enola.md)).
   - `https://grafana.home.vorburger.ch` is protected by `(sso_auth)` and wired into Grafana `[auth.proxy]` (see [monitoring.md](monitoring.md#auth)).
   - `https://logs.home.vorburger.ch` is strictly protected by `(sso_auth)` for the read-only Grafito systemd journal viewer (see [logs.md](logs.md)).
   - `https://vorbflix.home.vorburger.ch` (Jellyfin) and `https://seerr.home.vorburger.ch` (Seerr) intentionally do **not** use `(sso_auth)` so native apps and existing built-in user accounts keep working untouched.

## Initial Setup Checklist (on `titan`)

After enabling `services.pocket-id-extra` and `services.tinyauth-extra` and switching NixOS:

1. **Deploy the configuration on `titan`**:

   ```bash
   nh os switch .
   ```

2. **Initialize Pocket ID**:
   - Open <https://id.home.vorburger.ch/setup> in your browser and register your admin Passkey.

3. **Create the Tinyauth OIDC Client in Pocket ID**:
   - In Pocket ID, go to **OIDC Clients** and click **Add OIDC Client**.
   - Name: `Tinyauth` (or similar).
   - Callback / Redirect URL: `https://auth.home.vorburger.ch/api/oauth/callback/pocketid`.
   - Copy the generated Client ID and Client Secret.

4. **Update `secrets/encrypted/tinyauth-env.age`**:

   ```bash
   ragenix -e secrets/encrypted/tinyauth-env.age
   ```

   Replace the placeholders with the real values from Pocket ID:

   ```env
   TINYAUTH_OAUTH_PROVIDERS_POCKETID_CLIENTID=<client-id>
   TINYAUTH_OAUTH_PROVIDERS_POCKETID_CLIENTSECRET=<client-secret>
   ```

   Commit the updated secret, run `nh os switch .` on `titan`, and verify `tinyauth.service` restarted cleanly (`journalctl -u tinyauth -n 50 --no-pager`).

5. **Verify End-to-End Login**:
   - Open <https://hello.home.vorburger.ch>.
   - Confirm it redirects through Tinyauth &rarr; Pocket ID, prompts for your Passkey, and then displays `hello, caddy!` along with populated `Remote-User`, `Remote-Name`, `Remote-Email`, `Remote-Groups`, and `Remote-Sub` values.

## Protecting Caddy Virtual Hosts

Always import `(sso_auth)` inside a **`route { ... }`** block. Caddy's default directive order runs `forward_auth` _before_ `request_header`, so without `route { ... }`, stripping client-supplied `Remote-*` headers would execute _after_ `forward_auth` and erase the trusted headers copied from Tinyauth:

```caddyfile
app.home.vorburger.ch {
  route {
    import sso_auth
    reverse_proxy 127.0.0.1:8080
  }
}
```

## Backups

`services.backup.jobs.pocket-id` is configured on `titan` with `srcDir = "/var/lib/pocket-id"` and `sqliteDbs = [ "data/pocket-id.db" ]`. Before enabling or switching it on `titan`, ensure the ZFS dataset exists so systemd's generated `.mount` unit succeeds:

```bash
sudo zfs create -p bardioc/services/pocket-id
sudo zfs set mountpoint=legacy bardioc/services/pocket-id
sudo chattr -i /bardioc/services
sudo mkdir -p /bardioc/services/pocket-id
sudo chattr +i /bardioc/services
```

> [!IMPORTANT]
> Keep `secrets/encrypted/pocket-id-encryption-key.age` across restores: Pocket ID encrypts sensitive database columns and signing keys with `ENCRYPTION_KEY`, so restoring `data/pocket-id.db` requires the same encryption key.
