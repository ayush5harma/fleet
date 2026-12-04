#!/usr/bin/env bash
# scripts/mcp-google-photos-launcher.sh: the start-time half of the security
# review's conditions for the third-party Google Photos server -- stdio only,
# the account read from a local file (never the repo), a local 0700 session and
# state directory that may not resolve into a cloud folder, a write budget of at
# most 20, and an environment that carries nothing the review ruled out.
#
# Offline. The "server" is a stub that prints the environment and arguments it
# was started with; nothing from the real project is present or run. The
# address is someone@example.com throughout.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAUNCHER="$W/scripts/mcp-google-photos-launcher.sh"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { [ "$2" = "$3" ] && ok "$1" || bad "$1 (want '$3', got '$2')"; }
mode_of() { /usr/bin/stat -f '%Lp' "$1" 2>/dev/null; }
FAKE_ADDR="someone@example.com"

# fresh_home <name>: a scratch HOME with the stub server installed where the
# installer puts the real one.
fresh_home() {
  local h="$T/$1"
  rm -rf "$h"
  mkdir -p "$h/.local/share/google-photos-mcp/current/.venv/bin"
  printf '%s\n' '#!/bin/sh' 'echo STARTED' 'for a in "$@"; do echo "ARG=$a"; done' '/usr/bin/env' \
    > "$h/.local/share/google-photos-mcp/current/.venv/bin/google-photos-mcp"
  chmod +x "$h/.local/share/google-photos-mcp/current/.venv/bin/google-photos-mcp"
  printf '%s' "$h"
}
give_account() {  # give_account <home> [content] [mode]
  mkdir -p "$1/.config/system-config/google-photos-mcp"
  printf '%s\n' "${2-$FAKE_ADDR}" > "$1/.config/system-config/google-photos-mcp/account"
  chmod "${3:-600}" "$1/.config/system-config/google-photos-mcp/account"
}
give_session() {  # give_session <home> [cookie mode]
  local s="$1/.local/state/google-photos-mcp/session"
  mkdir -p "$s"; chmod 700 "$1/.local/state/google-photos-mcp" "$s"
  printf '# Netscape HTTP Cookie File\n' > "$s/cookies.txt"; chmod "${2:-600}" "$s/cookies.txt"
  printf '{"schema":1}\n' > "$s/meta.json"
}
# launch <shell> <home> [args...]: the ambient environment carries every name the
# review ruled out, so the happy path proves they are not passed on.
launch() {
  local sh="$1" h="$2"; shift 2
  [ "$#" -gt 0 ] || set -- --transport stdio
  env -i PATH="/usr/bin:/bin" HOME="$h" TMPDIR="/tmp" \
    PHOTOS_PUBLIC_URL="https://example.invalid" PHOTOS_LOGIN_URL="https://example.invalid" \
    PHOTOS_LOGIN_TOKEN="planted-login-token" PHOTOS_CONNECTIONS_ISSUER="https://example.invalid" \
    MCP_BEARER_TOKEN="planted-bearer" PHOTOS_TRUSTED_ACCOUNT_HEADER="x-planted" \
    "$sh" "$LAUNCHER" "$@" 2>"$T/err" </dev/null
}
started() { printf '%s' "$1" | grep -q STARTED; }

