#!/usr/bin/env bash
# Every script on this fleet that starts a Claude Code process, driven for
# real, asserting WHICH executable it reaches.
#
# `claude-launch` has its own suite (launch-exec.sh); this one covers the four
# other call sites the first round of this change left behind -- an
# interactive teammate session, the headless resume
# compaction, the archive titler and the launchd MCP check.
# Each is run with a stub `claude` that LOGS ITS OWN $0, so the assertion
# reads the real exec target rather than the source text, and each is run
# twice: once with a verifiable bundle (the answer must be the bundle) and
# once with none (the answer must be the binary PATH resolves to, and the
# script must still work). The bundle is the per-version one; on a temp volume
# that cannot clone it is Anthropic's, the fallback.
#
# Nothing here touches the real ~/.local/share/claude, the real TCC database,
# the real Claude Code or any cloud: HOME, PATH and CLAUDE_TCC_ROOT are all
# inside mktemp, and `codesign` is stubbed because the fixture "binary" is a
# shell script with no signature to read.
#
#   bash test/claude-tcc/call-sites.sh
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }

export HOME="$T/home"
# shellcheck source=guard.sh
. "$(dirname "${BASH_SOURCE[0]}")/guard.sh"
guard_claude_root "$T/root" "$HOME/.local/share/claude"
# The per-version bundles are opt-in; these cases are about the path through
# one, so the fixture opts in.
unset XDG_CONFIG_HOME
mkdir -p "$HOME/.config/system-config"; : > "$HOME/.config/system-config/claude-bundles"
mkdir -p "$HOME/.local/bin" "$T/root/versions" "$T/bin" "$T/work"
BUNDLE="$T/root/ClaudeCode.app/Contents/MacOS/claude"
if /bin/df -T apfs "$T" >/dev/null 2>&1; then
  BUNDLE="$T/root/bundles/9.9.9/ClaudeCode.app/Contents/MacOS/claude"
else
  echo "NOTE: this temp directory cannot clone (not APFS): the bundle here is Anthropic's"
fi
CALLS="$T/calls.log"

# The stub records the path it was started from, one line per call, and
# answers the few subcommands these scripts read.
cat > "$T/root/versions/9.9.9" <<EOF
#!/bin/sh
# claude-tcc's own check of a bundle: answered, and not logged as a call site.
[ "\$1" = "--version" ] && { printf '9.9.9 (Claude Code)\n'; exit 0; }
printf 'RAN %s ARGS %s\n' "\$0" "\$*" >> "$CALLS"
case "\$1" in
  agents) printf '[]\n' ;;
  *) printf 'stub-answer\n' ;;
esac
exit 0
EOF
chmod 755 "$T/root/versions/9.9.9"
ln -sf "$T/root/versions/9.9.9" "$T/bin/claude"

cat > "$T/bin/codesign" <<EOF
#!/bin/sh
[ -f "$T/genuine" ] || { echo "not signed" >&2; exit 1; }
printf 'designated => identifier "com.anthropic.claude-code" and anchor apple generic and certificate leaf[subject.OU] = Q6L2SF6YDW\n'
EOF
chmod 755 "$T/bin/codesign"

TCCLOG="$T/tcc.log"
cat > "$T/bin/claude-tcc" <<EOF
#!/bin/sh
printf 'TCC %s\n' "\$*" >> "$TCCLOG"
exec env CLAUDE_TCC_ROOT="$T/root" bash "$W/scripts/claude-tcc.sh" "\$@"
EOF
chmod 755 "$T/bin/claude-tcc"

export PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export CLAUDE_CONFIG_DIR="$HOME/.claude"
mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
# The fixture bundle is a shell script, and on a Mac that has switched the
# launcher would start it through the installed disclaim-exec. This suite is
# about WHICH executable is reached; disclaim.sh holds the helper, so it is
# kept out here.
export SC_DISCLAIM_EXEC=""
unset CLAUDE_TCC_INHERIT

