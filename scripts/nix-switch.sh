#!/usr/bin/env bash
# nix-switch: update, rebuild and activate this Mac, with output a person can
# read. Replaces the nix-switch alias and the system-update function
# (2026-09-07): one path, always up to date.
#
#   nix-switch                 fast-forward this checkout from origin/main when it is
#                              safe (self-sync.sh) -> flake update -> Determinate Nix
#                              upgrade -> build (as the user) -> preflight + activate
#                              (root) -> tools-update -> start repos.json's repo
#                              sync in the background (clone-repos.sh; the
#                              previous run's report is printed) -> commit the
#                              relocked flake.lock
#   nix-switch --no-update     rebuild what the checkout pins: no checkout sync,
#                              input update, daemon upgrade, tools step, repo sync,
#                              cache push or lock commit. The way to iterate on a
#                              local change. Not offline: activation still installs
#                              the declared vendor apps, and still runs tools-update
#                              when it last ran over 24 hours ago, a side-project
#                              input moved, or vault or pymobiledevice3 is missing
#                              (each with its sc.features toggle on). Warns when
#                              the nixpkgs pin last moved over 7 days ago or
#                              Determinate Nix has a newer release
#                              (SC_SWITCH_STALE_DAYS; 0 is off)
#   nix-switch --gui-auth      authenticate the root steps through the macOS
#                              administrator dialog instead of sudo -- automatic
#                              when there is no terminal to type a password into
#                              (a Claude session, an automation)
#   nix-switch --tools         refresh the external tools even on --no-update
#                              (Claude Code, gcloud, aws, the menubar apps)
#   nix-switch --no-commit-lock  leave a relocked flake.lock in the working tree
#                              instead of committing it
#   nix-switch --dry-run       print what each step WOULD do and stop before the
#                              first root call: no update, no build, no switch,
#                              no tools, no commit
#   nix-switch --this-checkout build the checkout the shell is in even when it
#                              is not a worktree of the declared clone
#                              (SC_SYSTEM_REPO); without it such a checkout is
#                              refused, since its scripts would run as root
#   nix-switch --verbose       every line of the switch; the default dims the
#                              indented detail. The full log is always written to
#                              ~/.cache/system-config/nix-switch.log (a build nom
#                              drew is there as nix's own JSON lines)
#
# On a terminal, sudo is asked for once, FIRST (Touch ID or password), and each
# running step shows one live line: spinner, elapsed time, a bar once Nix has
# said how much it will build and fetch, and what it is doing right now.
#
# "Every nix-switch should update everything" (the owner, 2026-09-20). Three
# gaps were measured that evening and closed here. The side-project inputs
# carried their rev in the URL, so `nix flake update` could not move them at
# all -- they follow their default branch now (flake.nix). The tools step was
# 24h-cached on THIS path as well as in activation, so a switch that installed
# a new tool did not run it -- the plain switch runs it every time now. And the
# relocked flake.lock was left uncommitted, so "updated" stopped at this Mac --
# scripts/relock-commit.sh records it.
#
# The checkout switched is the one you are in when it is a system-config
# checkout (a worktree included), else the declared SC_SYSTEM_REPO.
#
# It may be a flake of your own (template/starter): a flake that builds on
# fleet and holds none of its scripts. That flake is built, updated and
# committed like any checkout; the scripts this command runs come from the
# fleet tree it was installed from, and after activation from the new
# generation's (SC_SCRIPTS_DIR).
#
# Order of the update steps is load-bearing: the Determinate self-upgrade
# rewrites /etc/zshenv in place (a real file over nix-darwin's symlink), so it
# runs BEFORE the switch, which re-links the file; running it last left every
# following rebuild aborting with "Unexpected files in /etc". The preflight
# (etc-preflight.sh) covers the other writer of that file, an MDM agent on the
# work Mac. External tools (tools-update) come last because they live outside
# Nix and read the profile the switch just installed.
#
# The root steps run as ONE block (one password, one dialog): daemon upgrade,
# preflight, then exactly what `darwin-rebuild switch` does after its build --
# set the system profile to the closure and run its activate script. The
# closure is built as the user, so root never evaluates the flake and never
# opens a git checkout it does not own (libgit2 refuses one: "repository path
# ... is not owned by current user", the first dialog run, 2026-09-07).
# The one root step outside the block is a first switch's fleet-cache fetch
# (below): root realises a derivation the user already evaluated, from /, and
# still opens no checkout.

# Variables below are read by scripts/lib/switch-ui.sh (the summary, the step
# bookkeeping), which a lint run that does not follow `source` cannot see.
# shellcheck disable=SC2034
set -uo pipefail

# Before anything is looked up: the installed copy on a Mac with no paths.env
# answered --help with "no checkout is declared" (2026-12-27).
for _a in "$@"; do
  case "$_a" in -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;; esac
done

