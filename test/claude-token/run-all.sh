#!/usr/bin/env bash
# Claude Code login snapshots kept in secrets.env.age, per host and per
# identity (2026-10-26), offline: SCRATCH keychains (never the login
# keychain: every `security` call gets one through CLAUDE_AUTH_KEYCHAIN), a
# scratch age identity and secrets.env.age, fake profiles, a scratch HOME and
# a fake claude.
#
#   bash test/claude-token/run-all.sh
#
# What has to hold, and why each is here:
#   - claude-auth --capture builds {"service","account","secret",
#     "oauthAccount"} from the Keychain item and the profile, byte for byte,
#     skips an identity that is not logged in, and never puts the secret on
#     a command line (a `security` shim and exported function shims log every
#     argv), in its output, or in a file of its own;
#   - restore-secrets decodes ONLY this host's two snapshots, atomically,
#     0600 in a 0700 directory, removes one whose secret is gone, and leaves
#     the files alone when the secrets cannot be read;
#   - claude-auth --restore (and claude-launch, which calls it) imports a
#     snapshot only for a logged-out identity -- item missing AND no
#     .oauthAccount -- and never overwrites an item or an .oauthAccount;
#   - pending names a missing snapshot with the owner's command.
# The secrets are obviously fake placeholders; assertions compare with cmp,
# jq or grep -q and never print one.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RS="$W/scripts/restore-secrets.sh"
CA="$W/scripts/claude-auth.sh"
LAUNCH="$W/scripts/claude-launch.sh"
PS="$W/scripts/pending-setup.sh"
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$PATH"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
lacks(){ case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }
yes_() { if "$@"; then echo yes; else echo no; fi; }
mode() { /usr/bin/stat -f '%Lp' "$1" 2>/dev/null; }
stamp(){ /usr/bin/stat -f '%i %m' "$1" 2>/dev/null; }

command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || {
  echo "  SKIP  age, age-keygen or jq not on PATH"; echo; echo "claude-token: 0 passed, 0 failed"; exit 77; }
[ -x /usr/bin/security ] || { echo "  SKIP  no /usr/bin/security"; echo; echo "claude-token: 0 passed, 0 failed"; exit 77; }

T="$(mktemp -d)"
LIST_BEFORE="$(/usr/bin/security list-keychains -d user)"
KCS=()
cleanup() {
  local k
  for k in ${KCS[@]+"${KCS[@]}"}; do /usr/bin/security delete-keychain "$k" >/dev/null 2>&1; done
  rm -rf "$T"
}
trap cleanup EXIT
unset SC_AGE_KEY SC_HOST CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CONFIG_DIR CLAUDE_PERSONAL_CONFIG_DIR CLAUDE_AUTH_KEYCHAIN
newkc() {  # newkc <name>: a scratch keychain, unlocked, no lock timeout
  local kc="$T/$1.keychain-db"
  [ -n "$T" ] && [ -d "$T" ] || return 1
  /usr/bin/security create-keychain -p "scratch-$RANDOM-$RANDOM-$$" "$kc" >/dev/null 2>&1 || return 1
  /usr/bin/security set-keychain-settings "$kc" >/dev/null 2>&1
  KCS+=("$kc"); printf '%s' "$kc"
}
kc_add() {  # kc_add <keychain> <service> <account> <secret>: through stdin, as the script does
  printf '%s' "$4" | "$T/libexec/keychain-put" -s "$2" -a "$3" -k "$1" >/dev/null 2>&1
}
kc_secret_is() {  # kc_secret_is <keychain> <service> <account> <value>: yes/no, prints nothing else
  if /usr/bin/security find-generic-password -s "$2" -a "$3" -w "$1" 2>/dev/null | cmp -s - <(printf '%s\n' "$4"); then echo yes; else echo no; fi
}
kc_has() { if /usr/bin/security find-generic-password -s "$2" -a "$3" "$1" >/dev/null 2>&1; then echo yes; else echo no; fi; }

K="$T/age-key.txt"; age-keygen -o "$K" 2>/dev/null
age-keygen -o "$T/wrong-key.txt" 2>/dev/null
ENC="$T/repo/secrets.env.age"; mkdir -p "$T/repo"
cp "$W/secrets.env.example" "$T/repo/secrets.env.example"
printf 'GH_TOKEN=dummy\n' | age -r "$(age-keygen -y "$K")" -o "$ENC"
export ICLOUD_ROOT="$T/icloud-root"
plain_value() { age --decrypt --identity "$K" "$ENC" 2>/dev/null | awk -v k="$1=" 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }'; }

# The `security` every script reaches by name: logs its argv, then runs the
# real one. A function cannot stand in here, because claude-launch runs
# under `env -i`.
mkdir -p "$T/bin"
SECLOG="$T/security-argv.log"; : > "$SECLOG"
cat > "$T/bin/security" <<EOF
#!/bin/bash
printf '%s\n' "security \$*" >> "$SECLOG"
printf '%s\n' "security \$*" >> "$T/security-all.log"
exec /usr/bin/security "\$@"
EOF
chmod 755 "$T/bin/security"
# keychain-put, built from helpers/keychain-put.m as the overlay builds it,
# behind a wrapper that logs its argv too. KP_CORRUPT=1 makes the wrapper
# change the bytes on their way in, to prove a bad import is caught.
command -v /usr/bin/cc >/dev/null 2>&1 && mkdir -p "$T/libexec" \
  && /usr/bin/cc -fobjc-arc -framework Foundation -framework Security "$W/helpers/keychain-put.m" -o "$T/libexec/keychain-put" 2>/dev/null \
  || { echo "  SKIP  no compiler for helpers/keychain-put.m"; echo; echo "claude-token: 0 passed, 0 failed"; exit 77; }
