#!/usr/bin/env bash
# fetch-installers' `file` entry when the source is a cloud stub, offline.
#
#   bash test/cloud-fetch/fetch-installers.sh
#
# WHY (2026-10-16). file_fetch refused an evicted source with "open it in
# Finder to download it", so each switch reported the same installers as
# failures. It now requests the download through cloud_fetch_bytes and waits.
# The rules pinned here:
#   - a --dry-run NEVER requests a download (it would pull ~1 GB to print a
#     plan), it only says it would;
#   - a stub that is already installed and current is answered from metadata
#     alone, with no request: macOS re-evicts these, and downloading 300 MB to
#     learn nothing changed would recur;
#   - a live run requests exactly once, copies the file once it is local, and
#     a download that never lands is an ERROR that names the retry, not a read;
#   - after one timeout the run stops waiting on later files.
#
# A real dataless flag cannot be set on a scratch file, so the stub is a test
# double: a COPY of scripts/ whose lib/fs.sh redefines has_local_bytes to
# answer "no" for a file with a `.stub` marker beside it. The request is
# CLOUD_FETCH_REQUEST_CMD, a script that logs and (per REQ_LAND) removes the
# marker and makes the file readable again, which is what iCloud's
# materialising does. A stub is also `chmod 000` until then, so anything that
# READS it before its bytes are delivered (a hash, a mount, a copy) fails the
# test instead of silently passing on a readable scratch file.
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

mkdir -p "$T/scripts" "$T/home" "$T/cache" "$T/src" "$T/tmp" "$T/apps"
cp "$W/scripts/fetch-installers.sh" "$T/scripts/"
cp -R "$W/scripts/lib" "$T/scripts/lib"
cat >> "$T/scripts/lib/fs.sh" <<'EOF'

# TEST DOUBLE: a file with a `.stub` marker beside it has no local bytes.
has_local_bytes() { [ -f "$1" ] && [ ! -e "$1.stub" ]; }
EOF
FI="$T/scripts/fetch-installers.sh"

REQLOG="$T/requests.log"
cat > "$T/request.sh" <<'EOF'
#!/bin/bash
printf '%s\n' "$1" >> "$REQLOG"
[ -z "${REQ_LAND:-}" ] || { rm -f "$1.stub"; chmod 644 "$1"; }
echo requested
EOF
chmod +x "$T/request.sh"
export REQLOG
export CLOUD_FETCH_REQUEST_CMD="$T/request.sh"
export CLOUD_FETCH_POLL=0.01 CLOUD_FETCH_TIMEOUT=0.3

# Two dmg sources, padded past verify_download's 1 MB floor and converted to
# UDIF, which its `hdiutil imageinfo` accepts (a raw hybrid image is refused).
# Their produced apps are not installed, so the version gate does not mount.
evict() { local f; for f in "$@"; do touch "$f.stub"; chmod 000 "$f"; done; }
mkdmg() {
  rm -rf "$T/stage" "$T/conv.dmg"; mkdir -p "$T/stage"
  head -c 2000000 /dev/urandom > "$T/stage/filler"
  /usr/bin/hdiutil makehybrid -quiet -hfs -hfs-volume-name Scratch -o "$1" "$T/stage" >/dev/null 2>&1 \
    && /usr/bin/hdiutil convert -quiet "$1" -format UDRO -o "$T/conv.dmg" >/dev/null 2>&1 \
    && mv "$T/conv.dmg" "$1"
}
mkdmg "$T/src/One.dmg"; mkdmg "$T/src/Two.dmg"
for n in Three Four Five Six; do cp "$T/src/Two.dmg" "$T/src/$n.dmg"; done
for n in One Two Three Four Five Six; do evict "$T/src/$n.dmg"; done

# A dmg whose app IS installed at the same version, to reach the version gate:
# its probe is cached per fingerprint in .dmgver, and a stub must be answered
# from that cache without a download.
mkdir -p "$T/stage/Gate.app/Contents" "$T/apps/Gate.app/Contents"
for d in "$T/stage/Gate.app" "$T/apps/Gate.app"; do
  rm -f "$d/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleName string Gate' "$d/Contents/Info.plist" >/dev/null
  /usr/libexec/PlistBuddy -c 'Add :CFBundleShortVersionString string 1.0' "$d/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleVersion string 100' "$d/Contents/Info.plist"
done
/usr/bin/hdiutil makehybrid -quiet -hfs -hfs-volume-name Gate -o "$T/src/Gate.dmg" "$T/stage" >/dev/null 2>&1
cat > "$T/manifest.json" <<JSON
{ "apps": {
  "ScratchHost/One.dmg": { "path": "$T/src/One.dmg", "produces": [ "One.app" ] },
  "ScratchHost/Two.dmg": { "path": "$T/src/Two.dmg", "produces": [ "Two.app" ] },
  "ScratchHost/Three.dmg": { "path": "$T/src/Three.dmg", "produces": [ "Three.app" ] },
  "ScratchHost/Four.dmg": { "path": "$T/src/Four.dmg", "produces": [ "Four.app" ] },
  "ScratchHost/Five.dmg": { "path": "$T/src/Five.dmg", "produces": [ "Five.app" ] },
  "ScratchHost/Six.dmg": { "path": "$T/src/Six.dmg", "produces": [ "Six.app" ] },
  "ScratchHost/Gate.dmg": { "path": "$T/src/Gate.dmg", "produces": [ "Gate.app" ] }
} }
JSON
fetch() {   # fetch <dest|ALL> [--live]
  local dry=--dry-run only=(--only "$1")
  [ "${2:-}" = --live ] && dry=""
  [ "$1" != ALL ] || only=()
  : > "$REQLOG"
  HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" \
    bash "$FI" $dry --no-manual --host ScratchHost "${only[@]}" "$T/manifest.json" "$T/cache" 2>&1
}
requests() { wc -l < "$REQLOG" | tr -d ' '; }

