#!/usr/bin/env bash
# fetch-installers' up-to-date decision for the `direct` resolver, offline.
#
# WHY THIS SUITE EXISTS (2026-09-21). A freshness audit read Word, Excel and
# PowerPoint as "2.5 weeks stale" because their install RECORDS were dated
# 1 Sep while upstream's build was 18 Sep -- and the switch still printed
# "17 up-to-date". The reading was wrong and the code was right: the decision
# that fired is `installed_build_in_url`, which never consults the record's
# fingerprint at all, and the installed bundles really were
# 16.113.26091740, put there by Microsoft AutoUpdate on 19 Sep. Verified on
# the personal Mac that day: the installed CFBundleVersion and the build named by the
# URL the fwlink ends at are the same string.
#
# But nothing pinned any of that, so the audit could not tell a correct
# "up to date" from a broken one -- and neither could the next reader. These
# seven cases are the distinction. Two of them carry the weight: case 2, an
# installed build OLDER than the one upstream names must never read as
# current however stale or fresh the record's fingerprint is; and case 6, an
# app that MAU keeps AHEAD of the published pkg (OneDrive) must never be
# downloaded and downgraded, which is what `present_is_current` decides.
#
# Everything is scratch: a stub `curl` first on PATH answers the HEAD with a
# canned redirect chain (including the `x-sc-url-effective:` line the real
# curl's -w appends, which is what makes the fwlink case work at all), HOME
# is scratch so INSTALLED_DIR is, and APPS_ROOT points at a planted bundle.
# No network, no /Applications, no root, nothing downloaded.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FI="$W/scripts/fetch-installers.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

FWLINK="https://go.microsoft.com/fwlink/?linkid=525134"
# The build upstream names TODAY, and the one the record was written from.
NEW_BUILD="16.113.26091740"
OLD_BUILD="16.113.26082741"
EFF="https://res.public.onecdn.static.microsoft/mro1cdnstorage/X/MacAutoupdate/Microsoft_Word_${NEW_BUILD}_Installer.pkg"
# A fingerprint from the OLD build's headers: stale on purpose in every case
# but the last, because "the record is stale" must not by itself decide.
STALE_FP="$FWLINK|Tue, 01 Sep 2026 15:15:59 GMT|1402452020|"
FRESH_FP="$FWLINK|Fri, 18 Sep 2026 23:50:49 GMT|1412908713|"

mkdir -p "$T/bin" "$T/home" "$T/apps" "$T/cache"
# The stub answers -sIL the way the real chain does: a 302 from the fwlink,
# then the CDN's 200, then curl's own -w line. head_fingerprint's awk takes
# the LAST assignment of each header, so the order matters.
{
  printf '#!/usr/bin/env bash\n'
  printf 'for a in "$@"; do case "$a" in --version) echo "curl 8.0.0 (stub)"; exit 0 ;; esac; done\n'
  printf 'cat <<EOF\n'
  printf 'HTTP/1.1 302 Moved Temporarily\r\n'
  printf 'Server: Kestrel\r\n'
  printf 'Location: %s\r\n' "$EFF"
  printf 'Content-Length: 0\r\n'
  printf '\r\n'
  printf 'HTTP/2 200 \r\n'
  printf 'content-length: 1412908713\r\n'
  printf 'content-type: application/octet-stream\r\n'
  printf 'last-modified: Fri, 18 Sep 2026 23:50:49 GMT\r\n'
  printf '\r\n'
  printf 'x-sc-url-effective: %s\n' "$EFF"
  printf 'EOF\n'
} > "$T/bin/curl"
chmod +x "$T/bin/curl"
# 2026-09-23: the fixture hit live Microsoft despite PATH's stub because
# sc_seed_path puts Nix curl first; an exported function keeps it offline.
curl() { "$T/bin/curl" "$@"; }
export T
export -f curl

cat > "$T/manifest.json" <<JSON
{
  "apps": {
    "ScratchHost/Microsoft_Word.pkg": {
      "produces": [ "Microsoft Word.app" ],
      "resolver": "direct",
      "url": "$FWLINK"
    },
    "ScratchHost/OneDrive.pkg": {
      "produces": [ "OneDrive.app" ],
      "resolver": "direct",
      "url": "$FWLINK",
      "present_is_current": true
    }
  }
}
JSON