KPLOG="$T/keychain-put-argv.log"; : > "$KPLOG"
cat > "$T/bin/keychain-put" <<KPEOF
#!/bin/bash
printf '%s\n' "keychain-put \$*" >> "$KPLOG"
if [ -n "\${KP_CORRUPT:-}" ]; then { cat; printf 'x'; } | "$T/libexec/keychain-put" "\$@"; exit \$?; fi
exec "$T/libexec/keychain-put" "\$@"
KPEOF
chmod 755 "$T/bin/keychain-put"
export PATH="$T/bin:$PATH"
# By name, not by PATH: the scripts seed the system profile ahead of $T/bin,
# so after a switch has installed keychain-put that one won and these
# assertions read an empty log (#235: 146 passed, 6 failed on the work Mac).
export CLAUDE_AUTH_KEYCHAIN_PUT="$T/bin/keychain-put"
# argv_watch: every other command run by name, through exported functions
# (see test/credentials/restore.sh).
WATCHED="jq base64 tr xxd mktemp mv rm chmod mkdir cat sed head awk grep cmp age age-keygen bash env"
argv_watch() {
  local log=$1 c; shift
  for c in "$@"; do
    eval "$c() { printf '%s\\n' \"$c \$*\" >> '$log'; command $c \"\$@\"; }"
    # shellcheck disable=SC2163
    export -f "$c"
  done
}

# Invented hosts: the scripts derive a secret's name from SC_HOST alone, so no
# declared name is needed. The hyphen keeps the non-alphanumeric -> "_" rule
# in play, as a real host name exercises it.
WHOST=work-host; WKEY=WORK_HOST     # this Mac
OHOST=test-host; OKEY=TEST_HOST     # the other Mac, whose pair must stay out
H="$T/home"; mkdir -p "$H/.claude" "$H/.claude-personal"
D="$H/.local/state/system-config/claude-auth"
SVC_W="Claude Code-credentials"
SVC_P="Claude Code-credentials-$(printf '%s' "$H/.claude-personal" | /sbin/sha256 -q | cut -c1-8)"
# Placeholders shaped like the JSON Claude Code keeps (quotes, spaces,
# braces), so verbatim means verbatim.
SEC_W='{"claudeAiOauth": {"accessToken": "EXAMPLE-placeholder-work-access", "refreshToken": "EXAMPLE-placeholder-work-refresh", "scopes": ["a b"]}}'
SEC_P='{"claudeAiOauth": {"accessToken": "EXAMPLE-placeholder-personal-access", "refreshToken": "EXAMPLE-placeholder-personal-refresh"}}'
SEC_OTHER='EXAMPLE-placeholder-someone-elses-login'
MARKERS="EXAMPLE-placeholder-work-access EXAMPLE-placeholder-work-refresh EXAMPLE-placeholder-personal-access EXAMPLE-placeholder-personal-refresh"
HEX_W="$(printf '%s' "$SEC_W" | xxd -p | tr -d '\n')"
leaked_in() {   # leaked_in <file...>: yes when a secret marker, or its hex, is in them
  local m
  for m in $MARKERS "${HEX_W:0:40}"; do grep -qF -- "$m" "$@" 2>/dev/null && { echo yes; return; }; done
  echo no
}
OA_W='{"emailAddress":"work@example.invalid","accountUuid":"EXAMPLE-uuid-work"}'
OA_P='{"emailAddress":"me@example.invalid","accountUuid":"EXAMPLE-uuid-personal"}'
logged_in_as() { printf '{"numStartups":3,"oauthAccount":%s}\n' "$2" > "$1"; }
logged_out()   { printf '{"numStartups":3}\n' > "$1"; }
oa_of()        { jq -cS '.oauthAccount' "$1" 2>/dev/null; }

ca() {  # ca <keychain> <args...>: claude-auth for the work Mac, in $H
  local kc=$1; shift
  # Never without a scratch keychain: an empty one would mean the login one.
  [ -f "$kc" ] || { echo "REFUSED: no scratch keychain"; return 99; }
  HOME="$H" SC_HOST=$WHOST SC_PATHS_ENV="$T/no-paths" CLAUDE_AUTH_KEYCHAIN="$kc" \
    AGE_KEY_FILE="$K" SECRETS_ENC="$ENC" bash "$CA" "$@" 2>&1
}
restore() {  # restore [--check]; HOST, KEYF, HOME_ override
  HOME="${HOME_:-$H}" AGE_KEY_FILE="${KEYF:-$K}" SECRETS_ENC="$ENC" SC_PATHS_ENV="$T/no-paths" \
    SC_HOST="${HOST:-$WHOST}" SC_SECRETS_GATE_FILE="$T/gate.off" bash "$RS" "$@" 2>&1
}

