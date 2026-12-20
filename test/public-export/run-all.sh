#!/usr/bin/env bash
# The offline contract for scripts/public-export.sh (issue #301).
#
#   bash test/public-export/run-all.sh
#
# The export is the one step between this private repository and a public
# one, so what it must never do is finish with a private path, a private word
# or this repository's address in what it wrote, or commit as anyone but the
# public handle. Every case runs the real script against a scratch git
# repository with invented hosts, users and accounts, and a flake with no
# inputs that renders the bootstrap host block the way the real one does
# (packages.<system>.bootstrap.text, checks.<system>.bootstrap-block throwing
# when the block is stale), so the real nix evaluates and builds it in
# seconds. The real repository's export is the integrator's run, not this
# suite.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
yes_()  { if "$@"; then ok "$TITLE"; else bad "$TITLE"; fi; }

if ! command -v nix >/dev/null 2>&1; then
  echo "SKIP: nix is not on PATH; the export renders and evaluates with it"
  exit 77
fi

# ── The fixture: a private repository with one invented host ────────────────
S="$T/src"
g() { git -C "$S" -c user.name=t -c user.email=t@example.test -c commit.gpgsign=false "$@"; }
fixture() {
  rm -rf "$S"; mkdir -p "$S/scripts/lib" "$S/hosts/wyvern" "$S/notes" "$S/template/hosts/example" "$S/docs"
  cp "$W/scripts/public-export.sh" "$W/scripts/public-tree-check.sh" "$S/scripts/"
  cp "$W/scripts/lib/public-tree-words.nix" "$W/scripts/lib/public-tree-words-for.nix" "$S/scripts/lib/"
  cat > "$S/hosts/registry.nix" <<'NIX'
{ wyvern = { role = "personal"; system = "aarch64-darwin"; user = "drakemaster";
             claudeAccount = "drake.claude@example.test"; personalAccount = "drake.home@example.test"; }; }
NIX
  cat > "$S/hosts/owner.nix" <<'NIX'
{ workAccount = "drake@acmecorp.test"; repoDir = "Github/system-config";
  repoUrl = "git@github.com:someone/private-config.git"; }
NIX
  printf '# the host layer of drakemaster\n{ }\n' > "$S/hosts/wyvern/default.nix"
  printf 'wyvern is the Mac of drakemaster at acmecorp\n' > "$S/notes/diary.md"
  cat > "$S/template/registry.nix" <<'NIX'
{ example = { role = "personal"; system = "aarch64-darwin"; user = "you";
              claudeAccount = "you@example.com"; personalAccount = "you.home@example.com"; }; }
NIX
  cat > "$S/template/owner.nix" <<'NIX'
{ workAccount = "you@work.example.com"; repoDir = "Github/fleet";
  repoUrl = "git@github.com:testowner/fleet.git"; }
NIX
  printf '# an example host layer\n{ }\n' > "$S/template/hosts/example/default.nix"
  cat > "$S/scripts/bootstrap.sh" <<'SH'
#!/usr/bin/env bash
echo "bootstrapping"
# BEGIN host registry
KNOWN_HOSTS="wyvern"
EXPECTED_USER="drakemaster"
REPO_URL_DEFAULT="git@github.com:someone/private-config.git"
# END host registry
HINT="README, 'Adding a machine' (https://github.com/someone/private-config#adding-a-machine)."
echo done
SH
  chmod +x "$S/scripts/bootstrap.sh"
  printf 'clone_url() { nix eval --raw --file "$REPO/hosts/owner.nix" repoUrl; }\n' > "$S/scripts/fresh-mac-vm.sh"
  printf 'MIT, (c) the fleet authors\n' > "$S/LICENSE"
  printf 'A public guide.\n' > "$S/docs/guide.md"
  # The same render the real flake does: everything outside the markers is
  # the file byte for byte, and the check throws when the two differ.
  cat > "$S/flake.nix" <<'NIX'
{
  outputs = { self }: let
    registry = import ./hosts/registry.nix;
    owner = import ./hosts/owner.nix;
    names = builtins.attrNames registry;
    sys = "aarch64-darwin";
    lines = [
      ''KNOWN_HOSTS="${builtins.concatStringsSep " " names}"''
      ''EXPECTED_USER="${(registry.${builtins.head names}).user}"''
      ''REPO_URL_DEFAULT="${owner.repoUrl}"''
    ];
    source = builtins.readFile ./scripts/bootstrap.sh;
    parts = builtins.filter builtins.isString (builtins.split "# BEGIN host registry\n|# END host registry\n" source);
    text = builtins.elemAt parts 0 + "# BEGIN host registry\n"
      + builtins.concatStringsSep "" (map (l: l + "\n") lines)
      + "# END host registry\n" + builtins.elemAt parts 2;
    drv = name: derivation { inherit name; system = sys; builder = "/bin/sh"; args = [ "-c" "echo ok > $out" ]; };
  in {
    darwinConfigurations = builtins.mapAttrs (n: _: { system.drvPath = (drv "host-${n}").drvPath; }) registry;
    packages.${sys}.bootstrap = { inherit text; };
    checks.${sys}.bootstrap-block =
      if text == source then drv "bootstrap-block" else throw "scripts/bootstrap.sh: its host block is stale";
  };
}
NIX
  printf '{"nodes":{"root":{}},"root":"root","version":7}\n' > "$S/flake.lock"
  manifest '{ "template/registry.nix": "hosts/registry.nix", "template/owner.nix": "hosts/owner.nix", "template/hosts/example/": "hosts/example/" }'
  : > "$S/public-tree.baseline"
  git init -q -b main "$S"; g add -A; g commit -q -m fixture
}
manifest() {   # manifest <standins JSON, or "none">
  if [ "$1" = none ]; then extra=""; else extra=", \"standins\": $1"; fi
  cat > "$S/public-tree.json" <<JSON
{ "private": [ "hosts/registry.nix", "hosts/owner.nix", "hosts/wyvern/", "notes/diary.md" ],
  "words": [ "acmecorp" ]$extra }
JSON
}
recommit() { g add -A; g commit -q -m change; }
O="$T/out"
export_() { rm -rf "$O"; out="$(bash "$S/scripts/public-export.sh" "$@" "$O" 2>&1)"; rc=$?; }

