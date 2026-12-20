let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  network = import ../../lib/network.nix;
  mkDashboards = import ./_monitoring-dashboards.nix;
  secret = mkSecret {
    name = "grafana";
    moduleName = "monitoring";
    mode = "0440";
    group = "grafana";
    hosts = [ "titan" ];
  };
in
{ self, lib, ... }:
lib.recursiveUpdate secret {
  flake.nixosModules.monitoring = mkService {
    name = "monitoring";
    description = "Prometheus server and Grafana monitoring stack";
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
      prometheusPort = lib.mkOption {
        type = lib.types.port;
        default = 9092;
        description = "Localhost port for Prometheus (avoiding 9090 used by Firestore Emulator UI and 9091 used by Transmission).";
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
        curatedDashboards = mkDashboards { inherit pkgs; };
        exporters = config.services.prometheus.exporters;
      in
      lib.recursiveUpdate secret.flake.nixosModules.monitoring {
        services.prometheus = {
          enable = true;
          port = cfg.prometheusPort;
          listenAddress = "127.0.0.1";
          retentionTime = cfg.prometheusRetentionTime;
          extraFlags = [
            "--storage.tsdb.retention.size=${cfg.prometheusRetentionSize}"
          ]
          ++ lib.optional cfg.prometheusEnableAdminApi "--web.enable-admin-api";
          globalConfig = {
            scrape_interval = "15s";
            evaluation_interval = "15s";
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
              job_name = "node";
              static_configs = [
                {
                  targets = [ "127.0.0.1:${toString exporters.node.port}" ];
                }
              ];
            }
            {
              job_name = "smartctl";
              static_configs = [
                {
                  targets = [ "127.0.0.1:${toString exporters.smartctl.port}" ];
                }
              ];
            }
          ]
          ++ lib.optional exporters.process.enable {
            job_name = "process";
            static_configs = [
              {
                targets = [ "127.0.0.1:${toString exporters.process.port}" ];
              }
            ];
          }
          ++ lib.optional exporters.zfs.enable {
            job_name = "zfs";
            static_configs = [
              {
                targets = [ "127.0.0.1:${toString exporters.zfs.port}" ];
              }
            ];
          }
          ++ lib.optional exporters.wireguard.enable {
            job_name = "wireguard";
            static_configs = [
              {
                targets = [ "127.0.0.1:${toString exporters.wireguard.port}" ];
              }
            ];
            metric_relabel_configs = lib.mapAttrsToList (name: host: {
              source_labels = [ "public_key" ];
              regex = lib.escapeRegex host.publicKey;
              target_label = "peer_name";
              replacement = name;
            }) network.hosts;
          };
        };

        services.grafana = {
          enable = true;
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
      };
  };

  perSystem =
    { pkgs, system, ... }:
    lib.optionalAttrs (system == "x86_64-linux") {
      checks.grafana-provisioning =
        let
          titanGrafana = self.nixosConfigurations.titan.config.services.grafana;
          settingsFormatIni = pkgs.formats.ini {
            listToValue = lib.concatMapStringsSep " " (lib.generators.mkValueStringDefault { });
            mkKeyValue = lib.generators.mkKeyValueDefault {
              mkValueString = v: if v == null then "" else lib.generators.mkValueStringDefault { } v;
            } "=";
          };
          testConfigIni = settingsFormatIni.generate "grafana-test-config.ini" (
            lib.recursiveUpdate titanGrafana.settings {
              server.http_port = 13001;
              security.secret_key = "test-secret-key-for-nix-check";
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
                  url = "http://127.0.0.1:${toString self.nixosConfigurations.titan.config.services.monitoring.prometheusPort}";
                  isDefault = true;
                }
              ];
            }
          );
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
            ];
          }
          ''
            set -euo pipefail

            PID=""
            cleanup() {
              if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
                kill "$PID" 2>/dev/null || true
                wait "$PID" 2>/dev/null || true
              fi
              PID=""
            }
            trap cleanup EXIT

            run_grafana_and_check() {
              local work_dir="$1"
              local prov_dir="$2"
              local expect_uid="$3"
              local log_file="$work_dir/grafana.log"

              mkdir -p "$work_dir"/{data,logs,plugins}
              ln -sfn ${titanGrafana.package}/share/grafana/conf "$work_dir/conf"

              GF_PATHS_DATA="$work_dir/data" \
              GF_PATHS_LOGS="$work_dir/logs" \
              GF_PATHS_PLUGINS="$work_dir/plugins" \
              GF_PATHS_PROVISIONING="$prov_dir" \
              GF_DATABASE_PATH="$work_dir/data/grafana.db" \
              GF_PLUGINS_PREINSTALL_DISABLED=true \
                ${lib.getExe titanGrafana.package} server -homepath "$work_dir" -config ${testConfigIni} >"$log_file" 2>&1 &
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

                local dash_json
                dash_json="$(curl -sf "''${auth_args[@]}" "http://127.0.0.1:13001/api/search?type=dash-db")"
                local dash_count
                dash_count="$(echo "$dash_json" | jq 'length')"
                echo "Dashboard count: $dash_count"
                if [ "$dash_count" -lt 9 ]; then
                  echo "Expected at least 9 dashboards, got: $dash_count" >&2
                  echo "$dash_json" >&2
                  exit 1
                fi

                for uid in home processes hardware zfs wireguard cve prometheus; do
                  if ! echo "$dash_json" | jq -e --arg uid "$uid" 'any(.[]; .uid == $uid)' >/dev/null; then
                    echo "Missing expected dashboard UID: $uid" >&2
                    echo "$dash_json" >&2
                    exit 1
                  fi
                done
              fi

              cleanup
            }

            echo "=== Test 1: Fresh DB provisioning ==="
            run_grafana_and_check "$TMPDIR/fresh" "${titanGrafana.settings.paths.provisioning}" "prometheus"

            echo "=== Test 2: Upgrade from legacy UID-less Prometheus datasource ==="
            run_grafana_and_check "$TMPDIR/upgrade" "${legacyProv}" ""
            run_grafana_and_check "$TMPDIR/upgrade" "${titanGrafana.settings.paths.provisioning}" "prometheus"

            echo "OK: fresh and legacy-upgrade Grafana provisioning checks passed" > $out
          '';
    };
}
