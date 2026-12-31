#!/usr/bin/env bash
# The sudo_local activation guard (hosts/common/sudo.nix) across generations
# (PR #215 review round 4, H1). A module sudo_local names that will not load
# fails pam_start for every sudo, NOPASSWD included; the guard load-tests
# every module the file names (the Watch module and pam_reattach, L3) before
# /etc/static moves and removes /etc/pam.d/sudo_local after the etc step
# when one fails. Round 3 linked a Watch-less file instead, and the
# NEXT switch's etc-preflight, finding bytes its hash table did not know,
# relinked /etc/static's copy -- the full file naming the module that had
# failed -- one line before activate runs sudo.
#
# So this replays whole switches against a scratch /etc, in activate's order:
#   1. nix-switch's own etc-preflight, with the CURRENT generation's table
#      (then `sudo darwin-rebuild` runs: the first sudo);
#   2. the new generation's preActivation etc-preflight, with ITS table
#      (then `sudo -u` runs: the second);
#   3. the new generation's etc step, guard included (the next sudo is the
#      one after the switch).
# After each stage it asks what sudo would load: no sudo_local (stock macOS,
# Apple's own lines), or a file every module of which the load check passes.
# Anything else is the lock-out, and fails the case.
#
# Real parts: scripts/etc-preflight.sh (changed only to point /etc at the
# scratch tree and to skip its root check), the etc step and the hash table
# as nix evaluates them for the personal Mac (the guard blocks are the same text on
# both hosts), the store load check, the store module and pam_reattach. A
# generation is a scratch directory holding etc/pam.d/sudo_local, the table
# (all etc-preflight reads of activate) and its etc step with the store paths
# swapped for that generation's modules. A broken Watch module is its source
# with a call to a function nothing defines, linked so that the link
# succeeds: dyld refuses it at RTLD_NOW, as sudo would. A broken pam_reattach
# is a stand-in with such a call (a libxpc symbol a macOS update dropped).
#
# The same etc step also runs at every boot, from nix-darwin's activate-system
# daemon, with systemConfig read from the system PROFILE, which nix-switch sets
# before `activate` while the daemon is replaced only at activate's launchd
# step (review round 5, M1). So the boot stage replays a switch that stops in
# between and then the OLD daemon's boot: its systemConfig line (the profile
# pointed at a scratch one) and its etc step, from the daemon script as nix
# evaluates it.
#
# WATCH_AUTH_SYSTEMS="<system closure>..." adds REAL generations as rollback
# targets: each one's own etc-preflight.sh, table, etc step and etc tree, as
# its activate names them, and its built activate-system-start as the daemon
# of the boot stage (for example /run/current-system, or an older build of
# this branch).
#
#   bash test/watch-auth/generations.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT   # -P: readlink -f answers /private/var
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

command -v nix >/dev/null 2>&1 || PATH="$PATH:/nix/var/nix/profiles/default/bin"
command -v nix >/dev/null 2>&1 || { echo "generations: no nix on PATH or in the default profile" >&2; exit 1; }
[ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "generations: needs bash 4 or later, as activate does" >&2; exit 1; }
CC="${CC:-cc}"
# The personal Mac, as the registry declares it (this file names no host).
. "$W/test/lib/hosts.sh" || { echo "generations: the host registry could not be read" >&2; exit 1; }
H=".#darwinConfigurations.\"$REG_PERSONAL\""
ev() { (cd "$W" && nix eval --raw "$@" 2>/dev/null); }

echo "================ fixtures: the store builds, a broken module, the real etc step ================"
WPKG=$(cd "$W" && nix build --no-link --print-out-paths "$H.pkgs.pam-watchid-local" 2>/dev/null)
RPKG=$(cd "$W" && nix build --no-link --print-out-paths "$H.pkgs.pam-reattach" 2>/dev/null)
[ -n "$WPKG" ] && [ -n "$RPKG" ] || { echo "generations: the flake's pam-watchid-local or pam-reattach does not build" >&2; exit 1; }
LOAD="$WPKG/libexec/pam_watchid_local_load"
WREAL="$WPKG/lib/pam/pam_watchid_local.so"
RREAL="$RPKG/lib/pam/pam_reattach.so"
# Stand-in store paths: the same module at two paths stands for two builds.
mod() { mkdir -p "$T/store/$1/lib/pam"; cp "$2" "$T/store/$1/lib/pam/$3"; }
mod watch-ok-1 "$WREAL" pam_watchid_local.so
mod watch-ok-2 "$WREAL" pam_watchid_local.so
mod reattach-a "$RREAL" pam_reattach.so
mod reattach-b "$RREAL" pam_reattach.so
sed 's/^  (void)pamh; (void)flags; (void)argc; (void)argv;$/&\
  extern void pam_watchid_local_no_such_symbol(void); pam_watchid_local_no_such_symbol();/' \
  "$W/helpers/pam_watchid_local.m" > "$T/unresolved.m"
