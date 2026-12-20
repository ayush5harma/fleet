#!/usr/bin/env bash
# The `pending` item for a role module that Git does not track (issue #336).
# A role label is the owner's to choose, and what it turns on lives in
# hosts/roles/<label>.nix (and a registry layer beside it). The switch builds
# the flake's copy of the checkout, which holds tracked files only, so a file
# that was written and never added is silently not applied: the Mac comes up
# as if the role turned nothing on. Runs the REAL pending-setup.sh with a
# scratch HOME, a scratch paths.env and a scratch repository; the label is an
# invented one.
#
#   bash test/pending/role-untracked.sh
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

mkdir -p "$T/home"
ENVF="$T/paths.env"
R="$T/repo"
git init -q -b main "$R"
git -C "$R" config user.name Test; git -C "$R" config user.email test@example.invalid
git -C "$R" config commit.gpgsign false
mkdir -p "$R/hosts/roles"
printf 'base\n' > "$R/README"; git -C "$R" add README; git -C "$R" commit -q -m base

# pend <role label>: the other seams point the checks that would ask this Mac
# something at files that do not exist.
pend() {
  { printf "SC_SYSTEM_REPO='%s'\n" "$R"; printf "SC_ROLE='%s'\n" "$1"; printf "SC_HOST='testhost'\n"; } > "$ENVF"
  HOME="$T/home" SC_PATHS_ENV="$ENVF" PENDING_CLAUDE_BIN="$T/absent" \
    PENDING_AGENTIC_SCREENS_APP="$T/absent.app" PENDING_TCC_DB="$T/absent.db" \
    PENDING_AGENT_SCREEN_VERDICT="$T/absent.tsv" PENDING_AGENTIC_SCREENS_RESULT="$T/absent.result" \
    PENDING_TAILSCALED_PLIST="$T/absent.plist" bash "$PS" 2>&1
}
named() { grep -q "role module .*hosts/roles/$1.nix.* is not in Git" <<<"$2"; }

echo "1. the module exists but Git does not track it"
printf '{ }\n' > "$R/hosts/roles/lab.nix"
out=$(pend lab)
check "the item names the file" 'named lab "$out"'
check "... says why it matters" 'grep -q "tracked files only" <<<"$out"'
check "... and the command is git add" 'grep -A1 "role module" <<<"$out" | grep -q "git add hosts/roles/lab.nix"'

echo "2. the registry layer beside it is untracked too"
printf '{ "servers": [] }\n' > "$R/hosts/roles/lab.mcp-registry.json"
out=$(pend lab)
check "the layer is named" 'grep -q "hosts/roles/lab.mcp-registry.json" <<<"$out"'

echo "3. tracked: no item"
git -C "$R" add hosts/roles/lab.nix hosts/roles/lab.mcp-registry.json
out=$(pend lab)
check "both tracked: nothing said" '! grep -q "role module" <<<"$out"'

echo "4. nothing to say"
printf '{ }\n' > "$R/hosts/roles/other.nix"
out=$(pend ""); check "no label: no item" '! grep -q "role module" <<<"$out"'
out=$(pend nofile); check "a label with no module file: no item" '! grep -q "role module" <<<"$out"'
out=$(pend lab);  check "another role's untracked file is not this Mac's business" '! grep -q "role module" <<<"$out"'

echo "5. a starter flake keeps its roles in roles/"
mkdir -p "$R/roles"; printf '{ }\n' > "$R/roles/mac.nix"
out=$(pend mac)
check "the item names roles/mac.nix" 'grep -q "role module roles/mac.nix is not in Git" <<<"$out"'
git -C "$R" add roles/mac.nix
out=$(pend mac); check "tracked: nothing said" '! grep -q "role module" <<<"$out"'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
