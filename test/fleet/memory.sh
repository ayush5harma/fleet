#!/usr/bin/env bash
#
# fleet memory against a scratch hive, and the shared rule block that tells every
# agent CLI to use it. The store's folder is made unlistable (mode 0311) for the
# reading tests, because Drive folders cannot be listed from agent processes
# today and nothing here may depend on listing one.
#
#   bash test/fleet/memory.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
STORE=""
cleanup() { [ -n "$STORE" ] && chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"; }
trap cleanup EXIT
W="$(cd -P "$W" && pwd)"
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="$W/hive"
unset FLEET_NOW
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
f()   { python3 "$FLEET" "$@"; }
j()   { python3 -c 'import json, sys
d = json.load(sys.stdin)
print(eval(sys.argv[1]))' "$1"; }
K="-tmp-proj"
STORE="$W/hive/memory/$K"

# ---- the folder name Claude Code gives a directory ---------------------------
PYM='import sys; sys.path.insert(0, "'"$REPO"'/scripts/lib")
from fleetlib import cmd_memory as m'
is "a path becomes Claude Code's folder name" "$(python3 -c "$PYM
print(m.project_key('/Users/tester/Github/some-repo/.claude/worktrees/task-49-accounts'))")" "-Users-tester-Github-some-repo--claude-worktrees-task-49-accounts"
is "slashes, dots, spaces and brackets all become hyphens" "$(python3 -c "$PYM
print(m.project_key('/a/My Drive/[01] x.y'))")" "-a-My-Drive--01--x-y"
is "a name that is not a path is used as it is" "$(python3 -c "$PYM
print(m.project_key('-Users-me-proj'))")" "-Users-me-proj"

# ---- a project name cannot leave the store -------------------------------------
# --project was used as a path component, so `../x` wrote outside <hive>/memory.
mkdir -p "$W/hive/memory"
for bad_key in '../escape' '../../escape' 'a/b' '..' '.' 'has space' 'dot.ed' 'semi;colon'; do
  printf 'fact\n' | f memory add --project "$bad_key" --name escape-note --type user --description "must not be written" >/dev/null 2>&1
  is "add --project '$bad_key' is a usage error" "$?" "2"
done
is "nothing was written beside the memory folder" "$(find "$W/hive" -name 'escape-note.md' -o -name 'escape' | wc -l | tr -d ' ')" "0"
f memory index --project '../escape' >/dev/null 2>&1; is "index --project ../escape is a usage error" "$?" "2"
f memory find word --project '../escape' >/dev/null 2>&1; is "find --project ../escape is a usage error" "$?" "2"
f memory check --project '../escape' >/dev/null 2>&1; is "check --project ../escape is a usage error" "$?" "2"
mkdir -p "$W/outside"; ln -s "$W/outside" "$W/hive/memory/-planted"
printf 'fact\n' | f memory add --project -planted --name planted-note --type user --description "must not follow the link" >/dev/null 2>&1
is "a symlink in the store that leaves it is refused (status 1)" "$?" "1"
is "and nothing was written through it" "$(find "$W/outside" -type f | wc -l | tr -d ' ')" "0"
rm -f "$W/hive/memory/-planted"
is "a name with hyphens and digits is still accepted" "$(printf 'fact\n' | f memory add --project -tmp-ok-1 --name ok-note --type user --description "fine as it is" >/dev/null 2>&1; echo $?)" "0"

# ---- the index Claude Code writes uses an em dash, which must parse ------------
K0="-tmp-claude-written"; mkdir -p "$W/hive/memory/$K0"
printf -- '- [slug-one](slug-one.md) \342\200\224 a description after an em dash\n- [slug-two](slug-two.md) \342\200\223 and one after an en dash\n' > "$W/hive/memory/$K0/MEMORY.md"
is "index lines written with a dash parse to the plain description" "$(f memory index --project "$K0" --json | j '[e["description"] for e in d["entries"]]')" "['a description after an em dash', 'and one after an en dash']"

# ---- add ---------------------------------------------------------------------
printf 'On Eider the owner merges PRs once local checks pass.\n\n**Why:** iterating live.\n**How to apply:** skip the review pass; zebra crossing.\n' \
  | f memory add --project "$K" --name feedback-eider-merge --type feedback --description "On Eider the owner wants PRs merged without a review pass or CI wait" >/dev/null
is "add writes the note" "$([ -f "$STORE/feedback-eider-merge.md" ] && echo yes)" "yes"
is "add writes one index line per file" "$(cat "$STORE/MEMORY.md")" "- [feedback-eider-merge](feedback-eider-merge.md) - On Eider the owner wants PRs merged without a review pass or CI wait"
fm="$(sed -n 1,9p "$STORE/feedback-eider-merge.md")"
case "$fm" in "---
name: feedback-eider-merge
description: \"On Eider the owner wants PRs merged without a review pass or CI wait\"
metadata:
  node_type: memory
  type: feedback
  modified: "*"
---") ok "the frontmatter is the one Claude Code's memory uses" ;; *) bad "the frontmatter is the one Claude Code's memory uses: $fm" ;; esac
case "$(tail -3 "$STORE/feedback-eider-merge.md")" in *"zebra crossing"*) ok "the body follows the frontmatter" ;; *) bad "the body follows the frontmatter" ;; esac
f memory check --project "$K" >/dev/null; is "check passes a store made by add" "$?" "0"

