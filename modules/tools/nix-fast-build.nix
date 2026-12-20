{ inputs, ... }:
{
  # nix-fast-build *IS* in nixpkgs, but we want the latest and greatest, e.g. for https://github.com/Mic92/nix-fast-build/issues/341
  flake-file.inputs.nix-fast-build.url = "github:Mic92/nix-fast-build";
  flake-file.inputs.nix-fast-build.inputs.nixpkgs.follows = "nixpkgs";
  flake-file.inputs.nix-fast-build.inputs.flake-parts.follows = "flake-parts";
  flake-file.inputs.nix-fast-build.inputs.treefmt-nix.follows = "treefmt-nix";

  perSystem =
    { pkgs, system, ... }:
    {
      devshells.default = {
        devshell.packages = [
          pkgs.lix
          inputs.nix-fast-build.packages.${system}.nix-fast-build
        ];
        devshell.startup.nix-config.text = ''
          case "''${NIX_CONFIG:-}" in
            *abort-on-warn*) ;;
            "") export NIX_CONFIG="abort-on-warn = true" ;;
            *) export NIX_CONFIG="''${NIX_CONFIG}"$'\n'"abort-on-warn = true" ;;
          esac
        '';
      };
    };
}
