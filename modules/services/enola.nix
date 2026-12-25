let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  secretGithubToken = mkSecret {
    name = "enola-github-token";
    moduleName = "_enola_github_token";
    mode = "0400";
    owner = "enola-builder";
    group = "enola-builder";
    hosts = [ "titan" ];
  };
  secretOrigin = mkSecret {
    name = "enola-origin-secret";
    moduleName = "_enola_origin_secret";
    mode = "0400";
    owner = "root";
    group = "root";
    hosts = [ "titan" ];
  };
  secretAnonymousId = mkSecret {
    name = "enola-anonymous-id-secret";
    moduleName = "_enola_anonymous_id_secret";
    mode = "0400";
    owner = "root";
    group = "root";
    hosts = [ "titan" ];
  };
  gitAuthSnippet = ''
    # Purge any legacy persisted token rewrites from ~/.gitconfig so rotated tokens
    # are never shadowed by an earlier equal-length insteadOf entry.
    while IFS= read -r key; do
      [ -n "$key" ] || continue
      git config --global --remove-section "''${key%.insteadof}" || true
    done < <(git config --global --name-only --get-regexp '^url\.https://x-access-token:.*@github\.com/\.insteadof$' 2>/dev/null || true)

    GITHUB_TOKEN_FILE="''${ENOLA_GITHUB_TOKEN_FILE:-/run/secrets/enola-github-token}"
    # Authenticate git with GitHub token secret in-memory (never persisted to ~/.gitconfig)
    if [ -f "$GITHUB_TOKEN_FILE" ]; then
      TOKEN="$(tr -d '\n\r ' <"$GITHUB_TOKEN_FILE")"
      if [ -n "$TOKEN" ]; then
        export GH_TOKEN="$TOKEN"
        export GITHUB_TOKEN="$TOKEN"
        export GIT_CONFIG_COUNT=1
        export GIT_CONFIG_KEY_0="url.https://x-access-token:''${TOKEN}@github.com/.insteadOf"
        export GIT_CONFIG_VALUE_0="https://github.com/"
      fi
    fi
  '';
  gitRetrySnippet = ''
    GIT_NETWORK_MAX_ATTEMPTS="''${ENOLA_GIT_MAX_ATTEMPTS:-6}"
    GIT_NETWORK_RETRY_DELAY="''${ENOLA_GIT_RETRY_DELAY:-5}"

    run_git_with_retry() {
      local attempt=1
      local delay="$GIT_NETWORK_RETRY_DELAY"
      local rc=0
      while true; do
        if "$@"; then
          return 0
        else
          rc=$?
        fi
        if [ "$attempt" -ge "$GIT_NETWORK_MAX_ATTEMPTS" ]; then
          return "$rc"
        fi
        echo "enola-builder: '$*' failed (exit $rc, attempt $attempt/$GIT_NETWORK_MAX_ATTEMPTS); retrying in ''${delay}s..." >&2
        sleep "$delay"
        attempt=$((attempt + 1))
        if [ "$delay" -gt 0 ] && [ "$delay" -lt 15 ]; then
          delay=$((delay + 5))
        fi
      done
    }

    clone_repo_once() {
      rm -rf "$2" && git clone "$1" "$2"
    }
  '';
