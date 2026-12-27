#!/usr/bin/env bash
# scripts/agentic-screens-install.sh against a scratch HOME and /Applications,
# with xcrun, swift, security, codesign and pgrep as stubs, so nothing here
# reaches the network, builds, touches a keychain or the real /Applications.
# git is the real one: the script's remote base (AS_REMOTE) points at a local
# bare repository under a scratch directory, so `git ls-remote`, `git clone` and
# `git checkout` run for real, through file://. The only thing between the
# script and git is a spy (AS_GIT) that records the environment and the
# effective credential helpers each call sees and then runs the real git; it
# also fakes the one thing a local repository cannot produce on demand, an
# ls-remote answer that is garbage or never arrives. The fixture repository's
# build-app.sh is a stub that records how it was called and writes a bundle,
# so what is asserted is the end state: what is installed and signed with
# which identity, which commit was built, whether a second run built again,
# and what `pending` will read from last-result.
#
#   bash test/agentic-screens/install.sh
# Variables set here are read inside the check strings.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
INSTALL="$W/scripts/agentic-screens-install.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
# In a subshell: a `return` or `exit` inside a check string then ends the
# check, not this function. Without it such a check printed neither PASS nor
# FAIL and could never fail (review of #342).
check() { if ( eval "$2" ); then ok "$1"; else bad "$1"; fi; }

BIN="$T/bin"; mkdir -p "$BIN"
SHA=ABCDEF0123456789ABCDEF0123456789ABCDEF01
BID=org.example.agentic-screens
# The script reads the repository from AS_REPO, so the fixture owner is invented;
# section 13 runs once without it, on the script's own default.
DEFAULT_REPO=
SLUG=fixture-owner/agentic-screens
# A well-formed commit id that no repository here contains.
BOGUS=1234567890abcdef1234567890abcdef12345678

# The fixture repository: two commits, so "the pin, not HEAD" is observable.
SRC="$T/fixture"; mkdir -p "$SRC/scripts"
cat >"$SRC/scripts/build-app.sh" <<'STUB'
#!/usr/bin/env bash
# Records the call; writes a bundle, signed "ad hoc" the way the real script does.
echo "build at $(git rev-parse HEAD) dist=${AGENTIC_SCREENS_DIST:-} identity=${AGENTIC_SCREENS_CODESIGN_IDENTITY-unset} path0=${PATH%%:*}" >> "$STUB/builds"
[ -e "$STUB/build-fails" ] && exit 1
app="$AGENTIC_SCREENS_DIST/AgenticScreens.app"
mkdir -p "$app/Contents/MacOS"
/usr/bin/plutil -create xml1 "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleIdentifier -string org.example.agentic-screens "$app/Contents/Info.plist"
printf '#!/bin/sh\n' > "$app/Contents/MacOS/agentic-screens"; chmod +x "$app/Contents/MacOS/agentic-screens"
printf 'adhoc|' > "$app/Contents/_sig"
STUB
printf '#!/bin/sh\n# shim v1\n' > "$SRC/scripts/agent-screen"
chmod +x "$SRC/scripts/build-app.sh" "$SRC/scripts/agent-screen"
G() { git -C "$SRC" -c user.name=t -c user.email=t@example.com "$@"; }
G init -q .; G add -A; G commit -q -m one; PIN1="$(G rev-parse HEAD)"
printf '#!/bin/sh\n# shim v2\n' > "$SRC/scripts/agent-screen"
G commit -q -am two; PIN2="$(G rev-parse HEAD)"
BRANCH="$(G symbolic-ref --short HEAD)"
REAL_GIT="$(command -v git)"
REMOTES="$T/remotes"

cat >"$BIN/xcrun" <<'STUB'
#!/usr/bin/env bash
[ -e "$STUB/no-swift" ] && exit 1
[ "$1" = --find ] && [ "$2" = swift ] && { echo "$BIN/swift"; exit 0; }
exit 64
STUB
cat >"$BIN/swift" <<'STUB'
#!/usr/bin/env bash
cat "$STUB/swift-version" 2>/dev/null || echo "Apple Swift version 6.1 (swiftlang-6.1.0.1)"
STUB
# The git the script is given (AS_GIT): the real git, plus a record of what each
# call saw. The effective credential helpers are asked of git itself, with the
# call's own -c options and environment, so they are what git would consult.
cat >"$BIN/gitspy" <<'STUB'
#!/usr/bin/env bash
args=("$@"); cs=(); dir="$PWD"
while [ "$#" -gt 0 ]; do
  case "$1" in -c) cs+=(-c "$2"); shift 2 ;; -C) dir="$2"; shift 2 ;; *) break ;; esac
