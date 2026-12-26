#!/usr/bin/env bash
# fleet-init, offline, against a fixture catalogue shaped as the flake's
# `fleetCatalogue` output (contract 1 of the round-3 brief) and the starter
# template of this checkout. Every flake it writes is in a scratch directory;
# nothing is switched and no real flake is touched.
#
#   bash test/fleet-init/run-all.sh
#
# Covers: the presets, --enable/--disable, the requires closure in both
# directions, unknown names refused, a re-run that changes nothing, a re-run
# that edits only the block, an existing flake gaining a host, the
# interactive path driven by piped input, and a /bin/bash 3.2 parse.
#
# With FLEET_INIT_EVAL=1 it also evaluates a written flake against this
# checkout (needs the real catalogue and sc.apps.skip in the tree).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FI="$W/scripts/fleet-init.sh"
CAT="$W/test/fleet-init/catalogue.json"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in output)"; printf '%s\n' "$2" | sed 's/^/        | /' | tail -15 ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 ('$3' is in output)" ;; *) ok "$1" ;; esac; }
# A scratch git identity and no global config, so nothing of the account's
# own is read or written; the email and name are passed explicitly.
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
printf '[user]\n\tname = Test\n\temail = owner@example.com\n' >"$T/gitconfig"
export FLEET_INIT_NO_LOCK=1

fi_run() {  # fi_run DIR ARGS...: fleet-init with the fixture; prints, returns its status
  local d=$1; shift
  /bin/bash "$FI" --dir "$d" --host testhost --catalogue "$CAT" --email owner@example.com --name "Test Owner" "$@" 2>&1
}
feat() {  # feat DIR NAME: true or false as the block says, "absent" when it does not name it
  local v
  v=$(sed -nE "s/^[[:space:]]*sc\.features\.$2 = (true|false);.*/\1/p" "$1/hosts/testhost/default.nix" 2>/dev/null)
  printf '%s' "${v:-absent}"
}
skips() { sed -n 's/^[[:space:]]*sc\.apps\.skip = \[\(.*\)\];/\1/p' "$1/hosts/testhost/default.nix" | sed 's/^ *//;s/ *$//'; }

echo "== bash 3.2 parse =="
if /bin/bash -n "$FI"; then ok "/bin/bash -n"; else bad "/bin/bash -n"; fi
case "$(/bin/bash --version | head -1)" in *"version 3."*) ok "/bin/bash is 3.x here" ;; *) ok "/bin/bash is not 3.x on this Mac (parse checked anyway)" ;; esac
# The constructs bash 3.2 lacks, outside comments.
if grep -vE '^[[:space:]]*#' "$FI" | grep -nE 'declare -A|local -A|mapfile|readarray|\$\{[A-Za-z_]+,,|\$\{[A-Za-z_]+\^\^|\|&|;;&' >/dev/null; then
  bad "no bash 4 constructs"; else ok "no bash 4 constructs"; fi

echo "== a new flake from the template, preset minimal =="
D="$T/minimal"
out=$(fi_run "$D" --preset minimal --yes); rc=$?
is "exit 0" "$rc" "0"
says "it names the preset" "$out" "from preset minimal"
for f in flake.nix registry.nix owner.nix hosts/testhost/default.nix hosts/testhost/home.nix; do
  [ -f "$D/$f" ] && ok "wrote $f" || bad "wrote $f"
