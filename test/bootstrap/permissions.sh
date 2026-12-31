#!/usr/bin/env bash
# The permissions bootstrap and pending can READ rather than guess (2026-10-07).
# Every case runs the real scripts against a FIXTURE TCC database
# (CLAUDE_TCC_DB / PENDING_TCC_DB) and a scratch HOME, with the checkout's
# own claude-tcc on PATH, so nothing reads this Mac's privacy state, opens a
# pane or writes outside the scratch directory.
#
#   bash test/bootstrap/permissions.sh
# Variables set here are read inside the check strings.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BS="$W/scripts/bootstrap.sh"
# This Mac's own identity apps are not read: what claude-tcc reports depends
# on them. Set, even empty, this wins over paths.env (scripts/lib/identity.sh).
export SC_IDENTITIES_SRC=""
# Two hand-over cases pass a declared host's name, to show that no host's name
# decides anything: the work Mac's where the registry has one, else any.
# shellcheck disable=SC1091
. "$W/test/lib/hosts.sh" || { echo "SKIP: the host registry cannot be read (nix and jq are needed)"; exit 77; }
DECLARED="${REG_WORK:-$REG_ANY}"
# The app's bundle id is whatever the built app says, and bootstrap.sh reads it
# there: an invented one here, so an id typed into the script shows as rows it
# cannot find.
AS_ID=org.example.agentic-screens
PS="$W/scripts/pending-setup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

H="$T/home"; mkdir -p "$H"
STUB="$T/stub"; mkdir -p "$STUB"
ln -s "$W/scripts/claude-tcc.sh" "$STUB/claude-tcc"
BASE_PATH="/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin"
DB="$T/TCC.db"
db() {   # db <service|client|auth>...: a fresh fixture holding exactly these rows
  rm -f "$DB"
  /usr/bin/sqlite3 "$DB" "CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER, csreq BLOB);"
  local r s c a
  for r in "$@"; do
    IFS='|' read -r s c a <<<"$r"
    /usr/bin/sqlite3 "$DB" "INSERT INTO access (service, client, client_type, auth_value) VALUES ('$s','$c',0,$a);"
  done
}
garbage_db() { rm -f "$DB"; printf 'not a database\n' > "$DB"; }

echo "1. bootstrap --status: real rows for what the system database holds"
# The permission rows are lifted out of bootstrap.sh by name and run with
# have_fda forced either way, so the answer does not depend on whether the
# terminal running this suite holds Full Disk Access. The checkout's own
# claude-tcc is on PATH, pointed at the fixture.
lift() {
  awk -v f="$1() {" 'index($0, f) == 1 { p = 1; print; if ($0 !~ /\{[[:space:]]*(#.*)?$/) exit; next }
                     p { print } p && /^}/ { exit }' "$BS"
}
AS="$T/AgenticScreens.app"
mkapp() {   # the installed app, as far as bootstrap reads it
  mkdir -p "$AS/Contents"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string></dict></plist>\n' "$AS_ID" > "$AS/Contents/Info.plist"
}
mkapp
VERDICT="$H/.local/state/agentic-screens-selftest.tsv"; mkdir -p "$(dirname "$VERDICT")"
HARNESS="$T/status-harness.sh"
{
  echo 'say() { printf "%s\n" "$*"; }'
  echo 'ok() { printf "  [done] %s\n" "$*"; }; todo() { printf "  [    ] %s\n" "$*"; }'
  echo 'have_fda() { [ "${FDA:-1}" = 1 ]; }'
  echo 'open() { echo "open $*" >> "$HOME/calls"; }'
  echo "REPO='$T/no-repo'; AS_APP='$AS'"
  grep -E '^AGENT_SCREEN_VERDICT=' "$BS"
  lift agent_screen_host; lift as_bundle_id; lift bounded_out; lift tcc_q; lift perm_row; lift claude_grant_rows
  lift identity_grant_rows; lift print_permissions
  echo print_permissions
} > "$HARNESS"
check "every piece was lifted" \
  '( for f in as_bundle_id bounded_out tcc_q perm_row claude_grant_rows identity_grant_rows print_permissions; do grep -q "^$f() {" "$HARNESS" || exit 1; done )'
