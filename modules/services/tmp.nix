{
  lib,
  ...
}:
let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  # Safe /tmp cleanup policy: disable mid-uptime age-cleaning and only age out
  # old /tmp entries at boot before user sessions start.
  # See docs/docs/reference/tmp.md and upstream discussions:
  # - https://github.com/systemd/systemd/issues/30760
  # - https://issues.chromium.org/issues/40912479
  flake.nixosModules.tmp = mkService {
    name = "tmp";
    description = "safe /tmp cleanup policy (boot-only aging, no mid-uptime deletion)";
    extraOptions = {
      bootCleanAge = lib.mkOption {
        type = lib.types.str;
        default = "30d";
        description = "Age threshold for cleaning /tmp entries at boot (tmpfiles.d Age syntax, e.g. '30d').";
      };
    };
    content =
      { cfg, pkgs, ... }:
      let
        bootCleanConfig = pkgs.writeText "tmp-clean-on-boot.conf" ''
          # Protect any private dirs belonging to the current boot, and clean /tmp entries older than bootCleanAge.
          # See docs/docs/reference/tmp.md.
          x /tmp/systemd-private-%b-*
          X /tmp/systemd-private-%b-*/tmp
          q /tmp 1777 root root ${cfg.bootCleanAge}
        '';
      in
      {
        # Preserve recent /tmp files across crashes/reboots for debugging and forensics.
        # Old entries (> bootCleanAge) are cleaned strictly at boot by tmp-clean-on-boot.service below.
        boot.tmp.cleanOnBoot = false;

        # Override /etc/tmpfiles.d/tmp.conf ("q /tmp 1777 root root 10d") via 00-nixos.conf
        # (lexicographically earlier) so systemd-tmpfiles-clean never deletes files from /tmp
        # while applications are running. /var/tmp remains at systemd's default 30d age.
        systemd.tmpfiles.rules = [
          "q /tmp 1777 root root -"
        ];

        systemd.services.tmp-clean-on-boot = {
          description = "Clean old /tmp files at boot only (never mid-uptime)";
          wantedBy = [ "multi-user.target" ];
          after = [
            "local-fs.target"
            "time-set.target"
            "systemd-tmpfiles-setup.service"
          ];
          before = [
            "multi-user.target"
            "display-manager.service"
            "systemd-user-sessions.service"
          ];
          restartIfChanged = false;
          stopIfChanged = false;
          reloadIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            # Guard against running mid-uptime (e.g., during the first nixos-rebuild switch).
            # At boot, multi-user.target is not active yet, so this succeeds (exit 0) and cleaning runs.
            ExecCondition = pkgs.writeShellScript "tmp-clean-on-boot-check" ''
              ! ${pkgs.systemd}/bin/systemctl is-active --quiet multi-user.target
            '';
            ExecStart = "${pkgs.systemd}/bin/systemd-tmpfiles --clean ${bootCleanConfig}";
            SuccessExitStatus = "DATAERR";
            IOSchedulingClass = "idle";
          };
        };
      };
  };
}
