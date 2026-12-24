#!/usr/bin/env bash
# What checks/mcp-registry.nix says about the fields `fleet profile`, the secret
# launcher and single sign-in rely on (2026-11-30): a malformed entry is a line of
# evaluation output, a sound one is silence. Pure evaluation, no build.
set -u
# shellcheck source=../host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../host-registry/lib.sh"

# run-all.sh narrows PATH to the tools a login shell here has; nix lives in its own profile.
PATH="$PATH:/nix/var/nix/profiles/default/bin"
command -v nix >/dev/null 2>&1 || { echo "SKIP  nix is not installed here"; echo "all passed"; exit 77; }
LIB="$(nixpkgs_lib)" || exit 1
# The declared hosts, from the registry: the real mcp-registry.json is held to
# them, so a name spelled here would drift from hosts/registry.nix.
. "$W/test/lib/hosts.sh" || { echo "SKIP  the host registry cannot be read here"; echo "all passed"; exit 77; }
HOSTS="[ $(printf '"%s" ' $REG_HOSTS)]"
problems() {
  nix eval --raw --impure --expr "
    let lib = import (/. + \"$LIB\"); in lib.concatStringsSep \"\n\"
      (import (/. + \"$W/checks/mcp-registry.nix\") {
        inherit lib; registryFile = /. + \"$1\"; hostNames = $HOSTS; })" 2>&1
}
fixture() { printf '%s\n' "$2" > "$T/$1.json"; printf '%s' "$T/$1.json"; }
SIG='"signals":{"keywords":["k"],"patterns":[],"repos":[]}'
ONE() { printf '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"p",%s %s}]}' "$SIG" "${1:-}"; }

echo "== the committed registry"
out=$(problems "$W/mcp-registry.json")
if [ -z "$out" ]; then pass "mcp-registry.json has no problems"; else fail "mcp-registry.json: $out"; fi
out=$(problems "$(fixture sound "$(ONE '')")"); if [ -z "$out" ]; then pass "a minimal sound entry has none"; else fail "sound entry: $out"; fi

echo "== purpose"
out=$(problems "$(fixture nopurpose '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x",'"$SIG"'}]}')")
expect "a missing purpose is named" "$out" 'servers[0] (a): `purpose` must be a non-empty one-line string'
out=$(problems "$(fixture multiline '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"two\nlines",'"$SIG"'}]}')")
expect "a purpose that spans lines is named" "$out" '`purpose` must be a non-empty one-line string'

echo "== signals"
out=$(problems "$(fixture nosignals '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"p"}]}')")
expect "missing signals" "$out" 'servers[0] (a): `signals` must be an object with `keywords`, `patterns` and `repos` lists'
out=$(problems "$(fixture badtypes '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":"jira","patterns":[1],"repos":[]}}]}')")
expect "keywords must be a list" "$out" '`signals.keywords` must be a list of strings'
expect "patterns must be strings" "$out" '`signals.patterns` must be a list of strings'
out=$(problems "$(fixture stray '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":["k"],"patterns":[],"repos":[],"keyword":["typo"]}}]}')")
expect "an unknown signals key (a typo) is named" "$out" '`signals` has unknown keys: keyword'
out=$(problems "$(fixture regexkw '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":["PROJ42X-\\d+","(jira|wiki)"],"patterns":[],"repos":[]}}]}')")
expect "a keyword that is really a regular expression is named" "$out" '`signals.keywords` must be plain words'
out=$(problems "$(fixture emptypat '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":[],"patterns":[""],"repos":["x"]}}]}')")
expect "an empty pattern, which matches everything, is named" "$out" 'must not hold an empty string'
out=$(problems "$(fixture empty '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":[],"patterns":[],"repos":[]}}]}')")
expect "a server nothing could ever choose is named" "$out" '`signals` is empty'
out=$(problems "$(fixture plain '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":["context7","up-to-date","pull request","a11y"],"patterns":["\\bX-\\d+\\b"],"repos":["(?:^|/)obs(?:/|$)"]}}]}')")
if [ -z "$out" ]; then pass "plain words, hyphens, spaces, and real expressions in patterns and repos are accepted"; else fail "plain/regex mix: $out"; fi

echo "== secrets"
out=$(problems "$(fixture token "$(ONE ',"token":"ghp_x"')")")
expect "a token key in the registry is refused" "$out" '`token` must not be in the registry'
out=$(problems "$(fixture profile "$(ONE ',"secret_profile":"gitlab"')")")
expect "an unknown secret profile is named, with the known ones" "$out" '`secret_profile` must be one of: github, prometheus'
out=$(problems "$(fixture knownprofile "$(ONE ',"secret_profile":"github"')")")
refuse "a known secret profile is accepted" "$out" 'secret_profile'
out=$(problems "$(fixture bearer '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"bearer","url":"u","purpose":"p",'"$SIG"'}]}')")
expect "a bearer server must name its launcher entry" "$out" 'kind "bearer" needs a `proxy`'
out=$(problems "$(fixture bearerok '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"bearer","url":"u","purpose":"p",'"$SIG"',"proxy":{"command":"c","args":[]}}]}')")
if [ -z "$out" ]; then pass "a bearer server with a proxy is accepted"; else fail "bearer with proxy: $out"; fi

