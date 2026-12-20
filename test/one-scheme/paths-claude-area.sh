#!/usr/bin/env bash
# The one assertion no scratch tree can make: that the FLAKE itself places
# Claude's three folders where each role's Drive wants them (2026-09-20).
# Every other suite here feeds the scripts a paths.env it wrote; this one
# reads the paths.env each host's own configuration renders, which is the file
# those scripts will actually be handed by the switch.
#
# `nix eval` is local and offline -- the flake and its lock are in the
# checkout -- but it needs a Nix on PATH, so a machine without one SKIPS
# rather than fails: this suite is a gate on the flake, not on the runner.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

if ! command -v nix >/dev/null 2>&1; then
  printf '  SKIP  no nix on PATH (add /nix/var/nix/profiles/default/bin)\n'
  printf '%s passed, %s failed\n' "$PASS" "$FAIL"
  exit 77
fi

# The rendered file for one host, once; every assertion below reads this copy.
paths_env() {   # paths_env <hostname>
  nix eval --raw \
    ".#darwinConfigurations.\"$1\".config.environment.etc.\"system-config/paths.env\".text" 2>/dev/null
}
val() {   # val <paths.env text> <key>  -> the single-quoted value
  printf '%s\n' "$1" | sed -n "s/^$2='\\(.*\\)'\$/\\1/p" | head -1
}
want() {  # want <label> <got> <expected suffix>
  case "$2" in
    *"$3") ok "$1: ...$3" ;;
    *) bad "$1: want a path ending '$3', got '${2:-unset}'" ;;
  esac
}

cd "$W" || exit 1

# The names are the registry's: this suite evaluates the real flake per host.
# shellcheck disable=SC1091
if ! . "$W/test/lib/hosts.sh"; then
  printf '  SKIP  the host registry could not be read\n'
  printf '%s passed, %s failed\n' "$PASS" "$FAIL"
  exit 77
fi

echo "================ the personal Mac (personal role, $REG_PERSONAL_ACCOUNT) ================"
# A registry with no personal Mac (the public tree's stand-in is role "mac")
# has nothing to evaluate here, as with the work Mac below.
P=""; [ -z "$REG_PERSONAL" ] || P="$(paths_env "$REG_PERSONAL")"
if [ -z "$REG_PERSONAL" ]; then
  printf '  SKIP  the registry declares no host of role personal\n'
elif [ -z "$P" ]; then
  bad "nix eval produced nothing for the personal Mac"
else
  want "SC_ARCHIVE_DIR"   "$(val "$P" SC_ARCHIVE_DIR)"   "/My Drive/[01] Personal/[08] Claude Conversations"
  want "SC_ARTIFACTS_DIR" "$(val "$P" SC_ARTIFACTS_DIR)" "/My Drive/[01] Personal/[09] Artifacts & Reports"
  want "SC_HIVE_DIR"      "$(val "$P" SC_HIVE_DIR)"      "/My Drive/[01] Personal/[10] Claude Hive"
  # The account is the personal one, and the work area is untouched by this:
  # [02] Work still exists in that Drive, it just holds no Claude data.
  case "$(val "$P" SC_HIVE_DIR)" in
    *GoogleDrive-"$REG_PERSONAL_ACCOUNT"*) ok "the three are in the personal account's own Drive" ;;
    *) bad "the personal host's hive is not in its own account's Drive" ;;
  esac
  want "SC_MY_WORK (unchanged)" "$(val "$P" SC_MY_WORK)" "/My Drive/[02] Work"
  # And the other account's artifacts folder, which one Mac must also know.
  want "SC_WORK_ARTIFACTS_DIR" "$(val "$P" SC_WORK_ARTIFACTS_DIR)" \
       "/My Drive/[01] Work/[04] Artifacts & Reports"
fi

echo
echo "================ the work Mac (work role) ================"
# A registry with no work Mac (the public tree's stand-in holds one personal
# host) has nothing to evaluate here (2026-12-04, issue #301).
Q=""; [ -z "$REG_WORK" ] || Q="$(paths_env "$REG_WORK")"
if [ -z "$REG_WORK" ]; then
  printf '  SKIP  the registry declares no host of role work\n'
elif [ -z "$Q" ]; then
  bad "nix eval produced nothing for the work Mac"
else
  want "SC_ARCHIVE_DIR"   "$(val "$Q" SC_ARCHIVE_DIR)"   "/My Drive/[01] Work/[03] Claude Conversations"
  want "SC_ARTIFACTS_DIR" "$(val "$Q" SC_ARTIFACTS_DIR)" "/My Drive/[01] Work/[04] Artifacts & Reports"
  want "SC_HIVE_DIR"      "$(val "$Q" SC_HIVE_DIR)"      "/My Drive/[01] Work/[06] Claude Hive"
  case "$(val "$Q" SC_HIVE_DIR)" in
    *GoogleDrive-"$REG_WORK_HOST_ACCOUNT"*) ok "the work host's three stay in the work account" ;;
    *) bad "the work host's hive left its own account's Drive" ;;
  esac
  # The two brains must never meet in one account: the personal artifacts
  # folder this host knows about is the OTHER account's.
  case "$(val "$Q" SC_PERSONAL_ARTIFACTS_DIR)" in
    *GoogleDrive-"$REG_PERSONAL_ACCOUNT"*"[01] Personal/[09] Artifacts & Reports")
      ok "it knows the personal account's artifacts folder by its own numbers" ;;
    *) bad "SC_PERSONAL_ARTIFACTS_DIR: got '$(val "$Q" SC_PERSONAL_ARTIFACTS_DIR)'" ;;
  esac
fi

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
