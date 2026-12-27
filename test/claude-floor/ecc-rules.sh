#!/usr/bin/env bash
# ECC in claude-dev.nix after 2026-11-30: no `common` rule pack (it loaded in
# every session, 19.9 KB of the roughly 85 KB a session started with), the
# language packs still deployed, a Mac that already has ecc/common loses it on
# the next switch, and the deployed plugin copy holds only what the usage
# keep-list names.
#
# Three layers: the declaration (read from the .nix text), the sync (the very
# rsync flags the module uses, run against a scratch tree that has the old
# folder), and the evaluated result (the plugin copy the flake really builds
# for a Mac with a usage file and one without, when nix is available).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NIX="$W/hosts/common/home/claude-dev.nix"
KEEP="$W/claude-skills-keep.json"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

echo "================ the declaration ================"
packs="$(sed -n 's/^  eccRulePacks = \[\(.*\)\];$/\1/p' "$NIX" | tr -d '"' | xargs)"
is "the deployed rule packs are the four language packs" "$packs" "python swift typescript web"
case " $packs " in *" common "*) bad "common is not deployed" ;; *) ok "common is not deployed" ;; esac

# The precedence text, as the module writes it.
awk '/pkgs.writeText "ecc-precedence.md"/{f=1;next} f&&/^  '"''"';/{exit} f' "$NIX" > "$T/precedence.md"
[ -s "$T/precedence.md" ] && ok "the precedence text was extracted" || bad "the precedence text was extracted"
for stale in 'performance.md' 'agents.md' 'git-workflow.md' 'hooks.md' 'Haiku'; do
  if grep -q "$stale" "$T/precedence.md"; then bad "PRECEDENCE.md no longer cites $stale (a file of the removed pack)"; else ok "PRECEDENCE.md no longer cites $stale"; fi
done
grep -q 'model-routing.md' "$T/precedence.md" && grep -q 'dev-workflow.md' "$T/precedence.md" && ok "it still points at the fleet's own rule files" || bad "it still points at the fleet's own rule files"
for f in model-routing.md dev-workflow.md; do
  [ -f "$W/claude-rules/$f" ] && ok "claude-rules/$f exists, so the pointer resolves" || bad "claude-rules/$f exists"
done
grep -qi 'common pack is not installed' "$T/precedence.md" && ok "it says the common pack is not installed (the packs still say 'extends common/')" || bad "it says the common pack is not installed"

echo
echo "================ the sync reaches a Mac that already has ecc/common ================"
flags="$(grep -o 'rsync}/bin/rsync -rcL --delete --chmod=[^ ]*' "$NIX" | head -1 | sed 's|.*bin/rsync ||')"
is "the module syncs with --delete" "$(case "$flags" in *--delete*) echo yes ;; esac)" "yes"
mkdir -p "$T/src/python" "$T/src/web" "$T/dst/ecc/common" "$T/dst/ecc/python"
echo p > "$T/src/python/coding-style.md"; echo w > "$T/src/web/coding-style.md"; echo "new precedence" > "$T/src/PRECEDENCE.md"
echo old > "$T/dst/ecc/common/performance.md"; echo old > "$T/dst/ecc/common/agents.md"
echo stale > "$T/dst/ecc/python/removed-upstream.md"; echo "old precedence" > "$T/dst/ecc/PRECEDENCE.md"
# shellcheck disable=SC2086
rsync $flags "$T/src/" "$T/dst/ecc/"
[ -e "$T/dst/ecc/common" ] && bad "an existing ecc/common folder is removed" || ok "an existing ecc/common folder is removed"
[ -f "$T/dst/ecc/python/coding-style.md" ] && [ -f "$T/dst/ecc/web/coding-style.md" ] && ok "the language packs are in place" || bad "the language packs are in place"
[ -e "$T/dst/ecc/python/removed-upstream.md" ] && bad "a file a pack no longer has is removed" || ok "a file a pack no longer has is removed"
is "PRECEDENCE.md is replaced" "$(cat "$T/dst/ecc/PRECEDENCE.md")" "new precedence"