"$CC" -fobjc-arc -O2 -bundle -fvisibility=hidden -o "$T/unresolved.so" "$T/unresolved.m" \
  -framework Foundation -framework LocalAuthentication -framework Security -Wl,-undefined,dynamic_lookup || exit 1
mod watch-broken "$T/unresolved.so" pam_watchid_local.so
cat > "$T/rbroken.c" <<'C'
extern void pam_reattach_no_such_symbol(void);
int pam_sm_authenticate(void *h, int f, int c, const char **v) { (void)h; (void)f; (void)c; (void)v; pam_reattach_no_such_symbol(); return 25; }
int pam_sm_setcred(void *h, int f, int c, const char **v) { (void)h; (void)f; (void)c; (void)v; return 25; }
C
"$CC" -O2 -bundle -o "$T/rbroken.so" "$T/rbroken.c" -Wl,-undefined,dynamic_lookup || exit 1
mod reattach-broken "$T/rbroken.so" pam_reattach.so
is "the store load check passes the store module" "$("$LOAD" "$WREAL" >/dev/null 2>&1; echo $?)" "0"
is "and refuses the broken one" "$("$LOAD" "$T/store/watch-broken/lib/pam/pam_watchid_local.so" >/dev/null 2>&1; echo $?)" "1"
is "it passes the store pam_reattach, resolved" "$("$LOAD" --resolve-only "$RREAL" >/dev/null 2>&1; echo $?)" "0"
is "and refuses the broken one" "$("$LOAD" --resolve-only "$T/store/reattach-broken/lib/pam/pam_reattach.so" >/dev/null 2>&1; echo $?)" "1"

ETC_ON=$(ev "$H.config.system.activationScripts.etc.text")
BOOT_ON=$(ev "$H.config.launchd.daemons.activate-system.script")
ETC_OFF=$(ev "$H" --apply 'c: (c.extendModules { modules = [ { sc.features.watchIdSudo = false; } ]; }).config.system.activationScripts.etc.text')
table() { awk '/^declare -A etcSha256Hashes=\(/ { on = 1; next } on && /^\)/ { exit } on'; }
TABLE=$(ev "$H.config.system.activationScripts.checks.text" | table)
[ -n "$ETC_ON" ] && [ -n "$ETC_OFF" ] && [ -n "$TABLE" ] && [ -n "$BOOT_ON" ] || { echo "generations: nix eval gave no etc step or hash table" >&2; exit 1; }
# A generation from before #215: nix-darwin's etc step without the guard.
ETC_OLD=$(printf '%s\n' "$ETC_ON" | awk '/^# sudo_local .*guard, (before|after)/ { skip = 1 } skip && /^$/ { skip = 0 } !skip')
first=$(printf '%s\n' "$ETC_ON" | grep -m1 .)
case "$first" in '# sudo_local '*'guard, before'*) ok "the load test is the first thing in the etc step, before /etc/static moves" ;;
  *) bad "the etc step does not start with the guard: '$first'" ;; esac
case "$ETC_ON" in *'/etc/static -type l'*'# sudo_local '*'guard, after'*) ok "and the removal comes after nix-darwin has linked sudo_local" ;;
  *) bad "the guard's second block does not follow nix-darwin's linking" ;; esac
case "$BOOT_ON" in *'systemConfig=$(cat /nix/var/nix/profiles/system/systemConfig)'*'# sudo_local '*'guard, before'*'/etc/static -type l'*'guard, after'*)
    ok "the boot daemon reads systemConfig from the system profile, then runs the same guarded etc step" ;;
  *) bad "the boot daemon's script is not shaped as this harness assumes" ;; esac
