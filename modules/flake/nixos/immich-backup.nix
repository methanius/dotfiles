# Backup of immich's media (nixos/immich.nix) to Proton Drive, with the
# official Proton Drive CLI (nixpkgs' proton-drive-cli). Restic isn't used: its
# only route to Proton Drive is rclone's protondrive backend, which has no
# maintainer and has failed uploads since Proton's late-2025 API changes.
#
#   immich-backup.timer          nightly, after immich's 02:00 DB dump: upload
#                                files that are new or changed since the last run
#   immich-backup-verify.timer   monthly: download a random ~5 GiB sample (always
#                                with the newest DB dump), compare each file's
#                                sha256 with the manifest, compare the listing of
#                                the sampled folders, and check the last backup
#                                isn't stale
#
# The CLI itself already verifies every download: block signatures and the
# sha1 recorded at upload (IntegrityError otherwise). The sha256 check against
# the local manifest is the independent one: it would catch the wrong content
# having been uploaded in the first place.
#
# Backed up: library/ upload/ profile/ backups/ (immich's own list; thumbs/
# and encoded-video/ are rebuilt by immich's jobs after a restore). Remote
# layout: /my-files/immich-backup/{library,upload,profile,backups,manifest.json}.
# Nothing is deleted on Proton: deleted photos stay in the backup, changed
# files become new revisions. See _immich-backup/immich_backup.py.
#
# Every result is pushed to ntfy topic optiplex_backup (failures of either
# job at high priority, the monthly check also when it passes) as
# zfs-writer, ZED's ntfy user (token ntfy_zed_token, ACL ntfy_auth_access in
# secrets/home-lab.yaml).
#
# One-time sign-in (the session lives in /var/lib/immich-backup/proton as a
# root/immich-only file: it has full access to the Proton account, so it
# isn't in sops either; Proton refreshes it itself):
#   sudo immich-backup-proton auth login     # open the printed URL anywhere
#   sudo systemctl start immich-backup       # first upload; then the timers
#   journalctl -fu immich-backup
# Look around or restore with the same wrapper, e.g.
#   sudo immich-backup-proton filesystem list /my-files/immich-backup
#   sudo immich-backup-proton filesystem download /my-files/immich-backup/library /some/dir
{
  flake.modules.nixos.immich-backup =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      immich = config.services.immich;
      stateDir = "/var/lib/immich-backup";
      topic = "optiplex_backup";
      # ntfy on this host, on the cable address (as ZED uses it).
      ntfyUrl = config.services.zfs.zed.settings.ZED_NTFY_URL;
      tokenFile = config.sops.secrets.ntfy_zed_token.path;

      environment = {
        PROTON_DRIVE = lib.getExe pkgs.proton-drive-cli;
        # Session, crypto cache and logs, all in one place.
        PROTON_DRIVE_CACHE_DIR = "${stateDir}/proton";
        # No keyring daemon on a headless host: a 0600 file in the state dir.
        PROTON_DRIVE_CREDENTIALS_STORE = "unsafe_file";
        PROTON_DRIVE_LOG_LEVEL = "INFO";
        HOME = stateDir;
        IMMICH_BACKUP_MEDIA = immich.mediaLocation;
        IMMICH_BACKUP_INCLUDE = "library upload profile backups";
        IMMICH_BACKUP_REMOTE = "/my-files/immich-backup";
        IMMICH_BACKUP_STATE = stateDir;
        # verify: sample size, and how stale the last backup may be.
        IMMICH_BACKUP_SAMPLE_BYTES = toString (5 * 1024 * 1024 * 1024);
        IMMICH_BACKUP_SAMPLE_FILES = "300";
        IMMICH_BACKUP_LIST_DIRS = "50";
        IMMICH_BACKUP_MAX_AGE_HOURS = "50";
      };

      script = pkgs.writers.writePython3Bin "immich-backup" {
        flakeIgnore = [
          "E501"
          "W503"
        ];
      } (builtins.readFile ./_immich-backup/immich_backup.py);

      # The proton-drive CLI as the backup's user and session, for sign-in,
      # browsing and restores. Run with sudo.
      protonWrapper = pkgs.writeShellApplication {
        name = "immich-backup-proton";
        runtimeInputs = [ pkgs.util-linux ];
        text = ''
          cd ${stateDir}
          exec runuser -u ${immich.user} -- env ${
            lib.concatStringsSep " " (
              lib.mapAttrsToList (k: v: "${k}=${lib.escapeShellArg v}") {
                inherit (environment)
                  PROTON_DRIVE_CACHE_DIR
                  PROTON_DRIVE_CREDENTIALS_STORE
                  PROTON_DRIVE_LOG_LEVEL
                  HOME
                  ;
              }
            )
          } ${environment.PROTON_DRIVE} "$@"
        '';
      };

      # ExecStopPost, as root (for the token): push the job's result to ntfy.
      # $1: "always" or "failure" (only when the job failed); $2: title.
      notify = pkgs.writeShellApplication {
        name = "immich-backup-notify";
        runtimeInputs = [
          pkgs.curl
          pkgs.systemd
          pkgs.coreutils
        ];
        text = ''
          mode=$1 title=$2 job=$3
          if [[ $SERVICE_RESULT == success ]]; then
            [[ $mode == always ]] || exit 0
            priority=default tags=white_check_mark
          else
            priority=high tags=warning title="$title failed"
          fi
          # The script's own summary; the journal if it never got to write one
          # (crash, timeout, killed).
          report=${stateDir}/report-$job
          if [[ -s $report ]]; then
            body=$(head -c 3000 "$report")
          else
            body=$(printf '%s (%s %s)\n%s' "$SERVICE_RESULT" "$EXIT_CODE" "$EXIT_STATUS" \
              "$(journalctl _SYSTEMD_INVOCATION_ID="$INVOCATION_ID" -o cat --no-pager | tail -n 15)")
          fi
          curl -fsS --max-time 30 \
            -H "Authorization: Bearer $(cat ${tokenFile})" \
            -H "Title: $title" -H "Priority: $priority" -H "Tags: $tags" \
            --data-binary "$body" ${ntfyUrl}/${topic} >/dev/null \
            || echo "ntfy notification failed" >&2
        '';
      };

      service = job: title: mode: units: {
        description = title;
        wants = [ "network-online.target" ] ++ units;
        after = [ "network-online.target" ] ++ units;
        inherit environment;
        serviceConfig = {
          Type = "oneshot";
          User = immich.user;
          Group = immich.group;
          ExecStart = "${lib.getExe script} ${job}";
          ExecStopPost = "+${lib.getExe notify} ${mode} ${lib.escapeShellArg title} ${job}";
          TimeoutStartSec = "infinity"; # the first upload takes hours
          StateDirectory = "immich-backup";
          StateDirectoryMode = "0700";
          WorkingDirectory = stateDir;
          Nice = 10;
          IOSchedulingClass = "idle";
          # Hardening: reads the media, writes only its staging tree there.
          ProtectSystem = "strict";
          # "-": verify doesn't need the disk, so mustn't fail without it.
          ReadWritePaths = [ "-${immich.mediaLocation}" ];
          ProtectHome = true;
          PrivateTmp = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectControlGroups = true;
          RestrictSUIDSGID = true;
          LockPersonality = true;
          UMask = "0077";
        };
      };
    in
    {
      environment.systemPackages = [ protonWrapper ];

      # The script also refuses an unmounted /tank/photos, and says so.
      systemd.services.immich-backup = service "backup" "Immich backup to Proton Drive" "failure" [
        "zfs-mount.service"
      ];
      # Needs only Proton and the manifest: it also runs with the disk gone.
      systemd.services.immich-backup-verify =
        service "verify" "Immich backup check (Proton Drive)" "always"
          [ ];

      # Exists before the first run, for `immich-backup-proton auth login`.
      systemd.tmpfiles.rules = [ "d ${stateDir} 0700 ${immich.user} ${immich.group} -" ];

      systemd.timers.immich-backup = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "*-*-* 03:30";
          RandomizedDelaySec = "20m";
          Persistent = true;
        };
      };
      systemd.timers.immich-backup-verify = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          # Not the 1st: that's the monthly ZFS scrub, which also loads the disk.
          OnCalendar = "*-*-08 05:00";
          RandomizedDelaySec = "1h";
          Persistent = true;
        };
      };
    };
}
