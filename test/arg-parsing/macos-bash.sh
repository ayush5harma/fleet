#!/usr/bin/env bash
# Every script parses with macOS's own /bin/bash, which is 3.2 and the only
# bash there is until a Mac's first switch. scripts/nix-switch.sh did not
# (found 2026-12-27, and so since the first public release): an apostrophe in a
# comment inside $( ) opened a quote, and bootstrap.sh runs exactly that file
# for the first switch of a Mac the registry declares. No suite saw it, because
# every suite and every runner puts a newer bash first on PATH.
#
# Then the driver itself, with the old bash and a fresh Mac's PATH: a dry run
# to its last line, and the root block it writes, which must be the same text
# under both shells.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OLD=/bin/bash
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

case "$("$OLD" -c 'echo "${BASH_VERSINFO[0]}"')" in
  3) ;;
  *) echo "SKIP: $OLD is not bash 3.2 here, so nothing would be proved"; exit 77 ;;
esac

echo "================ 1. every script parses"
n=0; broken=""
while IFS= read -r f; do
  case "$f" in
    *.sh) ;;
    *.*) continue ;;
    *) head -n 1 "$W/$f" 2>/dev/null | grep -qE '^#!.*[/ ](ba)?sh' || continue ;;
  esac
  n=$((n+1))
  err="$("$OLD" -n "$W/$f" 2>&1)" || { broken="$broken $f"; printf '        %s\n' "$(printf '%s\n' "$err" | head -1)"; }
done < <(cd "$W" && find scripts -type f | LC_ALL=C sort)
[ "$n" -gt 100 ] && ok "looked at $n scripts" || bad "found only $n scripts: the search is wrong"
[ -z "$broken" ] && ok "bash 3.2 parses all of them" || bad "bash 3.2 cannot parse:$broken"

echo "================ 2. nix-switch, before there is another bash"
mkdir -p "$T/home" "$T/flake/hosts" "$T/sys"
printf '{ outputs = _: { x = "mkFleet"; }; }\n' > "$T/flake/flake.nix"
out="$(cd "$T/flake" && env -i HOME="$T/home" USER=testuser PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  SC_PATHS_ENV="$T/none.env" SC_HOST=testhost SC_SYSTEM_REPO="$T/flake" \
  "$OLD" "$W/scripts/nix-switch.sh" --this-checkout --no-update --dry-run </dev/null 2>&1)"; rc=$?
case "$out" in *"syntax error"*|*"unbound variable"*|*"bad substitution"*) bad "the dry run hit a shell error: $(printf '%s\n' "$out" | grep -E 'syntax|unbound|bad sub' | head -2)" ;; *) ok "no shell error in a dry run" ;; esac
case "$out" in *"dry run"*"nothing was updated, built, activated or committed"*) ok "it reaches the end (rc=$rc)" ;; *) bad "it stopped early (rc=$rc): $(printf '%s\n' "$out" | tail -2)" ;; esac

printf 'bash /nix/store/%s-source/scripts/etc-preflight.sh\n' "$(printf 'a%.0s' {1..32})" > "$T/sys/activate"
block() {   # block <shell> <UPDATE>
  { echo "set -u; UPDATE=$2; SWITCH_ANCESTRY='1 2'; ROOT_BLOCK='$T/block'"
    for f in store_preflight write_root_block; do awk -v n="$f" '$0 ~ "^" n "\\(\\) \\{" { p = 1 } p { print } p && /^\}/ { exit }' "$W/scripts/nix-switch.sh"; done
    echo "write_root_block '$T/sys'"; } > "$T/block.sh"
  : > "$T/block"; "$1" "$T/block.sh" 2>&1; cat "$T/block"
}
for u in 0 1; do
  a="$(block bash "$u")"; b="$(block "$OLD" "$u")"
  case "$a" in *"/activate"*"@@ rc=0"*) [ "$a" = "$b" ] ;; *) false ;; esac \
    && ok "the root block is the same text under both (update=$u)" || bad "the root block differs between the shells (update=$u)"
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
