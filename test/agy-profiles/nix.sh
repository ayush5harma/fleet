#!/usr/bin/env bash
#
# The declared agy accounts and the rendered fleet config, evaluated from the
# flake: both hosts still evaluate, accounts.json is what
# the fleet declares, the repo files are rendered as they are, and a
# nonsense declaration is refused. fleet.nix is imported by hosts/common/home.nix
# (an import here as well would define every file twice). Nothing is built or
# switched; evaluation only.
#
#   bash test/agy-profiles/nix.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
if ! command -v nix >/dev/null 2>&1 || ! git -C "$REPO" ls-files --error-unmatch hosts/common/home/fleet.nix >/dev/null 2>&1; then
  printf 'SKIP  nix or a tracked fleet.nix is not available here\n0 passed, 0 failed\n'
  exit 77
fi
# The hosts are the registry's: this file names none.
if ! . "$REPO/test/lib/hosts.sh"; then
  printf 'SKIP  the host registry could not be read\n0 passed, 0 failed\n'
  exit 77
fi
P="$REG_PERSONAL"; WK="$REG_WORK"; ON=""
# A registry with no Mac of role personal (the public tree's stand-in, role
# "mac", whose base turns these off) lends its first other host, with what
# the cases read turned on. Priority 60 sits above a role's mkDefault and
# below a case's own mkForce, so the refusal cases still switch agy off.
# toolsUpdate too: codexCli and antigravityCli require it (catalogue.nix), and
# without it the example host failed its assertions inside the public export
# (found 2026-12-20).
if [ -z "$P" ]; then
  for h in $REG_HOSTS; do [ "$h" = "$WK" ] || { P="$h"; break; }; done
  ON='sc.features.antigravityCli = lib.mkOverride 60 true; sc.features.codexCli = lib.mkOverride 60 true; sc.features.fleet = lib.mkOverride 60 true; sc.features.toolsUpdate = lib.mkOverride 60 true;'
fi

# ev HOST EXTRA-MODULE-TEXT ATTR-EXPRESSION (over cfg, hm)
ev() {
  local on=""; [ "$1" != "$P" ] || on="$ON"
  nix eval --impure --raw --expr "
    let
      flake = builtins.getFlake \"git+file://$REPO\";
      cfg = flake.darwinConfigurations.\"$1\".extendModules {
        modules = [ ({ lib, ... }: $2) ({ lib, ... }: { $on }) ];
      };
      reg = import \"\${flake}/hosts/registry.nix\";
      hm = cfg.config.home-manager.users.\${reg.\"$1\".user};
      f = \".config/system-config/fleet/\";
    in $3" 2>"$TMPDIR_ERR"
}
TMPDIR_ERR="$(mktemp)"; trap 'rm -f "$TMPDIR_ERR"' EXIT
norm() { jq -S .; }

want_personal='{"claude":[{"name":"personal","config_dir":"~/.claude-personal","alias":"claude-personal","automatic":true},{"name":"extended","config_dir":"~/.claude","alias":"claude-extended","automatic":true}],
 "agy":[{"name":"primary","home":null,"alias":"agy-primary","automatic":false,"expect":null},
        {"name":"secondary","home":"~/.agy-profiles/secondary","alias":"agy-secondary","automatic":true,"expect":null},
        {"name":"tertiary","home":"~/.agy-profiles/tertiary","alias":"agy-tertiary","automatic":true,"expect":null}],
 "codex":[{"name":"default","automatic":true}]}'
want_work='{"claude":[{"name":"personal","config_dir":"~/.claude-personal","alias":"claude-personal","automatic":true},{"name":"extended","config_dir":"~/.claude","alias":"claude-extended","automatic":true}],"agy":[],"codex":[]}'

# The three agy accounts are the declared personal Mac's own (its host
# folder). A personal Mac that declares none, as the public tree's stand-in
# host, gets the same contract with an empty agy list (2026-12-04, #301).
skip() { printf 'SKIP  %s\n' "$1"; }
if [ "$(ev "$P" '{}' 'toString (builtins.length cfg.config.sc.agy.accounts)')" = 0 ]; then
  skip "the personal Mac's three agy accounts: it declares none, so its agy list is empty"
  want_personal="$(printf '%s' "$want_personal" | jq -c '.agy = []')"
fi
got="$(ev "$P" '{}' 'hm.home.file."${f}accounts.json".text' | norm)"
is "the personal Mac accounts.json is the contract's shape" "$got" "$(printf '%s' "$want_personal" | norm)"
if [ -n "$WK" ]; then
  got="$(ev "$WK" '{}' 'hm.home.file."${f}accounts.json".text' | norm)"
  is "the work Mac has no agy and no codex accounts" "$got" "$(printf '%s' "$want_work" | norm)"
  is "the work Mac still declares no agy" "$(ev "$WK" '{}' '(if cfg.config.sc.features.antigravityCli then "true" else "false")')" "false"
