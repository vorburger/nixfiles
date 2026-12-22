let
  inherit (import ../../lib/mk-secret.nix) mkSecret;
  inherit (import ../../lib/mk-service.nix) mkService;
  secretRcloneGdrive = mkSecret {
    name = "rclone-gdrive";
    moduleName = "_rclone_gdrive";
    mode = "0400";
    owner = "root";
    group = "root";
    hosts = [ "titan" ];
  };
  secretResticPassword = mkSecret {
    name = "restic-gdrive-password";
    moduleName = "_restic_gdrive_password";
    mode = "0400";
    owner = "root";
    group = "root";
    hosts = [ "titan" ];
  };
in
{ lib, ... }:
{
  flake.secretRules =
    recipients:
    (secretRcloneGdrive.flake.secretRules recipients)
    // (secretResticPassword.flake.secretRules recipients);

  flake.nixosModules.backup-offsite = mkService {
    name = "backup-offsite";
    description = "Encrypted offsite backups to Google Drive via Restic and Rclone (with optional ZFS snapshots)";
    extraOptions =
      { config, lib, ... }:
      {
        rcloneRemote = lib.mkOption {
          type = lib.types.str;
          default = "gdrive";
          description = "Name of the remote defined inside rcloneConfigFile.";
        };
        rcloneConfigFile = lib.mkOption {
          type = lib.types.str;
          default = "/run/secrets/rclone-gdrive";
          description = "Path to the rclone configuration file (copied per run to a private 0600 runtime file so token refreshes never touch /run/secrets).";
        };
        defaultPasswordFile = lib.mkOption {
          type = lib.types.str;
          default = "/run/secrets/restic-gdrive-password";
          description = "Default Restic repository password file shared across repos unless overridden per repo.";
        };
        prometheusTextfileDir = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default =
            if config.services.metrics-exporter.enable then
              config.services.metrics-exporter.textfileDir
            else
              null;
          description = "Directory where backup-offsite.prom is written for node_exporter textfile collector (null to disable).";
        };
        stateDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/backup-offsite";
          description = "Persistent state directory storing per-repo JSON metrics state.";
        };
        repos = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                remotePath = lib.mkOption {
                  type = lib.types.str;
                  example = "titan-backups/services";
                  description = "Destination path inside the rclone remote for this Restic repository.";
                };
                datasets = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  example = [
                    "bardioc/services/enola"
                    "bardioc/services/pocket-id"
                    "bardioc/services/prometheus"
                  ];
                  description = "Optional ZFS dataset names (must be declared with fsType = \"zfs\" in config.fileSystems) to snapshot and back up.";
                };
                extraPaths = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  example = [ "/home/vorburger" ];
                  description = "Additional non-ZFS absolute paths to include in the backup (can be used on non-ZFS hosts with datasets = [ ]).";
                };
                afterUnits = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  example = [
                    "backup-enola.service"
                    "backup-pocket-id.service"
                    "backup-prometheus.service"
                  ];
                  description = "Systemd units this backup service should run after (e.g. local hot-backup services).";
                };
                passwordFile = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  description = "Optional per-repo Restic password file overriding defaultPasswordFile.";
                };
                calendar = lib.mkOption {
                  type = lib.types.str;
                  default = "*-*-* 02:00:00";
                  description = "Systemd OnCalendar schedule for the backup + prune run.";
                };
                checkCalendar = lib.mkOption {
                  type = lib.types.str;
                  default = "Sun *-*-* 05:00:00";
                  description = "Systemd OnCalendar schedule for the repository integrity check run.";
                };
                packSizeMiB = lib.mkOption {
                  type = lib.types.ints.positive;
                  default = 64;
                  description = "Restic pack file size in MiB (larger packs reduce Google Drive file count and API overhead).";
                };
                maxTransfer = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = "700G";
                  description = "Safety cap passed as --max-transfer to rclone (stays below Google Drive's 750 GiB/day upload quota; null to disable).";
                };
                bwlimit = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  example = "20M";
                  description = "Optional rclone bandwidth limit (--bwlimit); null means unthrottled.";
                };
                tpsLimit = lib.mkOption {
                  type = lib.types.ints.positive;
                  default = 8;
                  description = "rclone API transactions per second limit (--tpslimit / --tpslimit-burst).";
                };
                driveChunkSize = lib.mkOption {
                  type = lib.types.str;
                  default = "64M";
                  description = "Google Drive resumable upload chunk size (--drive-chunk-size).";
                };
                initialize = lib.mkOption {
                  type = lib.types.bool;
                  default = true;
                  description = "Automatically initialize the Restic repository if it does not exist yet (exit code 10).";
                };
                exclude = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  description = "Exclude patterns passed to `restic backup --exclude`.";
                };
                extraBackupArgs = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  description = "Additional CLI arguments appended to `restic backup`.";
                };
                retention = {
                  keepDaily = lib.mkOption {
                    type = lib.types.ints.unsigned;
                    default = 7;
                    description = "Number of daily snapshots to retain.";
                  };
                  keepWeekly = lib.mkOption {
                    type = lib.types.ints.unsigned;
                    default = 4;
                    description = "Number of weekly snapshots to retain.";
                  };
                  keepMonthly = lib.mkOption {
                    type = lib.types.ints.unsigned;
                    default = 12;
                    description = "Number of monthly snapshots to retain.";
                  };
                  keepYearly = lib.mkOption {
                    type = lib.types.ints.unsigned;
                    default = 2;
                    description = "Number of yearly snapshots to retain.";
                  };
                };
                checkReadDataSubset = lib.mkOption {
                  type = lib.types.str;
                  default = "5%";
                  description = "Value passed to `restic check --read-data-subset=...`.";
                };
              };
            }
          );
          default = { };
          description = "Declarative offsite Restic repositories backed by Google Drive via Rclone.";
        };
      };
    content =
      {
        cfg,
        config,
        pkgs,
        lib,
        utils,
        ...
      }:
      let
        rcloneSecretExists = builtins.pathExists ../../secrets/encrypted/rclone-gdrive.age;
        passwordSecretExists = builtins.pathExists ../../secrets/encrypted/restic-gdrive-password.age;

        metricsDir = "${cfg.stateDir}/metrics";
        promOutput =
          if cfg.prometheusTextfileDir != null then
            "${cfg.prometheusTextfileDir}/backup-offsite.prom"
          else
            null;

        anyRepoUsesDatasets = lib.any (repo: repo.datasets != [ ]) (lib.attrValues cfg.repos);

        # Map declared ZFS dataset names to their legacy mountpoints from config.fileSystems.
        zfsDatasetMountpoints = lib.listToAttrs (
          lib.mapAttrsToList (mountpoint: fs: lib.nameValuePair fs.device mountpoint) (
            lib.filterAttrs (_mountpoint: fs: fs.fsType == "zfs") config.fileSystems
          )
        );

        mkRcloneArgs =
          repo:
          lib.concatStringsSep " " (
            [
              "serve"
              "restic"
              "--stdio"
              "--drive-use-trash=false"
              "--drive-stop-on-upload-limit"
              "--drive-chunk-size"
              repo.driveChunkSize
              "--tpslimit"
              (toString repo.tpsLimit)
              "--tpslimit-burst"
              (toString repo.tpsLimit)
            ]
            ++ lib.optionals (repo.maxTransfer != null) [
              "--max-transfer"
              repo.maxTransfer
            ]
            ++ lib.optionals (repo.bwlimit != null) [
              "--bwlimit"
              repo.bwlimit
            ]
          );

        mkRepoPasswordFile =
          repo: if repo.passwordFile != null then repo.passwordFile else cfg.defaultPasswordFile;

        runtimePath = [
          pkgs.restic
          pkgs.rclone
          pkgs.jq
          pkgs.util-linux
          pkgs.coreutils
          pkgs.systemd
          pkgs.python3
        ]
        ++ lib.optional anyRepoUsesDatasets config.boot.zfs.package;

        mkBackupService =
          name: repo:
          let
            usesDatasets = repo.datasets != [ ];
            resolvedDatasets = map (ds: {
              dataset = ds;
              mountpoint = zfsDatasetMountpoints.${ds} or "";
            }) repo.datasets;
            mountUnits = map (d: utils.escapeSystemdPath d.mountpoint + ".mount") (
              lib.filter (d: d.mountpoint != "") resolvedDatasets
            );
            passwordFile = mkRepoPasswordFile repo;
            rcloneArgs = mkRcloneArgs repo;
            remoteUri = "rclone:${cfg.rcloneRemote}:${repo.remotePath}";
            cacheDir = "/var/cache/backup-offsite/${name}";
            snapName = "backup-offsite-${name}";
            backupPaths = map (d: d.mountpoint) resolvedDatasets ++ repo.extraPaths;
            excludeArgs = lib.concatMap (p: [
              "--exclude"
              p
            ]) repo.exclude;
            retentionArgs = [
              "--keep-daily"
              (toString repo.retention.keepDaily)
              "--keep-weekly"
              (toString repo.retention.keepWeekly)
              "--keep-monthly"
              (toString repo.retention.keepMonthly)
              "--keep-yearly"
              (toString repo.retention.keepYearly)
            ];
            runnerScript = pkgs.writeShellScript "backup-offsite-${name}-run" ''
              set -euo pipefail

              START_TS="$(date +%s)"
              BACKUP_RECORDED=0
              ${lib.optionalString usesDatasets ''
                MOUNTED_SNAPS=()
                CREATED_SNAPS=()
              ''}

              record_failure() {
                local end_ts duration
                end_ts="$(date +%s)"
                duration="$((end_ts - START_TS))"
                ${lib.optionalString (promOutput != null) ''
                  if [ "$BACKUP_RECORDED" -ne 1 ]; then
                    python3 ${./_backup-offsite-metrics.py} record-backup \
                      --state-dir ${lib.escapeShellArg metricsDir} \
                      --output ${lib.escapeShellArg promOutput} \
                      --repo ${lib.escapeShellArg name} \
                      --success 0 \
                      --timestamp "$end_ts" \
                      --duration "$duration" || true
                    BACKUP_RECORDED=1
                  fi
                ''}
              }

              cleanup() {
                local rc=$?
                set +e
                ${lib.optionalString usesDatasets ''
                  for ((i = ''${#MOUNTED_SNAPS[@]} - 1; i >= 0; i--)); do
                    umount "''${MOUNTED_SNAPS[i]}"
                  done
                  for ((i = ''${#CREATED_SNAPS[@]} - 1; i >= 0; i--)); do
                    zfs destroy "''${CREATED_SNAPS[i]}"
                  done
                ''}
                if [ "$rc" -ne 0 ] || [ "$BACKUP_RECORDED" -ne 1 ]; then
                  record_failure
                fi
                exit "$rc"
              }
              trap cleanup EXIT

              if [ ! -f ${lib.escapeShellArg cfg.rcloneConfigFile} ]; then
                echo "Error: rclone config file ${cfg.rcloneConfigFile} not found. See docs/docs/reference/backup-offsite.md for one-time GCP OAuth + ragenix setup." >&2
                exit 1
              fi
              if [ ! -f ${lib.escapeShellArg passwordFile} ]; then
                echo "Error: Restic password file ${passwordFile} not found. See docs/docs/reference/backup-offsite.md for one-time ragenix setup." >&2
                exit 1
              fi

              install -m 0600 ${lib.escapeShellArg cfg.rcloneConfigFile} "$RUNTIME_DIRECTORY/rclone.conf"
              export RCLONE_CONFIG="$RUNTIME_DIRECTORY/rclone.conf"
              export RESTIC_REPOSITORY=${lib.escapeShellArg remoteUri}
              export RESTIC_PASSWORD_FILE=${lib.escapeShellArg passwordFile}
              export RESTIC_CACHE_DIR=${lib.escapeShellArg cacheDir}
              export RESTIC_PACK_SIZE=${lib.escapeShellArg (toString repo.packSizeMiB)}
              RCLONE_ARGS=${lib.escapeShellArg rcloneArgs}

              mkdir -p ${lib.escapeShellArg cacheDir} ${lib.escapeShellArg metricsDir}

              ${lib.optionalString usesDatasets ''
                # Verify every declared ZFS dataset is actually mounted before snapshotting or backing up.
                ${lib.concatMapStringsSep "\n" (d: ''
                  src_mount="$(findmnt -rn -o SOURCE --target ${lib.escapeShellArg d.mountpoint} || true)"
                  if [ "$src_mount" != ${lib.escapeShellArg d.dataset} ]; then
                    echo "Error: Expected ${d.dataset} to be mounted at ${d.mountpoint}, got '$src_mount'." >&2
                    exit 1
                  fi
                '') resolvedDatasets}

                # Create ephemeral read-only snapshots and bind-mount over canonical paths inside PrivateMounts.
                ${lib.concatMapStringsSep "\n" (d: ''
                  snap=${lib.escapeShellArg "${d.dataset}@${snapName}"}
                  if zfs list -H -t snapshot "$snap" >/dev/null 2>&1; then
                    echo "Removing stale snapshot $snap..."
                    zfs destroy "$snap"
                  fi
                  zfs snapshot "$snap"
                  CREATED_SNAPS+=("$snap")
                  mount -t zfs -o ro "$snap" ${lib.escapeShellArg d.mountpoint}
                  MOUNTED_SNAPS+=(${lib.escapeShellArg d.mountpoint})
                '') resolvedDatasets}
              ''}

              # Check repository existence; exit code 10 means repository does not exist yet.
              cat_rc=0
              restic -o "rclone.args=$RCLONE_ARGS" cat config >/dev/null 2>&1 || cat_rc=$?
              if [ "$cat_rc" -eq 10 ]; then
                ${
                  if repo.initialize then
                    ''
                      echo "Initializing new Restic repository at $RESTIC_REPOSITORY..."
                      restic -o "rclone.args=$RCLONE_ARGS" init --pack-size ${lib.escapeShellArg (toString repo.packSizeMiB)}
                    ''
                  else
                    ''
                      echo "Error: Restic repository $RESTIC_REPOSITORY does not exist and initialize = false." >&2
                      exit 10
                    ''
                }
              elif [ "$cat_rc" -ne 0 ]; then
                echo "Error: Failed to access Restic repository $RESTIC_REPOSITORY (exit code $cat_rc)." >&2
                exit "$cat_rc"
              fi

              # Clear any stale locks left behind by interrupted runs.
              restic -o "rclone.args=$RCLONE_ARGS" unlock >/dev/null 2>&1 || true

              echo "Starting offsite backup for repo '${name}'..."
              SUMMARY_JSONL="$RUNTIME_DIRECTORY/backup.jsonl"
              restic -o "rclone.args=$RCLONE_ARGS" backup \
                --pack-size ${lib.escapeShellArg (toString repo.packSizeMiB)} \
                --compression auto \
                --one-file-system \
                --json \
                ${lib.escapeShellArgs excludeArgs} \
                ${lib.escapeShellArgs repo.extraBackupArgs} \
                ${lib.escapeShellArgs backupPaths} \
                >"$SUMMARY_JSONL"

              summary="$(jq -cs 'map(select(.message_type == "summary")) | last // empty' "$SUMMARY_JSONL")"
              if [ -z "$summary" ]; then
                echo "Error: Restic backup did not emit a summary JSON record." >&2
                exit 1
              fi
              echo "Backup summary: $summary"
              data_added="$(echo "$summary" | jq -r '.data_added // 0')"
              bytes_processed="$(echo "$summary" | jq -r '.total_bytes_processed // 0')"

              echo "Applying retention policy and pruning repo '${name}'..."
              restic -o "rclone.args=$RCLONE_ARGS" forget --prune ${lib.escapeShellArgs retentionArgs}

              echo "Collecting repository stats for '${name}'..."
              repo_size="$(restic -o "rclone.args=$RCLONE_ARGS" stats --mode raw-data --json | jq -r '.total_size // 0')"
              restore_size="$(restic -o "rclone.args=$RCLONE_ARGS" stats --mode restore-size latest --json | jq -r '.total_size // 0')"
              snapshots_count="$(restic -o "rclone.args=$RCLONE_ARGS" snapshots --json | jq -r 'length')"

              END_TS="$(date +%s)"
              DURATION="$((END_TS - START_TS))"
              ${lib.optionalString (promOutput != null) ''
                python3 ${./_backup-offsite-metrics.py} record-backup \
                  --state-dir ${lib.escapeShellArg metricsDir} \
                  --output ${lib.escapeShellArg promOutput} \
                  --repo ${lib.escapeShellArg name} \
                  --success 1 \
                  --timestamp "$END_TS" \
                  --duration "$DURATION" \
                  --data-added "$data_added" \
                  --bytes-processed "$bytes_processed" \
                  --repo-size "$repo_size" \
                  --restore-size "$restore_size" \
                  --snapshots "$snapshots_count"
              ''}
              BACKUP_RECORDED=1
              echo "Offsite backup for repo '${name}' completed in ''${DURATION}s (added=''${data_added}B, repo=''${repo_size}B, snapshots=''${snapshots_count})."
            '';
          in
          lib.nameValuePair "backup-offsite-${name}" {
            description = "Offsite backup to Google Drive (Restic repo: ${name})";
            requires = mountUnits;
            wants = [ "network-online.target" ];
            after = mountUnits ++ repo.afterUnits ++ [ "network-online.target" ];
            path = runtimePath;
            serviceConfig = {
              Type = "oneshot";
              User = "root";
              PrivateMounts = usesDatasets;
              RuntimeDirectory = "backup-offsite-${name}";
              CacheDirectory = "backup-offsite/${name}";
              StateDirectory = "backup-offsite";
              UMask = "0077";
              ExecStart = "${pkgs.systemd}/bin/systemd-inhibit --what=sleep --who=backup-offsite-${name} --why=\"Offsite backup (${name}) to Google Drive\" --mode=block ${runnerScript}";
            };
          };

        mkCheckService =
          name: repo:
          let
            passwordFile = mkRepoPasswordFile repo;
            rcloneArgs = mkRcloneArgs repo;
            remoteUri = "rclone:${cfg.rcloneRemote}:${repo.remotePath}";
            cacheDir = "/var/cache/backup-offsite/${name}";
            checkScript = pkgs.writeShellScript "backup-offsite-${name}-check-run" ''
              set -euo pipefail

              START_TS="$(date +%s)"
              CHECK_RECORDED=0

              cleanup() {
                local rc=$?
                set +e
                local end_ts duration
                end_ts="$(date +%s)"
                duration="$((end_ts - START_TS))"
                ${lib.optionalString (promOutput != null) ''
                  if [ "$CHECK_RECORDED" -ne 1 ]; then
                    python3 ${./_backup-offsite-metrics.py} record-check \
                      --state-dir ${lib.escapeShellArg metricsDir} \
                      --output ${lib.escapeShellArg promOutput} \
                      --repo ${lib.escapeShellArg name} \
                      --success 0 \
                      --timestamp "$end_ts" \
                      --duration "$duration" || true
                    CHECK_RECORDED=1
                  fi
                ''}
                exit "$rc"
              }
              trap cleanup EXIT

              if [ ! -f ${lib.escapeShellArg cfg.rcloneConfigFile} ]; then
                echo "Error: rclone config file ${cfg.rcloneConfigFile} not found." >&2
                exit 1
              fi
              if [ ! -f ${lib.escapeShellArg passwordFile} ]; then
                echo "Error: Restic password file ${passwordFile} not found." >&2
                exit 1
              fi

              install -m 0600 ${lib.escapeShellArg cfg.rcloneConfigFile} "$RUNTIME_DIRECTORY/rclone.conf"
              export RCLONE_CONFIG="$RUNTIME_DIRECTORY/rclone.conf"
              export RESTIC_REPOSITORY=${lib.escapeShellArg remoteUri}
              export RESTIC_PASSWORD_FILE=${lib.escapeShellArg passwordFile}
              export RESTIC_CACHE_DIR=${lib.escapeShellArg cacheDir}
              export RESTIC_PACK_SIZE=${lib.escapeShellArg (toString repo.packSizeMiB)}
              RCLONE_ARGS=${lib.escapeShellArg rcloneArgs}

              mkdir -p ${lib.escapeShellArg cacheDir} ${lib.escapeShellArg metricsDir}

              restic -o "rclone.args=$RCLONE_ARGS" unlock >/dev/null 2>&1 || true

              echo "Running Restic integrity check for repo '${name}' (subset=${repo.checkReadDataSubset})..."
              restic -o "rclone.args=$RCLONE_ARGS" check --read-data-subset=${lib.escapeShellArg repo.checkReadDataSubset}

              END_TS="$(date +%s)"
              DURATION="$((END_TS - START_TS))"
              ${lib.optionalString (promOutput != null) ''
                python3 ${./_backup-offsite-metrics.py} record-check \
                  --state-dir ${lib.escapeShellArg metricsDir} \
                  --output ${lib.escapeShellArg promOutput} \
                  --repo ${lib.escapeShellArg name} \
                  --success 1 \
                  --timestamp "$END_TS" \
                  --duration "$DURATION"
              ''}
              CHECK_RECORDED=1
              echo "Offsite integrity check for repo '${name}' passed in ''${DURATION}s."
            '';
          in
          lib.nameValuePair "backup-offsite-${name}-check" {
            description = "Integrity check for offsite Restic repository ${name}";
            wants = [ "network-online.target" ];
            after = [ "network-online.target" ];
            path = runtimePath;
            serviceConfig = {
              Type = "oneshot";
              User = "root";
              RuntimeDirectory = "backup-offsite-${name}-check";
              CacheDirectory = "backup-offsite/${name}";
              StateDirectory = "backup-offsite";
              UMask = "0077";
              ExecStart = "${pkgs.systemd}/bin/systemd-inhibit --what=sleep --who=backup-offsite-${name}-check --why=\"Offsite Restic check (${name})\" --mode=block ${checkScript}";
            };
          };

        mkCliWrapper =
          name: repo:
          let
            passwordFile = mkRepoPasswordFile repo;
            rcloneArgs = mkRcloneArgs repo;
            remoteUri = "rclone:${cfg.rcloneRemote}:${repo.remotePath}";
            cacheDir = "/var/cache/backup-offsite/${name}";
          in
          pkgs.writeShellApplication {
            name = "backup-offsite-${name}-restic";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.rclone
              pkgs.restic
            ];
            text = ''
              set -euo pipefail
              if [ ! -f ${lib.escapeShellArg cfg.rcloneConfigFile} ]; then
                echo "Error: rclone config file ${cfg.rcloneConfigFile} not found." >&2
                exit 1
              fi
              if [ ! -f ${lib.escapeShellArg passwordFile} ]; then
                echo "Error: Restic password file ${passwordFile} not found." >&2
                exit 1
              fi
              TMP_RCLONE="$(mktemp)"
              trap 'rm -f "$TMP_RCLONE"' EXIT
              install -m 0600 ${lib.escapeShellArg cfg.rcloneConfigFile} "$TMP_RCLONE"
              export RCLONE_CONFIG="$TMP_RCLONE"
              export RESTIC_REPOSITORY=${lib.escapeShellArg remoteUri}
              export RESTIC_PASSWORD_FILE=${lib.escapeShellArg passwordFile}
              export RESTIC_CACHE_DIR=${lib.escapeShellArg cacheDir}
              export RESTIC_PACK_SIZE=${lib.escapeShellArg (toString repo.packSizeMiB)}
              exec restic -o rclone.args=${lib.escapeShellArg rcloneArgs} "$@"
            '';
          };

        backupServices = lib.mapAttrs' mkBackupService cfg.repos;
        checkServices = lib.mapAttrs' mkCheckService cfg.repos;

        backupTimers = lib.mapAttrs' (
          name: repo:
          lib.nameValuePair "backup-offsite-${name}" {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = repo.calendar;
              RandomizedDelaySec = "15m";
              Persistent = true;
            };
          }
        ) cfg.repos;

        checkTimers = lib.mapAttrs' (
          name: repo:
          lib.nameValuePair "backup-offsite-${name}-check" {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = repo.checkCalendar;
              RandomizedDelaySec = "15m";
              Persistent = true;
            };
          }
        ) cfg.repos;

        promSyncService = lib.optionalAttrs (promOutput != null) {
          backup-offsite-prom-sync = {
            description = "Sync offsite backup metrics state to Prometheus textfile collector";
            wantedBy = [ "multi-user.target" ];
            after = [ "systemd-tmpfiles-setup.service" ];
            unitConfig.ConditionPathExists = metricsDir;
            path = [ pkgs.python3 ];
            serviceConfig = {
              Type = "oneshot";
              User = "root";
              ExecStart = "${lib.getExe pkgs.python3} ${./_backup-offsite-metrics.py} render --state-dir ${lib.escapeShellArg metricsDir} --output ${lib.escapeShellArg promOutput}";
            };
          };
        };

        missingDatasetAssertions = lib.concatLists (
          lib.mapAttrsToList (
            name: repo:
            map (ds: {
              assertion = builtins.hasAttr ds zfsDatasetMountpoints;
              message = "services.backup-offsite.repos.${name}: ZFS dataset '${ds}' is not declared with fsType = \"zfs\" in config.fileSystems.";
            }) repo.datasets
          ) cfg.repos
        );

        nonEmptyPathsAssertions = lib.mapAttrsToList (name: repo: {
          assertion = repo.datasets != [ ] || repo.extraPaths != [ ];
          message = "services.backup-offsite.repos.${name}: must specify at least one dataset or extraPath.";
        }) cfg.repos;
      in
      lib.mkMerge [
        (lib.mkIf rcloneSecretExists secretRcloneGdrive.flake.nixosModules._rclone_gdrive)
        (lib.mkIf passwordSecretExists secretResticPassword.flake.nixosModules._restic_gdrive_password)
        {
          assertions = missingDatasetAssertions ++ nonEmptyPathsAssertions;
          environment.systemPackages = lib.mapAttrsToList mkCliWrapper cfg.repos;
          systemd.services = backupServices // checkServices // promSyncService;
          systemd.timers = backupTimers // checkTimers;
        }
      ];
  };

  perSystem =
    { pkgs, system, ... }:
    lib.optionalAttrs (system == "x86_64-linux") {
      checks.backup-offsite =
        pkgs.runCommand "backup-offsite-check"
          {
            nativeBuildInputs = [
              pkgs.python3
              pkgs.restic
              pkgs.rclone
              pkgs.jq
              pkgs.diffutils
              pkgs.coreutils
            ];
          }
          ''
            set -euo pipefail

            echo "=== 1. Python syntax & unit tests for _backup-offsite-metrics.py ==="
            python3 -m py_compile ${./_backup-offsite-metrics.py}
            python3 - <<'EOF'
            import importlib.util
            import tempfile
            import unittest
            from pathlib import Path

            spec = importlib.util.spec_from_file_location(
                "backup_offsite_metrics",
                "${./_backup-offsite-metrics.py}",
            )
            mod = importlib.util.module_from_spec(spec)
            assert spec.loader is not None
            spec.loader.exec_module(mod)


            class TestBackupOffsiteMetrics(unittest.TestCase):
                def test_failure_preserves_last_success(self):
                    with tempfile.TemporaryDirectory() as tmp:
                        state_dir = Path(tmp) / "metrics"
                        out = Path(tmp) / "backup-offsite.prom"

                        mod.main([
                            "record-backup",
                            "--state-dir", str(state_dir),
                            "--output", str(out),
                            "--repo", "services",
                            "--success", "1",
                            "--timestamp", "1000",
                            "--duration", "42",
                            "--data-added", "5000",
                            "--bytes-processed", "10000",
                            "--repo-size", "8000",
                            "--restore-size", "12000",
                            "--snapshots", "3",
                        ])
                        mod.main([
                            "record-backup",
                            "--state-dir", str(state_dir),
                            "--output", str(out),
                            "--repo", "services",
                            "--success", "0",
                            "--timestamp", "2000",
                            "--duration", "7",
                        ])

                        text = out.read_text(encoding="utf-8")
                        self.assertIn('backup_offsite_last_success_timestamp_seconds{repo="services"} 1000', text)
                        self.assertIn('backup_offsite_last_run_timestamp_seconds{repo="services"} 2000', text)
                        self.assertIn('backup_offsite_last_run_success{repo="services"} 0', text)
                        self.assertIn('backup_offsite_repo_size_bytes{repo="services"} 8000', text)
                        self.assertIn('backup_offsite_snapshots_count{repo="services"} 3', text)

                def test_multi_repo_no_duplicate_headers(self):
                    with tempfile.TemporaryDirectory() as tmp:
                        state_dir = Path(tmp) / "metrics"
                        out = Path(tmp) / "backup-offsite.prom"

                        for repo, size in [("services", "100"), ("private", "200")]:
                            mod.main([
                                "record-backup",
                                "--state-dir", str(state_dir),
                                "--output", str(out),
                                "--repo", repo,
                                "--success", "1",
                                "--timestamp", "1500",
                                "--duration", "10",
                                "--data-added", "50",
                                "--bytes-processed", "100",
                                "--repo-size", size,
                                "--restore-size", size,
                                "--snapshots", "1",
                            ])
                            mod.main([
                                "record-check",
                                "--state-dir", str(state_dir),
                                "--output", str(out),
                                "--repo", repo,
                                "--success", "1",
                                "--timestamp", "1600",
                                "--duration", "5",
                            ])

                        lines = out.read_text(encoding="utf-8").splitlines()
                        help_lines = [ln for ln in lines if ln.startswith("# HELP ")]
                        type_lines = [ln for ln in lines if ln.startswith("# TYPE ")]
                        self.assertEqual(len(help_lines), len(set(help_lines)))
                        self.assertEqual(len(type_lines), len(set(type_lines)))
                        self.assertIn('backup_offsite_repo_size_bytes{repo="private"} 200', lines)
                        self.assertIn('backup_offsite_repo_size_bytes{repo="services"} 100', lines)
                        self.assertIn('backup_offsite_last_check_success{repo="services"} 1', lines)

                def test_label_escaping(self):
                    self.assertEqual(mod.escape_label_value('a"b\\c\nd'), 'a\\"b\\\\c\\nd')


            suite = unittest.defaultTestLoader.loadTestsFromTestCase(TestBackupOffsiteMetrics)
            result = unittest.TextTestRunner(verbosity=2).run(suite)
            raise SystemExit(0 if result.wasSuccessful() else 1)
            EOF

            echo "=== 2. Hermetic restic + rclone round-trip test ==="
            TEST_ROOT="$(mktemp -d)"
            export HOME="$TEST_ROOT/home"
            mkdir -p "$HOME" "$TEST_ROOT/src/enola" "$TEST_ROOT/src/pocket-id" "$TEST_ROOT/src/prometheus" "$TEST_ROOT/remote" "$TEST_ROOT/restore" "$TEST_ROOT/cache" "$TEST_ROOT/metrics"
            echo "enola-state-v1" > "$TEST_ROOT/src/enola/data.txt"
            echo "pocket-id-state-v1" > "$TEST_ROOT/src/pocket-id/pocket-id.db"
            echo "prom-block-v1" > "$TEST_ROOT/src/prometheus/block.bin"
            printf '%s\n' "super-secret-test-password" > "$TEST_ROOT/password"
            cat > "$TEST_ROOT/rclone.conf" <<RCLONE_EOF
            [localtest]
            type = local
            RCLONE_EOF

            export RCLONE_CONFIG="$TEST_ROOT/rclone.conf"
            export RESTIC_REPOSITORY="rclone:localtest:$TEST_ROOT/remote"
            export RESTIC_PASSWORD_FILE="$TEST_ROOT/password"
            export RESTIC_CACHE_DIR="$TEST_ROOT/cache"
            export RESTIC_PACK_SIZE=64
            RCLONE_ARGS="serve restic --stdio --drive-use-trash=false --drive-stop-on-upload-limit --drive-chunk-size 64M --tpslimit 8 --tpslimit-burst 8 --max-transfer 700G"

            cat_rc=0
            restic -o "rclone.args=$RCLONE_ARGS" cat config >/dev/null 2>&1 || cat_rc=$?
            if [ "$cat_rc" -ne 10 ]; then
              echo "Expected restic cat config exit code 10 on missing repo, got $cat_rc" >&2
              exit 1
            fi

            restic -o "rclone.args=$RCLONE_ARGS" init --pack-size 64
            restic -o "rclone.args=$RCLONE_ARGS" backup \
              --pack-size 64 \
              --compression auto \
              --one-file-system \
              --json \
              "$TEST_ROOT/src" > "$TEST_ROOT/backup.jsonl"

            summary="$(jq -cs 'map(select(.message_type == "summary")) | last // empty' "$TEST_ROOT/backup.jsonl")"
            test -n "$summary"
            data_added="$(echo "$summary" | jq -r '.data_added // 0')"
            bytes_processed="$(echo "$summary" | jq -r '.total_bytes_processed // 0')"

            restic -o "rclone.args=$RCLONE_ARGS" forget --prune --keep-daily 7 --keep-weekly 4 --keep-monthly 12 --keep-yearly 2
            repo_size="$(restic -o "rclone.args=$RCLONE_ARGS" stats --mode raw-data --json | jq -r '.total_size // 0')"
            restore_size="$(restic -o "rclone.args=$RCLONE_ARGS" stats --mode restore-size latest --json | jq -r '.total_size // 0')"
            snapshots_count="$(restic -o "rclone.args=$RCLONE_ARGS" snapshots --json | jq -r 'length')"
            test "$snapshots_count" -eq 1

            restic -o "rclone.args=$RCLONE_ARGS" check --read-data-subset=100%
            restic -o "rclone.args=$RCLONE_ARGS" restore latest --target "$TEST_ROOT/restore"
            diff -rq "$TEST_ROOT/src" "$TEST_ROOT/restore/$TEST_ROOT/src"

            python3 ${./_backup-offsite-metrics.py} record-backup \
              --state-dir "$TEST_ROOT/metrics" \
              --output "$TEST_ROOT/backup-offsite.prom" \
              --repo services \
              --success 1 \
              --timestamp 1700000000 \
              --duration 3 \
              --data-added "$data_added" \
              --bytes-processed "$bytes_processed" \
              --repo-size "$repo_size" \
              --restore-size "$restore_size" \
              --snapshots "$snapshots_count"

            grep -q 'backup_offsite_snapshots_count{repo="services"} 1' "$TEST_ROOT/backup-offsite.prom"
            echo "OK: backup-offsite unit and hermetic restic+rclone round-trip checks passed" > $out
          '';
    };
}
