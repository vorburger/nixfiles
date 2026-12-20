# ToDo

1. Secrets & homelab security hardening (`ragenix` / `secrets/encrypted/*.age`):
   - Consider WireGuard `presharedKeyFile` (PSK) for post-quantum tunnel protection or moving `secrets/encrypted/*.age` into a private flake input.
   - Ensure `/` (where `/etc/ssh/ssh_host_ed25519_key` resides), not only `/home`, is LUKS-encrypted on portable laptops like `ixo`.
   - Gate remaining Caddy virtual hosts (`vorbflix`, `seerr`) behind `(homelab_auth)` in `modules/services/caddy.nix`
   - Set 90–365 day expiration and minimal scopes (fine-grained read-only PAT for `enola-github-token.age`) on GitHub PATs (`github-mcp-pat.age`, `enola-github-token.age`), and rotate GCP Service Account JSON keys (`caddy-gcp-sa.age`, `cloud-seo.age`) annually.

1. https://wiki.nixos.org/wiki/Stalwart for https://stalw.art (https://github.com/stalwartlabs/stalwart) as per https://jmap.io/software (or https://james.apache.org) [NOT https://nixos-mailserver.readthedocs.io, as no JMAP]

1. Enabled Email Sending, for zfs-extra.nix

1. https://2026.nixcon.org ?

1. Create a `vscode-serve-web`
   see https://gemini.google.com/app/4bd14d6cac683d93;
   as an alternative to https://vscode.dev with `vscode-tunnel` introduced in commit 77d02de
   (see [reference/vsc-tunnel.md](reference/vsc-tunnel.md))