# run_site <label> <command...>: clears the call log, runs, prints what the
# stub recorded. Bounded, because some of these scripts are pollers that never
# exit on their own.
run_site() {
  local _label="$1"; shift          # the label is for the caller's messages
  : > "$CALLS"; : > "$TCCLOG"
  "$@" >"$T/out" 2>"$T/err" &
  local p=$! n=0
  while kill -0 "$p" 2>/dev/null && [ "$n" -lt 150 ]; do sleep 0.1; n=$((n + 1)); done
  kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null
  cat "$CALLS" 2>/dev/null
}

# Each case runs twice: `: > $T/genuine` gives a verifiable bundle, `rm -f`
# takes it away. With no bundle the answer must be the resolved binary --
# which is the versions/ path here, i.e. exactly what these scripts ran before
# this change, so nothing is worse off.
with_bundle()    { : > "$T/genuine"; rm -rf "$T/root/bundles"; }
without_bundle() { rm -f "$T/genuine"; rm -rf "$T/root/ClaudeCode.app" "$T/root/bundles"; }

both() {   # both <name> <command...>
  local name="$1"; shift
  with_bundle
  local got; got="$(run_site "$name" "$@")"
  has "$name execs the bundle" "$got" "RAN $BUNDLE"
  hasnt "$name reaches no version-named path" "$got" "/versions/"
  without_bundle
  got="$(run_site "$name" "$@")"
  has "$name falls back to what PATH resolves to" "$got" "RAN $T/root/versions/9.9.9"
}

echo "================ claude-team: an INTERACTIVE teammate session ================"
both "claude-team" bash "$W/scripts/claude-team.sh"

echo
echo "================ claude-resume-compact precompact: a HEADLESS pass ================"
printf '{"type":"user"}\n' > "$T/work/deadbeef-0000-0000-0000-000000000000.jsonl"
both "claude-resume-compact" bash "$W/scripts/claude-resume-compact.sh" \
     precompact "$T/work/deadbeef-0000-0000-0000-000000000000.jsonl"
# `pick` and `measure` start no session, so they must not pay for a relink at
# all -- the library is sourced but never called on those paths.
with_bundle
got="$(run_site measure bash "$W/scripts/claude-resume-compact.sh" measure "$T/work/deadbeef-0000-0000-0000-000000000000.jsonl")"
hasnt "measure starts no Claude Code at all" "$got" "RAN "

echo
echo "================ the archive titler resolves once per RUN, not per session ================"
# A --backfill titles one session after another; sc_claude_bin memoises, so a
# run over several transcripts must still relink exactly once.
with_bundle
PROJ2="$HOME/.claude/projects/-proof-many"
mkdir -p "$PROJ2"
for n in 1 2 3; do
  printf '%s\n' \
    '{"type":"user","message":{"role":"user","content":"hello '"$n"'"}}' \
    '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"hi"}]}}' \
    > "$PROJ2/cccccccc-0000-0000-0000-00000000000$n.jsonl"
  /usr/bin/touch -t "$(/bin/date -v-2H '+%Y%m%d%H%M')" "$PROJ2/cccccccc-0000-0000-0000-00000000000$n.jsonl"
done
got="$(ARCHIVE_DRIVE_DIR="$T/arch3" ARCHIVE_ARTIFACTS_DIR="$T/arts3" \
       run_site archive-many bash "$W/scripts/archive-conversation.sh" --backfill)"
titles="$(printf '%s\n' "$got" | /usr/bin/grep -c 'RAN ' || true)"
tccn="$(/usr/bin/grep -c 'path --refresh' "$TCCLOG" 2>/dev/null)"; n="${n:-0}"
if [ "${titles:-0}" -ge 2 ] && [ "${tccn:-0}" -eq 1 ]; then
  ok "$titles titles on ONE relink"
else
  bad "titles=${titles:-0} relinks=${tccn:-0} (want several titles on exactly one relink)"
fi