done
[ -d "$D/hosts/my-mac" ] && bad "hosts/my-mac renamed" || ok "hosts/my-mac renamed"
is "watchIdSudo on" "$(feat "$D" watchIdSudo)" true
# A line for each feature that is off made the documentation's "add this line"
# a second definition, and a false there beat every role file (2026-12-26).
is "off, and on by fleet's default: named" "$(feat "$D" appInstallers)" false
is "off, as it is by default: not named" "$(feat "$D" codexCli)" absent
is "nothing else is written" "$(grep -c '^  sc\.features\.' "$D/hosts/testhost/default.nix")" 2
is "no apps skipped beyond the off-by-default one" "$(skips "$D")" '"Zoom"'
grep -q '^  testhost = {' "$D/registry.nix" && ok "registry names testhost" || bad "registry names testhost"
grep -q "user = \"$(id -un)\";" "$D/registry.nix" && ok "registry user is this account" || bad "registry user is this account"
grep -q 'claudeAccount = "owner@example.com";' "$D/registry.nix" && ok "registry email from --email" || bad "registry email from --email"
trole=$(sed -nE 's/^[[:space:]]*role[[:space:]]*=[[:space:]]*"([a-z0-9-]+)".*/\1/p' "$W/template/starter/registry.nix" | head -1)
grep -q "role = \"$trole\";" "$D/registry.nix" && ok "registry role is the template's ($trole)" || bad "registry role is the template's ($trole)"
grep -q 'name  = "Test Owner";' "$D/owner.nix" && ok "owner git name from --name" || bad "owner git name from --name"
grep -q 'inputs.fleet.url = "github:ayush5harma/fleet";' "$D/flake.nix" && ok "fleet input as the template says" || bad "fleet input as the template says"
[ -d "$D/.git" ] && ok "a git repository" || bad "a git repository"
is "every file tracked" "$(git -C "$D" status --porcelain | grep -c '^??')" 0
# The block sits inside the module's attribute set, before its closing brace.
is "block before the first closing brace" \
  "$(awk '/# END fleet-init choices/{e=NR} /^}[[:space:]]*$/ && !c {c=NR} END {print (e && e < c) ? "yes" : "no"}' "$D/hosts/testhost/default.nix")" yes
is "imports kept" "$(grep -c "^  imports = \[ inputs.self.darwinModules.default \];" "$D/hosts/testhost/default.nix")" 1

echo "== preset everything, --fleet =="
D="$T/everything"
out=$(fi_run "$D" --preset everything --fleet path:/tmp/fleet-under-test --yes); rc=$?
is "exit 0" "$rc" "0"
for f in appInstallers codexCli antigravityCli icloudFiling icloudMirror messagesBackup tailscale watchIdSudo; do
  is "$f on" "$(feat "$D" "$f")" true
done
grep -q 'inputs.fleet.url = "path:/tmp/fleet-under-test";' "$D/flake.nix" && ok "--fleet rewrites the input" || bad "--fleet rewrites the input"
says "the next step runs the lock-pinned fleet" "$out" "sudo nix run $D#darwin-rebuild -- switch --flake $D#testhost"

echo "== no preset and no block: recommended =="
D="$T/recommended"
out=$(fi_run "$D" --yes); rc=$?
is "exit 0" "$rc" "0"
is "codexCli on" "$(feat "$D" codexCli)" true
is "tailscale off" "$(feat "$D" tailscale)" absent

echo "== --enable pulls in what it requires, with a note =="
D="$T/requires"
out=$(fi_run "$D" --preset minimal --enable messagesBackup --yes); rc=$?
is "exit 0" "$rc" "0"
is "messagesBackup on" "$(feat "$D" messagesBackup)" true
is "icloudMirror on (required)" "$(feat "$D" icloudMirror)" true
is "icloudFiling on (required by the required)" "$(feat "$D" icloudFiling)" true
says "a note names why" "$out" "icloudMirror (messagesBackup requires it)"

echo "== --disable takes down what requires it =="
D="$T/disable"
out=$(fi_run "$D" --preset everything --disable icloudFiling,tailscale --yes); rc=$?
is "exit 0" "$rc" "0"
is "icloudFiling off" "$(feat "$D" icloudFiling)" false
is "icloudMirror off (it requires icloudFiling)" "$(feat "$D" icloudMirror)" false
is "messagesBackup off (transitively)" "$(feat "$D" messagesBackup)" false
is "tailscale off" "$(feat "$D" tailscale)" false
is "codexCli still on" "$(feat "$D" codexCli)" true
says "a note names why" "$out" "icloudMirror (it requires icloudFiling)"

