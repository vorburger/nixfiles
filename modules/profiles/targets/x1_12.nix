{ inputs, ... }:
{
  flake.nixosModules.target-x1_12 =
    {
      config,
      lib,
      modulesPath,
      ...
    }:
    {
      imports = [
        # https://github.com/NixOS/nixos-hardware/blob/master/flake.nix
        # https://github.com/NixOS/nixos-hardware/blob/master/lenovo/thinkpad/x1/12th-gen/default.nix
        inputs.nixos-hardware.nixosModules.lenovo-thinkpad-x1-12th-gen

        (modulesPath + "/hardware/cpu/intel-npu.nix")
        (modulesPath + "/installer/scan/not-detected.nix")
      ];

      boot.loader.systemd-boot.enable = true;
      boot.loader.efi.canTouchEfiVariables = true;

      boot.initrd.availableKernelModules = [
        "xhci_pci"
        "thunderbolt"
        "nvme"
        "usb_storage"
        "sd_mod"
      ];
      boot.initrd.kernelModules = [ ];
      boot.kernelModules = [ "kvm-intel" ];
      boot.extraModulePackages = [ ];

      hardware.cpu.intel.npu.enable = false;
      # Workaround for shutdown/poweroff hang caused by the Intel NPU driver:
      # If the NPU is disabled, blacklist the kernel module to prevent it from loading and hanging the system.
      boot.blacklistedKernelModules = lib.optionals (!config.hardware.cpu.intel.npu.enable) [
        "intel_vpu"
      ];

      # Intel Low Power Mode Daemon (Meteor Lake LP-E core power optimization).
      # Integrates with power-profiles-daemon over D-Bus; upstream XML defaults both to -1 (off).
      services.intel-lpmd = {
        enable = true;
        configOverrides = {
          BalancedDef = 0;
          PowersaverDef = 0;
        };
      };
    };
}
