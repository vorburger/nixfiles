let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  secretGithubToken = mkSecret {
    name = "enola-github-token";
    moduleName = "_enola_github_token";
    mode = "0400";
    owner = "enola-builder";
    group = "enola-builder";
  };
  secretOrigin = mkSecret {
    name = "enola-origin-secret";
    moduleName = "_enola_origin_secret";
    mode = "0400";
    owner = "root";
    group = "root";
  };
in
_: {
  flake.secretRules =
    recipients:
    (secretGithubToken.flake.secretRules recipients) // (secretOrigin.flake.secretRules recipients);

  flake.nixosModules.enola = mkService {
    name = "enola";
    description = "Enola Java server service";
    extraOptions =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        port = lib.mkOption {
          type = lib.types.port;
          default = 2609;
          description = "Port on which the Enola server will listen.";
        };
        jarPath = lib.mkOption {
          type = lib.types.path;
          default = "/var/lib/enola/server/enola.jar";
          description = "Absolute path to the deployed enola.jar fat JAR file.";
        };
        uiDir = lib.mkOption {
          type = lib.types.path;
          default = "/var/lib/enola/ui";
          description = "Absolute path to the deployed frontend UI assets directory.";
        };
        dataDir = lib.mkOption {
          type = lib.types.path;
          default = "/var/lib/enola/data";
          description = "Working directory and data directory for the Enola server.";
        };
        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.openjdk25_headless;
          defaultText = lib.literalExpression "pkgs.openjdk25_headless";
          description = "Java package used to execute the Enola JAR.";
        };
        extraArgs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra arguments to pass to the java -jar command after server and port.";
        };
        uiUrl = lib.mkOption {
          type = lib.types.str;
          default = "https://vaish.home.vorburger.ch";
          description = "Public origin URL for the Enola UI (passed as UI_URL to enola.service and API_URL to enola-builder).";
        };
        authMode = lib.mkOption {
          type = lib.types.enum [
            "proxy-headers"
            "clerk"
          ];
          default = "proxy-headers";
          description = "Authentication mode passed as ENOLA_AUTH_MODE (proxy-headers maps to VITE_AUTH_MODE=proxy in enola-builder).";
        };
        defaultUserRoles = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "byok" ];
          description = "Default roles assigned to newly auto-provisioned users in proxy-headers mode via ENOLA_DEFAULT_USER_ROLES.";
        };
        logoutUrl = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default =
            if config.services.tinyauth-extra.enable or false then
              "${config.services.tinyauth-extra.appUrl}/logout"
            else
              null;
          defaultText = lib.literalExpression ''if config.services.tinyauth-extra.enable then "''${config.services.tinyauth-extra.appUrl}/logout" else null'';
          description = "Logout URL passed as VITE_AUTH_LOGOUT_URL when building enola2ui.";
        };
        environment = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          description = "Additional environment variables for enola.service.";
        };
        builder = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Whether to enable the scheduled automated enola-builder systemd service and timer.";
          };
          calendar = lib.mkOption {
            type = lib.types.str;
            default = "hourly";
            description = "systemd timer OnCalendar schedule for the builder.";
          };
        };
      };
    content =
      {
        cfg,
        lib,
        pkgs,
        ...
      }:
      let
        builderScript = pkgs.writeShellApplication {
          name = "enola-builder-run";
          runtimeInputs = with pkgs; [
            bash
            git
            coreutils
            findutils
            nix
            direnv
            rsync
            systemd
            cfg.package
          ];
          text = ''
            set -euo pipefail
            # Do *NOT* -x yet, to prevent token from landing in journal!

            # Authenticate git with GitHub token secret without requiring interactive YubiKey
            if [ -f /run/secrets/enola-github-token ]; then
              TOKEN=$(tr -d '\n\r ' </run/secrets/enola-github-token)
              export GH_TOKEN="$TOKEN"
              export GITHUB_TOKEN="$TOKEN"
              git config --global url."https://x-access-token:''${TOKEN}@github.com/".insteadOf "https://github.com/"
            fi

            set -x
            # Prevent detached git gc/maintenance from being killed by systemd on oneshot exit
            git config --global gc.autoDetach false
            git config --global maintenance.autoDetach false

            WORK_DIR="/var/lib/enola-builder"
            cd "$WORK_DIR"

            sync_repo() {
              local dir="$1"
              local url="$2"
              if [ ! -d "$dir/.git" ]; then
                rm -rf "$dir"
                git clone "$url" "$dir"
              fi
              cd "$dir" || return 1
              find .git -name '*.lock' -delete
              git fetch --prune origin
              # Discard any local build-generated modifications (e.g. tracked->gitignored
              # files like src/docs-data.generated.ts) and follow origin/main cleanly.
              git checkout -f -B main origin/main
              # Remove stale untracked non-ignored files while preserving gitignored caches
              # (node_modules, .direnv, .gradle, build, .turbo).
              git clean -fd
              direnv allow .
            }

            sync_repo "$WORK_DIR/enola2" "https://github.com/enola-dev/enola2.git"
            sync_repo "$WORK_DIR/enola2ui" "https://github.com/enola-dev/enola2ui.git"

            export API_URL=${lib.escapeShellArg cfg.uiUrl}
            export VITE_AUTH_MODE=${
              lib.escapeShellArg (if cfg.authMode == "proxy-headers" then "proxy" else "clerk")
            }
            export VITE_AUTH_LOGOUT_URL=${
              lib.escapeShellArg (if cfg.logoutUrl != null then cfg.logoutUrl else "")
            }

            cd "$WORK_DIR/enola2"
            ./scripts/deploy
          '';
        };
      in
      {
        age.secrets = lib.mkMerge [
          secretOrigin.flake.nixosModules._enola_origin_secret.age.secrets
          (lib.mkIf cfg.builder.enable secretGithubToken.flake.nixosModules._enola_github_token.age.secrets)
        ];

        users.users.enola = {
          isSystemUser = true;
          group = "enola";
          home = "/var/lib/enola";
          description = "Enola service daemon user";
        };
        users.groups.enola = { };

        users.users.enola-builder = {
          isSystemUser = true;
          group = "enola-builder";
          extraGroups = [ "enola" ];
          home = "/var/lib/enola-builder";
          createHome = true;
          description = "Enola builder and deployment daemon user";
        };
        users.groups.enola-builder = { };

        security.polkit.enable = true;
        security.polkit.extraConfig = ''
          polkit.addRule(function(action, subject) {
            if (action.id == "org.freedesktop.systemd1.manage-units" &&
                action.lookup("unit") == "enola.service" &&
                (subject.user == "enola-builder" || subject.user == "vorburger")) {
              return polkit.Result.YES;
            }
          });
        '';

        systemd.tmpfiles.rules = [
          "d /var/lib/enola 0755 enola enola -"
          "d /var/lib/enola/server 0775 enola-builder enola -"
          "d ${cfg.uiDir} 0775 enola-builder enola -"
          "d ${cfg.dataDir} 0700 enola enola -"
          "d /var/lib/enola-builder 0700 enola-builder enola-builder -"
        ];

        systemd.services.enola = {
          description = "Enola Java Server";
          wantedBy = [ "multi-user.target" ];
          after = [
            "network.target"
            "agenix.service"
          ];
          restartTriggers = [ ../../secrets/encrypted/enola-origin-secret.age ];
          environment = {
            ENOLA_AUTH_MODE = cfg.authMode;
            UI_URL = cfg.uiUrl;
          }
          // lib.optionalAttrs (cfg.defaultUserRoles != [ ]) {
            ENOLA_DEFAULT_USER_ROLES = lib.concatStringsSep "," cfg.defaultUserRoles;
          }
          // cfg.environment;
          serviceConfig = {
            Type = "simple";
            User = "enola";
            Group = "enola";
            WorkingDirectory = cfg.dataDir;
            EnvironmentFile = [ "/run/secrets/enola-origin-secret" ];
            ExecStart = "${cfg.package}/bin/java -jar ${cfg.jarPath} server ${toString cfg.port} ${lib.escapeShellArgs cfg.extraArgs}";
            Restart = "on-failure";
            RestartSec = "5s";
          };
        };

        systemd.services.enola-builder = lib.mkIf cfg.builder.enable {
          description = "Enola Automated Build and Deployment";
          after = [
            "network.target"
            "agenix.service"
          ];
          path = with pkgs; [
            bash
            coreutils
            findutils
            git
            nix
            direnv
            rsync
            systemd
            cfg.package
          ];
          serviceConfig = {
            Type = "oneshot";
            User = "enola-builder";
            Group = "enola-builder";
            WorkingDirectory = "/var/lib/enola-builder";
            ExecStart = "${builderScript}/bin/enola-builder-run";
            ExecStartPost = "+${pkgs.systemd}/bin/systemctl try-restart enola.service";
          };
        };

        systemd.timers.enola-builder = lib.mkIf cfg.builder.enable {
          description = "Periodic Enola Build and Deployment Timer";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = cfg.builder.calendar;
            Persistent = true;
          };
        };
      };
  };
}
