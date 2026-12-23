# GitHub MCP & Machine Account

This document explains how [Antigravity](antigravity.md) AI interacts with GitHub securely using a dedicated GitHub Machine Account and a hardened local `github-mcp-server` wrapper managed via [Secrets Management](secrets.md).

## Architecture & Threat Model

Standard `gh auth login` stores a long-lived OAuth token with the `repo` scope on disk under your personal identity, giving any local malware or runaway tool full read/write access to all of your public and private repositories (including bypassing YubiKey-protected SSH pushes documented in [YubiKey PAM U2F](yubikey.md)).

At the same time, neither Fine-Grained PATs nor GitHub Apps can write (file issues or comment) on arbitrary third-party public repositories such as `NixOS/nixpkgs`:

| Approach                        | Write on 3rd-party public repos (e.g. `NixOS/nixpkgs`)? | Protects personal `vorburger` private repos & `main`? | Clear AI attribution to maintainers? |
| ------------------------------- | ------------------------------------------------------- | ----------------------------------------------------- | ------------------------------------ |
| `gh auth login` as `vorburger`  | Yes                                                     | No (broad `repo` OAuth token on disk)                 | No (appears as you)                  |
| Fine-Grained PAT as `vorburger` | No (scoped to one resource owner)                       | Partial (selected `vorburger` repos)                  | No (appears as you)                  |
| GitHub App                      | No (must be installed by repo admin)                    | Yes (1-hour tokens, per-repo install)                 | Yes (`name[bot]` badge)              |
| Dedicated Machine Account       | Yes (`repo` PAT bounded by account access)              | Yes (owns nothing, zero access to uninvited repos)    | Yes (dedicated agent handle & bio)   |

### Key Principles

