#!/usr/bin/env bash
# html-sidecars against a scratch tree whose Drive ids are REAL extended
# attributes (`xattr -w com.google.drivefs.item-id#S`, the name Drive for
# desktop stamps), so the script reads them exactly as it reads the mount's.
# Everything it could touch is redirected: paths.env (SC_PATHS_ENV), HOME
# (log and manifest), the viewer's deploy stamps (DRIVE_VIEWER_STAMP_DIR) and
# the viewer URL (DRIVE_VIEWER_URL), so no secret is decrypted and no cloud
# path is read or written.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/html-sidecars.sh"
T="$(mktemp -d)"; trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

URL='https://script.google.com/macros/s/AKfycbTEST_abc-123/exec'
export SC_PATHS_ENV="$T/paths.env"; : > "$SC_PATHS_ENV"
export HOME="$T/home"; mkdir -p "$HOME"
export DRIVE_VIEWER_STAMP_DIR="$T/stamps"
export HTML_SIDECARS_ACCOUNT='owner@example.com'
export DRIVE_VIEWER_URL="$URL"
# SC_MY_DRIVE too: "--root" with no value falls back to it, and a caller
# that exports it would point a dry run at the real Drive.
unset HTML_SIDECARS_ALLOW_SHARED_VIEWER HTML_SIDECARS_STATE_DIR DRIVE_VIEWER_SIGNING_KEY_OVERRIDE SC_MY_DRIVE
# Never the real secrets: a signing key comes only from the override below.
export SECRETS_ENC="$T/no-secrets.env.age" AGE_KEY_FILE="$T/no-identity.txt"

R="$T/My Drive"
page() {   # page <relpath> [<id>|-]  -- a page, with a Drive id unless "-"
  mkdir -p "$(dirname "$R/$1")"
  printf '<html><title>x</title></html>\n' > "$R/$1"
  [ "${2:-}" = - ] || /usr/bin/xattr -w 'com.google.drivefs.item-id#S' "${2:-1$(printf '%s' "$1" | /sbin/md5 -q | cut -c1-31)}" "$R/$1"
}
txt_count() { /usr/bin/find "$R" -name '*.txt' | wc -l | tr -d ' '; }

# Two pages that should get a sidecar, with the awkward names real ones have.
page '[01] Personal/[07] Customisations/page one.html' 1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
page '[01] Personal/[05] Media & Chats/Report & Co [draft].HTM' 1bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
# Sidecars already there, in both shapes, and a real text file sharing a stem.
page '[02] Work/has sidecar.html'; printf '%s?path=has%%20sidecar.html\n' "$URL" > "$R/[02] Work/has sidecar.txt"
page '[02] Work/old shape.html';   printf '%s?path=x\n' "$URL" > "$R/[02] Work/old shape.html.url.txt"
page '[02] Work/notes.html';       printf 'my own notes, not a link\n' > "$R/[02] Work/notes.txt"
# Not synced yet, and an id that is not one.
page '[03] Reference Docs/unsynced.html' -
page '[03] Reference Docs/bad id.html' '../../etc/passwd'
# Everywhere it must never write.
for p in '[99] Archive/[06] Misc/a.html' '[05] Backups/testhost/2026-09-20/b.html' \
         '[01] Personal/[10] Claude Hive/memory/c.html' '[01] Personal/[08] Claude Conversations/d.html' \
         '[01] Personal/[09] Artifacts & Reports/e.html' '[01] Personal/[06] Plans/master-plan.html' \
         '[01] Personal/[06] Plans/.publish/master-plan.html' 'Plans/old-master-plan.html' \
         '[01] Personal/[05] Media & Chats/Messages Backup/export/chat.html' \
         'Downloads/f.html' 'Desktop/g.html' 'Google Meet/h.html' \
         '[02] Work/Tool.app/Contents/Resources/help.html' '[02] Work/proj/node_modules/pkg/readme.html' \
         '[02] Work/proj/__pycache__/x.html' '[02] Work/.hidden/h.html' '[02] Work/.dotfile.html' \
         '[05] Backups/icloud-photos/p.html' \
         '[01] Personal/[10] Hive/skills-export/synced/abc/skill-creator/eval-viewer/viewer.html'; do
  page "$p"
done
before="$(txt_count)"

echo "================ the gate ================"
out="$(bash "$S" --apply --root "$R" 2>&1)"
is "no deploy stamp: --apply writes nothing" "$(txt_count)" "$before"
case "$out" in *"neither recorded owner-only nor proved to sign (access: unrecorded, signing: unrecorded)"*) ok "... and says why" ;; *) bad "no gate message: $out" ;; esac
out="$(bash "$S" --apply --quiet --root "$R" 2>&1)"
is "... and a switch (--quiet) prints nothing about it" "$out" ""
mkdir -p "$DRIVE_VIEWER_STAMP_DIR"; echo ANYONE_ANONYMOUS > "$DRIVE_VIEWER_STAMP_DIR/personal.access"
bash "$S" --apply --quiet --root "$R" >/dev/null 2>&1
is "an 'anyone' deployment: nothing written" "$(txt_count)" "$before"
echo MYSELF > "$DRIVE_VIEWER_STAMP_DIR/work.access"
bash "$S" --apply --quiet --root "$R" >/dev/null 2>&1
is "the OTHER account's owner-only stamp does not open this one" "$(txt_count)" "$before"

