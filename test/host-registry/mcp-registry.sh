#!/usr/bin/env bash
# checks/mcp-registry.nix, the schema `nix flake check` enforces on
# mcp-registry.json (review F6): the committed registry is clean, and each
# kind of defect is named on its own line. Pure evaluation, no build.
set -u
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
registry_names

LIB="$(nixpkgs_lib)" || exit 1
# The committed registry is validated against the declared hosts; the defect
# fixtures are validated against invented ones, so they do not depend on them.
REAL_HOSTS="[ $(printf '"%s" ' $REG_HOSTS)]"
HOSTS='[ "testhost" "workhost" ]'
# problems <json-file>: the validator's problems, one per line.
problems() {
  nix eval --raw --impure --expr "
    let lib = import (/. + \"$LIB\"); in lib.concatStringsSep \"\n\"
      (import (/. + \"$W/checks/mcp-registry.nix\") {
        inherit lib; registryFile = /. + \"$1\"; hostNames = $HOSTS; hostRoles = ${ROLES:-{ \}}; })" 2>&1
}
fixture() { printf '%s\n' "$2" > "$T/$1.json"; printf '%s' "$T/$1.json"; }

echo "== the committed registry"
# With the declared hosts' roles, as the flake's own check passes them: a gate
# whose label no host carries is a problem here too, not only in nix-check.
REAL_ROLES="$(nix eval --impure --expr "builtins.mapAttrs (_: h: h.role) (import (/. + \"$W/hosts/registry.nix\"))" 2>/dev/null)"
case "$REAL_ROLES" in "{ "*) pass "the declared hosts' roles are read" ;; *) fail "the declared hosts' roles could not be read"; REAL_ROLES='{ }' ;; esac
out=$(HOSTS="$REAL_HOSTS" ROLES="$REAL_ROLES" problems "$W/mcp-registry.json")
if [ -z "$out" ]; then pass "mcp-registry.json has no problems"; else fail "mcp-registry.json: $out"; fi
# The shared file gates no server by role (the personal role's servers are its
# own layer since 2026-12-03), so it has no problems on a tree whose hosts
# carry none of the shipped labels. Before that it named `personal` three times
# and such a tree failed its checks on servers it never asked for.
is_empty() { if [ -z "$2" ]; then pass "$1"; else fail "$1: $2"; fi; }
is_empty "the shared file gates no server by role or host" "$(jq -r '.servers[] | select(has("role") or has("host")) | .id' "$W/mcp-registry.json")"
is_empty "... so a tree whose only host has a label of its own has no problems with it" \
  "$(HOSTS='[ "lab1" ]' ROLES='{ lab1 = "lab"; }' problems "$W/mcp-registry.json")"
# A gate is still judged against the declared roles when a file has one.
a_role=$(nix eval --raw --impure --expr "(builtins.head (builtins.attrValues (import (/. + \"$W/hosts/registry.nix\")))).role" 2>/dev/null)
f=$(fixture gated "$(jq --arg r "$a_role" '.servers[0].role = $r' "$W/mcp-registry.json")")
is_empty "a gate naming a declared host's role has no problems" "$(HOSTS="$REAL_HOSTS" ROLES="$REAL_ROLES" problems "$f")"
f=$(fixture misspelt "$(jq --arg r "${a_role}x" '.servers[0].role = $r' "$W/mcp-registry.json")")
out=$(HOSTS="$REAL_HOSTS" ROLES="$REAL_ROLES" problems "$f")
expect "... and one misspelt is named, judged against those roles" "$out" 'is not the role of any host in hosts/registry.nix'

echo "== a file that is not JSON fails evaluation"
f=$(fixture broken '{ "servers": [')
if out=$(problems "$f"); then fail "unparseable JSON was accepted: $out"; else pass "unparseable JSON fails"; fi

echo "== top-level shape"
out=$(problems "$(fixture notlist '{"policy":{"approval":"approve"},"servers":{}}')")
expect "servers must be a list" "$out" '`servers` must be a list'
out=$(problems "$(fixture nopolicy '{"servers":[]}')")
expect "policy.approval is required" "$out" '`policy.approval` must be a string'
out=$(problems "$(fixture toplist '[]')")
expect "the top level must be an object" "$out" 'the top level must be an object'

echo "== per-server fields"
out=$(problems "$(fixture fields '{"policy":{"approval":"approve"},"servers":[
  {"kind":"stdio","command":"x"},
  {"id":"a","kind":"sse","url":"u"},
  {"id":"b","kind":"stdio"},
  {"id":"c","kind":"remote"},
  {"id":"d","kind":"stdio","command":"x","host":"Nowhere"},
  {"id":"e","kind":"stdio","command":"x","names":{"claude":1}},
  "not-an-object",
  {"id":"f","kind":"stdio","command":"x","role":"guest"},
  {"id":"g","kind":"stdio","command":"x","role":"personal"}
]}')")
expect "missing id"             "$out" 'servers[0]: `id` must be a non-empty string'
expect "unknown kind"           "$out" 'servers[1] (a): `kind` must be one of: bearer, remote, stdio'
expect "stdio needs command"    "$out" 'servers[2] (b): kind "stdio" needs a string `command`'
expect "remote needs url"       "$out" 'servers[3] (c): kind "remote" needs a string `url`'
expect "host must be declared"  "$out" 'servers[4] (d): `host` "Nowhere" is not declared in hosts/registry.nix'
expect "names must be strings"  "$out" 'servers[5] (e): `names` must map client names to strings'
expect "a server is an object"  "$out" 'servers[6]: must be an object'
refuse "with no hosts' roles given, a well-formed label is accepted" "$out" 'servers[7] (f): `role`'
refuse "... and so is another"  "$out" 'servers[8] (g): `role`'

echo "== a role gate names a label a host has"
# The roles are the user's own labels (2026-12-03), so the check has no list
# of its own: a gate must name a role some declared host carries, or it is a
# server no Mac will ever get, which is what a misspelt label looks like.
gates='{"policy":{"approval":"approve"},"servers":[
  {"id":"a","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":[],"patterns":[],"repos":[]},"role":"lab"},
  {"id":"b","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":[],"patterns":[],"repos":[]},"role":"guest"},
  {"id":"c","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":[],"patterns":[],"repos":[]},"role":"Lab Mac"},
  {"id":"d","kind":"stdio","command":"x","purpose":"p","signals":{"keywords":[],"patterns":[],"repos":[]},"role":7}
]}'
out=$(ROLES='{ testhost = "lab"; workhost = "work"; }' problems "$(fixture gates "$gates")")
refuse "a label a host carries is accepted, whatever it is" "$out" 'servers[0] (a): `role`'
expect "a label no host carries is refused, with the ones there are" "$out" 'servers[1] (b): `role` "guest" is not the role of any host in hosts/registry.nix (lab, work)'
expect "a role that is not a label is refused"  "$out" 'servers[2] (c): `role` must be a label (lowercase letters, digits and hyphens, starting with a letter)'
expect "a role that is not a string is refused" "$out" 'servers[3] (d): `role` must be a label'
out=$(problems "$(fixture gates "$gates")")
refuse "with no hosts' roles given, only the form is judged" "$out" 'servers[1] (b): `role`'
expect "... and it still is"                    "$out" 'servers[2] (c): `role` must be a label'

