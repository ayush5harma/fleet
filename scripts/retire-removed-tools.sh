#!/usr/bin/env bash
# Take off a Mac what removed tools left there: Window Fill, Moshi, the
# Teamwork Graph CLI (twg), Logi Options+ and the BetterDisplay-era
# agent-screen state.
#
# Removing a tool from the flake stops the next generation from installing it;
# it does not touch what an earlier generation put on disk outside the Nix
# store. home-manager already boots out a removed launchd agent and deletes its
# plist and the links it made (checked in its launchd module), so none of that
# is done here. What is left, and is removed here, is data the flake never
# owned as a link:
#   Window Fill  the signed copy under ~/.local/share/system-config (and its
#                .stamp/.new/.old siblings), the agent log, and the
#                Accessibility row for its bundle id
#   Moshi        the downloaded hook binaries, ~/.config/moshi, the agent log,
#                and the moshi-hook entries the old hook sync wrote into
#                ~/.codex/hooks.json and ~/.gemini/config/hooks.json
#   twg          NOT removed (2026-12-13): its binary was a plain file the
#                vendor's installer wrote and its login is the user's own, so
#                nothing proves this flake put them there. One line names
#                them and says how to delete them by hand.
#   Logi Options+  the per-user agent com.logi.cp-dev-mgr and its Accessibility
#                and Input Monitoring grants, only while /Applications/
#                logioptionsplus.app is absent (the root-owned leftovers go in
#                retire-logi-root.sh). Never the RightSight agent.
#   agent-screen the state the BetterDisplay-driven script kept under
#                ~/.local/state/system-config (per-session files, the
#                single-run file from before sessions, the selftest verdict).
#                The tool that replaced it keeps its own state elsewhere
#                (~/.local/state/agentic-screens), so nothing here touches it;
#                BetterDisplay.app itself is not this script's business
#
# Called from tools-update.sh on every plain switch and from the Codex hooks
# sync step of home-manager (so a --no-update switch retires too), so it is idempotent and
# silent when there is nothing to do: each line below names a removal that
# happened, and once the thing is gone the branch that reports it cannot be
# taken again. It never fails its caller.
#
# Hand edits stay: only entries whose command names moshi-hook are taken out of
# a hooks file, a file that is not valid JSON is left alone, and the
# agent-worktree-lifecycle hooks beside them are kept.
#
# Seams for the offline suite (test/retire-removed/); HOME is the other:
#   SC_LAUNCHCTL  the launchd tool (default /bin/launchctl)
#   SC_TCCUTIL    the privacy-database tool (default /usr/bin/tccutil)
#   SC_LOGI_ROOT  prefix for the /Applications and /Library paths of the Logi
#                 block (empty in production; test/retire-removed/logi.sh only)
#   SC_LABEL_PREFIX, SC_PATHS_ENV  the label prefix, or the paths.env to read
#                 it from (below)
# The real launchctl and tccutil act on the REAL user's session whatever HOME
# says (the 2026-09-21 lesson in scripts/usage-meter-retire.sh), so they are
# used only when HOME is the account's own home or a seam names a stand-in.
set -uo pipefail

LAUNCHCTL="${SC_LAUNCHCTL:-/bin/launchctl}"
TCCUTIL="${SC_TCCUTIL:-/usr/bin/tccutil}"
DOMAIN="gui/$(id -u)"

# The agents retired below ran under the declared label prefix
# (hosts/owner.nix, rendered as SC_LABEL_PREFIX in paths.env) and the tool's
# name. Until 2026-12-04 the prefix was typed here, so a Mac declared with
# another one was asked about labels it never had (issue #363). These are
# labels of the past: they, and Window Fill's bundle id, were literals that
# equalled the prefix when the prefix was first declared (2026-12-03), so a
# Mac whose prefix changes after it ran these tools is not retired by this
# script. With no
# prefix (a hand run on a Mac not switched since the prefix moved to
# paths.env) launchd cannot be asked whether an agent still runs, so what is
# keyed to a label stays where it is and one line says so.
PATHS_ENV="${SC_PATHS_ENV:-/etc/system-config/paths.env}"
PREFIX="${SC_LABEL_PREFIX:-}"
if [ -z "$PREFIX" ] && [ -r "$PATHS_ENV" ]; then
  # shellcheck disable=SC1090
  PREFIX="$(. "$PATHS_ENV" 2>/dev/null; printf '%s' "${SC_LABEL_PREFIX:-}")"
