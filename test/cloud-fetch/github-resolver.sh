#!/usr/bin/env bash
# fetch-installers' `github` resolver, offline (2026-10-25).
#
#   bash test/cloud-fetch/github-resolver.sh
#
# Two failures of one switch, "could not resolve a download URL (github)" for
# common/TablePro.zip:
#   1. the unauthenticated API answered 403 (60 requests an hour per IP), so
#      resolve_github now sends a token when the environment or `gh` has one,
#      through a 0600 header file and never argv;
#   2. even with the API up, the entry matched nothing: upstream stopped
#      shipping per-arch zips after v0.80.0 (v0.82.x has a universal dmg and a
#      tar.xz). The manifest pattern is checked here against that real asset
#      list, so a rename upstream breaks this suite instead of the next switch.
# `curl` and `gh` are stubs on PATH; nothing touches the network.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 -- got '$2', want '$3'"; fi; }

mkdir -p "$T/bin"
cat > "$T/release.json" <<'JSON'
{"tag_name":"v0.89.0","assets":[
 {"name":"BigQueryDriverPlugin-0.89.0.zip","browser_download_url":"https://x/BigQueryDriverPlugin-0.89.0.zip"},
 {"name":"TablePro-0.89.0-arm64-dSYMs.zip","browser_download_url":"https://x/TablePro-0.89.0-arm64-dSYMs.zip"},
 {"name":"TablePro-0.89.0-arm64.dmg","browser_download_url":"https://x/TablePro-0.89.0-arm64.dmg"},
 {"name":"TablePro-0.89.0-arm64.tar.xz","browser_download_url":"https://x/TablePro-0.89.0-arm64.tar.xz"},
 {"name":"TablePro-0.89.0-x86_64.dmg","browser_download_url":"https://x/TablePro-0.89.0-x86_64.dmg"}]}
JSON
cat > "$T/bin/curl" <<'EOF2'
#!/bin/bash
# Records argv and the contents of any `-H @file`, then answers the fixture.
printf '%s\n' "$*" >> "$STUB_ARGV"
hdr=""
while [ $# -gt 0 ]; do
  case "$1" in -H) case "$2" in @*) hdr="${2#@}"; echo "${2#@}" >> "$STUB_PATHS"; cat "$hdr" >> "$STUB_HDR"; stat -f %Lp "$hdr" >> "$STUB_HDR" ;; esac; shift ;; esac
  shift
done
[ "${STUB_CURL_FAIL:-0}" = 1 ] && exit 22
if [ "${STUB_CURL_401:-0}" = 1 ] && [ -n "$hdr" ]; then echo "curl: (22) The requested URL returned error: 401" >&2; exit 22; fi
[ "${STUB_CURL_BLOCK:-0}" = 1 ] && { sleep 30; exit 0; }
cat "$STUB_JSON"
EOF2
cat > "$T/bin/gh" <<'EOF2'
#!/bin/bash
[ "$1 $2" = "auth token" ] || exit 1
[ -n "${STUB_GH_TOKEN:-}" ] || exit 1
printf '%s\n' "$STUB_GH_TOKEN"
EOF2
cat > "$T/bin/sleep" <<'EOF2'
#!/bin/bash
[ -n "${STUB_REAL_SLEEP:-}" ] && exec /bin/sleep "$@"
exit 0
EOF2
chmod +x "$T/bin/curl" "$T/bin/gh" "$T/bin/sleep"

# Pull resolve_github out of the real script, over the real curl_retry.
# shellcheck source=/dev/null
. "$W/scripts/lib/installers.sh"
eval "$(/usr/bin/sed -E -n '/^_?resolve_github\(\) \{/,/^\}/p' "$W/scripts/fetch-installers.sh")"
export STUB_ARGV="$T/argv" STUB_HDR="$T/hdr" STUB_PATHS="$T/paths" STUB_JSON="$T/release.json"
: > "$T/paths"; mkdir -p "$T/jobs"; export JOBS_DIR="$T/jobs"
export PATH="$T/bin:$PATH"
unset GITHUB_TOKEN GH_TOKEN
ASSET="$(jq -r '..|objects|select(.repo? == "TableProApp/TablePro")|.asset' "$W/app-sources.json")"

