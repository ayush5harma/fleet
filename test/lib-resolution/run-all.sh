#!/usr/bin/env bash
#
# Library resolution of the scripts under scripts/. About sixty scripts find
# their shared library (scripts/lib) beside their own real path and used to
# fall back to a guessed checkout, $HOME/Github/system-config. On any other
# Mac that folder does not exist, the `.` that follows failed, and because
# almost none of these scripts use `set -e` they ran on with undefined
# functions (tools-update then treated every feature gate as "on").
#
#   bash test/lib-resolution/run-all.sh
#
# The rule each script now follows, in this order:
#   1. its real directory (unchanged)
#   2. $SC_SYSTEM_REPO from the environment
#   3. the SC_SYSTEM_REPO='...' line of ${SC_PATHS_ENV:-/etc/system-config/paths.env}
#   4. one line on stderr, "<name>: cannot find scripts/lib (set SC_SYSTEM_REPO
#      or run it from the checkout)", and exit 1 -- before any work.
#
# No script is executed here. Each script's resolution block (the line that
# defines its directory variable through the line that names the failure) is
# cut out and run in a harness under `set -euo pipefail`, as a file of its own
# name, on /bin/bash (3.2 on a stock Mac), with a scratch HOME and an
# environment of three variables. Per class-A script it proves:
#   a  no guess of a fixed checkout remains (static, whole scripts/ tree)
#   b  a lib beside the script is picked, whatever else is set
#   c  none beside it and SC_SYSTEM_REPO exported: $SC_SYSTEM_REPO/scripts/lib
#   d  none beside it and a paths.env via SC_PATHS_ENV: that file's repo; the
#      environment wins over the file
#   e  nothing: the one line, status 1, no stdout, nothing created under HOME
#      -- even with the author's own checkout layout planted under HOME,
#      which the old guess would have used
# Exit 77 when a needed tool is missing.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS="$REPO/scripts"
HARNESS_BASH=/bin/bash
[ -x "$HARNESS_BASH" ] || HARNESS_BASH="$(command -v bash)"

for tool in awk sed readlink mktemp grep find git; do
  command -v "$tool" >/dev/null 2>&1 || { echo "SKIP: $tool is not installed"; exit 77; }
done

