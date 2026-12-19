# Thank You https://github.com/drupol/infra/blob/096748d4e4badffcc86f63b18d3ebe0618ee6a17/modules/flake-parts/fmt.nix
{ inputs, ... }:
{
  flake-file.inputs.treefmt-nix.url = "github:numtide/treefmt-nix";
  flake-file.inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";

  imports = [
    inputs.treefmt-nix.flakeModule
  ];

  perSystem =
    { pkgs, ... }:
    {
      treefmt = {
        projectRootFile = "flake.nix";
        programs = {
          deadnix.enable = true;
          nixfmt.enable = true;
          prettier.enable = true;
          ruff-check.enable = true;
          ruff-format.enable = true;
          shfmt.enable = true;
          statix.enable = true;
          taplo.enable = true;
          yamlfmt.enable = true;
          yamlfmt.settings = {
            formatter = {
              type = "basic";
              retain_line_breaks_single = true;
            };
          };
        };
        settings = {
          on-unmatched = "fatal";
          formatter.prettier.excludes = [
            "*.yaml"
            "*.yml"
          ];
          global.excludes = [
            "*/*.bad"
            "*.envrc"
            ".editorconfig"
            "*.fish"
            "*/.gitignore"
            "LICENSE"
            "*.txt"
            "*.age"
          ];
          formatter.sh = {
            command = "${pkgs.shfmt}/bin/shfmt";
            options = [
              "-i"
              "2"
              "-s"
            ];
            includes = [
              "*.sh"
              "bin/vm"
            ];
          };
        };
      };
    };
}
