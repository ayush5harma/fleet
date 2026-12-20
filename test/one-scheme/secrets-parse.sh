#!/usr/bin/env bash
# lib/secrets.sh's dotenv parser on the lines that have bitten parsers, on
# the nix bash and on /bin/bash 3.2 (what launchd hands a script), against
# a scratch age identity and a scratch secrets file only.
#
#   bash test/one-scheme/secrets-parse.sh
#
# Why (PR #230 review): the parser was rewritten on 2026-10-26 to split lines
# in one pass (the old loop cost the square of a line's length: 37 s for a 2
# MB value). Every value must come out exactly as before, so each case is
# checked twice: against the value written here, and against the parser as
# it stood at 691522e (the commit before the rewrite), when git can show it.
# The one intended difference is checked too: CRED_*_B64 and CLAUDE_TOKEN_*
# are assigned but not exported.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:$PATH"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || {
  echo "  SKIP  age / age-keygen not on PATH"; echo "0 passed, 0 failed"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
K="$T/key.txt"; age-keygen -o "$K" 2>/dev/null
B64="$(head -c 3000 /dev/urandom | base64 | tr -d '\n')"
{
  printf 'A_PLAIN=plain\n'
  printf 'A_CRLF=crlf\r\n'
  printf 'export A_EXPORT=exported\n'
  printf '   export A_INDENT_EXPORT="indented quoted"\n'
  printf '# A_COMMENT=nope\n'
  printf '   # A_INDENT_COMMENT=nope\n'
  printf "A_SINGLE='single quoted'\n"
  printf 'A_STAR=*\n'
  printf 'A_GLOB=/etc/*.conf\n'
  printf 'A_CLASS=a?b[c]\n'
  printf '\n   \n'
  printf 'A_EMPTY=\n'
  printf 'A_EQ=a=b=c\n'
  printf 'A_SUBST=$(touch %s/ran)\n' "$T"
  printf 'A_TICK=`touch %s/ran`\n' "$T"
  printf 'A_BSLASH=back\\slash\\n\n'
  printf 'A_UNTERM="unterminated\n'
  printf 'A_SPACES="  padded  "\n'
  printf 'A_TAB=tab\tinside\n'
  printf 'bad-key=nope\n'
  printf '9NUM=nope\n'
  printf 'A_DUP=first\nA_DUP=last\n'
  printf 'A_QCR="q"\r\n'
  printf 'KUBECONFIG_B64=%s\n' "$B64"
  printf 'NORD_WG_PRIVATE_KEY=EXAMPLE+placeholder/key=\n'
  printf 'DRIVE_VIEWER_URL_WORK=https://script.google.com/macros/s/EXAMPLE/exec?a=1&b=2\n'
  printf 'CRED_EXAMPLE_B64=%s\n' "$B64"
  printf 'CLAUDE_TOKEN_EXAMPLE_CLAUDE=EXAMPLE-placeholder\n'
  printf 'A_LAST=no newline at the end'
} | age -r "$(age-keygen -y "$K")" -o "$T/secrets.env.age"

NAMES="A_PLAIN A_CRLF A_EXPORT A_INDENT_EXPORT A_COMMENT A_INDENT_COMMENT A_SINGLE A_STAR A_GLOB A_CLASS A_EMPTY A_EQ A_SUBST A_TICK A_BSLASH A_UNTERM A_SPACES A_TAB A_DUP A_QCR KUBECONFIG_B64 NORD_WG_PRIVATE_KEY DRIVE_VIEWER_URL_WORK CRED_EXAMPLE_B64 CLAUDE_TOKEN_EXAMPLE_CLAUDE A_LAST"
# dump <bash> <lib dir>: every name as name=<%q of the value> or name UNSET,
# then the export flag of the two unexported classes and of a plain one.
dump() {
  env -i HOME="$T" PATH="$PATH" AGE_KEY_FILE="$K" SECRETS_ENC="$T/secrets.env.age" NAMES="$NAMES" \
    "$1" -c 'set -f; . "$1/secrets.sh"; secrets_load || exit 9
      for n in $NAMES; do if [ -n "${!n+x}" ]; then printf "%s=%q\n" "$n" "${!n}"; else printf "%s UNSET\n" "$n"; fi; done
      case $- in *f*) echo "set -f kept" ;; *) echo "set -f LOST" ;; esac
      env | grep -c "^CRED_EXAMPLE_B64=\|^CLAUDE_TOKEN_EXAMPLE_CLAUDE=" | sed "s/^/exported-unexported-class=/"
      env | grep -c "^KUBECONFIG_B64=" | sed "s/^/exported-kubeconfig=/"' _ "$2"
}
value() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

