#!/usr/bin/env bash
# artifact-url and artifacts-reconcile under signed links, against a scratch
# artifacts root with real Drive-id xattrs. The viewer URL and the keys come
# through the DRIVE_VIEWER_* overrides; SECRETS_ENC and AGE_KEY_FILE point at
# files that do not exist, so the real secrets are never decrypted.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
# shellcheck source=../../scripts/lib/viewer-sign.sh
. "$W/scripts/lib/viewer-sign.sh"

URL='https://script.google.com/macros/s/AKfycbTEST/exec'
K="$(printf 'q%.0s' $(seq 1 64))"; O="$(printf 'o%.0s' $(seq 1 48))"
export HOME="$T/home"; mkdir -p "$HOME/.local/bin"
export SECRETS_ENC="$T/none.env.age" AGE_KEY_FILE="$T/none-identity.txt"
A="$T/My Drive/[01] Personal/[09] Artifacts & Reports"; mkdir -p "$A"
# paths.env is sourced by the shell, so the path is single-quoted as the
# rendered one is.
printf "SC_ARTIFACTS_DIR='%s'\nSC_DRIVE_ACCOUNT=owner@example.com\nSC_ARTIFACTS_LAYOUT=flat\n" "$A" > "$T/paths.env"
export SC_PATHS_ENV="$T/paths.env" DRIVE_VIEWER_URL="$URL"
unset DRIVE_VIEWER_SIGNING_KEY_OVERRIDE DRIVE_VIEWER_OWNER_KEY_OVERRIDE
AU="$W/scripts/artifact-url.sh"
printf '<html></html>\n' > "$A/Audit (2026-09-27).html"
/usr/bin/xattr -w 'com.google.drivefs.item-id#S' 1auditaaaaaaaaaaaaaaaaaaaaaaaaaaa "$A/Audit (2026-09-27).html"
printf '<html></html>\n' > "$A/Fresh (2026-09-27).html"
printf '# n\n' > "$A/Notes (2026-09-27).md"
/usr/bin/xattr -w 'com.google.drivefs.item-id#S' 1notesaaaaaaaaaaaaaaaaaaaaaaaaaaa "$A/Notes (2026-09-27).md"

echo "================ no signing key: the ?path= links, as before ================"
out="$(bash "$AU" 'Audit (2026-09-27).html' 2>/dev/null)"; rc=$?
is "a ?path= link" "$rc:$out" "0:$URL?path=Audit%20%282026-09-27%29.html"
out="$(bash "$AU" 2>&1)"
case "$out" in *"index: $URL"*"all pages: $URL?view=all"*) ok "the bare listing names the index and the picker" ;; *) bad "bare: $out" ;; esac

echo "================ with a signing key: signed ?id= links ================"
export DRIVE_VIEWER_SIGNING_KEY_OVERRIDE="$K"
out="$(bash "$AU" 'Audit (2026-09-27).html' 2>/dev/null)"; rc=$?
is "the signed link, from the file's Drive id" "$rc:$out" "0:$(viewer_signed_url "$URL" "$K" 1auditaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
out="$(bash "$AU" "$A/Audit (2026-09-27).html" 2>/dev/null)"
is "... by absolute path too" "$out" "$(viewer_signed_url "$URL" "$K" 1auditaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
out="$(bash "$AU" 'Fresh (2026-09-27).html' 2>"$T/err")"; rc=$?
is "a page with no Drive id yet: exit 3, nothing on stdout" "$rc:$out" "3:"
case "$(cat "$T/err")" in *"no Drive id yet"*) ok "... and says why on stderr" ;; *) bad "stderr: $(cat "$T/err")" ;; esac
out="$(bash "$AU" 'Notes (2026-09-27).md' 2>/dev/null)"; rc=$?
is "a Markdown artifact: exit 4, nothing on stdout" "$rc:$out" "4:"
out="$(bash "$AU" 2>&1)"
case "$out" in *"artifact-url --picker"*) ok "the bare listing sends the picker to --picker" ;; *) bad "bare signed: $out" ;; esac
case "$out" in *"?view=all"*) bad "the bare listing printed a picker URL" ;; *) ok "... and prints no picker URL itself" ;; esac
case "$out" in *"(no Drive id yet)"*"(not served by the signed viewer)"*|*"(not served by the signed viewer)"*"(no Drive id yet)"*) ok "... and lists the unlinkable ones as such" ;; *) bad "bare list: $out" ;; esac
case "$out" in *"$K"*) bad "the signing key was printed" ;; *) ok "the signing key is never printed" ;; esac

echo "================ --picker ================"
out="$(bash "$AU" --picker 2>/dev/null)"
is "without an owner key: the plain picker URL" "$out" "$URL?view=all"
before="$(/bin/date +%s)"
out="$(DRIVE_VIEWER_OWNER_KEY_OVERRIDE="$O" bash "$AU" --picker 2>/dev/null)"
case "$out" in *"$O"*) bad "the picker URL carries the raw owner key" ;; *) ok "the picker URL never carries the owner key itself" ;; esac
tok="${out#"$URL?view=all&t="}"
exp="${tok%%.*}"
if [[ "$tok" =~ ^[0-9]{10}\.[A-Za-z0-9_-]{22}$ ]] && [ $((exp - before)) -ge 43190 ] && [ $((exp - before)) -le 43210 ]; then
  ok "it carries a token that expires in 12 h"