OK=0 BAD=0
ok()  { OK=$((OK + 1)); }
bad() { BAD=$((BAD + 1)); printf 'FAIL: %s\n' "$*"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/lib-resolution.XXXXXX")" || { echo "SKIP: no scratch directory"; exit 77; }
T="$(cd -P "$T" && pwd)"
trap 'rm -rf "$T"' EXIT

# Every class-A script: the scripts whose resolution block this suite cuts out
# and runs. `name[:variable]`; the variable defaults to _LIBDIR. _SCRIPTDIR
# means the script keeps the scripts directory, not the lib directory.
CLASS_A="
agent-arm.sh:ARM_LIB agentic-screens-install.sh agy-profile.sh agy-session.sh
archive-conversation.sh artifact-url.sh artifacts-reconcile.sh chrome-ua-update.sh
chrome-web-app-icons.sh claude-auth.sh claude-delegation-guard.sh claude-hive.sh
claude-launch.sh claude-plugins-ensure.sh claude-resume-compact.sh
claude-safari-ios-export.sh:_SCRIPTDIR claude-sessions.sh claude-sudo-session.sh claude-task.sh
claude-team.sh clone-repos.sh codex-session.sh downloads-to-drive.sh drive-offload.sh
drive-viewer-deploy.sh drive-viewer-keys.sh erase-readiness.sh fetch-installers.sh flake-publish.sh
filing-sweep.sh filing-system.sh fleet-session-end.sh:_libdir fm-task.sh
fresh-mac-vm.sh generate-mcp-config.sh git-wip-backup.sh google-photos-mcp-install.sh grant-fda.sh
html-sidecars.sh icloud-drive-mirror.sh identity-install.sh install-apps.sh mail-quick-actions.sh
mcp-auth-warm.sh messages-backup.sh model-brain.sh pending-setup.sh remote-access.sh privacy.sh
relock-commit.sh resilience-backup.sh
secrets-doctor.sh secrets-edit.sh secrets-init.sh selective-vpn.sh self-sync.sh
signing-import.sh:_SCRIPTDIR src-inputs-stamp.sh switch-drive-jobs.sh switch-warm.sh
sync-ssh-keys.sh tools-update.sh wblock-source-install.sh xcode-signin.sh
"

# What may still spell the author's checkout outside a comment, and why. A
# file listed here that no longer does is reported, so the list only shrinks.
# Empty since 2026-12-13: the two MCP launchers no longer guess a checkout under
# the real home (they read SC_SYSTEM_REPO, then paths.env, and stop with one line).
ALLOW_GUESS="
"

fail_line_text='cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)'

# ── a: no guess of a fixed checkout path outside comments ────────────────────
# (the first-run script is out of this tree walk by pathspec, like everywhere)
hits="$(cd "$REPO" && git grep -n 'Github/system-config' -- scripts ':!scripts/boot*' 2>/dev/null)" || hits=""
nocomment="$(printf '%s\n' "$hits" | awk -F: 'NF >= 3 { line = $0; sub(/^[^:]*:[0-9]+:/, "", line); if (line !~ /^[[:space:]]*#/) print $1 ":" $2 ":" line }')"
allowed_files="$(printf '%s\n' "$ALLOW_GUESS" | awk -F'|' 'NF == 2 { print $1 }')"
unexpected="$(printf '%s\n' "$nocomment" | ALLOWED="$allowed_files" awk -F: 'BEGIN { n = split(ENVIRON["ALLOWED"], a, "\n"); for (i = 1; i <= n; i++) ok[a[i]] = 1 } NF && !($1 in ok)')"
if [ -z "$unexpected" ]; then ok; else
  bad "a: a fixed checkout path is still guessed outside a comment:"
  printf '%s\n' "$unexpected" | cut -c1-170 | sed 's/^/    /'
fi
for f in $allowed_files; do
  if printf '%s\n' "$nocomment" | grep -q "^$f:"; then ok
  else bad "a: $f is on the allowlist but no longer guesses a checkout: drop it from ALLOW_GUESS"; fi
done

# ── cut out and run each resolution block ────────────────────────────────────
# The block ends at the failure line (before the change: at the guess). It
# starts at the first column-0 definition of a directory variable within 40
# lines above it; everything between is part of the block, so a variable the
# fallback depends on (_SELF_DIR, SCRIPT_DIR, HERE, SELF, here, _arm_dir) is
# defined the way the script defines it.
DEFS='_arm_dir|_SELF_DIR|_SCRIPTDIR|SCRIPT_DIR|HERE|SELF|SELF_DIR|here|_LIBDIR|_libdir|ARM_LIB'
extract() {  # extract <script>: prints the block, or fails
  awk -v defs="^(${DEFS})=" -v failtext="$fail_line_text" '
    { line[NR] = $0 }
    END {
      e = 0
      for (i = 1; i <= NR; i++) if (index(line[i], failtext)) { e = i; break }
      if (!e) {  # unchanged shape: the guess line, or the last of two within 3 lines
        for (i = 1; i <= NR; i++) if (line[i] ~ /\|\| (_LIBDIR|_libdir|ARM_LIB|_SCRIPTDIR)=.*Github\/system-config/) {
          e = i
          for (j = i + 1; j <= i + 3 && j <= NR; j++) if (line[j] ~ /\|\| (_LIBDIR|_libdir|ARM_LIB|_SCRIPTDIR)=.*Github\/system-config/) e = j
          break
        }
      }
      if (!e) exit 1
      s = 0
      for (i = (e > 40 ? e - 40 : 1); i <= e; i++) if (line[i] ~ defs) { s = i; break }
      if (!s) exit 1
      for (i = s; i <= e; i++) print line[i]
    }' "$1"
}

run_block() {  # run_block <dir> <name> <var> <stdout> <stderr> [VAR=value ...]; returns the status
  local d="$1" name="$2" var="$3" out="$4" err="$5" expr; shift 5
  case "$var" in
    _SCRIPTDIR) expr='$_SCRIPTDIR/lib' ;;
    *)          expr="\$$var" ;;
  esac
  printf '%s\n' 'set -euo pipefail' "$(cat "$d/block")" "printf 'LIB=%s\\n' \"$expr\"" > "$d/bin/$name"
  env -i PATH=/usr/bin:/bin:/usr/sbin HOME="$d/home" REAL_HOME="$d/home" "$@" \
    "$HARNESS_BASH" "$d/bin/$name" > "$out" 2> "$err"
}

