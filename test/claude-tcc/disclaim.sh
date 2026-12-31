#!/usr/bin/env bash
# Whose privacy grants a session uses: every launch of the verified bundle
# goes through `disclaim-exec`, and nothing else does.
#
# Inside tmux a process answers to the tmux server, not to the terminal, so a
# session in a pane had neither the terminal's grants nor Claude Code's
# (scripts/lib/claude-bin.sh, `sc_claude_disclaim`, has the measurement). The
# launcher therefore starts ClaudeCode.app's executable through a helper that
# makes it its own responsible process. Three things are held here:
#
#   1. the decision (`sc_claude_disclaim`): the bundle path and only the
#      bundle path, the opt-out, the helper seam, and that a missing helper is
#      an unchanged launch;
#   2. the call sites, driven for real against a helper stub that records its
#      arguments and then execs them: claude-launch's session, naming,
#      remote-control (both branches) and --dry-run paths, and claude-team;
#   3. the helper itself, compiled from helpers/disclaim-exec.c with the
#      system compiler (SKIPped where there is none): it keeps the pid, the
#      arguments, the environment and the exit status, and a program that does
#      not exist is 127 with a message, never a hang.
#
# What cannot be asserted offline is the attribution itself: that is the
# privacy daemon's decision, read from its log on a real Mac
# (`log show --predicate 'process == "tccd"'`, AUTHREQ_ATTRIBUTION).
#
# Nothing here touches the real ~/.local/share/claude or the real Claude
# Code: HOME, PATH and CLAUDE_TCC_ROOT are inside mktemp, `codesign` is a
# stub, and SC_DISCLAIM_EXEC names the stub so the installed helper is never
# reached.
#
#   bash test/claude-tcc/disclaim.sh
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAUNCH="$W/scripts/claude-launch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }

mkdir -p "$T/bin" "$T/home" "$T/root/versions" "$T/proj dir"
export HOME="$T/home"
# shellcheck source=guard.sh
. "$(dirname "${BASH_SOURCE[0]}")/guard.sh"
guard_claude_root "$T/root" "$HOME/.local/share/claude"
unset XDG_CACHE_HOME CLAUDE_TCC_INHERIT
# The per-version bundles are opt-in; these cases are about the path through
# one, so the fixture opts in.
unset XDG_CONFIG_HOME
mkdir -p "$HOME/.config/system-config"; : > "$HOME/.config/system-config/claude-bundles"
# The helper is for a session inside tmux: this world is one unless a case
# says otherwise. Nothing here talks to a tmux server.
export TMUX="$T/tmux.sock,1,0"
export CLAUDE_CONFIG_DIR="$T/home/.claude"
mkdir -p "$CLAUDE_CONFIG_DIR"

cat > "$T/root/versions/1.0.0" <<'EOF'
#!/bin/sh
[ "$1" = "agents" ] && { printf '[]\n'; exit 0; }
[ "$1" = "--version" ] && { printf '1.0.0 (stub)\n'; exit 0; }
printf 'RAN FROM %s ARGS %s\n' "$0" "$*"
[ "$1" = "remote-control" ] && [ "$2" = "-c" ] && [ -f "$CONTINUE_FAILS" ] && exit 1
exit 0
EOF
chmod 755 "$T/root/versions/1.0.0"
ln -sf "$T/root/versions/1.0.0" "$T/bin/claude"
export CONTINUE_FAILS="$T/continue-fails"

cat > "$T/bin/codesign" <<EOF
#!/bin/sh
[ -f "$T/genuine" ] || { echo "code object is not signed at all" >&2; exit 1; }
printf 'designated => identifier "com.anthropic.claude-code" and anchor apple generic and certificate leaf[subject.OU] = Q6L2SF6YDW\n'
EOF
chmod 755 "$T/bin/codesign"
: > "$T/genuine"

cat > "$T/bin/claude-tcc" <<EOF
#!/bin/sh
exec env CLAUDE_TCC_ROOT="$T/root" bash "$W/scripts/claude-tcc.sh" "\$@"
EOF
chmod 755 "$T/bin/claude-tcc"