plant_app() {   # plant_app <CFBundleVersion> <CFBundleShortVersionString>
  rm -rf "$T/apps/Microsoft Word.app"
  mkdir -p "$T/apps/Microsoft Word.app/Contents"
  /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $1" \
                          -c "Add :CFBundleShortVersionString string $2" \
                          "$T/apps/Microsoft Word.app/Contents/Info.plist" >/dev/null
}
write_record() {   # write_record <fingerprint>
  mkdir -p "$T/home/.local/state/nix-app-installer/installed"
  {
    printf 'sha=9156b92606948613d5fae45f87369fe378f8834ed6416c18b6c67fcca25460cd\n'
    printf 'fingerprint=%s\n' "$1"
    printf 'app=Microsoft Word.app\n'
  } > "$T/home/.local/state/nix-app-installer/installed/ScratchHost__Microsoft_Word.pkg"
}
fetch() {   # fetch [<dest>] -- one entry when named, else the Word one
  PATH="$T/bin:$PATH" HOME="$T/home" APPS_ROOT="$T/apps" \
    bash "$FI" --dry-run --no-manual --host ScratchHost \
      --only "${1:-ScratchHost/Microsoft_Word.pkg}" "$T/manifest.json" "$T/cache" 2>&1
}

echo "================ 1. stale record, installed build IS the one upstream names"
# the personal Mac's real state on 2026-09-20: MAU had already installed the 18 Sep
# build, so a download would be 1.4 GB for nothing. This is the case the
# audit mistook for a bug; it must keep passing.
plant_app "$NEW_BUILD" "16.113.1"
write_record "$STALE_FP"
out="$(fetch)"
says   "it reads as current"        "$out" "installed and current (the installed build is the one upstream names"
says   "and names the file"         "$out" "Microsoft_Word_${NEW_BUILD}_Installer.pkg"
saysnt "nothing would be downloaded" "$out" "would download"

echo "================ 2. stale record, installed build is OLDER ================"
# THE assertion the audit wanted and nothing covered: a record older than the
# resolved build must never read as up-to-date when the app really is behind.
plant_app "$OLD_BUILD" "16.113.1"
write_record "$STALE_FP"
out="$(fetch)"
says   "it would download"          "$out" "would download"
saysnt "and never claims current"   "$out" "installed and current"

echo "================ 3. stale record, the bundle is GONE ======================"
# installed_build_in_url returns 1 without a plist to read, so a hand-deleted
# app is fetched again however current the record looks.
rm -rf "$T/apps/Microsoft Word.app"
write_record "$STALE_FP"
out="$(fetch)"
says   "it would download"          "$out" "would download"
saysnt "and never claims current"   "$out" "installed and current"

echo "================ 4. fingerprint matches: the OTHER path, still distinct ==="
# A fingerprint hit must be reported as a fingerprint hit -- if this ever
# started printing case 1's message, case 1 would have stopped proving
# anything.
plant_app "$NEW_BUILD" "16.113.1"
write_record "$FRESH_FP"
out="$(fetch)"
says   "it reads as current"        "$out" "installed and current (upstream unchanged)"
saysnt "not via the build check"    "$out" "the installed build is the one upstream names"

echo "================ 5. no record at all: a fresh Mac fetches ================="
rm -f "$T/home/.local/state/nix-app-installer/installed/ScratchHost__Microsoft_Word.pkg"
plant_app "$NEW_BUILD" "16.113.1"
out="$(fetch)"
says   "it would download"          "$out" "would download"
saysnt "and never claims current"   "$out" "installed and current"

echo "================ 6. present_is_current: an app AHEAD is never downgraded ==="
# OneDrive's shape, measured 2026-09-21: Microsoft AutoUpdate keeps the app
# ahead of the pkg the fwlink serves (installed 26.158.0816, published
# 26.153.0809.0004), and installed_build_in_url can only say "equal", never
# "ahead" -- so without present_is_current the next fingerprint change
# downloads ~300 MB and asks install-apps to put the OLDER build over the
# newer one. The planted build below is deliberately absent from the URL.
mkdir -p "$T/apps/OneDrive.app/Contents"
/usr/libexec/PlistBuddy -c "Add :CFBundleVersion string 26158.0816.0003" \
                        -c "Add :CFBundleShortVersionString string 26.158.0816" \
                        "$T/apps/OneDrive.app/Contents/Info.plist" >/dev/null
out="$(fetch ScratchHost/OneDrive.pkg)"
says   "present alone decides"      "$out" "installed and current (present; this app updates itself"
saysnt "not via the build check"    "$out" "the installed build is the one upstream names"
saysnt "and nothing is downloaded"  "$out" "would download"

echo "================ 7. ...but presence is still ENSURED ====================="
# The flag must not mean "never install": a fresh Mac, or an app deleted by
# hand, still fails produces_all_present and is fetched.
rm -rf "$T/apps/OneDrive.app"
out="$(fetch ScratchHost/OneDrive.pkg)"
says   "it would download"          "$out" "would download"
saysnt "and never claims current"   "$out" "installed and current"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
