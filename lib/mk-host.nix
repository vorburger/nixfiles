# This is an internal helper to reduce boilerplate in ../modules/hosts/.
# It is imported by each host configuration module.
{
  inputs,
  self,
  lib,
}:
{
  mkHost =
    {
      name,
      domain ? "home.vorburger.ch",
      nixpkgs ? null,
      system ? "x86_64-linux",
      diskoDevice ? null,
      diskoModule ? ../modules/disko/_boot-and-ext4.nix,
      useCommon ? true,
      useDefaultUser ? true,
      modules ? [ ],
      testScript ? null,
      # NOTE: enableVMTest is disabled by default unless an explicit testScript is provided.
      # Avoid enabling VM tests for full host or desktop configurations (e.g. gnome-vm, titan, ixo).
      # Building full system closures (with GUI apps, browsers, kernel, firmware) pulls thousands of
      # derivation requisites into flake checks and causes multi-gigabyte downloads.
      # Hosts are instead evaluated via modules/tools/nixos-eval.nix for fast syntax/type validation.
      enableVMTest ? (testScript != null),
    }:
    let
      inherit (import ./mk-test.nix { inherit inputs self lib; }) mkTest;
      resolvedNixpkgs = if nixpkgs == null then inputs.nixpkgs else nixpkgs;
      nixpkgsChannel =
        if nixpkgs != null && nixpkgs == inputs.nixpkgs-stable then "nixpkgs-stable" else "nixpkgs";
    in
    {
      flake.nixosModules.${name} = {
        imports =
          (lib.optional useCommon ../modules/hosts/_common.nix)
          ++ (lib.optional useDefaultUser ../modules/users/_vorburger.nix)
          ++ (lib.optional (diskoDevice != null && diskoModule != null) inputs.disko.nixosModules.disko)
          ++ (lib.optional (diskoDevice != null && diskoModule != null) (
            import diskoModule { device = diskoDevice; }
          ))
          ++ [
            (_: {
              networking.hostName = name;
              networking.domain = domain;
              networking.extraHosts = ''
                127.0.0.1 ${name}.${domain} ${name}
                ::1       ${name}.${domain} ${name}
              '';
            })
          ]
          ++ modules;
      };

      flake.nixosConfigurations.${name} = resolvedNixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = {
          inherit inputs self nixpkgsChannel;
          vmTest = false;
          home-manager-module =
            if nixpkgsChannel == "nixpkgs-stable" then
              inputs.home-manager-stable.nixosModules.home-manager
            else
              inputs.home-manager.nixosModules.home-manager;
        };
        modules = [ self.nixosModules.${name} ];
      };

      imports = lib.optional enableVMTest (mkTest {
        name = "${name}-boot";
        module = self.nixosModules.${name};
        inherit testScript;
        nixpkgs = resolvedNixpkgs;
      });
    };
}
