# Google Antigravity

This document covers how `nixfiles` installs and configures Google Antigravity on NixOS, known NixOS Terminal Sandbox limitations and workarounds, and the recommended Git worktree workflow for parallel Nix builds.

## Installation & Packaging

The `antigravity` flake input points to [`github:Hy4ri/antigravity-flake`](https://github.com/Hy4ri/antigravity-flake) and is declared in `modules/tools/antigravity.nix` with `inputs.nixpkgs.follows = "nixpkgs"`.

- **Desktop App (Hub)**: Exposed as `packages.antigravity` in `modules/packages/antigravity.nix` and installed via `modules/profiles/personalities/ui.nix` (used by desktop workstations `ixo` and `titan`).
- **CLI (`agy`)**: Installed as `inputs.antigravity.packages.<system>.antigravity-cli` via `modules/profiles/personalities/workstation.nix`, which also imports `self.nixosModules.antigravity`.

### Why `Hy4ri/antigravity-flake` Instead of `NixOS/nixpkgs`

`NixOS/nixpkgs` also packages `antigravity-hub`, `antigravity-cli`, and `antigravity-ide`, but `Hy4ri/antigravity-flake` auto-updates daily via GitHub Actions (for example, Hub `2.42.0` and CLI `1.6.1` vs `nixpkgs` `2.38.0` and `1.5.29` at the time of writing). Staying on `Hy4ri/antigravity-flake` lets `nixfiles` track the latest Antigravity releases via `nix flake update antigravity` without having to bump `nixpkgs`. In addition, `nixpkgs` hits the exact same NixOS `sbox` sandbox issue (tracked in [`NixOS/nixpkgs#593591`](https://github.com/NixOS/nixpkgs/issues/593591)).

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

- `read_file(/nix)` (exposes `/nix/store`, `/nix/var/nix/profiles`, and `/nix/var/nix/daemon-socket/socket` so `nix` CLI commands work inside the sandbox; for stricter isolation without `nix-daemon` access inside the sandbox, use `read_file(/nix/store)` and `read_file(/nix/var/nix/profiles)` instead)
- `read_file(/run/current-system)`
- `read_file(/etc/static)`
- `read_file(/etc/profiles)`
- `read_file(/home/<user>/.nix-profile)`
- `read_file(/home/<user>/.local/state/nix/profiles)`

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

Once [`Hy4ri/antigravity-flake#15`](https://github.com/Hy4ri/antigravity-flake/pull/15) is merged and updated via `nix flake update antigravity`, the `antigravity-app` launcher automatically maintains the standard NixOS `read_file(...)` rules on every host. If `nixfiles` also wants declarative `read_file(/nix)` (to expose `nix-daemon` inside the sandbox) or curated baseline settings, use a non-destructive `jq` merge in `home.activation` inside `modules/tools/antigravity.nix` with a comment linking to [`NixOS/nixpkgs#593591`](https://github.com/NixOS/nixpkgs/issues/593591) and [`Hy4ri/antigravity-flake#15`](https://github.com/Hy4ri/antigravity-flake/pull/15).

### Upstream Packaging Notes (`Hy4ri/antigravity-flake`)

Concrete packaging improvements identified for [`Hy4ri/antigravity-flake`](https://github.com/Hy4ri/antigravity-flake):

- **`cli.nix`**: Add a Linux launcher wrapper (modeled on `jacopone/antigravity-nix`'s `pkgs/agy-wrapper.sh`) that safely ensures the NixOS `read_file(...)` rules exist in `~/.gemini/antigravity-cli/settings.json`, warning without modifying read-only files or Home Manager Nix-store symlinks.
- **`hub.nix`**: Evaluate adding a safe launcher or README documentation for `~/.gemini/config/config.json`; replace global `--prefix LD_LIBRARY_PATH` (which leaks into child processes including terminal commands and `nix`) with `autoPatchelfHook`'s `runtimeDependencies` + `appendRunpaths`; set `dontWrapGApps = true` and pass `"''${gappsWrapperArgs[@]}"` to avoid `wrapGAppsHook3` double-wrapping; consider adding `NIXOS_OZONE_WL` Wayland flags.
- **`flake.nix`**: Deduplicate `antigravity-fhs` between `packages` and `overlays`. Keep Hub on `autoPatchelfHook` rather than `buildFHSEnv` (`no_new_privileges` breaks `sudo` and risks nested namespace conflicts).

## Git Worktrees & Parallel Nix Builds

The recommended workflow for running parallel Antigravity conversations on NixOS keeps worktrees aligned with `AGENTS.md`:

1. Prefer repo-local worktrees under `.worktrees/<branch>` per `AGENTS.md`. Re-testing built-in **New Worktree** mode (`~/.gemini/antigravity/worktrees/...`) confirmed that the NixOS `read_file(...)` rules resolve `sbox` setup, `bash`, and `git` completely, **but** built-in worktrees hit a separate non-NixOS Antigravity sandbox limitation: `git status` fails with `fatal: not a git repository: (null)` because the worktree's `.git` pointer references the main repo's `.git/worktrees/...` directory, which is outside the worktree sandbox mount.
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
| Pending               | Decide whether to add non-destructive `jq` merge for `~/.gemini/config/config.json` in `nixfiles`     | Optional baseline settings / `read_file(/nix)` in `modules/tools/antigravity.nix` (linking to `NixOS/nixpkgs#593591` and PR #15), plus optional cleanup of accumulated `globalPermissionGrants.allow` entries.                                                                                                            |
| Pending               | Bump `antigravity` flake input once PR #15 and #16 merge                                              | Run `nix flake update antigravity` in `nixfiles`.                                                                                                                                                                                                                                                                         |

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