echo "== --enable X --disable a requirement of X is refused =="
D="$T/conflict"
out=$(fi_run "$D" --preset minimal --enable icloudMirror --disable icloudFiling --yes); rc=$?
is "exit 2" "$rc" "2"
says "it names both" "$out" "--enable icloudMirror requires icloudFiling"
[ -e "$D" ] && bad "nothing written" || ok "nothing written"

echo "== unknown names are refused before anything is written =="
D="$T/unknown"
out=$(fi_run "$D" --enable nosuchthing --yes); rc=$?
is "unknown feature: exit 2" "$rc" "2"
says "it names the feature" "$out" "unknown feature(s): nosuchthing"
out=$(fi_run "$D" --disable alsono,codexCli --yes); rc=$?
is "unknown in --disable: exit 2" "$rc" "2"
out=$(fi_run "$D" --skip-apps "Firefox,Netscape" --yes); rc=$?
is "unknown app: exit 2" "$rc" "2"
says "it names the app" "$out" "'Netscape'"
out=$(fi_run "$D" --preset huge --yes); rc=$?
is "unknown preset: exit 2" "$rc" "2"
says "it lists the presets" "$out" "minimal"
out=$(fi_run "$D" --frobnicate --yes); rc=$?
is "unknown flag: exit 2" "$rc" "2"
out=$(/bin/bash "$FI" --dir "$D" --host 'bad_name!' --catalogue "$CAT" --yes 2>&1); rc=$?
is "a host that is not a hostname: exit 2" "$rc" "2"
[ -e "$D" ] && bad "nothing written for any of them" || ok "nothing written for any of them"
mkdir -p "$T/notaflake"; : >"$T/notaflake/stray.txt"
out=$(fi_run "$T/notaflake" --yes); rc=$?
is "a non-empty directory that is no flake: exit 1" "$rc" "1"

echo "== --skip-apps, names with spaces =="
D="$T/apps"
out=$(fi_run "$D" --preset recommended --skip-apps "Visual Studio Code, Firefox" --yes); rc=$?
is "exit 0" "$rc" "0"
is "skip list sorted, quoted" "$(skips "$D")" '"Firefox" "Visual Studio Code" "Zoom"'

echo "== a re-run with the same choice changes nothing =="
D="$T/apps"
before=$(cd "$D" && find . -path ./.git -prune -o -type f -print | sort | xargs cksum)
out=$(fi_run "$D" --preset recommended --skip-apps "Visual Studio Code, Firefox" --yes); rc=$?
is "exit 0" "$rc" "0"
says "it says unchanged" "$out" "unchanged"
after=$(cd "$D" && find . -path ./.git -prune -o -type f -print | sort | xargs cksum)
is "every file byte-identical" "$after" "$before"
out=$(fi_run "$D" --yes); rc=$?
is "a bare re-run: exit 0" "$rc" "0"
says "a bare re-run starts from the block: unchanged" "$out" "unchanged"
after=$(cd "$D" && find . -path ./.git -prune -o -type f -print | sort | xargs cksum)
is "still byte-identical" "$after" "$before"