echo "================ 1. the manifest pattern matches the real v0.89.0 asset list (per-arch dmgs again, 2026-12-04)"
eq "TablePro resolves to the arm64 dmg only" "$(resolve_github TableProApp/TablePro "$ASSET")" "https://x/TablePro-0.89.0-arm64.dmg"
eq "the entry is the dmg, not the retired zip" "$(jq -r '[.. | objects | keys[]? | select(test("TablePro"))] | join(" ")' "$W/app-sources.json")" "common/TablePro.dmg"

echo "================ 2. no token anywhere: unauthenticated, as before"
: > "$T/argv"; : > "$T/hdr"
resolve_github TableProApp/TablePro "$ASSET" >/dev/null
eq "no Authorization header" "$(wc -c < "$T/hdr" | tr -d ' ')" "0"

echo "================ 3. a token from gh reaches the API through a 0600 header file"
: > "$T/argv"; : > "$T/hdr"
STUB_GH_TOKEN="tok-FAKE-123" resolve_github TableProApp/TablePro "$ASSET" >/dev/null
eq "Authorization header sent" "$(head -1 "$T/hdr")" "Authorization: Bearer tok-FAKE-123"
eq "header file is mode 600" "$(tail -1 "$T/hdr")" "600"
case "$(cat "$T/argv")" in *tok-FAKE*) bad "the token is not on argv" ;; *) ok "the token is not on argv" ;; esac
P="$(head -1 "$T/paths")"
case "$P" in "$T/jobs/"*) ok "the header file is created inside JOBS_DIR ($P)" ;; *) bad "the header file is created inside JOBS_DIR (got '$P')" ;; esac
[ -n "$P" ] && [ ! -e "$P" ] && ok "the header file is removed after a success" || bad "the header file is removed after a success"
: > "$T/paths"
STUB_CURL_FAIL=1 STUB_GH_TOKEN="tok-FAKE-123" resolve_github TableProApp/TablePro "$ASSET" >/dev/null 2>&1
P="$(head -1 "$T/paths")"
[ -n "$P" ] && [ ! -e "$P" ] && ok "the header file is removed after a failure" || bad "the header file is removed after a failure"
eq "JOBS_DIR is empty" "$(ls -A "$T/jobs" | wc -l | tr -d ' ')" "0"

echo "================ 3b. a job killed mid-fetch leaves its header file in JOBS_DIR, which the run removes"
# A job runs under set -m with no trap of its own, so TERM ends it before any
# cleanup of its own. Mutation check, 2026-10-25: with the header file made by a
# plain `mktemp` (per-user temp dir) this section fails; here it must sit in JOBS_DIR.
: > "$T/paths"
( STUB_CURL_BLOCK=1 STUB_REAL_SLEEP=1 STUB_GH_TOKEN="tok-FAKE-123" resolve_github TableProApp/TablePro "$ASSET" >/dev/null 2>&1 ) &
jp=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/paths" ] && break; /bin/sleep 0.3; done
P="$(head -1 "$T/paths")"
case "$P" in "$T/jobs/"*) [ -e "$P" ] && ok "while blocked, the header file exists inside JOBS_DIR" || bad "the header file exists while blocked" ;; *) bad "the header file is inside JOBS_DIR (got '$P')" ;; esac
kill -KILL "$jp" 2>/dev/null; pkill -KILL -f "$T/bin/curl" 2>/dev/null; wait "$jp" 2>/dev/null
rm -rf "$T/jobs"; mkdir -p "$T/jobs"   # what cleanup_fetch does with JOBS_DIR
[ ! -e "$P" ] && ok "removing JOBS_DIR removes the killed job's header file" || bad "removing JOBS_DIR removes it"

echo "================ 3c. a rejected token (401) retries once without it; xtrace never prints it"
: > "$T/argv"; : > "$T/hdr"
got="$(STUB_CURL_401=1 STUB_GH_TOKEN="tok-FAKE-401" resolve_github TableProApp/TablePro "$ASSET" 2>/dev/null)"
eq "401 with a token still resolves, unauthenticated" "$got" "https://x/TablePro-0.89.0-arm64.dmg"
case "$(tail -1 "$T/argv")" in *" -H "*) bad "the last call carried no header" ;; *) ok "the last call carried no header" ;; esac
tr_out="$(set -x; STUB_GH_TOKEN="tok-FAKE-XTRACE" resolve_github TableProApp/TablePro "$ASSET" 2>&1 >/dev/null)"
case "$tr_out" in *tok-FAKE-XTRACE*) bad "xtrace does not print the token" ;; *) ok "xtrace does not print the token" ;; esac