1. [Impermanence](https://www.youtube.com/watch?v=ZKBSWS7OOb4&t=6s) with [`preservation`](https://github.com/nix-community/preservation), see [vimjoyer](https://www.vimjoyer.com/vid89-impermanent)

1. disko for NUC & Ixo, inspired by [how `_learn-zfs.nix` was](https://github.com/vorburger/nixfiles/commit/c10355184ebc1d9cc4b1c3b8664b0a981a39e78d), but with `/home` on an encrypted ZFS partition - figure out how to pass? But consider putting `/home/vorburger/git` on ext4 - for speed. Or maybe do this only after Impermanence?

1. [Make the `/home`](https://gemini.google.com/app/3b7155acedd7082c) on `titan` a ZFS dataset, for backup and snapshotting

1. [TPM support in VMs](https://github.com/NixOS/nixpkgs/blob/11cb3517b3af6af300dd6c055aeda73c9bf52c48/nixos/modules/virtualisation/qemu-vm.nix#L983)

1. [Secure Boot in VMs](https://github.com/NixOS/nixpkgs/blob/11cb3517b3af6af300dd6c055aeda73c9bf52c48/nixos/modules/virtualisation/qemu-vm.nix#L1045)

1. Secure Boot!!
   - Possible to still dual boot gLinux / Fedora?
   - Does `ssh-tpm-agent` still work?!

1. LUKS **with TPM** https://nixos.org/manual/nixos/stable/#sec-luks-file-systems

   ```nix
   boot.initrd.systemd.enable = true; # Required for modern systemd-cryptsetup
   security.tpm2.enable = true;

   $ sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=0+7 /dev/nvme0n1p2
   ```

1. ZFS? _"data partitions that are mounted noexec / nosuid / nodev which provides an additional level of safety against sophisticated attacks."_ (https://www.rsync.net/resources/faq.html)

1. ZFS `zpool set autotrim=on hddpool`, for L2ARC ssd?

1. Enable `smartd` in `services/smart.nix` with https://github.com/AnalogJ/scrutiny see https://search.nixos.org/options?channel=unstable&query=services.scrutiny.#show=option%253Aservices.scrutiny.collector.enable

1. ToDo alert-me either wall or notify-send.. test over SSH with tmux.

1. Backup `/nas` ZFS to Google Drive

1. NUC should not have the workstation profile, but a (new) "headless" one, e.g. without Sound and most (or any at all?) things from workstation.nix; see also https://nixos.org/manual/nixos/stable/#sec-profile-headless

1. ~~Wireguard into NUC~~

1. Backup Antigravity Config and Conversations; share between Workstation & Latpop? May not be easily possible, or not without "merging" its sqlite..

1. replace Antigravity with https://github.com/BohdanTkachenko/nix-home/blob/main/flake.nix#L26-L40

1. Backup $HOME to ZFS, as [discussed with Gemini](https://gemini.google.com/app/8e54cb881caec7f8) with `syncoid`

1. https://wiki.nixos.org/wiki/Secret_Service, consider https://dewaldv.com/posts/2026-03-24-proton-pass-secret-service/ ?

1. Read https://clan.lol/docs/25.11/guides/vars/vars-overview, and transition from my `pass` to [`passage`](https://github.com/FiloSottile/passage); THEN use ~~`sopsnix` or~~ `agenix` for secrets management; best together with https://github.com/Foxboron/age-plugin-tpm ?

1. Remove ModemManager `systemctl status ModemManager` .. what pulls it along? GNOME?

1. https://syncthing.net server, for client on Android for Photos

1. Replace `ssh-tpm-agent`, incl. its complex customization, with YK nano (after all); see also https://gemini.google.com/app/93e7b72c119c82e6

1. `ssh-tpm-agent` with PIN; see https://github.com/Foxboron/ssh-tpm-agent/pull/129/changes

1. ZFS send/receive from NUC + Laptop to NAS `/zfs/michi/backup/vinea`? But then NUC + Laptop need to have HOME on ZFS..

1. https://nixos.org/manual/nixos/stable/#sec-upgrading-automatic ? No need, as I have Dependabot - right?

1. Single Boot Password/Passphrase, which unlocks encrypted boot disk, and `/nas` ZFS, and auto logs in, but also unlocks Seahorse, and unlocks the YK

1. [`nix-ipfs-cdns`](https://github.com/vorburger/Notes/tree/master/ToDo/nix-ipfs-cdns)

## Monitoring

1. Ask others about their monitoring setup; but probably just use `prometheus` and `grafana` for now, and maybe `node-exporter` and/or `telegraf` for collecting metrics on the hosts?

1. https://nixos.org/manual/nixos/stable/#module-services-prometheus-exporters

1. `services.prometheus.exporters.smartctl.devices` for SMART monitoring

1. [`services.prometheus.exporters.wireguard.*`](https://search.nixos.org/options?channel=26.05&query=services.prometheus.exporters.wireguard&type=options) `pkgs.prometheus-wireguard-exporter` for https://github.com/MindFlavor/prometheus_wireguard_exporter

1. Monitor temperature of CPU and disks, and fan speed, on all hosts; alert if above certain threshold; log to Grafana

1. Monitor and alert on `/tmp` (and root `/`) free space, since mid-uptime `/tmp` cleanup is disabled (see [tmp.md](reference/tmp.md))

1. https://github.com/pdf/zfs_exporter

1. Set up notifications / alerting for daily CVE scan results from `services.cve-report` on `titan` (see [reference/cve-report.md](reference/cve-report.md)): keep open whether to wire this via `services.cve-report.postHook` (e.g. tasks, email/ntfy, or private GitHub Code Scanning SARIF upload) or via Prometheus/Grafana monitoring, alerting, and notifications; optionally also pass `--baseline-findings` across runs to highlight only new/resolved CVEs since the previous day.

## Workstations & Laptops

1. [Console & Graphical](https://gemini.google.com/app/9f5bc52b2379e178)

1. Ixo solve <> key map problem (how?)

1. Configure GNOME Keyboard to "German (Switzerland)" instead of ch+de; this should also fix why locale-ch keyboard layout does not work in GNOME VM ... the Settings Keyboard does show ch-de, but the keys aren't mapped correctly. Perhaps this is more of a QEMU than a GNOME thing?

1. Configure GNOME Power Setttings to Preserve Battery Health

1. Disable the default folders created in home directories. And their bookmark shortcuts in the file chooser. What creates them? GNOME? I don't want a ~/Desktop/ nor a ~/Documents/ nor ~/Music/ nor ~/Pictures/ nor ~/Projects/ nor ~/Templates/ nor ~/Videos/. But ~/Downloads/ and ~/Public/ should be kept. If there is no config knob for this, perhaps just a session start script in dotfiles which rm them IFF they are empty?

1. Ctrl-R is broken on Console, but works in Kitty on GNOME

1. Login and go straight into TMUX

1. https://github.com/vorburger/password-store/pulls for `pass`

1. Ctrl-Backspace in Fish on Console (only; works over SSH)

1. Alt Left/Right in nano

1. Shift Up/Down, Alt Up/Down, Ctrl PgUp/PgDown
   https://gemini.google.com/app/394387d4e13b598c

1. True Colors!! Both on Console, and when logged in remotely over ssh in tmux

1. Try `services.howdy.enable = true; security.pam.services.sudo.howdyAuth = true;`

1. Home Manager `services.syshud` (new, 2026-04-12; update) A simple system status indicator for Wayland compositors.

## Nix Common #later

1. Nix lang tutorial

1. Check `systemctl status` and show failures

1. `tmux` should remember open tabs over restart

1. Compare `pstree` on Nix Console and Fedora in GNOME

1. Cache on CI

1. WiFi setup baked in into installer, as it now is for ixo

1. Try https://github.com/Foxboron/ssh-tpm-agent/issues/109

1. Try https://yazi-rs.github.io

1. Try https://github.com/microvm-nix/microvm.nix?
   See https://michael.stapelberg.ch/posts/2026-02-01-coding-agent-microvm-nix/.

1. `nix-store --optimise` how much does it save? How long does it run? Create a systemd timer...

1. https://wiki.archlinux.org/title/Intel_NUC#LEDs for activity?

## Upstream

1. Upstream configurations of any services et al. which ideally shouldn't be here at all

1. [ssh-tpm-agent: keyutils](https://github.com/NixOS/nixpkgs/pull/505874)

1. How to isolate? Merely building `ssh-tpm-agent` locally from `nixpkgs` (but probably even standalone) breaks `ssh` on OS.

1. [Add a system service for ssh-tpm-agent](https://github.com/NixOS/nixpkgs/issues/353096)

1. Split personal nixfiles hosts from re-usable nix modules into a separate repo; use [Modular Services](https://nixos.org/manual/nixos/unstable/#modular-services)

1. Upstream the local CVE scanner wrappers in `modules/tools/cve/` (`cve.py`, `flakevuln_pinned.py`, `test_cve.py`) into [`tiiuae/flakevuln`](https://github.com/tiiuae/flakevuln) / [`tiiuae/sbomnix`](https://github.com/tiiuae/sbomnix) so those scripts can eventually be removed (details in [reference/cve-report.md#upstream-contribution-roadmap](reference/cve-report.md#upstream-contribution-roadmap)):
   - Add multi-flake workspace aggregation & automatic output discovery (`nixosConfigurations`, `packages`, `devShells`, and `flakes/*/`) with per-target `--input-name` channel grouping.
   - Add a native `--no-relock` CLI flag to `flakevuln scan` (eliminating `flakevuln_pinned.py`).
   - Support multi-target `--sarif` export in a single `flakevuln scan` invocation.
   - Support YAML / OpenVEX whitelist files alongside `manual_analysis.csv`.
   - Fix `_overlay_tracked_worktree` to `git add` newly staged files in the disposable snapshot clone (so uncommitted new `.nix` files are visible to Nix).
   - Add an optional runtime-only closure mode alongside `--buildtime`.
   - Package `flakevuln` in `nixpkgs` and add `follows` in `tiiuae/sbomnix` for `git-hooks-nix` and `vulnix/treefmt-nix` (eliminating the nested `follows` workaround in `modules/tools/cve.nix`).

## Machines

1. `nixos-rebuild ... --specialisation XYZ` for different use cases?

1. Clan!
   - https://docs.clan.lol/guides/nixpkgs-flake-input/
   - https://docs.clan.lol/guides/flake-parts/
   - https://docs.clan.lol/guides/nixos-rebuild/

1. Replace `hostfwd=tcp::2222-:22` with proper bridged networking to get real IP address?

1. Replace `StrictHostKeyChecking=no` with fixed hostkey from secret vault

1. Try https://nixcademy.com/posts/auto-growing-nixos-appliance-images-with-systemd-repart/

## Tools

1. Run `nix flake check` in pre-commit hook

1. Replace [`devshells`](https://github.com/numtide/devshell) with `devShells` (Nix), after all?

1. https://github.com/vic/flake-aspects ?

## Clean Up

1. https://github.com/vorburger/LearningLinux/blob/develop/nix/todo.md#nixos

1. Consolidate [`LearningLinux` 🐧 repo](https://github.com/vorburger/LearningLinux/tree/develop/nix)
   and [`dotfiles/NixOS`](https://github.com/vorburger/dotfiles/tree/main/NixOS) here.

## Docs

1. Blog about my NixOS experience ([similar to this](https://michael.stapelberg.ch/posts/2025-06-01-nixos-installation-declarative/))

1. Move https://github.com/vorburger/LearningLinux/tree/develop/nix/docs here

1. Move https://github.com/vorburger/LearningLinux/blob/develop/nix/bookmarks.md here

1. Pre-process MD to automagically insert links on anything that looks like a local file path

1. Have an attribute/option in the `modules/**/*.nix` to link to the relevant `docs/*.md`

1. Extract commands from `modules/demo/hello.nix` into `docs/hello.md` etc.

1. Run https://docs.enola.dev/use/execmd

1. Automagically extract TODO list to MD

## Low Priority / Nice to Have

1. Create a GitHub Runner image

1. Try `nix build .#nixosConfigurations.nixos-vm.config.system.build.images.google-compute` and start it on GCP GCE via `gcloud compute images import ...`

1. Cloud VMs? `imports = [ "${modulesPath}/virtualisation/amazon-image.nix" ]` ? See e.g. [this announcement](https://www.haskellforall.com/2023/01/announcing-nixos-rebuild-new-deployment.html).

1. ZFS UIs? [reference/zfs.md#ui](reference/zfs.md#ui)

1. https://snowfall.org ?

1. [`nixos-rebuild` alternatives?](reference/nixos-rebuild.md)

1. Suppress (quiet) devshell menu

1. Show Git rev (SHA) in bootloader menu

## Future

1. [Enola.dev](https://docs.enola.dev) AI for https://github.com/NixOS/nixpkgs/pulls ?

1. NixOS/AI Manager: _"Because NixOS is cool - but Nix is too hard..."_