# The helper stub: one line per call with its pid and its arguments, then the
# exec the real one performs. Kept OUT of PATH, so only SC_DISCLAIM_EXEC can
# reach it and a case that unsets the seam proves the PATH lookup separately.
mkdir -p "$T/helper"
HLOG="$T/helper.log"
cat > "$T/helper/disclaim-exec" <<EOF
#!/bin/sh
printf 'HELPER pid=%s' "\$\$" >> "$HLOG"
for a in "\$@"; do printf ' [%s]' "\$a" >> "$HLOG"; done
printf '\n' >> "$HLOG"
exec "\$@"
EOF
chmod 755 "$T/helper/disclaim-exec"
export SC_DISCLAIM_EXEC="$T/helper/disclaim-exec"

export PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# What a launch execs here: the per-version bundle, or Anthropic's on a temp
# volume that cannot clone.
BUNDLE="$T/root/ClaudeCode.app/Contents/MacOS/claude"
if /bin/df -T apfs "$T" >/dev/null 2>&1; then
  BUNDLE="$T/root/bundles/1.0.0/ClaudeCode.app/Contents/MacOS/claude"
else
  echo "NOTE: this temp directory cannot clone (not APFS): the bundle here is Anthropic's"
fi
# A bundle already built is not checked for its signature again, and a refused
# version stays refused: forget both whenever `genuine` changes.
forget_bundles() { rm -rf "$T/root/bundles"; }
cd "$T/proj dir" || exit 1

launch()  { : > "$HLOG"; bash "$LAUNCH" "$@" 2>"$T/err"; }
tlaunch() { : > "$HLOG"; /usr/bin/python3 "$W/test/claude-tcc/ptyrun.py" bash "$LAUNCH" "$@"; }
helper_calls() { wc -l < "$HLOG" | tr -d ' '; }

echo "================ the decision: the bundle, and only the bundle ================"
decide() {   # decide <bin> -- prints what sc_claude_disclaim chose, or "none"
  bash -c '. "$1"; sc_claude_disclaim "$2"; printf "%s\n" "${SC_CLAUDE_DISCLAIM:-none}"' _ \
    "$W/scripts/lib/claude-bin.sh" "$1"
}
is "the bundle executable is started through the helper" \
   "$(decide "/Users/x/.local/share/claude/ClaudeCode.app/Contents/MacOS/claude")" "$SC_DISCLAIM_EXEC"
is "so is a per-version bundle's" \
   "$(decide "/Users/x/.local/share/claude/bundles/2.1.0/ClaudeCode.app/Contents/MacOS/claude")" "$SC_DISCLAIM_EXEC"
is "a bare claude is not"                 "$(decide claude)" "none"
is "a versions/<x.y.z> fallback is not"   "$(decide "/Users/x/.local/share/claude/versions/2.1.341")" "none"
is "a Nix store claude is not"            "$(decide "/nix/store/abc-claude-code/bin/claude")" "none"
is "another app's claude is not"          "$(decide "/Applications/Other.app/Contents/MacOS/claude")" "none"
is "no argument is not"                   "$(decide "")" "none"
is "outside tmux the bundle is not either: a plain window keeps the terminal's grants" \
   "$(unset TMUX; decide "/x/ClaudeCode.app/Contents/MacOS/claude")" "none"
is "an empty TMUX is outside tmux" \
   "$(TMUX="" decide "/x/ClaudeCode.app/Contents/MacOS/claude")" "none"
is "CLAUDE_TCC_INHERIT=1 keeps the old behaviour" \
   "$(CLAUDE_TCC_INHERIT=1 decide "/x/ClaudeCode.app/Contents/MacOS/claude")" "none"
is "CLAUDE_TCC_INHERIT=0 does not" \
   "$(CLAUDE_TCC_INHERIT=0 decide "/x/ClaudeCode.app/Contents/MacOS/claude")" "$SC_DISCLAIM_EXEC"
is "an empty seam means no helper" \
   "$(SC_DISCLAIM_EXEC="" decide "/x/ClaudeCode.app/Contents/MacOS/claude")" "none"
is "a helper that is not there means no helper" \
   "$(SC_DISCLAIM_EXEC="$T/no-such-helper" decide "/x/ClaudeCode.app/Contents/MacOS/claude")" "none"
is "a relative helper is refused (a launch may cd first)" \
   "$(cd "$T/helper" && SC_DISCLAIM_EXEC="disclaim-exec" decide "/x/ClaudeCode.app/Contents/MacOS/claude")" "none"
