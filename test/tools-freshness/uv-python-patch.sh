#!/usr/bin/env bash
# uv's managed Python gets its patch releases (2026-12-22). `uv python install
# 3.13` is satisfied by any 3.13 already there, so a Mac kept the patch it
# first installed for good. uv_python_patch (scripts/lib/uv-tools.sh) runs
# `uv python upgrade` for that minor, bounded, and reports it like any other
# tool; tools-update calls it before it hands that Python to gcloud, and
# before pymobiledevice3 on a Mac whose cloudClis toggle is off.
#
# uv is a stub EXECUTABLE first on PATH, never the real one: the upgrade runs
# in a child bash, so a stub has to be something that child finds.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()     { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()    { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt() { case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
is()     { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

mkdir -p "$T/bin" "$T/st"
# The managed interpreter: says whatever version the state file holds.
printf '#!/bin/sh\necho "Python $(cat "%s/st/version")"\n' "$T" >"$T/python"
# $T/st/next: what `python upgrade` moves to. $T/st/fail: its error. $T/st/hang.
cat >"$T/bin/uv" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$T/st/calls"
case "\$1 \$2" in
  "python find") [ -f "$T/st/version" ] && echo "$T/python" ;;
  "python upgrade")
    [ ! -e "$T/st/hang" ] || exec sleep 30
    if [ -f "$T/st/fail" ]; then cat "$T/st/fail" >&2; exit 2; fi
    [ ! -f "$T/st/next" ] || cp "$T/st/next" "$T/st/version" ;;
  "tool list") ;;
esac
exit 0
STUB
chmod +x "$T/python" "$T/bin/uv"
# fresh [installed version]
fresh() { rm -rf "${T:?}/st"; mkdir -p "$T/st"; : >"$T/st/calls"; [ -z "${1:-}" ] || echo "$1" >"$T/st/version"; }
patch() {
  OUT="$(PATH="$T/bin:$PATH" bash -c '. "$1/scripts/lib/uv-tools.sh"; uv_python_patch 3.13' _ "$W" 2>&1)"; RC=$?
}
upgrades() { grep -c '^python upgrade' "$T/st/calls"; }

echo "================ 1. uv_python_patch ================"
fresh 3.13.9; echo 3.13.11 >"$T/st/next"; patch
is     "exit 0"                              "$RC" 0
says   "a newer patch: both versions"        "$OUT" "upgraded uv Python 3.13.9 -> 3.13.11"
saysnt "and no warning"                      "$OUT" "WARNING"
says   "the upgrade names the minor only"    "$(cat "$T/st/calls")" "python upgrade 3.13"
fresh 3.13.11; patch
says   "already the newest: says current"    "$OUT" "uv Python 3.13.11 current"
saysnt "and claims no upgrade"               "$OUT" "->"
saysnt "and no warning"                      "$OUT" "WARNING"
fresh 3.13.9; echo "error: Failed to fetch: https://example.invalid/python.tar.gz" >"$T/st/fail"; patch
is     "a failed upgrade is not fatal"       "$RC" 0
says   "it warns, naming the tool"           "$OUT" "WARNING: uv Python 3.13.9: patch upgrade failed"
says   "with uv's reason"                    "$OUT" "Failed to fetch"
fresh 3.13.9; : >"$T/st/hang"; t0=$(date +%s)
OUT="$(PATH="$T/bin:$PATH" UV_PYTHON_PATCH_TIMEOUT=2 bash -c '. "$1/scripts/lib/uv-tools.sh"; uv_python_patch 3.13' _ "$W" 2>&1)"; RC=$?
dt=$(( $(date +%s) - t0 ))
if [ "$dt" -lt 15 ]; then ok "a hanging upgrade is cut at the bound (${dt} s)"; else bad "waited ${dt} s on a hanging upgrade"; fi
is     "and is not fatal"                    "$RC" 0
says   "and warns that it did not finish"    "$OUT" "WARNING: uv Python 3.13.9: patch upgrade did not finish in 2 s"
fresh; patch
is     "no managed 3.13: nothing is upgraded" "$(upgrades)" 0
is     "and nothing is said"                  "$OUT" ""

echo "================ 2. where tools-update calls it ================"
# gcloud's Python: patched before the path is taken for CLOUDSDK_PYTHON.
awk '/^_tu_gcloud\(\) \{/,/^\}/' "$W/scripts/tools-update.sh" >"$T/fn.sh"
fresh 3.13.9; echo 3.13.11 >"$T/st/next"; mkdir -p "$T/home"
OUT="$(
  export HOME="$T/home" PATH="$T/bin:$PATH"
  . "$W/scripts/lib/uv-tools.sh"
  curl() { return 22; }
  download_parallel() { return 1; }
  . "$T/fn.sh"
  _tu_gcloud 2>&1
)"
says   "the gcloud block patches it"         "$OUT" "upgraded uv Python 3.13.9 -> 3.13.11"
is     "after installing, before the last find" \
  "$(awk '/^python install/ { i = NR } /^python upgrade/ { u = NR } /^python find 3\.13/ { f = NR } END { print (i && u > i && f > u) ? "ordered" : "not" }' "$T/st/calls")" ordered

# pymobiledevice3's Python: patched here only when the gcloud block does not run.
sed -n '/^echo "==> pymobiledevice3"/,/^fi$/p' "$W/scripts/tools-update.sh" >"$T/pmd3.sh"
pmd3() {   # pmd3 <SC_FEATURES_OFF>
  fresh 3.13.9; echo 3.13.11 >"$T/st/next"
  OUT="$(
    export HOME="$T/home" PATH="$T/bin:$PATH" SC_FEATURES_OFF="$1"
    . "$W/scripts/lib/uv-tools.sh"
    sc_feature_off() { case " $SC_FEATURES_OFF " in *" $1 "*) return 0 ;; esac; return 1; }
    tu_fail() { :; }
    . "$T/pmd3.sh" 2>&1
  )"
}
pmd3 cloudClis
says   "cloudClis off: the pymobiledevice3 block patches it" "$OUT" "upgraded uv Python 3.13.9 -> 3.13.11"
pmd3 ""
is     "cloudClis on: not a second time"     "$(upgrades)" 0

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
