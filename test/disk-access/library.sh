#!/usr/bin/env bash
# scripts/lib/disk-access.sh: which locations an enabled feature needs, and
# what macOS answers for each. Everything is a scratch HOME, a scratch
# paths.env and a scratch directory in front of /Library (SC_DA_ROOT): nothing
# here reads this Mac's home, privacy database or System Settings. A refusal
# is a mode 000; a read that never answers (a waiting privacy prompt) is a
# FIFO nobody writes to. The library runs under /bin/bash, as activation runs
# it. Attended unless a case says otherwise (DA_ATTENDED).
#
#   bash test/disk-access/library.sh
# The literal ~ in the expected strings is what the report prints.
# shellcheck disable=SC2034,SC2088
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
da() {
  env HOME="$H" SC_PATHS_ENV="$ENVF" SC_DA_ROOT="$ROOT" DA_TIMEOUT="${DA_TIMEOUT:-10}" \
    DA_ATTENDED="${DA_ATTENDED-1}" /bin/bash "$LIB" "$@" 2>&1
}
# found <tag> <field 2|3>: a column of the report's line for a tag.
found() { da report | awk -F'\t' -v t="$1" -v n="$2" '$1 == t { print $n }'; }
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
is "nothing to report" "$(da report)" ""
is "the whole grant is absent here" "$([ -e "$TCC" ] && echo yes || echo no)" "no"

