#!/usr/bin/env bash
#
# Every file of the ios-setup suite. Offline: each builds its world under
# mktemp -d, with stub tools for the device, the keychain and Mail.
#
#   bash test/ios-setup/run-all.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0
for t in *.sh; do
  [ "$t" = "run-all.sh" ] && continue
  out="${TMPDIR:-/tmp}/ios-setup-suite.$$"
  if bash "$t" > "$out" 2>&1; then
    printf '=== %-26s GREEN  (%s)\n' "$t" "$(tail -1 "$out")"
  else
    rc=1
    printf '=== %-26s RED\n' "$t"
    grep -v '^PASS' "$out" | sed 's/^/    /'
  fi
  rm -f "$out"
done
exit "$rc"