in
{ self, lib, ... }: {
  flake.secretRules =
    recipients:
    (secretGithubToken.flake.secretRules recipients)
    // (secretOrigin.flake.secretRules recipients)
    // (secretAnonymousId.flake.secretRules recipients);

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
        blobStoreUri = lib.mkOption {
          type = lib.types.str;
          default = "file://${toString config.services.enola.dataDir}/blobs";
          defaultText = lib.literalExpression ''"file://''${toString config.services.enola.dataDir}/blobs"'';
          description = "Content-addressable blob store URI passed as ENOLA_BLOB_STORE_URI to enola.service (file://..., gs://..., or s3://...).";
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
        ollamaHost = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default =
            if config.services.ollama.enable or false then
              let
                ollamaHostAddr =
                  if
                    builtins.elem (config.services.ollama.host or "127.0.0.1") [
                      "0.0.0.0"
                      "::"
                      "[::]"
                    ]
                  then
                    "127.0.0.1"
                  else
                    config.services.ollama.host or "127.0.0.1";
              in
              "http://${ollamaHostAddr}:${toString (config.services.ollama.port or 11434)}"
            else
              null;
          defaultText = lib.literalExpression ''if config.services.ollama.enable then "http://127.0.0.1:''${toString config.services.ollama.port}" else null'';
          description = "Ollama API base URL passed as OLLAMA_HOST to enola.service (auto-configured when services.ollama.enable is true).";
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
        config,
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
            ${gitAuthSnippet}

            set -x
            # Prevent detached git gc/maintenance from being killed by systemd on oneshot exit
            git config --global gc.autoDetach false
            git config --global maintenance.autoDetach false

            WORK_DIR="''${ENOLA_BUILDER_WORK_DIR:-/var/lib/enola-builder}"
            STATE_DIR="$WORK_DIR/.deploy-state"
            ENOLA_DIR="$WORK_DIR/enola2"
            ENOLA_UI_DIR="$WORK_DIR/enola2ui"
            ENOLA_REPO_URL="''${ENOLA_REPO_URL:-https://github.com/enola-dev/enola2.git}"
            ENOLA_UI_REPO_URL="''${ENOLA_UI_REPO_URL:-https://github.com/enola-dev/enola2ui.git}"
            DEFAULT_JAR_PATH=${lib.escapeShellArg (toString cfg.jarPath)}
            DEFAULT_UI_INDEX_PATH=${lib.escapeShellArg "${toString cfg.uiDir}/index.html"}
            JAR_PATH="''${ENOLA_JAR_PATH:-$DEFAULT_JAR_PATH}"
            UI_INDEX_PATH="''${ENOLA_UI_INDEX_PATH:-$DEFAULT_UI_INDEX_PATH}"

            mkdir -p "$WORK_DIR" "$STATE_DIR"
            cd "$WORK_DIR"

            ${gitRetrySnippet}

            sync_repo() {
              local dir="$1"
              local url="$2"
              local current_branch
              local current_head
              local target_head
              local status_output

              if [ ! -d "$dir/.git" ]; then
                run_git_with_retry clone_repo_once "$url" "$dir"
              fi
              cd "$dir" || return 1
              find .git -name '*.lock' -delete
              run_git_with_retry git fetch --prune --prune-tags --tags --force origin

              current_branch="$(git symbolic-ref --short -q HEAD || true)"
              current_head="$(git rev-parse HEAD)"
              target_head="$(git rev-parse origin/main)"
              status_output="$(git status --porcelain)"

              if [ "$current_branch" != "main" ] || [ "$current_head" != "$target_head" ] || [ -n "$status_output" ]; then
                # Discard any local build-generated modifications (e.g. tracked->gitignored
                # files like src/docs-data.generated.ts) and follow origin/main cleanly.
                git checkout -f -B main origin/main
                # Remove stale untracked non-ignored files while preserving gitignored caches
                # (node_modules, .direnv, .gradle, build, .turbo).
                git clean -fd
              fi
            }

            backend_state() {
              local rev
              local describe
              rev="$(git -C "$ENOLA_DIR" rev-parse HEAD)"
              describe="$(git -C "$ENOLA_DIR" describe --tags --always)"
              printf 'rev=%s\ndescribe=%s\n' "$rev" "$describe"
            }

            ui_state() {
              local rev
              local describe
              rev="$(git -C "$ENOLA_UI_DIR" rev-parse HEAD)"
              describe="$(git -C "$ENOLA_UI_DIR" describe --tags --always)"
              printf 'rev=%s\ndescribe=%s\napi_url=%s\nvite_auth_mode=%s\nvite_auth_logout_url=%s\n' \
                "$rev" "$describe" "$API_URL" "$VITE_AUTH_MODE" "$VITE_AUTH_LOGOUT_URL"
            }

            write_state() {
              local file="$1"
              local content="$2"
              printf '%s\n' "$content" >"$file.tmp"
              mv -f "$file.tmp" "$file"
            }

            sync_repo "$ENOLA_DIR" "$ENOLA_REPO_URL"
            sync_repo "$ENOLA_UI_DIR" "$ENOLA_UI_REPO_URL"

            export API_URL=${lib.escapeShellArg cfg.uiUrl}
            export VITE_AUTH_MODE=${
              lib.escapeShellArg (if cfg.authMode == "proxy-headers" then "proxy" else "clerk")
            }
            export VITE_AUTH_LOGOUT_URL=${
              lib.escapeShellArg (if cfg.logoutUrl != null then cfg.logoutUrl else "")
            }

            BACKEND_STATE_FILE="$STATE_DIR/backend.state"
            UI_STATE_FILE="$STATE_DIR/ui.state"

            CURRENT_BACKEND_STATE="$(backend_state)"
            CURRENT_UI_STATE="$(ui_state)"
            LAST_BACKEND_STATE="$(cat "$BACKEND_STATE_FILE" 2>/dev/null || true)"
            LAST_UI_STATE="$(cat "$UI_STATE_FILE" 2>/dev/null || true)"

            NEED_BACKEND=0
            NEED_UI=0

            if [ "''${FORCE_DEPLOY:-0}" = "1" ]; then
              NEED_BACKEND=1
              NEED_UI=1
            else
              if [ ! -f "$JAR_PATH" ] || [ "$CURRENT_BACKEND_STATE" != "$LAST_BACKEND_STATE" ]; then
                NEED_BACKEND=1
              fi
              if [ ! -f "$UI_INDEX_PATH" ] || [ "$CURRENT_UI_STATE" != "$LAST_UI_STATE" ]; then
                NEED_UI=1
              fi
            fi

            if [ "$NEED_BACKEND" -eq 0 ] && [ "$NEED_UI" -eq 0 ]; then
              echo "enola-builder: No git or config changes in enola2 or enola2ui; skipping build and deploy."
              exit 0
            fi

            (cd "$ENOLA_DIR" && direnv allow .)
            cd "$ENOLA_DIR"

            if [ "$NEED_UI" -eq 0 ]; then
              echo "enola-builder: Only enola2 changed; building backend only and skipping enola2ui."
              # Passing a non-directory UI_DIR makes enola2/scripts/deploy skip the UI build.
              UI_DIR=/dev/null ./scripts/deploy
              write_state "$BACKEND_STATE_FILE" "$(backend_state)"
            else
              echo "enola-builder: Changes detected (backend=$NEED_BACKEND, ui=$NEED_UI); running ./scripts/deploy."
              (cd "$ENOLA_UI_DIR" && direnv allow .)
              ./scripts/deploy
              write_state "$BACKEND_STATE_FILE" "$(backend_state)"
              write_state "$UI_STATE_FILE" "$(ui_state)"
            fi
          '';
        };
      in
      {
        age.secrets = lib.mkMerge [
          secretOrigin.flake.nixosModules._enola_origin_secret.age.secrets
          secretAnonymousId.flake.nixosModules._enola_anonymous_id_secret.age.secrets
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
        ]
        ++ lib.optional (
          cfg.blobStoreUri == "file://${toString cfg.dataDir}/blobs"
        ) "d ${cfg.dataDir}/blobs 0700 enola enola -";

        systemd.services.enola = {
          description = "Enola Java Server";
          wantedBy = [ "multi-user.target" ];
          after = [
            "network.target"
            "agenix.service"
          ]
          ++ lib.optional (
            cfg.ollamaHost != null && (config.services.ollama.enable or false)
          ) "ollama.service";
          restartTriggers = [
            ../../secrets/encrypted/enola-origin-secret.age
            ../../secrets/encrypted/enola-anonymous-id-secret.age
          ];
          environment = {
            ENOLA_AUTH_MODE = cfg.authMode;
            ENOLA_BLOB_STORE_URI = cfg.blobStoreUri;
            UI_URL = cfg.uiUrl;
          }
          // lib.optionalAttrs (cfg.ollamaHost != null) {
            OLLAMA_HOST = cfg.ollamaHost;
          }
          // cfg.environment;
          serviceConfig = {
            Type = "simple";
            User = "enola";
            Group = "enola";
            WorkingDirectory = cfg.dataDir;
            EnvironmentFile = [
              "/run/secrets/enola-origin-secret"
              "/run/secrets/enola-anonymous-id-secret"
            ];
            ExecStart = "${cfg.package}/bin/java -jar ${cfg.jarPath} server ${toString cfg.port} ${lib.escapeShellArgs cfg.extraArgs}";
            Restart = "on-failure";
            RestartSec = "5s";
          };
        };

        systemd.services.enola-builder = lib.mkIf cfg.builder.enable {
          description = "Enola Automated Build and Deployment";
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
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

  perSystem =
    { pkgs, system, ... }:
    lib.optionalAttrs (system == "x86_64-linux") {
      checks.enola-builder-git-auth =
        let
          testRunner = pkgs.writeShellScript "enola-builder-git-auth-test-runner" ''
            set -euo pipefail
            ${gitAuthSnippet}
            git config --global gc.autoDetach false
            git ls-remote --get-url https://github.com/enola-dev/enola2.git
          '';
        in
        pkgs.runCommand "enola-builder-git-auth-check"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
              pkgs.git
              pkgs.gnugrep
            ];
          }
          ''
            set -euo pipefail
            unset XDG_CONFIG_HOME
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME"

            # Seed legacy persisted insteadOf entries (including mixed-case) plus an unrelated setting.
            git config --global url."https://x-access-token:github_pat_OldExpiredMixedCase123@github.com/".insteadOf "https://github.com/"
            git config --global url."https://x-access-token:ghp_OlderToken456@github.com/".insteadOf "https://github.com/"
            git config --global user.name "KeepMe"

            TOKEN_FILE="$TMPDIR/token"
            printf 'github_pat_NewRotatedToken789\n' >"$TOKEN_FILE"

            RESOLVED_URL="$(ENOLA_GITHUB_TOKEN_FILE="$TOKEN_FILE" ${testRunner})"

            EXPECTED_URL="https://x-access-token:github_pat_NewRotatedToken789@github.com/enola-dev/enola2.git"
            if [ "$RESOLVED_URL" != "$EXPECTED_URL" ]; then
              echo "FAIL: expected resolved URL '$EXPECTED_URL', got '$RESOLVED_URL'" >&2
              exit 1
            fi

            for forbidden in OldExpiredMixedCase123 OlderToken456 NewRotatedToken789 x-access-token; do
              if grep -q "$forbidden" "$HOME/.gitconfig"; then
                echo "FAIL: found forbidden token string '$forbidden' in $HOME/.gitconfig" >&2
                cat "$HOME/.gitconfig" >&2
                exit 1
              fi
            done

            if [ "$(git config --global user.name)" != "KeepMe" ]; then
              echo "FAIL: unrelated git config user.name was lost" >&2
              exit 1
            fi

            # Ensure titan's configured enola-builder ExecStart and enola runtime config evaluate cleanly.
            test -n ${lib.escapeShellArg self.nixosConfigurations.titan.config.systemd.services.enola-builder.serviceConfig.ExecStart}
            test ${lib.escapeShellArg self.nixosConfigurations.titan.config.systemd.services.enola.environment.OLLAMA_HOST} = "http://127.0.0.1:11434"
            test ${lib.escapeShellArg self.nixosConfigurations.titan.config.systemd.services.enola.environment.ENOLA_BLOB_STORE_URI} = "file:///var/lib/enola/data/blobs"
            test ${lib.boolToString (builtins.elem "/run/secrets/enola-anonymous-id-secret" self.nixosConfigurations.titan.config.systemd.services.enola.serviceConfig.EnvironmentFile)} = true
            test ${lib.boolToString (builtins.hasAttr "enola-anonymous-id-secret" self.nixosConfigurations.titan.config.age.secrets)} = true
            test ${lib.escapeShellArg self.nixosConfigurations.titan.config.services.caddy.environmentFile} = "/run/secrets/enola-origin-secret"

            echo "OK: enola-builder git auth cleanup and in-memory rotation check passed" >"$out"
          '';

      checks.enola-builder-git-retry =
        let
          testRunner = pkgs.writeShellScript "enola-builder-git-retry-test-runner" ''
            set -euo pipefail
            ${gitRetrySnippet}
            run_git_with_retry "$@"
          '';
          flakyScript = pkgs.writeShellScript "enola-builder-flaky-test" ''
            set -euo pipefail
            count="$(cat "$COUNT_FILE" 2>/dev/null || echo 0)"
            count=$((count + 1))
            printf '%s\n' "$count" >"$COUNT_FILE"
            if [ "$count" -lt 3 ]; then
              exit 128
            fi
            exit 0
          '';
          alwaysFailScript = pkgs.writeShellScript "enola-builder-always-fail-test" ''
            set -euo pipefail
            count="$(cat "$COUNT_FILE" 2>/dev/null || echo 0)"
            count=$((count + 1))
            printf '%s\n' "$count" >"$COUNT_FILE"
            exit 128
          '';
        in
        pkgs.runCommand "enola-builder-git-retry-check"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
            ];
          }
          ''
            set -euo pipefail

            COUNT_FILE="$TMPDIR/count"

            : >"$COUNT_FILE"
            ENOLA_GIT_MAX_ATTEMPTS=3 ENOLA_GIT_RETRY_DELAY=0 COUNT_FILE="$COUNT_FILE" \
              ${testRunner} ${flakyScript}
            if [ "$(cat "$COUNT_FILE")" != "3" ]; then
              echo "FAIL: expected flaky command to run 3 times, got '$(cat "$COUNT_FILE")'" >&2
              exit 1
            fi

            : >"$COUNT_FILE"
            set +e
            ENOLA_GIT_MAX_ATTEMPTS=3 ENOLA_GIT_RETRY_DELAY=0 COUNT_FILE="$COUNT_FILE" \
              ${testRunner} ${alwaysFailScript}
            rc=$?
            set -e
            if [ "$rc" -ne 128 ]; then
              echo "FAIL: expected exit code 128, got $rc" >&2
              exit 1
            fi
            if [ "$(cat "$COUNT_FILE")" != "3" ]; then
              echo "FAIL: expected failing command to run 3 times, got '$(cat "$COUNT_FILE")'" >&2
              exit 1
            fi

            echo "OK: enola-builder git retry check passed" >"$out"
          '';
    };
}
