#!/usr/bin/env bash
#
# The offline suite for an Apple ID session that expired while its password
# stayed in the keychain (2026-11-04).
#
#   bash test/xcode-2fa/run-all.sh
#
# The failure it pins: a nix-switch's unattended xcodes download re-signed in
# with the stored password, Apple sent a two-factor code to the owner's
# devices, xcodes read "nothing" from /dev/null twice ("The code that was
# entered is incorrect") and failed -- and because a credential was stored,
# xcode-signin stayed silent, so no prompt ever asked for the code.
#
# Everything is a stand-in: a stub `xcodes` (XCODES_BIN) that prints what
# xcodes 2.0.3 printed that night, a stub `security` first on PATH for
# "is a credential stored", a local copy of the xcodereleases feed
# (XCODE_RELEASES_FILE), a scratch HOME, cache and APPS_ROOT. No network, no
# keychain, nothing downloaded, nothing written outside the scratch tree.
# xcode-signin.sh still READS the real /Applications/Xcode.app for its status
# lines (it has no APPS_ROOT); no assertion depends on what it finds there.
# Exits non-zero on a failure.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
REPO="$PWD"

BASH4=""
for b in /run/current-system/sw/bin/bash "/etc/profiles/per-user/${USER:-$(id -un)}/bin/bash" \
         /nix/var/nix/profiles/default/bin/bash; do
  [ -x "$b" ] && { BASH4="$b"; break; }
done
[ -n "$BASH4" ] || { echo "SKIP: no bash 4+ (fetch-installers.sh needs one)"; exit 0; }

SCR="$(mktemp -d "${TMPDIR:-/tmp}/xcode-2fa.XXXXXX")"
trap 'rm -rf "$SCR"' EXIT
mkdir -p "$SCR/home" "$SCR/cache" "$SCR/bin" "$SCR/apps" "$SCR/manifest"
DEST="common/Xcode_27_beta.xip"
MARK_2FA="$SCR/home/.cache/system-config/xcode-session.2fa"
MARK_MISSING="$SCR/home/.cache/system-config/xcode-session.missing"

# The real entry, alone, so the run exercises the curated fields and never
# merges app-sources.custom.json (none exists beside the scratch copy).
jq --arg d "$DEST" '{apps: {($d): .apps[$d]}}' "$REPO/app-sources.json" > "$SCR/manifest/app-sources.json"
jq -e --arg d "$DEST" '.apps[$d].resolver == "xcodes"' "$SCR/manifest/app-sources.json" >/dev/null \
  || { echo "FAIL: $DEST is not an xcodes entry in app-sources.json"; exit 1; }

cat > "$SCR/releases.json" <<'JSON'
[{"name": "Xcode", "version": {"number": "99.0", "build": "99Z999",
  "release": {"beta": 1}}}]
JSON

cat > "$SCR/bin/security" <<EOF
#!/bin/sh
[ -f "$SCR/stored" ] && exit 0
exit 44
EOF

# The stub xcodes: MODE=2fa replays the 2026-11-04 output, net a network
# failure, ok writes a (too small, so later rejected) xip and succeeds.
cat > "$SCR/bin/xcodes" <<EOF
#!/bin/sh
echo call >> "$SCR/xcodes.calls"
dir=""
while [ "\$#" -gt 0 ]; do [ "\$1" = --directory ] && dir="\$2"; shift; done
case "\$(cat "$SCR/mode")" in
  2fa)
    echo "Two-factor authentication is enabled for this account."
    echo 'Enter "sms" without quotes to exit this prompt and choose a phone number to send an SMS security code to.'
    printf 'Enter the 6 digit code from one of your trusted devices:'
    echo "The code that was entered is incorrect."
    echo "The code that was entered is incorrect."
    exit 1 ;;
  net) echo "Error: The network connection was lost." >&2; exit 1 ;;
  ok)  printf 'not a real xip' > "\$dir/Xcode_99.0_beta.xip"; exit 0 ;;
esac
exit 3
EOF
chmod +x "$SCR/bin/security" "$SCR/bin/xcodes"

# sc_seed_path puts the Nix profiles AHEAD of this PATH, so the stub only
# answers while none of them ships a `security`; otherwise the real keychain
# would be asked (read-only, but no longer a test).
for d in /run/current-system/sw/bin /nix/var/nix/profiles/system/sw/bin \
         "/etc/profiles/per-user/${USER:-$(id -un)}/bin" /nix/var/nix/profiles/default/bin \
         "$HOME/.nix-profile/bin" "$HOME/.local/bin"; do
  [ -x "$d/security" ] && { echo "FAIL: $d/security would shadow the stub"; exit 1; }
