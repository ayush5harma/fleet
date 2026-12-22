#!/usr/bin/env bash
# scripts/lib/disk-access.sh: which locations an enabled feature needs, and
# what macOS answers for each. Everything is a scratch HOME, a scratch
# paths.env and a scratch directory in front of /Library (SC_DA_ROOT): nothing
# here reads this Mac's home, privacy database or System Settings. A refusal
# is a mode 000; a read that never answers (a waiting privacy prompt) is a
# FIFO nobody writes to. The library runs under /bin/bash, as activation runs
# it.
#
#   bash test/disk-access/library.sh
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="${DA_LIB:-$W/scripts/lib/disk-access.sh}"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' in: $2" ;; *) ok "$1" ;; esac; }

H="$T/home"; ROOT="$T/root"; ENVF="$T/paths.env"; REPO="$T/repo"
DRIVE="$T/drive/My Drive"; ICLOUD="$H/Library/Mobile Documents/com~apple~CloudDocs"
SAFARI="$H/Library/Containers/com.apple.Safari"
TEXTEDIT="$H/Library/Containers/com.apple.TextEdit"
WIDGETS="$H/Library/Containers/com.apple.notificationcenterui"
MSG="$H/Library/Messages"
TMP_PLIST="$ROOT/Library/Preferences/com.apple.TimeMachine.plist"
TCC="$ROOT/Library/Application Support/com.apple.TCC/TCC.db"

# world: every location present and readable, no whole grant.
world() {
  chmod -R u+rwx "$T" 2>/dev/null
  rm -rf "$H" "$ROOT" "$T/drive" "$REPO"
  mkdir -p "$SAFARI/Data/Library/Preferences" "$TEXTEDIT/Data/Library/Preferences" \
    "$WIDGETS/Data/Library/Preferences" "$MSG/Attachments" "$DRIVE" "$ICLOUD" \
    "$H/Desktop" "$H/Documents" "$H/Downloads" "$(dirname "$TMP_PLIST")" "$REPO"
  echo x > "$SAFARI/Data/Library/Preferences/com.apple.Safari.plist"
  echo x > "$MSG/chat.db"; echo x > "$TMP_PLIST"
}
# penv [features off] [messages 0|1] [finder tree 0|1]
penv() {
  {
    [ -n "${1:-}" ] && printf "SC_FEATURES_OFF='%s'\n" "$1"
    printf "SC_HOST='testhost'\nSC_SYSTEM_REPO='%s'\n" "$REPO"
    printf "SC_MY_DRIVE='%s'\nSC_ICLOUD='%s'\nSC_RESILIENCE_DEST='drive'\n" "$DRIVE" "$ICLOUD"
    printf "SC_MESSAGES_BACKUP='%s'\n" "${2:-1}"
    printf "SC_ICLOUD_FILING='1'\nSC_DRIVE_ACCOUNT='owner@example.com'\n"
    if [ "${3:-1}" = 1 ]; then
      printf "SC_DOCUMENTS_TARGET='%s'\nSC_DESKTOP_TARGET='%s'\nSC_FINDER_GATE='%s'\n" \
        "$DRIVE/Documents" "$ICLOUD/Desktop" "$DRIVE"
    fi
  } > "$ENVF"
}
da() { env HOME="$H" SC_PATHS_ENV="$ENVF" SC_DA_ROOT="$ROOT" DA_TIMEOUT="${DA_TIMEOUT:-10}" /bin/bash "$LIB" "$@" 2>&1; }
# Not `sed -i`: its argument differs between the BSD and GNU sed a runner may have.
no_icloud_filing() { grep -v SC_ICLOUD_FILING "$ENVF" > "$ENVF.new"; mv "$ENVF.new" "$ENVF"; }
ids() { da rows | cut -f1 | tr '\n' ' '; }
state() { da survey | awk -F'\t' -v i="$1" '$2 == i { print $1 }'; }

echo "================ 1. the table follows the toggles ==========================="
world; penv "" 1 1
is "everything on: every location" "$(ids)" \
  "safari textedit timemachine reduce-motion widgets messages message-files drive icloud desktop documents downloads "