done
sub="${1:-}"
printf 'git %s\n' "${args[*]}" >> "$STUB/calls"
if [ "$sub" = ls-remote ]; then
  [ ! -e "$STUB/ls-remote-hangs" ] || exec sleep 30
  # An answer that is not a commit (a rate-limit page, a truncated line, a
  # SHA-256 id) cannot be produced from a local repository.
  [ ! -f "$STUB/ls-remote-says" ] || { cat "$STUB/ls-remote-says"; exit 0; }
fi
# A checkout that reports success and moves nothing (the clone then sits at the
# branch tip): what the script's own "is it at the commit" question is for.
if [ "$sub" = checkout ] && [ -e "$STUB/checkout-lies" ]; then exit 0; fi
printf '%s\tprompt=%s\tglobal=%s\tnosystem=%s\thelpers=%s\taskpass=%s\tinjected=%s\tgitdir=%s\tstall=%s/%s\tcwd=%s\n' "$sub" "${GIT_TERMINAL_PROMPT-unset}" \
  "${GIT_CONFIG_GLOBAL-unset}" "${GIT_CONFIG_NOSYSTEM-unset}" \
  "$("$REAL_GIT" "${cs[@]}" config --get-all credential.helper 2>/dev/null | tr '\n' ',')" \
  "${GIT_ASKPASS-unset}" "${GIT_CONFIG_COUNT-unset}${GIT_CONFIG_PARAMETERS-}" "${GIT_DIR-unset}${GIT_WORK_TREE-}${GIT_INDEX_FILE-}" \
  "${GIT_HTTP_LOW_SPEED_LIMIT-unset}" "${GIT_HTTP_LOW_SPEED_TIME-unset}" "$dir" >> "$STUB/git-env"
exec "$REAL_GIT" "${args[@]}"
STUB
cat >"$BIN/pgrep" <<'STUB'
#!/usr/bin/env bash
printf 'pgrep %s\n' "$*" >> "$STUB/calls"
[ -e "$STUB/session-running" ]
STUB
cat >"$BIN/security" <<'STUB'
#!/usr/bin/env bash
printf 'security %s\n' "$*" >> "$STUB/calls"
case "$1" in
  find-certificate)
    [ -f "$STUB/identity" ] || exit 44
    printf 'SHA-1 hash: %s\n' "$(cat "$STUB/identity")" ;;
  import) [ -e "$STUB/import-fails" ] && exit 1; printf '%s' "$SHA" > "$STUB/identity" ;;
  *) exit 64 ;;
esac
STUB
cat >"$BIN/openssl" <<'STUB'
#!/usr/bin/env bash
[ "$1" = rand ] && { echo 0123456789abcdef0123456789abcdef; exit 0; }
prev=""; for a in "$@"; do case "$prev" in -out|-keyout) : > "$a" ;; esac; prev=$a; done
STUB
# The signature is a file in the bundle: "<identity or adhoc>|<identifier>".
cat >"$BIN/codesign" <<'STUB'
#!/usr/bin/env bash
printf 'codesign %s\n' "$*" >> "$STUB/calls"
for a in "$@"; do path=$a; done
sigf="$path/Contents/_sig"
case "$1" in
  --force)
    sign="" id=""; prev=""
    for a in "$@"; do case "$prev" in --sign) sign=$a ;; --identifier) id=$a ;; esac; prev=$a; done
    [ -e "$STUB/sign-fails" ] && exit 1
    printf '%s|%s' "$sign" "$id" > "$sigf" ;;
  --verify) [ -f "$sigf" ] && [ "$(cut -d'|' -f1 "$sigf")" != half ] ;;
  -d)
    s="$(cat "$sigf" 2>/dev/null)"
    case "$s" in
      adhoc*|"") echo '# designated => cdhash H"98518e3cdb73c005ab0ed0c10416928cf6ccaf2b"' ;;
      *) printf 'designated => identifier "%s" and certificate leaf = H"%s"\n' "${s#*|}" "$(printf '%s' "${s%%|*}" | tr 'A-F' 'a-f')" ;;
    esac ;;
  *) exit 64 ;;
