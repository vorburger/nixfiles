{ self, lib, ... }:
let
  inherit (import ../../lib/mk-service.nix) mkService;

  mkGrafitoPackage =
    pkgs:
    let
      version = "1.7.0";
      sources = {
        x86_64-linux = {
          url = "https://github.com/ralsina/grafito/releases/download/v${version}/grafito-static-linux-amd64";
          sha256 = "af25d5afd86685167d2b3d9cc04911ca02c54d33ad70ac7378d8f04e27454c5e";
        };
        aarch64-linux = {
          url = "https://github.com/ralsina/grafito/releases/download/v${version}/grafito-static-linux-arm64";
          sha256 = "a84e29e2dd8ea4aea4ad9052da835ced9ddab60a682ffbf787c0fd4a6d55edf7";
        };
      };
      system = pkgs.stdenv.hostPlatform.system;
      source =
        sources.${system}
          or (throw "grafito: unsupported system '${system}' (supported: x86_64-linux, aarch64-linux)");
    in
    pkgs.stdenvNoCC.mkDerivation {
      pname = "grafito";
      inherit version;

      src = pkgs.fetchurl {
        inherit (source) url sha256;
      };

      dontUnpack = true;
      dontPatchELF = true;
      dontStrip = true;

      nativeBuildInputs = [ pkgs.makeWrapper ];

      installPhase = ''
        runHook preInstall
        install -Dm755 "$src" "$out/bin/grafito"
        wrapProgram "$out/bin/grafito" \
          --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.systemd ]} \
          --set-default TZDIR "${pkgs.tzdata}/share/zoneinfo"
        runHook postInstall
      '';

      meta = {
        description = "Web-based log viewer for journalctl";
        homepage = "https://github.com/ralsina/grafito";
        license = pkgs.lib.licenses.mit;
        mainProgram = "grafito";
        platforms = [
          "x86_64-linux"
          "aarch64-linux"
        ];
      };
    };