echo "================ 3. one refused location names that one only ================"
# refuse <id> <path> <folder named> <skipped step>
refuse() {
  world; penv
  chmod 000 "$2"
  local out lines
  out="$(da report)"; lines="$(printf '%s\n' "$out" | grep -c .)"
  is "$1 refused: one line" "$lines" "1"
  is "$1 refused: only its folder" "$(found refused 2)" "$3"
  says "$1 refused: the skipped step" "$(found refused 3)" "$4"
  saysnt "$1 refused: no second step" "$(found refused 3)" ";"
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
says "icloud refused: named" "$(found refused 2)" "com~apple~CloudDocs"
refuse timemachine "$TMP_PLIST" "$ROOT/Library/Preferences" "Time Machine"

echo "================ 4. a feature that is off: not probed, not named ============"
world; chmod 000 "$SAFARI"
penv; says "control: the refusal is seen with the toggle on" "$(found refused 2)" "com.apple.Safari"
penv "safariSettings"
is "toggle off: silent" "$(da report)" ""
is "toggle off: not in the survey" "$(state safari)" ""
world; chmod 000 "$MSG/chat.db"
penv "" 0; is "messages backup off: a refused database is nobody's business" "$(da report)" ""

echo "================ 5. absent is not refused ==================================="
world; penv
rm -rf "$SAFARI" "$MSG" "$H/Desktop" "$DRIVE"
is "no container, no Messages, no Desktop, Drive not mounted: silent" "$(da report)" ""
is "safari is absent" "$(state safari)" "absent"
is "messages is absent" "$(state messages)" "absent"
is "drive is absent" "$(state drive)" "absent"
is "a readable one beside them says so" "$(state textedit)" "readable"

echo "================ 6. a read that never answers ==============================="
# The first one is the last one asked: each wait is DA_TIMEOUT.
world; penv; rm -f "$MSG/chat.db"; mkfifo "$MSG/chat.db"; chmod 000 "$MSG/Attachments"
is "unanswered, not refused" "$(DA_TIMEOUT=1 state messages)" "unanswered"
is "the next row is not asked" "$(DA_TIMEOUT=1 state message-files)" "unchecked"
is "nor the ones after it" "$(DA_TIMEOUT=1 state desktop)" "unchecked"
is "the report names the one that did not answer" "$(DA_TIMEOUT=1 found unanswered 2)" "~/Library/Messages"
says "and what follows it as not checked" "$(DA_TIMEOUT=1 found unchecked 2)" "~/Desktop"
is "and calls nothing refused" "$(DA_TIMEOUT=1 found refused 2)" ""
DA_TIMEOUT=1 da ready >/dev/null; is "not ready" "$?" "1"

echo "================ 6b. any other error is not a refusal ======================="
# odd <label> <id>: unknown, reported as nothing, and a no for ready.
odd() {
  is "$1: unknown" "$(state "$2")" "unknown"
  is "$1: nothing reported" "$(da report)" ""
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

echo "================ 6c. a terminal holding the whole grant is asked nothing ===="
world; penv; mkdir -p "$(dirname "$TCC")"; echo x > "$TCC"
rm -f "$MSG/chat.db"; mkfifo "$MSG/chat.db"; chmod 000 "$SAFARI"
is "no report, so no probe ran" "$(DA_TIMEOUT=1 da report)" ""
DA_TIMEOUT=1 da ready >/dev/null; is "ready" "$?" "0"
rm -f "$TCC"; is "control: without it the same world reports" "$(DA_TIMEOUT=1 found unanswered 2)" "~/Library/Messages"

echo "================ 6d. unattended: folders macOS may ask about are not opened =="
world; penv
# A FIFO would not answer if it were opened; a refusal would be seen.
rm -f "$SAFARI/Data/Library/Preferences/com.apple.Safari.plist"
mkfifo "$SAFARI/Data/Library/Preferences/com.apple.Safari.plist"; chmod 000 "$H/Desktop" "$MSG/Attachments"
export DA_ATTENDED=0 DA_TIMEOUT=1
for i in safari textedit widgets drive icloud desktop documents downloads; do is "$i: not checked" "$(state $i)" "unchecked"; done
is "Messages is still asked" "$(found refused 2)" "~/Library/Messages/Attachments"
is "so is Time Machine's file" "$(state timemachine)" "readable"
says "the rest are listed as not checked" "$(found unchecked 2)" "~/Desktop"
saysnt "not as refused" "$(found refused 2)" "Desktop"
chmod 755 "$MSG/Attachments"
da ready >/dev/null; is "and unchecked is not ready" "$?" "1"
unset DA_ATTENDED DA_TIMEOUT
# Unset, a terminal on stdin is what says someone is there.
world; penv; is "no terminal: unattended" "$(DA_ATTENDED='' state safari </dev/null)" "unchecked"
says "a terminal: attended" "$(env HOME="$H" SC_PATHS_ENV="$ENVF" SC_DA_ROOT="$ROOT" /usr/bin/script -q /dev/null /bin/bash "$LIB" survey </dev/null | tr -d '\r' | awk -F'\t' '$2 == "safari"')" "readable"

echo "================ 6e. a converted Desktop is not asked for ==================="
world; penv
is "control: a real Desktop and Documents have rows" "$(ids | tr ' ' '\n' | grep -cxE 'desktop|documents')" "2"
rmdir "$H/Desktop" "$H/Documents"; mkdir -p "$ICLOUD/Desktop" "$DRIVE/Documents"
ln -s "$ICLOUD/Desktop" "$H/Desktop"; ln -s "$DRIVE/Documents" "$H/Documents"
chmod 000 "$ICLOUD/Desktop" "$DRIVE/Documents"
saysnt "no Desktop row once it is a link" "$(ids)" "desktop"
saysnt "no Documents row once it is a link" "$(ids)" "documents"
saysnt "and nothing claims they were not moved" "$(da report)" "not moved"

echo "================ 7. ready: what a gate may accept ==========================="
world; penv "macosDefaults"; da ready >/dev/null; is "no whole grant, every location readable: ready" "$?" "0"
chmod 000 "$SAFARI"; da ready >/dev/null; is "one refused: not ready" "$?" "1"
world; penv ""
is "Reduce Motion cannot be proved by a read" "$(state reduce-motion)" "unproven"
da ready >/dev/null; is "so a Mac that writes it is not ready without the whole grant" "$?" "1"
is "and it is never called refused" "$(da report)" ""
mkdir -p "$(dirname "$TCC")"; echo x > "$TCC"
da ready >/dev/null; is "the whole grant: ready" "$?" "0"
is "and Reduce Motion is proved" "$(state reduce-motion)" "readable"
chmod 000 "$TCC"
is "a refused privacy database is not the whole grant" "$(state reduce-motion)" "unproven"

echo "================ 8. nothing was written ====================================="
world; penv
( cd "$H" && find . -print | sort ) > "$T/before"
da survey >/dev/null; da report >/dev/null; da ready >/dev/null
( cd "$H" && find . -print | sort ) > "$T/after"
is "a probe creates nothing" "$(diff "$T/before" "$T/after")" ""

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