is "with no seam, the helper on PATH is used" \
   "$(unset SC_DISCLAIM_EXEC; PATH="$T/helper:$PATH" decide "/x/ClaudeCode.app/Contents/MacOS/claude")" \
   "$T/helper/disclaim-exec"
: > "$T/not-exec"
is "a helper that is not executable means no helper" \
   "$(SC_DISCLAIM_EXEC="$T/not-exec" decide "/x/ClaudeCode.app/Contents/MacOS/claude")" "none"

echo
echo "================ claude-launch: a session runs through the helper ================"
out="$(launch -p 'hello there')"
printf '  %s\n' "$out"
has "the session still runs from the bundle"   "$out" "RAN FROM $BUNDLE"
has "its arguments are untouched"              "$out" "ARGS -p hello there"
is  "the helper was called once"               "$(helper_calls)" "1"
has "with the bundle as the program"           "$(cat "$HLOG")" " [$BUNDLE]"
has "and an argument with a space kept whole"  "$(cat "$HLOG")" " [hello there]"

echo
echo "================ the interactive naming and colour paths ================"
out="$(tlaunch 'fix the dock pins')"
has "the named launch runs the bundle"         "$out" "RAN FROM $BUNDLE"
has "through the helper, name first"           "$(cat "$HLOG")" " [$BUNDLE] [-n] [fix-the-dock-pins]"
out="$(tlaunch)"
has "the colour launch runs the bundle"        "$out" "RAN FROM $BUNDLE"
is  "through the helper"                       "$(helper_calls)" "1"
has "with its /color message"                  "$(cat "$HLOG")" "[/color "

echo
echo "================ --dry-run says so and starts nothing ================"
out="$(launch --dry-run -p hello)"
has "the report names the helper"   "$out" "as its own responsible process for privacy grants ($SC_DISCLAIM_EXEC)"
is  "and the helper is not run"     "$(helper_calls)" "0"
hasnt "nor the session"             "$out" "RAN FROM"
out="$(CLAUDE_TCC_INHERIT=1 launch --dry-run -p hello)"
hasnt "with the opt-out the report does not" "$out" "responsible process"
out="$(launch --remote --dry-run)"
has "the remote-control report names it too" "$out" "as its own responsible process for privacy grants ($SC_DISCLAIM_EXEC)"
has "above the command it would run"         "$out" "$BUNDLE remote-control"
is  "and runs nothing"                       "$(helper_calls)" "0"

echo
echo "================ remote-control: a named start and a reattach ================"
out="$(launch --remote)"
has "a named start runs the bundle"            "$out" "RAN FROM $BUNDLE ARGS remote-control"
has "through the helper"                       "$(cat "$HLOG")" " [$BUNDLE] [remote-control]"
slugdir="$CLAUDE_CONFIG_DIR/projects/$(printf '%s' "$PWD" | tr -c 'a-zA-Z0-9_-' '-')"
mkdir -p "$slugdir"; : > "$slugdir/session.jsonl"
out="$(launch --remote)"
has "a reattach runs the bundle"               "$out" "RAN FROM $BUNDLE ARGS remote-control -c"
has "through the helper"                       "$(cat "$HLOG")" " [$BUNDLE] [remote-control] [-c]"
is  "once"                                     "$(helper_calls)" "1"
# A reattach that fails at once falls through to the named start: two starts,
# both through the helper.
: > "$CONTINUE_FAILS"
out="$(launch --remote)"
rm -f "$CONTINUE_FAILS"
is  "a failed reattach and the start after it both go through the helper" "$(helper_calls)" "2"
rm -rf "$slugdir"