echo "================ 4. GH_TOKEN, then GITHUB_TOKEN, win over gh"
: > "$T/hdr"
GH_TOKEN="tok-GHT" GITHUB_TOKEN="tok-ENV" STUB_GH_TOKEN="tok-GH" resolve_github TableProApp/TablePro "$ASSET" >/dev/null
eq "GH_TOKEN is used first, as gh does" "$(head -1 "$T/hdr")" "Authorization: Bearer tok-GHT"
: > "$T/hdr"
GITHUB_TOKEN="tok-ENV" STUB_GH_TOKEN="tok-GH" resolve_github TableProApp/TablePro "$ASSET" >/dev/null
eq "the environment token is used" "$(head -1 "$T/hdr")" "Authorization: Bearer tok-ENV"

echo "================ 5. a failing API is a failure, not an empty URL"
STUB_CURL_FAIL=1 CURL_RETRY_INDENT="" resolve_github TableProApp/TablePro "$ASSET" >/dev/null 2>&1; eq "non-zero exit" "$?" "1"

echo "================ 6. Photos Backup follows its newest release, checked against GitHub's digest"
# The real v0.5.0 asset list and digests (2026-10-26). Until that day the entry
# was a direct URL pinned to v0.3.0, so no switch ever moved it; the macOS asset
# became a dmg in v0.4.0, beside an x86_64 twin, two Windows installers and an APK.
cat > "$T/photos.json" <<'JSON'
{"tag_name":"v0.5.0","assets":[
 {"name":"Google-Photos-Backup-0.5.0-Windows-arm64-Setup.exe","browser_download_url":"https://x/Google-Photos-Backup-0.5.0-Windows-arm64-Setup.exe","digest":"sha256:377a1267d91dfdc1c2b179ad3294aa58b38df940d4fa0a4369ece89e416c4b9e"},
 {"name":"Google-Photos-Backup-0.5.0-Windows-x64-Setup.exe","browser_download_url":"https://x/Google-Photos-Backup-0.5.0-Windows-x64-Setup.exe","digest":"sha256:8daa15aca14f34f70ff25c31ac4b9c9d6a310c5068a9cfed9d7753862a1cb0b7"},
 {"name":"live-validation.md","browser_download_url":"https://x/live-validation.md","digest":"sha256:68c7032693f25586b8e68b069895a98fbfe33054c897b1926f015f5d363b4b86"},
 {"name":"Photos-Backup-0.5.0-Android.apk","browser_download_url":"https://x/Photos-Backup-0.5.0-Android.apk","digest":"sha256:e23c6354fbcbf7ce21406c6411486e86989af3328a3da728eb47a9dd37a2a83b"},
 {"name":"Photos-Backup-0.5.0-macOS-arm64.dmg","browser_download_url":"https://x/Photos-Backup-0.5.0-macOS-arm64.dmg","digest":"sha256:88772fab950ef378640fdf9c41641239331106ce5a8e755a0ffb663faec3bdea"},
 {"name":"Photos-Backup-0.5.0-macOS-x86_64.dmg","browser_download_url":"https://x/Photos-Backup-0.5.0-macOS-x86_64.dmg","digest":"sha256:626ea33d8e45998d44de662b9db5cbe1e8d2a2f30d68091b5f4d434f7c78d001"},
 {"name":"SHA256SUMS.txt","browser_download_url":"https://x/SHA256SUMS.txt","digest":"sha256:cac768e26263de1ef88a01d5eb72330f2efe03543b32d37133af1e6d82f2858a"}]}
JSON
# The entry is one Mac's own, so it lives in that host's manifest
# (hosts/<host>/app-sources.json, keyed by the file name alone).
PB_FILES="$(for f in "$W"/hosts/*/app-sources.json; do
  [ -f "$f" ] && jq -e '.apps | has("PhotosBackup.dmg")' "$f" >/dev/null 2>&1 && echo "$f"; done)"
