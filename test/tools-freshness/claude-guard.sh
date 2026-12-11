#!/usr/bin/env bash
# tools-update's Claude Code block, lifted out of the REAL script and driven
# with stubs. Two halves:
#
#   * the guard (review finding F10): it installs only when the release
#     endpoint names another version than `claude --version`, honouring the
#     autoUpdatesChannel;
#   * the verified install (security review r3, M1, 2026-12-05): no
#     downloaded script runs; the binary for this platform must match the
#     release manifest's sha256 and pass the code requirement naming
#     Anthropic's team before its `claude install` runs, and an endpoint that
#     gives no version installs nothing, because nothing can be verified.
#
# Offline: `curl` (the version endpoint) and `claude` are shell functions (a
# function wins over PATH), `curl_retry` serves a scratch release tree, the
# codesign seam is a stub whose verdict each case sets, and the "binary" is a
# shell script that records that its `install` ran. HOME is scratch.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

sed -n '/^# ── Claude Code ──/,/^unset claude_channel/p' "$W/scripts/tools-update.sh" >"$T/block.sh"
# The block sits inside the sc.features.claudeCode gate, whose `fi` comes
# after the TCC step below the lifted range: close it, and the stubs below
# say the feature is on.
grep -q '^if sc_feature_off claudeCode' "$T/block.sh" && echo 'fi' >>"$T/block.sh"
# The failure marker the block calls (tu_fail, which names the step), lifted
# from the same script.
sed -n '/^fail_steps=""/,/^# Track a side-project app/p' "$W/scripts/tools-update.sh" >"$T/tufail.sh"
if grep -q 'claude_install_verified "\$claude_want"' "$T/block.sh"; then
  ok "lifted the Claude Code block out of the real tools-update.sh ($(wc -l <"$T/block.sh" | tr -d ' ') lines)"
else
  bad "could not lift the Claude Code block out of tools-update.sh"; printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1
fi
saysnt "no downloaded script is run" "$(cat "$T/block.sh")" "install.sh\" "

REL="$T/releases"
# release <version> [sha override|NOPLAT] [installer exit]: a release whose
# binary is a script that logs its argv, and whose manifest names its sha256
# for both macOS platforms (the real uname picks one).
release() {
  local v="$1" sum
  mkdir -p "$REL/$v/darwin-arm64" "$REL/$v/darwin-x64"
  printf '#!/bin/sh\necho "BINARY %s RAN: $*" >>"%s/ran"\nexit %s\n' "$v" "$T" "${3:-0}" >"$REL/$v/darwin-arm64/claude"
  cp "$REL/$v/darwin-arm64/claude" "$REL/$v/darwin-x64/claude"
  sum=$(/usr/bin/shasum -a 256 "$REL/$v/darwin-arm64/claude" | cut -d' ' -f1)
  [ -n "${2:-}" ] && [ "$2" != NOPLAT ] && sum="$2"
  if [ "${2:-}" = NOPLAT ]; then
    printf '{"version":"%s","platforms":{"linux-x64":{"checksum":"%s"}}}\n' "$v" "$sum" >"$REL/$v/manifest.json"
  else
    printf '{"version":"%s","platforms":{"darwin-arm64":{"checksum":"%s"},"darwin-x64":{"checksum":"%s"}}}\n' "$v" "$sum" "$sum" >"$REL/$v/manifest.json"
  fi
}
cat >"$T/codesign" <<EOF
#!/bin/sh
echo "codesign \$*" >>"$T/codesign.calls"
exit "\$(cat "$T/codesign.rc")"
EOF
chmod +x "$T/codesign"

# drive <installed> <endpoint answer|FAIL> [channel] [codesign rc]: the
# block's output, the URLs it asked for, and what the binary ran.
drive() {
  local have="$1" answer="$2" channel="${3:-}"
  rm -rf "${T:?}/home"; mkdir -p "$T/home/.claude"
  [ -n "$channel" ] && printf '{"autoUpdatesChannel": "%s"}\n' "$channel" >"$T/home/.claude/settings.json"
  echo "${4:-0}" >"$T/codesign.rc"; : >"$T/codesign.calls"; : >"$T/urls"; : >"$T/ran"
  (
    export HOME="$T/home" CLAUDE_CODESIGN="$T/codesign"
    fail=0 fail_steps=""
    # shellcheck disable=SC1091
    . "$T/tufail.sh"
    curl() { for a in "$@"; do case "$a" in https://*) echo "URL=$a" >>"$T/urls" ;; esac; done
             [ "$answer" = FAIL ] && return 7; printf '%s\n' "$answer"; }
    curl_retry() {   # curl_retry <secs> <url> -o <file>: served from $REL
      echo "URL=$2" >>"$T/urls"
      local rel="${2#https://downloads.claude.ai/claude-code-releases/}"
      [ -f "$REL/$rel" ] && cp "$REL/$rel" "$4"
    }
    claude() { [ "$have" = NONE ] && return 127; printf '%s (Claude Code)\n' "$have"; }
    sc_feature_off() { return 1; }
    # shellcheck disable=SC1091
    . "$T/block.sh"
    echo "FAIL=$fail STEPS=$fail_steps"
    cat "$T/urls" "$T/ran" "$T/codesign.calls"
  ) 2>&1
}