provision() {  # provision <root>: the files a resolution check may look for
  mkdir -p "$1/scripts/lib"
  : > "$1/scripts/lib/proc.sh"; : > "$1/scripts/lib/paths.sh"; : > "$1/scripts/lib/installers.sh"
  : > "$1/scripts/src-inputs-stamp.sh"
}

for entry in $CLASS_A; do
  name="${entry%%:*}"; var="${entry#*:}"; [ "$var" = "$entry" ] && var=_LIBDIR
  f="$SCRIPTS/$name"
  [ -f "$f" ] || { bad "$name: not found under scripts/"; continue; }
  d="$T/$name"; mkdir -p "$d/bin" "$d/home" "$d/repoenv" "$d/repofile"
  if ! extract "$f" > "$d/block" || [ ! -s "$d/block" ]; then bad "$name: no resolution block found"; continue; fi
  nlines="$(wc -l < "$d/block" | tr -d ' ')"
  if [ "$nlines" -gt 25 ]; then bad "$name: the cut block is $nlines lines (>25): the harness is cutting too much"; continue; fi

  # b: a lib beside the script is picked, whatever the environment says
  provision "$d/repoenv"
  provision "$d/bin"; mv "$d/bin/scripts/lib" "$d/bin/lib"; mv "$d/bin/scripts/src-inputs-stamp.sh" "$d/bin/src-inputs-stamp.sh"; rmdir "$d/bin/scripts"
  run_block "$d" "$name" "$var" "$d/out" "$d/err" SC_SYSTEM_REPO="$d/repoenv" SC_PATHS_ENV="$d/none"; rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/out")" = "LIB=$d/bin/lib" ]; then ok
  else bad "$name b: lib beside the script not picked (rc=$rc, out=$(tr '\n' ' ' < "$d/out"), err=$(head -c 200 "$d/err" | tr '\n' ' '))"; fi

  # from here on nothing sits beside the script
  rm -rf "$d/bin/lib" "$d/bin/src-inputs-stamp.sh"

  # c: SC_SYSTEM_REPO exported
  run_block "$d" "$name" "$var" "$d/out" "$d/err" SC_SYSTEM_REPO="$d/repoenv" SC_PATHS_ENV="$d/none"; rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/out")" = "LIB=$d/repoenv/scripts/lib" ]; then ok
  else bad "$name c: SC_SYSTEM_REPO not used (rc=$rc, out=$(tr '\n' ' ' < "$d/out"), err=$(head -c 200 "$d/err" | tr '\n' ' '))"; fi

  # d: only a paths.env; and the environment wins over the file
  provision "$d/repofile"
  printf "SC_OTHER='x'\nSC_SYSTEM_REPO='%s'\nSC_AFTER='y'\n" "$d/repofile" > "$d/paths.env"
  run_block "$d" "$name" "$var" "$d/out" "$d/err" SC_PATHS_ENV="$d/paths.env"; rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/out")" = "LIB=$d/repofile/scripts/lib" ]; then ok
  else bad "$name d: paths.env not read (rc=$rc, out=$(tr '\n' ' ' < "$d/out"), err=$(head -c 200 "$d/err" | tr '\n' ' '))"; fi
  run_block "$d" "$name" "$var" "$d/out" "$d/err" SC_SYSTEM_REPO="$d/repoenv" SC_PATHS_ENV="$d/paths.env"; rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/out")" = "LIB=$d/repoenv/scripts/lib" ]; then ok
  else bad "$name d: the environment does not win over paths.env (rc=$rc, out=$(tr '\n' ' ' < "$d/out"))"; fi

  # c2/d2: a sibling the script keys on is beside it (tools-update's
  # src-inputs-stamp.sh) but the lib is not: the lib is still found
  : > "$d/bin/src-inputs-stamp.sh"
  run_block "$d" "$name" "$var" "$d/out" "$d/err" SC_SYSTEM_REPO="$d/repoenv" SC_PATHS_ENV="$d/none"; rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/out")" = "LIB=$d/repoenv/scripts/lib" ]; then ok
  else bad "$name c2: with a sibling but no lib, SC_SYSTEM_REPO not used (rc=$rc, out=$(tr '\n' ' ' < "$d/out"), err=$(head -c 200 "$d/err" | tr '\n' ' '))"; fi
  run_block "$d" "$name" "$var" "$d/out" "$d/err" SC_PATHS_ENV="$d/paths.env"; rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$d/out")" = "LIB=$d/repofile/scripts/lib" ]; then ok
  else bad "$name d2: with a sibling but no lib, paths.env not read (rc=$rc, out=$(tr '\n' ' ' < "$d/out"), err=$(head -c 200 "$d/err" | tr '\n' ' '))"; fi
  run_block "$d" "$name" "$var" "$d/out" "$d/err" SC_PATHS_ENV="$d/none"; rc=$?
  if [ "$rc" -eq 1 ] && [ "$(cat "$d/err")" = "$name: $fail_line_text" ]; then ok
  else bad "$name e2: with a sibling but no lib and nothing configured: expected the one line and status 1 (rc=$rc, err='$(head -c 200 "$d/err" | tr '\n' '|')')"; fi
  rm -f "$d/bin/src-inputs-stamp.sh"

  # e: nothing configured, the author's layout planted under HOME
  provision "$d/home/Github/system-config"
  before="$(cd "$d/home" && find . | LC_ALL=C sort)"
  run_block "$d" "$name" "$var" "$d/out" "$d/err" SC_PATHS_ENV="$d/none"; rc=$?
  after="$(cd "$d/home" && find . | LC_ALL=C sort)"
  want="$name: $fail_line_text"
  if [ "$rc" -eq 1 ] && [ "$(cat "$d/err")" = "$want" ] && [ ! -s "$d/out" ] && [ "$before" = "$after" ]; then ok
  else bad "$name e: expected one line, status 1, no stdout, no new files (rc=$rc, err='$(head -c 200 "$d/err" | tr '\n' '|')', out='$(head -c 80 "$d/out")', home changed: $([ "$before" = "$after" ] && echo no || echo yes))"; fi

  # every guard names its failure once per resolution
  nf="$(grep -c -F "$fail_line_text" "$f" || true)"
  if [ "$nf" -ge 1 ]; then ok; else bad "$name: no failure line in the script"; fi
