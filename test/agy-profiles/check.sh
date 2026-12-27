#!/usr/bin/env bash
#
# agy-profile check, pin and doctor: when automatic use is allowed, how the
# signed-in account is learned (agy's own log, never the token), and what the
# doctor shows. A stub agy; nothing reaches the owner's agy.
#
#   bash test/agy-profiles/check.sh
set -u
# shellcheck source=common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

jsonf() { printf '%s' "$1" | jq -r "$2"; }

# A non-automatic account is refused even when signed in with a known identity.
signin manual; export STUB_EMAIL="manual.person@example.test"
out="$("$AP" check manual --json 2>/dev/null)"; rc=$?
is "check refuses an account that is not automatic" "$rc" "1"
is "... and says why" "$(jsonf "$out" .reason)" "not-automatic"
is "... without starting agy" "$(calls)" "0"
out="$("$AP" check primary --json 2>/dev/null)"; rc=$?
is "check refuses the primary (declared not automatic)" "$rc" "1"
is "... for that reason" "$(jsonf "$out" .reason)" "not-automatic"
"$AP" check nosuch >/dev/null 2>&1; is "check refuses an undeclared account" "$?" "1"
is "... json reason" "$("$AP" check nosuch --json 2>/dev/null | jq -r .reason)" "undeclared"

# A signed-out account is refused and agy is never started for it (a signed-out
# agy in print mode starts a browser sign-in).
"$AP" init secondary --quiet
out="$("$AP" check secondary --json 2>/dev/null)"; rc=$?
is "check refuses a signed-out account" "$rc" "1"
is "... reason" "$(jsonf "$out" .reason)" "signed-out"
is "agy was not started for a signed-out account" "$(calls)" "0"
"$AP" check secondary >/dev/null 2>"$W/err"; has "the human form says it on stderr" "$(cat "$W/err")" "signed-out"

# Signed in, expect null: the first identity is pinned, a later one refused.
signin secondary; export STUB_EMAIL="First.Account@Example.test"
out="$("$AP" check secondary --json 2>/dev/null)"; rc=$?
is "check passes for a signed-in automatic account" "$rc" "0"
is "... ok true" "$(jsonf "$out" .ok)" "true"
is "... the identity is masked in the output" "$(jsonf "$out" .identity)" "fi***@example.test"
is "... pinned on first sight" "$(jsonf "$out" .identity_source)" "pinned-now"
is "the pin is the lowercase address" "$(cat "$FLEET_STATE_DIR/agy-identity/secondary")" "first.account@example.test"
is "the pin file is 0600" "$(/usr/bin/stat -f %Lp "$FLEET_STATE_DIR/agy-identity/secondary")" "600"
is "the pin folder is 0700" "$(/usr/bin/stat -f %Lp "$FLEET_STATE_DIR/agy-identity")" "700"
is "agy models was the only call, run under the profile HOME" "$(grep ^HOME= "$STUB_LOG")" "HOME=$(P secondary) PROFILE= REAL= ARGS=models"
# A log already on disk is never trusted: every check asks agy again.
n="$(calls)"; "$AP" check secondary >/dev/null 2>&1
is "a recent log is not trusted: agy is asked again" "$(calls)" "$((n + 1))"
"$AP" check secondary >/dev/null 2>&1; is "an unchanged identity passes again" "$?" "0"
is "... and agy was asked again" "$(calls)" "$((n + 2))"
export STUB_EMAIL="second.account@example.test"
out="$("$AP" check secondary --json 2>/dev/null)"; rc=$?
is "a different identity than the pinned one is refused" "$rc" "1"
is "... reason" "$(jsonf "$out" .reason)" "identity-mismatch"
is "the pin is not silently replaced" "$(cat "$FLEET_STATE_DIR/agy-identity/secondary")" "first.account@example.test"

export STUB_EMAIL="first.account@example.test"
"$AP" check secondary >/dev/null 2>&1; is "back to the pinned account passes" "$?" "0"