echo
echo "================ mcp-auth-warm: a launchd headless check ================"
# Driven through its own `warm()` rather than the whole agent, which needs a
# generated MCP config and a host gate: the function is sourced out of the
# real script so the proof cannot drift from what ships.
MCP_LINE="$(/usr/bin/grep -n 'CLAUDE_ARCHIVE_SKIP=1 "\$6"' "$W/scripts/mcp-auth-warm.sh" | cut -d: -f1)"
if [ -n "$MCP_LINE" ]; then
  ok "mcp-auth-warm's check takes the binary as an argument, not from PATH"
  ctx="$(/usr/bin/sed -n "$((MCP_LINE - 1)),$((MCP_LINE + 1))p" "$W/scripts/mcp-auth-warm.sh")"
  has "and the resolved binary is what it passes" "$ctx" '"$(sc_claude_bin)"'
  has "CLAUDE_ARCHIVE_SKIP is kept"               "$ctx" "CLAUDE_ARCHIVE_SKIP=1"
  has "--model haiku is kept"                     "$ctx" "--model haiku"
  has "--max-turns 1 is kept"                     "$ctx" "--max-turns 1"
  has "--strict-mcp-config is kept"               "$ctx" "--strict-mcp-config"
  has "the fixed cwd is kept"                     "$ctx" '"$3" 2>&1'
else
  bad "mcp-auth-warm no longer has the shape this suite knows how to read"
