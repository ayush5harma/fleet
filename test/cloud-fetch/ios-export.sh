#!/usr/bin/env bash
# claude-safari-ios-export when its signing files are evicted iCloud stubs,
# offline.
#
#   bash test/cloud-fetch/ios-export.sh
#
# WHY (2026-10-16). The script refused a signing file with no local bytes
# ("signing file is not materialised locally"), which made tools-update report
# a failure on every switch until the files were opened by hand. It now
# requests them (cloud_fetch_bytes) and waits.
#
# A real dataless flag cannot be set on a scratch file, so the stub is a test
# double: a COPY of scripts/ whose lib/fs.sh redefines has_local_bytes to say
# "no" while a `.stub` marker sits beside the file (same device as
# fetch-installers.sh in this directory). The junk profile cannot be read by
# `security cms`, so "got past the download gate" is the message "could not
# read the declared provisioning profile", and "still a stub" is the new
# not-downloaded message.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
eq()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 -- got '$2', want '$3'"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

mkdir -p "$T/scripts" "$T/certs" "$T/src" "$T/icloud/Custom Apps/Safari Extensions" "$T/home"
cp "$W/scripts/claude-safari-ios-export.sh" "$T/scripts/"
cp -R "$W/scripts/lib" "$T/scripts/lib"
cat >> "$T/scripts/lib/fs.sh" <<'EOF'

# TEST DOUBLE: a file with a `.stub` marker beside it has no local bytes.
has_local_bytes() { [ -f "$1" ] && [ ! -e "$1.stub" ]; }
EOF
printf '#!/bin/sh\nexit 0\n' > "$T/src/build-ios.sh"; chmod +x "$T/src/build-ios.sh"
PROFILE="$T/certs/iPhone-Developer-Created-via-API-ABCDE12345.mobileprovision"
P12="$T/certs/Certificates.p12"
printf 'not a profile\n' > "$PROFILE"; printf 'not a p12\n' > "$P12"

REQLOG="$T/requests.log"
cat > "$T/request.sh" <<'EOF'
#!/bin/bash
printf '%s\n' "$1" >> "$REQLOG"
[ -z "${REQ_LAND:-}" ] || rm -f "$1.stub"
echo requested
EOF
chmod +x "$T/request.sh"
export REQLOG CLOUD_FETCH_REQUEST_CMD="$T/request.sh" CLOUD_FETCH_POLL=0.01

run() {
  : > "$REQLOG"
  local export_dir="${EXPORT_DIR:-$T/icloud/Custom Apps/Safari Extensions}"
  [ -z "${NO_EXPORT_DIR:-}" ] || export_dir=""
  HOME="$T/home" SC_PATHS_ENV=/dev/null SC_ROLE="${ROLE_LABEL:-lab}" SC_ICLOUD="$T/icloud" \
    SC_SAFARI_EXTENSIONS_DIR="$export_dir" SAFARI_IOS_EXPORT_DIR="${OVERRIDE_DIR:-}" \
    SC_SIGNING_CERTIFICATES_DIR="$T/certs" \
    bash "$T/scripts/claude-safari-ios-export.sh" "$T/src" 2>&1
  echo "rc=$?"
}
requests() { wc -l < "$REQLOG" | tr -d ' '; }

echo "================ 1. both files local: no request, on to the profile"
rm -f "$PROFILE.stub" "$P12.stub"
out="$(run)"
says   "past the gate"            "$out" "could not read the declared provisioning profile"
eq     "no request"               "$(requests)" 0

echo "================ 1b. a Mac that declares no export folder skips, whatever its label"
# The export belongs to a Mac whose paths.env carries SC_SAFARI_EXTENSIONS_DIR
# (sc.features.safariIosExport), not to a role's name. Every other case here
# runs under the label "lab" and gets past this gate.
out="$(NO_EXPORT_DIR=1 ROLE_LABEL=personal run)"
says   "it says so"               "$out" "no iOS export on this Mac"
says   "and that is not a failure" "$out" "rc=0"
eq     "no request"               "$(requests)" 0

echo "================ 1c. the folder is the one this Mac declares, wherever that is"
# Until 2026-12-26 the script compared against a spelled iCloud path, so no Mac
# could keep the hand-off anywhere else. The folder is still fenced, because
# older builds are removed from it: by the declaration, not by a name.
out="$(EXPORT_DIR="$T/elsewhere/Builds" run)"
says   "a folder of one's own passes"       "$out" "could not read the declared provisioning profile"
saysnt "and is not refused"                 "$out" "refusing export directory"
out="$(OVERRIDE_DIR="$T/other" run)"
says   "an override naming another folder is refused" "$out" "other than the one this Mac declares"
says   "as a failure"                       "$out" "rc=1"
out="$(EXPORT_DIR="relative/Builds" run)"
says   "a relative folder is refused"       "$out" "not an absolute path"
eq     "no request in any of them"          "$(requests)" 0

echo "================ 2. both are stubs and iCloud delivers them: two requests, on to the profile"
touch "$PROFILE.stub" "$P12.stub"
out="$(REQ_LAND=1 run)"
says   "past the gate"            "$out" "could not read the declared provisioning profile"
eq     "one request per file"     "$(requests)" 2
saysnt "the old refusal is gone"    "$out" "not materialised"

echo "================ 3. the profile never arrives: exit 1 naming the retry, nothing read"
touch "$PROFILE.stub"
out="$(CLOUD_FETCH_TIMEOUT=0.3 SAFARI_IOS_SIGNING_FETCH_TIMEOUT=0.3 run)"
says   "names the file"           "$out" "not downloaded from its cloud yet"
says   "says the next run asks again" "$out" "the next run asks again"
says   "exits 1"                  "$out" "rc=1"
saysnt "never reached the profile" "$out" "could not read the declared provisioning profile"

echo "================ 4. two profiles in the folder: neither is taken"
rm -f "$PROFILE.stub" "$P12.stub"
SECOND="$T/certs/iPhone-Developer-Created-via-API-ZYXWV98765.mobileprovision"
printf 'another\n' > "$SECOND"
: > "$REQLOG"
out="$(run)"
says   "names the pattern and the count" "$out" "iPhone-Developer-*.mobileprovision (found 2)"
says   "exits 1"                  "$out" "rc=1"
saysnt "reads no profile"         "$out" "could not read the declared provisioning profile"
rm -f "$SECOND"

echo
echo "cloud-fetch (ios-export): $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
