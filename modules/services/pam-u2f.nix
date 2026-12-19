{
  lib,
  ...
}:
let
  inherit (import ../../lib/mk-service.nix) mkService;

  mkCheckSeat =
    {
      pkgs,
      loginctlBin ? "${pkgs.systemd}/bin/loginctl",
      cgroupFile ? "/proc/self/cgroup",
    }:
    pkgs.writeShellApplication {
      name = "check-u2f-seat";
      runtimeInputs = [ ];
      text = ''
        # Exit 0 if remote or no active local physical seat (skip U2F).
        # Exit 1 if on an active local physical seat (proceed with U2F).
        # In PAM: `auth [success=1 default=ignore] pam_exec.so quiet quiet_log check-u2f-seat`
        # skips the next rule (pam_u2f.so) when this script exits 0.

        loginctl="${loginctlBin}"
        cgroup_file="${cgroupFile}"

        session_is_local_seat() {
          local sid="$1"
          local require_active_unlocked="$2"
          local seat="" remote="" active="" locked=""
          local key val

          while IFS='=' read -r key val; do
            case "$key" in
              Seat) seat="$val" ;;
              Remote) remote="$val" ;;
              Active) active="$val" ;;
              LockedHint) locked="$val" ;;
            esac
          done < <("$loginctl" show-session "$sid" -p Seat -p Remote -p Active -p LockedHint 2>/dev/null || true)

          [ -n "$seat" ] || return 1
          [ "$remote" != "yes" ] || return 1
          if [ "$require_active_unlocked" = "1" ]; then
            [ "$active" = "yes" ] || return 1
            [ "$locked" != "yes" ] || return 1
          fi
          return 0
        }

        # 1. If the calling process directly belongs to a logind session (e.g. local VT/kmscon
        #    or remote SSH via sshd/pam_systemd), trust that session directly.
        if sid="$("$loginctl" show-session self -p Id --value 2>/dev/null)" && [ -n "$sid" ]; then
          if session_is_local_seat "$sid" 0; then
            exit 1
          fi
          exit 0
        fi

        # 2. Caller is not directly inside a session-*.scope.
        #    This is normal for GNOME/systemd-managed desktop apps under user@<uid>.service,
        #    as well as polkit-agent-helper@.service and systemd-run0.
        #    Remote system services like /system.slice/vsc-tunnel.service must still skip U2F.
        case "''${PAM_SERVICE:-}" in
          polkit-1 | systemd-run0)
            ;;
          *)
            in_user_service=0
            if [ -r "$cgroup_file" ]; then
              while IFS= read -r line; do
                case "$line" in
                  */user@*.service/* | */user@*.service)
                    in_user_service=1
                    break
                    ;;
                esac
              done < "$cgroup_file"
            fi
            if [ "$in_user_service" -ne 1 ]; then
              exit 0
            fi
            ;;
        esac

        user="''${PAM_USER:-''${PAM_RUSER:-}}"
        if [ -z "$user" ]; then
          exit 0
        fi

        sessions_str="$("$loginctl" show-user "$user" -p Sessions --value 2>/dev/null || true)"
        if [ -z "$sessions_str" ]; then
          exit 0
        fi

        IFS=' ' read -r -a sessions <<< "$sessions_str" || true
        for sid in "''${sessions[@]}"; do
          if session_is_local_seat "$sid" 1; then
            exit 1
          fi
        done

        exit 0
      '';
    };
