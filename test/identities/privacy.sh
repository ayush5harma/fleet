#!/usr/bin/env bash
# scripts/privacy.sh against a fixture privacy database: what each identity
# app holds and still needs, which rows went stale and where each is removed,
# where the tmux server answers, the folders read inside an app, and the
# `pending` items. Also the drop-in `pending` runs.
#
#   bash test/identities/privacy.sh
#
# The database is a scratch SQLite file with macOS's column names; the apps
# are scratch folders; tmux, ps, open and the bundle-id lookup are stubs.
# Nothing reads this Mac's privacy database, System Settings or a real folder.
# shellcheck disable=SC2015  # `cond && ok || bad`: ok cannot fail
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got [$2], want [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: [$3] is not in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: [$3] is in: $2" ;; *) ok "$1" ;; esac; }
# line <text> <word>: the first line of text holding word.
line() { printf '%s\n' "$1" | grep -F -- "$2" | head -n 1; }

SRC="$T/src"; ROOT="$T/Applications/Fleet"; STATE="$T/state"; DB="$T/TCC.db"; H="$T/home"
mkdir -p "$SRC" "$T/bin" "$H/Downloads" "$H/Desktop" "$T/drive" "$T/icloud" "$T/gone"
printf 'tmux\torg.example.fleet.tmux\ttmux\nclaude\torg.example.fleet.claude\tClaude Sessions\nfleet\torg.example.fleet.fleet\tFleet\n' > "$SRC/identities.tsv"
# A Mac whose enabled features read the cloud Drive (filing), iCloud Drive
# (the SSH key copy) and, for the sweep, Downloads and the Desktop.
cat > "$T/paths.env" <<EOF
SC_IDENTITIES_SRC='$SRC'
SC_MY_DRIVE='$T/drive'
SC_ICLOUD='$T/icloud'
SC_FEATURES_OFF='safariSettings macosDefaults finderDefaults claudeCode claudeHive backups bootstrapCopy safariBridge wblock'
EOF

install() {   # install <name>: a scratch app that runs what it is given
  local exe="$ROOT/$1.app/Contents/MacOS/$1"
  mkdir -p "$(dirname "$exe")"
  printf '#!/bin/sh\necho "inside %s" >> "%s/inside"\nexec "$@"\n' "$1" "$T" > "$exe"; chmod +x "$exe"
}
install tmux; install "Claude Sessions"; install Fleet

mkdb() {
  rm -f "$DB"
  /usr/bin/sqlite3 "$DB" "CREATE TABLE access (service TEXT NOT NULL, client TEXT NOT NULL, client_type INTEGER NOT NULL, auth_value INTEGER NOT NULL, auth_reason INTEGER NOT NULL DEFAULT 4);"
}
row() { /usr/bin/sqlite3 "$DB" "INSERT INTO access (service, client, client_type, auth_value) VALUES ('$1', '$2', ${4:-0}, $3);"; }
FDA=kTCCServiceSystemPolicyAllFiles; AX=kTCCServiceAccessibility; SCREEN=kTCCServiceScreenCapture

# tmux: `display-message -p #{pid}` answers $T/tmux-pid, or fails with none.
# ps: the parent of that pid is 500, whose command is $T/parent-comm.
cat > "$T/bin/tmux" <<EOF
#!/bin/sh
echo "tmux \$*" >> "$T/calls"
[ -s "$T/tmux-pid" ] || { echo "no server running" >&2; exit 1; }
cat "$T/tmux-pid"
EOF
cat > "$T/bin/ps" <<EOF
#!/bin/sh
case "\$*" in
  *"ppid="*) echo "  500" ;;
  *"comm="*) cat "$T/parent-comm" ;;
esac
EOF
cat > "$T/bin/open" <<EOF
#!/bin/sh
echo "open \$*" >> "$T/calls"
EOF
# The bundle-id lookup: ids listed in $T/apps have an app; $T/no-spotlight
# makes it answer "cannot tell".
cat > "$T/bin/app-of" <<EOF
#!/bin/sh
[ -e "$T/no-spotlight" ] && exit 2
[ "\$1" = com.apple.Terminal ] && { echo /System/Applications/Utilities/Terminal.app; exit 0; }
grep -qx "\$1" "$T/apps" 2>/dev/null && echo "/Applications/\$1.app"
exit 0
EOF
chmod +x "$T/bin/"*

