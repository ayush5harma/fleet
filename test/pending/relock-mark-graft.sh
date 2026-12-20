#!/usr/bin/env bash
# The `pending` item for a relock commit that never reached origin reads the
# marker relock-commit.sh left and asks git whether that commit is already on
# origin/main. A .git/info/grafts line can make it look so, and the marker
# (and the warning it carries) would be deleted without a word, the same fake
# relock-commit.sh and self-sync.sh refuse (issue #220). Runs the REAL
# pending-setup.sh against a scratch repository and scratch HOME.
#
#   bash test/pending/relock-mark-graft.sh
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

H="$T/home"; R="$T/repo"; ENVF="$T/paths.env"
MARK="$H/.cache/system-config/relock-push.pending"
mkdir -p "$H/.cache/system-config"
git init -q -b main "$R"
git -C "$R" config user.name Test; git -C "$R" config user.email test@example.invalid
git -C "$R" config commit.gpgsign false
printf 'base\n' > "$R/flake.lock"; git -C "$R" add flake.lock; git -C "$R" commit -q -m base
base="$(git -C "$R" rev-parse HEAD)"
printf 'relocked\n' > "$R/flake.lock"
git -C "$R" commit -q -m "chore(flake): relock 2026-12-20" -- flake.lock
rl="$(git -C "$R" rev-parse HEAD)"
git -C "$R" update-ref refs/remotes/origin/main "$base"   # origin is still at the base
mark() { printf 'sha=%s\nrepo=%s\nreason=origin is unreachable\ncommand=git -C %s push origin main\n' "$rl" "$R" "$R" > "$MARK"; }
pend() {
  printf "SC_SYSTEM_REPO='%s'\n" "$R" > "$ENVF"
  HOME="$H" SC_PATHS_ENV="$ENVF" PENDING_CLAUDE_BIN="$T/absent" \
    PENDING_AGENTIC_SCREENS_APP="$T/absent.app" PENDING_TCC_DB="$T/absent.db" \
    PENDING_AGENT_SCREEN_VERDICT="$T/absent.tsv" PENDING_AGENTIC_SCREENS_RESULT="$T/absent.result" \
    PENDING_TAILSCALED_PLIST="$T/absent.plist" bash "$PS" 2>&1
}

echo "1. the relock is on main only: the item is shown, the marker kept"
mark; out=$(pend)
check "the item names the commit" 'grep -q "flake.lock relock ${rl:0:7} is on this Mac" <<<"$out"'
check "the marker stays" '[ -f "$MARK" ]'

echo "2. a graft makes origin/main a descendant of the relock: still not on origin"
printf '%s %s\n' "$base" "$rl" > "$R/.git/info/grafts"
check "fixture: git alone sees the relock under origin/main" 'git -C "$R" -c advice.graftFileDeprecated=false merge-base --is-ancestor "$rl" refs/remotes/origin/main'
mark; out=$(pend)
check "the item is still shown" 'grep -q "flake.lock relock ${rl:0:7} is on this Mac" <<<"$out"'
check "the marker stays" '[ -f "$MARK" ]'

echo "3. really on origin: the marker is dropped without a word"
rm -f "$R/.git/info/grafts"
git -C "$R" update-ref refs/remotes/origin/main "$rl"
mark; out=$(pend)
check "no item" '! grep -q "flake.lock relock" <<<"$out"'
check "the marker is removed" '[ ! -f "$MARK" ]'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