is "nix-darwin is told no hash for sudo_local: nothing but its own link is ever accepted" \
   "$(ev "$H.config.environment.etc.\"pam.d/sudo_local\".knownSha256Hashes" --apply 'builtins.concatStringsSep " "')" ""

R="$T/root"
# scratch <file>: the file with /etc pointed at the scratch tree and the root
# check of etc-preflight.sh skipped.
scratch() { sed -e "s|\([[:space:]=\"(#]\)/etc\([/[:space:]\"]\)|\1$R/etc\2|g" -e 's/"$(id -u)" -ne 0/0 -ne 0/' "$1"; }
scratch "$W/scripts/etc-preflight.sh" > "$T/etc-preflight.sh"

# gen <name> <reattach> <watch|-> <on|off|old>: a generation of the repo's own
# design whose sudo_local names those stand-in modules (off: watchIdSudo =
# false; old: before #215, no guard).
gen() {
  local d="$T/gens/$1" r="$T/store/$2/lib/pam/pam_reattach.so" w="$T/store/$3/lib/pam/pam_watchid_local.so" text
  mkdir -p "$d/etc/pam.d"
  { printf 'auth       optional       %s ignore_ssh\n' "$r"
    [ "$3" = - ] || printf 'auth       sufficient     %s timeout=30\n' "$w"
    printf 'auth       sufficient     pam_tid.so\n'; } > "$d/sudo_local"
  ln -s "$d/sudo_local" "$d/etc/pam.d/sudo_local"
  { echo 'declare -A etcSha256Hashes=('; printf '%s\n' "$TABLE"; echo ')'; } > "$d/activate"
  case "$4" in on) text=$ETC_ON ;; off) text=$ETC_OFF ;; old) text=$ETC_OLD ;; esac
  text=${text//"$WREAL"/"$w"}; text=${text//"$RREAL"/"$r"}
  printf '%s\n' "$text" > "$d/etc-step.raw"; scratch "$d/etc-step.raw" > "$d/etc-step"
  cp "$T/etc-preflight.sh" "$d/etc-preflight.sh"
  if [ "$4" = on ]; then
    text=${BOOT_ON//"$WREAL"/"$w"}; text=${text//"$RREAL"/"$r"}
    printf '%s\n' "$text" > "$d/daemon"; bootstep "$d/daemon" "$d/boot-step"
  fi
}
# bootstep <daemon script> <out>: the daemon's systemConfig line, with the
# system profile pointed at the scratch one, and its etc step to the end.
bootstep() {
  awk '/^systemConfig=\$\(cat .*\/systemConfig\)$/ { print } /^# sudo_local .*guard, before/ || /^# Set up the statically computed bits of \/etc/ { on = 1 } on' "$1" \
    | sed "s|/nix/var/nix/profiles/system|$T/profile|g" > "$2.raw"
  scratch "$2.raw" > "$2"
}
# real <name> <system closure>: a real generation, its parts as its activate names them.
real() {
  local d="$T/gens/$1" a="$2/activate" pre
  [ -r "$a" ] || { bad "$2: no activate"; return 1; }
  mkdir -p "$d"; ln -s "$2/etc" "$d/etc"; ln -s "$a" "$d/activate"
  pre=$(awk '/act_run etc-preflight/ { print $NF; exit }' "$a"); [ -r "$pre" ] || pre="$W/scripts/etc-preflight.sh"
  scratch "$pre" > "$d/etc-preflight.sh"
  awk '/^# sudo_local .*guard, before/ || /^# Set up the statically computed bits of \/etc/ { on = 1 } on && /^# Set defaults/ { exit } on' "$a" > "$d/etc-step.raw"
  scratch "$d/etc-step.raw" > "$d/etc-step"
  # after `exec` in the /bin/sh shape, an argument of its own behind a launcher
  pre=$(grep -o '/nix/store/[^<]*activate-system-start' "$2/Library/LaunchDaemons/org.nixos.activate-system.plist" 2>/dev/null | head -n 1)
  [ -r "$pre" ] && bootstep "$pre" "$d/boot-step"
}

# state: what sudo would load now.
state() {
  local f="$R/etc/pam.d/sudo_local" so
  if [ ! -e "$f" ]; then if [ -L "$f" ]; then echo dangling; else echo absent; fi; return; fi
  for so in $(awk '$1 == "auth" && $3 ~ /^\// { print $3 }' "$f"); do
    case "$so" in
      */pam_watchid_local.so) "$LOAD" "$so" >/dev/null 2>&1 || { echo "BROKEN:$so"; return; } ;;
      *) "$LOAD" --resolve-only "$so" >/dev/null 2>&1 || { echo "BROKEN:$so"; return; } ;;
    esac
  done
  echo loads
}
# reset: a fresh scratch /etc on generation "prev", as nix-darwin left it.
reset() {
  rm -rf "$R"; mkdir -p "$R/etc/pam.d" "$T/profile"
  ln -s "$T/gens/prev/etc" "$R/etc/static"
  ln -s "$R/etc/static/pam.d/sudo_local" "$R/etc/pam.d/sudo_local"
  CUR=prev PROFILE=prev DAEMON=prev
}
# switch <gen>: one activation of <gen>; sets SEEN (the state after each of the
# three stages), ERC (the etc step's exit code) and EERR (what it printed).
switch() {
  local d="$T/gens/$1"
  PROFILE=$1   # nix-switch sets the profile before activate runs
  ETC_PREFLIGHT_ACTIVATE="$T/gens/$CUR/activate" /bin/bash "$T/gens/$CUR/etc-preflight.sh" >>"$T/preflight.log" 2>&1
  SEEN=$(state)
  ETC_PREFLIGHT_ACTIVATE="$d/activate" /bin/bash "$d/etc-preflight.sh" >>"$T/preflight.log" 2>&1
  SEEN="$SEEN $(state)"
  # The group's redirect keeps bash's own "Terminated" notice out of the output.
  ERC=0
  { systemConfig="$d" bash -c "set -e; set -o pipefail
$(cat "$d/etc-step")" >/dev/null 2>"$T/etc.err"; } 2>/dev/null || ERC=$?
  EERR=$(grep -v '^setting up /etc' "$T/etc.err")
  SEEN="$SEEN $(state)"
  CUR=$1
  [ "${2:-}" = stops ] || DAEMON=$1   # activate's launchd step, much later
}
# stop_early <gen>: a switch to <gen> that stops before its etc step (the
# secrets gate, Ctrl-C): the profile is <gen>, nothing else changed.
stop_early() {
  PROFILE=$1
  ETC_PREFLIGHT_ACTIVATE="$T/gens/$CUR/activate" /bin/bash "$T/gens/$CUR/etc-preflight.sh" >>"$T/preflight.log" 2>&1
  ETC_PREFLIGHT_ACTIVATE="$T/gens/$1/activate" /bin/bash "$T/gens/$1/etc-preflight.sh" >>"$T/preflight.log" 2>&1
}
# boot: the installed daemon (DAEMON's) runs its etc step at boot, with the
# system profile on PROFILE; sets BRC and BERR.
boot() {
  printf '%s\n' "$T/gens/$PROFILE" > "$T/profile/systemConfig"
  BRC=0
  { bash -c "set -e; set -o pipefail
$(cat "$T/gens/$DAEMON/boot-step")" >/dev/null 2>"$T/boot.err"; } 2>/dev/null || BRC=$?
  BERR=$(grep -v '^setting up /etc' "$T/boot.err")
  CUR=$PROFILE
}
# path <label> <gen>... : from "prev", switch through each generation in turn;
# every stage of every switch must leave sudo working.
path() {
  local label=$1 g all=""; shift
  reset
  for g; do switch "$g"; all="$all $SEEN"; done
  case "$all" in
    *BROKEN*|*dangling*) bad "$label: sudo would load a module that does not load at some stage:$all" ;;
    *) ok "$label: sudo works at every stage ($all )" ;;
  esac
}
linked() { readlink -f "$R/etc/pam.d/sudo_local"; }

