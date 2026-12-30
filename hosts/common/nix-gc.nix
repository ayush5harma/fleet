# Nix store housekeeping, as ROOT daemons — never home-manager user agents:
# the darwin system profile (/nix/var/nix/profiles/system-*-link) is root-owned
# and `nix-collect-garbage` only touches profiles it can write, so a user-level
# run silently leaves every old *system* generation in place — and those are the
# expensive ones (each obsolete nixpkgs revision pins its own ~11 GB closure).
# See CLAUDE.md, "Store GC must run as root".
#
# Two jobs under one maintenance lock (shared with nix-switch): the daily sweep
# that retires generations, and a low-disk check that collects unreachable
# paths whenever /nix drops under the 10 GiB floor. The second replaced the
# daemon's synchronous auto-GC (min-free), which deadlocked clients and is off
# since 2026-10-07 -- see default.nix and scripts/nix-lowdisk-gc.sh.
{ config, lib, userHome, scriptsDir, owner, ... }:
let
  maintLogDir = "/Library/Logs/system-config";
  maintStateDir = config.sc.maintStateDir;
in
{
  imports = [ ./launchd-names.nix ];

  # Root's own state directory, named once: these jobs keep their stamps here
  # and the root activation block its stamps and warnings record
  # (lib/activation-steps.sh, act_root_env).
  options.sc.maintStateDir = lib.mkOption {
    type = lib.types.str;
    default = "/var/db/system-config";
    readOnly = true;
    description = "root:wheel 0700 state directory of the root jobs and the root activation block";
  };

  config = {
    # The two jobs are sc.features.nixGc; the directories below are not: the
    # root activation record lives in maintStateDir whatever this says.
    launchd.daemons.nix-housekeeping = lib.mkIf config.sc.features.nixGc {
      script = ''
        exec /bin/bash ${scriptsDir}/nix-housekeeping.sh
      '';
      serviceConfig = {
        Label = "${owner.labelPrefix}.nix-housekeeping";
        # Daily at 11:00 local (2026-09-23): the shared maintenance lock keeps
        # this out of a switch; the low-priority band prevents a run from taking
        # foreground I/O after wake.  Daily collection limits the disk peak on
        # the 256 GB work host; optimise remains internally rate-limited weekly.
        StartCalendarInterval = [{ Hour = 11; Minute = 0; }];
        RunAtLoad = false;

        # The heaviest recurring job here: GC walks every generation's closure and
        # `nix store optimise` hashes the surviving store (~1M inodes) to hardlink
        # duplicates. Missed while asleep, it fires at wake — exactly when someone
        # opens the lid to work — hence the throttled band. See CLAUDE.md, "Every
        # scheduled job runs in the background band, and logs exactly once".
        ProcessType = "Background";
        LowPriorityIO = true;
        Nice = 5;
        # HOME is unset for launchd daemons (it would default to /var/root). The
        # script needs the user's for the maintenance lock it shares with
        # nix-switch and for the user's own profile histories -- and for nothing
        # else: its log and optimise stamp are root's (2026-10-07 review: a root
        # append through a name the user can swap for a symlink is a write
        # anywhere), in the directories the activation below makes.
        EnvironmentVariables = {
          HOME = userHome;
          NIX_HOUSEKEEPING_LOG_DIR = maintLogDir;
          NIX_HOUSEKEEPING_STATE_DIR = maintStateDir;
        };
        # Same logging shape as the home-manager agents: the script owns, rotates
        # and writes its log itself, so capturing stdout here only duplicated
        # every line into an unrotated .launchd.log. Stderr is kept -- a crash
        # before logging is set up lands there, and launchd opens it as root.
        StandardOutPath = "/dev/null";
        StandardErrorPath = "${maintLogDir}/nix-housekeeping.launchd.log";
      };
    };

    launchd.daemons.nix-lowdisk-gc = lib.mkIf config.sc.features.nixGc {
      script = ''
        exec /bin/bash ${scriptsDir}/nix-lowdisk-gc.sh
      '';
      serviceConfig = {
        Label = "${owner.labelPrefix}.nix-lowdisk-gc";
        # Every 5 minutes: above the floor a tick is one df and a silent exit, so
        # checking often costs nothing and catches a fill before it is ENOSPC.
        # Not at load: activation runs inside a switch, which holds the lock and
        # has already done its own pre-update collection.
        StartInterval = 300;
        RunAtLoad = false;
        # A collection walks every root's closure: background work, same band as
        # the daily sweep.
        ProcessType = "Background";
        LowPriorityIO = true;
        Nice = 5;
        # HOME locates the maintenance lock shared with nix-switch and
        # nix-housekeeping (~/.cache/system-config) -- the ONLY thing this root
        # job touches under the user's home. Its stamp, GC output and log live
        # in root-owned directories, because a user who can fill the disk can
        # choose when this runs and swap any file it writes under ~/.cache for
        # a symlink (2026-10-07 review; the script header has the detail).
        EnvironmentVariables = {
          HOME = userHome;
          NIX_LOWDISK_LOG_DIR = maintLogDir;
          NIX_LOWDISK_STATE_DIR = maintStateDir;
        };
        # The script writes its own log there; stderr catches a df failure or a
        # refused directory, and launchd opens it as root, so it is root's too.
        StandardOutPath = "/dev/null";
        StandardErrorPath = "${maintLogDir}/nix-lowdisk-gc.launchd.log";
      };
    };

    # Both jobs' directories, root:wheel with fixed modes: the logs readable by
    # the user (0755), the state private (0700). Each script refuses to write
    # unless its directory is a real one it owns that no one else can write
    # (lib/nix-gc.sh owned_dir). Activation runs under set -e, so nothing here
    # may abort the switch: a symlink or a file already at either path is moved
    # aside with a warning, and a step that still fails only warns -- the jobs
    # then refuse to run and say so in their launchd stderr. In preActivation,
    # first (mkBefore), so the root activation block finds the state dir ready
    # and this is its only preparer (review L6).
    system.activationScripts.preActivation.text = lib.mkBefore ''
      for d in ${maintLogDir}:0755 ${maintStateDir}:0700; do
        dir="''${d%:*}"
        if [ -L "$dir" ] || { [ -e "$dir" ] && [ ! -d "$dir" ]; }; then
          stray="$dir.stray-$(/bin/date +%Y%m%d%H%M%S)"
          if /bin/mv "$dir" "$stray"; then
            echo "warning: $dir was not a directory; moved it aside to $stray" >&2
          else
            echo "warning: $dir is not a directory and could not be moved; the Nix store jobs will refuse to run" >&2
            continue
          fi
        fi
        /bin/mkdir -p "$dir" && /usr/sbin/chown root:wheel "$dir" && /bin/chmod "''${d##*:}" "$dir" \
          || echo "warning: could not prepare $dir; the Nix store jobs will refuse to run" >&2
      done
    '';
  };
}
