#!/usr/bin/env bash
# The store's free-space floor now that the daemon's auto-GC is off
# (2026-10-07): lib/nix-gc.sh's decision, the root low-disk check
# (nix-lowdisk-gc.sh) and nix-switch's pre-update collection, proved with a
# stub df and a stub nix-store. Nothing here collects garbage, needs root or
# touches the real $HOME: the stubs are handed over by absolute path through
# the scripts' own override variables, because the low-disk script's default
# nix-store is the real profile's and a missed override would run a real GC.
#
#   bash test/nix-gc/run-all.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# Resolved: /var/folders is reached through the /var symlink, and the script
# refuses a lock directory that does not resolve to itself.
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
exists(){ if [ -e "$1" ] || [ -L "$1" ]; then echo yes; else echo no; fi; }

GiB=1073741824

# df stub: reports whatever $T/avail-kib holds as the Available column; an
# empty file makes it fail the way an unreadable mount does.
mkdir -p "$T/bin"
cat >"$T/bin/df" <<EOF
#!/bin/sh
a="\$(cat "$T/avail-kib")"
[ -n "\$a" ] || exit 1
printf 'Filesystem 1024-blocks Used Available Capacity iused ifree %%iused Mounted on\n'
printf '/dev/disk3s7 239362496 1 %s 90%% 1 1 0%% /nix\n' "\$a"
EOF
# nix-store stub: records its arguments and pid, prints what the real one
# prints (per-path lines plus the summary), optionally "frees" space by
# rewriting the df figure, optionally hangs, and exits with $T/gc-rc.
cat >"$T/bin/nix-store" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$T/gc-calls"
echo \$\$ >"$T/gc-pid"
echo "finding garbage collector roots..."
echo "deleting '/nix/store/aaaa-one'"
echo "deleting '/nix/store/bbbb-two'" >&2
echo "deleting '/nix/store/cccc-three'"
[ ! -f "$T/gc-frees-kib" ] || cp "$T/gc-frees-kib" "$T/avail-kib"
[ ! -f "$T/gc-hang" ] || sleep 60
echo "3 store paths deleted, 12.00 MiB freed"
exit "\$(cat "$T/gc-rc" 2>/dev/null || echo 0)"
EOF
chmod +x "$T/bin/df" "$T/bin/nix-store"
set_free() { printf '%d\n' $(( $1 / 1024 )) >"$T/avail-kib"; }

echo "================ 1. lib/nix-gc.sh decides from free space ================"
lib() { (unset NIX_GC_FLOOR_BYTES NIX_GC_TARGET_BYTES; env "$@" bash -c '. "$0"; '"${LIBCMD}" "$W/scripts/lib/nix-gc.sh"); }
LIBCMD='nix_gc_want "$FREE"; echo "rc=$?"'
is "above the floor: nothing to do"      "$(lib FREE=$((11 * GiB)))" "rc=1"
is "at the floor: nothing to do"         "$(lib FREE=$((10 * GiB)))" "rc=1"
is "under it: free up to the target"     "$(lib FREE=$((6 * GiB)))" "$((19 * GiB))
rc=0"
is "target under free: up to the floor"  "$(lib FREE=$((6 * GiB)) NIX_GC_TARGET_BYTES=$((5 * GiB)))" "$((4 * GiB))
rc=0"
is "df failed: never collect on a guess" "$(lib FREE=)" "rc=1"
is "a non-number is not free space"      "$(lib FREE=12abc)" "rc=1"
LIBCMD='echo "$NIX_GC_FLOOR_BYTES $NIX_GC_TARGET_BYTES"'
is "defaults are 10 and 25 GiB"          "$(lib)" "$((10 * GiB)) $((25 * GiB))"
is "a junk override falls back"          "$(lib NIX_GC_FLOOR_BYTES=lots)" "$((10 * GiB)) $((25 * GiB))"
LIBCMD='human_bytes 6120328192'
is "human_bytes"                         "$(lib)" "5.7 GiB"
LIBCMD='nix_store_free_bytes'
set_free $((6 * GiB))
is "free bytes read from df"             "$(lib NIX_GC_DF="$T/bin/df")" "$((6 * GiB))"
echo "N/A" >"$T/avail-kib"
is "a non-numeric df column is no figure" "$(lib NIX_GC_DF="$T/bin/df")" ""
echo "-" >"$T/avail-kib"
is "nor is a dash"                       "$(lib NIX_GC_DF="$T/bin/df")" ""