eq "exactly one host installs PhotosBackup.dmg" "$(printf '%s\n' "$PB_FILES" | grep -c .)" "1"
eq "and the shared manifest does not" "$(jq -r '[.apps | keys[] | select(endswith("/PhotosBackup.dmg"))] | length' "$W/app-sources.json")" "0"
PB_FILE="$(printf '%s\n' "$PB_FILES" | head -1)"
# Whose it is comes from the registry, where nix can read it: the entry moved
# into another host's file would install the app on the wrong Mac.
if command -v nix >/dev/null 2>&1 || [ -x /nix/var/nix/profiles/default/bin/nix ]; then
  # shellcheck source=test/lib/hosts.sh
  . "$W/test/lib/hosts.sh"
  eq "and it is the personal Mac's" "$PB_FILE" "$W/hosts/$REG_PERSONAL/app-sources.json"
else
  echo "  SKIP  whose entry it is (nix is needed to read the registry)"
fi
PB_REPO="$(jq -r '.apps["PhotosBackup.dmg"].repo // empty' "${PB_FILE:-/dev/null}")"
PB_ASSET="$(jq -r '.apps["PhotosBackup.dmg"].asset // empty' "${PB_FILE:-/dev/null}")"
eq "the entry follows the repository's releases" "$PB_REPO" "ayush5harma/google-photos-backup"
eq "the entry carries no pinned url or sha256" "$(jq -r '.apps["PhotosBackup.dmg"] | [.url, .sha256] | map(select(. != null)) | length' "${PB_FILE:-/dev/null}")" "0"
eq "the retired zip key is gone" "$(jq -r '.apps | has("PhotosBackup.zip")' "${PB_FILE:-/dev/null}")$(jq -r '[.apps | keys[] | select(endswith("/PhotosBackup.zip"))] | length > 0' "$W/app-sources.json")" "falsefalse"
got="$(STUB_JSON="$T/photos.json" resolve_github "$PB_REPO" "$PB_ASSET")"
eq "line 1 is the Apple silicon dmg" "$(printf '%s\n' "$got" | sed -n 1p)" "https://x/Photos-Backup-0.5.0-macOS-arm64.dmg"
eq "line 2 is that asset's digest, hex only" "$(printf '%s\n' "$got" | sed -n 2p)" "88772fab950ef378640fdf9c41641239331106ce5a8e755a0ffb663faec3bdea"
eq "exactly two lines" "$(printf '%s\n' "$got" | wc -l | tr -d ' ')" "2"
eq "an asset with no digest prints the URL alone" "$(resolve_github TableProApp/TablePro "$ASSET" | wc -l | tr -d ' ')" "1"
sed 's/"digest":"sha256:88772fab[0-9a-f]*"/"digest":"md5:abc"/' "$T/photos.json" > "$T/photos-odd.json"
eq "a digest that is not sha256 is not passed on" "$(STUB_JSON="$T/photos-odd.json" resolve_github "$PB_REPO" "$PB_ASSET")" "https://x/Photos-Backup-0.5.0-macOS-arm64.dmg"

echo "================ 7. Photos Backup is \"trust\": \"github-digest\", and root picks the asset the fetch picked"
# The release is ad-hoc signed (no team to check), so the digest is its only
# authentication (2026-12-05): installer-trust.sh asks the API again as root.
eq "the entry declares github-digest" "$(jq -r '.apps["PhotosBackup.dmg"].trust // empty' "${PB_FILE:-/dev/null}")" "github-digest"
cat > "$T/bin/root-curl" <<EOF2
#!/bin/sh
cat "$T/photos.json"
EOF2
chmod +x "$T/bin/root-curl"
manifest_field() { jq -r --arg d "$1" "(.apps[\$d] | $2) // empty" "$PB_FILE" 2>/dev/null; }
eval "$(/usr/bin/sed -E -n '/^GH_REPO_RE=/p; /^trust_github_digest\(\) \{/,/^\}/p' "$W/scripts/lib/installer-trust.sh")"
eq "root's digest is the fetch's digest" "$(IT_CURL="$T/bin/root-curl" trust_github_digest PhotosBackup.dmg)" "88772fab950ef378640fdf9c41641239331106ce5a8e755a0ffb663faec3bdea"
grep -q 'trust.)" = github-digest' "$W/scripts/fetch-installers.sh" \
  && ok "the fetch refuses a github-digest asset with no digest" || bad "the fetch refuses a github-digest asset with no digest"

echo
echo "cloud-fetch (github-resolver): $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