echo
echo "================ the keep-list shape the module reads ================"
is "the keep-list parses" "$(jq -e 'type == "object"' "$KEEP" >/dev/null 2>&1; echo $?)" "0"
is "personas of another plugin are written with their prefix, so ECC's same-named agents are not kept" \
   "$(jq -r '[.always.agents[] | select(startswith("agent-skills:"))] | length >= 4' "$KEEP")" "true"

echo
echo "================ the filter is per host: a host with an entry is filtered, one without keeps the pack ================"
# A host WITH a usage file (hosts/<host>/claude-skills-keep.json) deploys its own names plus
# `always` and nothing from another host's entry; a host WITHOUT one deploys
# the whole pack, exactly as before the filter existed. Checked on what the
# flake really builds (the plugin copy named in the evaluated activation
# script), for the committed shared list and for a doctored copy of the tree.
# A usage file is one Mac's measurement and no host in this tree has one, so
# the Macs are a personal and a work one of the test's own
# (test/lib/two-macs.sh), and the personal one gets a usage file.
# shellcheck disable=SC1091
if ! command -v nix >/dev/null 2>&1; then
  echo "  SKIP  nix is not on PATH, so the evaluated plugin copies were not checked"
elif ! { . "$W/test/lib/two-macs.sh" && two_macs "$T/flake" && . "$T/flake/test/lib/hosts.sh"; }; then
  echo "  SKIP  the host registry could not be read, so the evaluated plugin copies were not checked"
