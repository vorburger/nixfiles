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
            expr = ''up{ephemeral!="true"} == 0'';
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "Scrape target {{ $labels.job }} is down on {{ or $labels.host $labels.instance }}";
              description = "Prometheus has not been able to scrape {{ $labels.job }} ({{ or $labels.host $labels.instance }}) for more than 5 minutes.";
              __dashboardUid__ = "prometheus";
              __panelId__ = "24";
            };
          }
          {
            alert = "SystemdUnitFailed";
            expr = ''max by (instance, job, name, host) ((node_systemd_unit_state{state="failed"} == 1) or on(instance, job, name, host) (systemd_unit_failed == 1)) == 1'';
            for = "2m";
            keep_firing_for = "2m";
            labels.severity = "warning";
            annotations = {
              summary = "Systemd unit failed: {{ $labels.name }}";
              description = "Systemd unit {{ $labels.name }} on {{ or $labels.host $labels.instance }} has been in failed state for more than 2 minutes. Inspect logs with: journalctl -u {{ $labels.name }} -n 50 --no-pager";
              __dashboardUid__ = "systemd";
              __panelId__ = "5";
            };
          }
          {
            alert = "SystemdServiceCrashLooping";
            expr = ''floor(increase(systemd_service_restart_total{name=~".+\\.service"}[15m])) >= 3'';
            for = "2m";
            keep_firing_for = "2m";
            labels.severity = "warning";
            annotations = {
              summary = "Systemd service crash-looping: {{ $labels.name }}";
              description = "Systemd service {{ $labels.name }} on {{ or $labels.host $labels.instance }} restarted {{ $value }} times in the last 15 minutes. Inspect logs with: journalctl -u {{ $labels.name }} -n 50 --no-pager";
              __dashboardUid__ = "systemd";
              __panelId__ = "18";
            };
          }
          {
            alert = "ZfsPoolUnhealthy";
            expr = "zfs_pool_health != 0";
            for = "2m";
            labels.severity = "critical";
            annotations = {
              summary = "ZFS pool {{ $labels.pool }} is unhealthy";
              description = "ZFS pool {{ $labels.pool }} on {{ or $labels.host $labels.instance }} reported health code {{ $value }} (0 = ONLINE).";
              __dashboardUid__ = "zfs";
              __panelId__ = "1";
            };
          }
          {
            alert = "ZfsPoolNotImported";
            expr = ''up{job="zfs"} == 1 unless on(instance) (count by (instance) (zfs_pool_health) > 0)'';
            for = "1h";
            labels.severity = "warning";
            annotations = {
              summary = "No ZFS pool imported on {{ or $labels.host $labels.instance }}";
              description = "zfs_exporter is up on {{ or $labels.host $labels.instance }}, but no ZFS pools have been imported for over 1 hour. Check if encrypted pool bardioc needs unlocking/importing.";
              __dashboardUid__ = "zfs";
              __panelId__ = "1";
            };
          }
          {
            alert = "ZfsDatasetKeyLocked";
            expr = "zfs_dataset_key_loaded == 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "ZFS encryption key locked for {{ $labels.dataset }}";
              description = "Encrypted ZFS dataset {{ $labels.dataset }} in pool {{ $labels.pool }} on {{ or $labels.host $labels.instance }} is locked (keystatus=unavailable). Unlock with: sudo zfs load-key {{ $labels.dataset }} && sudo systemctl start zfs-import-{{ $labels.pool }}.service";
              __dashboardUid__ = "zfs";
              __panelId__ = "20";
            };
          }
          {
            alert = "ZfsDatasetNotMounted";
            expr = "zfs_dataset_mounted == 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "ZFS dataset {{ $labels.dataset }} is not mounted";
              description = "Declared ZFS dataset {{ $labels.dataset }} (pool {{ $labels.pool }}) on {{ or $labels.host $labels.instance }} has been unmounted for more than 5 minutes. Check zfs-import-{{ $labels.pool }}.service and mount status.";
              __dashboardUid__ = "zfs";
              __panelId__ = "20";
            };
          }
          {
            alert = "ZfsPoolReadOnly";
            expr = "zfs_pool_readonly == 1";
            for = "2m";
            labels.severity = "critical";
            annotations = {
              summary = "ZFS pool {{ $labels.pool }} is read-only";
              description = "ZFS pool {{ $labels.pool }} on {{ or $labels.host $labels.instance }} is mounted read-only.";
              __dashboardUid__ = "zfs";
              __panelId__ = "1";
            };
          }
          {
            alert = "ZfsPoolDataErrors";
            expr = "zfs_pool_error_count > 0";
            for = "2m";
            labels.severity = "critical";
            annotations = {
              summary = "ZFS pool {{ $labels.pool }} has known data errors";
              description = "ZFS pool {{ $labels.pool }} on {{ or $labels.host $labels.instance }} reported {{ $value }} known data error(s). Inspect with: zpool status -v {{ $labels.pool }}";
              __dashboardUid__ = "zfs";
              __panelId__ = "9";
            };
          }
          {
            alert = "ZfsVdevErrors";
            expr = "zfs_vdev_errors > 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "ZFS {{ $labels.error_type }} errors on {{ $labels.pool }}/{{ $labels.vdev }}";
              description = "Leaf vdev {{ $labels.vdev }} in pool {{ $labels.pool }} on {{ or $labels.host $labels.instance }} has {{ $value }} {{ $labels.error_type }} error(s). Inspect with: zpool status {{ $labels.pool }}";
              __dashboardUid__ = "zfs";
              __panelId__ = "9";
            };
          }
          {
            alert = "ZfsScrubErrors";
            expr = "zfs_pool_scrub_errors > 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "ZFS scrub errors on pool {{ $labels.pool }}";
              description = "The most recent scrub on ZFS pool {{ $labels.pool }} ({{ or $labels.host $labels.instance }}) reported {{ $value }} error(s).";
              __dashboardUid__ = "zfs";
              __panelId__ = "9";
            };
          }
          {
            alert = "ZfsScrubStale";
            expr = "(time() - zfs_pool_scrub_end_timestamp_seconds) > 35 * 86400 and on(instance, pool) zfs_pool_scrub_in_progress == 0";
            for = "1h";
            labels.severity = "warning";
            annotations = {
              summary = "ZFS scrub is stale on pool {{ $labels.pool }}";
              description = "ZFS pool {{ $labels.pool }} on {{ or $labels.host $labels.instance }} has not completed a scrub in more than 35 days.";
              __dashboardUid__ = "zfs";
              __panelId__ = "10";
            };
          }
          {
            alert = "DiskSpaceWarning";
            expr = ''(node_filesystem_avail_bytes{mountpoint=~"/|/boot"} / node_filesystem_size_bytes{mountpoint=~"/|/boot"}) < 0.15'';
            for = "10m";
            labels.severity = "warning";
            annotations = {
              summary = "Low disk space on {{ $labels.mountpoint }} ({{ or $labels.host $labels.instance }})";
              description = "Mountpoint {{ $labels.mountpoint }} on {{ or $labels.host $labels.instance }} has less than 15% free space remaining ({{ $value | humanizePercentage }}).";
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
              summary = "Critical disk space on {{ $labels.mountpoint }} ({{ or $labels.host $labels.instance }})";
              description = "Mountpoint {{ $labels.mountpoint }} on {{ or $labels.host $labels.instance }} has less than 5% free space remaining ({{ $value | humanizePercentage }}).";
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
              description = "ZFS pool {{ $labels.pool }} on {{ or $labels.host $labels.instance }} has less than 15% free space remaining ({{ $value | humanizePercentage }}).";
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
              description = "ZFS pool {{ $labels.pool }} on {{ or $labels.host $labels.instance }} has less than 5% free space remaining ({{ $value | humanizePercentage }}).";
              __dashboardUid__ = "zfs";
              __panelId__ = "5";
            };
          }
        ];
      }
      {
        name = "smart";
        rules = [
          {
            alert = "SmartDiskUnhealthy";
            expr = "smartctl_device_smart_status == 0";
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "SMART failure on disk {{ $labels.device }}";
              description = "Disk {{ $labels.device }} on {{ or $labels.host $labels.instance }} is reporting a failing SMART health status.";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
            };
          }
          {
            alert = "SmartReallocatedSectors";
            expr = ''smartctl_device_attribute{attribute_name="Reallocated_Sector_Ct",attribute_value_type="raw"} > 0'';
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "SMART reallocated sectors on {{ $labels.device }} ({{ $value }})";
              description = "Disk {{ $labels.device }} on {{ or $labels.host $labels.instance }} reports {{ $value }} reallocated sector(s).";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
            };
          }
          {
            alert = "SmartPendingSectors";
            expr = ''smartctl_device_attribute{attribute_name="Current_Pending_Sector",attribute_value_type="raw"} > 0'';
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "SMART pending sectors on {{ $labels.device }} ({{ $value }})";
              description = "Disk {{ $labels.device }} on {{ or $labels.host $labels.instance }} reports {{ $value }} current pending sector(s) awaiting remapping.";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
            };
          }
          {
            alert = "SmartOfflineUncorrectable";
            expr = ''smartctl_device_attribute{attribute_name="Offline_Uncorrectable",attribute_value_type="raw"} > 0'';
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "SMART offline uncorrectable sectors on {{ $labels.device }} ({{ $value }})";
              description = "Disk {{ $labels.device }} on {{ or $labels.host $labels.instance }} reports {{ $value }} offline uncorrectable sector(s).";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
            };
          }
          {
            alert = "SmartNvmeCriticalWarning";
            expr = "smartctl_device_critical_warning > 0";
            for = "2m";
            labels.severity = "critical";
            annotations = {
              summary = "NVMe critical warning on {{ $labels.device }} (mask {{ $value }})";
              description = "NVMe device {{ $labels.device }} on {{ or $labels.host $labels.instance }} reported critical warning bitmask {{ $value }}.";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
            };
          }
          {
            alert = "SmartNvmeMediaErrors";
            expr = "smartctl_device_media_errors > 0";
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "NVMe media errors on {{ $labels.device }} ({{ $value }})";
              description = "NVMe device {{ $labels.device }} on {{ or $labels.host $labels.instance }} reported {{ $value }} media/data integrity error(s).";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
            };
          }
          {
            alert = "SmartNvmeSpareLow";
            expr = "smartctl_device_available_spare <= smartctl_device_available_spare_threshold";
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "NVMe available spare low on {{ $labels.device }} ({{ $value }}%)";
              description = "NVMe device {{ $labels.device }} on {{ or $labels.host $labels.instance }} available spare ({{ $value }}%) is at or below its threshold.";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
            };
          }
          {
            alert = "SmartNvmeWearHigh";
            expr = "smartctl_device_percentage_used >= 90";
            for = "1h";
            labels.severity = "warning";
            annotations = {
              summary = "NVMe wear high on {{ $labels.device }} ({{ $value }}%)";
              description = "NVMe device {{ $labels.device }} on {{ or $labels.host $labels.instance }} has reached {{ $value }}% of its rated endurance.";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
            };
          }
          {
            alert = "SmartSelfTestFailed";
            expr = "smartctl_device_self_test_log_error_count > 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "SMART self-test errors on {{ $labels.device }} ({{ $value }})";
              description = "Disk {{ $labels.device }} on {{ or $labels.host $labels.instance }} reports {{ $value }} error(s) in its SMART self-test log.";
              __dashboardUid__ = "zfs";
              __panelId__ = "8";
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
              summary = "High CPU temperature on {{ or $labels.host $labels.instance }} ({{ $value }}°C)";
              description = "Sensor {{ $labels.chip }}/{{ $labels.sensor }} on {{ or $labels.host $labels.instance }} has been above 85°C for more than 5 minutes.";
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
              summary = "High GPU temperature on {{ or $labels.host $labels.instance }} ({{ $value }}°C)";
              description = "AMD GPU sensor {{ $labels.sensor }} on {{ or $labels.host $labels.instance }} has been above 90°C for more than 5 minutes.";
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
              summary = "High NVMe temperature on {{ or $labels.host $labels.instance }} ({{ $value }}°C)";
              description = "NVMe sensor {{ $labels.chip }}/{{ $labels.sensor }} on {{ or $labels.host $labels.instance }} has been above 65°C for more than 5 minutes.";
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
              description = "Disk {{ $labels.device }} on {{ or $labels.host $labels.instance }} has been above 50°C for more than 5 minutes.";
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
              summary = "CVE report scan is stale on {{ or $labels.host $labels.instance }}";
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
              description = "The latest CVE scan on {{ or $labels.host $labels.instance }} finished with {{ $value }} scanner error(s).";
              __dashboardUid__ = "cve";
              __panelId__ = "2";
            };
          }
          {
            alert = "CveCriticalIncreased";
            expr = ''(sum(cve_report_vulnerabilities{severity="critical",scope="userspace"}) - sum(cve_report_vulnerabilities{severity="critical",scope="userspace"} offset 24h)) > 0'';
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "Userspace critical CVE count increased by {{ $value }} in 24h";
              description = "Active unique userspace critical vulnerability count increased compared to 24 hours ago. Inspect https://grafana.home.vorburger.ch/d/cve.";
              __dashboardUid__ = "cve";
              __panelId__ = "7";
            };
          }
          {
            alert = "CveHighFixableIncreased";
            expr = ''(sum(cve_report_vulnerabilities{severity="high",actionability="fixable_by_lock_update"}) - sum(cve_report_vulnerabilities{severity="high",actionability="fixable_by_lock_update"} offset 24h)) > 0'';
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
      {
        name = "backup-offsite";
        rules = [
          {
            alert = "BackupOffsiteStale";
            expr = "(time() - backup_offsite_last_success_timestamp_seconds) > 48 * 3600";
            for = "1h";
            labels.severity = "warning";
            annotations = {
              summary = "Offsite backup stale for repo {{ $labels.repo }}";
              description = "Offsite backup repository {{ $labels.repo }} on {{ or $labels.host $labels.instance }} has not completed a successful backup in more than 48 hours. Inspect logs with: journalctl -u backup-offsite-{{ $labels.repo }}.service -n 50 --no-pager";
              __dashboardUid__ = "zfs";
              __panelId__ = "16";
            };
          }
          {
            alert = "BackupOffsiteFailed";
            expr = "backup_offsite_last_run_success == 0";
            for = "5m";
            labels.severity = "warning";
            annotations = {
              summary = "Offsite backup failed for repo {{ $labels.repo }}";
              description = "The most recent offsite backup attempt for repository {{ $labels.repo }} on {{ or $labels.host $labels.instance }} failed. Inspect logs with: journalctl -u backup-offsite-{{ $labels.repo }}.service -n 50 --no-pager";
              __dashboardUid__ = "zfs";
              __panelId__ = "16";
            };
          }
          {
            alert = "BackupOffsiteCheckStale";
            expr = "(time() - backup_offsite_last_check_timestamp_seconds) > 10 * 86400";
            for = "1h";
            labels.severity = "warning";
            annotations = {
              summary = "Offsite backup integrity check stale for repo {{ $labels.repo }}";
              description = "Offsite backup repository {{ $labels.repo }} on {{ or $labels.host $labels.instance }} has not passed a Restic integrity check in more than 10 days. Inspect logs with: journalctl -u backup-offsite-{{ $labels.repo }}-check.service -n 50 --no-pager";
              __dashboardUid__ = "zfs";
              __panelId__ = "16";
            };
          }
          {
            alert = "BackupOffsiteCheckFailed";
            expr = "backup_offsite_last_check_success == 0";
            for = "5m";
            labels.severity = "critical";
            annotations = {
              summary = "Offsite backup integrity check failed for repo {{ $labels.repo }}";
              description = "The most recent Restic integrity check for repository {{ $labels.repo }} on {{ or $labels.host $labels.instance }} failed. Inspect logs with: journalctl -u backup-offsite-{{ $labels.repo }}-check.service -n 50 --no-pager";
              __dashboardUid__ = "zfs";
              __panelId__ = "16";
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
            series = ''cve_report_vulnerabilities{severity="critical",actionability="unfixed_upstream",scope="userspace"}'';
            values = "12+0x1460";
          }
          {
            # Kernel critical churn should NOT trigger CveCriticalIncreased.
            series = ''cve_report_vulnerabilities{severity="critical",actionability="unfixed_upstream",scope="kernel"}'';
            values = "8+0x1440 15+0x20";
          }
          {
            series = ''cve_report_vulnerabilities{severity="high",actionability="fixable_by_lock_update",scope="userspace"}'';
            values = "3+0x1460";
          }
          {
            series = ''cve_report_vulnerabilities{severity="high",actionability="unfixed_upstream",scope="userspace"}'';
            values = "200+0x1440 210+0x20";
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
            series = ''cve_report_vulnerabilities{severity="critical",actionability="unfixed_upstream",scope="userspace"}'';
            values = "12+0x1440 14+0x20";
          }
          {
            series = ''cve_report_vulnerabilities{severity="high",actionability="fixable_by_lock_update",scope="userspace"}'';
            values = "3+0x1440 5+0x20";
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
                  summary = "Userspace critical CVE count increased by 2 in 24h";
                  description = "Active unique userspace critical vulnerability count increased compared to 24 hours ago. Inspect https://grafana.home.vorburger.ch/d/cve.";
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
      {
        name = "systemd-service-crash-looping-fires";
        interval = "1m";
        input_series = [
          {
            series = ''systemd_service_restart_total{instance="127.0.0.1:9558",job="systemd",name="crashy.service"}'';
            values = "0+0x15 1 2 3 4 5 6 7 8 9 10";
          }
          {
            series = ''systemd_service_restart_total{instance="127.0.0.1:9558",job="systemd",name="hiccup.service"}'';
            values = "0+0x15 1 2 2 2 2 2 2 2 2 2";
          }
          {
            series = ''systemd_service_restart_total{instance="127.0.0.1:9558",job="systemd",name="manual-reset.service"}'';
            values = "10+0x15 0 0 0 0 0 0 0 0 0 0";
          }
          {
            series = ''systemd_service_restart_total{instance="10.25.75.2:9558",job="systemd",host="ixo",ephemeral="true",name="remote-crashy.service"}'';
            values = "0+0x15 1 2 3 4 5 6 7 8 9 10";
          }
        ];
        alert_rule_test = [
          {
            # Still within for = "2m" pending window
            eval_time = "19m";
            alertname = "SystemdServiceCrashLooping";
            exp_alerts = [ ];
          }
          {
            eval_time = "20m";
            alertname = "SystemdServiceCrashLooping";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9558";
                  job = "systemd";
                  name = "crashy.service";
                };
                exp_annotations = {
                  summary = "Systemd service crash-looping: crashy.service";
                  description = "Systemd service crashy.service on 127.0.0.1:9558 restarted 5 times in the last 15 minutes. Inspect logs with: journalctl -u crashy.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "18";
                };
              }
              {
                exp_labels = {
                  severity = "warning";
                  instance = "10.25.75.2:9558";
                  job = "systemd";
                  host = "ixo";
                  ephemeral = "true";
                  name = "remote-crashy.service";
                };
                exp_annotations = {
                  summary = "Systemd service crash-looping: remote-crashy.service";
                  description = "Systemd service remote-crashy.service on ixo restarted 5 times in the last 15 minutes. Inspect logs with: journalctl -u remote-crashy.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "18";
                };
              }
            ];
          }
        ];
      }
      {
        name = "systemd-service-crash-looping-counter-reset-and-recovery";
        interval = "1m";
        input_series = [
          {
            series = ''systemd_service_restart_total{instance="127.0.0.1:9558",job="systemd",name="enola.service"}'';
            values = "100+0x15 101 102 103 104 0 1 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "20m";
            alertname = "SystemdServiceCrashLooping";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9558";
                  job = "systemd";
                  name = "enola.service";
                };
                exp_annotations = {
                  summary = "Systemd service crash-looping: enola.service";
                  description = "Systemd service enola.service on 127.0.0.1:9558 restarted 4 times in the last 15 minutes. Inspect logs with: journalctl -u enola.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "18";
                };
              }
            ];
          }
          {
            eval_time = "22m";
            alertname = "SystemdServiceCrashLooping";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9558";
                  job = "systemd";
                  name = "enola.service";
                };
                exp_annotations = {
                  summary = "Systemd service crash-looping: enola.service";
                  description = "Systemd service enola.service on 127.0.0.1:9558 restarted 6 times in the last 15 minutes. Inspect logs with: journalctl -u enola.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "18";
                };
              }
            ];
          }
          {
            eval_time = "37m";
            alertname = "SystemdServiceCrashLooping";
            exp_alerts = [ ];
          }
        ];
      }
      {
        name = "zfs-pool-not-imported-fires";
        interval = "1m";
        input_series = [
          {
            series = ''up{instance="127.0.0.1:9134",job="zfs"}'';
            values = "1+0x70";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "1h5m";
            alertname = "ZfsPoolNotImported";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9134";
                  job = "zfs";
                };
                exp_annotations = {
                  summary = "No ZFS pool imported on 127.0.0.1:9134";
                  description = "zfs_exporter is up on 127.0.0.1:9134, but no ZFS pools have been imported for over 1 hour. Check if encrypted pool bardioc needs unlocking/importing.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "1";
                };
              }
            ];
          }
        ];
      }
      {
        name = "zfs-pool-not-imported-suppressed-when-down-or-imported";
        interval = "1m";
        input_series = [
          {
            series = ''up{instance="127.0.0.1:9134",job="zfs"}'';
            values = "0+0x70";
          }
          {
            series = ''up{instance="127.0.0.2:9134",job="zfs"}'';
            values = "1+0x70";
          }
          {
            series = ''zfs_pool_health{instance="127.0.0.2:9134",pool="bardioc"}'';
            values = "0+0x70";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "1h5m";
            alertname = "ZfsPoolNotImported";
            exp_alerts = [ ];
          }
        ];
      }
      {
        name = "zfs-early-warning-alerts";
        interval = "1m";
        input_series = [
          {
            series = ''zfs_pool_readonly{instance="127.0.0.1:9134",pool="bardioc"}'';
            values = "1+0x10";
          }
          {
            series = ''zfs_pool_error_count{instance="127.0.0.1:9100",pool="bardioc"}'';
            values = "2+0x10";
          }
          {
            series = ''zfs_vdev_errors{instance="127.0.0.1:9100",pool="bardioc",vdev="sda",vdev_type="disk",error_type="checksum"}'';
            values = "3+0x10";
          }
          {
            series = ''zfs_pool_scrub_errors{instance="127.0.0.1:9100",pool="bardioc"}'';
            values = "1+0x10";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "3m";
            alertname = "ZfsPoolReadOnly";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9134";
                  pool = "bardioc";
                };
                exp_annotations = {
                  summary = "ZFS pool bardioc is read-only";
                  description = "ZFS pool bardioc on 127.0.0.1:9134 is mounted read-only.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "1";
                };
              }
            ];
          }
          {
            eval_time = "3m";
            alertname = "ZfsPoolDataErrors";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9100";
                  pool = "bardioc";
                };
                exp_annotations = {
                  summary = "ZFS pool bardioc has known data errors";
                  description = "ZFS pool bardioc on 127.0.0.1:9100 reported 2 known data error(s). Inspect with: zpool status -v bardioc";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "9";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "ZfsVdevErrors";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  pool = "bardioc";
                  vdev = "sda";
                  vdev_type = "disk";
                  error_type = "checksum";
                };
                exp_annotations = {
                  summary = "ZFS checksum errors on bardioc/sda";
                  description = "Leaf vdev sda in pool bardioc on 127.0.0.1:9100 has 3 checksum error(s). Inspect with: zpool status bardioc";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "9";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "ZfsScrubErrors";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  pool = "bardioc";
                };
                exp_annotations = {
                  summary = "ZFS scrub errors on pool bardioc";
                  description = "The most recent scrub on ZFS pool bardioc (127.0.0.1:9100) reported 1 error(s).";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "9";
                };
              }
            ];
          }
        ];
      }
      {
        name = "zfs-scrub-stale";
        interval = "1m";
        input_series = [
          {
            # 35 * 86400 = 3024000; promtool starts time() at Unix epoch 0.
            series = ''zfs_pool_scrub_end_timestamp_seconds{instance="127.0.0.1:9100",pool="bardioc"}'';
            values = "-3024001+0x70";
          }
          {
            series = ''zfs_pool_scrub_in_progress{instance="127.0.0.1:9100",pool="bardioc"}'';
            values = "0+0x70";
          }
          {
            series = ''zfs_pool_scrub_end_timestamp_seconds{instance="127.0.0.1:9100",pool="scanning"}'';
            values = "-3024001+0x70";
          }
          {
            series = ''zfs_pool_scrub_in_progress{instance="127.0.0.1:9100",pool="scanning"}'';
            values = "1+0x70";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "65m";
            alertname = "ZfsScrubStale";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  pool = "bardioc";
                };
                exp_annotations = {
                  summary = "ZFS scrub is stale on pool bardioc";
                  description = "ZFS pool bardioc on 127.0.0.1:9100 has not completed a scrub in more than 35 days.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "10";
                };
              }
            ];
          }
        ];
      }
      {
        name = "smart-early-warning-alerts";
        interval = "1m";
        input_series = [
          {
            series = ''smartctl_device_smart_status{instance="127.0.0.1:9633",device="sda"}'';
            values = "0+0x70";
          }
          {
            series = ''smartctl_device_attribute{instance="127.0.0.1:9633",device="sda",attribute_name="Reallocated_Sector_Ct",attribute_value_type="raw"}'';
            values = "4+0x70";
          }
          {
            series = ''smartctl_device_attribute{instance="127.0.0.1:9633",device="sda",attribute_name="Current_Pending_Sector",attribute_value_type="raw"}'';
            values = "2+0x70";
          }
          {
            series = ''smartctl_device_attribute{instance="127.0.0.1:9633",device="sda",attribute_name="Offline_Uncorrectable",attribute_value_type="raw"}'';
            values = "1+0x70";
          }
          {
            series = ''smartctl_device_critical_warning{instance="127.0.0.1:9633",device="nvme0"}'';
            values = "1+0x70";
          }
          {
            series = ''smartctl_device_media_errors{instance="127.0.0.1:9633",device="nvme0"}'';
            values = "3+0x70";
          }
          {
            series = ''smartctl_device_available_spare{instance="127.0.0.1:9633",device="nvme0"}'';
            values = "5+0x70";
          }
          {
            series = ''smartctl_device_available_spare_threshold{instance="127.0.0.1:9633",device="nvme0"}'';
            values = "10+0x70";
          }
          {
            series = ''smartctl_device_percentage_used{instance="127.0.0.1:9633",device="nvme0"}'';
            values = "92+0x70";
          }
          {
            series = ''smartctl_device_self_test_log_error_count{instance="127.0.0.1:9633",device="sda"}'';
            values = "1+0x70";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "6m";
            alertname = "SmartDiskUnhealthy";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9633";
                  device = "sda";
                };
                exp_annotations = {
                  summary = "SMART failure on disk sda";
                  description = "Disk sda on 127.0.0.1:9633 is reporting a failing SMART health status.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "8";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "SmartReallocatedSectors";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9633";
                  device = "sda";
                  attribute_name = "Reallocated_Sector_Ct";
                  attribute_value_type = "raw";
                };
                exp_annotations = {
                  summary = "SMART reallocated sectors on sda (4)";
                  description = "Disk sda on 127.0.0.1:9633 reports 4 reallocated sector(s).";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "8";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "SmartPendingSectors";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9633";
                  device = "sda";
                  attribute_name = "Current_Pending_Sector";
                  attribute_value_type = "raw";
                };
                exp_annotations = {
                  summary = "SMART pending sectors on sda (2)";
                  description = "Disk sda on 127.0.0.1:9633 reports 2 current pending sector(s) awaiting remapping.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "8";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "SmartOfflineUncorrectable";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9633";
                  device = "sda";
                  attribute_name = "Offline_Uncorrectable";
                  attribute_value_type = "raw";
                };
                exp_annotations = {
                  summary = "SMART offline uncorrectable sectors on sda (1)";
                  description = "Disk sda on 127.0.0.1:9633 reports 1 offline uncorrectable sector(s).";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "8";
                };
              }
            ];
          }
          {
            eval_time = "3m";
            alertname = "SmartNvmeCriticalWarning";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9633";
                  device = "nvme0";
                };
                exp_annotations = {
                  summary = "NVMe critical warning on nvme0 (mask 1)";
                  description = "NVMe device nvme0 on 127.0.0.1:9633 reported critical warning bitmask 1.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "8";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "SmartNvmeMediaErrors";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9633";
                  device = "nvme0";
                };
                exp_annotations = {
                  summary = "NVMe media errors on nvme0 (3)";
                  description = "NVMe device nvme0 on 127.0.0.1:9633 reported 3 media/data integrity error(s).";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "8";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "SmartNvmeSpareLow";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9633";
                  device = "nvme0";
                };
                exp_annotations = {
                  summary = "NVMe available spare low on nvme0 (5%)";
                  description = "NVMe device nvme0 on 127.0.0.1:9633 available spare (5%) is at or below its threshold.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "8";
                };
              }
            ];
          }
          {
            eval_time = "61m";
            alertname = "SmartNvmeWearHigh";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9633";
                  device = "nvme0";
                };
                exp_annotations = {
                  summary = "NVMe wear high on nvme0 (92%)";
                  description = "NVMe device nvme0 on 127.0.0.1:9633 has reached 92% of its rated endurance.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "8";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "SmartSelfTestFailed";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9633";
                  device = "sda";
                };
                exp_annotations = {
                  summary = "SMART self-test errors on sda (1)";
                  description = "Disk sda on 127.0.0.1:9633 reports 1 error(s) in its SMART self-test log.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "8";
                };
              }
            ];
          }
        ];
      }
      {
        name = "scrape-target-down-ephemeral-suppression";
        interval = "1m";
        input_series = [
          {
            series = ''up{instance="127.0.0.1:9100",job="node"}'';
            values = "0+0x10";
          }
          {
            series = ''up{instance="10.25.75.2:9100",job="node",host="ixo",ephemeral="true"}'';
            values = "0+0x10";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "6m";
            alertname = "ScrapeTargetDown";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  job = "node";
                };
                exp_annotations = {
                  summary = "Scrape target node is down on 127.0.0.1:9100";
                  description = "Prometheus has not been able to scrape node (127.0.0.1:9100) for more than 5 minutes.";
                  __dashboardUid__ = "prometheus";
                  __panelId__ = "24";
                };
              }
            ];
          }
        ];
      }
      {
        name = "remote-ephemeral-host-alerts-still-fire";
        interval = "1m";
        input_series = [
          {
            series = ''node_filesystem_avail_bytes{instance="10.25.75.2:9100",job="node",host="ixo",ephemeral="true",mountpoint="/"}'';
            values = "10+0x15";
          }
          {
            series = ''node_filesystem_size_bytes{instance="10.25.75.2:9100",job="node",host="ixo",ephemeral="true",mountpoint="/"}'';
            values = "100+0x15";
          }
          {
            series = ''node_systemd_unit_state{instance="10.25.75.2:9100",job="node",host="ixo",ephemeral="true",name="ollama.service",state="failed"}'';
            values = "1+0x10";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "11m";
            alertname = "DiskSpaceWarning";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "10.25.75.2:9100";
                  job = "node";
                  host = "ixo";
                  ephemeral = "true";
                  mountpoint = "/";
                };
                exp_annotations = {
                  summary = "Low disk space on / (ixo)";
                  description = "Mountpoint / on ixo has less than 15% free space remaining (10%).";
                  __dashboardUid__ = "home";
                  __panelId__ = "17";
                };
              }
            ];
          }
          {
            eval_time = "3m";
            alertname = "SystemdUnitFailed";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "10.25.75.2:9100";
                  job = "node";
                  host = "ixo";
                  name = "ollama.service";
                };
                exp_annotations = {
                  summary = "Systemd unit failed: ollama.service";
                  description = "Systemd unit ollama.service on ixo has been in failed state for more than 2 minutes. Inspect logs with: journalctl -u ollama.service -n 50 --no-pager";
                  __dashboardUid__ = "systemd";
                  __panelId__ = "5";
                };
              }
            ];
          }
        ];
      }
      {
        name = "backup-offsite-alerts";
        interval = "1m";
        input_series = [
          {
            # 48 * 3600 = 172800; promtool starts time() at Unix epoch 0.
            series = ''backup_offsite_last_success_timestamp_seconds{instance="127.0.0.1:9100",repo="services"}'';
            values = "-172801+0x70";
          }
          {
            series = ''backup_offsite_last_success_timestamp_seconds{instance="127.0.0.1:9100",repo="fresh"}'';
            values = "0+0x70";
          }
          {
            series = ''backup_offsite_last_run_success{instance="127.0.0.1:9100",repo="services"}'';
            values = "0+0x70";
          }
          {
            series = ''backup_offsite_last_run_success{instance="127.0.0.1:9100",repo="fresh"}'';
            values = "1+0x70";
          }
          {
            # 10 * 86400 = 864000
            series = ''backup_offsite_last_check_timestamp_seconds{instance="127.0.0.1:9100",repo="services"}'';
            values = "-864001+0x70";
          }
          {
            series = ''backup_offsite_last_check_timestamp_seconds{instance="127.0.0.1:9100",repo="fresh"}'';
            values = "0+0x70";
          }
          {
            series = ''backup_offsite_last_check_success{instance="127.0.0.1:9100",repo="services"}'';
            values = "0+0x70";
          }
          {
            series = ''backup_offsite_last_check_success{instance="127.0.0.1:9100",repo="fresh"}'';
            values = "1+0x70";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "65m";
            alertname = "BackupOffsiteStale";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  repo = "services";
                };
                exp_annotations = {
                  summary = "Offsite backup stale for repo services";
                  description = "Offsite backup repository services on 127.0.0.1:9100 has not completed a successful backup in more than 48 hours. Inspect logs with: journalctl -u backup-offsite-services.service -n 50 --no-pager";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "16";
                };
              }
            ];
          }
          {
            eval_time = "10m";
            alertname = "BackupOffsiteFailed";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  repo = "services";
                };
                exp_annotations = {
                  summary = "Offsite backup failed for repo services";
                  description = "The most recent offsite backup attempt for repository services on 127.0.0.1:9100 failed. Inspect logs with: journalctl -u backup-offsite-services.service -n 50 --no-pager";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "16";
                };
              }
            ];
          }
          {
            eval_time = "65m";
            alertname = "BackupOffsiteCheckStale";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  repo = "services";
                };
                exp_annotations = {
                  summary = "Offsite backup integrity check stale for repo services";
                  description = "Offsite backup repository services on 127.0.0.1:9100 has not passed a Restic integrity check in more than 10 days. Inspect logs with: journalctl -u backup-offsite-services-check.service -n 50 --no-pager";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "16";
                };
              }
            ];
          }
          {
            eval_time = "10m";
            alertname = "BackupOffsiteCheckFailed";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "critical";
                  instance = "127.0.0.1:9100";
                  repo = "services";
                };
                exp_annotations = {
                  summary = "Offsite backup integrity check failed for repo services";
                  description = "The most recent Restic integrity check for repository services on 127.0.0.1:9100 failed. Inspect logs with: journalctl -u backup-offsite-services-check.service -n 50 --no-pager";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "16";
                };
              }
            ];
          }
        ];
      }
      {
        interval = "1m";
        input_series = [
          {
            series = ''zfs_dataset_key_loaded{instance="127.0.0.1:9100",pool="bardioc",dataset="bardioc"}'';
            values = "0+0x10";
          }
          {
            series = ''zfs_dataset_key_loaded{instance="127.0.0.1:9100",pool="tank",dataset="tank"}'';
            values = "1+0x10";
          }
          {
            series = ''zfs_dataset_mounted{instance="127.0.0.1:9100",pool="bardioc",dataset="bardioc/public"}'';
            values = "0+0x10";
          }
          {
            series = ''zfs_dataset_mounted{instance="127.0.0.1:9100",pool="tank",dataset="tank/data"}'';
            values = "1+0x10";
          }
        ];
        alert_rule_test = [
          {
            eval_time = "6m";
            alertname = "ZfsDatasetKeyLocked";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  pool = "bardioc";
                  dataset = "bardioc";
                };
                exp_annotations = {
                  summary = "ZFS encryption key locked for bardioc";
                  description = "Encrypted ZFS dataset bardioc in pool bardioc on 127.0.0.1:9100 is locked (keystatus=unavailable). Unlock with: sudo zfs load-key bardioc && sudo systemctl start zfs-import-bardioc.service";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "20";
                };
              }
            ];
          }
          {
            eval_time = "6m";
            alertname = "ZfsDatasetNotMounted";
            exp_alerts = [
              {
                exp_labels = {
                  severity = "warning";
                  instance = "127.0.0.1:9100";
                  pool = "bardioc";
                  dataset = "bardioc/public";
                };
                exp_annotations = {
                  summary = "ZFS dataset bardioc/public is not mounted";
                  description = "Declared ZFS dataset bardioc/public (pool bardioc) on 127.0.0.1:9100 has been unmounted for more than 5 minutes. Check zfs-import-bardioc.service and mount status.";
                  __dashboardUid__ = "zfs";
                  __panelId__ = "20";
                };
              }
            ];
          }
        ];
      }
    ];
  };
in
{
  inherit rulesFile testFile;
}