# ── The low-disk check ──────────────────────────────────────────────────────
# A scratch home whose cache directory exists (nix-switch makes it), and the
# root-owned log and state directories stood in for by ones this user owns.
H="$T/home"; C="$H/.cache/system-config"
LOGD="$T/logs"; STD="$T/state"; LOGF="$LOGD/nix-lowdisk-gc.log"; STAMP="$STD/nix-lowdisk-gc.stamp"
mkdir -p "$C"
lowenv() { echo HOME="$H" NIX_GC_DF="$T/bin/df" NIX_LOWDISK_NIX_STORE="$T/bin/nix-store" NIX_LOWDISK_LOG_DIR="$LOGD" NIX_LOWDISK_STATE_DIR="$STD"; }
# /bin/bash (3.2), not PATH's bash: the launchd daemon runs it with exactly that.
# shellcheck disable=SC2046  # lowenv's words are VAR=value pairs without spaces
low() { env $(lowenv) "$@" /bin/bash "$W/scripts/nix-lowdisk-gc.sh"; }
calls() { if [ -f "$T/gc-calls" ]; then wc -l <"$T/gc-calls" | tr -d ' '; else echo 0; fi; }
cache_untouched() { is "$1" "$(ls -A "$C" | tr '\n' ' ')" ""; }

echo "================ 2. enough space: no collection, no log =================="
set_free $((40 * GiB))
low env; rc=$?
is "exit 0"                              "$rc" "0"
is "nix-store was not run"               "$(calls)" "0"
is "nothing was written"                 "$(exists "$LOGD")$(exists "$STD")" "nono"

echo "================ 3. under the floor: one bounded, logged collection ======"
set_free $((6 * GiB))
low env; rc=$?
is "exit 0"                              "$rc" "0"
is "nix-store ran once"                  "$(calls)" "1"
is "bounded to the target"               "$(head -1 "$T/gc-calls")" "--gc --max-freed $((19 * GiB))"
log="$(cat "$LOGF" 2>/dev/null)"
says "says why it collected"             "$log" "6.0 GiB free on /nix, under the 10.0 GiB floor; collecting up to 19.0 GiB"
says "keeps nix-store's summary"         "$log" "3 store paths deleted, 12.00 MiB freed"
says "counts the per-path lines"         "$log" "(3 store paths deleted)"
saysnt "drops the per-path lines"        "$log" "deleting '/nix/store/"
says "records the exit and free space"   "$log" "nix-store --gc exited 0; 6.0 GiB free on /nix now"
is "the state dir is private"            "$(/usr/bin/stat -f %Lp "$STD")" "700"
is "the log is readable by others"       "$(/usr/bin/stat -f %Lp "$LOGF")" "644"
is "only the stamp is left in state"     "$(ls -A "$STD" | tr '\n' ' ')" "nix-lowdisk-gc.stamp "
cache_untouched "nothing left in the user's cache (the lock is released)"

echo "================ 4. a pass that freed little backs off for 6 hours ======="
is "the stamp asks for the long cooldown" "$(cat "$STAMP")" "21600"
backdate() { touch -t "$(/bin/date -v-"$1"S '+%Y%m%d%H%M.%S')" "$STAMP"; }
backdate 3600
low env; rc=$?
is "an hour later it does not run"       "$(calls)" "1"
backdate 21700
printf '%d\n' $(( 40 * GiB / 1024 )) >"$T/gc-frees-kib"
low env; rc=$?
is "six hours later it runs"             "$(calls)" "2"
is "a pass that freed 34 GiB asks for 30 minutes" "$(cat "$STAMP")" "1800"
rm -f "$T/gc-frees-kib"; set_free $((6 * GiB))
low env
is "inside those 30 minutes it does not run" "$(calls)" "2"
backdate 1900
low env
is "after them it does"                  "$(calls)" "3"
rm -f "$STAMP"