for sh in /bin/bash "$(command -v bash)"; do
  label="$("$sh" -c 'echo bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}')"
  echo "---- $label ----"

  # 1. The only transport is stdio.
  H="$(fresh_home usage)"; give_account "$H"; give_session "$H"
  for args in "--transport http" "--transport stdio --port 8000" "--host 0.0.0.0" "admin"; do
    # shellcheck disable=SC2086
    out="$(launch "$sh" "$H" $args)"; rc=$?
    [ "$rc" -ne 0 ] && ! started "$out" \
      && ok "$label: refuses '$args' and starts nothing" \
      || bad "$label: '$args' was not refused (rc $rc)"
  done
  env -i PATH="/usr/bin:/bin" HOME="$H" "$sh" "$LAUNCHER" >/dev/null 2>&1 </dev/null; rc=$?
  is "$label: no arguments is a usage error" "$rc" "2"

  # 2. The account file: missing, empty, malformed, loose, a link.
  H="$(fresh_home noacct)"; give_session "$H"
  out="$(launch "$sh" "$H")"; rc=$?
  [ "$rc" -eq 1 ] && ! started "$out" && grep -q "no account file" "$T/err" \
    && ok "$label: a missing account file ends the launch with a clear message" \
    || bad "$label: missing account file: rc $rc, $(cat "$T/err")"
  grep -q "google-photos-mcp/account" "$T/err" && ok "$label: ... and names the file to create" || bad "$label: the message does not name the file"
  H="$(fresh_home emptyacct)"; give_session "$H"; give_account "$H" ""
  out="$(launch "$sh" "$H")"; rc=$?
  [ "$rc" -eq 1 ] && grep -q "is empty" "$T/err" && ok "$label: an empty account file is refused" || bad "$label: empty account file: rc $rc, $(cat "$T/err")"
  for junk in "not-an-address" "two@@example.com" "@example.com" "someone@"; do
    H="$(fresh_home junk)"; give_session "$H"; give_account "$H" "$junk"
    out="$(launch "$sh" "$H")"; rc=$?
    [ "$rc" -eq 1 ] && ! started "$out" && ok "$label: '$junk' is refused" || bad "$label: '$junk' was accepted"
  done
  H="$(fresh_home loose)"; give_session "$H"; give_account "$H" "$FAKE_ADDR" 644
  out="$(launch "$sh" "$H")"; rc=$?
  [ "$rc" -eq 1 ] && grep -q "must not be readable by anyone else" "$T/err" && ok "$label: a world-readable account file is refused" || bad "$label: loose account file: rc $rc"
  H="$(fresh_home linked)"; give_session "$H"; mkdir -p "$H/.config/system-config/google-photos-mcp"
  printf '%s\n' "$FAKE_ADDR" > "$T/real-account"; chmod 600 "$T/real-account"
  ln -s "$T/real-account" "$H/.config/system-config/google-photos-mcp/account"
  out="$(launch "$sh" "$H")"; rc=$?
  [ "$rc" -eq 1 ] && grep -q "symbolic link" "$T/err" && ok "$label: an account file that is a link is refused" || bad "$label: linked account file: rc $rc"
  grep -qF "$FAKE_ADDR" "$T/err" && bad "$label: the address was printed to stderr" || ok "$label: the address is never printed"

  # 3. The session and state stay local.
  for cloud in "Library/CloudStorage/GoogleDrive-x/My Drive" "Library/Mobile Documents/com~apple~CloudDocs"; do
    H="$(fresh_home cloud)"; give_account "$H"
    rm -rf "$T/cloudtarget"; mkdir -p "$T/cloudtarget/$cloud" "$H/.local"
    ln -s "$T/cloudtarget/$cloud" "$H/.local/state"
    out="$(launch "$sh" "$H")"; rc=$?
    [ "$rc" -eq 1 ] && grep -q "synced cloud folder" "$T/err" && ! started "$out" \
      && ok "$label: a state root that resolves into '${cloud%%/*}/${cloud#*/}' is refused" \
      || bad "$label: cloud path accepted: rc $rc, $(cat "$T/err")"
    [ -z "$(ls -A "$T/cloudtarget/$cloud")" ] && ok "$label: ... and nothing was created inside it" || bad "$label: the launcher wrote into the cloud folder"
  done
  H="$(fresh_home cloudsession)"; give_account "$H"
  rm -rf "$T/cs"; mkdir -p "$H/.local/state/google-photos-mcp" "$T/cs/Library/CloudStorage/GoogleDrive-x"
  ln -s "$T/cs/Library/CloudStorage/GoogleDrive-x" "$H/.local/state/google-photos-mcp/session"
  out="$(launch "$sh" "$H")"; rc=$?
  [ "$rc" -eq 1 ] && grep -q "synced cloud folder" "$T/err" && ok "$label: a session directory linked into Drive is refused" || bad "$label: linked session dir accepted: rc $rc"

  H="$(fresh_home nosession)"; give_account "$H"
  out="$(launch "$sh" "$H")"; rc=$?
  [ "$rc" -eq 1 ] && grep -q "no session snapshot" "$T/err" && ! started "$out" \
    && ok "$label: no session snapshot ends the launch" || bad "$label: missing session: rc $rc, $(cat "$T/err")"
  H="$(fresh_home loosecookies)"; give_account "$H"; give_session "$H" 644
  out="$(launch "$sh" "$H")"; rc=$?
  [ "$rc" -eq 1 ] && grep -q "cookies.txt" "$T/err" && ok "$label: a world-readable cookie file is refused" || bad "$label: loose cookies: rc $rc"

  for f in cookies.txt meta.json; do
    H="$(fresh_home "link$f")"; give_account "$H"; give_session "$H"
    s="$H/.local/state/google-photos-mcp/session"
    mkdir -p "$T/linktarget"; mv "$s/$f" "$T/linktarget/$f"; chmod 600 "$T/linktarget/$f"
    ln -s "$T/linktarget/$f" "$s/$f"
    out="$(launch "$sh" "$H")"; rc=$?
    [ "$rc" -eq 1 ] && grep -q "$f is a symlink" "$T/err" && ! started "$out" \
      && ok "$label: a symlinked $f is refused" || bad "$label: symlinked $f: rc $rc, $(cat "$T/err")"
    ! grep -q "$FAKE_ADDR" "$T/err" && ok "$label: ... and the message names no address" || bad "$label: the message printed the address"
  done

  H="$(fresh_home nobin)"; give_account "$H"; give_session "$H"; rm -f "$H/.local/share/google-photos-mcp/current/.venv/bin/google-photos-mcp"
  out="$(launch "$sh" "$H")"; rc=$?
  [ "$rc" -eq 1 ] && grep -q "not installed" "$T/err" && ok "$label: a missing install is named" || bad "$label: missing binary: rc $rc"

  # 4. The budget.
  H="$(fresh_home budget)"; give_account "$H"; give_session "$H"
  out="$(launch "$sh" "$H")"
  printf '%s\n' "$out" | grep -qx 'PHOTOS_DAILY_WRITE_BUDGET=20' && ok "$label: the write budget defaults to 20" || bad "$label: budget not 20"
  out="$(env -i PATH="/usr/bin:/bin" HOME="$H" PHOTOS_DAILY_WRITE_BUDGET=5 "$sh" "$LAUNCHER" --transport stdio 2>"$T/err" </dev/null)"
  printf '%s\n' "$out" | grep -qx 'PHOTOS_DAILY_WRITE_BUDGET=5' && ok "$label: a smaller budget is honoured" || bad "$label: budget 5 not honoured"
  for v in 21 500 abc; do
    out="$(env -i PATH="/usr/bin:/bin" HOME="$H" PHOTOS_DAILY_WRITE_BUDGET=$v "$sh" "$LAUNCHER" --transport stdio 2>"$T/err" </dev/null)"; rc=$?
    [ "$rc" -eq 1 ] && ! started "$out" && ok "$label: budget '$v' is refused" || bad "$label: budget '$v' was accepted"
  done

  # 5. The happy path: what the server is started with, and nothing else.
  H="$(fresh_home happy)"; give_account "$H"; give_session "$H"
  out="$(launch "$sh" "$H")"; rc=$?
  is "$label: starts the server" "$rc" "0"
  is "$label: with exactly --transport stdio" "$(printf '%s\n' "$out" | grep '^ARG=' | tr '\n' ' ')" "ARG=--transport ARG=stdio "
  printf '%s\n' "$out" | grep -qx "GOOGLE_PHOTOS_EXPECTED_EMAIL=$FAKE_ADDR" && ok "$label: the account comes from the file" || bad "$label: wrong account"
  printf '%s\n' "$out" | grep -qx "PHOTOS_SESSION_DIR=$H/.local/state/google-photos-mcp/session" \
    && printf '%s\n' "$out" | grep -qx "PHOTOS_STATE_DIR=$H/.local/state/google-photos-mcp/state" \
    && ok "$label: session and state are under ~/.local/state/google-photos-mcp" || bad "$label: wrong session or state path"
  for forbidden in PHOTOS_PUBLIC_URL PHOTOS_LOGIN_URL PHOTOS_LOGIN_TOKEN PHOTOS_CONNECTIONS_ISSUER MCP_BEARER_TOKEN PHOTOS_TRUSTED_ACCOUNT_HEADER; do
    printf '%s\n' "$out" | grep -q "^$forbidden=" && bad "$label: $forbidden reached the server" || ok "$label: $forbidden does not reach the server"
  done
  printf '%s\n' "$out" | grep -qE 'planted|example\.invalid' && bad "$label: a planted ambient value leaked" || ok "$label: no planted ambient value leaked"
  for d in "$H/.local/state/google-photos-mcp" "$H/.local/state/google-photos-mcp/session" "$H/.local/state/google-photos-mcp/state"; do
    is "$label: $(basename "$d") is mode 700" "$(mode_of "$d")" "700"
  done
done

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
