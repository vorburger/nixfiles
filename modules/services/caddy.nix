let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  secret = mkSecret {
    name = "caddy-gcp-sa";
    moduleName = "caddy-extra";
    mode = "0400";
    owner = "caddy";
    group = "caddy";
    hosts = [ "titan" ];
  };
in
{ lib, ... }:
lib.recursiveUpdate secret {
  flake.nixosModules.caddy-extra = mkService {
    name = "caddy-extra";
    description = "Caddy reverse proxy and web server";
    content =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      lib.recursiveUpdate secret.flake.nixosModules.caddy-extra {
        # https://wiki.nixos.org/wiki/Caddy
        services.caddy = {
          enable = true;
          openFirewall = true;
          environmentFile = lib.mkIf config.services.enola.enable "/run/secrets/enola-origin-secret";

          extraConfig = lib.mkIf config.services.tinyauth-extra.enable ''
            # Strip client-supplied Remote-* headers.
            # IMPORTANT: Always import inside a `route { ... }` block so stripping
            # runs strictly before `forward_auth` or `reverse_proxy`.
            (strip_remote_headers) {
              request_header -Remote-User
              request_header -Remote-Name
              request_header -Remote-Email
              request_header -Remote-Groups
              request_header -Remote-Sub
            }

            # Reusable forward_auth snippet backed by Tinyauth + Pocket ID.
            # IMPORTANT: Always import inside a `route { ... }` block so stripping
            # client-supplied Remote-* headers runs strictly before `forward_auth`.
            (sso_auth) {
              import strip_remote_headers
              forward_auth ${config.services.tinyauth-extra.address}:${toString config.services.tinyauth-extra.port} {
                uri /api/auth/caddy
                copy_headers Remote-User Remote-Name Remote-Email Remote-Groups Remote-Sub
              }
            }
          '';

          virtualHosts = lib.mkMerge [
            {
              "hello.home.vorburger.ch".extraConfig =
                if config.services.tinyauth-extra.enable then
                  ''
                    route {
                      import sso_auth
                      header Content-Type "text/plain; charset=utf-8"
                      respond <<EOF
                      hello, caddy!
                      Remote-User: {http.request.header.Remote-User}
                      Remote-Name: {http.request.header.Remote-Name}
                      Remote-Email: {http.request.header.Remote-Email}
                      Remote-Groups: {http.request.header.Remote-Groups}
                      Remote-Sub: {http.request.header.Remote-Sub}
                      EOF 200
                    }
                  ''
                else
                  ''
                    respond "hello, caddy!"
                  '';
              # https://jellyfin.org/docs/general/post-install/networking/reverse-proxy/caddy/
              "vorbflix.home.vorburger.ch".extraConfig = ''
                reverse_proxy :8096
              '';
              # https://seerr.dev
              "seerr.home.vorburger.ch".extraConfig = ''
                reverse_proxy :5055
              '';
            }
            (lib.mkIf config.services.enola.enable {
              # Enola2 UI & API (https://vaish.home.vorburger.ch)
              "vaish.home.vorburger.ch".extraConfig =
                if config.services.tinyauth-extra.enable then
                  ''
                    @api_key {
                      path /v1/*
                      header X-API-Key *
                    }
                    handle @api_key {
                      route {
                        import strip_remote_headers
                        reverse_proxy 127.0.0.1:${toString config.services.enola.port} {
                          header_up X-Origin-Secret {$ORIGIN_SECRET}
                        }
                      }
                    }
                    handle {
                      route {
                        import sso_auth
                        handle {
                          @enola_backend path /v1/* /widget/* /ws
                          handle @enola_backend {
                            reverse_proxy 127.0.0.1:${toString config.services.enola.port} {
                              header_up X-Origin-Secret {$ORIGIN_SECRET}
                              header_up -Remote-Groups
                            }
                          }
                          handle {
                            root * ${config.services.enola.uiDir}
                            try_files {path} /index.html
                            file_server
                          }
                        }
                      }
                    }
                  ''
                else
                  ''
                    @enola_backend path /v1/* /widget/* /ws
                    handle @enola_backend {
                      reverse_proxy 127.0.0.1:${toString config.services.enola.port} {
                        header_up X-Origin-Secret {$ORIGIN_SECRET}
                      }
                    }
                    handle {
                      root * ${config.services.enola.uiDir}
                      try_files {path} /index.html
                      file_server
                    }
                  '';
            })
            (lib.mkIf config.services.pocket-id-extra.enable {
              "id.home.vorburger.ch".extraConfig = ''
                reverse_proxy ${config.services.pocket-id-extra.host}:${toString config.services.pocket-id-extra.port}
              '';
            })
            (lib.mkIf config.services.tinyauth-extra.enable {
              "auth.home.vorburger.ch".extraConfig = ''
                reverse_proxy ${config.services.tinyauth-extra.address}:${toString config.services.tinyauth-extra.port}
              '';
            })
            (lib.mkIf config.services.monitoring.enable {
              ${config.services.monitoring.hostName}.extraConfig =
                if config.services.tinyauth-extra.enable then
                  ''
                    route {
                      import sso_auth
                      reverse_proxy 127.0.0.1:${toString config.services.monitoring.grafanaPort}
                    }
                  ''
                else
                  ''
                    reverse_proxy 127.0.0.1:${toString config.services.monitoring.grafanaPort}
                  '';
            })
            (lib.mkIf config.services.ntfy.enable {
              ${config.services.ntfy.hostName}.extraConfig = ''
                reverse_proxy 127.0.0.1:${toString config.services.ntfy.port}
              '';
            })
          ];
          # Auth: Passkey SSO via Pocket ID (id.home.vorburger.ch) + Tinyauth (auth.home.vorburger.ch) + (sso_auth);
          # wired on hello.home.vorburger.ch, vaish.home.vorburger.ch, and grafana.home.vorburger.ch.
          # TODO Services overview welcome sort of page; static, or auto-generated?
          # TODO http://localhost/ should show ^^^ it
          # TODO http://home.vorburger.ch/ should show ^^^ it
          # TODO http://titan.home.vorburger.ch/ should show ^^^ it

          # TLS DNS challenge for Caddy's magic ACME (Let's Encrypt) certificates
          package = pkgs.caddy.withPlugins {
            plugins = [ "github.com/caddy-dns/googleclouddns@v1.1.0" ];
            hash = "sha256-V95zdh5QKeyQrTuYhOB+oP1Qk3/wYLsFq25Nrzz2Feo=";
          };
          globalConfig = ''
            acme_dns googleclouddns {
              gcp_project "dns-vorburger"
            }
          '';
        };

        systemd.services.caddy = {
          restartTriggers = lib.mkIf config.services.enola.enable [
            ../../secrets/encrypted/enola-origin-secret.age
          ];
          serviceConfig.Environment = [
            "GCP_PROJECT=dns-vorburger"
            "GOOGLE_APPLICATION_CREDENTIALS=/run/secrets/caddy-gcp-sa"
            "GCP_APPLICATION_CREDENTIALS=/run/secrets/caddy-gcp-sa"
          ];
        };
      };
  };
}
