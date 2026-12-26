# Curated declarative Grafana dashboards for infrastructure monitoring.
# Prefixed with `_` so import-tree does not auto-import it as a flake-parts module.
{
  pkgs,
  lib ? pkgs.lib,
  ntfyUrl ? null,
  grafitoUrl ? null,
  cveReportApiPort ? 9199,
}:
let
  ds = {
    type = "prometheus";
    uid = "prometheus";
  };
  infinityDs = {
    type = "yesoreyeram-infinity-datasource";
    uid = "infinity";
  };

  instanceVar = {
    name = "instance";
    label = "Host";
    type = "query";
    datasource = ds;
    definition = "query_result(max by (instance, nodename) (last_over_time(node_uname_info[30d])))";
    query = {
      query = "query_result(max by (instance, nodename) (last_over_time(node_uname_info[30d])))";
      refId = "StandardVariableQuery";
    };
    regex = ''/instance="(?<value>(?:\[[^\]]+\]|[^:"]+)):[0-9]+",nodename="(?<text>[^"]+)"/'';
    refresh = 1;
    includeAll = false;
    multi = false;
    sort = 1;
    current = {
      selected = true;
      text = "titan";
      value = "127.0.0.1";
    };
  };

  # Backtick raw string literal so PromQL accepts Grafana `:regex` single-backslash escapes (e.g. `\.` in IPs).
  hostSel = "instance=~`\${instance:regex}:.*`";

  dashboardLinks = [
    {
      title = "Home";
      type = "link";
      url = "/d/home";
      icon = "dashboard";
      keepTime = true;
      includeVars = true;
    }
    {
      title = "Alerts";
      type = "link";
      url = "/d/alerts";
      icon = "bolt";
      keepTime = true;
      includeVars = true;
    }
    {
      title = "Systemd";
      type = "link";
      url = "/d/systemd";
      icon = "bolt";
      keepTime = true;
      includeVars = true;
    }
    {
      title = "Processes & I/O";
      type = "link";
      url = "/d/processes";
      icon = "bolt";
      keepTime = true;
      includeVars = true;
    }
    {
      title = "Temps & GPU";
      type = "link";
      url = "/d/hardware";
      icon = "info";
      keepTime = true;
      includeVars = true;
    }
    {
      title = "ZFS & Storage";
      type = "link";
      url = "/d/zfs";
      icon = "database";
      keepTime = true;
      includeVars = true;
    }
    {
      title = "WireGuard";
      type = "link";
      url = "/d/wireguard";
      icon = "cloud";
      keepTime = true;
      includeVars = true;
    }
    {
      title = "CVE Report";
      type = "link";
      url = "/d/cve";
      icon = "doc";
      keepTime = true;
      includeVars = true;
    }
    {
      title = "Prometheus";
      type = "link";
      url = "/d/prometheus";
      icon = "database";
      keepTime = true;
      includeVars = true;
    }
  ];

  alertsDashboardLinks = [
    {
      title = "Alerts";
      url = "/d/alerts";
    }
  ];

  ntfyPanelLinks = lib.optional (ntfyUrl != null) {
    title = "ntfy Alerts";
    url = ntfyUrl;
    targetBlank = true;
  };

  notificationsStatLinks =
    if ntfyUrl != null then
      ntfyPanelLinks
    else
      [
        {
          title = "Alerting Rules & Silences";
          url = "/alerting/list";
        }
      ];

  mkDashboard =
    {
      uid,
      title,
      panels,
      templating ? [ instanceVar ],
      tags ? [ "infrastructure" ],
      timeFrom ? "now-6h",
    }:
    pkgs.writeText "${uid}.json" (
      builtins.toJSON {
        inherit
          uid
          title
          tags
          panels
          ;
        schemaVersion = 39;
        version = 1;
        editable = false;
        refresh = "30s";
        timezone = "browser";
        time = {
          from = timeFrom;
          to = "now";
        };
        graphTooltip = 1;
        links = dashboardLinks;
        templating.list = templating;
      }
    );

  mkRow =
    {
      id,
      title,
      y,
    }:
    {
      inherit id title;
      type = "row";
      collapsed = false;
      gridPos = {
        x = 0;
        inherit y;
        w = 24;
        h = 1;
      };
      panels = [ ];
    };

  mkTarget =
    {
      expr,
      refId ? "A",
      legendFormat ? "__auto",
      instant ? false,
      format ? "time_series",
    }:
    {
      datasource = ds;
      inherit
        expr
        refId
        legendFormat
        instant
        format
        ;
      range = !instant;
    };

  mkStat =
    {
      id,
      title,
      expr,
      x,
      y,
      w ? 4,
      h ? 4,
      unit ? "none",
      thresholds ? [
        {
          color = "green";
          value = null;
        }
      ],
      mappings ? [ ],
      links ? [ ],
      noValue ? "-",
    }:
    {
      inherit
        id
        title
        links
        ;
      type = "stat";
      datasource = ds;
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      targets = [
        (mkTarget {
          inherit expr;
          instant = true;
        })
      ];
      fieldConfig = {
        defaults = {
          inherit
            unit
            mappings
            noValue
            ;
          color.mode = "thresholds";
          thresholds = {
            mode = "absolute";
            steps = thresholds;
          };
        };
        overrides = [ ];
      };
      options = {
        reduceOptions = {
          calcs = [ "lastNotNull" ];
          fields = "";
          values = false;
        };
        orientation = "auto";
        textMode = "auto";
        colorMode = "background";
        graphMode = "none";
        justifyMode = "center";
      };
    };

  mkTimeseries =
    {
      id,
      title,
      targets,
      x,
      y,
      w ? 8,
      h ? 8,
      unit ? "short",
      min ? null,
      max ? null,
      stacking ? "none",
      drawStyle ? "line",
      lineInterpolation ? "linear",
      spanNulls ? true,
      decimals ? null,
      fillOpacity ? 15,
      legendDisplayMode ? "list",
      axisLabel ? null,
      description ? null,
      overrides ? [ ],
    }:
    {
      inherit id title targets;
      type = "timeseries";
      datasource = ds;
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      fieldConfig = {
        defaults = {
          inherit unit;
          color.mode = "palette-classic";
          custom = {
            inherit
              drawStyle
              lineInterpolation
              fillOpacity
              spanNulls
              ;
            lineWidth = 2;
            showPoints = "never";
            stacking = {
              mode = stacking;
              group = "A";
            };
          }
          // lib.optionalAttrs (axisLabel != null) { inherit axisLabel; };
        }
        // (if min != null then { inherit min; } else { })
        // (if max != null then { inherit max; } else { })
        // (if decimals != null then { inherit decimals; } else { });
        inherit overrides;
      };
      options = {
        legend = {
          showLegend = true;
          displayMode = legendDisplayMode;
          placement = "bottom";
        };
        tooltip = {
          mode = "multi";
          sort = "desc";
        };
      };
    }
    // lib.optionalAttrs (description != null) { inherit description; };

  mkTable =
    {
      id,
      title,
      targets,
      x,
      y,
      w ? 12,
      h ? 6,
      datasource ? ds,
      filterable ? false,
      noValue ? "No data",
      transformations ? [ ],
      overrides ? [ ],
      links ? [ ],
      sortBy ? [ ],
    }:
    {
      inherit
        id
        title
        targets
        transformations
        links
        datasource
        ;
      type = "table";
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      fieldConfig = {
        defaults = {
          inherit noValue;
          custom = {
            align = "auto";
            cellOptions.type = "auto";
            inspect = filterable;
          }
          // lib.optionalAttrs filterable { inherit filterable; };
        };
        inherit overrides;
      };
      options = {
        showHeader = true;
        cellHeight = "sm";
        footer.show = false;
      }
      // lib.optionalAttrs (sortBy != [ ]) { inherit sortBy; };
    };

  mkBarGauge =
    {
      id,
      title,
      targets,
      x,
      y,
      w ? 8,
      h ? 8,
      unit ? "percent",
      min ? 0,
      max ? 100,
      thresholds ? [
        {
          color = "green";
          value = null;
        }
        {
          color = "orange";
          value = 75;
        }
        {
          color = "red";
          value = 85;
        }
      ],
    }:
    {
      inherit id title targets;
      type = "bargauge";
      datasource = ds;
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      fieldConfig = {
        defaults = {
          inherit unit min max;
          color.mode = "thresholds";
          thresholds = {
            mode = "absolute";
            steps = thresholds;
          };
        };
        overrides = [ ];
      };
      options = {
        reduceOptions = {
          calcs = [ "lastNotNull" ];
          fields = "";
          values = false;
        };
        orientation = "horizontal";
        displayMode = "gradient";
        showUnfilled = true;
        valueMode = "color";
      };
    };

  mkAlertList =
    {
      id,
      title,
      x,
      y,
      w ? 24,
      h ? 6,
      datasource ? "Prometheus",
      maxItems ? 20,
      showInstances ? true,
      links ? [ ],
      stateFilter ? {
        firing = true;
        pending = true;
        recovering = true;
        noData = false;
        normal = false;
        error = true;
      },
    }:
    {
      inherit
        id
        title
        links
        ;
      type = "alertlist";
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      options = {
        inherit
          datasource
          maxItems
          showInstances
          stateFilter
          ;
        viewMode = "list";
        groupMode = "default";
        groupBy = [ ];
        sortOrder = 3;
        dashboardAlerts = false;
        alertName = "";
        alertInstanceLabelFilter = "";
        showInactiveAlerts = false;
      };
    };

  mkStateTimeline =
    {
      id,
      title,
      targets,
      x,
      y,
      w ? 24,
      h ? 10,
      noValue ? "No data",
      mappings ? [ ],
      thresholds ? [
        {
          color = "green";
          value = null;
        }
      ],
      transformations ? [ ],
      links ? [ ],
    }:
    {
      inherit
        id
        title
        targets
        transformations
        links
        ;
      type = "state-timeline";
      datasource = ds;
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      fieldConfig = {
        defaults = {
          inherit noValue mappings;
          color.mode = "thresholds";
          custom = {
            fillOpacity = 85;
            lineWidth = 0;
            spanNulls = false;
            insertNulls = false;
          };
          thresholds = {
            mode = "absolute";
            steps = thresholds;
          };
        };
        overrides = [ ];
      };
      options = {
        mergeValues = true;
        showValue = "auto";
        alignValue = "left";
        rowHeight = 0.85;
        legend = {
          showLegend = true;
          displayMode = "list";
          placement = "bottom";
        };
        tooltip = {
          mode = "single";
          sort = "none";
        };
      };
    };

  zfsHealthMappings = [
    {
      type = "value";
      options = {
        "0" = {
          text = "ONLINE";
          color = "green";
        };
        "1" = {
          text = "DEGRADED";
          color = "orange";
        };
        "2" = {
          text = "FAULTED";
          color = "red";
        };
        "3" = {
          text = "OFFLINE";
          color = "red";
        };
        "4" = {
          text = "UNAVAIL";
          color = "red";
        };
        "5" = {
          text = "REMOVED";
          color = "red";
        };
        "6" = {
          text = "SUSPENDED";
          color = "red";
        };
      };
    }
  ];

  smartStatusMappings = [
    {
      type = "value";
      options = {
        "1" = {
          text = "PASSED";
          color = "green";
        };
        "0" = {
          text = "FAILED";
          color = "red";
        };
      };
    }
  ];

  systemdSystemRunningMappings = [
    {
      type = "value";
      options = {
        "1" = {
          text = "RUNNING";
          color = "green";
        };
        "0" = {
          text = "DEGRADED";
          color = "red";
        };
      };
    }
  ];

  alertTimelineMappings = [
    {
      type = "value";
      options = {
        "1" = {
          text = "Pending";
          color = "orange";
          index = 0;
        };
        "2" = {
          text = "Firing";
          color = "red";
          index = 1;
        };
      };
    }
  ];

  alertStateMappings = [
    {
      type = "value";
      options = {
        "0" = {
          text = "RESOLVED";
          color = "green";
          index = 0;
        };
        "1" = {
          text = "PENDING";
          color = "orange";
          index = 1;
        };
        "2" = {
          text = "FIRING";
          color = "red";
          index = 2;
        };
      };
    }
  ];

  alertSeverityMappings = [
    {
      type = "value";
      options = {
        critical = {
          text = "critical";
          color = "red";
          index = 0;
        };
        warning = {
          text = "warning";
          color = "orange";
          index = 1;
        };
      };
    }
  ];

  nodeOnlineMappings = [
    {
      type = "value";
      options = {
        "1" = {
          text = "Powered On";
          color = "green";
          index = 0;
        };
        "0" = {
          text = "Off / Suspended";
          color = "orange";
          index = 1;
        };
      };
    }
  ];

  fieldOverride = name: props: {
    matcher = {
      id = "byName";
      options = name;
    };
    properties = props;
  };

  refIdOverride = refId: props: {
    matcher = {
      id = "byFrameRefID";
      options = refId;
    };
    properties = props;
  };

  prop = id: value: { inherit id value; };

  grafitoUnitLinkOverride =
    fieldName: since:
    lib.optional (grafitoUrl != null) (
      fieldOverride fieldName [
        (prop "links" [
          {
            title = "View logs in Grafito";
            url = "${grafitoUrl}/?unit=\${__value.raw}&since=${since}";
            targetBlank = true;
          }
        ])
      ]
    );

  capacityLineOverride =
    refId:
    refIdOverride refId [
      (prop "custom.fillOpacity" 0)
      (prop "custom.lineWidth" 3)
      (prop "custom.lineStyle" {
        fill = "dash";
        dash = [
          10
          6
        ];
      })
      (prop "custom.stacking" {
        mode = "none";
        group = "A";
      })
    ];

  negativeYOverride =
    refId:
    refIdOverride refId [
      (prop "custom.transform" "negative-Y")
    ];
in
{
  "home.json" = mkDashboard {
    uid = "home";
    title = "Home";
    panels = [
      (mkRow {
        id = 1;
        title = "Active Problems & Health";
        y = 0;
      })
      (mkStat {
        id = 3;
        title = "Firing Alerts";
        expr = ''count(ALERTS{alertstate="firing"}) or vector(0)'';
        x = 0;
        y = 1;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "red";
            value = 1;
          }
        ];
        links = alertsDashboardLinks;
      })
      (mkStat {
        id = 4;
        title = "ZFS Pool Health";
        expr = "max(zfs_pool_health{${hostSel}})";
        x = 4;
        y = 1;
        mappings = zfsHealthMappings;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 1;
          }
          {
            color = "red";
            value = 2;
          }
        ];
        links = [
          {
            title = "ZFS & Storage";
            url = "/d/zfs";
          }
        ];
      })
      (mkStat {
        id = 2;
        title = "Max Disk Used";
        expr = ''max(((1 - (node_filesystem_avail_bytes{${hostSel},mountpoint=~"/|/boot"} / node_filesystem_size_bytes{${hostSel},mountpoint=~"/|/boot"})) * 100) or ((zfs_pool_allocated_bytes{${hostSel}} / zfs_pool_size_bytes{${hostSel}}) * 100))'';
        x = 8;
        y = 1;
        unit = "percent";
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 75;
          }
          {
            color = "red";
            value = 85;
          }
        ];
        links = [
          {
            title = "ZFS & Storage";
            url = "/d/zfs";
          }
        ];
      })
      (mkStat {
        id = 5;
        title = "Max Temp";
        expr = ''(max(node_hwmon_temp_celsius{${hostSel}}) > max(smartctl_device_temperature{${hostSel},temperature_type="current"})) or max(smartctl_device_temperature{${hostSel},temperature_type="current"}) or max(node_hwmon_temp_celsius{${hostSel}})'';
        x = 12;
        y = 1;
        unit = "celsius";
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 75;
          }
          {
            color = "red";
            value = 85;
          }
        ];
        links = [
          {
            title = "Temperatures & AMD GPU";
            url = "/d/hardware";
          }
        ];
      })
      (mkStat {
        id = 7;
        title = "Fixable CVEs";
        expr = ''sum(cve_report_vulnerabilities{actionability="fixable_by_lock_update"})'';
        x = 16;
        y = 1;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "blue";
            value = 1;
          }
        ];
        links = [
          {
            title = "CVE Security Report";
            url = "/d/cve";
          }
        ];
      })
      (mkStat {
        id = 6;
        title = "Critical CVEs";
        expr = ''sum(cve_report_vulnerabilities{severity="critical",scope="userspace"})'';
        x = 20;
        y = 1;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 1;
          }
          {
            color = "red";
            value = 50;
          }
        ];
        links = [
          {
            title = "CVE Security Report";
            url = "/d/cve";
          }
        ];
      })
      (mkRow {
        id = 10;
        title = "Compute & Network";
        y = 5;
      })
      (mkTimeseries {
        id = 11;
        title = "CPU Usage";
        x = 0;
        y = 6;
        w = 8;
        h = 8;
        unit = "percent";
        min = 0;
        max = 100;
        stacking = "normal";
        fillOpacity = 40;
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''avg(rate(node_cpu_seconds_total{${hostSel},mode="user"}[$__rate_interval])) * 100'';
            legendFormat = "User";
          })
          (mkTarget {
            refId = "B";
            expr = ''avg(rate(node_cpu_seconds_total{${hostSel},mode="system"}[$__rate_interval])) * 100'';
            legendFormat = "System";
          })
          (mkTarget {
            refId = "C";
            expr = ''avg(rate(node_cpu_seconds_total{${hostSel},mode="iowait"}[$__rate_interval])) * 100'';
            legendFormat = "IOWait";
          })
          (mkTarget {
            refId = "D";
            expr = ''avg(sum without(mode) (rate(node_cpu_seconds_total{${hostSel},mode=~".*irq"}[$__rate_interval]))) * 100'';
            legendFormat = "IRQ";
          })
        ];
      })
      (mkTimeseries {
        id = 12;
        title = "Memory Usage";
        x = 8;
        y = 6;
        w = 8;
        h = 8;
        unit = "bytes";
        min = 0;
        fillOpacity = 25;
        overrides = [ (capacityLineOverride "A") ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = "node_memory_MemTotal_bytes{${hostSel}}";
            legendFormat = "Total";
          })
          (mkTarget {
            refId = "B";
            expr = "clamp_min(node_memory_MemTotal_bytes{${hostSel}} - node_memory_MemFree_bytes{${hostSel}} - node_memory_Cached_bytes{${hostSel}} - node_memory_Buffers_bytes{${hostSel}} - node_memory_SReclaimable_bytes{${hostSel}} - (node_zfs_arc_size{${hostSel}} or (node_memory_MemTotal_bytes{${hostSel}} * 0)), 0)";
            legendFormat = "Used";
          })
          (mkTarget {
            refId = "C";
            expr = "node_memory_Cached_bytes{${hostSel}} + node_memory_Buffers_bytes{${hostSel}} + node_memory_SReclaimable_bytes{${hostSel}}";
            legendFormat = "Cache & Buffers";
          })
          (mkTarget {
            refId = "F";
            expr = "node_zfs_arc_size{${hostSel}}";
            legendFormat = "ZFS ARC";
          })
          (mkTarget {
            refId = "D";
            expr = "node_memory_MemFree_bytes{${hostSel}}";
            legendFormat = "Free";
          })
          (mkTarget {
            refId = "E";
            expr = "node_memory_SwapTotal_bytes{${hostSel}} - node_memory_SwapFree_bytes{${hostSel}}";
            legendFormat = "Swap Used";
          })
        ];
      })
      (mkTimeseries {
        id = 13;
        title = "Network Traffic";
        x = 16;
        y = 6;
        w = 8;
        h = 8;
        unit = "bps";
        fillOpacity = 15;
        axisLabel = "TX (-) / RX (+)";
        overrides = [ (negativeYOverride "B") ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''rate(node_network_receive_bytes_total{${hostSel},device!="lo"}[$__rate_interval]) * 8'';
            legendFormat = "{{device}} RX";
          })
          (mkTarget {
            refId = "B";
            expr = ''rate(node_network_transmit_bytes_total{${hostSel},device!="lo"}[$__rate_interval]) * 8'';
            legendFormat = "{{device}} TX";
          })
        ];
      })
      (mkRow {
        id = 14;
        title = "Storage Overview";
        y = 14;
      })
      (mkTimeseries {
        id = 15;
        title = "Disk Throughput (HDD vs SSD)";
        x = 0;
        y = 15;
        w = 8;
        h = 8;
        unit = "Bps";
        axisLabel = "Write (-) / Read (+)";
        overrides = [ (negativeYOverride "B") ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''rate(node_disk_read_bytes_total{${hostSel},device=~"sd[a-z]+|nvme[0-9]+n[0-9]+"}[$__rate_interval]) * on(instance,device) group_left(model,rotational) node_disk_info{${hostSel}}'';
            legendFormat = "{{device}} ({{model}}) R";
          })
          (mkTarget {
            refId = "B";
            expr = ''rate(node_disk_written_bytes_total{${hostSel},device=~"sd[a-z]+|nvme[0-9]+n[0-9]+"}[$__rate_interval]) * on(instance,device) group_left(model,rotational) node_disk_info{${hostSel}}'';
            legendFormat = "{{device}} ({{model}}) W";
          })
        ];
      })
      (mkTimeseries {
        id = 16;
        title = "Disk IOPS (HDD vs SSD)";
        x = 8;
        y = 15;
        w = 8;
        h = 8;
        unit = "iops";
        axisLabel = "Write (-) / Read (+)";
        overrides = [ (negativeYOverride "B") ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''rate(node_disk_reads_completed_total{${hostSel},device=~"sd[a-z]+|nvme[0-9]+n[0-9]+"}[$__rate_interval])'';
            legendFormat = "{{device}} R";
          })
          (mkTarget {
            refId = "B";
            expr = ''rate(node_disk_writes_completed_total{${hostSel},device=~"sd[a-z]+|nvme[0-9]+n[0-9]+"}[$__rate_interval])'';
            legendFormat = "{{device}} W";
          })
        ];
      })
      (mkBarGauge {
        id = 17;
        title = "Disk Space Used (Real Storage)";
        x = 16;
        y = 15;
        w = 8;
        h = 8;
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''(1 - (node_filesystem_avail_bytes{${hostSel},mountpoint=~"/|/boot"} / node_filesystem_size_bytes{${hostSel},mountpoint=~"/|/boot"})) * 100'';
            legendFormat = "{{mountpoint}}";
            instant = true;
          })
          (mkTarget {
            refId = "B";
            expr = "(zfs_pool_allocated_bytes{${hostSel}} / zfs_pool_size_bytes{${hostSel}}) * 100";
            legendFormat = "zfs:{{pool}}";
            instant = true;
          })
        ];
      })
      (mkRow {
        id = 18;
        title = "Uptime & Availability";
        y = 23;
      })
      (mkStat {
        id = 19;
        title = "Current Uptime";
        expr = "time() - node_boot_time_seconds{${hostSel}}";
        x = 0;
        y = 24;
        w = 6;
        h = 4;
        unit = "dtdurations";
        thresholds = [
          {
            color = "orange";
            value = null;
          }
          {
            color = "green";
            value = 3600;
          }
        ];
      })
      (mkStat {
        id = 20;
        title = "Last Boot";
        expr = "node_boot_time_seconds{${hostSel}} * 1000";
        x = 6;
        y = 24;
        w = 6;
        h = 4;
        unit = "dateTimeAsLocal";
      })
      (mkStat {
        id = 21;
        title = "Reboots (Range)";
        expr = "changes(node_boot_time_seconds{${hostSel}}[$__range])";
        x = 12;
        y = 24;
        w = 6;
        h = 4;
        unit = "short";
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "blue";
            value = 1;
          }
          {
            color = "orange";
            value = 3;
          }
        ];
      })
      (mkStat {
        id = 22;
        title = "Powered On (Range)";
        expr = ''clamp_max(sum_over_time(up{job="node",${hostSel}}[$__range]) * 15 / $__range_s * 100, 100)'';
        x = 18;
        y = 24;
        w = 6;
        h = 4;
        unit = "percent";
        thresholds = [
          {
            color = "red";
            value = null;
          }
          {
            color = "orange";
            value = 95;
          }
          {
            color = "green";
            value = 99;
          }
        ];
      })
      (mkTimeseries {
        id = 23;
        title = "Uptime Over Time";
        x = 0;
        y = 28;
        w = 12;
        h = 8;
        unit = "dtdurations";
        min = 0;
        spanNulls = false;
        targets = [
          (mkTarget {
            expr = "time() - node_boot_time_seconds{${hostSel}}";
            legendFormat = "Uptime";
          })
        ];
      })
      (mkStateTimeline {
        id = 24;
        title = "Powered-On Timeline";
        x = 12;
        y = 28;
        w = 12;
        h = 8;
        mappings = nodeOnlineMappings;
        thresholds = [
          {
            color = "orange";
            value = null;
          }
          {
            color = "green";
            value = 1;
          }
        ];
        targets = [
          (mkTarget {
            expr = ''up{job="node",${hostSel}}'';
            legendFormat = "Node";
          })
        ];
      })
    ];
  };

  "alerts.json" = mkDashboard {
    uid = "alerts";
    title = "Alerts";
    tags = [
      "infrastructure"
      "alerts"
    ];
    panels = [
      (mkStat {
        id = 1;
        title = "Firing Alerts";
        expr = ''count(ALERTS{alertstate="firing"}) or vector(0)'';
        x = 0;
        y = 0;
        w = 4;
        h = 4;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "red";
            value = 1;
          }
        ];
      })
      (mkStat {
        id = 2;
        title = "Critical Firing";
        expr = ''count(ALERTS{alertstate="firing",severity="critical"}) or vector(0)'';
        x = 4;
        y = 0;
        w = 4;
        h = 4;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "red";
            value = 1;
          }
        ];
      })
      (mkStat {
        id = 3;
        title = "Warning Firing";
        expr = ''count(ALERTS{alertstate="firing",severity="warning"}) or vector(0)'';
        x = 8;
        y = 0;
        w = 4;
        h = 4;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 1;
          }
        ];
      })
      (mkStat {
        id = 4;
        title = "Pending Alerts";
        expr = ''count(ALERTS{alertstate="pending"}) or vector(0)'';
        x = 12;
        y = 0;
        w = 4;
        h = 4;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 1;
          }
        ];
      })
      (mkStat {
        id = 5;
        title = "Active Silences";
        expr = ''alertmanager_silences{state="active"} or vector(0)'';
        x = 16;
        y = 0;
        w = 4;
        h = 4;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "blue";
            value = 1;
          }
        ];
        links = [
          {
            title = "Manage Silences";
            url = "/alerting/silences";
          }
        ];
      })
      (mkStat {
        id = 6;
        title = "Notifications Sent (24h)";
        expr = ''round(sum(increase(alertmanager_notifications_total{integration="webhook"}[24h]))) or vector(0)'';
        x = 20;
        y = 0;
        w = 4;
        h = 4;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "blue";
            value = 1;
          }
        ];
        links = notificationsStatLinks;
      })
      (mkRow {
        id = 10;
        title = "Active & Pending Alerts";
        y = 4;
      })
      (mkAlertList {
        id = 11;
        title = "Active Alerts";
        x = 0;
        y = 5;
        w = 24;
        h = 12;
        maxItems = 50;
        showInstances = true;
        datasource = "Prometheus";
        links = ntfyPanelLinks ++ [
          {
            title = "Alerting Rules & Silences";
            url = "/alerting/list";
          }
        ];
      })
      (mkRow {
        id = 20;
        title = "Alert Evolution Over Time";
        y = 17;
      })
      (mkTimeseries {
        id = 22;
        title = "Firing & Pending Alerts Over Time";
        x = 0;
        y = 18;
        w = 12;
        h = 8;
        unit = "short";
        min = 0;
        decimals = 0;
        stacking = "normal";
        fillOpacity = 35;
        lineInterpolation = "stepAfter";
        spanNulls = false;
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''count(ALERTS{alertstate="firing",severity="critical"}) or vector(0)'';
            legendFormat = "Critical (firing)";
          })
          (mkTarget {
            refId = "B";
            expr = ''count(ALERTS{alertstate="firing",severity="warning"}) or vector(0)'';
            legendFormat = "Warning (firing)";
          })
          (mkTarget {
            refId = "C";
            expr = ''count(ALERTS{alertstate="pending"}) or vector(0)'';
            legendFormat = "Pending";
          })
        ];
        overrides = [
          (fieldOverride "Critical (firing)" [
            (prop "color" {
              mode = "fixed";
              fixedColor = "red";
            })
          ])
          (fieldOverride "Warning (firing)" [
            (prop "color" {
              mode = "fixed";
              fixedColor = "orange";
            })
          ])
          (fieldOverride "Pending" [
            (prop "color" {
              mode = "fixed";
              fixedColor = "yellow";
            })
          ])
        ];
      })
      (mkTimeseries {
        id = 23;
        title = "Alertmanager Notifications Over Time";
        x = 12;
        y = 18;
        w = 12;
        h = 8;
        unit = "short";
        min = 0;
        decimals = 0;
        drawStyle = "bars";
        fillOpacity = 75;
        spanNulls = false;
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''round(sum(increase(alertmanager_notifications_total{integration="webhook"}[$__rate_interval]))) or vector(0)'';
            legendFormat = "Sent (ntfy webhook)";
          })
          (mkTarget {
            refId = "B";
            expr = ''round(sum(increase(alertmanager_notifications_failed_total{integration="webhook"}[$__rate_interval]))) or vector(0)'';
            legendFormat = "Failed (ntfy webhook)";
          })
        ];
        overrides = [
          (fieldOverride "Sent (ntfy webhook)" [
            (prop "color" {
              mode = "fixed";
              fixedColor = "blue";
            })
          ])
          (fieldOverride "Failed (ntfy webhook)" [
            (prop "color" {
              mode = "fixed";
              fixedColor = "red";
            })
          ])
        ];
      })
      (mkRow {
        id = 30;
        title = "Alert History & Details (Selected Time Range)";
        y = 26;
      })
      (mkTable {
        id = 31;
        title = "Alerts Fired in Time Range";
        x = 0;
        y = 27;
        w = 24;
        h = 10;
        noValue = "No alerts fired in selected time range";
        sortBy = [
          {
            displayName = "Last Seen Firing";
            desc = true;
          }
        ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''(max without (alertstate) (ALERTS{alertstate="firing"}) * 2) or max without (alertstate) (ALERTS{alertstate="pending"}) or (max without (alertstate) (max_over_time(ALERTS{alertstate="firing"}[$__range])) * 0)'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = ''(last_over_time(ALERTS_FOR_STATE[$__range]) * 1000) and ((max without (alertstate) (ALERTS{alertstate=~"firing|pending"})) or max without (alertstate) (max_over_time(ALERTS{alertstate="firing"}[$__range])))'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "C";
            expr = ''max without (alertstate) (max_over_time(timestamp(max_over_time(ALERTS{alertstate="firing"}[$__rate_interval]))[$__range:$__interval])) * 1000'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "D";
            expr = ''max without (alertstate) (count_over_time(ALERTS{alertstate="firing"}[$__range])) * 15'';
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
                __name__ = true;
                job = true;
              };
              indexByName = {
                "Value #A" = 0;
                alertname = 1;
                severity = 2;
                "Value #B" = 3;
                "Value #C" = 4;
                "Value #D" = 5;
              };
              renameByName = {
                alertname = "Alert";
                severity = "Severity";
                instance = "Host";
                name = "Unit";
                pool = "Pool";
                device = "Device";
                mountpoint = "Mountpoint";
                "Value #A" = "Status";
                "Value #B" = "Last Started";
                "Value #C" = "Last Seen Firing";
                "Value #D" = "Firing Duration";
              };
            };
          }
        ];
        overrides = [
          (fieldOverride "Status" [
            (prop "mappings" alertStateMappings)
            (prop "custom.cellOptions" {
              type = "color-background";
              mode = "basic";
            })
          ])
          (fieldOverride "Severity" [
            (prop "mappings" alertSeverityMappings)
            (prop "custom.cellOptions" {
              type = "color-text";
            })
          ])
          (fieldOverride "Last Started" [ (prop "unit" "dateTimeAsLocal") ])
          (fieldOverride "Last Seen Firing" [ (prop "unit" "dateTimeAsLocal") ])
          (fieldOverride "Firing Duration" [ (prop "unit" "dtdurations") ])
        ];
      })
      (mkRow {
        id = 40;
        title = "Alert Timeline";
        y = 37;
      })
      (mkStateTimeline {
        id = 21;
        title = "Alert State Timeline";
        x = 0;
        y = 38;
        w = 24;
        h = 10;
        noValue = "No alerts in selected time range";
        mappings = alertTimelineMappings;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 1;
          }
          {
            color = "red";
            value = 2;
          }
        ];
        targets = [
          (mkTarget {
            expr = ''(max without (alertstate, instance, job, severity, chip_name, actionability) (max_over_time(ALERTS{alertstate="firing"}[$__rate_interval])) * 2) or max without (alertstate, instance, job, severity, chip_name, actionability) (max_over_time(ALERTS{alertstate="pending"}[$__rate_interval]))'';
            legendFormat = "";
          })
        ];
        transformations = [
          {
            id = "renameByRegex";
            options = {
              regex = ''^\{alertname="([^"]+)",\s*[^=]+="([^"]+)",\s*[^=]+="([^"]+)".*\}$'';
              renamePattern = "$1: $2 / $3";
            };
          }
          {
            id = "renameByRegex";
            options = {
              regex = ''^\{alertname="([^"]+)",\s*[^=]+="([^"]+)".*\}$'';
              renamePattern = "$1: $2";
            };
          }
          {
            id = "renameByRegex";
            options = {
              regex = ''^\{alertname="([^"]+)"\}$'';
              renamePattern = "$1";
            };
          }
        ];
      })
    ];
  };

  "systemd.json" = mkDashboard {
    uid = "systemd";
    title = "Systemd";
    panels = [
      (mkStat {
        id = 1;
        title = "System State";
        expr = "node_systemd_system_running{${hostSel}}";
        x = 0;
        y = 0;
        w = 6;
        h = 4;
        mappings = systemdSystemRunningMappings;
        thresholds = [
          {
            color = "red";
            value = null;
          }
          {
            color = "green";
            value = 1;
          }
        ];
      })
      (mkStat {
        id = 2;
        title = "Failed Units";
        expr = ''count(max by (instance, name) ((max_over_time(node_systemd_unit_state{${hostSel},state="failed"}[2m]) == 1) or on(instance, name) (systemd_unit_failed{${hostSel}} == 1))) or vector(0)'';
        x = 6;
        y = 0;
        w = 6;
        h = 4;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "red";
            value = 1;
          }
        ];
      })
      (mkStat {
        id = 3;
        title = "Active Units";
        expr = ''node_systemd_units{${hostSel},state="active"}'';
        x = 12;
        y = 0;
        w = 6;
        h = 4;
      })
      (mkStat {
        id = 4;
        title = "Activating / Deactivating";
        expr = ''(node_systemd_units{${hostSel},state="activating"} or vector(0)) + (node_systemd_units{${hostSel},state="deactivating"} or vector(0))'';
        x = 18;
        y = 0;
        w = 6;
        h = 4;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 1;
          }
        ];
      })
      (mkTable {
        id = 5;
        title = "Failed Systemd Units";
        x = 0;
        y = 4;
        w = 24;
        h = 5;
        noValue = "No failed systemd units";
        links = lib.optional (grafitoUrl != null) {
          title = "Open Grafito Logs";
          url = grafitoUrl;
          targetBlank = true;
        };
        overrides = grafitoUnitLinkOverride "Unit" "-24h";
        targets = [
          (mkTarget {
            expr = ''max by (instance, name) ((max_over_time(node_systemd_unit_state{${hostSel},state="failed"}[2m]) == 1) or on(instance, name) (systemd_unit_failed{${hostSel}} == 1))'';
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
                __name__ = true;
                Value = true;
              };
              renameByName = {
                name = "Unit";
                instance = "Host";
              };
            };
          }
        ];
      })
      (mkTimeseries {
        id = 6;
        title = "Failed Units Over Time";
        x = 0;
        y = 9;
        w = 12;
        h = 7;
        unit = "short";
        min = 0;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "systemd_unit_failed_count{${hostSel}}";
            legendFormat = "Failed (tracked)";
          })
          (mkTarget {
            refId = "B";
            expr = ''node_systemd_units{${hostSel},state="failed"}'';
            legendFormat = "Failed (systemd raw)";
          })
        ];
      })
      (mkTimeseries {
        id = 7;
        title = "Systemd Units by State";
        x = 12;
        y = 9;
        w = 12;
        h = 7;
        unit = "short";
        min = 0;
        targets = [
          (mkTarget {
            expr = "node_systemd_units{${hostSel}}";
            legendFormat = "{{state}}";
          })
        ];
      })
      (mkRow {
        id = 10;
        title = "Per-Service Resources (cgroup v2 & systemd)";
        y = 16;
      })
      (mkTimeseries {
        id = 11;
        title = "Top 12 Services — CPU Usage";
        x = 0;
        y = 17;
        w = 12;
        h = 8;
        unit = "percent";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''topk(12, sum by (unit) (rate(container_cpu_usage_seconds_total{${hostSel},unit!=""}[$__rate_interval])) * 100)'';
            legendFormat = "{{unit}}";
          })
        ];
      })
      (mkTimeseries {
        id = 12;
        title = "Top 12 Services — Memory (Working Set)";
        description = "cgroup v2 working set memory per systemd service (includes cadvisor.service itself). Reflects active RAM and file cache closest to OOM pressure.";
        x = 12;
        y = 17;
        w = 12;
        h = 8;
        unit = "bytes";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''topk(12, sum by (unit) (container_memory_working_set_bytes{${hostSel},unit!=""}))'';
            legendFormat = "{{unit}}";
          })
        ];
      })
      (mkTimeseries {
        id = 13;
        title = "Top 12 Services — Disk Write (cgroup v2)";
        description = "Block-layer writes from cgroup v2 io.stat (no PID-1 reaping spikes). Accurate on ext4/NVMe; async OpenZFS writes flush via kernel txg_sync threads and report 0 here (use Processes & Disk I/O for ZFS writes).";
        x = 0;
        y = 25;
        w = 12;
        h = 8;
        unit = "Bps";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''topk(12, sum by (unit) (rate(container_fs_writes_bytes_total{${hostSel},unit!=""}[$__rate_interval])))'';
            legendFormat = "{{unit}}";
          })
        ];
      })
      (mkTimeseries {
        id = 14;
        title = "Top 12 Services — Disk Read (cgroup v2)";
        description = "Block-layer reads from cgroup v2 io.stat (no PID-1 reaping spikes). Tracks both ext4/NVMe and synchronous OpenZFS reads accurately.";
        x = 12;
        y = 25;
        w = 12;
        h = 8;
        unit = "Bps";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''topk(12, sum by (unit) (rate(container_fs_reads_bytes_total{${hostSel},unit!=""}[$__rate_interval])))'';
            legendFormat = "{{unit}}";
          })
        ];
      })
      (mkTimeseries {
        id = 15;
        title = "Top 12 Services — Network RX";
        x = 0;
        y = 33;
        w = 12;
        h = 8;
        unit = "Bps";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''topk(12, rate(systemd_service_ip_ingress_bytes{${hostSel},name=~".+\\.service"}[$__rate_interval]))'';
            legendFormat = "{{name}}";
          })
        ];
      })
      (mkTimeseries {
        id = 16;
        title = "Top 12 Services — Network TX";
        x = 12;
        y = 33;
        w = 12;
        h = 8;
        unit = "Bps";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''topk(12, rate(systemd_service_ip_egress_bytes{${hostSel},name=~".+\\.service"}[$__rate_interval]))'';
            legendFormat = "{{name}}";
          })
        ];
      })
      (mkTimeseries {
        id = 17;
        title = "Top 12 Services — I/O Pressure (PSI Wait)";
        description = "Percentage of time at least one task in the service waited on disk I/O (cgroup v2 io.pressure 'some'). Highlights I/O stalls even on ZFS.";
        x = 0;
        y = 41;
        w = 12;
        h = 8;
        unit = "percent";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''topk(12, sum by (unit) (rate(container_pressure_io_waiting_seconds_total{${hostSel},unit!=""}[$__rate_interval])) * 100)'';
            legendFormat = "{{unit}}";
          })
        ];
      })
      (mkTimeseries {
        id = 18;
        title = "Service Restarts (24h)";
        description = "Services with systemd Restart= triggers over a rolling 24h window (from systemd_exporter). Empty when no services are crash-looping or auto-restarting.";
        x = 12;
        y = 41;
        w = 12;
        h = 8;
        unit = "short";
        min = 0;
        drawStyle = "bars";
        fillOpacity = 70;
        targets = [
          (mkTarget {
            expr = ''topk(12, increase(systemd_service_restart_total{${hostSel},name=~".+\\.service"}[24h]) > 0)'';
            legendFormat = "{{name}}";
          })
        ];
      })
      (mkTable {
        id = 19;
        title = "Per-Service Resource Snapshot";
        x = 0;
        y = 49;
        w = 24;
        h = 10;
        sortBy = [
          {
            displayName = "Memory";
            desc = true;
          }
        ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''sum by (unit) (rate(container_cpu_usage_seconds_total{${hostSel},unit!=""}[1m])) * 100'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = ''sum by (unit) (container_memory_working_set_bytes{${hostSel},unit!=""})'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "C";
            expr = ''sum by (unit) (container_memory_swap{${hostSel},unit!=""})'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "D";
            expr = ''sum by (unit) (rate(container_fs_writes_bytes_total{${hostSel},unit!=""}[1m]))'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "E";
            expr = ''sum by (unit) (rate(container_fs_reads_bytes_total{${hostSel},unit!=""}[1m]))'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "F";
            expr = ''sum by (unit) (label_replace(rate(systemd_service_ip_ingress_bytes{${hostSel},name=~".+\\.service"}[1m]), "unit", "$1", "name", "(.*)"))'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "G";
            expr = ''sum by (unit) (label_replace(rate(systemd_service_ip_egress_bytes{${hostSel},name=~".+\\.service"}[1m]), "unit", "$1", "name", "(.*)"))'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "H";
            expr = ''sum by (unit) (label_replace(systemd_service_restart_total{${hostSel},name=~".+\\.service"}, "unit", "$1", "name", "(.*)"))'';
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
              };
              renameByName = {
                unit = "Service";
                "Value #A" = "CPU %";
                "Value #B" = "Memory";
                "Value #C" = "Swap";
                "Value #D" = "Disk Write/s";
                "Value #E" = "Disk Read/s";
                "Value #F" = "Net RX/s";
                "Value #G" = "Net TX/s";
                "Value #H" = "Restarts";
              };
            };
          }
        ];
        overrides = [
          (fieldOverride "CPU %" [ (prop "unit" "percent") ])
          (fieldOverride "Memory" [ (prop "unit" "bytes") ])
          (fieldOverride "Swap" [ (prop "unit" "bytes") ])
          (fieldOverride "Disk Write/s" [ (prop "unit" "Bps") ])
          (fieldOverride "Disk Read/s" [ (prop "unit" "Bps") ])
          (fieldOverride "Net RX/s" [ (prop "unit" "Bps") ])
          (fieldOverride "Net TX/s" [ (prop "unit" "Bps") ])
          (fieldOverride "Restarts" [ (prop "unit" "short") ])
        ]
        ++ grafitoUnitLinkOverride "Service" "-6h";
      })
      (mkRow {
        id = 20;
        title = "Systemd Timers";
        y = 59;
      })
      (mkTable {
        id = 21;
        title = "Scheduled Timers Overview";
        x = 0;
        y = 60;
        w = 24;
        h = 10;
        noValue = "No timers reported";
        links = lib.optional (grafitoUrl != null) {
          title = "Open Grafito Logs";
          url = grafitoUrl;
          targetBlank = true;
        };
        sortBy = [
          {
            displayName = "Next Run";
            desc = false;
          }
        ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = "min by (instance, timer, unit) (systemd_timer_unit_healthy{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = "max by (instance, timer, unit) (systemd_timer_last_trigger_timestamp_seconds{${hostSel}} > 0) * 1000";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "C";
            expr = "max by (instance, timer, unit) (systemd_timer_next_elapse_timestamp_seconds{${hostSel}} > 0) * 1000";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "D";
            expr = "max by (instance, timer, unit) (systemd_timer_last_duration_seconds{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "E";
            expr = "max by (instance, timer, unit) (systemd_timer_running_duration_seconds{${hostSel}})";
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
              };
              indexByName = {
                instance = 0;
                timer = 1;
                unit = 2;
                "Value #A" = 3;
                "Value #E" = 4;
                "Value #B" = 5;
                "Value #D" = 6;
                "Value #C" = 7;
              };
              renameByName = {
                instance = "Host";
                timer = "Timer";
                unit = "Target Service";
                "Value #A" = "Status";
                "Value #B" = "Last Run";
                "Value #C" = "Next Run";
                "Value #D" = "Last Duration";
                "Value #E" = "Running For";
              };
            };
          }
        ];
        overrides = [
          (fieldOverride "Status" [
            (prop "custom.cellOptions" { type = "color-background"; })
            (prop "mappings" [
              {
                type = "value";
                options = {
                  "1" = {
                    text = "Healthy";
                    color = "green";
                    index = 0;
                  };
                  "0" = {
                    text = "Failed";
                    color = "red";
                    index = 1;
                  };
                  "2" = {
                    text = "Inactive";
                    color = "text";
                    index = 2;
                  };
                  "3" = {
                    text = "Running";
                    color = "blue";
                    index = 3;
                  };
                  "4" = {
                    text = "Retrying";
                    color = "orange";
                    index = 4;
                  };
                };
              }
            ])
          ])
          (fieldOverride "Last Run" [ (prop "unit" "dateTimeFromNow") ])
          (fieldOverride "Next Run" [ (prop "unit" "dateTimeFromNow") ])
          (fieldOverride "Last Duration" [ (prop "unit" "dtdurations") ])
          (fieldOverride "Running For" [ (prop "unit" "dtdurations") ])
        ]
        ++ grafitoUnitLinkOverride "Target Service" "-24h";
      })
      (mkTimeseries {
        id = 22;
        title = "Timer Run Duration Trend";
        description = "Last completed execution duration per timer target service over time (step-after line; preserved while a new run is in progress).";
        x = 0;
        y = 70;
        w = 12;
        h = 8;
        unit = "dtdurations";
        min = 0;
        lineInterpolation = "stepAfter";
        targets = [
          (mkTarget {
            expr = "max by (instance, unit) (systemd_timer_last_duration_seconds{${hostSel}})";
            legendFormat = "{{unit}}";
          })
        ];
      })
      (mkTimeseries {
        id = 23;
        title = "Timer Runs Started Over Time";
        description = "Discrete timer trigger events over the selected time range (shows when each scheduled timer fired).";
        x = 12;
        y = 70;
        w = 12;
        h = 8;
        unit = "short";
        min = 0;
        decimals = 0;
        drawStyle = "bars";
        fillOpacity = 80;
        spanNulls = false;
        targets = [
          (mkTarget {
            expr = "(max by (instance, unit) (systemd_timer_last_trigger_timestamp_seconds{${hostSel}}) > bool max by (instance, unit) (systemd_timer_last_trigger_timestamp_seconds{${hostSel}} offset $__interval)) == 1";
            legendFormat = "{{unit}}";
          })
        ];
      })
    ];
  };

  "processes.json" = mkDashboard {
    uid = "processes";
    title = "Processes & Disk I/O";
    panels = [
      (mkTimeseries {
        id = 1;
        title = "Top 12 Processes — Disk Write";
        description = ''Excludes groupname="systemd" (PID 1) because Linux wait_task_zombie() rolls every exited service's lifetime /proc/<pid>/io into PID 1 on reap, causing huge synthetic spikes whenever a long-running daemon restarts. Real journal writes appear separately under systemd-journal.'';
        x = 0;
        y = 0;
        w = 12;
        h = 8;
        unit = "Bps";
        targets = [
          (mkTarget {
            expr = ''topk(12, rate(namedprocess_namegroup_write_bytes_total{${hostSel},groupname!="systemd"}[$__rate_interval]))'';
            legendFormat = "{{groupname}}";
          })
        ];
      })
      (mkTimeseries {
        id = 2;
        title = "Top 12 Processes — Disk Read";
        description = ''Excludes groupname="systemd" (PID 1) because Linux wait_task_zombie() rolls every exited service's lifetime /proc/<pid>/io into PID 1 on reap, causing huge synthetic spikes whenever a long-running daemon restarts.'';
        x = 12;
        y = 0;
        w = 12;
        h = 8;
        unit = "Bps";
        targets = [
          (mkTarget {
            expr = ''topk(12, rate(namedprocess_namegroup_read_bytes_total{${hostSel},groupname!="systemd"}[$__rate_interval]))'';
            legendFormat = "{{groupname}}";
          })
        ];
      })
      (mkTimeseries {
        id = 3;
        title = "Top 12 Processes — CPU Usage";
        x = 0;
        y = 8;
        w = 12;
        h = 8;
        unit = "percent";
        targets = [
          (mkTarget {
            expr = "topk(12, sum by (groupname) (rate(namedprocess_namegroup_cpu_seconds_total{${hostSel}}[$__rate_interval])) * 100)";
            legendFormat = "{{groupname}}";
          })
        ];
      })
      (mkTimeseries {
        id = 4;
        title = "Top 12 Processes — Memory (RSS)";
        x = 12;
        y = 8;
        w = 12;
        h = 8;
        unit = "bytes";
        targets = [
          (mkTarget {
            expr = ''topk(12, namedprocess_namegroup_memory_bytes{${hostSel},memtype="resident"})'';
            legendFormat = "{{groupname}}";
          })
        ];
      })
      (mkTimeseries {
        id = 6;
        title = "Top 12 Processes — Open File Descriptors";
        x = 0;
        y = 16;
        w = 24;
        h = 8;
        unit = "short";
        min = 0;
        decimals = 0;
        targets = [
          (mkTarget {
            expr = "topk(12, namedprocess_namegroup_open_filedesc{${hostSel}})";
            legendFormat = "{{groupname}}";
          })
        ];
      })
      (mkTable {
        id = 5;
        title = "Top Processes (Current Snapshot)";
        x = 0;
        y = 24;
        w = 24;
        h = 10;
        sortBy = [
          {
            displayName = "RAM (RSS)";
            desc = true;
          }
        ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''sum by (groupname) (rate(namedprocess_namegroup_write_bytes_total{${hostSel},groupname!="systemd"}[1m]))'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = ''sum by (groupname) (rate(namedprocess_namegroup_read_bytes_total{${hostSel},groupname!="systemd"}[1m]))'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "C";
            expr = "sum by (groupname) (rate(namedprocess_namegroup_cpu_seconds_total{${hostSel}}[1m])) * 100";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "D";
            expr = ''sum by (groupname) (namedprocess_namegroup_memory_bytes{${hostSel},memtype="resident"})'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "E";
            expr = "sum by (groupname) (namedprocess_namegroup_num_procs{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "F";
            expr = "sum by (groupname) (namedprocess_namegroup_open_filedesc{${hostSel}})";
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
              };
              renameByName = {
                groupname = "Process";
                "Value #A" = "Write/s";
                "Value #B" = "Read/s";
                "Value #C" = "CPU %";
                "Value #D" = "RAM (RSS)";
                "Value #E" = "Procs";
                "Value #F" = "Open FDs";
              };
            };
          }
        ];
        overrides = [
          (fieldOverride "Write/s" [ (prop "unit" "Bps") ])
          (fieldOverride "Read/s" [ (prop "unit" "Bps") ])
          (fieldOverride "CPU %" [ (prop "unit" "percent") ])
          (fieldOverride "RAM (RSS)" [ (prop "unit" "bytes") ])
          (fieldOverride "Procs" [ (prop "decimals" 0) ])
          (fieldOverride "Open FDs" [ (prop "decimals" 0) ])
        ];
      })
    ];
  };

  "hardware.json" = mkDashboard {
    uid = "hardware";
    title = "Temperatures & AMD GPU";
    panels = [
      (mkRow {
        id = 1;
        title = "Temperatures";
        y = 0;
      })
      (mkTimeseries {
        id = 2;
        title = "CPU Temperatures";
        x = 0;
        y = 1;
        w = 8;
        h = 8;
        unit = "celsius";
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''node_hwmon_temp_celsius{${hostSel},chip=~".*coretemp.*"} * on(instance,chip,sensor) group_left(label) node_hwmon_sensor_label{${hostSel},label=~"Package.*"}'';
            legendFormat = "Package";
          })
          (mkTarget {
            refId = "B";
            expr = ''avg(node_hwmon_temp_celsius{${hostSel},chip=~".*coretemp.*"} * on(instance,chip,sensor) group_left(label) node_hwmon_sensor_label{${hostSel},label=~"Core.*"})'';
            legendFormat = "Core Avg";
          })
        ];
      })
      (mkTimeseries {
        id = 3;
        title = "AMD GPU Temperatures";
        x = 8;
        y = 1;
        w = 8;
        h = 8;
        unit = "celsius";
        targets = [
          (mkTarget {
            expr = ''node_hwmon_temp_celsius{${hostSel}} * on(instance,chip) group_left(chip_name) node_hwmon_chip_names{${hostSel},chip_name="amdgpu"} * on(instance,chip,sensor) group_left(label) node_hwmon_sensor_label{${hostSel}}'';
            legendFormat = "GPU {{label}}";
          })
        ];
      })
      (mkTimeseries {
        id = 4;
        title = "Disk Temperatures (NVMe & SATA)";
        x = 16;
        y = 1;
        w = 8;
        h = 8;
        unit = "celsius";
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''node_hwmon_temp_celsius{${hostSel}} * on(instance,chip) group_left(chip_name) node_hwmon_chip_names{${hostSel},chip_name="nvme"} * on(instance,chip,sensor) group_left(label) node_hwmon_sensor_label{${hostSel}}'';
            legendFormat = "{{chip}} {{label}}";
          })
          (mkTarget {
            refId = "B";
            expr = ''smartctl_device_temperature{${hostSel},temperature_type="current"}'';
            legendFormat = "smart:{{device}}";
          })
        ];
      })
      (mkRow {
        id = 5;
        title = "AMD GPU (nvtop-style)";
        y = 9;
      })
      (mkTimeseries {
        id = 6;
        title = "GPU Busy %";
        description = "GFX/Compute engine busy % (node_exporter) alongside Memory Controller and VCN video engine busy % (amdgpu-extra). Sustained high GPU Busy % with near-zero Memory and VCN Busy % indicates an idle-stuck ROCm/MES hardware queue rather than real compute or video transcoding.";
        x = 0;
        y = 10;
        w = 12;
        h = 8;
        unit = "percent";
        min = 0;
        max = 100;
        fillOpacity = 25;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "node_drm_gpu_busy_percent{${hostSel}}";
            legendFormat = "{{card}} GPU";
          })
          (mkTarget {
            refId = "B";
            expr = "amdgpu_memory_busy_percent{${hostSel}}";
            legendFormat = "{{card}} Memory";
          })
          (mkTarget {
            refId = "C";
            expr = "amdgpu_vcn_busy_percent{${hostSel}}";
            legendFormat = "{{card}} VCN (Video)";
          })
        ];
      })
      (mkTimeseries {
        id = 7;
        title = "GPU VRAM & GTT Usage";
        description = "Dedicated VRAM used vs. total capacity (dashed reference line), ROCm/KFD compute VRAM subset (e.g. Ollama), and GTT (host RAM mapped into the GPU when VRAM overflows).";
        x = 12;
        y = 10;
        w = 12;
        h = 8;
        unit = "bytes";
        min = 0;
        fillOpacity = 25;
        overrides = [ (capacityLineOverride "B") ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = "node_drm_memory_vram_used_bytes{${hostSel}}";
            legendFormat = "{{card}} VRAM Used";
          })
          (mkTarget {
            refId = "B";
            expr = "node_drm_memory_vram_size_bytes{${hostSel}}";
            legendFormat = "{{card}} VRAM Total";
          })
          (mkTarget {
            refId = "C";
            expr = "amdgpu_kfd_vram_used_bytes{${hostSel}}";
            legendFormat = "ROCm/KFD VRAM";
          })
          (mkTarget {
            refId = "D";
            expr = "node_drm_memory_gtt_used_bytes{${hostSel}}";
            legendFormat = "{{card}} GTT Used (Host RAM)";
          })
        ];
      })
      (mkTimeseries {
        id = 8;
        title = "GPU Power (PPT)";
        x = 0;
        y = 18;
        w = 6;
        h = 7;
        unit = "watt";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''node_hwmon_power_average_watt{${hostSel}} * on(instance,chip) group_left(chip_name) node_hwmon_chip_names{${hostSel},chip_name="amdgpu"}'';
            legendFormat = "PPT";
          })
        ];
      })
      (mkTimeseries {
        id = 9;
        title = "All Fan Speeds";
        description = "Modern AMD GPUs use Zero-RPM fan stop and report 0 RPM at idle until ~55–60°C under sustained load.";
        x = 6;
        y = 18;
        w = 6;
        h = 7;
        unit = "rotrpm";
        min = 0;
        targets = [
          (mkTarget {
            expr = "node_hwmon_fan_rpm{${hostSel}} * on(instance,chip) group_left(chip_name) node_hwmon_chip_names{${hostSel}}";
            legendFormat = "{{chip_name}} {{sensor}}";
          })
        ];
      })
      (mkTimeseries {
        id = 10;
        title = "GPU Clocks";
        x = 12;
        y = 18;
        w = 6;
        h = 7;
        unit = "rotmhz";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''node_hwmon_freq_freq_mhz{${hostSel}} * on(instance,chip) group_left(chip_name) node_hwmon_chip_names{${hostSel},chip_name="amdgpu"}'';
            legendFormat = "{{sensor}}";
          })
        ];
      })
      (mkTimeseries {
        id = 11;
        title = "GPU Voltage";
        x = 18;
        y = 18;
        w = 6;
        h = 7;
        unit = "volt";
        min = 0;
        targets = [
          (mkTarget {
            expr = ''node_hwmon_in_volts{${hostSel}} * on(instance,chip) group_left(chip_name) node_hwmon_chip_names{${hostSel},chip_name="amdgpu"} * on(instance,chip,sensor) group_left(label) node_hwmon_sensor_label{${hostSel}}'';
            legendFormat = "{{label}}";
          })
        ];
      })
      (mkTimeseries {
        id = 12;
        title = "ROCm / KFD Compute Processes & Hardware Queues";
        description = "Active ROCm/KFD processes (e.g. Ollama llama-server runners) and their open hardware queues under /sys/class/kfd/kfd/proc/. Multiple concurrent processes or excessive hardware queues can trigger RDNA 3 MES idle-busy hangs.";
        x = 0;
        y = 25;
        w = 24;
        h = 6;
        unit = "short";
        min = 0;
        decimals = 0;
        fillOpacity = 15;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "amdgpu_kfd_processes{${hostSel}}";
            legendFormat = "KFD Processes";
          })
          (mkTarget {
            refId = "B";
            expr = "amdgpu_kfd_queues{${hostSel}}";
            legendFormat = "KFD HW Queues";
          })
        ];
      })
    ];
  };

  "zfs.json" = mkDashboard {
    uid = "zfs";
    title = "ZFS & Storage";
    panels = [
      (mkStat {
        id = 1;
        title = "Pool Health";
        expr = "max(zfs_pool_health{${hostSel}})";
        x = 0;
        y = 0;
        w = 6;
        mappings = zfsHealthMappings;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 1;
          }
          {
            color = "red";
            value = 2;
          }
        ];
      })
      (mkStat {
        id = 2;
        title = "Pool Size";
        expr = "sum(zfs_pool_size_bytes{${hostSel}})";
        x = 6;
        y = 0;
        w = 6;
        unit = "bytes";
      })
      (mkStat {
        id = 3;
        title = "Pool Free";
        expr = "sum(zfs_pool_free_bytes{${hostSel}})";
        x = 12;
        y = 0;
        w = 6;
        unit = "bytes";
      })
      (mkStat {
        id = 4;
        title = "Pool Used %";
        expr = "max((zfs_pool_allocated_bytes{${hostSel}} / zfs_pool_size_bytes{${hostSel}}) * 100)";
        x = 18;
        y = 0;
        w = 6;
        unit = "percent";
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 75;
          }
          {
            color = "red";
            value = 85;
          }
        ];
      })
      (mkTimeseries {
        id = 5;
        title = "ZFS Pool Capacity Over Time";
        x = 0;
        y = 4;
        w = 12;
        h = 8;
        unit = "bytes";
        min = 0;
        fillOpacity = 25;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "zfs_pool_allocated_bytes{${hostSel}}";
            legendFormat = "{{pool}} Allocated";
          })
          (mkTarget {
            refId = "B";
            expr = "zfs_pool_free_bytes{${hostSel}}";
            legendFormat = "{{pool}} Free";
          })
        ];
      })
      (mkTimeseries {
        id = 6;
        title = "ZFS ARC Size";
        x = 12;
        y = 4;
        w = 6;
        h = 8;
        unit = "bytes";
        min = 0;
        overrides = [ (capacityLineOverride "B") ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = "node_zfs_arc_size{${hostSel}}";
            legendFormat = "ARC Size";
          })
          (mkTarget {
            refId = "B";
            expr = "node_zfs_arc_c_max{${hostSel}}";
            legendFormat = "ARC Max";
          })
        ];
      })
      (mkTimeseries {
        id = 7;
        title = "ZFS ARC Hit Ratio";
        x = 18;
        y = 4;
        w = 6;
        h = 8;
        unit = "percent";
        min = 0;
        max = 100;
        targets = [
          (mkTarget {
            expr = "rate(node_zfs_arc_hits{${hostSel}}[$__rate_interval]) / (rate(node_zfs_arc_hits{${hostSel}}[$__rate_interval]) + rate(node_zfs_arc_misses{${hostSel}}[$__rate_interval])) * 100";
            legendFormat = "Hit Ratio";
          })
        ];
      })
      (mkTable {
        id = 8;
        title = "SMART Disk Health Summary";
        x = 0;
        y = 12;
        w = 24;
        h = 8;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "max by (device) (smartctl_device_smart_status{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = ''max by (device) (smartctl_device_temperature{${hostSel},temperature_type="current"})'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "C";
            expr = "max by (device) (smartctl_device_power_on_seconds{${hostSel}} / 86400)";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "D";
            expr = "max by (device) (smartctl_device_percentage_used{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "E";
            expr = "max by (device) (smartctl_device_available_spare{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "F";
            expr = "max by (device) (smartctl_device_critical_warning{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "G";
            expr = "max by (device) (smartctl_device_media_errors{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "H";
            expr = ''max by (device) (smartctl_device_attribute{${hostSel},attribute_name="Reallocated_Sector_Ct",attribute_value_type="raw"})'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "I";
            expr = ''max by (device) (smartctl_device_attribute{${hostSel},attribute_name="Current_Pending_Sector",attribute_value_type="raw"})'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "J";
            expr = ''max by (device) (smartctl_device_attribute{${hostSel},attribute_name="Offline_Uncorrectable",attribute_value_type="raw"})'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "K";
            expr = "max by (device) (smartctl_device_self_test_log_error_count{${hostSel}})";
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
              };
              renameByName = {
                device = "Device";
                "Value #A" = "SMART Status";
                "Value #B" = "Temp";
                "Value #C" = "Power-On (days)";
                "Value #D" = "NVMe Wear %";
                "Value #E" = "NVMe Spare %";
                "Value #F" = "NVMe Crit Warn";
                "Value #G" = "Media Errors";
                "Value #H" = "Reallocated Sectors";
                "Value #I" = "Pending Sectors";
                "Value #J" = "Offline Uncorrectable";
                "Value #K" = "Self-Test Errors";
              };
            };
          }
        ];
        overrides = [
          (fieldOverride "SMART Status" [ (prop "mappings" smartStatusMappings) ])
          (fieldOverride "Temp" [ (prop "unit" "celsius") ])
          (fieldOverride "Power-On (days)" [ (prop "decimals" 0) ])
          (fieldOverride "NVMe Wear %" [ (prop "unit" "percent") ])
          (fieldOverride "NVMe Spare %" [ (prop "unit" "percent") ])
        ];
      })
      (mkTable {
        id = 9;
        title = "ZFS Vdev Errors";
        x = 0;
        y = 20;
        w = 18;
        h = 7;
        targets = [
          (mkTarget {
            refId = "A";
            expr = ''max by (pool, vdev) (zfs_vdev_errors{${hostSel},error_type="read"})'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = ''max by (pool, vdev) (zfs_vdev_errors{${hostSel},error_type="write"})'';
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "C";
            expr = ''max by (pool, vdev) (zfs_vdev_errors{${hostSel},error_type="checksum"})'';
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
              };
              renameByName = {
                pool = "Pool";
                vdev = "Vdev";
                "Value #A" = "Read Errors";
                "Value #B" = "Write Errors";
                "Value #C" = "Checksum Errors";
              };
            };
          }
        ];
      })
      (mkStat {
        id = 10;
        title = "Last Scrub Age";
        expr = "time() - max(zfs_pool_scrub_end_timestamp_seconds{${hostSel}})";
        x = 18;
        y = 20;
        w = 6;
        h = 7;
        unit = "dtdurations";
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 2419200;
          }
          {
            color = "red";
            value = 3024000;
          }
        ];
      })
      (mkTable {
        id = 20;
        title = "ZFS Encryption & Mount Status";
        x = 0;
        y = 27;
        w = 24;
        h = 6;
        noValue = "No ZFS datasets reported";
        targets = [
          (mkTarget {
            refId = "A";
            expr = "max by (pool, dataset) (zfs_dataset_key_loaded{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = "max by (pool, dataset) (zfs_dataset_mounted{${hostSel}})";
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
              };
              renameByName = {
                pool = "Pool";
                dataset = "Dataset";
                "Value #A" = "Encryption Key";
                "Value #B" = "Mount Status";
              };
            };
          }
        ];
        overrides = [
          (fieldOverride "Encryption Key" [
            (prop "custom.cellOptions" { type = "color-background"; })
            (prop "mappings" [
              {
                type = "value";
                options = {
                  "1" = {
                    text = "Unlocked";
                    color = "green";
                    index = 0;
                  };
                  "0" = {
                    text = "Locked";
                    color = "red";
                    index = 1;
                  };
                };
              }
            ])
          ])
          (fieldOverride "Mount Status" [
            (prop "custom.cellOptions" { type = "color-background"; })
            (prop "mappings" [
              {
                type = "value";
                options = {
                  "1" = {
                    text = "Mounted";
                    color = "green";
                    index = 0;
                  };
                  "0" = {
                    text = "Unmounted";
                    color = "red";
                    index = 1;
                  };
                };
              }
            ])
          ])
        ];
      })
      (mkRow {
        id = 11;
        title = "Offsite Backups (Google Drive / Restic)";
        y = 33;
      })
      (mkStat {
        id = 12;
        title = "Last Offsite Backup Age";
        expr = "max(time() - backup_offsite_last_success_timestamp_seconds{${hostSel}})";
        x = 0;
        y = 34;
        w = 6;
        h = 5;
        unit = "dtdurations";
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 100800;
          }
          {
            color = "red";
            value = 172800;
          }
        ];
      })
      (mkStat {
        id = 13;
        title = "Last Integrity Check Age";
        expr = "max(time() - backup_offsite_last_check_timestamp_seconds{${hostSel}})";
        x = 6;
        y = 34;
        w = 6;
        h = 5;
        unit = "dtdurations";
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 691200;
          }
          {
            color = "red";
            value = 864000;
          }
        ];
      })
      (mkStat {
        id = 14;
        title = "Remote Stored Size";
        expr = "sum(backup_offsite_repo_size_bytes{${hostSel}})";
        x = 12;
        y = 34;
        w = 6;
        h = 5;
        unit = "bytes";
      })
      (mkStat {
        id = 15;
        title = "Failed Offsite Jobs";
        expr = "count((backup_offsite_last_run_success{${hostSel}} == 0) or (backup_offsite_last_check_success{${hostSel}} == 0)) or vector(0)";
        x = 18;
        y = 34;
        w = 6;
        h = 5;
        unit = "short";
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "red";
            value = 1;
          }
        ];
      })
      (mkTable {
        id = 16;
        title = "Offsite Backup Repositories";
        x = 0;
        y = 39;
        w = 24;
        h = 6;
        noValue = "No offsite backup runs recorded yet";
        targets = [
          (mkTarget {
            refId = "A";
            expr = "max by (repo) (backup_offsite_last_run_success{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = "max by (repo) (time() - backup_offsite_last_success_timestamp_seconds{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "C";
            expr = "max by (repo) (backup_offsite_last_check_success{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "D";
            expr = "max by (repo) (time() - backup_offsite_last_check_timestamp_seconds{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "E";
            expr = "max by (repo) (backup_offsite_snapshots_count{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "F";
            expr = "max by (repo) (backup_offsite_repo_size_bytes{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "G";
            expr = "max by (repo) (backup_offsite_repo_restore_size_bytes{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "H";
            expr = "max by (repo) (backup_offsite_data_added_bytes{${hostSel}})";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "I";
            expr = "max by (repo) (backup_offsite_duration_seconds{${hostSel}})";
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
              };
              renameByName = {
                repo = "Repository";
                "Value #A" = "Backup Status";
                "Value #B" = "Backup Age";
                "Value #C" = "Check Status";
                "Value #D" = "Check Age";
                "Value #E" = "Snapshots";
                "Value #F" = "Stored Size";
                "Value #G" = "Restore Size";
                "Value #H" = "Last Added";
                "Value #I" = "Last Duration";
              };
            };
          }
        ];
        overrides = [
          (fieldOverride "Backup Status" [
            (prop "custom.cellOptions" { type = "color-background"; })
            (prop "mappings" [
              {
                type = "value";
                options = {
                  "1" = {
                    text = "OK";
                    color = "green";
                    index = 0;
                  };
                  "0" = {
                    text = "Failed";
                    color = "red";
                    index = 1;
                  };
                };
              }
            ])
          ])
          (fieldOverride "Check Status" [
            (prop "custom.cellOptions" { type = "color-background"; })
            (prop "mappings" [
              {
                type = "value";
                options = {
                  "1" = {
                    text = "OK";
                    color = "green";
                    index = 0;
                  };
                  "0" = {
                    text = "Failed";
                    color = "red";
                    index = 1;
                  };
                };
              }
            ])
          ])
          (fieldOverride "Backup Age" [ (prop "unit" "dtdurations") ])
          (fieldOverride "Check Age" [ (prop "unit" "dtdurations") ])
          (fieldOverride "Snapshots" [ (prop "unit" "short") ])
          (fieldOverride "Stored Size" [ (prop "unit" "bytes") ])
          (fieldOverride "Restore Size" [ (prop "unit" "bytes") ])
          (fieldOverride "Last Added" [ (prop "unit" "bytes") ])
          (fieldOverride "Last Duration" [ (prop "unit" "dtdurations") ])
        ]
        ++ lib.optional (grafitoUrl != null) (
          fieldOverride "Repository" [
            (prop "links" [
              {
                title = "View offsite backup logs in Grafito";
                url = "${grafitoUrl}/?unit=backup-offsite-\${__value.raw}.service&since=-7d";
                targetBlank = true;
              }
            ])
          ]
        );
      })
      (mkTimeseries {
        id = 17;
        title = "Offsite Repository Size Over Time";
        x = 0;
        y = 45;
        w = 12;
        h = 7;
        unit = "bytes";
        min = 0;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "backup_offsite_repo_size_bytes{${hostSel}}";
            legendFormat = "{{repo}} (stored)";
          })
          (mkTarget {
            refId = "B";
            expr = "backup_offsite_repo_restore_size_bytes{${hostSel}}";
            legendFormat = "{{repo}} (logical)";
          })
        ];
        overrides = [ (capacityLineOverride "B") ];
      })
      (mkTimeseries {
        id = 18;
        title = "Offsite Data Added per Run";
        x = 12;
        y = 45;
        w = 12;
        h = 7;
        unit = "bytes";
        min = 0;
        drawStyle = "bars";
        fillOpacity = 70;
        targets = [
          (mkTarget {
            expr = "backup_offsite_data_added_bytes{${hostSel}}";
            legendFormat = "{{repo}}";
          })
        ];
      })
      (mkTimeseries {
        id = 19;
        title = "Offsite Backup Duration Over Time";
        x = 0;
        y = 52;
        w = 24;
        h = 7;
        unit = "dtdurations";
        min = 0;
        lineInterpolation = "stepAfter";
        targets = [
          (mkTarget {
            expr = "backup_offsite_duration_seconds{${hostSel}}";
            legendFormat = "{{repo}}";
          })
        ];
      })
    ];
  };

  "wireguard.json" = mkDashboard {
    uid = "wireguard";
    title = "WireGuard";
    panels = [
      (mkTable {
        id = 1;
        title = "WireGuard Peers";
        x = 0;
        y = 0;
        w = 24;
        h = 8;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "wireguard_latest_handshake_delay_seconds{${hostSel}}";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = "wireguard_received_bytes_total{${hostSel}}";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "C";
            expr = "wireguard_sent_bytes_total{${hostSel}}";
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
                instance = true;
                job = true;
              };
              renameByName = {
                peer_name = "Peer";
                public_key = "Public Key";
                interface = "Interface";
                allowed_ips = "Allowed IPs";
                "Value #A" = "Last Handshake";
                "Value #B" = "Total RX";
                "Value #C" = "Total TX";
              };
            };
          }
        ];
        overrides = [
          (fieldOverride "Last Handshake" [ (prop "unit" "s") ])
          (fieldOverride "Total RX" [ (prop "unit" "bytes") ])
          (fieldOverride "Total TX" [ (prop "unit" "bytes") ])
        ];
      })
      (mkTimeseries {
        id = 2;
        title = "Peer Receive Bandwidth";
        x = 0;
        y = 8;
        w = 12;
        h = 8;
        unit = "bps";
        targets = [
          (mkTarget {
            expr = "rate(wireguard_received_bytes_total{${hostSel}}[$__rate_interval]) * 8";
            legendFormat = "{{peer_name}}";
          })
        ];
      })
      (mkTimeseries {
        id = 3;
        title = "Peer Transmit Bandwidth";
        x = 12;
        y = 8;
        w = 12;
        h = 8;
        unit = "bps";
        targets = [
          (mkTarget {
            expr = "rate(wireguard_sent_bytes_total{${hostSel}}[$__rate_interval]) * 8";
            legendFormat = "{{peer_name}}";
          })
        ];
      })
    ];
  };

  "cve.json" =
    let
      codeScanningLinks = [
        {
          title = "GitHub Code Scanning";
          url = "https://github.com/vorburger/nixfiles/security/code-scanning";
          targetBlank = true;
        }
      ];
      cveScopeVar = {
        name = "cve_scope";
        label = "Scope";
        type = "custom";
        query = "userspace,kernel";
        multi = true;
        includeAll = true;
        allValue = "all";
        current = {
          selected = true;
          text = [ "userspace" ];
          value = [ "userspace" ];
        };
        options = [
          {
            selected = true;
            text = "userspace";
            value = "userspace";
          }
          {
            selected = false;
            text = "kernel";
            value = "kernel";
          }
        ];
      };
      cveSeverityVar = {
        name = "cve_severity";
        label = "Severity";
        type = "custom";
        query = "critical,high,medium,low,unknown";
        multi = true;
        includeAll = true;
        allValue = "all";
        current = {
          selected = true;
          text = [
            "critical"
            "high"
          ];
          value = [
            "critical"
            "high"
          ];
        };
        options = [
          {
            selected = true;
            text = "critical";
            value = "critical";
          }
          {
            selected = true;
            text = "high";
            value = "high";
          }
          {
            selected = false;
            text = "medium";
            value = "medium";
          }
          {
            selected = false;
            text = "low";
            value = "low";
          }
          {
            selected = false;
            text = "unknown";
            value = "unknown";
          }
        ];
      };
      cveActionabilityVar = {
        name = "cve_actionability";
        label = "Actionability";
        type = "custom";
        query = "fixable_by_lock_update,fixed_in_unstable,unfixed_upstream,unknown";
        multi = true;
        includeAll = true;
        allValue = "all";
        current = {
          selected = true;
          text = [ "All" ];
          value = [ "$__all" ];
        };
        options = [
          {
            selected = false;
            text = "fixable_by_lock_update";
            value = "fixable_by_lock_update";
          }
          {
            selected = false;
            text = "fixed_in_unstable";
            value = "fixed_in_unstable";
          }
          {
            selected = false;
            text = "unfixed_upstream";
            value = "unfixed_upstream";
          }
          {
            selected = false;
            text = "unknown";
            value = "unknown";
          }
        ];
      };
      cveTargetKindVar = {
        name = "cve_target_kind";
        label = "Target Group";
        type = "custom";
        query = "Hosts : host,Sub-flakes : flake,Packages & DevShells : package|devShell,All : .*";
        multi = false;
        includeAll = false;
        current = {
          selected = true;
          text = "Hosts";
          value = "host";
        };
        options = [
          {
            selected = true;
            text = "Hosts";
            value = "host";
          }
          {
            selected = false;
            text = "Sub-flakes";
            value = "flake";
          }
          {
            selected = false;
            text = "Packages & DevShells";
            value = "package|devShell";
          }
          {
            selected = false;
            text = "All";
            value = ".*";
          }
        ];
      };
      cveSearchVar = {
        name = "cve_search";
        label = "Search";
        type = "textbox";
        query = "";
        current = {
          selected = true;
          text = "";
          value = "";
        };
        options = [
          {
            selected = true;
            text = "";
            value = "";
          }
        ];
      };
    in
    mkDashboard {
      uid = "cve";
      title = "CVE Security Report";
      templating = [
        instanceVar
        cveScopeVar
        cveSeverityVar
        cveActionabilityVar
        cveTargetKindVar
        cveSearchVar
      ];
      panels = [
        (mkStat {
          id = 1;
          title = "Last Scan Age";
          expr = "time() - cve_report_last_run_timestamp_seconds";
          x = 0;
          y = 0;
          w = 4;
          unit = "s";
          thresholds = [
            {
              color = "green";
              value = null;
            }
            {
              color = "orange";
              value = 93600;
            }
            {
              color = "red";
              value = 129600;
            }
          ];
        })
        (mkStat {
          id = 2;
          title = "Scanner Errors";
          expr = "cve_report_errors";
          x = 4;
          y = 0;
          w = 3;
          thresholds = [
            {
              color = "green";
              value = null;
            }
            {
              color = "red";
              value = 1;
            }
          ];
        })
        (mkStat {
          id = 3;
          title = "Critical (Userspace)";
          expr = ''sum(cve_report_vulnerabilities{severity="critical",scope="userspace"})'';
          x = 7;
          y = 0;
          w = 3;
          links = codeScanningLinks;
          thresholds = [
            {
              color = "green";
              value = null;
            }
            {
              color = "red";
              value = 1;
            }
          ];
        })
        (mkStat {
          id = 10;
          title = "Critical (Kernel)";
          expr = ''sum(cve_report_vulnerabilities{severity="critical",scope="kernel"})'';
          x = 10;
          y = 0;
          w = 3;
          thresholds = [
            {
              color = "green";
              value = null;
            }
            {
              color = "orange";
              value = 1;
            }
          ];
        })
        (mkStat {
          id = 4;
          title = "High (Fixable)";
          expr = ''sum(cve_report_vulnerabilities{severity="high",actionability="fixable_by_lock_update"})'';
          x = 13;
          y = 0;
          w = 4;
          links = codeScanningLinks;
          thresholds = [
            {
              color = "green";
              value = null;
            }
            {
              color = "orange";
              value = 1;
            }
          ];
        })
        (mkStat {
          id = 5;
          title = "Total Fixable";
          expr = ''sum(cve_report_vulnerabilities{actionability="fixable_by_lock_update"})'';
          x = 17;
          y = 0;
          w = 4;
          links = codeScanningLinks;
          thresholds = [
            {
              color = "green";
              value = null;
            }
            {
              color = "blue";
              value = 1;
            }
          ];
        })
        (mkStat {
          id = 6;
          title = "Patched";
          expr = "cve_report_summary_patched";
          x = 21;
          y = 0;
          w = 3;
          thresholds = [
            {
              color = "green";
              value = null;
            }
          ];
        })
        (mkTimeseries {
          id = 7;
          title = "Active Userspace CVEs by Severity Over Time";
          x = 0;
          y = 4;
          w = 12;
          h = 8;
          unit = "short";
          min = 0;
          stacking = "normal";
          fillOpacity = 35;
          targets = [
            (mkTarget {
              expr = ''sum by (severity) (cve_report_vulnerabilities{scope="userspace"})'';
              legendFormat = "{{severity}}";
            })
          ];
        })
        (mkTimeseries {
          id = 8;
          title = "Active Userspace CVEs by Actionability Over Time";
          x = 12;
          y = 4;
          w = 12;
          h = 8;
          unit = "short";
          min = 0;
          stacking = "normal";
          fillOpacity = 35;
          targets = [
            (mkTarget {
              expr = ''sum by (actionability) (cve_report_vulnerabilities{scope="userspace"})'';
              legendFormat = "{{actionability}}";
            })
          ];
        })
        (mkTable {
          id = 9;
          title = "Vulnerabilities by Target";
          x = 0;
          y = 12;
          w = 24;
          h = 8;
          sortBy = [
            {
              displayName = "Critical";
              desc = true;
            }
            {
              displayName = "High";
              desc = true;
            }
          ];
          targets = [
            (mkTarget {
              refId = "A";
              expr = ''sum by (target) (cve_report_target_vulnerabilities{target_kind=~"$cve_target_kind",severity="critical",scope="userspace"})'';
              instant = true;
              format = "table";
            })
            (mkTarget {
              refId = "B";
              expr = ''sum by (target) (cve_report_target_vulnerabilities{target_kind=~"$cve_target_kind",severity="high",scope="userspace"})'';
              instant = true;
              format = "table";
            })
            (mkTarget {
              refId = "C";
              expr = ''sum by (target) (cve_report_target_vulnerabilities{target_kind=~"$cve_target_kind",severity="medium",scope="userspace"})'';
              instant = true;
              format = "table";
            })
            (mkTarget {
              refId = "D";
              expr = ''sum by (target) (cve_report_target_vulnerabilities{target_kind=~"$cve_target_kind",severity="low",scope="userspace"})'';
              instant = true;
              format = "table";
            })
            (mkTarget {
              refId = "E";
              expr = ''sum by (target) (cve_report_target_vulnerabilities{target_kind=~"$cve_target_kind",severity="unknown",scope="userspace"})'';
              instant = true;
              format = "table";
            })
            (mkTarget {
              refId = "F";
              expr = ''sum by (target) (cve_report_target_vulnerabilities{target_kind=~"$cve_target_kind",scope="kernel"})'';
              instant = true;
              format = "table";
            })
            (mkTarget {
              refId = "G";
              expr = ''sum by (target) (cve_report_target_fixable{target_kind=~"$cve_target_kind"})'';
              instant = true;
              format = "table";
            })
          ];
          transformations = [
            {
              id = "merge";
              options = { };
            }
            {
              id = "organize";
              options = {
                excludeByName = {
                  Time = true;
                };
                renameByName = {
                  target = "Target";
                  "Value #A" = "Critical";
                  "Value #B" = "High";
                  "Value #C" = "Medium";
                  "Value #D" = "Low";
                  "Value #E" = "Unknown";
                  "Value #F" = "Kernel";
                  "Value #G" = "Fixable";
                };
              };
            }
          ];
        })
        (mkRow {
          id = 12;
          title = "Active CVE Details";
          y = 20;
        })
        (mkTable {
          id = 11;
          title = "Active Vulnerabilities";
          x = 0;
          y = 21;
          w = 24;
          h = 18;
          datasource = infinityDs;
          filterable = true;
          noValue = "No matching CVEs (check Scope/Severity/Search filters)";
          targets = [
            {
              datasource = infinityDs;
              refId = "A";
              type = "json";
              source = "url";
              format = "table";
              parser = "backend";
              url = "http://127.0.0.1:${toString cveReportApiPort}/vulns.json?severity=\${cve_severity:pipe}&scope=\${cve_scope:pipe}&actionability=\${cve_actionability:pipe}&target_kind=\${cve_target_kind:percentencode}&q=\${cve_search:percentencode}";
              url_options = {
                method = "GET";
                data = "";
              };
              root_selector = "";
              columns = [
                {
                  selector = "severity";
                  text = "Severity";
                  type = "string";
                }
                {
                  selector = "cvss";
                  text = "CVSS";
                  type = "number";
                }
                {
                  selector = "vuln_id";
                  text = "CVE";
                  type = "string";
                }
                {
                  selector = "scope";
                  text = "Scope";
                  type = "string";
                }
                {
                  selector = "package";
                  text = "Package";
                  type = "string";
                }
                {
                  selector = "versions";
                  text = "Version";
                  type = "string";
                }
                {
                  selector = "fixed_versions";
                  text = "Fixed In";
                  type = "string";
                }
                {
                  selector = "actionability";
                  text = "Actionability";
                  type = "string";
                }
                {
                  selector = "targets";
                  text = "Targets";
                  type = "string";
                }
                {
                  selector = "description";
                  text = "Description";
                  type = "string";
                }
                {
                  selector = "tracker_label";
                  text = "Tracker";
                  type = "string";
                }
                {
                  selector = "pr_label";
                  text = "Nixpkgs PR";
                  type = "string";
                }
                {
                  selector = "url";
                  text = "URL";
                  type = "string";
                }
                {
                  selector = "tracker_url";
                  text = "TrackerURL";
                  type = "string";
                }
                {
                  selector = "pr_url";
                  text = "PRURL";
                  type = "string";
                }
              ];
            }
          ];
          overrides = [
            (fieldOverride "Severity" [
              (prop "custom.width" 90)
              (prop "custom.cellOptions" {
                type = "color-background";
                mode = "basic";
              })
              (prop "mappings" [
                {
                  type = "value";
                  options = {
                    critical = {
                      color = "red";
                      text = "critical";
                    };
                    high = {
                      color = "orange";
                      text = "high";
                    };
                    medium = {
                      color = "yellow";
                      text = "medium";
                    };
                    low = {
                      color = "blue";
                      text = "low";
                    };
                    unknown = {
                      color = "text";
                      text = "unknown";
                    };
                  };
                }
              ])
            ])
            (fieldOverride "CVSS" [
              (prop "custom.width" 65)
              (prop "decimals" 1)
            ])
            (fieldOverride "CVE" [
              (prop "custom.width" 145)
              (prop "links" [
                {
                  title = "Open NVD / OSV Advisory";
                  url = "\${__data.fields[\"URL\"]:raw}";
                  targetBlank = true;
                }
              ])
            ])
            (fieldOverride "Scope" [ (prop "custom.width" 90) ])
            (fieldOverride "Package" [ (prop "custom.width" 130) ])
            (fieldOverride "Version" [ (prop "custom.width" 110) ])
            (fieldOverride "Fixed In" [ (prop "custom.width" 100) ])
            (fieldOverride "Actionability" [
              (prop "custom.width" 155)
              (prop "mappings" [
                {
                  type = "value";
                  options = {
                    fixable_by_lock_update.text = "Fixable (flake update)";
                    fixed_in_unstable.text = "Fixed in unstable";
                    unfixed_upstream.text = "Unfixed upstream";
                    unknown.text = "Unknown";
                  };
                }
              ])
            ])
            (fieldOverride "Targets" [ (prop "custom.width" 150) ])
            (fieldOverride "Description" [
              (prop "custom.wrapText" true)
              (prop "custom.minWidth" 360)
            ])
            (fieldOverride "Tracker" [
              (prop "custom.width" 85)
              (prop "links" [
                {
                  title = "NixOS Security Tracker";
                  url = "\${__data.fields[\"TrackerURL\"]:raw}";
                  targetBlank = true;
                }
              ])
            ])
            (fieldOverride "Nixpkgs PR" [
              (prop "custom.width" 120)
              (prop "links" [
                {
                  title = "Nixpkgs PR";
                  url = "\${__data.fields[\"PRURL\"]:raw}";
                  targetBlank = true;
                }
              ])
            ])
            (fieldOverride "URL" [ (prop "custom.hidden" true) ])
            (fieldOverride "TrackerURL" [ (prop "custom.hidden" true) ])
            (fieldOverride "PRURL" [ (prop "custom.hidden" true) ])
          ];
        })
      ];
    };

  "prometheus.json" = mkDashboard {
    uid = "prometheus";
    title = "Prometheus";
    tags = [
      "infrastructure"
      "prometheus"
    ];
    panels = [
      (mkStat {
        id = 1;
        title = "TSDB Blocks Size";
        expr = "prometheus_tsdb_storage_blocks_bytes";
        x = 0;
        y = 0;
        unit = "bytes";
      })
      (mkStat {
        id = 2;
        title = "TSDB Cap Used";
        expr = "100 * prometheus_tsdb_storage_blocks_bytes / clamp_min(prometheus_tsdb_retention_limit_bytes, 1)";
        x = 4;
        y = 0;
        unit = "percent";
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "orange";
            value = 75;
          }
          {
            color = "red";
            value = 85;
          }
        ];
      })
      (mkStat {
        id = 3;
        title = "Retention Size Cap";
        expr = "prometheus_tsdb_retention_limit_bytes";
        x = 8;
        y = 0;
        unit = "bytes";
      })
      (mkStat {
        id = 4;
        title = "Active Head Series";
        expr = "prometheus_tsdb_head_series";
        x = 12;
        y = 0;
        unit = "short";
      })
      (mkStat {
        id = 5;
        title = "Ingest Rate";
        expr = "rate(prometheus_tsdb_head_samples_appended_total[$__rate_interval])";
        x = 16;
        y = 0;
        unit = "ops";
      })
      (mkStat {
        id = 6;
        title = "Compaction & WAL Errors (24h)";
        expr = "increase(prometheus_tsdb_compactions_failed_total[24h]) + increase(prometheus_tsdb_wal_truncations_failed_total[24h])";
        x = 20;
        y = 0;
        thresholds = [
          {
            color = "green";
            value = null;
          }
          {
            color = "red";
            value = 1;
          }
        ];
      })
      (mkRow {
        id = 10;
        title = "TSDB Storage & Cardinality";
        y = 4;
      })
      (mkTimeseries {
        id = 11;
        title = "TSDB Storage Breakdown vs. Cap";
        x = 0;
        y = 5;
        w = 12;
        h = 8;
        unit = "bytes";
        min = 0;
        overrides = [ (capacityLineOverride "D") ];
        targets = [
          (mkTarget {
            refId = "A";
            expr = "prometheus_tsdb_storage_blocks_bytes";
            legendFormat = "Blocks";
          })
          (mkTarget {
            refId = "B";
            expr = "prometheus_tsdb_wal_storage_size_bytes";
            legendFormat = "WAL";
          })
          (mkTarget {
            refId = "C";
            expr = "prometheus_tsdb_head_chunks_storage_size_bytes";
            legendFormat = "Head chunks";
          })
          (mkTarget {
            refId = "D";
            expr = "prometheus_tsdb_retention_limit_bytes";
            legendFormat = "Retention cap";
          })
        ];
      })
      (mkTimeseries {
        id = 12;
        title = "Active Time Series";
        x = 12;
        y = 5;
        w = 12;
        h = 8;
        unit = "short";
        min = 0;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "prometheus_tsdb_head_series";
            legendFormat = "Head series";
          })
        ];
      })
      (mkRow {
        id = 20;
        title = "Scrape Performance & Targets";
        y = 13;
      })
      (mkTimeseries {
        id = 21;
        title = "Sample Ingest Rate";
        x = 0;
        y = 14;
        w = 8;
        h = 8;
        unit = "ops";
        min = 0;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "rate(prometheus_tsdb_head_samples_appended_total[$__rate_interval])";
            legendFormat = "Samples/s";
          })
        ];
      })
      (mkTimeseries {
        id = 22;
        title = "Scrape Duration by Target";
        x = 8;
        y = 14;
        w = 8;
        h = 8;
        unit = "s";
        min = 0;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "scrape_duration_seconds";
            legendFormat = "{{job}} ({{instance}})";
          })
        ];
      })
      (mkTimeseries {
        id = 23;
        title = "Samples Scraped per Target";
        x = 16;
        y = 14;
        w = 8;
        h = 8;
        unit = "short";
        min = 0;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "scrape_samples_scraped";
            legendFormat = "{{job}} ({{instance}})";
          })
        ];
      })
      (mkTable {
        id = 24;
        title = "Scrape Targets Overview";
        x = 0;
        y = 22;
        w = 24;
        h = 7;
        targets = [
          (mkTarget {
            refId = "A";
            expr = "up";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "B";
            expr = "scrape_duration_seconds";
            instant = true;
            format = "table";
          })
          (mkTarget {
            refId = "C";
            expr = "scrape_samples_scraped";
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "merge";
            options = { };
          }
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
                __name__ = true;
              };
              renameByName = {
                job = "Job";
                instance = "Instance";
                "Value #A" = "Up";
                "Value #B" = "Scrape Duration (s)";
                "Value #C" = "Samples";
              };
            };
          }
        ];
      })
    ];
  };
}