fi

# Absolute tool paths by default: tools-update.sh runs from home-manager's
# activation, whose PATH is store-only (2026-09-12).
real_home="$(/usr/bin/dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | /usr/bin/awk '{print $2}')"
if [ -n "${SC_LAUNCHCTL:-}" ] || [ "$HOME" = "$real_home" ]; then use_launchctl=1; else use_launchctl=0; fi
if [ -n "${SC_TCCUTIL:-}" ] || [ "$HOME" = "$real_home" ]; then use_tccutil=1; else use_tccutil=0; fi

say() { printf '  %s\n' "$*"; }

agent_loaded() { [ "$use_launchctl" = 1 ] && "$LAUNCHCTL" print "$DOMAIN/$1" >/dev/null 2>&1; }

# Boots a label out only when it is loaded. Returns 1 when it is loaded and
# would not go, so the caller keeps the files it is running from.
boot_out() {
  agent_loaded "$1" || return 0
  if "$LAUNCHCTL" bootout "$DOMAIN/$1" >/dev/null 2>&1; then
    say "stopped the $1 agent"
  else
    say "could not boot out $1 -- leaving its files in place"
    return 1
  fi
}

remove_path() {
  [ -e "$1" ] || [ -L "$1" ] || return 0
  if rm -rf "$1"; then say "removed ~${1#"$HOME"}"; else say "could not remove $1"; fi
}

# ── Window Fill ──────────────────────────────────────────────────────────────
wf_app="$HOME/.local/share/system-config/Window Fill.app"
if [ -z "$PREFIX" ]; then
  if [ -e "$wf_app" ] || [ -e "$HOME/.local/share/moshi-hook" ] || [ -e "$HOME/.config/moshi" ]; then
    say "no SC_LABEL_PREFIX from $PATHS_ENV (a switch renders it) -- leaving what Window Fill and Moshi left in place"
  fi
fi
if [ -n "$PREFIX" ] && boot_out "$PREFIX.window-fill"; then
  had_app=0; [ -d "$wf_app" ] && had_app=1
  for p in "$wf_app" "$wf_app.stamp" "$wf_app.new" "$wf_app.old"; do
    remove_path "$p"
  done
  remove_path "$HOME/.cache/system-config/window-fill.launchd.log"
  # Its Accessibility row is keyed to the bundle id; only worth asking for when
  # the app was really here, so a Mac that never had it makes no tccutil call.
  if [ "$had_app" = 1 ] && [ "$use_tccutil" = 1 ]; then
    if "$TCCUTIL" reset Accessibility "$PREFIX.window-fill" >/dev/null 2>&1; then
      say "reset the Accessibility grant of $PREFIX.window-fill"
    fi
  fi
fi

# ── Moshi ────────────────────────────────────────────────────────────────────
if [ -n "$PREFIX" ] && boot_out "$PREFIX.moshi-hook"; then
  remove_path "$HOME/.local/share/moshi-hook"
  remove_path "$HOME/.config/moshi"
  remove_path "$HOME/.cache/system-config/moshi-hook.launchd.log"
fi

