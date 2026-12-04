#!/usr/bin/env bash
# The two bootstrap steps added for agentic runs (2026-09-26): "Agent screens"
# (agent-screen selftest as the check) and "Tailscale personal tailnet"
# (tailscale status BackendState as the check), in the sign-in chain and in
# --status. Runs the REAL bootstrap.sh with a scratch HOME whose
# ~/.local/bin holds stub `agent-screen` and `tailscale` -- bootstrap puts that
# directory FIRST on PATH, so neither real tool can be reached -- and with
# BOOTSTRAP_AS_APP / BOOTSTRAP_TAILSCALED_PLIST pointed at scratch paths.
# BOOTSTRAP_UNATTENDED makes every "do it now?" answer no, so no action runs:
# what is asserted is which checks run, what they report, and that the chain
# never reaches `tailscale up` or a selftest from --status.
#
#   bash test/bootstrap/agent-screens-tailscale.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BS="$W/scripts/bootstrap.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

H="$T/home"; BIN="$H/.local/bin"; mkdir -p "$BIN"
cat >"$BIN/agent-screen" <<'STUB'
#!/usr/bin/env bash
printf 'agent-screen %s\n' "$*" >> "$HOME/calls"
[ "${1:-}" = selftest ] && exit "$(cat "$HOME/selftest-rc" 2>/dev/null || echo 0)"
exit 0
STUB
cat >"$BIN/tailscale" <<'STUB'
#!/usr/bin/env bash
printf 'tailscale %s\n' "$*" >> "$HOME/calls"
if [ "${1:-}" = status ] && [ "${2:-}" = --json ]; then
  printf '{"BackendState": "%s", "Self": {}}\n' "$(cat "$HOME/ts-state" 2>/dev/null || echo NeedsLogin)"
  exit 0
fi
exit 1
STUB
chmod +x "$BIN/agent-screen" "$BIN/tailscale"
mkdir -p "$T/AgenticScreens.app/Contents"
touch "$T/tailscaled.plist"

# bs <flag> [with-app] [with-ts]: run bootstrap with or without each host test.
# OUT is read inside the check strings, which shellcheck cannot see.
# shellcheck disable=SC2034
bs() {
  local flag=$1 app=$2 ts=$3
  : > "$H/calls"
  OUT=$(HOME="$H" BOOTSTRAP_UNATTENDED=1 \
    BOOTSTRAP_AS_APP="$([ "$app" = 1 ] && echo "$T/AgenticScreens.app" || echo "$T/absent.app")" \
    BOOTSTRAP_TAILSCALED_PLIST="$([ "$ts" = 1 ] && echo "$T/tailscaled.plist" || echo "$T/absent.plist")" \
    bash "$BS" "$flag" </dev/null 2>&1)
}
calls() { cat "$H/calls" 2>/dev/null; }

echo "1. --status"
echo Running > "$H/ts-state"
bs --status 1 1
check "tailnet Running: done" 'grep -q "\[done\] Tailscale personal tailnet running" <<<"$OUT"'
check "agent screens: named as a selftest to run, not run from --status" \
  'grep -q "agent screens: .agent-screen selftest." <<<"$OUT" && ! calls | grep -q "^agent-screen"'
echo NeedsLogin > "$H/ts-state"
bs --status 1 1
check "tailnet NeedsLogin: the todo is the exact command" 'grep -qF "[    ] sudo tailscale up --accept-dns=false" <<<"$OUT"'
bs --status 0 0
check "no tailscaled plist: no Tailscale line" '! grep -qi "tailscale" <<<"$OUT"'
check "no AgenticScreens.app (a skipped build): no agent screens line" '! grep -qi "agent screens" <<<"$OUT"'