before="$(cat "$STORE/MEMORY.md")"
printf 'another body\n' | f memory add --project "$K" --name feedback-eider-merge --type feedback --description "A different description entirely about tea" >/dev/null 2>&1
is "a duplicate name is refused" "$?" "1"
printf 'another body\n' | f memory add --project "$K" --name eider-pr-policy --type feedback --description "On Eider, the owner wants PRs merged without a review pass or a CI wait" >/dev/null 2>&1
is "a near-identical description is refused" "$?" "1"
is "a refusal leaves the index alone" "$(cat "$STORE/MEMORY.md")" "$before"
is "and writes no file" "$([ -f "$STORE/eider-pr-policy.md" ] && echo yes || echo no)" "no"
printf 'x\n' | f memory add --project "$K" --name Bad_Name --type feedback --description "d" >/dev/null 2>&1; is "a name that is not a slug is refused" "$?" "2"
printf 'x\n' | f memory add --project "$K" --name ok-name --type fact --description "d" >/dev/null 2>&1; is "a type outside user, feedback, project, reference is refused" "$?" "2"
printf '' | f memory add --project "$K" --name empty-body --type user --description "d" >/dev/null 2>&1; is "an empty body is refused" "$?" "2"
python3 -c 'print("z " * 4100)' | f memory add --project "$K" --name huge --type user --description "d" >/dev/null 2>&1; is "a transcript-sized body is refused" "$?" "2"

printf 'The home router has a dead DHCPv4 server.\n' | f memory add --project "$K" --name home-network-router --type reference --description "Home LAN layout and the router's dead DHCPv4" >/dev/null
printf 'Prefers terse answers.\n' | f memory add --project "$K" --name user-style --type user --description "How the owner likes answers written" >/dev/null
is "distinct memories are all added" "$(grep -c '^- \[' "$STORE/MEMORY.md")" "3"

# ---- reading never lists the folder --------------------------------------------
chmod 0311 "$STORE"
ls "$STORE" >/dev/null 2>&1 && bad "the store is unlistable for the reading tests" || ok "the store is unlistable for the reading tests"
is "index reads the entries from MEMORY.md" "$(f memory index --project "$K" --json | j '[e["name"] for e in d["entries"]]')" "['feedback-eider-merge', 'home-network-router', 'user-style']"
is "index carries each description" "$(f memory index --project "$K" --json | j 'd["entries"][1]["description"]')" "Home LAN layout and the router's dead DHCPv4"
is "find matches the index line" "$(f memory find router dhcp --project "$K" --json | j '[e["name"] for e in d["entries"]]')" "['home-network-router']"
is "find matches a word that is only in the body, by path from the index" "$(f memory find zebra --project "$K" --json | j '[e["name"] for e in d["entries"]]')" "['feedback-eider-merge']"
is "find gives the file's path and type" "$(f memory find zebra --project "$K" --json | j '(d["entries"][0]["path"] == "'"$STORE"'/feedback-eider-merge.md", d["entries"][0]["type"])')" "(True, 'feedback')"
is "find with no match is empty, not an error" "$(f memory find nonexistentword --project "$K" --json | j 'len(d["entries"])')" "0"
f memory check --project "$K" >/dev/null; is "check works on an unlistable folder" "$?" "0"
printf 'one more\n' | f memory add --project "$K" --name late-addition --type project --description "Added to an unlistable store" >/dev/null; is "add works on an unlistable folder" "$?" "0"
chmod 0700 "$STORE"
is "find ranks by how many words match" "$(f memory find owner answers terse --project "$K" --json | j '[e["name"] for e in d["entries"]][:2]')" "['user-style', 'feedback-eider-merge']"

# ---- check finds format problems ---------------------------------------------------
printf 'no frontmatter at all\n' > "$STORE/broken.md"
printf -- '---\nname: wrong-name\ndescription: "x"\nmetadata:\n  type: opinion\n---\n\nbody\n' > "$STORE/odd.md"
printf '%s\n' "- [broken](broken.md) - a file with no frontmatter" "- [odd](odd.md) - wrong name and type" "- [gone](gone.md) - a file that is missing" "a stray line that is not an entry" >> "$STORE/MEMORY.md"
out="$(f memory check --project "$K")"; rc=$?
is "check fails on a bad store" "$rc" "1"
case "$out" in *"broken.md has no frontmatter"*) ok "check names a file with no frontmatter" ;; *) bad "check names a file with no frontmatter: $out" ;; esac
case "$out" in *"odd.md: frontmatter name is 'wrong-name'"*) ok "check names a mismatched name" ;; *) bad "check names a mismatched name: $out" ;; esac
case "$out" in *"odd.md: metadata.type is 'opinion'"*) ok "check names a bad type" ;; *) bad "check names a bad type: $out" ;; esac
case "$out" in *"gone.md cannot be read"*) ok "check names an indexed file that is missing" ;; *) bad "check names an indexed file that is missing: $out" ;; esac
case "$out" in *"stray line"*) ok "check names a line that is not an index entry" ;; *) bad "check names a line that is not an index entry: $out" ;; esac
is "check --json lists the problems" "$(f memory check --project "$K" --json | j 'len(d["problems"]) >= 5')" "True"