st() {   # st [FDA 0|1]: the permission rows, against the fixture
  OUT=$(HOME="$H" FDA="${1:-1}" PATH="$STUB:$BASE_PATH" CLAUDE_TCC_DB="$DB" CLAUDE_TCC_ROOT="$T/claude-root" \
        bash "$HARNESS" 2>&1)
}
ALL_GOOD=(
  'kTCCServiceSystemPolicyAllFiles|com.apple.Terminal|2' 'kTCCServiceAccessibility|com.apple.Terminal|2'
  'kTCCServiceScreenCapture|com.apple.Terminal|2'
  'kTCCServiceSystemPolicyAllFiles|com.anthropic.claude-code|2' 'kTCCServiceAccessibility|com.anthropic.claude-code|2'
  'kTCCServiceScreenCapture|com.anthropic.claude-code|2'
  "kTCCServiceScreenCapture|${AS_ID}|2" "kTCCServiceAccessibility|${AS_ID}|2"
)
db "${ALL_GOOD[@]}"
rm -f "$VERDICT"
st 1
check "every grant allowed: [done] rows and no todo" '! grep -qF "[    ]" <<<"$OUT"'
check "... one per Claude Code client" \
  'grep -qF "[done] Claude Code grants, Terminal: Full Disk Access, Accessibility, Screen & System Audio Recording" <<<"$OUT" && grep -qF "[done] Claude Code grants, Claude Code:" <<<"$OUT"'
check "... AgenticScreens read, both grants" \
  'grep -qF "[done] AgenticScreens: Screen Recording and Accessibility" <<<"$OUT"'
check "... a never-asked Sending keystrokes is not a todo (prompt-only)" '! grep -q "Sending keystrokes" <<<"$OUT"'
check "no verdict file: agent screens stay [ ? ]" 'grep -qF "[ ?  ] agent screens" <<<"$OUT"'
check "the remaining [ ? ] names only what cannot be read" \
  'grep -qF "[ ?  ] the Safari extension, and the per-user consents macOS 27 hides" <<<"$OUT" && ! grep -q "TCC consents" <<<"$OUT"'

db 'kTCCServiceSystemPolicyAllFiles|com.apple.Terminal|2' 'kTCCServiceAccessibility|com.apple.Terminal|2' \
   'kTCCServiceScreenCapture|com.apple.Terminal|0' 'kTCCServicePostEvent|com.apple.Terminal|0' \
   'kTCCServiceSystemPolicyAllFiles|com.anthropic.claude-code|2' 'kTCCServiceAccessibility|com.anthropic.claude-code|2'
st 1
check "Terminal's Screen Recording denied: a todo naming it, with claude-tcc grant" \
  'grep -F "[    ] Claude Code grants, Terminal:" <<<"$OUT" | grep -q "Screen & System Audio Recording (denied).*claude-tcc grant"'
check "... and a denied Sending keystrokes is one" 'grep -F "[    ] Claude Code grants, Terminal:" <<<"$OUT" | grep -q "Sending keystrokes and clicks (denied)"'
check "the headless bundle's never-asked Screen Recording: a todo" \
  'grep -F "[    ] Claude Code grants, Claude Code:" <<<"$OUT" | grep -q "Screen & System Audio Recording (never asked)"'
check "AgenticScreens never asked (the fixture has no row for it): a todo naming both" \
  'grep -F "[    ] AgenticScreens: Screen Recording and Accessibility" <<<"$OUT" | grep -q "Screen Recording (never asked), Accessibility (never asked)"'
db "kTCCServiceScreenCapture|${AS_ID}|2" "kTCCServiceAccessibility|${AS_ID}|0"
st 1
check "Screen Recording allowed, Accessibility denied: a todo naming only Accessibility" \
  'grep -F "[    ] AgenticScreens:" <<<"$OUT" | grep -q " -- Accessibility (denied):" '

printf '%s\t0\tok\n' 1791369943 > "$VERDICT"
st 1
check "a passing selftest verdict: [done] agent screens" 'grep -qF "[done] agent screens" <<<"$OUT" && ! grep -qF "[ ?  ] agent screens" <<<"$OUT"'
printf '%s\t15\tpicture-in-picture is blank\n' 1791369943 > "$VERDICT"
st 1
check "a failing one: a todo with its reason" 'grep -F "[    ] agent screens" <<<"$OUT" | grep -q "picture-in-picture is blank"'

st 0
check "no Full Disk Access: every permission row is unknown, never a todo" \
  '! grep -qF "[    ] Claude Code" <<<"$OUT" && ! grep -qF "[    ] AgenticScreens" <<<"$OUT"'
