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
                # Workaround: disable MCP Apps interactive form deferral so write tools
                # (issue_write, create_pull_request, update_pull_request) execute directly
                # instead of returning an unrendered ui:// form in Antigravity.
                # See docs/docs/reference/github-mcp.md#mcp-apps-form-deferral-workaround
                exec github-mcp-server stdio --features=mcp_apps_disable_form_deferral "$@"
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

            # Workaround: Antigravity's built-in Linux terminal sandbox (sbox) does
            # not mount /nix/store, /run/current-system, /etc/static, or /etc/profiles
            # by default, causing:
            #   - sbox: exec /proc/self/exe: no such file or directory
            #   - sbox: installing certificate: localcert: no CA bundle found
            #   - remote error: run bash: exec: "bash": executable file not found in $PATH.
            #
            # Related issues & PR:
            #   - https://github.com/NixOS/nixpkgs/issues/593591
            #   - https://github.com/jacopone/antigravity-nix/issues/167
            #   - https://github.com/Hy4ri/antigravity-flake/pull/15
            #
            # Remove this activation block once either:
            #   1. Google updates sbox to mount NixOS system paths natively, or
            #   2. Hy4ri/antigravity-flake#15 merges and `antigravity` is bumped
            #      past it (the launcher injects these rules before Hub starts,
            #      avoiding any race with Hub's in-memory config.json).
            #
            # Security: intentionally grants /nix/store and /nix/var/nix/profiles
            # instead of /nix so sandboxed commands cannot reach
            # /nix/var/nix/daemon-socket/socket (vorburger is in nix trusted-users).
            # Existing parent rules such as read_file(/nix) are still respected.
            home.activation.antigravity-sandbox-config = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              config_file="$HOME/.gemini/config/config.json"
              target="$(${pkgs.coreutils}/bin/readlink -m -- "$config_file" 2>/dev/null || printf '%s' "$config_file")"

              store_dir="${builtins.storeDir}"
              home_dir="$HOME"
              while [ "$home_dir" != "/" ] && [ "''${home_dir%/}" != "$home_dir" ]; do
                home_dir="''${home_dir%/}"
              done

              rules=()
              for p in \
                "$store_dir" \
                "/nix/var/nix/profiles" \
                "/run/current-system" \
                "/etc/static" \
                "/etc/profiles" \
                "$home_dir/.nix-profile" \
                "''${XDG_STATE_HOME:-$home_dir/.local/state}/nix/profiles"
              do
                [ -e "$p" ] || continue
                case "$p" in
                  [!/]* | *[\(\)]* | *[[:cntrl:]]*) continue ;;
                esac
                rules+=("read_file($p)")
              done

              if [ "''${#rules[@]}" -gt 0 ]; then
                input="/dev/null"
                skip=0
                if [ -e "$target" ] || [ -L "$target" ]; then
                  if [ ! -f "$target" ] || [ ! -r "$target" ]; then
                    echo "warning: antigravity-sandbox-config: cannot read $config_file; skipping" >&2
                    skip=1
                  else
                    input="$target"
                  fi
                fi

                if [ "$skip" -eq 0 ]; then
                  updated=""
                  if updated="$(
                    ${pkgs.jq}/bin/jq -n --args '
                      def norm: sub("/+$"; "") | if . == "" then "/" else . end;
                      ["userSettings", "globalPermissionGrants", "allow"] as $path

                      | [inputs] as $docs
                      | if ($docs | length) > 1 then error("more than one JSON value") else ($docs[0] // {}) end
                      | if type != "object" then error("top-level JSON value is not an object") else . end
                      | reduce range(0; ($path | length) - 1) as $i (
                          .;
                          getpath($path[0:($i + 1)]) as $v
                          | if ($v == null or ($v | type) == "object") then .
                            else error("expected object at " + ($path[0:($i + 1)] | join(".")))
                            end
                        )
                      | (getpath($path) // []) as $have
                      | if ($have | type) != "array" then
                          error("expected array at " + ($path | join(".")))
                        else . end
                      | ([
                          $have[]
                          | strings
                          | select(startswith("read_file(") and endswith(")"))
                          | .[10:-1]
                          | select(startswith("/"))
                          | norm
                        ]) as $covered
                      | ([
                          $ARGS.positional[]
                          | . as $r
                          | ($r | .[10:-1] | norm) as $p
                          | select(
                              ($covered | any(. as $h | $h == "/" or $h == $p or ($p | startswith($h + "/"))))
                              | not
                            )
                        ]) as $missing
                      | if ($missing | length) == 0 then
                          empty
                        else
                          setpath($path; $have + $missing)
                        end
                    ' "''${rules[@]}" <"$input" 2>/dev/null
                  )"; then
                    if [ -n "$updated" ]; then
                      case "$target" in
                        "$store_dir"/*)
                          echo "warning: antigravity-sandbox-config: $config_file links into the Nix store; skipping" >&2
                          ;;
                        *)
                          if [ -e "$target" ] && [ ! -w "$target" ]; then
                            echo "warning: antigravity-sandbox-config: $config_file is read-only; skipping" >&2
                          else
                            dir="$(${pkgs.coreutils}/bin/dirname -- "$target")"
                            tmp=""
                            if (umask 077 && ${pkgs.coreutils}/bin/mkdir -p -- "$dir") &&
                              tmp="$(umask 077 && ${pkgs.coreutils}/bin/mktemp -- "$dir/.config.json.XXXXXX")" &&
                              { [ ! -e "$target" ] || ${pkgs.coreutils}/bin/chmod --reference="$target" "$tmp" 2>/dev/null || true; } &&
                              printf '%s\n' "$updated" >"$tmp" &&
                              ${pkgs.coreutils}/bin/mv -fT -- "$tmp" "$target"; then
                              echo "antigravity-sandbox-config: added NixOS sandbox read_file rules to $config_file"
                            else
                              [ -z "$tmp" ] || ${pkgs.coreutils}/bin/rm -f -- "$tmp"
                              echo "warning: antigravity-sandbox-config: failed to update $config_file" >&2
                            fi
                          fi
                          ;;
                      esac
                    fi
                  else
                    echo "warning: antigravity-sandbox-config: cannot parse $config_file; skipping" >&2
                  fi
                fi
              fi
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