echo "== headless"
out=$(problems "$(fixture headlessstr "$(ONE ',"headless":"true"')")")
expect "headless must be a boolean, so the string \"true\" is refused" "$out" '`headless` must be a boolean'
out=$(problems "$(fixture headlessok "$(ONE ',"headless":true')")")
if [ -z "$out" ]; then pass "headless true is accepted"; else fail "headless true: $out"; fi
out=$(problems "$(fixture headlessfalse "$(ONE ',"headless":false')")")
if [ -z "$out" ]; then pass "headless false is accepted"; else fail "headless false: $out"; fi
out=$(problems "$(fixture headlessnum "$(ONE ',"headless":1')")")
expect "a number is not a boolean either" "$out" '`headless` must be a boolean'

echo "== oauth"
out=$(problems "$(fixture oastdio "$(ONE ',"oauth":{"scopes":"a:read"}')")")
expect "oauth needs a native remote server" "$out" '`oauth` needs kind "remote"'
REMOTE() { printf '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"remote","url":"u","purpose":"p",%s%s}]}' "$SIG" "$1"; }
for bad_oauth in '"a:read"' '{}' '{"scopes":""}' '{"scopes":["a:read"]}' '{"scopes":"a:read","clientSecret":"x"}'; do
  out=$(problems "$(fixture oabad "$(REMOTE ",\"oauth\":$bad_oauth")")")
  expect "oauth refuses $bad_oauth" "$out" '`oauth` must be an object holding only `scopes`'
done
out=$(problems "$(fixture oaclaude "$(REMOTE ',"oauth":{"scopes":"a:read"},"claude":{"command":"c","args":[]}')")")
expect "oauth is refused beside an entry that never signs in natively" "$out" '`oauth` needs kind "remote"'
out=$(problems "$(fixture oaok "$(REMOTE ',"oauth":{"scopes":"a:read b:read"}')")")
if [ -z "$out" ]; then pass "pinned scopes on a remote server have no problems"; else fail "pinned scopes: $out"; fi

echo "== single_sign_in"
out=$(problems "$(fixture ssibool "$(ONE ',"single_sign_in":"yes"')")")
expect "single_sign_in must be a boolean" "$out" '`single_sign_in` must be a boolean'
out=$(problems "$(fixture ssistdio "$(ONE ',"single_sign_in":true')")")
expect "single_sign_in needs a remote server with a url" "$out" '`single_sign_in` needs kind "remote" and a `url`'
out=$(problems "$(fixture ssiok '{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"remote","url":"u","purpose":"p",'"$SIG"',"single_sign_in":true}]}')")
if [ -z "$out" ]; then pass "a flagged remote server with a url is accepted"; else fail "flagged remote: $out"; fi

echo "== deny_tools"
out=$(problems "$(fixture denystr "$(ONE ',"deny_tools":"photos_delete"')")")
expect "deny_tools must be a list of strings, so a bare string is refused" "$out" '`deny_tools` must be a list of non-empty strings'
out=$(problems "$(fixture denyempty "$(ONE ',"deny_tools":[""]')")")
expect "an empty tool name would deny nothing and is refused" "$out" '`deny_tools` must be a list of non-empty strings'
out=$(problems "$(fixture denyok "$(ONE ',"deny_tools":["photos_delete"]')")")
if [ -z "$out" ]; then pass "a list of tool names is accepted"; else fail "deny_tools list: $out"; fi

echo "== links"
out=$(problems "$(fixture linksstr "$(ONE ',"links":"true"')")")
expect "links must be a boolean, so the string \"true\" is refused" "$out" '`links` must be a boolean'
out=$(problems "$(fixture linksok "$(ONE ',"links":true')")")
if [ -z "$out" ]; then pass "links true is accepted"; else fail "links true: $out"; fi

echo "== agent"
AGENT='"name":"reader","description":"d","prompt":"p"'
out=$(problems "$(fixture agentok "$(ONE ",\"agent\":{$AGENT,\"tools\":[\"Read\"],\"model\":\"sonnet\"}")")")
if [ -z "$out" ]; then pass "an agent with a name, a description and a prompt is accepted"; else fail "agent: $out"; fi
out=$(problems "$(fixture agentstr "$(ONE ',"agent":"reader"')")")
expect "an agent must be an object" "$out" '`agent` must be an object with `name`, `description` and `prompt`'
out=$(problems "$(fixture agentname "$(ONE ',"agent":{"name":"Page Reader","description":"d","prompt":"p"}')")")
expect "its name is the subagent's, so it must be a label" "$out" '`agent.name` must be a label'
out=$(problems "$(fixture agentempty "$(ONE ',"agent":{"name":"reader","description":"d","prompt":""}')")")
expect "an empty prompt is named" "$out" '`agent.description` and `agent.prompt` must be non-empty strings'
out=$(problems "$(fixture agenttools "$(ONE ",\"agent\":{$AGENT,\"tools\":\"Read\"}")")")
expect "tools must be a list of names" "$out" '`agent.tools` must be a list of non-empty strings'
out=$(problems "$(fixture agentstray "$(ONE ",\"agent\":{$AGENT,\"mcpServers\":[]}")")")
expect "an unknown agent key is named: the server is carried by the command, not written here" "$out" '`agent` has unknown keys: mcpServers'
TWO='{"policy":{"approval":"approve"},"servers":[{"id":"a","kind":"stdio","command":"x","purpose":"p",'"$SIG"',"agent":{'"$AGENT"'}},{"id":"b","kind":"stdio","command":"x","purpose":"p",'"$SIG"',"agent":{'"$AGENT"'}}]}'
out=$(problems "$(fixture agentdupe "$TWO")")
expect "two servers cannot name the same subagent" "$out" 'duplicate agent names: reader'

finish