# P <args...>: the command under /bin/bash 3.2, every seam on scratch.
P() {
  OUT="$(env -i HOME="$H" PATH="/usr/bin:/bin:/usr/sbin:/sbin" SC_PATHS_ENV="${PE:-$T/paths.env}" \
    SC_IDENTITY_APP_ROOT="$ROOT" SC_IDENTITY_TCC_DB="$DB" SC_IDENTITY_STATE_DIR="$STATE" \
    SC_DA_ROOT="$T/root" DA_ATTENDED="${ATTENDED:-0}" DA_TIMEOUT=5 SC_MACOS_VERSION=27.4 \
    TMUX_BIN="$T/bin/tmux" PRIVACY_PS="$T/bin/ps" PRIVACY_OPEN="$T/bin/open" PRIVACY_APP_OF="$T/bin/app-of" \
    /bin/bash "$W/scripts/privacy.sh" "$@" 2>&1 </dev/null)"; RC=$?
}
block() {   # block <identity name>: its part of the status report
  printf '%s\n' "$OUT" | awk -v n="  $1  [" 'index($0, n) == 1 { on = 1; print; next } on && /^  [^ ]/ { exit } on && /^$/ { exit } on { print }'
}

echo "================ 1. status: identity by permission"
mkdb; : > "$T/apps"; rm -rf "$STATE"; : > "$T/tmux-pid"
row "$FDA" com.anthropic.claude-code 2
row "$AX" com.anthropic.claude-code 2
row "$FDA" org.example.fleet.claude 2
row "$AX" org.example.fleet.tmux 0
P status
is "exit 0" "$RC" 0
b="$(block tmux)"
has "tmux is shown with its bundle id, installed" "$(line "$b" "[tmux]")" "org.example.fleet.tmux  installed"
has "tmux needs Full Disk Access for the folders a pane reads: missing" "$(line "$b" "Full Disk Access")" "missing"
has "a row that is listed and switched off says so" "$(line "$b" "Accessibility")" "off (listed, switched off)"
has "Screen Recording is nothing tmux needs" "$(line "$b" "Screen & System Audio Recording")" "not needed"
has "its folders have not been read inside it yet" "$(line "$b" "its 2 folders")" "privacy grant tmux --check"
b="$(block "Claude Sessions")"
has "Claude Sessions holds one of what Anthropic's entry holds: granted" "$(line "$b" "Full Disk Access")" "granted"
has "  and lacks the other: missing" "$(line "$b" "Accessibility")" "missing"
has "  what Anthropic's entry does not hold is not needed" "$(line "$b" "Screen & System Audio Recording")" "not needed"
b="$(block Fleet)"
has "Fleet needs disk access for the scheduled jobs: missing" "$(line "$b" "Full Disk Access")" "missing"
has "  its folders: the cloud Drive, iCloud Drive, Downloads, the Desktop" "$(line "$b" "its ")" "its 4 folders"
has "sessions are said to stay with Anthropic's entry until the app holds the same" "$OUT" "still answer to Anthropic's \"Claude Code\" entry"
has "  with what is missing" "$OUT" "holds what that entry holds: Accessibility."
has "the macOS 27.3 name of the Accessibility section is not what the permission is called" "$OUT" "Accessibility"

echo "================ 2. status: the tmux server"
has "no server: said, with what the next one does" "$OUT" "tmux server: not running"
echo 4242 > "$T/tmux-pid"; echo "/nix/store/abc-tmux-3.8/bin/tmux" > "$T/parent-comm"
P status
has "a server whose parent is not the app: OUTSIDE, with its pid" "$OUT" "running OUTSIDE the app (pid 4242)"
has "  and that it is never restarted for the owner" "$OUT" "It is never restarted for you"
echo "$ROOT/tmux.app/Contents/MacOS/tmux" > "$T/parent-comm"
P status
has "a server whose parent is the app: inside" "$OUT" "running inside the tmux app (pid 4242)"
echo "$ROOT/.replaced/1700000000.1.tmux.app/Contents/MacOS/tmux" > "$T/parent-comm"
P status
has "  a copy moved aside by an update still counts" "$OUT" "running inside the tmux app"
: > "$T/calls"; P status
is "the server is only asked for its pid" "$(sort -u "$T/calls")" "tmux display-message -p #{pid}"
: > "$T/tmux-pid"

echo "================ 3. status: nothing can be read"
printf 'not a database\n' > "$DB"
P status
is "exit 0" "$RC" 0
has "it says the database cannot be read from here" "$OUT" "cannot be read from here"
has "every grant is cannot tell, never missing" "$(line "$(block tmux)" "Full Disk Access")" "cannot tell"
hasnt "  and no row is called missing" "$OUT" " missing"
hasnt "  and nothing is said about stale rows" "$OUT" "Stale rows"

