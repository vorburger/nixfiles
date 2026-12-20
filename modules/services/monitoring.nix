let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  secret = mkSecret {
    name = "grafana";
    moduleName = "monitoring";
    mode = "0440";
    group = "grafana";
    hosts = [ "titan" ];
  };
in
{ lib, ... }:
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
      in
      lib.recursiveUpdate secret.flake.nixosModules.monitoring {
        services.prometheus = {
          enable = true;
          port = cfg.prometheusPort;
          listenAddress = "127.0.0.1";
          scrapeConfigs = [
            {
              job_name = "node";
              static_configs = [
                {
                  targets = [ "127.0.0.1:9100" ];
                }
              ];
            }
            {
              job_name = "smartctl";
              static_configs = [
                {
                  targets = [ "127.0.0.1:9633" ];
                }
              ];
            }
          ];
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
          }
          // lib.optionalAttrs useProxyAuth {
            users = {
              auto_assign_org_role = "Admin";
            };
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
            datasources.settings.datasources = [
              {
                name = "Prometheus";
                type = "prometheus";
                url = "http://127.0.0.1:${toString cfg.prometheusPort}";
                isDefault = true;
              }
            ];
            dashboards.settings.providers = [
              {
                name = "default";
                options.path = pkgs.linkFarm "grafana-dashboards" [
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
}
