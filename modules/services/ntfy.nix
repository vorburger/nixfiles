let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  secretEnv = mkSecret {
    name = "ntfy-env";
    moduleName = "_ntfy_env";
    mode = "0400";
    owner = "root";
    group = "root";
    hosts = [ "titan" ];
  };
in
{ lib, ... }:
{
  flake.secretRules = secretEnv.flake.secretRules;

  flake.nixosModules.ntfy = mkService {
    name = "ntfy";
    description = "Self-hosted ntfy push notification server";
    extraOptions =
      { lib, ... }:
      {
        hostName = lib.mkOption {
          type = lib.types.str;
          default = "ntfy.home.vorburger.ch";
          description = "Hostname served via Caddy on LAN and WireGuard.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 2586;
          description = "Localhost port for ntfy-sh to listen on.";
        };
      };
    content =
      { cfg, ... }:
      let
        secretExists = builtins.pathExists ../../secrets/encrypted/ntfy-env.age;
      in
      lib.mkMerge [
        (lib.mkIf secretExists secretEnv.flake.nixosModules._ntfy_env)
        {
          services.ntfy-sh = {
            enable = true;
            environmentFile = lib.mkIf secretExists "/run/secrets/ntfy-env";
            settings = {
              base-url = "https://${cfg.hostName}";
              listen-http = "127.0.0.1:${toString cfg.port}";
              behind-proxy = true;
              auth-default-access = "deny-all";
              enable-signup = false;
              enable-login = true;
            };
          };

          systemd.services.ntfy-sh.restartTriggers = lib.optionals secretExists [
            ../../secrets/encrypted/ntfy-env.age
          ];
        }
      ];
  };
}