echo "== a re-run edits only the block =="
D="$T/apps"
F="$D/hosts/testhost/default.nix"
printf '# my own line at the end\n' >>"$F"
awk '{ print } !d && /^\{ inputs, \.\.\. \}: \{$/ { print "  # my own line at the top"; d = 1 }' "$F" >"$T/f" && cat "$T/f" >"$F"
grep -q 'my own line at the top' "$F" && ok "added a line of my own above the block" || bad "added a line of my own above the block"
outside_before=$(awk '/# BEGIN fleet-init choices/{p=1} !p{print} /# END fleet-init choices/{p=0}' "$F")
out=$(fi_run "$D" --enable tailscale --yes); rc=$?
is "exit 0" "$rc" "0"
is "tailscale on" "$(feat "$D" tailscale)" true
is "codexCli kept from the block" "$(feat "$D" codexCli)" true
is "the skip list kept from the block" "$(skips "$D")" '"Firefox" "Visual Studio Code" "Zoom"'
outside_after=$(awk '/# BEGIN fleet-init choices/{p=1} !p{print} /# END fleet-init choices/{p=0}' "$F")
is "every line outside the block unchanged" "$outside_after" "$outside_before"
is "one block" "$(grep -c 'BEGIN fleet-init choices' "$F")" 1
# A hand edit inside the block is the next run's start: a line added, with a
# note beside it, and the skip list written over several lines (it was dropped,
# which installed the apps again; review, 2026-12-26).
awk '/END fleet-init choices/ { print "  sc.features.antigravityCli = true;   # mine; not theirs" }
  /sc\.apps\.skip/ { print "  sc.apps.skip = ["; print "    \"Firefox\"  # slow; and old"; print "    \"Visual Studio Code\""; print "    \"Zoom\""; print "  ];"; next } { print }' "$F" >"$T/f" && cat "$T/f" >"$F"
out=$(fi_run "$D" --yes); rc=$?
is "hand-edited block: exit 0" "$rc" "0"
is "the hand edit is kept" "$(feat "$D" antigravityCli)" true
is "a skip list over several lines is kept" "$(skips "$D")" '"Firefox" "Visual Studio Code" "Zoom"'
# A line it cannot keep stops it, with the file as it was.
cp "$F" "$T/keep.nix"
awk '/END fleet-init choices/ { print "  sc.features.codexCli = lib.mkForce true;" } { print }' "$T/keep.nix" >"$F"; cp "$F" "$T/odd.nix"
out=$(fi_run "$D" --yes); rc=$?
is "a line it did not write, inside the block: exit 1" "$rc" "1"
says "it names the line" "$out" "sc.features.codexCli = lib.mkForce true;"
says "and where to put it" "$out" "Move it below"
cmp -s "$F" "$T/odd.nix" && ok "the file is as it was" || bad "the file is as it was"
cp "$T/keep.nix" "$F"
# A toggle set outside the block is the owner's: never written a second time.
awk '{ print } /END fleet-init choices/ { print "  sc.features.tailscale = false;" }' "$T/keep.nix" | sed '/BEGIN fleet-init/,/END fleet-init/{ /features.tailscale/d; }' >"$F"
out=$(fi_run "$D" --yes); rc=$?
is "a toggle below the block: exit 0" "$rc" "0"
is "it stays the only definition" "$(grep -c '^  sc.features.tailscale' "$F")" 1
out=$(fi_run "$D" --enable tailscale --yes)
says "asked for otherwise, it says where to change it" "$out" "sets sc.features.tailscale below"
is "and still writes no second one" "$(grep -c '^  sc.features.tailscale' "$F")" 1
if command -v nix-instantiate >/dev/null 2>&1; then nix-instantiate --parse "$F" >/dev/null 2>&1 && ok "the file parses" || bad "the file parses"; fi
cp "$T/keep.nix" "$F"
# --preset starts over.
out=$(fi_run "$D" --preset minimal --yes)
is "--preset minimal resets codexCli" "$(feat "$D" codexCli)" false
is "--preset leaves the app choice alone" "$(skips "$D")" '"Firefox" "Visual Studio Code" "Zoom"'

echo "== a feature the catalogue dropped leaves the block =="
D="$T/apps"; F="$D/hosts/testhost/default.nix"
awk '{ print } /^  sc\.features\.tailscale = / { print "  sc.features.retiredThing = true;" }' "$F" >"$T/f" && cat "$T/f" >"$F"
grep -q retiredThing "$F" && ok "planted a retired feature" || bad "planted a retired feature"
out=$(fi_run "$D" --yes)
says "it says so" "$out" "dropping sc.features.retiredThing"
grep -q retiredThing "$F" && bad "dropped from the block" || ok "dropped from the block"

