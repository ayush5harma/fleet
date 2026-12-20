#!/usr/bin/env bash
# Exit status 77 means "this suite could not run here" (a tool it needs is
# missing). Before 2026-12-12 these suites printed SKIP and exited 0, so a run
# with no jq or nix looked green having asserted nothing, and CI counted it as
# a pass. Two halves:
#
#   1. suites that skip themselves: run each with a PATH that lacks the tool
#      it names and expect 77 and its SKIP line;
#   2. runners that loop over suites: copy each into a scratch directory next
#      to stub suites, make one stub exit 77, and expect SKIPPED in the report
#      and exit 77 -- not RED and not 0 -- and that a real failure beside a
#      skip still wins (exit 1).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $(printf '%s' "$2" | tail -4)" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $(printf '%s' "$2" | tail -4)" ;; *) ok "$1" ;; esac; }

echo "================ 1. a suite whose tool is missing exits 77 with its SKIP line"
# A PATH of symlinks to the few tools the suites use before their tool check,
# and none of the tools asked about (jq, nix, python3). The suites that put the
# Mac's profile directories ahead of PATH before checking (age, age-keygen)
# cannot be made to lack the tool this way; their runner half is below.
BIN="$T/bin"; mkdir -p "$BIN"
for t in dirname basename mktemp rm cat mkdir sed grep awk tr cut head tail sort uname date env ls cp mv ln chmod pwd readlink printf; do
  p="$(command -v "$t" 2>/dev/null)" && [ -x "$p" ] && ln -sf "$p" "$BIN/$t"
done
nopath() {   # nopath <script> ... -> stdout+stderr, then rc= on the last line
  local out rc
  out="$(cd "$T" && env -i HOME="$T/home" USER=testuser PATH="$BIN" /bin/bash "$W/test/$1" 2>&1 </dev/null)"; rc=$?
  printf '%s\nrc=%s' "$out" "$rc"
}
mkdir -p "$T/home"
for s in apps-skip/run-all.sh:jq installer-host-manifest/run-all.sh:jq custom-manifest/run-all.sh:jq \
         public-export/run-all.sh:nix public-page/run-all.sh:python3 host-registry/hosts-helper.sh:nix; do
  f="${s%%:*}"; tool="${s##*:}"
  [ -x "$BIN/$tool" ] && { bad "$f: the scratch PATH still has $tool"; continue; }
  out="$(nopath "$f")"
  is   "$f exits 77 without $tool"   "${out##*rc=}" "77"
  says "$f says SKIP"                "$out" "SKIP"
done

echo "================ 2. a runner reports a skipped suite as SKIPPED and exits 77"
# runner:the suite to make skip. Each runner is copied beside stubs named by
# every *.sh word in it, so its own loop runs against fixtures.
for s in activation-hardening:secrets.sh archive-backfill:activation-gate.sh claude-floor:footer-links.sh \
         claude-tcc:last-lookup.sh cloud-fetch:secrets.sh credentials:restore.sh drive-viewer:keys.sh \
         host-registry:hosts-helper.sh mcp:registry-signals.sh one-scheme:secrets-parse.sh \
         resilience:unpublished.sh tools-freshness:gh-release-bin.sh agy-profiles:nix.sh \
         phone-access:activation-block.sh; do
  d="${s%%:*}"; skipper="${s##*:}"
  R="$T/runner-$d"; mkdir -p "$R"; cp "$W/test/$d/run-all.sh" "$R/run-all.sh"
  for name in $(grep -o '[A-Za-z0-9_-][A-Za-z0-9_.-]*\.sh' "$R/run-all.sh" | sort -u) "$skipper"; do
    case "$name" in run-all.sh) continue ;; esac
    printf 'echo "  ok"; echo "1 passed, 0 failed"; exit 0\n' > "$R/$name"
  done
  # A runner that also runs a python file (phone-access) gets a stub of that too.
  for name in $(grep -o '[A-Za-z0-9_-][A-Za-z0-9_.-]*\.py' "$R/run-all.sh" | sort -u); do
    printf 'print("1 passed, 0 failed")\n' > "$R/$name"
  done
  # drive-viewer's .mjs files are not run by this fixture (no node needed).
  printf 'echo "  SKIP  a tool is missing"; exit 77\n' > "$R/$skipper"
  out="$(cd "$R" && env PATH="$PATH" /bin/bash ./run-all.sh 2>&1 </dev/null)"; rc=$?
  is     "$d: one skipped suite -> exit 77"  "$rc" "77"
  says   "$d: the report says SKIPPED/SKIP"  "$out" "SKIP"
  saysnt "$d: it is not called RED/FAIL"     "$out" "RED"
  # A real failure next to the skip wins.
  other="$(grep -o '[A-Za-z0-9_-][A-Za-z0-9_.-]*\.sh' "$R/run-all.sh" | sort -u | grep -v -e '^run-all.sh$' -e '^common.sh$' -e "^$skipper\$" | head -1)"
  other="${other:-zz-extra.sh}"   # agy-profiles runs every *.sh beside it
  printf 'echo "1 passed, 1 failed"; exit 1\n' > "$R/$other"
  out="$(cd "$R" && env PATH="$PATH" /bin/bash ./run-all.sh 2>&1 </dev/null)"; rc=$?
  is     "$d: a failure beside a skip -> exit 1" "$rc" "1"
  # And nothing skipped is still green.
  printf 'echo "1 passed, 0 failed"; exit 0\n' > "$R/$other"; printf 'echo "1 passed, 0 failed"; exit 0\n' > "$R/$skipper"
  out="$(cd "$R" && env PATH="$PATH" /bin/bash ./run-all.sh 2>&1 </dev/null)"; rc=$?
  is     "$d: nothing skipped -> exit 0"     "$rc" "0"
done

echo
echo "skip-handling: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
