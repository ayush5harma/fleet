#!/usr/bin/env bash
# Terminal.app's flake-owned profile, applied on every switch.
#
# Usage: terminal-defaults.sh <profile.plist> <profile name>   (AS THE USER)
#   <profile.plist>  the XML dict scripts/terminal-profile.py prints
#   TERMINAL_DEFAULTS_DOMAIN  the defaults domain; com.apple.Terminal unless a
#                    test points it at a scratch plist path
#
# Everything goes through `defaults`, never the plist file: the owner runs the
# switch FROM Terminal.app, and a running Terminal owns its preferences through
# cfprefsd. The profile is added with `-dict-add` under "Window Settings", so
# every profile the owner made (and Apple's built-ins) stays; only the one
# named here is replaced, which is also what a switch does to a hand-edit of
# that one: duplicate it in Terminal > Settings to customise. The same profile
# becomes "Default Window Settings" (new windows) and "Startup Window
# Settings" (the window Terminal opens at launch).
#
# Terminal is not sandboxed: its preferences are ~/Library/Preferences/
# com.apple.Terminal.plist, not a container, so none of the container
# restrictions macOS 27.3 applies to Safari and TextEdit are expected to
# reach it. Each write is verified by reading it back, because a silent no-op
# is the failure mode that cost the most time on Safari; exit 1 says so.
# A running Terminal picks up the default for NEW windows; windows already open
# keep their profile until reopened.

set -uo pipefail
DEFAULTS=/usr/bin/defaults PLUTIL=/usr/bin/plutil CMP=/usr/bin/cmp
DOMAIN="${TERMINAL_DEFAULTS_DOMAIN:-com.apple.Terminal}"
PROFILE_FILE="${1:-}" NAME="${2:-}"
if [ ! -r "$PROFILE_FILE" ] || [ -z "$NAME" ]; then
  echo "usage: terminal-defaults.sh <profile.plist> <profile name>" >&2
  exit 2
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/terminal-defaults.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
# Both sides go through plutil so key order and whitespace cannot differ.
"$PLUTIL" -convert xml1 -o "$TMP/want.xml" "$PROFILE_FILE" || { echo "terminal: unreadable profile $PROFILE_FILE" >&2; exit 1; }

# profile_matches: is the stored profile byte-for-byte the wanted one?
profile_matches() {
  "$DEFAULTS" export "$DOMAIN" - 2>/dev/null > "$TMP/all.plist" || return 1
  "$PLUTIL" -extract "Window Settings.$NAME" xml1 -o "$TMP/have.xml" "$TMP/all.plist" 2>/dev/null || return 1
  "$CMP" -s "$TMP/want.xml" "$TMP/have.xml"
}
read_key() { "$DEFAULTS" read "$DOMAIN" "$1" 2>/dev/null; }

failed=0
if ! profile_matches; then
  if "$DEFAULTS" write "$DOMAIN" "Window Settings" -dict-add "$NAME" "$(cat "$TMP/want.xml")" && profile_matches; then
    echo "  terminal: profile '$NAME' applied"
  else
    failed=1; echo "  terminal: WARNING the profile '$NAME' did not land in $DOMAIN" >&2
  fi
fi

for key in "Default Window Settings" "Startup Window Settings"; do
  [ "$(read_key "$key")" = "$NAME" ] && continue
  if "$DEFAULTS" write "$DOMAIN" "$key" -string "$NAME" && [ "$(read_key "$key")" = "$NAME" ]; then
    echo "  terminal: $key = $NAME"
  else
    failed=1; echo "  terminal: WARNING $key was not set" >&2
  fi
done

[ "$failed" -eq 0 ]
