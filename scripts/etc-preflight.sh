#!/usr/bin/env bash
# Clear the way for nix-darwin's /etc ownership check, so a rebuild is never
# again blocked by "error: Unexpected files in /etc, aborting activation".
#
# nix-darwin owns a set of files under /etc as symlinks into /etc/static. Before
# activating it hashes any of those that exist as REAL files and aborts unless
# the hash is one it recognises. Two things outside Nix rewrite /etc/zshenv IN
# PLACE on this fleet, and an in-place edit dereferences the symlink and leaves
# a materialised copy behind — which is exactly what trips the check:
#
#   1. `determinate-nixd upgrade` re-adds the installer's "Set up Nix only on
#      SSH connections" block (DeterminateSystems/nix-installer#714). In
#      system-update this used to run AFTER the switch, so the breakage always
#      surfaced on the NEXT rebuild; that step now runs BEFORE the switch, so
#      the same rebuild re-links the file and the loop is closed.
#   2. The employer's MDM agent appends a PMG block (SC-12285) and leaves a
#      /etc/zshenv.bak.<epoch> behind each time — observed 2026-08-04, -08-07
#      and -08-10, i.e. roughly every third day. Nothing local can stop it,
#      which is why renaming the file by hand never held for more than a few
#      days.
#
# environment.etc.<name>.knownSha256Hashes is NOT a fix here: the materialised
# copy embeds that generation's /nix/store/...-set-environment path, so its
# hash changes on every switch and could never be pinned.
#
# Nothing is lost by discarding those blocks. PMG_DISABLE_TELEMETRY is declared
# in hosts/common/shell.nix (environment.variables) so it survives into the
# generated file, and Nix-on-PATH for SSH sessions is already handled by
# nix-darwin's own set-environment, which /etc/zshenv sources unconditionally.
#
# Runs as root from TWO places, and which one decides which hash table it sees:
#   1. system.activationScripts.preActivation (hosts/common/activation.nix) —
#      inside every activation, before nix-darwin's checks, with
#      ETC_PREFLIGHT_ACTIVATE pointing at the NEW generation's activate script.
#      This covers every rebuild path (bare `darwin-rebuild switch` included)
#      and sees the table that is actually about to be enforced — including
#      files the new generation manages for the first time.
#   2. The `nix-switch` alias / `system-update` helper (home/shell.nix), before
#      darwin-rebuild starts. This copy reads the OLD generation's table from
#      /run/current-system, so it cannot know about newly-managed files — it is
#      kept as the bootstrap guard for the first switch from a generation whose
#      activate does not carry the preActivation hook yet.
# Idempotent, silent when there is nothing to do, and always exits 0 so it can
# chain with `&&` and can never abort an activation.
#
# Usage: etc-preflight.sh [--dry-run]
#   ETC_PREFLIGHT_ACTIVATE=<path>  activate script to read the hash table from
#                                  (default: /run/current-system/activate)

set -uo pipefail

ACTIVATE="${ETC_PREFLIGHT_ACTIVATE:-/run/current-system/activate}"
KEEP=3                      # archived copies to retain per file
DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