gen prev        reattach-a watch-ok-1   on
gen n           reattach-a watch-broken on
gen n-again     reattach-a watch-broken on
gen moved       reattach-b watch-broken on
gen fixed       reattach-b watch-ok-2   on
gen off         reattach-b -            off
gen old         reattach-b -            old
gen nr          reattach-broken watch-ok-1 on
gen off-nr      reattach-broken -       off
gen old-nr      reattach-broken -       old

echo
echo "================ the switch whose module does not load ================"
reset; switch n
is "nix-switch's etc-preflight and the new one leave sudo_local alone; the etc step removes it" "$SEEN" "loads loads absent"
is "and activation goes on" "$ERC" "0"
case "$EERR" in *'pam_watchid_local.so: does not load'*'WARNING: a module '*'/etc/pam.d/sudo_local names does not load on this Mac'*'so the file was removed'*)
    ok "and the switch says so, the load check naming the module" ;;
  *) bad "no warning from the guard: '$EERR'" ;; esac
is "nothing is left moved aside" "$(find "$R/etc/pam.d" -maxdepth 1 -name 'sudo_local.*' | wc -l | tr -d ' ')" "0"
reset; switch nr
is "a pam_reattach that does not load, the Watch module fine: removed too" "$SEEN" "loads loads absent"
case "$EERR" in *'pam_reattach.so: does not load'*'WARNING: a module '*) ok "and the load check names pam_reattach" ;;
  *) bad "no warning naming pam_reattach: '$EERR'" ;; esac