echo "================ 4. clean: the rows to remove, and where"
mkdb
row "$SCREEN" "$H/.local/share/claude/versions/2.1.354" 2 1
row "$FDA" /nix/store/abc-tmux-3.8/bin/tmux 2 1
row "$FDA" "$T/gone/helper" 2 1
: > "$T/still-here"; row "$FDA" "$T/still-here" 2 1
row "$AX" org.example.goneapp 2
row "$AX" org.example.present 2; echo org.example.present > "$T/apps"
row "$AX" com.apple.something 2
row "$FDA" org.example.fleet.tmux 2
row "$FDA" com.anthropic.claude-code 2
P clean
is "exit 0" "$RC" 0
has "a Claude Code version file is listed by the name the pane shows" "$OUT" '"2.1.354"   one version of Claude Code'
has "  under the pane it is in" "$OUT" "Privacy & Security > Screen & System Audio Recording"
has "  with the link that opens it" "$OUT" "com.apple.preference.security?Privacy_ScreenCapture"
has "a store path is listed" "$OUT" '"tmux"   one build in the Nix store'
has "a path whose file is gone is listed" "$OUT" '"helper"   the file is gone'
hasnt "a path whose file is there is not" "$OUT" "still-here"
has "a bundle id no app has is listed" "$OUT" "org.example.goneapp   no app on this Mac has this bundle id"
has "  with the command that may remove it, said not to be measured" "$OUT" "tccutil reset Accessibility org.example.goneapp   (not measured"
hasnt "a bundle id with an app is not listed" "$OUT" "org.example.present"
hasnt "Apple's own ids are not looked at" "$OUT" "com.apple.something"
hasnt "an identity app's row is never stale" "$OUT" "org.example.fleet.tmux"
hasnt "nor is Anthropic's" "$OUT" "com.anthropic.claude-code"
has "it says a path row cannot be removed by a command" "$OUT" "tccutil answers -10814"
P status
has "status counts them" "$OUT" "Stale rows: 4 (privacy clean"
touch "$T/no-spotlight"
P clean
hasnt "the bundle-id lookup does not answer: no app is called gone" "$OUT" "org.example.goneapp"
has "  the path rows are still listed" "$OUT" '"2.1.354"'
has "  and it says what was not looked for" "$OUT" "Spotlight does not answer by bundle id here"
rm -f "$T/no-spotlight"
mkdb; row "$FDA" org.example.fleet.tmux 2
P clean
has "nothing stale: said" "$OUT" "No stale row"
printf 'not a database\n' > "$DB"
P clean
is "the database unreadable: exit 1, since nothing could be listed" "$RC" 1

echo "================ 5. grant: what to grant, and the folders"
mkdb; rm -rf "$STATE"
row "$AX" com.anthropic.claude-code 2
P grant
is "exit 0" "$RC" 0
has "tmux: Full Disk Access with its pane" "$OUT" "Full Disk Access                   missing      Privacy & Security > Full Disk Access"
has "  or its folders, from the table of protected folders" "$OUT" "Google Drive"
has "  each with the feature that needs it" "$OUT" "(needed by filing)"
has "  iCloud Drive too" "$OUT" "iCloud Drive"
has "Fleet: Downloads, for the sweep" "$OUT" "(needed by downloadsSweep)"
has "Claude Sessions: Accessibility, in the section macOS 27.3 moved it to" "$OUT" "Accessibility                      missing      Privacy & Security > System & App Protection Override"
has "  and why its list is what it is" "$OUT" "what Anthropic's \"Claude Code\" entry holds"
has "the app to choose is named by its path" "$OUT" "$ROOT/tmux.app"
[ ! -e "$T/inside" ] && ok "nothing is read inside an app without --check" || bad "an app was run"
P grant fleet
has "one identity: only that one" "$OUT" "Fleet  [fleet]"
hasnt "  not the others" "$OUT" "[tmux]"
: > "$T/calls"; P grant claude --open
is "--open opens the pane of the first permission that is missing" "$(grep '^open' "$T/calls")" "open x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
: > "$T/calls"; P grant fleet --open
is "  Full Disk Access for the jobs" "$(grep '^open' "$T/calls")" "open x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
: > "$T/calls"; P grant
is "without --open nothing is opened" "$(grep -c '^open' "$T/calls")" 0
P grant nosuch; is "an identity nobody declared is refused" "$RC" 2
MIN="$T/paths-min.env"; printf "SC_IDENTITIES_SRC='%s'\nSC_FEATURES_OFF='safariSettings macosDefaults finderDefaults claudeCode claudeHive backups bootstrapCopy safariBridge wblock filing sshKeySync downloadsSweep'\n" "$SRC" > "$MIN"
PE="$MIN" P status
has "features that read no protected folder: tmux needs nothing" "$(line "$(block tmux)" "Full Disk Access")" "not needed"

