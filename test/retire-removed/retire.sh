#!/usr/bin/env bash
# scripts/retire-removed-tools.sh against a scratch HOME. The assertions are
# about the end state (what is left on disk, what the stubs were asked), not
# about the script's own shape.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RETIRE="$W/scripts/retire-removed-tools.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# The labels the retired tools ran under: the Mac's declared prefix (an
# invented one here; the script reads SC_LABEL_PREFIX) and the tool's name.
# SC_PATHS_ENV names a file that is not there, so no run of this suite reads
# the prefix of the Mac it runs on.
PREFIX="com.example"
WF_LABEL="$PREFIX.window-fill"
MH_LABEL="$PREFIX.moshi-hook"
export SC_LABEL_PREFIX="$PREFIX" SC_PATHS_ENV="$T/no-paths.env"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
gone()   { if [ ! -e "$2" ] && [ ! -L "$2" ]; then ok "$1"; else bad "$1 (still there: $2)"; fi; }
there()  { if [ -e "$2" ]; then ok "$1"; else bad "$1 (missing: $2)"; fi; }
is()     { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# Stub launchd: one file per loaded label; bootout fails when STUB_BOOTOUT_FAIL
# is set. Stub tccutil only records its arguments.
cat >"$T/launchctl" <<'STUB'
#!/usr/bin/env bash
state="${STUB_STATE:?}"
printf '%s\n' "$*" >> "$state/launchctl.calls"
sub="$1"; shift
label="${1##*/}"
case "$sub" in
  print)   [ -e "$state/loaded-$label" ] || exit 113 ;;
  bootout) [ -e "$state/loaded-$label" ] || exit 3
           [ "${STUB_BOOTOUT_FAIL:-0}" = 0 ] || exit 65
           rm -f "$state/loaded-$label" ;;
  *) exit 64 ;;
esac
STUB
cat >"$T/tccutil" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_STATE:?}/tccutil.calls"
STUB
chmod +x "$T/launchctl" "$T/tccutil"

# A Mac that still carries everything the three tools left.
populate() {
  H="$T/home$1"; S="$T/state$1"
  rm -rf "$H" "$S"; mkdir -p "$H" "$S"
  mkdir -p "$H/.local/share/system-config/Window Fill.app/Contents" "$H/.cache/system-config" \
           "$H/.local/share/moshi-hook" "$H/.config/moshi" "$H/.config/twg" "$H/.local/bin" \
           "$H/.codex" "$H/.gemini/config"
  : >"$H/.local/share/system-config/Window Fill.app.stamp"
  : >"$H/.local/share/system-config/Window Fill.app.new"
  : >"$H/.cache/system-config/window-fill.launchd.log"
  : >"$H/.cache/system-config/moshi-hook.launchd.log"
  : >"$H/.local/share/moshi-hook/moshi-hook"
  : >"$H/.config/moshi/config.toml"
  : >"$H/.config/twg/auth.conf"
  : >"$H/.local/bin/twg"
  : >"$H/.local/share/system-config/keep-me.txt"
  # What the BetterDisplay-driven agent-screen kept, and what its replacement
  # keeps (which must survive).
  mkdir -p "$H/.local/state/system-config/agent-screen" "$H/.local/state/system-config/agentic-screens" \
           "$H/.local/state/agentic-screens/s1"
  : >"$H/.local/state/system-config/agent-screen/s1.json"
  : >"$H/.local/state/system-config/agent-screen/.lock"
  : >"$H/.local/state/system-config/agent-screen.json"
  : >"$H/.local/state/system-config/agent-screen-selftest.tsv"
  : >"$H/.local/state/system-config/agentic-screens/last-result"
  : >"$H/.local/state/agentic-screens/s1/state.json"
  : >"$H/.local/state/agentic-screens-selftest.tsv"
  cat >"$H/.codex/hooks.json" <<'JSON'
{"hooks":{
  "PermissionRequest":[{"hooks":[{"type":"command","command":"/run/current-system/sw/bin/moshi-hook codex PermissionRequest"}]}],
  "SessionStart":[{"matcher":"startup","hooks":[
    {"type":"command","command":"/run/current-system/sw/bin/moshi-hook codex SessionStart"},
    {"type":"command","command":"agent-worktree-lifecycle start"}]}],
  "Stop":[{"hooks":[{"type":"command","command":"moshi-hook codex Stop"}]}],
  "SessionEnd":[{"hooks":[{"type":"command","command":"agent-worktree-lifecycle end"}]}]
}}
JSON
  chmod 644 "$H/.codex/hooks.json"
  printf '{"moshi-hook":{"command":"moshi-hook","args":["agy"]},"other":{"command":"mine"}}\n' >"$H/.gemini/config/hooks.json"
}
run() { # $1 = case index; extra env as further args
  local i=$1; shift
  HOME="$T/home$i" STUB_STATE="$T/state$i" SC_LAUNCHCTL="$T/launchctl" SC_TCCUTIL="$T/tccutil" "$@" bash "$RETIRE" 2>&1
}