esac
STUB
chmod +x "$BIN"/*

# The remote is a bare clone of the fixture at $REMOTES/$SLUG. Its HEAD is the
# answer to "the newest commit": `remote_head on` points it at the branch (the
# tip, PIN2); `off` points it at a branch that does not exist, so ls-remote
# answers nothing while a clone still works and the pin file decides.
remote_head() {
  git -C "$REMOTES/$SLUG" symbolic-ref HEAD "refs/heads/$([ "$1" = on ] && echo "$BRANCH" || echo unborn)"
}
# fresh: a clean scratch Mac (own HOME, /Applications, state) with an identity
# and a remote that does not answer the newest-commit question.
fresh() {
  rm -rf "${T:?}/home" "${T:?}/apps" "${T:?}/stub" "${T:?}/remotes"; mkdir -p "$T/home/Library/Keychains" "$T/apps" "$T/stub"
  : > "$T/home/Library/Keychains/login.keychain-db"
  export STUB="$T/stub" BIN REAL_GIT SHA SLUG
  git clone --quiet --bare "$SRC" "$REMOTES/$SLUG"; remote_head off
  REMOTE_URL="file://$REMOTES"; GIT_SEAM="$BIN/gitspy"
  printf '%s' "$SHA" > "$STUB/identity"; : > "$STUB/calls"; : > "$STUB/builds"; : > "$STUB/git-env"
  printf '%s\n' "$PIN1" > "$T/pin"
}
# The script runs with a PATH that has no gh and nothing of the caller's
# profile; the stubs' directory comes first (the swift stub is found there).
SCRIPT_PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin"
# SC_PATHS_ENV is a scratch file (absent unless a case writes it) and the two
# names read from it are cleared: the script otherwise reads this Mac's own
# paths file, and on a Mac whose settings are plain files in a cloud folder
# section 13 then looked for an owner in those settings and failed
# (measured 2026-12-28: 73 passed, 1 failed, on such a Mac).
run() {
  OUT="$(HOME="$T/home" TMPDIR="$T" PATH="$SCRIPT_PATH" \
    SC_PATHS_ENV="$T/paths.env" SC_SYSTEM_REPO="" SC_AGENTIC_SCREENS_REPO="${DECLARED_REPO:-}" \
    AS_REPO="$SLUG" AS_APP_ROOT="$T/apps" AS_BIN_DIR="$T/home/.local/bin" AS_PIN_FILE="$T/pin" \
    AS_REMOTE="$REMOTE_URL" AS_GIT="$GIT_SEAM" AS_XCRUN="$BIN/xcrun" AS_PGREP="$BIN/pgrep" \
    LCS_SECURITY="$BIN/security" LCS_CODESIGN="$BIN/codesign" LCS_OPENSSL="$BIN/openssl" \
    LCS_KEYCHAIN="$T/home/Library/Keychains/login.keychain-db" LCS_DEFER_FILE="$T/home/defer" \
    ${DEFAULT_REPO:+/usr/bin/env -u AS_REPO} bash "$INSTALL" 2>&1)"; RC=$?
}
APP="$T/apps/AgenticScreens.app"
ST="$T/home/.local/state/system-config/agentic-screens"
builds() { wc -l < "$STUB/builds" | tr -d ' '; }
calls() { cat "$STUB/calls"; }
cloned() { calls | grep -qE '^git (.* )?clone '; }
result_status() { cut -f2 "$ST/last-result" 2>/dev/null; }

echo "1. first install"
fresh; run
check "exit 0" '[ "$RC" = 0 ]'
check "no gh anywhere on the script's PATH, and the install does not need one" \
  '! env PATH="$SCRIPT_PATH" sh -c "command -v gh" >/dev/null 2>&1 && ! calls | grep -q "^gh " && ! grep -qiw gh <<<"$OUT"'
check "built once, at the pinned commit (not HEAD)" '[ "$(builds)" = 1 ] && grep -q "build at $PIN1 " "$STUB/builds" && ! grep -q "$PIN2" "$STUB/builds"'
check "built ad hoc into a temporary dist, the swift directory first on PATH" \
  'grep -q "identity=unset" "$STUB/builds" && grep -q "dist=$T/agentic-screens\." "$STUB/builds" && grep -q "path0=$BIN" "$STUB/builds"'
check "the app is installed and signed with the local identity and its bundle id" '[ "$(cat "$APP/Contents/_sig")" = "$SHA|$BID" ]'
check "the identity was passed to codesign with the hardened runtime" 'calls | grep -q "^codesign --force --sign $SHA .*--identifier $BID .*--options runtime"'
check "the .local/bin link points into the app" '[ "$(readlink "$T/home/.local/bin/agentic-screens")" = "$APP/Contents/MacOS/agentic-screens" ]'
check "the shim at the pin is installed and executable" 'grep -q "shim v1" "$T/home/.local/share/system-config/agentic-screens/agent-screen" && [ -x "$T/home/.local/share/system-config/agentic-screens/agent-screen" ]'
check "the pin is recorded and the result is ok" '[ "$(cat "$ST/installed")" = "$PIN1" ] && [ "$(result_status)" = ok ]'
check "no staging leftovers in the Applications root" '[ -z "$(ls -A "$T/apps" | grep -v "^AgenticScreens.app$")" ]'
check "it tells the owner what to do once" 'grep -q "agent-screen selftest" <<<"$OUT"'

echo "2. the same pin again"
: > "$STUB/calls"
# The remote answers with the commit that is installed.
git -C "$REMOTES/$SLUG" branch -q -f atpin "$PIN1"; git -C "$REMOTES/$SLUG" symbolic-ref HEAD refs/heads/atpin
run
check "exit 0, and no second build" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ]'
check "a current run warns about nothing" '! grep -q WARNING <<<"$OUT"'
check "no clone, no codesign" '! cloned && ! calls | grep -qE "^codesign --force"'
check "says it is current" 'grep -q "already current" <<<"$OUT"'
rm -f "$T/home/.local/bin/agentic-screens"; run
check "a missing link is restored without a build" '[ -L "$T/home/.local/bin/agentic-screens" ] && [ "$(builds)" = 1 ]'
# Back to a remote that answers nothing, with no newest commit remembered, so
# the pin file decides again.
remote_head off; rm -f "$ST/latest"

echo "3. the pin moves"
printf '%s\n' "$PIN2" > "$T/pin"
run
check "rebuilt once more, at the new commit" '[ "$RC" = 0 ] && [ "$(builds)" = 2 ] && tail -1 "$STUB/builds" | grep -q "build at $PIN2 "'
check "the shim moved with it" 'grep -q "shim v2" "$T/home/.local/share/system-config/agentic-screens/agent-screen"'
printf '%s\n' "$PIN1" > "$T/pin"; touch "$STUB/session-running"; run
check "a running session: skipped (75), the installed app untouched, no build" \
  '[ "$RC" = 75 ] && [ "$(builds)" = 2 ] && [ "$(cat "$ST/installed")" = "$PIN2" ] && [ "$(result_status)" = skipped ]'
check "a wait for a running session says why and is not a warning (2026-12-22)" \
  'grep -q "session is running" <<<"$OUT" && ! grep -q "WARNING: .*session is running" <<<"$OUT"'
rm -f "$STUB/session-running"

echo "4. no toolchain"
fresh; touch "$STUB/no-swift"; run
check "skipped with 75, a reason, nothing cloned or installed" \
  '[ "$RC" = 75 ] && grep -q "no Swift toolchain" <<<"$OUT" && ! cloned && [ ! -d "$APP" ]'
check "pending can read why" '[ "$(result_status)" = skipped ] && grep -q "no Swift toolchain" "$ST/last-result"'
fresh; echo "Apple Swift version 5.10 (swiftlang-5.10)" > "$STUB/swift-version"; run
check "Swift 5 is not enough" '[ "$RC" = 75 ] && grep -q "Swift 6" <<<"$OUT" && [ ! -d "$APP" ]'

echo "5. no git"
fresh; GIT_SEAM="$T/nowhere/git"; run
check "skipped with 75, git named, no build, nothing installed" \
  '[ "$RC" = 75 ] && grep -q "git is not installed" <<<"$OUT" && [ "$(builds)" = 0 ] && [ ! -d "$APP" ] && [ "$(result_status)" = skipped ]'
check "pending can read why" 'grep -q "git is not installed" "$ST/last-result"'

echo "6. a failing build"
fresh; touch "$STUB/build-fails"; run
check "exit 1, nothing installed, result failed" '[ "$RC" = 1 ] && [ ! -d "$APP" ] && [ "$(result_status)" = failed ]'
rm -f "$STUB/build-fails"; run
check "the same commit and toolchain is not rebuilt: skipped with the way to retry" \
  '[ "$RC" = 75 ] && [ "$(builds)" = 1 ] && grep -q "delete .*failed to retry" <<<"$OUT"'
echo "Apple Swift version 6.2 (swiftlang-6.2)" > "$STUB/swift-version"; run
check "a new toolchain retries, and succeeds" '[ "$RC" = 0 ] && [ "$(builds)" = 2 ] && [ -d "$APP" ] && [ ! -e "$ST/failed" ]'

echo "7. signing"
fresh; touch "$T/home/defer"; run
check "deferred during a first switch: 75, no clone, no codesign, nothing installed" \
  '[ "$RC" = 75 ] && ! cloned && ! calls | grep -q "^codesign" && [ ! -d "$APP" ]'
check "and it is by design, so not a warning" '! grep -q WARNING <<<"$OUT"'
fresh; rm -f "$STUB/identity"; touch "$STUB/import-fails"; run
check "no identity can be made: 75, nothing installed (never an ad-hoc app)" '[ "$RC" = 75 ] && [ ! -d "$APP" ] && grep -q "no local signing identity" <<<"$OUT"'
fresh; run; touch "$STUB/sign-fails"; printf '%s\n' "$PIN2" > "$T/pin"; run
check "a failed signature keeps the previous app and its pin" \
  '[ "$RC" = 75 ] && [ "$(cat "$APP/Contents/_sig")" = "$SHA|$BID" ] && [ "$(cat "$ST/installed")" = "$PIN1" ]'
rm -f "$STUB/sign-fails"
fresh; run; printf 'adhoc|' > "$APP/Contents/_sig"; : > "$STUB/builds"; run
check "an app that is not signed with the identity is rebuilt even at the same pin" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && [ "$(cat "$APP/Contents/_sig")" = "$SHA|$BID" ]'

echo "8. a bad pin file"
fresh; echo "main" > "$T/pin"; run
check "no 40-hex line: exit 1 with the file named" '[ "$RC" = 1 ] && grep -q "40-hex" <<<"$OUT" && ! cloned'

echo "9. the newest commit wins over the pin"
fresh; remote_head on; run
check "asked the remote for its HEAD, with git alone" 'calls | grep -q "^git .*ls-remote $REMOTE_URL/$SLUG HEAD$"'
check "built that commit, not the pin file's" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && grep -q "build at $PIN2 " "$STUB/builds" && [ "$(cat "$ST/installed")" = "$PIN2" ]'
check "the answer is remembered" '[ "$(cat "$ST/latest")" = "$PIN2" ]'
run
check "the same answer again: current, no second build" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && grep -q "already current" <<<"$OUT"'
remote_head off; run
check "no answer (the remote has no HEAD): stays on the newest commit it saw, never rebuilds the older pin" \
  '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && [ "$(cat "$ST/installed")" = "$PIN2" ] && grep -q "already current" <<<"$OUT"'
check "and an installed app that was not checked is a warning, whatever answered nothing" \
  'grep -q "WARNING: Agentic Screens: newest commit not asked for (offline?)" <<<"$OUT"'
: > "$T/behind"; TU_BEHIND_FILE="$T/behind" run
check "under tools-update it is a name in the one not-updated line, not a warning of its own" \
  '[ "$(cat "$T/behind")" = agentic-screens ] && grep -q "newest commit not asked for" <<<"$OUT" && ! grep -q WARNING <<<"$OUT"'
printf '<html>rate limited</html>\n' > "$STUB/ls-remote-says"; run
check "an answer that is not a commit changes nothing" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && [ "$(cat "$ST/latest")" = "$PIN2" ]'
# Every shape below has a 40-hex somewhere or 40 hex digits in it, and none is
# the id of HEAD: each must be refused, whatever git printed it.
printf '%s\tHEAD\n' "$(printf '%064d' 7)" > "$STUB/ls-remote-says"; run
check "a 64-hex id (SHA-256) is not an answer" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && [ "$(cat "$ST/latest")" = "$PIN2" ]'
printf '%s\tHEAD\n' "${BOGUS:1}" > "$STUB/ls-remote-says"; run
check "a 39-hex line is not an answer" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && [ "$(cat "$ST/latest")" = "$PIN2" ]'
printf '%s\trefs/heads/other\n' "$BOGUS" > "$STUB/ls-remote-says"; run
check "a commit on another ref is not the answer about HEAD" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && [ "$(cat "$ST/latest")" = "$PIN2" ]'
fresh; printf 'warning: redirecting to elsewhere\n%s\tHEAD\n%s\trefs/heads/other\n' "$PIN2" "$BOGUS" > "$STUB/ls-remote-says"; run
check "noise and other refs around the HEAD line do not hide it: that commit is built, not the pin file's" \
  '[ "$RC" = 0 ] && grep -q "build at $PIN2 " "$STUB/builds" && ! grep -q "$PIN1" "$STUB/builds" && [ "$(cat "$ST/latest")" = "$PIN2" ]'
fresh; printf 'not a commit\n' > "$STUB/ls-remote-says"; run
check "a Mac that never had an answer builds the pin file's commit" '[ "$RC" = 0 ] && grep -q "build at $PIN1 " "$STUB/builds" && [ ! -e "$ST/latest" ]'
check "no temporary answer file is left" '[ ! -e "$ST/latest.tmp" ]'
fresh; run; touch "$STUB/ls-remote-hangs"; t0=$(date +%s)
AS_LATEST_TIMEOUT=2 run
check "an ls-remote that hangs is stopped at the bound and the installed app is current" \
  '[ "$RC" = 0 ] && [ $(( $(date +%s) - t0 )) -lt 15 ] && grep -q "already current" <<<"$OUT" && [ "$(builds)" = 1 ]'
rm -f "$STUB/ls-remote-hangs"; printf 'garbage\n' > "$ST/latest"; run
check "a corrupt remembered answer falls back to the pin file" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && [ "$(cat "$ST/installed")" = "$PIN1" ]'
printf '%s\tHEAD\n' "$BOGUS" > "$STUB/ls-remote-says"; run
check "a newest commit the clone does not contain: skipped (75), the installed app stays" \
  '[ "$RC" = 75 ] && [ "$(cat "$ST/installed")" = "$PIN1" ] && [ "$(result_status)" = skipped ] && grep -q "the installed app stays" <<<"$OUT"'
fresh; printf '%s\tHEAD\n' "$BOGUS" > "$STUB/ls-remote-says"; run
check "nothing installed and no such commit: exit 1, result failed" '[ "$RC" = 1 ] && [ "$(result_status)" = failed ] && [ ! -d "$APP" ]'

fresh; touch "$STUB/checkout-lies"; run
check "a checkout that says yes and is not at the commit: exit 1, named, nothing built" \
  '[ "$RC" = 1 ] && grep -q "the checkout is not at ${PIN1:0:7}" <<<"$OUT" && [ "$(builds)" = 0 ] && [ ! -d "$APP" ]'

echo "10. a remote that cannot be reached"
fresh; remote_head on; run
REMOTE_URL="file://$T/nowhere"; run
check "a remembered newest commit is kept: current, no build, the answer untouched" \
  '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && [ "$(cat "$ST/installed")" = "$PIN2" ] && [ "$(cat "$ST/latest")" = "$PIN2" ] && grep -q "already current" <<<"$OUT"'
check "and it warns that the newest commit could not be asked for" 'grep -q "WARNING: Agentic Screens: newest commit not asked for (offline?)" <<<"$OUT"'
printf '%s\n' "$PIN1" > "$T/pin"; run
check "and the older pin file is not rebuilt over it" '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && [ "$(cat "$ST/installed")" = "$PIN2" ]'
fresh; run
REMOTE_URL="file://$T/nowhere"; run
check "nothing remembered: the pin file decides (current at its commit), no answer is invented" \
  '[ "$RC" = 0 ] && grep -q "already current" <<<"$OUT" && [ "$(cat "$ST/installed")" = "$PIN1" ] && [ ! -e "$ST/latest" ]'
printf '%s\n' "$PIN2" > "$T/pin"; run
check "a pin the installed app is not at, with nothing to fetch it from: skipped (75), the app stays" \
  '[ "$RC" = 75 ] && [ "$(cat "$ST/installed")" = "$PIN1" ] && [ "$(builds)" = 1 ] && grep -q "the installed app stays" <<<"$OUT"'
fresh; REMOTE_URL="file://$T/nowhere"; run
check "nothing installed and nothing reachable: exit 1, result failed, no build" \
  '[ "$RC" = 1 ] && [ "$(result_status)" = failed ] && [ ! -d "$APP" ] && [ "$(builds)" = 0 ]'

echo "11. no prompt, no login, no user git configuration"
fresh; remote_head on
# A caller whose git would rewrite the remote to a decoy and run a credential
# helper that leaves a marker. file:// never asks for credentials, so the helper
# list git itself reports for each call is the evidence, and the rewrite is
# the effect: a script that read this file would clone the decoy and fail.
cat >"$T/home/.gitconfig" <<CFG
[credential]
	helper = !touch $T/marker; true
[url "file://$T/decoy/"]
	insteadOf = file://$REMOTES/
CFG
run
check "the hostile configuration is real: a plain git as that caller sees the helper and the rewrite" \
  'HOME="$T/home" "$REAL_GIT" config --get-all credential.helper | grep -qF "touch $T/marker" && [ "$(HOME="$T/home" "$REAL_GIT" ls-remote --get-url "file://$REMOTES/$SLUG")" = "file://$T/decoy/$SLUG" ]'
check "the install still reaches the real remote and builds its newest commit" '[ "$RC" = 0 ] && grep -q "build at $PIN2 " "$STUB/builds"'
check "the caller's credential helper never ran" '[ ! -e "$T/marker" ]'
check "ls-remote, clone and checkout each ran, with prompting off and no global or system configuration" \
  'for c in ls-remote clone checkout; do grep -qE "^$c	prompt=0	global=/dev/null	nosystem=1	" "$STUB/git-env" || return 1; done'
check "none of them saw the caller's credential helper" '! grep -v "^rev-parse" "$STUB/git-env" | grep -q marker'
# What a caller's ENVIRONMENT and directory can carry past all of the above:
# an askpass program (git runs it even with terminal prompting off), git
# configuration injected through GIT_CONFIG_COUNT, a GIT_DIR left by a caller
# that runs inside a repository, and that repository's own configuration when
# the question is asked from inside it (nix-switch does not change directory).
fresh; remote_head on
mkdir -p "$T/caller"; "$REAL_GIT" init -q "$T/caller"
"$REAL_GIT" -C "$T/caller" config "url.file://$T/decoy/.insteadOf" "file://$REMOTES/"
printf '#!/bin/sh\ntouch %s/asked\n' "$T" > "$BIN/askpass"; chmod +x "$BIN/askpass"
cd "$T/caller" || exit 1
GIT_ASKPASS="$BIN/askpass" SSH_ASKPASS="$BIN/askpass" \
  GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0="url.file://$T/decoy/.insteadOf" GIT_CONFIG_VALUE_0="file://$REMOTES/" \
  GIT_CONFIG_KEY_1=credential.helper GIT_CONFIG_VALUE_1="!touch $T/marker; true" \
  GIT_DIR="$SRC/.git" run
cd "$W" || exit 1
check "the hostile directory is real: a plain git there is sent to the decoy" \
  '[ "$("$REAL_GIT" -C "$T/caller" ls-remote --get-url "file://$REMOTES/$SLUG")" = "file://$T/decoy/$SLUG" ]'
check "from inside a repository that rewrites the remote, with configuration, an askpass and a GIT_DIR in the environment, the newest commit is still asked of the real remote and built" \
  '[ "$RC" = 0 ] && grep -q "build at $PIN2 " "$STUB/builds" && [ "$(cat "$ST/latest")" = "$PIN2" ]'
check "every git call ran with no askpass program, no injected configuration and no inherited GIT_DIR" \
  '[ "$(grep -c "" "$STUB/git-env")" -ge 4 ] && ! grep -v "	askpass=	injected=unset	gitdir=unset	" "$STUB/git-env" | grep -q .'
check "the newest-commit question is not asked from the caller's directory" \
  'grep -q "^ls-remote	" "$STUB/git-env" && ! grep "^ls-remote	" "$STUB/git-env" | grep -q "cwd=$T/caller$"'
check "a stalled transfer is given up on (a low-speed limit and time are set for every call)" \
  '! grep -vE "	stall=[0-9]+/[0-9]+	" "$STUB/git-env" | grep -q .'
check "the caller's repository is left as it was" '[ "$("$REAL_GIT" -C "$SRC" symbolic-ref --short HEAD)" = "$BRANCH" ] && [ ! -e "$T/marker" ]'

echo "12. the real pin file"
check "scripts/agentic-screens.pin holds exactly one 40-hex commit" \
  '[ "$(grep -cE "^[0-9a-f]{40}$" "$W/scripts/agentic-screens.pin")" = 1 ]'

echo "13. the default repository"
# Every case above names the repository, so none of them runs the script's own
# default. The owner of the declared remote is who it must belong to; the
# fixture remote has only that slug. Needs nix to read the declaration.
if command -v nix >/dev/null 2>&1 || [ -x /nix/var/nix/profiles/default/bin/nix ]; then
  # shellcheck source=test/lib/hosts.sh
  . "$W/test/lib/hosts.sh"
  SLUG="$REG_REPO_OWNER/agentic-screens"; DEFAULT_REPO=1
  fresh; run
  check "with no AS_REPO it fetches the owner's own repository" \
    '[ -n "$REG_REPO_OWNER" ] && [ "$RC" = 0 ] && [ "$(builds)" = 1 ] && calls | grep -q "^git .*ls-remote $REMOTE_URL/$SLUG HEAD$" && calls | grep -qE "^git (.* )?clone .*$REMOTE_URL/$SLUG "'
  # The derived repository is a guess for anyone but the owner. With nothing
  # installed and no such repository to fetch, the step is skipped with the
  # variable to set, not failed on every switch (2026-12-20). Section 10 holds
  # the other half: a repository NAMED in AS_REPO that cannot be fetched fails.
  fresh; REMOTE_URL="file://$T/nowhere"; run
  check "a derived repository that cannot be fetched, nothing installed: skipped (75), AS_REPO named, no build" \
    '[ "$RC" = 75 ] && [ "$(result_status)" = skipped ] && grep -q "set AS_REPO" <<<"$OUT" && [ ! -d "$APP" ] && [ "$(builds)" = 0 ]'
  check "and it warns on no switch of a Mac that has no such repository" '! grep -q WARNING <<<"$OUT"'
  DEFAULT_REPO=

  echo "14. the declared repository (sc.agenticScreens.repo)"
  # Settings kept as plain files have no repoUrl, so nothing can be derived;
  # the option names the repository and Nix renders it into the paths file.
  # The fixture remote holds only the declared slug, so a fetch of the derived
  # one would fail and show up as a skip.
  SLUG="declared-owner/agentic-screens"; DEFAULT_REPO=1
  fresh; DECLARED_REPO="$SLUG"; run
  check "declared in the environment: fetched and built from that repository" \
    '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && calls | grep -q "^git .*ls-remote $REMOTE_URL/$SLUG HEAD$" && ! calls | grep -q "$REG_REPO_OWNER/agentic-screens"'
  fresh; DECLARED_REPO=; printf "SC_AGENTIC_SCREENS_REPO='%s'\n" "$SLUG" > "$T/paths.env"; run
  check "declared in the paths file only: fetched and built from that repository" \
    '[ "$RC" = 0 ] && [ "$(builds)" = 1 ] && calls | grep -q "^git .*ls-remote $REMOTE_URL/$SLUG HEAD$"'
  rm -f "$T/paths.env"
  # Declared is not derived: one that cannot be fetched fails like a
  # repository named in AS_REPO (section 10), it is not skipped in silence.
  fresh; REMOTE_URL="file://$T/nowhere"; DECLARED_REPO="$SLUG"; run
  check "a declared repository that cannot be fetched, nothing installed: failed, not skipped" \
    '[ "$RC" = 1 ] && [ "$(result_status)" = failed ] && [ "$(builds)" = 0 ]'
  DECLARED_REPO=; DEFAULT_REPO=
  # AS_REPO still wins: it is what a person types for one run.
  SLUG="typed-owner/agentic-screens"
  fresh; DECLARED_REPO="declared-owner/agentic-screens"; run
  check "AS_REPO wins over the declared repository" \
    '[ "$RC" = 0 ] && calls | grep -q "ls-remote $REMOTE_URL/$SLUG HEAD$" && ! calls | grep -q "declared-owner/"'
  DECLARED_REPO=
else
  echo "  SKIP  the default repository (nix is needed to read the declared owner)"
fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