if [ "$DRY_RUN" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
  echo "etc-preflight: must run as root (or pass --dry-run)" >&2
  exit 1
fi

# Read nix-darwin's own known-hash table out of an activate script rather than
# duplicating it here. That keeps this script correct as upstream adds files
# and hashes, and means we only ever move a file that would genuinely have
# aborted the rebuild.
if [ ! -r "$ACTIVATE" ]; then
  echo "etc-preflight: $ACTIVATE not readable — nothing to check" >&2
  exit 0
fi

table=$(awk '
  /^declare -A etcSha256Hashes=\(/ { inside = 1; next }
  inside && /^\)/                  { exit }
  inside                           { print }
' "$ACTIVATE")

if [ -z "$table" ]; then
  echo "etc-preflight: could not read etcSha256Hashes from $ACTIVATE — skipping" >&2
  exit 0
fi

moved=0
warned=0

while IFS= read -r line; do
  # Each line looks like:   [zshenv]='hash1 hash2'   or   [terminfo]=''
  case "$line" in
    *'['*']='*) ;;
    *) continue ;;
  esac
  key=${line#*[}; key=${key%%]*}
  hashes=${line#*=}; hashes=${hashes#\'}; hashes=${hashes%\'}
  [ -n "$key" ] || continue

  target="/etc/$key"
  expected="/etc/static/$key"

  # Absent, or already nix-darwin's own symlink: nothing to do.
  [ -e "$target" ] || continue
  [ "$(readlink "$target" 2>/dev/null)" = "$expected" ] && continue

  resolved=$(readlink -f "$target" 2>/dev/null || true)

  if [ -n "$resolved" ] && [ -f "$resolved" ]; then
    have=$(shasum -a 256 "$target" 2>/dev/null | awk '{print $1}')
    # A hash nix-darwin already knows means it will overwrite the file itself;
    # leave those alone so we touch as little of /etc as possible.
    for known in $hashes; do
      [ "$have" = "$known" ] && continue 2
    done

    archive="$target.pre-switch.$(date +%s)"
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "etc-preflight: [dry-run] would archive $target -> $archive"
    else
      if mv "$target" "$archive"; then
        echo "etc-preflight: archived unmanaged $target -> $archive"
        # Re-link to /etc/static immediately. nix-darwin treats its own
        # symlink as healthy, and this closes the gap where the rebuild that
        # follows FAILS for an unrelated reason (eval error, Ctrl-C): with the
        # file merely archived, /etc/zshenv would stay absent until the next
        # successful switch — degrading e.g. non-interactive SSH shells. The
        # old generation's static copy is valid content for that window --
        # when it exists: a file the NEW generation manages for the first
        # time has no old static copy, and a dangling link would only mislead.
        if [ -e "$expected" ]; then
          ln -s "$expected" "$target" 2>/dev/null \
            || echo "etc-preflight: note — could not re-link $target (will be recreated by the switch)"
        else
          echo "etc-preflight: note — no current static copy for $target; the switch creates it"
        fi
      else
        echo "etc-preflight: WARNING could not move $target — rebuild will still abort" >&2
        warned=$((warned + 1))
        continue
      fi
      # Retain only the newest $KEEP of OUR archives for this file.
      # shellcheck disable=SC2012
      ls -1t "$target".pre-switch.* 2>/dev/null | tail -n "+$((KEEP + 1))" | while IFS= read -r stale; do
        rm -f -- "$stale" && echo "etc-preflight: pruned $stale"
      done
    fi
    moved=$((moved + 1))
  else
    # Directories and other non-regular files: nix-darwin complains about these
    # unconditionally, and moving one could take real data with it. Report and
    # let a human decide.
    echo "etc-preflight: WARNING $target is neither a regular file nor nix-darwin's symlink." >&2
    echo "               darwin-rebuild will refuse to activate; inspect it by hand." >&2
    warned=$((warned + 1))
  fi
done <<EOF
$table
EOF

# Backups left by the MDM agent. Reported, never deleted: they are not ours to
# prune, and their count is the clearest signal of how often that agent fires.
# shellcheck disable=SC2012
foreign=$(ls -1 /etc/zshenv.bak.* 2>/dev/null | wc -l | tr -d ' ')
if [ "${foreign:-0}" -gt 0 ]; then
  echo "etc-preflight: note — ${foreign} /etc/zshenv.bak.* left by the MDM agent (safe to delete)"
fi

if [ "$moved" -gt 0 ]; then
  echo "etc-preflight: ${moved} file(s) cleared; nix-darwin will re-link them."
fi
if [ "$warned" -gt 0 ]; then
  echo "etc-preflight: ${warned} path(s) need manual attention (see warnings above) — the rebuild may still abort." >&2
fi

# Always succeed so this can chain with `&& darwin-rebuild switch`. A genuine
# blocker was reported above and darwin-rebuild will refuse on its own.
exit 0