echo "================ 5. a switch holding the lock wins ======================="
# A live pid -- this test's own shell -- owns the lock, as nix-switch would.
ln -s "$$" "$C/nix-maintenance.lock"
low env; rc=$?
is "exit 0"                              "$rc" "0"
is "nix-store did not run"               "$(calls)" "3"
says "it logs that it waited"            "$(cat "$LOGF")" "maintenance holds the lock (pid $$), retrying at the next check"
is "and leaves the owner's lock alone"   "$(readlink "$C/nix-maintenance.lock")" "$$"
rm -f "$C/nix-maintenance.lock"

echo "================ 6. a failed collection is reported, not hidden ========="
echo 3 >"$T/gc-rc"
low env; rc=$?
is "exit is nix-store's"                 "$rc" "3"
says "the log names the exit"            "$(cat "$LOGF")" "nix-store --gc exited 3"
rm -f "$T/gc-rc" "$STAMP"

echo "================ 7. a collection past the bound is killed ==============="
touch "$T/gc-hang"; n="$(calls)"
start=$SECONDS
low env NIX_LOWDISK_GC_TIMEOUT_SECS=2; rc=$?
is "exit 124"                            "$rc" "124"
is "it ran"                              "$(calls)" "$((n + 1))"
is "within the bound, not the 60 s hang" "$([ $((SECONDS - start)) -lt 15 ] && echo yes || echo no)" "yes"
is "the hung nix-store is gone"          "$(kill -0 "$(cat "$T/gc-pid")" 2>/dev/null && echo alive || echo gone)" "gone"
says "the log says it was killed"        "$(cat "$LOGF")" "was still running after 2s and was killed"
is "a killed pass backs off 6 hours"     "$(cat "$STAMP")" "21600"
cache_untouched "the lock is released"
is "no GC output file left"              "$(ls -A "$STD" | tr '\n' ' ')" "nix-lowdisk-gc.stamp "
rm -f "$STAMP"

