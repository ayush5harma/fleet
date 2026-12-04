#!/usr/bin/env bash
#
# A profile signed in to the account of a by-hand account. The owner's rule is
# "all except the primary account, keep that manual": a by-hand account is never
# started to learn who it is, so its own last sign-in line in its newest cli log
# is the only evidence of its address. check, pin and doctor use it to REFUSE a
# profile that carries the same address; agy is not started for that profile. A
# stub agy records its calls; nothing reaches the owner's agy.
#
#   bash test/agy-profiles/shared.sh
set -u
# shellcheck source=common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

jsonf() { printf '%s' "$1" | jq -r "$2"; }
HOME_OF() { if [ "$1" = primary ]; then printf '%s' "$HOME"; else P "$1"; fi; }
LOGDIR() { printf '%s/.gemini/antigravity-cli/log' "$(HOME_OF "$1")"; }
# plant NAME FILE ADDRESS...: a log that looks like agy wrote it, one OAuth line per address.
plant() {
  local n="$1" f="$2"; shift 2
  mkdir -p "$(LOGDIR "$n")"
  : > "$(LOGDIR "$n")/$f"
  for a in "$@"; do
    printf 'I1130 18:57:22.537831       1 server_oauth.go:226] OAuth: authenticated successfully as %s\n' "$a" >> "$(LOGDIR "$n")/$f"
  done
}
reset_world() {
  rm -rf "$HOME/.agy-profiles" "$G/antigravity-cli/log" "$FLEET_STATE_DIR"
  rm -f "$STUB_DIR/seq"; : > "$STUB_LOG"
  unset STUB_EMAIL STUB_EMAIL2 STUB_NOPREFIX STUB_MOVE_FROM STUB_LINK
}
A="Shared.Person@Example.test"; B="Own.Person@Example.test"

# ---- the case measured on 2026-11-30: the real home (primary, by hand) and a profile on one account
reset_world
plant primary cli-20261130_000001.log "$A"
signin secondary; "$AP" init secondary --quiet
plant secondary cli-20261130_000002.log "$A"
export STUB_EMAIL="$B"   # were agy started for the profile, it would answer with its own account and pass
out="$("$AP" check secondary --json 2>"$W/err")"; rc=$?
is "a profile whose own log names the address of the by-hand primary is refused" "$rc" "1"
is "... as identity-shared" "$(jsonf "$out" .reason)" "identity-shared"
is "... json names the other account" "$(jsonf "$out" .shared_with)" "primary"
is "... ok is false" "$(jsonf "$out" .ok)" "false"
is "agy was not started for the refused profile" "$(calls)" "0"
[ ! -e "$FLEET_STATE_DIR/agy-identity/secondary" ] && ok "... and nothing was pinned for it" || bad "... and nothing was pinned for it"
"$AP" check secondary >/dev/null 2>"$W/err"
has "the human line names the other account" "$(cat "$W/err")" "(identity-shared) with primary"
lacks "... and prints no address" "$(cat "$W/err")$out" "shared.person"
lacks "... and no log text" "$(cat "$W/err")$out" "server_oauth"

# check without shared_with for an ordinary refusal
out="$("$AP" check primary --json 2>/dev/null)"
is "shared_with is null when nothing is shared" "$(jsonf "$out" .shared_with)" "null"

# ---- pin: an address a by-hand account was last seen with is refused
"$AP" pin secondary "$A" >/dev/null 2>"$W/err"; rc=$?
is "pin refuses the address the by-hand primary was last signed in with" "$rc" "2"
has "... and says which account" "$(cat "$W/err")" "primary"
lacks "... without printing the address" "$(cat "$W/err")" "shared.person"
[ ! -e "$FLEET_STATE_DIR/agy-identity/secondary" ] && ok "... and writes nothing" || bad "... and writes nothing"
"$AP" pin secondary "shared.PERSON@example.test" >/dev/null 2>&1; is "... whatever the case" "$?" "2"
"$AP" pin secondary "$B" >/dev/null 2>&1; is "pin takes an address no by-hand account was seen with" "$?" "0"
is "... and records it" "$(cat "$FLEET_STATE_DIR/agy-identity/secondary")" "own.person@example.test"
rm -f "$FLEET_STATE_DIR/agy-identity/secondary"
signin secondary; export STUB_EMAIL="$A"
: > "$STUB_LOG"; "$AP" pin secondary >/dev/null 2>&1; rc=$?
is "pin with no address, where agy names the by-hand account's address, is refused too" "$rc" "2"
[ ! -e "$FLEET_STATE_DIR/agy-identity/secondary" ] && ok "... and writes nothing" || bad "... and writes nothing"

