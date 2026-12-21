#!/usr/bin/env bash

# DEPRECATED!! Instead, prefer updating Flake inputs using:
#   - .agents/skills/nix-update skill on your local machine, and
#   - dependabot auto-merge workflow on GitHub

set -euo pipefail

if [ "$#" -eq 0 ]; then
  nix flake update
else
  inputs=("$@")
  has_input() {
    local target="$1"
    local item
    for item in "${inputs[@]}"; do
      if [ "$item" = "$target" ]; then
        return 0
      fi
    done
    return 1
  }

  # Keep paired nixpkgs and home-manager inputs aligned across release boundaries
  # (see docs/docs/contributing/channels.md).
  if has_input "nixpkgs" && ! has_input "home-manager"; then
    inputs+=("home-manager")
  fi
  if has_input "nixpkgs-stable" && ! has_input "home-manager-stable"; then
    inputs+=("home-manager-stable")
  fi

  nix flake update "${inputs[@]}"
fi
nix run .#write-flake

# Synchronize all sub-flakes to root nixfiles/flake.lock nixpkgs revision
NIXPKGS_REV=$(jq -r '.nodes.nixpkgs.locked.rev' flake.lock)
for flake_dir in flakes/*/; do
  if [ -f "$flake_dir/flake.nix" ]; then
    echo "Synchronizing $flake_dir to nixpkgs $NIXPKGS_REV..."
    (cd "$flake_dir" && nix flake lock --override-input nixpkgs "github:NixOS/nixpkgs/$NIXPKGS_REV")
  fi
done

nix flake check
