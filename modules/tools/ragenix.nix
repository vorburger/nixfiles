{ inputs, lib, ... }:
let
  identitiesData = import ../../secrets/identities.nix;

  # Filter identities for the host:
  # - Host-specific identities (e.g. titan-yubikey-*, ixo-tpm) deployed ONLY on their matching host.
  # - Portable identities (e.g. portable-yubikey-*) deployed on all hosts, but placed AFTER host-specific ones.
  hostIdentitiesText =
    hostName:
    let
      hostSpecific = lib.filterAttrs (
        name: _: lib.hasPrefix "${hostName}-" name
      ) identitiesData.identities;
      portable = lib.filterAttrs (name: _: lib.hasPrefix "portable-" name) identitiesData.identities;
      orderedValues = builtins.attrValues hostSpecific ++ builtins.attrValues portable;
    in
    builtins.concatStringsSep "\n\n" orderedValues;

  mkRagenixWrapper =
    { pkgs, ragenixBin }:
    pkgs.writeShellApplication {
      name = "ragenix";
      text = ''
        # Force using only nano as editor, because e.g. VSC (code) may leak secrets to AI APIs.
        export EDITOR="${pkgs.nano}/bin/nano"
        export VISUAL="${pkgs.nano}/bin/nano"

        if [ -z "''${RULES:-}" ] && [ -f secrets/rules.nix ]; then
          export RULES=secrets/rules.nix
        fi

        extra_args=()
        if [ -n "''${HOME:-}" ] && [ -f "$HOME/.config/age/identities" ]; then
          has_identity=0
          for arg in "$@"; do
            case "$arg" in
              --)
                break
                ;;
              -i | --identity | -i* | --identity=*)
                has_identity=1
                break
                ;;
            esac
          done
          if [ "$has_identity" -eq 0 ]; then
            extra_args+=(-i "$HOME/.config/age/identities")
          fi
        fi

        if [ "''${#extra_args[@]}" -gt 0 ]; then
          exec "${ragenixBin}" "''${extra_args[@]}" "$@"
        else
          exec "${ragenixBin}" "$@"
        fi
      '';
    };

  wrappedRagenix =
    pkgs: system:
    let
      rawRagenix = inputs.ragenix.packages.${system}.default;
      wrapper = mkRagenixWrapper {
        inherit pkgs;
        ragenixBin = "${rawRagenix}/bin/ragenix";
      };
    in
    pkgs.symlinkJoin {
      name = "ragenix-wrapped";
      paths = [ rawRagenix ];
      postBuild = ''
        rm -f "$out/bin/ragenix" "$out/bin/agenix"
        ln -s "${wrapper}/bin/ragenix" "$out/bin/ragenix"
        ln -s ragenix "$out/bin/agenix"
      '';
    };

  # Workaround for https://github.com/Foxboron/age-plugin-tpm/issues/51 (nixpkgs#598110):
  # age 1.4.0 / rage 0.13.0 break `age1tag1...` (p256tagv2) recipients, so nixpkgs >= 26.11
  # marks age-plugin-tpm as broken. nixfiles intentionally uses `age1tpm1...` plugin
  # recipients (see docs/docs/reference/age.md), which age-plugin-tpm wraps and unwraps
  # itself as `p256tag` v1, so it continues to work cleanly here.
  agePluginTpm =
    pkgs:
    if pkgs.age-plugin-tpm.meta.broken or false then
      pkgs.age-plugin-tpm.overrideAttrs (old: {
        # Skip TestPlugin/tests, which tests `age1tag1...` with age >= 1.4 (p256tagv2).
        checkFlags = (old.checkFlags or [ ]) ++ [
          "-skip"
          "^TestPlugin/tests$"
        ];
        meta = (old.meta or { }) // {
          broken = false;
        };
      })
    else
      pkgs.age-plugin-tpm;

  secretPackages = pkgs: system: [
    pkgs.rage
    pkgs.ssh-to-age
    (agePluginTpm pkgs)
    pkgs.age-plugin-yubikey
    (wrappedRagenix pkgs system)
    # TODO: Replace pass with something like passage (or a better alternative) eventually
    pkgs.pass
  ];
