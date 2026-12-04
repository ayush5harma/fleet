#!/usr/bin/env bash
# progressive-downloader-prefs.sh <key> <type> <value> [<key> <type> <value> ...]
#
# Writes declared keys into Progressive Downloader's preferences plist, from
# the personal Mac's home activation (the personal host's home.nix holds the values and why).
# <type> is integer or string, the only two PD's keys need. Others are refused
# rather than passed to plutil: `plutil -replace k -bool 1` writes false and
# `-integer abc` writes 0 with exit 0 (reviewer, 2026-10-11).
#
# Edits the FILE by path with plutil, never `defaults write com.PS.PSD`.
# Measured 2026-10-11: the Mac App Store build of PD (same bundle id, owner's
# licence copy) leaves ~/Library/Containers/com.PS.PSD behind, and while that
# container exists `defaults` resolves the domain name to the container's
# plist. Every `defaults write com.PS.PSD` went there; the site build, which is
# not sandboxed, read ~/Library/Preferences/com.PS.PSD.plist and showed none
# of them (its Preferences matched the file, `defaults read` the container).
#
# Only while the app is closed: a running app's preferences are held by
# cfprefsd, which would write its copy over a direct file edit the next time
# the app saves a setting. That is how cfprefsd caching works in general, not
# something measured on PD; skipping costs one switch, losing the edit
# silently costs more.
set -euo pipefail

PLIST="$HOME/Library/Preferences/com.PS.PSD.plist"
APP_EXE="/Applications/Progressive Downloader.app/Contents/MacOS/Progressive Downloader"

if [ $# -eq 0 ] || [ $(($# % 3)) -ne 0 ]; then
  echo "usage: $0 <key> <type> <value> [<key> <type> <value> ...]" >&2
  exit 2
fi

if [ ! -f "$PLIST" ]; then
  echo "progressive-downloader: no preferences yet (never launched); settings apply at the next switch"
  exit 0
fi

if /usr/bin/pgrep -qf "$APP_EXE"; then
  echo "progressive-downloader: running, settings left alone (cfprefsd would overwrite a direct edit); quit it and switch again"
  exit 0
fi

while [ $# -ge 3 ]; do
  key=$1 type=$2 value=$3
  shift 3
  case "$type" in
    integer) [[ "$value" =~ ^-?[0-9]+$ ]] || { echo "progressive-downloader: $key: '$value' is not an integer" >&2; exit 2; } ;;
    string) ;;
    *) echo "progressive-downloader: $key: type '$type' not supported (integer or string)" >&2; exit 2 ;;
  esac
  current=$(/usr/bin/plutil -extract "$key" raw -o - "$PLIST" 2>/dev/null || true)
  current_type=$(/usr/bin/plutil -type "$key" "$PLIST" 2>/dev/null || true)
  [ "$current_type" = "$type" ] && [ "$current" = "$value" ] && continue
  /usr/bin/plutil -replace "$key" "-$type" "$value" "$PLIST"
  echo "progressive-downloader: $key ${current:-unset} -> $value"
done