echo
echo "================ what is never started through the helper ================"
# An unverifiable bundle: the launcher falls back to the version-named binary,
# which has no stable identity to answer with.
rm -f "$T/genuine"; forget_bundles
out="$(launch -p hello)"
has "an unverified bundle falls back to the resolved binary" "$out" "RAN FROM $T/root/versions/1.0.0"
is  "and that binary is not disclaimed"        "$(helper_calls)" "0"
: > "$T/genuine"; forget_bundles
out="$(CLAUDE_TCC_INHERIT=1 launch -p hello)"
has "CLAUDE_TCC_INHERIT=1: the bundle still runs" "$out" "RAN FROM $BUNDLE"
is  "without the helper"                       "$(helper_calls)" "0"
out="$(unset TMUX; launch -p hello)"
has "outside tmux: the bundle still runs"      "$out" "RAN FROM $BUNDLE ARGS -p hello"
is  "without the helper"                       "$(helper_calls)" "0"
out="$(unset TMUX; launch --dry-run -p hello)"
hasnt "and --dry-run does not name one"        "$out" "responsible process"
out="$(SC_DISCLAIM_EXEC="$T/no-such-helper" launch -p hello)"
has "a missing helper never fails the launch"  "$out" "RAN FROM $BUNDLE ARGS -p hello"
is  "nothing on stderr about it"               "$(cat "$T/err")" ""

echo
echo "================ claude-team ================"
: > "$HLOG"
out="$(bash "$W/scripts/claude-team.sh" 2>/dev/null)"
has "the teammate session runs the bundle"     "$out" "RAN FROM $BUNDLE ARGS --teammate-mode"
has "through the helper"                       "$(cat "$HLOG")" " [$BUNDLE] [--teammate-mode]"
: > "$HLOG"
out="$(CLAUDE_TCC_INHERIT=1 bash "$W/scripts/claude-team.sh" 2>/dev/null)"
has "with the opt-out it still runs"           "$out" "RAN FROM $BUNDLE"
is  "without the helper"                       "$(helper_calls)" "0"
# A value left in the environment by a parent launcher is not a decision.
: > "$HLOG"
out="$(CLAUDE_TCC_INHERIT=1 SC_CLAUDE_DISCLAIM="$SC_DISCLAIM_EXEC" bash "$W/scripts/claude-team.sh" 2>/dev/null)"
has "an inherited SC_CLAUDE_DISCLAIM is ignored: it still runs" "$out" "RAN FROM $BUNDLE"
is  "and nothing is put in front of it"        "$(helper_calls)" "0"

echo
echo "================ claude-tcc status and grant say which world this Mac is in ================"
# The report asks the same function the launcher asks, as if from a pane, so
# it cannot promise an identity the launcher would not give. It is run from
# outside tmux here on purpose: the answer is about the Mac, not this shell.
st() { ( unset TMUX; CLAUDE_TCC_DB="$T/no-tcc.db" claude-tcc status 2>/dev/null ); }
out="$(st)"
has "with the helper: sessions inside tmux answer to the bundle" "$out" "headless and --bg sessions, and every session the launchers start inside tmux"
has "a plain window is still the terminal's"                  "$out" "interactive     : com.apple.Terminal for a session in a plain window"
has "and a command typed in a pane is named as nobody's"      "$out" "a command typed in a tmux pane answers to the tmux binary"
out="$(SC_DISCLAIM_EXEC="" st)"
has "without it: headless sessions only, and why"            "$out" "headless and --bg sessions only (disclaim-exec is not installed"
has "and inside tmux a session is the tmux binary's"         "$out" "inside tmux a session answers to the tmux binary"
out="$(CLAUDE_TCC_INHERIT=1 st)"
has "the opt-out is named as the reason"                     "$out" "CLAUDE_TCC_INHERIT=1 is set here"
# A bundle that is not there: the launchers run the raw binary, with no helper.
rm -f "$T/genuine"; forget_bundles
out="$(st)"
has "no bundle: the report does not promise its identity"    "$out" "no session answers to it until the bundle is there and starts"
hasnt "in so many words"                                     "$out" "start inside tmux"
: > "$T/genuine"
claude-tcc refresh >/dev/null 2>&1 || true
# CLAUDE_TCC_NO_OPEN: `grant` opens System Settings panes, and a test must not.
out="$(CLAUDE_TCC_NO_OPEN=1 claude-tcc grant </dev/null 2>/dev/null | head -4)"
has "grant names the bundle for sessions inside tmux"        "$out" "every headless session, and every session the launchers start inside tmux"
has "and Terminal for a plain window"                        "$out" "a session in a plain Terminal window inherits its grants"