# SC_PATHS_ENV names another rendering of paths.env, the same seam as
# lib/paths.sh's sc_load_paths: tests point it at a scratch file so a managed
# Mac's own SC_SYSTEM_REPO and SC_HOST cannot override theirs. Unset in
# production, where it is the live /etc copy.
# shellcheck disable=SC1090
[ -r "${SC_PATHS_ENV:-/etc/system-config/paths.env}" ] && . "${SC_PATHS_ENV:-/etc/system-config/paths.env}"
REPO="${SC_SYSTEM_REPO:-}"
# Before a first switch there is no paths.env. The checkout is then the one
# this script was run from (the first-run script runs <clone>/scripts/nix-switch.sh),
# never a guess at somebody's clone path; the store copy behind ~/.local/bin
# is no checkout.
if [ -z "$REPO" ]; then
  _self="$(cd "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")/.." 2>/dev/null && pwd -P)" || _self=""
  case "$_self" in
    ""|/nix/store/*) ;;
    *) [ -f "$_self/flake.nix" ] && REPO="$_self" ;;
  esac
  unset _self
fi
if [ -z "$REPO" ]; then
  echo "nix-switch: no checkout is declared (SC_SYSTEM_REPO in paths.env) and this script is not inside one; run it as <your clone>/scripts/nix-switch.sh" >&2
  exit 1
fi
# Inside a checkout (a task worktree, say), that checkout is the target --
# but only a worktree of the DECLARED clone (security review r3, M2,
# 2026-12-05). Until then any directory that looked like this repository
# became REPO: its nix-switch.sh was exec'd, its libraries sourced and its
# etc-preflight run as root, so typing `nix-switch` inside a fork or a PR
# branch under review ran that code before asking for the password it then
# used. Same repository = the same git common directory as SC_SYSTEM_REPO.
# Any other checkout needs --this-checkout, said out loud. With no declared
# clone (a fresh Mac before its first switch wrote paths.env) the checkout is
# taken as before: there is nothing yet to compare it with.
_this=0
for _a in "$@"; do [ "$_a" = "--this-checkout" ] && _this=1; done
_top="$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null || true)"
# A settings folder in iCloud (owner.nix cloud.config) is no checkout, so git
# names no top there. The folder itself is the target when --this-checkout
# says so: how bootstrap.sh makes a Mac's first switch from one (2026-12-26).
if [ -z "$_top" ] && [ "$_this" -eq 1 ] && grep -q 'mkFleet' "$PWD/flake.nix" 2>/dev/null; then
  _top="$(pwd -P)"
fi
# WHAT COUNTS AS A CHECKOUT HERE (2026-12-26). fleet or a fork has
# hosts/common. A flake of one's own has not: it is any worktree of the
# declared clone, or a flake that calls mkFleet when the declared clone is
# itself one or --this-checkout asks. Every other directory with a flake.nix
# (a project's own) leaves the declared clone as the target, as before.
if [ -n "$_top" ] && [ -f "$_top/flake.nix" ] && [ "$_top" != "$REPO" ]; then
  _common_here="$(cd "$_top" && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)"
  _common_repo="$( [ -e "$REPO/.git" ] && cd "$REPO" && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)"
  _same=0
  [ -n "$_common_here" ] && [ "$_common_here" = "$_common_repo" ] && _same=1
  _kind=""
  if [ -d "$_top/hosts/common" ]; then _kind=fleet
  elif [ "$_same" -eq 1 ]; then _kind=own
  elif grep -q 'mkFleet' "$_top/flake.nix" 2>/dev/null \
       && { [ "$_this" -eq 1 ] || [ ! -d "$REPO/hosts/common" ]; }; then _kind=own
  fi
  if [ -n "$_kind" ]; then
    if [ -z "${SC_SYSTEM_REPO:-}" ] || [ "$_this" -eq 1 ] || [ "$_same" -eq 1 ]; then
      REPO="$_top"
    else
      printf 'nix-switch: %s is not a worktree of the declared clone %s.\n' "$_top" "$REPO" >&2
      if [ "$_kind" = fleet ]; then
        printf '  Its scripts would run here, some as root. To build THAT checkout anyway, run: nix-switch --this-checkout\n' >&2
      else
        printf '  What it declares would be activated as root. To build THAT checkout anyway, run: nix-switch --this-checkout\n' >&2
      fi
      printf '  To build the declared clone, run nix-switch from outside this checkout.\n' >&2
      exit 2
    fi
  fi
  unset _common_here _common_repo _same _kind
fi
unset _top _this _a
# ONE VERSION OF THE DRIVER AND ITS LIBRARIES (PR #212 review, L12). The
# installed nix-switch is a symlink into the store, while the libraries below
# (lib/nix-gc.sh, lib/switch-ui.sh, lib/proc.sh) come from the checkout being
# switched, and each calls the other's functions and shares its state. A store
# driver run in a worktree that predates switch-ui.sh exited 1 ("switch-ui.sh
# not found"), and every PR that touches either side would run version N
# against N+1 once. So the checkout's own driver runs; SC_SWITCH_EXEC stops a
# loop should that copy not resolve to itself.
# hosts/common: only fleet or a fork carries a driver of its own. A scripts/
# directory in a flake of one's own is not fleet's and is never run.
if [ -z "${SC_SWITCH_EXEC:-}" ] && [ -d "$REPO/hosts/common" ] && [ -r "$REPO/scripts/nix-switch.sh" ] \
   && ! [ "$0" -ef "$REPO/scripts/nix-switch.sh" ]; then
  export SC_SWITCH_EXEC=1
  exec "${BASH:-bash}" "$REPO/scripts/nix-switch.sh" "$@"
fi
unset SC_SWITCH_EXEC
HOST="${SC_HOST:-$(scutil --get HostName 2>/dev/null || hostname -s)}"
LOG="$HOME/.cache/system-config/nix-switch.log"
# The built closure is kept alive by this out-link (an indirect GC root under
# /nix/var/nix/gcroots/auto) until activation has set the system profile,
# which roots it for good. `--no-link` left it unrooted, and on 2026-09-08
# Determinate nixd's own garbage collector ("determinate_nixd::gc: Garbage
# collected 1000000000 bytes" in /var/log/determinate-nix-daemon.log) took it
# 37 minutes after the build while the administrator dialog was still waiting
# for a password, and the root block failed with "path ... is required, but
# there is no substituter that can build it". The link is replaced by the
# next switch, so it never pins more than one closure.
RESULT_LINK="$HOME/.cache/system-config/nix-switch.result"
UPDATE=1 GUI=0 VERBOSE=0 TOOLS=0 COMMIT_LOCK=1 DRYRUN=0
for a in "$@"; do
  case "$a" in
    --no-update) UPDATE=0 ;;
    --gui-auth)  GUI=1 ;;
    --verbose)   VERBOSE=1 ;;
    --tools)     TOOLS=1 ;;
    --no-commit-lock) COMMIT_LOCK=0 ;;
    --dry-run)   DRYRUN=1 ;;
    --this-checkout) ;;   # read before the re-exec above
    *) echo "nix-switch: unknown flag $a" >&2; exit 2 ;;
  esac
done
# From a root shell it would build and write this user's files as root.
case "$(id -u)" in [1-9]*) ;; *) echo "nix-switch: run it as yourself, not as root: it asks for root when it needs it" >&2; exit 1 ;; esac
# -e, not -d: a git worktree's .git is a FILE naming its gitdir (the header promises a worktree works; 2026-09-09).
# No .git at all: a settings folder of plain files, built as it stands.
SETTINGS_FOLDER=0
if [ ! -e "$REPO/.git" ]; then
  if [ -f "$REPO/flake.nix" ] && [ ! -d "$REPO/hosts/common" ]; then SETTINGS_FOLDER=1
  else echo "nix-switch: no checkout at $REPO" >&2; exit 1; fi
fi
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:$HOME/.nix-profile/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

# NO AUTO-GC INSIDE THIS RUN'S NIX CALLS (2026-10-07). With the disk under the
# daemon's min-free (10 GiB; 5.7 GiB were free on the work Mac), every daemon
# connection starts an auto-GC, and that GC streams one "deleting '...'" line
# per path back to the client. `nix flake update` deadlocked on it: the client
# blocked writing a downloaded tarball into the daemon (RemoteStore::addToStore),
# the daemon's main thread blocked in autoGC(sync) waiting for the GC, and the
# GC thread blocked writing its log to the client that was not reading --
# 0% CPU on all three, no output, forever (stacks sampled 2026-10-07; three
# switches on 2026-10-06 were killed sitting on their first step). Where it did
# not deadlock it still cost: one evaluation took 3m44s, two futile GCs of
# ~5,000 paths each, against 7.7s with this override. The user is a trusted
# user, so the client forwards the setting to its daemon worker. The safety
# net it replaced is kept, once and visibly: see "Disk headroom" below.
# The daemon itself runs with min-free = 0 since the same day
# (hosts/common/default.nix); the override stays for the switch that first
# applies that, and for a host still on the old setting. The floor and target
# the daemon used to carry are lib/nix-gc.sh's now. An older checkout runs its
# own older driver (the re-exec above), so the library is always there.
# WHOSE scripts/ (2026-12-26). The checkout is what gets built. Fleet's
# scripts are in it only when it is fleet or a fork; a flake of one's own has
# none, so they come from the tree this command was installed from.
# lib/checkout-layout.sh says how that tree is found from a copy in
# ~/.local/bin.
OWN_FLAKE=0
FLEET_SCRIPTS="$REPO/scripts"
_selfdir="$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")"
if [ -r "$_selfdir/lib/checkout-layout.sh" ]; then
  # shellcheck source=lib/checkout-layout.sh
  . "$_selfdir/lib/checkout-layout.sh"
  if [ "$SETTINGS_FOLDER" -eq 1 ]; then sc_cloud_reads_on "$0" "$@"; fi
  if sc_own_flake "$REPO"; then
    OWN_FLAKE=1
    FLEET_SCRIPTS="$(sc_fleet_scripts "$REPO")"
    if ! sc_scripts_complete "$FLEET_SCRIPTS"; then
      echo "nix-switch: $REPO is a flake of your own, and fleet's scripts were not found beside this command or in paths.env (SC_SCRIPTS_DIR)." >&2
      echo "  Switch once with: sudo darwin-rebuild switch --flake $(printf %q "$REPO#$HOST")" >&2
      exit 1
    fi
  fi
elif [ ! -d "$REPO/hosts/common" ]; then
  # A copy of this script with no library beside it cannot tell whose scripts/
  # a checkout without fleet's tree holds, so none of them is read.
  FLEET_SCRIPTS="$_selfdir"
fi
unset _selfdir
for _lib in nix-gc.sh switch-ui.sh switch-stale.sh proc.sh; do
  [ -r "$FLEET_SCRIPTS/lib/$_lib" ] || { echo "nix-switch: $FLEET_SCRIPTS/lib/$_lib is missing" >&2; exit 1; }
done
unset _lib
# shellcheck source=lib/nix-gc.sh
. "$FLEET_SCRIPTS/lib/nix-gc.sh"
# Only while the daemon does not carry the setting itself (2026-12-12): the
# primary user is a trusted user only where sc.features.nixTrustedUser is on,
# and for anyone else the daemon ignores a client's min-free and says so in a
# warning on every nix call of the switch. With `min-free = 0` in the daemon's
# own file the override changes nothing, so it is left out.
# NIX_SWITCH_DAEMON_CONF is the test's seam.
if ! grep -qx 'min-free = 0' "${NIX_SWITCH_DAEMON_CONF:-/etc/nix/nix.custom.conf}" 2>/dev/null; then
  export NIX_CONFIG="${NIX_CONFIG:+$NIX_CONFIG
}min-free = 0"
fi
mkdir -p "$(dirname "$LOG")"
if [ -f "$LOG" ] && [ "$(/usr/bin/stat -f %z "$LOG" 2>/dev/null || echo 0)" -gt 5242880 ]; then mv "$LOG" "$LOG.1"; fi

# Per-phase timings, collected warnings, the nom build view and the summary
# (issue #199) live in the library; the drawing below stays here.
# shellcheck source=lib/switch-ui.sh
. "$FLEET_SCRIPTS/lib/switch-ui.sh"
# shellcheck source=lib/switch-stale.sh
. "$FLEET_SCRIPTS/lib/switch-stale.sh"
SUM_DIR="$(mktemp -d "${TMPDIR:-/tmp}/nix-switch-sum.XXXXXX")"

# ── Presentation ─────────────────────────────────────────────────────────────
# FANCY is colour AND box-drawing: a terminal, NO_COLOR unset. Anything else (a
# log, CI, a pipe, a Claude session) gets plain ASCII with no escapes, so a
# grep or a diff of two logs reads the same text a person did.
FANCY=0
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-}" != dumb ]; then
  FANCY=1
  B=$'\033[1m' D=$'\033[2m' R=$'\033[0m' Y=$'\033[33m' G=$'\033[32m' RD=$'\033[31m' C=$'\033[36m'
  OKM=✔ FAILM=✘ BAR_ON=█ BAR_OFF=░
else
  B="" D="" R="" Y="" G="" RD="" C=""
  OKM=ok FAILM=FAILED BAR_ON=# BAR_OFF=-
fi
# LIVE: on a terminal each running step owns ONE status line, redrawn in place
# a few times a second -- spinner, elapsed time, a bar once Nix has said how
# much it will build and fetch, and what it is doing right now. Nix prints
# nothing while it evaluates or waits on its store, and minutes of that silence
# is what read as "stuck" (2026-10-07). Finished sub-steps that took real time
# stay on screen with their duration; the chatter is only ever on the live
# line (and in the log). A pipe (a Claude session) gets plain lines, as before.
# bash 4+ because a `read` that times out must keep the partial line it read.
LIVE=0
[ -t 1 ] && [ "${TERM:-}" != dumb ] && [ "${BASH_VERSINFO[0]:-3}" -ge 4 ] && LIVE=1
SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
[ "$FANCY" -eq 1 ] || SPIN=('-' '\' '|' '/')
T0=$SECONDS
T0_EPOCH="$(date +%s)"
# A run the checkout sync handed over to (see "Checkout" below) is the same
# switch: its clock, and the tools-stamp comparison, start where that one did.
if [ -n "${SC_SWITCH_SYNCED:-}" ] && [ -n "${SC_SWITCH_T0_EPOCH:-}" ]; then
  T0=$((T0 - (T0_EPOCH - SC_SWITCH_T0_EPOCH))) T0_EPOCH=$SC_SWITCH_T0_EPOCH
fi
STEP=0
# The steps #200 added (PR #213), through the seam #199 left for them: Repos on
# every run (skipped on --no-update, like the tools step), Checkout only on an
# updating run (like the inputs). --dry-run counts the same list.
register_step
[ "$UPDATE" -eq 1 ] && register_step
# The binary-cache push (sc.cache.push, hosts/common/cache.nix): a step only
# on a Mac that turned it on, and like the repos never on --no-update. Read
# from the generation that is running, so the switch that first turns it on
# pushes from the next one.
CACHE_PUSH_ENV="${SC_CACHE_PUSH_ENV:-/etc/system-config/cache-push.env}"
cache_push_wanted() { [ "$UPDATE" -eq 1 ] && [ -r "$CACHE_PUSH_ENV" ] && [ -r "$FLEET_SCRIPTS/cache-push.sh" ]; }
cache_push_wanted && register_step
TOTAL=5; [ "$UPDATE" -eq 1 ] && TOTAL=7
TOTAL=$((TOTAL + EXTRA_STEPS))
fmt_elapsed() {   # $1 = variable to set, $2 = start, in $SECONDS
  local s=$((SECONDS - $2))
  if [ "$s" -lt 60 ]; then printf -v "$1" '%ds' "$s"; else printf -v "$1" '%dm%02ds' $((s / 60)) $((s % 60)); fi
}
elapsed() { local e; fmt_elapsed e "$1"; printf '%s\n' "$e"; }
# One width for every rule: a header, the summary.
RULE_W=64
rule_fill() {   # $1 = variable to set, $2 = width: a run of box-drawing dashes
  local i out=""
  for ((i = 0; i < $2; i++)); do out+="━"; done
  printf -v "$1" '%s' "$out"
}
# "[3/7] Build" in plain text; on a FANCY terminal the same words behind a
# heavy rule that runs out to RULE_W.
rule_line() {   # $1 = label
  local fill pad=$((RULE_W - ${#1} - 4))
  [ "$FANCY" -eq 1 ] || { printf '\n== %s ==\n' "$1"; return 0; }
  [ "$pad" -lt 3 ] && pad=3
  rule_fill fill "$pad"
  printf '\n%s━━%s %s%s%s %s%s%s\n' "$C" "$R" "$B" "$1" "$R" "$D" "$fill" "$R"
}
step_header() {
  if [ "$FANCY" -eq 1 ]; then rule_line "[$1/$TOTAL] $2"; else printf '\n[%d/%d] %s\n' "$1" "$TOTAL" "$2"; fi
}
# banner <name> [phase]: open the next step. phase is one of "update inputs",
# "build", "activate" (the root block marks its own stages) or the default
# "post-steps", which is all a new late step needs to say.
banner() {
  step_close
  STEP=$((STEP+1)); CUR_NAME="$1" CUR_PHASE="${2:-post-steps}" CUR_T0=$SECONDS
  step_header "$STEP" "$1"; printf '%s\n' "==> $1 ($(date '+%H:%M:%S'))" >>"$LOG"
}
done_line() { printf '%s  %s%s\n' "$D" "$1" "$R"; }
step_ok() { printf '  %s%s%s %s\n' "$G" "$OKM" "$R" "$1"; }

# Renderer state. render() is the tail of a pipeline, so it runs in a subshell:
# every call starts from these values and nothing it sets leaks back.
L_T0=$SECONDS L_SHOWN=0 L_SPIN=0 L_WHAT="" L_KEY="" L_COLS=80
B_TOTAL=0 B_DONE=0 F_TOTAL=0 F_DONE=0 GC_N=0 SEC="" SEC_T0=0 SEC_KEEP=0
R_N=0 R_NAME="" R_T0=0   # the root block's stages (run_root_block)
live_clear() { if [ "$L_SHOWN" -eq 1 ]; then printf '\r\033[K'; L_SHOWN=0; fi; return 0; }
live_draw() {   # $1 = "tick" redraws even when nothing changed (the spinner)
  [ "$LIVE" -eq 1 ] || return 0
  local key="$SECONDS|$L_WHAT|$B_DONE|$F_DONE" e bar="" i fill room
  local total=$((B_TOTAL + F_TOTAL)) n=$((B_DONE + F_DONE)) what="${L_WHAT:-working}"
  [ "${1:-}" != tick ] && [ "$L_SHOWN" -eq 1 ] && [ "$key" = "$L_KEY" ] && return 0
  L_KEY="$key"
  fmt_elapsed e "$L_T0"
  if [ "$total" -gt 0 ]; then
    [ "$n" -gt "$total" ] && n=$total
    fill=$((10 * n / total))
    for ((i = 0; i < 10; i++)); do if [ "$i" -lt "$fill" ]; then bar+="$BAR_ON"; else bar+="$BAR_OFF"; fi; done
    bar="$bar $n/$total  "
  fi
  room=$((L_COLS - 8 - ${#e} - ${#bar})); [ "$room" -lt 12 ] && room=12
  printf '\r\033[K  %s%s %s%s  %s%s%s%s' "$C" "${SPIN[L_SPIN % ${#SPIN[@]}]}" "$e" "$R" "$bar" "$D" "${what:0:room}" "$R"
  L_SPIN=$((L_SPIN + 1)) L_SHOWN=1
}
out() { live_clear; printf '%s\n' "$1"; }
# A sub-step: a tools-update "==>" section, a home-manager "Activating x", a
# nix-darwin "setting up x...". Its duration always goes to the log; on screen
# it stays as one line when it is a tools section or took 3s or more.
sec_close() {
  [ -n "$SEC" ] || return 0
  local e s=$((SECONDS - SEC_T0))
  fmt_elapsed e "$SEC_T0"
  printf '%s\n' "--- $SEC: ${s}s" >&3
  if [ "$LIVE" -eq 1 ] && [ "$VERBOSE" -eq 0 ] && { [ "$SEC_KEEP" -eq 1 ] || [ "$s" -ge 3 ]; }; then
    out "  ${D}·${R} $SEC ${D}$e${R}"
  fi
  SEC=""
}
sec_open() { sec_close; SEC="$1" SEC_T0=$SECONDS SEC_KEEP="$2" L_WHAT="$1"; }
# Root-block stage markers (`@@ name`, `@@ done`; `@@ rc=` is read back from
# the log by run_root_block).
stage_line() {
  local l="$1" e
  case "$l" in
    "@@ rc="*) ;;
    "@@ done") sec_close; fmt_elapsed e "$R_T0"; out "  ${G}${OKM}${R} $R_NAME ${D}· $e${R}"
               # The daemon upgrade is the update half of the root block.
               if [ "$R_NAME" = "Determinate Nix" ]; then phase_record "update inputs" $((SECONDS - R_T0)) "$R_NAME"
               else phase_record activate $((SECONDS - R_T0)) "$R_NAME"; fi ;;
    *) sec_close; R_N=$((R_N + 1)) R_NAME="${l#@@ }" R_T0=$SECONDS
       live_clear; step_header "$R_N" "$R_NAME"
       L_T0=$SECONDS B_TOTAL=0 B_DONE=0 F_TOTAL=0 F_DONE=0 L_WHAT="" ;;
  esac
}
# What is happening now, for the live line.
track_line() {
  local l="$1" n o
  case "$l" in
    "these "*" derivations will be built:"*) n="${l#these }"; B_TOTAL="${n%% *}" ;;
    "this derivation will be built:"*)       B_TOTAL=1 ;;
    "these "*" paths will be fetched"*|"this path will be fetched"*)
      case "$l" in "this "*) F_TOTAL=1 ;; *) n="${l#these }"; F_TOTAL="${n%% *}" ;; esac
      warn_unpacked "$l" ;;
    "building '/nix/store/"*)
      B_DONE=$((B_DONE + 1)); n="${l#building \'/nix/store/}"; n="${n:33}"; L_WHAT="building ${n%%.drv\'*}" ;;
    "copying path '/nix/store/"*)
      F_DONE=$((F_DONE + 1)); n="${l#copying path \'/nix/store/}"; n="${n:33}"; L_WHAT="fetching ${n%%\'*}" ;;
    "unpacking '"*)
      n="${l#unpacking \'}"; n="${n%%\'*}"; n="${n#github:}"; n="${n#https://api.flakehub.com/f/pinned/}"; n="${n#https://flakehub.com/f/}"
      o="${n%%/*}"; n="${n#*/}"; L_WHAT="fetching $o/${n%%/*}" ;;
    "deleting '/nix/store/"*) GC_N=$((GC_N + 1)); L_WHAT="collecting garbage · $GC_N paths deleted" ;;
    "==> "*)                                    sec_open "${l#==> }" 1 ;;
    "Activating "*|"setting up "*|"configuring "*|"Updating "*) sec_open "${l%...}" 0 ;;
    # Indented detail is hidden without --verbose, so it is what the live line
    # shows; a top-level line is printed, and echoing it here would say it twice.
    *$'\033'*|"  /nix/store/"*) ;;
    # A parallel.sh group (#207) replays each step after the fact; its last line
    # carries the step's real duration, so the section closes with that.
    "  [parallel] "*) n="${l%s}"; n="${n##* }"; case "$n" in ''|*[!0-9]*) ;; *) SEC_T0=$((SECONDS - n)); sec_close ;; esac ;;
    " "*) n="${l#"${l%%[! ]*}"}"; [ -n "$n" ] && L_WHAT="${SEC:+$SEC · }$n" ;;
  esac
  return 0
}
# The disk check that auto-GC used to be: a fetch that will not fit says so
# before it starts rather than as ENOSPC halfway through.
warn_unpacked() {
  local need free
  need="$(printf '%s\n' "$1" | awk 'match($0, /[0-9.]+ [KMGT]iB unpacked/) {
      split(substr($0, RSTART, RLENGTH), a, " "); m = 1
      if (a[2] == "KiB") m = 1024; else if (a[2] == "MiB") m = 1048576
      else if (a[2] == "GiB") m = 1073741824; else if (a[2] == "TiB") m = 1099511627776
      printf "%d\n", a[1] * m }')"
  free="$(nix_store_free_bytes)"
  [ -n "$need" ] && [ -n "$free" ] && [ "$need" -gt "$free" ] || return 0
  out "  ${Y}WARNING: this fetch unpacks $(human_bytes "$need") and /nix has $(human_bytes "$free") free — it may run out of space${R}"
}
# Colour the switch's own output: warnings loud, detail dim (hidden without
# --verbose), nix's build chatter hidden, ANSI-coloured lines (the pending
# checklist) untouched.
render_line() {
    local l="$1"
    printf '%s\n' "$l" >&3
    case "$l" in "@@ "*) stage_line "$l"; return 0 ;; esac
    # A progress meter redraws with CRs; only its latest state is worth a line.
    l="${l##*$'\r'}"
    track_line "$l"
    case "$l" in
      *$'\033'*)                        out "$l" ;;
      *"error:"*|*ERROR*|*FAILED*)      warn_note "$l"; out "  $RD! $l$R" ;;
      *WARNING*|*"NOTE:"*)              warn_note "$l"; out "  $Y$l$R" ;;
      "building '"*|"copying path"*|"these "*|"this "*" will be "*|"warning: Git tree"*|"warning: updating lock file"*|"evaluating"*|"unpacking"*|"querying"*|"downloading"*|"deleting '"*|"running auto-GC"*|"finding garbage"*|"deleting garbage"*|"deleting unused links"*)
                                        [ "$VERBOSE" -eq 1 ] && out "  $D$l$R" ;;
      "warning: "*|"evaluation warning: "*) warn_note "$l"; out "  $Y$l$R" ;;
      "==> "*|"Activating "*|"setting up "*|"configuring "*|"Updating "*)
                                        { [ "$LIVE" -eq 0 ] || [ "$VERBOSE" -eq 1 ]; } && out "  $l" ;;
      " "*)                             [ "$VERBOSE" -eq 1 ] && out "  $D$l$R" ;;
      "")                               : ;;
      *)                                if [ "$LIVE" -eq 1 ]; then out "  $D$l$R"; else out "  $l"; fi ;;
    esac
    return 0
}
render() {
  local l buf="" rc
  exec 3>>"$LOG"
  L_T0=$SECONDS
  [ "$LIVE" -eq 1 ] && L_COLS="$(tput cols 2>/dev/null || echo 80)"
  while :; do
    if [ "$LIVE" -eq 1 ]; then
      IFS= read -r -t 0.25 l; rc=$?
      # Timed out: keep the partial line, move the spinner, wait again.
      if [ "$rc" -gt 128 ]; then buf+="$l"; live_draw tick; continue; fi
    else
      IFS= read -r l; rc=$?
    fi
    l="$buf$l" buf=""
    [ "$rc" -ne 0 ] && [ -z "$l" ] && break
    render_line "$l"
    live_draw
    [ "$rc" -ne 0 ] && break
  done
  sec_close
  live_clear
  exec 3>&-
  # A while loop returns the status of the last command its body ran, which
  # for an indented last line without --verbose is the failed `[ "$VERBOSE"
  # -eq 1 ]` test. Under pipefail that made `tools-update | render` fail after
  # a clean run: the switch printed "tools-update reported a failure" and never
  # wrote the tools stamp (measured on the personal Mac, 2026-09-13). The renderer has
  # nothing to report, so it says so; the producer's status still decides.
  return 0
}

# ── Does the external-tools step run this switch? ────────────────────────────
# It used to be 24h-cached HERE as well as in home-manager's activation, and
# that second cache is what made 2026-09-20's switch install the `agy` step
# and then not run it: `tools-update` had to be run by hand, twice. The plain
# switch runs it EVERY time now, because the owner's rule is that a switch
# updates everything. Measured on the personal Mac 2026-09-20, with nothing to do:
# 1 m 41 s wall, 3.6 s user + 2.9 s system -- version checks over the network,
# not work. Most of it is `gcloud components update`, which contacts Google
# whether or not a component moved, and it is left alone rather than
# re-capped: PR #68 owns the per-tool blocks, and a cap there is its call.
#
# Two narrowings keep that honest. `--no-update` skips this step -- not every
# tools run: activation's own entry still applies its 24h and moved-input gates
# then (2026-12-22) -- and `--tools` forces it back on.
# And when this switch's OWN activation already ran it minutes ago
# (home-manager's toolsUpdate entry, which keeps its 24h gate because a bare
# `darwin-rebuild switch` has no wrapper to do any of this), the stamp it
# touched is newer than this run's start: without that test every switch would
# run tools-update twice, and an unchanged run is 100 s.
TOOLS_STAMP="$HOME/.cache/system-config/tools-update.stamp"
# A marker file: "a switch that will run tools-update itself after activation
# is in progress" (2026-10-07; simplified from pid + `ps` by #199 / F21). Its
# content is the pid, for a human reading it; home-manager's toolsUpdate entry
# only asks whether the file exists and is younger than three hours (the
# cleanup trap removes it, the age bound covers a SIGKILL). It skips: running
# it INSIDE activation (whenever its 24h stamp was stale) did the same work
# the step below would, but earlier -- before setupLaunchAgents, which the
# Usage Meter retirement below has to work around -- and inside the root
# block, holding the maintenance lock for the ~5 min of app builds. Written
# only when tools_wanted says this run will refresh, so `--no-update` (which
# skips the step) leaves the entry its own 24h and moved-input gates.
TOOLS_AFTER="$HOME/.cache/system-config/nix-switch.driver"
TOOLS_WHY=""
src_moved=0
tools_wanted() {
  # Asked on every path, including the skips, because the answer is what the
  # step PRINTS when it runs. scripts/src-inputs-stamp.sh carries the reasoning:
  # the apps built from the side-project inputs (the Safari wrapper above all,
  # whose extension and hub speak one protocol) must not lag the store path the
  # agents already point at.
  if bash "$FLEET_SCRIPTS/src-inputs-stamp.sh" changed; then src_moved=1; else src_moved=0; fi
  if [ "$TOOLS" -eq 1 ]; then TOOLS_WHY="forced by --tools"; return 0; fi
  if [ "$UPDATE" -eq 0 ]; then
    TOOLS_WHY="--no-update runs no tools step of its own; activation runs a stale one (nix-switch --tools forces it)"
    return 1
  fi
  local stamp_m
  stamp_m="$(/usr/bin/stat -f %m "$TOOLS_STAMP" 2>/dev/null || echo 0)"
  if [ "$stamp_m" -ge "$T0_EPOCH" ]; then
    TOOLS_WHY="this switch's own activation already refreshed them"
    return 1
  fi
  TOOLS_WHY="every switch refreshes them"
  return 0
}

# What the two late steps WOULD do, for --dry-run. Both ask the real predicate
# rather than a copy of it, so the preview cannot drift from the run.
tools_plan() {
  if tools_wanted; then
    if [ "$src_moved" -eq 1 ]; then
      done_line "would run tools-update ($TOOLS_WHY; a side-project input moved)"
    else
      done_line "would run tools-update ($TOOLS_WHY)"
    fi
  else
    done_line "would skip tools-update: $TOOLS_WHY"
  fi
}
repos_plan() {
  if [ "$UPDATE" -eq 0 ]; then done_line "would skip: --no-update syncs no repository"; return 0; fi
  done_line "would start clone-repos in the background: clone what repos.json declares and is missing, fast-forward what is clean and behind"
}
lock_plan() {
  if [ "$UPDATE" -eq 0 ]; then done_line "would skip: --no-update never relocks"; return 0; fi
  if [ "$SETTINGS_FOLDER" -eq 1 ]; then done_line "the updated flake.lock would stay in the settings folder; nothing is committed"; return 0; fi
  if [ "$COMMIT_LOCK" -eq 0 ]; then done_line "would skip: --no-commit-lock"; return 0; fi
  bash "$FLEET_SCRIPTS/relock-commit.sh" --repo "$REPO" --dry-run 2>&1 | render
  done_line "a relock commit would be followed by a background prebuild of the new rev, if it changes flake.lock alone and /nix is above the GC floor (scripts/switch-warm.sh)"
}

# ── The flake's copy in iCloud (sc.features.flakeBundle) ─────────────────────
# A flake kept on no git host has one off-machine copy: the bundle in the
# machine's area of iCloud, which a fresh Mac clones (scripts/flake-publish.sh).
# It is written under the Lock step, after the lock commit, so that one
# publish carries the new lock; and on --no-update too, the switch that
# follows an edit. The destination is asked of the paths.env the activation
# just wrote, not of the one sourced at the top (2026-12-26): the switch that
# turns the toggle on publishes, and so does the first switch of a Mac that
# is moving to another flake (--this-checkout), where the old file names
# neither. What is published is the declared clone's committed state,
# whichever checkout was built. Optional in STEP_POLICY and bounded inside
# the script: a cloud folder that does not answer costs a warning here and a
# line of `pending`, never the switch.
flake_copy_value() {
  sed -n "s/^$1='\(.*\)'\$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1
}
flake_copy_plan() {
  [ -n "${SC_FLAKE_BUNDLE:-}" ] && [ -r "$FLEET_SCRIPTS/flake-publish.sh" ] || return 0
  bash "$FLEET_SCRIPTS/flake-publish.sh" --repo "${SC_SYSTEM_REPO:-$REPO}" --to "$SC_FLAKE_BUNDLE" --dry-run 2>&1 | render
}
flake_copy_publish() {
  local to repo out rc line t=$SECONDS
  to="$(flake_copy_value SC_FLAKE_BUNDLE)"
  [ -n "$to" ] && [ -r "$FLEET_SCRIPTS/flake-publish.sh" ] || return 0
  repo="$(flake_copy_value SC_SYSTEM_REPO)"
  out="$(bash "$FLEET_SCRIPTS/flake-publish.sh" --repo "${repo:-$REPO}" --to "$to" 2>&1)"; rc=$?
  printf '%s\n' "$out" >>"$LOG"
  line="$(printf '%s\n' "$out" | grep -v '^flake-publish: note: ' | tail -n 1)"
  line="${line#flake-publish: }"
  if [ "$rc" -eq 0 ]; then step_ok "$line · $(elapsed "$t")"
  else step_failed flake-copy "the flake's copy in iCloud was not written: $line"; fi
  line="$(printf '%s\n' "$out" | sed -n 's/^flake-publish: note: //p' | tail -n 1)"
  [ -z "$line" ] || done_line "$line"
  return 0
}

# ── Root steps as one block ──────────────────────────────────────────────────
# Written to a file so both auth paths run the same text. Output goes to the
# log; the caller renders it live. `@@` lines are step markers for the renderer.
# This staging copy is the USER's, and root never executes it: both paths have
# root install it at a root-only path and compare that copy with the digest
# write_root_block took from the text in memory (run_root_block's comment
# records why).
ROOT_BLOCK="$(mktemp "${TMPDIR:-/tmp}/nix-switch-root.XXXXXX")"
# The lock backup and the two scratch files the summary and the lock commit
# share are created further down, so the cleanup is a function rather than a
# literal: a trap string referencing a variable that is not set yet would fail
# under `set -u` on an early exit.
LOCK_BACKUP="" MOVED_FILE="" DIFF_FILE=""
# LOCK_OK is 0 from the moment this run takes its lock backup until activation
# has worked. THE ONE RULE for the lock (review L10/M1): a lock that has not
# produced a working generation does not outlive the run, so cleanup puts the
# backup back on every other exit -- a failed build, a failed activation, a
# Ctrl-C anywhere in between (bash runs the EXIT trap on SIGINT and SIGTERM).
LOCK_OK=1
MAINT_HELD=0
MAINT_LOCK="$HOME/.cache/system-config/nix-maintenance.lock"
# shellcheck disable=SC1090
. "$FLEET_SCRIPTS/lib/proc.sh"
# shellcheck disable=SC1090
. "$FLEET_SCRIPTS/lib/switch-ancestry.sh"
# The apps this switch was started from, read HERE on the user side and handed
# to the root block, because install-apps (root, in activation) would
# otherwise quit and trash the terminal the switch itself is running in when
# the manifest drops it (Ghostty, 2026-12-01). One value for both auth paths:
# the sudo path and the --gui-auth dialog path run the same root block.
SWITCH_ANCESTRY="$(sc_switch_ancestry | paste -sd '|' -)"
# The same value in a file root can read, in case the exported variable is lost
# on the way (install-apps falls back to it while this pid is alive and the file
# is under three hours old); removed in cleanup.
SWITCH_ANCESTRY_FILE="$HOME/.cache/system-config/switch-ancestry"
sc_switch_ancestry_state_write "$SWITCH_ANCESTRY_FILE" "$$" "$SWITCH_ANCESTRY" || true
# The sudo every root step goes through. NIX_SWITCH_SUDO is a test seam: the
# suites point it at a stub, so they never probe a cached ticket, start a
# keep-alive or prompt (review L9). Swapping it can only take root away.
SUDO="${NIX_SWITCH_SUDO:-sudo}"
[ -z "${NIX_SWITCH_SUDO:-}" ] || printf 'nix-switch: NIX_SWITCH_SUDO is set (test seam): root steps run through %s, not sudo\n' "$NIX_SWITCH_SUDO" >&2
# A SUDO THAT REMEMBERS NOTHING (sc.features.phoneApproval, 2026-12-28): with
# timestamp_timeout=0 there is no ticket to take up front or to keep alive, and
# every `sudo -n` after an authentication fails. hosts/common/sudo.nix installs
# that rule, so its file says which sudo this is. NIX_SWITCH_SUDO_RULE is a
# test seam.
SUDO_FORGETS=0
[ ! -e "${NIX_SWITCH_SUDO_RULE:-/etc/sudoers.d/zz-fleet-phone-approve}" ] || SUDO_FORGETS=1
SUDO_KEEPALIVE=""
sudo_keepalive_stop() { [ -z "$SUDO_KEEPALIVE" ] || kill "$SUDO_KEEPALIVE" 2>/dev/null; SUDO_KEEPALIVE=""; }
cleanup() {
  [ "$LOCK_OK" -eq 1 ] || restore_lock
  sudo_keepalive_stop
  [ "$MAINT_HELD" -eq 0 ] || single_flight_release "$MAINT_LOCK"
  [ "$(cat "$TOOLS_AFTER" 2>/dev/null)" = "$$" ] && rm -f "$TOOLS_AFTER"
  [ -z "$SUM_DIR" ] || rm -rf "$SUM_DIR"
  # Only our own file: a concurrent switch's would carry its pid.
  case "$(sed -n 's/^pid=//p' "$SWITCH_ANCESTRY_FILE" 2>/dev/null)" in "$$") rm -f "$SWITCH_ANCESTRY_FILE" ;; esac
  rm -f "$ROOT_BLOCK" ${MOVED_FILE:+"$MOVED_FILE"} ${DIFF_FILE:+"$DIFF_FILE"} ${LOCK_BACKUP:+"$LOCK_BACKUP"}
}
trap cleanup EXIT
# A CTRL-C ENDS THE RUN AT THE STEP IT INTERRUPTED (review round 2, M2). nix
# catches SIGINT and exits 1, the status an outage gives, and a non-interactive
# bash whose foreground job ends without its LAST-reaped process dying of the
# signal assumes the job handled it and carries on. tee and the renderer die at
# once and nix unwinds after them, so a ^C during `nix flake update` took the
# offline path and built and activated as root (measured on a pty: rc 0, a full
# activation); the pre-update GC and tools-update swallowed it the same way,
# and the lock commit then ran. With INT trapped, bash runs this as soon as the
# interrupted foreground job returns, whatever it exited with, and the EXIT
# trap still puts the lock back. TERM is left alone: bash already runs the EXIT
# trap on it, and a trapped TERM would wait for the foreground job to finish
# (measured: a SIGTERM during a 3 s child then took the full 3 s).
trap 'printf "\n  interrupted — nothing after this step runs\n" >&2; exit 130' INT
# store_preflight <closure>: the etc-preflight.sh that closure's activate
# script calls -- a /nix/store path, which nothing but the daemon can write.
store_preflight() {
  local p
  p="$(grep -oE '/nix/store/[a-z0-9]{32}-[^/[:space:]"]+/scripts/etc-preflight\.sh' "$1/activate" 2>/dev/null | head -n 1)"
  [ -n "$p" ] && [ -f "$p" ] && printf '%s\n' "$p"
  return 0
}
write_root_block() {   # $1 = the system closure built as the user
  # The text is built in memory and its SHA-256 taken from there, never by
  # reading the file back: the file is the user's to write until root has its
  # own copy, and run_root_block compares that copy with this digest.
  #
  # NO COMMENTS INSIDE THE $( ) BELOW (2026-12-27). macOS's own bash 3.2 reads
  # an apostrophe in a comment there as an opening quote, and this file then
  # stopped at "line 1131: syntax error near unexpected token" -- on the one
  # run that has no other bash yet, the first switch of a declared Mac
  # (bootstrap.sh, do_switch). test/arg-parsing/macos-bash.sh parses every
  # script with /bin/bash. What each line is for, in order:
  #   - zz-nix-switch-once: the one-shot grant the dialog path installs (see
  #     run_root_block) is revoked before anything else runs; a no-op on the
  #     terminal path.
  #   - PATH: /usr/local/bin comes LAST (2026-12-20, security review): on a Mac
  #     with an Intel Homebrew it is writable by the admin group, and ahead of
  #     /usr/bin a file dropped there would be what root runs for any system
  #     tool's name. Last, it still resolves what lives only there
  #     (determinate-nixd).
  #   - SC_SWITCH_ANCESTRY: read by install-apps.sh (uninstall_app) through
  #     activation's environment.
  #   - Preflight: the STORE copy the closure's own activate script runs
  #     (review r3, M3, 2026-12-05), never $REPO's: the checkout is the user's
  #     to write, and a grant the dialog path leaves behind (run_root_block)
  #     would otherwise let any process of the user put its own text in a
  #     script root runs. A closure that names none still gets its preflight:
  #     preActivation runs it inside the activate script.
  local text pf
  pf="$(store_preflight "$1")"
  text="$({
    echo 'set -u'
    echo 'rm -f /etc/sudoers.d/zz-nix-switch-once'
    echo 'export HOME=/var/root PATH=/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin'
    [ -z "$SWITCH_ANCESTRY" ] || printf 'export SC_SWITCH_ANCESTRY=%q\n' "$SWITCH_ANCESTRY"
    if [ "$UPDATE" -eq 1 ]; then
      echo 'echo "@@ Determinate Nix"'
      echo 'determinate-nixd upgrade || echo "WARNING: determinate-nixd upgrade failed — continuing; the switch still runs"'
      echo 'echo "@@ done"'
    fi
    echo 'echo "@@ Preflight"'
    if [ -n "$pf" ]; then
      printf 'bash %q\n' "$pf"
    else
      echo 'echo "preflight: the activate script runs it (none named in this closure)"'
    fi
    echo 'rc=$?; [ "$rc" -eq 0 ] || exit "$rc"; echo "@@ done"'
    echo 'echo "@@ Activate"'
    printf 'nix-env -p /nix/var/nix/profiles/system --set %q && %q/activate\n' "$1" "$1"
    echo 'rc=$?; [ "$rc" -eq 0 ] || exit "$rc"; echo "@@ done"; echo "@@ rc=0"'
  })"
  printf '%s\n' "$text" >"$ROOT_BLOCK"
  ROOT_BLOCK_SHA="$(printf '%s\n' "$text" | /usr/bin/shasum -a 256 | cut -c1-64)"
}

need_gui() {
  [ "$GUI" -eq 1 ] && return 0
  "$SUDO" -n true 2>/dev/null && return 1
  [ -t 0 ] && return 1
  return 0
}

# SUDO FIRST (2026-10-07). Activation comes after minutes of update and build,
# and the prompt used to arrive only then -- with Touch ID in pam (sudo_local)
# as a system sheet and nothing at all in the terminal, so the run looked hung
# while it waited for a finger. Now the terminal asks at the start (right
# after the bounded checkout sync, which may hand the run to a pulled script)
# and says why, and a keep-alive refreshes the ticket until the root block has
# run, so nobody has to watch the rest. With no terminal it is the administrator dialog
# at activation, as before (need_gui).
sudo_auth() {   # $1 = what the prompt line says
  "$SUDO" -n true 2>/dev/null && return 0
  printf '\n%s▸ sudo%s  %s\n' "$Y" "$R" "$1"
  "$SUDO" -v -p "  password for %u: "
}
sudo_upfront() {
  sudo_auth "activation runs as root — Touch ID or your password, once; the rest runs unattended" || return 1
  # Its output goes nowhere, so its `sleep` never holds a pipe the caller reads
  # (a piped switch, a test) open for up to 45 s after the switch has exited.
  ( while sleep 45; do kill -0 "$$" 2>/dev/null || exit 0; "$SUDO" -n -v 2>/dev/null || exit 0; done ) </dev/null >/dev/null 2>&1 &
  SUDO_KEEPALIVE=$!
}

ROOT_STEPS=2; [ "$UPDATE" -eq 1 ] && ROOT_STEPS=3
run_root_block() {
  local rc from root_status
  from="$(wc -l <"$LOG" | tr -d ' ')"
  # sudo_flags starts with -H rather than empty: this runs under macOS's own
  # bash 3.2, where "${arr[@]}" on an EMPTY array is an unbound variable under
  # `set -u`, so the headless path (sudo -n already valid, no dialog) aborted
  # at the sudo line with "sudo_flags[@]: unbound variable" after the closure
  # had built (measured 2026-09-17 and again 2026-09-20 on generation 75).
  #
  # ROOT NEVER EXECUTES THE USER'S FILE (review of the public tree, high 2,
  # 2026-12-12). The terminal path used to run `sudo /bin/bash "$ROOT_BLOCK"`
  # on the mktemp file itself. bash reads a script as it runs it and
  # activation takes minutes, so any program running as this user could
  # append to that file and have root execute the addition; the sudo ticket
  # is bound to this terminal, the file was not. The dialog path copied the
  # same file, which had sat writable since the build ended. So on both
  # paths root installs a copy under /var/root (drwxr-x--- root:wheel; the
  # reasoning is with the dialog below) and that copy must hash to the digest
  # write_root_block took from the text in memory. A copy that does not is
  # removed and nothing runs: the switch fails, saying the script changed.
  local block="/var/root/nix-switch-root.sh" sudo_flags=(-H) got once=0
  # The one command for a sudo that remembers nothing: install, compare and run
  # under one authentication, short enough for a phone to show whole.
  local root_once='/usr/bin/install -m 0700 -o root -g wheel "$1" "$2" || exit 1
[ "$(/usr/bin/shasum -a 256 "$2" | /usr/bin/cut -c1-64)" = "$3" ] || { /bin/rm -f "$2"; echo "ERROR: the root script changed after this run wrote it: nothing was run as root"; exit 65; }
exec /bin/bash "$2"'
  case "${ROOT_BLOCK_SHA:-}" in
    *[!0-9a-f]*|"") echo "  ${RD}no digest of the root script was recorded — refusing to hand anything to root${R}"; return 1 ;;
  esac
  [ ${#ROOT_BLOCK_SHA} -eq 64 ] || { echo "  ${RD}the recorded digest of the root script is malformed — refusing to hand anything to root${R}"; return 1; }
  if need_gui; then
    done_line "authenticating through the macOS administrator dialog (no terminal for a password)"
    # The dialog does NOT run the switch: a process the dialog spawns is its
    # own responsible process for macOS privacy purposes, and nix-darwin's
    # user-defaults step died on a TextEdit container write under it (the
    # first dialog run, 2026-09-07). Instead the dialog installs the block
    # root-owned and grants this user one password-free sudo for exactly that
    # file; the block revokes the grant on its first line, and it is run
    # through sudo from THIS process, so root inherits the terminal's grants
    # the way a typed `sudo darwin-rebuild` always has. AppleScript quotes the
    # arguments itself (quoted form); its stderr goes to the log, so a
    # cancelled dialog is a visible line.
    #
    # THE BLOCK GOES SOMEWHERE ONLY ROOT CAN WRITE (2026-09-12). It used to be
    # installed at /private/tmp/nix-switch-root.sh, and /private/tmp is
    # world-writable: the sudoers rule below grants this user a password-free
    # `/bin/bash <that path>` as root, and only the block's own first line
    # revokes it, so a run that died between the dialog and the `sudo -n` left
    # the grant standing. After a reboot cleared /private/tmp, ANY process of
    # this user could then drop its own script at that path and have root run
    # it -- a local privilege escalation out of a convenience feature. /var/root
    # is drwxr-x--- root:wheel and this user is not in wheel (verified), so the
    # file the grant names cannot be substituted. The dialog also clears a stale
    # grant before installing, so a leaked one never outlives one switch, and
    # the block still revokes on its first line. Residual, and acceptable: a
    # leaked grant lets this user re-run the PREVIOUS switch's root block
    # without a password until the next dialog -- a script root already ran at
    # the user's request, and idempotent. The same dialog removes the legacy
    # /private/tmp/nix-switch-root.sh once: it is the artefact of the hole this
    # closes, and leaving a root-owned 0755 script at a world-writable path
    # would keep the bait around after the trap is gone.
    #
    # THE RESIDUAL WAS NOT IDEMPOTENT, SO THE GRANT NOW EXPIRES (review r3, M3,
    # 2026-12-05). The previous block ran `bash $REPO/scripts/etc-preflight.sh`,
    # a file the user owns, so a leaked grant was passwordless root for any
    # process of the user. The block now runs only store paths (write_root_block
    # takes the preflight from the closure), and the rule carries NOTAFTER, 15
    # minutes out: sudo itself stops honouring it then, whatever happens to
    # this run (an agent's Bash timeout killing it while the dialog is up was
    # the realistic way to leak one). The dialog writes the rule beside its
    # final name with a leading dot (sudo skips such files in sudoers.d),
    # checks it with visudo and only then moves it into place, so a malformed
    # line can never break sudo for the whole Mac.
    #
    # THE 15 MINUTES START AT THE APPROVAL (2026-12-27). They were counted from
    # here, before the dialog was up. A dialog approved 11 hours after it opened
    # installed a rule that had expired 10 hours 42 minutes earlier, so the
    # `sudo -n` below failed with "a password is required" right after the
    # password had been given. Root now reads the clock itself when it writes
    # the rule; what this passes is the text on either side of the stamp.
    if ! osascript -e 'on run argv' \
        -e 'do shell script "/bin/rm -f /etc/sudoers.d/zz-nix-switch-once /etc/sudoers.d/.zz-nix-switch-once.new /private/tmp/nix-switch-root.sh && /usr/bin/install -m 0700 -o root -g wheel " & quoted form of item 1 of argv & " " & quoted form of item 2 of argv & " && { [ \"$(/usr/bin/shasum -a 256 " & quoted form of item 2 of argv & " | /usr/bin/cut -c1-64)\" = " & quoted form of item 4 of argv & " ] || { /bin/rm -f " & quoted form of item 2 of argv & "; exit 65; }; } && /bin/echo " & quoted form of item 3 of argv & "$(/bin/date -u -v+15M +%Y%m%d%H%M%S)Z" & quoted form of item 5 of argv & " > /etc/sudoers.d/.zz-nix-switch-once.new && /bin/chmod 0440 /etc/sudoers.d/.zz-nix-switch-once.new && /usr/sbin/visudo -cqf /etc/sudoers.d/.zz-nix-switch-once.new && /bin/mv -f /etc/sudoers.d/.zz-nix-switch-once.new /etc/sudoers.d/zz-nix-switch-once" with administrator privileges' \
        -e 'end run' "$ROOT_BLOCK" "$block" "$(id -un) ALL=(root) NOTAFTER=" "$ROOT_BLOCK_SHA" " NOPASSWD: /bin/bash $block" >/dev/null 2>>"$LOG"; then
      echo "  ${RD}the administrator dialog was cancelled or refused, or the root script changed after this run wrote it (nothing was run) — see $LOG${R}"
      return 1
    fi
    sudo_flags+=(-n)
  elif [ "${SUDO_FORGETS:-0}" -eq 1 ]; then
    once=1
    printf '\n%s▸ sudo%s  %s\n' "${Y:-}" "${R:-}" "activation runs as root — approve this one command"
  else
    # The ticket sudo_upfront took is normally still alive (its keep-alive);
    # if it lapsed, ask again HERE, before the renderer's live line is drawn
    # over the prompt.
    sudo_auth "the sudo ticket lapsed — authenticate again to activate" || return 1
    if ! "$SUDO" -n /usr/bin/install -m 0700 -o root -g wheel "$ROOT_BLOCK" "$block" 2>>"$LOG"; then
      echo "  ${RD}could not install the root script at $block — see $LOG${R}"
      return 1
    fi
    got="$("$SUDO" -n /usr/bin/shasum -a 256 "$block" 2>>"$LOG" | cut -c1-64)"
    if [ "$got" != "$ROOT_BLOCK_SHA" ]; then
      "$SUDO" -n /bin/rm -f "$block" 2>>"$LOG"
      echo "  ${RD}the root script changed after this run wrote it — nothing was run as root.${R}"
      echo "  ${RD}Something running as you wrote to $ROOT_BLOCK; find out what before switching again.${R}"
      return 1
    fi
    sudo_flags+=(-n)
  fi
  R_N="$STEP"
  if [ "$once" -eq 1 ]; then
    # Line by line: the live spinner would draw over the password prompt.
    "$SUDO" "${sudo_flags[@]}" -p "  password for %u: " /bin/sh -c "$root_once" sh "$ROOT_BLOCK" "$block" "$ROOT_BLOCK_SHA" 2>&1 \
      | { LIVE=0; render; }
  else
    "$SUDO" "${sudo_flags[@]}" /bin/bash "$block" 2>&1 | render
  fi
  root_status=${PIPESTATUS[0]}
  sudo_keepalive_stop
  STEP=$((STEP + ROOT_STEPS))
  # Only this run's marker counts: the log carries every earlier run's too.
  rc="$(tail -n +"$((from + 1))" "$LOG" | grep -E '^@@ rc=' | tail -1 | sed 's/^@@ rc=//')"
  [ "$root_status" -eq 0 ] && [ -n "$rc" ] && [ "$rc" -eq 0 ]
}

# ── Go ───────────────────────────────────────────────────────────────────────
printf '%s\n' "════ nix-switch $(date '+%Y-%m-%d %H:%M:%S') host=$HOST update=$UPDATE ════" >>"$LOG"
old_gen="$(readlink /nix/var/nix/profiles/system 2>/dev/null | sed 's/system-\([0-9]*\)-link/\1/')"
old_sys="$(readlink /run/current-system 2>/dev/null)"
if [ -z "${SC_SWITCH_SYNCED:-}" ]; then
  if [ "$SETTINGS_FOLDER" -eq 1 ]; then
    printf '%s%s%s  %s\n' "$B" "nix-switch" "$R" "${D}$HOST · settings folder · generation ${old_gen:-?}$R"
  else
  printf '%s%s%s  %s\n' "$B" "nix-switch" "$R" "${D}$HOST · $(cd "$REPO" && git rev-parse --short HEAD 2>/dev/null)$( [ -n "$(cd "$REPO" && git status --porcelain 2>/dev/null)" ] && echo ' +local changes') · generation ${old_gen:-?}$R"
  fi
  if [ "$OWN_FLAKE" -eq 1 ]; then
    printf '%s\n' "${D}  a flake of your own ($REPO): fleet's scripts from $FLEET_SCRIPTS$R"
    printf '%s\n' "own flake $REPO; fleet's scripts from $FLEET_SCRIPTS" >>"$LOG"
  fi
else
  printf '%s\n' "the checkout moved from ${SC_SWITCH_SYNCED_FROM:0:7} to $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null); the pulled nix-switch goes on" >>"$LOG"
fi

# ── Checkout ─────────────────────────────────────────────────────────────────
# The checkout itself, before anything is built: fast-forward it from
# origin/main when that is safe (scripts/self-sync.sh says when; anything else
# is one warning line and the local tree is built as it is). Without it a Mac
# behind origin rebuilt and relocked a stale flake.nix (review finding F7,
# issue #200). Optional in STEP_POLICY: it never fails a switch. A
# fast-forward can rewrite this very script under the running shell, so a run
# whose checkout moved hands over to the script it just pulled, once
# (SC_SWITCH_SYNCED), and that run goes on at step 2 with this one's clock.
# It runs before the maintenance lock and sudo, so the handover has neither to
# give back; the cleanup is done by hand because exec skips the EXIT trap.
if [ "$UPDATE" -eq 1 ]; then
  if [ -n "${SC_SWITCH_SYNCED:-}" ]; then
    STEP=1
    phase_record "update inputs" "${SC_SWITCH_SYNC_SECS:-0}" Checkout
    summary_note Checkout "fast-forwarded ${SC_SWITCH_SYNCED_FROM:0:7}..$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null) from origin/main"
  else
    banner "Checkout" "update inputs"; t=$SECONDS
    if [ "$SETTINGS_FOLDER" -eq 1 ]; then
      done_line "skipped: the settings are a folder iCloud keeps current, not a git checkout"
    elif [ ! -r "$FLEET_SCRIPTS/self-sync.sh" ]; then
      done_line "skipped: this checkout has no scripts/self-sync.sh"
    elif [ "$DRYRUN" -eq 1 ]; then
      bash "$FLEET_SCRIPTS/self-sync.sh" --repo "$REPO" --dry-run 2>&1 | render
    else
      sync_from="$(git -C "$REPO" rev-parse HEAD 2>/dev/null)"
      bash "$FLEET_SCRIPTS/self-sync.sh" --repo "$REPO" 2>&1 | render \
        || step_failed self-sync "self-sync failed — building the local tree as it is; see $LOG"
      moved=0
      [ "$(git -C "$REPO" rev-parse HEAD 2>/dev/null)" = "$sync_from" ] || moved=1
      if [ "$moved" -eq 1 ] && [ "$OWN_FLAKE" -eq 0 ] && [ -r "$REPO/scripts/nix-switch.sh" ]; then
        step_ok "fast-forwarded · $(elapsed $t) · the pulled nix-switch goes on"
        # SC_SWITCH_SYNCED_FROM is the tree from before the sync, for the way
        # back a failed build prints.
        export SC_SWITCH_SYNCED=1 SC_SWITCH_SYNCED_FROM="$sync_from" \
          SC_SWITCH_T0_EPOCH="$T0_EPOCH" SC_SWITCH_SYNC_SECS=$((SECONDS - t))
        cleanup; trap - EXIT
        exec "${BASH:-bash}" "$REPO/scripts/nix-switch.sh" "$@"
      elif [ "$moved" -eq 1 ] && [ "$OWN_FLAKE" -eq 1 ]; then
        # A flake of one's own holds no driver to hand over to; only what gets
        # built moved. build_failed still names the way back from here.
        SC_SWITCH_SYNCED_FROM="$sync_from"
        step_ok "fast-forwarded · $(elapsed $t)"
        summary_note Checkout "fast-forwarded ${sync_from:0:7}..$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null) from origin/main"
      else
        step_ok "checked · $(elapsed $t)"
      fi
    fi
  fi
  step_close   # the sudo prompt and a collection below are no step's time
fi

if [ "$DRYRUN" -eq 0 ]; then
  if ! single_flight_lock "$MAINT_LOCK"; then
    echo "${Y}Nix maintenance is already running (pid ${SFL_PID:-?}); retry after it finishes${R}"
    exit 1
  fi
  MAINT_HELD=1
  if ! need_gui && [ "$SUDO_FORGETS" -eq 0 ]; then
    sudo_upfront || { echo "${RD}sudo was not granted — nothing was changed${R}"; exit 1; }
  fi
  # model-brain's daily Claude probe cost claudeSettingsBase 7-21 s on the first
  # switch of a day (#207); warmed now, it overlaps the GC, update and build.
  # Off the render pipe and bounded: a warm-up never holds the switch.
  [ -r "$FLEET_SCRIPTS/switch-warm.sh" ] && bash "$FLEET_SCRIPTS/switch-warm.sh" brain </dev/null >/dev/null 2>&1 &
  # Said before any step's own warnings: the summary shows the first eight.
  if [ "$UPDATE" -eq 0 ]; then
    stale_lock_warning "$REPO"
    stale_nix_warning
  fi
fi

# ── The settings folder's bytes ──────────────────────────────────────────────
# nix reads the folder whole, and iCloud may have evicted any file of it. Asked
# for here, once and bounded, before anything reads it: a file that does not
# come ends the run with its name instead of a nix error about a read. A dry
# run evaluates the folder too, so it needs the bytes as much.
if [ "$SETTINGS_FOLDER" -eq 1 ]; then
  # shellcheck source=lib/fs.sh
  . "$FLEET_SCRIPTS/lib/fs.sh"
  if ! cloud_fetch_tree "$REPO" 60; then
    echo "${RD}iCloud has not delivered every file of $REPO (above); nothing was changed. Let it sync, then retry${R}"
    exit 1
  fi
fi

# ── Disk headroom ────────────────────────────────────────────────────────────
# What the daemon's auto-GC was for (see NIX_CONFIG above), done once and in
# the open: under the floor (lib/nix-gc.sh), collect garbage now, BEFORE the
# update fetches anything -- a collection after it would delete the freshly
# fetched, not yet rooted inputs and the build would fetch them again -- with
# this script reading the output, so the stream cannot back up. Unreachable
# paths only; retiring generations stays nix-housekeeping's call. The root
# low-disk check (nix-lowdisk-gc.sh) does the same between switches and takes
# the same maintenance lock, so the two never overlap.
free="$(nix_store_free_bytes)"
if want="$(nix_gc_want "$free")"; then
  if [ "$DRYRUN" -eq 1 ]; then
    # Marked like the real run's line: it is no step's, whatever was drawn last.
    printf '\n%s▸ disk%s  would collect garbage first: %s free on /nix, under the %s floor\n' "$Y" "$R" "$(human_bytes "$free")" "$(human_bytes "$NIX_GC_FLOOR_BYTES")"
  else
    printf '\n%s▸ disk%s  %s free on /nix, under the %s floor — collecting garbage first\n' "$Y" "$R" "$(human_bytes "$free")" "$(human_bytes "$NIX_GC_FLOOR_BYTES")"
    t=$SECONDS
    nix-store --gc --max-freed "$want" 2>&1 | render
    free_after="$(nix_store_free_bytes)"
    step_ok "$(human_bytes "${free_after:-$free}") free now · $(elapsed $t)"
  fi
fi

# The lock as it was BEFORE this run's update, kept so that cleanup can put it
# back unless activation works (LOCK_OK). The inputs follow branches now, so an update
# takes whatever upstream pushed, and an input whose HEAD does not build would
# otherwise leave this Mac with a lock naming a closure it cannot make -- and
# the NEXT `--no-update` rebuild, the one a person reaches for to get working
# again, would fail on that same lock. Measured 2026-09-20 with pmd3 pointed at
# its master HEAD: `nix flake update` succeeded, the pymobiledevice3 build then
# failed at pythonRuntimeDepsCheck on six unsatisfied deps, and the relocked
# flake.lock was left in place with nothing saying which input had moved.
MOVED_FILE="$(mktemp "${TMPDIR:-/tmp}/nix-switch-moved.XXXXXX")"
DIFF_FILE="$(mktemp "${TMPDIR:-/tmp}/nix-switch-diff.XXXXXX")"
restore_lock() {
  [ -n "$LOCK_BACKUP" ] && [ -s "$LOCK_BACKUP" ] || return 0
  cmp -s "$LOCK_BACKUP" "$REPO/flake.lock" && return 0
  cp -f "$LOCK_BACKUP" "$REPO/flake.lock" || return 1
  echo "  ${Y}flake.lock restored to what it was before this run${R}"
  if [ -s "$MOVED_FILE" ]; then
    echo "  ${Y}the input(s) that had moved:${R}"
    sed 's/^/    /' "$MOVED_FILE"
  fi
}

UPDATE_OK=$UPDATE   # 0 once the inputs could not be updated: the lock step then has nothing to record
if [ "$UPDATE" -eq 1 ]; then
  banner "Flake inputs" "update inputs"; t=$SECONDS
  if [ "$DRYRUN" -eq 1 ]; then
    done_line "would run: nix flake update in $REPO"
  else
  LOCK_BACKUP="$(mktemp "${TMPDIR:-/tmp}/nix-switch-lock.XXXXXX")"
  if cp -f "$REPO/flake.lock" "$LOCK_BACKUP" 2>/dev/null; then LOCK_OK=0; else rm -f "$LOCK_BACKUP"; LOCK_BACKUP=""; fi
  upd_file="$(mktemp "${TMPDIR:-/tmp}/nix-switch-update.XXXXXX")"
  (cd "$REPO" && nix flake update 2>&1) | tee "$upd_file" | render
  rc=${PIPESTATUS[0]}
  # A non-zero rc here is never a Ctrl-C: the INT trap beside `trap cleanup
  # EXIT` has already ended the run by then (review round 2, M2).
  if [ "$rc" -ne 0 ]; then
    # F8 (#199): offline or GitHub down is not a reason to refuse a switch that
    # also applies local config changes. nix writes flake.lock only when the
    # update completes, so the build uses the lock the checkout had; the run
    # continues as if --no-update had been given for the inputs, and the
    # summary carries the one warning.
    rm -f "$upd_file"; UPDATE_OK=0
    step_failed inputs "nix flake update failed (offline?) — building from the committed flake.lock"
  else
  n_upd="$(grep -c "Updated input" "$upd_file")"
  if [ "$n_upd" -gt 0 ]; then
    grep -A2 "Updated input" "$upd_file" | sed -E "s/^• Updated input '([^']+)':/  ${B}\1${R}/; s/^ +'[^']*' \(([0-9-]+)\)$/    \1/; s/^ +→ '[^']*' \(([0-9-]+)\)$/    → \1/" | grep -v '^--$'
    # Plain text (no ANSI) for the commit message and the restore notice.
    grep -A2 "Updated input" "$upd_file" | grep -v '^--$' | sed -E "s/^• Updated input '([^']+)':/\1:/; s/^ +'([^']*)' \(([0-9-]+)\)$/  \1 (\2)/; s/^ +→ '([^']*)' \(([0-9-]+)\)$/  -> \1 (\2)/" >"$MOVED_FILE"
    step_ok "$n_upd input(s) moved · $(elapsed $t)"
  else
    step_ok "all inputs already current · $(elapsed $t)"
  fi
  rm -f "$upd_file"
  fi
  fi
fi

banner "Build (as $(id -un))" build; t=$SECONDS
if [ "$DRYRUN" -eq 1 ]; then
  done_line "would build .#darwinConfigurations.$HOST.system"
  # The root block's stages, numbered as run_root_block numbers them, so the
  # preview's [n/N] are the real run's (review L4).
  if [ "$UPDATE" -eq 1 ]; then banner "Determinate Nix" "update inputs"; done_line "would run: determinate-nixd upgrade (as root)"; fi
  banner "Preflight" activate
  done_line "would run: scripts/etc-preflight.sh (as root)"
  banner "Activate" activate
  done_line "would set the system profile and run the new generation's activate script (as root)"
  banner "External tools"
  tools_plan
  banner "Repos"
  repos_plan
  if cache_push_wanted; then
    banner "Cache"
    done_line "would push this Mac's new builds no upstream cache has (scripts/cache-push.sh)"
  fi
  banner "Lock"
  lock_plan
  flake_copy_plan
  echo
  printf '%s%s%s dry run — nothing was updated, built, activated or committed%s\n' "$G" "$B" "$OKM" "$R"
  echo "${D}  log: $LOG${R}"
  exit 0
fi
# ── Fleet cache, on a Mac's first switch ─────────────────────────────────────
# The binary caches sc.cache declares reach the daemon through
# /etc/nix/nix.custom.conf, which this very switch writes, and until then
# only a TRUSTED client may name a substituter: a fresh Mac trusts root
# alone, so the build below, run as the user, would see cache.nixos.org and
# nothing else. Root fetches from them first, substitution only (--max-jobs
# 0: whatever needs building is left to the user's build, which then finds
# the rest already valid). A flake nixConfig would not do: the daemon
# ignores it from an untrusted user, Nix rejects a computed one ("expected a
# set but got a thunk"), so it could not skip the placeholder key, and it
# asks a trusted user y/N in a terminal. Only on a Mac with no generation
# yet, with sudo's ticket alive (sudo_upfront), and never fatal.
# Root does NOT evaluate the checkout here (the header's promise): the user
# evaluates the system's derivation, which also instantiates it in the store,
# and root only realises that store path, from /, so it opens no checkout and
# cannot leave a root-owned flake.lock behind. A non-zero exit is normal when
# the cache lacks something (--max-jobs 0 refuses to build it), so the line
# says what happened rather than "done" either way.
if [ ! -e /run/current-system ] && [ "$DRYRUN" -eq 0 ] && "$SUDO" -n true 2>/dev/null; then
  t_cache=$SECONDS
  cache_cfg="$(cd "$REPO" && nix eval --raw ".#darwinConfigurations.$HOST.config.sc.cache.active" \
    --apply 'l: builtins.concatStringsSep " " (map (s: s.url) l) + "\n" + builtins.concatStringsSep " " (map (s: s.publicKey) l)' 2>>"$LOG")" || cache_cfg=""
  cache_urls="$(printf '%s\n' "$cache_cfg" | sed -n 1p)"
  cache_keys="$(printf '%s\n' "$cache_cfg" | sed -n 2p)"
  if [ -n "$cache_urls" ] && [ -n "$cache_keys" ]; then
    out "  fetching from the fleet cache as root first (this Mac's first switch): $cache_urls"
    if ! cache_drv="$(cd "$REPO" && nix eval --raw ".#darwinConfigurations.$HOST.system.drvPath" 2>>"$LOG")"; then
      out "  fleet cache: could not evaluate the system derivation (see $LOG); the build goes on without the pre-fetch"
    elif [ ! -x /nix/var/nix/profiles/default/bin/nix ]; then
      # Root is handed the installer's own nix by its full path, never the one
      # the user's PATH finds: ~/.nix-profile and ~/.local/bin are on it, and
      # a file there is the user's to replace.
      out "  fleet cache: no nix at /nix/var/nix/profiles/default/bin/nix for root to run; the build goes on without the pre-fetch"
    elif case "$cache_drv" in /nix/store/*[!A-Za-z0-9._+/-]*|*/../*) true ;; /nix/store/?*.drv) false ;; *) true ;; esac; then
      out "  fleet cache: the evaluation did not print a store derivation; the build goes on without the pre-fetch"
    elif (cd / && "$SUDO" -n -H /nix/var/nix/profiles/default/bin/nix build --no-link --max-jobs 0 --keep-going \
        --option extra-substituters "$cache_urls" --option extra-trusted-public-keys "$cache_keys" \
        "$cache_drv^*") >>"$LOG" 2>&1; then
      done_line "fleet cache: substitution as root done · $(elapsed "$t_cache")"
    else
      out "  fleet cache: the root pre-fetch did not finish (see $LOG); the build goes on and builds what is missing"
    fi
  fi
fi
# The closure's path is taken from the build's own stdout, in memory. It used to
# be written to a file in $TMPDIR and read back (until 2026-12-12): a file there
# is the user's to rewrite between the build and the read, and root activates
# whatever path this names, so the root block's digest could not catch a swap.
# fd 7 is this script's stdout for the sink; fd 8 is the capture.
exec 7>&1
SYSTEM_OUT="$( { (cd "$REPO" && nix_build ".#darwinConfigurations.$HOST.system" --out-link "$RESULT_LINK" --print-out-paths) 2>&1 >&8 | build_sink >&7; exit "${PIPESTATUS[0]}"; } 8>&1 )" && build_rc=0 || build_rc=$?
exec 7>&-
# One store path and nothing else: anything other than that is not a closure.
case "$SYSTEM_OUT" in
  /nix/store/*[!A-Za-z0-9._+/-]*|*/../*|*/..) SYSTEM_OUT="" ;;
  /nix/store/?*) ;;
  *) SYSTEM_OUT="" ;;
