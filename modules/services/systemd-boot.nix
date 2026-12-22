let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  flake.nixosModules.systemd-boot = mkService {
    name = "systemd-boot";
    description = "systemd-boot configuration";
    content =
      { config, lib, ... }:
      lib.mkIf config.boot.loader.systemd-boot.enable {
        boot.loader.systemd-boot = {
          # NOT configurationLimit = 7;
          #   because null means no limit i.e. all generations that have not been garbage collected yet
          bootCounting = {
            enable = lib.mkDefault true;
            tries = lib.mkDefault 2;
          };
        };
      };
  };
}