echo "================ 1. a clean export"
fixture; export_
is     "passes"                               "$rc" "0"
says   "summarises the files"                 "$out" "files:"
says   "with no mention"                      "$out" "0 name the owner (0 mentions)"
says   "and its one host evaluated"           "$out" "hosts:     1 evaluated"
# Built on the fixture's system (aarch64-darwin), evaluated on any other:
# the check throws at evaluation when the block is stale.
says   "and the block check ran"              "$out" "checks.bootstrap-block "
saysnt "and passed"                           "$out" "FAILED"
TITLE="the private host folder is gone";      yes_ test ! -e "$O/hosts/wyvern"
TITLE="the private file is gone";             yes_ test ! -e "$O/notes/diary.md"
TITLE="the manifest is gone";                 yes_ test ! -e "$O/public-tree.json"
TITLE="the baseline is gone";                 yes_ test ! -e "$O/public-tree.baseline"
TITLE="the registry is the stand-in";         yes_ cmp -s "$O/hosts/registry.nix" "$S/template/registry.nix"
TITLE="the owner file is the stand-in";       yes_ cmp -s "$O/hosts/owner.nix" "$S/template/owner.nix"
TITLE="a directory stand-in is copied";       yes_ cmp -s "$O/hosts/example/default.nix" "$S/template/hosts/example/default.nix"
TITLE="the stand-ins' sources stay";          yes_ test -f "$O/template/registry.nix"
TITLE="no .git without --commit";             yes_ test ! -e "$O/.git"
TITLE="bootstrap.sh stays executable";        yes_ test -x "$O/scripts/bootstrap.sh"
TITLE="no flake.lock was rewritten";          yes_ cmp -s "$O/flake.lock" "$S/flake.lock"
boot="$(cat "$O/scripts/bootstrap.sh")"
says   "the block names the stand-in host"    "$boot" 'KNOWN_HOSTS="example"'
says   "and its user"                         "$boot" 'EXPECTED_USER="you"'
says   "and the public address, from the stand-in owner file" "$boot" 'REPO_URL_DEFAULT="git@github.com:testowner/fleet.git"'
says   "the hint outside the block names the public repository" "$boot" "https://github.com/testowner/fleet#adding-a-machine"
says   "the rest of the script is kept"       "$boot" 'echo done'
says   "fresh-mac-vm is left as it was: it reads repoUrl when it runs" "$(cat "$O/scripts/fresh-mac-vm.sh")" 'hosts/owner.nix'
saysnt "nothing names the private repository" "$(grep -r -F 'someone/private-config' "$O")" "private-config"
saysnt "nothing names the private host"       "$(grep -r -i -F 'wyvern' "$O")" "wyvern"

