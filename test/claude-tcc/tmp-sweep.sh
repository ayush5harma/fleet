#!/usr/bin/env bash
# `claude-tcc refresh` sweeps only the temporary links of processes that are
# gone (2026-12-13, review). Two refreshes race routinely; the old sweep of
# every `claude.tmp.*` deleted a LIVE refresh's link between its `ln` and its
# `mv`, so that refresh returned 1. Two fake pids here: one is a running
# process, one has exited.
#
#   bash test/claude-tcc/tmp-sweep.sh
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TCC="${TCC_UNDER_TEST:-$W/scripts/claude-tcc.sh}"
T="$(mktemp -d)"; LIVEPID=""
trap '[ -n "$LIVEPID" ] && kill "$LIVEPID" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
exists() { if [ -e "$2" ]; then ok "$1"; else bad "$1 (missing: $2)"; fi; }
absent() { if [ ! -e "$2" ]; then ok "$1"; else bad "$1 (still there: $2)"; fi; }

mkdir -p "$T/bin" "$T/home" "$T/root/versions" "$T/root/ClaudeCode.app/Contents/MacOS"
# Anthropic's bundle is only relinked where no per-version bundle can be made:
# a file where that directory would be.
: > "$T/root/bundles"
export HOME="$T/home"; unset XDG_CACHE_HOME
# shellcheck source=guard.sh
. "$(dirname "${BASH_SOURCE[0]}")/guard.sh"
guard_claude_root "$T/root" "$HOME/.local/share/claude"
printf '#!/bin/sh\necho v1\n' > "$T/root/versions/1.0.0"; chmod 755 "$T/root/versions/1.0.0"
ln -sf "$T/root/versions/1.0.0" "$T/bin/claude"
cat > "$T/bin/codesign" <<'STUB'
#!/bin/sh
printf 'designated => identifier "com.anthropic.claude-code" and anchor apple generic and certificate leaf[subject.OU] = Q6L2SF6YDW\n'
STUB
chmod 755 "$T/bin/codesign"
export PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"

MACOS="$T/root/ClaudeCode.app/Contents/MacOS"
PLIST="$T/root/ClaudeCode.app/Contents"
sleep 60 & LIVEPID=$!
( : ) & DEADPID=$!; wait "$DEADPID" 2>/dev/null
# a pid that is certainly gone: a finished child, not reused within this second
kill -0 "$DEADPID" 2>/dev/null && { echo "SKIP: cannot make a dead pid"; exit 77; }

: > "$MACOS/claude.tmp.$LIVEPID"; : > "$MACOS/claude.tmp.$DEADPID"
: > "$PLIST/Info.plist.tmp.$LIVEPID"; : > "$PLIST/Info.plist.tmp.$DEADPID"
: > "$MACOS/claude.tmp.notapid"

echo "================ refresh sweeps dead processes' temporary links only ================"
out="$(env CLAUDE_TCC_ROOT="$T/root" bash "$TCC" refresh 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && ok "refresh succeeds" || bad "refresh succeeds (rc $rc: $out)"
exists "a live process's in-flight link survives"          "$MACOS/claude.tmp.$LIVEPID"
exists "a live process's plist temporary survives"         "$PLIST/Info.plist.tmp.$LIVEPID"
absent "a dead process's stale link is removed"            "$MACOS/claude.tmp.$DEADPID"
absent "a dead process's stale plist temporary is removed" "$PLIST/Info.plist.tmp.$DEADPID"
exists "a name whose suffix is not a pid is left alone"    "$MACOS/claude.tmp.notapid"
exists "and the bundle executable is in place"             "$MACOS/claude"

echo "================ once the holder has exited, the next refresh sweeps its link ================"
kill "$LIVEPID" 2>/dev/null; wait "$LIVEPID" 2>/dev/null
rm -f "$MACOS/claude"
out="$(env CLAUDE_TCC_ROOT="$T/root" bash "$TCC" refresh 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && ok "refresh succeeds with the old holder gone" || bad "refresh succeeds with the old holder gone (rc $rc: $out)"
absent "the formerly live holder's link goes once that process is gone" "$MACOS/claude.tmp.$LIVEPID"
LIVEPID=""

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
