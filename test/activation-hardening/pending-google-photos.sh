#!/usr/bin/env bash
# What `pending` says about the Google Photos MCP server (2026-12-01): on the
# host the registry names it for (the personal Mac) and only while the owner's account
# file or the cookie session is missing, one item in plain words that names the
# exact files; silent everywhere else and once both exist. The REAL
# pending-setup.sh runs against a scratch HOME and a scratch paths.env, so
# nothing is read from the real Mac. Addresses are someone@example.com.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

H="$T/home"
ACCT="$H/.config/system-config/google-photos-mcp/account"
SESS="$H/.local/state/google-photos-mcp/session"
mkdir -p "$H/.config/system-config/fleet" "$T/bin"
# The registry `pending` finds in the home is the host's own fold. The server
# is declared in the personal role's layer, so a personal Mac's holds it and
# the shared file alone (any Mac without that layer) does not; a copy with the
# entry gated to a role stands for the gates `pending` still honours.
HOME_REG="$H/.config/system-config/fleet/mcp-registry.json"
# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
layered_registry "$T/reg-personal.json" "$W/hosts/roles/personal.mcp-registry.json"
jq '(.servers[] | select(.id == "google-photos")).role = "personal"' "$T/reg-personal.json" > "$T/reg-gated.json"
PATHS="$T/paths.env"
paths() { printf "SC_HOST='%s'\nSC_ROLE='%s'\n" "$1" "${2:-personal}" > "$PATHS"; }
pend() { HOME="$H" SC_PATHS_ENV="$PATHS" PATH="$T/bin:$PATH" bash "$W/scripts/pending-setup.sh" 2>&1; }
reset() { rm -rf "$H/.config/system-config/google-photos-mcp" "$H/.local/state/google-photos-mcp"; }
give_account() { mkdir -p "$(dirname "$ACCT")"; printf 'someone@example.com\n' > "$ACCT"; chmod 600 "$ACCT"; }
give_session() { mkdir -p "$SESS"; printf '# Netscape HTTP Cookie File\n' > "$SESS/cookies.txt"; printf '{"schema":1}\n' > "$SESS/meta.json"; }

echo "================ 1. a Mac whose registry does not offer the server ================"
cp "$W/mcp-registry.json" "$HOME_REG"
paths workhost work; reset
out="$(pend)"
saysnt "a Mac that folds the shared registry alone is told nothing" "$out" "Google Photos"
paths testhost; out="$(pend)"
saysnt "whatever its label" "$out" "Google Photos"
cp "$T/reg-gated.json" "$HOME_REG"
paths workhost work; out="$(pend)"
saysnt "an entry gated to another role: told nothing" "$out" "Google Photos"
printf "SC_HOST='testhost'\n" > "$PATHS"
out="$(pend)"
saysnt "a gated entry on a Mac that declares no role: told nothing" "$out" "Google Photos"
paths testhost; out="$(pend)"
says "a gated entry on a Mac of that role: the item" "$out" "Google Photos MCP server stays off"
cp "$T/reg-personal.json" "$HOME_REG"

echo "================ 2. the personal Mac, nothing set up ================"
paths testhost; reset
out="$(pend)"
says "one item" "$out" "Google Photos MCP server stays off"
says "it names the account file" "$out" ".config/system-config/google-photos-mcp/account"
says "it asks for one line and mode 600" "$out" "chmod 600"
says "it names the session directory" "$out" ".local/state/google-photos-mcp/session"
says "it names the cookie file the server reads" "$out" "cookies.txt"
says "it names the snapshot's commit-point file" "$out" "meta.json"
says "it says which browser profile to export from" "$out" "dedicated"
says "it says the server stays off until then" "$out" "stays off"
saysnt "it carries no real address" "$out" "gmail"
[ "$(printf '%s\n' "$out" | grep -c 'Google Photos MCP server')" = "1" ] && ok "it is one item, not one per file" || bad "more than one item"

echo "================ 3. half done ================"
reset; give_account
out="$(pend)"
says "an account file alone still leaves the session item" "$out" "Google Photos MCP server stays off"
reset; give_session
out="$(pend)"
says "a session alone still leaves the account item" "$out" "Google Photos MCP server stays off"
reset; give_account; give_session; : > "$ACCT"
out="$(pend)"
says "an EMPTY account file counts as missing" "$out" "Google Photos MCP server stays off"
reset; give_account; give_session; : > "$SESS/cookies.txt"
out="$(pend)"
says "an empty cookie file counts as missing" "$out" "Google Photos MCP server stays off"

echo "================ 3b. the owner does not want it ================"
reset; mkdir -p "$H/.config/system-config/google-photos-mcp"
out="$(pend)"
says "the item says how to hide it" "$out" "google-photos-mcp/skip"
touch "$H/.config/system-config/google-photos-mcp/skip"
out="$(pend)"
saysnt "a skip file silences it" "$out" "Google Photos"
reset; give_account
touch "$H/.config/system-config/google-photos-mcp/skip"
out="$(pend)"
saysnt "a skip file silences it with a half set up account too" "$out" "Google Photos"

echo "================ 4. everything in place ================"
reset; give_account; give_session
out="$(pend)"
saysnt "silent once both exist" "$out" "Google Photos"

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
