let
  inherit (import ../../lib/mk-service.nix) mkService;
  inherit (import ../../lib/network.nix) domain;
in
{
  flake.nixosModules.enola2-dev = mkService {
    name = "enola2-dev";
    description = "Caddy reverse proxy for local Enola2 development";
    extraOptions =
      { lib, ... }:
      {
        hostName = lib.mkOption {
          type = lib.types.str;
          default = "enola2-dev.home.vorburger.ch";
          description = "Caddy virtual host for local Enola2 development.";
        };
        uiPort = lib.mkOption {
          type = lib.types.port;
          default = 3000;
          description = "Local frontend dev server port.";
        };
        apiPort = lib.mkOption {
          type = lib.types.port;
          default = 7070;
          description = "Local backend dev server port.";
        };
        demoHostName = lib.mkOption {
          type = lib.types.str;
          default = "enola2-demo-dev.home.vorburger.ch";
          description = "Caddy virtual host for local Enola2 demo site development.";
        };
        demoPort = lib.mkOption {
          type = lib.types.port;
          default = 3002;
          description = "Local demo site dev server port.";
        };
        requireAuth = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Protect the dev vhost with Tinyauth + Pocket ID Passkey SSO.";
        };
      };
    content =
      {
        cfg,
        config,
        ...
      }:
      {
        assertions = [
          {
            assertion = config.services.caddy-extra.enable;
            message = "services.enola2-dev requires services.caddy-extra.enable = true.";
          }
          {
            assertion = !cfg.requireAuth || config.services.tinyauth-extra.enable;
            message = "services.enola2-dev.requireAuth = true requires services.tinyauth-extra.enable = true.";
          }
        ];

        services.caddy.virtualHosts = {
          ${cfg.hostName} = {
            useACMEHost = domain;
            extraConfig =
              if cfg.requireAuth then
                ''
                  route {
                    import strip_remote_headers
                    forward_auth ${config.services.tinyauth-extra.address}:${toString config.services.tinyauth-extra.port} {
                      uri /api/auth/caddy
                      header_up -Authorization
                      copy_headers Remote-User Remote-Name Remote-Email Remote-Sub
                    }
                    @enola_backend path /v1/* /widget/* /ws
                    handle @enola_backend {
                      reverse_proxy 127.0.0.1:${toString cfg.apiPort}
                    }
                    handle {
                      reverse_proxy 127.0.0.1:${toString cfg.uiPort} {
                        header_up X-Demo-Site-Origin https://${cfg.demoHostName}
                      }
                    }
                  }
                ''
              else
                ''
                  @enola_backend path /v1/* /widget/* /ws
                  handle @enola_backend {
                    reverse_proxy 127.0.0.1:${toString cfg.apiPort}
                  }
                  handle {
                    reverse_proxy 127.0.0.1:${toString cfg.uiPort} {
                      header_up X-Demo-Site-Origin https://${cfg.demoHostName}
                    }
                  }
                '';
          };

          ${cfg.demoHostName} = {
            useACMEHost = domain;
            extraConfig =
              if cfg.requireAuth then
                ''
                  route {
                    import strip_remote_headers
                    forward_auth ${config.services.tinyauth-extra.address}:${toString config.services.tinyauth-extra.port} {
                      uri /api/auth/caddy
                      header_up -Authorization
                      copy_headers Remote-User Remote-Name Remote-Email Remote-Sub
                    }
                    @enola_backend path /v1/* /widget/* /ws
                    handle @enola_backend {
                      reverse_proxy 127.0.0.1:${toString cfg.apiPort}
                    }
                    @enola_ui path /widget.js /widget /demos/* /src/* /components/* /lib/* /@* /node_modules/* /assets/* /favicon* /images/*
                    handle @enola_ui {
                      reverse_proxy 127.0.0.1:${toString cfg.uiPort}
                    }
                    handle {
                      reverse_proxy 127.0.0.1:${toString cfg.demoPort} {
                        header_up X-UI-Origin https://${cfg.hostName}
                      }
                    }
                  }
                ''
              else
                ''
                  @enola_backend path /v1/* /widget/* /ws
                  handle @enola_backend {
                    reverse_proxy 127.0.0.1:${toString cfg.apiPort}
                  }
                  @enola_ui path /widget.js /widget /demos/* /src/* /components/* /lib/* /@* /node_modules/* /assets/* /favicon* /images/*
                  handle @enola_ui {
                    reverse_proxy 127.0.0.1:${toString cfg.uiPort}
                  }
                  handle {
                    reverse_proxy 127.0.0.1:${toString cfg.demoPort} {
                      header_up X-UI-Origin https://${cfg.hostName}
                    }
                  }
                '';
          };
        };
      };
  };
}
