# Finder wired to the cloud filing tree — one implementation, two clouds.
#
# Every Mac does the same thing against a different source of truth (iCloud
# where sc.features.icloudFiling is on, otherwise this host's own My Drive): ~/Documents and ~/Desktop
# become symlinks into the tree so filing happens at save time rather than as a
# cleanup chore, ~/Downloads stays a real local inbox that the downloads-sweep
# agent empties into the cloud, and a handful of clean-named anchors are pinned
# into Finder's sidebar. It lived twice, copied, in hosts/*/default.nix; what
# genuinely differs between the hosts is options now.
#
# ".claude/rules/clouds.md" carries the reasoning: the Jeff Su filing tree,
# ~/Downloads as a local inbox (a symlink there broke AirDrop and the Dock
# stack on 2026-09-05), why the personal tree is iCloud, and the 47 checks
# behind the refusal. ftLib below carries what each guard measured.
#
# EVERYTHING IS GATED ON THE CLOUD MOUNT. On a fresh Mac the flake runs before
# Drive for Desktop exists, and an unguarded `mkdir -p` into the mount path
# creates a PLAIN LOCAL directory tree that Drive's FileProvider then refuses
# to mount over. Every step is idempotent and fails soft, so the next
# nix-switch completes what a missing mount skipped.
{ lib, config, username, scriptsDir, ... }:
let
  cfg = config.finderTree;

  asUser = "sudo -H -u ${username}";

  # Finder shows a pin's BASENAME, so "[04] QuickShare" would put tree-ordering
  # noise in the sidebar: the anchors are clean-named ~/X symlinks that exist to
  # be pinned. Replace only an absent path or a symlink — never a real file.
  # The target is created only under a parent that already exists: since
  # 2026-09-19 the personal Mac's Artifacts anchor is in its Drive while the block is
  # gated on iCloud, and a mkdir -p into an unmounted Drive would leave a real
  # local directory that Drive then refuses to mount over. A link made before
  # the mount resolves the moment it appears.
  anchorScript = lib.concatMapStrings (a: ''
    [ -d "${dirOf a.target}" ] && mkdir -p "${a.target}" 2>/dev/null
    { [ ! -e "$HOME/${a.name}" ] || [ -L "$HOME/${a.name}" ]; } \
      && ln -sfn "${a.target}" "$HOME/${a.name}" 2>/dev/null || true
  '') cfg.anchors;

  # Plain (not indented-''') strings: an indented string opening with `${` is
  # the `''${` literal-dollar escape to a reader, even where Nix interpolates.
  pinCmd = p:
    "${asUser} bash ${scriptsDir}/pin-sidebar-favorite.sh \"${p.label}\" \"${p.target}\" || true";
  unpinCmd = label:
    "${asUser} bash ${scriptsDir}/pin-sidebar-favorite.sh --remove \"${label}\" || true";

  mkdirCmd = d: "${asUser} mkdir -p \"${d}\" 2>/dev/null || true";

  # Shared bash for the three merges below, inlined verbatim into each
  # `sudo ... bash -c '...'` body — so, like everything else in this module, it
  # may contain no single quotes.
  #
  # WHY A GUARD AT ALL (2026-09-12). With iCloud "Desktop & Documents Folders"
  # on — a Setup Assistant default many people accept — the iCloud-root
  # Desktop/Documents and ~/Desktop, ~/Documents are ONE folder: a symlink in
  # one direction or the other, and which direction macOS 27 picks is
  # unverified. So the refusal guards on the Finder's own record of the toggle
  # (`defaults read com.apple.finder FXICloudDriveDesktop` / `...Documents`,
  # both 0 on this Mac with the sync off) AND on realpath equality and
  # containment, never on the layout. Without it the Desktop merge copied a
  # directory onto ITSELF: measured that day in a scratch simulation (a real
  # directory plus a symlink to it), `rsync -a --remove-source-files` exited 0
  # having REMOVED EVERY FILE, after which the rmdir and ln -s below make
  # ~/Desktop a self-loop and the deletions sync to the other Mac. On the work
  # host, whose desktopTarget is the corporate Drive, the same code would have
  # moved a personal iCloud Desktop into the company's cloud.
  #
  # rsync is pinned to /usr/bin/rsync because that is what the activation PATH
  # resolves (/run/current-system/sw/bin is NOT on it) and therefore what was
  # measured: openrsync, which reported success. Nix rsync 3.5 refused the same
  # copy (rc 23), but the pin removes the question — the guard above is what
  # makes EITHER rsync safe here.
  ftLib = ''
    # has_local_bytes: the shared dataless-file test (scripts/lib/fs.sh). A
    # failed source leaves it undefined, and every call site below is
    # `|| continue`, so the degraded behaviour is "treat it as not local" —
    # leave the file as a leftover rather than read it.
    . "${scriptsDir}/lib/fs.sh" 2>/dev/null || true

    ft_icloud_sync_on() {
      [ "$(/usr/bin/defaults read com.apple.finder "$1" 2>/dev/null)" = "1" ]
    }
    ft_same_place() {
      [ -L "$2" ] && return 0
      ft_s="$(/bin/realpath "$1" 2>/dev/null || echo "$1")"
      ft_t="$(/bin/realpath "$2" 2>/dev/null || echo "$2")"
      [ "$ft_s" = "$ft_t" ] && return 0
      case "$ft_t/" in "$ft_s"/*) return 0 ;; esac
      case "$ft_s/" in "$ft_t"/*) return 0 ;; esac
      return 1
    }
    # $1 source, $2 target, $3 why, $4 what to do about it. The remedy is the
    # caller because only the Finder-key case is the iCloud setting and only
    # that case is one `pending` reports (pending-setup.sh reads the same two
    # keys); naming the setting for a plain misconfiguration would send the
    # user to the wrong switch.
    ft_refuse() {
      echo "  WARNING: NOT converting $1 -> $2: $3 — $4."
    }
    # A merge that can neither lose nor overwrite (2026-09-12).
    # --ignore-existing never replaces a copy already in the cloud (iCloud keeps
    # no version history for an overwrite) and --remove-source-files deletes
    # only what rsync verifiably copied. What --ignore-existing then leaves in
    # the source is either a byte-identical duplicate (cmp says so, and it goes)
    # or a REAL conflict, which stays put and is reported as a leftover by the
    # caller, so that folder simply is not converted this switch.
    ft_merge() {
      /usr/bin/rsync -a --ignore-existing --remove-source-files "$1/" "$2/" 2>/dev/null || true
      ( cd "$1" 2>/dev/null || exit 0
        find . -type f -print0 2>/dev/null | while IFS= read -r -d "" ft_f; do
          # Three things a duplicate is not, each measured or reasoned in
          # review on 2026-09-12. (1) The same inode: cmp of a file with itself
          # succeeds, so with source and target one folder this loop would
          # delete every file — the second line behind the refusal above.
          # (2) A counterpart that is a symlink: cmp FOLLOWS links, so an
          # identical-content link would cost the only real copy. (3) A
          # counterpart with no local bytes: cmp READS it, and a dataless
          # Drive/iCloud stub blocks forever or fails with "Resource deadlock
          # avoided" (clouds.md) — here as root inside the set -e activate
          # script with no timeout. Anything skipped stays a leftover.
          [ "$ft_f" -ef "$2/$ft_f" ] && continue
          [ -f "$2/$ft_f" ] || continue
          [ -L "$2/$ft_f" ] && continue
          has_local_bytes "$2/$ft_f" || continue
          /usr/bin/cmp -s "$ft_f" "$2/$ft_f" && rm -f "$ft_f"
        done ) || true
      # --ignore-existing neither copies nor removes a nested .DS_Store or
      # .localized whose name already exists in the target, so a folder any
      # Finder window has visited would never empty and the conversion would be
      # refused on every later switch, naming a subfolder the user sees as
      # empty (review, 2026-09-12). They are Finder view state, never data.
      find "$1" -mindepth 1 \( -name .DS_Store -o -name .localized \) -delete 2>/dev/null || true
      find "$1" -mindepth 1 -type d -empty -delete 2>/dev/null || true
    }
    # ft_convert <dir> <tree> <label> <remedy> <suffix>: the tail every
    # conversion shares -- drop the two Finder-seeded files, refuse while
    # anything real is left, strip the ACL, remove the emptied folder and
    # link it at the tree. ~/Documents and ~/Desktop ran two copies of it.
    #
    # The two files macOS seeds into every stock home directory go first: a
    # bare ls -A sees .localized (present on a fresh Mac and after any macOS
    # repair), so without this the migration never fired and every switch
    # printed the leftovers warning instead.
    #
    # The ACL strip MUST be /bin/chmod, the BSD one (2026-09-13): macOS guards
    # the stock home directories with an everyone-deny-delete ACL and there is
    # no sunlnk flag, so the ACL is the only guard -- but the activate script
    # puts GNU coreutils first on PATH and GNU chmod answers
    # "invalid option -- N" (swallowed by the 2>/dev/null), the ACL stayed,
    # rmdir answered "Permission denied", and neither folder was ever
    # converted on a factory guest. The rmdir error text is kept in the
    # message because on that guest the warning printed for a folder that was
    # verifiably empty, and a message without the reason cannot tell ENOTEMPTY
    # (Finder re-seeding .DS_Store) from EPERM (an ACL, TCC) apart.
    ft_convert() {
      rm -f "$1/.localized" "$1/.DS_Store"
      ft_left="$(ls -A "$1" 2>/dev/null || true)"
      if [ -n "$ft_left" ]; then
        echo "  WARNING: $3 still holds: $ft_left — $4, then re-run nix-switch"
        return 0
      fi
      /bin/chmod -N "$1" 2>/dev/null || true
      if ft_err="$(rmdir "$1" 2>&1)"; then
        ln -s "$2" "$1" && echo "  $3 -> $2 (symlink created$5)" \
          || echo "  WARNING: could not create the $3 symlink — create it by hand"
      else
        echo "  WARNING: could not remove the emptied $3 ($ft_err) — NOT symlinking"
      fi
    }
  '';

  # The `else` arm of a gate: nothing at all when the host has no note to add.
  mkNote = lines:
    lib.optionalString (lines != [ ])
      ("else\n" + lib.concatMapStringsSep "\n" (l: "        echo ${lib.escapeShellArg l}") lines + "\n      ");
in
{
  options.finderTree = {
    enable = lib.mkEnableOption "the Finder cloud filing-tree conversion";

    gateOn = lib.mkOption {
      type = lib.types.str;
      description = ''
        Directory that must exist before ANY of this runs — the cloud mount
        this host's tree lives on. See the module header for why.
      '';
    };

    documentsTarget = lib.mkOption {
      type = lib.types.str;
      description = "What ~/Documents becomes a symlink to.";
    };

    documentsAdopt = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Names directly under ~/Documents that are MOVED into the tree before
        the conversion, so an app writing to their literal path keeps working
        through the symlink (Zoom keeps writing to ~/Documents/Zoom). Anything
        else left in ~/Documents blocks the conversion and is reported — no
        data is ever dropped.
      '';
    };

    desktopTarget = lib.mkOption {
      type = lib.types.str;
      description = ''
        What ~/Desktop becomes a symlink to ("every path must be a cloud one",
        2026-09-01). Contents migrate WHOLESALE — a Desktop is a working
        surface with no app-owned literal paths to special-case.
      '';
    };

    downloadsTarget = lib.mkOption {
      type = lib.types.str;
      description = ''
        The cloud folder the downloads-sweep agent empties ~/Downloads into,
        and what the sidebar "Downloads" favorite points at (the Dock stack
        does the same through defaults.nix).
      '';
    };

    downloadsGateOn = lib.mkOption {
      type = lib.types.str;
      default = cfg.gateOn;
      description = ''
        ~/Downloads follows the host's DRIVE identity, not its filing tree, so
        on a host whose tree is iCloud this gate is a different mount from
        gateOn.
      '';
    };

    dirs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Tree directories to create before anything else (anchor targets are created anyway).";
    };

    anchors = lib.mkOption {
      default = [ ];
      description = "Clean-named ~/<name> symlinks into the tree, created so they can be pinned.";
      type = lib.types.listOf (lib.types.submodule {
        options = {
          name = lib.mkOption { type = lib.types.str; description = "Basename under $HOME."; };
          target = lib.mkOption { type = lib.types.str; description = "Directory it points at (created if absent)."; };
        };
      });
    };

    legacyLinks = lib.mkOption {
      default = [ ];
      description = ''
        Muscle-memory paths kept alive as symlinks after their contents moved
        into the tree. A real directory found at `path` is merged into `target`
        first, so nothing is lost.
      '';
      type = lib.types.listOf (lib.types.submodule {
        options = {
          path = lib.mkOption { type = lib.types.str; description = "The old absolute path."; };
          target = lib.mkOption { type = lib.types.str; description = "Where it now lives."; };
        };
      });
    };

    pins = lib.mkOption {
      default = [ ];
      description = ''
        Finder sidebar Favorites, in order. Kept to a handful (Jeff Su: star a
        few entry points, search for the rest). "Downloads" is pinned by the
        module itself — listing it here would pin it twice in one run, which
        is exactly the drift this module was extracted to end.
      '';
      type = lib.types.listOf (lib.types.submodule {
        options = {
          label = lib.mkOption { type = lib.types.str; description = "Sidebar label."; };
          target = lib.mkOption { type = lib.types.str; description = "What it opens."; };
        };
      });
    };

    unpins = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Finder sidebar Favorites retired by this configuration. They are
        removed explicitly because deleting a pin declaration does not remove
        the bookmark Finder already saved.
      '';
    };

    skipNote = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Lines printed instead when gateOn is absent.";
    };

    downloadsSkipNote = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Lines printed instead when downloadsGateOn is absent. Empty when it is the same mount as gateOn, which has already reported itself.";
    };
  };

  config = lib.mkIf cfg.enable {
    system.activationScripts.postActivation.text = lib.mkAfter ''
      # ── Finder + the cloud filing tree (hosts/common/finder-tree.nix) ────────
      if [ -d "${cfg.gateOn}" ]; then
        ${lib.concatMapStringsSep "\n  " mkdirCmd cfg.dirs}

        # ~/Documents -> the tree (ft_convert above does the shared tail).
        # Every step warns and continues: this is the LAST command of a bash -c
        # inside the set -e activate script, so an unguarded rmdir/ln failure
        # (a locked seed file, Finder re-seeding .DS_Store mid-flight) would
        # abort the whole darwin-rebuild over a cosmetic migration.
        ${asUser} bash -c '
          ${ftLib}
          doc="$HOME/Documents"; tree="${cfg.documentsTarget}"
          if [ ! -L "$doc" ] && [ -d "$doc" ]; then
            if ft_icloud_sync_on FXICloudDriveDocuments; then
              ft_refuse "$doc" "$tree" "iCloud is syncing this folder (com.apple.finder FXICloudDriveDocuments reads 1), so the two are one folder" "turn off System Settings > Apple ID > iCloud Drive > Desktop & Documents Folders, then re-run nix-switch; pending names this"
            elif ft_same_place "$doc" "$tree"; then
              ft_refuse "$doc" "$tree" "the two paths resolve to the same folder" "check the finderTree.documentsTarget this host declares, then re-run nix-switch"
            else
              for d in ${lib.concatStringsSep " " cfg.documentsAdopt}; do
                [ -e "$doc/$d" ] || continue
                if [ ! -e "$tree/$d" ]; then
                  mv "$doc/$d" "$tree/$d"
                elif [ -d "$doc/$d" ] && [ -d "$tree/$d" ]; then
                  # Merge, never `rm -rf` (2026-09-12): the old form deleted the
                  # source whenever rsync exited 0, and openrsync exits 0 for a
                  # copy of a directory onto itself. Whatever does not merge
                  # stays in ~/Documents and the leftovers line below reports it.
                  ft_merge "$doc/$d" "$tree/$d"
                  rmdir "$doc/$d" 2>/dev/null || true
                fi
              done
              ft_convert "$doc" "$tree" "~/Documents" "file them" ""
            fi
          elif [ ! -e "$doc" ] && [ ! -L "$doc" ]; then
            ln -s "$tree" "$doc" || echo "  WARNING: could not create the ~/Documents symlink"
          elif [ ! -L "$doc" ]; then
            echo "  WARNING: ~/Documents is not a directory — NOT symlinking"
          fi
        '

        # ~/Desktop -> the tree's Desktop sibling. ft_merge deletes only what
        # rsync verifiably copied and never overwrites a cloud copy, so neither
        # a failed transfer nor a same-named file can cost an original; anything
        # left behind is reported and the replace waits for the next switch.
        # Finder renders desktop icons through the symlink.
        ${asUser} bash -c '
          ${ftLib}
          dt="$HOME/Desktop"; tree="${cfg.desktopTarget}"
          if [ ! -L "$dt" ] && [ -d "$dt" ]; then
            if ft_icloud_sync_on FXICloudDriveDesktop; then
              ft_refuse "$dt" "$tree" "iCloud is syncing this folder (com.apple.finder FXICloudDriveDesktop reads 1), so the two are one folder" "turn off System Settings > Apple ID > iCloud Drive > Desktop & Documents Folders, then re-run nix-switch; pending names this"
            elif ft_same_place "$dt" "$tree"; then
              ft_refuse "$dt" "$tree" "the two paths resolve to the same folder" "check the finderTree.desktopTarget this host declares, then re-run nix-switch"
            else
              # Created only once the refusal tests have passed: a refused work
              # Mac must not leave an empty Desktop folder in the corporate
              # Drive (review, 2026-09-12).
              mkdir -p "$tree" 2>/dev/null || true
              ft_merge "$dt" "$tree"
              ft_convert "$dt" "$tree" "~/Desktop" "move them" ", contents migrated"
            fi
          elif [ ! -e "$dt" ]; then
            # -e is false for a DANGLING symlink too, so this arm also repairs
            # a converted Desktop whose target the cloud has stopped serving:
            # re-create the target and leave the existing link alone.
            mkdir -p "$tree" 2>/dev/null || true
            [ -L "$dt" ] || ln -s "$tree" "$dt" \
              || echo "  WARNING: could not create the ~/Desktop symlink"
          fi
        '
        # A muscle-memory path has its contents merged, then is replaced
        # by a symlink. Never `rm -rf` (2026-09-12): the old form ran the copy
        # with 2>/dev/null || true and deleted $old regardless, so a target the
        # cloud had not mounted yet — or any rsync failure — destroyed the only
        # copy. ~/Pictures/Screenshots is recreated by home/activation.nix on
        # every switch, so this runs against a live folder routinely.
        ${lib.concatMapStrings (l: ''
          ${asUser} bash -c '
            ${ftLib}
            old="${l.path}"; new="${l.target}"
            mkdir -p "$new" 2>/dev/null || true
            if [ -d "$old" ] && [ ! -L "$old" ]; then
              if [ ! -d "$new" ]; then
                echo "  WARNING: $new could not be created — $old left exactly as it is"
              elif ft_same_place "$old" "$new"; then
                echo "  WARNING: $old and $new resolve to the same folder — NOT merging or replacing it"
              else
                ft_merge "$old" "$new"
                rm -f "$old/.DS_Store" "$old/.localized"
                rmdir "$old" 2>/dev/null \
                  || echo "  WARNING: $old still holds: $(ls -A "$old" 2>/dev/null) — file them, then re-run nix-switch"
              fi
            fi
            # Only a path that is GONE gets the symlink: a surviving $old still
            # holds the only copy of whatever did not merge.
            if [ ! -e "$old" ] && [ ! -L "$old" ]; then
              ln -s "$new" "$old" 2>/dev/null || true
            fi
          '
        '') cfg.legacyLinks}
        ${lib.optionalString (cfg.anchors != [ ]) ''
          ${asUser} bash -c '
          ${anchorScript}'
        ''}
        ${lib.concatMapStringsSep "\n  " unpinCmd cfg.unpins}
        ${lib.concatMapStringsSep "\n  " pinCmd cfg.pins}
      ${mkNote cfg.skipNote}fi


      # ~/Downloads is a real LOCAL inbox the downloads-sweep agent empties into
      # the cloud within seconds; --activation undoes the 2026-09-05 symlink if
      # it is still there. Crack-scene installers are held back in
      # ~/Downloads.local and `pending` names them until they are gone.
      if [ -d "${cfg.downloadsGateOn}" ]; then
        # The Dock's Downloads tile is declared BY PATH (defaults.nix,
        # persistent-others -> paths.driveDownloads) and nix-darwin writes it
        # and restarts the Dock in its own activation step, which runs before
        # this one. A tile whose folder does not exist yet renders as a "?" and
        # every later switch rewrites the same broken tile -- the state of the
        # work Mac on 2026-09-07, where the sweep had never created the folder
        # (the personal Mac's had). downloads-to-drive --activation creates it once the
        # mount is there, so restart the Dock on the switch that created it and
        # only then: the tile resolves without waiting for a logout.
        downloadsTargetExisted=1
        [ -d "${cfg.downloadsTarget}" ] || downloadsTargetExisted=0
        ${asUser} bash ${scriptsDir}/downloads-to-drive.sh --activation || true
        if [ "$downloadsTargetExisted" = 0 ] && [ -d "${cfg.downloadsTarget}" ]; then
          ${asUser} /usr/bin/killall Dock 2>/dev/null || true
          echo "  Downloads folder created in the cloud — Dock restarted so its stack tile resolves"
        fi
        ${pinCmd { label = "Downloads"; target = cfg.downloadsTarget; }}
      ${mkNote cfg.downloadsSkipNote}fi
    '';
  };
}
