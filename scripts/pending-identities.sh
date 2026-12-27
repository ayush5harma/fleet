#!/usr/bin/env bash
# pending-identities: the `pending` items of the identity apps
# (sc.features.identities): an app that is not installed, a permission one
# still needs, old privacy rows to remove. `privacy pending` decides them.
#
# Linked into ~/.config/system-config/pending.d/, so it keeps pending-setup's
# contract for an extra check ("Extra checks a host layer installs"): bounded
# at 10 s, writes nothing a person would miss, one `<title><TAB><command>`
# line per item, and a non-zero exit is ignored -- so this always exits 0.
set -u

self="$(readlink -f "$0" 2>/dev/null || echo "$0")"
privacy="$(dirname "$self")/privacy.sh"
if [ ! -r "$privacy" ]; then
  # Copied rather than linked: the scripts folder the last switch declared.
  scripts="$(sed -n "s/^SC_SCRIPTS_DIR='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1)"
  privacy="${scripts:-/nonexistent}/privacy.sh"
  [ -r "$privacy" ] || exit 0
fi
bash "$privacy" pending 2>/dev/null || true
exit 0
