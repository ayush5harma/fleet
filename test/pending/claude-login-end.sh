#!/usr/bin/env bash
# The `pending` item for a Claude Code login that is about to end.
#
# `claude auth status` answers `loginExpiresAt` (read off 2.1.353 on
# 2026-12-21), and a session on a login that has ended stops. Runs the REAL
# pending-setup.sh with a scratch HOME, a scratch paths.env (SC_PATHS_ENV), a
# stand-in `claude` (PENDING_CLAUDE_BIN) and a fixed clock (PENDING_NOW), so
# the answer never depends on this Mac's own logins or on today's date.
#
#   bash test/pending/claude-login-end.sh
# out is read inside the check strings.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PS="$W/scripts/pending-setup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

mkdir -p "$T/home/.claude-personal" "$T/bin"
ENVF="$T/paths.env"
NOW=1800000000                       # the fixed clock
iso() { /bin/date -u -r "$1" '+%Y-%m-%dT%H:%M:%S.750Z'; }

# The stand-in answers per login: the personal one is the call that carries
# CLAUDE_CONFIG_DIR, the other the call without it. Each answer is a file, so
# a case sets exactly what Claude Code would have printed; no file, no output.
cat > "$T/bin/claude" <<'STUB'
#!/bin/sh
[ "$1 $2" = "auth status" ] || exit 0
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then f="$STUB_DIR/personal.json"; else f="$STUB_DIR/extended.json"; fi
printf '%s\n' "${CLAUDE_CONFIG_DIR:-unset}" >> "$STUB_DIR/calls.log"
[ -f "$f" ] && cat "$f"
exit 0
STUB
chmod +x "$T/bin/claude"