esac
nom_wanted && build_digest "$build_rc"
# A failed build exits through cleanup, which puts the lock back (LOCK_OK). The
# Mac is still on its old generation and the checkout is back to what built
# it, so a `nix-switch --no-update` recovers without a human having to work out
# which input broke -- restore_lock names it. A build that fails right after
# the checkout sync moved the tree also names the way back to the old tree:
# --no-update alone would only rebuild the same new one.
build_failed() {
  step_failed build "build failed — see $LOG"
  if [ -n "${SC_SWITCH_SYNCED_FROM:-}" ]; then
    echo "  this switch fast-forwarded the checkout from ${SC_SWITCH_SYNCED_FROM:0:7}; to build that tree again:"
    echo "    git -C $REPO reset --keep ${SC_SWITCH_SYNCED_FROM:0:7} && nix-switch --no-update"
  fi
  step_close
  print_summary
  exit 1
}
[ "$build_rc" -eq 0 ] && [ -n "${SYSTEM_OUT:-}" ] && [ -x "$SYSTEM_OUT/activate" ] || build_failed
write_root_block "$SYSTEM_OUT"
step_ok "closure built · $(elapsed $t) · ${D}${SYSTEM_OUT##*/}${R}"
step_close   # the root block records its own stages; Build ends here

if tools_wanted; then
  mkdir -p "$(dirname "$TOOLS_AFTER")" && printf '%s\n' "$$" >"$TOOLS_AFTER"
