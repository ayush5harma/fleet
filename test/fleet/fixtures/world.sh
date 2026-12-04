# shellcheck shell=bash
# Sourced by test/fleet/route.sh and rank.sh: a scratch world for the router.
# Every tool is a stub, every location is under $W, and the inventory is built
# the way a real one is, by `fleet inventory collect` over the stubs.
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
FLEET="$REPO/scripts/fleet.py"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export FLEET_STATE_DIR="$W/state" FLEET_CACHE_DIR="$W/cache" FLEET_CONFIG_DIR="$W/config"
export FLEET_PATHS_ENV="$W/paths.env" FLEET_HIVE_DIR="" FLEET_NOW=1800000000
export FLEET_AGY_BIN="$W/bin/agy" FLEET_CLAUDE_BIN="$W/bin/claude" FLEET_CODEX_BIN="$W/bin/codex"
export FLEET_SECURITY_BIN="$W/bin/security"   # the agy sign-in probe: signed in unless $W/signed-out exists
# agy is started only through agy-profile, never for a by-hand account: this stub
# is the agy-profile every collector finds, and the scratch home is the only home
# an agy profile can be under (the owner's own profiles are never reached).
export FLEET_AGY_PROFILE_BIN="$W/bin/agy-profile" HOME="$W/home"
export FLEET_FM_BIN="$W/bin/fm" CODEX_HOME="$W/codex"
unset FLEET_FAKE_QUOTA_ORDER FLEET_FAKE_QUOTA_SHOW FLEET_FAKE_PROFILE FLEET_FAKE_RUN_LIST
mkdir -p "$W/bin" "$W/codex" "$W/config" "$W/state" "$W/cache" "$W/home"
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# What `agy models` prints: a progress line, then <id><TAB><label>.
cat > "$W/agy-models.txt" <<'TXT'
gemini-4-neon-high	Gemini 4 Neon (High)
gemini-4-neon-xhigh	Gemini 4 Neon (XHigh)
gemini-4-neon-medium	Gemini 4 Neon (Medium)
gemini-4-neon-low	Gemini 4 Neon (Low)
gemini-4-carbon-medium	Gemini 4 Carbon (Medium)
gemini-4-carbon-high	Gemini 4 Carbon (High)
gemini-4-carbon-low	Gemini 4 Carbon (Low)
gemini-4-argon-medium	Gemini 4 Argon (Medium)
gemini-4-argon-high	Gemini 4 Argon (High)
gemini-4-argon-low	Gemini 4 Argon (Low)
gemini-4-hydrogen-high	Gemini 4 Hydrogen (High)
gemini-4-hydrogen-low	Gemini 4 Hydrogen (Low)
gemini-pro-orchestrator-neon	Orchestrator (Neon)
gemini-3.8-flash-high	Gemini 3.8 Flash (High)
gemini-3.8-flash-low	Gemini 3.8 Flash (Low)
claude-opus-5-5-high	Claude Opus 5.5 (High)
claude-opus-5-5-low	Claude Opus 5.5 (Low)
claude-sonnet-5-5-high	Claude Sonnet 5.5 (High)
gpt-oss-120b-medium	GPT-OSS 120B (Medium)
TXT
cat > "$W/bin/agy" <<STUB
#!/bin/sh
case "\$1" in
  --version) echo "agy 1.2.99" ;;
  models) printf 'models HOME=%s\n' "\$HOME" >> "$W/agy.calls"
          [ -n "\${STUB_AGY_FAIL:-}" ] && { echo "not signed in" >&2; exit 1; }
          echo "Fetching available models..."; cat "$W/agy-models.txt" ;;
