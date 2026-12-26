{
  self,
  lib,
  ...
}:
let
  inherit (import ../../lib/mk-service.nix) mkService;
  network = import ../../lib/network.nix;
in
{
  flake.nixosModules.metrics-exporter = mkService {
    name = "metrics-exporter";
    description = "Prometheus node, SMART, process, systemd, cAdvisor, ZFS, and WireGuard metrics exporters";
    extraOptions =
      {
        config,
        lib,
        ...
      }:
      {
        exposeOverWireguard = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Bind all enabled exporters to this host's WireGuard IPv4 address (from lib/network.nix) instead of 127.0.0.1, ordered after the WireGuard interface unit.";
        };
        listenAddress = lib.mkOption {
          type = lib.types.str;
          default =
            if config.services.metrics-exporter.exposeOverWireguard then
              (network.hosts.${config.networking.hostName}.wireguardIpv4 or "127.0.0.1")
            else
              "127.0.0.1";
          description = "IP address on which Prometheus exporters and cAdvisor listen. Defaults to 127.0.0.1, or the host's WireGuard IPv4 when exposeOverWireguard is enabled.";
        };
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
          description = "Enable node_exporter drm collector and prometheus-amdgpu-extra textfile collector for AMD GPU busy %, VRAM, GTT, memory/VCN busy %, and ROCm/KFD process/queue metrics.";
        };
        enableProcess = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable prometheus-process-exporter for per-process CPU, memory, and disk I/O metrics.";
        };
        enableSystemd = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable prometheus-systemd-exporter for per-service IP accounting, restart counts, and timer metrics.";
        };
        enableCadvisor = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable cAdvisor (trimmed to /system.slice/*.service) for cgroup v2 per-service CPU, memory, disk I/O, OOM, and PSI metrics.";
        };
        cadvisorPort = lib.mkOption {
          type = lib.types.port;
          default = 9280;
          description = "Localhost port for cAdvisor (avoiding 8080 used by services.hello).";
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
        enableSystemdUnitHealth = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable generic systemd unit failure tracker textfile collector (preserves failed state across NixOS switch-to-configuration reset-failed and long timer reruns).";
        };
      };
    content =
      {
        config,
        lib,
        pkgs,
        selfCfg,
        ...
      }:
      let
        wgInterface = config.services.wireguard.interface or "wg0";
        wgDeps = lib.optionalAttrs selfCfg.exposeOverWireguard {
          after = [ "wireguard-${wgInterface}.service" ];
          wants = [ "wireguard-${wgInterface}.service" ];
        };
        expectedZfsDatasets = lib.sort lib.lessThan (
          lib.unique (
            map (fs: fs.device) (lib.filter (fs: fs.fsType == "zfs") (lib.attrValues config.fileSystems))
          )
        );
        expectedZfsMountedArgs = lib.concatMapStringsSep " " (
          ds: "--expected-mounted ${lib.escapeShellArg ds}"
        ) expectedZfsDatasets;
      in
      {
        assertions = [
          {
            assertion = selfCfg.exposeOverWireguard -> config.services.wireguard.enable;
            message = "services.metrics-exporter.exposeOverWireguard requires services.wireguard.enable = true.";
          }
          {
            assertion =
              selfCfg.exposeOverWireguard -> builtins.hasAttr config.networking.hostName network.hosts;
            message = "Host '${config.networking.hostName}' has services.metrics-exporter.exposeOverWireguard enabled, but is not defined in lib/network.nix.";
          }
        ];

        services.prometheus.exporters = {
          node = {
            enable = true;
            inherit (selfCfg) listenAddress;
            enabledCollectors = [
              "systemd"
              "processes"
            ]
            ++ lib.optional selfCfg.enableDrm "drm";
            extraFlags = [ "--collector.textfile.directory=${selfCfg.textfileDir}" ];
          };
          smartctl = {
            enable = true;
            inherit (selfCfg) listenAddress;
            devices = selfCfg.smartctlDevices;
          };
          process = lib.mkIf selfCfg.enableProcess {
            enable = true;
            inherit (selfCfg) listenAddress;
            port = 9256;
            extraFlags = [ "-threads=false" ];
            settings.process_names = [
              {
                name = "{{.Comm}}";
                cmdline = [ ".+" ];
              }
            ];
          };
          systemd = lib.mkIf selfCfg.enableSystemd {
            enable = true;
            inherit (selfCfg) listenAddress;
            port = 9558;
            extraFlags = [
              "--systemd.collector.enable-ip-accounting"
              "--systemd.collector.enable-restart-count"
              "--systemd.collector.unit-include=.+\\.(service|timer)"
            ];
          };
          zfs = lib.mkIf selfCfg.enableZfs {
            enable = true;
            inherit (selfCfg) listenAddress;
            port = 9134;
          };
          wireguard = lib.mkIf selfCfg.enableWireguard {
            enable = true;
            inherit (selfCfg) listenAddress;
            port = 9586;
            latestHandshakeDelay = true;
          };
        };

        services.cadvisor = lib.mkIf selfCfg.enableCadvisor {
          enable = true;
          inherit (selfCfg) listenAddress;
          port = selfCfg.cadvisorPort;
          extraOptions = [
            "--enable_metrics=cpu,memory,diskIO,oom_event,pressure"
            "--housekeeping_interval=15s"
            "--max_housekeeping_interval=30s"
            "--store_container_labels=false"
            "--raw_cgroup_prefix_whitelist=/system.slice"
          ];
        };

        users.groups.prometheus-textfile = { };

        users.users =
          lib.optionalAttrs config.services.cve-report.enable {
            cve-report.extraGroups = [ "prometheus-textfile" ];
          }
          // lib.optionalAttrs selfCfg.enableSystemdUnitHealth {
            systemd-unit-health = {
              isSystemUser = true;
              group = "prometheus-textfile";
              description = "Prometheus systemd unit health textfile collector";
            };
          }
          // lib.optionalAttrs selfCfg.enableZfs {
            zfs-status = {
              isSystemUser = true;
              group = "prometheus-textfile";
              description = "Prometheus ZFS zpool status textfile collector";
            };
          }
          // lib.optionalAttrs selfCfg.enableDrm {
            amdgpu-extra = {
              isSystemUser = true;
              group = "prometheus-textfile";
              description = "Prometheus AMDGPU and ROCm/KFD sysfs textfile collector";
            };
          };

        # Reading /proc/<pid>/io across all services requires CAP_DAC_READ_SEARCH and CAP_SYS_PTRACE.
        systemd.services = {
          prometheus-node-exporter = lib.mkIf selfCfg.exposeOverWireguard wgDeps;
          prometheus-smartctl-exporter = lib.mkIf selfCfg.exposeOverWireguard wgDeps;
          prometheus-systemd-exporter = lib.mkIf (
            selfCfg.enableSystemd && selfCfg.exposeOverWireguard
          ) wgDeps;
          prometheus-zfs-exporter = lib.mkIf (selfCfg.enableZfs && selfCfg.exposeOverWireguard) wgDeps;
          prometheus-wireguard-exporter = lib.mkIf (
            selfCfg.enableWireguard && selfCfg.exposeOverWireguard
          ) wgDeps;
          cadvisor = lib.mkIf (selfCfg.enableCadvisor && selfCfg.exposeOverWireguard) wgDeps;

          prometheus-process-exporter = lib.mkIf selfCfg.enableProcess (
            wgDeps
            // {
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
            }
          );

          prometheus-systemd-unit-health = lib.mkIf selfCfg.enableSystemdUnitHealth {
            description = "Export persistent systemd service failure metrics to Prometheus textfile collector";
            wantedBy = [ "multi-user.target" ];
            after = [ "systemd-tmpfiles-setup.service" ];
            serviceConfig = {
              Type = "simple";
              User = "systemd-unit-health";
              Group = "prometheus-textfile";
              RuntimeDirectory = "prometheus-systemd-unit-health";
              ExecStart = "${lib.getExe pkgs.python3} ${./_systemd-unit-health.py} --output ${selfCfg.textfileDir}/systemd-unit-health.prom --state /run/prometheus-systemd-unit-health/state.json --interval 15 --systemctl ${pkgs.systemd}/bin/systemctl";
              Restart = "always";
              RestartSec = "5s";
              UMask = "0022";
              NoNewPrivileges = true;
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectControlGroups = true;
              ReadWritePaths = [ selfCfg.textfileDir ];
              RestrictAddressFamilies = [ "AF_UNIX" ];
            };
          };

          prometheus-zfs-status = lib.mkIf selfCfg.enableZfs {
            description = "Export ZFS vdev error and scrub metrics to Prometheus textfile collector";
            wantedBy = [ "multi-user.target" ];
            after = [ "systemd-tmpfiles-setup.service" ];
            serviceConfig = {
              Type = "simple";
              User = "zfs-status";
              Group = "prometheus-textfile";
              ExecStart = "${lib.getExe pkgs.python3} ${./_zfs-status.py} --output ${selfCfg.textfileDir}/zfs-status.prom --interval 60 --zpool ${config.boot.zfs.package}/bin/zpool --zfs ${config.boot.zfs.package}/bin/zfs${
                lib.optionalString (expectedZfsDatasets != [ ]) " ${expectedZfsMountedArgs}"
              }";
              Restart = "always";
              RestartSec = "5s";
              UMask = "0022";
              NoNewPrivileges = true;
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
              PrivateDevices = false;
              DevicePolicy = "closed";
              DeviceAllow = [ "/dev/zfs rw" ];
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectControlGroups = true;
              ReadWritePaths = [ selfCfg.textfileDir ];
              RestrictAddressFamilies = [
                "AF_UNIX"
                "AF_NETLINK"
              ];
            };
          };

          prometheus-amdgpu-extra = lib.mkIf selfCfg.enableDrm {
            description = "Export AMDGPU engine busy and ROCm/KFD metrics to Prometheus textfile collector";
            wantedBy = [ "multi-user.target" ];
            after = [ "systemd-tmpfiles-setup.service" ];
            serviceConfig = {
              Type = "simple";
              User = "amdgpu-extra";
              Group = "prometheus-textfile";
              ExecStart = "${lib.getExe pkgs.python3} ${./_amdgpu-extra.py} --output ${selfCfg.textfileDir}/amdgpu-extra.prom --interval 15";
              Restart = "always";
              RestartSec = "5s";
              UMask = "0022";
              NoNewPrivileges = true;
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
              PrivateDevices = true;
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectControlGroups = true;
              ReadWritePaths = [ selfCfg.textfileDir ];
              RestrictAddressFamilies = "none";
            };
          };
        };

        systemd.tmpfiles.rules = [
          "d /var/lib/prometheus-node-exporter 0755 root root -"
          "d ${selfCfg.textfileDir} 1775 root prometheus-textfile -"
        ];
      };
  };

  perSystem =
    {
      pkgs,
      system,
      ...
    }:
    lib.optionalAttrs (system == "x86_64-linux") {
      checks.systemd-unit-health =
        pkgs.runCommand "systemd-unit-health-check"
          {
            nativeBuildInputs = [ pkgs.python3 ];
          }
          ''
            set -euo pipefail
            python3 -m py_compile ${./_systemd-unit-health.py}
            python3 - <<'EOF'
            import importlib.util
            import unittest

            spec = importlib.util.spec_from_file_location(
                "systemd_unit_health",
                "${./_systemd-unit-health.py}",
            )
            mod = importlib.util.module_from_spec(spec)
            assert spec.loader is not None
            spec.loader.exec_module(mod)


            def make_unit(
                unit_id,
                active="inactive",
                load="loaded",
                inv_id="inv-1",
                inact=0,
                chg=0,
            ):
                return {
                    "Id": unit_id,
                    "LoadState": load,
                    "ActiveState": active,
                    "InvocationID": inv_id,
                    "InactiveEnterTimestampMonotonic": str(inact),
                    "StateChangeTimestampMonotonic": str(chg),
                }


            class TestSystemdUnitHealth(unittest.TestCase):
                def test_parse_systemctl_show(self):
                    raw = (
                        "Id=a.service\nActiveState=failed\n\n"
                        "Id=b.service\nActiveState=active\n"
                    )
                    parsed = mod.parse_systemctl_show(raw)
                    self.assertEqual(len(parsed), 2)
                    self.assertEqual(parsed[0]["Id"], "a.service")
                    self.assertEqual(parsed[1]["ActiveState"], "active")

                def test_failed_unit_detected(self):
                    units = [make_unit("enola-builder.service", active="failed", inv_id="aaa")]
                    res = mod.update_failed_units(units, {})
                    self.assertEqual(res, {"enola-builder.service": {"invocation_id": "aaa"}})

                def test_survives_reset_failed_same_invocation(self):
                    prev = {"enola-builder.service": {"invocation_id": "aaa"}}
                    units = [
                        make_unit(
                            "enola-builder.service",
                            active="inactive",
                            inv_id="aaa",
                            inact=100,
                            chg=200,
                        )
                    ]
                    res = mod.update_failed_units(units, prev)
                    self.assertEqual(res, {"enola-builder.service": {"invocation_id": "aaa"}})

                def test_cold_start_detects_reset_failed_unit(self):
                    units = [
                        make_unit(
                            "cve-report.service",
                            active="inactive",
                            inv_id="bbb",
                            inact=100,
                            chg=250,
                        )
                    ]
                    res = mod.update_failed_units(units, {})
                    self.assertEqual(res, {"cve-report.service": {"invocation_id": "bbb"}})

                def test_long_rerun_preserves_failure(self):
                    prev = {"backup.service": {"invocation_id": "ccc"}}
                    for state in ("activating", "deactivating", "reloading"):
                        units = [make_unit("backup.service", active=state, inv_id="ddd")]
                        res = mod.update_failed_units(units, prev)
                        self.assertIn("backup.service", res, f"lost on {state}")

                def test_genuine_recovery_clears_inactive_unit(self):
                    prev = {"enola-builder.service": {"invocation_id": "aaa"}}
                    units = [
                        make_unit(
                            "enola-builder.service",
                            active="inactive",
                            inv_id="bbb",
                            inact=300,
                            chg=300,
                        )
                    ]
                    self.assertEqual(mod.update_failed_units(units, prev), {})

                def test_daemon_recovery_clears_active_unit(self):
                    prev = {"caddy.service": {"invocation_id": "aaa"}}
                    units = [make_unit("caddy.service", active="active", inv_id="bbb")]
                    self.assertEqual(mod.update_failed_units(units, prev), {})

                def test_success_exit_status_and_condition_skip_not_flagged(self):
                    units = [
                        make_unit(
                            "fwupd-refresh.service",
                            active="inactive",
                            inv_id="eee",
                            inact=500,
                            chg=500,
                        ),
                        make_unit(
                            "tmp-clean-on-boot.service",
                            active="inactive",
                            inv_id="fff",
                            inact=0,
                            chg=0,
                        ),
                    ]
                    self.assertEqual(mod.update_failed_units(units, {}), {})

                def test_unloaded_and_removed_units_cleared(self):
                    prev = {
                        "gone.service": {"invocation_id": "1"},
                        "unloaded.service": {"invocation_id": "2"},
                    }
                    units = [make_unit("unloaded.service", active="inactive", load="not-found", inact=10, chg=20)]
                    self.assertEqual(mod.update_failed_units(units, prev), {})

                def test_prometheus_label_escaping(self):
                    escaped = mod.escape_label_value(r'foo\x2d"bar".service' + "\n")
                    self.assertEqual(escaped, r'foo\\x2d\"bar\".service\n')
                    metrics = mod.format_prometheus_metrics(
                        {r'foo\x2d"bar".service': {"invocation_id": "1"}},
                        1700000000.9,
                    )
                    self.assertIn(r'systemd_unit_failed{name="foo\\x2d\"bar\".service"} 1', metrics)
                    self.assertIn("systemd_unit_failed_count 1", metrics)
                    self.assertIn("systemd_unit_health_last_scrape_timestamp_seconds 1700000000", metrics)

                def test_parse_unix_timestamp(self):
                    self.assertEqual(mod.parse_unix_timestamp("@1700000123"), 1700000123)
                    self.assertEqual(mod.parse_unix_timestamp("1700000456"), 1700000456)
                    self.assertEqual(mod.parse_unix_timestamp("n/a"), 0)
                    self.assertEqual(mod.parse_unix_timestamp(""), 0)
                    self.assertEqual(mod.parse_unix_timestamp(None), 0)
                    self.assertEqual(mod.parse_unix_timestamp("0"), 0)

                def test_build_and_format_timer_metrics(self):
                    timers = [
                        {
                            "Id": "backup-offsite-services.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "backup-offsite-services.service",
                            "LastTriggerUSec": "@1700000000",
                            "NextElapseUSecRealtime": "@1700086400",
                        },
                        {
                            "Id": "broken.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "",
                            "LastTriggerUSec": "n/a",
                            "NextElapseUSecRealtime": "n/a",
                        },
                        {
                            "Id": "unloaded.timer",
                            "LoadState": "not-found",
                            "ActiveState": "inactive",
                            "Unit": "unloaded.service",
                        },
                    ]
                    services = [
                        {
                            "Id": "backup-offsite-services.service",
                            "ExecMainStartTimestampMonotonic": "1000000",
                            "ExecMainExitTimestampMonotonic": "13500000",
                        }
                    ]
                    failed = {"broken.service": {"invocation_id": "xyz"}}
                    timer_metrics = mod.build_timer_metrics(timers, services, failed)
                    self.assertEqual(len(timer_metrics), 2)
                    by_timer = {t["timer"]: t for t in timer_metrics}
                    self.assertEqual(by_timer["backup-offsite-services.timer"]["healthy"], 1)
                    self.assertEqual(by_timer["backup-offsite-services.timer"]["last_trigger"], 1700000000)
                    self.assertEqual(by_timer["backup-offsite-services.timer"]["next_elapse"], 1700086400)
                    self.assertAlmostEqual(by_timer["backup-offsite-services.timer"]["duration"], 12.5)
                    self.assertEqual(by_timer["broken.timer"]["unit"], "broken.service")
                    self.assertEqual(by_timer["broken.timer"]["healthy"], 0)
                    self.assertIsNone(by_timer["broken.timer"]["duration"])

                    output = mod.format_prometheus_metrics(failed, 1700000100.0, timers=timer_metrics)
                    self.assertIn(
                        'systemd_timer_unit_healthy{timer="backup-offsite-services.timer",unit="backup-offsite-services.service"} 1',
                        output,
                    )
                    self.assertIn(
                        'systemd_timer_unit_healthy{timer="broken.timer",unit="broken.service"} 0',
                        output,
                    )
                    self.assertIn(
                        'systemd_timer_last_trigger_timestamp_seconds{timer="backup-offsite-services.timer",unit="backup-offsite-services.service"} 1700000000',
                        output,
                    )
                    self.assertIn(
                        'systemd_timer_next_elapse_timestamp_seconds{timer="backup-offsite-services.timer",unit="backup-offsite-services.service"} 1700086400',
                        output,
                    )
                    self.assertIn(
                        'systemd_timer_last_duration_seconds{timer="backup-offsite-services.timer",unit="backup-offsite-services.service"} 12.500',
                        output,
                    )

                def test_parse_monotonic_timespan_seconds(self):
                    self.assertAlmostEqual(mod.parse_monotonic_timespan_seconds("45min 12.5s"), 2712.5)
                    self.assertAlmostEqual(mod.parse_monotonic_timespan_seconds("1d 2h 3min 4s"), 93784.0)
                    self.assertAlmostEqual(mod.parse_monotonic_timespan_seconds("500ms"), 0.5)
                    self.assertAlmostEqual(mod.parse_monotonic_timespan_seconds("1500000"), 1.5)
                    self.assertEqual(mod.parse_monotonic_timespan_seconds("infinity"), 0.0)
                    self.assertEqual(mod.parse_monotonic_timespan_seconds("0"), 0.0)
                    self.assertEqual(mod.parse_monotonic_timespan_seconds("n/a"), 0.0)
                    self.assertEqual(mod.parse_monotonic_timespan_seconds(""), 0.0)
                    self.assertEqual(mod.parse_monotonic_timespan_seconds(None), 0.0)

                def test_monotonic_next_elapse_and_inactive_and_midrun_duration(self):
                    timers = [
                        {
                            "Id": "mono.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "mono.service",
                            "LastTriggerUSec": "@1700000000",
                            "NextElapseUSecRealtime": "n/a",
                            "NextElapseUSecMonotonic": "10min",
                        },
                        {
                            "Id": "both.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "both.service",
                            "LastTriggerUSec": "@1700000000",
                            "NextElapseUSecRealtime": "@1700000900",
                            "NextElapseUSecMonotonic": "10min",
                        },
                        {
                            "Id": "stopped.timer",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Unit": "stopped.service",
                            "LastTriggerUSec": "n/a",
                            "NextElapseUSecRealtime": "n/a",
                            "NextElapseUSecMonotonic": "infinity",
                        },
                    ]
                    services = [
                        {
                            "Id": "mono.service",
                            "ExecMainStartTimestampMonotonic": "20000000",
                            "ExecMainExitTimestampMonotonic": "13500000",
                        }
                    ]
                    timer_metrics = mod.build_timer_metrics(
                        timers,
                        services,
                        {},
                        prev_durations={"mono.service": 12.5},
                        now_epoch=1700000000.0,
                        now_monotonic=300.0,
                    )
                    by_timer = {t["timer"]: t for t in timer_metrics}
                    self.assertEqual(by_timer["mono.timer"]["next_elapse"], 1700000300)
                    self.assertAlmostEqual(by_timer["mono.timer"]["duration"], 12.5)
                    self.assertEqual(by_timer["mono.timer"]["healthy"], 1)
                    self.assertEqual(by_timer["both.timer"]["next_elapse"], 1700000300)
                    self.assertEqual(by_timer["stopped.timer"]["healthy"], 2)
                    self.assertEqual(by_timer["stopped.timer"]["next_elapse"], 0)

                def test_load_state_v1_and_v2(self):
                    import json
                    import tempfile
                    from pathlib import Path

                    with tempfile.TemporaryDirectory() as tmp:
                        v1_path = Path(tmp) / "v1.json"
                        v1_path.write_text(
                            json.dumps({"foo.service": {"invocation_id": "abc"}}),
                            encoding="utf-8",
                        )
                        failed_v1, durations_v1 = mod.load_state(v1_path)
                        self.assertEqual(failed_v1, {"foo.service": {"invocation_id": "abc"}})
                        self.assertEqual(durations_v1, {})

                        v2_path = Path(tmp) / "v2.json"
                        v2_path.write_text(
                            json.dumps(
                                {
                                    "version": 2,
                                    "failed_units": {"bar.service": {"invocation_id": "def"}},
                                    "last_durations": {"backup.service": 42.25},
                                }
                            ),
                            encoding="utf-8",
                        )
                        failed_v2, durations_v2 = mod.load_state(v2_path)
                        self.assertEqual(failed_v2, {"bar.service": {"invocation_id": "def"}})
                        self.assertEqual(durations_v2, {"backup.service": 42.25})

                def test_running_and_retrying_and_remain_after_exit(self):
                    timers = [
                        {
                            "Id": "oneshot-running.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "oneshot-running.service",
                            "LastTriggerUSec": "@1700000000",
                            "NextElapseUSecRealtime": "@1700086400",
                        },
                        {
                            "Id": "execstartpre.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "execstartpre.service",
                            "LastTriggerUSec": "@1700000000",
                            "NextElapseUSecRealtime": "@1700086400",
                        },
                        {
                            "Id": "retrying.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "retrying.service",
                            "LastTriggerUSec": "@1700000000",
                            "NextElapseUSecRealtime": "@1700086400",
                        },
                        {
                            "Id": "remain-after-exit.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "remain-after-exit.service",
                            "LastTriggerUSec": "@1700000000",
                            "NextElapseUSecRealtime": "@1700086400",
                        },
                        {
                            "Id": "simple-running.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "simple-running.service",
                            "LastTriggerUSec": "@1700000000",
                            "NextElapseUSecRealtime": "@1700086400",
                        },
                    ]
                    services = [
                        {
                            "Id": "oneshot-running.service",
                            "ActiveState": "activating",
                            "SubState": "start",
                            "ExecMainStartTimestampMonotonic": "250000000",
                            "ExecMainExitTimestampMonotonic": "100000000",
                            "StateChangeTimestampMonotonic": "249000000",
                        },
                        {
                            "Id": "execstartpre.service",
                            "ActiveState": "activating",
                            "SubState": "start-pre",
                            "ExecMainStartTimestampMonotonic": "100000000",
                            "ExecMainExitTimestampMonotonic": "100000000",
                            "StateChangeTimestampMonotonic": "280000000",
                        },
                        {
                            "Id": "retrying.service",
                            "ActiveState": "activating",
                            "SubState": "start",
                            "ExecMainStartTimestampMonotonic": "290000000",
                            "ExecMainExitTimestampMonotonic": "100000000",
                            "StateChangeTimestampMonotonic": "289000000",
                        },
                        {
                            "Id": "remain-after-exit.service",
                            "ActiveState": "active",
                            "SubState": "exited",
                            "ExecMainStartTimestampMonotonic": "100000000",
                            "ExecMainExitTimestampMonotonic": "102000000",
                            "StateChangeTimestampMonotonic": "102000000",
                        },
                        {
                            "Id": "simple-running.service",
                            "ActiveState": "active",
                            "SubState": "running",
                            "ExecMainStartTimestampMonotonic": "270000000",
                            "ExecMainExitTimestampMonotonic": "0",
                            "StateChangeTimestampMonotonic": "270000000",
                        },
                    ]
                    failed = {"retrying.service": {"invocation_id": "prev-fail"}}
                    timer_metrics = mod.build_timer_metrics(
                        timers,
                        services,
                        failed,
                        prev_durations={"oneshot-running.service": 45.0},
                        now_epoch=1700000300.0,
                        now_monotonic=300.0,
                    )
                    by_timer = {t["timer"]: t for t in timer_metrics}

                    self.assertEqual(by_timer["oneshot-running.timer"]["healthy"], 3)
                    self.assertAlmostEqual(by_timer["oneshot-running.timer"]["duration"], 45.0)
                    self.assertAlmostEqual(by_timer["oneshot-running.timer"]["running_duration"], 50.0)

                    self.assertEqual(by_timer["execstartpre.timer"]["healthy"], 3)
                    self.assertAlmostEqual(by_timer["execstartpre.timer"]["running_duration"], 20.0)

                    self.assertEqual(by_timer["retrying.timer"]["healthy"], 4)
                    self.assertAlmostEqual(by_timer["retrying.timer"]["running_duration"], 10.0)

                    self.assertFalse(mod.is_service_running(services[3]))
                    self.assertEqual(by_timer["remain-after-exit.timer"]["healthy"], 1)
                    self.assertIsNone(by_timer["remain-after-exit.timer"]["running_duration"])

                    self.assertTrue(mod.is_service_running(services[4]))
                    self.assertEqual(by_timer["simple-running.timer"]["healthy"], 3)
                    self.assertAlmostEqual(by_timer["simple-running.timer"]["running_duration"], 30.0)

                    output = mod.format_prometheus_metrics(failed, 1700000300.0, timers=timer_metrics)
                    self.assertIn(
                        'systemd_timer_running_duration_seconds{timer="oneshot-running.timer",unit="oneshot-running.service"} 50.000',
                        output,
                    )
                    self.assertIn(
                        'systemd_timer_unit_healthy{timer="retrying.timer",unit="retrying.service"} 4',
                        output,
                    )

                def test_parse_unit_list_handles_quotes(self):
                    raw = (
                        'sysinit.target "bardioc-services-pocket\\x2did.mount" '
                        "bardioc-public.mount"
                    )
                    self.assertEqual(
                        mod.parse_unit_list(raw),
                        [
                            "sysinit.target",
                            r"bardioc-services-pocket\x2did.mount",
                            "bardioc-public.mount",
                        ],
                    )
                    self.assertEqual(mod.parse_unit_list(""), [])

                def test_detect_dependency_skipped_timer_units(self):
                    timers = [
                        {
                            "Id": "never-ran.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "never-ran.service",
                            "LastTriggerUSec": "@1700003600",
                            "LastTriggerUSecMonotonic": "1h 8min",
                        },
                        {
                            "Id": "repeat-skipped.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "repeat-skipped.service",
                            "LastTriggerUSec": "@1700003600",
                            "LastTriggerUSecMonotonic": "2h",
                        },
                        {
                            "Id": "prev-boot.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "prev-boot.service",
                            "LastTriggerUSec": "@1699900000",
                            "LastTriggerUSecMonotonic": "0",
                        },
                        {
                            "Id": "condition-skipped.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "condition-skipped.service",
                            "LastTriggerUSec": "@1700003600",
                            "LastTriggerUSecMonotonic": "1h",
                        },
                        {
                            "Id": "queued.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "queued.service",
                            "LastTriggerUSec": "@1700003600",
                            "LastTriggerUSecMonotonic": "1h",
                        },
                        {
                            "Id": "recovered.timer",
                            "LoadState": "loaded",
                            "ActiveState": "active",
                            "Unit": "recovered.service",
                            "LastTriggerUSec": "@1700003600",
                            "LastTriggerUSecMonotonic": "1h",
                        },
                    ]
                    services = [
                        {
                            "Id": "never-ran.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "ConditionTimestamp": "",
                            "ExecMainStartTimestamp": "",
                            "StateChangeTimestamp": "",
                        },
                        {
                            "Id": "repeat-skipped.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "ConditionTimestamp": "@1700000000",
                            "ExecMainStartTimestamp": "@1700000001",
                            "StateChangeTimestamp": "@1700000020",
                        },
                        {
                            "Id": "prev-boot.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "ConditionTimestamp": "",
                            "ExecMainStartTimestamp": "",
                            "StateChangeTimestamp": "",
                        },
                        {
                            "Id": "condition-skipped.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "ConditionTimestamp": "@1700003601",
                            "ExecMainStartTimestamp": "",
                            "StateChangeTimestamp": "",
                        },
                        {
                            "Id": "queued.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "42 start waiting",
                            "ConditionTimestamp": "",
                            "ExecMainStartTimestamp": "",
                            "StateChangeTimestamp": "",
                        },
                        {
                            "Id": "recovered.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "ConditionTimestamp": "@1700003650",
                            "ExecMainStartTimestamp": "@1700003651",
                            "StateChangeTimestamp": "@1700003660",
                        },
                    ]
                    skipped = mod.detect_dependency_skipped_timer_units(timers, services)
                    self.assertEqual(
                        set(skipped),
                        {"never-ran.service", "repeat-skipped.service"},
                    )
                    self.assertEqual(
                        skipped["never-ran.service"]["invocation_id"],
                        "timer-dependency-skip:1700003600",
                    )

                def test_detect_dependency_skipped_boot_units(self):
                    units = [
                        {
                            "Id": "transmission.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "WantedBy": "multi-user.target",
                            "Requires": "nixarr-dirs.service",
                            "BindsTo": "bardioc-public.mount",
                            "Requisite": "",
                            "ConditionTimestampMonotonic": "0",
                            "ExecMainStartTimestampMonotonic": "0",
                            "InactiveEnterTimestampMonotonic": "0",
                        },
                        {
                            "Id": "quoted-dep.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "WantedBy": "multi-user.target",
                            "Requires": '"bardioc-services-pocket\\x2did.mount"',
                            "BindsTo": "",
                            "Requisite": "",
                            "ConditionTimestampMonotonic": "0",
                            "ExecMainStartTimestampMonotonic": "0",
                            "InactiveEnterTimestampMonotonic": "0",
                        },
                        {
                            "Id": "condition-no.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "WantedBy": "multi-user.target",
                            "Requires": "bardioc-public.mount",
                            "BindsTo": "",
                            "Requisite": "",
                            "ConditionTimestampMonotonic": "102093369",
                            "ExecMainStartTimestampMonotonic": "0",
                            "InactiveEnterTimestampMonotonic": "0",
                        },
                        {
                            "Id": "deps-active.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "WantedBy": "multi-user.target",
                            "Requires": "ok.mount",
                            "BindsTo": "",
                            "Requisite": "",
                            "ConditionTimestampMonotonic": "0",
                            "ExecMainStartTimestampMonotonic": "0",
                            "InactiveEnterTimestampMonotonic": "0",
                        },
                        {
                            "Id": "timer-unit.service",
                            "LoadState": "loaded",
                            "ActiveState": "inactive",
                            "Job": "",
                            "WantedBy": "multi-user.target",
                            "Requires": "bardioc-public.mount",
                            "BindsTo": "",
                            "Requisite": "",
                            "ConditionTimestampMonotonic": "0",
                            "ExecMainStartTimestampMonotonic": "0",
                            "InactiveEnterTimestampMonotonic": "0",
                        },
                    ]
                    states = {
                        "multi-user.target": "active",
                        "graphical.target": "active",
                        "bardioc-public.mount": "inactive",
                        "nixarr-dirs.service": "inactive",
                        r"bardioc-services-pocket\x2did.mount": "inactive",
                        "ok.mount": "active",
                    }
                    skipped = mod.detect_dependency_skipped_boot_units(
                        units, states, timer_target_units={"timer-unit.service"}
                    )
                    self.assertEqual(
                        set(skipped),
                        {"transmission.service", "quoted-dep.service"},
                    )
                    self.assertEqual(
                        mod.detect_dependency_skipped_boot_units(
                            units,
                            {**states, "multi-user.target": "activating"},
                            timer_target_units={"timer-unit.service"},
                        ),
                        {},
                    )


            suite = unittest.defaultTestLoader.loadTestsFromTestCase(TestSystemdUnitHealth)
            result = unittest.TextTestRunner(verbosity=2).run(suite)
            if not result.wasSuccessful():
                raise SystemExit(1)
            EOF
            echo "OK: systemd-unit-health py_compile and unit tests passed" > $out
          '';

      checks.zfs-status =
        pkgs.runCommand "zfs-status-check"
          {
            nativeBuildInputs = [ pkgs.python3 ];
          }
          ''
            set -euo pipefail
            python3 -m py_compile ${./_zfs-status.py}
            python3 - <<'EOF'
            import importlib.util
            import unittest

            spec = importlib.util.spec_from_file_location(
                "zfs_status",
                "${./_zfs-status.py}",
            )
            mod = importlib.util.module_from_spec(spec)
            assert spec.loader is not None
            spec.loader.exec_module(mod)


            class TestZfsStatus(unittest.TestCase):
                def test_empty_pools(self):
                    metrics = mod.format_prometheus_metrics({"pools": {}}, 1700000000.9)
                    self.assertIn("# TYPE zfs_pool_error_count gauge", metrics)
                    self.assertIn("# TYPE zfs_vdev_errors gauge", metrics)
                    self.assertIn(
                        "zfs_status_last_scrape_timestamp_seconds 1700000000", metrics
                    )
                    self.assertNotIn("zfs_pool_error_count{", metrics)
                    self.assertNotIn("zfs_vdev_errors{", metrics)

                def test_healthy_mirror_and_completed_scrub(self):
                    data = {
                        "pools": {
                            "bardioc": {
                                "name": "bardioc",
                                "state": "ONLINE",
                                "error_count": 0,
                                "scan_stats": {
                                    "function": "scrub",
                                    "state": "FINISHED",
                                    "end_time": 1700000123,
                                    "errors": 0,
                                },
                                "vdevs": {
                                    "bardioc": {
                                        "name": "bardioc",
                                        "vdev_type": "root",
                                        "state": "ONLINE",
                                        "read_errors": 0,
                                        "write_errors": 0,
                                        "checksum_errors": 0,
                                        "vdevs": {
                                            "mirror-0": {
                                                "name": "mirror-0",
                                                "vdev_type": "mirror",
                                                "state": "ONLINE",
                                                "read_errors": 0,
                                                "write_errors": 0,
                                                "checksum_errors": 0,
                                                "vdevs": {
                                                    "disk-a": {
                                                        "name": "disk-a",
                                                        "vdev_type": "disk",
                                                        "state": "ONLINE",
                                                        "read_errors": 0,
                                                        "write_errors": 0,
                                                        "checksum_errors": 0,
                                                    },
                                                    "disk-b": {
                                                        "name": "disk-b",
                                                        "vdev_type": "disk",
                                                        "state": "ONLINE",
                                                        "read_errors": 0,
                                                        "write_errors": 0,
                                                        "checksum_errors": 0,
                                                    },
                                                },
                                            }
                                        },
                                    }
                                },
                            }
                        }
                    }
                    metrics = mod.format_prometheus_metrics(data, 1700000200)
                    self.assertIn('zfs_pool_error_count{pool="bardioc"} 0', metrics)
                    self.assertIn('zfs_pool_scrub_in_progress{pool="bardioc"} 0', metrics)
                    self.assertIn('zfs_pool_scrub_errors{pool="bardioc"} 0', metrics)
                    self.assertIn(
                        'zfs_pool_scrub_end_timestamp_seconds{pool="bardioc"} 1700000123',
                        metrics,
                    )
                    self.assertIn(
                        'zfs_vdev_errors{pool="bardioc",vdev="disk-a",vdev_type="disk",error_type="read"} 0',
                        metrics,
                    )
                    self.assertIn(
                        'zfs_vdev_state{pool="bardioc",vdev="disk-b",vdev_type="disk",state="ONLINE"} 1',
                        metrics,
                    )
                    self.assertNotIn('vdev="bardioc"', metrics)
                    self.assertNotIn('vdev="mirror-0"', metrics)

                def test_leaf_vdev_errors_int_and_string(self):
                    data = {
                        "pools": {
                            "bardioc": {
                                "name": "bardioc",
                                "error_count": "2",
                                "scan_stats": {
                                    "function": "scrub",
                                    "state": "FINISHED",
                                    "end_time": "1700000555",
                                    "errors": "1",
                                },
                                "vdevs": {
                                    "bardioc": {
                                        "name": "bardioc",
                                        "vdev_type": "root",
                                        "state": "DEGRADED",
                                        "vdevs": {
                                            "disk-a": {
                                                "name": "disk-a",
                                                "vdev_type": "disk",
                                                "state": "DEGRADED",
                                                "read_errors": 3,
                                                "write_errors": "4",
                                                "checksum_errors": 5,
                                            }
                                        },
                                    }
                                },
                            }
                        }
                    }
                    metrics = mod.format_prometheus_metrics(data, 1700000600)
                    self.assertIn('zfs_pool_error_count{pool="bardioc"} 2', metrics)
                    self.assertIn('zfs_pool_scrub_errors{pool="bardioc"} 1', metrics)
                    self.assertIn(
                        'zfs_vdev_errors{pool="bardioc",vdev="disk-a",vdev_type="disk",error_type="read"} 3',
                        metrics,
                    )
                    self.assertIn(
                        'zfs_vdev_errors{pool="bardioc",vdev="disk-a",vdev_type="disk",error_type="write"} 4',
                        metrics,
                    )
                    self.assertIn(
                        'zfs_vdev_errors{pool="bardioc",vdev="disk-a",vdev_type="disk",error_type="checksum"} 5',
                        metrics,
                    )
                    self.assertIn(
                        'zfs_vdev_state{pool="bardioc",vdev="disk-a",vdev_type="disk",state="DEGRADED"} 1',
                        metrics,
                    )

                def test_active_scrub_omits_end_timestamp(self):
                    data = {
                        "pools": {
                            "bardioc": {
                                "name": "bardioc",
                                "error_count": 0,
                                "scan_stats": {
                                    "function": "scrub",
                                    "state": "SCANNING",
                                    "end_time": 0,
                                    "errors": 0,
                                },
                                "vdevs": {},
                            }
                        }
                    }
                    metrics = mod.format_prometheus_metrics(data, 1700000700)
                    self.assertIn('zfs_pool_scrub_in_progress{pool="bardioc"} 1', metrics)
                    self.assertIn('zfs_pool_scrub_errors{pool="bardioc"} 0', metrics)
                    self.assertNotIn("zfs_pool_scrub_end_timestamp_seconds{", metrics)

                def test_label_escaping(self):
                    data = {
                        "pools": {
                            'p\\1"x\n': {
                                "name": 'p\\1"x\n',
                                "error_count": 0,
                                "vdevs": {},
                            }
                        }
                    }
                    datasets = [
                        {
                            "name": 'p\\1"x\n/ds',
                            "pool": 'p\\1"x\n',
                            "encryption": "aes-256-gcm",
                            "keystatus": "unavailable",
                            "keylocation": "prompt",
                            "mounted": "no",
                        }
                    ]
                    metrics = mod.format_prometheus_metrics(
                        data,
                        1700000800,
                        datasets=datasets,
                        expected_mounted=['p\\1"x\n/ds'],
                    )
                    self.assertIn(r'zfs_pool_error_count{pool="p\\1\"x\n"} 0', metrics)
                    self.assertIn(
                        r'zfs_dataset_key_loaded{pool="p\\1\"x\n",dataset="p\\1\"x\n/ds"} 0',
                        metrics,
                    )
                    self.assertIn(
                        r'zfs_dataset_mounted{pool="p\\1\"x\n",dataset="p\\1\"x\n/ds"} 0',
                        metrics,
                    )

                def test_encryption_keys_and_expected_mounts(self):
                    locked_datasets = [
                        {
                            "name": "bardioc",
                            "pool": "bardioc",
                            "encryption": "aes-256-gcm",
                            "keystatus": "unavailable",
                            "keylocation": "prompt",
                            "mounted": "no",
                        },
                        {
                            "name": "bardioc/public",
                            "pool": "bardioc",
                            "encryption": "aes-256-gcm",
                            "keystatus": "unavailable",
                            "keylocation": "none",
                            "mounted": "no",
                        },
                        {
                            "name": "bardioc/reserved",
                            "pool": "bardioc",
                            "encryption": "off",
                            "keystatus": "-",
                            "keylocation": "none",
                            "mounted": "no",
                        },
                    ]
                    metrics_locked = mod.format_prometheus_metrics(
                        {"pools": {}},
                        1700000900,
                        datasets=locked_datasets,
                        expected_mounted=["bardioc/public", "bardioc/private"],
                    )
                    self.assertIn(
                        'zfs_dataset_key_loaded{pool="bardioc",dataset="bardioc"} 0',
                        metrics_locked,
                    )
                    self.assertNotIn('dataset="bardioc/public"} 0\n', metrics_locked.split("zfs_dataset_mounted")[0])
                    self.assertNotIn('dataset="bardioc/reserved"', metrics_locked)
                    self.assertIn(
                        'zfs_dataset_mounted{pool="bardioc",dataset="bardioc/public"} 0',
                        metrics_locked,
                    )
                    self.assertIn(
                        'zfs_dataset_mounted{pool="bardioc",dataset="bardioc/private"} 0',
                        metrics_locked,
                    )

                    unlocked_datasets = [
                        {
                            "name": "bardioc",
                            "pool": "bardioc",
                            "encryption": "aes-256-gcm",
                            "keystatus": "available",
                            "keylocation": "prompt",
                            "mounted": "no",
                        },
                        {
                            "name": "bardioc/public",
                            "pool": "bardioc",
                            "encryption": "aes-256-gcm",
                            "keystatus": "available",
                            "keylocation": "none",
                            "mounted": "yes",
                        },
                    ]
                    metrics_unlocked = mod.format_prometheus_metrics(
                        {"pools": {}},
                        1700000960,
                        datasets=unlocked_datasets,
                        expected_mounted=["bardioc/public"],
                    )
                    self.assertIn(
                        'zfs_dataset_key_loaded{pool="bardioc",dataset="bardioc"} 1',
                        metrics_unlocked,
                    )
                    self.assertIn(
                        'zfs_dataset_mounted{pool="bardioc",dataset="bardioc/public"} 1',
                        metrics_unlocked,
                    )


            suite = unittest.defaultTestLoader.loadTestsFromTestCase(TestZfsStatus)
            result = unittest.TextTestRunner(verbosity=2).run(suite)
            if not result.wasSuccessful():
                raise SystemExit(1)
            EOF
            echo "OK: zfs-status py_compile and unit tests passed" > $out
          '';

      checks.amdgpu-extra =
        pkgs.runCommand "amdgpu-extra-check"
          {
            nativeBuildInputs = [ pkgs.python3 ];
          }
          ''
            set -euo pipefail
            python3 -m py_compile ${./_amdgpu-extra.py}
            python3 - <<'EOF'
            import importlib.util
            import stat
            import tempfile
            import unittest
            from pathlib import Path

            spec = importlib.util.spec_from_file_location(
                "amdgpu_extra",
                "${./_amdgpu-extra.py}",
            )
            mod = importlib.util.module_from_spec(spec)
            assert spec.loader is not None
            spec.loader.exec_module(mod)


            class TestAmdgpuExtra(unittest.TestCase):
                def test_collect_drm_filters_non_card_dirs_and_missing_files(self):
                    with tempfile.TemporaryDirectory() as tmp:
                        drm = Path(tmp) / "drm"
                        (drm / "card0" / "device").mkdir(parents=True)
                        (drm / "card0" / "device" / "mem_busy_percent").write_text("12\n")
                        (drm / "card0" / "device" / "vcn_busy_percent").write_text("34\n")
                        (drm / "card1" / "device").mkdir(parents=True)
                        (drm / "card1" / "device" / "mem_busy_percent").write_text("3\n")
                        (drm / "card2" / "device").mkdir(parents=True)
                        (drm / "card1-DP-1" / "device").mkdir(parents=True)
                        (drm / "card1-DP-1" / "device" / "mem_busy_percent").write_text("99\n")
                        (drm / "renderD128" / "device").mkdir(parents=True)
                        (drm / "renderD128" / "device" / "mem_busy_percent").write_text("88\n")

                        cards = mod.collect_drm_metrics(drm)
                        self.assertEqual(
                            cards,
                            [
                                {"card": "card0", "mem_busy_percent": 12, "vcn_busy_percent": 34},
                                {"card": "card1", "mem_busy_percent": 3, "vcn_busy_percent": None},
                            ],
                        )

                def test_collect_kfd_sums_vram_and_counts_procs_and_queues(self):
                    with tempfile.TemporaryDirectory() as tmp:
                        kfd = Path(tmp) / "proc"
                        p1 = kfd / "1113684"
                        (p1 / "queues" / "0").mkdir(parents=True)
                        (p1 / "queues" / "1").mkdir(parents=True)
                        (p1 / "vram_19872").write_text("3034378240\n")
                        (p1 / "vram_20000").write_text("1000\n")

                        p2 = kfd / "1546369"
                        (p2 / "queues" / "0").mkdir(parents=True)
                        (p2 / "vram_19872").write_text("9517666304\n")
                        (p2 / "vram_bad").write_text("not-an-int\n")

                        (kfd / "not_a_pid" / "queues" / "0").mkdir(parents=True)
                        (kfd / "not_a_pid" / "vram_1").write_text("999\n")

                        stats = mod.collect_kfd_metrics(kfd)
                        self.assertEqual(
                            stats,
                            {
                                "vram_used_bytes": 3034378240 + 1000 + 9517666304,
                                "processes": 2,
                                "queues": 3,
                            },
                        )

                def test_missing_and_empty_kfd_emit_zeros(self):
                    with tempfile.TemporaryDirectory() as tmp:
                        missing = Path(tmp) / "does-not-exist"
                        self.assertEqual(
                            mod.collect_kfd_metrics(missing),
                            {"vram_used_bytes": 0, "processes": 0, "queues": 0},
                        )

                        empty = Path(tmp) / "empty"
                        empty.mkdir()
                        self.assertEqual(
                            mod.collect_kfd_metrics(empty),
                            {"vram_used_bytes": 0, "processes": 0, "queues": 0},
                        )

                        out = mod.format_prometheus_metrics([], mod.collect_kfd_metrics(missing), 1700000000)
                        self.assertIn("amdgpu_kfd_vram_used_bytes 0", out)
                        self.assertIn("amdgpu_kfd_processes 0", out)
                        self.assertIn("amdgpu_kfd_queues 0", out)
                        self.assertIn("amdgpu_extra_last_scrape_timestamp_seconds 1700000000", out)

                def test_run_once_atomic_write_and_mode(self):
                    with tempfile.TemporaryDirectory() as tmp:
                        root = Path(tmp)
                        drm = root / "drm"
                        (drm / "card1" / "device").mkdir(parents=True)
                        (drm / "card1" / "device" / "mem_busy_percent").write_text("5\n")
                        (drm / "card1" / "device" / "vcn_busy_percent").write_text("0\n")
                        kfd = root / "kfd"
                        (kfd / "1234" / "queues" / "0").mkdir(parents=True)
                        (kfd / "1234" / "vram_1").write_text("4096\n")
                        out_path = root / "textfile" / "amdgpu-extra.prom"

                        mod.run_once(drm, kfd, out_path)
                        self.assertTrue(out_path.exists())
                        mode = stat.S_IMODE(out_path.stat().st_mode)
                        self.assertEqual(mode, 0o644)
                        text = out_path.read_text(encoding="utf-8")
                        self.assertIn('amdgpu_memory_busy_percent{card="card1"} 5', text)
                        self.assertIn('amdgpu_vcn_busy_percent{card="card1"} 0', text)
                        self.assertIn("amdgpu_kfd_vram_used_bytes 4096", text)
                        self.assertIn("amdgpu_kfd_processes 1", text)
                        self.assertIn("amdgpu_kfd_queues 1", text)
                        self.assertFalse((out_path.parent / f".{out_path.name}.tmp").exists())


            suite = unittest.defaultTestLoader.loadTestsFromTestCase(TestAmdgpuExtra)
            result = unittest.TextTestRunner(verbosity=2).run(suite)
            if not result.wasSuccessful():
                raise SystemExit(1)
            EOF
            echo "OK: amdgpu-extra py_compile and unit tests passed" > $out
          '';

      checks.metrics-exporter-wireguard =
        let
          ixoCfg = self.nixosConfigurations.ixo.config;
          titanCfg = self.nixosConfigurations.titan.config;
          exporterNames = [
            "node"
            "smartctl"
            "process"
            "systemd"
            "zfs"
            "wireguard"
          ];
          summarizeExporters =
            hostCfg:
            lib.genAttrs exporterNames (name: {
              inherit (hostCfg.services.prometheus.exporters.${name}) enable listenAddress openFirewall;
            })
            // {
              cadvisor = {
                inherit (hostCfg.services.cadvisor) enable listenAddress;
              };
            };
          checkedUnits = [
            "prometheus-node-exporter"
            "prometheus-smartctl-exporter"
            "prometheus-process-exporter"
            "prometheus-systemd-exporter"
            "prometheus-wireguard-exporter"
            "cadvisor"
          ];
          anyOpenFirewall = lib.any (
            name: ixoCfg.services.prometheus.exporters.${name}.openFirewall
          ) exporterNames;
          summaryJson = pkgs.writeText "metrics-exporter-wireguard-summary.json" (
            builtins.toJSON {
              ixo = {
                exporters = summarizeExporters ixoCfg;
                inherit anyOpenFirewall;
                allowedTCPPorts = ixoCfg.networking.firewall.allowedTCPPorts;
                unitDeps = lib.genAttrs checkedUnits (name: {
                  inherit (ixoCfg.systemd.services.${name}) after wants;
                });
              };
              titan = {
                exporters = summarizeExporters titanCfg;
              };
            }
          );
        in
        pkgs.runCommand "metrics-exporter-wireguard-check"
          {
            nativeBuildInputs = [ pkgs.jq ];
          }
          ''
            set -euo pipefail
            jq -e '
              (.ixo.exporters | del(.zfs) | all(.enable == true and .listenAddress == "10.25.75.2"))
              and (.ixo.exporters.zfs.enable == false)
              and (.ixo.anyOpenFirewall == false)
              and ([9100, 9633, 9256, 9558, 9280, 9586] as $ports | (.ixo.allowedTCPPorts | map(select(. as $p | $ports | index($p) != null)) | length == 0))
              and (.ixo.unitDeps | all((.after | index("wireguard-wg0.service") != null) and (.wants | index("wireguard-wg0.service") != null)))
              and (.titan.exporters | all(.listenAddress == "127.0.0.1"))
            ' ${summaryJson} >/dev/null
            echo "OK: metrics-exporter WireGuard isolation checks passed for ixo and titan" > $out
          '';
    };
}