echo "================ 1. a Mac that carries all of it ================"
populate 1
touch "$T/state1/loaded-$WF_LABEL" "$T/state1/loaded-$MH_LABEL"
H="$T/home1"
out="$(run 1 env)"
gone "the Window Fill app"            "$H/.local/share/system-config/Window Fill.app"
gone "its stamp"                      "$H/.local/share/system-config/Window Fill.app.stamp"
gone "its .new sibling"               "$H/.local/share/system-config/Window Fill.app.new"
gone "its agent log"                  "$H/.cache/system-config/window-fill.launchd.log"
gone "the Moshi hook binaries"        "$H/.local/share/moshi-hook"
gone "the Moshi config"               "$H/.config/moshi"
gone "the Moshi agent log"            "$H/.cache/system-config/moshi-hook.launchd.log"
there "the twg binary stays: nothing proves the flake installed it" "$H/.local/bin/twg"
there "the twg login stays: it is the user's own"                 "$H/.config/twg/auth.conf"
is "one line names each twg path and says it was left" "$(printf '%s\n' "$out" | grep -c '^  left ~/\.\(local/bin\|config\)/twg in place')" "2"
there "an unrelated file beside them" "$H/.local/share/system-config/keep-me.txt"
gone "the old agent-screen session state"  "$H/.local/state/system-config/agent-screen"
gone "its single-run file"                 "$H/.local/state/system-config/agent-screen.json"
gone "its selftest verdict"                "$H/.local/state/system-config/agent-screen-selftest.tsv"
there "AgenticScreens' install record stays"  "$H/.local/state/system-config/agentic-screens/last-result"
there "its session state stays"                "$H/.local/state/agentic-screens/s1/state.json"
there "its selftest verdict stays"             "$H/.local/state/agentic-screens-selftest.tsv"
is "both agents were booted out" "$(grep -c '^bootout' "$T/state1/launchctl.calls")" "2"
is "Window Fill's Accessibility row was reset" "$(cat "$T/state1/tccutil.calls")" "reset Accessibility $WF_LABEL"
is "the Codex hooks hold no moshi-hook" "$(grep -c moshi-hook "$H/.codex/hooks.json")" "0"
is "the other Codex hooks are kept" \
   "$(jq -r '[.hooks[][]|.hooks[]|.command]|sort|join("|")' "$H/.codex/hooks.json")" "agent-worktree-lifecycle end|agent-worktree-lifecycle start"
is "events left empty are dropped" "$(jq -r '.hooks|keys|join(",")' "$H/.codex/hooks.json")" "SessionEnd,SessionStart"
is "the matcher on a kept group survives" "$(jq -r '.hooks.SessionStart[0].matcher' "$H/.codex/hooks.json")" "startup"
is "the hooks file keeps its mode" "$(/usr/bin/stat -f %Lp "$H/.codex/hooks.json")" "644"
is "agy's hooks keep only what is not Moshi's" "$(jq -c . "$H/.gemini/config/hooks.json")" '{"other":{"command":"mine"}}'
is "each hooks file is reported once" "$(printf '%s\n' "$out" | grep -c 'moshi-hook entr')" "2"

echo "================ 2. a second run is silent and changes nothing ================"
before="$(cd "$H" && find . -type f | sort | xargs cksum)"
: >"$T/state1/launchctl.calls"; rm -f "$T/state1/tccutil.calls"
out="$(run 1 env)"
# What stays, twg, is named again at each run; nothing else is said.
is "no output but the two twg lines" "$(printf '%s\n' "$out" | grep -vc '^  left ~/\.\(local/bin\|config\)/twg in place')" "0"
is "no tccutil call" "$([ -e "$T/state1/tccutil.calls" ] && echo called || echo none)" "none"
is "the tree is unchanged" "$(cd "$H" && find . -type f | sort | xargs cksum)" "$before"