echo
echo "================ a Mac that starts pane sessions inside an app: the grants are the app's ================"
# sc.identities.claude.claudeSessions with the app installed. What a person is
# asked to grant, and what counts as missing, is then the app's: asking for
# Anthropic's entry would have them grant twice, and would ask again for an
# entry they removed once sessions had moved. A scratch table, a scratch app
# that answers --probe and a fixture privacy database; the app's rows carry
# the certificate its "signature" reports, as macOS stores them.
ID="$T/id"; IDROOT="$ID/Applications/Fleet"; IDDB="$ID/TCC.db"
LEAF=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; OLDLEAF=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
APPID=org.example.fleet.claude; ANTHROPIC=com.anthropic.claude-code
mkdir -p "$ID/src"
idtable() { printf 'claude\t%s\t%s\tClaude Sessions\n' "$APPID" "${1:-sessions}" > "$ID/src/identities.tsv"; }
printf '#!/bin/sh\necho "designated => identifier \\"%s\\" and certificate leaf = H\\"%s\\""\n' "$APPID" "$LEAF" > "$ID/codesign"
chmod 755 "$ID/codesign"
idapp() {
  local exe="$IDROOT/Claude Sessions.app/Contents/MacOS/Claude Sessions"
  mkdir -p "$(dirname "$exe")"
  printf '#!/bin/sh\n[ "$1" = --probe ] && exit 0\nexec "$@"\n' > "$exe"; chmod 755 "$exe"
}
iddb() {
  rm -rf "$IDDB" "$ID/state"
  /usr/bin/sqlite3 "$IDDB" "CREATE TABLE access (service TEXT NOT NULL, client TEXT NOT NULL, client_type INTEGER NOT NULL, auth_value INTEGER NOT NULL, auth_reason INTEGER NOT NULL DEFAULT 4, csreq BLOB);"
}
# idrow <service> <client> <auth_value> [certificate]
idrow() { /usr/bin/sqlite3 "$IDDB" "INSERT INTO access (service, client, client_type, auth_value, csreq) VALUES ('kTCCService$1', '$2', 0, $3, X'fade0c00${4:-$LEAF}00');"; }
# As the Mac, not as this shell: outside tmux, every identity seam on scratch.
# The helper is found on PATH here, as on a Mac: with SC_DISCLAIM_EXEC set the
# launchers do not look for the app at all.
idrun() {
  ( unset TMUX SC_DISCLAIM_EXEC
    PATH="$T/helper:$PATH" SC_IDENTITIES_SRC="$ID/src" SC_IDENTITY_APP_ROOT="$IDROOT" SC_IDENTITY_STATE_DIR="$ID/state" \
      SC_IDENTITY_CODESIGN="$ID/codesign" CLAUDE_TCC_DB="$IDDB" CLAUDE_TCC_NO_OPEN=1 claude-tcc "$@" </dev/null 2>/dev/null )
}
line() { printf '%s\t%s\t%s\t' "$1" "$2" "$3"; }   # state, permission, who: the start of a porcelain line

idtable; idapp; iddb
out="$(idrun status --porcelain)"
has "nothing granted yet: Full Disk Access is missing for the app"    "$out" "$(line missing 'Full Disk Access' 'Claude Sessions')"
has "  and so is Accessibility"                                       "$out" "$(line missing 'Accessibility' 'Claude Sessions')"
has "  a prompt-only permission stays listed and is no step"          "$out" "$(line unasked 'Sending keystrokes and clicks' 'Claude Sessions')"
hasnt "  Anthropic's entry is not asked for"                          "$out" "$(printf '\tClaude Code\t')"
has "  Terminal is asked for as it always was"                        "$out" "$(line missing 'Full Disk Access' 'Terminal')"

idrow SystemPolicyAllFiles "$APPID" 2
idrow Accessibility "$ANTHROPIC" 2
idrow ScreenCapture "$APPID" 0
out="$(idrun status --porcelain)"
has "the app holds one: granted, under its name"                      "$out" "$(line granted 'Full Disk Access' 'Claude Sessions')"
has "one only Anthropic's entry holds: sessions have it today"        "$out" "$(line granted 'Accessibility' 'Claude Code')"
hasnt "  so it is not missing (the move is \`privacy pending\`'s item)" "$out" "$(printf '\tAccessibility\tClaude Sessions\t')"
has "one switched off for the app: denied, under its name"            "$out" "$(line denied 'Screen & System Audio Recording' 'Claude Sessions')"
hasnt "  nothing is missing for Anthropic's entry"                    "$out" "$(printf 'missing\tFull Disk Access\tClaude Code\t')"
out="$(idrun status)"
has "status: sessions stay on Anthropic's entry until the app is ready" "$out" 'start inside the app "Claude Sessions" once it is ready: privacy status'
has "  and names the app beside what it holds"                        "$out" "granted    Full Disk Access — Claude Sessions"
is "pane-client: Anthropic's entry now, the app next" "$(idrun pane-client)" "$(printf 'Claude Code\tClaude Sessions')"

