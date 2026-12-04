# shellcheck shell=bash
# layered_registry OUT [LAYER...]: the committed mcp-registry.json with
# registry layers folded in, in the order given (test/lib/mcp-layer.json alone
# unless one is given), written to OUT. For the tests that run the generator or `fleet` and need a host's own
# servers present without naming a real one: pass OUT to the generator as its
# third argument, or put it where `fleet` reads its registry.
#
# The fold a host gets is Nix's (hosts/common/mcp-registry-layers.nix). This is
# the same placement, and the same appending of a layer's `signals`, in jq so
# these tests need no nix; that the two agree on
# this layer is asserted in test/host-registry/mcp-registry-layers.sh.
# It refuses less than Nix does (a restated signal, an unknown kind and a list
# that is not strings pass here), so give it only a layer the Nix fold accepts.
layered_registry() {
  local repo out="$1"
  repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  shift
  [ "$#" -gt 0 ] || set -- "$repo/test/lib/mcp-layer.json"
  jq -s '
    .[0] as $base
    | reduce .[1:][] as $layer ($base;
        reduce $layer.servers[] as $s (.;
          ($s | del(.after)) as $clean
          | (if $s.after == null then null else (.servers | map(.id) | index($s.after)) end) as $i
          | if $s.after != null and $i == null then error("after names " + $s.after + ", which is not a server above it")
            elif $i == null then .servers += [$clean]
            else .servers = .servers[:$i + 1] + [$clean] + .servers[$i + 1:] end)
        | reduce (($layer.signals // {}) | to_entries[]) as $e (.;
            (.servers | map(.id) | index($e.key)) as $i
            | if $i == null then error("signals for " + $e.key + ": no such server above it")
              else reduce ($e.value | to_entries[]) as $k (.;
                     .servers[$i].signals[$k.key] = ((.servers[$i].signals[$k.key] // []) + $k.value)) end))
  ' "$repo/mcp-registry.json" "$@" > "$out"
}

# role_registry OUT ROLE: what a Mac of that role folds, for the tests that
# render "a personal Mac" and "a work Mac": the committed registry, the layer
# the role's module adds when it has one (hosts/roles/<ROLE>.mcp-registry.json,
# public data, so a test may read the shipped file), then the test layer in a
# host's own place. A role's layer goes first, as hosts/roles/<ROLE>.nix
# declares it (lib.mkBefore).
role_registry() {
  local repo
  repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  if [ -r "$repo/hosts/roles/$2.mcp-registry.json" ]; then
    layered_registry "$1" "$repo/hosts/roles/$2.mcp-registry.json" "$repo/test/lib/mcp-layer.json"
  else
    layered_registry "$1"
  fi
}