penv "safariSettings macosDefaults finderDefaults claudeCode claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock" 0 0
no_icloud_filing
is "everything off: nothing at all" "$(ids)" ""
row() { da rows | awk -F'\t' -v i="$1" '$1 == i'; }
penv "claudeCode claudeHive backups bootstrapCopy sshKeySync safariBridge wblock" 0 0
says "filing alone wants the Drive, and says for what" "$(row drive)" "filing"
saysnt "and not for a feature that is off" "$(row drive)" "claudeHive"
penv "claudeCode claudeHive filing bootstrapCopy sshKeySync safariBridge wblock" 0 0
no_icloud_filing
says "backups to Drive want the Drive" "$(row drive)" "backups"
is "and not iCloud" "$(row icloud)" ""
: > "$REPO/secrets.env.age"
says "a repository with secrets wants iCloud, where the key is" "$(row icloud)" "secrets"
rm -f "$REPO/secrets.env.age"

says "claudeCode says the conversation archive goes too" "$(penv "" 0 0; row drive)" "conversation archive"
# Every job a switch queues that reads the Drive, whatever the backup's
# destination (resilience-backup --hive-only reads the hive there).
only() { penv "safariSettings macosDefaults finderDefaults claudeCode claudeHive filing bootstrapCopy sshKeySync safariBridge wblock ${1:-}" 0 0; }
only; sed -i.bak "s/SC_RESILIENCE_DEST='drive'/SC_RESILIENCE_DEST='icloud'/" "$ENVF"
says "backups to iCloud still read the hive in the Drive" "$(row drive)" "backups"
says "and write to iCloud" "$(row icloud)" "backups"
only backups; is "with backups off nothing is wanted" "$(ids)" ""
printf "SC_FLEET='1'\n" >> "$ENVF"; says "fleet writes the hive" "$(row drive)" "fleet"
only backups; STAMP="$H/.cache/system-config/drive-viewer"; mkdir -p "$STAMP"
is "no recorded viewer: the sidecars cost nothing" "$(row drive)" ""
echo MYSELF > "$STAMP/personal.access"; says "an owner-only viewer: sidecars" "$(row drive)" "sidecars"
echo v1 > "$STAMP/personal.signing"; echo ANYONE > "$STAMP/personal.access"
says "a signing viewer: sidecars" "$(row drive)" "sidecars"
rm -rf "$STAMP"
only backups; printf "SC_MESSAGES_BACKUP='1'\nSC_MESSAGES_BACKUP_DIR='%s'\n" "$DRIVE/Messages Backup" >> "$ENVF"
says "a Messages copy kept in the Drive needs it" "$(row drive)" "messagesBackup"
is "and not iCloud" "$(row icloud)" ""
only backups; printf "SC_ICLOUD_FILING='1'\n" >> "$ENVF"
is "iCloud filing without filing does nothing" "$(row icloud)" ""


echo "================ 2. everything readable is silent, without the whole grant ="
world; penv
is "no refusal" "$(da refused)" ""
is "the whole grant is absent here" "$([ -e "$TCC" ] && echo yes || echo no)" "no"

echo "================ 3. one refused location names that one only ================"
# refuse <id> <path> <folder named> <skipped step>
refuse() {
  world; penv
  chmod 000 "$2"
  local out lines
  out="$(da refused)"; lines="$(printf '%s\n' "$out" | grep -c .)"
  is "$1 refused: two lines" "$lines" "2"
  is "$1 refused: only its folder" "$(printf '%s\n' "$out" | sed -n 1p)" "$3"
  says "$1 refused: the skipped step" "$(printf '%s\n' "$out" | sed -n 2p)" "$4"
  saysnt "$1 refused: no second step" "$(printf '%s\n' "$out" | sed -n 2p)" ";"
  is "$1 refused: the survey says so" "$(state "$1")" "refused"
}
# The literal ~ is what the report prints.
# shellcheck disable=SC2088
{
refuse safari "$SAFARI" "~/Library/Containers/com.apple.Safari" "Safari settings"
refuse textedit "$TEXTEDIT" "~/Library/Containers/com.apple.TextEdit" "TextEdit"
refuse widgets "$WIDGETS" "~/Library/Containers/com.apple.notificationcenterui" "widgets"
refuse messages "$MSG/chat.db" "~/Library/Messages" "Messages backup"
refuse message-files "$MSG/Attachments" "~/Library/Messages/Attachments" "attachments"
refuse desktop "$H/Desktop" "~/Desktop" "Desktop"
refuse documents "$H/Documents" "~/Documents" "Documents"
refuse downloads "$H/Downloads" "~/Downloads" "Downloads"
}
refuse drive "$DRIVE" "$DRIVE" "filing"
world; penv; chmod 000 "$ICLOUD"
says "icloud refused: named" "$(da refused)" "com~apple~CloudDocs"
refuse timemachine "$TMP_PLIST" "$ROOT/Library/Preferences" "Time Machine"