else
  rm -f "$TOOLS_AFTER"   # never leave a killed switch's marker for this one
fi
run_root_block || { echo; fatal activate "switch failed — see $LOG"; }
LOCK_OK=1   # this lock produced the running generation: it stays, committed or not
# What runs from here on belongs to the generation just activated. On a flake
# of one's own an input update can have moved fleet, so paths.env, which the
# activation just rewrote, is asked again (2026-12-26).
if [ "$OWN_FLAKE" -eq 1 ] && _new="$(sc_generation_scripts)"; then FLEET_SCRIPTS="$_new"; fi
rm -f "$TOOLS_AFTER"
single_flight_release "$MAINT_LOCK"
MAINT_HELD=0
new_gen="$(readlink /nix/var/nix/profiles/system 2>/dev/null | sed 's/system-\([0-9]*\)-link/\1/')"

banner "External tools"; t=$SECONDS
if tools_wanted; then
  if [ "$src_moved" -eq 1 ]; then
    echo "  a side-project input moved — rebuilding the outside-Nix apps"
  fi
  if bash "$FLEET_SCRIPTS/tools-update.sh" "$HOST" 2>&1 | render; then
    touch "$TOOLS_STAMP"
    step_ok "current · $(elapsed $t)"
  else
    step_failed tools "tools-update reported a failure — see $LOG"
  fi
