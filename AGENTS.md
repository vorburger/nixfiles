# Nix for Agents

- Whenever there are any formatting errors, just run `nix fmt`.
- After making any and for each change to `*.nix` files, always execute `nix develop --command nix-fast-build --fail-fast --flake .#checks.x86_64-linux` to run various tests which verify everything is OK. It stops immediately on the first error (fail-fast) while still building in parallel. To instead see all errors at once, use `nix develop --command nix-fast-build --flake .#checks.x86_64-linux`.
- Because this project is based on https://flake.parts, never add `specialArgs = { inherit pkgs; };` or similar to any `modules/**/*.nix` files.
- When committing files, use Conventional Commits format `<type>: <description>` (or `<type>(<scope>): <description>`). Common prefixes in this repository include `ai:`, `nix:`, `bump:`, `clean:`, `http:`, `monitoring:`, `security:`, `system:`, `feat:`, `fix:`, `docs:`, `chore:`. Start the description with an action verb / imperative mood and do not end with a period.
- **Stage Your Touched Files & Draft Commit Message (Do NOT Commit or Push)**: Once verification succeeds, check `git diff --cached --quiet`. If the Git index has no pre-existing unrelated staged changes (or only this task's earlier edits on a follow-up refinement turn), stage only the exact paths created or modified by the task (`git add <paths>`, never `git add -A` or `git add .`) and resolve `git rev-parse --git-path SQUASH_MSG` to write or refresh a draft commit message following the Conventional Commits style above (unless a merge, cherry-pick, revert, or rebase state exists: `MERGE_HEAD`, `CHERRY_PICK_HEAD`, `REVERT_HEAD`, `REBASE_HEAD`, `rebase-merge`, or `rebase-apply` in `$(git rev-parse --git-dir)`). In sandboxed agent environments where `.git/` is mounted read-only, run state-changing Git commands and write `SQUASH_MSG` with `BypassSandbox: true`. If unrelated staged changes already exist in the index, leave your edits unstaged, do NOT write `SQUASH_MSG`, and notify the user so commits are not tangled. Never run `git commit` or `git push` unless explicitly instructed by the user.
- There is no NixOS `x88_64` "system" (CPU type), it's a LLM-generated typo mistake; use `x86_64-linux` instead.
- Because this project uses https://github.com/vic/import-tree, the `flake.nix` always has **ALL** `modules/**/*.nix` files.
  So there is never any need to manually edit `fake.nix` to add or remove any `*.nix` files.

- Whenever making changes to `*.nix` files, check if there is any related documentation under `docs/` that needs to be updated to match the changes.
- All documentation Markdown files must be created inside `docs/docs/` (e.g., `docs/docs/reference/*.md`), NOT in the `docs/` root directory. When adding new documentation pages, always register them under the `nav:` section in `docs/mkdocs.yaml`.
- Never use horizontal rules (`---` or `<hr>`) to separate headings or sections in Markdown files, agent plans/artifacts, or chat responses (reserve `---` strictly for YAML frontmatter); always follow `.agents/skills/markdown-conventions/SKILL.md` when editing Markdown.
- When inspecting service logs, always prefer `journalctl -u <service>` (e.g. `journalctl -u jellyfin -n 50 --no-pager`) instead of attempting to inspect files under `/var/log/` or state directories under `/var/lib/<service>/...`. State directories have restrictive permissions (`0700`) and invoking `sudo` can hang or fail due to interactive hardware/biometric authentication (U2F/YubiKey/fprintd). Members of the `wheel` group can read systemd journals directly without `sudo`.

- If Nix is missing in the environment, install it using:
  `curl -L https://raw.github.com/vorburger/aifiles/main/skills/install-nix/scripts/install-nix.sh | sh && . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh`

- **Flake Inputs & Follows**:
  - Always declare new flake inputs in the appropriate `modules/**/*.nix` file using `flake-file.inputs.<name> = { url = "..."; ... };` instead of editing `flake.nix` directly. Running `nix run .#write-flake` will auto-generate `flake.nix`.
  - Always override sub-dependencies (like `nixpkgs`, `home-manager`, `systems`) in flake inputs with `inputs.<dep>.follows = "<dep>";` to prevent duplicate lockfile dependencies and keep builds lean.
  - Check **transitive/nested** inputs as well as direct inputs (e.g., `sbomnix.inputs.vulnix.inputs.treefmt-nix.follows = "treefmt-nix";`) so `flake.lock` never accumulates `*_2` nodes or duplicate copies of the same repo. `checks.flake-lock-no-duplicates` enforces this in `nix flake check` and `nix-fast-build`.

- **Adding Services**:
  - Always define new services in `modules/services/<name>.nix` using `mkService` (from `../../lib/mk-service.nix`), exporting `flake.nixosModules.<name> = mkService { name = "<name>"; ... };`.
  - Always register the new module in `modules/hosts/_common.nix` under `imports = [ self.nixosModules.<name> ... ]`.
  - Service naming convention: If there is an existing standard NixOS service with that name, use `<name>-extra` (e.g. `caddy-extra`, `fprintd-extra`); otherwise name it directly `<name>` (e.g. `backup`, `smart`, `hello`, `hermes`).
  - Enable services only on the specific host configurations that require them (e.g., `services.<name>.enable = true;` in `modules/hosts/titan.nix`), rather than enabling them globally on all hosts.

- **Secrets Management**:
  - Never put API keys, passwords, or tokens directly in Nix files, system files, or unencrypted `.env` files in state directories.
  - Always use `mkSecret` (from `../../lib/mk-secret.nix`) in the service module to manage secrets encrypted with `ragenix` (`secrets/encrypted/<name>.age`), explicitly specifying `hosts = [ "<host>" ];` (e.g. `hosts = [ "titan" ];`) so secrets are encrypted only to the host(s) that run the service plus hardware admin keys.
  - Merge the secret into the service module so that `age.secrets.<name>` is only enabled when `services.<name>.enable = true`.
  - Pass secrets to services using the runtime decrypted path at `/run/secrets/<name>`.

- **Git Worktrees & Parallel Work**:
  - When working on parallel tasks or isolated branches, use Git worktrees under `.worktrees/<branch-name>` (e.g. `git worktree add .worktrees/<branch-name> -b <branch-name>`).
  - Use native `git worktree` commands directly rather than interactive shell wrappers (like `gwt`).
  - Run flake checks (`nix develop --command nix-fast-build --fail-fast --flake .#checks.x86_64-linux`) within the worktree root.
  - Subagents running parallel code changes should use isolated workspaces (`Workspace: 'share'` or separate `.worktrees/`).

- **Grafana Dashboards**:
  - Render constant ceiling/capacity series (`Total`, `ARC Max`, `VRAM Total`, `Retention cap`) as unfilled (`fillOpacity = 0`), thicker (`lineWidth = 3`), dashed, non-stacked reference lines via `capacityLineOverride` so they do not obscure series underneath.
  - For mirrored bidirectional I/O panels, keep PromQL positive, use `negativeYOverride` (`custom.transform = "negative-Y"`), and always set an explicit `axisLabel` (`TX (-) / RX (+)`, `Write (-) / Read (+)`).
  - Keep the top bar consistent across all curated dashboards: include the `Host` (`instanceVar`) variable (using `query_result` regex `(?<text>...)`/`(?<value>...)` for friendly hostnames) and set `keepTime = true` and `includeVars = true` on all `dashboardLinks`. See `docs/docs/reference/monitoring.md` for full dashboard conventions.

- **GitHub MCP & Machine Account**:
  - Always use the `github` MCP server (backed by the dedicated GitHub Machine Account via `modules/tools/antigravity.nix`) for GitHub operations. Never ask the user to run `gh auth login`; the `gh` CLI is intentionally removed.
  - Always obtain explicit user confirmation before posting any issue, comment, review, or pull request on GitHub.
  - Follow the global `github-agent` skill (from `aifiles`) to check `vorburger-agent/vorburger-agent/policies.yaml` and respect each repository's AI/automation policy before posting or preparing commits/PRs.
  - Whenever any `github` MCP tool call returns `401 Bad credentials` (or unauthorized), immediately and prominently inform the user that `/run/secrets/github-mcp-pat` has expired or been revoked, and provide the renewal command (`ragenix -e secrets/encrypted/github-mcp-pat.age` followed by `nh os switch .`).
