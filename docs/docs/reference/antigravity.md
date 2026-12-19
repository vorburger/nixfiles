# Google Antigravity

This document covers how `nixfiles` installs and configures Google Antigravity on NixOS, known NixOS Terminal Sandbox limitations and workarounds, and the recommended Git worktree workflow for parallel Nix builds.

## Installation & Packaging

The `antigravity` flake input points to [`github:Hy4ri/antigravity-flake`](https://github.com/Hy4ri/antigravity-flake) and is declared in `modules/tools/antigravity.nix` with `inputs.nixpkgs.follows = "nixpkgs"`.

- **Desktop App (Hub)**: Exposed as `packages.antigravity` in `modules/packages/antigravity.nix` and installed via `modules/profiles/personalities/ui.nix` (used by desktop workstations `ixo` and `titan`).
- **CLI (`agy`)**: Installed as `inputs.antigravity.packages.<system>.antigravity-cli` via `modules/profiles/personalities/workstation.nix`, which also imports `self.nixosModules.antigravity`.

## Declarative MCP Server Configuration

`modules/tools/antigravity.nix` declaratively generates `~/.gemini/config/mcp_config.json` (mode `0600`) via the Home Manager activation script `home.activation.antigravity-mcp-config`, and symlinks it to `~/.gemini/antigravity/mcp_config.json` and `~/.gemini/antigravity-ide/mcp_config.json`.

Configured MCP servers:

- **`nix`**: Runs `nix run github:utensils/mcp-nixos --`.
- **`context7`**: Connects to the remote HTTP endpoint `https://mcp.context7.com/mcp`.
- **`github`**: Runs locally over stdio through `github-mcp-server-wrapper`, reading `/run/secrets/github-mcp-pat` from tmpfs RAM at launch (see [GitHub MCP & Machine Account](github-mcp.md)).
- **`google-analytics` & `google-search-console`**: Run via `uvx`, reading `/run/secrets/cloud-seo` (see [Secrets Management](secrets.md)).

## NixOS Terminal Sandbox Caveats & Workarounds

With `Settings -> Agent -> Permissions` set to `Auto` (Terminal Sandbox enabled), two distinct Linux Terminal Sandbox bugs have been diagnosed on NixOS and reported to Google via the in-app Feedback UI:

| Workspace Mode                                                    | Sandboxed `run_command` Error                                                                                                                     | Root Cause                                                                                |
| ----------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| Built-in **New Worktree** (`~/.gemini/antigravity/worktrees/...`) | `connecting to sandbox server: read unix @->@: recvmsg: connection reset by peer (sandbox setup: exec /proc/self/exe: no such file or directory)` | Worktree-mode mount namespace setup fails before the sandbox server starts on NixOS       |
| Normal local workspace (`/home/<user>/git/.../<repo>`)            | `Command failed to run: remote error: run bash: exec: "bash": executable file not found in $PATH.`                                                | Sandbox resets `$PATH` to FHS paths without `/run/current-system/sw/bin` (no `/bin/bash`) |

### Bug 1: Built-in Worktree Mode Crashes During `sandbox setup`

Starting a conversation with the Antigravity App's **New Worktree** mode (which places the workspace under `~/.gemini/antigravity/worktrees/<repo>/<branch>`) fails on every sandboxed command before the sandbox server starts:

```text
connecting to sandbox server: read unix @->@: recvmsg: connection reset by peer (sandbox setup: exec /proc/self/exe: no such file or directory)
```

This persists across full Antigravity restarts and does **not** occur on a normal local workspace of the same repository in the exact same running Antigravity instance. It is likely tied to how worktree-mode mount-namespace setup interacts with `autoPatchelfHook`-patched NixOS binaries (`PT_INTERP` pointing to `/nix/store/.../lib/ld-linux-x86-64.so.2`) or with `.git` pointer / `~/.gemini/antigravity` bind mounts.

### Bug 2: Normal Local Workspaces Cannot Find `bash` Inside the Sandbox

Starting a normal local conversation gets past `sandbox setup` and connects to the sandbox server, then every sandboxed command fails with:

```text
Command failed to run: remote error: run bash: exec: "bash": executable file not found in $PATH.
```

NixOS intentionally does not ship `/bin/bash` (only `/bin/sh` exists; `bash` lives at `/run/current-system/sw/bin/bash`, symlinked into `/nix/store/...`). The Linux sandbox appears to reset `$PATH` to standard FHS paths (such as `/usr/local/bin:/usr/bin:/bin`) and omits `/run/current-system/sw/bin` and Nix profile bin directories.

### Immediate Workaround

Disable **Sandbox Mode** per-project for `nixfiles` in **Antigravity Settings -> Projects -> nixfiles -> Sandbox Mode**, keeping `Permissions` on `Auto` or `Request Review`. Leaving Sandbox Mode enabled on NixOS currently just causes every first command attempt to fail with Bug 2 and retry with `BypassSandbox: true`.

### Potential Experiments & Upstream Packaging Notes

- **`services.envfs.enable = true` or `/bin/bash` symlink (`systemd.tmpfiles.rules`)**: Unverified inside Antigravity's sandbox. A `/bin/bash` symlink alone may let `bash` launch while tools like `git` or `nix` remain missing from `$PATH`, and FUSE mounts such as `envfs` can fail inside unprivileged user namespaces.
- **`github:Hy4ri/antigravity-flake`**: Currently provides `antigravity-fhs` (`pkgs.buildFHSEnv`) only for `antigravity-ide`, not for `antigravity` (Hub, `hub.nix`). Wrapping Hub in `buildFHSEnv` risks nested `bwrap` failures (`operation not permitted` / `no_new_privileges`). Checking whether `autoPatchelfHook` patches a bundled sandbox helper binary or whether Hub honors a Nix path allowlist is worth investigating upstream, though both the worktree setup crash and hardcoded FHS `$PATH` live inside Google's closed-source sandbox binary.

## Git Worktrees & Parallel Nix Builds

The recommended workflow for running parallel Antigravity conversations on NixOS avoids Bug 1 and keeps worktrees aligned with `AGENTS.md`:

1. Skip the Antigravity App's built-in **New Worktree** toggle on NixOS for now (avoids `~/.gemini/antigravity/worktrees/...` and Bug 1).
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

## Links

- [Google Antigravity](https://antigravity.google/)
- [Google Antigravity Support](https://antigravity.google/support)
- [Hy4ri/antigravity-flake](https://github.com/Hy4ri/antigravity-flake)
- [GitHub MCP & Machine Account](github-mcp.md)
- [Secrets Management](secrets.md)
