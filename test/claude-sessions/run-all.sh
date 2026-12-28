#!/usr/bin/env bash
# claude-sessions against a scratch home and a scratch Drive: a session goes
# out whole, comes back byte for byte on an empty Mac, and nothing already
# there is touched. Every path comes from HOME and SC_PATHS_ENV.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CS="$W/scripts/claude-sessions.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
yes() { local n="$1"; shift; if "$@"; then ok "$n"; else bad "$n"; fi; }
no()  { local n="$1"; shift; if "$@"; then bad "$n"; else ok "$n"; fi; }

DRIVE="$T/My Drive/Conversations"; STORE="$DRIVE/Resumable Sessions"
mkdir -p "$DRIVE"; printf "SC_ARCHIVE_DIR='%s'\n" "$DRIVE" > "$T/paths.env"
run() { local h="$1"; shift; HOME="$h" CLAUDE_CONFIG_DIR='' SC_PATHS_ENV="$T/paths.env" /bin/bash "$CS" "$@" 2>&1; }
packs() { find "$STORE" -name '*.tar.gz' 2>/dev/null | wc -l | tr -d ' '; }

A=11111111-aaaa-4aaa-8aaa-111111111111   # recent, with subagents
B=22222222-bbbb-4bbb-8bbb-222222222222   # older than Claude Code keeps
C=33333333-cccc-4ccc-8ccc-333333333333   # the nested titler's own
O="$T/old"; P="$O/.claude/projects"
mkdir -p "$P/-Users-x-repo/$A/subagents" "$P/-Users-x" "$P/-cache-archive-titler"
printf '{"type":"user","cwd":"/Users/x/repo","sessionId":"%s"}\n{"customTitle":"Private API: Probe/Work"}\n' "$A" > "$P/-Users-x-repo/$A.jsonl"
echo '{"sub":1}' > "$P/-Users-x-repo/$A/subagents/agent-1.jsonl"
printf '{"type":"user","cwd":"/Users/x"}\n' > "$P/-Users-x/$B.jsonl"
echo '{}' > "$P/-cache-archive-titler/$C.jsonl"
touch -t "$(/bin/date -v-5d +%Y%m%d%H%M.07)" "$P/-Users-x-repo/$A.jsonl"
touch -t "$(/bin/date -v-200d +%Y%m%d%H%M.07)" "$P/-Users-x/$B.jsonl"

echo "pack"
is  "two are waiting, the titler's is not counted" "$(run "$O" --count)" 2
run "$O" --pack >/dev/null
is  "two packs in Drive" "$(packs)" 2
is  "none waiting afterwards" "$(run "$O" --count)" 0
is  "a second run writes nothing" "$(run "$O" --pack)" ""
yes "the title is in the name" test -n "$(run "$O" --list 'private api:')"
is  "a word that matches nothing" "$(run "$O" --list nosuchword)" ""

echo "a session that grew"
printf '{"type":"assistant"}\n{"aiTitle":"Renamed Later"}\n' >> "$P/-Users-x-repo/$A.jsonl"
is  "it is waiting again" "$(run "$O" --count)" 1
run "$O" --pack >/dev/null
is  "it replaces its older pack" "$(packs)" 2
yes "under its new title" test -n "$(run "$O" --list renamed later)"
touch -t "$(/bin/date -v-5d +%Y%m%d%H%M.07)" "$P/-Users-x-repo/$A.jsonl"; run "$O" --pack >/dev/null

echo "restore on an empty Mac"
N="$T/new"; mkdir -p "$N/.claude"; echo '{"cleanupPeriodDays":90}' > "$N/.claude/settings.json"
run "$N" --restore --auto >/dev/null
Q="$N/.claude/projects"
yes "the transcript is byte for byte the same" cmp -s "$P/-Users-x-repo/$A.jsonl" "$Q/-Users-x-repo/$A.jsonl"
yes "its subagents came too" cmp -s "$P/-Users-x-repo/$A/subagents/agent-1.jsonl" "$Q/-Users-x-repo/$A/subagents/agent-1.jsonl"
is  "its time is kept" "$(/usr/bin/stat -f %m "$Q/-Users-x-repo/$A.jsonl")" "$(/usr/bin/stat -f %m "$P/-Users-x-repo/$A.jsonl")"
no  "one Claude Code would delete at start is left in Drive" test -e "$Q/-Users-x/$B.jsonl"
is  "a restored session is not packed again" "$(run "$N" --count)" 0
yes "nor archived again" grep -q "^$A	.*	a\$" "$N/.local/state/system-config/archive/ledger.tsv"
is  "no staging folder is left" "$(find "$Q" -name '.restore*' | wc -l | tr -d ' ')" 0
rm "$Q/-Users-x-repo/$A.jsonl"; run "$N" --restore --auto >/dev/null
no  "--auto runs once: a session deleted later stays deleted" test -e "$Q/-Users-x-repo/$A.jsonl"

echo "restore by name"
out="$(run "$N" --restore "$B")"
yes "an old one comes back when asked for" test -s "$Q/-Users-x/$B.jsonl"
yes "with today's time, so it is kept" test "$(/usr/bin/stat -f %m "$Q/-Users-x/$B.jsonl")" -gt "$(( $(date +%s) - 600 ))"
case "$out" in *"claude --resume $B"*) ok "and says how to resume it" ;; *) bad "and says how to resume it" ;; esac
echo local > "$Q/-Users-x/$B.jsonl"; run "$N" --restore --all >/dev/null
is  "a session on this Mac is never overwritten" "$(cat "$Q/-Users-x/$B.jsonl")" local

echo "a run that was stopped half way"
mkdir -p "$Q/.restore.old" "$Q/.restore.new"; touch -t "$(/bin/date -v-2H +%Y%m%d%H%M)" "$Q/.restore.old"
run "$N" --restore --all >/dev/null
no  "its staging folder is removed an hour later" test -e "$Q/.restore.old"
yes "a restore still running keeps its own" test -d "$Q/.restore.new"

echo "nothing to work with"
E="$T/empty"; mkdir -p "$E"; mv "$STORE" "$T/aside"
run "$E" --restore --auto >/dev/null
no  "no packs yet: the once-only stamp is not written" test -e "$E/.local/state/system-config/claude-sessions/restored"
mv "$DRIVE" "$T/unmounted"
no  "an absent Drive fails" run "$O" --pack "$A" >/dev/null
no  "and is never created" test -d "$DRIVE"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
