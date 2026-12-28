#!/usr/bin/env bash
# The parsers of helpers/pam_fleet_approve.m under AddressSanitizer and UBSan,
# fed thousands of mangled inputs (fuzz.m). It runs inside sudo, so a read past
# a buffer there is not a crash to shrug at. Seeded: a failure repeats. Takes
# some seconds; a run over 30 s fails.
#
#   bash test/phone-approval/fuzz.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
CC="${CC:-cc}"
for t in "$CC" /usr/bin/openssl ssh-keygen /usr/bin/perl; do
  command -v "$t" >/dev/null 2>&1 || { printf 'SKIP  %s is not available here\n0 passed, 0 failed\n' "$t"; exit 77; }
done
SAN=('-fsanitize=address,undefined' -fno-sanitize-recover=all -g -O1)
printf 'int main(void) { return 0; }\n' >"$T/probe.c"
if ! "$CC" "${SAN[@]}" "$T/probe.c" -o "$T/probe" 2>/dev/null || ! "$T/probe" 2>/dev/null; then
  printf 'SKIP  this compiler has no sanitizers\n0 passed, 0 failed\n'; exit 77
fi
if ! "$CC" -Wall -Wextra -Werror "${SAN[@]}" "$W/test/phone-approval/fuzz.m" -o "$T/fuzz" \
    -framework Security -framework CoreFoundation 2>"$T/cc.err"; then
  printf '  FAIL  the fuzzer builds: %s\n0 passed, 1 failed\n' "$(head -c 2000 "$T/cc.err")"; exit 1
fi
mkdir -p "$T/root/approvers"; chmod 755 "$T/root" "$T/root/approvers"
/usr/bin/openssl ecparam -name prime256v1 -genkey -noout -out "$T/k" 2>/dev/null && chmod 600 "$T/k" \
  && ssh-keygen -y -f "$T/k" >"$T/root/approvers/phone.pub" && chmod 644 "$T/root/approvers/phone.pub"

PASS=0; FAIL=0
for seed in 1 20261228 977; do
  st=0
  # alarm: a parser that loops is a failure, not a hung suite.
  OUT="$(/usr/bin/perl -e 'alarm 30; exec @ARGV' "$T/fuzz" "$T/root" "$(cat "$T/root/approvers/phone.pub")" "$seed" 5000 2>&1)" || st=$?
  if [ "$st" -eq 0 ]; then
    PASS=$((PASS+1)); printf '  PASS  seed %s: %s\n' "$seed" "$OUT"
  else
    FAIL=$((FAIL+1)); printf '  FAIL  seed %s (exit %s)\n%s\n' "$seed" "$st" "$(printf '%s' "$OUT" | head -c 4000)"
  fi
done
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
