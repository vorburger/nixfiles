let
  inherit (import ../../lib/mk-service.nix) mkService;
in
{
  flake.nixosModules.kmscon-extra = mkService {
    name = "kmscon-extra";
    description = "extra kmscon configuration";
    content =
      {
        pkgs,
        options,
        lib,
        ...
      }:
      let
        isNewKmscon = options.services.kmscon ? config;

        kmsconTerminfo =
          pkgs.runCommand "kmscon-terminfo"
            {
              nativeBuildInputs = [ pkgs.ncurses ];
            }
            ''
              mkdir -p $out/share/terminfo
              cat <<EOF >kmscon.src
              xterm-256color-kmscon|xterm-256color with Shift-Up/Down mapped to kUP/kDN for kmscon,
                use=xterm-256color,
                kUP=\\E[1;2A,
                kDN=\\E[1;2B,
                kri@,
                kind@,
              EOF
              tic -x -o $out/share/terminfo kmscon.src
            '';
      in
      {
        environment.systemPackages = [ kmsconTerminfo ];
        # This is a fallback for very early boot before kmscon starts.
        console = {
          font = "ter-v24n";
          packages = [
            pkgs.kbd
            pkgs.terminus_font
          ];
        };

        services.getty.loginProgram = "/run/current-system/sw/bin/login";
        # Clean up the legacy /bin/login symlink (previously created via tmpfiles)
        # and any leftover /.bin.tmp directory from a failed NixOS 27.05 usr-merge
        # before `binsh` exchanges /bin -> usr/bin and expects the old /bin to be
        # empty apart from `sh`.
        system.activationScripts.binsh.deps = [ "cleanup-kmscon-bin-login" ];
        system.activationScripts.cleanup-kmscon-bin-login = {
          deps = [ "stdio" ];
          text = ''
            for login_link in /bin/login /usr/bin/login; do
              if [ -L "$login_link" ] && [ "$(readlink "$login_link")" = "/run/current-system/sw/bin/login" ]; then
                rm -f "$login_link"
              fi
            done
            if [ -d /.bin.tmp ] && [ ! -L /.bin.tmp ]; then
              if [ -L /.bin.tmp/login ] && [ "$(readlink /.bin.tmp/login)" = "/run/current-system/sw/bin/login" ]; then
                rm -f /.bin.tmp/login
              fi
              if [ -L /.bin.tmp/bin ] && [ "$(readlink /.bin.tmp/bin)" = "usr/bin" ]; then
                rm -f /.bin.tmp/bin
              fi
              rmdir --ignore-fail-on-non-empty /.bin.tmp
            fi
          '';
        };

        # Ensure the kmscon service can see the wrappers
        systemd.services."kmscon@".path = [ "/run/wrappers" ];

        hardware.graphics.enable = lib.mkIf isNewKmscon true;

        fonts.packages = lib.mkIf isNewKmscon [
          pkgs.nerd-fonts.fira-code
        ];

        services.kmscon =
          if isNewKmscon then
            {
              enable = true;
              config = {
                "font-name" = "FiraCode Nerd Font Mono";
                "font-size" = "24";
                "hwaccel" = true;
                "xkb-layout" = "ch";
                "xkb-variant" = "de";
                "term" = "xterm-256color-kmscon";
                "grab-scroll-up" = "<Alt>Up";
                "grab-scroll-down" = "<Alt>Down";
                "grab-page-up" = "<Alt>Prior";
                "grab-page-down" = "<Alt>Next";
              };
            }
          else
            {
              enable = true;
              hwRender = true;
              term = "xterm-256color-kmscon";
              fonts = [
                {
                  name = "FiraCode Nerd Font Mono";
                  package = pkgs.nerd-fonts.fira-code;
                }
              ];
              extraConfig = ''
                font-size=24
                xkb-layout=ch
                xkb-variant=de
                grab-scroll-up=<Alt>Up
                grab-scroll-down=<Alt>Down
                grab-page-up=<Alt>Prior
                grab-page-down=<Alt>Next
              '';
            };
      };
  };
}