echo "== an existing flake gains a host (registry entry and folder) =="
D="$T/minimal"
out=$(/bin/bash "$FI" --dir "$D" --host second-mac --catalogue "$CAT" --email owner@example.com --name "Test Owner" --preset everything --yes 2>&1); rc=$?
is "exit 0" "$rc" "0"
grep -q '^  second-mac = {' "$D/registry.nix" && ok "registry gained second-mac" || bad "registry gained second-mac"
grep -q '^  testhost = {' "$D/registry.nix" && ok "testhost entry kept" || bad "testhost entry kept"
is "registry still ends with its brace" "$(tail -1 "$D/registry.nix")" "}"
[ -f "$D/hosts/second-mac/default.nix" ] && ok "hosts/second-mac/default.nix" || bad "hosts/second-mac/default.nix"
grep -q 'sc.features.tailscale = true;' "$D/hosts/second-mac/default.nix" && ok "its block" || bad "its block"
is "testhost's block untouched" "$(feat "$D" tailscale)" absent
is "the new files are tracked" "$(git -C "$D" status --porcelain | grep -c '^??')" 0

echo "== --dir with . and .. is written as a plain repoDir =="
# The first starter-e2e run (2026-12-05) passed a checkout-relative
# '<ws>/../my-macs'; owner.nix got 'work/.../../my-macs' and the validator
# stopped the switch.
mkdir -p "$T/home/work/a"
out=$(HOME="$T/home" fi_run "$T/home/work/a/.././/my-macs/." --preset minimal --yes); rc=$?
is "exit 0" "$rc" "0"
is "repoDir has no . or .." "$(sed -n 's/^ *repoDir *= *"\(.*\)";.*/\1/p' "$T/home/work/my-macs/owner.nix" 2>/dev/null)" "work/my-macs"
out=$(HOME="$T/home" fi_run "$T/home/my macs" --preset minimal --yes); rc=$?
is "a name owner.nix cannot carry: exit 2" "$rc" "2"
[ -e "$T/home/my macs" ] && bad "nothing written for it" || ok "nothing written for it"
out=$(HOME="$T/home" fi_run "$T/elsewhere" --preset minimal --yes)
says "outside the home folder: repoDir is said to be a placeholder" "$out" "repoDir = Github/my-macs is a PLACEHOLDER"
grep -q 'repoDir .*# PLACEHOLDER' "$T/elsewhere/owner.nix" && ok "and marked in owner.nix" || bad "and marked in owner.nix"
out=$(HOME="$T/home" GIT_CONFIG_GLOBAL="$T/no-gitconfig" fi_run "$T/home/fresh" --preset minimal --yes)
is "a Mac with no git identity: the folder has one" "$(git -C "$T/home/fresh" config --local user.email)" "owner@example.com"
is "one that has an identity: nothing is set" "$(git -C "$T/elsewhere" config --local user.email)" ""
says "for another Mac, it says which one to switch" "$out" "on the Mac that is to be testhost"
[ -d "$T/home/work/a/my-macs" ] && bad "no stray folder under a/" || ok "no stray folder under a/"
saysnt "the next step names the plain path" "$out" "/../"

echo "== a default.nix with no closing-brace line is refused, not mangled =="
D="$T/odd"; mkdir -p "$D/hosts/testhost"; : >"$D/flake.nix"
printf '{ inputs, ... }: { imports = [ ]; }\n' >"$D/hosts/testhost/default.nix"
printf '{\n  testhost = { };\n}\n' >"$D/registry.nix"
out=$(fi_run "$D" --yes); rc=$?
is "exit 1" "$rc" "1"
says "it says how to fix it" "$out" "put the two marker lines"
is "file unchanged" "$(cat "$D/hosts/testhost/default.nix")" '{ inputs, ... }: { imports = [ ]; }'

