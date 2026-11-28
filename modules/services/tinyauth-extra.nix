let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  secret = mkSecret {
    name = "tinyauth-env";
    moduleName = "tinyauth-extra";
    hosts = [ "titan" ];
  };
in
{ lib, ... }:
lib.recursiveUpdate secret {
  flake.nixosModules.tinyauth-extra = mkService {
    name = "tinyauth-extra";
    description = "Tinyauth forward-auth proxy for Caddy";
    extraOptions =
      { lib, ... }:
      {
        appUrl = lib.mkOption {
          type = lib.types.str;
          default = "https://auth.home.vorburger.ch";
          description = "Public URL where Tinyauth is accessible.";
        };
        pocketIdUrl = lib.mkOption {
          type = lib.types.str;
          default = "https://id.home.vorburger.ch";
          description = "Public base URL of the Pocket ID OIDC provider.";
        };
        address = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Address for Tinyauth to bind to.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 3030;
          description = "Port for Tinyauth to listen on.";
        };
      };
    content =
      { cfg, ... }:
      lib.recursiveUpdate secret.flake.nixosModules.tinyauth-extra {
        services.tinyauth = {
          enable = true;
          environmentFile = "/run/secrets/tinyauth-env";
          settings = {
            APPURL = cfg.appUrl;
            SERVER_ADDRESS = cfg.address;
            SERVER_PORT = cfg.port;
            ANALYTICS_ENABLED = false;
            LABELPROVIDER = "none";
            AUTH_SECURECOOKIE = true;
            AUTH_TRUSTEDPROXIES = "127.0.0.1/32,::1/128";
            OAUTH_AUTOREDIRECT = "pocketid";
            OAUTH_PROVIDERS_POCKETID_NAME = "Pocket ID";
            OAUTH_PROVIDERS_POCKETID_AUTHURL = "${cfg.pocketIdUrl}/authorize";
            OAUTH_PROVIDERS_POCKETID_TOKENURL = "${cfg.pocketIdUrl}/api/oidc/token";
            OAUTH_PROVIDERS_POCKETID_USERINFOURL = "${cfg.pocketIdUrl}/api/oidc/userinfo";
            OAUTH_PROVIDERS_POCKETID_REDIRECTURL = "${cfg.appUrl}/api/oauth/callback/pocketid";
            OAUTH_PROVIDERS_POCKETID_SCOPES = "openid,email,profile,groups";
          };
        };

        systemd.services.tinyauth.restartTriggers = [
          ../../secrets/encrypted/tinyauth-env.age
        ];
      };
  };
}