echo "================ the dry run ================"
echo MYSELF > "$DRIVE_VIEWER_STAMP_DIR/personal.access"
out="$(bash "$S" --root "$R" 2>&1)"
is "a dry run writes nothing" "$(txt_count)" "$before"
is "it lists exactly the two pages that need one" "$(printf '%s\n' "$out" | grep -c '\[dry\]')" 2
case "$out" in *", 2 not synced yet"*) ok "the unsynced and the bad id are counted, not written" ;; *) bad "counts: $(printf '%s\n' "$out" | tail -1)" ;; esac

echo "================ --apply, owner-only ================"
out="$(bash "$S" --apply --quiet --root "$R" 2>&1)"
is "two sidecars written" "$(txt_count)" "$((before + 2))"
is "the first holds the ?id= link" "$(cat "$R/[01] Personal/[07] Customisations/page one.txt")" "$URL?id=1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
is "an .HTM with brackets and an ampersand gets '<stem>.txt'" "$(cat "$R/[01] Personal/[05] Media & Chats/Report & Co [draft].txt")" "$URL?id=1bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
is "a real .txt sharing the stem is untouched" "$(cat "$R/[02] Work/notes.txt")" "my own notes, not a link"
is "an existing sidecar is untouched" "$(cat "$R/[02] Work/has sidecar.txt")" "$URL?path=has%20sidecar.html"
[ ! -e "$R/[02] Work/old shape.txt" ] && ok "the old <file>.url.txt shape counts as a sidecar" || bad "wrote beside an old-shape sidecar"
[ ! -e "$R/[03] Reference Docs/unsynced.txt" ] && [ ! -e "$R/[03] Reference Docs/bad id.txt" ] \
  && ok "no id, or an id that is not one: no sidecar" || bad "wrote a sidecar without a usable id"
case "$out" in *"2 sidecar(s) written"*) ok "a switch prints the one summary line" ;; *) bad "quiet output: $out" ;; esac
is "no temp file is left behind" "$(/usr/bin/find "$R" -name '.html-sidecars.*' | wc -l | tr -d ' ')" 0
is "the manifest records both" "$(wc -l < "$HOME/.local/state/system-config/html-sidecars/written.tsv" | tr -d ' ')" 2
case "$(cat "$HOME/.cache/system-config/html-sidecars.log")" in *"$URL"*) bad "the log holds the viewer URL" ;; *) ok "the log never holds the viewer URL" ;; esac

echo "================ where it never writes ================"
n=0
while IFS= read -r f; do n=$((n + 1)); bad "wrote into a skipped tree: ${f#"$R"/}"; done < <(
  /usr/bin/find "$R" -name '*.txt' | grep -E '/(\[99\] Archive|\[05\] Backups|\[10\] Claude Hive|\[08\] Claude Conversations|\[09\] Artifacts & Reports|\[06\] Plans|Plans|Messages Backup|Downloads|Desktop|Google Meet|Tool\.app|node_modules|__pycache__|\.hidden|\[10\] Hive)/')
[ "$n" -eq 0 ] && ok "nothing in any of the skipped places"
[ ! -e "$R/[02] Work/.dotfile.txt" ] && ok "a hidden page gets none" || bad "a hidden page got a sidecar"

echo "================ idempotence ================"
out="$(bash "$S" --apply --quiet --root "$R" 2>&1)"
is "a second switch prints nothing" "$out" ""
is "... and writes nothing" "$(txt_count)" "$((before + 2))"
page '[01] Personal/[07] Customisations/new page.html' 1ccccccccccccccccccccccccccccccccc
bash "$S" --apply --quiet --root "$R" >/dev/null 2>&1
is "a page added later gets its sidecar on the next run" "$(cat "$R/[01] Personal/[07] Customisations/new page.txt")" "$URL?id=1ccccccccccccccccccccccccccccccccc"

echo "================ a bad viewer URL ================"
page '[01] Personal/[07] Customisations/fourth.html' 1ddddddddddddddddddddddddddddddddd
out="$(DRIVE_VIEWER_URL='https://evil.example/macros/s/x/exec' bash "$S" --apply --root "$R" 2>&1)"
[ ! -e "$R/[01] Personal/[07] Customisations/fourth.txt" ] && ok "a URL that is not a web app's is never written" || bad "wrote a foreign URL"
case "$out" in *evil.example*) bad "the summary echoes the URL" ;; *"FAILED (no usable viewer URL: DRIVE_VIEWER_URL_PERSONAL"*) ok "the failure names the secret, not its value" ;; *) bad "summary: $(printf '%s\n' "$out" | tail -1)" ;; esac
out="$(DRIVE_VIEWER_URL='https://script.google.com/a/macros/example.com/s/AKfyc_Z-9/exec' bash "$S" --apply --quiet --root "$R" 2>&1)"
is "the Workspace /a/macros/<domain>/ form is accepted" "$(cat "$R/[01] Personal/[07] Customisations/fourth.txt" 2>/dev/null)" 'https://script.google.com/a/macros/example.com/s/AKfyc_Z-9/exec?id=1ddddddddddddddddddddddddddddddddd'

