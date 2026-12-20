{ self, ... }:
{
  perSystem =
    {
      self',
      pkgs,
      system,
      ...
    }:
    let
      lycheeFlake = import ../../flakes/lychee/flake.nix;
      lycheeOutputs = lycheeFlake.outputs {
        self = lycheeFlake;
        inherit (self.inputs) nixpkgs;
      };
    in
    {
      packages = {
        inherit (lycheeOutputs.packages.${system})
          lychee-offline
          lychee-site
          ;
      };

      checks = {
        markdownlint =
          let
            mdSource = pkgs.lib.cleanSourceWith {
              src = self;
              filter =
                path: type:
                type == "directory"
                || pkgs.lib.hasSuffix ".md" path
                || pkgs.lib.hasSuffix ".markdownlint.json" path
                || pkgs.lib.hasSuffix ".markdownlint.yaml" path;
            };
          in
          pkgs.runCommand "markdownlint"
            {
              buildInputs = [ pkgs.markdownlint-cli2 ];
            }
            ''
              cd ${mdSource}
              markdownlint-cli2 .
              touch $out
            '';

        shellcheck =
          let
            shSource = pkgs.lib.cleanSourceWith {
              src = self;
              filter = path: type: type == "directory" || pkgs.lib.hasSuffix ".sh" path;
            };
          in
          pkgs.runCommand "shellcheck"
            {
              buildInputs = [ pkgs.shellcheck ];
            }
            ''
              cd ${shSource}
              find . -name "*.sh" -not -path "./.direnv/*" -not -path "*/.direnv/*" -exec shellcheck {} +
              touch $out
            '';

        lychee =
          pkgs.runCommand "lychee"
            {
              buildInputs = [
                self'.packages.lychee-offline
                pkgs.cacert
              ];
            }
            ''
              cd ${self}
              lychee-offline .
              touch $out
            '';

        flake-lock-no-duplicates =
          pkgs.runCommand "flake-lock-no-duplicates"
            {
              nativeBuildInputs = [ pkgs.jq ];
            }
            ''
              LOCK=${self}/flake.lock
              FAIL=0

              # 1. Reject auto-suffixed lock nodes such as treefmt-nix_2 or flake-compat_2.
              SUFFIXED="$(jq -r '
                .nodes as $nodes
                | $nodes
                | to_entries
                | map(select(.key | test("_[0-9]+$")) | .key)
                | sort[]
              ' "$LOCK")"
              if [ -n "$SUFFIXED" ]; then
                echo "Error: flake.lock contains suffixed duplicate node(s):" >&2
                for node in $SUFFIXED; do
                  REFS="$(jq -r --arg n "$node" '
                    .nodes
                    | to_entries
                    | map(select((.value.inputs // {}) | any(. == $n)) | .key)
                    | sort
                    | join(", ")
                  ' "$LOCK")"
                  echo "  - $node (referenced by: $REFS)" >&2
                done
                FAIL=1
              fi

              # 2. Reject duplicate nodes pointing to the same repository unless every
              #    node in the group is a direct root input with a distinct original.ref
              #    (allowing e.g. nixpkgs/nixpkgs-stable and home-manager/home-manager-stable).
              DUPS="$(jq -r '
                ([.nodes[.root].inputs[] | select(type == "string")] | unique) as $rootInputs
                | .nodes
                | to_entries
                | map(
                    select(.key != "root" and .value.original != null)
                    | .key as $k
                    | {
                        key: $k,
                        repo: (
                          if .value.original.repo != null then
                            (.value.original.type // "") + ":" + ((.value.original.owner // "") | ascii_downcase) + "/" + (.value.original.repo | ascii_downcase)
                          elif .value.original.url != null then
                            .value.original.url
                          else
                            null
                          end
                        ),
                        ref: (.value.original.ref // ""),
                        isRoot: ($rootInputs | index($k) != null)
                      }
                    | select(.repo != null)
                  )
                | group_by(.repo)
                | map(
                    select(length > 1)
                    | select(
                        (all(.[]; .isRoot) and ((map(.ref) | unique | length) == length))
                        | not
                      )
                    | "\(.[0].repo): " + (map(.key) | sort | join(", "))
                  )
                | .[]
              ' "$LOCK")"
              if [ -n "$DUPS" ]; then
                echo "Error: flake.lock contains duplicate repository input(s):" >&2
                echo "$DUPS" | sed 's/^/  - /' >&2
                FAIL=1
              fi

              if [ "$FAIL" -ne 0 ]; then
                echo >&2
                echo "Add nested inputs.<dep>.follows = \"...\" in the owning modules/**/*.nix file," >&2
                echo "then run: nix run .#write-flake && nix flake lock" >&2
                exit 1
              fi

              touch $out
            '';
      };
    };
}
