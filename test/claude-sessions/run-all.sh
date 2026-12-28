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
mkdir -p "$DRIVE"; declare_paths() { printf "SC_ARCHIVE_DIR='%s'\nSC_CLAUDE_ARCHIVE_MODE='%s'\n" "$DRIVE" "${1:-full}" > "$T/paths.env"; }
declare_paths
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

# The cases below each take a Drive and a Mac of their own.
world() {
  DRIVE="$T/$1/My Drive/Conversations"; STORE="$DRIVE/Resumable Sessions"; mkdir -p "$DRIVE"; declare_paths
  H="$T/$1/mac"; HP="$H/.claude/projects"; HS="$H/.local/state/system-config/claude-sessions"
  mkdir -p "$HP/-Users-x-repo/$A/subagents" "$H/.claude"
  printf '{"type":"user","cwd":"/Users/x/repo"}\n{"customTitle":"Secret Title"}\n' > "$HP/-Users-x-repo/$A.jsonl"
  echo '{"sub":1}' > "$HP/-Users-x-repo/$A/subagents/agent-1.jsonl"
}
session() { mkdir -p "$HP/-Users-x"; printf '{"type":"user","cwd":"/Users/x","n":"%s"}\n' "$1" > "$HP/-Users-x/$1.jsonl"; }
the_pack() { find "$STORE" -name "*__$1.tar.gz" | head -n 1; }
in_pack() { /usr/bin/tar -xzOf "$(the_pack "$1")" "./-Users-x-repo/$1.jsonl" | grep -q "$2"; }
jsonls() { find "$1" -name '*.jsonl' 2>/dev/null | wc -l | tr -d ' '; }
new_mac() { N="$T/$1/new"; Q="$N/.claude/projects"; NS="$N/.local/state/system-config/claude-sessions"; mkdir -p "$N/.claude"; }

echo "a file tar cannot read"
world unreadable; run "$H" --pack >/dev/null; before="$(cksum < "$(the_pack "$A")")"
echo '{"later":1}' >> "$HP/-Users-x-repo/$A.jsonl"; chmod 000 "$HP/-Users-x-repo/$A/subagents/agent-1.jsonl"
out="$(run "$H" --pack)"; rc=$?
chmod 600 "$HP/-Users-x-repo/$A/subagents/agent-1.jsonl"
no  "the pack fails" test "$rc" -eq 0
is  "the older complete pack is kept" "$(cksum < "$(the_pack "$A")")" "$before"
is  "and is the only one" "$(packs)" 1
is  "the session counts as not packed" "$(run "$H" --count)" 1
case "$out" in *"$A"*) ok "the failure names the session" ;; *) bad "the failure names the session" ;; esac
case "$out" in *-Users-x*|*Secret*) bad "no path or title is printed ($out)" ;; *) ok "no path or title is printed" ;; esac

echo "a pack that is gone from Drive"
world gone; run "$H" --pack >/dev/null
rm "$(the_pack "$A")"
is  "it counts as not packed" "$(run "$H" --count)" 1
run "$H" --pack >/dev/null
is  "and is packed again" "$(packs) $(run "$H" --count)" "1 0"
: > "$(the_pack "$A")"
is  "an empty one counts too" "$(run "$H" --count)" 1
run "$H" --pack >/dev/null
printf '%s\t1\t1\t%s\n' "$A" "$(basename "$(the_pack "$A")")" >> "$HS/packed.tsv"
is  "only the last ledger row of a session counts" "$(run "$H" --count)" 1
mv "$DRIVE" "$T/gone/away"
no  "--count fails when Drive is not there" run "$H" --count >/dev/null
is  "but a Mac with no session needs none" "$(run "$T/gone/bare" --count)" 0

