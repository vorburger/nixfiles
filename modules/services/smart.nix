let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  flake.nixosModules.smart = mkService {
    name = "smart";
    description = "SMART stuff";
    content =
      {
        pkgs,
        lib,
        config,
        ...
      }:
      {
        environment.systemPackages = [
          pkgs.smartmontools
        ]
        ++ lib.optional config.hardware.graphics.enable pkgs.gsmartcontrol;

        services.smartd = {
          enable = true;
          autodetect = true;
          # Weekly short self-test (Sundays 02:00) and monthly long/extended self-test (15th at 03:00,
          # staggered two weeks away from ZFS's 1st-of-month autoScrub). Skip sleeping drives (-n standby,q).
          defaults.monitored = "-a -o on -S on -n standby,q -s (S/../../7/02|L/../15/./03)";
          extraOptions = [ "--savestates=/var/lib/smartmontools/smartd." ];
          # Prometheus (smartctl_exporter) + Alertmanager -> ntfy owns all SMART alerting.
          notifications = {
            mail.enable = false;
            wall.enable = false;
            x11.enable = false;
            systembus-notify.enable = false;
          };
        };

        systemd.services.smartd = {
          # Virtual disks (e.g., QEMU virtio-blk) do not expose SMART and cause DEVICESCAN to exit 17.
          unitConfig.ConditionVirtualization = "!vm";
          serviceConfig.StateDirectory = "smartmontools";
        };
      };
  };
}
