#!/usr/bin/env bash
# The offline suite for the fleet feature's wiring (sc.fleet.enable), by
# EVALUATING the flake, never switching: both Macs, the switch on and off.
#
#   bash test/fleet-wiring/run-all.sh
#
# summary.nix reads, for each host and each setting of the switch, what the
# wiring installs: the shell aliases, the scripts on PATH, the files rendered
# into ~/.config/system-config/fleet, the launchd agents with their program
# arguments and schedules, the switch's drive jobs and activation steps, the
# SessionEnd export and the model-brain hand-off in the settings merge, the
# Codex agent files, the agy rule and the SC_FLEET line in paths.env. This file
# asserts the "on" half is what the packages' wiring notes asked for and the "off" half is
# what the Mac had before the feature (nothing of it installed), plus that the
# installed `fleet` wrapper names a Python that exists and runs under a PATH
# with no python3 in it. Needs nix and a git checkout; skips (and says so)
# without them. Nothing is built but the wrapper, which is a two-line file.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

if ! command -v nix >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1 || ! git -C "$W" rev-parse --git-dir >/dev/null 2>&1; then
  printf 'SKIP  nix, jq or a git checkout is not available here\n0 passed, 0 failed\n'
  exit 77
fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed "s#@REPO@#$W#" "$W/test/fleet-wiring/summary.nix" > "$T/summary.nix"
if ! nix eval --impure --raw --file "$T/summary.nix" > "$T/s.json" 2> "$T/err"; then
  printf 'FAIL  the flake did not evaluate: %s\n0 passed, 1 failed\n' "$(head -c 400 "$T/err")"
  exit 1
fi
q() { jq -c "$2" "$T/s.json" | sed "s/^null\$/null/"; }   # q <label> <path>
# declared <role>: a host of that role is in the registry. Each half needs one;
# without it (the public tree's stand-in registry has no work Mac) that half
# is skipped and named, and a registry with neither is a failure.
declared() { [ "$(jq -r ".$1 != null" "$T/s.json")" = true ]; }
skip() { printf '  SKIP  %s\n' "$1"; }
declared personal || declared work || bad "the registry declares neither a personal nor a work Mac"
[ "$(jq -r '.personal.on.standIn // false' "$T/s.json")" = true ] && \
  printf '  NOTE  no host of role personal or work: the first host stands in for the personal Mac, with the personal role'"'"'s defaults lent\n'