KC1="$(newkc source)" || { echo "  FAIL  could not create a scratch keychain"; exit 1; }
kc_add "$KC1" "$SVC_W" tester "$SEC_W"
kc_add "$KC1" "$SVC_P" tester "$SEC_P"
logged_in_as "$H/.claude.json" "$OA_W"
logged_in_as "$H/.claude-personal/.claude.json" "$OA_P"

echo "================ 1. --capture stores both logins as snapshots ================"
: > "$SECLOG"; : > "$T/argv.log"
out="$( argv_watch "$T/argv.log" $WATCHED; ca "$KC1" --capture )"; rc=$?
is "exit 0" "$rc" "0"
says "it names the personal snapshot" "$out" "captured CLAUDE_TOKEN_${WKEY}_CLAUDE"
says "and the work one" "$out" "captured CLAUDE_TOKEN_${WKEY}_CLAUDE_EXTENDED"
says "and says to capture again before an erase" "$out" "right before erasing"
printf '%s\n' "$out" > "$T/out"
is "the output carries no secret" "$(leaked_in "$T/out")" "no"
is "no security argv carried a secret" "$(leaked_in "$SECLOG")" "no"
is "no other argv carried a secret" "$(leaked_in "$T/argv.log")" "no"
v="$(plain_value CLAUDE_TOKEN_${WKEY}_CLAUDE_EXTENDED)"
if [ -n "$v" ] && grep -qF "${v:0:60}" "$T/argv.log" "$SECLOG"; then bad "no argv carried the stored base64"; else ok "no argv carried the stored base64"; fi
if grep -q 'find-generic-password .* -w' "$SECLOG"; then ok "the shim saw the Keychain reads"; else bad "the shim saw the Keychain reads"; fi
printf '%s' "$v" | base64 --decode > "$T/snap-w.json"
plain_value CLAUDE_TOKEN_${WKEY}_CLAUDE | tr -d '\n' | base64 --decode > "$T/snap-p.json"
is "work snapshot: service" "$(jq -r .service "$T/snap-w.json")" "$SVC_W"
is "work snapshot: the account, from the item's attributes" "$(jq -r .account "$T/snap-w.json")" "tester"
if jq -j .secret "$T/snap-w.json" | cmp -s - <(printf '%s' "$SEC_W"); then ok "work snapshot: the secret byte for byte"; else bad "work snapshot: the secret byte for byte"; fi
is "work snapshot: the profile's oauthAccount" "$(jq -cS .oauthAccount "$T/snap-w.json")" "$(printf '%s' "$OA_W" | jq -cS .)"
is "personal snapshot: the hashed service" "$(jq -r .service "$T/snap-p.json")" "$SVC_P"
if jq -j .secret "$T/snap-p.json" | cmp -s - <(printf '%s' "$SEC_P"); then ok "personal snapshot: the secret byte for byte"; else bad "personal snapshot: the secret byte for byte"; fi
is "personal snapshot: its oauthAccount" "$(jq -cS .oauthAccount "$T/snap-p.json")" "$(printf '%s' "$OA_P" | jq -cS .)"
is "the snapshot is these four keys" "$(jq -c 'keys' "$T/snap-w.json")" '["account","oauthAccount","secret","service"]'
is "GH_TOKEN, there before, is untouched" "$(plain_value GH_TOKEN)" "dummy"

echo "================ 2. an identity that is not logged in is skipped ================"
KC3="$(newkc one-identity)"; kc_add "$KC3" "$SVC_W" tester "$SEC_W"
before="$(/sbin/sha256 -q < "$ENC")"
out="$(ca "$KC3" --capture)"; rc=$?
is "exit 0" "$rc" "0"
says "one line says the personal identity is skipped" "$out" "skipped  claude: no Keychain item '$SVC_P' (not logged in on this Mac?)"
is "an unchanged work snapshot leaves the file as it was" "$(/sbin/sha256 -q < "$ENC")" "$before"
KC0="$(newkc empty)"
out="$(ca "$KC0" --capture)"; rc=$?
is "neither logged in: exit 1" "$rc" "1"
says "and says nothing was captured" "$out" "nothing captured"
logged_out "$H/.claude.json"
out="$(ca "$KC1" --capture)"
is "a profile with no oauthAccount still captures, oauthAccount null" \
  "$(plain_value CLAUDE_TOKEN_${WKEY}_CLAUDE_EXTENDED | base64 --decode | jq -c .oauthAccount)" "null"
