#!/usr/bin/env bash
# uv's managed Python gets its patch releases (2026-12-22). `uv python install
# X.Y` is satisfied by any patch of it already there, so a Mac kept the one it
# first installed for good. tools-update runs `uv python install -U` once,
# bounded, before the steps that use those: 3.15, the newest, and 3.14 for
# gcloud, whose gsutil refuses 3.15.
#
# The block is lifted out of the real tools-update.sh. uv is a stub executable
# first on PATH, never the real one.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()     { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()    { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt() { case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
is()     { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

sed -n '/^# ── uv.s managed Python/,/^fi$/p' "$W/scripts/tools-update.sh" >"$T/block.sh"
sed -n '/^fail_steps=""/,/^# Track a side-project app/p' "$W/scripts/tools-update.sh" >"$T/tufail.sh"
if grep -q 'uv python install -U ' "$T/block.sh"; then
  ok "lifted the patch block out of the real tools-update.sh"
else
  bad "no uv patch block in tools-update.sh"; printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1
fi

mkdir -p "$T/bin" "$T/st" "$T/tmp"
# $T/st/mode: fail or hang; anything else succeeds.
cat >"$T/bin/uv" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >>"$T/st/calls"
case "\$(cat "$T/st/mode" 2>/dev/null)" in
  hang) echo \$\$ >"$T/st/pid"; exec sleep 60 ;;
  fail) echo "error: Failed to fetch python downloads" >&2; exit 2 ;;
  *) echo "All requested versions already on latest supported patch release" >&2 ;;
esac
STUB
chmod +x "$T/bin/uv"

# The script the block runs in: cloudClis and devToolchains are on unless
# named in OFF.
cat >"$T/run.sh" <<RUN
set -uo pipefail
_SCRIPTDIR="$W/scripts"
fail=0
. "$T/tufail.sh"
sc_feature_off() { case " \${OFF:-} " in *" \$1 "*) return 0 ;; *) return 1 ;; esac; }
. "$T/block.sh"
echo "FAIL=\$fail"
RUN
# drive <mode>: one run; the output, with what was collected for the one line.
drive() {
  rm -rf "${T:?}/st"; mkdir -p "$T/st"; : >"$T/st/calls"; : >"$T/st/behind"; echo "$1" >"$T/st/mode"
  PATH="$T/bin:$PATH" TMPDIR="$T/tmp" TU_BEHIND_FILE="$T/st/behind" bash "$T/run.sh" 2>&1
}
calls()  { cat "$T/st/calls"; }
behind() { cat "$T/st/behind"; }
left()   { find "$T/tmp" -name 'tu-uv-python.*' | wc -l | tr -d ' '; }

echo "================ 1. the newest patch of each minor"
out="$(drive ok)"
is     "asks uv once, for the newest and gcloud's" "$(calls)" "python install -U 3.15 3.14"
says   "says what uv said"                 "$out" "uv Python: All requested versions already on latest supported patch release"
saysnt "and warns about nothing"           "$out" "WARNING"
is     "nothing left behind"               "$(behind)" ""
is     "no temporary file left"            "$(left)" "0"

echo "================ 2. who needs it"
OFF=cloudClis drive ok >/dev/null
is "cloudClis off: no gcloud, so no 3.14"      "$(calls)" "python install -U 3.15"
OFF=devToolchains drive ok >/dev/null
is "devToolchains off: both, the newest and gcloud's" "$(calls)" "python install -U 3.15 3.14"
OFF="cloudClis devToolchains" drive ok >/dev/null
is "both off: uv is not asked"                      "$(calls)" ""

echo "================ 3. a failure is a name in the one line, not a failed run"
out="$(drive fail)"
says   "says why"                  "$out" "newest patch not taken (exit 2): error - Failed to fetch python downloads"
is     "named for the one line"    "$(behind)" "uv Python"
says   "the run is not failed"     "$out" "FAIL=0"
saysnt "no line of its own"        "$out" "WARNING"

echo "================ 4. bounded"
s=$SECONDS
out="$(UV_PYTHON_PATCH_TIMEOUT=2 drive hang)"
took=$((SECONDS - s))
says "says it did not finish"  "$out" "uv Python: newest patch not taken (did not finish in 2 s)"
if [ "$took" -lt 20 ]; then ok "cut at the bound (${took} s)"; else bad "took ${took} s"; fi
if kill -0 "$(cat "$T/st/pid")" 2>/dev/null; then bad "uv is still running"; else ok "and uv is gone"; fi

