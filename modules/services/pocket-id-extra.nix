let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  secret = mkSecret {
    name = "pocket-id-encryption-key";
    moduleName = "pocket-id-extra";
    hosts = [ "titan" ];
  };
in
{ lib, ... }:
lib.recursiveUpdate secret {
  flake.nixosModules.pocket-id-extra = mkService {
    name = "pocket-id-extra";
    description = "Pocket ID passkey OIDC identity provider";
    extraOptions =
      { lib, ... }:
      {
        appUrl = lib.mkOption {
          type = lib.types.str;
          default = "https://id.home.vorburger.ch";
          description = "Public URL where Pocket ID is accessible.";
        };
        host = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Host interface address for Pocket ID to bind to.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 1411;
          description = "Port for Pocket ID to listen on.";
        };
      };
    content =
      { cfg, ... }:
      lib.recursiveUpdate secret.flake.nixosModules.pocket-id-extra {
        services.pocket-id = {
          enable = true;
          credentials = {
            ENCRYPTION_KEY = "/run/secrets/pocket-id-encryption-key";
          };
          settings = {
            APP_URL = cfg.appUrl;
            HOST = cfg.host;
            PORT = cfg.port;
            TRUST_PROXY = true;
            ANALYTICS_DISABLED = true;
          };
        };
      };
  };
}
