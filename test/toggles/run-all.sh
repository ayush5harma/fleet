#!/usr/bin/env bash
# Toggles that must mean what their descriptions say, by EVALUATING the real
# flake (never switching): a declared host with sc.features overridden.
#
#   bash test/toggles/run-all.sh
#
#   1. claudeCode off installs none of Claude Code's helpers in ~/.local/bin
#      (sc.nix: "Off, nothing of Claude Code is installed or configured"),
#      and a claude-* script added to scripts.nix without a gate or an entry
#      in ALLOWED_OFF below fails here.
#   2. the Drive jobs a switch queues follow the toggle that describes each
#      (filing, backups, messagesBackup).
#   3. the Claude Code theme is linked to the checkout only where the flake
#      IS the checkout; a flake built on fleet (the starter) gets the copy
#      in the flake's own source, which exists.
# Needs nix and jq; skips (and says so) without them.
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

# ev <flake ref> <sets json>: files.nix's JSON for the first declared host.
ev() {
  FLAKE="$1" HOST="$REG_ANY" USER_NAME="$REG_USER" SETS="$2" \
    nix eval --impure --json --file "$W/test/toggles/files.nix" 2>"$T/err" \
    || { printf '  FAIL  evaluation: %s\n' "$(grep -E 'error' "$T/err" | tail -2)" >&2
         echo x >>"$T/ev-failed"   # ev runs in a $(...): a file carries the failure out
         echo '{}'; }
}
REAL="git+file://$W"
# in_set <json> <name>...: which of the names are in .files, space separated.
present() { local j="$1"; shift; for n in "$@"; do jq -e --arg n ".local/bin/$n" '.files | index($n) != null' <<<"$j" >/dev/null && printf '%s ' "$n"; done; }

echo "================ 1. claudeCode off: no Claude Code helper in ~/.local/bin"
# Claude Code's own helpers: hooks of the settings floor, the launcher and its
# companions, the conversation archive. Each header says it is Claude-only.
GATED="claude-tcc claude-auth archive-conversation claude-session claude-statusline claude-session-start claude-session-title claude-hold-notice claude-attention claude-guard claude-bypass-allow claude-sudo-session claude-delegation-guard claude-launch claude-resume-compact"
# What a claude-named file may be in ~/.local/bin with claudeCode off, and why.
ALLOWED_OFF="claude-safari-bridge claude-tab claude-hive claude-meter-stats"
#   claude-safari-bridge  core: generate-mcp-config points the MCP child at it (scripts.nix comment)
#   claude-tab            the Safari bridge's own tool, gated by safariBridge
#   claude-hive           services.nix, outside scripts.nix: NOT gated by claudeCode (reported, see the run report)
#   claude-meter-stats    the usage meter's command (services.nix), not Claude Code's setup
ON="$(ev "$REAL" '{"claudeCode":true}')"; OFF="$(ev "$REAL" '{"claudeCode":false}')"
# shellcheck disable=SC2086
is "claudeCode on: every helper is deployed" "$(present "$ON" $GATED | tr ' ' '\n' | sort | tr '\n' ' ')" "$(printf '%s\n' $GATED | sort | tr '\n' ' ')"
# shellcheck disable=SC2086
is "claudeCode off: none of them is" "$(present "$OFF" $GATED)" ""
# shellcheck disable=SC2086
left="$(jq -r '.files[] | select(startswith(".local/bin/claude-")) | ltrimstr(".local/bin/")' <<<"$OFF" | while read -r n; do case " $ALLOWED_OFF " in *" $n "*) ;; *) printf '%s ' "$n" ;; esac; done)"
is "claudeCode off: no other claude-* file is deployed unless this test names it and says why" "$left" ""
# Shared helpers stay: another agent or a non-Claude feature uses each.
SHARED="agent-arm agent-board agent-progress agent-worktree-lifecycle tmux-gui-server"
# shellcheck disable=SC2086
is "claudeCode off: the helpers Codex, agy and the phone route share stay" "$(present "$OFF" $SHARED | tr ' ' '\n' | sort | tr '\n' ' ')" "$(printf '%s\n' $SHARED | sort | tr '\n' ' ')"

echo "================ 2. the Drive jobs follow their toggles"
jobs() { jq -c '[.driveJobs[] | select(. == "--filing" or . == "--hive-backup" or . == "--messages" or . == "--sidecars")] | sort' <<<"$(ev "$REAL" "$1")"; }
is "filing, backups and messagesBackup on" "$(jobs '{"filing":true,"backups":true,"messagesBackup":true}')" '["--filing","--hive-backup","--messages","--sidecars"]'
is "filing, backups and messagesBackup off: no filing, no hive backup, no Messages job" "$(jobs '{"filing":false,"backups":false,"messagesBackup":false}' | jq -c 'map(select(. != "--sidecars"))')" '[]'
is "messagesBackup alone queues --messages" "$(jobs '{"filing":false,"backups":false,"messagesBackup":true}' | jq -c 'map(select(. != "--sidecars"))')" '["--messages"]'
is "filing alone queues --filing" "$(jobs '{"filing":true,"backups":false,"messagesBackup":false}' | jq -c 'map(select(. != "--sidecars"))')" '["--filing"]'
is "backups alone queues --hive-backup" "$(jobs '{"filing":false,"backups":true,"messagesBackup":false}' | jq -c 'map(select(. != "--sidecars"))')" '["--hive-backup"]'