echo "================ 5. a TERM to the script takes uv with it"
rm -rf "${T:?}/st"; mkdir -p "$T/st"; : >"$T/st/calls"; echo hang >"$T/st/mode"
PATH="$T/bin:$PATH" TMPDIR="$T/tmp" bash "$T/run.sh" >"$T/term.log" 2>&1 &
script=$!
for _ in $(seq 100); do [ -s "$T/st/pid" ] && break; sleep 0.1; done
uvpid="$(cat "$T/st/pid" 2>/dev/null)"
kill -TERM "$script"; wait "$script"; rc=$?
is "the script ends with the signal's status" "$rc" "143"
if [ -n "$uvpid" ] && ! kill -0 "$uvpid" 2>/dev/null; then ok "no uv left behind"; else bad "uv ${uvpid:-never started} survived"; kill -9 "$uvpid" 2>/dev/null; fi
is "no temporary file left" "$(left)" "0"

echo "================ 6. a suite that stubs uv as a function is never passed to the real one"
rm -rf "${T:?}/st"; mkdir -p "$T/st"; : >"$T/st/calls"
# shellcheck disable=SC2317  # called by the child
uv() { echo "function $*" >>"$UVCALLS"; }
export -f uv; export UVCALLS="$T/st/calls"
PATH="$T/bin:$PATH" TMPDIR="$T/tmp" bash "$T/run.sh" >/dev/null 2>&1
unset -f uv
is "the function ran, not the executable" "$(calls)" "function python install -U 3.15 3.14"

echo "================ 7. where tools-update runs it"
at()  { grep -n -m1 -- "$1" "$W/scripts/tools-update.sh" | cut -d: -f1; }
patch="$(at 'uv python install -U ')" group="$(at '^par_begin')"
if [ -n "$patch" ] && [ -n "$group" ] && [ "$patch" -lt "$group" ]; then ok "before the parallel group"; else bad "patch at '$patch', group at '$group'"; fi
# The install that follows it in the gcloud step is what a failure falls back on.
if awk '/^_tu_gcloud\(\) \{/,/^\}/' "$W/scripts/tools-update.sh" | grep -q 'uv python install 3.14 '; then
  ok "gcloud still installs 3.14 where the patch step could not"
else
  bad "the plain install is gone from _tu_gcloud"
fi

echo "================ 8. pymobiledevice3 is built on the newest, also an old environment"
# `uv tool upgrade` without --python keeps the interpreter an environment was
# built on, so a Mac set up on an older one would stay there.
sed -n '/^# ── pymobiledevice3 (PyPI/,/^fi$/p' "$W/scripts/tools-update.sh" >"$T/pmd3.sh"
mkdir -p "$T/home/.local/bin"
cat >"$T/bin/uv" <<STUB
#!/bin/sh
case "\$1 \$2" in
  "tool list") [ -x "$T/home/.local/bin/pymobiledevice3" ] && echo "pymobiledevice3 v1.0.0" ;;
  *) printf '%s\n' "\$*" >>"$T/st/calls"; [ "\$2" != upgrade ] || [ ! -e "$T/st/noupgrade" ] ;;
esac
STUB
chmod +x "$T/bin/uv"
cat >"$T/pmd3run.sh" <<RUN
set -uo pipefail
fail=0
. "$T/tufail.sh"
sc_feature_off() { return 1; }
uv_last_error() { :; }
. "$T/pmd3.sh"
RUN
pmd3() { : >"$T/st/calls"; HOME="$T/home" PATH="$T/bin:$PATH" bash "$T/pmd3run.sh" >/dev/null 2>&1; }
rm -rf "${T:?}/st"; mkdir -p "$T/st"
pmd3
is "a first install" "$(calls)" "tool install --force --managed-python --python 3.15 pymobiledevice3"
: >"$T/home/.local/bin/pymobiledevice3"; chmod +x "$T/home/.local/bin/pymobiledevice3"
pmd3
is "an installed one" "$(calls)" "tool upgrade --managed-python --python 3.15 pymobiledevice3"
: >"$T/st/noupgrade"; pmd3
is "a failed upgrade reinstalls on the same one" "$(calls | tail -n 1)" "tool install --force --managed-python --python 3.15 pymobiledevice3"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