echo "================ 6. grant --check: a folder grant is proved by a read inside the app"
rm -f "$T/inside"; rm -rf "$STATE"
ATTENDED=1 P grant fleet --check
is "exit 0" "$RC" 0
has "each folder is read" "$OUT" "readable     Google Drive"
grep -q "inside Fleet" "$T/inside" 2>/dev/null && ok "  inside the app, which is what macOS judges" || bad "the read did not go through the app"
has "all readable: remembered as ok" "$(cat "$STATE/fleet.folders" 2>/dev/null)" "ok"
P status
has "status then says Full Disk Access is not needed, and when that was read" "$(line "$(block Fleet)" "Full Disk Access")" "not needed (its folders are allowed one by one; read $(date +%Y-%m-%d))"
P pending
hasnt "  and pending has no item for Fleet" "$OUT" "Fleet"
chmod 000 "$T/drive"
ATTENDED=1 P grant fleet --check
has "a folder macOS refuses: refused" "$OUT" "refused      Google Drive"
has "  remembered with its name" "$(cat "$STATE/fleet.folders")" "refused"
P status
has "  status names it" "$(block Fleet)" "refused on $(date +%Y-%m-%d): Google Drive"
has "  and Full Disk Access is missing again" "$(line "$(block Fleet)" "Full Disk Access")" "missing"
chmod 755 "$T/drive"
rm -rf "$STATE"; rm -f "$T/inside"
ATTENDED=0 P grant fleet --check
has "nobody there to answer macOS: the folders it asks about are not read" "$OUT" "not checked  Google Drive"
[ ! -e "$T/inside" ] && ok "  nothing ran inside the app" || bad "a folder was read with nobody there"
[ ! -e "$STATE/fleet.folders" ] && ok "  and nothing is remembered" || bad "an answer was remembered without a read"
rm -rf "$ROOT/Fleet.app"
ATTENDED=1 P grant fleet --check
has "the app not installed: said, nothing read" "$OUT" "not installed, so nothing can be read inside it"
install Fleet

echo "================ 7. pending"
mkdb; rm -rf "$STATE"; : > "$T/apps"
row "$AX" com.anthropic.claude-code 2
row "$SCREEN" "$H/.local/share/claude/versions/2.1.354" 2 1
P pending
hasnt "a row named after a Claude Code version is not an item here: pending lists those already" "$OUT" "privacy clean"
row "$FDA" "$T/gone/helper" 2 1
P pending
is "exit 0" "$RC" 0
has "a missing grant is an item with the command that shows what to do" "$OUT" "Grant the app tmux: Full Disk Access	privacy grant tmux --open"
has "  Claude Sessions: what Anthropic's entry holds" "$OUT" "Grant the app Claude Sessions: Accessibility	privacy grant claude --open"
has "rows for files or apps that are gone are one item" "$OUT" "1 privacy rows for files or apps that are gone, to remove by hand	privacy clean"
is "every line is a title, a tab and a command" "$(printf '%s\n' "$OUT" | awk -F'\t' 'NF != 2' | wc -l | tr -d ' ')" 0
mkdb
row "$FDA" org.example.fleet.tmux 2; row "$FDA" org.example.fleet.fleet 2
P pending
is "everything granted, nothing stale: no item" "$OUT" ""
rm -rf "$ROOT/tmux.app"
P pending
has "an app that is not installed is an item" "$OUT" "The identity app tmux is not installed yet	identity-install"
install tmux
printf 'not a database\n' > "$DB"
P pending
is "the database unreadable: no item that doing what it says could not clear" "$OUT" ""
PE="$T/none.env" P pending
is "the toggle off: silent, exit 0" "$RC/$OUT" "0/"
PE="$T/none.env" P status
has "status with the toggle off says so" "$OUT" "No identity app is declared on this Mac"

# The drop-in pending-setup runs: it finds privacy.sh beside itself.
mkdb; row "$AX" com.anthropic.claude-code 2
out="$(env -i HOME="$H" PATH="/usr/bin:/bin:/usr/sbin:/sbin" SC_PATHS_ENV="$T/paths.env" SC_IDENTITY_APP_ROOT="$ROOT" \
  SC_IDENTITY_TCC_DB="$DB" SC_IDENTITY_STATE_DIR="$STATE" SC_DA_ROOT="$T/root" TMUX_BIN="$T/bin/tmux" \
  PRIVACY_PS="$T/bin/ps" PRIVACY_APP_OF="$T/bin/app-of" /bin/bash "$W/scripts/pending-identities.sh" 2>&1 </dev/null)"; rc=$?
is "the pending drop-in exits 0" "$rc" 0
has "  and prints the items" "$out" "privacy grant claude --open"

echo "================ 8. how it is called"
P --help; is "--help: exit 0" "$RC" 0
has "  and its use" "$OUT" "Usage: privacy"
P status --nope; is "an unknown flag is refused" "$RC" 2
P frobnicate; is "an unknown command is refused" "$RC" 2
P status --open; is "--open outside grant is refused" "$RC" 2
P clean extra; is "a stray word is refused" "$RC" 2

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