# ---- add is all or nothing -------------------------------------------------------
K2="-tmp-proj2"; S2="$W/hive/memory/$K2"
mkdir -p "$S2/MEMORY.md"
printf 'body\n' | f memory add --project "$K2" --name atomic-one --type user --description "an index that cannot be written" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && ok "add fails when the index cannot be written" || bad "add fails when the index cannot be written"
is "and the note is not left behind without its index line" "$([ -f "$S2/atomic-one.md" ] && echo yes || echo no)" "no"
rmdir "$S2/MEMORY.md"
K3="-tmp-proj3"; S3="$W/hive/memory/$K3"; mkdir -p "$S3"
python3 -c 'print("\n".join("- [m%d](m%d.md) - memory number %d" % (i, i, i) for i in range(200)))' > "$S3/MEMORY.md"
printf 'x\n' | f memory add --project "$K3" --name one-too-many --type user --description "past the load limit" >/dev/null 2>&1; is "a 200-line index is full" "$?" "1"
printf 'x\n' | FLEET_HIVE_DIR="" f memory add --project "$K" --name nohive --type user --description "no hive declared" >/dev/null 2>&1; is "no hive declared is an error" "$?" "1"
f memory >/dev/null 2>&1; is "memory with no subcommand is a usage error" "$?" "2"

# ---- an index that is there but cannot be read ------------------------------------
# A cloud folder can refuse to open a file it has moved off the Mac. Taken for "no
# index", that made add replace every entry with its own line.
K4="-tmp-unreadable"; S4="$W/hive/memory/$K4"; mkdir -p "$S4"
printf -- '- [kept](kept.md) - an entry that must survive\n' > "$S4/MEMORY.md"; cp "$S4/MEMORY.md" "$W/index.before"
chmod 000 "$S4/MEMORY.md"
out="$(printf 'x\n' | f memory add --project "$K4" --name late-note --type user --description "added while the index is away" 2>&1)"; rc=$?
chmod 600 "$S4/MEMORY.md"
is "add stops when the index cannot be read" "$rc" "1"
case "$out" in *"cannot be read"*) ok "and says why" ;; *) bad "and says why ($out)" ;; esac
cmp -s "$S4/MEMORY.md" "$W/index.before" && ok "the index is as it was" || bad "the index is as it was"
[ ! -e "$S4/late-note.md" ] && ok "no note is left without its line" || bad "no note is left without its line"
printf 'x\n' | f memory add --project "$K4" --name late-note --type user --description "added while the index is away" >/dev/null 2>&1
is "once it can be read, the note joins the old entry" "$(grep -c '^- ' "$S4/MEMORY.md")" "2"

# ---- the shared rule block -------------------------------------------------------
RULE="$REPO/agent-rules/fleet-ledger.md"
[ "$(wc -l < "$RULE")" -lt 25 ] && ok "the rule block is under 25 lines" || bad "the rule block is under 25 lines ($(wc -l < "$RULE"))"
for needle in "fleet up" "fleet find" "fleet finding add" "fleet memory find" "fleet memory add" "never transcripts"; do
  grep -q "$needle" "$RULE" && ok "the rule names $needle" || bad "the rule names $needle"
done
grep -q './fleet-ledger.md' "$REPO/agent-rules/default.nix" && ok "default.nix renders the fleet ledger rule" || bad "default.nix does not pass fleet-ledger.md"
OUT="$W/rules"
bash "$REPO/scripts/render-agent-rules.sh" "$REPO/agent-rules/safari-background.md" "$REPO/codex-instructions.md" "$OUT" \
  "$REPO/agent-rules/agent-progress.md" "$REPO/agent-rules/agent-delegation.md" "$REPO/agent-rules/artifact-publication.md" "$RULE"
block() { sed -n '/^<!-- BEGIN fleet-ledger/,/^<!-- END fleet-ledger -->$/p' "$1"; }
for target in claude/fleet-ledger.md codex/AGENTS.md agy/fleet-ledger.md; do
  [ "$(grep -c '^<!-- BEGIN fleet-ledger' "$OUT/$target")" = 1 ] && ok "$target holds one fleet-ledger block" || bad "$target holds one fleet-ledger block"
  block "$OUT/$target" > "$W/got.block"; block "$RULE" > "$W/want.block"
  cmp -s "$W/got.block" "$W/want.block" && ok "$target's block matches the source" || bad "$target's block matches the source"
done
is "agy's copy is always on" "$(head -n 3 "$OUT/agy/fleet-ledger.md" | tr '\n' '|')" "---|trigger: always_on|---|"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