1. **GitHub Terms of Service Compliance**: Section 3 (_Account Requirements_) of the GitHub Terms of Service explicitly permits one free _machine account_ in addition to one free personal account, owned by a human who takes responsibility for its automated actions.
2. **Zero-Trust Identity Isolation**: The machine account (e.g., `vorburger-agent`) has **zero collaborator rights** on public `vorburger/*` repositories (pure external-contributor / fork-and-PR model). It can only access private repositories if you explicitly invite it to them.
3. **Human-Only Personal Git Pushes**: Personal `git push` over SSH (`git@github.com:vorburger/*`) remains strictly protected by hardware FIDO2/U2F touch confirmation ([YubiKey PAM U2F](yubikey.md)). Machine-account HTTPS pushes are scoped strictly to `https://github.com/vorburger-agent/*`.
4. **Single Auditable AI Surface**: Both the `gh` CLI (and unused `gh-triage` timer) and VS Code's remote GitHub MCP endpoint (`https://api.githubcopilot.com/mcp/`) are intentionally removed from `dotfiles`. Antigravity's local stdio `github-mcp-server` wrapper and the path-scoped `git-credential-github-agent` helper are the sole GitHub integrations.
5. **Respecting Upstream AI Policies**: Known repository AI/automation policies are tracked publicly in [`vorburger-agent/vorburger-agent/policies.yaml`](https://github.com/vorburger-agent/vorburger-agent/blob/main/policies.yaml), and checked via the global [`github-agent` skill](https://github.com/vorburger/aifiles/blob/main/skills/github-agent/SKILL.md) (registered across all workspaces via `~/.gemini/config/skills.json` from `dotfiles`).

## Manual Setup Checklist (Dedicated Machine Account & PAT)

1. **Create the machine account**: Register a dedicated GitHub account (e.g., `vorburger-agent`, following the `@filippo-agent` convention) using a forwarded email alias (such as a `+alias` or custom domain alias) so GitHub PAT expiration emails arrive in your inbox.
2. **Disclose AI identity clearly**: Set the account's display name and profile bio to state clearly that it is an AI agent acting on behalf of `@vorburger` under human review and supervision, linking back to `https://github.com/vorburger`.
3. **Enable 2FA**: Protect the machine account with a passkey, YubiKey, or TOTP stored in your password manager.
4. **Generate a scoped, expiring Classic PAT**: Navigate to **Settings -> Developer settings -> Personal access tokens -> Tokens (classic)** and create a token with:
   - **Expiration**: 90 days (or at most 180 days; never choose _No expiration_).
   - **Scopes**: Select **`repo` only**. Explicitly leave `workflow`, `admin:*`, `delete_repo`, `user`, `write:packages`, and all other scopes unchecked.
   - _(Note: A Classic PAT is required because Fine-Grained PATs cannot write to third-party public repositories. Even with the `repo` scope, the blast radius is strictly bounded by the machine account's own permissions.)_
5. **Encrypt the token with `ragenix`**:

   ```bash
   ragenix -e secrets/encrypted/github-mcp-pat.age
   ```

   Or non-interactively via standard input (see [Secrets Management](secrets.md)):

   ```bash
   printf '%s' "$PAT" | ragenix --editor - -e secrets/encrypted/github-mcp-pat.age
   ```

6. **Apply and verify**:

   ```bash
   nh os switch .
   ```

   Restart Antigravity (or reload MCP servers), then:
   - Ask Antigravity to call `github.get_me` and confirm it returns the machine account handle (not `vorburger`).
   - Run the expiry checker manually once and inspect its journal output:

     ```bash
     systemctl --user start github-mcp-pat-expiry-check.service
     journalctl --user -u github-mcp-pat-expiry-check.service -n 20 --no-pager
     ```

## Hardened Runtime & Expiration Monitoring

Defined in `modules/tools/antigravity.nix`:

- **RAM-only secret injection (`github-mcp-server-wrapper`)**: Instead of interpolating the plaintext token into `~/.gemini/config/mcp_config.json`, `mcp_config.json` executes `github-mcp-server-wrapper`. At launch, the wrapper reads `/run/secrets/github-mcp-pat` directly from tmpfs RAM, exports `GITHUB_PERSONAL_ACCESS_TOKEN` and `GITHUB_TOOLSETS="default,actions,discussions"`, and `exec`s `github-mcp-server stdio --features=mcp_apps_disable_form_deferral` (see [MCP Apps Form Deferral Workaround](#mcp-apps-form-deferral-workaround)). No plaintext PAT is ever written to persistent disk.
- **Why local stdio instead of remote MCP**: GitHub's remote MCP endpoint (`https://api.githubcopilot.com/mcp/`) does not support OAuth Dynamic Client Registration (RFC 7591) and drops raw-PAT SSE stream subscriptions with `session not found`. Local stdio works reliably across all hosts.
- **Scoped HTTPS Git credential helper (`git-credential-github-agent`)**: Configured via Home Manager `xdg.configFile."git/config"` (`~/.config/git/config`) with `useHttpPath = true` for `https://github.com`, registering the helper only under `[credential "https://github.com/vorburger-agent"]`. It reuses `/run/secrets/github-mcp-pat` directly from tmpfs RAM (no extra SSH key or secret to manage) and enforces defense-in-depth checks in the script itself: only `get` requests for `protocol=https`, `host=github.com`, and `path=vorburger-agent/*` receive credentials; all other hosts, paths (including `vorburger/*` and lookalikes like `vorburger-agent-evil/*`), and `store`/`erase` operations return nothing. Personal SSH pushes to `vorburger/*` remain YubiKey-protected.

  ```bash
  git remote add vorburger-agent https://github.com/vorburger-agent/<repo>.git
  git push -u vorburger-agent <branch>
  ```

- **Daily expiration check (`github-mcp-pat-expiry-check.timer`)**: Runs once daily (with `RandomizedDelaySec = "1h"` and `Persistent = true`) whenever `/run/secrets/github-mcp-pat` exists:
  - Passes the PAT to `curl` via stdin (`--config -`) so it never appears in `/proc/<pid>/cmdline`.
  - Offline / network failures exit `0` to avoid false alarms.
  - Parses the `github-authentication-token-expiration` response header from `https://api.github.com/user`.
  - Triggers a desktop notification (`notify-send`) and exits `1` (visible via `systemctl --user --failed`) if the token returns `HTTP 401` or has `<= 14 days` remaining.

### MCP Apps Form Deferral Workaround

- **Root cause**: `github-mcp-server` 1.14.0+ enables MCP Apps (SEP-1865) interactive form deferral by default whenever the client advertises `io.modelcontextprotocol/ui`. Write tools (`issue_write`, `create_pull_request`, `update_pull_request`) return an embedded `ui://` HTML form (`ui://github-mcp-server/issue-write`, etc.) instead of executing immediately. Antigravity advertises `io.modelcontextprotocol/ui` during the stdio handshake, but fails to render the form for lazy-loaded `call_mcp_tool` invocations (and reports no resources via `list_resources`), surfacing the deferral message as a tool error and deadlocking the operation.
- **Workaround**: `modules/tools/antigravity.nix` passes `--features=mcp_apps_disable_form_deferral` to `github-mcp-server stdio`, which causes `shouldDeferToForm()` to return `false` so write tools execute directly via the GitHub API as `@vorburger-agent`. Explicit human confirmation in chat before any GitHub write operation remains enforced by the `github-agent` skill and `AGENTS.md`.
- **Re-check / removal criteria**: Once Antigravity reliably renders MCP App `ui://` interactive forms for lazy `call_mcp_tool` calls (for example, `issue_write`), remove `--features=mcp_apps_disable_form_deferral` from `modules/tools/antigravity.nix` and re-test creating an issue.

## Token Rotation

When alerted by `notify-send`, `systemctl --user --failed`, a GitHub expiration email, or an Antigravity `401 Bad credentials` error:

1. Generate a new expiring Classic PAT (`repo` scope only) on the machine account (and revoke the old one if still active).
2. Update the encrypted secret and switch:

   ```bash
   ragenix -e secrets/encrypted/github-mcp-pat.age
   nh os switch .
   ```

3. Restart Antigravity (or reload MCP servers) and confirm the check passes:

   ```bash
   systemctl --user start github-mcp-pat-expiry-check.service
   journalctl --user -u github-mcp-pat-expiry-check.service -n 20 --no-pager
   ```

## Further Reading

- [Giving My AI Agent Its Own GitHub Identity (Without Giving Up My YubiKey)](https://blog3.vorburger.ch/security/github-ai-agent-identity/)
