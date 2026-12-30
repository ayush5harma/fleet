#!/usr/bin/env bash
# What makes a real host's jobs start under their own names, by EVALUATING the
# flake (never building or switching): the daemons' programs, and the steps
# that put the launchers there before anything loads. Needs nix and jq; skips
# (and says so) without them.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
if ! command -v nix >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  printf 'SKIP  nix or jq is not available here\n0 passed, 0 failed\n'; exit 77
fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# shellcheck source=test/lib/hosts.sh
. "$W/test/lib/hosts.sh" || { echo "SKIP the host registry cannot be read here"; exit 77; }

# Every toggle that brings a daemon, on, and one daemon of a host's own whose
# name and command line both need care.
cat >"$T/wiring.nix" <<'NIX'
let
  flake = builtins.getFlake (builtins.getEnv "FLAKE");
  host = builtins.getEnv "HOST";
  c = (flake.darwinConfigurations.${host}.extendModules {
    modules = [ ({ lib, ... }: {
      sc.features = lib.genAttrs [ "nixGc" "tailscale" "claudeCode" "claudeSudoSession" "networkTuning" ] (_: lib.mkForce true);
      launchd.daemons."c++-index".command = "/bin/echo two words";
    }) ];
  }).config;
  h = c.home-manager.users.${c.system.primaryUser};
in {
  daemons = builtins.mapAttrs (_: d: { args = d.serviceConfig.ProgramArguments; inherit (d) command; }) c.launchd.daemons;
  pre = c.system.activationScripts.preActivation.text;
  launchd = c.system.activationScripts.launchd.text;
  install = h.home.activation.launchdLaunchers;
  prune = h.home.activation.launchdLaunchersPrune;
  build = h.home.extraBuilderCommands;
  jobNames = map (import (flake + "/helpers/launchd-job-name.nix") flake.inputs.nixpkgs.lib)
    [ "ok_1.2-z" "c++-index" "My Job" ".hidden" "-x" "naïve" "" ];
}
NIX
if ! FLAKE="git+file://$W" HOST="$REG_ANY" nix eval --impure --json --file "$T/wiring.nix" >"$T/w.json" 2>"$T/err"; then
  printf 'FAIL  the flake did not evaluate: %s\n0 passed, 1 failed\n' "$(grep -E 'error' "$T/err" | tail -3)"
  exit 1
fi
q() { jq -r "$1" "$T/w.json"; }
dir="/Library/Application Support/system-config/launchd-jobs"

echo "================ the root daemons"
for job in activate-system nix-housekeeping nix-lowdisk-gc claude-sudo-expire tailscaled; do
  is "$job starts through a launcher of its name" "$(q ".daemons[\"$job\"].args[0]")" "$dir/$job"
  is "$job: then exactly its own command" "$(q ".daemons[\"$job\"] | .args[1:] == [.command]")" "true"
done
is "a command line with arguments keeps a shell to read it, behind the launcher" \
   "$(q '.daemons["c++-index"].args | @json')" "[\"$dir/c---index\",\"/bin/sh\",\"-c\",\"exec /bin/echo two words\"]"
is "no daemon starts as a shell" "$(q '[.daemons[].args[0] | select(. == "/bin/sh")] | length')" "0"
is "the sysctl daemon still names its own program" "$(q '.daemons["sysctl-net-tuning"].args[0]')" "/usr/sbin/sysctl"
# Every daemon this host starts by a command, whatever else its registry adds.
names="$(q '[.daemons | to_entries[] | select(.value.command != "") | .key | gsub("[^A-Za-z0-9._-]"; "-")] | join(" ")')"
case " $names " in *" activate-system "*) case " $names " in *" c---index "*) ok "the launcher names are the daemons', in the installer's alphabet" ;;
  *) bad "the host's own daemon has no launcher name: $names" ;; esac ;;
  *) bad "unexpected launcher names: $names" ;; esac
line="$(q .pre | grep 'launchd-launchers.sh install')"
case "$line" in *"--dir '$dir'"*"--owner root:wheel $names"*) ok "preActivation installs root's launchers, one per daemon" ;;
  *) bad "no such install step in preActivation: '$line'" ;; esac
is "the launchd step ends by removing the unused ones" \
   "$(q .launchd | grep -v '^[[:space:]]*$' | tail -n 1 | grep -c "launchd-launchers.sh prune --dir '$dir' --plists /Library/LaunchDaemons $names ")" "1"
is "and nix-darwin's loading comes before that" \
   "$(q .launchd | grep -nE 'launchctl load|launchd-launchers.sh prune' | tail -n 1 | grep -c prune)" "1"

echo "================ the agents"
is "launchers go in before home-manager loads the agents" "$(q '.install.before | join(",")')" "setupLaunchAgents"
is "and unused ones go after it" "$(q '.prune.after | join(",")')" "setupLaunchAgents"
case "$(q .build)" in *'ln -s'*'/LaunchAgents'*'launchd-render.py'*) ok "the plists are rewritten after home-manager links them" ;;
  *) bad "the rewrite does not follow home-manager's link" ;; esac

case "$(q '.prune.data')" in *"--plists "*"/Library/LaunchAgents "*) ok "the cleanup looks at the agents still installed" ;;
  *) bad "the agents' cleanup is not given ~/Library/LaunchAgents" ;; esac

echo "================ a job's launcher name"
is "a name is kept where the installer takes it, and mapped where it does not" \
   "$(q '.jobNames | join(" ")')" "ok_1.2-z c---index My-Job job-.hidden job--x na--ve job-"
mapped=(); while IFS= read -r n; do mapped+=("$n"); done < <(q '.jobNames[]')
out="$(/bin/bash "$W/scripts/launchd-launchers.sh" install --dir "$T/jobs" --launcher "$W/helpers/launchd-job.sh" "${mapped[@]}" 2>&1)"
is "the installer takes every mapped name" "$? $out" "0 "

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
