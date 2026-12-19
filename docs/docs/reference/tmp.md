# Temporary Files (`/tmp`)

The `services.tmp` module (defined in `modules/services/tmp.nix` and enabled by default via `modules/hosts/_common.nix`) configures a safe `/tmp` cleanup policy that **never deletes files mid-uptime** while still aging out stale files on reboot.

## Background

On NixOS (and most systemd-based Linux distributions), `/etc/tmpfiles.d/tmp.conf` ships with:

```text
q /tmp 1777 root root 10d
q /var/tmp 1777 root root 30d
```

Every day, `systemd-tmpfiles-clean.timer` runs `systemd-tmpfiles --clean`, deleting entries in `/tmp` whose `atime`, `mtime`, and (for non-directories) `ctime` are older than 10 days.

### The Brave / Chromium `ProcessSingleton` Crash

On `titan`, Brave Browser (`PID 5168`) was running for over 3.5 weeks when clicking an external URL from a terminal suddenly killed the entire browser with `SIGKILL` (no coredump, no Crashpad report, no OOM kill):

1. Brave started and created `/tmp/org.chromium.Chromium.JsZUW2/` containing `SingletonSocket` (listening UNIX socket) and `SingletonCookie` (symlink).
2. After >10 days without an external URL handoff, `systemd-tmpfiles-clean.service` **deleted `SingletonCookie`**. `SingletonSocket` survived because `systemd-tmpfiles` skips active sockets listed in `/proc/net/unix`.
3. When a second Brave process launched to forward a URL to the running browser, `ProcessSingleton::NotifyOtherProcess()` failed cookie validation, retried for 20 seconds, assumed the healthy browser was hung, and sent `SIGKILL` to `PID 5168`.

Other Chromium/Electron applications (such as Antigravity and VS Code, which use `/tmp/scoped_dir*/SingletonCookie`) share the same pattern, and other long-running applications keep lockfiles or state in `/tmp` that break if deleted mid-session.

## Upstream References

- [`systemd/systemd#30760`](https://github.com/systemd/systemd/issues/30760) — _"systemd-tmpfiles deletes open files"_: documents systemd's design stance that `/tmp` is age-cleaned scratch space per FHS, and that checking all open file descriptors globally is impractical. Per-user session IPC belongs in `$XDG_RUNTIME_DIR` (`/run/user/$UID`).
- [Chromium Issue 40912479](https://issues.chromium.org/issues/40912479) — _"Crashed while attempting to open links from another application"_: tracks `ProcessSingleton` failing when periodic temp cleaners remove `SingletonCookie` while `SingletonSocket` remains active (fixed upstream by falling back to verifying `0700` directory ownership and kernel `SO_PEERCRED` peer credentials).

## Why Not `boot.tmp.cleanOnBoot = true` or `boot.tmp.useTmpfs = true`?

- NixOS defaults `boot.tmp.cleanOnBoot` to `false` to avoid surprising data loss and to preserve recent files in `/tmp` across crashes or reboots for debugging and forensics.
- Setting `boot.tmp.useTmpfs = true` does **not** disable `systemd-tmpfiles-clean`'s 10-day rule on its own, wipes crash forensics on every reboot, and risks running out of RAM during large Nix builds or extractions.

## Our Policy: Boot-Only 30-Day Aging

Instead of hardcoding app-specific `x /tmp/.../Singleton*` exclusion globs, `services.tmp` sets a generic host-wide policy:

1. **No mid-uptime `/tmp` deletion:** Adds `"q /tmp 1777 root root -"` to `systemd.tmpfiles.rules` (written into `00-nixos.conf`, which sorts lexicographically before `tmp.conf`), overriding `/tmp`'s cleanup age from `10d` to `-`. `/var/tmp` keeps systemd's default `30d` cleanup.
2. **Preserve recent `/tmp` across reboots:** Keeps `boot.tmp.cleanOnBoot = false;`.
3. **Clean stale `/tmp` at boot only:** `tmp-clean-on-boot.service` runs `systemd-tmpfiles --clean` with `services.tmp.bootCleanAge` (default `"30d"`) strictly during boot, before `multi-user.target`, `display-manager.service`, and `systemd-user-sessions.service`.
   - `ExecCondition` checks `! systemctl is-active --quiet multi-user.target`, paired with `RemainAfterExit = true` and `restartIfChanged = false`, so the unit never runs mid-uptime (including during the initial `nixos-rebuild switch`).
   - Current-boot private directories (`/tmp/systemd-private-%b-*`) are explicitly excluded in the boot cleanup config.

The trade-off is that during very long uptimes without rebooting, leaked files in `/tmp` will not be pruned automatically until the next reboot. Monitoring and alerting for `/tmp` (and root `/`) free space is tracked in [todo.md](../todo.md#monitoring).

## Configuration

`services.tmp` is enabled by default on all hosts via `modules/hosts/_common.nix`. To customize the boot cleanup age threshold:

```nix
services.tmp.bootCleanAge = "14d";
```

## Diagnostics & Verification

Check the active `tmpfiles.d` rules affecting `/tmp` and `/var/tmp`:

```bash
systemd-tmpfiles --cat-config | grep -E '/tmp|/var/tmp'
```

Inspect the boot-only cleanup service and the daily timer:

```bash
systemctl status tmp-clean-on-boot.service systemd-tmpfiles-clean.timer
journalctl -u tmp-clean-on-boot.service -u systemd-tmpfiles-clean.service
```
