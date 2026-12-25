_:
let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  # zramctl shows if this is activated
  flake.nixosModules.zram = mkService {
    name = "zram";
    description = "Zram Swap";
    content = {
      zramSwap.enable = true;

      boot.kernel.sysctl = {
        # Keep interactive workstation apps resident instead of aggressively churning into zram.
        "vm.swappiness" = 60;
        # Disable 8-page swap readahead, which wastes CPU decompressing unneeded pages on in-RAM zram.
        "vm.page-cluster" = 0;
      };
    };
  };
}
