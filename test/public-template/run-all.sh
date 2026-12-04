#!/usr/bin/env bash
# The published flake evaluates on its stand-ins alone (issue #301).
#
#   bash test/public-template/run-all.sh
#
# The public repository is this tree minus every "private" path of
# public-tree.json, with each "standins" source copied onto its target. The
# flake must evaluate there with nothing of the owner's: no registry, owner
# file, host folder, repos.json or the private work layer. This builds that tree under
# mktemp -d (private files are never copied into it, not even to be deleted)
# and evaluates the example host, then a consumer of the flake: the starter
# template wired to the scratch tree as its `fleet` input.
#
# checks.bootstrap-block is NOT evaluated here: scripts/bootstrap.sh's host
# block is the owner's until the export regenerates it from the stand-in
# registry (scripts/public-export.sh), so in this tree it is stale on
# purpose. checks.public-tree is not either: public-tree.json is private.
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

echo "================ 1. export the public tree with its stand-ins"
# In the exported tree itself the manifest is gone (it lists the private
# words) and the stand-ins are already in place: the tree is copied as it is.
if [ -f "$MANIFEST" ]; then
  jq -r '.private[]' "$MANIFEST" > "$T/private"
else
  printf '  SKIP  public-tree.json is not here (this is the exported tree): copied as it is\n'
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
is "no private path is in the export" "$leaked" ""

echo "================ 2. the example host evaluates"
names="$("${NIX[@]}" eval --json "path:$X#darwinConfigurations" --apply builtins.attrNames 2>"$T/err")" \
  || lasterr "$T/err"
is "the stand-in registry's hosts are the only ones" "$names" '["example"]'
drv="$("${NIX[@]}" eval --raw "path:$X#darwinConfigurations.example.system.drvPath" 2>"$T/err")" \
  || lasterr "$T/err"
case "$drv" in /nix/store/*.drv) ok "darwinConfigurations.example.system.drvPath" ;; *) bad "darwinConfigurations.example.system.drvPath: $drv" ;; esac

echo "================ 3. the bootstrap host block renders from the stand-in registry"
# The export's job (scripts/public-export.sh): render the published
# bootstrap.sh and put it in place, after which checks.bootstrap-block holds.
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

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