echo "================ 2. OUT_DIR must be new or empty"
mkdir -p "$O"; printf 'x\n' > "$O/keep"
out="$(bash "$S/scripts/public-export.sh" "$O" 2>&1)"; rc=$?
is     "a non-empty directory is refused"     "$rc" "2"
says   "and says why"                         "$out" "is not empty"
TITLE="its file is untouched";                yes_ test -f "$O/keep"
rm -rf "$O"; mkdir -p "$O"
out="$(bash "$S/scripts/public-export.sh" "$O" 2>&1)"; rc=$?
is     "an empty directory is used"           "$rc" "0"
rm -rf "$O"; printf 'x\n' > "$O"
out="$(bash "$S/scripts/public-export.sh" "$O" 2>&1)"; rc=$?
is     "a file is refused"                    "$rc" "2"
rm -f "$O"

echo "================ 3. a private word in a public file fails the export"
fixture; printf 'measured on the Mac of drakemaster\n' >> "$S/docs/guide.md"; recommit; export_
is     "fails"                                "$rc" "1"
says   "names the file"                       "$out" "docs/guide.md"
saysnt "never prints the line"                "$out" "measured on the Mac"
says   "and commits nothing"                  "$out" "nothing was committed"
TITLE="leaves the export for inspection";     yes_ test -f "$O/docs/guide.md"
printf 'reach it at hop.AcmeCorp.example\n' > "$S/docs/guide.md"; recommit; export_
is     "a manifest word fails too, in any case" "$rc" "1"

echo "================ 3b. something shaped like a credential fails the export"
# No word names it, so the word check passes; the shape is what is refused.
# The strings are built from two pieces so this file holds none whole.
fixture; printf 'token: %s%s\n' 'ghp_' '0123456789abcdefghijklmnopqrstuvwxyzAB' >> "$S/docs/guide.md"; recommit; export_
is     "a GitHub token fails"                 "$rc" "1"
says   "names the file and the shape"         "$out" "docs/guide.md holds what looks like a credential (GitHub token)"
saysnt "never prints the token"               "$out" "0123456789abcdefghijklmnopqrstuvwxyzAB"
says   "and commits nothing"                  "$out" "nothing was committed"
fixture; printf '%s%s PRIVATE KEY-----\n' '-----BEGIN' ' OPENSSH' > "$S/docs/key.txt"; g add -A; recommit; export_
is     "a private key block fails"            "$rc" "1"
says   "names it"                             "$out" "docs/key.txt holds what looks like a credential (private key block)"
fixture; printf 'id %s%s here\n' 'AKIA' 'ABCDEFGHIJKLMNOP' >> "$S/docs/guide.md"; recommit; export_
is     "an AWS access key id fails"           "$rc" "1"
# The kinds this repository's own secrets take (a cache token is a web token).
fixture; printf 'cache: %s%s.%s%s.%s\n' 'ey' 'JhbGciOiJIUzI1NiJ9' 'ey' 'JzdWIiOiJ4eHh4In0' 'c2lnbmF0dXJlLWhlcmU' >> "$S/docs/guide.md"; recommit; export_
is     "a web token fails"                    "$rc" "1"
says   "names its shape"                      "$out" "(JSON web token)"
fixture; printf 'key %s%s\n' 'tskey-' 'auth-kABCDEF1CNTRL' >> "$S/docs/guide.md"; recommit; export_
is     "a mesh key fails"                     "$rc" "1"
fixture; printf 'k %s%s\n' 'glpat-' 'ABCDEFGHIJKLMNOPQRST' >> "$S/docs/guide.md"; recommit; export_
is     "a GitLab token fails"                 "$rc" "1"
fixture; printf 'the word AKIA alone, and ghp_short, are not credentials\n' >> "$S/docs/guide.md"; recommit; export_
is     "a prefix alone passes"                "$rc" "0"