echo "================ 3. a Mac that never had any of it ================"
H="$T/home3"; S="$T/state3"; rm -rf "$H" "$S"; mkdir -p "$H" "$S"
out="$(run 3 env)"
is "says nothing" "$out" ""
is "calls no tccutil" "$([ -e "$S/tccutil.calls" ] && echo called || echo none)" "none"

echo "================ 4. an agent that will not boot out keeps its files ================"
populate 4
touch "$T/state4/loaded-$MH_LABEL"
out="$(run 4 env STUB_BOOTOUT_FAIL=1)"
there "the Moshi binaries stay" "$T/home4/.local/share/moshi-hook/moshi-hook"
there "the Moshi config stays" "$T/home4/.config/moshi/config.toml"
case "$out" in *"could not boot out $MH_LABEL"*) ok "and it says why" ;; *) bad "no reason given: $out" ;; esac
there "twg is left whatever launchd says" "$T/home4/.local/bin/twg"

echo "================ 5. hooks files that are not Moshi's to rewrite ================"
populate 5
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"moshi-hook x"}]}' >"$T/home5/.codex/hooks.json"
printf '[1,2]\n' >"$T/home5/.gemini/config/hooks.json"
cp "$T/home5/.codex/hooks.json" "$T/codex.before"
run 5 env >/dev/null
is "invalid JSON is left byte for byte" "$(cat "$T/home5/.codex/hooks.json")" "$(cat "$T/codex.before")"
is "a hooks file without moshi-hook is left" "$(cat "$T/home5/.gemini/config/hooks.json")" "[1,2]"
populate 6
printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"moshi-hook x"}]}]}}\n' >"$T/home6/.codex/hooks.json"
run 6 env >/dev/null
is "a file holding only Moshi's entries ends empty, not deleted" "$(jq -c . "$T/home6/.codex/hooks.json")" '{"hooks":{}}'

echo "================ 6. the real launchd and privacy tools are not reached from a scratch HOME ================"
populate 7
out="$(HOME="$T/home7" STUB_STATE="$T/state7" bash "$RETIRE" 2>&1)"
gone "files still go" "$T/home7/.local/share/moshi-hook"
is "and nothing is printed about launchd or privacy" "$(printf '%s\n' "$out" | grep -c 'stopped the\|boot out\|Accessibility')" "0"

echo "================ 7. tools-update runs it on every pass with migrations on ================"
# Since round 3 of issue #301 the removals are sc.features.migrations: on in
# both roles, off for a Mac with no role, whose files they would delete.
if grep -q '^tu_migrations_on && { bash "\$_SCRIPTDIR/retire-removed-tools.sh"' "$W/scripts/tools-update.sh"; then
  ok "tools-update.sh calls retire-removed-tools.sh whenever sc.features.migrations is on"
else
  bad "tools-update.sh does not call retire-removed-tools.sh behind sc.features.migrations"
fi

echo "================ 8. it works under home-manager's store-only PATH ================"
# The home-manager step that syncs Codex hooks runs this script with a PATH of
# store directories only (no /usr/bin). Those nine directories hold bash,
# coreutils, diffutils, findutils, gettext, gnugrep, gnused, jq and ncurses, so
# a scratch bin holding exactly the commands the script may call from them
# stands in; anything else the script reached for would fail here.
mkdir -p "$T/hmbin"
missing=""
for c in bash jq cmp grep mktemp chmod rm mv id; do
  p="$(command -v "$c" 2>/dev/null)"
  if [ -n "$p" ]; then ln -sf "$p" "$T/hmbin/$c"; else missing="$missing $c"; fi
done
[ -z "$missing" ] && ok "every tool the script calls by bare name exists" || bad "not found on this machine:$missing"
populate 8
touch "$T/state8/loaded-$MH_LABEL"
out="$(HOME="$T/home8" STUB_STATE="$T/state8" SC_LAUNCHCTL="$T/launchctl" SC_TCCUTIL="$T/tccutil" PATH="$T/hmbin" "$T/hmbin/bash" "$RETIRE" 2>&1)"
is "the moshi-hook entries go from the Codex hooks under that PATH" "$(grep -c moshi-hook "$T/home8/.codex/hooks.json")" "0"
is "the other hooks stay" "$(grep -c agent-worktree-lifecycle "$T/home8/.codex/hooks.json")" "2"
is "agy's moshi-hook key goes" "$(grep -c moshi-hook "$T/home8/.gemini/config/hooks.json")" "0"
gone "files go" "$T/home8/.local/share/moshi-hook"
case "$out" in *"not found"*) bad "a command was not found: $out" ;; *) ok "no command-not-found noise" ;; esac