else
  done_line "skipped: $TOOLS_WHY"
fi

# Home-manager can run tools-update before setupLaunchAgents loads the new
# Usage Meter job. Its stamp then makes the wrapper skip a second tools run,
# leaving the old app and job alive (measured on the personal Mac, 2026-09-21). Retry
# retirement after activation, when the new job can be checked by launchd.
if [ "$UPDATE" -eq 1 ] || [ "$TOOLS" -eq 1 ]; then
  bash "$FLEET_SCRIPTS/usage-meter-retire.sh" 2>&1 | render || step_failed retire "usage-meter-retire reported a failure — see $LOG"
fi

# ── Repositories ─────────────────────────────────────────────────────────────
# Everything repos.json declares for this role and host: cloned when missing,
# fast-forwarded when clean and behind, reported otherwise, never touched when
# it holds local work (scripts/clone-repos.sh). External, so --no-update skips
# it like the tools step. It runs DETACHED: a fetch per work repository is network
# time the switch has no reason to wait for (40-90 s when it did, PR #213
# review H1), so this step prints the previous run's report and starts the
# next; `pending` lists a finished run's failures. Optional in STEP_POLICY: a
# failed repository or a sync that did not start is a warning in the summary,
# which also carries the last run's totals.
banner "Repos"; t=$SECONDS
if [ "$UPDATE" -eq 0 ]; then
  done_line "skipped: --no-update syncs no repository"
