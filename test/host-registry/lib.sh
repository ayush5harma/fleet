# shellcheck shell=bash
# Shared by the host-registry suites: the checkout under test, a scratch
# directory, an assertion counter, and two ways to evaluate this checkout's
# Nix without a switch.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
FAILS=0

pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
# skip <reason>: a case pinned to a host the registry does not declare.
skip() { printf 'SKIP %s\n' "$1"; }
# expect <label> <haystack> <needle>: the needle must appear verbatim.
expect() { if grep -qF -- "$3" <<<"$2"; then pass "$1"; else fail "$1"; printf '     wanted: %s\n     got:\n%s\n' "$3" "$(sed 's/^/       /' <<<"$2")"; fi; }
# refuse <label> <haystack> <needle>: the needle must NOT appear.
refuse() { if grep -qF -- "$3" <<<"$2"; then fail "$1"; printf '     unwanted: %s\n' "$3"; else pass "$1"; fi; }
finish() { [ "$FAILS" -eq 0 ] && { echo "all passed"; exit 0; }; echo "$FAILS failed"; exit 1; }

# nixpkgs' lib from this checkout's own lock. A failed evaluation is fatal to
# the suite: swallowed, it once turned into NIXPKGS_LIB=/lib and every fixture
# failed for that reason instead (a shallow CI clone, PR #214 review H2), so a
# broken setup must never look like test results. Call it as
# `LIB=$(nixpkgs_lib) || exit 1`.
nixpkgs_lib() {
  local out
  out=$(nix eval --raw --impure --expr \
    "(builtins.getFlake \"git+file://$W\").inputs.nixpkgs.outPath") && [ -d "$out/lib" ] || {
    echo "FAIL setup: cannot resolve nixpkgs from git+file://$W (a shallow clone? fetch-depth: 0)" >&2
    return 1
  }
  printf '%s/lib' "$out"
}

# scratch_flake <dir>: a copy of this checkout's tracked files (the working
# tree's versions, so uncommitted changes are tested too), evaluable as
# `path:<dir>` and editable without touching the checkout.
scratch_flake() {
  mkdir -p "$1"
  (cd "$W" && git ls-files -z | xargs -0 tar -cf -) | tar -xf - -C "$1"
}

# registry_names: sets REG_* (test/lib/hosts.sh) from the declared registry, for
# the suites that evaluate the real flake or the real bootstrap.sh and so need
# the real names. A suite that only builds scratch registries invents its own
# names and never calls it. Where nix or jq is missing it ends the suite as a
# SKIP, as the suites already do for a missing nix.
registry_names() {
  # shellcheck source=test/lib/hosts.sh
  . "$W/test/lib/hosts.sh" || { echo "SKIP the host registry cannot be read here (nix and jq are needed)"; echo "all passed"; exit 77; }
  # The work account a scratch registry may use. The owner file may declare
  # none (the public tree's does not, since 2026-12-13), and an empty REG_WORK_ACCOUNT
  # built into a scratch host's claudeAccount made 43 checks fail there on
  # "claudeAccount must be an email address" (found 2026-12-20 by running this
  # suite inside an export). Declared: that account. Not declared: an invented
  # one, which give_work_account then writes into a scratch owner file.
  WORKACCT="${REG_WORK_ACCOUNT:-staff@corp.example}"
}

# give_work_account <dir>: make the scratch flake's owner file declare WORKACCT,
# for a case that is about the work account itself (a host's Drive list, the
# "personalAccount is the work account" refusal). A tree whose owner already
# declares one is left alone, so the real value is what those cases see.
give_work_account() {
  [ -z "${REG_WORK_ACCOUNT:-}" ] || return 0
  local f="$1/hosts/owner.nix"
  awk -v a="$WORKACCT" '
    /^[[:space:]]*workAccount[[:space:]]*=/ { next }
    !done && /^\{[[:space:]]*$/ { print; print "  workAccount = \"" a "\";"; done = 1; next }
    { print }' "$f" > "$f.new" && mv "$f.new" "$f"
  grep -qF "workAccount = \"$WORKACCT\"" "$f" || { echo "FAIL setup: give_work_account could not edit $f" >&2; return 1; }
}