reset; switch off-nr
is "with the Watch line off the guard still runs: a broken pam_reattach is removed" "$SEEN" "loads loads absent"
reset; switch fixed
is "every module loads: sudo_local is nix-darwin's link to the new file" "$(readlink "$R/etc/pam.d/sudo_local") $(linked)" \
   "$R/etc/static/pam.d/sudo_local $T/gens/fixed/sudo_local"
is "and the guard says nothing" "$EERR" ""

echo
echo "================ every switch after it ================"
path "the same generation again (nix-switch --no-update)" n n-again
is "  and sudo_local stays removed" "$(state)" "absent"
path "an updating switch, module still broken, pam_reattach's path moved" n moved
is "  and sudo_local stays removed" "$(state)" "absent"
path "an updating switch whose module loads" n fixed
is "  and sudo_local is the new generation's" "$(linked)" "$T/gens/fixed/sudo_local"
path "sc.features.watchIdSudo = false" n off
is "  and sudo_local is the Watch-less generation's" "$(linked)" "$T/gens/off/sudo_local"
path "a rollback to the generation before" n prev
is "  and sudo_local is that generation's again" "$(linked)" "$T/gens/prev/sudo_local"
path "a rollback to a generation from before #215 (no guard; its pam_reattach loads, and it has no Watch line)" n old
is "  and sudo_local is that generation's" "$(linked)" "$T/gens/old/sudo_local"
path "removed, then removed again, then fixed" n moved fixed
path "pam_reattach broken, then an update that fixes it" nr fixed
# The known limit (round 5, L1): a generation from before #215 has no guard,
# and its pam_reattach imports the same libxpc symbols, so after the macOS
# update that broke this one, a rollback relinks its own, equally broken
# file. Fix forward; the WARNING and pending say so.
reset; switch nr; switch old-nr
case "$SEEN" in *' BROKEN:'*'pam_reattach.so') ok "known limit: pam_reattach broken, then a rollback to a pre-#215 generation whose pam_reattach is broken too: linked unguarded" ;;
  *) bad "the pre-#215 rollback with a broken pam_reattach did not show the known limit: $SEEN" ;; esac
path "pam_reattach broken with the Watch line off, then fixed" off-nr off

echo
echo "================ a switch that stops between the link and the removal ================"
# From the moment /etc/static moves until the guard's second block, sudo_local
# names the module that failed; the EXIT trap removes it if activate stops
# there (review round 4, L1). <command> runs right after /etc/static moves.
stopped() {   # stopped <gen> <new gen> <command>
  cp -R "$T/gens/$1" "$T/gens/$2"
  awk -v cmd="$3" '{ print } /^ln -sfn .*\/etc\/static$/ { print cmd }' "$T/gens/$1/etc-step" > "$T/gens/$2/etc-step"
}
for how in 'false:a set -e failure in the linking' 'kill -INT $$:Ctrl-C' 'kill -TERM $$:SIGTERM'; do
  stopped n "stop-${how%%:*}" "${how%%:*}"
  reset; switch "stop-${how%%:*}"
  if [ "$ERC" -ne 0 ]; then ok "${how#*:}: activate stops (rc=$ERC)"; else bad "${how#*:}: the injected stop did not stop activate"; fi
  is "${how#*:}: and sudo_local is removed, not left naming the module that failed" "$(state)" "absent"