elif [ ! -r "$FLEET_SCRIPTS/clone-repos.sh" ]; then
  done_line "skipped: this checkout has no scripts/clone-repos.sh"
else
  repos_last="$(bash "$FLEET_SCRIPTS/clone-repos.sh" --last 2>&1)"
  printf '%s\n' "$repos_last" | grep -v '^repos: [0-9]* updated, ' | render
  repos_totals="$(printf '%s\n' "$repos_last" | sed -n 's/^repos: \([0-9]* updated, .*\) (.*/\1/p' | tail -n 1)"
  if bash "$FLEET_SCRIPTS/clone-repos.sh" --background 2>&1 | render; then
    repos_next="next one started"
  else
    repos_next="the next one did not start"
    step_failed repo-sync "the background repo sync did not start — see $LOG"
  fi
  case "$repos_totals" in
    *FAILED*) step_failed repo-sync "last sync: $repos_totals — \`pending\` lists them"
              summary_note Repos "last sync: $repos_totals · $repos_next" ;;
    "")       [ "$repos_next" = "next one started" ] && step_ok "sync started in the background · $(elapsed $t)"
              summary_note Repos "no finished sync to report · $repos_next" ;;
    *)        [ "$repos_next" = "next one started" ] && step_ok "last sync: $repos_totals · next one started · $(elapsed $t)"
              summary_note Repos "last sync: $repos_totals · $repos_next" ;;
  esac
