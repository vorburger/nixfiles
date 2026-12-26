let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{ self, lib, ... }:
{
  flake.nixosModules.zfs-extra =
    { ... }:
    {
      imports = [
        (mkService {
          name = "zfs-extra";
          description = "extra ZFS configuration";
          extraOptions = {
            arcMaxGiB = lib.mkOption {
              type = lib.types.nullOr lib.types.ints.positive;
              default = null;
              description = "Maximum ZFS ARC size in GiB (sets zfs.zfs_arc_max kernel parameter and live sysfs value via systemd-tmpfiles; null leaves OpenZFS default uncapped).";
            };
          };
          content =
            {
              cfg,
              config,
              lib,
              pkgs,
              ...
            }:
            let
              arcMaxBytes = cfg.arcMaxGiB * 1024 * 1024 * 1024;
            in
            {
              boot.kernelParams = lib.optional (cfg.arcMaxGiB != null) "zfs.zfs_arc_max=${toString arcMaxBytes}";
              systemd.tmpfiles.rules = lib.optional (
                cfg.arcMaxGiB != null
              ) "w /sys/module/zfs/parameters/zfs_arc_max - - - - ${toString arcMaxBytes}";
              boot.supportedFilesystems = [ "zfs" ];
              boot.initrd.supportedFilesystems = [ "zfs" ];
              boot.zfs.requestEncryptionCredentials = true;
              # Declare a static system user/group for `sanoid` (which upstream's
              # `DynamicUser = true` reuses per systemd.exec(5) while keeping all
              # DynamicUser sandboxing intact). Otherwise, when `resolvconf` restarts
              # `nscd.service` (`nsncd`) on resume from suspend, glibc inside `polkitd`
              # can hit the missing socket, set `__nss_not_use_nscd_passwd`, and bypass
              # `nsncd` for `NSS_NSCD_RETRY` lookups — causing `polkitd` to fall back to
              # `/etc/passwd` where a purely dynamic `sanoid` user does not exist, so
              # the `inhibit-block-sleep` rule fails to match.
              users.users.sanoid = {
                isSystemUser = true;
                group = "sanoid";
                description = "Sanoid ZFS snapshot service user";
              };
              users.groups.sanoid = { };

              systemd.services = {
                # Ensure polkit.service is active before sanoid.service tries to acquire
                # its sleep inhibitor (e.g., if polkitd restarts during activation).
                sanoid = {
                  requires = [ "polkit.service" ];
                  after = [ "polkit.service" ];
                };
                zfs-import-cache.serviceConfig.TimeoutStartSec = "90s";
                zfs-import-scan.serviceConfig.TimeoutStartSec = "90s";
              }
              // lib.genAttrs (map (pool: "zfs-import-${pool}") config.boot.zfs.extraPools) (_name: {
                serviceConfig.TimeoutStartSec = "90s";
              });
              security.polkit.enable = true;
              security.polkit.extraConfig = ''
                polkit.addRule(function(action, subject) {
                  if (action.id == "org.freedesktop.login1.inhibit-block-sleep" &&
                      subject.user == "sanoid") {
                    return polkit.Result.YES;
                  }
                });
              '';
              services.zfs = {
                autoScrub = {
                  enable = true;
                  interval = "*-*-01 23:00";
                  randomizedDelaySec = "1min";
                };
                trim = {
                  enable = true;
                  interval = "Fri 22:00";
                  randomizedDelaySec = "1min";
                };

                zed.settings = {
                  # ZFS alerting is handled uniformly via Prometheus + Alertmanager -> ntfy
                  # (see modules/services/_monitoring-alerts.nix).
                  # NAS only: ZED_USE_ENCLOSURE_LEDS = true;
                  ZED_SCRUB_AFTER_RESILVER = true;
                };
              };
              services.sanoid = {
                enable = true;
                # Problem: Sanoid running can deadlock a suspend! ;(
                #   see https://docs.google.com/document/d/1IkcS15GkgPGHAYQDH7Q3ay5_rBrGw2BOqETMkl2tM-w/edit?tab=t.0
                # Solution: Wrap `sanoid` via `services.sanoid.package` with `systemd-inhibit`
                # so upstream NixOS's `ExecStart` (including `--configdir` and `extraArgs`,
                # which differ between nixpkgs-stable and nixpkgs-unstable) stays intact.
                # Paired with the static `sanoid` system user/group, the `polkit.service`
                # ordering, and the `security.polkit.extraConfig` rule above allowing the
                # unprivileged `sanoid` user to acquire `inhibit-block-sleep` even across
                # `nscd.service` (`nsncd`) restarts on suspend/resume.
                package = pkgs.writeShellScriptBin "sanoid" ''
                  exec ${pkgs.systemd}/bin/systemd-inhibit \
                    --what=sleep \
                    --who=sanoid \
                    --why="Sanoid ZFS snapshot in progress" \
                    --mode=block \
                    ${pkgs.sanoid}/bin/sanoid "$@"
                '';
                interval = "*:0/15"; # For "frequently" snapshots.
                datasets =
                  lib.genAttrs
                    (map (fs: fs.device) (lib.filter (fs: fs.fsType == "zfs") (lib.attrValues config.fileSystems)))
                    (name: {
                      useTemplate =
                        if name == "bardioc/public" then
                          [ "short" ]
                        else if name == "bardioc/services/prometheus" then
                          [ "daily-only" ]
                        else
                          [ "default" ];
                      recursive = true;
                    });
                templates = {
                  "default" = {
                    frequently = 8; # Keep this many snapshots @15min frequency.
                    hourly = 48;
                    daily = 90;
                    weekly = 30;
                    monthly = 24;
                    yearly = 100;
                  };
                  "short" = {
                    frequently = 8;
                    hourly = 48;
                    daily = 90;
                    weekly = 12; # 12 weeks = ~3 months
                    monthly = 3; # 3 months
                    yearly = 0; # no yearly snapshots
                  };
                  "daily-only" = {
                    frequently = 0;
                    hourly = 0;
                    daily = 45;
                    weekly = 12;
                    monthly = 0;
                    yearly = 0;
                  };
                };
              };
            };
        })
      ];

      # Always set boot.zfs.forceImportRoot to false to prevent the NixOS warning
      # "boot.zfs.forceImportRoot is not set, which default to true and may cause boot failure"
      # from triggering when this module is imported but not explicitly activated.
      boot.zfs.forceImportRoot = false;
    };

  perSystem =
    { pkgs, system, ... }:
    lib.optionalAttrs (system == "x86_64-linux") {
      checks.zfs-extra-sanoid-polkit =
        let
          titanCfg = self.nixosConfigurations.titan.config;
          sanoidUser = titanCfg.users.users.sanoid;
          sanoidSvc = titanCfg.systemd.services.sanoid;
          hasSanoidGroup = builtins.hasAttr "sanoid" titanCfg.users.groups;
          hasPolkitRequires = builtins.elem "polkit.service" sanoidSvc.requires;
          hasPolkitAfter = builtins.elem "polkit.service" sanoidSvc.after;
          assertTrue =
            cond: msg: if cond then "" else "echo ${lib.escapeShellArg "FAIL: ${msg}"} >&2; exit 1";
        in
        pkgs.runCommand "zfs-extra-sanoid-polkit-check" { } ''
          set -euo pipefail
          ${assertTrue (sanoidUser.isSystemUser == true) "users.users.sanoid.isSystemUser must be true"}
          ${assertTrue (sanoidUser.group == "sanoid") "users.users.sanoid.group must be \"sanoid\""}
          ${assertTrue hasSanoidGroup "users.groups.sanoid must exist"}
          ${assertTrue (
            sanoidSvc.serviceConfig.DynamicUser == true
          ) "systemd.services.sanoid.serviceConfig.DynamicUser must remain true"}
          ${assertTrue hasPolkitRequires "systemd.services.sanoid.requires must contain polkit.service"}
          ${assertTrue hasPolkitAfter "systemd.services.sanoid.after must contain polkit.service"}
          ${assertTrue (builtins.elem "zfs.zfs_arc_max=10737418240" titanCfg.boot.kernelParams) "titan boot.kernelParams must contain zfs.zfs_arc_max=10737418240"}
          ${assertTrue (builtins.elem "w /sys/module/zfs/parameters/zfs_arc_max - - - - 10737418240" titanCfg.systemd.tmpfiles.rules) "titan systemd.tmpfiles.rules must cap zfs_arc_max to 10737418240"}
          ${lib.concatMapStringsSep "\n"
            (
              svc:
              let
                unitCfg = titanCfg.systemd.services.${svc};
              in
              ''
                ${assertTrue (builtins.elem "bardioc-public.mount" unitCfg.bindsTo) "titan systemd.services.${svc}.bindsTo must contain bardioc-public.mount"}
                ${assertTrue (builtins.elem "bardioc-public.mount" unitCfg.wantedBy) "titan systemd.services.${svc}.wantedBy must contain bardioc-public.mount"}
                ${assertTrue (builtins.elem "nixarr-dirs.service" unitCfg.requires) "titan systemd.services.${svc}.requires must contain nixarr-dirs.service"}
              ''
            )
            [
              "jellyfin"
              "transmission"
              "radarr"
              "sonarr"
              "prowlarr"
              "seerr"
            ]
          }
          ${
            let
              zfsStatusExec = titanCfg.systemd.services.prometheus-zfs-status.serviceConfig.ExecStart;
            in
            ''
              ${assertTrue (lib.hasInfix "--zfs " zfsStatusExec) "prometheus-zfs-status ExecStart must pass --zfs"}
              ${assertTrue (lib.hasInfix "--expected-mounted bardioc/private" zfsStatusExec) "prometheus-zfs-status ExecStart must expect bardioc/private"}
              ${assertTrue (lib.hasInfix "--expected-mounted bardioc/public" zfsStatusExec) "prometheus-zfs-status ExecStart must expect bardioc/public"}
              ${assertTrue (lib.hasInfix "--expected-mounted bardioc/services/enola" zfsStatusExec) "prometheus-zfs-status ExecStart must expect bardioc/services/enola"}
            ''
          }
          echo "OK: zfs-extra sanoid static user, polkit ordering, ARC cap, media stack bindings, and zfs-status check passed" >"$out"
        '';
    };
}