esac
STUB
cat > "$W/bin/security" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$W/security.calls"
[ -e "$W/signed-out" ] && exit 44
exit 0
STUB
# The stub agy-profile. `check NAME --json` answers ok unless $W/check-refuse.NAME
# holds a reason (and, after a colon, the account it is shared with); `run NAME --
# ARGS` starts the stub agy with HOME set to the account's declared home, as the
# real one does. Every call is recorded.
cat > "$W/bin/agy-profile" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$W/agy-profile.calls"
case "\$1" in
  check)
    r=""; [ -s "$W/check-refuse.\$2" ] && r=\$(head -1 "$W/check-refuse.\$2")
    if [ -z "\$r" ]; then printf '{"name":"%s","ok":true,"reason":null,"shared_with":null}\n' "\$2"; exit 0; fi
    case "\$r" in *:*) o="\"\${r#*:}\""; r="\${r%%:*}" ;; *) o=null ;; esac
    printf '{"name":"%s","ok":false,"reason":"%s","shared_with":%s}\n' "\$2" "\$r" "\$o"; exit 1 ;;
  run)
    n="\$2"; shift 2; [ "\${1:-}" = "--" ] && shift
    h=\$(jq -r --arg n "\$n" '[.agy[]? | select(.name == \$n)][0].home // empty' "\$FLEET_CONFIG_DIR/accounts.json")
    case "\$h" in "~/"*) h="\$HOME/\${h#\~/}" ;; esac
    [ -n "\$h" ] && HOME="\$h"; export HOME
    exec "$W/bin/agy" "\$@" ;;
esac
STUB
printf '#!/bin/sh\necho "2.1.999 (Claude Code)"\n' > "$W/bin/claude"
printf '#!/bin/sh\necho "codex-cli 0.9.9"\n' > "$W/bin/codex"
printf '#!/bin/sh\nexit 0\n' > "$W/bin/fm"
chmod +x "$W/bin/"*
# What codex writes to models_cache.json: only `list` models are offered.
cat > "$W/codex/models_cache.json" <<'JSON'
{"fetched_at":"2026-11-30T00:00:00Z","models":[
 {"slug":"gpt-reserve","visibility":"hide","priority":1,"upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"}]},
 {"slug":"gpt-6-luna","display_name":"GPT-6-Luna","visibility":"list","priority":2,"upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"}]},
 {"slug":"gpt-5.6-terra","display_name":"GPT-5.6-Terra","visibility":"list","priority":3,"upgrade":null,"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"},{"effort":"high"}]},
 {"slug":"gpt-old","visibility":"list","priority":4,"upgrade":{"model":"gpt-6-luna","retirement_at":"2026-01-01T00:00:00Z"},"default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"}]}
]}
JSON
cat > "$W/config/accounts.json" <<'JSON'
{"claude": [{"name": "personal", "config_dir": "~/.claude-personal", "alias": "claude-personal", "automatic": true},
            {"name": "extended", "config_dir": "~/.claude", "alias": "claude-extended", "automatic": true}],
 "agy":    [{"name": "primary", "home": null, "automatic": false},
            {"name": "secondary", "home": "~/.agy-profiles/secondary", "automatic": true}],
 "codex":  [{"name": "default", "automatic": true}]}
JSON
# The one automatic profile is signed in (its token file exists); the by-hand primary is
# signed in too (the keychain stub), and must never be the one that is started.
mkdir -p "$W/home/.agy-profiles/secondary/.gemini/antigravity-cli"
: > "$W/home/.agy-profiles/secondary/.gemini/antigravity-cli/antigravity-oauth-token"
python3 "$FLEET" inventory collect >/dev/null 2>&1

# quota <state-of-claude-personal> <state-of-agy-secondary>: the shape
# `fleet quota order` prints, claude personal first. Windows carry nothing, so
# no model share is near a limit.
quota() {
  cat > "$W/quota-order.json" <<JSON
{"role": "x", "delegated": true, "family": null, "accounts": [
 {"tool": "claude", "account": "personal", "automatic": true, "state": "$1", "windows": {}, "families": {}},
 {"tool": "agy", "account": "secondary", "automatic": true, "state": "$2", "windows": {}, "families": {}},
 {"tool": "claude", "account": "extended", "automatic": true, "state": "ahead", "windows": {}, "families": {}},
 {"tool": "codex", "account": "default", "automatic": true, "state": "on-pace", "windows": {}, "families": {}}]}
JSON
  export FLEET_FAKE_QUOTA_ORDER="$W/quota-order.json"
}
# rt <route args...>: OUT is the JSON, RC the status. f <jq filter> reads OUT.
# shellcheck disable=SC2034  # RC is read by the sourcing test
rt() { OUT="$(python3 "$FLEET" route "$@" --json 2>"$W/route.err")"; RC=$?; }
f()  { printf '%s' "$OUT" | jq -r "$1"; }