echo "two packs of one session at once"
world overlap
# The first run stops once its archive is made, before it goes to Drive, with
# the transcript it read before the session grew.
cat > "$T/slow.sh" <<SLOW
grep() { if [ "\$1" = -qxF ]; then : > "$T/reached"; local i=0; while [ ! -e "$T/go" ] && [ \$i -lt 300 ]; do sleep 0.1; i=\$((i+1)); done; fi; command grep "\$@"; }
SLOW
BASH_ENV="$T/slow.sh" run "$H" --pack >/dev/null & first=$!
i=0; while [ ! -e "$T/reached" ] && [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done
yes "the first run is held" test -e "$T/reached"
echo '{"later":1}' >> "$HP/-Users-x-repo/$A.jsonl"
run "$H" --pack "$A" >/dev/null & second=$!
sleep 2; : > "$T/go"; wait "$first" "$second"
yes "Drive holds the newer transcript" in_pack "$A" later
is  "in one pack" "$(packs)" 1
is  "and nothing is waiting" "$(run "$H" --count)" 0

echo "a damaged pack"
world damaged; session "$B"; run "$H" --pack >/dev/null
cp "$(the_pack "$B")" "$T/damaged/good"; echo junk > "$(the_pack "$B")"
new_mac damaged; session_here="$Q/-Users-x-here"; mkdir -p "$session_here"
out="$(run "$N" --restore --auto)"; rc=$?
no  "the run fails" test "$rc" -eq 0
yes "the good session came back" test -s "$Q/-Users-x-repo/$A.jsonl"
case "$out" in *"$B"*damaged*) ok "the damaged one is named" ;; *) bad "the damaged one is named ($out)" ;; esac
case "$out" in *Secret*) bad "no title is printed" ;; *) ok "no title is printed" ;; esac
rm -rf "$Q/-Users-x-repo/$A.jsonl" "$Q/-Users-x-repo/$A"
# One this Mac makes, packs and deletes while the damaged one is still there.
D=44444444-dddd-4ddd-8ddd-444444444444
echo '{"cwd":"/Users/x"}' > "$session_here/$D.jsonl"; run "$N" --pack >/dev/null; rm "$session_here/$D.jsonl"
run "$N" --restore --auto >/dev/null
no  "a restored session the user deleted stays deleted" test -e "$Q/-Users-x-repo/$A.jsonl"
no  "so does one made and deleted here" test -e "$session_here/$D.jsonl"
cp "$T/damaged/good" "$(the_pack "$B")"
yes "the repaired pack is restored by a later switch" run "$N" --restore --auto >/dev/null
yes "with its transcript" test -s "$Q/-Users-x/$B.jsonl"
yes "and then the once-only mark is set" test -e "$NS/restored"

echo "a session that was already here"
world already; run "$H" --pack >/dev/null; session "$B"; run "$H" --pack >/dev/null
echo junk > "$(the_pack "$B")"; new_mac already
mkdir -p "$Q/-Users-x-repo"; cp "$HP/-Users-x-repo/$A.jsonl" "$Q/-Users-x-repo/"
run "$N" --restore --auto >/dev/null; rm "$Q/-Users-x-repo/$A.jsonl"; run "$N" --restore --auto >/dev/null
no  "deleted afterwards, it is not brought back" test -e "$Q/-Users-x-repo/$A.jsonl"

echo "a host that does not keep full transcripts"
world mode
for m in artifacts-only ''; do
  if [ -n "$m" ]; then declare_paths "$m"; else printf "SC_ARCHIVE_DIR='%s'\n" "$DRIVE" > "$T/paths.env"; fi
  out="$(run "$H" --pack)"; rc=$?
  no  "--pack refuses (mode '${m:-undeclared}')" test "$rc" -eq 0
  is  "and writes nothing" "$(packs)" 0
  case "$out" in *sc.claude.archiveMode*) ok "saying why" ;; *) bad "saying why ($out)" ;; esac
done

echo "words that are not ASCII"
world words; session "$B"; run "$H" --pack >/dev/null; new_mac words
for w in 'привет' 'é' '***' ' ' '.' '.-'; do
  no  "--restore '$w' finds nothing" run "$N" --restore "$w" >/dev/null
  is  "--list '$w' lists nothing" "$(run "$N" --list "$w")" ""
done
is  "and nothing was restored" "$(jsonls "$Q")" 0

echo "a side folder that is already there"
world side; run "$H" --pack >/dev/null; new_mac side
mkdir -p "$Q/-Users-x-repo/$A/subagents" "$Q/-Users-x-repo/$A/tool-results"
echo mine > "$Q/-Users-x-repo/$A/tool-results/local"
run "$N" --restore "$A" >/dev/null
yes "the packed subagent is put into it" cmp -s "$HP/-Users-x-repo/$A/subagents/agent-1.jsonl" "$Q/-Users-x-repo/$A/subagents/agent-1.jsonl"
is  "what was there stays" "$(cat "$Q/-Users-x-repo/$A/tool-results/local")" mine
no  "nothing is left beside it" test -e "$Q/-Users-x-repo/$A.new"

echo "the log"
world log; mkdir -p "$H/.cache/system-config"; : > "$H/.cache/system-config/claude-sessions.log"; chmod 644 "$H/.cache/system-config/claude-sessions.log"
run "$H" --pack >/dev/null
is  "only its owner reads it" "$(/usr/bin/stat -f %Lp "$H/.cache/system-config/claude-sessions.log")" 600
run "$T/log/other" --help >/dev/null
no  "--help writes no log" test -e "$T/log/other/.cache/system-config/claude-sessions.log"

echo "the guides say what it needs"
yes "bootstrap's closing list" grep -q 'archiveMode = \\"full\\"' "$W/scripts/bootstrap.sh"
yes "the page's command table" grep -q '<code>claude-sessions</code>.*sc.claude.archiveMode = "full"' "$W/docs/index.html"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