done

fails=0; passes=0
ok()   { passes=$((passes + 1)); printf '  ok    %s\n' "$1"; }
fail() { fails=$((fails + 1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && sed 's/^/        /' "$2"; }
calls() { [ -f "$SCR/xcodes.calls" ] && wc -l < "$SCR/xcodes.calls" | tr -d ' ' || echo 0; }
reset() { rm -f "$SCR/xcodes.calls" "$MARK_2FA" "$MARK_MISSING"; rm -rf "$SCR/apps/Xcode.app"; }

fetch() {   # fetch <out-file> [ENV=VAL...]
  local out="$1"; shift
  env HOME="$SCR/home" PATH="$SCR/bin:$PATH" APPS_ROOT="$SCR/apps" \
    XCODES_BIN="$SCR/bin/xcodes" XCODE_RELEASES_FILE="$SCR/releases.json" "$@" \
    "$BASH4" "$REPO/scripts/fetch-installers.sh" ${FETCH_FLAGS:-} --no-manual --host testhost --only "$DEST" \
    "$SCR/manifest/app-sources.json" "$SCR/cache" > "$out" 2>&1 < /dev/null
}
fetch_dry() { FETCH_FLAGS=--dry-run fetch "$@"; }

signin() {   # signin <out-file> <mode flag>
  env HOME="$SCR/home" PATH="$SCR/bin:$PATH" XCODES_BIN="$SCR/bin/xcodes" \
    "$BASH4" "$REPO/scripts/xcode-signin.sh" "$2" "$SCR/manifest/app-sources.json" "$SCR/cache" \
    > "$1" 2>&1 < /dev/null
}

echo "1. stored credential, Apple asks for a code"
reset; : > "$SCR/stored"; echo 2fa > "$SCR/mode"
fetch "$SCR/o1"; rc=$?
[ "$rc" -ne 0 ] && ok "the fetch fails" || fail "the fetch exited 0" "$SCR/o1"
[ -f "$MARK_2FA" ] && ok "the two-factor marker is written" || fail "no two-factor marker" "$SCR/o1"
[ ! -f "$MARK_MISSING" ] && ok "no 'no session' marker (a credential IS stored)" || fail "the missing-session marker was written"
grep -q "Apple asked for a two-factor code" "$SCR/o1" && ok "the error names the two-factor code" || fail "the error does not name it" "$SCR/o1"
grep -q "enter the code Apple shows" "$SCR/o1" && ok "the closing hint is the two-factor one" || fail "the closing hint is the generic one" "$SCR/o1"
[ "$(calls)" = 1 ] && ok "xcodes ran once" || fail "xcodes ran $(calls) times"

echo "2. the next unattended run leaves Apple alone"
fetch "$SCR/o2"; rc=$?
[ "$rc" -ne 0 ] && ok "the fetch still fails" || fail "the fetch exited 0" "$SCR/o2"
[ "$(calls)" = 1 ] && ok "xcodes was NOT run again (no new code sent)" || fail "xcodes ran again: $(calls) calls" "$SCR/o2"
grep -q "not trying until then" "$SCR/o2" && ok "it says why it skipped" || fail "no reason printed" "$SCR/o2"

echo "3. xcode-signin sees it despite the stored credential"
signin "$SCR/o3" --check; rc=$?
[ "$rc" -eq 1 ] && ok "--check exits 1 (a sign-in is the fix)" || fail "--check exited $rc" "$SCR/o3"
grep -q "two-factor code" "$SCR/o3" && ok "--check names the two-factor code" || fail "--check is silent about it" "$SCR/o3"
if { exec 9<>/dev/tty; } 2>/dev/null; then
  exec 9>&-
  echo "  skip  --activation (this shell has a terminal, and the prompt would wait for it)"
else
  signin "$SCR/o3a" --activation; rc=$?
  [ "$rc" -eq 0 ] && ok "--activation exits 0" || fail "--activation exited $rc" "$SCR/o3a"
  grep -q "wants a two-factor code" "$SCR/o3a" && ok "--activation offers the sign-in (no longer silent)" \
    || fail "--activation stayed silent" "$SCR/o3a"
fi

echo "4. the interactive sign-in clears it"
echo ok > "$SCR/mode"
fetch "$SCR/o4" XCODES_INTERACTIVE=1
[ "$(calls)" = 2 ] && ok "xcodes ran (interactive is not skipped)" || fail "xcodes calls: $(calls)" "$SCR/o4"
[ ! -f "$MARK_2FA" ] && ok "the marker is gone after a successful download" || fail "the marker survived" "$SCR/o4"

echo "5. no download wanted, no sign-in asked for"
reset; : > "$SCR/stored"; mkdir -p "$SCR/home/.cache/system-config"; : > "$MARK_2FA"
mkdir -p "$SCR/apps/Xcode.app/Contents"
/usr/libexec/PlistBuddy -c 'Add :ProductBuildVersion string 99Z999' "$SCR/apps/Xcode.app/Contents/version.plist" >/dev/null
fetch "$SCR/o5"
grep -q "installed and current (Xcode.app build 99Z999)" "$SCR/o5" && ok "the current Xcode is recognised" || fail "not recognised" "$SCR/o5"
[ ! -f "$MARK_2FA" ] && ok "the moot marker is cleared" || fail "the marker survived a current Xcode" "$SCR/o5"
[ "$(calls)" = 0 ] && ok "xcodes never ran" || fail "xcodes ran $(calls) times"

echo "6. a network failure is not a two-factor prompt"
reset; : > "$SCR/stored"; echo net > "$SCR/mode"
fetch "$SCR/o6"
[ ! -f "$MARK_2FA" ] && ok "no two-factor marker" || fail "a network error wrote the marker" "$SCR/o6"
grep -q "xcodes download failed (an expired Apple ID session, or the network)" "$SCR/o6" \
  && ok "the generic error is kept" || fail "wrong error" "$SCR/o6"

echo "7. no stored credential still fails fast, before xcodes"
reset; rm -f "$SCR/stored"; echo 2fa > "$SCR/mode"
fetch "$SCR/o7"
[ "$(calls)" = 0 ] && ok "xcodes never ran" || fail "xcodes ran $(calls) times" "$SCR/o7"
[ -f "$MARK_MISSING" ] && ok "the missing-session marker is written" || fail "no missing-session marker" "$SCR/o7"

echo "8. a dry run predicts the skip and leaves the marker alone"
reset; : > "$SCR/stored"; echo 2fa > "$SCR/mode"
mkdir -p "$SCR/home/.cache/system-config"; : > "$MARK_2FA"
fetch_dry "$SCR/o8"
grep -q "would skip: Apple wants a two-factor code" "$SCR/o8" && ok "the dry run says it would skip" || fail "the dry run predicts a download" "$SCR/o8"
[ -f "$MARK_2FA" ] && ok "the marker survives the dry run" || fail "the dry run removed the marker"
mkdir -p "$SCR/apps/Xcode.app/Contents"
/usr/libexec/PlistBuddy -c 'Add :ProductBuildVersion string 99Z999' "$SCR/apps/Xcode.app/Contents/version.plist" >/dev/null
fetch_dry "$SCR/o8b"
[ -f "$MARK_2FA" ] && ok "a dry run over a current Xcode keeps the marker too" || fail "the dry run cleared a moot marker" "$SCR/o8b"
[ "$(calls)" = 0 ] && ok "xcodes never ran in a dry run" || fail "xcodes ran $(calls) times"

echo "9. a week-old marker lets one attempt through"
reset; : > "$SCR/stored"; echo 2fa > "$SCR/mode"
mkdir -p "$SCR/home/.cache/system-config"; : > "$MARK_2FA"
touch -t "$(date -v-8d +%Y%m%d%H%M)" "$MARK_2FA"
fetch "$SCR/o9"
[ "$(calls)" = 1 ] && ok "xcodes ran once" || fail "xcodes calls: $(calls)" "$SCR/o9"
grep -q "over a week old" "$SCR/o9" && ok "it says why it retried" || fail "no retry note" "$SCR/o9"
age=$(( $(date +%s) - $(/usr/bin/stat -f %m "$MARK_2FA" 2>/dev/null || echo 0) ))
[ "$age" -lt 60 ] && ok "Apple asked again, so the marker is fresh" || fail "the marker was not renewed (age ${age}s)" "$SCR/o9"
fetch "$SCR/o9b"
[ "$(calls)" = 1 ] && ok "and the next run holds back again" || fail "xcodes calls: $(calls)" "$SCR/o9b"

echo
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
