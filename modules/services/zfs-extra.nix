let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  flake.nixosModules.zfs-extra =
    { ... }:
    {
      imports = [
        (mkService {
          name = "zfs-extra";
          description = "extra ZFS configuration";
          content =
            {
              config,
              lib,
              pkgs,
              ...
            }:
            {
              boot.supportedFilesystems = [ "zfs" ];
              boot.initrd.supportedFilesystems = [ "zfs" ];
              boot.zfs.requestEncryptionCredentials = true;
              systemd.services = {
                # Problem: Sanoid running can deadlock a suspend! ;(
                #   see https://docs.google.com/document/d/1IkcS15GkgPGHAYQDH7Q3ay5_rBrGw2BOqETMkl2tM-w/edit?tab=t.0
                # Solution: Wrap Sanoid invocation with systemd-inhibit, and grant the
                # unprivileged DynamicUser `sanoid` Polkit permission to acquire the
                # blocking sleep lock (`org.freedesktop.login1.inhibit-block-sleep`).
                sanoid = {
                  serviceConfig = {
                    ExecStart = lib.mkForce (
                      lib.escapeShellArgs (
                        [
                          "${pkgs.systemd}/bin/systemd-inhibit"
                          "--what=sleep"
                          "--who=sanoid"
                          "--why"
                          "Sanoid ZFS snapshot in progress"
                          "--mode=block"
                          "${config.services.sanoid.package}/bin/sanoid"
                          "--cron"
                          "--configdir"
                          "/etc/sanoid"
                        ]
                        ++ config.services.sanoid.extraArgs
                      )
                    );
                  };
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
}
