import ../lib/collect-secret-rules.nix {
  lib = import <nixpkgs/lib>;
  modulesDir = ../modules;
  inherit ((import ./recipients.nix)) recipients;
}