in
{
  # rust-overlay is explicitly declared here and followed by ragenix because
  # upstream yaxitech/ragenix locks an older rust-overlay in its flake.lock.
  # When ragenix follows our nixpkgs (where stdenv.isLinux / stdenv.isDarwin was
  # deprecated and removed from stdenv), the older rust-overlay failed during evaluation
  # with `error: attribute 'isLinux' missing at lib/mk-aggregated.nix`.
  # Forcing ragenix to follow the latest rust-overlay fixes this compatibility issue.
  flake-file.inputs.rust-overlay = {
    url = "github:oxalica/rust-overlay";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  # We import ragenix from github:yaxitech/ragenix rather than using pkgs.ragenix
  # from nixpkgs because nixpkgs only provides the ragenix CLI binary, whereas the
  # upstream flake provides inputs.ragenix.nixosModules.default (the NixOS module
  # providing age.* configuration and secret decryption activation services).
  flake-file.inputs.ragenix = {
    url = "github:yaxitech/ragenix";
    inputs = {
      nixpkgs.follows = "nixpkgs";
      agenix.inputs.home-manager.follows = "home-manager";
      flake-utils.inputs.systems.follows = "ragenix/agenix/systems";
      rust-overlay.follows = "rust-overlay";
    };
  };

  perSystem =
    { pkgs, system, ... }:
    {
      devshells.default = {
        devshell.packages = secretPackages pkgs system;
      };

      checks.ragenix-wrapper =
        let
          wrapped = wrappedRagenix pkgs system;
          fakeBin = pkgs.writeShellScript "fake-ragenix" ''
            printf 'EDITOR=%s\n' "''${EDITOR:-}"
            printf 'VISUAL=%s\n' "''${VISUAL:-}"
            printf 'RULES=%s\n' "''${RULES:-}"
            for arg in "$@"; do
              printf 'ARG=%s\n' "$arg"
            done
          '';
          fakeWrapper = mkRagenixWrapper {
            inherit pkgs;
            ragenixBin = fakeBin;
          };
        in
        pkgs.runCommand "ragenix-wrapper"
          {
            nativeBuildInputs = [ pkgs.fish ];
          }
          ''
            set -euo pipefail

            # 1. Verify wrapped package preserves completions and man pages
            test -f "${wrapped}/share/fish/vendor_completions.d/ragenix.fish"
            test -f "${wrapped}/share/bash-completion/completions/ragenix.bash"
            test -f "${wrapped}/share/man/man1/ragenix.1.gz"

            # 2. Verify agenix symlink works
            "${wrapped}/bin/agenix" --version

            # 3. Verify EDITOR override and default RULES behavior in both bash and fish
            work="$(mktemp -d)"
            trap 'rm -rf "$work"' EXIT
            mkdir -p "$work/no-rules" "$work/with-rules/secrets" "$work/empty-home" "$work/with-id/.config/age"
            touch "$work/with-rules/secrets/rules.nix"
            touch "$work/with-id/.config/age/identities"

            # bash without secrets/rules.nix
            cmd_out="$(cd "$work/no-rules" && env HOME="$work/empty-home" EDITOR="code --wait" "${wrapped}/bin/ragenix" --help)"
            printf '%s\n' "$cmd_out" | grep -Fq "[env: EDITOR=${pkgs.nano}/bin/nano]"
            printf '%s\n' "$cmd_out" | grep -Fq "[env: RULES=]"

            # fish without secrets/rules.nix
            cmd_out="$(cd "$work/no-rules" && env HOME="$work/empty-home" EDITOR="code --wait" fish -c '"${wrapped}/bin/ragenix" --help')"
            printf '%s\n' "$cmd_out" | grep -Fq "[env: EDITOR=${pkgs.nano}/bin/nano]"
            printf '%s\n' "$cmd_out" | grep -Fq "[env: RULES=]"

            # bash with secrets/rules.nix
            cmd_out="$(cd "$work/with-rules" && env HOME="$work/empty-home" EDITOR="code --wait" "${wrapped}/bin/ragenix" --help)"
            printf '%s\n' "$cmd_out" | grep -Fq "[env: EDITOR=${pkgs.nano}/bin/nano]"
            printf '%s\n' "$cmd_out" | grep -Fq "[env: RULES=secrets/rules.nix]"

            # fish with secrets/rules.nix
            cmd_out="$(cd "$work/with-rules" && env HOME="$work/empty-home" EDITOR="code --wait" fish -c '"${wrapped}/bin/ragenix" --help')"
            printf '%s\n' "$cmd_out" | grep -Fq "[env: EDITOR=${pkgs.nano}/bin/nano]"
            printf '%s\n' "$cmd_out" | grep -Fq "[env: RULES=secrets/rules.nix]"

            # explicit RULES env var overrides default
            cmd_out="$(cd "$work/with-rules" && env HOME="$work/empty-home" RULES=/custom/rules.nix "${wrapped}/bin/ragenix" --help)"
            printf '%s\n' "$cmd_out" | grep -Fq "[env: RULES=/custom/rules.nix]"

            # explicit --rules flag overrides default RULES
            set +e
            err="$(cd "$work/with-rules" && env HOME="$work/empty-home" "${wrapped}/bin/ragenix" --rules /nonexistent/other.nix -e foo.age 2>&1)"
            rc=$?
            set -e
            test "$rc" -ne 0
            printf '%s\n' "$err" | grep -Fq "/nonexistent/other.nix"

            # 4. Test identity handling and argument forwarding with fake ragenix binary
            expected_id="$work/with-id/.config/age/identities"

            # Home has identities, no -i flag -> prepends -i $HOME/.config/age/identities
            cmd_out="$(cd "$work/with-rules" && env HOME="$work/with-id" EDITOR="code --wait" "${fakeWrapper}/bin/ragenix" -e secrets/encrypted/foo.age)"
            printf '%s\n' "$cmd_out" | grep -Fxq "EDITOR=${pkgs.nano}/bin/nano"
            printf '%s\n' "$cmd_out" | grep -Fxq "VISUAL=${pkgs.nano}/bin/nano"
            printf '%s\n' "$cmd_out" | grep -Fxq "RULES=secrets/rules.nix"
            printf '%s\n' "$cmd_out" | grep -Fxq "ARG=-i"
            printf '%s\n' "$cmd_out" | grep -Fxq "ARG=$expected_id"
            printf '%s\n' "$cmd_out" | grep -Fxq "ARG=-e"
            printf '%s\n' "$cmd_out" | grep -Fxq "ARG=secrets/encrypted/foo.age"

            # Explicit -i / --identity / --identity= / -i* -> does NOT prepend default identity
            for args in "-i /other" "--identity /other" "--identity=/other" "-i/other"; do
              # shellcheck disable=SC2086
              cmd_out="$(cd "$work/no-rules" && env HOME="$work/with-id" "${fakeWrapper}/bin/ragenix" $args -e foo.age)"
              if printf '%s\n' "$cmd_out" | grep -Fxq "ARG=$expected_id"; then
                echo "FAIL: default identity was added despite explicit flag: $args" >&2
                exit 1
              fi
            done

            # Home without identities -> does NOT add -i
            cmd_out="$(cd "$work/no-rules" && env HOME="$work/empty-home" "${fakeWrapper}/bin/ragenix" -e foo.age)"
            if printf '%s\n' "$cmd_out" | grep -Fxq "ARG=-i"; then
              echo "FAIL: -i was added when identities file does not exist" >&2
              exit 1
            fi

            # Argument order preserved verbatim for --editor - -e ...
            cmd_out="$(cd "$work/no-rules" && env HOME="$work/empty-home" "${fakeWrapper}/bin/ragenix" --editor - -e secrets/encrypted/foo.age)"
            expected="$(printf 'EDITOR=%s\nVISUAL=%s\nRULES=\nARG=--editor\nARG=-\nARG=-e\nARG=secrets/encrypted/foo.age' "${pkgs.nano}/bin/nano" "${pkgs.nano}/bin/nano")"
            test "$cmd_out" = "$expected"

            touch "$out"
          '';

      apps.write-recipients = {
        type = "app";
        program =
          let
            script = pkgs.writeShellScriptBin "write-recipients" ''
              set -euo pipefail
              ROOT_DIR="$(git rev-parse --show-toplevel)"
              RECIPIENTS_FILE="$ROOT_DIR/secrets/recipients.nix"

              echo "Dynamically deriving recipients from secrets/identities.nix..."

              # 1. Export JSON map of identities and hostKeys from identities.nix
              nix-instantiate --eval --strict --json -E '(import "'"$ROOT_DIR"'/secrets/identities.nix")' > "$ROOT_DIR/scratch_identities.json"

              # 2. Process each identity using age-plugin-tpm -y, comments, or host keys
              PYTHON_PARSER='
              import json, sys, subprocess, re

              data = json.load(open("'$ROOT_DIR'/scratch_identities.json"))
              identities = data.get("identities", {})
              host_keys = data.get("hostKeys", {})
              recipients = {}

              for name, text in identities.items():
                  rec = None
                  # First try extracting from comment block (# Recipient: age1...)
                  m = re.search(r"#\s*Recipient:\s*(age1[a-z0-9]+)", text, re.IGNORECASE)
                  if m:
                      rec = m.group(1)
                  else:
                      # Run age-plugin-tpm -y to convert TPM identities dynamically
                      try:
                          res = subprocess.run(
                              ["${agePluginTpm pkgs}/bin/age-plugin-tpm", "-y", "--tpm-recipient", "-o", "-"],
                              input=text.encode(),
                              stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE,
                              check=True
                          )
                          rec = res.stdout.decode().strip()
                      except Exception:
                          rec = None
                  recipients[name] = rec

              # Add host SSH public keys directly
              for name, key in host_keys.items():
                  recipients[name] = key

              json.dump(recipients, open("'$ROOT_DIR'/scratch_recipients.json", "w"))
              '

              ${pkgs.python3}/bin/python3 -c "$PYTHON_PARSER"
              rm -f "$ROOT_DIR/scratch_identities.json"

              # Fail-fast validation: Ensure no key evaluated to null or empty
              NULL_KEYS="$(${pkgs.jq}/bin/jq -r 'to_entries[] | select(.value == null or .value == "") | .key' "$ROOT_DIR/scratch_recipients.json")"

              if [ -n "$NULL_KEYS" ]; then
                echo "ERROR: Could not derive recipient public keys for the following identities in secrets/identities.nix:" >&2
                echo "$NULL_KEYS" | sed 's/^/  - /' >&2
                echo "" >&2
                echo "Please ensure TPM identities can be converted via age-plugin-tpm or identities contain a '# Recipient: age1...' comment block." >&2
                rm -f "$ROOT_DIR/scratch_recipients.json"
                exit 1
              fi

              cat <<'EOF' > "$RECIPIENTS_FILE"
              # Auto-generated by `nix run .#write-recipients` - DO NOT EDIT MANUALLY
              # Derived dynamically from secrets/identities.nix
              {
                recipients = {
              EOF

              ${pkgs.jq}/bin/jq -r 'to_entries | sort_by(.key)[] | "    \(.key) = \"\(.value)\";"' "$ROOT_DIR/scratch_recipients.json" >> "$RECIPIENTS_FILE"
              rm -f "$ROOT_DIR/scratch_recipients.json"

              cat <<'EOF' >> "$RECIPIENTS_FILE"
                };
              }
              EOF
              echo "Wrote $RECIPIENTS_FILE cleanly."
            '';
          in
          "${script}/bin/write-recipients";
      };
    };

  flake.nixosModules.ragenix =
    { pkgs, config, ... }:
    let
      identitiesText = hostIdentitiesText config.networking.hostName;
      identitiesFile = pkgs.writeText "age-identities" identitiesText;
    in
    {
      imports = [ inputs.ragenix.nixosModules.default ];

      age.ageBin = "${pkgs.rage}/bin/rage";
      age.secretsDir = "/run/secrets";

      environment.systemPackages = secretPackages pkgs pkgs.stdenv.hostPlatform.system;

      # Automatically provision ~/.config/age/identities for all system users
      environment.etc."skel/.config/age/identities".source = identitiesFile;

      # Also ensure root / active default environment has the identity file deployed cleanly without heredocs
      system.activationScripts.deployAgeIdentities = {
        text = ''
          # Provision ~/.config/age/identities for all user home directories
          for udir in /home/*; do
            if [ -d "$udir" ]; then
              user="$(stat -c '%U:%G' "$udir")"
              mkdir -p "$udir/.config/age"
              cp -f ${identitiesFile} "$udir/.config/age/identities"
              chmod 0600 "$udir/.config/age/identities"
              chown -R "$user" "$udir/.config"
            fi
          done
        '';
      };

      # Ensure pinentry can bind to the current TTY and define Fish wrappers for pass and raged
      environment.interactiveShellInit = ''
        export GPG_TTY=$(tty)
      '';
      programs.fish.interactiveShellInit = ''
        set -gx GPG_TTY (tty)
      '';
      # Force using only nano as editor, because e.g. VSC (code) may leak secrets to AI APIs.
      programs.fish.shellFunctions = {
        pass = {
          modifiers = {
            description = "pass wrapper ensuring nano is always used as editor";
          };
          body = ''
            EDITOR=nano VISUAL=nano command pass $argv
          '';
        };
        raged = {
          modifiers = {
            description = "rage decryption helper passing default ~/.config/age/identities";
          };
          body = ''
            if test -f $HOME/.config/age/identities
              command rage -d -i $HOME/.config/age/identities $argv
            else
              echo "raged: Error: identity file $HOME/.config/age/identities does not exist" >&2
              return 1
            end
          '';
        };
      };
    };
}