echo "================ the other account, and the override ================"
page '[01] Work/[05] App Accessibility/report.html' 1eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
rm -f "$DRIVE_VIEWER_STAMP_DIR/work.access"
out="$(SC_WORK_ACCOUNT='someone@corp.example' HTML_SIDECARS_ACCOUNT='someone@corp.example' bash "$S" --apply --root "$R" 2>&1)"
case "$out" in *"work account"*"neither recorded owner-only"*) ok "the declared work account is judged by the WORK stamp" ;; *) bad "work gate: $out" ;; esac
[ ! -e "$R/[01] Work/[05] App Accessibility/report.txt" ] && ok "... and writes nothing without it" || bad "work wrote without its stamp"
# The kind is the declaration's, not a domain's: another address at the same
# company is not the work account.
out="$(SC_WORK_ACCOUNT='someone@corp.example' HTML_SIDECARS_ACCOUNT='other@corp.example' bash "$S" --apply --root "$R" 2>&1)"
case "$out" in
  *"work account"*) bad "an undeclared address was judged as the work account: $out" ;;
  *"personal account other@corp.example"*) ok "an address that is not the declared one is judged as a personal account" ;;
  *) bad "the run did not say which account it judged: $out" ;;
esac
rm -f "$R/[01] Work/[05] App Accessibility/report.txt"
SC_WORK_ACCOUNT='someone@corp.example' HTML_SIDECARS_ACCOUNT='someone@corp.example' HTML_SIDECARS_ALLOW_SHARED_VIEWER=1 bash "$S" --apply --quiet --root "$R" >/dev/null 2>&1
[ -e "$R/[01] Work/[05] App Accessibility/report.txt" ] && ok "HTML_SIDECARS_ALLOW_SHARED_VIEWER=1 opens the gate for one run" || bad "the override did not open the gate"

echo "================ --undo ================"
printf 'my own edit\n' > "$R/[01] Personal/[07] Customisations/new page.txt"
out="$(bash "$S" --undo 2>&1)"
[ -e "$R/[01] Personal/[07] Customisations/page one.txt" ] && ok "--undo alone is a dry run" || bad "--undo without --apply removed something"
out="$(bash "$S" --undo --apply 2>&1)"
[ ! -e "$R/[01] Personal/[07] Customisations/page one.txt" ] && [ ! -e "$R/[01] Personal/[05] Media & Chats/Report & Co [draft].txt" ] \
  && ok "--undo --apply removes the sidecars it wrote" || bad "--undo --apply left a sidecar it wrote"
is "... but keeps one edited since, and says so" "$(cat "$R/[01] Personal/[07] Customisations/new page.txt")" "my own edit"
case "$out" in *"edited and kept"*) ok "... in its summary" ;; *) bad "undo summary: $out" ;; esac
is "... and never touches a .txt it did not write" "$(cat "$R/[02] Work/notes.txt")" "my own notes, not a link"
is "the manifest keeps only what is still there to undo" "$(cut -f2 "$HOME/.local/state/system-config/html-sidecars/written.tsv" | sed "s#^$R/##" | sort | tr '\n' '|')" "[01] Personal/[07] Customisations/new page.txt|"

echo "================ a stale temp, and a trailing --root ================"
printf 'half\n' > "$R/[01] Personal/.html-sidecars.99999.tmp"
/usr/bin/touch -t 202609010000 "$R/[01] Personal/.html-sidecars.99999.tmp"
bash "$S" --apply --quiet --root "$R" >/dev/null 2>&1
[ ! -e "$R/[01] Personal/.html-sidecars.99999.tmp" ] && ok "a temp a killed run left is swept" || bad "a stale temp survived"
out="$( (bash "$S" --root & p=$!; sleep 3; if kill -0 "$p" 2>/dev/null; then kill "$p"; echo HUNG; fi; wait "$p" 2>/dev/null) 2>&1)"
case "$out" in *HUNG*) bad "--root with no value spins" ;; *) ok "--root with no value returns" ;; esac

echo "================ an unmounted root ================"
out="$(bash "$S" --apply --quiet --root "$T/not mounted" 2>&1)"; rc=$?
is "one line" "$out" "html-sidecars: $T/not mounted is not mounted -- skipped"
is "exit 0" "$rc" 0

