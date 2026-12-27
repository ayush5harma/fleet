#!/usr/bin/env bash
# A value-taking option given as the LAST argument must be refused, not looped
# on. The nine scripts parsed `--host) HOST="${2:-}"; shift 2 ;;` with no
# `set -e`: with one argument left `shift 2` fails without shifting, so the
# loop saw `--host` again for ever (confirmed under bash 5 and /bin/bash 3.2;
# install-apps runs as root). Each run is bounded by a 10-second alarm, uses a
# scratch HOME, and the scratch HOME must still be empty afterwards: nothing
# but the argument loop ran. Every script reaches its argument loop having only
# sourced libraries, set variables and (filing-system) re-exec'd itself
# through perl; none of them has done anything yet that touches a file.
# cache-push (`"$2"` under `set -u`) did not hang but died with "$2: unbound
# variable" and exit 1, naming no option.
#
# The middle of the line is the second case (2026-12-13): the guard was only
# `[ $# -ge 2 ]`, so `clone-repos --dir --dry-run` took "--dry-run" as the
# directory and did a real run. Each option is therefore also given another
# option where its value should be ("--zzz": any word starting with `--`), and
# must refuse with the same message and the script's own usage status, and
# touch nothing. NETWORKSETUP names a tool that is not there, so the one script
# that would act on the machine if its guard failed (set-dns-servers) cannot.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# check <script> <usage-error status> <option> [last|mid]
# last (the default): the option is the final argument. mid: another option
# follows it where the value belongs. PRE holds a sub-command to put first.
# DIRS_OK=1: the script makes its log directory before it reads its arguments
# (relock-commit's log_init), so empty directories are allowed in HOME, files
# are not.
check() {
  local script="$1" want_rc="$2" opt="$3" mode="${4:-last}" home="$T/home-$1-$3-${4:-last}" t0 t1 rc out label="$1 $3 ($4)" extra=()
  label="$1 $3 (${4:-last})"
  # ARGS_ONLY="clone-repos safari-open": run only these scripts (to try the
  # suite against an older copy of a few of them).
  if [ -n "${ARGS_ONLY:-}" ]; then case " $ARGS_ONLY " in *" $script "*) ;; *) return 0 ;; esac; fi
  mkdir -p "$home"
  [ "$mode" = mid ] && extra=(--zzz)
  t0=$(date +%s)
  # shellcheck disable=SC2086
  out="$(cd "$T" && HOME="$home" SC_PATHS_ENV="$T/none.env" NETWORKSETUP="$T/no-networksetup" bash -c 'exec perl -e "alarm 10; exec @ARGV" "$@"' _ \
          /bin/bash "$W/scripts/$script.sh" ${PRE:-} "$opt" ${extra[@]+"${extra[@]}"} 2>&1 </dev/null)"; rc=$?
  t1=$(date +%s)
  if [ "$rc" -eq 142 ] || [ $((t1 - t0)) -ge 9 ]; then bad "$label: hung (killed by the alarm after $((t1 - t0)) s)"; return; fi
  [ "$rc" -eq "$want_rc" ] && ok "$label: exits $want_rc" || bad "$label: exit $rc, want $want_rc ($out)"
  case "$out" in *"$opt needs a "*) ok "$label: names the option" ;; *) bad "$label: no '$opt needs a ...' in: $out" ;; esac
  # LOG_OK=1 (fresh-mac-vm): its own die line goes to its log file.
  if [ "${LOG_OK:-0}" = 1 ]; then left="$(find "$home" -type f ! -name '*.log')"
  elif [ "${DIRS_OK:-0}" = 1 ]; then left="$(find "$home" -type f)"; else left="$(ls -A "$home")"; fi
  [ -z "$left" ] && ok "$label: touched nothing in HOME" || bad "$label: HOME now holds: $(printf '%s' "$left" | tr '\n' ' ')"
}
# both <script> <status> <option>...: the last-argument case and the middle one.
both() {
  local s="$1" rc="$2" o; shift 2
  for o in "$@"; do check "$s" "$rc" "$o" last; check "$s" "$rc" "$o" mid; done
}

echo "================ fetch-installers, install-apps, filing-system, filing-sweep: usage status 2"
both fetch-installers 2 --only --host
both install-apps     2 --manifest --host
both filing-system    2 --root
both filing-sweep     2 --root
echo "================ clone-repos: usage status 64"
both clone-repos 64 --log --dir --manifest --role --host --jobs