# expect declared: compared case-insensitively, no pin is written.
signin tertiary; "$AP" init tertiary --quiet
export STUB_EMAIL="other.person@example.test"
out="$("$AP" check tertiary --json 2>/dev/null)"; rc=$?
is "an identity that differs from expect is refused" "$rc" "1"
is "... reason" "$(jsonf "$out" .reason)" "identity-mismatch"
is "... the source is expect" "$(jsonf "$out" .identity_source)" "expect"
export STUB_EMAIL="EXPECTED.person@example.test"
"$AP" check tertiary >/dev/null 2>&1; is "the expected account passes whatever its case" "$?" "0"
[ ! -e "$FLEET_STATE_DIR/agy-identity/tertiary" ] && ok "no pin is written when expect is declared" || bad "no pin is written when expect is declared"

# Identity that cannot be learned: refused, with the way out.
rm -rf "$(P secondary)/.gemini/antigravity-cli/log"; export STUB_EMAIL=""
"$AP" check secondary >/dev/null 2>&1; is "no identity in agy's log is a refusal" "$?" "1"
is "... reason" "$("$AP" check secondary --json 2>/dev/null | jq -r .reason)" "identity-unknown"

# The identity comes only from the one phrase: decoys on other lines are ignored.
export STUB_EMAIL="real.one@example.test"
"$AP" pin secondary >/dev/null 2>&1
is "pin with no address records what the log names" "$(cat "$FLEET_STATE_DIR/agy-identity/secondary")" "real.one@example.test"
lacks "the decoy address on another log line is never taken" "$(cat "$FLEET_STATE_DIR/agy-identity/secondary")" "decoy"
"$AP" pin secondary "Typed.By.Owner@example.test" >/dev/null 2>&1
is "pin with an address records it (lowercase)" "$(cat "$FLEET_STATE_DIR/agy-identity/secondary")" "typed.by.owner@example.test"
"$AP" pin secondary "not an address" >/dev/null 2>&1; is "pin refuses a string that is not an address" "$?" "2"
rm "$(P manual)/.gemini/antigravity-cli/antigravity-oauth-token"
"$AP" pin manual >/dev/null 2>&1; is "pin with no address needs a signed-in account" "$?" "2"
"$AP" pin primary "me@example.test" >/dev/null 2>&1; is "the primary can be pinned by hand" "$?" "0"

# The real home names the primary without a profile: agy models runs there, and a
# log that was already on disk (here a different address) is not the answer.
rm -f "$STUB_DIR/keychain-signed-in"; mkdir -p "$G/antigravity-cli/log"
printf 'I1130 18:00:00.000000       1 server_oauth.go:226] OAuth: authenticated successfully as Old.Planted@Example.test\n' > "$G/antigravity-cli/log/cli-20261130_000001.log"
touch "$STUB_DIR/keychain-signed-in"; export STUB_EMAIL="Prim.Ary@Example.test"
out="$("$AP" doctor primary 2>&1)"
has "doctor names the primary's identity from the log agy just wrote, masked" "$out" "pr***@example.test"
lacks "... and not from the older log already there" "$out" "ol***@example.test"

# doctor
signin secondary; export STUB_EMAIL="second.account@example.test"; "$AP" pin secondary >/dev/null
out="$("$AP" doctor secondary 2>&1)"; rc=$?
is "doctor passes for a signed-in, linked, local profile" "$rc" "0"
has "doctor shows the alias" "$out" "agy-secondary"
has "doctor shows signed in" "$out" "signed in         yes"
has "doctor shows the identity masked to two characters and the domain" "$out" "se***@example.test"
lacks "doctor never prints a full address" "$out" "second.account"
has "doctor says the profile is outside Drive" "$out" "outside Drive and iCloud"
has "doctor says the shared files are linked" "$out" "linked"
has "doctor marks the real-home check unverified" "$out" "UNVERIFIED"
has "doctor prints the one-line command" "$out" 'home: real'
has "the command names the real home" "$out" "\"$HOME\""
oneline="$(printf '%s\n' "$out" | grep -c '^    \[ "\$HOME" = ')"; is "the command is on one line" "$oneline" "1"
cmdline="$(printf '%s\n' "$out" | grep 'echo "home: real"' | sed 's/^ *//')"
res="$(env HOME="$HOME" sh -c "$cmdline" 2>&1)"
has "the printed command runs, and reports the real home" "$res" "home: real"
has "... and finds the git config" "$res" "git: found"
has "... and finds the ssh folder" "$res" "ssh: found"
res="$(env HOME="$(P secondary)" sh -c "$cmdline" 2>&1)"
has "... and reports the profile HOME when HOME is the profile's" "$res" "home: PROFILE"
out="$("$AP" doctor cloudy 2>&1)"; has "doctor flags a profile inside Drive" "$out" "INSIDE a Drive or iCloud folder"
"$AP" doctor cloudy >/dev/null 2>&1; is "... and exits non-zero" "$?" "1"
out="$("$AP" doctor manual 2>&1)"; has "doctor says an account is signed out" "$out" "signed in         no"
# Two accounts on one Google account would count one quota twice.
signin manual; signin viadrive 2>/dev/null; export STUB_EMAIL="second.account@example.test"
"$AP" init manual --quiet
out="$("$AP" doctor 2>&1)"
has "doctor without a name walks every account" "$out" "agy-tertiary"
has "doctor warns when two accounts are one Google account" "$out" "same Google account"
lacks "no output carries the token" "$out" "CANARY-TOKEN"
lacks "no output carries the full address anywhere" "$out" "second.account@example"