fi

# ── Binary cache ─────────────────────────────────────────────────────────────
# What this Mac built and no upstream cache has goes to the fleet's Cachix
# cache, so the next Mac like it substitutes instead of building
# (sc.cache.push, scripts/cache-push.sh says what stays local and why).
# Optional in STEP_POLICY and bounded inside the script: a push never fails
# a switch and never holds it longer than its timeout.
if cache_push_wanted; then
  banner "Cache"; t=$SECONDS
  cache_out="$(bash "$FLEET_SCRIPTS/cache-push.sh" --env "$CACHE_PUSH_ENV" /run/current-system 2>&1)"
  cache_rc=$?
  printf '%s\n' "$cache_out" >>"$LOG"
  cache_line="$(printf '%s\n' "$cache_out" | tail -n 1)"
  if [ "$cache_rc" -eq 0 ]; then step_ok "${cache_line#cache: } · $(elapsed $t)"
  else step_failed cache-push "$cache_line"; fi
  summary_note Cache "${cache_line#cache: }"
fi

# The closure diff the lock commit message carries; the summary draws its own
# (nvd) version of the same facts at the very end.
if [ -n "$old_sys" ] && [ "$old_sys" != "$(readlink /run/current-system)" ]; then
  nix store diff-closures "$old_sys" /run/current-system 2>/dev/null | head -n 40 >"$DIFF_FILE"