# Strip the moshi-hook commands the old hook sync wrote into Codex's hooks
# file. A group left with no hooks and an event left with no groups go too, so
# a file that held only Moshi's entries ends as `{"hooks":{}}` and the other
# hooks in it (agent-worktree-lifecycle) are not touched. The file is rewritten
# only when its text names moshi-hook, only when it parses, and only when the
# result differs.
STRIP_FILTER='
def strip: map(
    if (.hooks|type)=="array"
    then .hooks |= map(select(((.command // "")|tostring|contains("moshi-hook"))|not))
    else . end
  | select((.hooks|type)!="array" or (.hooks|length)>0));
if (.hooks|type)=="object"
then .hooks |= (with_entries(if (.value|type)=="array" then .value |= strip else . end)
                | with_entries(select((.value|type)!="array" or (.value|length)>0)))
else . end'

# Rewrites $1 with the jq filter $2 into a temp file beside it, keeps the mode,
# and renames it over the original only when the content changed.
rewrite_json() {
  local file=$1 filter=$2 tmp mode
  tmp="$(mktemp "$file.XXXXXX")" || return 1
  if jq "$filter" "$file" >"$tmp" 2>/dev/null && [ -s "$tmp" ] && ! cmp -s "$file" "$tmp"; then
    mode="$(/usr/bin/stat -f %Lp "$file" 2>/dev/null || true)"
    [ -n "$mode" ] && chmod "$mode" "$tmp"
    mv -f "$tmp" "$file" && return 0
  fi
  rm -f "$tmp"
  return 1
}

if command -v jq >/dev/null 2>&1; then
  codex_hooks="$HOME/.codex/hooks.json"
  if [ -f "$codex_hooks" ] && grep -q 'moshi-hook' "$codex_hooks" 2>/dev/null && jq empty "$codex_hooks" >/dev/null 2>&1; then
    if rewrite_json "$codex_hooks" "$STRIP_FILTER"; then say "removed the moshi-hook entries from ~/.codex/hooks.json"; fi
  fi
  # agy's hooks file: the sync wrote one top-level key, "moshi-hook".
  gemini_hooks="$HOME/.gemini/config/hooks.json"
  if [ -f "$gemini_hooks" ] && grep -q 'moshi-hook' "$gemini_hooks" 2>/dev/null && jq empty "$gemini_hooks" >/dev/null 2>&1; then
    if rewrite_json "$gemini_hooks" 'if type=="object" then del(."moshi-hook") else . end'; then
      say "removed the moshi-hook entry from ~/.gemini/config/hooks.json"
    fi
  fi
fi

# ── Logi Options+ ────────────────────────────────────────────────────────────
# Only when the app is gone: a hand-installed Logi keeps its agent. The grants
# are reset only on the pass that boots the agent out (the loaded agent is the
# one marker that outlives the root step's folder removal), so later passes
# make no tccutil call.
logi_root="${SC_LOGI_ROOT:-}"
if [ ! -e "$logi_root/Applications/logioptionsplus.app" ]; then
  if agent_loaded com.logi.cp-dev-mgr && boot_out com.logi.cp-dev-mgr && [ "$use_tccutil" = 1 ]; then
    for svc in Accessibility ListenEvent; do
      if "$TCCUTIL" reset "$svc" com.logi.cp-dev-mgr >/dev/null 2>&1; then
        say "reset the $svc grant of com.logi.cp-dev-mgr"
      fi
    done
  fi
fi

# ── twg ──────────────────────────────────────────────────────────────────────
# Not removed (2026-12-13): the binary was a plain file the vendor's installer
# wrote, with no marker, no link into the Nix store and no label to tie it to
# this flake, and ~/.config/twg is the user's own login. Anything that cannot
# be proved ours stays, and one line says so; the line repeats while they exist.
for p in "$HOME/.local/bin/twg" "$HOME/.config/twg"; do
  if [ -e "$p" ] || [ -L "$p" ]; then
    say "left ~${p#"$HOME"} in place (nothing shows this flake installed it; delete it by hand if you do not use it)"
  fi
done

# ── agent-screen (BetterDisplay era) ─────────────────────────────────────────
# The old script's names are exact: the new tool's state is
# ~/.local/state/agentic-screens and its install record is
# ~/.local/state/system-config/agentic-screens, neither of which matches these.
as_state="$HOME/.local/state/system-config"
remove_path "$as_state/agent-screen"
remove_path "$as_state/agent-screen.json"
remove_path "$as_state/agent-screen-selftest.tsv"
unset as_state

exit 0