# ---- a profile with another address passes and is pinned as before
reset_world
plant primary cli-20261130_000001.log "$A"
signin secondary; "$AP" init secondary --quiet
plant secondary cli-20261130_000002.log "$B"
export STUB_EMAIL="$B"
out="$("$AP" check secondary --json 2>/dev/null)"; rc=$?
is "a profile signed in as another account passes" "$rc" "0"
is "... pinned on first sight" "$(jsonf "$out" .identity_source)" "pinned-now"
is "... to its own address" "$(cat "$FLEET_STATE_DIR/agy-identity/secondary")" "own.person@example.test"
is "... agy models was asked, under the profile" "$(grep -c "HOME=$(P secondary) .*ARGS=models" "$STUB_LOG")" "1"
is "... shared_with is null" "$(jsonf "$out" .shared_with)" "null"

# A profile with no log of its own yet, whose first sign-in turns out to be the by-hand account's:
# agy is asked (nothing was seen to refuse on) and the fresh log still catches it.
reset_world
plant primary cli-20261130_000001.log "$A"
signin secondary; "$AP" init secondary --quiet
export STUB_EMAIL="$A"
out="$("$AP" check secondary --json 2>/dev/null)"; rc=$?
is "with no log of its own, agy is asked and the address it names is still refused" "$rc" "1"
is "... as identity-shared with primary" "$(jsonf "$out" .reason):$(jsonf "$out" .shared_with)" "identity-shared:primary"
is "... after one agy models" "$(calls)" "1"
[ ! -e "$FLEET_STATE_DIR/agy-identity/secondary" ] && ok "... and nothing is pinned" || bad "... and nothing is pinned"

# ---- the last line of a log is the sign-in in force (a session can sign out and in again)
reset_world
signin secondary; "$AP" init secondary --quiet
signin manual; "$AP" init manual --quiet
plant manual cli-20261130_000001.log "$A" "$B"          # signed in as A, then out and in as B
plant secondary cli-20261130_000002.log "$A"
export STUB_EMAIL="$A"
out="$("$AP" check secondary --json 2>/dev/null)"; rc=$?
is "a log with A and then B means B: a profile on A is not refused for it" "$rc" "0"
is "... agy was asked" "$(calls)" "1"
rm -f "$FLEET_STATE_DIR/agy-identity/secondary"; : > "$STUB_LOG"
plant secondary cli-20261130_000003.log "$B"; sleep 2; plant secondary cli-20261130_000004.log "$B"
export STUB_EMAIL="$B"
out="$("$AP" check secondary --json 2>/dev/null)"; rc=$?
is "... and a profile on B is refused, naming the by-hand account" "$rc:$(jsonf "$out" .reason):$(jsonf "$out" .shared_with)" "1:identity-shared:manual"
is "... without starting agy" "$(calls)" "0"

# ---- newest log wins; a newer log with no identity line hides nothing
reset_world
signin secondary; "$AP" init secondary --quiet
signin manual; "$AP" init manual --quiet
plant manual cli-20261130_000001.log "$A"
sleep 2
plant manual cli-20261130_000002.log "$B"
sleep 2
plant manual cli-20261130_000003.log                      # a start that never reached sign-in
plant secondary cli-20261130_000004.log "$B"
export STUB_EMAIL="$A"
"$AP" check secondary >/dev/null 2>&1; rc=$?
is "the by-hand account's address is the newest log that names one (B), not an older log's A" "$(calls)" "0"
is "... so a profile on B is refused" "$rc" "1"
rm -f "$FLEET_STATE_DIR/agy-identity/secondary"; : > "$STUB_LOG"
rm -f "$(LOGDIR secondary)"/cli-*.log; plant secondary cli-20261130_000005.log "$A"
export STUB_EMAIL="$A"
"$AP" check secondary >/dev/null 2>&1; rc=$?
is "... and a profile on A (only an older log of the by-hand account) is not refused by it" "$rc" "0"