if [ ! -s "$T/src/One.dmg" ]; then
  echo "SKIP: could not build a scratch dmg on this host"; exit 77
fi

echo "================ 1. dry run on a stub: says it would download, requests nothing"
out="$(REQ_LAND=1 fetch ScratchHost/One.dmg)"
says   "would download"           "$out" "[dry-run] would download it from its cloud"
saysnt "no Finder instruction"    "$out" "open it in Finder"
eq     "no request was made"      "$(requests)" 0
[ -e "$T/src/One.dmg.stub" ] && ok "the stub is still a stub" || bad "dry run materialised the stub"
saysnt "nothing was read"         "$out" "Permission denied"

echo "================ 2. live run, the download lands: one request, then the copy"
out="$(REQ_LAND=1 fetch ScratchHost/One.dmg --live)"
says   "announces the download"   "$out" "evicted to its cloud: downloading it"
eq     "exactly one request"      "$(requests)" 1
saysnt "not an error"             "$out" "ERROR"
[ -s "$T/cache/ScratchHost/One.dmg" ] && ok "the installer reached the cache" || bad "no cached copy; output: $out"

echo "================ 3. an unchanged stub: answered from metadata, no request"
# The cached copy and stamp from case 2 make the file's fingerprint current;
# put the stub marker back (macOS re-evicting it) and ask again.
evict "$T/src/One.dmg"
out="$(REQ_LAND=1 fetch ScratchHost/One.dmg --live)"
says   "copied, awaiting install" "$out" "copied, awaiting install"
eq     "no request made"          "$(requests)" 0

echo "================ 4. live run, the download never lands: an ERROR that says retry"
out="$(fetch ScratchHost/Two.dmg --live)"
says   "names the retry"          "$out" "will retry next run"
says   "says why, from the helper" "$out" "still has no local bytes"
eq     "one request was made"     "$(requests)" 1
[ ! -e "$T/cache/ScratchHost/Two.dmg" ] && ok "nothing was copied" || bad "a stub was copied"

echo "================ 5. one timeout stops the run waiting on the rest"
# Two..Six are stubs that never land. Entries run four at a time, so the first
# batch (One is a metadata answer, Two..Four ask) times out together and the
# second (Five, Six) must not wait a full timeout again: a stalled iCloud
# would otherwise hold a switch for a timeout per batch.
out="$(fetch ALL --live)"
eq     "the second batch asked nothing" "$(requests)" 3
says   "later files are skipped"        "$out" "an earlier download timed out this run"

echo "================ 6. the version gate: a stub is answered from the .dmgver cache"
# (a) no cached probe and the app is installed: it must download first. (The
# full run of case 5 met Gate.dmg while it was local and cached its probe.)
rm -f "$T/cache/.stamps/ScratchHost__Gate.dmg.dmgver"
evict "$T/src/Gate.dmg"
out="$(REQ_LAND=1 fetch ScratchHost/Gate.dmg)"
says   "no cache yet: would download"  "$out" "[dry-run] would download it from its cloud"
eq     "and requested nothing"         "$(requests)" 0
# (b) delivered, the gate probes it once and caches the verdict.
rm -f "$T/src/Gate.dmg.stub"; chmod 644 "$T/src/Gate.dmg"
out="$(fetch ScratchHost/Gate.dmg)"
says   "not newer than installed"      "$out" "not newer than installed 1.0 (100)"
# (c) re-evicted: the cached probe answers, nothing is requested or read.
evict "$T/src/Gate.dmg"
out="$(REQ_LAND=1 fetch ScratchHost/Gate.dmg --live)"
says   "current from the cache"        "$out" "installed and current (dmg 1.0 (100) not newer than installed 1.0 (100))"
eq     "no request"                    "$(requests)" 0
[ -e "$T/src/Gate.dmg.stub" ] && ok "the stub stayed in the cloud" || bad "it was downloaded"
# (d) a touched stub (new mtime, so a new fingerprint) has no cached probe:
# it is downloaded, probed, answered "not newer" and the new fingerprint cached.
touch -t 202601010101 "$T/src/Gate.dmg"
out="$(REQ_LAND=1 fetch ScratchHost/Gate.dmg --live)"
eq     "a new fingerprint asks once"   "$(requests)" 1
says   "and is still current"          "$out" "not newer than installed 1.0 (100)"

echo "================ 7. live progress goes to the real stderr, not the buffered job log"
# Under --no-manual entries run in subshells whose stdout is held until the
# batch ends; the heartbeat must arrive on fd 3 (the terminal) as it happens.
evict "$T/src/Two.dmg"
rm -rf "$T/cache"; mkdir -p "$T/cache"
: > "$REQLOG"
live_out="$(HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" bash "$FI" --no-manual --host ScratchHost --only ScratchHost/Two.dmg "$T/manifest.json" "$T/cache" 2>"$T/stderr")"
says   "the heartbeat is on stderr"    "$(cat "$T/stderr")" "cloud-fetch: downloading Two.dmg"
saysnt "and not in the job output"     "$live_out" "cloud-fetch: downloading"

echo
echo "cloud-fetch (fetch-installers): $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