logged_in_as "$H/.claude.json" "$OA_W"
ca "$KC1" --capture >/dev/null
# An item that holds only MCP grants is no login (the personal -ad5bb2ac
# item on the work Mac, 2026-10-26): refused, by service, and the login is
# found in a named item instead.
SEC_MCP='{"mcpOAuth": {"atlassian|EXAMPLE": {"accessToken": "EXAMPLE-placeholder-mcp-only"}}}'
SVC_ALT="Claude Code-credentials-19f7dc62"
KC9="$(newkc mcp-only)"; kc_add "$KC9" "$SVC_W" tester "$SEC_W"; kc_add "$KC9" "$SVC_P" tester "$SEC_MCP"
before_p="$(plain_value CLAUDE_TOKEN_${WKEY}_CLAUDE)"
out="$(ca "$KC9" --capture)"; rc=$?
is "an MCP-only item: the run still exits 0 for the other identity" "$rc" "0"
says "it is refused, naming the item it read" "$out" "skipped  claude: '$SVC_P' holds no claudeAiOauth login"
says "with the way to name the right one" "$out" "claude-auth --capture --service claude="
is "the stored personal snapshot is untouched" "$(plain_value CLAUDE_TOKEN_${WKEY}_CLAUDE)" "$before_p"
kc_add "$KC9" "$SVC_ALT" tester "$SEC_P"
out="$(ca "$KC9" --capture --service claude="$SVC_ALT")"; rc=$?
is "--service: exit 0" "$rc" "0"
says "--service: the named item is captured, and says so" "$out" "captured CLAUDE_TOKEN_${WKEY}_CLAUDE (from '$SVC_ALT')"
is "the snapshot records the item it came from" "$(plain_value CLAUDE_TOKEN_${WKEY}_CLAUDE | base64 --decode | jq -r .service)" "$SVC_ALT"
if plain_value CLAUDE_TOKEN_${WKEY}_CLAUDE | base64 --decode | jq -j .secret | cmp -s - <(printf '%s' "$SEC_P"); then ok "and its login, byte for byte"; else bad "and its login, byte for byte"; fi
out="$(ca "$KC9" --capture --service 'claude=Claude Code-credentials-NOTHEX!!')"
says "--service with a malformed item name is refused" "$out" "is not a claude item name"
out="$(ca "$KC9" --capture --service bogus)"; rc=$?
is "--service without <identity>=: exit 2" "$rc" "2"
printf '%s' "$out" > "$T/out"; is "none of it printed a secret" "$(leaked_in "$T/out"; grep -qF EXAMPLE-placeholder-mcp-only "$T/out" && echo leaked)" "no"
# Two items under ONE service (the work Mac, 2026-10-26, #234): an MCP-only
# item under account "unknown", which a lookup by service alone returns, and
# the login under the user's own name. The user's account is captured
# without --service. The second item goes in through `security` itself
# (placeholder data), since keychain-put refuses a service that has an item.
KC11="$(newkc two-accounts)"; kc_add "$KC11" "$SVC_W" tester "$SEC_W"; kc_add "$KC11" "$SVC_P" unknown "$SEC_MCP"
/usr/bin/security add-generic-password -s "$SVC_P" -a tester -w "$SEC_P" "$KC11" >/dev/null 2>&1
is "fixture: both items are there" "$(kc_has "$KC11" "$SVC_P" unknown)$(kc_has "$KC11" "$SVC_P" tester)" "yesyes"
out="$(CLAUDE_AUTH_USER=tester ca "$KC11" --capture)"; rc=$?
is "two accounts under one service: exit 0" "$rc" "0"
says "the user's own account is captured" "$out" "captured CLAUDE_TOKEN_${WKEY}_CLAUDE (from '$SVC_P')"
is "and the snapshot names that account" "$(plain_value CLAUDE_TOKEN_${WKEY}_CLAUDE | base64 --decode | jq -r .account)" "tester"
ca "$KC1" --capture >/dev/null
out="$(KEYF=x HOME="$H" SC_HOST=$WHOST SC_PATHS_ENV="$T/no-paths" CLAUDE_AUTH_KEYCHAIN="$KC1" \
  AGE_KEY_FILE="$T/absent-key.txt" SECRETS_ENC="$ENC" bash "$CA" --capture 2>&1)"; rc=$?
is "secrets-edit without its key: exit 1" "$rc" "1"
is "and the failure prints no secret" "$(printf '%s\n' "$out" > "$T/out"; leaked_in "$T/out")" "no"

echo "================ 3. restore-secrets writes this host's two snapshots ================"
# The other Mac's pair, so "only this host's" has something to leave out.
CAR_W="$(jq -cn '{service:"Claude Code-credentials",account:"tester",secret:"EXAMPLE-placeholder-other-work",oauthAccount:null}' | base64 | tr -d '\n')"
CAR_P="$(jq -cn '{service:"Claude Code-credentials-00000000",account:"tester",secret:"EXAMPLE-placeholder-other-personal",oauthAccount:null}' | base64 | tr -d '\n')"
{ age --decrypt --identity "$K" "$ENC"; printf "CLAUDE_TOKEN_${OKEY}_CLAUDE_EXTENDED=%s\nCLAUDE_TOKEN_${OKEY}_CLAUDE=%s\n" "$CAR_W" "$CAR_P"; } \
  | age -r "$(age-keygen -y "$K")" -o "$ENC.new" && mv "$ENC.new" "$ENC"
