#!/usr/bin/env bash
# Apple Notes retirement contract (2026-10-16): a switch no longer attaches
# the old Drive working tree, while the local history still gets a bundle.
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
absent() {
  if rg -q "$1" "${@:2}"; then bad "$1 is still active"; else ok "$1 is absent"; fi
}

absent 'plansGit|plans-git' "$W/hosts/common/home/activation.nix" "$W/hosts/common/home/scripts.nix"
absent 'SC_PLANS=|SC_PLANS_REMOTE=' "$W/hosts/common/paths-env.nix"
absent 'paths\.plans|plansDir|/invest-refresh|/cc-refresh|/health-refresh' "$W/hosts/common/home/shell.nix"
absent 'SC_PLANS|plans url' "$W/scripts/archive-conversation.sh" "$W/scripts/pending-setup.sh" "$W/scripts/fresh-mac-vm.sh"
if [ -e "$W/scripts/plans-git.sh" ]; then bad 'plans-git is still deployed'; else ok 'plans-git is retired'; fi
if rg -q 'SC_PLANS_GIT_DIR=.\$\{paths\.plansGitDir\}' "$W/hosts/common/paths-env.nix"; then
  ok 'historical Git directory remains declared'
else
  bad 'historical Git directory lost its declaration'
fi
if rg -q 'bundle_repo plans bare "\$PLANS_GIT_DIR"' "$W/scripts/resilience-backup.sh"; then
  ok 'resilience still selects historical Plans history'
else
  bad 'resilience no longer selects Plans history'
fi

mkdir -p "$T/home/Github/plans.git" "$T/snapshots" "$T/source"
git -C "$T/source" init -q
printf 'historical plan\n' > "$T/source/master-plan.md"
git -C "$T/source" add master-plan.md
git -C "$T/source" -c user.name=Test -c user.email=test@example.invalid commit -qm history
git clone -q --bare "$T/source" "$T/home/Github/plans.git"
cat > "$T/paths.env" <<EOF
SC_HOST='ScratchHost'
SC_SYSTEM_REPO='$T/source'
SC_PLANS_GIT_DIR='$T/home/Github/plans.git'
EOF
HOME="$T/home" SC_PATHS_ENV="$T/paths.env" RESILIENCE_DIR="$T/snapshots" \
  bash "$W/scripts/resilience-backup.sh" > "$T/backup.out" 2>&1 || true
bundle="$(/usr/bin/find "$T/snapshots" -name plans.bundle -type f -print -quit)"
if [ -n "$bundle" ] && git --git-dir="$T/home/Github/plans.git" bundle verify "$bundle" >/dev/null 2>&1; then
  ok 'a full snapshot contains a verified plans.bundle'
else
  bad 'historical Plans history was not bundled'
fi
if [ -f "$T/home/Github/plans.git/HEAD" ]; then ok 'the historical repository remains intact'; else bad 'the historical repository changed'; fi

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