echo "================ 1. installed == latest: nothing is installed ============="
release 2.1.305
out="$(drive 2.1.305 2.1.305)"
says   "it says so"                   "$out" "Claude Code 2.1.305 is the current latest release — installer skipped"
saysnt "nothing ran"                  "$out" "BINARY"
says   "it asked the latest channel"  "$out" "URL=https://downloads.claude.ai/claude-code-releases/latest"

echo "================ 2. a newer release: verified, then installed ============="
release 2.1.306
out="$(drive 2.1.305 2.1.306)"
says   "it says what moves"           "$out" "Updating Claude Code (2.1.305 -> 2.1.306)"
says   "it read that release's manifest" "$out" "URL=https://downloads.claude.ai/claude-code-releases/2.1.306/manifest.json"
says   "and that release's binary"    "$out" "/2.1.306/darwin-"
says   "the code requirement names Anthropic's team" "$out" 'certificate leaf[subject.OU] = "Q6L2SF6YDW"'
says   "  and the identifier"         "$out" 'identifier "com.anthropic.claude-code"'
says   "  Apple-anchored"             "$out" "anchor apple generic"
says   "the verified binary's install ran" "$out" "BINARY 2.1.306 RAN: install"
says   "it says it verified"          "$out" "Claude Code 2.1.306 installed (sha256 and Developer ID Q6L2SF6YDW verified)"
says   "the step succeeded"           "$out" "FAIL=0"
saysnt "no install.sh was fetched"    "$out" "install.sh"

echo "================ 3. no claude yet: verified, then installed ==============="
out="$(drive NONE 2.1.306)"
says   "it installs"                  "$out" "BINARY 2.1.306 RAN: install"
says   "and says it was missing"      "$out" "(not installed -> 2.1.306)"

echo "================ 4. endpoint unreachable: nothing to verify, nothing run ="
out="$(drive 2.1.305 FAIL)"
saysnt "nothing ran"                  "$out" "BINARY"
says   "it warns"                     "$out" "gave no version — nothing to verify, so nothing installed (2.1.305 kept)"
says   "and counts a failure"         "$out" "FAIL=1"
says   "and names the step"           "$out" "STEPS=Claude Code"

echo "================ 5. an answer that is not a version ======================"
out="$(drive 2.1.305 '<html>502 Bad Gateway</html>')"
saysnt "an HTML page installs nothing" "$out" "BINARY"
out="$(drive 2.1.305 '2.1.306/../../evil')"
saysnt "a path posing as a version installs nothing" "$out" "BINARY"
saysnt "  and is never put into a URL" "$out" "evil"

echo "================ 6. a download that does not match the manifest =========="
release 2.1.307 "$(printf '0%.0s' {1..64})"
out="$(drive 2.1.305 2.1.307)"
saysnt "nothing ran"                  "$out" "BINARY"
says   "it says why"                  "$out" "does not match the manifest's sha256 — not installed"
says   "and counts a failure"         "$out" "FAIL=1"

echo "================ 7. a binary not signed by Anthropic ====================="
out="$(drive 2.1.305 2.1.306 latest 3)"
saysnt "nothing ran"                  "$out" "BINARY"
says   "it says why"                  "$out" "not signed by Anthropic's Developer ID (Q6L2SF6YDW) — not installed"

echo "================ 8. a manifest with no entry for this platform ==========="
release 2.1.308 NOPLAT
out="$(drive 2.1.305 2.1.308)"
saysnt "nothing ran"                  "$out" "BINARY"
says   "it says why"                  "$out" "manifest names no sha256 for darwin-"

echo "================ 9. an install that fails is a failure ==================="
release 2.1.309 "" 4
out="$(drive 2.1.305 2.1.309)"
says   "it ran"                       "$out" "BINARY 2.1.309 RAN: install"
says   "it says it failed"            "$out" "Claude Code installer exited non-zero"
says   "and counts it"                "$out" "FAIL=1"

echo "================ 10. the stable channel is honoured ======================"
release 2.1.304
out="$(drive 2.1.304 2.1.304 stable)"
says   "it asked the stable channel"  "$out" "URL=https://downloads.claude.ai/claude-code-releases/stable"
says   "and skipped"                  "$out" "is the current stable release — installer skipped"

echo "================ 11. an unknown channel falls back to latest =============="
out="$(drive 2.1.305 2.1.305 nightly)"
says   "it asked latest"              "$out" "URL=https://downloads.claude.ai/claude-code-releases/latest"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