echo "================ a page whose folder cannot be written ================"
# BUG, 2026-12-01: skills-export under the old "[10] Hive" is an rsync of
# flake-owned /nix/store files, so its folders are dr-xr-xr-x. The sidecar's
# temp file could not be created there, the page counted as FAILED, and every
# switch for ever printed "1 FAILED (could not write the file)" and nothing
# said which page. It is its own state now, named once, and never FAILED.
save_R="$R"; R="$T/ro/My Drive"
export HTML_SIDECARS_STATE_DIR="$T/ro-state"
page '[01] Personal/[07] Customisations/open.html' 1openaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
page '[01] Personal/[07] Customisations/locked/locked page.html' 1lockedaaaaaaaaaaaaaaaaaaaaaaaaaaaa
chmod 555 "$R/[01] Personal/[07] Customisations/locked"
out="$(bash "$S" --apply --quiet --root "$R" 2>&1)"
[ -e "$R/[01] Personal/[07] Customisations/open.txt" ] && ok "the writable page still gets its sidecar" || bad "no sidecar beside the writable page"
case "$out" in *FAILED*) bad "a read-only folder is reported as FAILED: $out" ;; *) ok "a read-only folder is not FAILED" ;; esac
case "$out" in *"locked/locked page.html"*"read-only"*|*"read-only"*"locked/locked page.html"*) ok "... the page is named, with the reason" ;; *) bad "the page is not named: $out" ;; esac
out="$(bash "$S" --apply --quiet --root "$R" 2>&1)"
is "... and named once: the next switch is silent" "$out" ""
out="$(bash "$S" --apply --root "$R" 2>&1)"
case "$out" in *"1 in a read-only folder"*) ok "a full summary still counts it" ;; *) bad "summary: $(printf '%s\n' "$out" | tail -1)" ;; esac
is "no temp file is left behind" "$(/usr/bin/find "$R" -name '.html-sidecars.*' | wc -l | tr -d ' ')" 0
chmod 755 "$R/[01] Personal/[07] Customisations/locked"
bash "$S" --apply --quiet --root "$R" >/dev/null 2>&1
[ -e "$R/[01] Personal/[07] Customisations/locked/locked page.txt" ] && ok "once the folder is writable it gets its sidecar" || bad "never written after the folder opened"
R="$save_R"; unset HTML_SIDECARS_STATE_DIR

echo "================ signed links: the gate opens on a PROVED signing stamp ================"
# A fresh tree and fresh stamps: the anonymous viewer the owner chose, with
# signing proved by drive-viewer-deploy (personal.signing = v1). The key comes
# through DRIVE_VIEWER_SIGNING_KEY_OVERRIDE, never from a secrets file.
# shellcheck source=../../scripts/lib/viewer-sign.sh
. "$W/scripts/lib/viewer-sign.sh"
K1="$(printf 'a%.0s' $(seq 1 64))"; K2="$(printf 'b%.0s' $(seq 1 64))"
R="$T/signed/My Drive"
export DRIVE_VIEWER_STAMP_DIR="$T/stamps2"; mkdir -p "$DRIVE_VIEWER_STAMP_DIR"
export HTML_SIDECARS_STATE_DIR="$T/state2"
echo ANYONE_ANONYMOUS > "$DRIVE_VIEWER_STAMP_DIR/personal.access"
page '[01] Personal/[07] Customisations/plain.html' 1plainaaaaaaaaaaaaaaaaaaaaaaaaaaa
page '[01] Personal/[09] Artifacts & Reports/Audit (2026-09-27).html' 1auditaaaaaaaaaaaaaaaaaaaaaaaaaaa
printf '%s?path=Audit%%20(2026-09-27).html\n' "$URL" > "$R/[01] Personal/[09] Artifacts & Reports/Audit (2026-09-27).txt"
page '[01] Personal/[09] Artifacts & Reports/Hook (2026-09-20).html' 1hookaaaaaaaaaaaaaaaaaaaaaaaaaaaa
printf '%s?id=1hookaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' "$URL" > "$R/[01] Personal/[09] Artifacts & Reports/Hook (2026-09-20).txt"
page '[01] Personal/[09] Artifacts & Reports/No link yet.html' 1nolinkaaaaaaaaaaaaaaaaaaaaaaaaaa
page '[01] Personal/[06] Plans/Historical.html' 1historyaaaaaaaaaaaaaaaaaaaaaaaaa
printf '%s?id=1historyaaaaaaaaaaaaaaaaaaaaaaaaa\n' "$URL" > "$R/[01] Personal/[06] Plans/Historical.txt"
page 'Plans/Historical root.html' 1rootplanaaaaaaaaaaaaaaaaaaaaaaaaa
printf '%s?id=1rootplanaaaaaaaaaaaaaaaaaaaaaaaaa\n' "$URL" > "$R/Plans/Historical root.txt"
page '[01] Personal/[07] Customisations/pointer.html' 1pointeraaaaaaaaaaaaaaaaaaaaaaaaa
printf '%s?id=1SOMEONEELSEaaaaaaaaaaaaaaaaaaaa\n' "$URL" > "$R/[01] Personal/[07] Customisations/pointer.txt"
page '[01] Personal/[07] Customisations/mine.html' 1mineaaaaaaaaaaaaaaaaaaaaaaaaaaaa
printf 'my own notes\n' > "$R/[01] Personal/[07] Customisations/mine.txt"
page '[01] Personal/[07] Customisations/other viewer.html' 1otherviewaaaaaaaaaaaaaaaaaaaaaaa
printf 'https://script.google.com/macros/s/AKfycbSOMEONE/exec?id=1otherviewaaaaaaaaaaaaaaaaaaaaaaa\n' > "$R/[01] Personal/[07] Customisations/other viewer.txt"
mkdir -p "$R/[01] Personal/[09] Artifacts & Reports"
printf '# notes\n' > "$R/[01] Personal/[09] Artifacts & Reports/Notes (2026-09-01).md"
printf '%s?path=Notes%%20(2026-09-01).md\n' "$URL" > "$R/[01] Personal/[09] Artifacts & Reports/Notes (2026-09-01).txt"
signed() { viewer_signed_url "$URL" "$1" "$2"; }