done

# ── the failure wording appears only in class-A scripts ──────────────────────
others="$(cd "$REPO" && git grep -l -F "$fail_line_text" -- scripts ':!scripts/boot*' 2>/dev/null | sed 's#scripts/##' | LC_ALL=C sort)"
listed="$(for entry in $CLASS_A; do printf '%s\n' "${entry%%:*}"; done | LC_ALL=C sort)"
extra="$(printf '%s\n' "$others" | grep -vxF -f <(printf '%s\n' "$listed") | grep -v '^$' || true)"
if [ -z "$extra" ]; then ok; else bad "scripts carry the failure line but are not in CLASS_A (add them): $(printf '%s' "$extra" | tr '\n' ' ')"; fi

# ── the three scripts that read the checkout from the environment alone ──────
# (checkout-probes.sh: environment, then paths.env, then one line; 2026-12-13)
probes_out="$(bash "$(dirname "${BASH_SOURCE[0]}")/checkout-probes.sh" 2>&1)"; probes_rc=$?
printf '%s\n' "$probes_out" | grep -E 'FAIL|passed,'
[ "$probes_rc" -eq 0 ] || BAD=$((BAD + 1))

printf '%d passed, %d failed\n' "$OK" "$BAD"
[ "$BAD" -eq 0 ]