echo "================ 4. --rev exports an earlier commit"
fixture; good="$(g rev-parse HEAD)"; printf 'drakemaster\n' >> "$S/docs/guide.md"; recommit
export_ --rev "$good"
is     "the commit before the word passes"    "$rc" "0"
says   "and names the commit"                 "$out" "$good"
printf 'drakemaster\n' > "$S/docs/uncommitted.md"; export_
is     "HEAD with the word fails"             "$rc" "1"
TITLE="an uncommitted file never leaves";     yes_ test ! -e "$O/docs/uncommitted.md"
rm -f "$S/docs/uncommitted.md"
export_ --rev no-such-rev
is     "an unknown revision is a usage error" "$rc" "2"

echo "================ 5. the stand-ins are a contract"
fixture; manifest none; recommit; export_
is     "no \"standins\" key is an error"      "$rc" "2"
says   "naming the key"                       "$out" '"standins"'
manifest '{ "template/missing.nix": "hosts/registry.nix" }'; recommit; export_
is     "a missing source is an error"         "$rc" "2"
says   "naming it"                            "$out" "template/missing.nix"
manifest '{ "template/registry.nix": "docs/guide.md" }'; recommit; export_
is     "a target already in the public tree is refused" "$rc" "2"
says   "naming it"                            "$out" "docs/guide.md"
manifest '{ "template/hosts/example/": "hosts/example" }'; recommit; export_
is     "a directory onto a file is refused"   "$rc" "2"
manifest '{ "template/registry.nix": "../escape.nix" }'; recommit; export_
is     "a target outside the tree is refused" "$rc" "2"
TITLE="and nothing was written there";        yes_ test ! -e "$T/escape.nix"
manifest '{ "hosts/wyvern/": "hosts/example/" }'; recommit; export_
is     "a private source is missing in the public tree" "$rc" "2"
says   "naming it"                            "$out" "hosts/wyvern/"
manifest '{ "template/owner.nix": "hosts/owner.nix" }'; recommit; export_
is     "without a stand-in registry the export fails" "$rc" "1"
says   "and says what is missing"             "$out" "hosts/registry.nix"

echo "================ 6. the repository's address"
fixture; printf 'See someone/private-config for the source.\n' >> "$S/docs/guide.md"; recommit; export_
is     "a public file still naming the private repository fails" "$rc" "1"
says   "naming the file"                      "$out" "docs/guide.md"
fixture; perl -pi -e 's#someone/private-config#other/thing#g' "$S/scripts/bootstrap.sh"; recommit; export_
is     "a declared file that no longer names it is a stale entry" "$rc" "2"
says   "naming it"                            "$out" "scripts/bootstrap.sh"
fixture; printf '{ workAccount = "you@work.example.com"; repoDir = "x"; repoUrl = "https://github.com/someone/private-config"; }\n' > "$S/template/owner.nix"
recommit; export_
is     "a stand-in owner file with the private address fails, whatever the URL's form" "$rc" "1"
says   "and says so"                          "$out" "names the private repository's address"
fixture; printf '{ workAccount = "you@work.example.com"; repoDir = "x"; repoUrl = "https://github.com/testowner/fleet.git/"; }\n' > "$S/template/owner.nix"
recommit; export_
is     "an https address works as well as ssh" "$rc" "0"
says   "bootstrap's hint names it"            "$(cat "$O/scripts/bootstrap.sh")" 'github.com/testowner/fleet#adding-a-machine'

