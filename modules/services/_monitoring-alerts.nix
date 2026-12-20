# Declarative Prometheus alert rules and promtool unit tests.
# Prefixed with `_` so import-tree does not auto-import it as a flake-parts module.
{ pkgs }:
let
  yaml = pkgs.formats.yaml { };

  rulesFile = yaml.generate "prometheus-alert-rules.yaml" {
    groups = [
      {
        name = "infrastructure";
        rules = [
          {
            alert = "ScrapeTargetDown";
            expr = "up == 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "Scrape target {{ $labels.job }} is down on {{ $labels.instance }}";
              description = "Prometheus has not been able to scrape {{ $labels.job }} ({{ $labels.instance }}) for more than 5 minutes.";
              __dashboardUid__ = "prometheus";
              __panelId__ = "24";
            };
          }
          {
            alert = "SystemdUnitFailed";
            expr = ''max by (instance, job, name) ((node_systemd_unit_state{state="failed"} == 1) or on(instance, job, name) (systemd_unit_failed == 1)) == 1'';
            for = "2m";
            keep_firing_for = "2m";
            labels.severity = "warning";
            annotations = {
              summary = "Systemd unit failed: {{ $labels.name }}";
              description = "Systemd unit {{ $labels.name }} on {{ $labels.instance }} has been in failed state for more than 2 minutes. Inspect logs with: journalctl -u {{ $labels.name }} -n 50 --no-pager";
              __dashboardUid__ = "systemd";
              __panelId__ = "5";
            };
          }
          {
            alert = "ZfsPoolUnhealthy";
            expr = "zfs_pool_health != 0";
            for = "2m";
            labels.severity = "critical";
            annotations = {
              summary = "ZFS pool {{ $labels.pool }} is unhealthy";
              description = "ZFS pool {{ $labels.pool }} on {{ $labels.instance }} reported health code {{ $value }} (0 = ONLINE).";
              __dashboardUid__ = "zfs";
              __panelId__ = "1";
            };
          }
          {
            alert = "SmartDiskUnhealthy";
            expr = "smartctl_device_smart_status == 0";
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "SMART failure on disk {{ $labels.device }}";
              description = "Disk {{ $labels.device }} on {{ $labels.instance }} is reporting a failing SMART health status.";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
            };
          }
          {
            alert = "DiskSpaceWarning";
            expr = ''(node_filesystem_avail_bytes{mountpoint=~"/|/boot"} / node_filesystem_size_bytes{mountpoint=~"/|/boot"}) < 0.15'';
            for = "10m";
            labels.severity = "warning";
            annotations = {
              summary = "Low disk space on {{ $labels.mountpoint }} ({{ $labels.instance }})";
              description = "Mountpoint {{ $labels.mountpoint }} on {{ $labels.instance }} has less than 15% free space remaining ({{ $value | humanizePercentage }}).";
              __dashboardUid__ = "home";
              __panelId__ = "17";
            };
          }
          {
            alert = "DiskSpaceCritical";
            expr = ''(node_filesystem_avail_bytes{mountpoint=~"/|/boot"} / node_filesystem_size_bytes{mountpoint=~"/|/boot"}) < 0.05'';
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "Critical disk space on {{ $labels.mountpoint }} ({{ $labels.instance }})";
              description = "Mountpoint {{ $labels.mountpoint }} on {{ $labels.instance }} has less than 5% free space remaining ({{ $value | humanizePercentage }}).";
              __dashboardUid__ = "home";
              __panelId__ = "17";
            };
          }
          {
            alert = "ZfsPoolSpaceWarning";
            expr = "(zfs_pool_free_bytes / zfs_pool_size_bytes) < 0.15";
            for = "10m";
            labels.severity = "warning";
            annotations = {
              summary = "Low space on ZFS pool {{ $labels.pool }}";
              description = "ZFS pool {{ $labels.pool }} on {{ $labels.instance }} has less than 15% free space remaining ({{ $value | humanizePercentage }}).";
              __dashboardUid__ = "zfs";
              __panelId__ = "5";
            };
          }
          {
            alert = "ZfsPoolSpaceCritical";
            expr = "(zfs_pool_free_bytes / zfs_pool_size_bytes) < 0.05";
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "Critical space on ZFS pool {{ $labels.pool }}";
              description = "ZFS pool {{ $labels.pool }} on {{ $labels.instance }} has less than 5% free space remaining ({{ $value | humanizePercentage }}).";
              __dashboardUid__ = "zfs";
              __panelId__ = "5";
            };
          }
        ];
      }
      {
        name = "temperatures";
        rules = [
          {
            alert = "HighCpuTemp";
            expr = ''node_hwmon_temp_celsius{chip=~".*coretemp.*"} > 85'';
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "High CPU temperature on {{ $labels.instance }} ({{ $value }}°C)";
              description = "Sensor {{ $labels.chip }}/{{ $labels.sensor }} on {{ $labels.instance }} has been above 85°C for more than 5 minutes.";
              __dashboardUid__ = "hardware";
              __panelId__ = "2";
            };
          }
          {
            alert = "HighGpuTemp";
            expr = ''(node_hwmon_temp_celsius * on(instance,chip) group_left(chip_name) node_hwmon_chip_names{chip_name="amdgpu"}) > 90'';
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "High GPU temperature on {{ $labels.instance }} ({{ $value }}°C)";
              description = "AMD GPU sensor {{ $labels.sensor }} on {{ $labels.instance }} has been above 90°C for more than 5 minutes.";
              __dashboardUid__ = "hardware";
              __panelId__ = "3";
            };
          }
          {
            alert = "HighNvmeTemp";
            expr = ''(node_hwmon_temp_celsius * on(instance,chip) group_left(chip_name) node_hwmon_chip_names{chip_name="nvme"}) > 65'';
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "High NVMe temperature on {{ $labels.instance }} ({{ $value }}°C)";
              description = "NVMe sensor {{ $labels.chip }}/{{ $labels.sensor }} on {{ $labels.instance }} has been above 65°C for more than 5 minutes.";
              __dashboardUid__ = "hardware";
              __panelId__ = "4";
            };
          }
          {
            alert = "HighHddTemp";
            expr = ''smartctl_device_temperature{temperature_type="current",device=~"sd[a-z]+"} > 50'';
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "High HDD temperature on {{ $labels.device }} ({{ $value }}°C)";
              description = "Disk {{ $labels.device }} on {{ $labels.instance }} has been above 50°C for more than 5 minutes.";
              __dashboardUid__ = "hardware";
              __panelId__ = "4";
            };
          }
        ];
      }
      {
        name = "cve-report";
        rules = [
          {
            alert = "CveReportStale";
            expr = "(time() - cve_report_last_run_timestamp_seconds) > 36 * 3600";
            for = "15m";
            labels.severity = "warning";
            annotations = {
              summary = "CVE report scan is stale on {{ $labels.instance }}";
              description = "The daily CVE report has not completed within the last 36 hours.";
              __dashboardUid__ = "cve";
              __panelId__ = "1";
            };
          }
          {
            alert = "CveReportErrors";
            expr = "cve_report_errors > 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "CVE report reported {{ $value }} scanner error(s)";
              description = "The latest CVE scan on {{ $labels.instance }} finished with {{ $value }} scanner error(s).";
              __dashboardUid__ = "cve";
              __panelId__ = "2";
            };
          }
          {
            alert = "CveCriticalIncreased";
            expr = ''(sum(cve_report_vulnerabilities{severity="critical"}) - sum(cve_report_vulnerabilities{severity="critical"} offset 24h)) > 0'';
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "Critical CVE count increased by {{ $value }} in 24h";
              description = "Active critical vulnerability count increased compared to 24 hours ago. Inspect https://grafana.home.vorburger.ch/d/cve.";
              __dashboardUid__ = "cve";
              __panelId__ = "7";
            };
          }
          {
            alert = "CveHighFixableIncreased";
            expr = ''(cve_report_vulnerabilities{severity="high",actionability="fixable_by_lock_update"} - (cve_report_vulnerabilities{severity="high",actionability="fixable_by_lock_update"} offset 24h)) > 0'';
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "High fixable CVE count increased by {{ $value }} in 24h";
              description = "High-severity CVEs fixable by lock update increased compared to 24 hours ago. Inspect https://grafana.home.vorburger.ch/d/cve.";
              __dashboardUid__ = "cve";
              __panelId__ = "8";
            };
          }
        ];
      }
      {
        name = "prometheus-tsdb";
        rules = [
          {
            alert = "PrometheusTsdbCompactionFailed";
            expr = "increase(prometheus_tsdb_compactions_failed_total[3h]) > 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "Prometheus TSDB compaction failed";
              description = "Prometheus reported {{ $value }} failed TSDB compaction(s) in the last 3 hours.";
              __dashboardUid__ = "prometheus";
              __panelId__ = "6";
            };
          }
          {
            alert = "PrometheusTsdbWalTruncationFailed";
            expr = "increase(prometheus_tsdb_wal_truncations_failed_total[3h]) > 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "Prometheus TSDB WAL truncation failed";
              description = "Prometheus reported {{ $value }} failed WAL truncation(s) in the last 3 hours.";
              __dashboardUid__ = "prometheus";
              __panelId__ = "6";
            };
          }
          {
            alert = "PrometheusTsdbNearSizeLimit";
            expr = "(prometheus_tsdb_storage_blocks_bytes / prometheus_tsdb_retention_limit_bytes) > 0.85";
            for = "15m";
            labels.severity = "warning";
            annotations = {
              summary = "Prometheus TSDB is above 85% of retention size limit";
              description = "Persisted TSDB blocks are at {{ $value | humanizePercentage }} of the configured retention size limit.";
              __dashboardUid__ = "prometheus";
              __panelId__ = "11";
            };
          }
        ];
      }
    ];
  };

  testFile = yaml.generate "prometheus-alert-tests.yaml" {
    rule_files = [ "${rulesFile}" ];
    evaluation_interval = "1m";
    tests = [
      {
        interval = "1m";
        input_series = [
          {
            series = ''node_systemd_unit_state{instance="127.0.0.1:9100",name="sanoid.service",state="failed"}'';
            values = "1+0x5";
          }
          {
            series = ''node_systemd_unit_state{instance="127.0.0.1:9100",name="caddy.service",state="failed"}'';
            values = "0+0x5";
          }
          {
            series = ''zfs_pool_health{instance="127.0.0.1:9134",pool="bardioc"}'';
            values = "1+0x5";
          }
          {
            series = ''node_filesystem_avail_bytes{instance="127.0.0.1:9100",mountpoint="/"}'';
            values = "10+0x15";
          }
          {
            series = ''node_filesystem_size_bytes{instance="127.0.0.1:9100",mountpoint="/"}'';
            values = "100+0x15";
          }
          {
            series = ''node_filesystem_avail_bytes{instance="127.0.0.1:9100",mountpoint="/boot"}'';
            values = "4+0x15";
          }
          {
            series = ''node_filesystem_size_bytes{instance="127.0.0.1:9100",mountpoint="/boot"}'';
            values = "100+0x15";
          }
          {
            series = ''node_hwmon_temp_celsius{instance="127.0.0.1:9100",chip="platform_coretemp_0",sensor="temp1"}'';
            values = "90+0x10";
          }
          {
            series = ''prometheus_tsdb_storage_blocks_bytes{instance="127.0.0.1:9092"}'';
            values = "90+0x20";
          }
          {
            series = ''prometheus_tsdb_retention_limit_bytes{instance="127.0.0.1:9092"}'';
            values = "100+0x20";
          }
          {
            series = ''cve_report_errors{instance="127.0.0.1:9100"}'';
            values = "2+0x10";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "3m";
            alertname = "SystemdUnitFailed";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  name = "sanoid.service";
                };
                exp_annotations = {
                  summary = "Systemd unit failed: sanoid.service";
                  description = "Systemd unit sanoid.service on 127.0.0.1:9100 has been in failed state for more than 2 minutes. Inspect logs with: journalctl -u sanoid.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "5";
                };
              }
            ];
          }
          {
            eval_time = "3m";
            alertname = "ZfsPoolUnhealthy";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9134";
                  pool = "bardioc";
                };
                exp_annotations = {
                  summary = "ZFS pool bardioc is unhealthy";
                  description = "ZFS pool bardioc on 127.0.0.1:9134 reported health code 1 (0 = ONLINE).";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "1";
                };
              }
            ];
          }
          {
            eval_time = "11m";
            alertname = "DiskSpaceWarning";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  mountpoint = "/";
                };
                exp_annotations = {
                  summary = "Low disk space on / (127.0.0.1:9100)";
                  description = "Mountpoint / on 127.0.0.1:9100 has less than 15% free space remaining (10%).";
                  __dashboardUid__ = "home";
                  __panelId__ = "17";
                };
              }
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  mountpoint = "/boot";
                };
                exp_annotations = {
                  summary = "Low disk space on /boot (127.0.0.1:9100)";
                  description = "Mountpoint /boot on 127.0.0.1:9100 has less than 15% free space remaining (4%).";
                  __dashboardUid__ = "home";
                  __panelId__ = "17";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "DiskSpaceCritical";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9100";
                  mountpoint = "/boot";
                };
                exp_annotations = {
                  summary = "Critical disk space on /boot (127.0.0.1:9100)";
                  description = "Mountpoint /boot on 127.0.0.1:9100 has less than 5% free space remaining (4%).";
                  __dashboardUid__ = "home";
                  __panelId__ = "17";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "HighCpuTemp";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  chip = "platform_coretemp_0";
                  sensor = "temp1";
                };
                exp_annotations = {
                  summary = "High CPU temperature on 127.0.0.1:9100 (90°C)";
                  description = "Sensor platform_coretemp_0/temp1 on 127.0.0.1:9100 has been above 85°C for more than 5 minutes.";
                  __dashboardUid__ = "hardware";
                  __panelId__ = "2";
                };
              }
            ];
          }
          {
            eval_time = "16m";
            alertname = "PrometheusTsdbNearSizeLimit";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9092";
                };
                exp_annotations = {
                  summary = "Prometheus TSDB is above 85% of retention size limit";
                  description = "Persisted TSDB blocks are at 90% of the configured retention size limit.";
                  __dashboardUid__ = "prometheus";
                  __panelId__ = "11";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "CveReportErrors";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                };
                exp_annotations = {
                  summary = "CVE report reported 2 scanner error(s)";
                  description = "The latest CVE scan on 127.0.0.1:9100 finished with 2 scanner error(s).";
                  __dashboardUid__ = "cve";
                  __panelId__ = "2";
                };
              }
            ];
          }
        ];
      }
      {
        name = "cve-steady-no-alert";
        interval = "1m";
        input_series = [
          {
            series = ''cve_report_vulnerabilities{severity="critical",actionability="unfixed_upstream"}'';
            values = "177+0x1460";
          }
          {
            series = ''cve_report_vulnerabilities{severity="high",actionability="fixable_by_lock_update"}'';
            values = "308+0x1460";
          }
          {
            series = ''cve_report_vulnerabilities{severity="high",actionability="unfixed_upstream"}'';
            values = "686+0x1440 700+0x20";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "24h10m";
            alertname = "CveCriticalIncreased";
            exp_alerts = [ ];
          }
          {
            eval_time = "24h10m";
            alertname = "CveHighFixableIncreased";
            exp_alerts = [ ];
          }
        ];
      }
      {
        name = "cve-escalation-fires";
        interval = "1m";
        input_series = [
          {
            series = ''cve_report_vulnerabilities{severity="critical",actionability="unfixed_upstream"}'';
            values = "177+0x1440 179+0x20";
          }
          {
            series = ''cve_report_vulnerabilities{severity="high",actionability="fixable_by_lock_update"}'';
            values = "308+0x1440 310+0x20";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "24h10m";
            alertname = "CveCriticalIncreased";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                };
                exp_annotations = {
                  summary = "Critical CVE count increased by 2 in 24h";
                  description = "Active critical vulnerability count increased compared to 24 hours ago. Inspect https://grafana.home.vorburger.ch/d/cve.";
                  __dashboardUid__ = "cve";
                  __panelId__ = "7";
                };
              }
            ];
          }
          {
            eval_time = "24h10m";
            alertname = "CveHighFixableIncreased";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  actionability = "fixable_by_lock_update";
                };
                exp_annotations = {
                  summary = "High fixable CVE count increased by 2 in 24h";
                  description = "High-severity CVEs fixable by lock update increased compared to 24 hours ago. Inspect https://grafana.home.vorburger.ch/d/cve.";
                  __dashboardUid__ = "cve";
                  __panelId__ = "8";
                };
              }
            ];
          }
        ];
      }
      {
        name = "systemd-unit-failed-timer-flap";
        interval = "1m";
        input_series = [
          {
            # Fails at t=0..3m (fires at t=2m), briefly dips to 0 at t=4m
            # (simulating a timer restart in activating/deactivating), fails
            # again at t=5m, then genuinely recovers from t=6m onward.
            series = ''node_systemd_unit_state{instance="127.0.0.1:9100",name="example-timer.service",state="failed"}'';
            values = "1 1 1 1 0 1 0 0 0 0";
          }
        ];
        alert_rule_test = [
          {
            # Stays firing during the brief 1m restart dip thanks to keep_firing_for = "2m"
            eval_time = "4m";
            alertname = "SystemdUnitFailed";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  name = "example-timer.service";
                };
                exp_annotations = {
                  summary = "Systemd unit failed: example-timer.service";
                  description = "Systemd unit example-timer.service on 127.0.0.1:9100 has been in failed state for more than 2 minutes. Inspect logs with: journalctl -u example-timer.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "5";
                };
              }
            ];
          }
          {
            # Still firing 1m into recovery (within keep_firing_for = "2m")
            eval_time = "7m";
            alertname = "SystemdUnitFailed";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  name = "example-timer.service";
                };
                exp_annotations = {
                  summary = "Systemd unit failed: example-timer.service";
                  description = "Systemd unit example-timer.service on 127.0.0.1:9100 has been in failed state for more than 2 minutes. Inspect logs with: journalctl -u example-timer.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "5";
                };
              }
            ];
          }
          {
            # Resolved once healthy for keep_firing_for = "2m" (t=6m, 7m, 8m)
            eval_time = "8m";
            alertname = "SystemdUnitFailed";
            exp_alerts = [ ];
          }
        ];
      }
      {
        name = "systemd-unit-failed-survives-nixos-switch";
        interval = "1m";
        input_series = [
          {
            # Drops to 0 at t=4m when NixOS switch-to-configuration calls systemd.reset_failed()
            series = ''node_systemd_unit_state{instance="127.0.0.1:9100",job="node",name="enola-builder.service",state="failed",type="oneshot"}'';
            values = "1 1 1 1 0 0 0 0 0 0 0";
          }
          {
            # Persistent textfile collector stays 1 until genuine recovery at t=8m
            series = ''systemd_unit_failed{instance="127.0.0.1:9100",job="node",name="enola-builder.service"}'';
            values = "1 1 1 1 1 1 1 1 0 0 0";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "3m";
            alertname = "SystemdUnitFailed";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  job = "node";
                  name = "enola-builder.service";
                };
                exp_annotations = {
                  summary = "Systemd unit failed: enola-builder.service";
                  description = "Systemd unit enola-builder.service on 127.0.0.1:9100 has been in failed state for more than 2 minutes. Inspect logs with: journalctl -u enola-builder.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "5";
                };
              }
            ];
          }
          {
            # Still firing 3m after reset_failed() (beyond keep_firing_for = "2m") with identical labels
            eval_time = "7m";
            alertname = "SystemdUnitFailed";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  job = "node";
                  name = "enola-builder.service";
                };
                exp_annotations = {
                  summary = "Systemd unit failed: enola-builder.service";
                  description = "Systemd unit enola-builder.service on 127.0.0.1:9100 has been in failed state for more than 2 minutes. Inspect logs with: journalctl -u enola-builder.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "5";
                };
              }
            ];
          }
          {
            # Resolved 2m after genuine recovery at t=8m
            eval_time = "10m";
            alertname = "SystemdUnitFailed";
            exp_alerts = [ ];
          }
        ];
      }
    ];
  };
in
{
  inherit rulesFile testFile;
}