check "... each said to be unknowable without the full grant" '[ "$(grep -c "cannot tell without the full grant" <<<"$OUT")" = 2 ]'
garbage_db
st 1
check "a database that cannot be read with FDA on: unknown, not todo" \
  '! grep -qF "[    ] AgenticScreens" <<<"$OUT" && grep -qF "[ ?  ] AgenticScreens" <<<"$OUT"'
rm -rf "$AS"
db "${ALL_GOOD[@]}"
st 1
check "AgenticScreens not installed (a skipped build): no row for it, and no agent screens line" \
  '! grep -q "AgenticScreens" <<<"$OUT" && ! grep -qi "agent screens" <<<"$OUT"'
mkdir -p "$AS"
st 1
check "an app whose bundle id cannot be read: unknown, never a todo" \
  'grep -qF "[ ?  ] AgenticScreens:" <<<"$OUT" && ! grep -qF "[    ] AgenticScreens" <<<"$OUT" && ! grep -qF "[done] AgenticScreens" <<<"$OUT"'
mkapp
check "nothing was opened" '[ ! -s "$H/calls" ]'

# The identity apps: `privacy` is installed only on a Mac that has them, and
# its `pending` lines are the rows. A stub stands for it.
check "no privacy command (a Mac without the apps): no row about them" '! grep -qi "identity grants" <<<"$OUT"'
PRIV="$T/priv"; mkdir -p "$PRIV"
printf '#!/bin/sh\n[ "$1" = pending ] && cat "%s/privacy-pending" 2>/dev/null\nexit 0\n' "$T" > "$PRIV/privacy"; chmod +x "$PRIV/privacy"
stp() { OUT=$(HOME="$H" FDA="${1:-1}" PATH="$PRIV:$STUB:$BASE_PATH" CLAUDE_TCC_DB="$DB" CLAUDE_TCC_ROOT="$T/claude-root" bash "$HARNESS" 2>&1); }
printf 'Grant the app Claude Sessions: Accessibility\tprivacy grant claude --open\n' > "$T/privacy-pending"
stp 1
check "an app still needs a grant: a todo with its command" \
  'grep -qF "[    ] Grant the app Claude Sessions: Accessibility -- privacy grant claude --open" <<<"$OUT"'
: > "$T/privacy-pending"
stp 1
check "nothing pending for the apps: one [done] row, which claims no more than that" 'grep -qF "[done] the other identity grants: nothing open (privacy pending)" <<<"$OUT"'
stp 0
check "no Full Disk Access: unknown, never a todo or a [done]" \
  'grep -qF "[ ?  ] the other identity grants" <<<"$OUT" && ! grep -qF "[done] the other identity grants" <<<"$OUT"'

# A Mac that starts sessions inside tmux in an app: the rows are the app's.
IDS="$T/ids"; IDR="$T/Applications/Fleet"; mkdir -p "$IDS" "$IDR/Claude Sessions.app/Contents/MacOS"
printf 'claude\torg.example.fleet.claude\tsessions\tClaude Sessions\n' > "$IDS/identities.tsv"
printf '#!/bin/sh\nexit 0\n' > "$IDR/Claude Sessions.app/Contents/MacOS/Claude Sessions"; chmod +x "$IDR/Claude Sessions.app/Contents/MacOS/Claude Sessions"
# The app is in play only where a Claude Code bundle starts (claude-tcc's
# pane_app): a stub program, a stub codesign that calls its bundle Anthropic's,
# and the bundle claude-tcc builds from the two. The app's own "signature"
# reports the certificate its rows carry.
CS="$T/cs"; LEAF=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
mkdir -p "$CS" "$T/claude-root/versions"
printf '#!/bin/sh\n[ "$1" = "--version" ] && { echo "1.0.0 (stub)"; exit 0; }\nexit 0\n' > "$T/claude-root/versions/1.0.0"; chmod +x "$T/claude-root/versions/1.0.0"
ln -sf "$T/claude-root/versions/1.0.0" "$CS/claude"
printf '#!/bin/sh\necho "designated => identifier \\"com.anthropic.claude-code\\" and anchor apple generic and certificate leaf[subject.OU] = Q6L2SF6YDW"\n' > "$CS/codesign"; chmod +x "$CS/codesign"
printf '#!/bin/sh\necho "designated => identifier \\"org.example.fleet.claude\\" and certificate leaf = H\\"%s\\""\n' "$LEAF" > "$T/idcs"; chmod +x "$T/idcs"
sta_env() { HOME="$H" FDA=1 PATH="$CS:$STUB:$BASE_PATH" CLAUDE_TCC_DB="$DB" CLAUDE_TCC_ROOT="$T/claude-root" \
              SC_IDENTITIES_SRC="$IDS" SC_IDENTITY_APP_ROOT="$IDR" SC_IDENTITY_STATE_DIR="$T/idstate" SC_IDENTITY_CODESIGN="$T/idcs" "$@"; }
