#!/usr/bin/env bash
#
# agy-profile: init, run, signed-in, list. A stub agy and stub security in a
# scratch HOME; nothing touches the owner's agy, keychain or home.
#
#   bash test/agy-profiles/profile.sh
set -u
# shellcheck source=common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

S="$(P secondary)"
"$AP" init secondary >/dev/null 2>&1; is "init exits 0" "$?" "0"
is "the profile folder is 0700" "$(/usr/bin/stat -f %Lp "$S")" "700"
for rel in config/mcp_config.json config/skills.json config/hooks.json config/rules config/workflows antigravity-cli/settings.json; do
  is "shared: $rel links to the real one" "$(readlink "$S/.gemini/$rel")" "$G/$rel"
done
for rel in .gitconfig .ssh .config .local/bin; do
  is "dotfile $rel links to the real one" "$(readlink "$S/$rel")" "$HOME/$rel"
done
for rel in antigravity-cli/installation_id antigravity-cli/history.jsonl antigravity-cli/brain antigravity-cli/jetski_state.pbtxt antigravity-cli/antigravity-oauth-token config/config.json config/projects; do
  [ ! -e "$S/.gemini/$rel" ] && [ ! -L "$S/.gemini/$rel" ] && ok "per-login $rel is not shared" || bad "per-login $rel is not shared"
done
[ -f "$S/.zshenv" ] && ok ".zshenv is written" || bad ".zshenv is written"
has ".zshenv says it is unverified" "$(cat "$S/.zshenv")" "UNVERIFIED"
if command -v zsh >/dev/null 2>&1; then
  seen="$(env HOME="$S" zsh -c 'printf "%s|%s" "$HOME" "${FROM_REAL_ZSHENV:-}"' 2>&1)"
  is "a zsh started with the profile HOME sees the real HOME and the real .zshenv" "$seen" "$HOME|1"
else
  ok "zsh not installed here: .zshenv semantics skipped"
fi
is "primary needs no profile folder" "$("$AP" init primary 2>&1)" "agy-profile: primary uses the real home; nothing to prepare"
[ ! -e "$HOME/.agy-profiles/primary" ] && ok "no folder was made for primary" || bad "no folder was made for primary"

snap() { find "$S" -print0 | xargs -0 /usr/bin/stat -f '%N %i %m %Sp %Y' | sort; }
before="$(snap)"; sleep 1
"$AP" init secondary >/dev/null 2>&1; is "a second init exits 0" "$?" "0"
is "a second init changes nothing (paths, inodes, mtimes, modes, link targets)" "$(snap)" "$before"
is "a quiet init prints nothing" "$("$AP" init secondary --quiet 2>&1)" ""

# A real file where a link belongs (agy rewrote settings.json by rename) is the
# profile's own: left alone, reported, never deleted.
rm "$S/.gemini/antigravity-cli/settings.json"; echo '{"own": true}' > "$S/.gemini/antigravity-cli/settings.json"
err="$("$AP" init secondary 2>&1 >/dev/null)"; is "a diverged file does not fail init" "$?" "0"
has "the divergence is reported" "$err" "settings.json"
is "the profile's own file is kept" "$(cat "$S/.gemini/antigravity-cli/settings.json")" '{"own": true}'
rm "$S/.gemini/antigravity-cli/settings.json"; "$AP" init secondary --quiet
is "once the file is gone the link comes back" "$(readlink "$S/.gemini/antigravity-cli/settings.json")" "$G/antigravity-cli/settings.json"
# A wrong link and an empty directory agy made first are both replaced.
rm "$S/.gemini/config/hooks.json"; ln -s /nonexistent "$S/.gemini/config/hooks.json"
rm "$S/.gemini/config/rules"; mkdir "$S/.gemini/config/rules"
"$AP" init secondary --quiet
is "a link to the wrong place is replaced" "$(readlink "$S/.gemini/config/hooks.json")" "$G/config/hooks.json"
is "an empty directory is replaced by the link" "$(readlink "$S/.gemini/config/rules")" "$G/config/rules"

# Drive and iCloud: refused, and nothing is created.
"$AP" init cloudy >/dev/null 2>&1; is "a profile under a fake Drive path is refused" "$?" "1"
[ ! -e "$HOME/Library/CloudStorage" ] && ok "nothing was created there" || bad "nothing was created there"
"$AP" init viadrive >/dev/null 2>&1; is "a profile that RESOLVES into a Drive folder is refused" "$?" "1"
[ ! -e "$W/Library/CloudStorage/GoogleDrive-y@example.test/My Drive/prof" ] && ok "nothing was created behind the link" || bad "nothing was created behind the link"
"$AP" init x --home "$HOME/Library/Mobile Documents/com~apple~CloudDocs/p" >/dev/null 2>&1; is "an iCloud path is refused" "$?" "1"
"$AP" init nosuch >/dev/null 2>&1; is "an undeclared account is a usage error" "$?" "2"
"$AP" init 'Bad Name' >/dev/null 2>&1; is "a bad name is a usage error" "$?" "2"
# shellcheck disable=SC2088  # the tilde is the point: init expands it
"$AP" init adhoc --home '~/.agy-profiles/adhoc' --quiet; is "init --home needs no declaration" "$?" "0"
[ -d "$HOME/.agy-profiles/adhoc/.gemini" ] && ok "--home expands ~ to the real home" || bad "--home expands ~ to the real home"