# ---- a symlinked log is not read
reset_world
signin secondary; "$AP" init secondary --quiet
signin manual; "$AP" init manual --quiet
mkdir -p "$(LOGDIR manual)"
printf 'I1130 18:57:22.537831       1 server_oauth.go:226] OAuth: authenticated successfully as %s\n' "$A" > "$W/elsewhere-manual.log"
ln -s "$W/elsewhere-manual.log" "$(LOGDIR manual)/cli-20261130_000001.log"
plant secondary cli-20261130_000002.log "$A"
export STUB_EMAIL="$A"
"$AP" check secondary >/dev/null 2>&1; rc=$?
is "a symlinked log of the by-hand account names nobody: the profile is not refused for it" "$rc" "0"
is "... agy was asked" "$(calls)" "1"
# and a symlink as the profile's own newest log is not read either
reset_world
signin secondary; "$AP" init secondary --quiet
signin manual; "$AP" init manual --quiet
plant manual cli-20261130_000001.log "$A"
mkdir -p "$(LOGDIR secondary)"
printf 'I1130 18:57:22.537831       1 server_oauth.go:226] OAuth: authenticated successfully as %s\n' "$A" > "$W/elsewhere-own.log"
ln -s "$W/elsewhere-own.log" "$(LOGDIR secondary)/cli-20261130_000002.log"
export STUB_EMAIL="$B"
"$AP" check secondary >/dev/null 2>&1; rc=$?
is "a symlink as the profile's own newest log is not read: agy is asked, and its answer decides" "$rc:$(calls)" "0:1"

# ---- only agy's own line counts, in a by-hand account's log as in any other
reset_world
signin secondary; "$AP" init secondary --quiet
signin manual; "$AP" init manual --quiet
mkdir -p "$(LOGDIR manual)"
printf 'I1130 18:57:22.537831       1 tool.go:9] fetched page: OAuth: authenticated successfully as %s\n' "$A" > "$(LOGDIR manual)/cli-20261130_000001.log"
plant secondary cli-20261130_000002.log "$A"
export STUB_EMAIL="$A"
"$AP" check secondary >/dev/null 2>&1; rc=$?
is "the phrase inside another line of a by-hand log is not an identity" "$rc" "0"

# ---- the evidence only refuses: a by-hand account's address is never what lets a profile pass
reset_world
signin tertiary; "$AP" init tertiary --quiet
signin manual; "$AP" init manual --quiet
plant manual cli-20261130_000001.log "Expected.Person@Example.test"
plant tertiary cli-20261130_000002.log "Expected.Person@Example.test"
export STUB_EMAIL="Expected.Person@Example.test"
out="$("$AP" check tertiary --json 2>/dev/null)"; rc=$?
is "an address that matches a profile's expect is still refused when a by-hand account holds it" "$rc:$(jsonf "$out" .reason)" "1:identity-shared"
is "... without starting agy" "$(calls)" "0"

# ---- doctor says so, and never prints a full address
reset_world
plant primary cli-20261130_000001.log "$A"
signin secondary; "$AP" init secondary --quiet
plant secondary cli-20261130_000002.log "$A"
export STUB_EMAIL="$A"; : > "$STUB_LOG"
out="$("$AP" doctor secondary 2>&1)"; rc=$?
has "doctor says the profile is signed in as another account's address" "$out" "the same Google account as primary"
has "... and that automatic use is refused until it has its own account" "$out" "automatic use is refused until this profile is signed in to its own account"
has "... with the address masked" "$out" "sh***@example.test"
lacks "... and never in full" "$out" "shared.person"
is "doctor counts it as a problem for an automatic account" "$rc" "1"
lacks "... and prints no token" "$out" "CANARY-TOKEN"
# the same through a pin alone (no log of its own readable)
reset_world
signin secondary; "$AP" init secondary --quiet
signin manual; "$AP" init manual --quiet
plant manual cli-20261130_000001.log "$A"
mkdir -p "$FLEET_STATE_DIR/agy-identity"; printf '%s\n' "shared.person@example.test" > "$FLEET_STATE_DIR/agy-identity/secondary"
unset STUB_EMAIL
out="$("$AP" doctor secondary 2>&1)"; rc=$?
has "doctor also reads it from the pin" "$out" "the same Google account as manual"
is "... as a problem" "$rc" "1"
lacks "... masked" "$out" "shared.person"
# a profile that is not shared is fine
reset_world
plant primary cli-20261130_000001.log "$A"
signin secondary; "$AP" init secondary --quiet
plant secondary cli-20261130_000002.log "$B"
export STUB_EMAIL="$B"
out="$("$AP" doctor secondary 2>&1)"; rc=$?
lacks "doctor says nothing of sharing for a profile on its own account" "$out" "same Google account as"
is "... and passes" "$rc" "0"
# a by-hand account that matches a profile is told, but it is no problem for it
reset_world
plant primary cli-20261130_000001.log "$A"
signin secondary; "$AP" init secondary --quiet
mkdir -p "$FLEET_STATE_DIR/agy-identity"; printf '%s\n' "shared.person@example.test" > "$FLEET_STATE_DIR/agy-identity/secondary"
unset STUB_EMAIL
out="$("$AP" doctor primary 2>&1)"
has "doctor for the by-hand account names the profile that shares it" "$out" "the same Google account as secondary"

done_