idrow Accessibility "$APPID" 2
out="$(idrun status)"
has "the app holds what Anthropic's entry holds: sessions are the app's" "$out" 'answers to the app "Claude Sessions"'
is "pane-client: the app, and no move left" "$(idrun pane-client)" "$(printf 'Claude Sessions\t')"

# Rows made for the certificate the app was signed with before this Mac's was
# made again: the list says allowed and macOS refuses.
iddb; idrow SystemPolicyAllFiles "$APPID" 2 "$OLDLEAF"
out="$(idrun status --porcelain)"
has "a grant made for an earlier signature is not a grant"            "$out" "$(line missing 'Full Disk Access' 'Claude Sessions')"
has "  and status says what to do with the row"                       "$(idrun status)" "OLD ROW    Full Disk Access — Claude Sessions (switched on for an older signature"

iddb
out="$(idrun grant)"
has "grant: three identities, the app for sessions inside tmux"       "$out" "$IDROOT/Claude Sessions.app  — every session the launchers start inside tmux"
has "  Anthropic's entry is left with the headless sessions"          "$out" "— headless and --bg sessions"
has "  each list is asked for Terminal and the app"                   "$out" "1. Full Disk Access — add Terminal and Claude Sessions"
hasnt "  and not for Anthropic's entry"                               "$out" "add Terminal and Claude Code"
is "  three lists name the two: Full Disk Access, Accessibility, Screen Recording" \
   "$(printf '%s\n' "$out" | grep -c 'add Terminal and Claude Sessions')" "3"
has "  the Screen Recording list too, Terminal included"              "$out" "4. Screen & System Audio Recording — add Terminal and Claude Sessions with the '+' button."
has "  what to do with a row for an older signature is said"          "$out" "remove it with '-'"
has "  which is added only for what headless sessions should hold"    "$out" 'add it to a list only for what headless sessions should hold'

# Not asked for, or asked for and not installed yet: as it was.
idtable -
out="$(idrun status --porcelain)"
has "the move is not asked for: Anthropic's entry is the one to grant" "$out" "$(line missing 'Full Disk Access' 'Claude Code')"
hasnt "  and the app is not named"                                    "$out" "Claude Sessions"
has "  grant asks for Anthropic's entry"                              "$(idrun grant)" "1. Full Disk Access — add Terminal and Claude Code"
is "  pane-client: Anthropic's entry" "$(idrun pane-client)" "$(printf 'Claude Code\t')"
# ... and nothing of a bundle is looked at for a Mac that did not ask: the
# report is bounded by `pending`, and a signature check has no bound of its own.
# (Without per-version bundles, so that the bundle looked at is Anthropic's,
# whose signature is what gets checked.)
BON="$HOME/.config/system-config/claude-bundles"; rm -f "$BON"
mv "$T/bin/codesign" "$T/bin/codesign.real"
printf '#!/bin/sh\necho called >> "%s/codesign.log"\nexec "%s/bin/codesign.real" "$@"\n' "$T" "$T" > "$T/bin/codesign"; chmod 755 "$T/bin/codesign"
: > "$T/codesign.log"; idrun status --porcelain >/dev/null
is "  the report checks no signature for it" "$(grep -c . "$T/codesign.log")" "0"
idtable
: > "$T/codesign.log"; idrun status --porcelain >/dev/null
check_called="$(grep -c . "$T/codesign.log")"
if [ "$check_called" -gt 0 ]; then ok "  (asked for, it does: the case above can tell)"; else bad "  (asked for, it does: the case above can tell)"; fi
mv "$T/bin/codesign.real" "$T/bin/codesign"; : > "$BON"
idtable -
idtable; rm -rf "$IDROOT"
out="$(idrun status --porcelain)"
has "asked for and not installed yet: still Anthropic's entry"        "$out" "$(line missing 'Full Disk Access' 'Claude Code')"

