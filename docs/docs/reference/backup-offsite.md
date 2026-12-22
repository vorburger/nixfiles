# Offsite Backups (Google Drive with Restic and Rclone)

`services.backup-offsite` (`modules/services/backup-offsite.nix`) creates encrypted, deduplicated, versioned offsite backups on Google Drive using **Restic** over **Rclone** (`rclone:gdrive:<remotePath>`), with separate Restic repositories per tier (`services` first; `private` and `public` later).

## TL;DR

`services.backup` and `services.backup-offsite` are technically almost completely independent:

- **`services.backup`** ([backup.md](backup.md)): **Local, app-aware hot backups** from `/var/lib/<service>` to `/bardioc/services/<service>` (`sqlite3 .backup`, Prometheus TSDB snapshot API, `rsync`).
- **`services.backup-offsite`** (this page): **Encrypted, deduplicated offsite backups** to Google Drive (`restic` + `rclone`). **Not tied to ZFS** — backs up declared ZFS datasets (with optional ephemeral read-only snapshots), plain directories like `$HOME` via `extraPaths`, or both.

On `titan`, Phase 1 backs up `bardioc/services/enola`, `bardioc/services/pocket-id`, and `bardioc/services/prometheus` into `titan-backups/services` (ordered after `backup-enola.service`, `backup-pocket-id.service`, and `backup-prometheus.service`).

## 3-2-1-1-0 Backup Posture

| Rule                         | `services/*` (`enola`, `pocket-id`, `prometheus`) | `bardioc/private` (once added) | Notes                                                                                                                                                |
| :--------------------------- | :------------------------------------------------ | :----------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------- |
| **3 copies**                 | Yes (NVMe + ZFS mirror + Drive)                   | 2 copies (ZFS mirror + Drive)  | A ZFS mirror shares one pool/host; it protects against disk failure, not host loss.                                                                  |
| **2 media types**            | Yes (NVMe + HDD + Cloud)                          | Yes (HDD + Cloud)              | Well covered.                                                                                                                                        |
| **1 offsite**                | Yes (Google Drive)                                | Yes (Google Drive)             | Survives fire, theft, flood, or PSU failure.                                                                                                         |
| **1 air-gapped / immutable** | Not yet                                           | Not yet                        | `titan` holds read/write Drive creds for `forget --prune` (`--drive-use-trash=false`), so compromised `root` could wipe both local and Drive copies. |
| **0 errors (verified)**      | Yes                                               | Yes                            | Weekly `restic check --read-data-subset=5%` + `ntfy` alerts + restore tests.                                                                         |

