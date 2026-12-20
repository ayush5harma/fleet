#!/usr/bin/env bash
# claude-plugins-ensure: make sure the MARKETPLACE plugins this flake
# declares (hosts/common/home/claude-dev.nix's `marketplacePlugins`) are
# installed, without this repo becoming a second writer on state Claude Code
# owns. See the header
# of claude-dev.nix's `packs` list, which is the OTHER kind of plugin (a
# folder under ~/.claude/skills carrying its own .claude-plugin/plugin.json,
# auto-loaded with no marketplace involved at all) this repo also declares.
#
#   claude-plugins-ensure '<marketplace-json>' <plugin@marketplace> [...] \
#       [--absent <plugin@marketplace> [...]]
#
# marketplace-json: {"<slug>":"<owner>/<repo>", ...} -- the GitHub repo
# behind every marketplace slug any declared plugin names, so an unknown
# marketplace can be added before its plugin is installed.
#
# --absent: plugins the flake no longer wants (2026-11-30: warp@claude-code-
# warp). A declaration that is merely deleted leaves the plugin installed
# for ever, because the install path above never uninstalls, so removal is
# declared too: a plugin on this list that is installed at user scope is
# uninstalled through `claude plugin uninstall --scope user`, and its
# marketplace is then removed (`claude plugin marketplace remove --scope
# user`, and once more with no scope if the user settings no longer declare
# it) when it is known AND nothing installed at any scope still comes from
# it and no declared plugin names it. A project-scope copy installed from
# $HOME is uninstalled too (`--scope project`, run from $HOME); a project-scope
# copy at any other path is that repo's and stays, with its marketplace. Same bounds and the same never-fatal
# rule as the install path; a plugin already gone costs one jq read. Leave an
# id here for as long as a Mac might still carry the plugin, then delete it.
#
# WHY NOT WRITE THE STATE DIRECTLY. A marketplace plugin is tracked in
# ~/.claude/plugins/{known_marketplaces,installed_plugins}.json plus a live
# git clone under ~/.claude/plugins/marketplaces/<name> -- all three owned
# and rewritten by Claude Code's own `claude plugin` CLI (it clones over
# SSH, tags a schema version, records a gitCommitSha). Editing them from Nix
# would be exactly the two-writers hazard this repo refuses everywhere else
# it could arise (secrets.env.age is data the loader never evals; ~/.claude.json
# gets ONE writer at a time via a checked jq merge; the hive's `link_dir`
# refuses to merge across a different Google account's tree). So this script
# never touches those files except to READ them, and drives the vendor's own
# CLI to do every write.
#
# READS FIRST: a plugin already installed at user scope costs one `[ -r ]`
# and one jq call against a local file -- no process spawned, no network --
# which is what keeps a normal switch, on a Mac that already has every
# declared plugin, silent and free. Only an ABSENT plugin costs a
# `claude plugin marketplace add` (skipped when the marketplace is already
# known) and a `claude plugin install --scope user`. Keeping an installed
# plugin at its latest version is NOT this script's job: tools-update.sh
# refreshes every marketplace and runs `claude plugin update` on every
# user-scope plugin on each plain switch (2026-10-26), off activation.
#
# USER SCOPE ONLY, PASSED EXPLICITLY even though it is already the CLI's own
# default: a PROJECT-scope install is that repo's own .claude/settings.json's
# business, the same boundary claude-dev.nix's skills-dir packs already draw
# by living under ~/.claude/skills rather than inside any one project.
#
# ONE CONFIG DIR: CLAUDE_CONFIG_DIR is explicitly UNSET, never set to the
# literal default path (setting it even to the default path selects
# a different, hash-suffixed Keychain item). Unset resolves to ~/.claude,
# the real directory `plugins` names for BOTH identities -- it is a
# `sharedDirs` entry in claude.nix, so ~/.claude-personal/plugins is a
# directory symlink onto this same tree -- so one run here reaches both.
#
# NETWORK, BOUNDED, NEVER FAILS THE SWITCH. Both writing calls reach GitHub
# (a clone for the marketplace, a fetch for the plugin's files), so failure
# is a real, ordinary outcome the way it is for fetch-installers: no
# network, a renamed repo, an interrupted clone. Each is wrapped in
# run_bounded (macOS ships no timeout(1); `claude plugin marketplace add`
# itself reports a 120s internal clone timeout, so 150s here sits comfortably
# past it without doubling as the CLI's own bound) and a failure is one
# printed line naming the plugin and the exit status -- never a nonzero exit
# from this script, matching claude-tcc/artifacts-reconcile/claude-hive: this
# activation step is best-effort infrastructure, not a build input.
#
# NO CONFIRMATION IS EVER ANSWERED ON A DECLARED PLUGIN'S BEHALF. `-y` is
# deliberately never passed: the declared LSP plugins have no
# marketplace-declared command needing one, and a FUTURE plugin that does
# should fail here with a one-line warning -- caught by run_captured's
# `</dev/null`, which turns a wait for input into an immediate failure --
# rather than have this script auto-accept running a command nobody read.
set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/paths.sh
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/log.sh
. "$_LIBDIR/log.sh"
# shellcheck source=lib/proc.sh
. "$_LIBDIR/proc.sh"
# shellcheck source=lib/claude-bin.sh
. "$_LIBDIR/claude-bin.sh"
unset _LIBDIR

