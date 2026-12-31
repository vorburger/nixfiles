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
  name = "titan";
  nixpkgs = inputs.nixpkgs-stable;
  diskoDevice = "/dev/disk/by-id/nvme-SAMSUNG_MZVKW512HMJP-000L7_S35BNX0K809192";
  modules = [
    self.nixosModules.personality-server
    self.nixosModules.personality-workstation
    self.nixosModules.personality-gnome
    (
      {
        vmTest ? false,
        config,
        pkgs,
        ...
      }@args:
      let
        unstable-pkgs = import args.inputs.nixpkgs {
          system = pkgs.stdenv.hostPlatform.system;
          inherit (pkgs) config;
        };
      in
      {
        system.stateVersion = "26.05";
        networking.hostId = "8425e349";

        services.printing-extra.enable = false; # true for CUPS (but generally NOT required); see http://localhost:631
        services.smart.enable = true;
        services.samba-extra.enable = false;
        services.zfs-extra = {
          enable = true;
          # Cap ARC to 10 GiB on this 64 GiB workstation so sequential HDD reads on
          # bardioc (e.g. Transmission/Jellyfin) do not crowd out parallel builds and
          # ext4 NVMe page cache or push interactive apps into zram swap.
          arcMaxGiB = 10;
        };
        services.zram.enable = true;
        services.hello.enable = true;
        services.caddy-extra.enable = true;
        services.pocket-id-extra.enable = true;
        services.tinyauth-extra.enable = true;
        services.monitoring = {
          enable = true;
          prometheusEnableAdminApi = true;
          remoteHosts.ixo = {
            ephemeral = true;
          };
        };
        services.ntfy.enable = true;
        services.grafito.enable = true;
        services.metrics-exporter.enableDrm = true;
        services.enola = {
          enable = true;
          builder.enable = !vmTest;
          environment = {
            # Placeholder SMTP/support settings (Enola requires these at startup even when email is unused)
            ENOLA_EMAIL_SMTP_HOST = "smtp.invalid";
            ENOLA_EMAIL_SMTP_PORT = "587";
            ENOLA_EMAIL_SMTP_SENDER = "noreply@vaish.home.vorburger.ch";
            ENOLA_EMAIL_SMTP_PASSWORD = "disabled";
            ENOLA_SUPPORT_EMAIL = "support@vaish.home.vorburger.ch";
          };
        };
        services.enola2-dev.enable = true;
        services.podman-extra.enable = true;
        services.vsc-tunnel.enable = true;
        services.wireguard = {
          enable = true;
          role = "server";
        };
        services.nixarr.enable = !vmTest;
        services.cve-report = {
          enable = !vmTest;
          nixprs = false;
          githubUpload = {
            enable = true;
            excludePackages = [ "linux" ];
          };
        };

        # https://gemini.google.com/app/f5b916a13356f424
        # https://github.com/vorburger/Notes/blob/master/Reference/sound.md
        # Maybe NOT strictly required, because "wpctl set-default ..." is persistent in ~/.local/state/wireplumber/
        services.pipewire.wireplumber.extraConfig."50-default-mic" = {
          "wireplumber.settings" = {
            "device.routes.default-source" = "alsa_input.pci-0000_00_1f.3.HiFi__Mic2__source";
          };
        };

        # programs.openscreen.enable = true;
        # programs.openscreen.captureMouseClicks = true;

        hardware.amdgpu.initrd.enable = true; # sets boot.initrd.kernelModules = ["amdgpu"];

        boot.initrd.availableKernelModules = [
          "xhci_pci"
          "ahci"
          "nvme"
          "usbhid"
          "usb_storage"
          "sd_mod"
          "sr_mod"
          "rtsx_usb_sdmmc"
        ];
        boot.initrd.kernelModules = [ ];
        boot.kernelModules = [ "kvm-intel" ];
        boot.extraModulePackages = [ ];

        boot.loader.grub.enable = false;
        boot.loader.systemd-boot.enable = true;
        boot.loader.efi.canTouchEfiVariables = true;
        fileSystems."/" = {
          fsType = "ext4";
        };
        # ZFS pool only exists on the physical bare metal machine, not in VM tests
        boot.zfs.extraPools = lib.mkIf (!vmTest) [ "bardioc" ];
        fileSystems."/bardioc/private" = lib.mkIf (!vmTest) {
          device = "bardioc/private";
          fsType = "zfs";
          options = [ "nofail" ];
          neededForBoot = false; # set to true if system services depend on this data
        };
        fileSystems."/bardioc/public" = lib.mkIf (!vmTest) {
          device = "bardioc/public";
          fsType = "zfs";
          options = [ "nofail" ];
          neededForBoot = false;
        };

        hardware.graphics = {
          enable = true;
          enable32Bit = true;
          extraPackages = with pkgs; [
            libva
            libva-vdpau-driver
            libvdpau-va-gl
          ];
        };
        services.ollama-extra = {
          enable = true;
          package = unstable-pkgs.ollama-rocm;
          # Allow 2 concurrent requests (e.g. Enola UI + CLI, or parallel Enola requests)
          # instead of blocking behind 1 slot; adds only ~244 MiB KV cache on gemma4:26b
          # (q8_0, 8192 ctx) and keeps gemma4:12b 100% on GPU under LLAMA_ARG_FIT_TARGET=7168.
          numParallel = 2;
          environmentVariables = {
            # Work around RDNA 3 (gfx1102) ROCm/MES idle 100% gpu_busy_percent bug (ROCm/amdgpu#153)
            GPU_MAX_HW_QUEUES = "1";

            # Reserve 7 GiB in llama-server --fit so ~5.5 GiB remains free for the GNOME desktop
            # (2x 4K monitors, browser, IDEs: ~4.1 GiB) after mmproj (~1.3 GiB) and the unmeasured
            # Gemma 4 MTP draft model (~0.53 GiB) allocate ~1.84 GiB on top of the fit margin.
            # ROCm hipMemGetInfo reports Mesa-used VRAM as free; at 5120 MiB total VRAM still hit
            # 15.56 GiB (97.3%) with 13.39 GiB GTT spillover. At 7168 MiB, gemma4:26b caps around
            # ~10.5 GiB KFD VRAM while gemma4:12b (~7.6 GiB pre-mmproj) still fits 100% on GPU.
            # Note: Ollama 0.40.22 uses OLLAMA_GPU_OVERHEAD (bytes) in sched.go, but does NOT
            # forward it to the llama-server runner; LLAMA_ARG_FIT_TARGET (MiB) is what actually
            # controls llama-server's --fit VRAM margin.
            OLLAMA_GPU_OVERHEAD = "7516192768";
            LLAMA_ARG_FIT_TARGET = "7168";
          };
        };
        environment.systemPackages = with unstable-pkgs; [
          nvtop
        ];

        # https://jellyfin.org
        services.jellyfin = {
          enable = true;
          hardwareAcceleration = {
            enable = true;
            type = "vaapi";
            device = "/dev/dri/renderD128";
          };
          transcoding = {
            enableHardwareEncoding = true;
            hardwareDecodingCodecs = {
              h264 = true;
              hevc = true;
              hevc10bit = true;
              vp9 = true;
              av1 = true;
              mpeg2 = true;
              vc1 = true;
            };
            hardwareEncodingCodecs = {
              hevc = true;
              av1 = true;
            };
          };
        };
        users.users.jellyfin.extraGroups = [
          "media"
          "video"
          "render"
        ];
        systemd.services = lib.mkMerge [
          {
            jellyfin.serviceConfig.PrivateUsers = lib.mkForce false;
            # Lower Ollama CPU and disk I/O priority so interactive dual-4K GNOME and IDE
            # sessions preempt hybrid CPU MoE threads and multi-GB model cold loads.
            ollama.serviceConfig = {
              Nice = 10;
              IOSchedulingClass = "best-effort";
              IOSchedulingPriority = 7;
            };
            nixarr-dirs = lib.mkIf (!vmTest) {
              description = "Create Nixarr media directories on /bardioc/public";
              after = [ "bardioc-public.mount" ];
              bindsTo = [ "bardioc-public.mount" ];
              wantedBy = [ "bardioc-public.mount" ];
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = "${pkgs.systemd}/bin/systemd-tmpfiles --create --prefix=/bardioc/public";
              };
            };
          }
          (lib.mkIf (!vmTest) (
            lib.genAttrs
              [
                "jellyfin"
                "transmission"
                "radarr"
                "sonarr"
                "prowlarr"
                "seerr"
              ]
              (_: {
                after = [
                  "bardioc-public.mount"
                  "nixarr-dirs.service"
                ];
                bindsTo = [ "bardioc-public.mount" ];
                requires = [ "nixarr-dirs.service" ];
                wantedBy = [ "bardioc-public.mount" ];
              })
          ))
        ];

        services.backup = {
          enable = true;
          baseDir = "/bardioc/services";
          zfs = {
            enable = !vmTest;
            pool = "bardioc";
          };
          jobs.jellyfin = {
            srcDir = "/var/lib/jellyfin";
            sqliteDbs = [
              "data/jellyfin.db"
            ];
          };
          jobs.nixarr = {
            srcDir = "/var/lib/nixarr";
            sqliteDbs = [
              "radarr/radarr.db"
              "sonarr/sonarr.db"
              "prowlarr/prowlarr.db"
              "seerr/db/db.sqlite3"
            ];
          };
          jobs.enola = {
            srcDir = "/var/lib/enola/data";
          };
          jobs.pocket-id = {
            srcDir = "/var/lib/pocket-id";
            sqliteDbs = [
              "data/pocket-id.db"
            ];
          };
          jobs.prometheus = {
            srcDir = "/var/lib/prometheus2/data";
            prometheusSnapshotUrl = "http://127.0.0.1:${toString config.services.monitoring.prometheusPort}";
          };
        };

        services.backup-offsite = {
          enable = !vmTest;
          repos.services = {
            remotePath = "titan-backups/services";
            datasets = [
              "bardioc/services/enola"
              "bardioc/services/pocket-id"
              "bardioc/services/prometheus"
            ];
            afterUnits = [
              "backup-enola.service"
              "backup-pocket-id.service"
              "backup-prometheus.service"
            ];
          };
        };
      }
    )
  ];
}
