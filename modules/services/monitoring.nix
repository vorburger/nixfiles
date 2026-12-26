let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  network = import ../../lib/network.nix;
  mkAlerts = import ./_monitoring-alerts.nix;
  mkDashboards = import ./_monitoring-dashboards.nix;
  secretGrafana = mkSecret {
    name = "grafana";
    moduleName = "_grafana";
    mode = "0440";
    group = "grafana";
    hosts = [ "titan" ];
  };
  secretAlertmanagerNtfy = mkSecret {
    name = "alertmanager-ntfy";
    moduleName = "_alertmanager_ntfy";
    mode = "0400";
    owner = "root";
    group = "root";
    hosts = [ "titan" ];
  };
in
{
  inputs,
  self,
  lib,
  ...
}:
{
  flake.secretRules =
    recipients:
    (secretGrafana.flake.secretRules recipients)
    // (secretAlertmanagerNtfy.flake.secretRules recipients);

  flake.nixosModules.monitoring = mkService {
    name = "monitoring";
    description = "Prometheus server, Alertmanager, and Grafana monitoring stack";
    extraOptions = {
      hostName = lib.mkOption {
        type = lib.types.str;
        default = "grafana.home.vorburger.ch";
        description = "Public hostname used when exposing Grafana behind Caddy.";
      };
      grafanaPort = lib.mkOption {
        type = lib.types.port;
        default = 3001;
        description = "Localhost port for Grafana (avoiding 3000 used by enola2ui dev server).";
      };
      enableImageRenderer = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable grafana-image-renderer service for rendering Grafana panels and dashboards to PNG/PDF via headless Chromium.";
      };
      grafanaImageRendererPort = lib.mkOption {
        type = lib.types.port;
        default = 8081;
        description = "Localhost port for grafana-image-renderer.";
      };
      cveReportApiPort = lib.mkOption {
        type = lib.types.port;
        default = 9199;
        description = "Localhost port for cve-report-api queried by Grafana Infinity.";
      };
      prometheusPort = lib.mkOption {
        type = lib.types.port;
        default = 9092;
        description = "Localhost port for Prometheus (avoiding 9090 used by Firestore Emulator UI and 9091 used by Transmission).";
      };
      alertmanagerPort = lib.mkOption {
        type = lib.types.port;
        default = 9093;
        description = "Localhost port for Prometheus Alertmanager.";
      };
      alertmanagerNtfyPort = lib.mkOption {
        type = lib.types.port;
        default = 8000;
        description = "Localhost port for alertmanager-ntfy webhook bridge.";
      };
      ntfyTopic = lib.mkOption {
        type = lib.types.str;
        default = "alerts";
        description = "Target ntfy topic for Alertmanager notifications.";
      };
      prometheusRetentionTime = lib.mkOption {
        type = lib.types.str;
        default = "1y";
        description = "Maximum duration to retain Prometheus TSDB samples (e.g. '1y', '90d').";
      };
      prometheusRetentionSize = lib.mkOption {
        type = lib.types.str;
        default = "30GB";
        description = "Maximum persisted TSDB block size for Prometheus (units: B, KB, MB, GB, TB; excludes WAL and compaction headroom of ~15-20%).";
      };
      prometheusEnableAdminApi = lib.mkEnableOption "Prometheus Admin HTTP API (--web.enable-admin-api, bound to 127.0.0.1 only, required for TSDB hot snapshots)";
      remoteHosts = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, ... }: {
              options = {
                address = lib.mkOption {
                  type = lib.types.str;
                  default =
                    (network.hosts.${name}
                      or (throw "services.monitoring.remoteHosts.${name}.address must be set or '${name}' defined in lib/network.nix")
                    ).wireguardIpv4;
                  description = "Target IP address or hostname to scrape (defaults to the host's wireguardIpv4 from lib/network.nix).";
                };
                ephemeral = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                  description = "Mark targets as ephemeral (e.g. laptops/workstations) so ScrapeTargetDown does not fire when powered off or offline.";
                };
                nodePort = lib.mkOption {
                  type = lib.types.nullOr lib.types.port;
                  default = 9100;
                  description = "Remote node_exporter port, or null to disable.";
                };
                smartctlPort = lib.mkOption {
                  type = lib.types.nullOr lib.types.port;
                  default = 9633;
                  description = "Remote smartctl_exporter port, or null to disable.";
                };
                processPort = lib.mkOption {
                  type = lib.types.nullOr lib.types.port;
                  default = 9256;
                  description = "Remote process_exporter port, or null to disable.";
                };
                systemdPort = lib.mkOption {
                  type = lib.types.nullOr lib.types.port;
                  default = 9558;
                  description = "Remote systemd_exporter port, or null to disable.";
                };
                cadvisorPort = lib.mkOption {
                  type = lib.types.nullOr lib.types.port;
                  default = 9280;
                  description = "Remote cAdvisor port, or null to disable.";
                };
                zfsPort = lib.mkOption {
                  type = lib.types.nullOr lib.types.port;
                  default = null;
                  description = "Remote zfs_exporter port, or null to disable.";
                };
                wireguardPort = lib.mkOption {
                  type = lib.types.nullOr lib.types.port;
                  default = 9586;
                  description = "Remote wireguard_exporter port, or null to disable.";
                };
              };
            }
          )
        );
        default = { };
        description = "Remote hosts to scrape over WireGuard (keyed by hostname).";
      };
    };
    content =
      {
        cfg,
        config,
        pkgs,
        ...
      }:
      let
        useCaddy = config.services.caddy-extra.enable;
        useProxyAuth = useCaddy && config.services.tinyauth-extra.enable;
        fixDashboard =
          src:
          pkgs.runCommand "fixed-dashboard.json" { } ''
            ${pkgs.gnused}/bin/sed 's/''${DS_[^}]*}/Prometheus/g' ${src} > $out
          '';
        alerts = mkAlerts { inherit pkgs; };
        exporters = config.services.prometheus.exporters;
        alertmanagerNtfySecretExists = builtins.pathExists ../../secrets/encrypted/alertmanager-ntfy.age;
        useNtfy = config.services.ntfy.enable && alertmanagerNtfySecretExists;
        ntfyUrl = if useNtfy then "https://${config.services.ntfy.hostName}/${cfg.ntfyTopic}" else null;
        grafitoUrl =
          if config.services.grafito.enable then "https://${config.services.grafito.hostName}" else null;
        cveApiPort =
          if config.services.cve-report.enable or false then
            (config.services.cve-report.apiPort or cfg.cveReportApiPort)
          else
            cfg.cveReportApiPort;
        curatedDashboards = mkDashboards {
          inherit
            pkgs
            lib
            ntfyUrl
            grafitoUrl
            ;
          cveReportApiPort = cveApiPort;
        };
        remoteStaticConfigs =
          portAttr:
          lib.concatLists (
            lib.mapAttrsToList (
              hostName: hostCfg:
              let
                port = hostCfg.${portAttr};
              in
              lib.optional (port != null) {
                targets = [ "${hostCfg.address}:${toString port}" ];
                labels = {
                  host = hostName;
                }
                // lib.optionalAttrs hostCfg.ephemeral {
                  ephemeral = "true";
                };
              }
            ) cfg.remoteHosts
          );
        remoteNodeConfigs = remoteStaticConfigs "nodePort";
        remoteSmartctlConfigs = remoteStaticConfigs "smartctlPort";
        remoteProcessConfigs = remoteStaticConfigs "processPort";
        remoteSystemdConfigs = remoteStaticConfigs "systemdPort";
        remoteCadvisorConfigs = remoteStaticConfigs "cadvisorPort";
        remoteZfsConfigs = remoteStaticConfigs "zfsPort";
        remoteWireguardConfigs = remoteStaticConfigs "wireguardPort";
      in
      lib.mkMerge [
        secretGrafana.flake.nixosModules._grafana
        (lib.mkIf alertmanagerNtfySecretExists secretAlertmanagerNtfy.flake.nixosModules._alertmanager_ntfy)
        {
          services.prometheus = {
            enable = true;
            port = cfg.prometheusPort;
            listenAddress = "127.0.0.1";
            retentionTime = cfg.prometheusRetentionTime;
            enableReload = true;
            checkConfig = false;
            extraFlags = [
              "--storage.tsdb.retention.size=${cfg.prometheusRetentionSize}"
              "--rules.alert.for-grace-period=1m"
            ]
            ++ lib.optional cfg.prometheusEnableAdminApi "--web.enable-admin-api";
            globalConfig = {
              scrape_interval = "15s";
              evaluation_interval = "15s";
            };
            # Stable /etc path so Prometheus GroupKey(file, name) stays unchanged across rule edits.
            ruleFiles = [ "/etc/prometheus/rules/alerts.yaml" ];
            alertmanagers = [
              {
                static_configs = [
                  {
                    targets = [ "127.0.0.1:${toString cfg.alertmanagerPort}" ];
                  }
                ];
              }
            ];
            alertmanager = {
              enable = true;
              listenAddress = "127.0.0.1";
              port = cfg.alertmanagerPort;
              checkConfig = true;
              configuration = {
                route = {
                  receiver = if useNtfy then "ntfy" else "null";
                  group_by = [
                    "alertname"
                    "instance"
                  ];
                  group_wait = "30s";
                  group_interval = "5m";
                  repeat_interval = "12h";
                };
                receivers = [
                  { name = "null"; }
                ]
                ++ lib.optional useNtfy {
                  name = "ntfy";
                  webhook_configs = [
                    {
                      url = "http://127.0.0.1:${toString cfg.alertmanagerNtfyPort}/hook";
                      send_resolved = true;
                    }
                  ];
                };
              };
            };
            alertmanager-ntfy = lib.mkIf useNtfy {
              enable = true;
              extraConfigFiles = [ "/run/secrets/alertmanager-ntfy" ];
              settings = {
                http.addr = "127.0.0.1:${toString cfg.alertmanagerNtfyPort}";
                ntfy = {
                  baseurl = "http://127.0.0.1:${toString config.services.ntfy.port}";
                  notification = {
                    topic = cfg.ntfyTopic;
                    priority = ''status == "firing" ? (labels.severity == "critical" ? "urgent" : "high") : "default"'';
                    templates.headers = {
                      X-Click = ''{{ with index .Annotations "__dashboardUid__" }}https://${cfg.hostName}/d/{{ . }}{{ else }}https://${cfg.hostName}/d/alerts{{ end }}'';
                      X-Sequence-ID = "{{ .Fingerprint }}-{{ .StartsAt.Unix }}";
                    };
                  };
                };
              };
            };
            scrapeConfigs = [
              {
                job_name = "prometheus";
                static_configs = [
                  {
                    targets = [ "127.0.0.1:${toString cfg.prometheusPort}" ];
                  }
                ];
              }
              {
                job_name = "alertmanager";
                static_configs = [
                  {
                    targets = [ "127.0.0.1:${toString cfg.alertmanagerPort}" ];
                  }
                ];
              }
              {
                job_name = "node";
                static_configs = [
                  {
                    targets = [ "127.0.0.1:${toString exporters.node.port}" ];
                  }
                ]
                ++ remoteNodeConfigs;
              }
              {
                job_name = "smartctl";
                static_configs = [
                  {
                    targets = [ "127.0.0.1:${toString exporters.smartctl.port}" ];
                  }
                ]
                ++ remoteSmartctlConfigs;
              }
            ]
            ++ lib.optional (exporters.process.enable || remoteProcessConfigs != [ ]) {
              job_name = "process";
              static_configs =
                lib.optional exporters.process.enable {
                  targets = [ "127.0.0.1:${toString exporters.process.port}" ];
                }
                ++ remoteProcessConfigs;
            }
            ++ lib.optional (exporters.systemd.enable || remoteSystemdConfigs != [ ]) {
              job_name = "systemd";
              static_configs =
                lib.optional exporters.systemd.enable {
                  targets = [ "127.0.0.1:${toString exporters.systemd.port}" ];
                }
                ++ remoteSystemdConfigs;
            }
            ++ lib.optional (config.services.cadvisor.enable || remoteCadvisorConfigs != [ ]) {
              job_name = "cadvisor";
              static_configs =
                lib.optional config.services.cadvisor.enable {
                  targets = [ "127.0.0.1:${toString config.services.cadvisor.port}" ];
                }
                ++ remoteCadvisorConfigs;
              metric_relabel_configs = [
                {
                  source_labels = [ "id" ];
                  regex = "/system\\.slice/([^/]+\\.service)";
                  action = "keep";
                }
                {
                  source_labels = [ "id" ];
                  regex = "/system\\.slice/([^/]+\\.service)";
                  target_label = "unit";
                  replacement = "$1";
                }
              ];
            }
            ++ lib.optional (exporters.zfs.enable || remoteZfsConfigs != [ ]) {
              job_name = "zfs";
              static_configs =
                lib.optional exporters.zfs.enable {
                  targets = [ "127.0.0.1:${toString exporters.zfs.port}" ];
                }
                ++ remoteZfsConfigs;
            }
            ++ lib.optional (exporters.wireguard.enable || remoteWireguardConfigs != [ ]) {
              job_name = "wireguard";
              static_configs =
                lib.optional exporters.wireguard.enable {
                  targets = [ "127.0.0.1:${toString exporters.wireguard.port}" ];
                }
                ++ remoteWireguardConfigs;
              metric_relabel_configs = lib.mapAttrsToList (name: host: {
                source_labels = [ "public_key" ];
                regex = lib.escapeRegex host.publicKey;
                target_label = "peer_name";
                replacement = name;
              }) network.hosts;
            };
          };

          environment.etc."prometheus/rules/alerts.yaml".source = alerts.rulesFile;

          # prometheus.yaml references only the static /etc path, so trigger SIGHUP reload on rule edits.
          systemd.services.prometheus-config-reload.restartTriggers = [ alerts.rulesFile ];

          systemd.services.alertmanager-ntfy.restartTriggers = lib.optionals useNtfy [
            ../../secrets/encrypted/alertmanager-ntfy.age
          ];

          systemd.services.grafana-image-renderer-token = lib.mkIf cfg.enableImageRenderer {
            description = "Generate ephemeral auth token shared between Grafana and grafana-image-renderer";
            before = [
              "grafana.service"
              "grafana-image-renderer.service"
            ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              RuntimeDirectory = "grafana-image-renderer-token";
              RuntimeDirectoryMode = "0750";
              RuntimeDirectoryPreserve = "yes";
              Group = "grafana";
              UMask = "0077";
            };
            script = ''
              set -euo pipefail
              dir=/run/grafana-image-renderer-token
              if [ ! -s "$dir/token" ] || [ ! -s "$dir/env" ]; then
                token="$(${pkgs.openssl}/bin/openssl rand -hex 32)"
                umask 0077
                printf 'AUTH_TOKEN=%s\n' "$token" > "$dir/env.tmp"
                chmod 0400 "$dir/env.tmp"
                chown root:root "$dir/env.tmp"
                mv -f "$dir/env.tmp" "$dir/env"

                printf '%s' "$token" > "$dir/token.tmp"
                chmod 0440 "$dir/token.tmp"
                chown root:grafana "$dir/token.tmp"
                mv -f "$dir/token.tmp" "$dir/token"
              fi
            '';
          };

          systemd.services.grafana = lib.mkIf cfg.enableImageRenderer {
            requires = [ "grafana-image-renderer-token.service" ];
            after = [ "grafana-image-renderer-token.service" ];
          };

          systemd.services.grafana-image-renderer = lib.mkIf cfg.enableImageRenderer {
            requires = [ "grafana-image-renderer-token.service" ];
            after = [ "grafana-image-renderer-token.service" ];
            serviceConfig.EnvironmentFile = "/run/grafana-image-renderer-token/env";
          };

          services.grafana = {
            enable = true;
            declarativePlugins = with pkgs.grafanaPlugins; [
              prometheus
              yesoreyeram-infinity-datasource
            ];
            settings = {
              server = {
                http_addr = "127.0.0.1";
                http_port = cfg.grafanaPort;
              }
              // lib.optionalAttrs useCaddy {
                domain = cfg.hostName;
                root_url = "https://${cfg.hostName}";
              };
              security = {
                secret_key = "$__file{/run/secrets/grafana}";
              }
              // lib.optionalAttrs useProxyAuth {
                disable_initial_admin_creation = true;
              };
              users = {
                home_page = "/d/home";
              }
              // lib.optionalAttrs useProxyAuth {
                auto_assign_org_role = "Admin";
              };
            }
            // lib.optionalAttrs cfg.enableImageRenderer {
              rendering.renderer_token = "$__file{/run/grafana-image-renderer-token/token}";
            }
            // lib.optionalAttrs useProxyAuth {
              auth = {
                disable_login_form = true;
                signout_redirect_url = "${config.services.tinyauth-extra.appUrl}/logout";
              };
              "auth.basic" = {
                enabled = false;
              };
              "auth.proxy" = {
                enabled = true;
                header_name = "Remote-User";
                header_property = "username";
                auto_sign_up = true;
                headers = "Email:Remote-Email Name:Remote-Name";
                whitelist = "127.0.0.1, ::1";
                enable_login_token = false;
              };
            };
            provision = {
              enable = true;
              datasources.settings = {
                apiVersion = 1;
                prune = true;
                deleteDatasources = [
                  {
                    name = "Prometheus";
                    orgId = 1;
                  }
                  {
                    name = "Alertmanager";
                    orgId = 1;
                  }
                  {
                    name = "Infinity";
                    orgId = 1;
                  }
                ];
                datasources = [
                  {
                    name = "Prometheus";
                    uid = "prometheus";
                    type = "prometheus";
                    url = "http://127.0.0.1:${toString cfg.prometheusPort}";
                    isDefault = true;
                    jsonData = {
                      timeInterval = "15s";
                    };
                  }
                  {
                    name = "Alertmanager";
                    uid = "alertmanager";
                    type = "alertmanager";
                    url = "http://127.0.0.1:${toString cfg.alertmanagerPort}";
                    jsonData = {
                      implementation = "prometheus";
                      handleGrafanaManagedAlerts = false;
                    };
                  }
                  {
                    name = "Infinity";
                    uid = "infinity";
                    type = "yesoreyeram-infinity-datasource";
                    access = "proxy";
                    jsonData = {
                      allowedHosts = [ "http://127.0.0.1:${toString cveApiPort}" ];
                    };
                  }
                ];
              };
              dashboards.settings.providers = [
                {
                  name = "Infrastructure";
                  folder = "Infrastructure";
                  type = "file";
                  disableDeletion = true;
                  options.path = pkgs.linkFarm "grafana-dashboards" (
                    lib.mapAttrsToList (name: path: { inherit name path; }) curatedDashboards
                  );
                }
                {
                  name = "Reference";
                  folder = "Reference";
                  type = "file";
                  disableDeletion = true;
                  options.path = pkgs.linkFarm "grafana-reference-dashboards" [
                    {
                      name = "node-exporter-full.json";
                      path = fixDashboard (
                        pkgs.fetchurl {
                          url = "https://grafana.com/api/dashboards/1860/revisions/45/download";
                          hash = "sha256-GExrdAnzBtp1Ul13cvcZRbEM6iOtFrXXjEaY6g6lGYY=";
                        }
                      );
                    }
                    {
                      name = "smart-disk-monitoring.json";
                      path = fixDashboard (
                        pkgs.fetchurl {
                          url = "https://grafana.com/api/dashboards/20204/revisions/1/download";
                          hash = "sha256-2/JP+1OXQMnucpuxuiN4p8gM22bsDnJtHQDpgJ4lmXc=";
                        }
                      );
                    }
                  ];
                }
              ];
            };
          };

          services.grafana-image-renderer = lib.mkIf cfg.enableImageRenderer {
            enable = true;
            provisionGrafana = true;
            settings = {
              server.addr = "127.0.0.1:${toString cfg.grafanaImageRendererPort}";
            };
          };
        }
      ];
  };

  perSystem =
    {
      pkgs,
      system,
      ...
    }:
    lib.optionalAttrs (system == "x86_64-linux") (
      let
        monitoringTestSystem = inputs.nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            inputs.ragenix.nixosModules.default
            self.nixosModules.locale-ch
            self.nixosModules.metrics-exporter
            self.nixosModules.monitoring
            self.nixosModules.grafito
            self.nixosModules.ntfy
            self.nixosModules.tinyauth-extra
            ({ lib, ... }: {
              options.services = {
                caddy-extra.enable = lib.mkEnableOption "caddy-extra (test stub)";
                zfs-extra.enable = lib.mkEnableOption "zfs-extra (test stub)";
                wireguard.enable = lib.mkEnableOption "wireguard (test stub)";
                cve-report.enable = lib.mkEnableOption "cve-report (test stub)";
              };
              config = {
                system.stateVersion = "26.05";
                services = {
                  locale-ch.enable = true;
                  metrics-exporter.enable = true;
                  monitoring = {
                    enable = true;
                    remoteHosts.ixo.ephemeral = true;
                  };
                  ntfy.enable = true;
                  grafito.enable = true;
                  caddy-extra.enable = true;
                  tinyauth-extra.enable = true;
                };
              };
            })
          ];
        };
        wipDashboards = mkDashboards {
          inherit pkgs lib;
          ntfyUrl = "https://ntfy.home.vorburger.ch/alerts";
          grafitoUrl = "https://logs.home.vorburger.ch";
        };
        wipDashboardsDir = pkgs.linkFarm "grafana-wip-dashboards" (
          lib.mapAttrsToList (name: path: { inherit name path; }) wipDashboards
        );
        grafanaWipScript = pkgs.writeText "grafana-wip.py" ''
          import argparse
          import json
          import pathlib
          import sys
          import urllib.error
          import urllib.parse
          import urllib.request


          def request_json(base_url, path, user, method="GET", payload=None):
              url = base_url.rstrip("/") + path
              headers = {
                  "Accept": "application/json",
                  "Remote-User": user,
                  "Remote-Email": f"{user}@home.vorburger.ch",
                  "Remote-Name": user,
              }
              data = None
              if payload is not None:
                  data = json.dumps(payload).encode("utf-8")
                  headers["Content-Type"] = "application/json"
              req = urllib.request.Request(url, data=data, headers=headers, method=method)
              try:
                  with urllib.request.urlopen(req, timeout=30) as resp:
                      body = resp.read().decode("utf-8", errors="replace").strip()
                      return resp.status, (json.loads(body) if body else None)
              except urllib.error.HTTPError as err:
                  body = err.read().decode("utf-8", errors="replace").strip()
                  return err.code, body


          def ensure_folder(base_url, user, folder_uid, folder_title):
              status, body = request_json(base_url, f"/api/folders/{urllib.parse.quote(folder_uid)}", user)
              if status == 200:
                  return
              if status != 404:
                  raise RuntimeError(f"Failed to check folder '{folder_uid}': HTTP {status}: {body}")
              status, body = request_json(
                  base_url,
                  "/api/folders",
                  user,
                  method="POST",
                  payload={"uid": folder_uid, "title": folder_title},
              )
              if status not in (200, 201):
                  raise RuntimeError(f"Failed to create folder '{folder_uid}': HTTP {status}: {body}")


          def clean_wip(base_url, user, folder_uid):
              status, body = request_json(
                  base_url,
                  f"/api/search?folderUIDs={urllib.parse.quote(folder_uid)}&type=dash-db",
                  user,
              )
              if status == 200 and isinstance(body, list):
                  for item in body:
                      uid = item.get("uid")
                      if uid:
                          del_status, del_body = request_json(
                              base_url,
                              f"/api/dashboards/uid/{urllib.parse.quote(uid)}",
                              user,
                              method="DELETE",
                          )
                          if del_status not in (200, 404):
                              raise RuntimeError(f"Failed to delete '{uid}': HTTP {del_status}: {del_body}")
                          print(f"Deleted WIP dashboard: {uid}")
              elif status not in (200, 404):
                  raise RuntimeError(f"Failed to list dashboards in '{folder_uid}': HTTP {status}: {body}")

              del_status, del_body = request_json(
                  base_url,
                  f"/api/folders/{urllib.parse.quote(folder_uid)}",
                  user,
                  method="DELETE",
              )
              if del_status == 200:
                  print(f"Deleted WIP folder: {folder_uid}")
              elif del_status == 404:
                  print(f"WIP folder '{folder_uid}' not present (nothing to clean).")
              else:
                  raise RuntimeError(f"Failed to delete folder '{folder_uid}': HTTP {del_status}: {del_body}")


          def push_wip(dash_dir, base_url, public_url, user, folder_uid, folder_title, requested):
              available = {p.stem: p for p in sorted(dash_dir.glob("*.json"))}
              if requested:
                  missing = [uid for uid in requested if uid not in available]
                  if missing:
                      raise RuntimeError(
                          f"Unknown dashboard UID(s): {', '.join(missing)}. "
                          f"Available: {', '.join(sorted(available))}"
                      )
                  selected = requested
              else:
                  selected = sorted(available)

              pushed_set = set(selected)
              ensure_folder(base_url, user, folder_uid, folder_title)

              for uid in selected:
                  dash = json.loads(available[uid].read_text(encoding="utf-8"))
                  wip_uid = f"{uid}-wip"
                  dash["id"] = None
                  dash["uid"] = wip_uid
                  dash["title"] = f"[WIP] {dash.get('title', uid)}"
                  dash["editable"] = True
                  for link in dash.get("links") or []:
                      link_url = link.get("url") or ""
                      if link_url.startswith("/d/"):
                          target_uid = link_url[3:].split("?", 1)[0].split("/", 1)[0]
                          if target_uid in pushed_set:
                              link["url"] = link_url.replace(f"/d/{target_uid}", f"/d/{target_uid}-wip", 1)

                  status, body = request_json(
                      base_url,
                      "/api/dashboards/db",
                      user,
                      method="POST",
                      payload={
                          "dashboard": dash,
                          "folderUid": folder_uid,
                          "overwrite": True,
                          "message": "Pushed via nix run .#grafana-wip",
                      },
                  )
                  if status not in (200, 201):
                      raise RuntimeError(f"Failed to push '{wip_uid}': HTTP {status}: {body}")
                  print(f"{public_url.rstrip('/')}/d/{wip_uid}")


          def main():
              parser = argparse.ArgumentParser(
                  description="Push curated Grafana dashboards as editable [WIP] copies without switching NixOS."
              )
              parser.add_argument("uids", nargs="*", help="Dashboard UIDs to push (default: all).")
              parser.add_argument("--dir", default="${wipDashboardsDir}", help="Directory of dashboard JSON files.")
              parser.add_argument("--url", default="http://127.0.0.1:3001", help="Grafana local API URL.")
              parser.add_argument(
                  "--public-url",
                  default="https://grafana.home.vorburger.ch",
                  help="Public Grafana URL used in printed preview links.",
              )
              parser.add_argument("--user", default="vorburger", help="Remote-User header for auth.proxy.")
              parser.add_argument("--folder-uid", default="wip", help="Target Grafana folder UID.")
              parser.add_argument("--folder-title", default="WIP", help="Target Grafana folder title.")
              parser.add_argument("--clean", action="store_true", help="Delete all WIP dashboards and the WIP folder.")
              args = parser.parse_args()

              try:
                  if args.clean:
                      clean_wip(args.url, args.user, args.folder_uid)
                  else:
                      push_wip(
                          pathlib.Path(args.dir),
                          args.url,
                          args.public_url,
                          args.user,
                          args.folder_uid,
                          args.folder_title,
                          args.uids,
                      )
              except Exception as exc:
                  print(f"Error: {exc}", file=sys.stderr)
                  sys.exit(1)


          if __name__ == "__main__":
              main()
        '';
        grafanaWip = pkgs.writeShellApplication {
          name = "grafana-wip";
          runtimeInputs = [ pkgs.python3 ];
          text = ''
            exec python3 ${grafanaWipScript} "$@"
          '';
        };
      in
      {
        packages.grafana-wip = grafanaWip // {
          meta.mainProgram = "grafana-wip";
        };

        devshells.default.commands = [
          {
            name = "grafana-wip";
            package = grafanaWip;
            help = "Push curated Grafana dashboards as [WIP] copies without nh os switch";
          }
        ];

        checks.prometheus-alerts =
          let
            alerts = mkAlerts { inherit pkgs; };
            testAlerts = mkAlerts { inherit (monitoringTestSystem) pkgs; };
            testPrometheus = monitoringTestSystem.config.services.prometheus;
            testPrometheusYaml =
              monitoringTestSystem.config.environment.etc."prometheus/prometheus.yaml".source;
            testPrometheusRulesEtc =
              monitoringTestSystem.config.environment.etc."prometheus/rules/alerts.yaml".source;
            testReloadTriggers =
              monitoringTestSystem.config.systemd.services.prometheus-config-reload.restartTriggers;
            testPrometheusConfigCheck = pkgs.writeText "prometheus-config-check.json" (
              builtins.toJSON {
                inherit (testPrometheus)
                  enableReload
                  checkConfig
                  extraFlags
                  ruleFiles
                  ;
                etcRulesSource = toString testPrometheusRulesEtc;
                expectedRulesSource = toString testAlerts.rulesFile;
                reloadTriggers = map toString testReloadTriggers;
              }
            );
            testAlertmanagerNtfySettings = pkgs.writeText "alertmanager-ntfy-settings-test.json" (
              builtins.toJSON monitoringTestSystem.config.services.prometheus.alertmanager-ntfy.settings
            );
            testAlertmanagerCfg = pkgs.writeText "alertmanager-ntfy-test.yaml" (
              builtins.toJSON {
                route = {
                  receiver = "ntfy";
                  group_by = [
                    "alertname"
                    "instance"
                  ];
                  group_wait = "30s";
                  group_interval = "5m";
                  repeat_interval = "12h";
                };
                receivers = [
                  { name = "null"; }
                  {
                    name = "ntfy";
                    webhook_configs = [
                      {
                        url = "http://127.0.0.1:8000/hook";
                        send_resolved = true;
                      }
                    ];
                  }
                ];
              }
            );
          in
          pkgs.runCommand "prometheus-alerts-check"
            {
              nativeBuildInputs = [
                pkgs.jq
                pkgs.prometheus.cli
                pkgs.prometheus-alertmanager
                (pkgs.python3.withPackages (ps: [ ps.pyyaml ]))
              ];
            }
            ''
              set -euo pipefail
              promtool check config --syntax-only ${testPrometheusYaml}
              promtool check rules ${alerts.rulesFile}
              promtool test rules ${alerts.testFile}
              amtool check-config ${testAlertmanagerCfg}
              jq -e '
                .expectedRulesSource as $expected |
                .enableReload == true
                and .checkConfig == false
                and (.extraFlags | index("--rules.alert.for-grace-period=1m")) != null
                and .ruleFiles == ["/etc/prometheus/rules/alerts.yaml"]
                and .etcRulesSource == $expected
                and (.reloadTriggers | index($expected)) != null
              ' ${testPrometheusConfigCheck} >/dev/null
              python3 - <<'EOF'
              import re
              import sys
              import yaml

              UNIT_SECONDS = {
                  "ms": 0.001,
                  "s": 1,
                  "m": 60,
                  "h": 3600,
                  "d": 86400,
                  "w": 604800,
                  "y": 31536000,
              }

              def parse_duration_seconds(raw: str) -> float:
                  parts = re.findall(r"(\d+)(ms|s|m|h|d|w|y)", raw)
                  if not parts or "".join(f"{n}{u}" for n, u in parts) != raw:
                      raise ValueError(f"Unsupported Prometheus duration: {raw!r}")
                  return sum(int(n) * UNIT_SECONDS[u] for n, u in parts)

              with open("${alerts.rulesFile}", "r", encoding="utf-8") as fh:
                  doc = yaml.safe_load(fh)

              bad = []
              for group in doc.get("groups", []):
                  for rule in group.get("rules", []):
                      if "alert" not in rule or "for" not in rule:
                          continue
                      secs = parse_duration_seconds(str(rule["for"]))
                      if 0 < secs < 60:
                          bad.append((group.get("name"), rule["alert"], rule["for"]))

              if bad:
                  print(f"Alert rules with for < 1m (below --rules.alert.for-grace-period=1m): {bad}", file=sys.stderr)
                  sys.exit(1)

              with open("${testPrometheusYaml}", "r", encoding="utf-8") as fh:
                  prom_cfg = yaml.safe_load(fh)

              jobs = {sc["job_name"]: sc.get("static_configs", []) for sc in prom_cfg.get("scrape_configs", [])}
              expected_remote = {
                  "node": "10.25.75.2:9100",
                  "smartctl": "10.25.75.2:9633",
                  "process": "10.25.75.2:9256",
                  "systemd": "10.25.75.2:9558",
                  "cadvisor": "10.25.75.2:9280",
                  "wireguard": "10.25.75.2:9586",
              }
              for job, target in expected_remote.items():
                  scs = jobs.get(job, [])
                  matched = [
                      sc for sc in scs
                      if target in sc.get("targets", [])
                      and sc.get("labels") == {"host": "ixo", "ephemeral": "true"}
                  ]
                  if not matched:
                      print(f"Missing expected remote scrape target {target} with labels on job {job}: {scs}", file=sys.stderr)
                      sys.exit(1)

              for sc in jobs.get("zfs", []):
                  if any(t.startswith("10.25.75.2:") for t in sc.get("targets", [])):
                      print(f"Unexpected zfs target for ixo: {sc}", file=sys.stderr)
                      sys.exit(1)

              for job, scs in jobs.items():
                  for sc in scs:
                      if any(t.startswith("127.0.0.1:") for t in sc.get("targets", [])) and sc.get("labels"):
                          print(f"Local 127.0.0.1 target on job {job} must not have labels (preserves titan TSDB history): {sc}", file=sys.stderr)
                          sys.exit(1)
              EOF
              jq -e '
                (.ntfy.notification | has("headers") | not)
                and (.ntfy.notification.templates.title | type == "string" and length > 0)
                and (.ntfy.notification.templates.description | type == "string" and length > 0)
                and (.ntfy.notification.templates.headers["X-Click"] == "{{ with index .Annotations \"__dashboardUid__\" }}https://grafana.home.vorburger.ch/d/{{ . }}{{ else }}https://grafana.home.vorburger.ch/d/alerts{{ end }}")
                and (.ntfy.notification.templates.headers["X-Sequence-ID"] == "{{ .Fingerprint }}-{{ .StartsAt.Unix }}")
              ' ${testAlertmanagerNtfySettings} >/dev/null
              echo "OK: promtool check/test rules, prometheus config assertions, amtool check-config, and alertmanager-ntfy settings passed" > $out
            '';

        checks.grafana-provisioning =
          let
            testGrafana = monitoringTestSystem.config.services.grafana;
            testImageRenderer = monitoringTestSystem.config.services.grafana-image-renderer;
            testImageRendererPkg = monitoringTestSystem.pkgs.grafana-image-renderer;
            testRendererTokenFile = pkgs.writeText "grafana-test-renderer-token" "test-renderer-token-for-nix-check";
            testRendererCheckJson = pkgs.writeText "grafana-image-renderer-config-test.json" (
              builtins.toJSON {
                inherit (testImageRenderer) enable;
                inherit (testImageRenderer) provisionGrafana;
                serverAddr = testImageRenderer.settings.server.addr;
                browserTimezone = testImageRenderer.settings.browser.timezone;
                grafanaServerUrl = testGrafana.settings.rendering.server_url;
                grafanaCallbackUrl = testGrafana.settings.rendering.callback_url;
                grafanaRendererToken = testGrafana.settings.rendering.renderer_token;
                rendererEnvFile =
                  monitoringTestSystem.config.systemd.services.grafana-image-renderer.serviceConfig.EnvironmentFile;
              }
            );
            settingsFormatIni = pkgs.formats.ini {
              listToValue = lib.concatMapStringsSep " " (lib.generators.mkValueStringDefault { });
              mkKeyValue = lib.generators.mkKeyValueDefault {
                mkValueString = v: if v == null then "" else lib.generators.mkValueStringDefault { } v;
              } "=";
            };
            testConfigIni = settingsFormatIni.generate "grafana-test-config.ini" (
              lib.recursiveUpdate testGrafana.settings {
                server.http_port = 13001;
                security.secret_key = "test-secret-key-for-nix-check";
                rendering = {
                  server_url = "http://127.0.0.1:18081/render";
                  callback_url = "http://127.0.0.1:13001";
                  renderer_token = "$__file{${testRendererTokenFile}}";
                };
                analytics = {
                  reporting_enabled = false;
                  check_for_updates = false;
                  check_for_plugin_updates = false;
                };
              }
            );
            legacyDatasourceYaml = pkgs.writeText "legacy-datasource.yaml" (
              builtins.toJSON {
                apiVersion = 1;
                datasources = [
                  {
                    name = "Prometheus";
                    type = "prometheus";
                    access = "proxy";
                    url = "http://127.0.0.1:${toString monitoringTestSystem.config.services.monitoring.prometheusPort}";
                    isDefault = true;
                  }
                ];
              }
            );
            validateDashboardPromql = pkgs.writeText "validate-dashboard-promql.py" ''
              import json
              import pathlib
              import sys

              dash_dir = pathlib.Path(sys.argv[1])
              out_path = pathlib.Path(sys.argv[2])
              substitutions = [
                  ("ipv4", r"10\.25\.75\.2"),
                  ("ipv6", r"\[fd25:75::2\]"),
              ]

              groups = []
              total_rules = 0
              for path in sorted(dash_dir.glob("*.json")):
                  uid = path.stem
                  data = json.loads(path.read_text(encoding="utf-8"))
                  exprs = []
                  for panel in data.get("dashboard", {}).get("panels", []):
                      for target in panel.get("targets") or []:
                          expr = target.get("expr")
                          if expr:
                              exprs.append(expr)
                  for variant, escaped_host in substitutions:
                      rules = []
                      for idx, expr in enumerate(exprs):
                          rendered = (
                              expr.replace("''${instance:regex}", escaped_host)
                              .replace("$cve_target_kind", "host")
                              .replace("$__rate_interval", "1m")
                              .replace("$__interval", "1m")
                              .replace("$__range_s", "21600")
                              .replace("$__range", "6h")
                          )
                          rules.append({
                              "record": f"dashboard_check:{uid}:{variant}:{idx}",
                              "expr": rendered,
                          })
                      if rules:
                          groups.append({"name": f"{uid}_{variant}", "rules": rules})
                          total_rules += len(rules)

              if total_rules == 0:
                  print("No dashboard PromQL expressions extracted for promtool validation", file=sys.stderr)
                  sys.exit(1)

              out_path.write_text(json.dumps({"groups": groups}, indent=2), encoding="utf-8")
              print(f"Prepared {total_rules} dashboard PromQL expressions for promtool validation")
            '';
            legacyProv = pkgs.runCommand "grafana-legacy-provisioning" { } ''
              mkdir -p $out/{alerting,dashboards,datasources,plugins}
              ln -s ${legacyDatasourceYaml} $out/datasources/datasource.yaml
            '';
          in
          pkgs.runCommand "grafana-provisioning-check"
            {
              nativeBuildInputs = [
                pkgs.curl
                pkgs.jq
                pkgs.prometheus.cli
                pkgs.python3
              ];
            }
            ''
              set -euo pipefail

              jq -e '
                .enable == true
                and .provisionGrafana == true
                and .serverAddr == "127.0.0.1:8081"
                and .browserTimezone == "Europe/Zurich"
                and .grafanaServerUrl == "http://127.0.0.1:8081/render"
                and .grafanaCallbackUrl == "http://127.0.0.1:3001"
                and .grafanaRendererToken == "$__file{/run/grafana-image-renderer-token/token}"
                and .rendererEnvFile == "/run/grafana-image-renderer-token/env"
              ' ${testRendererCheckJson} >/dev/null

              PID=""
              RENDERER_PID=""
              CVE_API_PID=""
              cleanup() {
                if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
                  kill "$PID" 2>/dev/null || true
                  wait "$PID" 2>/dev/null || true
                fi
                PID=""
              }
              cleanup_all() {
                cleanup
                if [ -n "$RENDERER_PID" ] && kill -0 "$RENDERER_PID" 2>/dev/null; then
                  kill "$RENDERER_PID" 2>/dev/null || true
                  wait "$RENDERER_PID" 2>/dev/null || true
                fi
                RENDERER_PID=""
                if [ -n "$CVE_API_PID" ] && kill -0 "$CVE_API_PID" 2>/dev/null; then
                  kill "$CVE_API_PID" 2>/dev/null || true
                  wait "$CVE_API_PID" 2>/dev/null || true
                fi
                CVE_API_PID=""
              }
              trap cleanup_all EXIT

              run_grafana_and_check() {
                local work_dir="$1"
                local prov_dir="$2"
                local expect_uid="$3"
                local log_file="$work_dir/grafana.log"

                mkdir -p "$work_dir"/{data,logs,plugins}
                ln -sfn ${testGrafana.package}/share/grafana/conf "$work_dir/conf"

                GF_PATHS_DATA="$work_dir/data" \
                GF_PATHS_LOGS="$work_dir/logs" \
                GF_PATHS_PLUGINS="${testGrafana.settings.paths.plugins}" \
                GF_PATHS_PROVISIONING="$prov_dir" \
                GF_DATABASE_PATH="$work_dir/data/grafana.db" \
                GF_PLUGINS_PREINSTALL_DISABLED=true \
                  ${lib.getExe testGrafana.package} server -homepath "$work_dir" -config ${testConfigIni} >"$log_file" 2>&1 &
                PID=$!

                local ready=0
                for _ in $(seq 1 60); do
                  if ! kill -0 "$PID" 2>/dev/null; then
                    echo "Grafana exited prematurely! Log output:" >&2
                    cat "$log_file" >&2
                    exit 1
                  fi
                  if curl -sf http://127.0.0.1:13001/api/health >/dev/null 2>&1; then
                    ready=1
                    break
                  fi
                  sleep 0.5
                done

                if [ "$ready" -ne 1 ]; then
                  echo "Timed out waiting for Grafana /api/health! Log output:" >&2
                  cat "$log_file" >&2
                  exit 1
                fi

                if [ -n "$expect_uid" ]; then
                  local auth_args=(-H "Remote-User: testadmin" -H "Remote-Email: test@example.com" -H "Remote-Name: Test Admin")

                  local role_json
                  role_json="$(curl -sf "''${auth_args[@]}" http://127.0.0.1:13001/api/user/orgs)"
                  local role
                  role="$(echo "$role_json" | jq -r '.[0].role')"
                  echo "Proxy auth org role: $role"
                  if [ "$role" != "Admin" ]; then
                    echo "Expected org role=Admin, got: $role (response: $role_json)" >&2
                    cat "$log_file" >&2
                    exit 1
                  fi

                  local frontend_json
                  frontend_json="$(curl -sf "''${auth_args[@]}" http://127.0.0.1:13001/api/frontend/settings)"
                  if ! echo "$frontend_json" | jq -e '
                    .rendererAvailable == true and ((.rendererVersion // "") | length > 0)
                  ' >/dev/null; then
                    echo "Expected Grafana /api/frontend/settings to report rendererAvailable=true and non-empty rendererVersion" >&2
                    echo "$frontend_json" | jq '{rendererAvailable, rendererVersion}' >&2 || echo "$frontend_json" >&2
                    cat "$log_file" >&2
                    cat "$TMPDIR/renderer.log" >&2
                    exit 1
                  fi

                  local ds_json
                  ds_json="$(curl -sf "''${auth_args[@]}" http://127.0.0.1:13001/api/datasources)"
                  local ds_uid
                  ds_uid="$(echo "$ds_json" | jq -r '.[] | select(.name == "Prometheus") | .uid')"
                  echo "Prometheus datasource UID: $ds_uid"
                  if [ "$ds_uid" != "$expect_uid" ]; then
                    echo "Expected Prometheus datasource UID=$expect_uid, got: $ds_uid" >&2
                    echo "$ds_json" >&2
                    exit 1
                  fi

                  local am_uid
                  am_uid="$(echo "$ds_json" | jq -r '.[] | select(.name == "Alertmanager") | .uid')"
                  echo "Alertmanager datasource UID: $am_uid"
                  if [ "$am_uid" != "alertmanager" ]; then
                    echo "Expected Alertmanager datasource UID=alertmanager, got: $am_uid" >&2
                    echo "$ds_json" >&2
                    exit 1
                  fi

                  local inf_type
                  inf_type="$(echo "$ds_json" | jq -r '.[] | select(.uid == "infinity") | .type')"
                  echo "Infinity datasource type: $inf_type"
                  if [ "$inf_type" != "yesoreyeram-infinity-datasource" ]; then
                    echo "Expected Infinity datasource uid=infinity type=yesoreyeram-infinity-datasource, got: $inf_type" >&2
                    echo "$ds_json" >&2
                    exit 1
                  fi

                  for plugin_id in prometheus alertmanager yesoreyeram-infinity-datasource; do
                    local plugin_json
                    plugin_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/plugins/$plugin_id/settings")"
                    if ! echo "$plugin_json" | jq -e --arg pid "$plugin_id" '.id == $pid' >/dev/null; then
                      echo "Expected Grafana plugin '$plugin_id' to be registered, got: $plugin_json" >&2
                      cat "$log_file" >&2
                      exit 1
                    fi
                  done

                  local prom_q_status prom_q_body
                  prom_q_body="$(mktemp)"
                  prom_q_status="$(curl -s -o "$prom_q_body" -w '%{http_code}' "''${auth_args[@]}" -H "Content-Type: application/json" \
                    -d '{"queries":[{"refId":"A","datasource":{"type":"prometheus","uid":"prometheus"},"expr":"up","instant":true}],"from":"now-5m","to":"now"}' \
                    "http://127.0.0.1:13001/api/ds/query")"
                  if [ "$prom_q_status" = "404" ] || grep -qiE 'plugin\.notRegistered|plugin not registered' "$prom_q_body"; then
                    echo "Prometheus plugin is not registered (HTTP $prom_q_status): $(cat "$prom_q_body")" >&2
                    rm -f "$prom_q_body"
                    cat "$log_file" >&2
                    exit 1
                  fi
                  rm -f "$prom_q_body"

                  local dash_json
                  dash_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/search?type=dash-db")"
                  local dash_count
                  dash_count="$(echo "$dash_json" | jq 'length')"
                  echo "Dashboard count: $dash_count"
                  if [ "$dash_count" -lt 11 ]; then
                    echo "Expected at least 11 dashboards, got: $dash_count" >&2
                    echo "$dash_json" >&2
                    exit 1
                  fi

                  rm -rf "$work_dir/dashboards"
                  mkdir -p "$work_dir/dashboards"
                  for uid in home alerts systemd processes hardware zfs wireguard cve prometheus; do
                    if ! echo "$dash_json" | jq -e --arg uid "$uid" 'any(.[]; .uid == $uid)' >/dev/null; then
                      echo "Missing expected dashboard UID: $uid" >&2
                      echo "$dash_json" >&2
                      exit 1
                    fi
                    local cur_json
                    cur_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/$uid")"
                    if ! echo "$cur_json" | jq -e '
                      (.dashboard.templating.list | length >= 1
                        and .[0].name == "instance"
                        and .[0].label == "Host"
                        and (.[0].definition | contains("last_over_time(node_uname_info[30d])"))
                        and (.[0].query.query | contains("last_over_time(node_uname_info[30d])"))
                        and (.[0].current.value == "127.0.0.1")
                        and (.[0].regex | contains("(?<value>") and contains("(?<text>")))
                      and (.dashboard.links | length == 9
                        and all(.[]; .keepTime == true and .includeVars == true))
                    ' >/dev/null; then
                      echo "Dashboard $uid is missing expected Host variable (30d lookback, titan default, host-IP capture) or consistent keepTime/includeVars links" >&2
                      echo "$cur_json" >&2
                      exit 1
                    fi
                    printf '%s' "$cur_json" > "$work_dir/dashboards/$uid.json"
                  done

                  python3 ${validateDashboardPromql} "$work_dir/dashboards" "$work_dir/dashboard-promql-rules.json"
                  promtool check rules "$work_dir/dashboard-promql-rules.json"

                  local home_json
                  home_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/home")"
                  if ! echo "$home_json" | jq -e '
                    (.dashboard.links[0].url == "/d/home")
                    and (.dashboard.links[1].url == "/d/alerts")
                    and (.dashboard.links[2].url == "/d/systemd")
                    and (.dashboard.links | any(.[]; (.url // "") | contains("ntfy.home.vorburger.ch")) | not)
                  ' >/dev/null; then
                    echo "Unexpected top-bar links on home dashboard (expected Home, Alerts, Systemd and no ntfy)" >&2
                    echo "$home_json" >&2
                    exit 1
                  fi
                  if ! echo "$home_json" | jq -e '
                    .dashboard.panels[] | select(.id == 3) | .links |
                    (length == 1 and .[0].url == "/d/alerts" and (.[0].targetBlank // false | not))
                  ' >/dev/null; then
                    echo "Missing expected single /d/alerts link on home Firing Alerts panel id=3" >&2
                    echo "$home_json" >&2
                    exit 1
                  fi
                  if ! echo "$home_json" | jq -e '
                    (.dashboard.panels | any(.[]; .type == "alertlist" or .id == 9) | not)
                  ' >/dev/null; then
                    echo "Home dashboard should not contain an alertlist panel or panel id=9" >&2
                    echo "$home_json" >&2
                    exit 1
                  fi
                  if ! echo "$home_json" | jq -e '
                    .dashboard.panels[] | select(.id == 10) | .gridPos.y == 5
                  ' >/dev/null; then
                    echo "Expected Compute & Network row id=10 on home dashboard at y=5" >&2
                    echo "$home_json" >&2
                    exit 1
                  fi
                  if ! echo "$home_json" | jq -e '
                    .dashboard.panels[] | select(.id == 12) |
                    (.fieldConfig.overrides |
                      any(.[]; .matcher.id == "byFrameRefID" and .matcher.options == "A"
                        and any(.properties[]; .id == "custom.fillOpacity" and .value == 0)
                        and any(.properties[]; .id == "custom.lineWidth" and .value == 3)
                        and any(.properties[]; .id == "custom.lineStyle" and .value.fill == "dash")))
                    and (.targets[] | select(.refId == "B") | .expr | contains("node_zfs_arc_size"))
                    and (.targets | any(.[]; .legendFormat == "ZFS ARC" and (.expr | contains("node_zfs_arc_size"))))
                  ' >/dev/null; then
                    echo "Home Memory Usage panel id=12 is missing dashed unfilled capacityLineOverride on refId A or ZFS ARC separation" >&2
                    echo "$home_json" >&2
                    exit 1
                  fi
                  for pid in 13 15 16; do
                    if ! echo "$home_json" | jq -e --argjson pid "$pid" '
                      .dashboard.panels[] | select(.id == $pid) |
                      ((.fieldConfig.defaults.custom.axisLabel // "") | length > 0)
                      and (.fieldConfig.overrides | any(.[]; .matcher.id == "byFrameRefID" and .matcher.options == "B"
                        and any(.properties[]; .id == "custom.transform" and .value == "negative-Y")))
                      and (.targets[] | select(.refId == "B") | (.expr | startswith("-") | not))
                    ' >/dev/null; then
                      echo "Home bidirectional panel id=$pid is missing axisLabel, negative-Y override, or positive PromQL" >&2
                      echo "$home_json" >&2
                      exit 1
                    fi
                  done
                  for pid in 18 19 20 21 22 23 24; do
                    if ! echo "$home_json" | jq -e --argjson pid "$pid" 'any(.dashboard.panels[]; .id == $pid)' >/dev/null; then
                      echo "Missing expected Uptime & Availability panel id=$pid on home dashboard" >&2
                      echo "$home_json" >&2
                      exit 1
                    fi
                  done
                  if ! echo "$home_json" | jq -e '
                    (.dashboard.panels[] | select(.id == 23) | .type == "timeseries" and .fieldConfig.defaults.custom.spanNulls == false)
                    and (.dashboard.panels[] | select(.id == 24) | .type == "state-timeline" and .fieldConfig.defaults.custom.spanNulls == false)
                    and ([.dashboard.panels[] | select(((.targets // []) | length > 0) and (.id as $id | [3, 6, 7] | index($id) == null)) | .targets[] | .expr] | all(contains("instance=~`''${instance:regex}:.*`")))
                  ' >/dev/null; then
                    echo "Home uptime panels id=23/24 or multi-host instance filter check failed" >&2
                    echo "$home_json" >&2
                    exit 1
                  fi

                  local alerts_json
                  alerts_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/alerts")"
                  if ! echo "$alerts_json" | jq -e '
                    (.dashboard.time.from == "now-6h")
                    and (.dashboard.links | any(.[]; (.url // "") | contains("ntfy.home.vorburger.ch")) | not)
                  ' >/dev/null; then
                    echo "Unexpected time.from or top-bar links on alerts dashboard" >&2
                    echo "$alerts_json" >&2
                    exit 1
                  fi
                  if ! echo "$alerts_json" | jq -e '
                    .dashboard.panels[] | select(.id == 6) | .links |
                    any(.[]; .url == "https://ntfy.home.vorburger.ch/alerts" and .targetBlank == true)
                  ' >/dev/null; then
                    echo "Missing expected ntfy link on alerts Notifications Sent panel id=6" >&2
                    echo "$alerts_json" >&2
                    exit 1
                  fi
                  if ! echo "$alerts_json" | jq -e '
                    .dashboard.panels[] | select(.id == 11) |
                    (.type == "alertlist"
                      and .gridPos.h == 12
                      and .options.datasource == "Prometheus"
                      and .options.showInstances == true
                      and .options.stateFilter.firing == true
                      and .options.stateFilter.pending == true
                      and (.links | any(.[]; .url == "https://ntfy.home.vorburger.ch/alerts" and .targetBlank == true)))
                  ' >/dev/null; then
                    echo "Panel id=11 on alerts dashboard is not configured as expected tall alertlist with ntfy link" >&2
                    echo "$alerts_json" >&2
                    exit 1
                  fi
                  if ! echo "$alerts_json" | jq -e '
                    .dashboard.panels[] | select(.id == 22) |
                    (.type == "timeseries"
                      and .gridPos.y == 18
                      and .fieldConfig.defaults.custom.spanNulls == false
                      and .fieldConfig.defaults.custom.lineInterpolation == "stepAfter")
                  ' >/dev/null; then
                    echo "Panel id=22 on alerts dashboard is not configured as expected stepped timeseries at y=18" >&2
                    echo "$alerts_json" >&2
                    exit 1
                  fi
                  if ! echo "$alerts_json" | jq -e '
                    .dashboard.panels[] | select(.id == 23) |
                    (.type == "timeseries"
                      and .gridPos.y == 18
                      and .fieldConfig.defaults.custom.drawStyle == "bars")
                  ' >/dev/null; then
                    echo "Panel id=23 on alerts dashboard is not configured as expected bars timeseries at y=18" >&2
                    echo "$alerts_json" >&2
                    exit 1
                  fi
                  if ! echo "$alerts_json" | jq -e '
                    .dashboard.panels[] | select(.id == 31) |
                    (.type == "table" and .gridPos.y == 27)
                  ' >/dev/null; then
                    echo "Panel id=31 on alerts dashboard is not configured as expected table at y=27" >&2
                    echo "$alerts_json" >&2
                    exit 1
                  fi
                  if ! echo "$alerts_json" | jq -e '
                    .dashboard.panels[] | select(.id == 21) |
                    (.type == "state-timeline"
                      and .gridPos.y == 38
                      and .fieldConfig.defaults.custom.spanNulls == false
                      and ((.transformations | map(select(.id == "renameByRegex")) | length) == 3))
                  ' >/dev/null; then
                    echo "Panel id=21 on alerts dashboard is not configured as expected state-timeline at y=38 with renameByRegex transformations" >&2
                    echo "$alerts_json" >&2
                    exit 1
                  fi

                  local systemd_json
                  systemd_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/systemd")"
                  if ! echo "$systemd_json" | jq -e '
                    (.dashboard.links | any(.[]; (.url // "") | contains("ntfy.home.vorburger.ch")) | not)
                  ' >/dev/null; then
                    echo "Unexpected ntfy link in top bar on systemd dashboard" >&2
                    echo "$systemd_json" >&2
                    exit 1
                  fi
                  if ! echo "$systemd_json" | jq -e '
                    (.dashboard.panels[] | select(.id == 5) |
                      .title == "Failed Systemd Units"
                      and .gridPos.h == 5
                      and (.fieldConfig.overrides | any(.[]; .matcher.options == "Unit" and any(.properties[]; .id == "links" and any(.value[]; .url | contains("logs.home.vorburger.ch/?unit="))))))
                    and (.dashboard.panels | any(.[]; .id == 8) | not)
                    and (.dashboard.panels[] | select(.id == 10) | .type == "row")
                    and (.dashboard.panels[] | select(.id == 11) | .targets[0].expr | contains("container_cpu_usage_seconds_total"))
                    and (.dashboard.panels[] | select(.id == 12) | .targets[0].expr | contains("container_memory_working_set_bytes"))
                    and (.dashboard.panels[] | select(.id == 13) | .targets[0].expr | contains("container_fs_writes_bytes_total"))
                    and (.dashboard.panels[] | select(.id == 14) | .targets[0].expr | contains("container_fs_reads_bytes_total"))
                    and (.dashboard.panels[] | select(.id == 15) | .targets[0].expr | contains("systemd_service_ip_ingress_bytes"))
                    and (.dashboard.panels[] | select(.id == 16) | .targets[0].expr | contains("systemd_service_ip_egress_bytes"))
                    and (.dashboard.panels[] | select(.id == 17) | .targets[0].expr | contains("container_pressure_io_waiting_seconds_total"))
                    and (.dashboard.panels[] | select(.id == 18) | .targets[0].expr | contains("systemd_service_restart_total"))
                    and (.dashboard.panels[] | select(.id == 19) | .type == "table")
                    and (.dashboard.panels[] | select(.id == 20) | .type == "row")
                    and (.dashboard.panels[] | select(.id == 21) |
                      .type == "table"
                      and (.targets | any(.[]; .expr | contains("systemd_timer_unit_healthy")))
                      and (.targets | any(.[]; .expr | contains("systemd_timer_last_trigger_timestamp_seconds")))
                      and (.targets | any(.[]; .expr | contains("systemd_timer_running_duration_seconds")))
                      and (.targets | all(.[]; .expr | contains("by (instance, timer, unit)")))
                      and (.fieldConfig.overrides | any(.[]; .matcher.options == "Last Duration" and any(.properties[]; .id == "unit" and .value == "dtdurations")))
                      and (.fieldConfig.overrides | any(.[]; .matcher.options == "Running For" and any(.properties[]; .id == "unit" and .value == "dtdurations")))
                      and (.fieldConfig.overrides | any(.[]; .matcher.options == "Target Service" and any(.properties[]; .id == "links" and any(.value[]; .url | contains("logs.home.vorburger.ch/?unit="))))))
                    and (.dashboard.panels[] | select(.id == 22) |
                      .type == "timeseries" and (.targets[0].expr | contains("systemd_timer_last_duration_seconds")))
                    and (.dashboard.panels[] | select(.id == 23) |
                      .type == "timeseries"
                      and (.targets[0].expr | contains("systemd_timer_last_trigger_timestamp_seconds"))
                      and (.targets[0].expr | contains("offset $__interval")))
                    and ([.dashboard.panels[] | select((.targets // []) | length > 0) | .targets[] | .expr] | all(contains("instance=~`''${instance:regex}:.*`")))
                  ' >/dev/null; then
                    echo "Systemd dashboard failed checks for Failed Systemd Units, removed panel 8, Per-Service Resources panels 10-19, Timers panels 20-23, or multi-host instance filter" >&2
                    echo "$systemd_json" >&2
                    exit 1
                  fi

                  local processes_json
                  processes_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/processes")"
                  if ! echo "$processes_json" | jq -e '
                    (.dashboard.panels[] | select(.id == 1) |
                      (.targets[0].expr | contains("groupname!=\"systemd\""))
                      and ((.description // "") | length > 0))
                    and (.dashboard.panels[] | select(.id == 2) |
                      (.targets[0].expr | contains("groupname!=\"systemd\""))
                      and ((.description // "") | length > 0))
                    and (.dashboard.panels[] | select(.id == 6) |
                      .type == "timeseries"
                      and (.targets[0].expr | contains("namedprocess_namegroup_open_filedesc")))
                    and (.dashboard.panels[] | select(.id == 5) |
                      (.targets | length == 6)
                      and all(.targets[]; .expr | contains("sum by (groupname)"))
                      and (.targets[] | select(.refId == "A") | .expr | contains("groupname!=\"systemd\""))
                      and (.targets[] | select(.refId == "B") | .expr | contains("groupname!=\"systemd\"")))
                    and ([.dashboard.panels[] | select((.targets // []) | length > 0) | .targets[] | .expr] | all(contains("instance=~`''${instance:regex}:.*`")))
                  ' >/dev/null; then
                    echo "Processes dashboard failed checks for groupname!=\"systemd\" filter, panel descriptions, Open FDs timeseries panel 6, sum by (groupname) merge safety on panel 5, or multi-host instance filter" >&2
                    echo "$processes_json" >&2
                    exit 1
                  fi

                  local hardware_json
                  hardware_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/hardware")"
                  if ! echo "$hardware_json" | jq -e '
                    (.dashboard.panels[] | select(.id == 2) | (.targets | length == 2
                      and (.[0].legendFormat == "Package")
                      and (.[1].legendFormat == "Core Avg")))
                    and (.dashboard.panels[] | select(.id == 4) | .targets[] | select(.refId == "B") | .expr | contains("instance=~`''${instance:regex}:.*`"))
                    and (.dashboard.panels[] | select(.id == 6) |
                      ((.description // "") | length > 0)
                      and (.targets | any(.[]; .expr | contains("amdgpu_memory_busy_percent")))
                      and (.targets | any(.[]; .expr | contains("amdgpu_vcn_busy_percent"))))
                    and (.dashboard.panels[] | select(.id == 7) |
                      (.targets | any(.[]; .expr | contains("amdgpu_kfd_vram_used_bytes")))
                      and (.targets | any(.[]; .expr | contains("node_drm_memory_gtt_used_bytes")))
                      and (.fieldConfig.overrides |
                        any(.[]; .matcher.id == "byFrameRefID" and .matcher.options == "B"
                          and any(.properties[]; .id == "custom.fillOpacity" and .value == 0)
                          and any(.properties[]; .id == "custom.lineWidth" and .value == 3)
                          and any(.properties[]; .id == "custom.lineStyle" and .value.fill == "dash"))))
                    and (.dashboard.panels[] | select(.id == 9) | (.description // "") | length > 0)
                    and (.dashboard.panels[] | select(.id == 10) | .targets[0].expr |
                      (contains("node_hwmon_freq_freq_mhz") and (contains("node_hwmon_sensor_label") | not)))
                    and (.dashboard.panels[] | select(.id == 12) |
                      .type == "timeseries"
                      and (.targets | any(.[]; .expr | contains("amdgpu_kfd_processes")))
                      and (.targets | any(.[]; .expr | contains("amdgpu_kfd_queues"))))
                    and ([.dashboard.panels[] | select((.targets // []) | length > 0) | .targets[] | .expr] | all(contains("instance=~`''${instance:regex}:.*`")))
                  ' >/dev/null; then
                    echo "Hardware dashboard failed checks for CPU Temps, GPU/Mem/VCN Busy %, VRAM/KFD/GTT capacity line, Fan description, GPU Clocks query, KFD Processes/Queues panel 12, or multi-host instance filter" >&2
                    echo "$hardware_json" >&2
                    exit 1
                  fi

                  local zfs_json
                  zfs_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/zfs")"
                  if ! echo "$zfs_json" | jq -e '
                    (.dashboard.panels[] | select(.id == 6) | .fieldConfig.overrides |
                      any(.[]; .matcher.id == "byFrameRefID" and .matcher.options == "B"
                        and any(.properties[]; .id == "custom.fillOpacity" and .value == 0)
                        and any(.properties[]; .id == "custom.lineWidth" and .value == 3)
                        and any(.properties[]; .id == "custom.lineStyle" and .value.fill == "dash")))
                    and (.dashboard.panels[] | select(.id == 8) |
                      (.targets | any(.[]; .expr | contains("Current_Pending_Sector")))
                      and (.targets | any(.[]; .expr | contains("smartctl_device_self_test_log_error_count"))))
                    and (.dashboard.panels[] | select(.id == 9) |
                      .type == "table" and (.targets | any(.[]; .expr | contains("zfs_vdev_errors"))))
                    and (.dashboard.panels[] | select(.id == 10) |
                      .type == "stat" and (.targets | any(.[]; .expr | contains("zfs_pool_scrub_end_timestamp_seconds"))))
                    and (.dashboard.panels[] | select(.id == 11) | .type == "row")
                    and (.dashboard.panels[] | select(.id == 12) | .type == "stat" and (.targets[0].expr | contains("backup_offsite_last_success_timestamp_seconds")))
                    and (.dashboard.panels[] | select(.id == 13) | .type == "stat" and (.targets[0].expr | contains("backup_offsite_last_check_timestamp_seconds")))
                    and (.dashboard.panels[] | select(.id == 14) | .type == "stat" and (.targets[0].expr | contains("backup_offsite_repo_size_bytes")))
                    and (.dashboard.panels[] | select(.id == 15) | .type == "stat" and (.targets[0].expr | contains("backup_offsite_last_run_success")))
                    and (.dashboard.panels[] | select(.id == 16) |
                      .type == "table"
                      and (.targets | any(.[]; .expr | contains("backup_offsite_snapshots_count")))
                      and (.fieldConfig.overrides | any(.[]; .matcher.options == "Last Duration" and any(.properties[]; .id == "unit" and .value == "dtdurations")))
                      and (.fieldConfig.overrides | any(.[]; .matcher.options == "Repository" and any(.properties[]; .id == "links" and any(.value[]; .url | contains("logs.home.vorburger.ch/?unit=backup-offsite-"))))))
                    and (.dashboard.panels[] | select(.id == 17) | .type == "timeseries" and (.targets | any(.[]; .expr | contains("backup_offsite_repo_size_bytes"))))
                    and (.dashboard.panels[] | select(.id == 18) | .type == "timeseries" and (.targets[0].expr | contains("backup_offsite_data_added_bytes")))
                    and (.dashboard.panels[] | select(.id == 19) | .type == "timeseries" and (.targets[0].expr | contains("backup_offsite_duration_seconds")))
                    and (.dashboard.panels[] | select(.id == 20) |
                      .type == "table"
                      and (.targets | any(.[]; .expr | contains("zfs_dataset_key_loaded")))
                      and (.targets | any(.[]; .expr | contains("zfs_dataset_mounted"))))
                    and ([.dashboard.panels[] | select((.targets // []) | length > 0) | .targets[] | .expr] | all(contains("instance=~`''${instance:regex}:.*`")))
                  ' >/dev/null; then
                    echo "ZFS dashboard failed checks for ARC capacityLineOverride, SMART panel 8 queries, Vdev Errors panel 9, Last Scrub Age panel 10, Offsite Backups panels 11-19, or multi-host instance filter" >&2
                    echo "$zfs_json" >&2
                    exit 1
                  fi

                  local wg_json
                  wg_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/wireguard")"
                  if ! echo "$wg_json" | jq -e '
                    ([.dashboard.panels[] | select((.targets // []) | length > 0) | .targets[] | .expr] | all(contains("instance=~`''${instance:regex}:.*`")))
                  ' >/dev/null; then
                    echo "WireGuard dashboard is missing multi-host instance filter" >&2
                    echo "$wg_json" >&2
                    exit 1
                  fi

                  local cve_json
                  cve_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/cve")"
                  if ! echo "$cve_json" | jq -e '
                    (.dashboard.panels[] | select(.id == 3) | .targets[0].expr | contains("scope=\"userspace\""))
                    and (.dashboard.panels[] | select(.id == 10) | .targets[0].expr | contains("scope=\"kernel\""))
                    and (.dashboard.panels[] | select(.id == 9) |
                      (.targets | length == 7)
                      and all(.targets[]; (.expr | contains("sum by (target)")) and (.expr | contains("target_kind=~\"$cve_target_kind\""))))
                    and (.dashboard.panels[] | select(.id == 11) |
                      .type == "table" and .datasource.uid == "infinity")
                  ' >/dev/null; then
                    echo "CVE dashboard failed checks for userspace/kernel split (panels 3/10), target_kind/sum by (target) (panel 9), or Infinity table (panel 11)" >&2
                    echo "$cve_json" >&2
                    exit 1
                  fi

                  echo "=== Testing Grafana Infinity /api/ds/query against cve-report-api ==="
                  local inf_req inf_resp
                  inf_req="$(echo "$cve_json" | jq '
                    (.dashboard.panels[] | select(.id == 11) | .targets[0]) as $t |
                    {
                      queries: [
                        $t + {
                          url: ($t.url
                            | gsub("\\$\\{cve_severity:pipe\\}"; "critical|high")
                            | gsub("\\$\\{cve_scope:pipe\\}"; "userspace")
                            | gsub("\\$\\{cve_actionability:pipe\\}"; "all")
                            | gsub("\\$\\{cve_target_kind:percentencode\\}"; "host")
                            | gsub("\\$\\{cve_search:percentencode\\}"; ""))
                        }
                      ],
                      from: "now-6h",
                      to: "now"
                    }
                  ')"
                  inf_resp="$(curl -sf "''${auth_args[@]}" -H "Content-Type: application/json" -d "$inf_req" "http://127.0.0.1:13001/api/ds/query")"
                  if ! echo "$inf_resp" | jq -e '
                    ((.results.A.error // "") == "")
                    and ((.results.A.frames | length) >= 1)
                    and ((.results.A.frames[0].data.values | tostring) | contains("CVE-2026-133557") and contains("unbound") and contains("Unbound DNS test description") and contains("https://nvd.nist.gov/vuln/detail/CVE-2026-133557"))
                  ' >/dev/null; then
                    echo "Grafana Infinity /api/ds/query failed or did not return expected fixture CVE data" >&2
                    echo "Request: $inf_req" >&2
                    echo "Response: $inf_resp" >&2
                    cat "$TMPDIR/cve-api.log" >&2 || true
                    cat "$log_file" >&2 || true
                    exit 1
                  fi

                  local prom_json
                  prom_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/prometheus")"
                  if ! echo "$prom_json" | jq -e '
                    .dashboard.panels[] | select(.id == 11) | .fieldConfig.overrides |
                    any(.[]; .matcher.id == "byFrameRefID" and .matcher.options == "D"
                      and any(.properties[]; .id == "custom.fillOpacity" and .value == 0)
                      and any(.properties[]; .id == "custom.lineWidth" and .value == 3)
                      and any(.properties[]; .id == "custom.lineStyle" and .value.fill == "dash"))
                  ' >/dev/null; then
                    echo "Prometheus TSDB panel id=11 is missing dashed unfilled capacityLineOverride on refId D" >&2
                    echo "$prom_json" >&2
                    exit 1
                  fi

                  echo "=== Testing grafana-wip push & clean ==="
                  ${lib.getExe grafanaWip} --url http://127.0.0.1:13001 --user testadmin cve
                  local wip_json
                  wip_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/cve-wip")"
                  if ! echo "$wip_json" | jq -e '.dashboard.title == "[WIP] CVE Security Report"' >/dev/null; then
                    echo "Unexpected WIP dashboard title after grafana-wip push" >&2
                    echo "$wip_json" >&2
                    exit 1
                  fi
                  ${lib.getExe grafanaWip} --url http://127.0.0.1:13001 --user testadmin --clean
                  local wip_status
                  wip_status="$(curl -s -o /dev/null -w '%{http_code}' "''${auth_args[@]}" "http://127.0.0.1:13001/api/dashboards/uid/cve-wip")"
                  if [ "$wip_status" != "404" ]; then
                    echo "Expected cve-wip to return 404 after --clean, got: $wip_status" >&2
                    exit 1
                  fi
                fi

                cleanup
              }

              echo "=== Starting grafana-image-renderer (mock browser) ==="
              TEST_RENDERER_TOKEN="$(cat ${testRendererTokenFile})"
              AUTH_TOKEN="$TEST_RENDERER_TOKEN" \
                ${lib.getExe testImageRendererPkg} server \
                  --server.addr 127.0.0.1:18081 \
                  --browser.path /bin/true \
                  >"$TMPDIR/renderer.log" 2>&1 &
              RENDERER_PID=$!

              renderer_ready=0
              for _ in $(seq 1 30); do
                if ! kill -0 "$RENDERER_PID" 2>/dev/null; then
                  echo "grafana-image-renderer exited prematurely! Log output:" >&2
                  cat "$TMPDIR/renderer.log" >&2
                  exit 1
                fi
                if curl -sf http://127.0.0.1:18081/healthz >/dev/null 2>&1; then
                  renderer_ready=1
                  break
                fi
                sleep 0.2
              done
              if [ "$renderer_ready" -ne 1 ]; then
                echo "Timed out waiting for grafana-image-renderer /healthz! Log output:" >&2
                cat "$TMPDIR/renderer.log" >&2
                exit 1
              fi
              curl -sf http://127.0.0.1:18081/render/version \
                | jq -e '(.version // "") | length > 0' >/dev/null
              unauth_status="$(curl -s -o /dev/null -w '%{http_code}' -H "X-Auth-Token: -" "http://127.0.0.1:18081/render?url=http://127.0.0.1:1")"
              if [ "$unauth_status" != "401" ]; then
                echo "Expected /render with default '-' token to return 401, got: $unauth_status" >&2
                exit 1
              fi
              auth_status="$(curl -s -o /dev/null -w '%{http_code}' -H "X-Auth-Token: $TEST_RENDERER_TOKEN" "http://127.0.0.1:18081/render")"
              if [ "$auth_status" != "400" ]; then
                echo "Expected /render with valid token and missing url to return 400, got: $auth_status" >&2
                exit 1
              fi

              echo "=== Starting test cve-report-api (127.0.0.1:9199) ==="
              mkdir -p "$TMPDIR/cve-state/runs/2026-12-22"
              ln -sfn "$TMPDIR/cve-state/runs/2026-12-22" "$TMPDIR/cve-state/latest"
              cat > "$TMPDIR/cve-state/runs/2026-12-22/findings.json" <<'EOF'
              {
                "generated_at": "2026-12-22T04:00:00Z",
                "affected_targets": { "titan": {} },
                "findings": [
                  {
                    "group": "union-nixpkgs-stable",
                    "vuln_id": "CVE-2026-133557",
                    "package": "unbound",
                    "version": "1.26.2",
                    "severity": "critical",
                    "severity_raw": "9.3",
                    "actionability": "unfixed_upstream",
                    "whitelisted": false,
                    "affected_targets": ["titan"],
                    "url": "https://nvd.nist.gov/vuln/detail/CVE-2026-133557"
                  }
                ]
              }
              EOF
              cat > "$TMPDIR/cve-state/runs/2026-12-22/vulns.sarif" <<'EOF'
              {
                "version": "2.1.0",
                "runs": [
                  {
                    "tool": {
                      "driver": {
                        "rules": [
                          {
                            "id": "CVE-2026-133557",
                            "shortDescription": { "text": "CVE-2026-133557" },
                            "fullDescription": { "text": "Unbound DNS test description" },
                            "helpUri": "https://nvd.nist.gov/vuln/detail/CVE-2026-133557"
                          }
                        ]
                      }
                    },
                    "results": [
                      {
                        "ruleId": "CVE-2026-133557",
                        "message": { "text": "CVE-2026-133557 affects unbound 1.26.2. Detected by: grype. Fixed versions reported by scanners: 1.26.3." },
                        "properties": { "package": "unbound", "sources": ["grype"] }
                      }
                    ]
                  }
                ]
              }
              EOF
              python3 ${./_cve-report-api.py} --state-dir "$TMPDIR/cve-state" --host 127.0.0.1 --port 9199 >"$TMPDIR/cve-api.log" 2>&1 &
              CVE_API_PID=$!
              cve_api_ready=0
              for _ in $(seq 1 30); do
                if ! kill -0 "$CVE_API_PID" 2>/dev/null; then
                  echo "cve-report-api exited prematurely!" >&2
                  cat "$TMPDIR/cve-api.log" >&2
                  exit 1
                fi
                if curl -sf http://127.0.0.1:9199/healthz >/dev/null 2>&1; then
                  cve_api_ready=1
                  break
                fi
                sleep 0.2
              done
              if [ "$cve_api_ready" -ne 1 ]; then
                echo "Timed out waiting for cve-report-api /healthz!" >&2
                cat "$TMPDIR/cve-api.log" >&2
                exit 1
              fi

              echo "=== Test 1: Fresh DB provisioning ==="
              run_grafana_and_check "$TMPDIR/fresh" "${testGrafana.settings.paths.provisioning}" "prometheus"

              echo "=== Test 2: Upgrade from legacy UID-less Prometheus datasource ==="
              run_grafana_and_check "$TMPDIR/upgrade" "${legacyProv}" ""
              run_grafana_and_check "$TMPDIR/upgrade" "${testGrafana.settings.paths.provisioning}" "prometheus"

              echo "OK: fresh and legacy-upgrade Grafana provisioning checks passed" > $out
            '';
      }
    );
}