cp "$ENC" "$T/enc.full"
out="$(restore)"; rc=$?
is "exit 0" "$rc" "0"
if cmp -s "$D/claude-extended.json" "$T/snap-w.json"; then ok "claude-extended.json is the work snapshot, decoded"; else bad "claude-extended.json is the work snapshot, decoded"; fi
if cmp -s "$D/claude.json" "$T/snap-p.json"; then ok "claude.json is the personal snapshot"; else bad "claude.json is the personal snapshot"; fi
is "the directory is 0700" "$(mode "$D")" "700"
is "claude.json is 0600" "$(mode "$D/claude.json")" "600"
is "claude-extended.json is 0600" "$(mode "$D/claude-extended.json")" "600"
is "the other Mac's snapshots are in no file" "$(grep -rqF 'EXAMPLE-placeholder-other' "$D" && echo yes || echo no)" "no"
is "only the two files" "$(find "$D" -type f | wc -l | tr -d ' ')" "2"
says "it names what it wrote" "$out" "claude-auth: wrote claude.json from CLAUDE_TOKEN_${WKEY}_CLAUDE"
printf '%s\n' "$out" > "$T/out"
is "the output carries no secret" "$(leaked_in "$T/out")" "no"
s1="$(stamp "$D/claude.json") $(stamp "$D/claude-extended.json")"
out="$(restore)"
is "a second run rewrites nothing" "$(stamp "$D/claude.json") $(stamp "$D/claude-extended.json")" "$s1"
lacks "and prints nothing about it" "$out" "claude-auth"
H2="$T/home-other"; mkdir -p "$H2"
HOME_="$H2" HOST=$OHOST restore >/dev/null
is "the other host writes its own pair" "$(jq -r .secret "$H2/.local/state/system-config/claude-auth/claude-extended.json")" "EXAMPLE-placeholder-other-work"
is "and none of the first host's" "$(leaked_in "$H2/.local/state/system-config/claude-auth/"*)" "no"
H3="$T/home-check"; mkdir -p "$H3"
out="$(HOME_="$H3" restore --check)"
says "--check names them present" "$out" "CLAUDE_TOKEN_${WKEY}_CLAUDE_EXTENDED present"
is "--check writes nothing" "$(yes_ [ -e "$H3/.local/state/system-config/claude-auth" ])" "no"
printf '%s\n' "$out" > "$T/out"; is "--check prints no secret" "$(leaked_in "$T/out")" "no"

echo "================ 4. unavailable secrets leave the files alone; a gone secret removes one ================"
s1="$(stamp "$D/claude.json") $(stamp "$D/claude-extended.json")"
KEYF="$T/absent-key.txt" restore >/dev/null; rc=$?
is "key missing (rc 1): exit 0" "$rc" "0"
is "key missing: files untouched" "$(stamp "$D/claude.json") $(stamp "$D/claude-extended.json")" "$s1"
mv "$ENC" "$ENC.away"; restore >/dev/null; mv "$ENC.away" "$ENC"
is "ciphertext missing (rc 2): files untouched" "$(stamp "$D/claude.json") $(stamp "$D/claude-extended.json")" "$s1"
KEYF="$T/wrong-key.txt" restore >/dev/null; rc=$?
is "wrong key (rc 4) is still an error" "$rc" "4"
is "wrong key: files untouched" "$(stamp "$D/claude.json") $(stamp "$D/claude-extended.json")" "$s1"
chmod 000 "$K"; restore >/dev/null; chmod 600 "$K"
is "unopenable key (rc 8): files untouched" "$(stamp "$D/claude.json") $(stamp "$D/claude-extended.json")" "$s1"
age --decrypt --identity "$K" "$T/enc.full" | sed "s/^CLAUDE_TOKEN_${WKEY}_CLAUDE=.*/CLAUDE_TOKEN_${WKEY}_CLAUDE=bm90IGpzb24=/" \
  | age -r "$(age-keygen -y "$K")" -o "$ENC"
s_before="$(stamp "$D/claude.json")"
out="$(restore)"
says "a value that is not a snapshot is refused" "$out" "is not a Claude login snapshot"
is "and the file it would replace is kept" "$(stamp "$D/claude.json")" "$s_before"
age --decrypt --identity "$K" "$T/enc.full" | grep -v "^CLAUDE_TOKEN_${WKEY}_CLAUDE=" \
  | age -r "$(age-keygen -y "$K")" -o "$ENC"
out="$(restore)"
is "an unset secret removes its file" "$(yes_ [ -e "$D/claude.json" ])" "no"
says "by name" "$out" "removed claude.json (CLAUDE_TOKEN_${WKEY}_CLAUDE is not in secrets.env.age)"
cp "$T/enc.full" "$ENC"; restore >/dev/null
H4="$T/home-link"; mkdir -p "$H4/.local/state/system-config" "$T/link-target"
ln -s "$T/link-target" "$H4/.local/state/system-config/claude-auth"
out="$(HOME_="$H4" restore)"
is "a symlinked directory is never written through" "$(find "$T/link-target" -type f | wc -l | tr -d ' ')" "0"
says "and it says why" "$out" "is not a plain directory"