echo "================ 3. the Claude Code theme link exists wherever it is made"
# This flake: the symlink points into the checkout (live preview of an edit).
# A flake built on fleet (the starter) has no such file in its own repository,
# so there the link must be the flake's own copy. Only this flake's own
# mkFleet call says `ownCheckout = true`; the scratch flake below stands in
# for any other caller by not saying it.
THEME="$W/claude-theme.warp-dark.json"
T1="$(ev "$REAL" '{"claudeCode":true}' | jq -c '.theme')"
drv="$(jq -r '.drv // empty' <<<"$T1")"
if [ -n "$drv" ] && out="$(nix build --no-link --print-out-paths "${drv}^out" 2>/dev/null)"; then
  is "this flake: the theme is a symlink into the checkout (live edits)" "$(readlink "$out")" "/Users/$REG_USER/$REG_REPO_DIR/claude-theme.warp-dark.json"
else
  bad "this flake: the theme is an out-of-store symlink (got $T1)"
fi
S="$T/starter-like"; mkdir -p "$S"
( cd "$W" && git ls-files -z | xargs -0 tar -cf - ) | tar -xf - -C "$S"
sed -i.bak '/^[[:space:]]*ownCheckout = true;$/d' "$S/flake.nix" && rm -f "$S/flake.nix.bak"
if grep -q 'owner = import ./hosts/owner.nix;' "$S/flake.nix" && ! grep -q 'ownCheckout = true' "$S/flake.nix"; then
  T2="$(ev "path:$S" '{"claudeCode":true}' | jq -c '.theme')"
  src="$(jq -r '.source // empty' <<<"$T2")"
  case "$src" in
    /nix/store/*) if [ -f "$src" ] && [ ! -L "$src" ] && cmp -s "$src" "$THEME"; then ok "a flake built on fleet: the theme is a store copy of the flake's own file"; else bad "a flake built on fleet: the theme is a store copy of the flake's own file ($T2)"; fi ;;
    *) bad "a flake built on fleet: the theme source is a store path ($T2)" ;;
  esac
  [ "$(jq -r '.drv // "none"' <<<"$T2")" = none ] && ok "... and not a link into the checkout" || bad "... and not a link into the checkout ($T2)"
else
  bad "the scratch flake could not be made to look like a starter's (flake.nix changed shape?)"
fi

echo "================ 4. what has one owner follows its toggle (2026-12-20)"
# Packages and ~/.local/bin launchers each belong to one toggle; with it off a
# host must not carry them. A package is looked up by its pname.
pk() { jq -r '.packages[]' <<<"$1" | sort -u; }
has() { pk "$1" | grep -qx -- "$2" && echo yes || echo no; }
ALL="$(ev "$REAL" '{"appInstallers":true,"safariBridge":true,"messagesBackup":true,"mcpConfigs":true,"remoteShell":true}')"
NONE="$(ev "$REAL" '{"appInstallers":false,"safariBridge":false,"messagesBackup":false,"mcpConfigs":false,"remoteShell":false}')"
for p in mas xcodes ffmpeg mcp-grafana mosh; do
  is "all owners on: $p is installed" "$(has "$ALL" "$p")" yes
  is "all owners off: $p is not" "$(has "$NONE" "$p")" no
done
# xcodes is also a home package (first switch of a fresh Mac): both copies go.
is "appInstallers off: xcodes is in neither the system nor the home packages" "$(jq -r '[.packages[] | select(. == "xcodes")] | length' <<<"$NONE")" 0
ONLYMSG="$(ev "$REAL" '{"safariBridge":false,"messagesBackup":true}')"
is "ffmpeg stays for the Messages export alone (it converts media)" "$(has "$ONLYMSG" ffmpeg)" yes
ONLYAPP="$(ev "$REAL" '{"appInstallers":true,"safariBridge":false,"messagesBackup":false,"mcpConfigs":false,"remoteShell":false}')"
is "appInstallers alone brings mas and xcodes and nothing else of these" "$(for p in mas xcodes ffmpeg mcp-grafana mosh; do has "$ONLYAPP" "$p"; done | tr '\n' ' ')" "yes yes no no no "
# shellcheck disable=SC2086
is "mcpConfigs on: the three MCP launchers are deployed" "$(present "$ALL" mcp-grafana-launcher mcp-secret-launcher mcp-google-photos-launcher | tr ' ' '\n' | sort | tr '\n' ' ')" "mcp-google-photos-launcher mcp-grafana-launcher mcp-secret-launcher "
is "mcpConfigs off: none of them is" "$(present "$NONE" mcp-grafana-launcher mcp-secret-launcher mcp-google-photos-launcher)" ""

echo "================ 5. identities: the apps are in front only with the toggle on (2026-12-28)"
# The tmux-server agent and the agents that read a protected folder run
# through an identity app (docs/permissions.md). Off, every one of them must
# run exactly what it ran before the apps existed, and nothing is installed.
IDS='"remoteShell":true,"downloadsSweep":true,"filing":true,"diskCleanup":true'
ION="$(ev "$REAL" "{\"identities\":true,$IDS}")"; IOFF="$(ev "$REAL" "{\"identities\":false,$IDS}")"
ag() { jq -c --arg n "$2" '.agents[$n]' <<<"$1"; }
is "on: the tmux-server agent runs the starter" "$(ag "$ION" tmux-server)" '["~/.local/bin/tmux-server-start"]'
is "off: it runs tmux start-server, as before" "$(ag "$IOFF" tmux-server)" '["/run/current-system/sw/bin/tmux","start-server"]'
is "on: an agent that reads Downloads runs inside the fleet app" "$(ag "$ION" downloads-sweep | jq -c '.[0:2]')" '["~/.local/bin/identity-run","fleet"]'
is "on: so does one that reads the cloud folders" "$(ag "$ION" filing-sweep | jq -c '.[0:2]')" '["~/.local/bin/identity-run","fleet"]'
# The fleet app is restricted: it runs only files in the store, so a hosted
# agent names its script there and never by ~/.local/bin, which anybody could
# put another file behind (hosts/common/identity-apps.nix stops the build on one).
is "on: its script is named by its file in the store" "$(ag "$ION" downloads-sweep | jq -r '.[2]' | sed -E 's#^/nix/store/[a-z0-9]+-[^/]+/#STORE/#')" "STORE/scripts/downloads-to-drive.sh"
is "on: every agent that goes through identity-run does" "$(jq -r '[.agents[] | select(.[0] == "~/.local/bin/identity-run") | .[2] | test("^/nix/store/")] | all' <<<"$ION")" true
is "on: an agent that reads no protected folder is left alone" "$(ag "$ION" disk-cleanup | jq -c '.[0:1]')" '["~/.local/bin/disk-cleanup"]'
is "off: no agent goes through identity-run" "$(jq -r '[.agents[] | select(index("~/.local/bin/identity-run"))] | length' <<<"$IOFF")" 0
is "off: it is the command in ~/.local/bin, as before" "$(ag "$IOFF" downloads-sweep | jq -c '.[0:1]')" '["~/.local/bin/downloads-sweep"]'
is "off: with the same arguments as on" "$(ag "$IOFF" downloads-sweep | jq -c '.[1:]')" "$(ag "$ION" downloads-sweep | jq -c '.[3:]')"
IDFILES="privacy identity-run identity-install tmux-server-start"
# shellcheck disable=SC2086
is "on: the commands are deployed" "$(present "$ION" $IDFILES | tr ' ' '\n' | sort | tr '\n' ' ')" "$(printf '%s\n' $IDFILES | sort | tr '\n' ' ')"
# shellcheck disable=SC2086
is "off: none of them is" "$(present "$IOFF" $IDFILES)" ""
is "on: activation installs the apps, and paths.env names them" "$(jq -c '[.identityStep, .identityLine]' <<<"$ION")" '[true,true]'
is "off: no step and no line" "$(jq -c '[.identityStep, .identityLine]' <<<"$IOFF")" '[false,false]'

# "Off changes nothing" against another commit, for a change that claims it:
#   TOGGLES_BASE_REV=<commit> bash test/toggles/run-all.sh
# system.drvPath itself cannot be the same across two commits (its name holds
# the commit, and the scripts' store path is in it; measured 2026-12-28), so
# what a Mac would see is compared: what every agent runs, which files are
# deployed, the steps of a switch, and paths.env. Not run without the
# variable: any later change to an agent would fail it, rightly, against an
# older commit.
if [ -n "${TOGGLES_BASE_REV:-}" ]; then
  if base="$(git -C "$W" rev-parse --verify -q "$TOGGLES_BASE_REV^{commit}")"; then
    IBASE="$(ev "git+file://$W?rev=$base" "{$IDS}")"; IHEAD="$(ev "$REAL" "{$IDS}")"
    for k in agents files activation pathsEnv; do
      is "the toggle at its default: $k as at $TOGGLES_BASE_REV" "$(jq -cS ".$k" <<<"$IHEAD" | shasum | cut -c1-16)" "$(jq -cS ".$k" <<<"$IBASE" | shasum | cut -c1-16)"
    done
  else
    bad "TOGGLES_BASE_REV=$TOGGLES_BASE_REV is not a commit here"
  fi
fi

# A failed evaluation answers '{}', which every "absent when off" check above
# takes as a pass: so one is a failure of its own (2026-12-13).
if [ -e "$T/ev-failed" ]; then bad "$(wc -l <"$T/ev-failed" | tr -d ' ') evaluation(s) failed: the checks that read their answer proved nothing"; fi
echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
