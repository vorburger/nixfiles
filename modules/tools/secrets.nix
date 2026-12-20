{ self, lib, ... }:
{
  options.flake.secretRules = lib.mkOption {
    type = lib.types.functionTo (lib.types.attrsOf lib.types.anything);
    default = _recipients: { };
    description = "Functions mapping recipients to age secret public keys";
  };

  config.perSystem =
    { pkgs, ... }:
    {
      checks.secrets-rules =
        let
          inherit ((import ../../secrets/recipients.nix)) recipients;
          collectedRules = import ../../lib/collect-secret-rules.nix {
            inherit lib recipients;
            modulesDir = ../../modules;
          };
          flakeRules = self.secretRules recipients;
          collectedJson = builtins.toJSON collectedRules;
          flakeJson = builtins.toJSON flakeRules;
        in
        pkgs.runCommand "secrets-rules" { } ''
          set -euo pipefail
          diff -u ${pkgs.writeText "collected-rules.json" collectedJson} \
                  ${pkgs.writeText "flake-rules.json" flakeJson}
          touch "$out"
        '';
    };
}