in
{
  flake.nixosModules.pam-u2f = mkService {
    name = "pam-u2f";
    description = "PAM U2F YubiKey integration";
    extraOptions = {
      requireSeat = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Only trigger PAM U2F authentication for local sessions on a physical seat (local console, active unlocked graphical session, polkit-1, systemd-run0), skipping it for remote sessions like SSH and remote tunnels.";
      };
    };
    content =
      {
        cfg,
        pkgs,
        ...
      }:
      let
        checkSeat = mkCheckSeat { inherit pkgs; };

        mkSeatCheckRule =
          serviceName:
          lib.mkIf cfg.requireSeat {
            security.pam.services.${serviceName}.rules.auth.u2f-seat-check = {
              order = 10850; # immediately before u2f (order 10900)
              control = "[success=1 default=ignore]";
              modulePath = "${pkgs.linux-pam}/lib/security/pam_exec.so";
              args = [
                "quiet"
                "quiet_log"
                "${checkSeat}/bin/check-u2f-seat"
              ];
            };
          };
      in
      lib.mkMerge (
        [
          {
            environment.systemPackages = [ pkgs.pam_u2f ];

            security.pam.u2f = {
              enable = false;
              control = "sufficient";
              settings = {
                cue = true;
              };
            };
            security.pam.services.sudo.u2fAuth = true;
            security.pam.services.polkit-1.u2fAuth = true;
            security.pam.services.systemd-run0.u2fAuth = true;

            # Allow polkit-agent-helper to access FIDO/U2F devices (/dev/hidraw*)
            # and read ~/.config/Yubico/u2f_keys when security.pam.u2f.enable is false.
            systemd.services."polkit-agent-helper@".serviceConfig = {
              PrivateDevices = false;
              DeviceAllow = [
                "/dev/urandom r"
                "char-hidraw rw"
              ];
              ProtectHome = "read-only";
            };
          }
        ]
        ++ (map mkSeatCheckRule [
          "sudo"
          "polkit-1"
          "systemd-run0"
        ])
      );
  };

  perSystem =
    { pkgs, ... }:
    let
      mockLoginctl = pkgs.writeShellScript "mock-loginctl" ''
        case "''${MOCK_SCENARIO:-}" in
          local-vt)
            case "$*" in
              "show-session self -p Id --value") echo "2" ;;
              "show-session 2 -p Seat -p Remote -p Active -p LockedHint")
                printf 'Seat=seat0\nRemote=no\nActive=yes\nLockedHint=no\n'
                ;;
              *) exit 1 ;;
            esac
            ;;
          remote-ssh-with-local-desktop)
            case "$*" in
              "show-session self -p Id --value") echo "9" ;;
              "show-session 9 -p Seat -p Remote -p Active -p LockedHint")
                printf 'Seat=\nRemote=yes\nActive=yes\nLockedHint=no\n'
                ;;
              "show-user vorburger -p Sessions --value") echo "4 9" ;;
              "show-session 4 -p Seat -p Remote -p Active -p LockedHint")
                printf 'Seat=seat0\nRemote=no\nActive=yes\nLockedHint=no\n'
                ;;
              *) exit 1 ;;
            esac
            ;;
          desktop-unlocked)
            case "$*" in
              "show-session self -p Id --value") exit 1 ;;
              "show-user vorburger -p Sessions --value") echo "3 4" ;;
              "show-session 3 -p Seat -p Remote -p Active -p LockedHint")
                printf 'Seat=\nRemote=no\nActive=yes\nLockedHint=no\n'
                ;;
              "show-session 4 -p Seat -p Remote -p Active -p LockedHint")
                printf 'Seat=seat0\nRemote=no\nActive=yes\nLockedHint=no\n'
                ;;
              *) exit 1 ;;
            esac
            ;;
          desktop-locked)
            case "$*" in
              "show-session self -p Id --value") exit 1 ;;
              "show-user vorburger -p Sessions --value") echo "3 4" ;;
              "show-session 3 -p Seat -p Remote -p Active -p LockedHint")
                printf 'Seat=\nRemote=no\nActive=yes\nLockedHint=no\n'
                ;;
              "show-session 4 -p Seat -p Remote -p Active -p LockedHint")
                printf 'Seat=seat0\nRemote=no\nActive=yes\nLockedHint=yes\n'
                ;;
              *) exit 1 ;;
            esac
            ;;
          headless)
            case "$*" in
              "show-session self -p Id --value") exit 1 ;;
              "show-user vorburger -p Sessions --value") echo "3" ;;
              "show-session 3 -p Seat -p Remote -p Active -p LockedHint")
                printf 'Seat=\nRemote=no\nActive=yes\nLockedHint=no\n'
                ;;
              *) exit 1 ;;
            esac
            ;;
          *)
            exit 1
            ;;
        esac
      '';

      cgroupUserService = pkgs.writeText "cgroup-user-service" ''
        0::/user.slice/user-1000.slice/user@1000.service/app.slice/tmux-spawn-test.scope
      '';
      cgroupVscTunnel = pkgs.writeText "cgroup-vsc-tunnel" ''
        0::/system.slice/vsc-tunnel.service
      '';
      cgroupPolkit = pkgs.writeText "cgroup-polkit" ''
        0::/system.slice/system-polkit\x2dagent\x2dhelper.slice/polkit-agent-helper@1.service
      '';

      checkUserService = mkCheckSeat {
        inherit pkgs;
        loginctlBin = "${mockLoginctl}";
        cgroupFile = "${cgroupUserService}";
      };
      checkVscTunnel = mkCheckSeat {
        inherit pkgs;
        loginctlBin = "${mockLoginctl}";
        cgroupFile = "${cgroupVscTunnel}";
      };
      checkPolkit = mkCheckSeat {
        inherit pkgs;
        loginctlBin = "${mockLoginctl}";
        cgroupFile = "${cgroupPolkit}";
      };
    in
    {
      checks.pam-u2f-seat-check = pkgs.runCommand "pam-u2f-seat-check" { } ''
        assert_rc() {
          local name="$1"
          local expected="$2"
          shift 2
          local actual=0
          "$@" || actual=$?
          if [ "$actual" -ne "$expected" ]; then
            echo "FAIL: $name (expected exit $expected, got $actual)" >&2
            exit 1
          fi
          echo "PASS: $name (exit $actual)"
        }

        # 1. Direct local VT -> proceed (1)
        assert_rc "local-vt" 1 env -i \
          MOCK_SCENARIO=local-vt PAM_SERVICE=sudo PAM_USER=vorburger \
          ${checkUserService}/bin/check-u2f-seat

        # 2. Direct remote SSH with active local desktop -> skip (0)
        assert_rc "remote-ssh-with-local-desktop" 0 env -i \
          MOCK_SCENARIO=remote-ssh-with-local-desktop PAM_SERVICE=sudo PAM_USER=vorburger \
          ${checkUserService}/bin/check-u2f-seat

        # 3. Local GNOME terminal/tmux (empty PATH) -> proceed (1)
        assert_rc "desktop-unlocked-sudo" 1 env -i \
          MOCK_SCENARIO=desktop-unlocked PAM_SERVICE=sudo PAM_USER=vorburger \
          ${checkUserService}/bin/check-u2f-seat

        # 4. Locked GNOME desktop -> skip (0)
        assert_rc "desktop-locked-sudo" 0 env -i \
          MOCK_SCENARIO=desktop-locked PAM_SERVICE=sudo PAM_USER=vorburger \
          ${checkUserService}/bin/check-u2f-seat

        # 5. Headless user in user@1000.service -> skip (0)
        assert_rc "headless-sudo" 0 env -i \
          MOCK_SCENARIO=headless PAM_SERVICE=sudo PAM_USER=vorburger \
          ${checkUserService}/bin/check-u2f-seat

        # 6. VS Code Remote Tunnel with active unlocked desktop -> skip (0)
        assert_rc "vsc-tunnel-sudo" 0 env -i \
          MOCK_SCENARIO=desktop-unlocked PAM_SERVICE=sudo PAM_USER=vorburger \
          ${checkVscTunnel}/bin/check-u2f-seat

        # 7. polkit-1 with active unlocked desktop -> proceed (1)
        assert_rc "polkit-unlocked" 1 env -i \
          MOCK_SCENARIO=desktop-unlocked PAM_SERVICE=polkit-1 PAM_USER=vorburger \
          ${checkPolkit}/bin/check-u2f-seat

        # 8. polkit-1 with locked desktop -> skip (0)
        assert_rc "polkit-locked" 0 env -i \
          MOCK_SCENARIO=desktop-locked PAM_SERVICE=polkit-1 PAM_USER=vorburger \
          ${checkPolkit}/bin/check-u2f-seat

        # 9. systemd-run0 with active unlocked desktop -> proceed (1)
        assert_rc "systemd-run0-unlocked" 1 env -i \
          MOCK_SCENARIO=desktop-unlocked PAM_SERVICE=systemd-run0 PAM_USER=vorburger \
          ${checkPolkit}/bin/check-u2f-seat

        touch "$out"
      '';
    };
}