else
  skip "the work Mac's accounts and its agy switch: the registry declares no host of role work"
fi
is "the personal Mac declares agy" "$(ev "$P" '{}' '(if cfg.config.sc.features.antigravityCli then "true" else "false")')" "true"

for pair in policy.json:fleet-policy.json roles.json:fleet-roles.json ranking.seed.json:fleet-ranking.seed.json; do
  got="$(ev "$P" '{}' "builtins.readFile hm.home.file.\"\${f}${pair%%:*}\".source" | norm)"
  is "${pair%%:*} is the repo's ${pair##*:}" "$got" "$(norm < "$REPO/${pair##*:}")"
done
# The registry `fleet` reads is the host's FOLDED one (sc.mcp: the repo's file
# plus the host's own layers), so a layer's servers can be chosen too.
got="$(ev "$P" '{}' 'builtins.readFile hm.home.file."${f}mcp-registry.json".source' | norm)"
is "mcp-registry.json is the host's folded registry" "$got" "$(ev "$P" '{}' 'builtins.toJSON cfg.config.sc.mcp.registry' | norm)"
is "which holds every server of the repo's mcp-registry.json" \
  "$(printf '%s' "$got" | jq -c --slurpfile b "$REPO/mcp-registry.json" '[.servers[].id] as $m | [$b[0].servers[].id | select(. as $i | $m | index($i) | not)]')" "[]"
keys="$(ev "$P" '{}' 'builtins.concatStringsSep " " (builtins.filter (n: builtins.match ".*system-config/fleet/.*" n != null) (builtins.attrNames hm.home.file))')"
case "$keys" in *accounts.json*) ok "the fleet files are rendered under ~/.config/system-config/fleet" ;; *) bad "the fleet files are rendered under ~/.config/system-config/fleet (got '$keys')" ;; esac
case "$keys" in *upkeep.json*) have=yes ;; *) have=no ;; esac
[ -e "$REPO/fleet-upkeep.json" ] && want=yes || want=no
is "upkeep.json is rendered when the repo file exists (it does)" "$have" "$want"

for h in $REG_HOSTS; do
  d="$(ev "$h" '{}' 'cfg.system.drvPath')"
  case "$d" in /nix/store/*.drv) ok "$h evaluates with the fleet module imported" ;; *) bad "$h evaluates with the fleet module imported ($(head -c 200 "$TMPDIR_ERR"))" ;; esac
done

# The work Mac declares no agy; an account there is refused. Without a work
# Mac the personal one with agy switched off stands in for it.
if [ -n "$WK" ]; then
  ev "$WK" '{ sc.agy.accounts = [ { name = "x"; automatic = true; } ]; }' 'cfg.system.drvPath' >/dev/null
else
  ev "$P" '{ sc.features.antigravityCli = lib.mkForce false; sc.agy.accounts = lib.mkForce [ { name = "x"; automatic = true; } ]; }' 'cfg.system.drvPath' >/dev/null
fi
[ -s "$TMPDIR_ERR" ] && grep -q "antigravityCli is off" "$TMPDIR_ERR" && ok "accounts on a host without agy are refused" || bad "accounts on a host without agy are refused"
ev "$P" '{ sc.agy.accounts = lib.mkForce [ { name = "a"; automatic = true; } { name = "a"; automatic = true; home = "~/other"; } ]; }' 'cfg.system.drvPath' >/dev/null
grep -q "its own name" "$TMPDIR_ERR" && ok "a repeated account name is refused" || bad "a repeated account name is refused"
ev "$P" '{ sc.agy.accounts = lib.mkForce [ { name = "a"; automatic = true; home = null; } { name = "b"; automatic = true; home = null; } ]; }' 'cfg.system.drvPath' >/dev/null
grep -q "its own name" "$TMPDIR_ERR" && ok "two accounts on the real home are refused" || bad "two accounts on the real home are refused"
ev "$P" '{ sc.agy.accounts = lib.mkForce [ { name = "Bad Name"; automatic = true; } ]; }' 'cfg.system.drvPath' >/dev/null
grep -q "string matching the pattern" "$TMPDIR_ERR" && ok "a name that is not lowercase letters, digits and hyphens is refused" || bad "a name that is not lowercase letters, digits and hyphens is refused"
got="$(ev "$P" '{ sc.agy.accounts = lib.mkForce [ { name = "primary"; automatic = false; home = null; } { name = "quaternary"; automatic = true; expect = "me@example.test"; } ]; }' 'hm.home.file."${f}accounts.json".text' | jq -c '[.agy[] | [.name, .alias, .home, .expect]]')"
is "another account is one more line, with its alias and expect" "$got" '[["primary","agy-primary",null,null],["quaternary","agy-quaternary","~/.agy-profiles/quaternary","me@example.test"]]'

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