out="$(bash "$S" --apply --root "$R" 2>&1)"
[ ! -e "$R/[01] Personal/[07] Customisations/plain.txt" ] && ok "anonymous without a signing stamp: nothing written" || bad "wrote under an unproved anonymous viewer"
echo v1 > "$DRIVE_VIEWER_STAMP_DIR/personal.signing"
out="$(bash "$S" --apply --root "$R" 2>&1)"
[ ! -e "$R/[01] Personal/[07] Customisations/plain.txt" ] && ok "signing proved but no key to sign with: no link, and never an unsigned one" || bad "wrote without a key: $(cat "$R/[01] Personal/[07] Customisations/plain.txt")"
case "$out" in *"FAILED (the viewer signs, and DRIVE_VIEWER_SIGNING_KEY is not in secrets.env.age)"*) ok "... and the summary names the missing secret" ;; *) bad "no-key summary: $(printf '%s\n' "$out" | tail -1)" ;; esac
is "... and no existing sidecar was rewritten" "$(cat "$R/[01] Personal/[09] Artifacts & Reports/Hook (2026-09-20).txt")" "$URL?id=1hookaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

echo "================ signed links: written, and old ones relinked ================"
out="$(DRIVE_VIEWER_SIGNING_KEY_OVERRIDE="$K1" bash "$S" --apply --quiet --root "$R" 2>&1)"
is "a new sidecar holds the signed link" "$(cat "$R/[01] Personal/[07] Customisations/plain.txt")" "$(signed "$K1" 1plainaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
is "an artifact's ?path= sidecar is relinked to its page's signed link" "$(cat "$R/[01] Personal/[09] Artifacts & Reports/Audit (2026-09-27).txt")" "$(signed "$K1" 1auditaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
is "an unsigned ?id= sidecar is relinked" "$(cat "$R/[01] Personal/[09] Artifacts & Reports/Hook (2026-09-20).txt")" "$(signed "$K1" 1hookaaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
[ ! -e "$R/[01] Personal/[09] Artifacts & Reports/No link yet.txt" ] && ok "an artifact without a sidecar gets none from here (the hook's to write)" || bad "wrote a new sidecar inside the artifacts tree"
is "a link to ANOTHER file is left alone" "$(cat "$R/[01] Personal/[07] Customisations/pointer.txt")" "$URL?id=1SOMEONEELSEaaaaaaaaaaaaaaaaaaaa"
is "somebody's own notes are left alone" "$(cat "$R/[01] Personal/[07] Customisations/mine.txt")" "my own notes"
is "a link to ANOTHER viewer is left alone" "$(cat "$R/[01] Personal/[07] Customisations/other viewer.txt")" 'https://script.google.com/macros/s/AKfycbSOMEONE/exec?id=1otherviewaaaaaaaaaaaaaaaaaaaaaaa'
is "a Markdown artifact's sidecar is left alone" "$(cat "$R/[01] Personal/[09] Artifacts & Reports/Notes (2026-09-01).txt")" "$URL?path=Notes%20(2026-09-01).md"
is "a historical Plans sidecar is left alone" "$(cat "$R/[01] Personal/[06] Plans/Historical.txt")" "$URL?id=1historyaaaaaaaaaaaaaaaaaaaaaaaaa"
is "a historical root Plans sidecar is left alone" "$(cat "$R/Plans/Historical root.txt")" "$URL?id=1rootplanaaaaaaaaaaaaaaaaaaaaaaaaa"
case "$out" in *"1 sidecar(s) written"*"2 relinked to signed links"*) ok "a switch prints one line: 1 written, 2 relinked" ;; *) bad "signed summary: $out" ;; esac
case "$out$(cat "$HOME/.cache/system-config/html-sidecars.log")" in *"$K1"*) bad "the key reached the output or the log" ;; *) ok "the key is in neither the output nor the log" ;; esac
is "no temp file is left behind" "$(/usr/bin/find "$R" -name '.html-sidecars.*' | wc -l | tr -d ' ')" 0
is "only the NEW sidecar is in the undo manifest" "$(cut -f2 "$HTML_SIDECARS_STATE_DIR/written.tsv" | sed "s#^$R/##" | tr '\n' '|')" "[01] Personal/[07] Customisations/plain.txt|"
out="$(DRIVE_VIEWER_SIGNING_KEY_OVERRIDE="$K1" bash "$S" --apply --quiet --root "$R" 2>&1)"
is "a second run is silent (idempotent)" "$out" ""

