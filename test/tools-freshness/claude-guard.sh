#!/usr/bin/env bash
# tools-update's Claude Code guard, lifted out of the REAL script and driven
# with stubs: the installer runs only when the release endpoint names another
# version than `claude --version`, and every doubt runs it -- the guard may
# skip work, never an install that was needed (review finding F10).
#
# Offline: `curl` and `claude` are shell functions (a function wins over
# PATH), `run_installer` records that it was called instead of downloading,
# and HOME is a scratch directory holding only the settings file a case needs.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

sed -n '/^# ── Claude Code ──/,/^unset claude_channel/p' "$W/scripts/tools-update.sh" >"$T/block.sh"
if grep -q 'run_installer "Claude Code"' "$T/block.sh"; then
  ok "lifted the Claude Code block out of the real tools-update.sh ($(wc -l <"$T/block.sh" | tr -d ' ') lines)"
else
  bad "could not lift the Claude Code block out of tools-update.sh"; printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1
fi

# drive <installed> <endpoint answer|FAIL> [channel]: the block's output, plus
# "INSTALLER RAN" when it ran the installer and "URL=<what curl asked for>".
drive() {
  local have="$1" answer="$2" channel="${3:-}"
  rm -rf "${T:?}/home"; mkdir -p "$T/home/.claude"
  [ -n "$channel" ] && printf '{"autoUpdatesChannel": "%s"}\n' "$channel" >"$T/home/.claude/settings.json"
  (
    export HOME="$T/home"
    curl() { for a in "$@"; do case "$a" in https://*) echo "URL=$a" >>"$T/urls" ;; esac; done
             [ "$answer" = FAIL ] && return 7; printf '%s\n' "$answer"; }
    claude() { [ "$have" = NONE ] && return 127; printf '%s (Claude Code)\n' "$have"; }
    run_installer() { echo "INSTALLER RAN: $1 $2"; }
    : >"$T/urls"
    # shellcheck disable=SC1091
    . "$T/block.sh"
    cat "$T/urls"
  ) 2>&1
}

echo "================ 1. installed == latest: the installer is skipped ========="
out="$(drive 2.1.305 2.1.305)"
says "it says so"                     "$out" "Claude Code 2.1.305 is the current latest release — installer skipped"
saysnt "the installer did not run"    "$out" "INSTALLER RAN"
says "it asked the latest channel"    "$out" "URL=https://downloads.claude.ai/claude-code-releases/latest"

echo "================ 2. a newer release: the installer runs ==================="
out="$(drive 2.1.305 2.1.306)"
says "it runs the installer"          "$out" "INSTALLER RAN: Claude Code https://claude.ai/install.sh"
says "and says what moves"            "$out" "Updating Claude Code (2.1.305 -> 2.1.306)"

echo "================ 3. no claude yet: the installer runs ====================="
out="$(drive NONE 2.1.305)"
says "it runs the installer"          "$out" "INSTALLER RAN"
says "and says it was missing"        "$out" "(not installed -> 2.1.305)"

echo "================ 4. endpoint unreachable: the installer runs =============="
out="$(drive 2.1.305 FAIL)"
says "it runs the installer"          "$out" "INSTALLER RAN"
says "naming no version it cannot know" "$out" "(2.1.305 -> the newest release)"

echo "================ 5. an HTML error page is not a version =================="
out="$(drive 2.1.305 '<html>502 Bad Gateway</html>')"
says "it runs the installer"          "$out" "INSTALLER RAN"

echo "================ 6. the stable channel is honoured ========================"
out="$(drive 2.1.304 2.1.304 stable)"
says "it asked the stable channel"    "$out" "URL=https://downloads.claude.ai/claude-code-releases/stable"
says "and skipped"                    "$out" "is the current stable release — installer skipped"

echo "================ 7. an unknown channel falls back to latest ==============="
out="$(drive 2.1.305 2.1.305 nightly)"
says "it asked latest"                "$out" "URL=https://downloads.claude.ai/claude-code-releases/latest"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
