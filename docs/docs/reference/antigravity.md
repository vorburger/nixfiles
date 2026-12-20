# Google Antigravity

This document covers how `nixfiles` installs and configures Google Antigravity on NixOS, known NixOS Terminal Sandbox limitations and workarounds, and the recommended Git worktree workflow for parallel Nix builds.

## Installation & Packaging

The `antigravity` flake input points to [`github:Hy4ri/antigravity-flake`](https://github.com/Hy4ri/antigravity-flake) and is declared in `modules/tools/antigravity.nix` with `inputs.nixpkgs.follows = "nixpkgs"`.

- **Desktop App (Hub)**: Exposed as `packages.antigravity` in `modules/packages/antigravity.nix` and installed via `modules/profiles/personalities/ui.nix` (used by desktop workstations `ixo` and `titan`).
- **CLI (`agy`)**: Installed as `inputs.antigravity.packages.<system>.antigravity-cli` via `modules/profiles/personalities/workstation.nix`, which also imports `self.nixosModules.antigravity`.

### Comparing the Three Nix Packaging Sources

There are currently three main ways to install Google Antigravity on NixOS:

| Source                                                                                           | Packages Provided                                                                                                                                             | Update Cadence                                                                                                                                                           | Linux Packaging & `sbox` Status                                                                                                                                                                                                                                                                                                  |
| ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [`Hy4ri/antigravity-flake`](https://github.com/Hy4ri/antigravity-flake) **(used by `nixfiles`)** | `antigravity` (Hub, `antigravity-app`), `antigravity-cli` (`agy`, default), `antigravity-ide`, `antigravity-fhs` (IDE in FHS), `antigravity-sdk` (Python SDK) | Auto-updates daily via GitHub Actions (`version.json`); tracks latest upstream independently of `nixpkgs` (e.g., Hub `2.42.0`, CLI `1.6.1`, IDE `2.10.0`, SDK `0.1.24`). | `autoPatchelfHook` for Hub, CLI, IDE, and SDK (`buildFHSEnv` only for `antigravity-fhs`). Upstream `sbox` launcher and `hub.nix` cleanups proposed in [`Hy4ri/antigravity-flake#15`](https://github.com/Hy4ri/antigravity-flake/pull/15) and [`Hy4ri/antigravity-flake#16`](https://github.com/Hy4ri/antigravity-flake/pull/16). |
| [`jacopone/antigravity-nix`](https://github.com/jacopone/antigravity-nix) _(previously used)_    | `google-antigravity` (Hub, default), `google-antigravity-ide`, `google-antigravity-cli` (`agy`), plus `-no-fhs` GUI variants                                  | Auto-updates daily via GitHub Actions (`artifacts/versions.json`) with tagged releases (currently Hub `2.42.0`, CLI `1.6.1`, IDE `2.10.0`).                              | Wraps GUI apps in `buildFHSEnv` by default (with `-no-fhs` `autoPatchelfHook` variants). Already ships a NixOS `sbox` launcher (`pkgs/agy-wrapper.sh`) for `agy` ([`jacopone/antigravity-nix#167`](https://github.com/jacopone/antigravity-nix/issues/167)).                                                                     |
| [`NixOS/nixpkgs`](https://github.com/NixOS/nixpkgs) (`nixos-unstable`)                           | `antigravity-hub`, `antigravity-cli`, `antigravity-ide` (`buildVscode`), `antigravity-acp` (`agy_acp_server`)                                                 | PR-driven updates; lags behind daily-updated flakes (e.g., Hub `2.38.0`, CLI `1.5.29` at the time of writing) and requires bumping `nixpkgs`.                            | `autoPatchelfHook` (with `makeShellWrapper` + `NIXOS_OZONE_WL` for `antigravity-hub`). Hits the exact same NixOS `sbox` sandbox issue ([`NixOS/nixpkgs#593591`](https://github.com/NixOS/nixpkgs/issues/593591)).                                                                                                                |

History and rationale for staying on `Hy4ri/antigravity-flake`:

- `nixfiles` originally used `jacopone/antigravity-nix` and switched to `Hy4ri/antigravity-flake` in August 2026 (`839cca4`) when `jacopone/antigravity-nix` fell behind on Antigravity 2.x releases ([`jacopone/antigravity-nix#84`](https://github.com/jacopone/antigravity-nix/issues/84), later resolved).
- Staying on `Hy4ri/antigravity-flake` lets `nixfiles` track daily Antigravity releases via `nix flake update antigravity` without bumping `nixpkgs`, keeps Hub on `autoPatchelfHook` (avoiding `buildFHSEnv`'s `no_new_privileges` and nested-namespace issues), and includes `antigravity-sdk`.
- `jacopone/antigravity-nix` is still cited below solely as upstream prior art for its `agy` NixOS `sbox` launcher ([`jacopone/antigravity-nix#167`](https://github.com/jacopone/antigravity-nix/issues/167)), not as an active flake input.

## Declarative MCP Server Configuration

`modules/tools/antigravity.nix` declaratively generates `~/.gemini/config/mcp_config.json` (mode `0600`) via the Home Manager activation script `home.activation.antigravity-mcp-config`, and symlinks it to `~/.gemini/antigravity/mcp_config.json` and `~/.gemini/antigravity-ide/mcp_config.json`.

Configured MCP servers:

- **`nix`**: Runs `nix run github:utensils/mcp-nixos --`.
- **`context7`**: Connects to the remote HTTP endpoint `https://mcp.context7.com/mcp`.
- **`github`**: Runs locally over stdio through `github-mcp-server-wrapper`, reading `/run/secrets/github-mcp-pat` from tmpfs RAM at launch (see [GitHub MCP & Machine Account](github-mcp.md)).
- **`google-analytics` & `google-search-console`**: Run via `uvx`, reading `/run/secrets/cloud-seo` (see [Secrets Management](secrets.md)).

## NixOS Terminal Sandbox Setup & Root Cause

With `Settings -> Agent -> Permissions` set to `Auto` (Terminal Sandbox enabled), two earlier failure symptoms turned out to be two halves of the exact same missing NixOS read-only mounts inside Antigravity's built-in `sbox` mount namespace (compiled directly into `language_server` and `agy`, rather than invoking external `bwrap`):

- `sbox` mounts standard FHS directories, the conversation's workspace folders, and paths explicitly allowed by `read_file(...)` / `write_file(...)` permission grants.
- It does **not** mount `/nix`, `/run/current-system`, `/etc/static`, `/etc/profiles`, or Nix user profiles by default.

| Symptom                                                                                                                                                                                 | Root Cause                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `connecting to sandbox server: read unix @->@: recvmsg: connection reset by peer (sandbox setup: exec /proc/self/exe: no such file or directory)` (and `localcert: no CA bundle found`) | `autoPatchelfHook` sets `PT_INTERP` on `language_server` and `agy` to `/nix/store/...-glibc-.../lib/ld-linux-x86-64.so.2`, and `/etc/ssl/certs/ca-certificates.crt` symlinks through `/etc/static` into `/nix/store`. Without `/nix` (and `/etc/static`) mounted, `sbox` crashes before starting. Previously this only showed up in built-in **New Worktree** mode (`~/.gemini/antigravity/worktrees/...`) because the `nixfiles` project had `file:///nix` in its local workspace folders (`projectResources`), which built-in worktree environments did not inherit. |
| `Command failed to run: remote error: run bash: exec: "bash": executable file not found in $PATH.`                                                                                      | Even when `/nix` was mounted, `/run/current-system` (where `bash` lives at `/run/current-system/sw/bin/bash`) and `/etc/profiles` (where Home Manager CLI tools live) were not mounted into `sbox`. NixOS `/bin` only contains `sh` and `login`, and `/usr/bin` only contains `env`.                                                                                                                                                                                                                                                                                   |

### Verified Fix: Global `read_file(...)` Allow Rules

Keep Terminal Sandbox **enabled** (write sandboxing, network isolation, and `/run/secrets` isolation remain active; `services.envfs` and `/bin/bash` symlinks are **not** needed). In Antigravity Hub, open **Settings -> General -> Global Permissions** (stored in `~/.gemini/config/config.json` under `userSettings.globalPermissionGrants.allow`) and add:

- `read_file(/nix/store)` and `read_file(/nix/var/nix/profiles)` (**recommended least-privilege**, see security comparison below)
- `read_file(/run/current-system)`
- `read_file(/etc/static)`
- `read_file(/etc/profiles)`
- `read_file(/home/<user>/.nix-profile)`
- `read_file(/home/<user>/.local/state/nix/profiles)`

#### Security Comparison: `read_file(/nix)` vs `read_file(/nix/store)` + `read_file(/nix/var/nix/profiles)`

On NixOS hosts where the user is in `nix.settings.trusted-users` (this host's `/etc/nix/nix.conf` has `trusted-users = root vorburger`), granting `read_file(/nix)` has a major security trade-off:

- **`read_file(/nix)`**: Exposes `/nix/var/nix/daemon-socket/socket` inside `sbox` (Linux permits `connect()` on Unix domain sockets even under a read-only bind mount). Because `vorburger` is a Nix `trusted-user`, any sandboxed command talking to the root-owned `nix-daemon` can pass `--option sandbox false`, `--option extra-sandbox-paths ...`, or `--option post-build-hook ...` — effectively escaping the terminal sandbox to `root`, reading host secrets (such as `/run/secrets/*`), and bypassing network isolation. Even for non-trusted users, `nix-daemon` allows outbound network fetches via fixed-output derivations and exposes `/nix/var/nix/db/db.sqlite`.
- **`read_file(/nix/store)` + `read_file(/nix/var/nix/profiles)` (recommended)**: Does **not** expose the daemon socket or Nix database. Write, network, and `/run/secrets` isolation remain intact while all installed tools (`bash`, `git`, `rg`, `jq`, `nix eval --expr`) work inside `sbox`. The only trade-off is that commands talking to `nix-daemon` (`nix build`, `nix develop`, `nix fmt`) must run with `BypassSandbox: true`.

For the `agy` CLI, add the equivalent read-only rules to `~/.gemini/antigravity-cli/settings.json` under `permissions.allow` (as implemented in [`jacopone/antigravity-nix#167`](https://github.com/jacopone/antigravity-nix/issues/167)).

Verified live inside the sandbox (without `BypassSandbox`):

- `/run/current-system/sw/bin/bash`
- `/etc/profiles/per-user/<user>/bin/git`, `rg`, `jq`, and `/run/current-system/sw/bin/nix` (Lix 2.94.3)
- `/etc/ssl/certs/ca-certificates.crt` readable (`CA_BUNDLE=OK`)
- `nix eval --expr '1 + 1'`, `nix fmt`, and `nix build --no-link .#checks.x86_64-linux.{documentation,markdownlint,lychee,treefmt}` all succeeded
- `/run/secrets/github-mcp-pat` remained blocked (`SECRETS_BLOCKED`)
- Removing `file:///nix` from `nixfiles` workspace folders still kept sandboxed `git status` and `nix eval` working via global `read_file(...)` rules alone

### Managing `~/.gemini/config/config.json`

Antigravity Hub mutates `~/.gemini/config/config.json` at runtime (plugins, sidecars, and UI "Always Allow" grants) and stores host-specific values such as `remoteControlHostname`. Because of that, neither a read-only Home Manager `/nix/store` symlink nor a plain `dotfiles` symlink is a good fit for this file.

`modules/tools/antigravity.nix` therefore uses a non-destructive `jq` merge in `home.activation.antigravity-sandbox-config` to ensure the least-privilege NixOS `read_file(...)` rules exist in `userSettings.globalPermissionGrants.allow` without overwriting other settings or permissions (while respecting an existing `read_file(/nix)` without duplicating subpaths). It carries an inline comment linking to [`NixOS/nixpkgs#593591`](https://github.com/NixOS/nixpkgs/issues/593591), [`jacopone/antigravity-nix#167`](https://github.com/jacopone/antigravity-nix/issues/167), and [`Hy4ri/antigravity-flake#15`](https://github.com/Hy4ri/antigravity-flake/pull/15), and can be removed once Google fixes `sbox` natively or `nixfiles` bumps `antigravity` past PR #15.

Because Antigravity Hub caches `config.json` in memory and writes it back on settings changes or exit, avoid editing `~/.gemini/config/config.json` while Hub is running: either remove grants via **Settings -> General -> Global Permissions** in the UI, or **quit Antigravity Hub completely** before editing the file on disk and relaunching. (Once [`Hy4ri/antigravity-flake#15`](https://github.com/Hy4ri/antigravity-flake/pull/15) merges, its launcher runs before Hub starts, avoiding that race.)

### Upstream Packaging Notes (`Hy4ri/antigravity-flake`)

Concrete packaging improvements identified for [`Hy4ri/antigravity-flake`](https://github.com/Hy4ri/antigravity-flake):

- **`cli.nix`**: Add a Linux launcher wrapper (modeled on `jacopone/antigravity-nix`'s `pkgs/agy-wrapper.sh`) that safely ensures the NixOS `read_file(...)` rules exist in `~/.gemini/antigravity-cli/settings.json`, warning without modifying read-only files or Home Manager Nix-store symlinks.
- **`hub.nix`**: Evaluate adding a safe launcher or README documentation for `~/.gemini/config/config.json`; replace global `--prefix LD_LIBRARY_PATH` (which leaks into child processes including terminal commands and `nix`) with `autoPatchelfHook`'s `runtimeDependencies` + `appendRunpaths`; set `dontWrapGApps = true` and pass `"''${gappsWrapperArgs[@]}"` to avoid `wrapGAppsHook3` double-wrapping; consider adding `NIXOS_OZONE_WL` Wayland flags.
- **`flake.nix`**: Deduplicate `antigravity-fhs` between `packages` and `overlays`. Keep Hub on `autoPatchelfHook` rather than `buildFHSEnv` (`no_new_privileges` breaks `sudo` and risks nested namespace conflicts).

## Git Worktrees & Parallel Nix Builds

The recommended workflow for running parallel Antigravity conversations on NixOS keeps worktrees aligned with `AGENTS.md`:

1. Prefer repo-local worktrees under `.worktrees/<branch>` per `AGENTS.md`. Re-testing built-in **New Worktree** mode (`~/.gemini/antigravity/worktrees/...`) confirmed that the NixOS `read_file(...)` rules resolve `sbox` setup, `bash`, and `git` completely, **but** built-in worktrees hit a separate non-NixOS Antigravity sandbox limitation (affecting all Linux users): `git status` fails with `fatal: not a git repository: (null)` because the worktree's `.git` pointer references the main repo's `.git/worktrees/...` directory, which is outside the worktree sandbox mount. Report this via the in-app Feedback UI (suggesting `sbox` also mount the resolved `gitdir:` target / common `.git` dir when a workspace contains a `.git` file).
2. Create repo-local worktrees under `.worktrees/<branch>` (already gitignored in `.gitignore` and documented in `AGENTS.md`):

   ```bash
   git worktree add .worktrees/<branch> -b <branch>
   ```

   Alternatively, start a normal local conversation on `nixfiles` and instruct the agent to create and work inside `.worktrees/<branch>`.

3. Start a normal (local, non-worktree) conversation on `nixfiles` pointing the agent at `.worktrees/<branch>`, or open `.worktrees/<branch>` directly as a project.
4. Run parallel Nix builds freely across worktrees: the Nix daemon locks `/nix/store` derivations safely and `nix-fast-build` uses isolated temporary GC roots per run, so running `nix develop --command nix-fast-build --fail-fast --flake .#checks.x86_64-linux` in `.worktrees/<branch>` while working or running `nh os switch .` on `main` works cleanly.
5. Keep these Nix + worktree habits in mind:
   - Always `git add` (or `git add -N`) newly created files inside the worktree before running `nix-fast-build` or `nix flake check` (Nix flakes ignore untracked files).
   - Each worktree gets its own `.direnv` / `nix develop` cache on first entry (`direnv allow`).
   - Avoid running concurrent `nix flake update` or `nix run .#write-flake` edits on branches that will conflict; merge one branch to `main` first, then rebase the other if `flake.lock` changed.
6. Clean up worktrees when finished (including any unused Antigravity-managed worktrees):

   ```bash
   git worktree list
   git worktree remove .worktrees/<branch>
   git branch -d <branch>
   ```

## Pending Action Items & Status

| Status                | Action Item                                                                                           | Notes                                                                                                                                                                                                                                                                                                                     |
| --------------------- | ----------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Done                  | Diagnose NixOS `sbox` root cause & verify global `read_file(...)` rules in local `nixfiles` workspace | Verified `bash`, `git`, `nix`, `rg`, `jq`, CA bundle, `nix eval`, `nix fmt`, and doc checks inside sandbox with `/run/secrets` still blocked.                                                                                                                                                                             |
| Done                  | Remove `file:///nix` from `nixfiles` workspace folders & re-test built-in **New Worktree** mode       | Global rules alone keep local sandboxed `git status` & `nix eval` working. New Worktree mode passes NixOS `sbox` setup and resolves `bash`/`git`, but hits a separate non-NixOS sandbox limitation (`fatal: not a git repository: (null)` because backing `.git` is not mounted).                                         |
| In Progress (PR open) | Upstream PR #1 (`fix/nixos-sandbox`) in `Hy4ri/antigravity-flake`                                     | [`Hy4ri/antigravity-flake#15`](https://github.com/Hy4ri/antigravity-flake/pull/15) by `@vorburger-agent`: shared `nix-sandbox-setup.nix` for `cli.nix` & `hub.nix`, `dontWrapGApps = !isDarwin`, `README.md`. Verified live (`nix run .#antigravity-cli -- --version` quiet on 2nd run).                                  |
| In Progress (PR open) | Upstream PR #2 (`refactor/hub-packaging-cleanups`) in `Hy4ri/antigravity-flake`                       | [`Hy4ri/antigravity-flake#16`](https://github.com/Hy4ri/antigravity-flake/pull/16) by `@vorburger-agent`: replace global `LD_LIBRARY_PATH` with `runtimeDependencies` + `appendRunpaths`, `dontWrapGApps = !isDarwin`, `NIXOS_OZONE_WL`, deduplicate `antigravity-fhs`. Rebase `hub.nix` `postFixup` if #15 merges first. |
| Done                  | Add non-destructive `jq` merge for NixOS sandbox rules in `modules/tools/antigravity.nix`             | `home.activation.antigravity-sandbox-config` ensures least-privilege `/nix/store` + `/nix/var/nix/profiles` rules; includes inline links and removal criteria (`Hy4ri/antigravity-flake#15`).                                                                                                                             |
| Pending               | Report non-NixOS built-in **New Worktree** `.git` sandbox bug to Google & clean up test worktree      | Submit via in-app Feedback UI (`fatal: not a git repository: (null)` because backing `.git` is unmounted), and remove `test_git_status_nixos`.                                                                                                                                                                            |
| Pending               | Review and clean up `userSettings.globalPermissionGrants.allow` in `~/.gemini/config/config.json`     | Do via UI or with Antigravity Hub fully closed; replace `read_file(/nix)` with `/nix/store` + `/nix/var/nix/profiles` and remove write GitHub MCP auto-allows and stale one-off grants.                                                                                                                                   |
| Pending               | Bump `antigravity` flake input once PR #15 and #16 merge                                              | Run `nix flake update antigravity` in `nixfiles`, then remove `home.activation.antigravity-sandbox-config` if desired.                                                                                                                                                                                                    |

## Links

- [Google Antigravity](https://antigravity.google/)
- [Google Antigravity Support](https://antigravity.google/support)
- [Hy4ri/antigravity-flake](https://github.com/Hy4ri/antigravity-flake)
- [Hy4ri/antigravity-flake#15: fix: add NixOS terminal sandbox read_file rules for cli and hub](https://github.com/Hy4ri/antigravity-flake/pull/15)
- [Hy4ri/antigravity-flake#16: refactor(hub): avoid LD_LIBRARY_PATH leak, fix double-wrap, add Wayland flags, deduplicate FHS](https://github.com/Hy4ri/antigravity-flake/pull/16)
- [NixOS/nixpkgs#593591: antigravity-hub terminal sandbox fails on NixOS](https://github.com/NixOS/nixpkgs/issues/593591)
- [jacopone/antigravity-nix#167: agy Linux terminal sandbox (sbox) fails on NixOS](https://github.com/jacopone/antigravity-nix/issues/167)
- [jacopone/antigravity-nix](https://github.com/jacopone/antigravity-nix)
- [NixOS/nixpkgs antigravity-hub](https://github.com/NixOS/nixpkgs/tree/nixos-unstable/pkgs/by-name/an/antigravity-hub)
- [GitHub MCP & Machine Account](github-mcp.md)
- [Secrets Management](secrets.md)
