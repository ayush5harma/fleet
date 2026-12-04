#!/usr/bin/env bash
# scripts/agent-screen.sh (deployed as `agent-screen`) against a stub
# shim: the fleet's two defaults reach the shim, either can be overridden,
# arguments and the exit status pass through untouched, and without the
# installed tool the answer is exit 3 and one line. `down`'s stdout/stderr
# routing belongs to the repository's shim, so it is checked only as "the
# wrapper adds nothing": whatever the shim writes where, arrives there.
#
#   bash test/agentic-screens/wrapper.sh
# Variables set here are read inside the check strings.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WRAP="$W/scripts/agent-screen.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

SHIM="$T/shim"
cat >"$SHIM" <<'STUB'
#!/usr/bin/env bash
{
  printf 'argc=%s\n' "$#"
  for a in "$@"; do printf 'arg=[%s]\n' "$a"; done
  printf 'RESPONSIBLE=%s\n' "${AGENTIC_SCREENS_RESPONSIBLE-unset}"
  printf 'FALLBACK=%s\n' "${AGENTIC_SCREENS_FALLBACK_FRONT-unset}"
  printf 'RECORDINGS=%s\n' "${AGENTIC_SCREENS_RECORDINGS_DIR-unset}"
  printf 'FPS=%s\n' "${AGENTIC_SCREENS_FPS-unset}"
} > "$SEEN"
echo "shim-stdout"
echo "shim-stderr" >&2
exit "${SHIM_RC:-0}"
STUB
chmod +x "$SHIM"
export SEEN="$T/seen"
run() { OUT="$(AGENTIC_SCREENS_SHIM="$SHIM" "$@" bash "$WRAP" "${ARGS[@]}" 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"; }
env_of() { sed -n "s/^$1=//p" "$SEEN"; }

echo "1. defaults"
ARGS=(up https://example.com/); run env -u AGENTIC_SCREENS_RESPONSIBLE -u AGENTIC_SCREENS_FALLBACK_FRONT
check "the helper is its own responsible process" '[ "$(env_of RESPONSIBLE)" = self ]'
check "the fallback front app is Terminal.app, not the tool's Ghostty default" '[ "$(env_of FALLBACK)" = com.apple.Terminal ]'
check "nothing else is set: recordings and fps keep the tool's own defaults" '[ "$(env_of RECORDINGS)" = unset ] && [ "$(env_of FPS)" = unset ]'

echo "2. overridable from the environment"
run env AGENTIC_SCREENS_RESPONSIBLE=caller AGENTIC_SCREENS_FALLBACK_FRONT=com.mitchellh.ghostty
check "both overrides win" '[ "$(env_of RESPONSIBLE)" = caller ] && [ "$(env_of FALLBACK)" = com.mitchellh.ghostty ]'
run env AGENTIC_SCREENS_RESPONSIBLE= AGENTIC_SCREENS_FALLBACK_FRONT=
check "an explicit empty value is kept (the tool then applies its own default)" \
  '[ -z "$(env_of RESPONSIBLE)" ] && grep -q "^RESPONSIBLE=$" "$SEEN" && grep -q "^FALLBACK=$" "$SEEN"'
run env AGENTIC_SCREENS_FPS=2 AGENTIC_SCREENS_RECORDINGS_DIR=/somewhere
check "the tool's other knobs pass through" '[ "$(env_of FPS)" = 2 ] && [ "$(env_of RECORDINGS)" = /somewhere ]'

echo "3. arguments and the exit status are untouched"
ARGS=(--session "s 1" need "a login with  two spaces, and a '*' glob" ""); run env
WANT="$T/want"
printf 'arg=[%s]\n' --session "s 1" need "a login with  two spaces, and a '*' glob" "" > "$WANT"
check "every argument arrives as one word, in order, the empty one too" \
  '[ "$(env_of argc)" = 5 ] && [ "$(grep "^arg=" "$SEEN")" = "$(cat "$WANT")" ]'
ARGS=(wait-owner 5); SHIM_RC=5 run env SHIM_RC=5
check "the shim's exit status is the wrapper's (5, wait-owner timed out)" '[ "$RC" = 5 ]'
ARGS=(up x); run env SHIM_RC=4
check "... and 4 (busy)" '[ "$RC" = 4 ]'
ARGS=(down); run env
check "stdout and stderr arrive where the shim wrote them" '[ "$OUT" = shim-stdout ] && [ "$ERR" = shim-stderr ]'
ARGS=(selftest); run env SHIM_RC=14
check "selftest's codes pass through (14)" '[ "$RC" = 14 ]'

echo "4. the tool is not installed"
ARGS=(status)
OUT="$(HOME="$T/empty-home" env -u AGENTIC_SCREENS_SHIM bash "$WRAP" "${ARGS[@]}" 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"
check "exit 3" '[ "$RC" = 3 ]'
check "one line on stderr that says how it gets installed, nothing on stdout" \
  '[ -z "$OUT" ] && [ "$(wc -l < "$T/err" | tr -d " ")" = 1 ] && grep -q "tools-update" <<<"$ERR" && grep -q "^agent-screen: unavailable" <<<"$ERR"'
check "a shim that is not executable counts as absent" \
  '( chmod -x "$SHIM"; AGENTIC_SCREENS_SHIM="$SHIM" bash "$WRAP" status >/dev/null 2>&1; rc=$?; chmod +x "$SHIM"; [ "$rc" = 3 ] )'

echo "5. the default shim location is the one the installer writes"
check "installer and wrapper agree on the path" \
  'grep -q "share/system-config/agentic-screens/agent-screen" "$W/scripts/agentic-screens-install.sh" && grep -q "share/system-config/agentic-screens/agent-screen" "$WRAP"'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