else
  bad "token: $out"
fi
is "... the viewer's own token, over pk1:<expiry>" "$tok" "$(viewer_owner_token "$O" "$exp")"
out="$(DRIVE_VIEWER_OWNER_KEY_OVERRIDE="$O" bash "$AU" --picker 2 2>/dev/null)"; exp="${out#"$URL?view=all&t="}"; exp="${exp%%.*}"
[ $((exp - $(/bin/date +%s))) -le 7200 ] && [ $((exp - $(/bin/date +%s))) -ge 7190 ] && ok "--picker 2: two hours" || bad "--picker 2: $out"
DRIVE_VIEWER_OWNER_KEY_OVERRIDE="$O" bash "$AU" --picker 169 >/dev/null 2>&1; is "--picker past seven days is refused" "$?" 2
out="$(DRIVE_VIEWER_OWNER_KEY_OVERRIDE="$O" bash "$AU" 'Audit (2026-09-27).html' 2>&1)"
case "$out" in *"$O"*) bad "an artifact link carried the owner key" ;; *) ok "an artifact link never carries the owner key" ;; esac

echo "================ artifacts-reconcile: one unlinkable file does not stop the rest ================"
# artifacts-reconcile finds artifact-url on PATH: the script under test, by
# name (a wrapper, since the repo copy is not executable until deployed).
printf '#!/bin/sh\nexec bash "%s" "$@"\n' "$AU" > "$HOME/.local/bin/artifact-url"
chmod +x "$HOME/.local/bin/artifact-url"
printf '<html></html>\n' > "$A/Later (2026-09-28).html"
/usr/bin/xattr -w 'com.google.drivefs.item-id#S' 1lateraaaaaaaaaaaaaaaaaaaaaaaaaaa "$A/Later (2026-09-28).html"
out="$(PATH="$HOME/.local/bin:$PATH" bash "$W/scripts/artifacts-reconcile.sh" --apply --root "$A" 2>&1)"
is "the page with an id is linked" "$(cat "$A/Audit (2026-09-27).txt" 2>/dev/null)" "$(viewer_signed_url "$URL" "$K" 1auditaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
is "... and so is the one sorted after the unsynced and the Markdown ones" "$(cat "$A/Later (2026-09-28).txt" 2>/dev/null)" "$(viewer_signed_url "$URL" "$K" 1lateraaaaaaaaaaaaaaaaaaaaaaaaaaa)"
[ "$(/usr/bin/stat -f %Lp "$A/Later (2026-09-28).txt")" = 600 ] \
  && ok "reconcile writes signed sidecars with mode 0600" || bad "reconcile sidecar mode"
[ ! -e "$A/Fresh (2026-09-27).txt" ] && [ ! -e "$A/Notes (2026-09-27).txt" ] && ok "no sidecar for the unsynced page or the Markdown one" || bad "an unlinkable file got a sidecar"
case "$out" in *"2 waiting on a Drive id or not a page"*) ok "the summary counts the two that wait" ;; *) bad "reconcile summary: $out" ;; esac
case "$out" in *"not in secrets"*) bad "a per-file wait was read as a missing viewer" ;; *) ok "a per-file wait is not read as a missing viewer" ;; esac

echo "================ artifacts-reconcile: collisions are exclusive ================"
collision_name='Reconcile Collision (2026-09-27)'
mkdir -p "$A/old-output"
printf '<html><title>Reconcile Collision</title><body>new</body></html>\n' > "$A/old-output/page.html"
touch -t 202609270000 "$A/old-output/page.html"
printf 'keep existing artifact\n' > "$A/$collision_name.html"
printf 'keep existing sidecar\n' > "$A/$collision_name (2).txt"
printf 'https://previous.invalid/source\n' > "$A/old-output/page.html.url.txt"
out="$(PATH="$HOME/.local/bin:$PATH" bash "$W/scripts/artifacts-reconcile.sh" --apply --root "$A" 2>&1)"
[ "$(cat "$A/$collision_name.html")" = 'keep existing artifact' ] \
  && [ -f "$A/$collision_name (2).html" ] \
  && ok "a name collision gets a numbered artifact without replacement" \
  || bad "artifact collision handling"
[ "$(cat "$A/$collision_name (2).txt")" = 'keep existing sidecar' ] \
  && [ "$(cat "$A/$collision_name (2) (2).txt")" = 'https://previous.invalid/source' ] \
  && [ "$(/usr/bin/stat -f %Lp "$A/$collision_name (2) (2).txt")" = 600 ] \
  && ok "sidecar collision is preserved and the moved link is private" \
  || bad "sidecar collision handling"
[ ! -e "$A/old-output/page.html" ] && [ ! -e "$A/old-output/page.html.url.txt" ] \
  && ok "verified originals are removed after exclusive copies" \
  || bad "reconcile left an unexpected source file"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