sta_env claude-tcc refresh >/dev/null 2>&1 || true
sta() { OUT=$(sta_env bash "$HARNESS" 2>&1); }
db 'kTCCServiceSystemPolicyAllFiles|com.apple.Terminal|2' 'kTCCServiceAccessibility|com.apple.Terminal|2' 'kTCCServiceScreenCapture|com.apple.Terminal|2'
sta
check "sessions inside tmux start in an app: what is missing is asked for the app" \
  'grep -F "[    ] Claude Code grants, Claude Sessions:" <<<"$OUT" | grep -q "Full Disk Access (never asked).*claude-tcc grant"'
check "... and not for Anthropic's entry" '! grep -qF "Claude Code grants, Claude Code:" <<<"$OUT"'
/usr/bin/sqlite3 "$DB" "INSERT INTO access (service, client, client_type, auth_value, csreq) VALUES ('kTCCServiceSystemPolicyAllFiles','org.example.fleet.claude',0,2,X'fade0c00${LEAF}00');"
sta
check "what the app holds is no longer asked for, and the rest still is" \
  'grep -F "Claude Code grants, Claude Sessions:" <<<"$OUT" | grep -q "Accessibility (never asked)" && ! grep -F "Claude Code grants, Claude Sessions:" <<<"$OUT" | grep -q "Full Disk Access (never asked)"'

echo "2. the real --status: no prompt, nothing opened, exit 0"
mkdir -p "$H/.local/bin"
printf '#!/bin/sh\necho "open $*" >> "$HOME/calls"\n' > "$H/.local/bin/open"; chmod +x "$H/.local/bin/open"
ln -sf "$W/scripts/claude-tcc.sh" "$H/.local/bin/claude-tcc"
: > "$H/calls"
OUT=$(HOME="$H" CLAUDE_TCC_DB="$DB" CLAUDE_TCC_ROOT="$T/claude-root" \
      BOOTSTRAP_AS_APP="$AS" BOOTSTRAP_TAILSCALED_PLIST="$T/absent.plist" bash "$BS" --status </dev/null 2>&1); rc=$?
check "exit 0" '[ "$rc" = 0 ]'
check "no question asked" '! grep -q "\[Y/n\]" <<<"$OUT"'
check "nothing opened" '[ ! -s "$H/calls" ]'
check "the permission rows are there" 'grep -q "Claude Code grants" <<<"$OUT" || grep -q "cannot tell without the full grant" <<<"$OUT"'

echo "3. --auths names every consent"
: > "$H/calls"
OUT=$(HOME="$H" BOOTSTRAP_UNATTENDED=1 CLAUDE_TCC_DB="$DB" CLAUDE_TCC_ROOT="$T/claude-root" \
      BOOTSTRAP_BD_APP="$T/absent.app" BOOTSTRAP_TAILSCALED_PLIST="$T/absent.plist" \
      bash "$BS" --auths </dev/null 2>&1)
check "the MCP consents are a step" 'grep -q "MCP consents (Reminders, Calendars, Contacts; Automation for Mail, Notes, Messages)" <<<"$OUT"'
check "the reference points at docs/quickstart.md, not a README table that does not exist" \
  'grep -q "docs/quickstart.md" <<<"$OUT" && ! grep -q "consent table in README" <<<"$OUT"'
check "nothing opened while every step was declined" '[ ! -s "$H/calls" ]'