answer() {  # answer <personal|extended> <seconds from now | none | out | junk>
  case "$2" in
    none) printf '{"loggedIn": true, "authMethod": "claude.ai"}\n' ;;
    out)  printf '{"loggedIn": false, "loginExpiresAt": "%s"}\n' "$(iso $((NOW + 3600)))" ;;
    junk) printf 'not json at all\n' ;;
    *)    printf '{"loggedIn": true, "loginExpiresAt": "%s"}\n' "$(iso $((NOW + $2)))" ;;
  esac > "$T/$1.json"
}
signed_in() {  # which identities the file test finds logged in
  rm -f "$T/home/.claude-personal/.claude.json" "$T/home/.claude.json"
  case " $* " in *" personal "*) printf '{"oauthAccount":{}}\n' > "$T/home/.claude-personal/.claude.json" ;; esac
  case " $* " in *" extended "*) printf '{"oauthAccount":{}}\n' > "$T/home/.claude.json" ;; esac
}
# pend [features off] [VAR=value...]: the other seams point the checks that
# would ask this Mac something at files that do not exist.
pend() {
  local off="${1-toolsUpdate nixGc}"; [ $# -gt 0 ] && shift
  printf "SC_FEATURES_OFF='%s'\n" "$off" > "$ENVF"
  : > "$T/calls.log"
  # CLAUDE_CONFIG_DIR is SET for every run, to a folder that is neither login:
  # only then does the call for the default profile prove that the script
  # unsets it. Inherited unset, as in CI, that check passed whatever the
  # script did; inherited set, the suite's result followed the caller's login.
  env -u PENDING_CLAUDE_LOGIN_DAYS CLAUDE_CONFIG_DIR="$T/decoy" \
    HOME="$T/home" SC_PATHS_ENV="$ENVF" PENDING_CLAUDE_BIN="$T/bin/claude" STUB_DIR="$T" PENDING_NOW="$NOW" \
    PENDING_AGENTIC_SCREENS_APP="$T/absent.app" PENDING_TCC_DB="$T/absent.db" \
    PENDING_AGENT_SCREEN_VERDICT="$T/absent.tsv" PENDING_AGENTIC_SCREENS_RESULT="$T/absent.result" \
    PENDING_TAILSCALED_PLIST="$T/absent.plist" "$@" bash "$PS" 2>&1
}
D=86400

echo "1. a login inside the last seven days is named"
signed_in personal extended; answer personal $((2 * D + 3600)); answer extended $((29 * D))
out=$(pend)
check "the personal login, two days out: an item" 'grep -q "PERSONAL login ends by .* (2 d)" <<<"$out"'
check "... with the date Claude Code gave, not today" 'grep -q "ends by $(/bin/date -r $((NOW + 2 * D + 3600)) "+%d %b %Y")" <<<"$out"'
check "... and the command that renews that login" 'grep -A1 "PERSONAL login ends by" <<<"$out" | grep -q "[$] claude-launch --login personal auth login"'
check "the other login, 29 days out: no item" '! grep -q "WORK login" <<<"$out"'
check "each login was asked as a launcher starts it" '[ "$(sort "$T/calls.log" | tr "\n" " ")" = "$T/home/.claude-personal unset " ]'
answer personal $((29 * D)); answer extended $((6 * D))
out=$(pend)
check "the default profile's login is named the same way" 'grep -A1 "WORK login ends by .* (6 d)" <<<"$out" | grep -q "[$] claude-launch --login extended auth login"'
check "... and the personal one is not" '! grep -q "PERSONAL login" <<<"$out"'

echo "2. the window"
answer personal $((7 * D - 60)); answer extended $((7 * D + 60))
out=$(pend)
check "just inside seven days: named" 'grep -q "PERSONAL login ends by" <<<"$out"'
check "just outside: not named" '! grep -q "WORK login" <<<"$out"'
out=$(pend "toolsUpdate nixGc" PENDING_CLAUDE_LOGIN_DAYS=30)
check "PENDING_CLAUDE_LOGIN_DAYS widens it" 'grep -q "WORK login ends by" <<<"$out"'
answer personal -3600; answer extended $((29 * D))
out=$(pend)
check "a date already past is said as past" 'grep -q "PERSONAL login reached its end date" <<<"$out"'
answer personal $((2 * D)); answer extended $((29 * D))
out=$(pend "toolsUpdate nixGc" PENDING_CLAUDE_LOGIN_DAYS=7d)
check "a window that is not a number falls back to seven days" 'grep -q "PERSONAL login ends by .* (2 d)" <<<"$out"'
check "... and the report still reaches its last line" 'grep -q "re-run any time: pending" <<<"$out"'
# A leading zero is octal to bash: 08 is an arithmetic error, which under
# bash 5 silently drops both login items and under bash 3.2 ends the report,
# so the item itself is what must be there.
out=$(pend "toolsUpdate nixGc" PENDING_CLAUDE_LOGIN_DAYS=08)
check "a window with a leading zero is decimal (08 days)" 'grep -q "PERSONAL login ends by .* (2 d)" <<<"$out"'
answer personal $((9 * D)); answer extended $((29 * D))
out=$(pend "toolsUpdate nixGc" PENDING_CLAUDE_LOGIN_DAYS=010)
check "010 is ten days, not eight" 'grep -q "PERSONAL login ends by .* (9 d)" <<<"$out"'
answer personal $((2 * D)); answer extended $((29 * D))
# A clock that is not a number is the real one, so the fixed dates above say
# nothing here: only that the report is not cut short.
out=$(pend "toolsUpdate nixGc" PENDING_NOW=soon)
check "a clock that is not a number does not end the report either" 'grep -q "re-run any time: pending" <<<"$out"'

echo "3. nothing to say"
answer personal none; answer extended out
out=$(pend)
check "no date in the answer (an older Claude Code): no item" '! grep -q "PERSONAL login" <<<"$out"'
check "an answer that says logged out: no item" '! grep -q "WORK login" <<<"$out"'
answer personal junk; rm -f "$T/extended.json"
out=$(pend)
check "an unreadable or empty answer: no item" '! grep -Eq "(PERSONAL|WORK) login (ends|reached)" <<<"$out"'
answer personal $D; { echo "warning: a line Claude Code might print first"; cat "$T/personal.json"; } > "$T/p2"; mv "$T/p2" "$T/personal.json"
out=$(pend)
check "a stray line ahead of the answer does not cost the item" 'grep -q "PERSONAL login ends by" <<<"$out"'
signed_in extended; answer personal $D; answer extended $D
out=$(pend)
check "an identity that is logged out gets the login item, not this one" 'grep -q "PERSONAL identity is not logged in" <<<"$out" && ! grep -q "PERSONAL login ends" <<<"$out"'
check "... and is never asked" '[ "$(cat "$T/calls.log")" = "unset" ]'
signed_in personal extended
out=$(pend "claudeRouter toolsUpdate nixGc")
check "one login only (claudeRouter off): no item and no call" '! grep -Eq "login (ends|reached)" <<<"$out" && [ ! -s "$T/calls.log" ]'
out=$(pend "toolsUpdate nixGc" PENDING_CLAUDE_BIN="$T/bin/gone")
check "no Claude Code to ask: no item" '! grep -Eq "login (ends|reached)" <<<"$out"'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
