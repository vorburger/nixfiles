{ inputs, ... }:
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
              else
                "run"
            }" "$@"
          '';
        };
    in
    {
      packages = {
        cve-scan = (mkCveBin "cve-scan") // {
          meta.mainProgram = "cve-scan";
        };
        cve-report = (mkCveBin "cve-report") // {
          meta.mainProgram = "cve-report";
        };
        cve = (mkCveBin "cve") // {
          meta.mainProgram = "cve";
        };
      };

      checks = {
        inherit (self'.packages) cve cve-scan cve-report;
        cve-tests = pkgs.runCommand "cve-tests" { buildInputs = [ cvePython ]; } ''
          python3 -m unittest discover -s ${./cve} -p 'test_*.py' -v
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
      ];
    };
}
