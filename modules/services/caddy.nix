let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  secret = mkSecret {
    name = "caddy-gcp-sa";
    moduleName = "caddy-extra";
    mode = "0400";
    owner = "caddy";
    group = "caddy";
  };
in
{ lib, ... }:
lib.recursiveUpdate secret {
  flake.nixosModules.caddy-extra = mkService {
    name = "caddy-extra";
    description = "Caddy web server for homelab";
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

          extraConfig = lib.mkIf config.services.tinyauth-extra.enable ''
            # Reusable forward_auth snippet backed by Tinyauth + Pocket ID.
            # IMPORTANT: Always import inside a `route { ... }` block so stripping
            # client-supplied Remote-* headers runs strictly before `forward_auth`.
            (homelab_auth) {
              request_header -Remote-User
              request_header -Remote-Name
              request_header -Remote-Email
              request_header -Remote-Groups
              request_header -Remote-Sub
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
                      import homelab_auth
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
              # Enola2 UI & API (https://vaish.home.vorburger.ch)
              "vaish.home.vorburger.ch".extraConfig = ''
                handle /v1/* {
                  reverse_proxy :2609
                }
                handle /widget/* {
                  reverse_proxy :2609
                }
                handle {
                  root * /var/lib/enola/ui
                  try_files {path} /index.html
                  file_server
                }
              '';
            }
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
          ];
          # Auth: Passkey SSO via Pocket ID (id.home.vorburger.ch) + Tinyauth (auth.home.vorburger.ch) + (homelab_auth);
          # currently wired on hello.home.vorburger.ch; next: integrate vaish.home.vorburger.ch and other homelab apps.
          # TODO Services overview welcome sort of page; static, or auto-generated?
          # TODO http://localhost/ should show ^^^ it
          # TODO http://home.vorburger.ch/ should show ^^^ it
          # TODO http://titan.home.vorburger.ch/ should show ^^^ it

          # TLS DNS challenge for Caddy's magic ACME (Let's Encrypt) certificates
          package = pkgs.caddy.withPlugins {
            plugins = [ "github.com/caddy-dns/googleclouddns@v1.1.0" ];
            hash = "sha256-umFtfmCKlkDHOBcvd3TULodegnLkwg3wiD01q92qqLM=";
          };
          globalConfig = ''
            acme_dns googleclouddns {
              gcp_project "dns-vorburger"
            }
          '';
        };

        systemd.services.caddy.serviceConfig.Environment = [
          "GCP_PROJECT=dns-vorburger"
          "GOOGLE_APPLICATION_CREDENTIALS=/run/secrets/caddy-gcp-sa"
          "GCP_APPLICATION_CREDENTIALS=/run/secrets/caddy-gcp-sa"
        ];
      };
  };
}
