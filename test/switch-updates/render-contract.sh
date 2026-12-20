#!/usr/bin/env bash
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# shellcheck disable=SC2034
LOG="$T/switch.log" REPO="$T" HOST=test RESULT_LINK="$T/result"
# shellcheck disable=SC2034
VERBOSE=1 RD='' R='' Y='' D='' G='' C='' B=''
# shellcheck disable=SC2034
STEP=0 TOTAL=5 ROOT_STEPS=2 ROOT_BLOCK="$T/root" UPDATE=0 SUDO=sudo
: >"$LOG"
SYSTEM_OUT='' build_rc=0
PASS=0 FAIL=0
ok() { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# Exercise the script's actual renderer and build invocation with inert local
# producers, so stdout and stderr separation remains part of the contract.
# The presentation section (colours, the live line, render) runs from its
# header to the next one; a pipe makes LIVE=0, so output is plain lines.
# The step bookkeeping the renderer calls (warn_note, phase_record, nix_build...)
# lives in the library; SUM_DIR stays unset so those are no-ops here.
# shellcheck source=../../scripts/lib/switch-ui.sh
. "$W/scripts/lib/switch-ui.sh"
eval "$(sed -n '/^# ── Presentation/,/^# ── Does the external-tools/p' "$NS" | sed '$d')"
mkdir -p "$T/closure"
printf '#!/bin/sh\nexit 0\n' >"$T/closure/activate"
chmod +x "$T/closure/activate"
nix() {
  printf '%s\n' "$T/closure"
  printf 'diagnostic from build\n' >&2
  return "${NIX_RC:-0}"
}
eval "$(sed -n '/^exec 7>&1$/,/^exec 7>&-$/p' "$NS")" >"$T/build-stderr"
if [ "$SYSTEM_OUT" = "$T/closure" ] && [ "$build_rc" -eq 0 ]; then ok "build captures only the closure path"; else bad "build stdout contains diagnostics or status changed"; fi
if grep -q 'diagnostic from build' "$T/build-stderr" && grep -q 'diagnostic from build' "$LOG"; then ok "build diagnostics stream and are logged"; else bad "build diagnostics are missing"; fi
NIX_RC=17
eval "$(sed -n '/^exec 7>&1$/,/^exec 7>&-$/p' "$NS")" >"$T/build-failed-stderr"
if [ "$build_rc" -eq 17 ] && [ "$SYSTEM_OUT" = "$T/closure" ]; then ok "nonzero build status survives a printed path"; else bad "nonzero build status was lost"; fi

printf 'last line without newline' | render >"$T/rendered"
if grep -q 'last line without newline' "$T/rendered" && grep -q 'last line without newline' "$LOG"; then ok "unterminated final line is rendered and logged"; else bad "unterminated final line was lost"; fi

# A parallel.sh group is replayed after the fact: each step's section must be
# logged with the duration its "[parallel]" line reports, not the ~0 s replay.
: >"$LOG"
printf '%s\n' '==> Group (in parallel)' '==> Step A' '  output a' '  [parallel] Step A: 7s' \
  '==> Step B' '  [parallel] Step B: FAILED (exit 1) after 12s' '  [parallel] Step A, Step B: 12s together, 19s in series' \
  | render >"$T/rendered-par"
if grep -qx -- '--- Step A: 7s' "$LOG" && grep -qx -- '--- Step B: 12s' "$LOG"; then ok "a replayed parallel step logs its real duration"; else bad "a replayed parallel step logs its real duration: $(grep -- '^--- ' "$LOG" | tr '\n' '|')"; fi
if grep -q -- '^--- Step [AB]: 0s' "$LOG"; then bad "a replayed parallel step also logged a near-zero section"; else ok "and no near-zero duplicate"; fi
if grep -q 'Step B: FAILED' "$T/rendered-par"; then ok "a failed parallel step is still shown"; else bad "a failed parallel step was hidden"; fi

eval "$(sed -n '/^run_root_block() {/,/^# ── Go/p' "$NS" | sed '$d')"
need_gui() { return 1; }
sudo_auth() { return 0; }
sudo_keepalive_stop() { :; }
# run_root_block first has root install its own copy of the block and compare
# its digest (root-block-owned.sh covers that); here both succeed so the two
# cases below reach the execution they are about.
# shellcheck disable=SC2034  # read by the lifted run_root_block
ROOT_BLOCK_SHA="$(printf 'x' | /usr/bin/shasum -a 256 | cut -c1-64)"
root_copy() { case " $* " in *" /usr/bin/install "*) return 0 ;; *" /usr/bin/shasum "*) printf '%s  -\n' "$ROOT_BLOCK_SHA"; return 0 ;; esac; return 1; }
sudo() { root_copy "$@" && return 0; printf '@@ rc=0\n'; return 19; }
if run_root_block >"$T/root-output"; then bad "root producer failure was accepted"; else ok "root producer failure survives a success marker"; fi
sudo() { root_copy "$@" && return 0; printf '@@ Preflight\npreflight failed\n'; return 19; }
# The Presentation section sets TOTAL itself: UPDATE=0 is Build, Preflight,
# Activate, External tools, Repos (#213) and Lock, so the preflight is 1 of 6.
if STEP=0 run_root_block >"$T/root-failed-output"; then bad "failed preflight was accepted"; elif grep -q '\[1/6\] Preflight' "$T/root-failed-output" && ! grep -q 'ok Preflight\|✔ Preflight' "$T/root-failed-output"; then ok "failed root stage is never marked done"; else bad "failed root stage was marked done or never shown"; fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
