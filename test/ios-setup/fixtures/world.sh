# shellcheck shell=bash
#
# The scratch world every file of this suite runs in. Sourced, never run (it
# sits in fixtures/ so that run-all.sh does not take it for a test).
#
# Why this much is replaced: ios-setup finds its tools on PATH, and on a real
# Mac that PATH holds `xcrun devicectl`, `security` and `codesign`, any of
# which would reach a connected phone or the owner's keychain. So every tool it
# can name is a stub, first on PATH and named again by IOS_SETUP_<TOOL>.
FIXTURES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$FIXTURES/../../.." && pwd)"
# Resolved: /var is a link to /private/var, and ios-setup compares resolved paths.
W="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/home" "$W/stub" "$W/setup" "$W/tmp"

real_python="$(python3 -c 'import sys; print(sys.executable)')"
# shellcheck disable=SC2016
printf '#!/bin/sh\nexec "%s" "$@"\n' "$real_python" > "$W/bin/python3"
chmod +x "$W/bin/python3"
for tool in pymobiledevice3 ideviceinstaller ios ipatool iproxy codesign security xcrun \
  signing-import osascript defaults plutil helper-python; do
  cp "$FIXTURES/stub.py" "$W/bin/$tool"
  chmod +x "$W/bin/$tool"
  upper="$(printf '%s' "$tool" | tr 'a-z-' 'A-Z_')"
  export "IOS_SETUP_$upper=$W/bin/$tool"
done
export PATH="$W/bin:/usr/bin:/bin"

export W REPO FIXTURES
export HOME="$W/home" TMPDIR="$W/tmp"
export IOS_SETUP_DIR="$W/setup" IOS_SETUP_BASE="$REPO/ios-setup.json"
export IOS_SETUP_STATE_DIR="$W/state" IOS_SETUP_CACHE_DIR="$W/cache"
export IOS_SETUP_OFFLINE=1 IOS_SETUP_NO_SECRET_STORES=1
export IOS_SETUP_PMD3_PYTHON="$W/bin/helper-python"
# A path that does not exist: the Mac's own paths.env declares real folders.
export SC_PATHS_ENV="$W/paths.env"
# Should an offline switch be missed, a request still cannot leave the Mac.
export http_proxy="http://127.0.0.1:9" https_proxy="http://127.0.0.1:9"
export PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$REPO/scripts/lib:$FIXTURES"
unset IOS_SETUP_DEVICE IOS_SETUP_BACKUP_DIR IOS_SETUP_TOOL_PATH IOS_SETUP_ALLOW_FILE_URLS \
  IOS_BACKUP_PASSWORD SIGNING_P12_PASSWORD PYMOBILEDEVICE3_UDID
