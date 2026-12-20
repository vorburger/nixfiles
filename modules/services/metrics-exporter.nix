_:
let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  flake.nixosModules.metrics-exporter = mkService {
    name = "metrics-exporter";
    description = "Prometheus node, SMART, process, ZFS, and WireGuard metrics exporters";
    extraOptions =
      { config, lib, ... }:
      {
        smartctlDevices = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "List of devices to monitor with smartctl exporter, e.g. [\"/dev/nvme0n1\"]. If empty, smartctl-exporter auto-detects devices.";
        };
        textfileDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/prometheus-node-exporter/textfile";
          description = "Directory for node_exporter textfile collector .prom files.";
        };
        enableDrm = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Enable node_exporter drm collector for AMD GPU busy % and VRAM metrics.";
        };
        enableProcess = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Enable prometheus-process-exporter for per-process CPU, memory, and disk I/O metrics.";
        };
        enableZfs = lib.mkOption {
          type = lib.types.bool;
          default = config.services.zfs-extra.enable;
          description = "Enable prometheus-zfs-exporter for ZFS pool health and capacity metrics.";
        };
        enableWireguard = lib.mkOption {
          type = lib.types.bool;
          default = config.services.wireguard.enable;
          description = "Enable prometheus-wireguard-exporter for per-peer handshake and traffic metrics.";
        };
      };
    content =
      {
        config,
        lib,
        selfCfg,
        ...
      }:
      {
        services.prometheus.exporters = {
          node = {
            enable = true;
            listenAddress = "127.0.0.1";
            enabledCollectors = [
              "systemd"
              "processes"
            ]
            ++ lib.optional selfCfg.enableDrm "drm";
            extraFlags = [ "--collector.textfile.directory=${selfCfg.textfileDir}" ];
          };
          smartctl = {
            enable = true;
            listenAddress = "127.0.0.1";
            devices = selfCfg.smartctlDevices;
          };
          process = lib.mkIf selfCfg.enableProcess {
            enable = true;
            listenAddress = "127.0.0.1";
            port = 9256;
            settings.process_names = [
              {
                name = "{{.Comm}}";
                cmdline = [ ".+" ];
              }
            ];
          };
          zfs = lib.mkIf selfCfg.enableZfs {
            enable = true;
            listenAddress = "127.0.0.1";
            port = 9134;
          };
          wireguard = lib.mkIf selfCfg.enableWireguard {
            enable = true;
            listenAddress = "127.0.0.1";
            port = 9586;
            latestHandshakeDelay = true;
          };
        };

        # Reading /proc/<pid>/io across all services requires CAP_DAC_READ_SEARCH and CAP_SYS_PTRACE.
        systemd.services.prometheus-process-exporter = lib.mkIf selfCfg.enableProcess {
          serviceConfig = {
            AmbientCapabilities = [
              "CAP_DAC_READ_SEARCH"
              "CAP_SYS_PTRACE"
            ];
            CapabilityBoundingSet = lib.mkForce [
              "CAP_DAC_READ_SEARCH"
              "CAP_SYS_PTRACE"
            ];
          };
        };

        systemd.tmpfiles.rules = [
          "d /var/lib/prometheus-node-exporter 0755 root root -"
          (
            if config.services.cve-report.enable then
              "d ${selfCfg.textfileDir} 0755 cve-report wheel -"
            else
              "d ${selfCfg.textfileDir} 0755 root root -"
          )
        ];
      };
  };
}