# signed-in
"$AP" signed-in secondary; is "a profile without a token file is signed out" "$?" "1"
signin secondary; "$AP" signed-in secondary; is "a profile with a token file is signed in" "$?" "0"
rm "$STUB_DIR/keychain-signed-in" 2>/dev/null; "$AP" signed-in primary; is "primary is signed out without its keychain item" "$?" "1"
touch "$STUB_DIR/keychain-signed-in"; "$AP" signed-in primary; is "primary is signed in with its keychain item" "$?" "0"
has "the keychain probe asks for attributes only" "$(grep '^security' "$STUB_LOG" | tail -1)" "find-generic-password -s gemini -a antigravity"
lacks "the keychain probe never asks for the secret" "$(grep '^security' "$STUB_LOG")" " -w"
lacks "the keychain probe never asks for the secret (-g)" "$(grep '^security' "$STUB_LOG")" " -g"
"$AP" signed-in nosuch; is "an undeclared account is not signed in" "$?" "1"

# run
: > "$STUB_LOG"
"$AP" run secondary -- --version 2>/dev/null; is "run exits with agy's status" "$?" "0"
is "run gives agy the profile HOME and the account name" "$(grep ^HOME= "$STUB_LOG")" "HOME=$S PROFILE=secondary REAL=$HOME ARGS=--version"
: > "$STUB_LOG"
"$AP" run primary -- -c 2>/dev/null
is "run leaves the real HOME for primary" "$(grep ^HOME= "$STUB_LOG")" "HOME=$HOME PROFILE=primary REAL=$HOME ARGS=-c"
rm -rf "$(P tertiary)"
: > "$STUB_LOG"; "$AP" run tertiary -- --version 2>/dev/null
[ -L "$(P tertiary)/.gemini/config/mcp_config.json" ] && ok "run prepares the profile first" || bad "run prepares the profile first"
warn="$("$AP" run tertiary -- --version 2>&1 >/dev/null)"
has "run says when the account is signed out" "$warn" "is not signed in"
lacks "... and no longer tells the owner to cancel a keychain dialog" "$warn" "Keychain"
: > "$STUB_LOG"
"$AP" run tertiary -- -p "hello" >/dev/null 2>&1; is "print mode on a signed-out profile is refused" "$?" "3"
is "and agy was never started" "$(calls)" "0"
"$AP" run tertiary -- --print=x >/dev/null 2>&1; is "--print=x too" "$?" "3"
"$AP" run nosuch -- x >/dev/null 2>&1; is "run of an undeclared account is a usage error" "$?" "2"
: > "$STUB_LOG"; "$AP" run secondary -- -p hi >/dev/null 2>&1
is "print mode on a signed-in profile starts agy" "$(calls)" "1"

# list
signin secondary
js="$("$AP" list --json)"
is "list --json parses" "$(printf '%s' "$js" | jq -r '.agy | length')" "6"
is "list --json: primary is not automatic" "$(printf '%s' "$js" | jq -r '.agy[] | select(.name=="primary") | .automatic')" "false"
is "list --json: primary has the real home" "$(printf '%s' "$js" | jq -r '.agy[] | select(.name=="primary") | .home')" "null"
is "list --json: secondary is signed in" "$(printf '%s' "$js" | jq -r '.agy[] | select(.name=="secondary") | .signed_in')" "true"
is "list --json: manual is signed out" "$(printf '%s' "$js" | jq -r '.agy[] | select(.name=="manual") | .signed_in')" "false"
is "list --json: tertiary declares an expectation" "$(printf '%s' "$js" | jq -r '.agy[] | select(.name=="tertiary") | .expect_declared')" "true"
is "list --json: the alias" "$(printf '%s' "$js" | jq -r '.agy[] | select(.name=="secondary") | .alias')" "agy-secondary"
is "list --json: home is expanded" "$(printf '%s' "$js" | jq -r '.agy[] | select(.name=="secondary") | .home')" "$S"
has "list prints a line per account" "$("$AP" list)" "agy-secondary"
lacks "no output ever carries the token" "$js$("$AP" list)$("$AP" init secondary 2>&1)" "CANARY-TOKEN"
"$AP" bogus >/dev/null 2>&1; is "an unknown command is a usage error" "$?" "2"

done_
