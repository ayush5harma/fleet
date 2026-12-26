#!/usr/bin/env bash
# The published flake evaluates on its stand-ins alone (issue #301).
#
#   bash test/public-template/run-all.sh
#
# The flake must evaluate with nothing of an owner's: no real registry, owner
# file, host folder, repos.json or private layer. Two trees run this suite:
#
#   - The public repository, where the stand-ins ARE the root files
#     (hosts/registry.nix is template/registry.nix and so on). There is no
#     public-tree.json there; the tree is copied as it is, and section 1 also
#     checks that each root file still equals its example under template/,
#     which an export proved byte for byte until 2026-12-22 and nothing has
#     since.
#   - A fork that keeps private files beside the shared ones and lists them
#     in public-tree.json. There the published tree is built under mktemp -d:
#     this tree minus every "private" path, with each "standins" source
#     copied onto its target (private files are never copied into it, not
#     even to be deleted).
#
# Either way the example host is evaluated, then a consumer of the flake: the
# starter template wired to the scratch tree as its `fleet` input.
#
# checks.bootstrap-block is NOT evaluated here: scripts/bootstrap.sh's host
# block follows the registry of the tree it is in, so in a fork whose registry
# is the owner's it does not match the stand-in registry this suite builds
# with. checks.public-tree is not either: public-tree.json is private.
#
# Uncommitted work is included (tracked and untracked files that git does
# not ignore), so the suite can be run before a commit.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
NIX=(nix --extra-experimental-features 'nix-command flakes')
# An error from the real flake can quote the owner's host names; only the
# last error line is shown, and only from the scratch tree, which has none.
lasterr() { grep -E 'error' "$1" | tail -3; }

X="$T/fleet"
mkdir -p "$X"
MANIFEST="$W/public-tree.json"

echo "================ 1. the published tree with its stand-ins"
# In the public repository there is no manifest (it lists a fork owner's
# private words) and the stand-ins are already in place: the tree is copied
# as it is, and each root file must equal the example it is a copy of.
if [ -f "$MANIFEST" ]; then
  jq -r '.private[]' "$MANIFEST" > "$T/private"
else
  printf '  NOTE  public-tree.json is not here (this is the public tree): copied as it is\n'
  for pair in registry.nix:hosts/registry.nix owner.nix:hosts/owner.nix repos.json:repos.json \
              CLAUDE.md:CLAUDE.md AGENTS.md:AGENTS.md hosts/example:hosts/example; do
    if diff -r "$W/template/${pair%%:*}" "$W/${pair##*:}" >/dev/null 2>&1; then ok "${pair##*:} equals template/${pair%%:*}"
    else bad "${pair##*:} differs from template/${pair%%:*}: change both, they are one example"; fi
  done
  : > "$T/private"
  printf '{"private":[],"standins":{}}\n' > "$T/manifest.json"; MANIFEST="$T/manifest.json"
fi
git -C "$W" -c core.quotePath=false ls-files -z --cached --others --exclude-standard \
  | tr '\0' '\n' > "$T/all"
awk '
  FILENAME == ARGV[1] { if ($0 ~ /\/$/) dir[$0] = 1; else file[$0] = 1; next }
  { p = $0
    if (p in file) next
    for (d in dir) if (index(p, d) == 1) next
    print p }' "$T/private" "$T/all" > "$T/public"
# A deleted but still tracked file is in the listing and not on disk.
while IFS= read -r p; do [ -e "$W/$p" ] || [ -L "$W/$p" ] && printf '%s\n' "$p"; done < "$T/public" > "$T/copy"
( cd "$W" && tar -cf - -T "$T/copy" ) | ( cd "$X" && tar -xf - ) || bad "copy the public files"
n=0
while IFS="$(printf '\t')" read -r src dst; do
  n=$((n+1))
  case "$src" in
    */) mkdir -p "$X/$dst" && cp -R "$X/$src." "$X/$dst" ;;
    *)  mkdir -p "$(dirname "$X/$dst")" && cp "$X/$src" "$X/$dst" ;;
  esac || bad "copy the stand-in $src"