echo "================ rotation: a new key relinks every one of them ================"
out="$(DRIVE_VIEWER_SIGNING_KEY_OVERRIDE="$K2" bash "$S" --apply --quiet --root "$R" 2>&1)"
is "the sidecar html-sidecars wrote now carries the new signature" "$(cat "$R/[01] Personal/[07] Customisations/plain.txt")" "$(signed "$K2" 1plainaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
is "... and so do the artifacts'" "$(cat "$R/[01] Personal/[09] Artifacts & Reports/Audit (2026-09-27).txt")" "$(signed "$K2" 1auditaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
case "$out" in *"3 relinked to signed links"*) ok "... three relinked, in one line" ;; *) bad "rotation summary: $out" ;; esac
is "the undo still recognises a SIGNED sidecar it wrote" "$(bash "$S" --undo 2>&1 | grep -c '  remove ')" 1

echo "================ a sidecar it must not read ================"
page '[01] Personal/[07] Customisations/big.html' 1bigaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
{ printf '%s?id=1bigaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' "$URL"; head -c 2000 /dev/zero | tr '\0' x; } > "$R/[01] Personal/[07] Customisations/big.txt"
before_big="$(/sbin/md5 -q "$R/[01] Personal/[07] Customisations/big.txt")"
DRIVE_VIEWER_SIGNING_KEY_OVERRIDE="$K2" bash "$S" --apply --quiet --root "$R" >/dev/null 2>&1
is "a .txt over 1 KB is never rewritten" "$(/sbin/md5 -q "$R/[01] Personal/[07] Customisations/big.txt")" "$before_big"
ln -s "$R/[01] Personal/[07] Customisations/mine.txt" "$R/[01] Personal/[07] Customisations/linked.txt"
page '[01] Personal/[07] Customisations/linked.html' 1linkedaaaaaaaaaaaaaaaaaaaaaaaaaa
DRIVE_VIEWER_SIGNING_KEY_OVERRIDE="$K2" bash "$S" --apply --quiet --root "$R" >/dev/null 2>&1
[ -L "$R/[01] Personal/[07] Customisations/linked.txt" ] && is "a symlinked sidecar is left alone, and its target too" "$(cat "$R/[01] Personal/[07] Customisations/mine.txt")" "my own notes" || bad "a symlinked sidecar was replaced"

echo "================ dataless sidecars are materialised, not skipped forever ================"
# BUG, 2026-09-27: relink() treated a sidecar with no local bytes as "foreign"
# for good, so a sidecar Drive's stream mode evicted to a dataless stub (29 of
# them here, all dead ?path= links once the signed viewer refused ?path=) was
# never relinked by the switch's own pass -- only by whatever else happened to
# read it later. has_local_bytes is metadata-only (lib/fs.sh's header) and a
# scratch volume cannot carry the real dataless flag, so this copies the
# script beside a lib/fs.sh whose has_local_bytes is overridden -- the same
# seam the old plans-git test used before that restore path was retired.
mkdir -p "$T/fake3/lib" "$T/dataless-counters" "$T/dataless-stamps"
DR="$T/dataless/My Drive"
cp "$S" "$T/fake3/html-sidecars.sh"
for l in paths log viewer-sign proc; do cp "$W/scripts/lib/$l.sh" "$T/fake3/lib/$l.sh"; done
cat "$W/scripts/lib/fs.sh" > "$T/fake3/lib/fs.sh"
cat >> "$T/fake3/lib/fs.sh" <<EOF

