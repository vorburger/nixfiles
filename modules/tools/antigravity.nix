let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  secretGithubPat = mkSecret {
    name = "github-mcp-pat";
    moduleName = "antigravity";
    owner = "vorburger";
    mode = "0400";
    hosts = [
      "ixo"
      "titan"
    ];
  };
  secretCloudSeo = mkSecret {
    name = "cloud-seo";
    moduleName = "antigravity";
    owner = "vorburger";
    mode = "0400";
    hosts = [
      "ixo"
      "titan"
    ];
  };
in
{ lib, ... }:
{
  flake-file.inputs.antigravity.url = "github:Hy4ri/antigravity-flake";
  flake-file.inputs.antigravity.inputs.nixpkgs.follows = "nixpkgs";

  flake.secretRules =
    recipients:
    (secretGithubPat.flake.secretRules recipients) // (secretCloudSeo.flake.secretRules recipients);

  flake.nixosModules.antigravity =
    _:
    lib.mkMerge [
      secretGithubPat.flake.nixosModules.antigravity
      secretCloudSeo.flake.nixosModules.antigravity
      {
        home-manager.users.vorburger =
          { lib, pkgs, ... }:
          let
            githubMcpWrapper = pkgs.writeShellApplication {
              name = "github-mcp-server-wrapper";
              runtimeInputs = [
                pkgs.coreutils
                pkgs.github-mcp-server
              ];
              text = ''
                secret_file="/run/secrets/github-mcp-pat"
                if [ ! -r "$secret_file" ]; then
                  echo "Error: $secret_file is missing or unreadable (is ragenix configured on this host?)" >&2
                  exit 1
                fi
                GITHUB_PERSONAL_ACCESS_TOKEN="$(tr -d '\n\r ' < "$secret_file")"
                export GITHUB_PERSONAL_ACCESS_TOKEN
                export GITHUB_TOOLSETS="default,actions,discussions"
                exec github-mcp-server stdio "$@"
              '';
            };

            githubMcpPatCheck = pkgs.writeShellApplication {
              name = "github-mcp-pat-expiry-check";
              runtimeInputs = [
                pkgs.coreutils
                pkgs.curl
                pkgs.gawk
                pkgs.gnugrep
                pkgs.gnused
                pkgs.libnotify
              ];
              text = ''
                secret_file="/run/secrets/github-mcp-pat"
                warn_days=14

                if [ ! -r "$secret_file" ]; then
                  echo "Skipping check: $secret_file is not readable." >&2
                  exit 0
                fi

                pat="$(tr -d '\n\r ' < "$secret_file")"
                if [ -z "$pat" ]; then
                  msg="GitHub MCP PAT in $secret_file is empty. Set it via: ragenix -e secrets/encrypted/github-mcp-pat.age && nh os switch ."
                  echo "ERROR: $msg" >&2
                  notify-send -u critical "GitHub MCP PAT is empty" "$msg" || true
                  exit 1
                fi

                if ! headers="$(
                  printf 'header = "Authorization: Bearer %s"\n' "$pat" \
                    | curl -sS -D - -o /dev/null --max-time 15 --config - https://api.github.com/user 2>&1
                )"; then
                  echo "GitHub MCP PAT check skipped (network/curl unavailable): $headers"
                  exit 0
                fi

                status="$(printf '%s\n' "$headers" | tr -d '\r' | awk '/^HTTP\// { code = $2 } END { print code }')"
                if [ -z "$status" ] || [ "$status" = "000" ]; then
                  echo "GitHub MCP PAT check skipped (no HTTP status received)."
                  exit 0
                fi

                if [ "$status" = "401" ]; then
                  msg="GitHub MCP PAT expired or revoked (HTTP 401). Rotate with: ragenix -e secrets/encrypted/github-mcp-pat.age && nh os switch ."
                  echo "ERROR: $msg" >&2
                  notify-send -u critical "GitHub MCP PAT Expired (HTTP 401)" "$msg" || true
                  exit 1
                fi

                if [ "$status" != "200" ]; then
                  echo "Warning: unexpected HTTP $status from https://api.github.com/user (skipping expiry parse)." >&2
                  exit 0
                fi

                expiry="$(
                  printf '%s\n' "$headers" \
                    | tr -d '\r' \
                    | { grep -i '^github-authentication-token-expiration:' || true; } \
                    | head -n1 \
                    | sed 's/^[^:]*:[[:space:]]*//'
                )"

                if [ -z "$expiry" ]; then
                  echo "Warning: GitHub MCP PAT has no expiration header (consider setting an expiry date)." >&2
                  exit 0
                fi

                expiry_epoch="$(date -d "$expiry" +%s)"
                now_epoch="$(date +%s)"
                days_left="$(( (expiry_epoch - now_epoch) / 86400 ))"

                if [ "$days_left" -le "$warn_days" ]; then
                  msg="GitHub MCP PAT expires in ''${days_left} day(s) (''${expiry}). Rotate with: ragenix -e secrets/encrypted/github-mcp-pat.age && nh os switch ."
                  echo "WARNING: $msg" >&2
                  notify-send -u normal "GitHub MCP PAT Expiring Soon (''${days_left}d)" "$msg" || true
                  exit 1
                fi

                echo "GitHub MCP PAT OK (''${days_left} days remaining; expires ''${expiry})."
              '';
            };

            gitCredentialGithubAgent = pkgs.writeShellApplication {
              name = "git-credential-github-agent";
              runtimeInputs = [ pkgs.coreutils ];
              text = ''
                # Scoped Git credential helper for https://github.com/vorburger-agent/*
                if [ "''${1:-}" != "get" ]; then
                  exit 0
                fi

                protocol=""
                host=""
                path=""
                while IFS='=' read -r key value || [ -n "$key" ]; do
                  [ -z "$key" ] && break
                  case "$key" in
                    protocol) protocol="$value" ;;
                    host) host="$value" ;;
                    path) path="$value" ;;
                  esac
                done

                if [ "$protocol" != "https" ] || [ "$host" != "github.com" ]; then
                  exit 0
                fi

                case "$path" in
                  vorburger-agent/*) ;;
                  *) exit 0 ;;
                esac

                secret_file="/run/secrets/github-mcp-pat"
                if [ ! -r "$secret_file" ]; then
                  exit 0
                fi

                pat="$(tr -d '\n\r ' < "$secret_file")"
                if [ -z "$pat" ]; then
                  exit 0
                fi

                printf 'username=vorburger-agent\npassword=%s\n' "$pat"
              '';
            };
          in
          {
            xdg.configFile."git/config".text = ''
              # Scoped HTTPS credential helper for the dedicated GitHub Machine Account.
              # Reuses /run/secrets/github-mcp-pat strictly for https://github.com/vorburger-agent/*;
              # personal vorburger/* SSH pushes remain YubiKey-protected.
              [credential "https://github.com"]
                useHttpPath = true

              [credential "https://github.com/vorburger-agent"]
                helper =
                helper = ${gitCredentialGithubAgent}/bin/git-credential-github-agent
            '';

            home.activation.antigravity-mcp-config = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              ${pkgs.coreutils}/bin/mkdir -p "$HOME/.gemini/config" "$HOME/.gemini/antigravity" "$HOME/.gemini/antigravity-ide"
              ${pkgs.jq}/bin/jq -n \
                '{
                  mcpServers: {
                    nix: {
                      command: "nix",
                      args: ["run", "github:utensils/mcp-nixos", "--"]
                    },
                    context7: {
                      serverUrl: "https://mcp.context7.com/mcp",
                      headers: {
                        Accept: "application/json, text/event-stream"
                      }
                    },
                    # Note: We cannot use remote "https://api.githubcopilot.com/mcp/" because GitHub
                    # does not support OAuth Dynamic Client Registration (RFC 7591) and drops raw-PAT
                    # SSE stream subscriptions with "session not found". Running github-mcp-server
                    # locally via stdio through githubMcpWrapper reads /run/secrets/github-mcp-pat
                    # from tmpfs RAM at launch so no plaintext PAT is ever written to disk, and
                    # authenticates as the dedicated GitHub Machine Account.
                    github: {
                      command: "${githubMcpWrapper}/bin/github-mcp-server-wrapper",
                      args: []
                    },
                    "google-analytics": {
                      command: "${pkgs.uv}/bin/uvx",
                      args: ["analytics-mcp"],
                      env: {
                        GOOGLE_APPLICATION_CREDENTIALS: "/run/secrets/cloud-seo"
                      }
                    },
                    "google-search-console": {
                      command: "${pkgs.uv}/bin/uvx",
                      args: ["mcp-search-console"],
                      env: {
                        GSC_CREDENTIALS_PATH: "/run/secrets/cloud-seo",
                        GSC_ALLOW_DESTRUCTIVE: "true"
                      }
                    }
                  }
                }' > "$HOME/.gemini/config/mcp_config.json.tmp"
              ${pkgs.coreutils}/bin/chmod 600 "$HOME/.gemini/config/mcp_config.json.tmp"
              ${pkgs.coreutils}/bin/mv "$HOME/.gemini/config/mcp_config.json.tmp" "$HOME/.gemini/config/mcp_config.json"
              ${pkgs.coreutils}/bin/ln -sfn "$HOME/.gemini/config/mcp_config.json" "$HOME/.gemini/antigravity/mcp_config.json"
              ${pkgs.coreutils}/bin/ln -sfn "$HOME/.gemini/config/mcp_config.json" "$HOME/.gemini/antigravity-ide/mcp_config.json"
            '';

            systemd.user.services.github-mcp-pat-expiry-check = {
              Unit = {
                Description = "Check GitHub MCP PAT validity and expiration";
                ConditionPathExists = "/run/secrets/github-mcp-pat";
                After = [ "network-online.target" ];
              };
              Service = {
                Type = "oneshot";
                ExecStart = "${githubMcpPatCheck}/bin/github-mcp-pat-expiry-check";
              };
            };

            systemd.user.timers.github-mcp-pat-expiry-check = {
              Unit = {
                Description = "Daily check for GitHub MCP PAT expiration";
              };
              Timer = {
                OnCalendar = "daily";
                RandomizedDelaySec = "1h";
                Persistent = true;
              };
              Install = {
                WantedBy = [ "timers.target" ];
              };
            };
          };
      }
    ];
}
