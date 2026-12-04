#!/usr/bin/env bash
# `pending`'s flake-and-tools freshness item, and the channel rule that
# explains it. Offline and side-effect-free: every run is the REAL
# scripts/pending-setup.sh against a scratch HOME and a scratch checkout, so
# what is asserted is what a switch would actually print.
#
# THE ASSERTIONS ARE ABOUT THE END STATE, not about the new code's own shape
# (2026-09-20: two defects shipped green that day because their suites checked
# the new behaviour instead of what a real run leaves behind). So: the item
# text a human reads, the command it hands them, and -- the half that matters
# more -- SILENCE on a machine that is current.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

NOW="$(date +%s)"

# run <lock-age-days|none> <stamp-age-days|none>: the real pending-setup.sh
# against a scratch checkout whose flake.lock is <lock-age-days> old and a
# scratch HOME whose tools-update stamp is <stamp-age-days> old.
# "none" means the file is absent.
#
# THE FIXTURE IS SHAPED LIKE THE REAL LOCK, DECOY AND ALL. This repo's
# flake.lock carries a node literally NAMED `nixpkgs` that belongs to another
# input, while the ROOT's own nixpkgs is `nixpkgs_3` -- so every fixture here
# has a decoy `nixpkgs` node pinned far in the past and a real `nixpkgs_3`
# node at the age under test. A check that read the node by name would pass
# nothing below except by accident.
run() {
  local lock_days="$1" stamp_days="$2" h="$T/home" r="$T/repo"
  rm -rf "$h" "$r"; mkdir -p "$h/.cache/system-config" "$r"
  if [ "$lock_days" != none ]; then
    # The decoy is pinned at 400 days, far past any threshold here: if the
    # item ever reads it instead of the root's input, the silence cases below
    # fail loudly rather than passing by luck.
    printf '{"root":"root","nodes":{"root":{"inputs":{"nixpkgs":"nixpkgs_3"}},"nixpkgs":{"locked":{"lastModified":%s}},"nixpkgs_3":{"locked":{"lastModified":%s}}}}\n' \
      "$(( NOW - 400 * 86400 ))" "$(( NOW - lock_days * 86400 ))" > "$r/flake.lock"
  fi
  if [ "$stamp_days" != none ]; then
    : > "$h/.cache/system-config/tools-update.stamp"
    touch -t "$(date -r "$(( NOW - stamp_days * 86400 ))" +%Y%m%d%H%M)" \
      "$h/.cache/system-config/tools-update.stamp"
  fi
  HOME="$h" SC_PATHS_ENV="$T/no-such-paths.env" SC_SYSTEM_REPO="$r" \
    PATH="/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    bash "$W/scripts/pending-setup.sh" 2>&1
}

# -- 1. A stale lock is named, with its age and the command that fixes it ----
out="$(run 40 1)"
printf '%s' "$out" | grep -q 'stopped getting updates' \
  && ok "a 40-day-old lock: pending says this Mac has stopped getting updates" \
  || bad "a 40-day-old lock went unreported -- $out"
printf '%s' "$out" | grep -q 'pins nixpkgs 40 days back' \
  && ok "the item states the ROOT's own nixpkgs age, not the decoy node's" \
  || bad "the item does not state the lock's age -- $out"
printf '%s' "$out" | grep -q '400 days back' \
  && bad "the item read the decoy 'nixpkgs' node instead of the root's input" \
  || ok "the decoy node named 'nixpkgs' is not what was read"
printf '%s' "$out" | grep -q 'nix-switch' \
  && ok "the item hands the human nix-switch" \
  || bad "the item names no command"
printf '%s' "$out" | grep -q 'no-update is what freezes both' \
  && ok "the item names --no-update, the way a fresh stamp and a stale lock happen" \
  || bad "the item does not name the cause"

# -- 2. A current Mac is SILENT about it -- rule 2 at the top of pending -----
# Nothing else in this suite matters if this one fails: a reminder that fires
# on a healthy machine is noise, and noise stops being read. This case is ALSO
# the decoy test from the other side: the fixture's `nixpkgs` node is 400 days
# old, so reading it by name would make this fire.
out="$(run 1 1)"
printf '%s' "$out" | grep -q 'stopped getting updates' \
  && bad "pending nagged a machine whose lock and stamp are both current -- $out" \
  || ok "a current lock and a current stamp print nothing, decoy node and all"

# The live lock on the day this landed was SIX days old on a machine nobody
# thought was stale, which is why the threshold is 21 and not 7.
out="$(run 6 6)"
printf '%s' "$out" | grep -q 'stopped getting updates' \
  && bad "a six-day-old lock fired -- that is an ordinary week here -- $out" \
  || ok "six days, the real age measured on this Mac, is silent"

# The threshold itself: 21 days for both halves.
out="$(run 21 1)"
printf '%s' "$out" | grep -q 'pins nixpkgs' \
  && bad "the lock fired at exactly 21 days, inside its own threshold" \
  || ok "a lock at the 21-day threshold is still silent"
out="$(run 1 21)"
printf '%s' "$out" | grep -q 'last refreshed' \
  && bad "the tools stamp fired at exactly 21 days, inside its own threshold" \
  || ok "a tools stamp at the 21-day threshold is still silent"
