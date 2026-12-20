{
  description = "Lychee Link Checker Environment";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      supportedSystems = [
        "x86_64-linux"
      ];
      forEachSupportedSystem =
        f:
        nixpkgs.lib.genAttrs supportedSystems (
          system:
          let
            pkgs = import nixpkgs {
              inherit system;
            };
          in
          f { inherit system pkgs; }
        );
      defaultConfig = ./lychee.toml;
      mkPackages =
        pkgs:
        let
          lychee-offline = pkgs.writeShellScriptBin "lychee-offline" ''
            set -euo pipefail
            config_args=(--config ${defaultConfig})
            if [ -f ./lychee.toml ]; then
              config_args+=(--config ./lychee.toml)
            fi
            if [ ! -r "''${SSL_CERT_FILE:-}" ]; then
              export SSL_CERT_FILE="${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
            fi
            exec ${pkgs.lychee}/bin/lychee "''${config_args[@]}" --offline --cache=false "$@"
          '';

          # Validate a built static HTML site directory (defaults to ./site).
          # Usage: lychee-site [site-dir] [extra-lychee-args...]
          lychee-site = pkgs.writeShellScriptBin "lychee-site" ''
            set -euo pipefail
            site_dir="''${1:-site}"
            if [ $# -gt 0 ]; then
              shift
            fi
            root_dir="$(${pkgs.coreutils}/bin/realpath "$site_dir")"
            config_args=(--config ${defaultConfig})
            if [ -f ./lychee.toml ]; then
              config_args+=(--config ./lychee.toml)
            fi
            cache_args=(--cache)
            for arg in "$@"; do
              case "$arg" in
                --offline | --cache=false | --no-cache)
                  cache_args=(--cache=false)
                  ;;
              esac
            done
            if [ ! -r "''${SSL_CERT_FILE:-}" ]; then
              export SSL_CERT_FILE="${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
            fi
            exec ${pkgs.lychee}/bin/lychee \
              "''${config_args[@]}" \
              "''${cache_args[@]}" \
              --no-progress \
              --root-dir "$root_dir" \
              "$@" \
              "$site_dir"
          '';
        in
        {
          default = lychee-site;
          inherit (pkgs) lychee;
          inherit lychee-offline lychee-site;
        };
    in
    {
      packages = forEachSupportedSystem ({ pkgs, ... }: mkPackages pkgs);

      devShells = forEachSupportedSystem (
        { pkgs, ... }:
        let
          lycheePkgs = mkPackages pkgs;
        in
        {
          default = pkgs.mkShellNoCC {
            packages = [
              lycheePkgs.lychee
              lycheePkgs.lychee-offline
              lycheePkgs.lychee-site
            ];
          };
        }
      );
    };
}
