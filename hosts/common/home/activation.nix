# The user-context steps of a switch that belong to no other home module.
#
# WHY THIS EXISTS (2026-09-07). Activation runs as root, so every step that had
# to touch the user's own home reached it through `sudo -H -u <user>` — about
# fifty of them in hosts/common/activation.nix. home-manager already provides
# exactly that context: `home.activation` entries run as the user, honour
# `$DRY_RUN_CMD` on a --dry-run switch, and are named and ordered against each
# other with `lib.hm.dag.entryAfter`. What stays root-side is what genuinely
# needs root (installer(8), `safaridriver --enable`, launchd kickstarts, /etc)
# or the terminal's Full Disk Access grant (the FDA probe and the Safari
# preference writes behind it).
#
# TWO THINGS EVERY ENTRY HERE HAS TO KNOW.
#
# PATH. home-manager's activate script REPLACES PATH with a store-only set
# (bash, coreutils, diffutils, findutils, gettext, gnugrep, gnused, jq,
# ncurses) — no /usr/bin. The root activation these steps came from ended its
# PATH with `/usr/bin:/bin:/usr/sbin:/sbin`, and sudo passes PATH through
# (macOS sudoers sets no secure_path), so a `sudo -H -u` shell had the system
# tools. `sysPath` below restores that tail for the scripts that need
# codesign / pkgutil / curl / open; the ones that seed /usr/bin themselves
# (sync-ssh-keys, mail-quick-actions) do not care either way.
#
# ERRORS. That script runs under `set -eu -o pipefail`, so an entry that
# returns non-zero aborts the rest of the user activation and, through it, the
# switch — the same contract the root block had under its own `set -e`. So a
# step that can fail is `${actRun "<name>"} <command>`; the header of
# scripts/lib/activation-steps.sh explains it. Never append `|| true` to one.
{ config, lib, pkgs, osConfig, userHome, hostname, paths, scriptsDir, safariUserAgent, ... }: let
  inherit (import ../activation-steps.nix { inherit lib; }) actRun;
  # Every entry that calls act_run starts with this (it is idempotent).
  actInit = ". ${scriptsDir}/lib/activation-steps.sh";
  # The system tools the root activation had on PATH; see the header.
  sysPath = "/usr/bin:/bin:/usr/sbin:/sbin";
  # age (scripts/lib/secrets.sh: `command -v age`) lives under
  # /etc/profiles/per-user/<user>/bin, which is NEITHER in home-manager's
  # store-only activation PATH NOR in sysPath above -- restore-secrets.sh gets
  # away with it only because it calls sc_seed_path itself before reading
  # secrets, which the html-sidecars drive job does not (2026-09-27: a switch's
  # html-sidecars --apply logged "0 sidecar(s) written ... 7 FAILED (no usable
  # viewer URL: DRIVE_VIEWER_URL_PERSONAL in secrets.env.age)" while the
  # identical --apply from a normal shell, PATH already carrying that
  # directory, wrote 7 and relinked 8). Pinning the flake's own age derivation
  # here is more hermetic than relying on the per-user profile symlink.
  agePath = "${pkgs.age}/bin";
  # The filing roots THIS host reconciles (2026-09-19, the owner's decision
  # that every switch applies the folder system): its own Drive, and with
  # sc.features.icloudFiling (the personal role's module turns it on) its
  # iCloud Documents tree before it. Neither host touches the other's Drive
  # (a Mac with iCloud filing mounts both, any other only its own): each root
  # belongs to the Mac whose account it is.
  filingRoots = lib.optional osConfig.sc.features.icloudFiling paths.icloudDocs ++ [ paths.myDrive ];
  filingRootArgs = lib.concatMapStringsSep " " (r: "--filing-root ${lib.escapeShellArg r}") filingRoots;
  # The built identity apps, or null with sc.features.identities off
  # (../identity-apps.nix; paths-env.nix names the same derivation).
  identityApps = import ../identity-apps.nix {
    inherit lib pkgs scriptsDir; inherit (osConfig) sc; inherit (config.launchd) agents;
  };
