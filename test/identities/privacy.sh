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
# table [claude flags]: sessions move to the claude app only where asked for.
table() { printf 'tmux\torg.example.fleet.tmux\t-\ttmux\nclaude\torg.example.fleet.claude\t%s\tClaude Sessions\nfleet\torg.example.fleet.fleet\trestricted\tFleet\n' "${1:-sessions}" > "$SRC/identities.tsv"; }
table
# A Mac whose enabled features read the cloud Drive (filing), iCloud Drive
# (the SSH key copy) and, for the sweep, Downloads and the Desktop.
cat > "$T/paths.env" <<EOF
SC_IDENTITIES_SRC='$SRC'
SC_MY_DRIVE='$T/drive'
SC_ICLOUD='$T/icloud'
SC_LABEL_PREFIX='org.example.fleet'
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
  /usr/bin/sqlite3 "$DB" "CREATE TABLE access (service TEXT NOT NULL, client TEXT NOT NULL, client_type INTEGER NOT NULL, auth_value INTEGER NOT NULL, auth_reason INTEGER NOT NULL DEFAULT 4, csreq BLOB);"
}
# row <service> <client> <auth_value> [client_type] [certificate]: the stored
# requirement holds the certificate's bytes, as macOS keeps it.
LEAF=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; OLDLEAF=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
row() { /usr/bin/sqlite3 "$DB" "INSERT INTO access (service, client, client_type, auth_value, csreq) VALUES ('$1', '$2', ${4:-0}, $3, X'fade0c00${5:-$LEAF}00');"; }
cat > "$T/bin/codesign" <<EOF
#!/bin/sh
echo "designated => identifier \"org.example\" and certificate leaf = H\"\$(cat "$T/leaf")\""
EOF
printf '%s' "$LEAF" > "$T/leaf"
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
    SC_IDENTITY_CODESIGN="$T/bin/codesign" PRIVACY_APP_ROOTS="${APP_ROOTS-$T/apps-root}" \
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
# An identity that was declared once: fleet made that app and it is gone.
row "$AX" org.example.fleet.retired 2
# A helper that lives inside an installed app, which Spotlight does not list.
mkdir -p "$T/apps-root/Big.app/Contents/Frameworks/Big Helper.app/Contents"
cat > "$T/apps-root/Big.app/Contents/Frameworks/Big Helper.app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.example.big.helper</string></dict></plist>
EOF
row "$AX" org.example.big.helper 2
row "$AX" org.example.big.helper.other 2
P clean
is "exit 0" "$RC" 0
has "a Claude Code version file is listed by the name the pane shows" "$OUT" '"2.1.354"   one version of Claude Code'
has "  under the pane it is in" "$OUT" "Privacy & Security > Screen & System Audio Recording"
has "  with the link that opens it" "$OUT" "com.apple.preference.security?Privacy_ScreenCapture"
has "a store path is listed" "$OUT" '"tmux"   one build in the Nix store'
has "a path whose file is gone is listed" "$OUT" '"helper"   the file is gone'
hasnt "a path whose file is there is not" "$OUT" "still-here"
has "an app fleet made and no longer declares is a row to remove" "$OUT" "org.example.fleet.retired   an app fleet made"
has "  with the command that may remove it, said not to be measured" "$OUT" "tccutil reset Accessibility org.example.fleet.retired   (not measured"
# Not found is not gone: Spotlight lists almost no app that lives inside another.
hasnt "an app that lives inside an installed app is found there, and not listed at all" "$OUT" "org.example.big.helper "
notfound="$(printf '%s\n' "$OUT" | sed -n '/^NOT FOUND/,$p')"
has "an id no app was found for is under NOT FOUND, to check" "$notfound" "org.example.goneapp"
has "  an id that only begins like a found one is not taken for it" "$notfound" "org.example.big.helper.other"
has "  with the list it is in" "$(line "$notfound" org.example.goneapp)" "System & App Protection Override"
hasnt "  and no command is offered for an app that was only not found" "$OUT" "tccutil reset Accessibility org.example.goneapp"
is "  the only reset line is for the app known to be gone" "$(printf '%s\n' "$OUT" | grep -c 'tccutil reset')" 1
has "  and it says not found is not gone" "$OUT" "NOT FOUND, WHICH IS NOT THE SAME AS GONE"
hasnt "a bundle id with an app is not listed" "$OUT" "org.example.present"
hasnt "Apple's own ids are not looked at" "$OUT" "com.apple.something"
hasnt "an identity app's row is never stale" "$OUT" "org.example.fleet.tmux"
hasnt "nor is Anthropic's" "$OUT" "com.anthropic.claude-code"
has "it says a path row cannot be removed by a command" "$OUT" "tccutil answers -10814"
P status
has "status counts the rows known to be stale" "$OUT" "Stale rows: 4 (privacy clean"
has "  and, apart, the ones it did not look inside apps for" "$OUT" "Rows of apps Spotlight does not list: 3 (privacy clean looks inside"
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
has "  and why its list is what it is" "$OUT" "what the system database shows for Anthropic's \"Claude Code\" entry"
has "  and what that list cannot show" "$OUT" "NOT IN THE LIST, because macOS cannot be asked"
hasnt "  without the claim that nothing stops" "$OUT" "nothing that works today stops"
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
is "  none of the four" "$(printf '%s\n' "$OUT" | grep -c 'not checked ')" 4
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
# Silence here read as "all granted". What was last written down is used, and
# an app nothing is known about is named.
printf 'not a database\n' > "$DB"; rm -rf "$STATE"
P pending
has "the database unreadable and nothing remembered: it says it cannot tell, and of which apps" "$OUT" "Cannot tell from this terminal whether tmux, Claude Sessions, Fleet hold their grants"
has "  with the command that can" "$OUT" "	privacy status"
mkdir -p "$STATE"; printf '1\n' > "$STATE/tmux.granted"; printf 'ok\t1700000000\t\n' > "$STATE/fleet.folders"; printf '1\n' > "$STATE/claude-ready"
P pending
is "the database unreadable, every app last seen with its grants: no item" "$OUT" ""
printf '0\n' > "$STATE/tmux.granted"
P pending
has "  one last seen without: named" "$OUT" "whether tmux hold"
table -
rm -f "$STATE/claude-ready"; printf '1\n' > "$STATE/tmux.granted"
P pending
is "sessions not asked to move: Claude Sessions needs nothing, so nothing is untold" "$OUT" ""
table
# An app that did not run when a job last tried it.
mkdb; row "$FDA" org.example.fleet.tmux 2; row "$FDA" org.example.fleet.fleet 2
printf '1700000000\t137\tit did not start (exit 137): damaged, or blocked by macOS\n' > "$STATE/fleet.unusable"
P pending
has "an app that did not run when last tried is an item" "$OUT" "The identity app Fleet did not run when last tried (it did not start (exit 137)"
has "  with the command that puts it back" "$OUT" "	identity-install"
P status
has "  and status says so in its block" "$(block Fleet)" "DID NOT RUN when last tried ($(/bin/date -r 1700000000 +%Y-%m-%d))"
rm -f "$STATE/fleet.unusable"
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