echo "================ 9. home-manager's Codex hooks step retires first ================"
codex_nix="$W/hosts/common/home/codex.nix"
r="$(grep -n 'retire-removed-tools.sh' "$codex_nix" | grep -v '^[0-9]*: *#' | head -1 | cut -d: -f1)"
sy="$(grep -n 'codex-hooks-sync.sh' "$codex_nix" | grep -v '^[0-9]*: *#' | head -1 | cut -d: -f1)"
if [ -n "$r" ] && [ -n "$sy" ] && [ "$r" -lt "$sy" ]; then ok "codex.nix runs the retire script before the hooks sync"; else bad "codex.nix order: retire line '$r', sync line '$sy'"; fi
grep -E 'retire-removed-tools.sh.*\|\| true' "$codex_nix" >/dev/null && ok "and it can never fail the activation" || bad "the retire call is fatal"

echo "================ the labels are the Mac's own prefix ================"
# Another prefix, read from paths.env rather than the environment: the agents
# asked about are that prefix's, and so is the Accessibility row.
populate 9
printf "SC_LABEL_PREFIX='org.other'\n" > "$T/paths9.env"
touch "$T/state9/loaded-org.other.window-fill" "$T/state9/loaded-org.other.moshi-hook" "$T/state9/loaded-$WF_LABEL"
run 9 env -u SC_LABEL_PREFIX SC_PATHS_ENV="$T/paths9.env" >/dev/null
is "paths.env's prefix: both of its agents were booted out" \
   "$(grep '^bootout' "$T/state9/launchctl.calls" | sed 's#.*/##' | LC_ALL=C sort | tr '\n' ' ')" "org.other.moshi-hook org.other.window-fill "
is "... and the Accessibility row reset is that prefix's" "$(cat "$T/state9/tccutil.calls")" "reset Accessibility org.other.window-fill"
there "an agent under some other prefix is not this Mac's to stop" "$T/state9/loaded-$WF_LABEL"
gone "the files went" "$T/home9/.local/share/moshi-hook"
populate 10
touch "$T/state10/loaded-$WF_LABEL" "$T/state10/loaded-org.other.window-fill"
run 10 env SC_PATHS_ENV="$T/paths9.env" >/dev/null
is "a prefix in the environment wins over paths.env's" "$(grep '^bootout' "$T/state10/launchctl.calls" | sed 's#.*/##')" "$WF_LABEL"

echo "================ no prefix: nothing keyed to a label is touched ================"
populate 11
touch "$T/state11/loaded-$WF_LABEL" "$T/state11/loaded-$MH_LABEL"
out="$(run 11 env -u SC_LABEL_PREFIX SC_PATHS_ENV="$T/absent.env"; echo "rc=$?")"
is "exits 0" "${out##*rc=}" "0"
there "the Window Fill app stays: its agent may be running" "$T/home11/.local/share/system-config/Window Fill.app/Contents"
there "the Moshi binaries stay" "$T/home11/.local/share/moshi-hook/moshi-hook"
there "the Moshi config stays" "$T/home11/.config/moshi/config.toml"
is "launchd was asked about neither agent" "$(cat "$T/state11/launchctl.calls" 2>/dev/null | grep -c 'window-fill\|moshi-hook')" "0"
is "no Accessibility row was reset" "$([ -e "$T/state11/tccutil.calls" ] && echo called || echo none)" "none"
is "it says what is missing, once" "$(printf '%s\n' "$out" | grep -c 'SC_LABEL_PREFIX')" "1"
there "twg is left with no prefix too" "$T/home11/.local/bin/twg"
gone "... and the old agent-screen state" "$T/home11/.local/state/system-config/agent-screen"
H="$T/home12"; S="$T/state12"; rm -rf "$H" "$S"; mkdir -p "$H" "$S"
out="$(run 12 env -u SC_LABEL_PREFIX SC_PATHS_ENV="$T/absent.env")"
is "a Mac that never had any of it still says nothing" "$out" ""

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