echo "================ 7. a stale block in the export fails its check"
# A stand-in registry whose block the export did not render: the flake's
# check is what fails, as it would in the public repository's own CI.
fixture
perl -0pi -e 's/packages\.\$\{sys\}\.bootstrap = \{ inherit text; \};/packages.\${sys}.bootstrap = { text = source; };/' "$S/flake.nix"
grep -q 'text = source' "$S/flake.nix" || bad "the fixture's render was not replaced"
recommit; export_
is     "fails"                                "$rc" "1"
says   "naming the check"                     "$out" "bootstrap-block fails"

echo "================ 8. --commit: one commit by the public handle, nothing else"
fixture
# A caller's configuration that would leak a private address, sign, or run a
# hook: none of it may reach the export's commit.
mkdir -p "$T/hooks"; printf '#!/bin/sh\necho hooked >> "%s/hooked"\nexit 1\n' "$T" > "$T/hooks/pre-commit"
chmod +x "$T/hooks/pre-commit"
cat > "$T/gitconfig" <<EOF
[user]
	name = Private Person
	email = private@acmecorp.test
[commit]
	gpgsign = true
[core]
	hooksPath = $T/hooks
EOF
rm -rf "$O"
out="$(GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_AUTHOR_EMAIL=env@acmecorp.test bash "$S/scripts/public-export.sh" --commit "$O" 2>&1)"; rc=$?
is     "passes"                               "$rc" "0"
G() { git -C "$O" "$@"; }
NOREPLY="testowner@users.noreply.github.com"
is     "one commit"                           "$(G rev-list --count HEAD 2>&1)" "1"
is     "on main"                              "$(G symbolic-ref --short HEAD 2>&1)" "main"
is     "authored by the noreply address of the stand-in owner file's repoUrl owner" "$(G log -1 --format='%an <%ae>')" "testowner <$NOREPLY>"
is     "and committed by it"                  "$(G log -1 --format='%cn <%ce>')" "testowner <$NOREPLY>"
is     "the subject"                          "$(G log -1 --format=%s)" "fleet: initial public release"
says   "the trailer"                          "$(G log -1 --format=%B)" "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
is     "no remote"                            "$(G remote)" ""
is     "a clean tree: every file committed"   "$(G status --porcelain)" ""
is     "dated in UTC, not the caller's zone" "$(G log -1 --format=%ad --date=format:%z)" "+0000"
is     "unsigned"                             "$(G log -1 --format=%G?)" "N"
TITLE="no hook ran";                          yes_ test ! -e "$T/hooked"
# The handle is not written in the script (2026-12-13): PUBLIC_COMMIT_NAME wins
# over the repoUrl's owner part.
rm -rf "$O"
out="$(PUBLIC_COMMIT_NAME=otherhandle GIT_CONFIG_GLOBAL="$T/gitconfig" bash "$S/scripts/public-export.sh" --commit "$O" 2>&1)"; rc=$?
is     "PUBLIC_COMMIT_NAME: passes"           "$rc" "0"
is     "PUBLIC_COMMIT_NAME: it is the author" "$(G log -1 --format='%an <%ae>')" "otherhandle <otherhandle@users.noreply.github.com>"
is     "the repository's own config names no one" "$(grep -c -i -E 'private|acmecorp' "$O/.git/config")" "0"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
