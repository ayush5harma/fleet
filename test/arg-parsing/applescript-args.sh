#!/usr/bin/env bash
# safari-open's profile name and set-image-wallpaper's image path reach
# AppleScript as arguments (`on run argv`), never pasted into its source
# (review, 2026-12-13): a quote in either used to end the AppleScript string
# and run what followed. osascript is a recording stub (a PATH stub for
# safari-open, the SC_OSASCRIPT seam for the wallpaper script, which calls it
# by absolute path); pgrep, open and sleep are stubs too, so no Safari is
# started and no desktop is touched. The assertions read what the stub was
# given: the hostile text appears in no -e line and arrives as the argument.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SO="${SO_SCRIPT:-$W/scripts/safari-open.sh}" SW="${SW_SCRIPT:-$W/scripts/set-image-wallpaper.sh}"   # *_SCRIPT: older copies, to see the cases fail
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
mkdir -p "$T/bin" "$T/home"
cat > "$T/bin/osascript" <<'STUB'
#!/usr/bin/env bash
# Records every argument, one per line, behind a CALL marker; answers 0 to "count of windows".
{ echo CALL; for a in "$@"; do printf 'ARG:%s\n' "$a"; done; } >> "$REC"
case "$*" in *"count of windows"*) echo 0 ;; esac
exit 0
STUB
printf '#!/bin/sh\nexit 0\n' > "$T/bin/pgrep"; printf '#!/bin/sh\necho "open $*" >> "$REC.open"\nexit 0\n' > "$T/bin/open"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
chmod +x "$T/bin/osascript" "$T/bin/pgrep" "$T/bin/open" "$T/bin/sleep"

# scripts_in <record>: only the -e lines (the AppleScript source), joined.
source_of() { awk '/^ARG:/ { sub(/^ARG:/, ""); if (prev == "-e") print; prev = $0; next } { prev = "" } ' "$1"; }

EVIL='Work" & (do shell script "touch PWNED-PROFILE") & "'
export REC="$T/safari.rec"; : > "$REC"
( cd "$T" && HOME="$T/home" PATH="$T/bin:$PATH" bash "$SO" --profile "$EVIL" https://example.invalid/ >/dev/null 2>&1 )
src="$(source_of "$REC")"
case "$src" in *"PWNED-PROFILE"*|*"do shell script"*) bad "safari-open: the profile name is in the AppleScript source" ;; *) ok "safari-open: the profile name is in no AppleScript source line" ;; esac
grep -qxF "ARG:$EVIL" "$REC" && ok "safari-open: it arrives as an argument, byte for byte" || bad "safari-open: the profile name did not arrive as an argument"
case "$src" in *"item 1 of argv"*) ok "safari-open: the menu entry is built from argv" ;; *) bad "safari-open: the menu click does not read argv" ;; esac

IMG="$T/we\"ird \\ name & (do shell script \"touch PWNED-IMG\").png"
: > "$IMG"
export REC="$T/wall.rec"; : > "$REC"
( cd "$T" && HOME="$T/home" SC_OSASCRIPT="$T/bin/osascript" bash "$SW" "$IMG" >/dev/null 2>&1 )
src="$(source_of "$REC")"
case "$src" in *"PWNED-IMG"*|*"do shell script"*|*"ird"*) bad "set-image-wallpaper: the image path is in the AppleScript source" ;; *) ok "set-image-wallpaper: the image path is in no AppleScript source line" ;; esac
grep -qxF "ARG:$IMG" "$REC" && ok "set-image-wallpaper: it arrives as an argument, byte for byte" || bad "set-image-wallpaper: the path did not arrive as an argument"
case "$src" in *"POSIX file (item 1 of argv)"*) ok "set-image-wallpaper: the picture is set from argv" ;; *) bad "set-image-wallpaper: the script does not read argv" ;; esac

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