else
  PERS="$REG_PERSONAL"; WORK="$REG_WORK"
  ecc_copy() { # ecc_copy <flake ref> <host> -> the ECC plugin copy that host deploys
    local ref="$1" host="$2" user act
    user="$(nix eval --json "$ref#darwinConfigurations.$host.config.home-manager.users" --apply builtins.attrNames 2>/dev/null | jq -r '.[0] // empty')"
    act="$(nix eval --raw "$ref#darwinConfigurations.$host.config.home-manager.users.$user.home.activation.fwcSkillsCrossCli.data" 2>>"$T/eval.err")"
    printf '%s' "$act" | grep -o '/nix/store/[a-z0-9]*-ecc-plugin' | head -1
  }
  names() { ls "$1/$2" 2>/dev/null | sed 's/\.md$//' | sort | tr '\n' ' '; }
  count() { ls "$1/$2" 2>/dev/null | wc -l | tr -d ' '; }

  S="$T/flake"; mkdir -p "$S/hosts/$PERS"
  printf '%s\n' '{"skills": {"tdd-workflow": 3}, "agents": {"ecc:code-reviewer": 2}, "slash": {"ecc:plan": 1}}' > "$S/hosts/$PERS/claude-skills-keep.json"
  pers="$(ecc_copy "path:$S" "$PERS")"; work="$(ecc_copy "path:$S" "$WORK")"
  if [ -z "$pers" ] || [ ! -d "$pers" ] || [ -z "$work" ] || [ ! -d "$work" ]; then
    bad "both hosts' evaluated ECC plugin copies were found ($(head -c 200 "$T/eval.err"))"
  else
    ok "both hosts' evaluated ECC plugin copies were found"
    OWN="$S/hosts/$PERS/claude-skills-keep.json"
    is "the personal Mac has a usage file in its host folder and the work host has none" \
       "$([ -f "$OWN" ] && echo true || echo false),$([ -f "$S/hosts/$WORK/claude-skills-keep.json" ] && echo true || echo false)" "true,false"
    is "and the shared list names no host" "$(jq -r 'has("hosts")' "$KEEP")" "false"
    # The personal Mac: only its own entry's names plus `always` (bare or ecc:), nothing else.
    jq -r -s '[(.[0] | (.skills, .slash) | keys[]), .[1].always.skills[], .[1].always.slash[]] | map(select(startswith("ecc:") or (contains(":") | not)) | sub("^ecc:"; "")) | unique[]' "$OWN" "$KEEP" > "$T/keep-skills"
    jq -r -s '[(.[0].agents | keys[]), .[1].always.agents[]] | map(select(startswith("ecc:") or (contains(":") | not)) | sub("^ecc:"; "")) | unique[]' "$OWN" "$KEEP" > "$T/keep-agents"
    leaked=""
    for d in skills commands agents; do
      for e in "$pers/$d"/*; do
        [ -e "$e" ] || continue
        n="$(basename "$e" .md)"; list="$T/keep-skills"; [ "$d" = agents ] && list="$T/keep-agents"
        grep -qxF "$n" "$list" || leaked="$leaked $d/$n"
      done
    done
    is "the personal Mac: nothing in its ECC copy is off its keep-list" "${leaked:-none}" "none"
    ctotal=$(( $(count "$pers" skills) + $(count "$pers" commands) + $(count "$pers" agents) ))
    if [ "$ctotal" -lt 40 ]; then ok "the personal Mac: its copy is filtered ($ctotal entries)"; else bad "the personal Mac: its copy is filtered ($ctotal entries)"; fi
    # The work host: no entry, so the whole pack.
    if [ "$(count "$work" skills)" -ge 300 ] && [ "$(count "$work" commands)" -ge 90 ] && [ "$(count "$work" agents)" -ge 60 ]; then
      ok "$WORK (no entry): its copy keeps the whole pack ($(count "$work" skills) skills, $(count "$work" commands) commands, $(count "$work" agents) agents)"
    else bad "$WORK (no entry): its copy keeps the whole pack ($(count "$work" skills) skills, $(count "$work" commands) commands, $(count "$work" agents) agents)"; fi
    [ -d "$work/skills/python-patterns" ] && [ ! -e "$pers/skills/python-patterns" ] \
      && ok "a skill the work host has, the personal Mac has not (python-patterns)" || bad "python-patterns differs between the hosts"
    for part in rules/python .claude-plugin/plugin.json; do
      [ -e "$pers/$part" ] && [ -e "$work/$part" ] && ok "both copies still carry $part" || bad "both copies still carry $part"
    done
  fi

  # A doctored copy of the tree with a usage file for BOTH hosts, each naming one
  # different ECC skill: each host gets its own and never the other's. And a
  # copy with an entry for the work host only: the personal Mac, now without one, keeps
  # the whole pack.
  R="$T/repo"; two_macs "$R"; mkdir -p "$R/hosts/$PERS" "$R/hosts/$WORK"
  printf '%s\n' '{"skills": {"tdd-workflow": 1}, "agents": {}, "slash": {}}' > "$R/hosts/$PERS/claude-skills-keep.json"
  printf '%s\n' '{"skills": {"python-patterns": 1}, "agents": {"ecc:code-reviewer": 1}, "slash": {}}' > "$R/hosts/$WORK/claude-skills-keep.json"
  jq '.always = {"skills": [], "agents": [], "slash": []}' "$KEEP" > "$R/claude-skills-keep.json"
  pers2="$(ecc_copy "path:$R" "$PERS")"; work2="$(ecc_copy "path:$R" "$WORK")"
  if [ -z "$pers2" ] || [ ! -d "$pers2" ] || [ -z "$work2" ] || [ ! -d "$work2" ]; then
    bad "the doctored tree evaluates for both hosts ($(head -c 200 "$T/eval.err"))"
  else
    ok "the doctored tree evaluates for both hosts"
    is "two entries, the personal Mac: only its own skill" "$(names "$pers2" skills)" "tdd-workflow "
    is "two entries, the personal Mac: none of the work host's agents" "$(count "$pers2" agents)" "0"
    is "two entries, work host: only its own skill" "$(names "$work2" skills)" "python-patterns "
    is "two entries, work host: only its own agent" "$(names "$work2" agents)" "code-reviewer "
    # `always` still applies to a host with an entry.
    jq '.always.skills = ["ecc:tdd-workflow"]' "$R/claude-skills-keep.json" > "$R/k.tmp" && mv "$R/k.tmp" "$R/claude-skills-keep.json"
    pers3="$(ecc_copy "path:$R" "$PERS")"
    is "a name in always is kept for a host with an entry" "$(names "$pers3" skills)" "tdd-workflow "
    rm -f "$R/hosts/$PERS/claude-skills-keep.json"
    pers4="$(ecc_copy "path:$R" "$PERS")"
    if [ -n "$pers4" ] && [ "$(count "$pers4" skills)" -ge 300 ] && [ "$(count "$pers4" agents)" -ge 60 ]; then
      ok "an entry for the work host only: the personal Mac, with none, keeps the whole pack"
    else bad "an entry for the work host only: the personal Mac keeps the whole pack"; fi
  fi
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
