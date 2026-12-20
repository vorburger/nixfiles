# `nixos-rebuild` NixOS Rebuild

    man nixos-rebuild

- Manual: https://www.mankier.com/8/nixos-rebuild
- Wiki: https://wiki.nixos.org/wiki/Nixos-rebuild
- Source: https://github.com/NixOS/nixpkgs/blob/master/pkgs/os-specific/linux/nixos-rebuild/nixos-rebuild.sh

## VM

    nixos-rebuild build-vm --flake .#console-vm

## Local

Prefer [`nh`](https://github.com/nix-community/nh) so flake evaluation runs as your regular user (using your user's Nix config and eval cache) and only elevates for activation:

    nh os switch .

You can also use the `nos` helper (defined in `modules/services/nix-extra.nix`), which wraps `nh os switch --diff always --ask` and targets the current `nixfiles` Git worktree if inside one (otherwise `~/git/github.com/vorburger/nixfiles`).

`modules/services/nix-extra.nix` intentionally wraps `nixos-rebuild` to fail fast if invoked under `sudo` (which evaluates the flake as `root` instead of your user). If you need to invoke `nixos-rebuild` directly, pass `--sudo` instead of prefixing `sudo`:

    nixos-rebuild switch --flake . --sudo

Or, historically: Edit `/etc/nixos/configuration.nix` and `nixos-rebuild switch --sudo`.

## Remote

    nh os switch . -H $HOSTNEW --target-host $HOSTNEW

If interactive remote `sudo` password prompting is needed, fall back to:

    nixos-rebuild switch --flake .#$HOSTNEW --target-host $HOSTNEW --sudo --ask-sudo-password

- https://www.haskellforall.com/2023/01/announcing-nixos-rebuild-new-deployment.html

See also [`nixos-anywhere`](nixos-anywhere.md).

## Images

    nixos-rebuild build-image --flake .#myhostname

## Troubleshooting

### It lacks a signature by a trusted key

    copying path '/nix/store/0ffsqaf744z1mdv0w0ind94ipk4mm71r-nix.conf' to 'ssh://ixo'...
    error: cannot add path '/nix/store/0ffsqaf744z1mdv0w0ind94ipk4mm71r-nix.conf' because it lacks a
    signature by a trusted key

This happens when your user is not in `nix.settings.trusted-users` at first.

### Read-only file system

    /etc/nix/nix.conf: Read-only file system

This initial problem can be worked around by using `--build-host $HOSTNEW --use-remote-sudo
     --ask-sudo-password`.

### sudo: a password is required

    sudo: a terminal is required to read the password; either use ssh's -t option or configure an askpass helper
    sudo: a password is required
    error: while running command with remote sudo, did you forget to use --ask-sudo-password?

This can be worked around by adding `--use-remote-sudo --ask-sudo-password` (and then entering the password when prompted).

### Live activation / user unit failure on switch (`Activation (test) failed`)

When `nos` (`nh os switch`) fails during user/systemd unit activation (e.g. `warning: the following user units failed: gnome-session@gnome.target`), the build itself succeeded but live unit restarting failed.

To make the new configuration active on next boot without failing on live unit restarts, use `boot` instead of `switch`:

    nh os boot .

### Interactive `nixConfig` trust prompts (`do you want to allow configuration setting ...`)

Nix/Lix prompts for any non-allowlisted `nixConfig` setting declared in `flake.nix` (even if `/etc/nix/nix.conf` or the built-in default already sets the same value). Only a small built-in allowlist (such as `bash-prompt*`, `flake-registry`, and `commit-lock-file-summary`) is accepted silently.

Running `sudo nixos-rebuild switch --flake .` hits this especially hard because it evaluates the flake as **`root`**, which ignores `~/.config/nix/nix.conf` and `~/.local/share/nix/trusted-settings.json` and instead checks `/etc/nix/nix.conf` and `/root/.local/share/nix/trusted-settings.json` (and may prompt twice due to `nixos-rebuild-ng`'s `reexec` pass).

**Do not** enable `accept-flake-config = true` globally in `/etc/nix/nix.conf` / `nix.settings` — Lix warns that doing so may allow any untrusted flake to gain root.

**Fix:** Avoid `nixConfig` in `flake.nix` altogether — keep `accept-flake-config = false` in `~/.config/nix/nix.conf` and enforce `abort-on-warn = true` via `NIX_CONFIG` in `devshells.default` (`modules/tools/nix-fast-build.nix`), `nos` (`modules/services/nix-extra.nix`, on Lix ≥ 2.95), and CI (`.github/workflows/nixbuild.yaml`). Always run `nh os switch .` (or `nos` / `nixos-rebuild --sudo`) instead of `sudo nixos-rebuild`.

### Hash mismatch in fixed-output derivation

```
error: hash mismatch in fixed-output derivation '...':
           specified: sha256-lYsHQut0bb3laihMRIFi+gDiN2dAJCAa+sGDi4oTmjA=
                 got: sha256-okBp6jj+lEZNqrsEEoaMBA7ei4C9OTFNntiXAcb+4Z8=
```

Fixed-output derivations (such as `pkgs.caddy.withPlugins`, `buildGoModule.vendorHash`, or `fetchFromGitHub`) require Nix to know the content hash in advance to guarantee reproducibility and allow network access during the build.

This mismatch occurs when:

- An upstream dependency, plugin version, or downloaded archive content changed.
- Nixpkgs or Go toolchain updates change the generated `go.sum` or vendored source structure.

**How to fix:**

1. Locate where the fixed-output derivation is defined (e.g. `package = pkgs.caddy.withPlugins { ... hash = "..."; };` in `modules/services/caddy.nix`).
2. Update the `hash` (or `vendorHash`) attribute to the `got:` hash reported by Nix.
3. Re-run `nix build` or `nh os switch` (or verify with `nix develop --command nix-fast-build --fail-fast --flake .#checks.x86_64-linux`).

## Alternatives

- Clan: https://docs.clan.lol/guides/nixos-rebuild/
- nixos-rebuild-ng #python: https://github.com/NixOS/nixpkgs/tree/master/pkgs/by-name/ni/nixos-rebuild-ng
- colmena #rust: https://github.com/colmena/colmena
- morph #go: https://github.com/DBCDK/morph
- nixops4: https://github.com/nixops4
- nixops: https://github.com/NixOS/nixops
- [NixOS `apply` script](https://github.com/nixops4/nixops4-nixos/issues/2) ?