for sh in /bin/bash "$(command -v bash)"; do
  echo "== $sh"
  out="$(dump "$sh" "$W/scripts/lib")"; rc=$?
  is "loads (exit 0)" "$rc" "0"
  is "plain"                       "$(value "$out" A_PLAIN)" "plain"
  is "CRLF keeps its CR"           "$(value "$out" A_CRLF)" "$'crlf\\r'"
  is "export prefix"               "$(value "$out" A_EXPORT)" "exported"
  is "indented export, quotes"     "$(value "$out" A_INDENT_EXPORT)" 'indented\ quoted'
  is "a comment sets nothing"      "$(printf '%s\n' "$out" | grep -c '^A_COMMENT UNSET$')" "1"
  is "an indented comment neither" "$(printf '%s\n' "$out" | grep -c '^A_INDENT_COMMENT UNSET$')" "1"
  is "single quotes"               "$(value "$out" A_SINGLE)" 'single\ quoted'
  is "* stays literal"             "$(value "$out" A_STAR)" '\*'
  is "a glob stays literal"        "$(value "$out" A_GLOB)" '/etc/\*.conf'
  is "a class stays literal"       "$(value "$out" A_CLASS)" 'a\?b\[c\]'
  is "empty"                       "$(value "$out" A_EMPTY)" "''"
  is "= in the value"              "$(value "$out" A_EQ)" 'a=b=c'
  is "\$( ) is data"               "$(value "$out" A_SUBST)" "\\\$\\(touch\\ $T/ran\\)"
  is "nothing ran"                 "$([ -e "$T/ran" ] && echo ran || echo no)" "no"
  is "the last of two wins"        "$(value "$out" A_DUP)" "last"
  is "KUBECONFIG_B64 exact"        "$(value "$out" KUBECONFIG_B64)" "$B64"
  is "NORD-shaped exact"           "$(value "$out" NORD_WG_PRIVATE_KEY)" 'EXAMPLE+placeholder/key='
  is "DRIVE_VIEWER-shaped exact"   "$(value "$out" DRIVE_VIEWER_URL_WORK)" 'https://script.google.com/macros/s/EXAMPLE/exec\?a=1\&b=2'
  is "a last line with no newline" "$(value "$out" A_LAST)" 'no\ newline\ at\ the\ end'
  is "bad names are skipped"       "$(printf '%s\n' "$out" | grep -c 'nope')" "0"
  is "the caller's set -f is kept" "$(printf '%s\n' "$out" | grep -c '^set -f kept$')" "1"
  is "CRED_*_B64 / CLAUDE_TOKEN_* are not exported" "$(value "$out" exported-unexported-class)" "0"
  is "other names still are"       "$(value "$out" exported-kubeconfig)" "1"
  is "CRED_*_B64 is still assigned" "$(value "$out" CRED_EXAMPLE_B64)" "$B64"
  if git -C "$W" show 691522e:scripts/lib/secrets.sh > "$T/old.sh" 2>/dev/null; then
    mkdir -p "$T/oldlib"; mv "$T/old.sh" "$T/oldlib/secrets.sh"
    cp "$W/scripts/lib/fs.sh" "$W/scripts/lib/proc.sh" "$T/oldlib/" 2>/dev/null
    old="$(dump "$sh" "$T/oldlib")"
    strip() { printf '%s\n' "$1" | grep -v '^exported-unexported-class='; }
    is "every value as the parser before the rewrite gave it" "$(strip "$out")" "$(strip "$old")"
  else
    echo "  SKIP  691522e is not in this clone: the differential half"
  fi
done
echo
echo "secrets-parse: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
