{ lib, ... }:
let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  flake.nixosModules.metrics-exporter = mkService {
    name = "metrics-exporter";
    description = "Prometheus node, SMART, process, systemd, cAdvisor, ZFS, and WireGuard metrics exporters";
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
            listenAddress = "127.0.0.1";
            port = 9558;
            extraFlags = [
              "--systemd.collector.enable-ip-accounting"
              "--systemd.collector.enable-restart-count"
              "--systemd.collector.unit-include=.+\\.(service|timer)"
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

        services.cadvisor = lib.mkIf selfCfg.enableCadvisor {
          enable = true;
          listenAddress = "127.0.0.1";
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
          };

        # Reading /proc/<pid>/io across all services requires CAP_DAC_READ_SEARCH and CAP_SYS_PTRACE.
        systemd.services = {
          prometheus-process-exporter = lib.mkIf selfCfg.enableProcess {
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
        };

        systemd.tmpfiles.rules = [
          "d /var/lib/prometheus-node-exporter 0755 root root -"
          "d ${selfCfg.textfileDir} 1775 root prometheus-textfile -"
        ];
      };
  };

  perSystem =
    { pkgs, system, ... }:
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


            suite = unittest.defaultTestLoader.loadTestsFromTestCase(TestSystemdUnitHealth)
            result = unittest.TextTestRunner(verbosity=2).run(suite)
            if not result.wasSuccessful():
                raise SystemExit(1)
            EOF
            echo "OK: systemd-unit-health py_compile and unit tests passed" > $out
          '';
    };
}