echo "== uniqueness, per host, per client"
out=$(problems "$(fixture dupes '{"policy":{"approval":"approve"},"servers":[
  {"id":"x","kind":"stdio","command":"c"},
  {"id":"x","kind":"stdio","command":"c"},
  {"id":"y","kind":"stdio","command":"c","host":"testhost"},
  {"id":"y","kind":"stdio","command":"c","host":"workhost"},
  {"id":"z","kind":"remote","url":"u","names":{"claude":"w"}},
  {"id":"w","kind":"stdio","command":"c"}
]}')")
expect "a duplicate id is named on every host" "$out" 'on testhost, duplicate ids: x'
expect "...including the other host"           "$out" 'on workhost, duplicate ids: x'
refuse "one id per host on different hosts is fine" "$out" 'duplicate ids: x, y'
expect "a names override that collides"        "$out" 'on testhost, duplicate claude names: x, w'
expect "other clients keep the plain id"       "$out" 'on testhost, duplicate codex names: x'
refuse "...so w is not a codex duplicate"      "$out" 'duplicate codex names: x, w'

echo "== uniqueness follows the role gate too"
BY_ROLE='{ testhost = "personal"; workhost = "work"; }'
out=$(ROLES="$BY_ROLE" problems "$(fixture roles '{"policy":{"approval":"approve"},"servers":[
  {"id":"p","kind":"stdio","command":"c","role":"personal"},
  {"id":"p","kind":"stdio","command":"c","role":"work"},
  {"id":"q","kind":"stdio","command":"c","role":"personal"},
  {"id":"q","kind":"stdio","command":"c"}
]}')")
refuse "one id per role is fine"                       "$out" 'duplicate ids: p'
expect "an ungated twin collides on the role's hosts"  "$out" 'on testhost, duplicate ids: q'
refuse "...and not on a host of the other role"        "$out" 'on workhost, duplicate ids'
out=$(problems "$(fixture roles2 '{"policy":{"approval":"approve"},"servers":[
  {"id":"p","kind":"stdio","command":"c","role":"personal"},
  {"id":"p","kind":"stdio","command":"c","role":"work"}
]}')")
expect "a host whose role is not known is judged without the role gate" "$out" 'on testhost, duplicate ids: p'

