{
  inputs,
  self,
  lib,
  ...
}:
let
  inherit (import ../../lib/mk-host.nix { inherit inputs self lib; }) mkHost;
in
mkHost {
  name = "ixo";
  diskoDevice = "/dev/nvme0n1";
  modules = [
    (
      {
        pkgs,
        ...
      }:
      {
        system.stateVersion = "26.05";

        services.ollama-extra = {
          enable = true;
          package = pkgs.ollama-vulkan;
          environmentVariables = {
            OLLAMA_VULKAN = "1";
            OLLAMA_IGPU_ENABLE = "1";
          };
        };
        security.wrappers.nvtop = {
          owner = "root";
          group = "root";
          capabilities = "cap_perfmon=ep";
          source = "${pkgs.nvtopPackages.intel}/bin/nvtop";
        };

        services.power.enable = true;
        services.podman-extra.enable = true;
        services.wireguard.enable = true;
        services.metrics-exporter.exposeOverWireguard = true;
        services.ssh-tpm-agent.enable = true;
      }
    )
    self.nixosModules.target-x1_12
    self.nixosModules.personality-workstation
    self.nixosModules.personality-gnome
  ];
}