ACTS="$T/acts-harness.sh"
{
  echo 'say() { printf "%s\n" "$*"; }; pause_enter() { echo pause >> "$HOME/calls"; }'
  echo 'open() { echo "open $*" >> "$HOME/calls"; }; hdr() { printf "== %s ==\n" "$*"; }'
  echo "HANDOVER_WAIT=60"
  echo 'drive_who() { echo the work account; }; drive_accounts() { echo w@x; }'
  echo 'CHROME_APPS_TSV=/nonexistent/chrome-web-apps.tsv'
  echo "REPO='$T/no-repo'"
  echo 'have_fda() { [ "${FDA:-1}" = 1 ]; }'
  lift bounded_out; lift tcc_q; lift identity_grants_ok; lift act_identity_grants
  lift act_mcp_consents; lift act_consents; lift host_has; lift step_handover
  lift viewer_kind; lift say_still_manual
  echo '"$@"'
} > "$ACTS"
# STEPSV: the hand-over steps this Mac declares (the seam BOOTSTRAP_HOST_STEPS).
act() { : > "$H/calls"; OUT=$(HOME="$H" HOST="${HOSTV:-}" BOOTSTRAP_HOST_STEPS="${STEPSV:-}" SC_PATHS_ENV="${PEV:-$T/absent.env}" bash "$ACTS" "$@" 2>&1); }
act act_mcp_consents
check "MCP consents: both clients named, the way to trigger it given, no click automated" \
  'grep -q "Terminal" <<<"$OUT" && grep -q "headless" <<<"$OUT" && grep -q "claude-task" <<<"$OUT" && ! grep -q osascript "$H/calls"'
# Who answers for a session inside tmux is claude-tcc's answer; a stub gives it.
PC="$T/pc"; mkdir -p "$PC"
printf '#!/bin/sh\n[ "$1" = pane-client ] && cat "%s/pane-client"\nexit 0\n' "$T" > "$PC/claude-tcc"; chmod +x "$PC/claude-tcc"
actp() { : > "$H/calls"; OUT=$(HOME="$H" PATH="$PC:$BASE_PATH" bash "$ACTS" "$@" 2>&1); }
printf 'Claude Code\t\n' > "$T/pane-client"
actp act_mcp_consents
check "MCP consents, sessions on Anthropic's entry: the bundle for tmux and headless, as before" \
  'grep -q "bundle for a session inside tmux and for headless ones" <<<"$OUT" && ! grep -q "inside tmux:" <<<"$OUT"'
printf 'Claude Sessions\t\n' > "$T/pane-client"
actp act_mcp_consents
check "MCP consents, sessions inside an app: the app is the client, with its own way to raise them" \
  'grep -q "the app \"Claude Sessions\"" <<<"$OUT" && grep -q "inside tmux: the same command, typed in a tmux pane" <<<"$OUT" && grep -q "the Claude Code bundle for headless ones" <<<"$OUT"'
printf 'Claude Code\tClaude Sessions\n' > "$T/pane-client"
actp act_mcp_consents
check "MCP consents, the move still ahead: said, so the consents are not given twice" \
  'grep -q "start inside the app \"Claude Sessions\" once it is ready" <<<"$OUT" && grep -q "grant the app first" <<<"$OUT"'
printf '#!/bin/sh\necho "usage: claude-tcc <refresh|path|status>"\nexit 2\n' > "$PC/claude-tcc"
actp act_mcp_consents
check "MCP consents, a claude-tcc from before the question: Anthropic's entry, and no usage text" \
  'grep -q "bundle for a session inside tmux and for headless ones" <<<"$OUT" && ! grep -q "usage" <<<"$OUT"'
# The step for what claude-tcc does not ask for: `privacy pending` is its list.
PG="$T/pg"; mkdir -p "$PG"
printf '#!/bin/sh\nif [ "$1" = pending ]; then cat "%s/privacy-pending"; exit 0; fi\necho "privacy $*" >> "$HOME/calls"\n' "$T" > "$PG/privacy"; chmod +x "$PG/privacy"
actg() { : > "$H/calls"; OUT=$(HOME="$H" FDA="${FDAV:-1}" PATH="$PG:$BASE_PATH" bash "$ACTS" "$@" 2>&1); }
printf 'The identity app Fleet is not installed yet\tidentity-install\n' > "$T/privacy-pending"
actg act_identity_grants
check "identity step, an app that is not installed: its own command, and no walk through the panes" \
  'grep -qF "\$ identity-install" <<<"$OUT" && ! grep -q "privacy grant" "$H/calls"'
check "... so the step is still open" '! actg identity_grants_ok'
printf 'Grant the app Fleet: Full Disk Access\tprivacy grant fleet --open\n' >> "$T/privacy-pending"
actg act_identity_grants
check "identity step, a grant among the items: named, and the walk is started" \
  'grep -qF "Grant the app Fleet: Full Disk Access" <<<"$OUT" && grep -q "privacy grant --open" "$H/calls"'