in
{
  flake.nixosModules.grafito = mkService {
    name = "grafito";
    description = "Read-only Grafito web UI for systemd journal logs";
    extraOptions =
      { pkgs, lib, ... }:
      {
        hostName = lib.mkOption {
          type = lib.types.str;
          default = "logs.home.vorburger.ch";
          description = "Public hostname used when exposing Grafito behind Caddy.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 3111;
          description = "Localhost port for Grafito (avoiding 3000 enola2ui, 3001 Grafana, 3030 Tinyauth, and 3100 Loki).";
        };
        timezone = lib.mkOption {
          type = lib.types.str;
          default = "local";
          description = "Timezone for timestamp display in Grafito (e.g. 'local', 'UTC', 'Europe/Zurich').";
        };
        package = lib.mkOption {
          type = lib.types.package;
          default = mkGrafitoPackage pkgs;
          description = "Grafito package to run.";
        };
      };
    content =
      {
        cfg,
        config,
        lib,
        ...
      }:
      {
        assertions = [
          {
            assertion = config.services.caddy-extra.enable -> config.services.tinyauth-extra.enable;
            message = "services.grafito behind Caddy requires services.tinyauth-extra.enable = true (Passkey SSO) to prevent unauthenticated systemd journal exposure.";
          }
        ];

        systemd.services.grafito = {
          description = "Grafito read-only systemd journal log viewer";
          after = [ "network.target" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "simple";
            ExecStart = lib.concatStringsSep " " [
              (lib.getExe cfg.package)
              "-b 127.0.0.1"
              "-p ${toString cfg.port}"
              "-t ${lib.escapeShellArg cfg.timezone}"
              "--dashboard=false"
              "--compose=false"
              "--apps=false"
              "--processes=false"
              "--homepage=false"
              "--settings=false"
            ];
            Restart = "on-failure";
            RestartSec = "5s";
            DynamicUser = true;
            SupplementaryGroups = [ "systemd-journal" ];
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            PrivateDevices = true;
            NoNewPrivileges = true;
            CapabilityBoundingSet = "";
            AmbientCapabilities = "";
            LockPersonality = true;
            MemoryDenyWriteExecute = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            RestrictNamespaces = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
              "AF_UNIX"
            ];
            SystemCallArchitectures = "native";
            UMask = "0077";
          };
        };
      };
  };

  perSystem =
    { pkgs, system, ... }:
    lib.optionalAttrs (system == "x86_64-linux") {
      checks.grafito-hardening =
        let
          titanCfg = self.nixosConfigurations.titan.config;
          grafitoPkg = titanCfg.services.grafito.package;
          grafitoHost = titanCfg.services.grafito.hostName;
          grafitoPort = titanCfg.services.grafito.port;
          grafitoSvc = titanCfg.systemd.services.grafito.serviceConfig;
          caddyVhost = titanCfg.services.caddy.virtualHosts.${grafitoHost}.extraConfig;
          summaryJson = pkgs.writeText "grafito-hardening-summary.json" (
            builtins.toJSON {
              enable = titanCfg.services.grafito.enable;
              port = grafitoPort;
              hostName = grafitoHost;
              caddyExtraConfig = caddyVhost;
              serviceConfig = {
                DynamicUser = grafitoSvc.DynamicUser or false;
                ProtectSystem = grafitoSvc.ProtectSystem or "";
                NoNewPrivileges = grafitoSvc.NoNewPrivileges or false;
                CapabilityBoundingSet = grafitoSvc.CapabilityBoundingSet or null;
                SupplementaryGroups = grafitoSvc.SupplementaryGroups or [ ];
              };
            }
          );
        in
        pkgs.runCommand "grafito-hardening-check"
          {
            nativeBuildInputs = [
              pkgs.curl
              pkgs.jq
            ];
          }
          ''
            set -euo pipefail

            echo "=== Check 1: Static NixOS & Caddy SSO invariants ==="
            jq -e '
              (.port | tostring) as $port
              | .enable == true
              and (.caddyExtraConfig | contains("import sso_auth"))
              and (.caddyExtraConfig | contains("reverse_proxy 127.0.0.1:" + $port))
              and .serviceConfig.DynamicUser == true
              and .serviceConfig.ProtectSystem == "strict"
              and .serviceConfig.NoNewPrivileges == true
              and .serviceConfig.CapabilityBoundingSet == ""
              and (.serviceConfig.SupplementaryGroups | index("systemd-journal") != null)
            ' ${summaryJson} >/dev/null

            echo "=== Check 2: Runtime read-only & disabled-endpoints check ==="
            RO_DIR="$TMPDIR/ro-parent"
            mkdir -p "$RO_DIR"
            chmod 555 "$RO_DIR"
            LOG_FILE="$TMPDIR/grafito.log"
            PID=""
            cleanup() {
              if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
                kill "$PID" 2>/dev/null || true
                wait "$PID" 2>/dev/null || true
              fi
              chmod 755 "$RO_DIR" 2>/dev/null || true
            }
            trap cleanup EXIT

            ${lib.getExe grafitoPkg} \
              -b 127.0.0.1 \
              -p 13111 \
              -t local \
              --data-dir "$RO_DIR/nonexistent-data" \
              --dashboard=false \
              --compose=false \
              --apps=false \
              --processes=false \
              --homepage=false \
              --settings=false >"$LOG_FILE" 2>&1 &
            PID=$!

            ready=0
            for _ in $(seq 1 50); do
              if ! kill -0 "$PID" 2>/dev/null; then
                echo "Grafito exited prematurely! Log output:" >&2
                cat "$LOG_FILE" >&2
                exit 1
              fi
              code="$(curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:13111/ 2>/dev/null || true)"
              if [ "$code" = "200" ]; then
                ready=1
                break
              fi
              sleep 0.2
            done

            if [ "$ready" -ne 1 ]; then
              echo "Timed out waiting for Grafito on 127.0.0.1:13111! Log output:" >&2
              cat "$LOG_FILE" >&2
              exit 1
            fi

            body="$(curl -sf http://127.0.0.1:13111/)"
            if ! echo "$body" | grep -iq "grafito"; then
              echo "Expected GET / body to contain 'grafito'" >&2
              exit 1
            fi

            assert_status() {
              local method="$1"
              local path="$2"
              local expected="$3"
              local got
              got="$(curl -sS -X "$method" -o /dev/null -w '%{http_code}' "http://127.0.0.1:13111$path")"
              echo "$method $path -> HTTP $got (expected $expected)"
              if [ "$got" != "$expected" ]; then
                echo "FAIL: $method $path returned $got, expected $expected" >&2
                cat "$LOG_FILE" >&2
                exit 1
              fi
            }

            assert_status GET /settings 404
            assert_status POST /settings/save 404
            assert_status POST /settings/onboard 404
            assert_status GET /dashboard 404
            assert_status GET /compose 404
            assert_status GET /processes 404
            assert_status GET /homepage 404
            assert_status POST /mcp 404

            echo "OK: Grafito static hardening and runtime disabled-endpoint checks passed" > "$out"
          '';
    };
}
