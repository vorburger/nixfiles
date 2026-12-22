let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  # Interactive shell notifications for available firmware updates are handled via
  # dotfiles/fish/conf.d/fwupd.fish (which queries the local cache refreshed in the background).
  # See also docs/docs/reference/fwupd.md.
  flake.nixosModules.fwupd-extra = mkService {
    name = "fwupd-extra";
    description = "firmware update support (fwupd and redistributable firmware)";
    content = {
      services.fwupd.enable = true;
      hardware.enableRedistributableFirmware = true;

      security.polkit.enable = true;
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if ((action.id == "org.freedesktop.fwupd.get-remotes" ||
               action.id == "org.freedesktop.fwupd.refresh-remote") &&
              subject.user == "fwupd-refresh") {
            return polkit.Result.YES;
          }
        });
      '';

      # fwupdmgr refresh runs as unprivileged user fwupd-refresh and needs polkitd
      # (via fwupd) to authorize metadata refreshes. Express this dependency so
      # systemd ensures polkit.service is active before starting fwupd-refresh.service
      # (e.g., if fwupd-refresh.timer fires while switch-to-configuration restarts polkit).
      systemd.services.fwupd-refresh = {
        requires = [ "polkit.service" ];
        after = [ "polkit.service" ];
      };
    };
  };
}