: > "$T/privacy-pending"
check "identity step, nothing listed: done" 'actg identity_grants_ok'
actg act_identity_grants
check "... and if offered anyway (privacy did not answer): the walk, not a bare pause" 'grep -q "privacy grant --open" "$H/calls"'
printf 'Cannot tell from this terminal whether Fleet hold their grants (it cannot read the privacy database): look from one with Full Disk Access\tprivacy status\n' > "$T/privacy-pending"
actg act_identity_grants
check "identity step, a terminal that cannot read the database: said, and the walk still opens the panes" \
  'grep -q "Cannot tell from this terminal" <<<"$OUT" && grep -q "privacy grant --open" "$H/calls"'
: > "$T/privacy-pending"
check "... never done from a terminal that cannot read the database" '! FDAV=0 actg identity_grants_ok'

# A new Mac gets the identity apps with the SECOND switch (they are signed, and
# the first switch defers signing), so the steps that name them wait for it.
ORD="$T/order-harness.sh"
{
  echo 'say() { printf "%s\n" "$*"; }; hdr() { printf "== %s ==\n" "$*"; }'
  echo 'auth_step() { printf "STEP %s\n" "$1"; }'
  echo 'host_has() { return 1; }; netbird_wanted() { return 1; }; tailscale_host() { return 1; }'
  echo 'agent_screen_host() { return 1; }; drive_who() { echo the work account; }'
  echo 'CHROME_APPS_TSV=/nonexistent/chrome-web-apps.tsv'
  echo 'SIGNING_DEFERRED="${DEFERRED:-0}"'
  echo 'AUTHS_CMD="bootstrap --auths"'
  lift bounded_out
  lift apps_after_switch; lift privacy_grant_steps; lift mcp_consent_step
  lift run_auths; lift run_after_switch
  echo '"$@"'
} > "$ORD"
ord() { OUT=$(HOME="$H" DEFERRED="$1" PATH="$2:/usr/bin:/bin" bash "$ORD" "$3" 2>&1); }
GRANTS='grep -q "^STEP Claude Code privacy grants" <<<"$OUT" && grep -q "^STEP The other identity grants" <<<"$OUT" && grep -q "^STEP MCP consents" <<<"$OUT"'
NOGRANTS='! grep -q -e "^STEP Claude Code privacy grants" -e "^STEP The other identity grants" -e "^STEP MCP consents" <<<"$OUT"'
ord 0 "$PG" run_auths
check "sign-ins on a Mac that has its apps: the grant steps and the MCP consents are offered" "$GRANTS"
ord 0 "$PG" run_after_switch
check "... and not a second time after the switch" "$NOGRANTS"
ord 1 "$PG" run_auths
check "a new Mac, before the second switch: they wait, and it is said" "$NOGRANTS"' && grep -q "after the second switch" <<<"$OUT"'
check "... the other sign-ins do not" 'grep -q "^STEP GitHub CLI" <<<"$OUT" && grep -q "^STEP TCC consents" <<<"$OUT"'
ord 1 "$PG" run_after_switch
check "... and are offered once the second switch has installed the apps" "$GRANTS"
# That wait is one run's own knowledge. A run started again after an
# interruption, or one whose second switch could not sign, finds the apps
# missing when the steps come up: they are installed first.
IDI="$T/idi"; mkdir -p "$IDI"; cp "$PG/privacy" "$IDI/privacy"
printf '#!/bin/sh\nif [ "$1" = --check ]; then [ -f "%s/apps-installed" ]; exit $?; fi\necho "identity-install $*" >> "$HOME/calls"; : > "%s/apps-installed"\n' "$T" "$T" > "$IDI/identity-install"; chmod +x "$IDI/identity-install"
rm -f "$T/apps-installed"; : > "$H/calls"
ord 0 "$IDI" run_auths
check "the apps are missing when the grant steps come up: installed first, then the steps" \
  'grep -q "^identity-install $" "$H/calls" && [ "$(grep -n -e "Installing the identity apps" -e "^STEP Claude Code privacy grants" <<<"$OUT" | head -1 | grep -c Installing)" = 1 ] && grep -q "^STEP Claude Code privacy grants" <<<"$OUT"'
