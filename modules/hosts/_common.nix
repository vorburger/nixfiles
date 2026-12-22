{
  self,
  lib,
  config,
  ...
}:
{
  imports = [
    self.nixosModules.backup
    self.nixosModules.backup-offsite
    self.nixosModules.smart
    self.nixosModules.zfs-extra
    self.nixosModules.virt-guest
    self.nixosModules.gpg-with-yubikey
    self.nixosModules.ssh-tpm-agent
    self.nixosModules.pipewire-extra
    self.nixosModules.gnome-extra
    self.nixosModules.hyprland-extra
    self.nixosModules.fprintd-extra
    self.nixosModules.kmscon-extra
    self.nixosModules.locale-ch
    self.nixosModules.networking-extra
    self.nixosModules.openssh-extra
    self.nixosModules.pam-u2f
    self.nixosModules.nix-extra
    self.nixosModules.unfree
    self.nixosModules.fwupd-extra
    self.nixosModules.systemd-boot
    self.nixosModules.tmp
    self.nixosModules.zram
    self.nixosModules.power
    self.nixosModules.samba-extra
    self.nixosModules.printing-extra
    self.nixosModules.ragenix
    self.nixosModules.hello
    self.nixosModules.metrics-exporter
    self.nixosModules.monitoring
    self.nixosModules.grafito
    self.nixosModules.ntfy
    self.nixosModules.caddy-extra
    self.nixosModules.pocket-id-extra
    self.nixosModules.tinyauth-extra
    self.nixosModules.ollama-extra
    self.nixosModules.podman-extra
    self.nixosModules.nixarr
    self.nixosModules.nix-ld
    self.nixosModules.enola
    self.nixosModules.enola2-dev
    self.nixosModules.wireguard
    self.nixosModules.vsc-tunnel
    self.nixosModules.openscreen
    self.nixosModules.cve-report
  ];

  services.locale-ch.enable = lib.mkDefault true;
  services.networking-extra.enable = lib.mkDefault true;
  services.openssh-extra.enable = lib.mkDefault true;
  services.pam-u2f.enable = lib.mkDefault true;
  services.nix-extra.enable = lib.mkDefault true;
  services.fwupd-extra.enable = lib.mkDefault true;
  services.systemd-boot.enable = lib.mkDefault true;
  services.tmp.enable = lib.mkDefault true;
  services.zram.enable = lib.mkDefault false;
  services.hello.enable = lib.mkDefault false;
  services.enola.enable = lib.mkDefault false;
  services.enola2-dev.enable = lib.mkDefault false;
  services.wireguard.enable = lib.mkDefault false;
  services.metrics-exporter.enable = lib.mkDefault true;
  services.grafito.enable = lib.mkDefault false;
  services.ntfy.enable = lib.mkDefault false;
  services.nixarr.enable = lib.mkDefault false;
  services.nix-ld.enable = lib.mkDefault false;
  services.vsc-tunnel.enable = lib.mkDefault false;
  services.pocket-id-extra.enable = lib.mkDefault false;
  services.tinyauth-extra.enable = lib.mkDefault false;
  programs.openscreen.enable = lib.mkDefault false;
  services.cve-report.enable = lib.mkDefault false;
  services.backup-offsite.enable = lib.mkDefault false;

  hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  virtualisation.vmVariant = {
    services.virt-guest.enable = lib.mkDefault true;
    virtualisation.forwardPorts = [
      {
        from = "host";
        host.port = 2222;
        guest.port = 22;
      }
    ];
    virtualisation.qemu.options = [
      "-vga none"
      "-device virtio-vga-gl"
      "-display gtk,gl=on"
    ];
  };
}