done
stopped fixed stop-fixed false
reset; switch stop-fixed
is "a module that loads: the same stop leaves nix-darwin's link (no trap was set)" "$(state)" "loads"

echo
echo "================ at boot, after a switch that stopped before its launchd step ================"
# The daemon installed is the previous generation's; the profile is the new
# one. It must test the file it links, not its own generation's modules.
reset; stop_early n; boot
is "stopped before the etc step, module broken: the old daemon's boot removes sudo_local" "$(state)" "absent"
is "  and its etc step exits 0" "$BRC" "0"
case "$BERR" in *'pam_watchid_local.so: does not load'*'WARNING: a module '*) ok "  and says so, naming the module" ;;
  *) bad "  no warning at boot: '$BERR'" ;; esac
reset; switch n stops; boot
is "stopped after the guard removed it: the old daemon's boot keeps it removed" "$(state)" "absent"
reset; stop_early nr; boot
is "stopped before the etc step, pam_reattach broken: removed at boot" "$(state)" "absent"
reset; stop_early fixed; boot
is "stopped before the etc step, every module loads: boot links the new generation's file" "$(state) $(linked)" "loads $T/gens/fixed/sudo_local"
reset; switch n; boot
is "a complete switch whose module failed, then a reboot: still removed" "$(state)" "absent"
# A module that stops loading after a good switch (a macOS update, whose own
# reboot runs the daemon): profile and daemon agree, and the guard re-runs.
reset; cp "$T/store/watch-ok-1/lib/pam/pam_watchid_local.so" "$T/ok.so"
cp -f "$T/unresolved.so" "$T/store/watch-ok-1/lib/pam/pam_watchid_local.so"
boot
is "a module that stopped loading after the switch: the next boot removes sudo_local" "$(state)" "absent"
cp -f "$T/ok.so" "$T/store/watch-ok-1/lib/pam/pam_watchid_local.so"

echo
echo "================ control: the harness sees round 3's lock-out ================"
# Round 3's fallback, as it stood after the failed switch: sudo_local linked
# to a Watch-less file this generation's table does not know, /etc/static on
# the generation whose module failed. The next switch's etc-preflight alone
# turns that into the lock-out, so the checks above can see one.
reset; switch n
gen r3 reattach-a - off
ln -s "$T/gens/r3/sudo_local" "$R/etc/pam.d/sudo_local"
ETC_PREFLIGHT_ACTIVATE="$T/gens/fixed/activate" /bin/bash "$T/gens/fixed/etc-preflight.sh" >>"$T/preflight.log" 2>&1
case "$(state)" in BROKEN:*) ok "a Watch-less sudo_local with unknown bytes is relinked to the module that failed: locked out" ;;
  *) bad "the control did not reproduce the lock-out: $(state)" ;; esac

if [ -n "${WATCH_AUTH_SYSTEMS:-}" ]; then
  echo
  echo "================ rollbacks to real generations ================"
  n=0
  for sys in $WATCH_AUTH_SYSTEMS; do
    n=$((n+1)); real "real$n" "$sys" || continue
    path "a rollback to $(basename "$sys")" n "real$n"
    is "  and its etc step ran" "$ERC" "0"
    is "  and sudo_local is that generation's" "$(linked)" "$(readlink -f "$sys/etc/pam.d/sudo_local")"
    [ -r "$T/gens/real$n/boot-step" ] || { bad "  $(basename "$sys"): no activate-system-start"; continue; }
    reset; switch "real$n"; stop_early n; boot
    if grep -q 'pam_refused' "$T/gens/real$n/boot-step"; then
      is "  its boot daemon, after a stopped switch to a broken generation: sudo_local removed" "$(state)" "absent"
    else
      case "$(state)" in BROKEN:*) ok "  known limit: its boot daemon tests no file (no guard, or round 4's baked-in paths) and links the broken one" ;;
        *) bad "  a daemon without the run-time guard did not show the known limit: $(state)" ;; esac
    fi
  done
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