done < <(jq -r '(.standins // {}) | to_entries[] | "\(.key)\t\(.value)"' "$MANIFEST")
if [ "$n" -gt 0 ]; then ok "$n stand-in(s) copied"
elif [ "$MANIFEST" = "$T/manifest.json" ]; then :
else bad "public-tree.json declares no standins"; fi
leaked=""
while IFS= read -r p; do [ -e "$X/${p%/}" ] && leaked="$leaked ${p%/}"; done < <(jq -r '.private[]' "$MANIFEST" \
  | grep -vxF -f <(jq -r '(.standins // {}) | .[]' "$MANIFEST"))
is "no private path is in the published tree" "$leaked" ""

echo "================ 2. the example host evaluates"
names="$("${NIX[@]}" eval --json "path:$X#darwinConfigurations" --apply builtins.attrNames 2>"$T/err")" \
  || lasterr "$T/err"
is "the stand-in registry's hosts are the only ones" "$names" '["example"]'
drv="$("${NIX[@]}" eval --raw "path:$X#darwinConfigurations.example.system.drvPath" 2>"$T/err")" \
  || lasterr "$T/err"
case "$drv" in /nix/store/*.drv) ok "darwinConfigurations.example.system.drvPath" ;; *) bad "darwinConfigurations.example.system.drvPath: $drv" ;; esac

echo "================ 3. the bootstrap host block renders from the stand-in registry"
# Render bootstrap.sh for the stand-in registry and put it in place, after
# which checks.bootstrap-block holds (what the published tree carries).
text="$("${NIX[@]}" eval --raw "path:$X#packages.aarch64-darwin.bootstrap.text" 2>"$T/err")" || lasterr "$T/err"
if printf '%s\n' "$text" | grep -qx 'KNOWN_HOSTS="example"'; then ok "packages.bootstrap.text names the example host"
else bad "packages.bootstrap.text names the example host"; fi
out="$("${NIX[@]}" build --no-link --print-out-paths "path:$X#bootstrap" 2>"$T/err")" || lasterr "$T/err"
if [ -n "$out" ] && grep -qx 'KNOWN_HOSTS="example"' "$out"; then ok "packages.bootstrap names the example host"
else bad "packages.bootstrap names the example host"; fi
cp "$out" "$X/scripts/bootstrap.sh" && chmod u+w "$X/scripts/bootstrap.sh"
"${NIX[@]}" eval --raw "path:$X#checks.aarch64-darwin.bootstrap-block.drvPath" >/dev/null 2>"$T/err" \
  && ok "with the render in place, checks.bootstrap-block evaluates" \
  || { bad "with the render in place, checks.bootstrap-block evaluates"; lasterr "$T/err"; }

# The starter template is evaluated against the scratch tree, never the
# network: its `fleet` input is overridden, and fleet's own inputs come from
# fleet's flake.lock.
starter() {   # starter DIR: drvPath of its only host, or the error
  "${NIX[@]}" eval --raw --override-input fleet "path:$X" \
    "path:$1#darwinConfigurations.my-mac.system.drvPath" 2>"$T/err" || lasterr "$T/err"
}

echo "================ 4. the starter template, as nix flake init writes it"
S="$T/starter"; cp -R "$W/template/starter" "$S"
drv="$(starter "$S")"
case "$drv" in /nix/store/*.drv) ok "the starter's host evaluates on darwinModules.default" ;; *) bad "the starter's host: $drv" ;; esac
tmpl="$("${NIX[@]}" eval --raw "path:$X#templates.default.path" 2>"$T/err")" || lasterr "$T/err"
is "templates.default is the starter" "$(diff -r "$tmpl" "$W/template/starter" >/dev/null 2>&1 && echo same)" "same"

echo "================ 5. the starter with slices instead of everything"
# What the starter's comments offer: `sc` plus the slices you pick, and the
# few settings `default` would have made.
cat > "$S/hosts/my-mac/default.nix" <<'NIX'
{ inputs, username, userHome, hostname, ... }: {
  imports = with inputs.self.darwinModules; [ sc mcp-registry packages shell safari ];
  system.stateVersion = 5;
  system.primaryUser = username;
  networking.hostName = hostname;
  users.users.${username}.home = userHome;
  nix.enable = false;
}
NIX
cat > "$S/hosts/my-mac/home.nix" <<'NIX'
{ inputs, ... }: {
  imports = with inputs.self.homeModules; [ git shell ssh ];
  home.stateVersion = "24.05";
}
NIX
drv2="$(starter "$S")"
case "$drv2" in /nix/store/*.drv) ok "a host of five system and three home slices evaluates" ;; *) bad "the sliced host: $drv2" ;; esac
[ "$drv2" != "$drv" ] && ok "... and is not the whole set" || bad "the sliced host built the whole set"

echo "================ 6. the starter's own role, app manifests and apps (r3 review H9, H10)"
# A starter customises what the README says it can: ./roles/<role>.nix is
# what its role turns on, ./app-sources.json and hosts/<name>/app-sources.json
# reach the installers, and fleet's apps come at the revision its lock pins.
S6="$T/starter6"; cp -R "$W/template/starter" "$S6"; chmod -R u+w "$S6"
role="$(sed -nE 's/^[[:space:]]*role[[:space:]]*=[[:space:]]*"([a-z0-9-]+)".*/\1/p' "$S6/registry.nix" | head -1)"
q() {  # q ATTR: a value of the starter's host
  "${NIX[@]}" eval --raw --override-input fleet "path:$X" "path:$S6#darwinConfigurations.my-mac.$1" --apply toString 2>"$T/err" || lasterr "$T/err"
}
before="$(q config.sc.installerRefreshHour)"
mkdir -p "$S6/roles"
printf '{ lib, ... }: { sc.installerRefreshHour = lib.mkDefault 17; }\n' > "$S6/roles/$role.nix"
is "roles/$role.nix replaces the role's module (the hour was $before)" "$(q config.sc.installerRefreshHour)" "17"
printf '{ "apps": { "common/Mine.dmg": { "url": "https://example.com/Mine.dmg" } } }\n' > "$S6/app-sources.json"
printf '{ "apps": {} }\n' > "$S6/hosts/my-mac/app-sources.json"
dir="$(q _module.specialArgs.repoSource)"
case "$dir" in /nix/store/*-fleet-app-manifests) ok "the installers read a manifest directory of the starter's" ;; *) bad "manifest directory: $dir" ;; esac
# Read through the evaluator, which builds the link farm to read it.
mf() {  # mf FILE: that file of the manifest directory
  "${NIX[@]}" eval --raw --override-input fleet "path:$X" \
    "path:$S6#darwinConfigurations.my-mac._module.specialArgs.repoSource" \
    --apply "d: builtins.readFile \"\${d}/$1\"" 2>"$T/err" || lasterr "$T/err"
}
is "fleet's curated list is in it" "$(mf app-sources.json)" "$(cat "$X/app-sources.json")"
is "the starter's app-sources.json is its custom layer" "$(mf app-sources.custom.json)" "$(cat "$S6/app-sources.json")"
is "hosts/my-mac/app-sources.json is the host's manifest" "$(mf hosts/my-mac/app-sources.json)" "$(cat "$S6/hosts/my-mac/app-sources.json")"
apps="$("${NIX[@]}" eval --json --override-input fleet "path:$X" "path:$S6#apps.aarch64-darwin" --apply builtins.attrNames 2>"$T/err")" || lasterr "$T/err"
case "$apps" in *'"darwin-rebuild"'*'"init"'*) ok "the starter re-exports fleet's darwin-rebuild and init" ;; *) bad "the starter's apps: $apps" ;; esac
# A module that reads a file of one host takes it from `hostDir`, which is the
# starter's folder for that host and not a path in fleet's tree (2026-12-26:
# the Claude skill keep-list of a host in a flake of its own was not applied).
sa() {  # sa ARG EXPR: EXPR applied to that module argument of the starter's host
  "${NIX[@]}" eval --raw --override-input fleet "path:$X" \
    "path:$S6#darwinConfigurations.my-mac._module.specialArgs.$1" --apply "$2" 2>"$T/err" || lasterr "$T/err"
}
is "hostDir is the starter's folder for the host" \
  "$(sa hostDir 'd: builtins.readFile (d + "/app-sources.json")')" "$(cat "$S6/hosts/my-mac/app-sources.json")"
# ./repos.json is named by the starter before it exists: fleet's list until
# then, the starter's from the moment it is written, for the modules as for
# clone-repos.
is "no repos.json yet: the modules read fleet's list" "$(sa reposFile builtins.readFile)" "$(cat "$X/repos.json")"
printf '{ "repos": { "common": { "mine": "https://example.com/mine.git" } } }\n' > "$S6/repos.json"
is "repos.json written: the modules read the starter's" "$(sa reposFile builtins.readFile)" "$(cat "$S6/repos.json")"
drv="$(starter "$S6")"
case "$drv" in /nix/store/*.drv) ok "... and the host still evaluates with it" ;; *) bad "the starter with its own repos.json: $drv" ;; esac

echo "================ 7. adopting single toggles: the terminal and tmux combinations (2026-12-11)"
# What a stranger meets who turns on one piece alone. Each variant is the
# starter's host with only the listed toggles set (a role of their own turns
# nothing on), evaluated once for everything this section reads: failed
# assertions, the warnings, the files home-manager writes and the zsh init.
# Every eval is bounded; with no perl to bound it the section is skipped.
combo() {  # combo NAME 'sc.features.x = true; ...': prints the result JSON
  local d="$T/combo-$1"
  cp -R "$W/template/starter" "$d"; chmod -R u+w "$d"
  cat > "$d/hosts/my-mac/default.nix" <<NIX
{ inputs, ... }: {
  imports = [ inputs.self.darwinModules.default ];
  sc.features = { $2 };
}
NIX
  perl -e 'alarm shift; exec @ARGV' 600 "${NIX[@]}" eval --json --override-input fleet "path:$X" \
    "path:$d#darwinConfigurations.my-mac" --apply 'sys: let
      c = sys.config;
      files = c.home-manager.users.you.home.file;
    in {
      failed = builtins.length (builtins.filter (a: !a.assertion) c.assertions);
      warnings = c.warnings;
      tmuxConf = files ? ".config/tmux/tmux.conf";
      tmuxText = if files ? ".config/tmux/tmux.conf" then files.".config/tmux/tmux.conf".text else "";
      zsh = c.home-manager.users.you.programs.zsh.initContent;
      pinned = { inherit (c.system.defaults.dock) persistent-apps persistent-others; };
      autohide = c.system.defaults.dock.autohide;
      copiesRules = builtins.match ".*agents/rules not copied.*"
        (builtins.replaceStrings [ "\n" ] [ " " ] (c.home-manager.users.you.home.activation.claudeDevAssets or { data = ""; }).data) != null;
    }' 2>"$T/err" || lasterr "$T/err"
}
j() { printf '%s' "$1" | jq -r "$2" 2>/dev/null; }
if ! command -v perl >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  printf '  SKIP  perl or jq is not available: the toggle combinations were not evaluated\n'
else
  # a. the hook without the flake's Terminal profile
  a="$(combo a 'terminalTmux = true; terminalProfile = false; remoteShell = false; claudeCode = false;')"
  is "tmux hook, no profile: 0 failed assertions" "$(j "$a" .failed)" "0"
  is "tmux hook, no profile: one warning" "$(j "$a" '.warnings | length')" "1"
  case "$(j "$a" '.warnings[0]')" in
    *terminalProfile*"Use Option as Meta key"*) ok "... it names both ways out (terminalProfile, the profile's own setting)" ;;
    *) bad "... it names both ways out: $(j "$a" '.warnings[0]')" ;;
  esac
  is "tmux hook, no profile: tmux.conf is deployed" "$(j "$a" .tmuxConf)" "true"
  case "$(j "$a" .tmuxText)" in *"split-window -h"*) ok "... with the Option-key bindings in it" ;; *) bad "... with the Option-key bindings in it" ;; esac
  is "tmux hook, no profile: the hook is the last line of the zsh init" \
    "$(j "$a" .zsh | grep -v '^[[:space:]]*$' | tail -1)" "unfunction _sc_terminal_tmux 2>/dev/null"

  # b. neither tmux user: the adopter's own tmux.conf is left alone
  b="$(combo b 'terminalTmux = false; remoteShell = false;')"
  is "no tmux toggle: 0 failed assertions" "$(j "$b" .failed)" "0"
  is "no tmux toggle: no tmux.conf is deployed" "$(j "$b" .tmuxConf)" "false"
  case "$(j "$b" .zsh)" in *_sc_terminal_tmux*) bad "no tmux toggle: the zsh init has the hook" ;; *) ok "no tmux toggle: the zsh init has no hook" ;; esac
  is "no tmux toggle: no warning" "$(j "$b" '.warnings | length')" "0"

  # c. the hook alone, with the profile: the quiet, complete pairing
  c="$(combo c 'terminalTmux = true; terminalProfile = true; remoteShell = false; claudeCode = false;')"
  is "tmux hook + profile, no remote shell, no Claude Code: 0 failed assertions" "$(j "$c" .failed)" "0"
  is "... no warning" "$(j "$c" '.warnings | length')" "0"
  is "... tmux.conf is deployed" "$(j "$c" .tmuxConf)" "true"

  # d. the phone route alone still gets the config its login agent relies on
  d="$(combo d 'terminalTmux = false; remoteShell = true;')"
  is "remote shell alone: 0 failed assertions" "$(j "$d" .failed)" "0"
  is "remote shell alone: tmux.conf is deployed (exit-empty off keeps the server up)" "$(j "$d" .tmuxConf)" "true"
  case "$(j "$d" .tmuxText)" in *"exit-empty off"*) ok "... with exit-empty off in it" ;; *) bad "... with exit-empty off in it" ;; esac

  # e. what `recommended` gives a stranger: the maintainer's pins and working
  # rules are the maintainer's (review, 2026-12-26)
  e="$(combo e 'macosDefaults = true; macosDock = true; claudeCode = true;')"
  is "the Dock toggle: 0 failed assertions" "$(j "$e" .failed)" "0"
  is "... sets how the Dock behaves" "$(j "$e" .autohide)" "true"
  is "... and pins nothing" "$(j "$e" '[.pinned[]] | unique | tostring')" "[null]"
  is "Claude Code without the hive: no agents or rules are copied" "$(j "$e" .copiesRules)" "false"
fi

echo "================ 8. the packages slice without this flake's overlay (2026-12-11)"
# `packages` names keychain-put and disclaim-exec, which only the overlay
# provides; a flake that takes the slice into its own pkgs must still evaluate,
# and with the overlay both helpers are in the list.
pk='{ root, overlay }: let
  system = "aarch64-darwin";
  stock = (builtins.getFlake ("path:" + toString root)).inputs.nixpkgs.legacyPackages.${system};
  withOverlay = stock.extend overlay;
  ev = pkgs: (stock.lib.evalModules { modules = [
    (root + "/hosts/common/sc.nix") (root + "/hosts/common/packages.nix")
    ({ lib, ... }: {
      options.assertions = lib.mkOption { type = lib.types.listOf lib.types.raw; default = [ ]; };
      options.warnings = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
      options.environment.systemPackages = lib.mkOption { type = lib.types.listOf lib.types.package; default = [ ]; };
      config._module.args.pkgs = pkgs;
    }) ]; }).config.environment.systemPackages;
  names = ps: map (p: p.pname or "") ps;
in {
  stock = builtins.elem "tmux" (names (ev stock));
  stockHasHelpers = builtins.any (n: n == "disclaim-exec" || n == "keychain-put") (names (ev stock));
  overlaid = builtins.filter (n: n == "disclaim-exec" || n == "keychain-put") (names (ev withOverlay));
}'
if ! command -v perl >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  printf '  SKIP  perl or jq is not available: the packages slice was not evaluated\n'
else
  r="$(perl -e 'alarm shift; exec @ARGV' 300 "${NIX[@]}" eval --impure --json --expr \
    "($pk) { root = $X; overlay = import $X/overlays/default.nix { labelPrefix = \"example\"; }; }" 2>"$T/err")" || lasterr "$T/err"
  is "the packages slice evaluates on a pkgs without the overlay" "$(j "$r" .stock)" "true"
  is "... and then lists neither helper" "$(j "$r" .stockHasHelpers)" "false"
  is "with the overlay both helpers are installed" "$(j "$r" '.overlaid | sort | join(",")')" "disclaim-exec,keychain-put"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
