#!/usr/bin/env bash
# `claude-launch --remote` picks the right command in every branch. --dry-run
# prints instead of running, so nothing starts a real Remote Control session,
# and `claude` is stubbed so the uniqueness probe (`claude agents --json`)
# never reaches the network either. The config dir is passed through
# CLAUDE_CONFIG_DIR, which is what the script reads, so no real profile is
# touched.
#
#   bash test/remote-access/remote-launch.sh
set -uo pipefail
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAUNCH="$W/scripts/claude-launch.sh"
B="$(mktemp -d)"; trap 'rm -rf "$B"' EXIT
fails=0
say() { if [ "$1" = 1 ]; then printf '  PASS  %s\n' "$2"; else printf '  FAIL  %s\n     got: %s\n' "$2" "$3"; fails=$((fails+1)); fi; }

mkdir -p "$B/bin" "$B/cfg" "$B/proj" "$B/home"
# The stub answers `agents --json` for the uniqueness probe and echoes
# anything else, so a branch that reached the real binary would be obvious.
cat > "$B/bin/claude" <<'EOF'
#!/bin/sh
[ "$1" = "agents" ] && { printf '[]\n'; exit 0; }
printf 'STUB claude %s\n' "$*"
EOF
chmod 755 "$B/bin/claude"
export PATH="$B/bin:$PATH"
export HOME="$B/home"
export CLAUDE_CONFIG_DIR="$B/cfg"
# Since 2026-09-20 the launcher execs `claude-tcc path --refresh` rather than
# a bare `claude`, so without this the stub above would be bypassed and case 6
# would start a REAL Remote Control session against the user's account
# (measured: "You must be logged in to use Remote Control"). A scratch root
# holds no ClaudeCode.app, so claude-tcc answers with the binary PATH
# resolves to -- which is the stub, exactly what this suite wants to observe.
export CLAUDE_TCC_ROOT="$B/no-such-claude-root"

cd "$B/proj" || exit 1
# The project dir is $PWD with every character outside [A-Za-z0-9_-] -> '-'.
slugdir="$CLAUDE_CONFIG_DIR/projects/$(printf '%s' "$PWD" | tr -c 'a-zA-Z0-9_-' '-')"

echo "=== 1. no transcript for this directory -> a NAMED launch ==="
out=$(bash "$LAUNCH" --remote --dry-run 2>&1)
printf '%s\n' "$out"
case "$out" in *"remote-control --name proj"*) say 1 "names the session after the directory ('proj')";;
  *) say 0 "names the session after the directory ('proj')" "$out";; esac
case "$out" in *" -c"*) say 0 "does NOT reach for -c with nothing recorded" "$out";;
  *) say 1 "does NOT reach for -c with nothing recorded";; esac

echo
echo "=== 2. a transcript from 10 minutes ago -> reattach, with the named fallback ==="
mkdir -p "$slugdir"; : > "$slugdir/session.jsonl"
touch -t "$(date -v-10M +%Y%m%d%H%M)" "$slugdir/session.jsonl"
out=$(bash "$LAUNCH" --remote --dry-run 2>&1)
printf '%s\n' "$out"
case "$out" in *"remote-control -c"*) say 1 "reattaches with -c";; *) say 0 "reattaches with -c" "$out";; esac
case "$out" in *"only if that exits non-zero"*"--name proj"*) say 1 "keeps the named launch as the fallback";;
  *) say 0 "keeps the named launch as the fallback" "$out";; esac

echo
echo "=== 3. the same transcript aged past the 4h window -> named again ==="
touch -t "$(date -v-5H +%Y%m%d%H%M)" "$slugdir/session.jsonl"
out=$(bash "$LAUNCH" --remote --dry-run 2>&1)
printf '%s\n' "$out"
case "$out" in *"remote-control --name proj"*) say 1 "5h-old transcript is outside the window";;
  *) say 0 "5h-old transcript is outside the window" "$out";; esac

echo
echo "=== 4. the window is a variable, not a hardcoded number ==="
out=$(CLAUDE_REMOTE_RECENT_SECS=86400 bash "$LAUNCH" --remote --dry-run 2>&1)
case "$out" in *"remote-control -c"*) say 1 "a widened window reattaches to the same 5h-old transcript";;
  *) say 0 "a widened window reattaches to the same 5h-old transcript" "$out";; esac

echo
echo "=== 5. --remote and --dry-run never reach claude as arguments ==="
out=$(bash "$LAUNCH" --remote --dry-run --model opus 2>&1)
printf '%s\n' "$out"
case "$out" in *"--remote"*|*"--dry-run"*) say 0 "the launcher's own flags are stripped" "$out";;
  *) say 1 "the launcher's own flags are stripped";; esac
case "$out" in *"--model opus"*) say 1 "a real claude flag is passed through";;
  *) say 0 "a real claude flag is passed through" "$out";; esac

echo
echo "=== 6. a directory name with a SPACE stays ONE argument (PR #28 review, finding 7) ==="
# The unquoted ${name:+--name "$name"} split this into `--name My` plus a
# stray `Project`; an array is what fixes it. The dry-run print is not proof
# on its own, so the real exec path is exercised through the stub.
mkdir -p "$B/My Project"
( cd "$B/My Project" && bash "$LAUNCH" --remote >"$B/space.out" 2>&1 )
out="$(cat "$B/space.out")"
printf '%s\n' "$out"
case "$out" in *"--name My Project"*) say 1 "the stub received '--name My Project' as one argument";;
  *) say 0 "the stub received '--name My Project' as one argument" "$out";; esac
case "$out" in *"--name My "*"Project"*"--name"*) say 0 "no stray split argument" "$out";; *) say 1 "no stray split argument";; esac

echo
echo "=== 7. a bare launch never mentions remote-control ==="
out=$(cd "$B/proj" && bash "$LAUNCH" 2>&1 </dev/null)
case "$out" in *"remote-control"*) say 0 "a bare launch never mentions remote-control" "$out";;
  *) say 1 "a bare launch never mentions remote-control";; esac

echo
echo "=== 8. an explicit --settings is passed through untouched ==="
out=$(cd "$B/proj" && bash "$LAUNCH" --settings "$B/caller.json" 2>&1 </dev/null)
case "$out" in *"--settings $B/caller.json"*) say 1 "the caller's settings path is preserved";;
  *) say 0 "the caller's settings path is preserved" "$out";; esac
case "$out" in *"--settings"*"--settings"*) say 0 "no second --settings is added beside the caller's" "$out";;
  *) say 1 "no second --settings is added beside the caller's";; esac

echo
printf '%d failure(s)\n' "$fails"
exit $((fails > 0))
