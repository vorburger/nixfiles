_:
let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  flake.nixosModules.nix-extra = mkService {
    name = "nix-extra";
    description = "extra Nix configuration (flakes, etc.)";
    content =
      {
        config,
        inputs,
        lib,
        pkgs,
        ...
      }:
      {
        nix.package = pkgs.lix;

        nix.settings.experimental-features = [
          "nix-command"
          "flakes"
        ];

        nix.settings = {
          # Build multiple derivation dependencies in parallel
          max-jobs = "auto";

          # Allow make (or ninja) inside each derivation to use all available CPU threads
          # 0 uses all available cores!
          cores = 0;

          # Disable HTTP/2 so libcurl opens parallel TCP connections (HTTP/1.1) instead of
          # multiplexing all downloads onto a single TCP flow (which bottlenecks cache.nixos.org
          # to ~4 MB/s on single-stream-limited Fastly peering paths).
          http2 = false;

          # Cap parallel HTTP connections (now actually used with http2 = false; 0 = unlimited
          # risks NAT/socket churn or CDN rate-limiting) and raise concurrent binary cache downloads.
          http-connections = 64;
          max-substitution-jobs = 64;

          # Caching & performance
          eval-cache = true;
          warn-dirty = false;

          # Timeouts to prevent deadlocks and indefinite hangs
          connect-timeout = 10;
          stalled-download-timeout = 30;
          max-silent-time = 300;
          timeout = 3600;

          # Allow derivations using ccache to access the persistent cache
          extra-sandbox-paths = [ "/var/cache/ccache" ];
        };

        # Manage /var/cache/ccache with nixbld group permissions
        programs.ccache.enable = true;

        # Save space in /nix via hard-links using scheduled background optimization
        # (avoiding auto-optimise-store = true which slows down builds and switches synchronously)
        nix.optimise.automatic = true;

        # https://nixos.org/manual/nixos/stable/#sec-nix-gc
        # systemctl status nix-gc.timer && systemctl status nix-gc.service
        # nix-collect-garbage
        nix.gc.automatic = true;
        nix.gc.options = "--delete-older-than 30d";

        environment.systemPackages = [
          pkgs.dix # https://github.com/manic-systems/dix
          pkgs.nh # https://github.com/nix-community/nh
          pkgs.nix-output-monitor
          inputs.nix-fast-build.packages.${pkgs.stdenv.hostPlatform.system}.nix-fast-build

          # Prevent accidentally running `sudo nixos-rebuild ...`, which evaluates the flake
          # as root (missing user Nix config/cache, causing nixConfig trust prompts and Git
          # dubious-ownership errors). True root logins (rescue USB, VM tests) have SUDO_USER
          # unset and pass through normally.
          (lib.hiPrio (
            pkgs.writeShellScriptBin "nixos-rebuild" ''
              if [ "$(id -u)" -eq 0 ] && [ -n "''${SUDO_USER:-}''${DOAS_USER:-}''${PKEXEC_UID:-}" ] && [ -z "''${ALLOW_SUDO_NIXOS_REBUILD:-}" ]; then
                printf '%s\n' \
                  "Error: Do not run 'sudo nixos-rebuild'!" \
                  "Running nixos-rebuild under sudo evaluates the flake as root (skipping your user's" \
                  "Nix config/cache and triggering nixConfig trust prompts or git ownership errors)." \
                  "" \
                  "Use instead:" \
                  "  nh os switch .        (or 'nos')" \
                  "Or, if you need nixos-rebuild directly:" \
                  "  nixos-rebuild --sudo ..." \
                  "" \
                  "(Emergency override: sudo ALLOW_SUDO_NIXOS_REBUILD=1 nixos-rebuild ...)" >&2
                exit 1
              fi
              exec ${config.system.build.nixos-rebuild}/bin/nixos-rebuild "$@"
            ''
          ))

          # Quick NixOS switch wrapper around `nh os switch`. Targets the current nixfiles
          # worktree if inside one, otherwise defaults to ~/git/github.com/vorburger/nixfiles.
          (pkgs.writeShellScriptBin "nos" ''
            set -euo pipefail
            DEFAULT_NIXFILES_DIR="$HOME/git/github.com/vorburger/nixfiles"
            FLAKE_DIR="$DEFAULT_NIXFILES_DIR"

            if GIT_ROOT=$(${pkgs.git}/bin/git rev-parse --show-toplevel 2>/dev/null) \
              && [ -f "$GIT_ROOT/flake.nix" ] \
              && [ -d "$GIT_ROOT/modules/hosts" ]; then
              FLAKE_DIR="$GIT_ROOT"
            elif [ ! -d "$FLAKE_DIR" ]; then
              echo "Error: nixfiles directory not found at $FLAKE_DIR" >&2
              exit 1
            fi

            ${lib.optionalString (lib.versionAtLeast config.nix.package.version "2.95") ''
              case "''${NIX_CONFIG:-}" in
                *abort-on-warn*) ;;
                "") export NIX_CONFIG="abort-on-warn = true" ;;
                *) export NIX_CONFIG="''${NIX_CONFIG}"$'\n'"abort-on-warn = true" ;;
              esac
            ''}

            exec ${pkgs.nh}/bin/nh os switch --diff always --ask "$FLAKE_DIR" "$@"
          '')
        ];
      };
  };
}