in {
  # The jobs switch-drive-jobs.sh runs after activation, detached (2026-10-07:
  # on the work Mac these steps held the switch for minutes, and nothing at a
  # session's start reads their output). Each owner adds its flag under its
  # own gate; the script runs them in its fixed order whatever order the list
  # has, and its header says what each job is and why it is bounded.
  # An enum of switch-drive-jobs.sh's job flags (keep the two in step), so a
  # mistyped flag fails evaluation instead of reaching the script, whose exit
  # 2 on an unknown argument would skip every job.
  options.sc.driveJobs = lib.mkOption {
    type = with lib.types; listOf (enum [
      "--hive" "--archive-backfill" "--artifacts" "--filing" "--sidecars" "--hive-backup" "--messages" "--fleet-durable"
    ]);
    default = [ ];
    description = "switch-drive-jobs job flags this host queues after activation";
  };

  # filing: the folder system (2026-09-19), per --filing-root; sidecars: a
  # viewer link beside every page in this host's Drive (2026-09-27);
  # hive-backup and messages: the copies only a switch can make, because the
  # reads are TCC-gated and a process forked from the switch inherits the
  # terminal's Full Disk Access. Each follows the toggle whose description
  # covers it: filing (sc.features.filing), hive-backup (.backups) and
  # messages (.messagesBackup; the script still checks SC_MESSAGES_BACKUP
  # itself, so a stale queue entry stays harmless, but a Mac that never
  # declared the backup no longer starts a job to be told so).
  # --sidecars is queued on every Mac: no toggle describes it (filing's
  # description is the folder tree, not links beside pages), so gating it on
  # one would turn a documented behaviour off for a Mac that has a deployed
  # viewer. It cannot act without one: html-sidecars writes nothing until
  # drive-viewer-deploy has recorded an owner-only or signing viewer for this
  # account, so on a Mac with none it writes nothing.
  config.sc.driveJobs = lib.optional osConfig.sc.features.filing "--filing" ++ [ "--sidecars" ]
    ++ lib.optional osConfig.sc.features.backups "--hive-backup"
    ++ lib.optional osConfig.sc.features.messagesBackup "--messages";

  config.home.activation = {
    # The record of failed steps describes THIS switch: the previous switch's
    # user lines go first (act_begin_user, lib/activation-steps.sh).
    activationRecord = lib.hm.dag.entryBefore [ "writeBoundary" ] ''
      ${actInit}
      act_begin_user
    '';

    # ── Directories the switch expects, in the user's own tree ────────────────
    # Created AS the user: a bare ROOT mkdir once left the capture folder
    # root-owned and the user's own `screencapture` could not write into it
    # (the personal Mac, 2026-08-31), which is why the root version carried a chown
    # repair this one does not need.
    #
    # Both hosts point the capture folder at their cloud filing tree, so mkdir
    # follows the symlink and no-ops; when the target is ABSENT (the cloud not
    # mounted yet) it fails, which must not abort activation under set -e --
    # finder-tree re-creates the target when the mount is back.
    userDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      ${actInit}
      # An EXPECTED failure while the cloud is unmounted, not a warning: the
      # one tolerated bare guard here.
      $DRY_RUN_CMD mkdir -p "${userHome}/Pictures/Screenshots" 2>/dev/null || true
      # The installer cache is local and user-owned: fetch-installers writes it
      # as the user, install-apps deletes from it as root.
      ${actRun "user-dirs"} $DRY_RUN_CMD mkdir -p "${paths.installersCache}"
    '';

    # ── The identity apps (sc.features.identities) ───────────────────────────
    # Each built app is copied to /Applications/Fleet and signed with this
    # Mac's local identity (scripts/identity-install.sh): here, as the user,
    # because the signing key is in the login keychain, and before
    # setupLaunchAgents, so that the tmux-server agent and the scheduled jobs
    # find their app the first time they are loaded. An app whose content did
    # not change is left as it is, so most switches only compare three
    # digests. Without the identity nothing is installed and the step is one
    # warning; every caller then does what it did before the apps existed.
    # Absent, not empty, with the toggle off: an empty entry is still a step
    # a switch names (found 2026-12-28 by comparing the toggle-off system with
    # the branch this grew from).
    identityApps = lib.mkIf (identityApps != null) (lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] ''
      ${actInit}
      ${actRun "identity-apps"} $DRY_RUN_CMD env PATH="$PATH:${sysPath}" \
        bash ${scriptsDir}/identity-install.sh ${identityApps}
    '');

    # ── The Drive-bound tail, after activation rather than inside it ─────────
    # (2026-10-07.) Hands config.sc.driveJobs to scripts/switch-drive-jobs.sh,
    # which runs it DETACHED with every bound the jobs had inside the switch
    # and returns at once; a dry-run switch previews each job in the
    # foreground and starts nothing. After claudeHive, which makes the
    # ~/.claude links a session needs synchronously; after setupLaunchAgents,
    # so a claude-hive agent whose plist changed has already been reloaded
    # (its RunAtLoad run is one the script waits for, never one a bootout
    # kills mid-rsync); and after claudeDevAssets, which copies agents and
    # rules into the hive the tar then snapshots. A failure of the background
    # run is named by the next switch.
    driveJobs = lib.hm.dag.entryAfter [ "claudeHive" "claudeDevAssets" "setupLaunchAgents" ]
      (lib.optionalString (config.sc.driveJobs != [ ]) ''
        ${actInit}
        if [ -n "''${DRY_RUN_CMD:-}" ]; then
          ${actRun "drive-jobs"} bash ${scriptsDir}/switch-drive-jobs.sh --dry-run \
            --drive-root ${lib.escapeShellArg paths.myDrive} ${filingRootArgs} ${lib.escapeShellArgs config.sc.driveJobs}
        else
          ${actRun "drive-jobs"} bash ${scriptsDir}/switch-drive-jobs.sh --detach \
            --drive-root ${lib.escapeShellArg paths.myDrive} ${filingRootArgs} \
            --extra-path ${lib.escapeShellArg agePath} ${lib.escapeShellArgs config.sc.driveJobs}
        fi
      '');

    # ── Restore kubeconfig (and any future per-secret artifact) from age ──────
    # Reads secrets.env.age with the age key from iCloud and writes
    # ~/.kube/config. Optional: this runs after linkGeneration, where stopping
    # would leave a half-activated generation; the gate that stops a switch on
    # a key that does not decrypt is preActivation's secrets-decrypt. A key
    # that is not here yet exits 0 and is left to `pending`. `age` comes from
    # /etc/profiles/per-user, linked with /etc long before this runs, and the
    # script seeds that directory onto PATH itself.
    restoreSecrets = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      ${actInit}
      ${actRun "restore-secrets"} $DRY_RUN_CMD bash ${scriptsDir}/restore-secrets.sh
    '';

    # ── Local-only credentials, restored from secrets.env.age (#202) ──────────
    # The rows this Mac holds (sc.credentials, the table /etc carries by the
    # time this runs), each from its CRED_*_B64 secret; the iCloud
    # plain-text folder named here is only the fallback for a credential no
    # secret holds yet (one warning line), read when it has local bytes and
    # never waited for inside a switch (CRED_SYNC_WAIT=0, which also keeps the
    # age key from being requested again). `pending` names what stayed
    # missing, and it never fails a switch. After restoreSecrets, which also
    # writes this host's two Claude login snapshots (files only).
    credentialsFromICloud = lib.hm.dag.entryAfter [ "restoreSecrets" ] ''
      $DRY_RUN_CMD env CRED_SYNC_WAIT=0 \
        bash ${scriptsDir}/sync-credentials.sh ${lib.escapeShellArg paths.credentialsDir} || true
    '';

    # ── Install / update external CLI tools (24h cache) ───────────────────────
    # The tools-update step re-checks upstream at most once in 24 hours.
    # SAFARI_USER_AGENT threads the flake's Chrome-UA pin down to
    # tools-update.sh -> build-app.sh, which bakes it into the Claude for
    # Safari extension's generated ua-chrome.js. `env` survives only to carry
    # the PATH tail this script needs past home-manager's store-only PATH
    # (curl, tar, codesign, pkgutil, xcrun) and to stay a single command
    # `$DRY_RUN_CMD` can prefix.
    #
    # /usr/bin/stat by absolute path: Nix coreutils shadow BSD stat on this
    # PATH and read -f as "filesystem info" rather than "format".
    #
    # After restoreSecrets, so the order of the two is declared rather than
    # left to home-manager's tie-break among entries with the same dependency.
    toolsUpdate = lib.hm.dag.entryAfter [ "restoreSecrets" ] ''
      ${actInit}
      toolsStamp="${userHome}/.cache/system-config/tools-update.stamp"
      mkdir -p "$(dirname "$toolsStamp")"
      # THIS entry keeps its 24h gate while nix-switch dropped its own
      # (2026-09-20). The reason is the path that has no wrapper: a bare
      # `darwin-rebuild switch`, and the first switch of a fresh Mac, reach
      # activation and nothing else, so without a gate here they would run a
      # ~100 s tools refresh on every rebuild-to-try-something. `nix-switch`
      # is the path that carries the owner's "every switch updates everything"
      # rule, and it runs this script itself, unconditionally, right after
      # activation -- skipping only when the stamp shows THIS entry already
      # did it minutes ago (scripts/nix-switch.sh, tools_wanted).
      #
      # A side-project input that MOVED defeats the gate either way: the apps
      # built from it (the Safari wrapper above all, whose extension and hub
      # speak one protocol) must not lag the store path the agents already
      # point at. See scripts/src-inputs-stamp.sh for the whole reasoning.
      #
      # A nix-switch that WILL run tools-update after activation says so with
      # a marker file, nix-switch.driver (2026-10-07; simplified 2026-10-21,
      # scripts/nix-switch.sh, TOOLS_AFTER), and then this entry steps aside:
      # the run is the same either way, but after activation it lands after
      # setupLaunchAgents and outside the root block and its maintenance lock.
      # The switch removes the marker when it exits; one older than three
      # hours is a killed switch's and is ignored, so a bare darwin-rebuild
      # keeps the gate below.
      _nsDriver=0
      if [ -n "$(/usr/bin/find "${userHome}/.cache/system-config/nix-switch.driver" -maxdepth 0 -mmin -180 2>/dev/null)" ]; then
        _nsDriver=1
      fi
      # Tools that moved OUT of Nix onto this script (vault, pymobiledevice3,
      # 2026-10-07) must not wait out the 24h stamp: the switch that drops the
      # Nix copy -- a `nix-switch --no-update` included -- would otherwise
      # leave the command missing until tomorrow. Only a tool whose toggle is
      # on counts: tools-update installs neither with cloudClis or
      # devToolchains off, and a tool it will never install would otherwise
      # force the whole step on every switch.
      _toolsMissing=0
      for _t in ${lib.concatStringsSep " " (lib.optional osConfig.sc.features.cloudClis "vault" ++ lib.optional (osConfig.sc.features.devToolchains || osConfig.sc.features.iosSetup) "pymobiledevice3")}; do
        [ -x "${userHome}/.local/bin/$_t" ] || _toolsMissing=1
      done
      if [ "$_nsDriver" -eq 1 ]; then
        srcMoved=skip
      elif bash ${scriptsDir}/src-inputs-stamp.sh changed; then
        srcMoved=1
      elif [ "$_toolsMissing" -eq 1 ]; then
        srcMoved=missing
      else
        srcMoved=0
      fi
      unset _nsDriver _t _toolsMissing
      if [ "$srcMoved" = skip ]; then
        echo "  nix-switch runs tools-update after activation — skipping it here"
      elif [ "$srcMoved" = 0 ] && [ -f "$toolsStamp" ] && [ "$(($(date +%s) - $(/usr/bin/stat -f %m "$toolsStamp" 2>/dev/null || echo 0)))" -lt 86400 ]; then
        echo "  External CLI tools refreshed <24h ago — skipping (run \"tools-update\" to force)"
      else
        # An `if`, not `[ ] && echo`: this entry runs under `set -e`, and a
        # false test in an unguarded && list aborts the whole activation (the
        # trap this file's header records).
        if [ "$srcMoved" = 1 ]; then
          echo "  A side-project input moved — refreshing the outside-Nix tools regardless of the 24h cache"
        elif [ "$srcMoved" = missing ]; then
          echo "  vault or pymobiledevice3 is not in ~/.local/bin yet — installing regardless of the 24h cache"
        fi
        echo "Installing/updating external CLI tools..."
        # The 24h stamp is touched only after a success, so a failure is
        # retried by the next switch instead of waiting out the gate.
        ${actRun "tools-update"} $DRY_RUN_CMD env PATH="$PATH:${sysPath}" \
          SAFARI_USER_AGENT=${lib.escapeShellArg safariUserAgent} \
          bash ${scriptsDir}/tools-update.sh ${lib.escapeShellArg hostname}
        if [ "$ACT_LAST_RC" -eq 0 ]; then
          $DRY_RUN_CMD touch "$toolsStamp"
        fi
      fi
    '';
  };
}
