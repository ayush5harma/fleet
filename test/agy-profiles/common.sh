#!/usr/bin/env bash
# Shared world for the agy-profiles suite: a scratch HOME with a real-looking
# ~/.gemini, a stub agy and a stub security, and an accounts.json. Nothing here
# touches the owner's home, keychain or agy. Sourced by the test files.
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AP="$REPO/scripts/agy-profile.sh"
export AP
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }
done_() { printf '%d passed, %d failed\n' "$pass" "$fail"; [ "$fail" -eq 0 ]; }

export HOME="$W/home"
export FLEET_CONFIG_DIR="$W/config" FLEET_STATE_DIR="$W/state"
export AGY_PROFILE_AGY="$W/bin/agy" AGY_PROFILE_SECURITY="$W/bin/security"
export STUB_LOG="$W/stub.log" STUB_DIR="$W"
touch "$STUB_LOG"
unset AGY_PROFILE AGY_PROFILE_REAL_HOME AGY_PROFILE_IDENTITY_TTL FLEET_NOW

G="$HOME/.gemini"
mkdir -p "$G/config/rules" "$G/antigravity-cli/brain" "$HOME/.ssh" "$HOME/.config" "$HOME/.local/bin" "$W/bin" "$W/hive/workflows" "$FLEET_CONFIG_DIR"
for f in config/mcp_config.json config/skills.json config/hooks.json antigravity-cli/settings.json config/rules/a.md; do echo '{}' > "$G/$f"; done
ln -s "$W/hive/workflows" "$G/config/workflows"
# Per-login state the profile must NOT share.
echo id > "$G/antigravity-cli/installation_id"; echo h > "$G/antigravity-cli/history.jsonl"; echo '{}' > "$G/config/config.json"
echo '[user]' > "$HOME/.gitconfig"
echo 'export FROM_REAL_ZSHENV=1' > "$HOME/.zshenv"

# The stub agy records HOME, the account and its arguments. `models` writes a
# CLI log the way agy 1.5.20 does (one identity line in glog format, measured
# 2026-11-30), with a decoy second address on another line that must never be
# picked up. Switches for the identity tests: STUB_EMAIL2 adds a second genuine
# line, STUB_NOPREFIX writes the phrase mid-line only (as a tool's output would
# carry it), STUB_MOVE_FROM moves an old file into the log folder under a new
# name (new name, old birth time), STUB_LINK makes the new log a symlink.
cat > "$W/bin/agy" <<'STUB'
#!/bin/sh
echo "HOME=$HOME PROFILE=${AGY_PROFILE:-} REAL=${AGY_PROFILE_REAL_HOME:-} ARGS=$*" >> "$STUB_LOG"
[ -e "$STUB_DIR/agy-hang" ] && exec sleep 30
if [ "${1:-}" = models ] && { [ -n "${STUB_EMAIL:-}" ] || [ -n "${STUB_MOVE_FROM:-}" ]; }; then
  n=$(cat "$STUB_DIR/seq" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$STUB_DIR/seq"
  d="$HOME/.gemini/antigravity-cli/log"; mkdir -p "$d"
  f=$(printf '%s/cli-20261130_%06d.log' "$d" "$n")
  line() { printf 'I1130 18:57:22.537831       1 %s\n' "$1"; }
  if [ -n "${STUB_MOVE_FROM:-}" ]; then
    mv "$STUB_MOVE_FROM" "$f"
  elif [ -n "${STUB_NOPREFIX:-}" ]; then
    { line "keyring.go:64] keyringAuth: loaded token"
      line "tool.go:9] fetched page: OAuth: authenticated successfully as $STUB_EMAIL"; } > "$f"
  else
    target="$f"; [ -n "${STUB_LINK:-}" ] && target="$STUB_DIR/elsewhere.log"
    { line "keyring.go:64] keyringAuth: loaded token"
      line "server_oauth.go:221] applyAuthResult: email=decoy@elsewhere.test, authMethod=consumer"
      line "server_oauth.go:226] OAuth: authenticated successfully as $STUB_EMAIL"
      [ -n "${STUB_EMAIL2:-}" ] && line "server_oauth.go:226] OAuth: authenticated successfully as $STUB_EMAIL2"
      line "other.go:1] sent to other@example.test"; } > "$target"
    [ -n "${STUB_LINK:-}" ] && ln -s "$target" "$f"
  fi
fi
exit 0
STUB
# The stub security succeeds for the keychain item only while the flag exists.
cat > "$W/bin/security" <<'STUB'
#!/bin/sh
echo "security $*" >> "$STUB_LOG"
[ -e "$STUB_DIR/keychain-slow" ] && exit 124
[ -e "$STUB_DIR/keychain-hang" ] && exec sleep 30
[ -e "$STUB_DIR/keychain-signed-in" ] && exit 0
exit 44
STUB
chmod +x "$W/bin/agy" "$W/bin/security"

cat > "$FLEET_CONFIG_DIR/accounts.json" <<JSON
{"claude": [], "codex": [],
 "agy": [
  {"name": "primary", "home": null, "alias": "agy-primary", "automatic": false, "expect": null},
  {"name": "secondary", "home": "~/.agy-profiles/secondary", "alias": "agy-secondary", "automatic": true, "expect": null},
  {"name": "tertiary", "home": "~/.agy-profiles/tertiary", "alias": "agy-tertiary", "automatic": true, "expect": "Expected.Person@Example.test"},
  {"name": "manual", "home": "~/.agy-profiles/manual", "alias": "agy-manual", "automatic": false, "expect": null},
  {"name": "cloudy", "home": "~/Library/CloudStorage/GoogleDrive-x@example.test/My Drive/prof", "alias": "agy-cloudy", "automatic": true, "expect": null},
  {"name": "viadrive", "home": "~/viadrive/prof", "alias": "agy-viadrive", "automatic": true, "expect": null}
 ]}
JSON
# viadrive is an innocent-looking path that resolves into a fake Drive.
mkdir -p "$W/Library/CloudStorage/GoogleDrive-y@example.test/My Drive"
ln -s "$W/Library/CloudStorage/GoogleDrive-y@example.test/My Drive" "$HOME/viadrive"

P() { printf '%s/.agy-profiles/%s' "$HOME" "$1"; }
# sign a profile in: a fake token file. The content is a canary: no output of
# agy-profile may ever contain it.
signin() { mkdir -p "$(P "$1")/.gemini/antigravity-cli"; printf 'CANARY-TOKEN-DO-NOT-PRINT' > "$(P "$1")/.gemini/antigravity-cli/antigravity-oauth-token"; }
calls() { awk '/^HOME=/ { n++ } END { print n + 0 }' "$STUB_LOG"; }