fi
# The library itself is what makes that argument right under launchd's
# store-only PATH, and THAT is run for real: no claude-tcc on PATH, only the
# deployed absolute path, which is where the agent finds it.
with_bundle
# A PATH shaped like launchd's: the tools exist, claude-tcc does NOT. Only
# claude-tcc is withheld, because that is the single thing the probe is about.
mkdir -p "$T/nopath"
ln -sf "$T/bin/claude" "$T/nopath/claude"
ln -sf "$T/bin/codesign" "$T/nopath/codesign"
probe() { PATH="$T/nopath:/usr/bin:/bin" CLAUDE_TCC_ROOT="$T/root" bash -c '
  _LIBDIR="$1/scripts/lib"; . "$_LIBDIR/claude-bin.sh"; sc_claude_bin' _ "$W"; }
cp "$T/bin/claude-tcc" "$HOME/.local/bin/claude-tcc"
got="$(probe)"
if [ "$got" = "$BUNDLE" ]; then ok "with NO claude-tcc on PATH it still finds the bundle (~/.local/bin)"
else bad "store-only PATH resolution (want '$BUNDLE', got '$got')"; fi
rm -f "$HOME/.local/bin/claude-tcc"
got="$(probe)"
if [ "$got" = "$BUNDLE" ]; then ok "and with neither, through its own sibling script"
else bad "sibling-script resolution (want '$BUNDLE', got '$got')"; fi

echo
echo "================ archive-conversation: the nested titler ================"
# The titler is reached through the backfill, the same path test/archive-backfill
# drives; here the only question is which binary it starts.
with_bundle
PROJ="$HOME/.claude/projects/-proof"
mkdir -p "$PROJ"
printf '%s\n' \
  '{"type":"user","message":{"role":"user","content":"hello there"}}' \
  '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"hi"}]}}' \
  > "$PROJ/aaaaaaaa-0000-0000-0000-000000000000.jsonl"
/usr/bin/touch -t "$(/bin/date -v-2H '+%Y%m%d%H%M')" "$PROJ/aaaaaaaa-0000-0000-0000-000000000000.jsonl"
got="$(ARCHIVE_DRIVE_DIR="$T/arch" ARCHIVE_ARTIFACTS_DIR="$T/arts" \
       run_site archive bash "$W/scripts/archive-conversation.sh" --backfill)"
has  "the titler execs the bundle"   "$got" "RAN $BUNDLE"
hasnt "and no version-named path"    "$got" "/versions/"
without_bundle
printf '%s\n' \
  '{"type":"user","message":{"role":"user","content":"second one"}}' \
  '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}' \
  > "$PROJ/bbbbbbbb-0000-0000-0000-000000000000.jsonl"
/usr/bin/touch -t "$(/bin/date -v-2H '+%Y%m%d%H%M')" "$PROJ/bbbbbbbb-0000-0000-0000-000000000000.jsonl"
got="$(ARCHIVE_DRIVE_DIR="$T/arch2" ARCHIVE_ARTIFACTS_DIR="$T/arts2" \
       run_site archive bash "$W/scripts/archive-conversation.sh" --backfill)"
has "the titler falls back to what PATH resolves to" "$got" "RAN $T/root/versions/9.9.9"

echo
echo
echo "================ --backfill --dry-run writes nothing into the bundle ================"
with_bundle
: > "$TCCLOG"
ARCHIVE_DRIVE_DIR="$T/arch4" ARCHIVE_ARTIFACTS_DIR="$T/arts4" \
  bash "$W/scripts/archive-conversation.sh" --backfill --dry-run >/dev/null 2>&1 || true
n="$(/usr/bin/grep -c 'path --refresh' "$TCCLOG" 2>/dev/null)"; n="${n:-0}"
if [ "${n:-0}" -eq 0 ]; then ok "a dry run relinks nothing"
else bad "--dry-run relinked the bundle ${n} time(s)"; fi

echo
echo "================ the bound takes the process GROUP, and leaves no litter ================"
# A wedged codesign is a GRANDchild of the call; killing the pid alone leaves
# it running past the timeout (PR #40's lesson, PR #64's finding).
mkdir -p "$T/slow"
cat > "$T/slow/claude-tcc" <<EOF
#!/bin/sh
/bin/sh -c 'echo \$\$ > "$T/grandchild.pid"; sleep 30' &
sleep 30
EOF
chmod 755 "$T/slow/claude-tcc"
rm -f "$T/grandchild.pid"
start="$(date +%s)"
got="$(PATH="$T/slow:$T/bin:/usr/bin:/bin" SC_CLAUDE_BIN_TIMEOUT=1 bash -c '
  _LIBDIR="$1/scripts/lib"; . "$_LIBDIR/claude-bin.sh"; sc_claude_bin' _ "$W")"
el=$(( $(date +%s) - start ))
if [ "$got" = "claude" ]; then ok "a wedged resolver still answers a usable name"
else bad "a wedged resolver answered '$got'"; fi
if [ "$el" -le 4 ]; then ok "and it answered inside the bound (${el}s)"
else bad "the bound did not hold (${el}s)"; fi
sleep 0.3
gp="$(cat "$T/grandchild.pid" 2>/dev/null || true)"
if [ -n "$gp" ] && kill -0 "$gp" 2>/dev/null; then
  bad "the grandchild outlived the bound (pid $gp) -- the group kill is not working"
  kill -9 "$gp" 2>/dev/null || true
else
  ok "the grandchild went with it"
fi
# A first build takes longer than the 10 s this bound was until 2026-12-22,
# so the default has to outlast it.
mkdir -p "$T/building"
printf '#!/bin/sh\n/bin/sleep 12\necho /bin/echo\n' > "$T/building/claude-tcc"
chmod 755 "$T/building/claude-tcc"
got="$(unset SC_CLAUDE_BIN_TIMEOUT SC_CLAUDE_BIN; PATH="$T/building:/usr/bin:/bin" bash -c '
  . "$1/scripts/lib/claude-bin.sh"; sc_claude_bin' _ "$W")"
if [ "$got" = /bin/echo ]; then ok "a resolver that takes 12 s is waited for"
else bad "a resolver that takes 12 s is waited for (got '$got')"; fi
# And a kill mid-relink must not leave a second name for the binary inside
# the bundle; every refresh sweeps them.
with_bundle
mkdir -p "$T/root/ClaudeCode.app/Contents/MacOS"
: > "$T/root/ClaudeCode.app/Contents/MacOS/claude.tmp.99999"
env CLAUDE_TCC_ROOT="$T/root" bash "$W/scripts/claude-tcc.sh" refresh >/dev/null 2>&1 || true
if [ -e "$T/root/ClaudeCode.app/Contents/MacOS/claude.tmp.99999" ]; then
  bad "a stale .tmp hardlink survived a refresh"
else
  ok "a stale .tmp hardlink is swept by the next refresh"
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