out="$(run 1 30)"
printf '%s' "$out" | grep -q 'last refreshed 30 days ago' \
  && ok "a 30-day-old tools stamp is named with its age" \
  || bad "a Mac that has not switched in a month went unreported -- $out"

# -- 3. Both halves stale is ONE item, not two lines saying nix-switch -------
out="$(run 30 30)"
[ "$(printf '%s' "$out" | grep -c 'stopped getting updates')" = 1 ] \
  && ok "both halves stale is one item, not two" \
  || bad "the freshness report printed more than one item"
printf '%s' "$out" | grep -q 'pins nixpkgs 30 days back,.*and the outside-Nix tools were last refreshed 30 days ago' \
  && ok "the one item names both halves" \
  || bad "the combined item does not name both halves -- $out"

# -- 4. A stamp that was never written is named as never, not as 20000 days --
# stamp_age answers with an epoch-sized number for a missing file, which is
# what the separate branch exists for.
out="$(run 1 none)"
printf '%s' "$out" | grep -q 'have never been installed on this Mac' \
  && ok "a missing tools stamp reads as never, not as an epoch-sized age" \
  || bad "a missing tools stamp is misreported -- $out"
printf '%s' "$out" | grep -qE 'refreshed [0-9]{4,} days' \
  && bad "a missing stamp printed an epoch-sized age" \
  || ok "no epoch-sized age reaches the human"

# -- 5. Unreadable or unparseable input says nothing, never guesses ----------
# A fresh Mac mid-bootstrap has no checkout at that path yet, and a guest or
# another account may not be able to read it. Silence is the only honest
# answer there; an accusation is not.
out="$(run none 1)"
printf '%s' "$out" | grep -q 'pins nixpkgs' \
  && bad "pending reported on a flake.lock that is not there -- $out" \
  || ok "no flake.lock at all: silent, not an accusation"
rm -rf "$T/repo"; mkdir -p "$T/repo"; printf 'not json at all\n' > "$T/repo/flake.lock"
out="$(HOME="$T/home" SC_PATHS_ENV="$T/no-such-paths.env" SC_SYSTEM_REPO="$T/repo" \
       PATH="/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
       bash "$W/scripts/pending-setup.sh" 2>&1)"
printf '%s' "$out" | grep -q 'pins nixpkgs' \
  && bad "an unparseable lock produced a number anyway -- $out" \
  || ok "an unparseable flake.lock is silent, not a guess"

# -- 6. NETWORK-FREE, which is rule 1 and not negotiable --------------------
# The block is lifted out of the real script and read for any call that could
# reach the network. A version check here would be invisible in the output
# above -- it would simply make every switch slower and fail on a plane.
awk '/^# .. Flake and tool freshness/,/^# .. Xcode Command Line Tools/' \
  "$W/scripts/pending-setup.sh" > "$T/block.sh"
[ -s "$T/block.sh" ] \
  && ok "lifted the freshness block out of the real pending-setup.sh" \
  || bad "could not lift the freshness block"
grep -vE '^[[:space:]]*#' "$T/block.sh" \
  | grep -qE '(curl|wget|nix flake update|nix-channel|ping |dig |nslookup|codex doctor|codex update)' \
  && bad "the freshness block reaches the network -- rule 1 at the top of pending" \
  || ok "the freshness block makes no network call of any kind"

# -- 7. The rule that explains the channels exists and covers every one -----
# The item above tells a human WHAT to run; the owner's private rule file
# tools.md is where this fleet records which channel a given tool moves on and
# who moves it. That file is upkeep of the private repository and is absent
# from the published tree, so the whole section skips there. The rule was
# "Four channels, four cadences" until nixpkgs-android became a fifth row
# (5403de2) and CLAUDE.md was cut under 200 lines on 2026-09-21, so the
# heading's count is not asserted -- a sixth channel must not need a test
# edit -- only that the section and a row for each known channel exist.
RULE="$W/.claude/rules/tools.md"
if [ ! -f "$RULE" ]; then
  printf '  SKIP  channel rule section: %s is not in this tree\n' "${RULE#"$W"/}"
else
for chan in 'nixpkgs' 'flake.nix' 'tools-update' 'app-sources.json' 'nixpkgs-android' 'fetch-installers'; do
  grep -q "$chan" "$RULE" \
    && ok "tools.md names the $chan channel" \
    || bad "tools.md does not name the $chan channel"
done
grep -qE '^\*\*[A-Za-z]+ channels, [a-z]+ cadences' "$RULE" \
  && ok "tools.md carries the channels-and-cadences section this item points at" \
  || bad "tools.md has no channels-and-cadences section"
grep -qE '^\| \*\*nixpkgs\*\* \|' "$RULE" \
  && grep -qE '^\| \*\*tools-update\*\* \|' "$RULE" \
  && grep -qE '^\| \*\*fetch-installers\*\* \|' "$RULE" \
  && ok "tools.md keeps one table row per channel" \
  || bad "tools.md lost a channel table row"
# CLAUDE.md no longer carries the headline; what it promises is the pointer
# from its topic-rule table.
grep -qE '^\| App installation and updates \|.*`tools\.md`' "$W/CLAUDE.md" \
  && ok "CLAUDE.md points app installation and updates at tools.md" \
  || bad "CLAUDE.md no longer points at tools.md for the channel rule"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
