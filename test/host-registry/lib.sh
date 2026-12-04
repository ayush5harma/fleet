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
  . "$W/test/lib/hosts.sh" || { echo "SKIP the host registry cannot be read here (nix and jq are needed)"; echo "all passed"; exit 0; }
}