LOG="$HOME/.cache/system-config/claude-plugins-ensure.log"
log_init "$LOG"
sc_seed_path

unset CLAUDE_CONFIG_DIR
INSTALLED_JSON="$HOME/.claude/plugins/installed_plugins.json"
KNOWN_JSON="$HOME/.claude/plugins/known_marketplaces.json"

if [ $# -lt 1 ]; then
  echo "claude-plugins-ensure: usage: claude-plugins-ensure '<marketplace-json>' <plugin@marketplace> [...] [--absent <plugin@marketplace> [...]]" >&2
  exit 0
fi
MARKETPLACES_JSON="$1"
shift

# Both arrays can be empty (only --absent ids, or no --absent list at all).
# macOS /bin/bash 3.2 under `set -u` aborts on "${ARR[@]}" of an empty array
# ("unbound variable"), so every expansion below uses ${ARR[@]+"${ARR[@]}"}.
DECLARED=()
ABSENT=()
_in_absent=0
for _arg in "$@"; do
  if [ "$_arg" = "--absent" ]; then
    _in_absent=1
  elif [ "$_in_absent" -eq 1 ]; then
    ABSENT+=("$_arg")
  else
    DECLARED+=("$_arg")
  fi
done
unset _arg _in_absent

if ! command -v jq >/dev/null 2>&1; then
  echo "claude-plugins-ensure: no jq on PATH -- skipping" >&2
  exit 0
fi

if [ ${#DECLARED[@]} -eq 0 ] && [ ${#ABSENT[@]} -eq 0 ]; then
  exit 0
fi

CLAUDE_BIN="$(sc_claude_bin)"

is_installed_user_scope() {
  local plugin="$1"
  [ -r "$INSTALLED_JSON" ] || return 1
  jq -e --arg p "$plugin" \
    '(.plugins[$p] // []) | any(.scope == "user")' \
    "$INSTALLED_JSON" >/dev/null 2>&1
}

is_marketplace_known() {
  local mkt="$1"
  [ -r "$KNOWN_JSON" ] || return 1
  jq -e --arg m "$mkt" 'has($m)' "$KNOWN_JSON" >/dev/null 2>&1
}

repo_for_marketplace() {
  jq -r --arg m "$1" '.[$m] // empty' <<<"$MARKETPLACES_JSON" 2>/dev/null
}

# run_captured <secs> <cmd...>: run_bounded (lib/proc.sh) discards the
# child's stdout/stderr entirely, so redirect them to a temp file INSIDE the
# bounded command -- the same idiom the archive-backfill drive job uses --
# before run_bounded's own >/dev/null ever sees them. </dev/null on the exec
# is what turns any prompt for input (a marketplace-declared command this
# script never answers -y for) into an immediate failure instead of a hang.
run_captured() {
  local secs="$1"; shift
  local out rc=0
  out="$(mktemp "${TMPDIR:-/tmp}/claude-plugins-ensure.XXXXXX")" || { echo ""; return 1; }
  run_bounded "$secs" /bin/bash -c 'exec "$@" </dev/null >"$0" 2>&1' "$out" "$@" || rc=$?
  cat "$out" 2>/dev/null
  rm -f "$out"
  return "$rc"
}

# Anything installed at ANY scope that still comes from <marketplace>, or any
# declared plugin that names it, keeps the marketplace in place.
marketplace_in_use() {
  local mkt="$1" d
  for d in ${DECLARED[@]+"${DECLARED[@]}"}; do
    [ "${d##*@}" = "$mkt" ] && return 0
  done
  [ -r "$INSTALLED_JSON" ] || return 1
  jq -e --arg m "$mkt" '(.plugins // {}) | keys | any(endswith("@" + $m))' \
    "$INSTALLED_JSON" >/dev/null 2>&1
}

# A project-scope copy is the flake's business ONLY when it was installed from
# $HOME (a hand install made from ~, which is how the personal Mac got a second copy of
# warp): a copy at any other path is that repo's own, so it stays, and keeps
# the marketplace in use through marketplace_in_use.
is_installed_project_scope_at_home() {
  local plugin="$1"
  [ -r "$INSTALLED_JSON" ] || return 1
  jq -e --arg p "$plugin" --arg h "${HOME%/}" \
    '(.plugins[$p] // []) | any(.scope == "project" and ((.projectPath // "") | rtrimstr("/")) == $h)' \
    "$INSTALLED_JSON" >/dev/null 2>&1
}

# uninstall_absent <plugin> <scope> [<dir to run from>]: one bounded uninstall,
# one warning on failure, rc 1 when it did not go. A project-scope uninstall
# acts on the project of its working directory, hence the dir.
uninstall_absent() {
  local plugin="$1" scope="$2" dir="${3:-.}" out rc
  out="$(cd "$dir" && run_captured 60 "$CLAUDE_BIN" plugin uninstall "$plugin" --scope "$scope" --json)"; rc=$?
  log "uninstall $plugin --scope $scope (rc=$rc): $out"
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 124 ]; then
      echo "claude-plugins-ensure: uninstalling '$plugin' ($scope scope) is still running past 60s -- killed, retried at the next switch" >&2
    else
      echo "claude-plugins-ensure: could not uninstall '$plugin' ($scope scope), exit $rc -- see $LOG" >&2
    fi
    return 1
  fi
  echo "claude-plugins-ensure: uninstalled $plugin ($scope scope)"
}

remove_absent() {
  local plugin mkt out rc d declared_too failed
  for plugin in ${ABSENT[@]+"${ABSENT[@]}"}; do
    case "$plugin" in
      *@*) : ;;
      *)
        echo "claude-plugins-ensure: absent '$plugin' has no @marketplace suffix -- skipping" >&2
        continue
        ;;
    esac
    declared_too=0
    for d in ${DECLARED[@]+"${DECLARED[@]}"}; do
      [ "$d" = "$plugin" ] && declared_too=1
    done
    if [ "$declared_too" -eq 1 ]; then
      echo "claude-plugins-ensure: '$plugin' is both declared and absent -- keeping it" >&2
      continue
    fi
    mkt="${plugin##*@}"

    failed=0
    if is_installed_user_scope "$plugin"; then
      uninstall_absent "$plugin" user || failed=1
    fi
    if is_installed_project_scope_at_home "$plugin"; then
      uninstall_absent "$plugin" project "$HOME" || failed=1
    fi
    [ "$failed" -eq 0 ] || continue

    if is_marketplace_known "$mkt" && ! marketplace_in_use "$mkt"; then
      out="$(run_captured 60 "$CLAUDE_BIN" plugin marketplace remove "$mkt" --scope user --json)"; rc=$?
      log "marketplace remove $mkt (rc=$rc): $out"
      # Known but not declared in user settings: the scoped remove refuses
      # (failureCode not_configured) and removes nothing, so the entry stayed
      # known and every switch warned again (the personal Mac, 2026-11-30, the switch
      # after the one whose scoped remove had answered ok). Nothing installed
      # at any scope uses it by this point, so one remove with no scope.
      if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q '"failureCode" *: *"not_configured"'; then
        out="$(run_captured 60 "$CLAUDE_BIN" plugin marketplace remove "$mkt" --json)"; rc=$?
        log "marketplace remove $mkt, no scope (rc=$rc): $out"
      fi
      if [ "$rc" -ne 0 ]; then
        echo "claude-plugins-ensure: could not remove marketplace '$mkt', exit $rc -- see $LOG" >&2
        continue
      fi
      echo "claude-plugins-ensure: removed marketplace $mkt"
    fi
  done
}