echo "================ 8. a grant made for another signature, the opt-in, and a restricted app"
mkdb; rm -rf "$STATE"
row "$FDA" org.example.fleet.fleet 2 0 "$OLDLEAF"
row "$FDA" org.example.fleet.tmux 2
row "$AX" com.anthropic.claude-code 2
P status
has "a row made for the certificate the app had before: not called granted" "$(line "$(block Fleet)" "Full Disk Access")" "granted to an older signature of the app"
has "  while a row for the present one is" "$(line "$(block tmux)" "Full Disk Access")" "granted"
hasnt "  " "$(line "$(block tmux)" "Full Disk Access")" "older signature"
has "  and what goes through the app runs by itself until it is granted again" "$(block Fleet)" "runs by itself, as before"
P pending
has "  pending asks for it again" "$OUT" "Grant the app Fleet: Full Disk Access"
/usr/bin/sqlite3 "$DB" "DELETE FROM access WHERE client = 'org.example.fleet.fleet';"; row "$FDA" org.example.fleet.fleet 2
P status
has "granted under the present signature: what goes through it runs inside" "$(block Fleet)" "runs inside the app"
has "status says the app runs only what it was built with" "$(block Fleet)" "runs only the"
has "  and that the other two run anything" "$(block tmux)" "runs any command it is given, like a terminal"
table -
P status
has "sessions not asked to move: status says they stay, and why" "$OUT" "is off (sc.identities.claude.claudeSessions)"
has "  and Claude Sessions is asked for nothing" "$(line "$(block "Claude Sessions")" "Accessibility")" "not needed"
P grant claude
has "  grant says the same" "$OUT" "Sessions do not move to this app"
P pending
hasnt "  and pending has no item for it" "$OUT" "Claude Sessions"
table
# The list a restricted app was built with is shown, and its check goes
# through the one command on it.
mkdir -p "$ROOT/Fleet.app/Contents/Resources"
printf '/nix/store/abc123-source/scripts/filing-sweep.sh\n/nix/store/abc123-source/scripts/git-wip-backup.sh\t--weekly\n PATH=/usr/bin\n' > "$ROOT/Fleet.app/Contents/Resources/allowed-commands"
P grant fleet
has "grant lists what a restricted app runs" "$OUT" "source/scripts/git-wip-backup.sh --weekly"
hasnt "  without the variables sealed beside a command" "$OUT" "PATH=/usr/bin"
rm -f "$T/inside-args"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/inside-args"\nexec "$@"\n' "$T" > "$ROOT/Fleet.app/Contents/MacOS/Fleet"
ATTENDED=1 P grant fleet --check
has "the folder check runs inside the app as one fixed command" "$(cat "$T/inside-args")" "$W/scripts/privacy.sh probe-folders fleet attended"
is "  and nothing else is asked of the app" "$(grep -c . "$T/inside-args")" 1
printf '#!/bin/sh\necho "identity-host: refused" >&2\nexit 126\n' > "$ROOT/Fleet.app/Contents/MacOS/Fleet"
rm -rf "$STATE"
ATTENDED=1 P grant fleet --check
has "an app that refuses the check (built for another copy of the scripts): said" "$OUT" "the app refused the check"
[ ! -e "$STATE/fleet.folders" ] && ok "  and nothing is remembered" || bad "a refused check was remembered"
install Fleet
P probe-folders fleet extra junk; is "probe-folders with words it does not know is refused" "$RC" 2

echo "================ 9. how it is called"
P --help; is "--help: exit 0" "$RC" 0
has "  and its use" "$OUT" "Usage: privacy"
P status --nope; is "an unknown flag is refused" "$RC" 2
P frobnicate; is "an unknown command is refused" "$RC" 2
P status --open; is "--open outside grant is refused" "$RC" 2
P clean extra; is "a stray word is refused" "$RC" 2

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
