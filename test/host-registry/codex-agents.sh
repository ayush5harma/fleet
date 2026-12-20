#!/usr/bin/env bash
# The `codexAgents` activation step of hosts/common/home/codex.nix. Home Manager
# runs an activation entry under `set -e`, and the step's comment says nothing in
# it fails the switch, so a failing mkdir, mktemp, mv or chmod must skip that file
# (or the folder) and let the switch go on. The test evaluates the step's shell
# text from the flake, points it at a scratch home, runs it under `set -eu` with a
# stub for the one tool that fails, and asserts it ran to its end. Both Macs must
# still evaluate. Pure evaluation plus a shell run; no build, no switch.
set -u
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# run-all.sh and CI narrow PATH; nix lives in its own profile.
PATH="$PATH:/nix/var/nix/profiles/default/bin"
command -v nix >/dev/null 2>&1 || { echo "SKIP nix is not installed here"; echo "all passed"; exit 77; }
registry_names

echo "== both Macs evaluate"
for host in $REG_HOSTS; do
  if out=$(nix eval --raw "git+file://$W#darwinConfigurations.\"$host\".system.drvPath" 2>&1 | tail -n 1) && [ "${out%.drv}" != "$out" ]; then
    pass "$host evaluates"
  else fail "$host does not evaluate: $out"; fi
done

echo "== the step's text, with the Codex CLI and the fleet feature on"
if ! nix eval --impure --raw --expr "
  let flake = builtins.getFlake \"git+file://$W\";
      cfg = flake.darwinConfigurations.\"$REG_ANY\".extendModules { modules = [ ({ lib, ... }: { sc.fleet.enable = lib.mkForce true; sc.features.codexCli = lib.mkForce true; }) ]; };
  in cfg.config.home-manager.users.\"$REG_USER\".home.activation.codexAgents.data" > "$T/step.sh" 2> "$T/err"; then
  fail "cannot evaluate the codexAgents step: $(head -c 300 "$T/err")"; finish
fi
REAL_HOME=$(sed -n 's/^  _agents="\(.*\)\/\.codex\/agents"$/\1/p' "$T/step.sh")
[ -n "$REAL_HOME" ] && pass "the step names its agents folder" || { fail "cannot find the agents folder in the step"; finish; }
# Never run against the owner's home: every mention of it is rewritten to the scratch one.
sed "s#$REAL_HOME#$T/home#g" "$T/step.sh" > "$T/run.sh"
grep -qF "$REAL_HOME" "$T/run.sh" && fail "the runnable copy still names the real home" || pass "the runnable copy names only the scratch home"

# run <stub-dir>: the step under set -eu in a fresh scratch home; prints REACHED_END when it got there.
run() {
  rm -rf "${T:?}/home"; mkdir -p "$T/home"
  HOME="$T/home" PATH="$1:$PATH" perl -e 'alarm 120; exec @ARGV' /bin/bash -c 'set -eu; . "$1"; echo REACHED_END' _ "$T/run.sh" > "$T/out" 2> "$T/serr"
  echo $? > "$T/rc"
}
# stub <tool> <glob of the arguments it fails on>: the real tool, except for matching arguments.
stub() {
  mkdir -p "$T/stub"
  printf '#!/bin/sh\ncase "$*" in %s) exit 1 ;; esac\nexec %s "$@"\n' "$2" "$(command -v "$1")" > "$T/stub/$1"
  chmod +x "$T/stub/$1"
}
AGENTS="$T/home/.codex/agents"
have() { [ -f "$AGENTS/$1" ] && echo yes || echo no; }

echo "== nothing failing: the three files are written"
rm -rf "$T/stub"; mkdir -p "$T/stub"
run "$T/stub"
expect "the step runs to its end" "$(cat "$T/out")" "REACHED_END"
expect "all three agent files exist" "$(have fleet-explorer.toml)$(have fleet-implementer.toml)$(have fleet-reviewer.toml)" "yesyesyes"
expect "with mode 644" "$(/usr/bin/stat -f %Lp "$AGENTS/fleet-explorer.toml")" "644"

echo "== mkdir fails: no file is written and the switch goes on"
rm -rf "$T/stub"; stub mkdir '*'
run "$T/stub"
expect "the step runs to its end" "$(cat "$T/out")" "REACHED_END"
expect "and exits 0" "$(cat "$T/rc")" "0"
expect "it says why" "$(cat "$T/serr")" "could not create"

echo "== mktemp fails for one file: that file is skipped, the others are written"
rm -rf "$T/stub"; stub mktemp '*fleet-explorer*'
run "$T/stub"
expect "the step runs to its end" "$(cat "$T/out")" "REACHED_END"
expect "the explorer is skipped, the other two written" "$(have fleet-explorer.toml)$(have fleet-implementer.toml)$(have fleet-reviewer.toml)" "noyesyes"
expect "it says which file" "$(cat "$T/serr")" "could not make a temporary file for fleet-explorer.toml"

echo "== mv fails for one file: that file is skipped, its temporary file is removed"
rm -rf "$T/stub"; stub mv '*fleet-explorer*'
run "$T/stub"
expect "the step runs to its end" "$(cat "$T/out")" "REACHED_END"
expect "the explorer is skipped, the other two written" "$(have fleet-explorer.toml)$(have fleet-implementer.toml)$(have fleet-reviewer.toml)" "noyesyes"
expect "no temporary file is left behind" "$(find "$AGENTS" -name '.fleet-*' | wc -l | tr -d ' ')" "0"
expect "it says which file" "$(cat "$T/serr")" "could not write fleet-explorer.toml"

echo "== chmod fails: the files are in place and the switch goes on"
rm -rf "$T/stub"; stub chmod '*'
run "$T/stub"
expect "the step runs to its end" "$(cat "$T/out")" "REACHED_END"
expect "all three agent files exist" "$(have fleet-explorer.toml)$(have fleet-implementer.toml)$(have fleet-reviewer.toml)" "yesyesyes"
expect "it says so" "$(cat "$T/serr")" "could not set the mode of"

finish