echo "================ 5. --restore imports a logged-out identity, and only then ================"
# The same Mac after an erase: the same HOME path, an empty keychain, profiles
# without a login. restore-secrets already wrote the snapshot files above.
KC2="$(newkc rebuilt)"
logged_out "$H/.claude.json"; chmod 644 "$H/.claude.json"
rm -f "$H/.claude-personal/.claude.json"
: > "$SECLOG"; : > "$T/argv.log"
out="$( argv_watch "$T/argv.log" $WATCHED; ca "$KC2" --restore )"; rc=$?
is "exit 0" "$rc" "0"
is "the work item is back" "$(kc_secret_is "$KC2" "$SVC_W" tester "$SEC_W")" "yes"
is "the personal item is back, under its hashed service" "$(kc_secret_is "$KC2" "$SVC_P" tester "$SEC_P")" "yes"
is "the work profile has its oauthAccount" "$(oa_of "$H/.claude.json")" "$(printf '%s' "$OA_W" | jq -cS .)"
is "and keeps its other keys" "$(jq -r .numStartups "$H/.claude.json")" "3"
is "and its mode (0644)" "$(mode "$H/.claude.json")" "644"
is "a missing personal profile is created with its oauthAccount" "$(oa_of "$H/.claude-personal/.claude.json")" "$(printf '%s' "$OA_P" | jq -cS .)"
is "at 0600" "$(mode "$H/.claude-personal/.claude.json")" "600"
says "it says it restored" "$out" "restored the claude-extended login"
printf '%s\n' "$out" > "$T/out"
is "no secret in the output" "$(leaked_in "$T/out")" "no"
is "no security argv carried the secret or its hex" "$(leaked_in "$SECLOG")" "no"
is "no other argv carried it" "$(leaked_in "$T/argv.log")" "no"
is "keychain-put's argv carried it neither" "$(leaked_in "$KPLOG")" "no"
if grep -q '^keychain-put -s Claude Code-credentials -a tester -k ' "$KPLOG"; then ok "the write went through keychain-put, the secret on stdin"; else bad "the write went through keychain-put, the secret on stdin"; fi
if grep -q 'find-generic-password -s Claude Code-credentials -a tester -w' "$SECLOG"; then ok "the import was read back"; else bad "the import was read back"; fi
is "the restore is recorded, once per snapshot, 0600" "$(mode "$D/claude-extended.restored")" "600"
is "no temp profile left" "$(find "$H" -maxdepth 2 -name '.claude.json.*' | wc -l | tr -d ' ')" "0"
out="$(ca "$KC2" --restore)"
says "a second run has nothing to do" "$out" "nothing to restore"

echo "================ 6. never over an existing item or oauthAccount ================"
KC4="$(newkc has-item)"; kc_add "$KC4" "$SVC_W" tester "$SEC_OTHER"
logged_out "$H/.claude.json"
out="$(ca "$KC4" --restore --force claude-extended)"
is "an existing item is not overwritten" "$(kc_secret_is "$KC4" "$SVC_W" tester "$SEC_OTHER")" "yes"
is "and the profile is left without one" "$(oa_of "$H/.claude.json")" "null"
KC5="$(newkc no-item)"
OA_X='{"emailAddress":"someone@example.invalid"}'
logged_in_as "$H/.claude.json" "$OA_X"
out="$(ca "$KC5" --restore --force claude-extended)"
is "a profile with an oauthAccount is logged in: no item imported" "$(kc_has "$KC5" "$SVC_W" tester)" "no"
is "and its oauthAccount is untouched" "$(oa_of "$H/.claude.json")" "$(printf '%s' "$OA_X" | jq -cS .)"
logged_out "$H/.claude.json"
jq '.service = "Claude Code-credentials-ffffffff"' "$D/claude-extended.json" > "$T/tampered.json"
cp "$D/claude-extended.json" "$T/snap.keep"; cp "$T/tampered.json" "$D/claude-extended.json"
out="$(ca "$KC5" --restore --force claude-extended)"; rc=$?
is "a snapshot for another item is refused: exit 1" "$rc" "1"
says "and says so" "$out" "does not name a claude-extended Keychain item"
is "nothing was written" "$(kc_has "$KC5" "Claude Code-credentials-ffffffff" tester)" "no"
cp "$T/snap.keep" "$D/claude-extended.json"; chmod 600 "$D/claude-extended.json"
# A snapshot with no claudeAiOauth is refused on restore too.
jq --arg s "$SEC_MCP" '.secret = $s' "$T/snap.keep" > "$D/claude-extended.json"
out="$(ca "$KC5" --restore --force claude-extended)"; rc=$?
is "a snapshot holding no login: exit 1" "$rc" "1"
says "and says why" "$out" "holds no Claude login"
is "and nothing is written" "$(kc_has "$KC5" "$SVC_W" tester)" "no"
cp "$T/snap.keep" "$D/claude-extended.json"; chmod 600 "$D/claude-extended.json"
# A personal snapshot captured from a named item restores under THAT item.
cp "$D/claude.json" "$T/snap-p.keep"
jq --arg s "$SVC_ALT" '.service = $s' "$T/snap-p.keep" > "$D/claude.json"
KC10="$(newkc alt-item)"; rm -f "$H/.claude-personal/.claude.json"
out="$(ca "$KC10" --restore --force claude)"; rc=$?
is "an item named at capture: restored under it" "$(kc_secret_is "$KC10" "$SVC_ALT" tester "$SEC_P")" "yes"
is "and not under the hash rule's" "$(kc_has "$KC10" "$SVC_P" tester)" "no"
cp "$T/snap-p.keep" "$D/claude.json"; chmod 600 "$D/claude.json"
KC8="$(newkc other-account)"; kc_add "$KC8" "$SVC_W" someone-else "$SEC_OTHER"
out="$(ca "$KC8" --restore --force claude-extended)"
is "an item for the service under ANOTHER account counts as logged in: nothing added" "$(kc_has "$KC8" "$SVC_W" tester)" "no"
jq '.account = "te\"ster"' "$T/snap.keep" > "$D/claude-extended.json"
out="$(ca "$KC5" --restore --force claude-extended)"; rc=$?
is "a malformed account is refused: exit 1" "$rc" "1"
is "and nothing is written" "$(kc_has "$KC5" "$SVC_W" 'te"ster')" "no"
cp "$T/snap.keep" "$D/claude-extended.json"; chmod 600 "$D/claude-extended.json"
out="$(KP_CORRUPT=1 ca "$KC5" --restore --force claude-extended)"; rc=$?
is "an import that reads back different fails: exit 1" "$rc" "1"
says "loudly" "$out" "did not read back as the snapshot; it was removed again"
is "and the item it made is gone" "$(kc_has "$KC5" "$SVC_W" tester)" "no"
lacks "and it never says restored" "$out" "restored the claude-extended login"
mv "$D/claude-extended.json" "$T/snap.away"
out="$(ca "$KC5" --restore claude-extended)"; rc=$?
is "no snapshot on this Mac: exit 0, nothing done" "$rc$(kc_has "$KC5" "$SVC_W" tester)" "0no"
mv "$T/snap.away" "$D/claude-extended.json"
out="$(ca "$KC5" --restore nobody)"; rc=$?
is "an unknown identity: exit 2" "$rc" "2"
out="$(ca "$KC2" --status)"
says "--status names each side" "$out" "claude-extended  Keychain item present"
printf '%s\n' "$out" > "$T/out"; is "--status prints no secret" "$(leaked_in "$T/out")" "no"