: > "$H/calls"
ord 0 "$IDI" run_auths
check "... installed and current: nothing is installed again" '! grep -q identity-install "$H/calls" && ! grep -q "Installing the identity apps" <<<"$OUT"'
rm -f "$T/apps-installed"; : > "$H/calls"
ord 1 "$IDI" run_auths
check "... and not before the second switch of a first run, which installs them itself" '! grep -q identity-install "$H/calls"'
ord 1 "$IDI" run_after_switch
check "... after it, if it could not: here" 'grep -q "^identity-install $" "$H/calls"'
mkdir -p "$T/nopriv"
ord 1 "$T/nopriv" run_auths
check "a new Mac without identity apps: Claude Code's grants where they always were, and no step for apps it has not" \
  'grep -q "^STEP Claude Code privacy grants" <<<"$OUT" && grep -q "^STEP MCP consents" <<<"$OUT" && ! grep -q "identity grants" <<<"$OUT"'

act act_consents
check "act_consents points at docs/quickstart.md" 'grep -q "docs/quickstart.md" <<<"$OUT" && ! grep -q "README" <<<"$OUT"'
HOSTV=workhost STEPSV=mdm,chrome-apps act step_handover
check "hand-over, a Mac that builds Chrome apps whatever its name: the Automation prompts, Google Chrome included" \
  'grep -q "Automation" <<<"$OUT" && grep -q "System Events" <<<"$OUT" && grep -q "Mail" <<<"$OUT" && grep -q "Google Chrome" <<<"$OUT"'
HOSTV=testhost act step_handover
check "hand-over, a Mac that declares no step: no Google Chrome" 'grep -q "System Events" <<<"$OUT" && ! grep -q "Google Chrome" <<<"$OUT"'
HOSTV="$DECLARED" act step_handover
check "hand-over: no comparison with a literal host name (a declared Mac's name, declaring no step)" 'grep -q "System Events" <<<"$OUT" && ! grep -q "Google Chrome" <<<"$OUT"'
HOSTV=testhost act step_handover
check "hand-over, every Mac: the App Store sign-in for Apple Configurator; no MDM step where none is declared" \
  'grep -q "App Store: sign in (Apple Configurator" <<<"$OUT" && ! grep -q "MDM enrollment" <<<"$OUT"'
HOSTV="$DECLARED" STEPSV=mdm,chrome-apps act step_handover
check "hand-over, both steps declared: the App Store sign-in and one step for the two profiles" \
  'grep -q "App Store: sign in (Apple Configurator" <<<"$OUT" && grep -q "6. MDM enrollment and the Chrome web apps profile" <<<"$OUT"'
# Each step is its own declaration: a Mac may enrol and build no Chrome apps,
# or the reverse, and is told only about what it declares.
HOSTV=testhost STEPSV=mdm act step_handover
check "hand-over, enrolment alone: the MDM step, and Chrome nowhere" \
  'grep -q "6. MDM enrollment" <<<"$OUT" && grep -q "Device Management" <<<"$OUT" && ! grep -q "Chrome" <<<"$OUT"'
HOSTV=testhost STEPSV=chrome-apps act step_handover
check "hand-over, Chrome apps alone: their profile and the Automation prompt, and no MDM" \
  'grep -q "6. The Chrome web apps profile" <<<"$OUT" && grep -q "Google Chrome (its web apps)" <<<"$OUT" && ! grep -q "MDM" <<<"$OUT"'

# Which viewer is this Mac's own: whose account its Drive is, the rule
# drive-viewer-deploy uses for its default target. Not the role's name.
kind() { printf '%b' "$1" > "$T/kind.env"; PEV="$T/kind.env" act viewer_kind; }
kind "SC_ROLE='personal'\nSC_DRIVE_ACCOUNT='staff@corp.example'\nSC_WORK_ACCOUNT='staff@corp.example'\n"
check "viewer: a Drive that is the work account is the work viewer, under any label" '[ "$OUT" = work ]'
kind "SC_ROLE='work'\nSC_DRIVE_ACCOUNT='me@home.example'\nSC_WORK_ACCOUNT='staff@corp.example'\n"
check "viewer: a Drive that is not the work account is the personal one, though the role is called work" '[ "$OUT" = personal ]'
kind "SC_ROLE='lab'\nSC_DRIVE_ACCOUNT='Staff@Corp.Example'\nSC_WORK_ACCOUNT='staff@corp.example'\n"
check "viewer: the same address in another case is the same account (as pending reads it)" '[ "$OUT" = work ]'
kind "SC_ROLE='work'\nSC_DRIVE_ACCOUNT=''\nSC_WORK_ACCOUNT=''\n"
check "viewer: no account declared on either side is not a match" '[ "$OUT" = personal ]'
PEV="$T/absent.env" act viewer_kind
check "viewer: no paths.env yet: personal, and no error text" '[ "$OUT" = personal ]'