echo "================ relock-commit, self-sync: usage status 64; safari-open, cache-push: 2"
# Read before trusting the HOME check: in each of these four the argument loop
# runs before any work. relock-commit has sourced its libs, read paths.env (a
# scratch file that does not exist here) and made its log directory; self-sync
# has sourced one lib; cache-push has set two variables; safari-open nothing.
# None has touched a repository, a cache or Safari yet.
DIRS_OK=1 both relock-commit 64 --repo --closure-diff --inputs
both self-sync 64 --repo
both safari-open 2 --profile
both cache-push 2 --env --cache --cachix --upstreams --words --exclude --exclude-paths --public --target-url --timeout --list

echo "================ public-tree-check (3), set-dns-servers, fleet-init (2)"
both public-tree-check 3 --root --words --tree --accept
both set-dns-servers 2 --services
both fleet-init 2 --dir --host --preset --enable --disable --skip-apps --catalogue --fleet --email --name

echo "================ the Drive and filing helpers: usage status 2 (html-sidecars and artifacts-reconcile exit 0 on a bad argument)"
both drive-offload 2 --min-size --dest --exclude
both icloud-drive-mirror 2 --max-size
both downloads-to-drive 2 --hold
both sync-credentials 2 --force
both artifact-publish 2 --title
DIRS_OK=1 both html-sidecars 0 --root
DIRS_OK=1 both artifacts-reconcile 0 --root
DIRS_OK=1 both switch-drive-jobs 2 --drive-root --extra-path --filing-root

echo "================ sub-command scripts: fresh-mac-vm prepare (1: its die), agy-profile init (2)"
# fresh-mac-vm: a value that is another option must die at the option, not be
# taken as a mode name; the last-argument case spun for ever before.
for o in --age-key --ssh-key --icloud; do LOG_OK=1 DIRS_OK=1 PRE=prepare both fresh-mac-vm 1 "$o"; done
PRE=init both agy-profile 2 --home
echo "================ AppleScript arguments: safari-open --profile, set-image-wallpaper"
ap_out="$(bash "$(dirname "${BASH_SOURCE[0]}")/applescript-args.sh" 2>&1)"; ap_rc=$?
printf '%s\n' "$ap_out" | grep -E 'PASS|FAIL'
PASS=$((PASS + $(printf '%s\n' "$ap_out" | grep -c '^  PASS')))
FAIL=$((FAIL + $(printf '%s\n' "$ap_out" | grep -c '^  FAIL')))
[ "$ap_rc" -eq 0 ] || [ "$(printf '%s\n' "$ap_out" | grep -c '^  FAIL')" -gt 0 ] || FAIL=$((FAIL + 1))

echo "================ Owner values read from the owner's declaration, not written in the scripts"
ov_out="$(bash "$(dirname "${BASH_SOURCE[0]}")/owner-values.sh" 2>&1)"; ov_rc=$?
printf '%s\n' "$ov_out" | grep -E 'PASS|FAIL|SKIP'
PASS=$((PASS + $(printf '%s\n' "$ov_out" | grep -c '^  PASS')))
FAIL=$((FAIL + $(printf '%s\n' "$ov_out" | grep -c '^  FAIL')))
[ "$ov_rc" -eq 0 ] || [ "$ov_rc" -eq 77 ] || [ "$(printf '%s\n' "$ov_out" | grep -c '^  FAIL')" -gt 0 ] || FAIL=$((FAIL + 1))

# Two whole files beside the option tables: --help and unknown flags of the
# commands a person types, and every script under macOS's own bash.
for f in help macos-bash; do
  echo "================ $f.sh"
  x_out="$(bash "$(dirname "${BASH_SOURCE[0]}")/$f.sh" 2>&1)"; x_rc=$?
  printf '%s\n' "$x_out" | grep -E 'PASS|FAIL|SKIP'
  PASS=$((PASS + $(printf '%s\n' "$x_out" | grep -c '^  PASS')))
  FAIL=$((FAIL + $(printf '%s\n' "$x_out" | grep -c '^  FAIL')))
  [ "$x_rc" -eq 0 ] || [ "$x_rc" -eq 77 ] || [ "$(printf '%s\n' "$x_out" | grep -c '^  FAIL')" -gt 0 ] || FAIL=$((FAIL + 1))
done

echo
echo "arg-parsing: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