fi

# ── The relocked flake.lock ──────────────────────────────────────────────────
# Last, and only after an activation that worked: a lock that did not produce a
# working generation is not worth recording. See scripts/relock-commit.sh for
# what it will and will not do -- above all that it commits flake.lock ALONE
# and declines outright when any other tracked file is dirty, which on this
# fleet is the usual case (the switch is often run from a task worktree).
banner "Lock"; t=$SECONDS
if [ "$UPDATE_OK" -eq 1 ] && [ "$SETTINGS_FOLDER" -eq 1 ]; then
  done_line "flake.lock is in the settings folder; there is no repository to commit it to"
elif [ "$UPDATE_OK" -eq 1 ] && [ "$COMMIT_LOCK" -eq 1 ]; then
  head_was="$(git -C "$REPO" rev-parse HEAD 2>/dev/null)"
  bash "$FLEET_SCRIPTS/relock-commit.sh" --repo "$REPO" --closure-diff "$DIFF_FILE" --inputs "$MOVED_FILE" 2>&1 | render \
    && step_ok "done · $(elapsed $t)" || step_failed lock "relock-commit failed — see $LOG"
  # A relock commit is a new rev: the next switch would re-evaluate it (8-25 s)
  # and rebuild what embeds the rev (6-7 s). Built now in the background, that
  # switch's build takes 0.1-0.3 s (#207). switch-warm builds only a HEAD that
  # moved by flake.lock alone, with /nix above the GC floor, and says why not.
  if [ -n "$head_was" ] && [ "$(git -C "$REPO" rev-parse HEAD 2>/dev/null)" != "$head_was" ] && [ -r "$FLEET_SCRIPTS/switch-warm.sh" ]; then
    bash "$FLEET_SCRIPTS/switch-warm.sh" prebuild --detach "$REPO" "$HOST" "$head_was" 2>&1 | render
  fi
elif [ "$UPDATE" -eq 1 ] && [ "$UPDATE_OK" -eq 0 ]; then
  done_line "skipped: the inputs were not updated, so there is no new lock"
elif [ "$UPDATE" -eq 1 ]; then
  echo "${D}  lock: not committed (--no-commit-lock)${R}"
else
  done_line "skipped: --no-update never relocks"
fi
flake_copy_publish

step_close
print_summary
have_failures && exit 1
exit 0