# A bound that runs out is its own answer (2026-12-27: a check took 71 s under
# load and read as a refusal everywhere). Status 124, never a reason that says
# something about the account.
rm -rf "$HOME/.agy-profiles" "$FLEET_STATE_DIR/agy-identity"
"$AP" init secondary --quiet; signin secondary
: > "$W/agy-hang"
out="$(AGY_PROFILE_BOUND=1 "$AP" check secondary --json 2>/dev/null)"; rc=$?
is "check with agy models past its bound exits 124" "$rc" "124"
is "... reason timed-out, not identity-unknown" "$(jsonf "$out" .reason)" "timed-out"
is "... and ok is false" "$(jsonf "$out" .ok)" "false"
rm -f "$W/agy-hang"
# tertiary again, with a keychain of its own and no token file.
rm -rf "$(P tertiary)"; "$AP" init tertiary --quiet
mkdir -p "$(P tertiary)/Library/Keychains"; : > "$(P tertiary)/Library/Keychains/login.keychain-db"
rm -f "$W/keychain-signed-in"; : > "$W/keychain-slow"
out="$("$AP" check tertiary --json 2>/dev/null)"; rc=$?
is "a keychain probe past its bound exits 124" "$rc" "124"
is "... reason timed-out, not signed-out" "$(jsonf "$out" .reason)" "timed-out"
rm -f "$W/keychain-slow"
is "a keychain item that is not there is still signed-out" "$("$AP" check tertiary --json 2>/dev/null | jq -r .reason)" "signed-out"

# The probe hanging for real, so that the limit itself is what ends it.
: > "$W/keychain-hang"
start=$(date +%s)
out="$(AGY_PROFILE_PROBE_BOUND=1 "$AP" check tertiary --json 2>/dev/null)"; rc=$?
is "a keychain probe that hangs is stopped at its limit and exits 124" "$rc:$(jsonf "$out" .reason)" "124:timed-out"
[ $(( $(date +%s) - start )) -lt 15 ] && ok "... well before the hang would have ended" || bad "the probe was not stopped at its limit"
rm -f "$W/keychain-hang"

# run, pin, list and doctor do not call a probe that never answered "signed out".
: > "$W/keychain-slow"; : > "$STUB_LOG"
out="$("$AP" run tertiary -- --print=hi 2>&1)"; rc=$?
is "run in print mode exits 75 when the probe never answered" "$rc" "75"
has "... saying the probe timed out" "$out" "sign-in probe timed out"
lacks "... not that the account is signed out" "$out" "is signed out"
is "... and agy was not started" "$(calls)" "0"
out="$("$AP" pin tertiary 2>&1)"; rc=$?
is "pin exits 75 too" "$rc" "75"
lacks "... and does not say signed out" "$out" "is signed out"
has "list says there was no answer" "$("$AP" list 2>/dev/null | grep agy-tertiary)" "no-answer"
is "... and list --json says neither yes nor no" "$("$AP" list --json 2>/dev/null | jq -c '.agy[] | select(.name == "tertiary") | .signed_in')" "null"
has "doctor says it does not know" "$("$AP" doctor tertiary 2>&1)" "signed in         unknown"
rm -f "$W/keychain-slow"

done_