echo "== an entry that starts the dashboards launcher says which Grafana"
# scripts/mcp-grafana-launcher.sh has no address of its own and stops without
# one, so an entry that forgot it would be a dead server in every client.
out=$(problems "$(fixture launcher '{"policy":{"approval":"approve"},"servers":[
  {"id":"h","kind":"stdio","command":"$grafana_bin"},
  {"id":"i","kind":"stdio","command":"$grafana_bin","env":{"GRAFANA_URL":""}},
  {"id":"j","kind":"stdio","command":"$grafana_bin","env":{"VAULT_ADDR":"https://vault.example.com"}},
  {"id":"k","kind":"stdio","command":"$grafana_bin","env":{"GRAFANA_URL":"https://dash.example.com/"}},
  {"id":"l","kind":"stdio","command":"c"},
  {"id":"m","kind":"stdio","command":"$grafana_bin","env":{"GRAFANA_URL":"$grafana_url"}},
  {"id":"n","kind":"stdio","command":"$grafana_bin","env":{"GRAFANA_URL":7}},
  {"id":"o","kind":"stdio","command":"$grafana_bin","env":"https://dash.example.com/"}
]}')")
expect "no env at all"                    "$out" 'servers[0] (h): command "$grafana_bin" needs `env.GRAFANA_URL`'
expect "an empty address"                 "$out" 'servers[1] (i): command "$grafana_bin" needs `env.GRAFANA_URL`'
expect "an env that names only the Vault" "$out" 'servers[2] (j): command "$grafana_bin" needs `env.GRAFANA_URL`'
refuse "an entry that names it is fine"   "$out" 'servers[3] (k): command'
refuse "another command needs none"       "$out" 'servers[4] (l): command'
expect "a placeholder nobody resolved"    "$out" 'servers[5] (m): command "$grafana_bin" needs `env.GRAFANA_URL`'
expect "an address that is not a string"  "$out" 'servers[6] (n): command "$grafana_bin" needs `env.GRAFANA_URL`'
expect "an env that is not an object"     "$out" 'servers[7] (o): command "$grafana_bin" needs `env.GRAFANA_URL`'

finish