for host in personal work; do
  if ! declared "$host"; then skip "the $host Mac: the registry declares no host of role $host"; continue; fi
  echo "================ $host: the switch on ================"
  p=".$host.on"
  home="$(jq -r "$p.home" "$T/s.json")"
  is "the home directory is the declared user's" "$home" "/Users/$(jq -r "$p.user" "$T/s.json")"
  regfile="$(jq -r "$p.registryFile" "$T/s.json")"; wrole="$(jq -r "$p.wantRole" "$T/s.json")"
  case "$regfile" in /nix/store/*-mcp-registry.json) ok "the host's folded MCP registry is a store file" ;; *) bad "the host's folded MCP registry is a store file (got '$regfile')" ;; esac
  is "mcp-refresh hands the generator this host's name, its role and that registry" "$(jq -r "$p.aliases[\"mcp-refresh\"]" "$T/s.json")" "generate-mcp-config $(jq -r "$p.name" "$T/s.json") $wrole $regfile"
  is "a generator run handed no registry finds the same file in the home" "$(jq -r "$p.homeRegistry" "$T/s.json")" "$regfile"
  is "and the role is the registry's" "$(jq -r "$p.role" "$T/s.json")" "$wrole"
  is "the switch hands the generator the same three" "$(q . "$p.activationNamesRole")" "true"
  is "claude is the launcher with --login auto"      "$(q . "$p.aliases.claude")"          '"claude-launch --login auto"'
  is "claude-personal names the personal login"      "$(q . "$p.aliases[\"claude-personal\"]")" '"claude-launch --login personal"'
  is "claude-extended names the extended login"      "$(q . "$p.aliases[\"claude-extended\"]")" '"claude-launch --login extended"'
  is "claude-remote maps the personal login in the launcher" "$(q . "$p.aliases[\"claude-remote\"]")" '"claude-launch --login personal --remote"'
  is "no alias sets or exports CLAUDE_CONFIG_DIR for the extended login" \
     "$(jq -r "[$p.aliases.claude, $p.aliases[\"claude-personal\"], $p.aliases[\"claude-extended\"], $p.aliases[\"claude-remote\"]] | map(select(contains(\"CLAUDE_CONFIG_DIR\"))) | length" "$T/s.json")" "0"
  is "the scripts on PATH carry fleet, its hook, the session-end export and the MCP launcher" \
     "$(jq -r "$p.scripts | map(select(. != \".local/bin/agy-profile\")) | join(\",\")" "$T/s.json")" \
     ".local/bin/fleet,.local/bin/fleet-hook,.local/bin/fleet-session-end,.local/bin/mcp-secret-launcher"
  is "all six files are rendered under ~/.config/system-config/fleet, upkeep.json included" "$(jq -r "$p.rendered | length" "$T/s.json")" "6"
  is "four launchd agents" "$(jq -r "$p.agents | join(\",\")" "$T/s.json")" "fleet-inventory,fleet-quota,fleet-rank,fleet-spare"
  is "quota collect, with the program in ~/.local/bin" "$(q . "$p.agentArgs.quota")" "[\"$home/.local/bin/fleet\",\"quota\",\"collect\"]"
  is "quota collect runs at load, every 600 s, throttled to 300" "$(q . "$p.agentSched.quota")" '{"run":true,"start":600,"throttle":300}'
  is "spare run every 600 s, not at load" "$(q . "$p.agentSched.spare")" '{"run":null,"start":600}'
  is "spare run asks for JSON" "$(q . "$p.agentArgs.spare")" "[\"$home/.local/bin/fleet\",\"spare\",\"run\",\"--json\"]"
  is "the inventory and the ranking are scheduled" "$(jq -r "[$p.agentArgs.inventory[1:], $p.agentArgs.rank[1:]] | map(join(\" \")) | join(\",\")" "$T/s.json")" "inventory collect,rank refresh"
  is "the fleet agents' PATH starts with ~/.local/bin (a stale claude-task elsewhere must not win), and still reaches /usr/bin" \
     "$(jq -r "$p.agentPath | split(\":\") | [.[0], (index(\"/usr/bin\") != null)] | map(tostring) | join(\" \")" "$T/s.json")" "$home/.local/bin true"
  is "the hive agent does the links only" "$(q . "$p.agentArgs.hive")" "[\"$home/.local/bin/claude-hive\",\"--links-only\"]"
  is "no agent reads the hive: none of them is claude-hive without --links-only, none runs export or doctor" \
     "$(jq -r "[$p.agentArgs[] | select(. != null) | join(\" \") | select(test(\" (export|doctor)\"))] | length" "$T/s.json")" "0"
  is "the switch queues fleet export + doctor as a drive job" "$(jq -r "$p.driveJobs | index(\"--fleet-durable\") != null" "$T/s.json")" "true"
  is "the inventory is collected during the switch" "$(q . "$p.activation.fleetInventory")" "true"
  is "the settings merge is told the switch is on" "$(q . "$p.activation.settingsFleetArg")" "true"
  is "the settings merge hands model-brain the wrapper by store path" "$(q . "$p.activation.settingsBrainFleet")" "true"
  is "the SessionEnd export is declared" "$(q . "$p.activation.settingsSessionEnd")" "true"
  is "the root activation hands generate-mcp-config the wrapper too" "$(q . "$p.rootActivation")" "true"
  is "paths.env says SC_FLEET=1" "$(q . "$p.pathsEnv")" '["SC_FLEET='"'1'"'"]'

  echo "================ $host: the switch off ================"
  p=".$host.off"
  is "claude is what it was before the feature" "$(q . "$p.aliases.claude")" "\"CLAUDE_CONFIG_DIR=\\\"$home/.claude-personal\\\" claude-launch\""
  is "claude-extended is what it was (env -u, never ~/.claude)" "$(q . "$p.aliases[\"claude-extended\"]")" '"env -u CLAUDE_CONFIG_DIR claude-launch"'
  is "claude-remote is what it was" "$(q . "$p.aliases[\"claude-remote\"]")" "\"CLAUDE_CONFIG_DIR=\\\"$home/.claude-personal\\\" claude-launch --remote\""
  is "there is no claude-personal" "$(q . "$p.aliases[\"claude-personal\"]")" "null"
  is "and no agy alias" "$(q . "$p.aliases.agy")" "[]"
  is "only the MCP launcher is on PATH (the generator needs it either way)" "$(jq -r "$p.scripts | join(\",\")" "$T/s.json")" ".local/bin/mcp-secret-launcher"
  is "nothing is rendered under ~/.config/system-config/fleet" "$(q . "$p.rendered")" "[]"
  is "no fleet agent" "$(q . "$p.agents")" "[]"
  is "the hive agent has no argument" "$(q . "$p.agentArgs.hive")" "[\"$home/.local/bin/claude-hive\"]"
  is "no fleet drive job" "$(jq -r "$p.driveJobs | index(\"--fleet-durable\") == null" "$T/s.json")" "true"
  is "no inventory step, no model-brain hand-off, no SessionEnd export" \
     "$(jq -r "[$p.activation.fleetInventory, $p.activation.settingsBrainFleet, $p.activation.settingsSessionEnd] | any" "$T/s.json")" "false"
  is "the settings merge is told the switch is off (it removes the fleet hooks)" "$(q . "$p.activation.settingsFleetOff")" "true"
  is "no hand-off in the root activation" "$(q . "$p.rootActivation")" "false"
  is "paths.env says SC_FLEET=0" "$(q . "$p.pathsEnv")" '["SC_FLEET='"'0'"'"]'
  is "no agy profile step and no rendered Codex agent step" "$(jq -r "[$p.activation.agyProfiles, $p.activation.codexAgents] | any" "$T/s.json")" "false"
  is "no agy fleet rule" "$(q . "$p.agyRule")" "false"
done

echo "================ the personal Mac only: agy and Codex ================"
if declared personal; then
# The three accounts are the declared personal Mac's own (its host folder); a
# personal Mac that declares none, as the public tree's stand-in, has no alias
# and nothing to prepare, so those pins are skipped (2026-12-04, issue #301).
if [ "$(q . '.personal.on.agyAccounts | length')" != 0 ]; then
is "one agy alias per declared account" "$(q . '.personal.on.aliases.agy')" '["agy-primary","agy-secondary","agy-tertiary"]'
is "an agy alias runs the profile launcher with --" "$(q . '.personal.on.aliases["agy-secondary"]')" '"agy-profile run secondary --"'
is "the agy profiles are prepared at the switch" "$(q . '.personal.on.activation.agyProfiles')" "true"
else skip "the personal Mac's agy aliases and profile step: it declares no agy account"; fi
is "agy-profile is on PATH" "$(jq -r '.personal.on.scripts | index(".local/bin/agy-profile") != null' "$T/s.json")" "true"
is "the agy fleet rule is linked" "$(q . '.personal.on.agyRule')" "true"
is "the Codex agent files are rendered at the switch, not linked from the store" \
   "$(jq -r '[(.personal.on.codexAgentFiles | length), .personal.on.activation.codexAgents] | map(tostring) | join(",")' "$T/s.json")" "0,true"
is "with the switch off the Codex agent files are the repo's, linked" "$(jq -r '.personal.off.codexAgentFiles | length' "$T/s.json")" "3"
else skip "agy and Codex on the personal Mac: the registry declares no host of role personal"; fi
if declared work; then
is "the work Mac has no agy alias, script or profile step" \
   "$(jq -r '[(.work.on.aliases.agy | length), (.work.on.scripts | index(".local/bin/agy-profile") != null), .work.on.activation.agyProfiles, .work.on.agyRule] | map(tostring) | join(",")' "$T/s.json")" "0,false,false,false"
else skip "no agy on the work Mac: the registry declares no host of role work"; fi

echo "================ the installed fleet wrapper ================"
# The wrapper is checked on the personal Mac's evaluation, or the work Mac's
# where the registry declares no personal one.
first=personal; declared personal || first=work
w="$(jq -r ".$first.on.fleetWrapper" "$T/s.json")"
if declared personal && declared work; then
  is "both Macs get the same wrapper" "$w" "$(jq -r '.work.on.fleetWrapper' "$T/s.json")"
else skip "both Macs get the same wrapper: the registry declares only the $first Mac"; fi
case "$w" in /nix/store/*-fleet/bin/fleet) ok "it is a store file named fleet" ;; *) bad "unexpected wrapper path: $w" ;; esac
# Build the derivation of the same expression the modules use (fleet-bin.nix
# over the host's pkgs and the flake's scripts/), taken from the SAME evaluation
# as the linked path, and require it to be the very path the configuration links.
drv="$(jq -r ".$first.on.fleetBin.drv" "$T/s.json")"; built="$(jq -r ".$first.on.fleetBin.out" "$T/s.json")"
nix-store -r "$drv" >/dev/null 2>&1
if [ "$built" = "$w" ] && [ -x "$w" ]; then
  ok "the wrapper builds"
  text="$(cat "$w")"
  is "its first line is /bin/sh" "$(printf '%s\n' "$text" | head -1)" "#!/bin/sh"
  py="$(printf '%s\n' "$text" | sed -n 's/^exec \(\/nix\/store\/[^ ]*python3\) .*/\1/p')"
  fp="$(printf '%s\n' "$text" | sed -n 's/^exec [^ ]* \(\/nix\/store\/[^ ]*\/scripts\/fleet\.py\) "\$@"$/\1/p')"
  [ -n "$py" ] && [ -x "$py" ] && ok "its interpreter is a store path that exists ($py)" || bad "no usable interpreter path in: $text"
  [ -n "$fp" ] && [ -f "$fp" ] && [ -d "$(dirname "$fp")/lib/fleetlib" ] && ok "its script is fleet.py with lib/fleetlib beside it" || bad "no fleet.py with fleetlib beside it in: $text"
  out="$(env -i HOME="$T" PATH=/nonexistent FLEET_STATE_DIR="$T/s" FLEET_CACHE_DIR="$T/c" FLEET_CONFIG_DIR="$T/cfg" "$w" help 2>&1 | head -1)"
  is "it runs under an empty PATH (no python3 anywhere on it)" "$out" "usage: fleet <command> [args...]"
else
  bad "the wrapper did not build to the path the configuration links (built '$built', linked '$w')"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