echo "2. --auths, unattended (every step's action declined)"
echo 0 > "$H/selftest-rc"; echo Running > "$H/ts-state"
bs --auths 1 1
check "selftest passes: [done] Agent screens" 'grep -q "\[done\] Agent screens (AgenticScreens grants + Safari automation)" <<<"$OUT"'
check "tailnet Running: [done] Tailscale" 'grep -q "\[done\] Tailscale personal tailnet" <<<"$OUT"'
check "the check ran agent-screen selftest exactly once" '[ "$(calls | grep -c "^agent-screen selftest")" = 1 ]'
check "the agent-screens step comes after the TCC consents step" \
  '[ "$(grep -n "TCC consents" <<<"$OUT" | head -1 | cut -d: -f1)" -lt "$(grep -n "Agent screens" <<<"$OUT" | head -1 | cut -d: -f1)" ]'
echo 15 > "$H/selftest-rc"; echo NeedsLogin > "$H/ts-state"
bs --auths 1 1
check "selftest fails: the step is offered (declined here) and left open" \
  'grep -q "Agent screens (AgenticScreens grants + Safari automation) — do it now?" <<<"$OUT" && grep -q "\[    \] Agent screens .*skipped" <<<"$OUT"'
check "tailnet NeedsLogin: offered, declined, left open" \
  'grep -q "Tailscale personal tailnet (sudo tailscale up --accept-dns=false) — do it now?" <<<"$OUT"'
check "declined: tailscale up was never run" '! calls | grep -q "^tailscale up"'
bs --auths 0 0
check "neither host test: neither step appears" '! grep -qE "Agent screens|Tailscale" <<<"$OUT"'
check "... and neither tool was called" '[ ! -s "$H/calls" ]'

echo "3. pending mirrors the tailnet step"
PS="$W/scripts/pending-setup.sh"
# pend <with-ts>: the real pending-setup.sh, the stub tailscale, no AgenticScreens.
# shellcheck disable=SC2034  # OUT is read inside the check strings
pend() {
  : > "$H/calls"
  OUT=$(HOME="$H" PENDING_TAILSCALE="$BIN/tailscale" PENDING_AGENTIC_SCREENS_APP="$T/absent.app" \
    PENDING_TAILSCALED_PLIST="$([ "$1" = 1 ] && echo "$T/tailscaled.plist" || echo "$T/absent.plist")" \
    bash "$PS" </dev/null 2>&1)
}
echo NeedsLogin > "$H/ts-state"
pend 1
check "NeedsLogin: the item names the state and the exact command" \
  'grep -q "Tailscale is not up (NeedsLogin)" <<<"$OUT" && grep -qF "sudo tailscale up --accept-dns=false" <<<"$OUT"'
check "... reading status --json only, never up" 'calls | grep -qx "tailscale status --json" && ! calls | grep -q "^tailscale up"'
echo Running > "$H/ts-state"
pend 1
check "Running: silent" '! grep -q "Tailscale is not up" <<<"$OUT"'
pend 0
check "no tailscaled plist: silent and tailscale never called" '! grep -q "Tailscale" <<<"$OUT" && [ ! -s "$H/calls" ]'

echo "4. the act_agent_screens walk-through, lifted out of bootstrap.sh"
# The chain only reaches act_agent_screens after a "yes", and the action drives
# the real osascript, so it is not run: its text is checked for the two grants
# the app needs, the pane each one opens, and that nothing of the old setup is
# left in it.
lift() {
  awk -v f="$1() {" 'index($0, f) == 1 { p = 1; print; if ($0 !~ /\{[[:space:]]*$/) exit; next }
                     p { print } p && /^}/ { exit }' "$BS"
}
ACT="$T/act.sh"; lift act_agent_screens > "$ACT"
check "the action was lifted" 'grep -q "^act_agent_screens() {" "$ACT"'
check "step 1 is Screen Recording for AgenticScreens, and opens its pane" \
  'grep -q "1. Screen Recording for AgenticScreens" "$ACT" && grep -q "Privacy_ScreenCapture" "$ACT"'
check "step 2 is Accessibility for AgenticScreens, and opens its pane" \
  'grep -q "2. Accessibility for AgenticScreens" "$ACT" && grep -q "Privacy_Accessibility" "$ACT"'
check "Automation for Safari is still asked for" 'grep -q "tell application \"Safari\" to get name" "$ACT"'
check "nothing of the old setup is left in it" '! grep -qiE "betterdisplay|bd_|command line answers|Pro licence|trial" "$ACT"'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
