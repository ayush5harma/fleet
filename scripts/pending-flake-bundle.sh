#!/usr/bin/env bash
# pending-flake-bundle: the `pending` item for a published flake copy that is
# missing, behind or diverged (flake-publish --check).
#
# Linked into ~/.config/system-config/pending.d/, so it keeps pending-setup's
# contract for an extra check ("Extra checks a host layer installs"): bounded
# at 10 s, writes nothing, one `<title><TAB><command>` line per item, and a
# non-zero exit is ignored -- so this always exits 0.

set -u

self="$(readlink -f "$0" 2>/dev/null || echo "$0")"
publish="$(dirname "$self")/flake-publish.sh"
if [ ! -r "$publish" ]; then
  # Copied rather than linked (a source Git does not mark executable): the
  # scripts folder the last switch declared.
  scripts="$(sed -n "s/^SC_SCRIPTS_DIR='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1)"
  publish="${scripts:-/nonexistent}/flake-publish.sh"
  [ -r "$publish" ] || exit 0
fi

# A switch prints `pending` from its activation and publishes only at its end,
# so while one holds the maintenance lock the copy is behind by design: it
# would be an item on every switch that committed something.
pid="$(readlink "$HOME/.cache/system-config/nix-maintenance.lock" 2>/dev/null || true)"
case "$pid" in
  ''|*[!0-9]*) ;;
  *) /bin/ps -p "$pid" -o pid= >/dev/null 2>&1 && exit 0 ;;
esac

out="$(FLAKE_PUBLISH_IO_SECS="${FLAKE_PUBLISH_IO_SECS:-3}" bash "$publish" --check 2>/dev/null)" && exit 0
line="$(printf '%s\n' "$out" | tail -n 1)"
line="${line#flake-publish: }"
[ -n "$line" ] || exit 0
case "$line" in
  *" -- run: "*) title="${line%% -- run: *}"; cmd="${line#* -- run: }" ;;
  *) title="$line"; cmd="bash '$publish' --check" ;;
esac
printf 'Published flake copy: %s\t%s\n' "$title" "$cmd"
exit 0