echo "================ 7. claude-launch restores a logged-out identity before it starts ================"
mkdir -p "$T/proj"
cat > "$T/bin/fake-claude" <<'EOF'
#!/bin/bash
[ "${1:-}" = agents ] && { printf '[]\n'; exit 0; }
if [ -n "${CLAUDE_CODE_OAUTH_TOKEN+x}" ]; then echo token=set > "$REC"; else echo token=unset > "$REC"; fi
EOF
chmod 755 "$T/bin/fake-claude"
REC="$T/rec"
launch() {  # launch <keychain> <env assignments...> -- <launcher args...>
  local kc=$1 envs=(); shift
  [ -f "$kc" ] || { echo "REFUSED: no scratch keychain" > "$T/launch.out"; return 99; }
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$REC"; : > "$SECLOG"
  ( cd "$T/proj" && env -i HOME="$H" PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$T" \
      SC_CLAUDE_BIN="$T/bin/fake-claude" REC="$REC" CLAUDE_AUTH_KEYCHAIN="$kc" \
      CLAUDE_AUTH_KEYCHAIN_PUT="$CLAUDE_AUTH_KEYCHAIN_PUT" \
      ${envs[@]+"${envs[@]}"} bash "$LAUNCH" "$@" </dev/null >"$T/launch.out" 2>&1 )
}
KC6="$(newkc launch)"
rm -f "$D"/*.restored   # a rebuilt Mac has restored nothing yet
logged_out "$H/.claude.json"; logged_out "$H/.claude-personal/.claude.json"
launch "$KC6" -- --dry-run -p hi
says "--dry-run says it would restore" "$(cat "$T/launch.out")" "claude-extended is logged out; a real launch first restores it"
is "--dry-run writes no item" "$(kc_has "$KC6" "$SVC_W" tester)" "no"
launch "$KC6" -- -p hi
is "claude-extended, logged out: restored before the session" "$(kc_secret_is "$KC6" "$SVC_W" tester "$SEC_W")" "yes"
is "the session started" "$(cat "$REC")" "token=unset"
says "the launch said so" "$(cat "$T/launch.out")" "restored the claude-extended login"
is "the launch printed no secret" "$(leaked_in "$T/launch.out")" "no"
is "no security argv carried it" "$(leaked_in "$SECLOG")" "no"
launch "$KC6" CLAUDE_CONFIG_DIR="$H/.claude-personal" -- -p hi
is "claude, logged out: its own item, under the hashed service" "$(kc_secret_is "$KC6" "$SVC_P" tester "$SEC_P")" "yes"
launch "$KC6" -- -p hi
is "logged in now: security is never called" "$(wc -l < "$SECLOG" | tr -d ' ')" "0"
is "and no OAuth token variable, ever" "$(cat "$REC")" "token=unset"
# A deliberate /logout: the item and .oauthAccount gone. The same snapshot
# is not imported again (review, M1).
/usr/bin/security delete-generic-password -s "$SVC_W" -a tester "$KC6" >/dev/null 2>&1
logged_out "$H/.claude.json"
launch "$KC6" -- -p hi
is "after a /logout, the next launch does not log back in" "$(kc_has "$KC6" "$SVC_W" tester)" "no"
launch "$KC6" -- --dry-run -p hi
says "--dry-run says it stays logged out" "$(cat "$T/launch.out")" "already restored once, so it stays logged out"
out="$(ca "$KC6" --restore claude-extended)"
says "claude-auth --restore says the same" "$out" "already restored once from this snapshot"
is "and imports nothing" "$(kc_has "$KC6" "$SVC_W" tester)" "no"
out="$(ca "$KC6" --restore --force claude-extended)"
is "--force imports it again" "$(kc_secret_is "$KC6" "$SVC_W" tester "$SEC_W")" "yes"
/usr/bin/security delete-generic-password -s "$SVC_W" -a tester "$KC6" >/dev/null 2>&1
logged_out "$H/.claude.json"
jq '.oauthAccount.emailAddress = "new@example.invalid"' "$D/claude-extended.json" > "$T/new.json" \
  && cat "$T/new.json" > "$D/claude-extended.json"
launch "$KC6" -- -p hi
is "a NEW snapshot (a new capture) restores by itself" "$(kc_secret_is "$KC6" "$SVC_W" tester "$SEC_W")" "yes"
cp "$T/snap.keep" "$D/claude-extended.json"; chmod 600 "$D/claude-extended.json"
KC7="$(newkc launch-auth)"; logged_out "$H/.claude.json"
launch "$KC7" -- auth status
is "\`auth\` sees the state as it is: nothing restored" "$(kc_has "$KC7" "$SVC_W" tester)" "no"
mkdir -p "$T/other-config"
launch "$KC7" CLAUDE_CONFIG_DIR="$T/other-config" -- -p hi
is "a config dir that is neither identity: nothing restored" "$(kc_has "$KC7" "$SVC_W" tester)" "no"

echo "================ 8. sizes: 1 to 64 KB secrets survive capture and restore byte for byte ================"
# `security -i` cut every line from 4,196 bytes up (review H1, measured
# 2026-10-26); a real login item carries MCP grants and is several KB.
for kb in 1 3 8 32 64; do
  big="$(head -c $((kb * 1024)) /dev/urandom | base64 | tr -d '\n' | head -c $((kb * 1024 - 40)))"
  secret="{\"claudeAiOauth\": {\"accessToken\": \"EXAMPLE-placeholder-$big\", \"refreshToken\": \"EXAMPLE-placeholder-r\"}}"
  ks="$(newkc "src-$kb")"; kd="$(newkc "dst-$kb")"
  kc_add "$ks" "$SVC_W" tester "$secret"
  logged_in_as "$H/.claude.json" "$OA_W"
  ca "$ks" --capture >/dev/null
  restore >/dev/null
  logged_out "$H/.claude.json"; rm -f "$D/claude-extended.restored"
  : > "$KPLOG"
  out="$(ca "$kd" --restore claude-extended)"; rc=$?
  is "${kb} KB: restore exit 0" "$rc" "0"
  is "${kb} KB: the item reads back byte for byte" "$(kc_secret_is "$kd" "$SVC_W" tester "$secret")" "yes"
  if grep -qF "${big:0:32}" "$KPLOG" "$SECLOG"; then bad "${kb} KB: no argv carried it"; else ok "${kb} KB: no argv carried it"; fi
done
cp "$T/snap.keep" "$D/claude-extended.json"; chmod 600 "$D/claude-extended.json"

echo "================ 9. pending names a missing snapshot ================"
printf "SC_HOST='$WHOST'\nSC_ROLE='personal'\n" > "$T/paths.env"
pend() { HOME="$1" SC_PATHS_ENV="$T/paths.env" AGE_KEY_FILE="$K" SECRETS_ENC="$ENC" bash "$PS" 2>&1 | grep -A1 'snapshot of this Mac'; }
HP="$T/home-pending"; mkdir -p "$HP"
out="$(pend "$HP")"
says "both names" "$out" "CLAUDE_TOKEN_${WKEY}_CLAUDE, CLAUDE_TOKEN_${WKEY}_CLAUDE_EXTENDED"
says "and the owner's command" "$out" "claude-auth --capture"
says "and the commit" "$out" "commit and push secrets.env.age"
HOME="$HP" SC_PATHS_ENV="$T/paths.env" bash "$PS" >/dev/null 2>&1; is "pending exits 0" "$?" "0"
HOME_="$HP" restore >/dev/null
is "silent once restore-secrets wrote both" "$(pend "$HP")" ""
says "a logged-out identity with a snapshot is told to restore it" \
  "$(HOME="$HP" SC_PATHS_ENV="$T/paths.env" bash "$PS" 2>&1 | grep -A1 'WORK identity is not logged in')" "claude-auth --restore claude-extended"
rm -f "$HP/.local/state/system-config/claude-auth/claude.json"
mkdir -p "$HP/.cache/system-config"; printf 'unavailable rc=6\n' > "$HP/.cache/system-config/secrets.status"
is "silent while the last read failed (the secrets item speaks)" "$(pend "$HP")" ""
rm -f "$HP/.cache/system-config/secrets.status"
printf "SC_HOST='$OHOST'\nSC_ROLE='personal'\n" > "$T/paths.env"
says "on the other host, that host's names" "$(pend "$T/home-check")" "CLAUDE_TOKEN_${OKEY}_CLAUDE_EXTENDED"

echo "================ 10. the login keychain was never touched ================"
is "the keychain search list is as it was" "$(/usr/bin/security list-keychains -d user)" "$LIST_BEFORE"
is "the scripts called security (the shim saw them)" "$([ -s "$T/security-all.log" ] && echo yes || echo no)" "yes"
# Every call names a scratch keychain (keychain-put's -k is in its own log).
is "every security call named a scratch keychain" "$(grep -cvF "$T/" "$T/security-all.log")" "0"
is "every keychain-put call named one too" "$(grep -cvF -- "-k $T/" "$KPLOG")" "0"

echo
printf 'claude-token: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