# test override: *materialises.txt* reports dataless on the FIRST ask and
# local from the second on (the bounded read in between stands for Drive
# faulting the bytes in); *nolocal.txt* never becomes local, however many
# times it is asked (a stub whose bytes stay unreachable), and its own
# READ hangs past the bound, so relink()'s materialising read must be the
# thing that gives up, not has_local_bytes.
has_local_bytes() {
  case "\$1" in
    *materialises.txt)
      c="$T/dataless-counters/materialises"
      n=\$(( \$(cat "\$c" 2>/dev/null || echo 0) + 1 ))
      printf '%s' "\$n" > "\$c"
      [ "\$n" -ge 2 ] ;;
    *nolocal.txt) return 1 ;;
    # *evicted.txt* is local until the flag file exists (Drive's stream mode
    # evicting it between two switches), then dataless; every ask is counted,
    # so one ask means "decided without a read", two mean "read it".
    *evicted.txt)
      if [ -e "$T/dataless-counters/evicted-on" ]; then
        c="$T/dataless-counters/evicted-calls"
        printf '%s' \$(( \$(cat "\$c" 2>/dev/null || echo 0) + 1 )) > "\$c"
        return 1
      fi
      return 0 ;;
    *budget*.txt)
      c="$T/dataless-counters/budget-calls"
      printf '%s' \$(( \$(cat "\$c" 2>/dev/null || echo 0) + 1 )) > "\$c"
      return 1 ;;
    *) return 0 ;;
  esac
}
EOF
mkdir -p "$T/fake3/bin"
cat > "$T/fake3/bin/cat" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  *nolocal.txt) sleep 3 ;;
esac
exec /bin/cat "$@"
EOF
chmod +x "$T/fake3/bin/cat"
save_R="$R"; R="$DR"
page '[01] Personal/[07] Customisations/materialises.html'
page '[01] Personal/[07] Customisations/nolocal.html'
R="$save_R"
id_m="1$(printf '%s' '[01] Personal/[07] Customisations/materialises.html' | /sbin/md5 -q | cut -c1-31)"
id_n="1$(printf '%s' '[01] Personal/[07] Customisations/nolocal.html' | /sbin/md5 -q | cut -c1-31)"
printf '%s?id=%s\n' "$URL" "$id_m" > "$DR/[01] Personal/[07] Customisations/materialises.txt"
printf '%s?id=%s\n' "$URL" "$id_n" > "$DR/[01] Personal/[07] Customisations/nolocal.txt"
echo ANYONE_ANONYMOUS > "$T/dataless-stamps/personal.access"
echo v1 > "$T/dataless-stamps/personal.signing"
K3="$(printf 'c%.0s' $(seq 1 64))"
start="$(date +%s)"
out="$(PATH="$T/fake3/bin:$PATH" DRIVE_VIEWER_STAMP_DIR="$T/dataless-stamps" HTML_SIDECARS_STATE_DIR="$T/dataless-state" \
  DRIVE_VIEWER_SIGNING_KEY_OVERRIDE="$K3" HTML_SIDECARS_MATERIALIZE_SECS=1 \
  bash "$T/fake3/html-sidecars.sh" --apply --quiet --root "$DR" 2>&1)"
elapsed=$(( $(date +%s) - start ))
is "a dataless-but-recoverable sidecar is bounded-read and relinked" \
  "$(cat "$DR/[01] Personal/[07] Customisations/materialises.txt")" "$(signed "$K3" "$id_m")"
is "a sidecar whose read never returns is left exactly as it was" \
  "$(cat "$DR/[01] Personal/[07] Customisations/nolocal.txt")" "$URL?id=$id_n"
[ "$elapsed" -lt 10 ] && ok "the materialising read is bounded, not the read's own timeout (${elapsed}s)" \
  || bad "the run took ${elapsed}s -- the 1s bound was not honoured"
case "$out" in *", 1 not local yet"*) ok "... and the summary counts it separately from FAILED or foreign" ;; *) bad "dataless summary: $out" ;; esac
case "$out" in *"1 relinked to signed links"*) ok "the materialised one is relinked, counted like any other" ;; *) bad "no relinked count: $out" ;; esac

# BUG, 2026-12-01: 12 of the artifacts folder's 81 sidecars were dataless stubs
# (stream mode evicts them again between switches), and every switch re-read
# each one through a bounded materialising read of up to 20 s -- 1.3 s each
# when Drive answers, so the job took 32 to 48 s and, when it did not, passed
# its 120 s bound and was killed (12:50 on 2026-12-01). A sidecar already
# verified as the current link (same mtime, size, id and key) is trusted
# without a read, and the whole materialising phase has a time budget.
echo "================ a verified dataless sidecar is not read again, and reads have a budget ================"
CD="$T/dataless/My Drive/[01] Personal/[07] Customisations"
R="$T/dataless/My Drive"; save_R2="$save_R"
page '[01] Personal/[07] Customisations/evicted.html'
id_e="1$(printf '%s' '[01] Personal/[07] Customisations/evicted.html' | /sbin/md5 -q | cut -c1-31)"
printf '%s?id=%s\n' "$URL" "$id_e" > "$CD/evicted.txt"
for i in 1 2 3; do
  page "[01] Personal/[07] Customisations/budget$i.html"
  idb="1$(printf '%s' "[01] Personal/[07] Customisations/budget$i.html" | /sbin/md5 -q | cut -c1-31)"
  printf '%s?id=%s\n' "$URL" "$idb" > "$CD/budget$i.txt"
