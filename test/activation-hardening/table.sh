#!/usr/bin/env bash
# The step table (scripts/lib/activation-steps.tsv) and every Nix file under
# hosts/ name the same steps. A name the table does not classify already
# fails evaluation (hosts/common/activation-steps.nix); this suite catches
# the rest: a classified step nobody runs (a stale row), an act_run written
# by hand instead of through the helper (which evaluation cannot see), a
# required step outside preActivation, and a `|| true` riding on a call. The
# render checks need `nix eval` of this host and are skipped (not failed)
# where that is unavailable or SKIP_NIX_EVAL=1.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TABLE="$W/scripts/lib/activation-steps.tsv"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# Every Nix file under hosts/ and private/ (a host layer's own modules run steps too), tracked or not yet, so a new module counts.
NIX_FILES=()
while IFS= read -r f; do NIX_FILES+=("$W/$f"); done < <(cd "$W" && git ls-files --cached --others --exclude-standard 'hosts/*.nix' 'hosts/**/*.nix' 'private/*.nix' 'private/**/*.nix' | sort -u)
code() { grep -hv '^[[:space:]]*#' "${NIX_FILES[@]}"; }

# name<TAB>class lists, comments and blanks dropped.
rows="$(grep -v '^#' "$TABLE" | grep -v '^[[:space:]]*$' | cut -f1,2)"
names_of() { printf '%s\n' "$rows" | grep -E "	($1)$" | cut -f1 | sort; }
used_by() { code | grep -oE "$1 \"[a-z0-9-]+\"" | sed 's/.* "\(.*\)"/\1/' | sort -u; }
used="$( { used_by 'actRun'; used_by 'actRunRequired'; } | sort -u)"

echo "================ 1. the table is well formed ================================"
is "every row has a known class"  "$(printf '%s\n' "$rows" | cut -f2 | grep -cvE '^(required|essential|optional)$')" "0"
is "names are unique"             "$(printf '%s\n' "$rows" | cut -f1 | sort | uniq -d | wc -l | tr -d ' ')" "0"
is "names are [a-z0-9-] only"     "$(printf '%s\n' "$rows" | cut -f1 | grep -cvE '^[a-z0-9-]+$')" "0"
is "every row has exactly a hint after the class" \
   "$(grep -v '^#' "$TABLE" | grep -v '^[[:space:]]*$' | awk -F'\t' 'NF != 3 || $3 == ""' | wc -l | tr -d ' ')" "0"

echo "================ 2. the Nix files and the table agree ======================="
is "found the activation files" "$(printf '%s\n' "${NIX_FILES[@]}" | grep -c 'activation.nix$')" "2"
is "every act_run names a row" \
   "$(comm -23 <(printf '%s\n' "$used") <(printf '%s\n' "$rows" | cut -f1 | sort) | tr '\n' ' ')" ""
is "every row is used" \
   "$(comm -13 <(printf '%s\n' "$used") <(printf '%s\n' "$rows" | cut -f1 | sort) | tr '\n' ' ')" ""
is "required steps go through actRunRequired, nothing else does" \
   "$(used_by 'actRunRequired' | tr '\n' ' ')" "$(names_of required | tr '\n' ' ')"
is "no act_run is written by hand in a Nix file" \
   "$(code | grep -cE '(^|[^_])act_run [a-z]')" "0"

echo "================ 3. the guard is the runner's, not a sprinkled || true ======"
is "no act_run line ends in || true" \
   "$(code | grep -E 'actRun(Required)? "' | grep -c '|| true')" "0"
is "the MCP config call is guarded" \
   "$(code | grep -c 'actRun "mcp-config".*generate-mcp-config.sh')" "1"
is "no bare generate-mcp-config.sh call" \
   "$(code | grep 'bash .*generate-mcp-config.sh' | grep -vc 'actRun')" "0"
is "the root block no longer names the user's stamp paths" \
   "$(grep -v '^[[:space:]]*#' "$W/hosts/common/activation.nix" | grep -cE '\.cache/system-config/(fda-prompted|nix-conf\.sha)')" "0"

echo "================ 4. the rendered scripts (this host) ========================"
host="$(scutil --get LocalHostName 2>/dev/null || hostname -s)"
attr=".#darwinConfigurations.\"$host\".config"
NIX_SUB=ev   # built, as test/archive-backfill/activation-gate.sh explains
render() { (cd "$W" && nix "${NIX_SUB}al" --raw "$attr.$1" "${@:2}" 2>/dev/null); }
if [ "${SKIP_NIX_EVAL:-0}" = 1 ] || ! command -v nix >/dev/null 2>&1; then
  printf '  SKIP  nix eval unavailable or SKIP_NIX_EVAL=1\n'
elif ! post="$(render system.activationScripts.postActivation.text)"; then
  printf '  SKIP  could not evaluate %s here\n' "$host"
else
  pre="$(render system.activationScripts.preActivation.text)"
  hm="$(render home-manager.users --apply 'u: builtins.concatStringsSep "\n" (builtins.concatMap (x: map (e: e.data) (builtins.attrValues x.home.activation)) (builtins.attrValues u))')"
  steps() { printf '%s\n' "$1" | grep -oE 'act_run [a-z0-9-]+' | cut -d' ' -f2 | sort -u; }
  case "$post" in *"act_run mcp-config"*) ok "the rendered root block runs mcp-config through act_run" ;; *) bad "no act_run mcp-config in the rendered root block" ;; esac
  is "preActivation runs exactly the required steps" \
     "$(steps "$pre" | tr '\n' ' ')" "$(names_of required | tr '\n' ' ')"
  is "no required step after preActivation" \
     "$(comm -12 <(steps "$post$hm") <(names_of required) | tr '\n' ' ')" ""
  is "the state dir is prepared before act_root_env reads it" \
     "$(printf '%s\n' "$pre" | grep -nE 'act_root_env|/var/db/system-config:0700' | head -n 1 | grep -c '0700')" "1"
  is "the rendered root block writes no stamp under the user's cache" \
     "$(printf '%s\n' "$post" | grep -cE '\.cache/system-config/(fda-prompted|nix-conf\.sha)')" "0"
  is "act_root_begin comes before the first act_run" \
     "$(printf '%s\n' "$post" | grep -nE 'act_root_begin|act_run ' | head -n 1 | grep -c act_root_begin)" "1"
  # 2026-12-01: with --no-update the user activation runs tools-update, so the
  # root clean-up of uv's tool directory has to be ahead of it (at 1100 it ran
  # a minute after the reinstall it was meant to unblock had failed).
  is "uv-tools-reclaim runs before the user activation, which may run tools-update" \
     "$(printf '%s\n' "$post" | grep -nE 'act_run uv-tools-reclaim|Activating home-manager configuration' | head -n 1 | grep -c uv-tools-reclaim)" "1"
  is "the stamp is the last act_run" \
     "$(printf '%s\n' "$post" | grep -o 'act_run [a-z0-9-]*' | tail -n 1)" "act_run activation-stamp"
  case "$hm" in *act_begin_user*) ok "the user half resets its record" ;; *) bad "no act_begin_user in the rendered home activation" ;; esac
  case "$hm" in *switch-drive-jobs.sh*--hive*) ok "the drive jobs come from the list option" ;; *) bad "switch-drive-jobs.sh is not handed --hive" ;; esac
  case "$hm" in *scDriveJobs*) bad "a scDriveJobs shell variable is still threaded through the DAG" ;; *) ok "no scDriveJobs shell variable" ;; esac
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
