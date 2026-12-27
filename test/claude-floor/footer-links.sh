#!/usr/bin/env bash
# sc.claude.footerLinks (hosts/common/sc.nix): the ticket links Claude Code
# shows in its footer are a host's own, declared in its layer and handed to
# the settings merge; the shared floor names no tracker. floor-merge.sh runs
# the merge itself; this file is the option, evaluated on the real flake.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
command -v nix >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { printf '  SKIP  nix or jq is not on PATH\n'; exit 77; }
# shellcheck source=test/lib/hosts.sh
. "$W/test/lib/hosts.sh"

# cfg HOST EXPR: EXPR evaluated with `c` bound to that host's configuration.
cfg() { nix eval --json "$W#darwinConfigurations.\"$1\"" --apply "c: $2" 2>/dev/null; }
cfg_err() { { nix eval --json "$W#darwinConfigurations.\"$1\"" --apply "c: $2" >/dev/null; } 2>&1; }
# The last error line only: nix's trace quotes source, every message included.
last_error() { grep -E '^[[:space:]]*error: ' <<<"$1" | tail -1; }

echo "== the option"
is "its default is no links" "$(cfg "$REG_ANY" 'c.options.sc.claude.footerLinks.default')" "[]"
# refused LABEL ENTRY WORDS: a host declaring ENTRY does not evaluate, and the
# final error names the option and says WORDS. The values are evaluated all the
# way (toJSON), as the merge does: a missing field only shows when it is read.
refused() {
  local out
  out=$(cfg_err "$REG_ANY" "builtins.toJSON (c.extendModules { modules = [ ({ lib, ... }: { sc.claude.footerLinks = lib.mkForce [ $2 ]; }) ]; }).config.sc.claude.footerLinks")
  case "$(last_error "$out")" in
    *footerLinks*"$3"*) ok "$1" ;;
    *) bad "$1: accepted, or refused another way: $(last_error "$out")" ;;
  esac
}
GOOD='type = "regex"; pattern = "\\b(?<key>TKT-[0-9]+)\\b"; url = "https://tickets.example.com/browse/{key}"; label = "{key}";'
is "a well-formed link is accepted as declared" \
   "$(cfg "$REG_ANY" "(c.extendModules { modules = [ ({ lib, ... }: { sc.claude.footerLinks = lib.mkForce [ { $GOOD } ]; }) ]; }).config.sc.claude.footerLinks" | jq -c -S .)" \
   '[{"label":"{key}","pattern":"\\b(?<key>TKT-[0-9]+)\\b","type":"regex","url":"https://tickets.example.com/browse/{key}"}]'
refused "a value that is not a string is refused"   '{ type = "regex"; pattern = "p"; label = "l"; url = 5; }' "not of type"
refused "a link with no pattern is refused"         '{ type = "regex"; url = "https://t.example/{k}"; label = "l"; }' "pattern"
refused "a link with no url is refused"             '{ type = "regex"; pattern = "p"; label = "l"; }' "url"
refused "a misspelt field is refused"               "{ $GOOD patern = \"p\"; }" "patern"
refused "a type Claude Code does not know is refused" '{ type = "glob"; pattern = "p"; url = "https://t.example/{k}"; label = "l"; }' "not of type"

echo "== hosts that declare a link"
# A tracker is one owner's, so no host in this tree declares one: the two here
# are a personal and a work Mac (test/lib/two-macs.sh), each declaring a link
# of its own in its host folder, as an owner would. The apostrophe is there
# because the list reaches the shell text quoted.
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# shellcheck source=test/lib/two-macs.sh
. "$W/test/lib/two-macs.sh"
two_macs "$T/flake" || exit 1
for spec in "testpersonal HOME home" "testwork WORK work"; do
  read -r h key site <<<"$spec"
  mkdir -p "$T/flake/hosts/$h"
  cat > "$T/flake/hosts/$h/default.nix" <<EOF
_: {
  imports = [ ../common ];
  sc.claude.footerLinks = [ { type = "regex"; pattern = "\\\\b(?<key>$key-[0-9]+)\\\\b";
    url = "https://$site.tickets.example.com/browse/{key}"; label = "{key}'s ticket"; } ];
}
EOF
done
# shellcheck disable=SC1091
. "$T/flake/test/lib/hosts.sh"
W="path:$T/flake"
for h in $REG_HOSTS; do
  role=$(nix eval --raw "$W#darwinConfigurations.\"$h\".config.sc.role" 2>/dev/null)
  links=$(cfg "$h" 'c.config.sc.claude.footerLinks') || { bad "the $role Mac: sc.claude.footerLinks does not evaluate"; continue; }
  is "the $role Mac: one link" "$(jq 'length' <<<"$links")" "1"
  is "the $role Mac: each link has exactly the four fields" "$(jq -c '[.[] | keys == ["label","pattern","type","url"]] | all' <<<"$links")" "true"
  is "the $role Mac: each is a regex with a named group its url and label use" \
     "$(jq -c '[.[] | .type == "regex" and (.pattern | test("\\(\\?<key>")) and (.url | test("^https://[^/]+/.*\\{key\\}")) and (.label | contains("{key}"))] | all' <<<"$links")" "true"
  # The merge is handed exactly that list (the activation text, as evaluated).
  text=$(nix eval --raw "$W#darwinConfigurations.\"$h\".config.home-manager.users.\"$REG_USER\".home.activation.claudeSettingsBase.data" 2>/dev/null)
  # A quote inside a link reaches the shell text as '\'' (lib.escapeShellArg).
  passed=$(printf '%s\n' "$text" | sed -n "s/.*--argjson footerLinks '\(.*\)' \\\\\$/\1/p" | head -1 | sed "s/'\\\\''/'/g")
  # Compared by digest and reported without either value: a failure here must
  # not print the tracker's address or the project key into a log.
  want=$(jq -c -S . <<<"$links" | shasum -a 256 | cut -c1-16)
  got=$(jq -c -S . <<<"$passed" 2>/dev/null | shasum -a 256 | cut -c1-16)
  if [ -n "$passed" ] && [ "$got" = "$want" ]; then ok "the $role Mac: the settings merge is handed that list"
  else bad "the $role Mac: the settings merge is handed something else (digest $got, declared $want)"; fi
done

printf '  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