echo "================ 8. a kill mid-collection gives back what it took ======="
n="$(calls)"
# shellcheck disable=SC2046
env $(lowenv) /bin/bash "$W/scripts/nix-lowdisk-gc.sh" & sp=$!
i=0; while [ "$(calls)" = "$n" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
is "the collection started"              "$(calls)" "$((n + 1))"
is "and holds the lock meanwhile"        "$(readlink "$C/nix-maintenance.lock")" "$sp"
kill -TERM "$sp"; wait "$sp"; rc=$?
is "it exits on TERM"                    "$rc" "143"
i=0; while kill -0 "$(cat "$T/gc-pid")" 2>/dev/null && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
is "taking its nix-store with it"        "$(kill -0 "$(cat "$T/gc-pid")" 2>/dev/null && echo alive || echo gone)" "gone"
cache_untouched "the lock is released"
is "no GC output file left"              "$(ls -A "$STD" | tr '\n' ' ')" "nix-lowdisk-gc.stamp "
rm -f "$T/gc-hang" "$STAMP"

echo "================ 9. nothing is written through a symlink ================"
n="$(calls)"
ln -s "$T/target-stamp" "$STAMP"
err="$(low env 2>&1 >/dev/null)"; rc=$?
is "a symlinked stamp: exit 1"           "$rc" "1"
says "and it says why"                   "$err" "is a symlink; refusing to write through it"
is "nothing created through it"          "$(exists "$T/target-stamp")" "no"
rm -f "$STAMP"
mv "$LOGF" "$T/real.log"; ln -s "$T/target-log" "$LOGF"
low env 2>/dev/null; rc=$?
is "a symlinked log: exit 1"             "$rc" "1"
is "nothing written through it"          "$(exists "$T/target-log")" "no"
rm -f "$LOGF"; mv "$T/real.log" "$LOGF"
mkdir -p "$T/elsewhere"; mv "$STD" "$T/state.real"; ln -s "$T/elsewhere" "$STD"
low env 2>/dev/null; rc=$?
is "a symlinked state dir: exit 1"       "$rc" "1"
is "nothing written into its target"     "$(ls -A "$T/elsewhere" | tr '\n' ' ')" ""
rm -f "$STD"; mv "$T/state.real" "$STD"
chmod 0777 "$STD"
low env 2>/dev/null; rc=$?
is "a state dir others can write: exit 1" "$rc" "1"
chmod 0700 "$STD"
if [ "$(id -u)" -ne 0 ]; then
  low env NIX_LOWDISK_STATE_DIR=/usr 2>/dev/null; rc=$?
  is "a state dir owned by someone else: exit 1" "$rc" "1"
fi
mv "$C" "$T/cache.real"; ln -s "$T/cache.real" "$C"
low env 2>/dev/null; rc=$?
is "a symlinked cache dir: exit 1"       "$rc" "1"
is "no lock made through it"             "$(ls -A "$T/cache.real" | tr '\n' ' ')" ""
says "and the log says why"              "$(cat "$LOGF")" "reached through a symlink"
rm -f "$C"; mv "$T/cache.real" "$C"
is "nix-store never ran in any of these" "$(calls)" "$n"

echo "================ 10. df failing or malformed collects nothing ==========="
n="$(calls)"
: >"$T/avail-kib"
err="$(low env 2>&1 >/dev/null)"; rc=$?
is "df failing: exit 1"                  "$rc" "1"
says "and says so on stderr"             "$err" "no usable free-space figure"
echo "N/A" >"$T/avail-kib"
low env 2>/dev/null; rc=$?
is "a non-numeric column: exit 1"        "$rc" "1"
is "nix-store did not run"               "$(calls)" "$n"

# ── nix-switch's pre-update collection, through --dry-run ───────────────────
echo "================ 11. nix-switch reads the same floor ====================="
# SC_PATHS_ENV names no file: a configured Mac's own paths.env declares its own
# clone, which nix-switch then insists on, so this suite failed in a scratch
# export of the tree on such a Mac (2026-12-20).
plan() { (cd "$W" && HOME="$T/swhome" SC_PATHS_ENV="$T/absent-paths.env" NIX_GC_DF="$T/bin/df" "$@" bash "$W/scripts/nix-switch.sh" --dry-run --no-update 2>&1); }
mkdir -p "$T/swhome"
set_free $((6 * GiB))
out="$(plan env)"
says "under the floor it would collect"  "$out" "would collect garbage first: 6.0 GiB free on /nix, under the 10.0 GiB floor"
set_free $((40 * GiB))
out="$(plan env)"
saysnt "above it, it would not"          "$out" "would collect garbage"
out="$(plan env NIX_GC_FLOOR_BYTES=$((50 * GiB)))"
says "the floor is overridable"          "$out" "under the 50.0 GiB floor"

echo "================ 12. an older checkout without the lib says so ==========="
# nix-switch re-execs the driver of the checkout it switches (PR #212, L12),
# so the libraries always match it; one that lacks lib/nix-gc.sh is broken
# and must stop with a message naming the file, never command-not-found.
OLD="$T/old-checkout"
mkdir -p "$OLD"
git init -q "$OLD" >/dev/null 2>&1
cp -R "$W/scripts" "$OLD/scripts"
# A checkout by nix-switch's own test (flake.nix + hosts/common), so the PWD
# rule picks it on any Mac, not the paths.env repo this one declares.
: >"$OLD/flake.nix"; mkdir -p "$OLD/hosts/common"
rm -f "$OLD/scripts/lib/nix-gc.sh"
set_free $((6 * GiB))
# SC_PATHS_ENV points at an empty file as well: on a managed Mac
# /etc/system-config/paths.env sets SC_SYSTEM_REPO to the real checkout, which
# nix-switch sources after the environment and which then beat $OLD
# (2026-10-07: both checks below failed there, passed on a host without the
# file). The PWD rule above wins either way; this keeps the test off the real
# paths.env entirely.
: > "$T/no-paths.env"
out="$( (cd "$OLD" && HOME="$T/swhome" SC_PATHS_ENV="$T/no-paths.env" SC_SYSTEM_REPO="$OLD" NIX_GC_DF="$T/bin/df" bash "$W/scripts/nix-switch.sh" --dry-run --no-update 2>&1) )"
says "it names the missing library"  "$out" "scripts/lib/nix-gc.sh is missing"
saysnt "no command-not-found"            "$out" "command not found"
saysnt "and no collection is planned"    "$out" "would collect garbage"

# ── nix-housekeeping: the same rule for the daily root sweep ────────────────
# Stub nix, nix-env and nix-collect-garbage, handed over through the script's
# own NIX_HOUSEKEEPING_NIX_BIN, so no generation is deleted and nothing is
# collected; each records its arguments.
NB="$T/nixbin"; mkdir -p "$NB"
for b in nix nix-env nix-collect-garbage; do
  printf '#!/bin/sh\nprintf "%%s %%s\\n" "%s" "$*" >>"%s/hk-calls"\n' "$b" "$T" >"$NB/$b"
  chmod +x "$NB/$b"
done
HKL="$T/hklogs"; HKS="$T/hkstate"; HKLOG="$HKL/nix-housekeeping.log"; HKSTAMP="$HKS/store-optimise.stamp"
# A profile tree standing in for /nix/var/nix/profiles: the system profile in
# a directory only this uid can write, and a per-user profile in a directory
# anyone can write, whose .lock is a symlink planted at a file that must never
# be created. The user's own profile has a planted .lock too. A stub sudo
# records how it was asked to run and runs nothing.
SYSP="$T/sysprof"; UPROF="$H/.local/state/nix/profiles"
mkdir -p "$SYSP/per-user/alice" "$UPROF"
chmod 0755 "$SYSP"; chmod 0777 "$SYSP/per-user/alice"
for i in 1 2 3; do ln -s "/nix/store/x-$i" "$SYSP/system-$i-link"; done
ln -s system-3-link "$SYSP/system"
ln -s /nix/store/x-1 "$SYSP/per-user/alice/profile-1-link"
ln -s profile-1-link "$SYSP/per-user/alice/profile"
ln -s "$T/planted-a" "$SYSP/per-user/alice/profile.lock"
ln -s /nix/store/x-1 "$UPROF/profile-1-link"
ln -s profile-1-link "$UPROF/profile"
ln -s "$T/planted-b" "$UPROF/profile.lock"
printf '#!/bin/sh\nprintf "sudo %%s\\n" "$*" >>"%s/hk-calls"\n' "$T" >"$T/bin/sudo"
chmod +x "$T/bin/sudo"
hk() { env HOME="$H" NIX_HOUSEKEEPING_NIX_BIN="$NB" NIX_HOUSEKEEPING_LOG_DIR="$HKL" NIX_HOUSEKEEPING_STATE_DIR="$HKS" NIX_HOUSEKEEPING_SYSTEM_PROFILES="$SYSP" NIX_HOUSEKEEPING_SUDO="$T/bin/sudo" "$@" /bin/bash "$W/scripts/nix-housekeeping.sh"; }
hkcalls() { if [ -f "$T/hk-calls" ]; then wc -l <"$T/hk-calls" | tr -d ' '; else echo 0; fi; }

echo "================ 13. housekeeping logs and stamps in its own dirs ========"
hk env; rc=$?
is "exit 0"                              "$rc" "0"
calls_txt="$(cat "$T/hk-calls" 2>/dev/null)"
says "it prunes the system profile"      "$calls_txt" "nix-env --profile $SYSP/system --delete-generations +2"
says "it collects"                       "$calls_txt" "nix-collect-garbage "
says "it optimises (no stamp yet)"       "$calls_txt" "nix store optimise"
says "the log is in its log dir"         "$(cat "$HKLOG" 2>/dev/null)" "done."
is "the stamp is in its state dir"       "$(exists "$HKSTAMP")" "yes"
is "the state dir is private"            "$(/usr/bin/stat -f %Lp "$HKS")" "700"
cache_untouched "nothing left in the user's cache (the lock is released)"
hk env
says "a second run skips the optimise"   "$(cat "$HKLOG")" "nix store optimise: skipped"

echo "================ 14. housekeeping writes nothing through a symlink ======="
n="$(hkcalls)"
mv "$HKLOG" "$T/hk-real.log"; ln -s "$T/hk-target-log" "$HKLOG"
err="$(hk env 2>&1 >/dev/null)"; rc=$?
is "a symlinked log: exit 1"             "$rc" "1"
says "and it says why on stderr"         "$err" "is a symlink; refusing to write through it"
is "nothing written through it"          "$(exists "$T/hk-target-log")" "no"
rm -f "$HKLOG"; mv "$T/hk-real.log" "$HKLOG"
mv "$HKSTAMP" "$T/hk-real.stamp"; ln -s "$T/hk-target-stamp" "$HKSTAMP"
hk env 2>/dev/null; rc=$?
is "a symlinked stamp: exit 1"           "$rc" "1"
is "nothing created through it"          "$(exists "$T/hk-target-stamp")" "no"
rm -f "$HKSTAMP"; mv "$T/hk-real.stamp" "$HKSTAMP"
mkdir -p "$T/hk-elsewhere"; mv "$HKL" "$T/hklogs.real"; ln -s "$T/hk-elsewhere" "$HKL"
hk env 2>/dev/null; rc=$?
is "a symlinked log dir: exit 1"         "$rc" "1"
is "nothing written into its target"     "$(ls -A "$T/hk-elsewhere" | tr '\n' ' ')" ""
rm -f "$HKL"; mv "$T/hklogs.real" "$HKL"
chmod 0777 "$HKS"
hk env 2>/dev/null; rc=$?
is "a state dir others can write: exit 1" "$rc" "1"
chmod 0700 "$HKS"
mv "$C" "$T/cache.real"; ln -s "$T/cache.real" "$C"
hk env 2>/dev/null; rc=$?
is "a symlinked cache dir: exit 1"       "$rc" "1"
is "no lock made through it"             "$(ls -A "$T/cache.real" | tr '\n' ' ')" ""
rm -f "$C"; mv "$T/cache.real" "$C"
is "nothing ran in any of these"         "$(hkcalls)" "$n"

echo "================ 15. housekeeping yields to a held lock =================="
n="$(hkcalls)"
ln -s "$$" "$C/nix-maintenance.lock"
hk env; rc=$?
is "exit 0"                              "$rc" "0"
is "nothing ran"                         "$(hkcalls)" "$n"
says "the log says it skipped"           "$(cat "$HKLOG")" "another run holds the lock (pid $$); skipping"
is "and the owner's lock is untouched"   "$(readlink "$C/nix-maintenance.lock")" "$$"
rm -f "$C/nix-maintenance.lock"

echo "================ 16. a user run keeps its own log in its own cache ======="
H2="$T/home2"; mkdir -p "$H2/.cache/system-config"
env HOME="$H2" NIX_HOUSEKEEPING_NIX_BIN="$NB" /bin/bash "$W/scripts/nix-housekeeping.sh"; rc=$?
is "exit 0"                              "$rc" "0"
says "its log is the user's"             "$(cat "$H2/.cache/system-config/nix-housekeeping.log" 2>/dev/null)" "done."
is "and so is its stamp"                 "$(exists "$H2/.cache/system-config/store-optimise.stamp")" "yes"

echo "================ 17. nix-env runs as whoever owns the profile's dir ====="
# Root's pass must neither follow nor wedge on a planted .lock: a profile in a
# directory others can write is skipped, and the user's own profiles are
# handed to sudo -u <their uid> with the same nix-env, never run in-process.
: >"$T/hk-calls"
hk env NIX_HOUSEKEEPING_HOME_UID=4242; rc=$?
calls_txt="$(cat "$T/hk-calls")"
is "exit 0"                              "$rc" "0"
says "the system profile, in a safe dir, runs in-process" "$calls_txt" "nix-env --profile $SYSP/system --delete-generations +2"
saysnt "the profile in a writable dir is not touched" "$calls_txt" "$SYSP/per-user/alice/profile"
says "and the log says it was skipped"   "$(cat "$HKLOG")" "skipping $SYSP/per-user/alice/profile: its directory is not one only uid"
says "the user's profile goes through sudo as that user" "$calls_txt" "sudo -n -H -u #4242 $NB/nix-env --profile $UPROF/profile --delete-generations +2"
is "and is never run in-process"         "$(grep -c "^nix-env --profile $UPROF/" "$T/hk-calls")" "0"
is "nix-env ran in-process exactly once" "$(grep -c '^nix-env ' "$T/hk-calls")" "1"
is "no planted lock target was created"  "$(exists "$T/planted-a")$(exists "$T/planted-b")" "nono"
: >"$T/hk-calls"
hk env; rc=$?
says "with no other owner, the user's profile runs in-process" "$(cat "$T/hk-calls")" "nix-env --profile $UPROF/profile --delete-generations +2"
saysnt "and no sudo"                     "$(cat "$T/hk-calls")" "sudo "

echo "================ 18. the activation block never aborts the switch ======="
# Lifted out of nix-gc.nix (so the probe cannot drift from it), Nix's ''${
# escapes undone and the two directories pointed at scratch paths, then run
# under set -e as activation runs it. Not root here, so chown fails too: that
# must warn, not abort.
ACT="$T/activation.sh"
{
  echo 'set -e'
  /usr/bin/sed -n "/preActivation.text = lib.mkBefore ''/,/^    '';/p" "$W/hosts/common/nix-gc.nix" |
    /usr/bin/sed -e '1d' -e '$d' -e "s/''\\\${/\${/g" \
      -e "s#\${maintLogDir}#$T/act-logs#g" -e "s#\${maintStateDir}#$T/act-state#g"
  echo 'echo ACTIVATION-CONTINUED'
} >"$ACT"
printf 'not a directory\n' >"$T/act-logs"
ln -s "$T/nowhere" "$T/act-state"
out="$(/bin/bash "$ACT" 2>&1)"; rc=$?
is "exit 0"                              "$rc" "0"
says "activation carries on past it"     "$out" "ACTIVATION-CONTINUED"
says "a file in the way is moved aside"  "$out" "$T/act-logs was not a directory; moved it aside"
says "so is a symlink"                   "$out" "$T/act-state was not a directory; moved it aside"
is "and the directories exist"           "$([ -d "$T/act-logs" ] && [ ! -L "$T/act-logs" ] && [ -d "$T/act-state" ] && [ ! -L "$T/act-state" ] && echo yes || echo no)" "yes"
is "the stray file is kept, not deleted" "$(cat "$T"/act-logs.stray-* 2>/dev/null)" "not a directory"

echo "================ 19. neither root job chowns anything ===================="
is "no chown in nix-housekeeping.sh"     "$(grep -cE '^[^#]*\bchown\b' "$W/scripts/nix-housekeeping.sh")" "0"
is "no chown in nix-lowdisk-gc.sh"       "$(grep -cE '^[^#]*\bchown\b' "$W/scripts/nix-lowdisk-gc.sh")" "0"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