done
sidecar_run() {   # sidecar_run <key> [VAR=value...]: one quiet --apply against the dataless tree
  local key="$1"; shift
  env PATH="$T/fake3/bin:$PATH" DRIVE_VIEWER_STAMP_DIR="$T/dataless-stamps" HTML_SIDECARS_STATE_DIR="$T/dataless-state" \
    DRIVE_VIEWER_SIGNING_KEY_OVERRIDE="$key" HTML_SIDECARS_MATERIALIZE_SECS=1 "$@" \
    bash "$T/fake3/html-sidecars.sh" --apply --quiet --root "$DR" 2>&1
}
rm -f "$T/dataless-counters/evicted-calls" "$T/dataless-counters/budget-calls"
out="$(sidecar_run "$K3" HTML_SIDECARS_BUDGET_SECS=0)"
is "while it is still local the sidecar is relinked and remembered" "$(cat "$CD/evicted.txt")" "$(signed "$K3" "$id_e")"
is "a zero budget reads no dataless sidecar (one metadata ask each, no read)" "$(cat "$T/dataless-counters/budget-calls")" 3
case "$out" in *", 4 not local yet"*) ok "... and counts them (with nolocal.txt) as not local yet" ;; *) bad "budget summary: $out" ;; esac
touch "$T/dataless-counters/evicted-on"
out="$(sidecar_run "$K3" HTML_SIDECARS_BUDGET_SECS=0)"
is "an evicted sidecar already verified is decided without a read" "$(cat "$T/dataless-counters/evicted-calls")" 1
case "$out" in *", 5 not local yet"*) bad "the verified one is still counted: $out" ;; *", 4 not local yet"*) ok "... and not counted as waiting on Drive" ;; *) bad "evicted summary: $out" ;; esac
rm -f "$T/dataless-counters/evicted-calls"
out="$(sidecar_run "$K2" HTML_SIDECARS_BUDGET_SECS=100)"
is "after a key rotation the evicted sidecar is read again" "$(cat "$T/dataless-counters/evicted-calls")" 2
R="$save_R2"

export DRIVE_VIEWER_STAMP_DIR="$T/stamps"; unset HTML_SIDECARS_STATE_DIR

echo "================ the same folders as the picker hides ================"
# Each name becomes a folder holding one page; the ones html-sidecars does NOT
# prune get a "[dry]" line. isMachineFolder_ in drive-html-viewer.gs must give
# the same verdict for every one (1 = hidden = pruned) -- except the OWNED
# folders, which html-sidecars prunes because their sidecars are another
# writer's or historical, and the picker deliberately SHOWS (1 here, 0 there).
names=( '.claude' '[90] System' '[99] Archive' '[05] Backups' '[04] Backups' '[10] Claude Hive' 'Claude Hive'
        '[08] Claude Conversations' '[09] Artifacts & Reports' '[04] Artifacts & Reports' '[06] Plans' 'Plans'
        '[10] Hive' 'Hive' 'Messages Backup' 'icloud-photos' 'avd-photos-cache' 'Downloads' 'Downloads.local' 'Desktop'
        'Google Meet' 'Meet Recordings' 'Zoom' 'Adobe' 'Colab Notebooks' 'Google AI Studio' 'Shared drives'
        'Tool.app' 'X.framework' 'Y.bundle' 'Payload' 'env' 'venv' 'node_modules' '__MACOSX' '__pycache__'
        '[01] Personal' '[02] Work' '[07] Customisations' 'Backups notes' 'Plans 2027' '[03] Desktop Dumps'
        'Environment' 'envs' 'Apps' 'MyDownloads' 'Messages' 'Zoom Recordings' '[98] Sensitive' 'Archive'
        '[07] Old Archives' 'Screenshots' 'Resume' 'Artifacts' 'Payloads' 'app' )
P="$T/parity/My Drive"; mkdir -p "$P"
for n in "${names[@]}"; do
  mkdir -p "$P/$n"; printf 'x\n' > "$P/$n/p.html"
  /usr/bin/xattr -w 'com.google.drivefs.item-id#S' 1ffffffffffffffffffffffffffffffff "$P/$n/p.html"
done
dry="$(bash "$S" --root "$P" 2>&1)"
if ! command -v node >/dev/null 2>&1; then
  printf '  SKIP  node is not on PATH, so the picker side cannot be asked\n'
else
  verdicts="$(node "$W/test/drive-viewer/viewer-gs.mjs" --verdicts "${names[@]}")"
  mism=0
  for n in "${names[@]}"; do
    js="$(printf '%s\n' "$verdicts" | awk -F'\t' -v n="$n" '$1 == n { print $2 }')"
    if printf '%s\n' "$dry" | grep -qF "  [dry] $n/p.txt"; then sh=0; else sh=1; fi
    case "$n" in
      *'] Artifacts & Reports'|*'] Plans'|Plans|*'] Hive')
        if [ "$sh" != 1 ] || [ "$js" != 0 ]; then mism=$((mism + 1)); bad "'$n' (owned): html-sidecars prunes=$sh (want 1), the picker hides=$js (want 0)"; fi ;;
      *)
        if [ "$js" != "$sh" ]; then mism=$((mism + 1)); bad "'$n': html-sidecars prunes=$sh, the picker hides=$js"; fi ;;
    esac
  done
  [ "$mism" -eq 0 ] && ok "all ${#names[@]} names get the verdict each list means to give"
fi

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