# The closing summary's vault line is about a restored token, so it is shown
# where a token file is.
rm -f "$H/.vault-token"; STEPSV=mdm,chrome-apps act say_still_manual
check "summary: no vault token here, no vault line (whatever the Mac declares)" 'grep -q "Xcode provisioning profiles" <<<"$OUT" && ! grep -q "vault" <<<"$OUT"'
: > "$H/.vault-token"; act say_still_manual
check "summary: a restored vault token brings the vault line" 'grep -q "vault login, if the restored vault token has expired" <<<"$OUT"'
rm -f "$H/.vault-token"

# The two lists of sign-in steps offer a profile only where its step is
# declared. Lifted with auth_step as a recorder, so no check or action runs;
# `command` answers "not installed" and PATH is the system's alone, so the
# claude-auth and pending the real lists would call can never be reached.
STEPS="$T/steps-harness.sh"
{
  echo 'say() { :; }; hdr() { :; }; auth_step() { printf "STEP %s\n" "$1"; }'
  echo 'command() { return 1; }; drive_who() { echo the account; }'
  echo 'tailscale_host() { return 1; }; agent_screen_host() { return 1; }'
  echo 'chrome_profile_ok() { [ "${PROFILE_OK:-0}" = 1 ]; }'
  echo 'SIGNING_DEFERRED=0; CHROME_APPS_TSV="${TSV:-/nonexistent/chrome-web-apps.tsv}"'
  lift host_has; lift run_auths; lift run_after_switch
  echo '"$@"'
} > "$STEPS"
steps() { OUT=$(env -i PATH=/usr/bin:/bin HOME="$H" SC_PATHS_ENV="$T/absent.env" BOOTSTRAP_HOST_STEPS="${STEPSV:-}" TSV="${TSVV:-}" PROFILE_OK="${PROFV:-0}" bash "$STEPS" "$@" 2>&1); }
: > "$T/apps.tsv"
steps run_auths
check "sign-ins, no step declared: the common steps, and neither profile" \
  'grep -q "^STEP GitHub CLI" <<<"$OUT" && ! grep -q "MDM enrollment" <<<"$OUT" && ! grep -q "Chrome web apps" <<<"$OUT"'
STEPSV=mdm TSVV="$T/apps.tsv" steps run_auths
check "sign-ins, enrolment declared: the MDM profile, and no Chrome profile though a table exists" \
  'grep -q "^STEP MDM enrollment (approve the profile)" <<<"$OUT" && ! grep -q "Chrome web apps" <<<"$OUT"'
STEPSV=chrome-apps TSVV="$T/apps.tsv" steps run_auths
check "sign-ins, Chrome apps declared: their profile, and no MDM" \
  'grep -q "^STEP Chrome web apps profile (approve it)" <<<"$OUT" && ! grep -q "MDM enrollment" <<<"$OUT"'
STEPSV=chrome-apps steps run_auths
check "sign-ins, Chrome apps declared but no table rendered yet: no Chrome profile step" '! grep -q "Chrome web apps" <<<"$OUT"'
STEPSV=mdm,chrome-apps TSVV="$T/apps.tsv" steps run_auths
check "sign-ins, both declared: both profiles" \
  'grep -q "^STEP MDM enrollment" <<<"$OUT" && grep -q "^STEP Chrome web apps profile" <<<"$OUT"'
STEPSV=chrome-apps TSVV="$T/apps.tsv" PROFV=1 steps run_after_switch
check "after the switch, Chrome apps declared and the profile approved: the apps are built" 'grep -q "^STEP Chrome web apps built" <<<"$OUT"'
STEPSV=mdm TSVV="$T/apps.tsv" PROFV=1 steps run_after_switch
check "after the switch, no Chrome apps declared: nothing is built, whatever else is" \
  'grep -q "^STEP Safari on the current Claude for Safari" <<<"$OUT" && ! grep -q "Chrome web apps built" <<<"$OUT"'
STEPSV=chrome-apps TSVV="$T/apps.tsv" PROFV=0 steps run_after_switch
check "after the switch, the profile not approved yet: no build step" '! grep -q "Chrome web apps built" <<<"$OUT"'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
