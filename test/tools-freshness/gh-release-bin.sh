#!/usr/bin/env bash
# tools-update's GitHub release-binary installer (gh_release_bin, 2026-10-26),
# lifted out of the REAL script and driven offline. It replaced three overlays
# pinned by version and hash (imessage-exporter, kubectl-argo-rollouts, xcodes)
# so every run installs upstream's latest; this pins the half a live run
# cannot show: what it REFUSES. A new binary goes into ~/.local/bin only when
# its bytes match the sha256 digest GitHub publishes, it is a Mach-O, it runs
# and reports the tag's version, and (when a team is named) an Apple-issued
# certificate for that team signed it. Every refusal keeps the installed copy.
#
# `curl_retry` and `download_parallel` are shell functions standing in for
# GitHub; the fixtures are two tiny Mach-Os compiled here (skipped without cc).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 -- got '$2', want '$3'"; fi; }
says() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }

if ! command -v cc >/dev/null 2>&1; then
  echo "  SKIP  no C compiler for the Mach-O fixtures"; exit 77
fi
eval "$(sed -n '/^tu_behind() {/,/^}/p;/^gh_bin_version() {/,/^}/p;/^gh_release_bin() {/,/^}/p' "$W/scripts/tools-update.sh")"
if declare -F gh_release_bin >/dev/null && declare -F gh_bin_version >/dev/null; then
  ok "lifted gh_release_bin and gh_bin_version out of the real tools-update.sh"
else
  bad "could not lift gh_release_bin out of tools-update.sh"; printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1
fi

# tool <version>: a Mach-O that prints "tool <version>" for any argument.
mkbin() {
  printf '#include <stdio.h>\nint main(void){puts("tool %s");return 0;}\n' "$1" > "$T/t.c"
  cc -o "$2" "$T/t.c" 2>/dev/null
}
mkbin 1.0.0 "$T/old" && mkbin 2.0.0 "$T/new" && mkbin 2.0.1 "$T/liar" \
  || { bad "could not compile the fixtures"; exit 1; }
printf '#!/bin/sh\necho tool 2.0.0\n' > "$T/script"; chmod +x "$T/script"
(cd "$T" && cp new tool && ditto -c -k tool new.zip && rm tool)
sha() { shasum -a 256 "$1" | awk '{print $1}'; }

# GitHub, offline. STUB_TAG empty = the redirect fails (offline); STUB_DIGEST
# empty = the API answers no digest; STUB_ASSET is what the download returns.
curl_retry() {
  local url=$2
  case "$url" in
    https://github.com/*/releases/latest)
      [ -n "$STUB_TAG" ] || return 7
      printf 'https://github.com/o/r/releases/tag/%s' "$STUB_TAG" ;;
    https://api.github.com/*)
      echo "API $url" >> "$T/calls"
      [ -n "$STUB_DIGEST" ] || return 22
      printf '{"assets":[{"name":"%s","digest":"sha256:%s"}]}' "$STUB_NAME" "$STUB_DIGEST" ;;
    *) return 9 ;;
  esac
}
download_parallel() { echo "GET $2" >> "$T/calls"; cp "$STUB_ASSET" "$3"; }

# run <installed: none|old|new> [team]: the installer's output; HOME is scratch.
run() {
  rm -rf "${T:?}/home"; mkdir -p "$T/home/.local/bin"; : > "$T/calls"
  case "$1" in none) ;; *) cp "$T/$1" "$T/home/.local/bin/tool" ;; esac
  OUT=$(HOME="$T/home" gh_release_bin tool o/r "$STUB_NAME" --version ${2:+"$2"} 2>&1); RC=$?
  HAVE=$(HOME="$T/home" gh_bin_version "$T/home/.local/bin/tool" --version)
}

echo "================ 1. a newer release whose digest matches is installed"
STUB_TAG=v2.0.0 STUB_NAME=tool-darwin-arm64 STUB_ASSET="$T/new" STUB_DIGEST=$(sha "$T/new")
run old
eq "exit 0" "$RC" "0"; says "says what it installed and what it replaced" "$OUT" "installed tool 2.0.0 (was 1.0.0)"
eq "the installed binary reports 2.0.0" "$HAVE" "2.0.0"
eq "nothing is left beside it" "$(ls -A "$T/home/.local/bin" | tr '\n' ' ')" "tool "

echo "================ 2. current: one redirect, no API call, no download"
run new
eq "exit 0" "$RC" "0"; says "reports it current" "$OUT" "tool 2.0.0 current"
eq "no API call and no download" "$(wc -l < "$T/calls" | tr -d ' ')" "0"

echo "================ 3. the digest does not match: refused, old copy kept"
STUB_DIGEST=$(sha "$T/old")
run old
eq "exit 1" "$RC" "1"; says "names the mismatch" "$OUT" "sha256 mismatch"
eq "1.0.0 is still installed" "$HAVE" "1.0.0"

echo "================ 4. no digest from GitHub: nothing downloaded, old copy kept"
STUB_DIGEST=""
run old
eq "exit 1" "$RC" "1"; says "says why" "$OUT" "no sha256 digest"
eq "no download was attempted" "$(grep -c '^GET' "$T/calls")" "0"
eq "1.0.0 is still installed" "$HAVE" "1.0.0"

echo "================ 5. the binary does not report the tag's version: refused"
STUB_ASSET="$T/liar" STUB_DIGEST=$(sha "$T/liar")
run old
eq "exit 1" "$RC" "1"; says "says so" "$OUT" "does not report 2.0.0"
eq "1.0.0 is still installed" "$HAVE" "1.0.0"

echo "================ 6. not a Mach-O (an error page, a script): refused"
STUB_ASSET="$T/script" STUB_DIGEST=$(sha "$T/script")
run old
eq "exit 1" "$RC" "1"; says "says so" "$OUT" "not a Mach-O"
eq "1.0.0 is still installed" "$HAVE" "1.0.0"

echo "================ 7. a named team the signature does not carry: refused"
STUB_ASSET="$T/new" STUB_DIGEST=$(sha "$T/new")
run old ZZZZZZZZZZ
eq "exit 1" "$RC" "1"; says "says so" "$OUT" "not signed by an Apple-issued ZZZZZZZZZZ certificate"
eq "1.0.0 is still installed" "$HAVE" "1.0.0"

echo "================ 8. a zip asset installs the binary at its root"
STUB_NAME=tool.zip STUB_ASSET="$T/new.zip" STUB_DIGEST=$(sha "$T/new.zip")
run none
eq "exit 0" "$RC" "0"; eq "the installed binary reports 2.0.0" "$HAVE" "2.0.0"

echo "================ 9. offline: keep what is there; with nothing there, fail"
STUB_TAG=""
run old
eq "installed: exit 0" "$RC" "0"; says "says it keeps it" "$OUT" "keeping 1.0.0"
run none
eq "nothing installed: exit 1" "$RC" "1"

echo
echo "tools-freshness (gh-release-bin): $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
