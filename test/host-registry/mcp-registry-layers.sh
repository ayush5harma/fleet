#!/usr/bin/env bash
# hosts/common/mcp-registry-layers.nix: the one place a host's extra MCP
# servers (sc.mcp.registryLayers, files only that host's own folders name) are
# folded into the shared mcp-registry.json. Every reader takes the result, so
# what is asserted here is what a client is offered: the shared servers in
# their order, a layer's servers where the layer says, and a refusal -- a
# failed evaluation, so a failed build -- for a layer that cannot be read as
# one, never a registry that quietly lacks it.
#
#   bash test/host-registry/mcp-registry-layers.sh
set -u
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
command -v nix >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { echo "SKIP nix and jq are needed"; echo "all passed"; exit 77; }

LIB="$(nixpkgs_lib)" || exit 1
BASE="$T/base.json"
cat > "$BASE" <<'EOF'
{"policy":{"approval":"approve"},"servers":[
  {"id":"alpha","kind":"stdio","command":"a"},
  {"id":"beta","kind":"stdio","command":"b","env":{"Z":"1","A":"2"}},
  {"id":"gamma","kind":"remote","url":"https://example.com/mcp"}
]}
EOF
layer() { printf '%s\n' "$2" > "$T/$1.json"; printf '%s' "$T/$1.json"; }
# merged LAYER...: the merged registry as JSON, or nix's error text (and a
# non-zero status) when the fold refuses.
merged() {
  local list="" f
  for f in "$@"; do list="$list (/. + \"$f\")"; done
  nix eval --json --impure --expr "
    let lib = import (/. + \"$LIB\"); in
      import (/. + \"$W/hosts/common/mcp-registry-layers.nix\") { inherit lib; }
        (builtins.fromJSON (builtins.readFile (/. + \"$BASE\"))) [ $list ]" 2>&1
}
is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$3', got '$2')"; fi; }
ids() { jq -r '[.servers[].id] | join(" ")' <<<"$1"; }
# refused LABEL NEEDLE LAYER...: the fold fails and its own message names the
# reason. Only nix's final `error:` line is searched: the trace above it quotes
# the source of mcp-registry-layers.nix, every message in it included, so a
# needle looked for in the whole output is found whatever actually went wrong
# (a mutant that dropped one of the checks passed that way).
refused() {
  local label="$1" needle="$2" out; shift 2
  if out=$(merged "$@"); then fail "$label: it was folded ($(ids "$out"))"; return; fi
  expect "$label" "$(grep -E '^[[:space:]]*error: ' <<<"$out" | tail -1)" "$needle"
}

echo "== no layer: the shared registry as it is"
out=$(merged) || { fail "the fold with no layer does not evaluate: $out"; finish; }
is "the same document" "$(jq -S -c . <<<"$out")" "$(jq -S -c . "$BASE")"

echo "== a layer adds servers"
one=$(layer one '{"_comment":["what this layer is"],"servers":[
  {"id":"extra","kind":"stdio","command":"x"},
  {"id":"mid","kind":"stdio","command":"m","after":"alpha"}
]}')
out=$(merged "$one") || fail "a sound layer does not fold: $out"
is 'without "after" a server goes last; with it, right behind the one it names' "$(ids "$out")" "alpha mid beta gamma extra"
is "after is the fold's own word and is not handed on" "$(jq -c '[.servers[] | has("after")] | any' <<<"$out")" "false"
is "the rest of a layer's server is handed on whole" "$(jq -c '.servers[] | select(.id == "mid")' <<<"$out")" '{"command":"m","id":"mid","kind":"stdio"}'
is "the shared servers are untouched" "$(jq -S -c '[.servers[] | select(.id == "alpha" or .id == "beta" or .id == "gamma")]' <<<"$out")" "$(jq -S -c '.servers' "$BASE")"
is "the policy is the shared file's" "$(jq -c '.policy' <<<"$out")" '{"approval":"approve"}'
is "a layer's comment is not part of the registry" "$(jq -c 'has("_comment")' <<<"$out")" "false"

echo "== layers fold in the order they are listed"
two=$(layer two '{"servers":[
  {"id":"late","kind":"stdio","command":"l","after":"mid"},
  {"id":"tail","kind":"stdio","command":"t"}
]}')
out=$(merged "$one" "$two") || fail "two layers do not fold: $out"
is "a later layer may place a server behind an earlier layer's" "$(ids "$out")" "alpha mid late beta gamma extra tail"
chain=$(layer chain '{"servers":[
  {"id":"c1","kind":"stdio","command":"c","after":"beta"},
  {"id":"c2","kind":"stdio","command":"c","after":"c1"},
  {"id":"c3","kind":"stdio","command":"c","after":"beta"}
]}')
out=$(merged "$chain") || fail "a chain does not fold: $out"
is "within a layer, top to bottom: a later server lands directly behind its anchor" "$(ids "$out")" "alpha beta c3 c1 c2 gamma"
empty=$(layer empty '{"servers":[]}')
out=$(merged "$empty") || fail "a layer with no servers does not fold: $out"
is "a layer with no servers changes nothing" "$(ids "$out")" "alpha beta gamma"

echo "== a layer that cannot be read as one fails the evaluation"
# Not JSON is the parser's own error; what this fold adds is which file, as
# error context (a trace line that names the file, which no source line does).
if out=$(merged "$(layer bad1 '{"servers":[')"); then fail "not JSON: it was folded"; else expect "not JSON fails, and the layer is named" "$out" "mcp registry layer bad1.json"; fi
refused "a list at the top"              "must be an object"  "$(layer bad2 '[]')"
refused "no servers key (a typo would otherwise read as an empty layer)" '`servers` must be a list' "$(layer bad3 '{"server":[{"id":"x","kind":"stdio","command":"c"}]}')"
refused "an unknown top-level key"       "unknown key"        "$(layer bad4 '{"servers":[],"policy":{"approval":"deny"}}')"
refused "servers that is not a list"     '`servers` must be a list' "$(layer bad5 '{"servers":{}}')"
refused "a server that is not an object" 'must be an object with an `id`' "$(layer bad6 '{"servers":["extra"]}')"
refused "a server with no id"            'must be an object with an `id`' "$(layer bad7 '{"servers":[{"kind":"stdio","command":"c"}]}')"
refused "an id the shared file has"      "beta is declared twice" "$(layer bad8 '{"servers":[{"id":"beta","kind":"stdio","command":"other"}]}')"
refused "an id the shared file has, even under another gate" "beta is declared twice" "$(layer bad8b '{"servers":[{"id":"beta","kind":"stdio","command":"other","role":"work"}]}')"
refused "an id twice in one layer"       "dup is declared twice" "$(layer bad9 '{"servers":[{"id":"dup","kind":"stdio","command":"c"},{"id":"dup","kind":"stdio","command":"c"}]}')"
refused "an id an earlier layer has"     "extra is declared twice" "$one" "$(layer bad10 '{"servers":[{"id":"extra","kind":"stdio","command":"c"}]}')"
refused 'after naming no server'       '`after` names nosuch' "$(layer bad11 '{"servers":[{"id":"x","kind":"stdio","command":"c","after":"nosuch"}]}')"
refused 'after naming a server further down' '`after` names later' "$(layer bad12 '{"servers":[{"id":"x","kind":"stdio","command":"c","after":"later"},{"id":"later","kind":"stdio","command":"c"}]}')"
refused 'after naming itself'          '`after` names x' "$(layer bad13 '{"servers":[{"id":"x","kind":"stdio","command":"c","after":"x"}]}')"
refused 'after that is not a string'   '`after` must be' "$(layer bad14 '{"servers":[{"id":"x","kind":"stdio","command":"c","after":null}]}')"
if out=$(merged "$T/absent.json"); then fail "a layer file that does not exist was folded"; else pass "a layer file that does not exist fails"; fi
out=$(merged "$(layer named '{"servers":{}}')" 2>&1)
expect "the refusal names the layer's file" "$(grep -E '^[[:space:]]*error: ' <<<"$out" | tail -1)" "named.json"

echo "== a layer adds signals to a server above it"
# The words that attach a shared server differ per owner (a team's ticket keys,
# for the tracker's server), so a layer may add to a server's signals. It only
# adds: a signal the server already has is refused, like an id declared twice.
BASE="$T/sbase.json"
cat > "$BASE" <<'EOF'
{"policy":{"approval":"approve"},"servers":[
  {"id":"alpha","kind":"stdio","command":"a","signals":{"keywords":["one"],"patterns":["p1"],"repos":[]}},
  {"id":"beta","kind":"stdio","command":"b"}
]}
EOF
sig=$(layer sig '{"servers":[{"id":"own","kind":"stdio","command":"o","signals":{"keywords":[],"patterns":[],"repos":[]}}],
  "signals":{"alpha":{"patterns":["p2","p3"],"repos":["r1"]},"own":{"keywords":["mine"]},"beta":{"keywords":["first"]}}}')
out=$(merged "$sig") || fail "a layer with signals does not fold: $out"
sigs() { jq -c --arg id "$2" --arg k "$3" '.servers[] | select(.id == $id) | .signals[$k]' <<<"$1"; }
is "a layer's signals go behind the server's own, in the layer's order" "$(sigs "$out" alpha patterns)" '["p1","p2","p3"]'
is "a kind the layer does not name is untouched" "$(sigs "$out" alpha keywords)" '["one"]'
is "an empty list gains the entry" "$(sigs "$out" alpha repos)" '["r1"]'
# The fold adds and nothing more: whether a server has all three kinds is
# checks/mcp-registry.nix's to say, on the folded result.
is "a server with no signals gains only what the layer names (the fold completes nothing)" "$(jq -c '.servers[] | select(.id == "beta") | .signals' <<<"$out")" '{"keywords":["first"]}'
is "a layer may add to a server it adds itself" "$(sigs "$out" own keywords)" '["mine"]'
is "signals at the top is the fold's own word, not part of the registry" "$(jq -c 'has("signals")' <<<"$out")" "false"
is "nothing else of a server changes" "$(jq -S -c '[.servers[] | select(.id != "own") | del(.signals)]' <<<"$out")" "$(jq -S -c '[.servers[] | del(.signals)]' "$BASE")"
more=$(layer more '{"servers":[],"signals":{"alpha":{"patterns":["p4"]}}}')
out=$(merged "$sig" "$more") || fail "two layers with signals do not fold: $out"
is "a later layer's signals go behind an earlier layer's" "$(sigs "$out" alpha patterns)" '["p1","p2","p3","p4"]'
refused "signals for a server that does not exist" "signals for nosuch: no such server" "$(layer sbad1 '{"servers":[],"signals":{"nosuch":{"keywords":["k"]}}}')"
refused "signals that is not an object"            '`signals` must be an object' "$(layer sbad2 '{"servers":[],"signals":["alpha"]}')"
refused "a server's signals that are not an object" "signals for alpha must be an object" "$(layer sbad3 '{"servers":[],"signals":{"alpha":["k"]}}')"
refused "a kind the registry does not have"        "signals for alpha: unknown key regexes" "$(layer sbad4 '{"servers":[],"signals":{"alpha":{"regexes":["x"]}}}')"
refused "a kind that is not a list"                'signals for alpha: `patterns` must be a list of strings' "$(layer sbad5 '{"servers":[],"signals":{"alpha":{"patterns":"x"}}}')"
refused "an entry that is not a string"            'signals for alpha: `keywords` must be a list of strings' "$(layer sbad6 '{"servers":[],"signals":{"alpha":{"keywords":[7]}}}')"
refused "a signal the server already has"          "signals for alpha: p1 is already one of its patterns" "$(layer sbad7 '{"servers":[],"signals":{"alpha":{"patterns":["p1"]}}}')"
refused "a signal an earlier layer added"          "signals for alpha: p2 is already one of its patterns" "$sig" "$(layer sbad8 '{"servers":[],"signals":{"alpha":{"patterns":["p2"]}}}')"
refused "a signal twice in the layer's own list"   "signals for alpha: p9 is already one of its patterns" "$(layer sbad9 '{"servers":[],"signals":{"alpha":{"patterns":["p9","p9"]}}}')"
refused "a comment inside signals (it would read as a server id)" 'signals` holds server ids only' "$(layer sbad10 '{"servers":[],"signals":{"_comment":"why","alpha":{"patterns":["p5"]}}}')"
# Every case above reads the whole result, which forces every list whatever the
# fold does. A reader that takes only the ids (the allow rules, a count) must
# meet the refusal too, or a host could build with half a layer applied.
ids_only() {
  nix eval --json --impure --expr "
    let lib = import (/. + \"$LIB\"); in
      map (s: s.id) (import (/. + \"$W/hosts/common/mcp-registry-layers.nix\") { inherit lib; }
        (builtins.fromJSON (builtins.readFile (/. + \"$BASE\"))) [ (/. + \"$1\") ]).servers" 2>&1
}
if out=$(ids_only "$T/sbad7.json"); then
  fail "a reader of the ids alone skips the refusal of a restated signal (got $out)"
else
  expect "a reader of the ids alone still meets the refusal" "$(grep -E '^[[:space:]]*error: ' <<<"$out" | tail -1)" "p1 is already one of its patterns"
fi
is "... and reads a sound layer's ids" "$(ids_only "$sig")" '["alpha","beta","own"]'
BASE="$T/base.json"

echo "== the tests' own fold agrees with this one"
# test/lib/mcp-registry.sh places a layer with jq, so the generator and fleet
# tests need no nix. Same layer, same base: the two must give one document.
# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
BASE="$W/mcp-registry.json"
layered_registry "$T/by-jq.json"
out=$(merged "$W/test/lib/mcp-layer.json") || fail "the test layer does not fold: $out"
is "the jq fold of the test layer is the Nix fold" "$(jq -S -c . "$T/by-jq.json")" "$(jq -S -c . <<<"$out")"
# ... and with two layers, as a Mac of the personal role folds them: its
# role's shipped layer first, then a host's own (the test layer stands for it).
role_registry "$T/by-jq-role.json" personal
out2=$(merged "$W/hosts/roles/personal.mcp-registry.json" "$W/test/lib/mcp-layer.json") || fail "the personal role's layer and the test layer do not fold: $out2"
is "the jq fold of a role's layer and a host's is the Nix fold" "$(jq -S -c . "$T/by-jq-role.json" | shasum -a 256)" "$(jq -S -c . <<<"$out2" | shasum -a 256)"
is "... in the same order, the role's servers behind the host's that share an anchor" "$(jq -c '[.servers[].id]' "$T/by-jq-role.json")" "$(jq -c '[.servers[].id]' <<<"$out2")"
is "... which is the order every client lists" "$(jq -r '[.servers[].id] | join(" ")' "$T/by-jq-role.json")" "claude-safari safari-cleanroom apple apple-events atlassian warehouse GitHub prometheus dashboards growwmcp indmoney context7 computer-use google-photos"
out3=$(merged "$W/test/lib/mcp-layer.json" "$W/hosts/roles/personal.mcp-registry.json")
is "folded the other way round the role's server would jump ahead of the host's (why the role's layer goes first)" "$(jq -r '[.servers[].id] | join(" ")' <<<"$out3" | grep -c 'prometheus growwmcp indmoney dashboards')" "1"
role_registry "$T/by-jq-work.json" work
is "a role with no layer folds the test layer alone" "$(jq -S -c . "$T/by-jq-work.json" | shasum -a 256)" "$(jq -S -c . "$T/by-jq.json" | shasum -a 256)"
is "and keeps its order" "$(jq -c '[.servers[].id]' "$T/by-jq.json")" "$(jq -c '[.servers[].id]' <<<"$out")"
is "the test layer adds a signal to a shared server (it exercises signals)" "$(jq -c '.signals | length > 0' "$W/test/lib/mcp-layer.json")" "true"
is "no shared server's pattern is a team's ticket key" "$(jq -c '[.servers[] | (.signals.patterns // [])[] | test("^\\\\b[A-Z][A-Z0-9]*-\\\\d")] | any' "$W/mcp-registry.json")" "false"
is "the test layer's two servers are not last (it exercises after)" "$(jq -c '[.servers[].id] | (index("warehouse") < index("dashboards")) and (index("dashboards") < length - 1)' <<<"$out")" "true"

echo "== the real hosts"
registry_names
# What these two Macs get is PINNED here, by id. Everything else in this file
# and in the generator and fleet suites runs on an invented layer, so without
# this a host that stopped declaring its layer, or a layer edit that dropped a
# server or let a credentialed one start by default, would pass every suite
# and remove servers from every client at the next switch. The ids are product
# names; the layer's own values stay in its private file. (When the hosts
# leave this tree, this section goes with them.)
# The personal role's three (the brokers and the photo library) are its own
# layer since 2026-12-03, in the places they had in the shared file; a Mac of
# another role does not have them at all, where it used to list them gated.
ALL_personal="claude-safari safari-cleanroom apple apple-events atlassian bigquery GitHub prometheus grafana growwmcp indmoney context7 computer-use google-photos"
ALL_work="claude-safari safari-cleanroom apple apple-events atlassian bigquery GitHub prometheus grafana context7 computer-use"
ON_IDS="apple apple-events claude-safari computer-use context7 safari-cleanroom"
OFF_personal="GitHub atlassian bigquery google-photos grafana growwmcp indmoney prometheus"
OFF_work="GitHub atlassian bigquery grafana prometheus"
# The local rule (owner decision on PR #108), written here independently of
# the generator: on by default only a stdio server with no env block, not
# disabled by default, resolving no secret at launch.
split() { # split DOC ROLE on|off: this role's servers on that side of the rule, sorted
  jq -r --arg r "$2" --arg side "$3" '
    .servers[] | select((has("role") | not) or .role == $r)
    | select((.kind == "stdio" and ((.env // {}) | length) == 0 and .disabled_by_default != true and (.secret_profile // null) == null) == ($side == "on"))
    | .id' <<<"$1" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'
}
for h in $REG_HOSTS; do
  role=$(nix eval --raw "$W#darwinConfigurations.\"$h\".config.sc.role" 2>/dev/null)
  doc=$(nix eval --json "$W#darwinConfigurations.\"$h\".config.sc.mcp.registry" 2>/dev/null) || { fail "the $role Mac: sc.mcp.registry does not evaluate"; continue; }
  # The pins are the two declared Macs' own: each folds the private work layer.
  # The public tree has neither that layer nor those Macs (its stand-in host
  # folds its role's layer alone), so there the pins are skipped and every
  # rule below that holds for any host still runs (2026-12-04, issue #301).
  layers=$(nix eval --json "$W#darwinConfigurations.\"$h\".config.sc.mcp.registryLayers" --apply 'map toString' 2>/dev/null) \
    || { fail "the $role Mac: sc.mcp.registryLayers does not evaluate"; continue; }
  pinned=$(jq '[.[] | select(endswith("/private/work/mcp-registry.json"))] | length > 0' <<<"$layers")
  [ "$pinned" = true ] || skip "the $role Mac: the pinned server lists are the declared Macs' (it folds no private/work layer)"
  if [ "$pinned" = true ]; then
    case "$role" in personal) all_want="$ALL_personal" ;; *) all_want="$ALL_work" ;; esac
    is "the $role Mac: exactly these servers, in this order" "$(ids "$doc")" "$all_want"
  fi
  is "the $role Mac: no server is gated by role or host (a Mac gets a server by folding its layer)" \
     "$(jq -c '[.servers[] | has("role") or has("host")] | any' <<<"$doc")" "false"
  is "the $role Mac: on by default, only the local servers that never authenticate" "$(split "$doc" "$role" on)" "$ON_IDS"
  if [ "$pinned" = true ]; then
    case "$role" in personal) off_want="$OFF_personal" ;; *) off_want="$OFF_work" ;; esac
    is "the $role Mac: everything else it gets is off by default" "$(split "$doc" "$role" off)" "$off_want"
  fi
  # The shared servers, in the shared order, are a subsequence of what the host gets.
  is "the $role Mac: every shared server, in the shared order" \
     "$(jq -c --slurpfile b "$W/mcp-registry.json" '[.servers[].id] as $m | [$b[0].servers[].id] as $s | ($m | map(select(. as $i | $s | index($i)))) == $s' <<<"$doc")" "true"
  is "the $role Mac: no id twice" "$(jq -c '[.servers[].id] | length == (unique | length)' <<<"$doc")" "true"
  is "the $role Mac: no server still carries after" "$(jq -c '[.servers[] | has("after")] | any' <<<"$doc")" "false"
  if [ "$pinned" = true ]; then
    # The tracker's server is shared; which ticket keys attach it is a team's, so
    # the pattern comes from the layer (2026-12-03). Pinned by shape: the shared
    # patterns first and unchanged, then one of the form \bKEY-\d+\b.
    is "the $role Mac: the tracker's server keeps the shared patterns and gains one ticket-key pattern" \
       "$(jq -c --slurpfile b "$W/mcp-registry.json" '
          (.servers[] | select(.id == "atlassian") | .signals.patterns) as $p
          | ($b[0].servers[] | select(.id == "atlassian") | .signals.patterns) as $s
          | $p[:($s | length)] == $s and ($p | length) == ($s | length) + 1
            and ($p[-1] | test("^\\\\b[A-Z][A-Z0-9]*-\\\\d\\+\\\\b$"))' <<<"$doc")" "true"
    # The dashboards launcher has no address of its own (2026-12-03): the entry
    # that starts it must name one, or the server is dead in every client.
    is "the $role Mac: an entry starts the dashboards launcher, and each one names its Grafana" \
       "$(jq -c '[.servers[] | select(.command == "$grafana_bin") | (.env.GRAFANA_URL // "") | test("^https?://[^/]+")] | length > 0 and all' <<<"$doc")" "true"
    # ... and which Vault, and what to tell the operator: the launcher holds neither.
    is "the $role Mac: the dashboards entry carries exactly these variables" \
       "$(jq -c '[.servers[] | select(.id == "grafana") | .env | keys]' <<<"$doc")" '[["GRAFANA_TOKEN_HINT","GRAFANA_URL","VAULT_ADDR"]]'
    is "the $role Mac: ... each of them with a value" \
       "$(jq -c '[.servers[] | select(.id == "grafana") | .env[] | type == "string" and length > 0] | all' <<<"$doc")" "true"
  fi
  file=$(nix build --no-link --print-out-paths "$W#darwinConfigurations.\"$h\".config.sc.mcp.registryFile" 2>/dev/null) \
    || file=$(nix eval --raw "$W#darwinConfigurations.\"$h\".config.sc.mcp.registryFile" 2>/dev/null)
  if [ -r "$file" ]; then
    # Compared by digest: both documents hold the layer's own values, and a
    # failing suite's output is printed whole by its runner.
    if [ "$(jq -S -c . "$file" | shasum -a 256)" = "$(jq -S -c . <<<"$doc" | shasum -a 256)" ]; then
      pass "the $role Mac: the file every script reads is that registry"
    else
      fail "the $role Mac: the file every script reads is not that registry (neither is printed: both hold the layer's values)"
    fi
  else
    fail "the $role Mac: sc.mcp.registryFile is not a readable file ($file)"
  fi
  # checks/mcp-registry.nix can only see that a pattern is a string; the Python
  # `fleet profile` runs on compiles each one. A layer's patterns are in no
  # file a public test may read, so they are compiled here, from the fold.
  is "the $role Mac: every pattern of its folded registry compiles" "$(python3 -c '
import json, re, sys
bad = []
for server in json.load(sys.stdin)["servers"]:
    for kind in ("patterns", "repos"):
        for pattern in (server.get("signals") or {}).get(kind, []):
            try:
                re.compile(pattern)
            except re.error as error:
                bad.append("%s: %s" % (server["id"], error))
print("; ".join(bad) or "ok")' <<<"$doc")" "ok"
  layers=$(nix eval --json "$W#darwinConfigurations.\"$h\".config.sc.mcp.registryLayers" 2>/dev/null | jq 'length')
  if [ "${layers:-0}" = 0 ]; then
    is "the $role Mac declares no layer: its registry is the shared file" "$(jq -S -c . <<<"$doc")" "$(jq -S -c . "$W/mcp-registry.json")"
  else
    is "the $role Mac declares $layers layer(s): it gets more than the shared servers" \
       "$(jq -c --slurpfile b "$W/mcp-registry.json" '(.servers | length) > ($b[0].servers | length)' <<<"$doc")" "true"
  fi
done

echo "== a layer declared on a real host reaches the readers that take the value"
# The test layer is added to a declared host's own layers (extendModules, so
# nothing in the tree changes). Its server must be in the folded registry AND
# have its Claude allow rule: a reader still on the shared file would evaluate
# fine and simply never mention it.
# Claude's allow rules exist only with sc.features.claudeCode and
# claudeAutoApprove, which a host of a role with no module (the public tree's
# stand-in, role "mac") leaves off; both are forced on here, with and without
# the layer, so the case asks about the layer alone. On a host whose role
# already turns them on this changes nothing.
ext() { # ext LAYERS EXPRESSION, over cfg (the extended host) and hm (its home-manager config)
  nix eval --impure --raw --expr "
    let
      flake = builtins.getFlake \"git+file://$W\";
      cfg = flake.darwinConfigurations.\"$REG_ANY\".extendModules {
        modules = [ ({ lib, ... }: {
          sc.features.claudeCode = lib.mkForce true;
          sc.features.claudeAutoApprove = lib.mkForce true;
          sc.mcp.registryLayers = $1;
        }) ];
      };
      hm = cfg.config.home-manager.users.\"$REG_USER\";
    in $2" 2>&1
}
layer="[ (/. + \"$W/test/lib/mcp-layer.json\") ]"
activation='builtins.concatStringsSep "\n" (map (n: hm.home.activation.${n}.data) (builtins.attrNames hm.home.activation))'
got=$(ext "$layer" 'builtins.concatStringsSep " " (map (s: s.id) cfg.config.sc.mcp.registry.servers)')
case " $got " in
  *" warehouse "*" dashboards "*) pass "the added layer's servers are in the host's folded registry" ;;
  *) fail "the added layer's servers are in the host's folded registry (got: $(printf '%s' "$got" | tail -1 | cut -c1-200))" ;;
esac
plain=$(ext '[ ]' "$activation")
refuse "without the layer no allow rule names its server" "$plain" 'mcp__warehouse__*'
expect "(and the unextended host does have allow rules to compare with)" "$plain" 'mcp__context7__*'
got=$(ext "$layer" "$activation")
expect "with it, the server has its Claude allow rule" "$got" 'mcp__warehouse__*'
expect "and so has the one behind a launcher" "$got" 'mcp__dashboards__*'

echo "== the flake's schema check judges what the hosts get"
# A layer's server with a schema problem must reach checks.mcp-registry, which
# reads the merged registry of every host and not the shared file alone.
S="$T/flake"; scratch_flake "$S"
# The layer probed is a shipped role's (public data, folded by every host of
# that role): hosts/roles/<role>.mcp-registry.json for the first declared role
# that has one.
target=""
for h in $REG_HOSTS; do
  r=$(nix eval --raw "$W#darwinConfigurations.\"$h\".config.sc.role" 2>/dev/null)
  [ -r "$S/hosts/roles/$r.mcp-registry.json" ] && { target="$S/hosts/roles/$r.mcp-registry.json"; break; }
done
if [ -z "$target" ]; then
  # A tree whose hosts' roles ship no layer of their own (the public tree's
  # stand-in, role "mac") folds none, so there is no role layer to break.
  skip "no declared host's role ships a registry layer (hosts/roles/<role>.mcp-registry.json): nothing to probe"
else
  jq '.servers += [{"id":"schema-probe","kind":"nonsense","command":"c"}]' "$target" > "$T/probe.json" && cp "$T/probe.json" "$target"
  out=$(nix eval --raw "path:$S#checks.aarch64-darwin.mcp-registry.drvPath" 2>&1)
  expect "a layer's bad server fails checks.mcp-registry" "$out" 'schema-probe'
fi

echo "== sc.mcp.skip: a Mac declines a server, the shared file's included"
# A layer only adds, so until 2026-12-12 the shipped servers could not be
# turned down without a fork. Through the real flake, the option forced by
# extendModules so no host file is edited.
skipped() {
  nix eval --json "$W#darwinConfigurations.\"$REG_ANY\"" --apply "
    c: let m = (c.extendModules { modules = [ ({ lib, ... }: { sc.mcp.skip = lib.mkForce [ $1 ]; }) ]; }).config.sc.mcp; in {
      ids = map (s: s.id) m.registry.servers;
      file = map (s: s.id) (builtins.fromJSON (builtins.readFile m.registryFile)).servers;
      policy = m.registry ? policy;
    }" 2>"$T/skip.err" || grep -E '^[[:space:]]*error: ' "$T/skip.err" | tail -1
}
all=$(skipped '')
first=$(jq -r '.ids[0]' <<<"$all" 2>/dev/null)
if [ -z "$first" ] || [ "$first" = null ]; then
  fail "could not evaluate the registry of a declared host: $(tail -1 <<<"$all")"
else
  got=$(skipped "\"$first\"")
  is "the skipped server is gone from the value" "$(jq -r --arg f "$first" '.ids | index($f) | tostring' <<<"$got")" "null"
  is "and from the file the scripts read"       "$(jq -r --arg f "$first" '.file | index($f) | tostring' <<<"$got")" "null"
  is "every other server stays, in order"       "$(jq -c '.ids' <<<"$got")" "$(jq -c '.ids[1:]' <<<"$all")"
  is "the rest of the registry stays"           "$(jq -r '.policy' <<<"$got")" "true"
  out=$(skipped '"no-such-server"')
  expect "an id that names no server fails the build, by name" "$out" 'sc.mcp.skip: no server with the id no-such-server'
fi

finish
