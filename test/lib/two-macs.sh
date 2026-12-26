# shellcheck shell=bash
# Sourced by a test that needs a Mac of each shipped role:
#
#   . "$W/test/lib/two-macs.sh"
#   two_macs "$T/flake" || exit 1
#   . "$T/flake/test/lib/hosts.sh"      # REG_* now name the invented Macs
#
# two_macs <dir>: a copy of this checkout's tracked files (the working tree's
# versions, so uncommitted edits are tested) whose registry is two invented
# Macs, testpersonal and testwork, and whose owner declares a work account.
# Evaluate it as "path:<dir>". A host's own files go in <dir>/hosts/<name>/.
#
# WHY (2026-12-27). Several suites were written against a registry of two real
# Macs, one personal and one work. This repository's registry is one example
# host of neither role and its owner file declares no work account, so their
# lookups by role came back empty and they failed. What they check (what the
# shipped roles turn on, the work account's Drive, a host with a file of its
# own beside one without) is the flake's and not any owner's, so it is checked
# on a registry the test writes, which is the same on every checkout.
two_macs() {
  local src dir="$1"
  src="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  mkdir -p "$dir" || return 1
  (cd "$src" && git ls-files -z | xargs -0 tar -cf -) | tar -xf - -C "$dir" || return 1
  cat > "$dir/hosts/registry.nix" <<'EOF' || return 1
{
  testpersonal = { role = "personal"; system = "aarch64-darwin"; user = "tester";
    claudeAccount = "owner@example.com"; personalAccount = "owner@example.com"; };
  testwork = { role = "work"; system = "aarch64-darwin"; user = "tester";
    claudeAccount = "staff@corp.example"; personalAccount = "owner@example.com"; };
}
EOF
  cat > "$dir/hosts/owner.nix" <<'EOF' || return 1
{
  labelPrefix = "org.example.fixture";
  workAccount = "staff@corp.example";
  timeZone    = "Europe/London";
  repoDir     = "Github/fleet";
  repoUrl     = "https://git.example.com/owner/fleet.git";
  git = { name = "Tester"; email = "owner@example.com"; };
}
EOF
}