remove_absent

for plugin in ${DECLARED[@]+"${DECLARED[@]}"}; do
  case "$plugin" in
    *@*) : ;;
    *)
      echo "claude-plugins-ensure: '$plugin' has no @marketplace suffix -- skipping" >&2
      continue
      ;;
  esac
  mkt="${plugin##*@}"

  if is_installed_user_scope "$plugin"; then
    log "already installed (user scope): $plugin"
    continue
  fi

  if ! is_marketplace_known "$mkt"; then
    repo="$(repo_for_marketplace "$mkt")"
    if [ -z "$repo" ]; then
      echo "claude-plugins-ensure: no repo declared for marketplace '$mkt' (needed by $plugin) -- skipping" >&2
      log "no repo declared for marketplace $mkt, needed by $plugin"
      continue
    fi
    out="$(run_captured 150 "$CLAUDE_BIN" plugin marketplace add "$repo")"; rc=$?
    log "marketplace add $repo (rc=$rc): $out"
    if [ "$rc" -ne 0 ]; then
      if [ "$rc" -eq 124 ]; then
        echo "claude-plugins-ensure: adding marketplace '$mkt' ($repo) is still running past 150s (network?) -- killed; $plugin left uninstalled, retried at the next switch" >&2
      else
        echo "claude-plugins-ensure: could not add marketplace '$mkt' ($repo), exit $rc -- $plugin left uninstalled; see $LOG" >&2
      fi
      continue
    fi
  fi

  out="$(run_captured 150 "$CLAUDE_BIN" plugin install "$plugin" --scope user --json)"; rc=$?
  log "install $plugin (rc=$rc): $out"
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 124 ]; then
      echo "claude-plugins-ensure: installing '$plugin' is still running past 150s (network?) -- killed, retried at the next switch" >&2
    else
      echo "claude-plugins-ensure: could not install '$plugin', exit $rc -- see $LOG" >&2
    fi
    continue
  fi
  echo "claude-plugins-ensure: installed $plugin"
done

exit 0
