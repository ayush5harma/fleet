#!/usr/bin/env bash
#
# agy-session --account, agy-session-run under AGY_PROFILE, and the status
# line's quota bridge. Stub tmux, agy and agy-profile on a scratch PATH.
#
#   bash test/agy-profiles/session.sh
set -u
# shellcheck source=common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

B="$W/stubs"; mkdir -p "$B"
for t in tmux agy agy-profile; do
  printf '#!/bin/sh\necho "%s $*" >> "$STUB_LOG"\n' "$t" > "$B/$t"; chmod +x "$B/$t"
done
export PATH="$B:$PATH" SC_ANTIGRAVITY_CLI=1 SC_PATHS_ENV="$W/absent.env"
D="$W/work"; mkdir -p "$D"
S="$REPO/scripts/agy-session.sh"; R="$REPO/scripts/agy-session-run.sh"

: > "$STUB_LOG"; "$S" "$D" >/dev/null 2>&1
has "agy-session without --account is the session it always was" "$(cat "$STUB_LOG")" "tmux new-session -A -s agy -c $D $REPO/scripts/agy-session-run.sh $D"
lacks "... with no profile variable" "$(cat "$STUB_LOG")" "AGY_PROFILE"
: > "$STUB_LOG"; "$S" --account secondary "$D" >/dev/null 2>&1
has "--account uses its own tmux session" "$(cat "$STUB_LOG")" "-s agy-secondary -c $D env AGY_PROFILE=secondary $REPO/scripts/agy-session-run.sh $D"
"$S" --account >/dev/null 2>&1; is "--account needs a name" "$?" "2"
"$S" --account 'Bad Name' "$D" >/dev/null 2>&1; is "a bad account name is refused" "$?" "2"
"$S" --account '../x' "$D" >/dev/null 2>&1; is "a path as an account name is refused" "$?" "2"
is "--help names --account" "$("$S" --help | grep -c -- --account)" "2"

: > "$STUB_LOG"; "$R" "$D" -c >/dev/null 2>&1
is "the runner without AGY_PROFILE runs plain agy" "$(cat "$STUB_LOG")" "agy -c"
: > "$STUB_LOG"; AGY_PROFILE=secondary "$R" "$D" -c >/dev/null 2>&1
is "the runner with AGY_PROFILE runs agy through agy-profile" "$(cat "$STUB_LOG")" "agy-profile run secondary -- -c"

# The status line. The usage bridge is the meter's quota cache writer: it must
# see the real login's payloads and never a profile's.
cat > "$W/usage" <<'U'
#!/bin/sh
echo called >> "$STUB_DIR/usage-called"
echo "USAGE-LINE"
U
chmod +x "$W/usage"
sl() { printf '{}' | AGY_USAGE_STATUSLINE="$W/usage" "$@" "$REPO/scripts/agy-statusline.sh" 2>&1; }
rm -f "$W/usage-called"; out="$(sl env)"
has "the status line asks the quota bridge when no profile is named" "$out" "USAGE-LINE"
rm -f "$W/usage-called"; out="$(sl env AGY_PROFILE=primary)"
has "... and for the primary" "$out" "USAGE-LINE"
rm -f "$W/usage-called"; out="$(sl env AGY_PROFILE=secondary AGY_PROFILE_REAL_HOME="$HOME")"
[ ! -e "$W/usage-called" ] && ok "a profile's payload never reaches the quota bridge" || bad "a profile's payload never reaches the quota bridge"
lacks "... and its line is not the bridge's" "$out" "USAGE-LINE"
mkdir -p "$W/realhome/.local/bin"; cp "$W/usage" "$W/realhome/.local/bin/agy-usage-statusline"
out="$(printf '{}' | env -u AGY_USAGE_STATUSLINE HOME="$W/profilehome" AGY_PROFILE=primary AGY_PROFILE_REAL_HOME="$W/realhome" "$REPO/scripts/agy-statusline.sh" 2>&1)"
has "the primary finds the bridge in the real home when HOME is not it" "$out" "USAGE-LINE"

done_
