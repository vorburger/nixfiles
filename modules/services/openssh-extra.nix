let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  flake.nixosModules.openssh-extra = mkService {
    name = "openssh-extra";
    description = "extra OpenSSH configuration";
    content =
      { options, ... }:
      {
        services.openssh.enable = true;
        services.openssh.settings.PermitRootLogin = "no";
        services.openssh.settings.PasswordAuthentication = false;
        services.openssh.settings.KbdInteractiveAuthentication = false;
        services.openssh.settings.AllowTcpForwarding = true;
        services.openssh.settings.X11Forwarding = false;

        services.openssh.extraConfig = ''
          Match User vorburger
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            PubkeyAuthentication yes
        '';

        # Follow NixOS upstream default host keys (automatically picking up new defaults
        # like mldsa44-ed25519 and future crypto updates), while still excluding legacy RSA.
        services.openssh.hostKeys = builtins.filter (
          k: k.type != "rsa"
        ) options.services.openssh.hostKeys.default;

        networking.firewall.allowedTCPPorts = [ 22 ];
      };
  };
}