An offline external USB HDD closes the remaining gaps (see [ToDo](#todo)).

## How it Works

- **ZFS consistency (optional)**: For `datasets`, verifies mount via `findmnt`, creates ephemeral read-only `@backup-offsite-<repo>`, mounts inside `PrivateMounts = true`, and cleans up via `trap EXIT`. When `datasets = [ ]`, `boot.zfs.package` and all ZFS logic are omitted.
- **Drive & power guardrails**: `--pack-size 64`, `--drive-chunk-size 64M`, `--drive-use-trash=false`, `--drive-stop-on-upload-limit`, `--max-transfer 700G`, `--tpslimit 8`, optional `bwlimit` (unthrottled by default), and `systemd-inhibit --what=sleep --mode=block`.
- **Schedule & retention**: Daily backup + `forget --prune` at `02:00` (`7d / 4w / 12m / 2y`); weekly `restic check --read-data-subset=5%` Sundays at `05:00`.
- **Secrets**: `rclone-gdrive.age` and `restic-gdrive-password.age` (`ragenix`, `titan` + admin keys). Per-run `rclone.conf` is copied (`0600`) to `$RUNTIME_DIRECTORY` so token refreshes never touch `/run/secrets`.
- **Monitoring**: Aggregated under `flock` into `backup-offsite.prom` (`backup_offsite_*`), shown on `/d/zfs`, alerted via Alertmanager → `ntfy` (`BackupOffsiteStale`, `BackupOffsiteFailed`, `BackupOffsiteCheckStale`, `BackupOffsiteCheckFailed`). See [monitoring.md](monitoring.md).

## One-Time Setup on `titan`

### 1. Create a Google Cloud OAuth Client (`drive.file` scope)

Using your own GCP OAuth Client ID avoids rate limits on Rclone's shared default client ID, and `scope = drive.file` restricts access to files/folders created by Rclone itself:

1. In Google Cloud Console, enable the **Google Drive API**.
2. On the **OAuth consent screen** (External), set publishing status to **In Production** so refresh tokens do not expire after 7 days (no Google verification required for personal use).
3. Under **Credentials**, create a **Desktop app** OAuth client ID and note `client_id` and `client_secret`.
4. Run (with `nix shell nixpkgs#rclone` if needed):

```bash
rclone authorize "drive" "<CLIENT_ID>" "<CLIENT_SECRET>" --drive-scope=drive.file
```

### 2. Encrypt secrets with `ragenix`

```bash
ragenix -e secrets/encrypted/rclone-gdrive.age
```

```ini
[gdrive]
type = drive
client_id = <CLIENT_ID>
client_secret = <CLIENT_SECRET>
scope = drive.file
token = <TOKEN_JSON>
```

```bash
ragenix -e secrets/encrypted/restic-gdrive-password.age
```

> **Disaster recovery**: Save an offline copy of the Restic password in `pass` or your recovery kit; without it the Drive repo cannot be decrypted.

### 3. Switch and run the initial backup

```bash
nh os switch .
systemctl list-timers 'backup-*'
sudo systemctl start backup-offsite-services.service
journalctl -u backup-offsite-services.service --no-pager
```

## Day-to-Day Usage & Restores

```bash
# List snapshots
sudo backup-offsite-services-restic snapshots

# Browse snapshots read-only (Ctrl-C to unmount)
mkdir -p /tmp/restic-mount
sudo backup-offsite-services-restic mount /tmp/restic-mount

# Test restore
sudo backup-offsite-services-restic restore latest --target /tmp/restore-test --include /bardioc/services/enola
diff -rq /bardioc/services/enola /tmp/restore-test/bardioc/services/enola
rm -rf /tmp/restore-test

# Manual integrity check
sudo systemctl start backup-offsite-services-check.service
journalctl -u backup-offsite-services-check.service --no-pager
```

## Disaster Recovery from Another Machine (No ZFS Required)

On any Linux/macOS host (e.g. `ixo`) with `restic` and `rclone`, decrypt `rclone-gdrive.age` and `restic-gdrive-password.age` using your admin YubiKey or portable identity:

```bash
export RCLONE_CONFIG=/path/to/rclone.conf
export RESTIC_REPOSITORY=rclone:gdrive:titan-backups/services
export RESTIC_PASSWORD_FILE=/path/to/restic-gdrive-password
restic snapshots
restic restore latest --target ./recovered
```

## Expanding to More Datasets or Non-ZFS Paths

- **More services**: Add `"bardioc/services/jellyfin"` and `"bardioc/services/nixarr"` to `services.backup-offsite.repos.services.datasets` (and matching `afterUnits`) in `modules/hosts/titan.nix`.
- **`bardioc/private`**: Add a separate `repos.private` block (`remotePath = "titan-backups/private"`, `datasets = [ "bardioc/private" ]`).
- **`bardioc/public`**: Add a separate `repos.public` block (`remotePath = "titan-backups/public"`, `datasets = [ "bardioc/public" ]`); optionally set `bwlimit = "20M"` during initial multi-TB seed.
- **Non-ZFS paths (e.g. `$HOME` on `ixo`)**: Omit `datasets` and set `extraPaths = [ "/home/vorburger" ]` + `exclude = [ ".cache" "**/node_modules" ]` (after adding the host to the secret `hosts` list).

## ToDo

1. Expand `services.backup-offsite` on `titan` from `enola` + `pocket-id` + `prometheus` to `jellyfin`, `nixarr`, `bardioc/private`, and `bardioc/public` after provisioning `rclone-gdrive.age` and `restic-gdrive-password.age`.
1. **External USB HDD cold backup** (adds value well beyond root-compromise protection):
   - **Air-gapped immutability**: Physically unplugged, so ransomware, a compromised `root` shell on `titan`, or a buggy prune/sync script cannot delete or encrypt it.
   - **Cloud provider / account independence**: Protects against Google account lock-out/suspension, MFA recovery failures, billing lapses, or Drive API/policy changes.
   - **True 3rd copy for `bardioc/private`**: Completes classic 3-2-1 (a ZFS mirror protects against disk failure on one host, not an independent 3rd copy).
   - **Fast, offline multi-TB restore (RTO)**: Restores locally at ~150–200 MB/s with zero internet dependency instead of spending days pulling TBs over home broadband and Google Drive API limits.
   - **Optional native ZFS replication (`syncoid` / `zfs send -w`)**: Preserves exact encrypted ZFS datasets, properties, and full Sanoid snapshot history (or hosts a second offline Restic repo), and becomes a second offsite copy if stored elsewhere.
1. Backup `$HOME` (to ZFS via `syncoid` as [discussed with Gemini](https://gemini.google.com/app/8e54cb881caec7f8), or directly offsite via `services.backup-offsite` `extraPaths`).
1. Backup Antigravity Config and Conversations; share between Workstation & Laptop? (May not be easily possible without merging its SQLite DB.)
1. ZFS send/receive from NUC + Laptop to NAS `/zfs/michi/backup/vinea`? (Requires `$HOME` on ZFS on NUC + Laptop.)