echo "== interactive, driven by piped input =="
D="$T/interactive"
# minimal (watchIdSudo); toggle 1 = the first feature in display order.
# Display order is group then name: Agents (antigravityCli 1, codexCli 2),
# Apps (appInstallers 3), Cloud (icloudFiling 4, icloudMirror 5,
# messagesBackup 6), Network (tailscale 7), System (watchIdSudo 8), then
# the apps: Firefox 9, Visual Studio Code 10, Zoom 11.
out=$(printf '\n\np minimal\n2 6\nyes\n? 7\n9\n\n' | /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" 2>&1); rc=$?
is "exit 0" "$rc" "0"
says "it shows the groups" "$out" "  Cloud"
says "it shows a description" "$out" "Tailscale, as the open-source daemon"
says "it shows the default" "$out" "(default on)"
says "it shows a requirement" "$out" "requires: icloudFiling"
says "it describes on request" "$out" "tailscale: Tailscale, as the open-source daemon."
says "a requirement it turned on is announced" "$out" "icloudMirror (messagesBackup requires it)"
says "it asked for the email" "$out" "Your email"
is "codexCli toggled on" "$(feat "$D" codexCli)" true
is "messagesBackup toggled on" "$(feat "$D" messagesBackup)" true
is "its requirements on" "$(feat "$D" icloudFiling)$(feat "$D" icloudMirror)" truetrue
is "watchIdSudo from the preset" "$(feat "$D" watchIdSudo)" true
is "Firefox toggled off" "$(skips "$D")" '"Firefox" "Zoom"'
# The email prompt's default came from the scratch git config.
grep -q 'claudeAccount = "owner@example.com";' "$D/registry.nix" && ok "Return took the default email" || bad "Return took the default email"
# Toggling a requirement off takes its dependents with it.
out=$(printf '4\n\n' | /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" 2>&1); rc=$?
is "re-run interactively: exit 0" "$rc" "0"
says "the dependents go, with a note" "$out" "messagesBackup (it requires icloudMirror)"
is "icloudFiling off" "$(feat "$D" icloudFiling)" false
is "messagesBackup off" "$(feat "$D" messagesBackup)" false
is "codexCli kept" "$(feat "$D" codexCli)" true
# q and end of input write nothing.
before=$(cksum <"$D/hosts/testhost/default.nix")
out=$(printf '7\nq\n' | /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" 2>&1); rc=$?
is "q: exit 1" "$rc" "1"
out=$(printf '7\n' | /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" 2>&1); rc=$?
is "end of input: exit 1" "$rc" "1"
says "end of input says nothing was written" "$out" "nothing written"
is "the file unchanged by either" "$(cksum <"$D/hosts/testhost/default.nix")" "$before"

echo "== cautions: shown, and an explicit yes in the menu =="
D="$T/caution"
# tailscale (7) carries a caution: anything but "yes" leaves it off.
out=$(printf 'p minimal\n7\nno\n\n' | /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" --email owner@example.com --name T 2>&1); rc=$?
is "declined: exit 0" "$rc" "0"
says "the menu shows the caution" "$out" "CAUTION: Opens remote access to this Mac."
says "the question names it" "$out" "Type yes to turn tailscale on"
says "it says it stays off" "$out" "tailscale stays off"
is "tailscale off" "$(feat "$D" tailscale)" absent
# A requirement's caution is asked for when a dependent pulls it in.
out=$(printf '5\nyes\n\n' | /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" 2>&1); rc=$?
is "via a requirement: exit 0" "$rc" "0"
says "the requirement's caution is asked" "$out" "CAUTION icloudFiling: Moves ~/Documents and ~/Desktop into iCloud Drive."
is "icloudMirror on" "$(feat "$D" icloudMirror)" true
is "icloudFiling on" "$(feat "$D" icloudFiling)" true
# A preset that turns cautions on asks at Return; "no" turns them off, with
# their dependents, and shows the menu again.
out=$(printf 'p everything\n\nno\n\n' | /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" 2>&1); rc=$?
is "preset, declined at Return: exit 0" "$rc" "0"
says "both cautions asked together" "$out" "Type yes to turn icloudFiling tailscale on"
is "tailscale off" "$(feat "$D" tailscale)" false
is "icloudFiling off" "$(feat "$D" icloudFiling)" false
is "icloudMirror off with it" "$(feat "$D" icloudMirror)" false
is "codexCli on from the preset" "$(feat "$D" codexCli)" true
out=$(printf 'p everything\n\nyes\n' | /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" 2>&1); rc=$?
is "preset, confirmed at Return: exit 0" "$rc" "0"
is "tailscale on" "$(feat "$D" tailscale)" true
is "messagesBackup on" "$(feat "$D" messagesBackup)" true
# Unattended, the flags are the choice; the cautions are still printed.
out=$(fi_run "$T/caution-yes" --preset everything --yes); rc=$?
is "--yes: exit 0" "$rc" "0"
says "--yes says the caution" "$out" "CAUTION tailscale: Opens remote access to this Mac."

echo "== what it filled in for you: from where, and what to review =="
# found 2026-12-20: init --yes copied the git address into both Google account
# fields (a GitHub no-reply address is no Google account), invented a
# labelPrefix and left a placeholder repoUrl, none of it said.
D="$T/review"
out=$(fi_run "$D" --preset minimal --yes); rc=$?
is "exit 0" "$rc" "0"
says "it lists what to review before the first switch" "$out" "Review before the first switch"
says "the accounts say where they came from" "$out" "copied from the git address (--email)"
says "the label prefix is named as invented" "$out" "labelPrefix = local."
says "... and as kept for good" "$out" "kept for good"
says "the placeholder repoUrl is named" "$out" "repoUrl = https://github.com/you/my-macs.git is a PLACEHOLDER"
says "the git identity says where it came from" "$out" "git.email = owner@example.com (from --email), git.name = Test Owner (from --name)"
grep -q 'repoUrl .*# PLACEHOLDER' "$D/owner.nix" && ok "owner.nix marks repoUrl as a placeholder" || bad "owner.nix marks repoUrl as a placeholder"
grep -q 'claudeAccount = .*# REVIEW' "$D/registry.nix" && ok "registry.nix marks the account for review" || bad "registry.nix marks the account for review"
# A GitHub no-reply address stays the commit address and is never an account.
D="$T/noreply"
NR="12345+someone@users.noreply.github.com"
out=$(/bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" --email "$NR" --name T --preset minimal --yes 2>&1); rc=$?
is "no-reply: exit 0" "$rc" "0"
grep -q 'claudeAccount = "you@example.com";' "$D/registry.nix" && ok "no-reply: claudeAccount is the placeholder" || bad "no-reply: claudeAccount is the placeholder"
grep -q 'personalAccount = "you@example.com";' "$D/registry.nix" && ok "no-reply: personalAccount is the placeholder" || bad "no-reply: personalAccount is the placeholder"
grep -q "email = \"$NR\";" "$D/owner.nix" && ok "no-reply: it is still the git email" || bad "no-reply: it is still the git email"
saysnt "no-reply: not written into the registry" "$(cat "$D/registry.nix")" "noreply"
says "no-reply: it says the account is left for you" "$out" "PLACEHOLDER: $NR is a GitHub no-reply address, not a Google account"
# --account names it outright.
D="$T/account"
out=$(/bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" --email "$NR" --account drive.owner@example.org --name T --preset minimal --yes 2>&1); rc=$?
is "--account: exit 0" "$rc" "0"
grep -q 'claudeAccount = "drive.owner@example.org";' "$D/registry.nix" && ok "--account is the claudeAccount" || bad "--account is the claudeAccount"
grep -q 'personalAccount = "drive.owner@example.org";' "$D/registry.nix" && ok "--account is the personalAccount" || bad "--account is the personalAccount"
says "--account says so" "$out" "registry.nix  claudeAccount, personalAccount = drive.owner@example.org"
out=$(/bin/bash "$FI" --dir "$T/badacct" --host testhost --catalogue "$CAT" --email owner@example.com --account nonsense --name T --preset minimal --yes 2>&1); rc=$?
is "--account that is no address: exit 2" "$rc" "2"
# No address anywhere: the invented one is not an account either.
D="$T/noaddr"; : >"$T/empty-gitconfig"
out=$(GIT_CONFIG_GLOBAL="$T/empty-gitconfig" /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT" --name T --preset minimal --yes 2>&1); rc=$?
is "no address given or set: exit 0" "$rc" "0"
grep -q 'claudeAccount = "you@example.com";' "$D/registry.nix" && ok "no address: the account is the placeholder" || bad "no address: the account is the placeholder"
says "no address: it says the account is a placeholder" "$out" "PLACEHOLDER: no email was given and none is set in git"
says "no address: the git email says it was invented" "$out" "(from an address invented from your user name"

if [ "${FLEET_INIT_EVAL:-0}" = 1 ]; then
  echo "== the written flake evaluates against this checkout =="
  CAT_REAL="$T/real.json"
  if nix eval --json "path:$W#fleetCatalogue" >"$CAT_REAL" 2>/dev/null; then
    D="$T/eval"
    FLEET_INIT_NO_LOCK='' /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT_REAL" --email owner@example.com --name T \
      --fleet "path:$W" --preset minimal --yes >/dev/null 2>&1
    if nix eval --raw "$D#darwinConfigurations.testhost.system.drvPath" >/dev/null 2>"$T/eval.err"; then ok "evaluates"
    else bad "evaluates"; grep -E 'error' "$T/eval.err" | tail -3; fi
    # The largest preset, on an owner file with no work account (what the
    # starter writes): an assertion about a toggle it turns on once stopped
    # this from evaluating, and only `minimal` was evaluated here (2026-12-20).
    D="$T/eval-everything"
    FLEET_INIT_NO_LOCK='' /bin/bash "$FI" --dir "$D" --host testhost --catalogue "$CAT_REAL" --email owner@example.com --name T \
      --fleet "path:$W" --preset everything --yes >/dev/null 2>&1
    if nix eval --raw "$D#darwinConfigurations.testhost.system.drvPath" >/dev/null 2>"$T/eval.err"; then ok "preset everything evaluates"
    else bad "preset everything evaluates"; grep -E 'error|Failed assertions|^- ' "$T/eval.err" | tail -4; fi
    grep -q 'icloudMirror is on but' "$T/eval.err" && ok "and warns that the mirror has no work account" || bad "and warns that the mirror has no work account"
  else
    bad "the checkout has no fleetCatalogue output"
  fi
fi

echo

echo "== a folder in iCloud Drive: plain files, no repository =="
IH="$T/ihome"; mkdir -p "$IH"
ID="$IH/Library/Mobile Documents/com~apple~CloudDocs/System/Config"
out=$(HOME="$IH" fi_run "$ID" --preset minimal --yes); is "exit 0" "$?" 0
is "no repository is made there" "$(ls -d "$ID/.git" 2>/dev/null)" ""
says "and it says so" "$out" "a settings folder of plain files"
says "its README is the one for this route" "$(cat "$ID/README.md")" "plain files in iCloud"
saysnt "... with no git command in it" "$(cat "$ID/README.md")" "git add"
HOME="$IH" fi_run "$(dirname "$ID")/What #1" --preset minimal --yes >/dev/null; is "a folder name Nix cannot address: exit 2" "$?" 2
own=$(cat "$ID/owner.nix" 2>/dev/null)
says "owner.nix names the folder" "$own" 'config    = "System/Config";'
says "its parent takes the other files" "$own" 'system    = "System";'
says "the installers too" "$own" 'apps      = "System/Custom Apps";'
saysnt "no clone path" "$own" 'repoDir'
saysnt "no remote to replace" "$own" 'repoUrl'
says "the next command quotes the path" "$out" "nix run \"$ID#darwin-rebuild\""
if command -v nix-instantiate >/dev/null 2>&1; then nix-instantiate --parse "$ID/owner.nix" >/dev/null 2>&1 && ok "owner.nix parses" || bad "owner.nix parses"; fi

echo "fleet-init: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
