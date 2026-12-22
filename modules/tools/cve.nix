{
  self,
  inputs,
  lib,
  ...
}:
{
  flake-file.inputs.flakevuln = {
    url = "github:tiiuae/flakevuln";
    inputs = {
      nixpkgs.follows = "nixpkgs";
      flake-parts.follows = "flake-parts";
      git-hooks-nix.follows = "git-hooks";
      sbomnix.inputs = {
        git-hooks-nix.follows = "git-hooks";
        flake-compat.follows = "git-hooks/flake-compat";
        vulnix.inputs.treefmt-nix.follows = "treefmt-nix";
      };
    };
  };

  perSystem =
    {
      self',
      pkgs,
      ...
    }:
    let
      system = pkgs.stdenv.hostPlatform.system;
      flakevulnPkg = inputs.flakevuln.packages.${system}.default;
      sbomnixPkg = inputs.flakevuln.inputs.sbomnix.packages.${system}.default;
      cvePython = pkgs.python3.withPackages (ps: [ ps.pyyaml ]);
      flakevulnPinnedPython = pkgs.python3.withPackages (_: [ flakevulnPkg ]);

      flakevulnPinned = pkgs.writeShellApplication {
        name = "flakevuln-pinned";
        runtimeInputs = [
          flakevulnPinnedPython
          sbomnixPkg
          pkgs.nix
          pkgs.git
          pkgs.coreutils
        ];
        text = ''
          exec python3 ${./cve/flakevuln_pinned.py} "$@"
        '';
      };

      mkCveBin =
        name:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [
            cvePython
            flakevulnPkg
            flakevulnPinned
            pkgs.nix
            pkgs.git
            pkgs.coreutils
          ];
          text = ''
            exec python3 ${./cve/cve.py} "${
              if name == "cve-scan" then
                "scan"
              else if name == "cve-report" then
                "report"
              else if name == "cve-upload" then
                "upload"
              else
                "run"
            }" "$@"
          '';
        };

      # Per-channel union derivations let flakevuln scan every unique derivation
      # once per channel instead of once per host/package/devShell.
      hostChannel = cfg: cfg._module.specialArgs.nixpkgsChannel or "nixpkgs";
      stableHosts = lib.filterAttrs (_: cfg: hostChannel cfg == "nixpkgs-stable") (
        self.nixosConfigurations or { }
      );
      unstableHosts = lib.filterAttrs (_: cfg: hostChannel cfg != "nixpkgs-stable") (
        self.nixosConfigurations or { }
      );

      flakesDir = ../../flakes;
      subflakeEntries =
        if builtins.pathExists flakesDir then
          lib.filterAttrs (
            name: type: type == "directory" && builtins.pathExists (flakesDir + "/${name}/flake.nix")
          ) (builtins.readDir flakesDir)
        else
          { };

      collectSubflakeMembers =
        name:
        let
          sub = import (flakesDir + "/${name}/flake.nix");
          outFn = sub.outputs or null;
          fnArgs = if builtins.isFunction outFn then builtins.functionArgs outFn else { };
          unsupported = builtins.filter (k: !fnArgs.${k} && k != "self" && k != "nixpkgs") (
            builtins.attrNames fnArgs
          );
        in
        if !(builtins.isFunction outFn) || unsupported != [ ] then
          [ ]
        else
          let
            outs = outFn {
              self = sub;
              inherit (self.inputs) nixpkgs;
            };
            shells = lib.mapAttrsToList (s: drv: {
              name = "flakes/${name}:${s}";
              path = drv;
            }) ((outs.devShells or { }).${system} or { });
            packages = lib.mapAttrsToList (p: drv: {
              name = "flakes/${name}:${p}";
              path = drv;
            }) ((outs.packages or { }).${system} or { });
            hosts = lib.mapAttrsToList (h: cfg: {
              name = "flakes/${name}:${h}";
              path = cfg.config.system.build.toplevel;
            }) (outs.nixosConfigurations or { });
          in
          shells ++ packages ++ hosts;

      subflakeMembers = lib.concatLists (map collectSubflakeMembers (builtins.attrNames subflakeEntries));

      stableMembers = lib.mapAttrsToList (name: cfg: {
        inherit name;
        path = cfg.config.system.build.toplevel;
      }) stableHosts;

      unstableMembers =
        (lib.mapAttrsToList (name: cfg: {
          inherit name;
          path = cfg.config.system.build.toplevel;
        }) unstableHosts)
        ++ (lib.mapAttrsToList (name: drv: {
          name = "pkg:${name}";
          path = drv;
        }) self'.packages)
        ++ (lib.mapAttrsToList (name: drv: {
          name = "devShell:${name}";
          path = drv;
        }) self'.devShells)
        ++ subflakeMembers;

      # Use the channel's own writeText so no unstable stdenv leaks into nixpkgs-stable.
      mkUnionClosure =
        channel: channelPkgs: members:
        channelPkgs.writeText "cve-closure-${channel}" (
          builtins.concatStringsSep "\n" (map (m: "${m.name}=${m.path}") members) + "\n"
        );

      stablePkgs =
        if stableHosts != { } then (builtins.head (builtins.attrValues stableHosts)).pkgs else pkgs;
    in
    {
      legacyPackages.cve-closures =
        lib.optionalAttrs (stableMembers != [ ]) {
          nixpkgs-stable = mkUnionClosure "nixpkgs-stable" stablePkgs stableMembers;
        }
        // lib.optionalAttrs (unstableMembers != [ ]) {
          nixpkgs = mkUnionClosure "nixpkgs" pkgs unstableMembers;
        };

      legacyPackages.cve-closure-members =
        lib.optionalAttrs (stableMembers != [ ]) {
          nixpkgs-stable = builtins.listToAttrs (
            map (m: {
              inherit (m) name;
              value = m.path.drvPath;
            }) stableMembers
          );
        }
        // lib.optionalAttrs (unstableMembers != [ ]) {
          nixpkgs = builtins.listToAttrs (
            map (m: {
              inherit (m) name;
              value = m.path.drvPath;
            }) unstableMembers
          );
        };

      packages = {
        cve-scan = (mkCveBin "cve-scan") // {
          meta.mainProgram = "cve-scan";
        };
        cve-report = (mkCveBin "cve-report") // {
          meta.mainProgram = "cve-report";
        };
        cve-upload = (mkCveBin "cve-upload") // {
          meta.mainProgram = "cve-upload";
        };
        cve = (mkCveBin "cve") // {
          meta.mainProgram = "cve";
        };
      };

      checks = {
        inherit (self'.packages)
          cve
          cve-scan
          cve-report
          cve-upload
          ;
        cve-tests = pkgs.runCommand "cve-tests" { buildInputs = [ cvePython ]; } ''
          CVE_REPORT_API_PATH=${../services/_cve-report-api.py} python3 -m unittest discover -s ${./cve} -p 'test_*.py' -v
          python3 -c 'import pathlib, sys; sys.path.insert(0, "${./cve}"); import cve; cve.load_triage_yaml(pathlib.Path("${../../security/cve-triage.yaml}"))'
          touch $out
        '';
      };

      devshells.default.commands = [
        {
          name = "cve";
          package = self'.packages.cve;
          help = "Scan and report CVE vulnerabilities across root and flakes/*/";
        }
        {
          name = "cve-scan";
          package = self'.packages.cve-scan;
          help = "Run token-free CVE scan and write output/cve-report/findings.json";
        }
        {
          name = "cve-report";
          package = self'.packages.cve-report;
          help = "Render Markdown CVE report with nixtracker & nixprs enrichment";
        }
        {
          name = "cve-upload";
          package = self'.packages.cve-upload;
          help = "Upload vulns.sarif to GitHub Code Scanning";
        }
      ];
    };
}