# The app is in play only where the launchers would start a session in it:
# not with the opt-out, and not where no bundle starts (a session then runs
# the raw binary). status, grant and pane-client say the same in each case.
# (Anthropic's entry holds nothing in this database, so the app holds all of
# it: sessions are the app's.)
idapp
is "the app is back: named again" "$(idrun pane-client)" "$(printf 'Claude Sessions\t')"
out="$(CLAUDE_TCC_INHERIT=1 idrun status --porcelain)"
has "CLAUDE_TCC_INHERIT=1: Anthropic's entry is the one reported"     "$out" "$(line missing 'Full Disk Access' 'Claude Code')"
hasnt "  and the app is not named"                                    "$out" "Claude Sessions"
is "  pane-client agrees" "$(CLAUDE_TCC_INHERIT=1 idrun pane-client)" "$(printf 'Claude Code\t')"
rm -f "$T/genuine" "$BON"
out="$(idrun status --porcelain)"
has "no bundle that starts: Anthropic's entry is the one reported"    "$out" "$(line missing 'Full Disk Access' 'Claude Code')"
hasnt "  and the app is not named"                                    "$out" "Claude Sessions"
has "  grant agrees"                                                  "$(idrun grant)" "1. Full Disk Access — add Terminal and Claude Code"
is "  and so does pane-client" "$(idrun pane-client)" "$(printf 'Claude Code\t')"
: > "$T/genuine"; : > "$BON"
claude-tcc refresh >/dev/null 2>&1 || true
is "the bundle is back: so is the app" "$(idrun pane-client)" "$(printf 'Claude Sessions\t')"

echo
echo "================ the helper itself (helpers/disclaim-exec.c) ================"
# /usr/bin/cc on a Mac without the developer tools is a stub that raises their
# install dialog; xcode-select answers without one.
CC=""
if /usr/bin/xcode-select -p >/dev/null 2>&1; then
  for c in /usr/bin/cc /usr/bin/clang; do
    [ -x "$c" ] && "$c" --version >/dev/null 2>&1 && { CC="$c"; break; }
  done
fi
if [ -z "$CC" ] || ! "$CC" -O2 -Wall -Wextra -Werror "$W/helpers/disclaim-exec.c" -o "$T/real-helper" 2>"$T/cc.err"; then
  printf '  SKIP  no working system compiler to build the helper with (%s)\n' "$(head -1 "$T/cc.err" 2>/dev/null)"
else
  R="$T/real-helper"
  # exec keeps the pid, and so must the helper: the launcher records its own
  # pid for the session's name, colour and MCP file before it execs.
  out="$(/bin/sh -c 'echo "$$"; exec "$0" /bin/sh -c "echo \$\$"' "$R")"
  is "the program keeps the helper's pid" "$(printf '%s\n' "$out" | sed -n 2p)" "$(printf '%s\n' "$out" | sed -n 1p)"
  is "arguments arrive whole, spaces and empty ones included" \
     "$("$R" /bin/sh -c 'printf "[%s]" "$@"' _ 'a b' '' 'c')" "[a b][][c]"
  is "the environment is kept" "$(MARK=kept-1 "$R" /usr/bin/printenv MARK)" "kept-1"
  is "stdin is kept" "$(printf 'through\n' | "$R" /bin/cat)" "through"
  "$R" /bin/sh -c 'exit 7'; is "the program's exit status is the helper's" "$?" "7"
  is "a program is found on PATH" "$("$R" sh -c 'echo found')" "found"
  "$R" "$T/no-such-program" 2>"$T/h.err"; rc=$?
  is "a program that does not exist is 127" "$rc" "127"
  has "and says which" "$(cat "$T/h.err")" "disclaim-exec: $T/no-such-program"
  "$R" "$T/not-exec" 2>/dev/null; is "a file that is not executable is 126" "$?" "126"
  "$R" 2>"$T/h.err"; is "no program is a usage error" "$?" "64"
  has "with the usage line" "$(cat "$T/h.err")" "usage: disclaim-exec PROGRAM"
  # The launcher end to end with the real helper in place of the stub.
  out="$(SC_DISCLAIM_EXEC="$R" launch -p 'hello there')"
  has "claude-launch through the real helper runs the bundle" "$out" "RAN FROM $BUNDLE ARGS -p hello there"
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