echo "================ 4. a feature that is off: not probed, not named ============"
world; chmod 000 "$SAFARI"
penv; says "control: the refusal is seen with the toggle on" "$(da refused)" "com.apple.Safari"
penv "safariSettings"
is "toggle off: silent" "$(da refused)" ""
is "toggle off: not in the survey" "$(state safari)" ""
world; chmod 000 "$MSG/chat.db"
penv "" 0; is "messages backup off: a refused database is nobody's business" "$(da refused)" ""

echo "================ 5. absent is not refused ==================================="
world; penv
rm -rf "$SAFARI" "$MSG" "$H/Desktop" "$DRIVE"
is "no container, no Messages, no Desktop, Drive not mounted: silent" "$(da refused)" ""
is "safari is absent" "$(state safari)" "absent"
is "messages is absent" "$(state messages)" "absent"
is "drive is absent" "$(state drive)" "absent"
is "a readable one beside them says so" "$(state textedit)" "readable"

echo "================ 6. a read that never answers ==============================="
world; penv; rm -f "$MSG/chat.db"; mkfifo "$MSG/chat.db"
is "unanswered, not refused" "$(DA_TIMEOUT=1 state messages)" "unanswered"
is "and not reported as refused" "$(DA_TIMEOUT=1 da refused)" ""

echo "================ 6b. any other error is not a refusal ======================="
# odd <label> <id>: unknown, reported as nothing, and a no for ready.
odd() {
  is "$1: unknown" "$(state "$2")" "unknown"
  is "$1: nothing reported" "$(da refused)" ""
  da ready >/dev/null; is "$1: not ready" "$?" "1"
}
world; penv "macosDefaults"; rm -f "$MSG/chat.db"; mkdir "$MSG/chat.db"
odd "a directory where a file was expected" messages
world; penv "macosDefaults" 0 0; printf "SC_MY_DRIVE='%s/%s'\n" "$T" "$(printf 'x%.0s' $(seq 300))" >> "$ENVF"
odd "a name too long" drive
# A link lists itself without the trailing slash, so an unreachable target
# looked readable.
world; penv; mkdir -p "$T/far/in"; rm -rf "$DRIVE"; ln -s "$T/far/in" "$DRIVE"; chmod 000 "$T/far"
is "a link to a target that cannot be reached is refused" "$(state drive)" "refused"
chmod 755 "$T/far"; is "control: reachable, it is readable" "$(state drive)" "readable"
rm -rf "$T/far"

echo "================ 6c. a converted Desktop is not asked for ==================="
world; penv
is "control: a real Desktop and Documents have rows" "$(ids | tr ' ' '\n' | grep -cxE 'desktop|documents')" "2"
rmdir "$H/Desktop" "$H/Documents"; mkdir -p "$ICLOUD/Desktop" "$DRIVE/Documents"
ln -s "$ICLOUD/Desktop" "$H/Desktop"; ln -s "$DRIVE/Documents" "$H/Documents"
chmod 000 "$ICLOUD/Desktop" "$DRIVE/Documents"
saysnt "no Desktop row once it is a link" "$(ids)" "desktop"
saysnt "no Documents row once it is a link" "$(ids)" "documents"
saysnt "and nothing claims they were not moved" "$(da refused)" "not moved"

echo "================ 7. ready: what a gate may accept ==========================="
world; penv "macosDefaults"; da ready >/dev/null; is "no whole grant, every location readable: ready" "$?" "0"
chmod 000 "$SAFARI"; da ready >/dev/null; is "one refused: not ready" "$?" "1"
world; penv ""
is "Reduce Motion cannot be proved by a read" "$(state reduce-motion)" "unproven"
da ready >/dev/null; is "so a Mac that writes it is not ready without the whole grant" "$?" "1"
is "and it is never called refused" "$(da refused)" ""
mkdir -p "$(dirname "$TCC")"; echo x > "$TCC"
da ready >/dev/null; is "the whole grant: ready" "$?" "0"
is "and Reduce Motion is proved" "$(state reduce-motion)" "readable"
chmod 000 "$TCC"
is "a refused privacy database is not the whole grant" "$(state reduce-motion)" "unproven"

echo "================ 8. nothing was written ====================================="
world; penv
( cd "$H" && find . -print | sort ) > "$T/before"
da survey >/dev/null; da refused >/dev/null; da ready >/dev/null
( cd "$H" && find . -print | sort ) > "$T/after"
is "a probe creates nothing" "$(diff "$T/before" "$T/after")" ""

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
