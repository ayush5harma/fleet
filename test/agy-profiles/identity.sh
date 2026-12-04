#!/usr/bin/env bash
#
# Who a profile is signed in as cannot be settled by writing a file: check runs
# `agy models` itself and reads only a log that call created, in agy's own line
# shape; an address another declared account pins or expects is refused. A stub
# agy; nothing reaches the owner's agy.
#
#   bash test/agy-profiles/identity.sh
set -u
# shellcheck source=common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

jsonf() { printf '%s' "$1" | jq -r "$2"; }
LOGDIR() { printf '%s/.gemini/antigravity-cli/log' "$(P "$1")"; }
plant() {  # plant NAME FILE ADDRESS [DATE]: a log that looks like agy wrote it, already on disk
  mkdir -p "$(LOGDIR "$1")"
  printf 'I1130 18:57:22.537831       1 server_oauth.go:226] OAuth: authenticated successfully as %s\n' "$3" > "$(LOGDIR "$1")/$2"
}
unset STUB_EMAIL STUB_EMAIL2 STUB_NOPREFIX STUB_MOVE_FROM STUB_LINK

# ---- a planted log is not an identity ---------------------------------------
"$AP" init secondary --quiet; signin secondary
plant secondary cli-20991231_235959.log "Planted.Person@Example.test"
touch -t 209912312359 "$(LOGDIR secondary)/cli-20991231_235959.log"
out="$("$AP" check secondary --json 2>/dev/null)"; rc=$?
is "a log planted with a future date, with agy writing nothing, is refused" "$rc" "1"
is "... as identity-unknown" "$(jsonf "$out" .reason)" "identity-unknown"
[ ! -e "$FLEET_STATE_DIR/agy-identity/secondary" ] && ok "... and nothing is pinned from it" || bad "... and nothing is pinned from it"
is "agy models was run by the check itself" "$(grep -c 'ARGS=models' "$STUB_LOG")" "1"

export STUB_EMAIL="Real.Person@Example.test"
out="$("$AP" check secondary --json 2>/dev/null)"
is "with agy writing its own log, the planted one is ignored and agy's address is pinned" "$(cat "$FLEET_STATE_DIR/agy-identity/secondary")" "real.person@example.test"
rm -f "$FLEET_STATE_DIR/agy-identity/secondary"

# An old file moved into the log folder under a new name keeps its birth time.
sleep 2
printf 'I1130 18:57:22.537831       1 server_oauth.go:226] OAuth: authenticated successfully as Moved.Old@Example.test\n' > "$W/old-moved.log"
sleep 2
export STUB_MOVE_FROM="$W/old-moved.log"
"$AP" check secondary >/dev/null 2>&1; is "a log born before the call, under a new name, is refused" "$?" "1"
unset STUB_MOVE_FROM

export STUB_LINK=1
"$AP" check secondary >/dev/null 2>&1; is "a symlink in the log folder is refused" "$?" "1"
unset STUB_LINK

export STUB_NOPREFIX=1
"$AP" check secondary >/dev/null 2>&1; is "the phrase in the middle of another line (a tool's output) is refused" "$?" "1"
unset STUB_NOPREFIX

export STUB_EMAIL="First.Line@Example.test" STUB_EMAIL2="Later.Line@Example.test"
"$AP" check secondary >/dev/null 2>&1
is "the first identity line of the log is the one taken" "$(cat "$FLEET_STATE_DIR/agy-identity/secondary")" "first.line@example.test"
unset STUB_EMAIL2
rm -f "$FLEET_STATE_DIR/agy-identity/secondary"

# ---- two profiles on one address ---------------------------------------------
CFG2="$W/cfg2"; mkdir -p "$CFG2"
cat > "$CFG2/accounts.json" <<'JSON'
{"claude": [], "codex": [],
 "agy": [
  {"name": "alpha", "home": "~/.agy-profiles/alpha", "automatic": true, "expect": null},
  {"name": "beta", "home": "~/.agy-profiles/beta", "automatic": true, "expect": "Beta.Person@Example.test"},
  {"name": "gamma", "home": "~/.agy-profiles/gamma", "automatic": true, "expect": null},
  {"name": "delta", "home": "~/.agy-profiles/delta", "automatic": false, "expect": null}
 ]}
JSON
export FLEET_CONFIG_DIR="$CFG2" FLEET_STATE_DIR="$W/state2"
for n in alpha beta gamma delta; do signin "$n"; done

export STUB_EMAIL="Shared.Person@Example.test"
"$AP" check alpha >/dev/null 2>&1; is "the first account to take an address is pinned to it" "$?" "0"
out="$("$AP" check gamma --json 2>"$W/err")"; rc=$?
is "a second account that signs in as that address is refused" "$rc" "1"
is "... as identity-shared" "$(jsonf "$out" .reason)" "identity-shared"
"$AP" check gamma >/dev/null 2>"$W/err"; has "... and the warning names the other account" "$(cat "$W/err")" "alpha"
[ ! -e "$FLEET_STATE_DIR/agy-identity/gamma" ] && ok "... and the address is not pinned for it" || bad "... and the address is not pinned for it"
lacks "no output carries the address" "$(cat "$W/err")$out" "shared.person"

export STUB_EMAIL="Beta.Person@Example.test"
"$AP" check gamma --json >/dev/null 2>&1; is "an address another account declares as its expect is refused too" "$?" "1"
[ ! -e "$FLEET_STATE_DIR/agy-identity/gamma" ] && ok "... and not pinned" || bad "... and not pinned"
"$AP" check beta >/dev/null 2>&1
is "the account that declares it passes" "$?" "0"

"$AP" pin gamma "Shared.Person@Example.test" >/dev/null 2>"$W/err"; is "pin refuses an address another account has pinned" "$?" "2"
has "... and says which" "$(cat "$W/err")" "alpha"
"$AP" pin gamma "beta.person@example.test" >/dev/null 2>&1; is "pin refuses an address another account expects" "$?" "2"
[ ! -e "$FLEET_STATE_DIR/agy-identity/gamma" ] && ok "... and writes nothing" || bad "... and writes nothing"
"$AP" pin gamma "Own.Person@Example.test" >/dev/null 2>&1; is "pin takes an address nobody else has" "$?" "0"

# Two pins that were made equal some other way (a hand edit): the one that checks is refused.
mkdir -p "$FLEET_STATE_DIR/agy-identity"; printf 'shared.person@example.test\n' > "$FLEET_STATE_DIR/agy-identity/delta"
export STUB_EMAIL="Shared.Person@Example.test"
out="$("$AP" check alpha --json 2>/dev/null)"; rc=$?
is "an account whose own pin another account also holds is refused" "$rc" "1"
is "... as identity-shared" "$(jsonf "$out" .reason)" "identity-shared"

done_
