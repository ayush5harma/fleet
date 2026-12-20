#!/usr/bin/env bash
# The published bootstrap (packages.<system>.bootstrap): its host block is
# rendered from hosts/registry.nix and everything else is scripts/bootstrap.sh
# byte for byte, and the checkout's own copy is that file exactly
# (checks.bootstrap-block fails, with the lines to paste, once a registry edit
# leaves it behind); a third Mac appears in it from its registry entry alone;
# host_has answers by what a host's configuration declares (the block's line
# before paths.env exists, what the switch rendered after), never by its
# role's name; and
# pick_host -- lifted out of the RENDERED file, with a stub scutil -- accepts a
# declared name, lets a Mac still carrying Setup Assistant's name take an
# identity only by typing it in full (never a digit, never a typo), and
# refuses a new Mac with the one-line pointer to README.md, "Adding a machine".
set -u
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
registry_names
# Without a declared work Mac (the public tree's stand-in registry holds one
# personal host) the cases pinned to that Mac are skipped, and the ones that
# need only SOME host whose block line names a step use the scratch NewWork
# entry below, or for a name to type, any declared host (2026-12-04, #301).
STEPPED="${REG_WORK:-NewWork}"
PICK="${REG_WORK:-$REG_ANY}"
# steps_of <host=steps>...: the HOST_EXTRA_STEPS value, empty items dropped.
steps_of() { printf '%s\n' "$@" | grep . | LC_ALL=C sort | paste -sd' ' -; }

# What the rendered host block must say, computed from the registry rather than
# spelled: every host key, each host's accounts, the user. Scratch Macs are
# added to the registry below (NewMac, personal; NewWork, work; and three that
# show the role's name decides no step: LabMac, PlainWork, TilesMac, TilesOff), and the
# expected lines follow from the same rules.
NEWACCT=owner@example.com
known_with() { printf '%s\n' $REG_HOSTS "$@" | LC_ALL=C sort | paste -sd' ' -; }
KNOWN_NOW=$(known_with)
KNOWN_THIRD=$(known_with NewMac NewWork LabMac PlainWork TilesMac TilesOff)
# "The personal Mac" below is the declared host whose own account is the
# personal one: the host of role personal, or, in a registry with none (the
# public tree's stand-in is role "mac", its claudeAccount the personal
# account), the first host that is not the work Mac.
PMAC="$REG_PERSONAL"
if [ -z "$PMAC" ]; then
  for h in $REG_HOSTS; do [ "$h" = "$REG_WORK" ] || { PMAC="$h"; break; }; done
fi
DRIVE_TABLE=""
for h in $REG_HOSTS; do
  if [ "$h" = "$PMAC" ]; then DRIVE_TABLE="$DRIVE_TABLE $h=$REG_PERSONAL_ACCOUNT${REG_WORK_ACCOUNT:+,$REG_WORK_ACCOUNT}"
  else DRIVE_TABLE="$DRIVE_TABLE $h=$REG_WORK_HOST_ACCOUNT"; fi
done
DRIVE_TABLE=${DRIVE_TABLE# }

SYS=$(nix eval --raw --impure --expr builtins.currentSystem)
build() { nix build --no-link --print-out-paths "path:$1#packages.$SYS.bootstrap" 2>&1 | tail -1; }
block_check() { nix eval --raw "path:$1#checks.$SYS.bootstrap-block.drvPath" 2>&1; }
outside_block() { sed '/^# BEGIN host registry$/,/^# END host registry$/d' "$1"; }
block() { sed -n '/^# BEGIN host registry$/,/^# END host registry$/p' "$1"; }

echo "== the declared registry"
S="$T/declared"; scratch_flake "$S"
R=$(build "$S")
if [ -f "$R" ]; then pass "it builds"; else fail "it builds: $R"; fi
if cmp -s <(outside_block "$R") <(outside_block "$W/scripts/bootstrap.sh"); then
  pass "outside the markers it is scripts/bootstrap.sh byte for byte"
else fail "outside the markers it differs from scripts/bootstrap.sh"; fi
out=$(block "$R")
expect "KNOWN_HOSTS is every registry key" "$out" "KNOWN_HOSTS=\"$KNOWN_NOW\""
expect "each host mounts its own account plus the work one" "$out" \
  "HOST_DRIVE_ACCOUNTS=\"$DRIVE_TABLE\""
expect "DRIVE_WORK_ACCOUNT is flake.nix's workAccount" "$out" "DRIVE_WORK_ACCOUNT=\"$REG_WORK_ACCOUNT\""
expect "EXPECTED_USER is the hosts' user" "$out" "EXPECTED_USER=\"$REG_USER\""
# What the two declared Macs get, pinned: the work Mac enrols and builds Chrome
# web apps; the personal Mac has no step of its own and so no entry.
if [ -n "$REG_WORK" ]; then
  expect "HOST_EXTRA_STEPS is each host's declared steps" "$out" "HOST_EXTRA_STEPS=\"$REG_WORK=mdm,chrome-apps\""
else skip "HOST_EXTRA_STEPS pinned for the declared work Mac: the registry declares no host of role work"; fi
refuse "no line is filled from the role's name" "$out" 'WORK_HOSTS='
# The clone path and remote are the owner file's, read here rather than spelled.
expect "REPO_DIR is the owner file's repoDir" "$out" "REPO_DIR=\"$(nix eval --raw --file "$W/hosts/owner.nix" repoDir)\""
expect "REPO_URL_DEFAULT is the owner file's repoUrl" "$out" "REPO_URL_DEFAULT=\"$(nix eval --raw --file "$W/hosts/owner.nix" repoUrl)\""
if bash -n "$R"; then pass "it parses under bash"; else fail "it parses under bash"; fi
# README, pending and the script's own hints run the checkout's copy, so the
# two must be one file (PR #214 review 2, M5).
if cmp -s "$R" "$W/scripts/bootstrap.sh"; then
  pass "the checkout's scripts/bootstrap.sh is the published file, block included"
else fail "the checkout's scripts/bootstrap.sh differs from the published file: run nix flake check"; fi
out=$(block_check "$S")
expect "checks.bootstrap-block evaluates while the two agree" "$out" '/nix/store/'

echo "== a third Mac comes from its entry alone"
# This section is about the work account's place in the block, so its owner
# file declares one whatever the tree's own does (WORKACCT, lib.sh).
S="$T/third"; scratch_flake "$S"; give_work_account "$S" || exit 1
mv "$S/hosts/registry.nix" "$S/hosts/registry.declared.nix"
cat > "$S/hosts/registry.nix" <<EOF
(import ./registry.declared.nix) // {
  NewMac = { role = "personal"; system = "aarch64-darwin"; user = "$REG_USER";
    claudeAccount = "$NEWACCT"; personalAccount = "$NEWACCT"; };
  NewWork = { role = "work"; system = "aarch64-darwin"; user = "$REG_USER";
    claudeAccount = "$WORKACCT"; personalAccount = "$REG_PERSONAL_ACCOUNT"; };
  LabMac = { role = "lab"; system = "aarch64-darwin"; user = "$REG_USER";
    claudeAccount = "$NEWACCT"; personalAccount = "$NEWACCT"; };
  PlainWork = { role = "work"; system = "aarch64-darwin"; user = "$REG_USER";
    claudeAccount = "$WORKACCT"; personalAccount = "$REG_PERSONAL_ACCOUNT"; };
  TilesMac = { role = "personal"; system = "aarch64-darwin"; user = "$REG_USER";
    claudeAccount = "$NEWACCT"; personalAccount = "$NEWACCT"; };
  TilesOff = { role = "personal"; system = "aarch64-darwin"; user = "$REG_USER";
    claudeAccount = "$NEWACCT"; personalAccount = "$NEWACCT"; };
}
EOF
# A label of the user's own whose module declares the enrolment; a Mac labelled
# work that turns it off; a Mac labelled personal that renders a table of
# Chrome web apps.
cat > "$S/hosts/roles/lab.nix" <<'EOF'
{ ... }: { sc.features.mdmEnrollment = true; }
EOF
mkdir -p "$S/hosts/PlainWork" "$S/hosts/TilesMac" "$S/hosts/TilesOff"
# ... and one whose table entry is switched off: nothing lands in /etc, so the
# block must not promise what the switch will not render.
cat > "$S/hosts/TilesOff/default.nix" <<'EOF'
{ ... }: { imports = [ ../common ]; environment.etc."system-config/chrome-web-apps.tsv" = { text = "Example\thttps://example.org/\n"; enable = false; }; }
EOF
cat > "$S/hosts/PlainWork/default.nix" <<'EOF'
{ ... }: { imports = [ ../common ]; sc.features.mdmEnrollment = false; }
EOF
cat > "$S/hosts/TilesMac/default.nix" <<'EOF'
{ ... }: { imports = [ ../common ]; environment.etc."system-config/chrome-web-apps.tsv".text = "Example\thttps://example.org/\n"; }
EOF
R3=$(build "$S")
out=$(block "$R3")
expect "the new hosts are offered" "$out" "KNOWN_HOSTS=\"$KNOWN_THIRD\""
expect "its account is waited for, with the work one" "$out" "NewMac=$NEWACCT,$WORKACCT"
# In the registry's own order (its keys, sorted); a host with no step is left out.
STEPS_THIRD=$(steps_of LabMac=mdm NewWork=mdm TilesMac=chrome-apps ${REG_WORK:+"$REG_WORK=mdm,chrome-apps"})
expect "each host's steps are what its configuration declares, whatever its label" "$out" "HOST_EXTRA_STEPS=\"$STEPS_THIRD\""
steps_line=$(grep '^HOST_EXTRA_STEPS=' <<<"$out")
refuse "a Mac labelled work that declares no enrolment has no entry" "$steps_line" 'PlainWork='
refuse "a personal Mac with no step has no entry" "$steps_line" 'NewMac='
refuse "a table entry that is switched off is no step" "$steps_line" 'TilesOff='
# The entry alone leaves the checkout's block behind: the check says so and
# names the lines to paste, so the copy README runs cannot drift silently.
out=$(block_check "$S")
expect "a stale checkout block fails checks.bootstrap-block" "$out" "scripts/bootstrap.sh: its host block is not hosts/registry.nix's"
expect "... naming the lines to paste" "$out" "KNOWN_HOSTS=\"$KNOWN_THIRD\""
refuse "... and evaluating no check" "$out" '/nix/store/'

echo "== host_has, lifted from the rendered file (the steps follow the declaration)"
WH="$T/host_has.sh"
{
  block "$R3"
  echo 'CHROME_APPS_TSV="${TSV:-/nonexistent/chrome-web-apps.tsv}"'
  sed -n '/^host_has() {$/,/^}$/p' "$R3"
  echo 'for s in mdm chrome-apps; do if host_has "$s"; then printf "%s=yes " "$s"; else printf "%s=no " "$s"; fi; done; echo'
} > "$WH"
if grep -q '^host_has() {$' "$WH"; then pass "the rendered file has host_has"; else fail "the rendered file has no host_has"; fi
# has <label> <want> [VAR=value...]: the two answers for one environment.
has() {
  local label="$1" want="$2" got; shift 2
  got=$(env -u BOOTSTRAP_HOST_STEPS SC_PATHS_ENV="$T/absent.env" "$@" bash "$WH" 2>&1)
  if [ "$got" = "$want " ]; then pass "$label"; else fail "$label (want '$want', got '$got')"; fi
}
if [ -n "$REG_WORK" ]; then
  has "before paths.env: the declared work Mac enrols and builds Chrome apps" 'mdm=yes chrome-apps=yes' HOST="$REG_WORK"
else skip "before paths.env, the declared work Mac's steps: the registry declares no host of role work"; fi
has "before paths.env: a new work-role entry enrols (its role's module says so)" 'mdm=yes chrome-apps=no' HOST=NewWork
has "before paths.env: a label of the user's own that declares the enrolment" 'mdm=yes chrome-apps=no' HOST=LabMac
has "before paths.env: a Mac labelled work that declares none has none" 'mdm=no chrome-apps=no' HOST=PlainWork
has "before paths.env: a Mac labelled personal that renders the table builds the apps" 'mdm=no chrome-apps=yes' HOST=TilesMac
has "before paths.env: the personal Mac has neither" 'mdm=no chrome-apps=no' HOST="$PMAC"
has "before paths.env: a new personal entry has neither" 'mdm=no chrome-apps=no' HOST=NewMac
has "before paths.env: no host picked has neither" 'mdm=no chrome-apps=no'
has "before paths.env: a name that only begins another's is not that host" 'mdm=no chrome-apps=no' HOST=New
# After the first switch the answer is what that switch rendered: the profile's
# path in paths.env, the table in /etc. The role's name and the block's line
# decide nothing any more.
printf "SC_ROLE='work'\nSC_ICLOUD_MIRROR='0'\n" > "$T/role.env"
has "after the switch: a role called work with no declared enrolment has none" 'mdm=no chrome-apps=no' SC_PATHS_ENV="$T/role.env" HOST="$STEPPED"
printf "SC_ROLE='lab'\nSC_ICLOUD_MIRROR='0'\nSC_MDM_PROFILE='/Users/tester/profile.mobileconfig'\n" > "$T/mdm.env"
has "after the switch: the rendered profile path decides, under any label" 'mdm=yes chrome-apps=no' SC_PATHS_ENV="$T/mdm.env" HOST="$PMAC"
printf "SC_ROLE='personal'\nSC_ICLOUD_MIRROR='1'\nSC_MDM_PROFILE=''\n" > "$T/nomdm.env"; : > "$T/apps.tsv"
has "after the switch: the rendered table decides the Chrome apps" 'mdm=no chrome-apps=yes' SC_PATHS_ENV="$T/nomdm.env" TSV="$T/apps.tsv" HOST=NewMac
has "after the switch: no table, no Chrome apps, whatever the block says" 'mdm=no chrome-apps=no' SC_PATHS_ENV="$T/nomdm.env" HOST="$STEPPED"
# A paths.env from before the enrolment was a declaration (no SC_ICLOUD_MIRROR:
# both arrived together) names the profile on EVERY Mac, so its SC_MDM_PROFILE
# is not believed: the block answers, for the host that file names. Without
# this the personal Mac, between pulling this script and its next switch, was
# offered the employer's profile (found by the review on the live file).
older() { printf "SC_HOST='%s'\nSC_ROLE='%s'\nSC_MDM_PROFILE='/Users/tester/profile.mobileconfig'\n" "$1" "$2" > "$T/older.env"; }
older "$PMAC" personal
has "an older paths.env on the personal Mac: its profile line is not a declaration" 'mdm=no chrome-apps=no' SC_PATHS_ENV="$T/older.env"
older "$STEPPED" work
has "an older paths.env on the work Mac: the block's line for the host it names" 'mdm=yes chrome-apps=no' SC_PATHS_ENV="$T/older.env"
older PlainWork work
has "an older paths.env: a role called work decides nothing there either" 'mdm=no chrome-apps=no' SC_PATHS_ENV="$T/older.env"
older "" personal
has "an older paths.env that names no host: none" 'mdm=no chrome-apps=no' SC_PATHS_ENV="$T/older.env"
older "$PMAC" personal
has "an older paths.env: the host pick_host chose wins over the one the file names" 'mdm=yes chrome-apps=no' SC_PATHS_ENV="$T/older.env" HOST=LabMac
# The tests' seam: the list itself, which wins over both.
has "the seam, empty: no step even for the declared work Mac" 'mdm=no chrome-apps=no' BOOTSTRAP_HOST_STEPS= HOST="$STEPPED"
has "the seam names one step: that one alone" 'mdm=yes chrome-apps=no' BOOTSTRAP_HOST_STEPS=mdm HOST=NewMac
has "the seam wins over paths.env" 'mdm=no chrome-apps=yes' BOOTSTRAP_HOST_STEPS=chrome-apps SC_PATHS_ENV="$T/mdm.env"
has "the seam: part of a step's name is not the step" 'mdm=no chrome-apps=no' BOOTSTRAP_HOST_STEPS=md,chrome HOST="$STEPPED"
has "the seam: a longer name that holds a step's is not the step" 'mdm=no chrome-apps=no' BOOTSTRAP_HOST_STEPS=xmdm,chrome-apps-old HOST="$STEPPED"
if grep -n 'work_host\|WORK_HOSTS\|SC_ROLE' "$R3" | grep -v '^[0-9]*:#' | grep -q .; then
  fail "the rendered bootstrap still asks for the role's name: $(grep -n 'work_host\|WORK_HOSTS\|SC_ROLE' "$R3" | grep -v '^[0-9]*:#' | head -2 | cut -c1-120)"
else pass "the rendered bootstrap never asks for the role's name"; fi

echo "== a host that does not evaluate costs its own entry, not every Mac's bootstrap"
# Every host embeds the rendered script, and the block reads every host's
# configuration: a mistake in ONE host's folder must not stop the others'
# switches (the review reproduced exactly that on the first commit).
S4="$T/broken"; cp -R "$S" "$S4"
mkdir -p "$S4/hosts/LabMac"
cat > "$S4/hosts/LabMac/default.nix" <<'EOF'
{ ... }: { imports = [ ../common ]; sc.features.noSuchToggle = true; }
EOF
R4=$(build "$S4")
if [ -f "$R4" ]; then pass "the bootstrap still builds"; else fail "the bootstrap no longer builds: $R4"; fi
out=$(block "$R4" 2>/dev/null)
STEPS_BROKEN=$(steps_of NewWork=mdm TilesMac=chrome-apps ${REG_WORK:+"$REG_WORK=mdm,chrome-apps"})
expect "the broken host has no entry and every other host keeps its own" "$out" "HOST_EXTRA_STEPS=\"$STEPS_BROKEN\""
out=$(nix eval --raw "path:$S4#packages.$SYS.bootstrap.drvPath" 2>&1)
expect "... and the evaluation says which host was left out" "$out" 'LabMac does not evaluate'
out=$(nix eval --raw "path:$S4#darwinConfigurations.\"$PMAC\".config.system.build.toplevel.drvPath" 2>"$T/nix.err" || tail -1 "$T/nix.err")
expect "a declared Mac still evaluates beside it" "$out" '/nix/store/'
# The final `error:` line alone: the trace above it quotes the source.
out=$(nix eval --raw "path:$S4#darwinConfigurations.LabMac.config.system.build.toplevel.drvPath" 2>&1 | grep 'error:' | tail -1)
expect "the broken host's own build still fails with its real error" "$out" "The option \`sc.features.noSuchToggle' does not exist"

echo "== drive_accounts, lifted from the rendered file (PR #171's per-host mounts)"
DA="$T/drive_accounts.sh"
{
  echo 'scutil() { echo "${LHN:-}"; }'
  block "$R3"
  sed -n '/^drive_accounts() {$/,/^}$/p' "$R3"
  echo 'printf "%s\n" "$(drive_accounts)"'
} > "$DA"
expect "the personal Mac waits for the personal and the work Drive" "$(HOST="$PMAC" bash "$DA")" "$REG_PERSONAL_ACCOUNT $WORKACCT"
if [ -n "$REG_WORK" ]; then
  out=$(HOST="$REG_WORK" bash "$DA")
  expect "the work host waits for the work Drive" "$out" "$WORKACCT"
  refuse "the work host does not wait for the personal Drive" "$out" "$REG_PERSONAL_ACCOUNT"
else skip "the work host's Drive: the registry declares no host of role work"; fi
expect "a third Mac waits for its own account and the work one" "$(HOST=NewMac bash "$DA")" "$NEWACCT $WORKACCT"
expect "without HOST the LocalHostName decides" "$(LHN="$PMAC" bash "$DA")" "$REG_PERSONAL_ACCOUNT $WORKACCT"
out=$(LHN=Someones-MacBook-Pro bash "$DA")
expect "an undeclared Mac is told to expect the work Drive" "$out" "$WORKACCT"
refuse "an undeclared Mac is not told to expect a personal Drive" "$out" "$REG_PERSONAL_ACCOUNT"
refuse "... nor the account a third Mac was declared with" "$out" "$NEWACCT"

echo "== the rendering refuses what it cannot express"
S="$T/nomarkers"; scratch_flake "$S"
sed -i.bak '/^# BEGIN host registry$/d' "$S/scripts/bootstrap.sh"
expect "lost markers are named" "$(build "$S")" 'the `# BEGIN host registry` / `# END host registry` markers are missing'
S="$T/twousers"; scratch_flake "$S"
mv "$S/hosts/registry.nix" "$S/hosts/registry.declared.nix"
cat > "$S/hosts/registry.nix" <<EOF
(import ./registry.declared.nix) // {
  Other = { role = "personal"; system = "aarch64-darwin"; user = "someoneelse";
    claudeAccount = "$NEWACCT"; personalAccount = "$NEWACCT"; };
}
EOF
expect "two users are refused, with the reason" "$(build "$S")" 'bootstrap.sh checks ONE short name before it knows the host'

echo "== pick_host, lifted from the rendered file"
LIFT="$T/pick_host.sh"
{
  echo 'say() { printf "%s\n" "$*"; }'
  # A stub scutil: the three name records come from the environment.
  echo 'scutil() { case "$2" in ComputerName) echo "${CN:-}";; LocalHostName) echo "${LHN:-}";; *) return 1;; esac; }'
  block "$R"
  grep '^UNDECLARED_HINT=' "$R"
  sed -n '/^pick_host() {$/,/^}$/p' "$R"
  echo 'pick_host; echo "HOST=$HOST"'
} > "$LIFT"
# The menu half needs `[ -t 0 ]` to see a terminal while the answer comes from
# a pipe; a pty (script(1)) delivered EOF before the answer, so the one probe
# is swapped in a second copy and everything else stays verbatim.
MENU="$T/pick_host_menu.sh"
sed 's/\[ ! -t 0 \]/false/' "$LIFT" > "$MENU"
if [ "$(grep -c '\[ ! -t 0 \]' "$LIFT")" = 1 ] && ! grep -q '\[ ! -t 0 \]' "$MENU"; then
  pass "the terminal probe was swapped exactly once"
else fail "the terminal probe was swapped exactly once"; fi
# answer_menu <answer> <env...>: the menu, answered with <answer>.
answer_menu() {
  local answer=$1; shift
  printf '%s\n\n' "$answer" | env "$@" bash "$MENU" 2>&1
}

out=$(LHN="$PMAC" CN="Someone's MacBook Pro" bash "$LIFT" </dev/null 2>&1)
expect "a declared LocalHostName is taken without a question" "$out" "HOST=$PMAC"
out=$(CN="Someone's MacBook Pro" LHN=Someones-MacBook-Pro bash "$LIFT" </dev/null 2>&1)
expect "no terminal: the declared hosts are named" "$out" "none of the declared hosts ($KNOWN_NOW)"
expect "no terminal: the pointer to the README" "$out" "README.md, 'Adding a machine'"
refuse "no terminal: nothing is picked" "$out" 'HOST='
# A Mac under Setup Assistant's name takes an identity only by its name typed
# in full, and is told what that means (PR #214 review, M2).
fresh=(CN="Someone's MacBook Pro" LHN=Someones-MacBook-Pro)
out=$(answer_menu "$PICK" "${fresh[@]}")
expect "a fresh Mac being rebuilt takes its identity by name" "$out" "HOST=$PICK"
expect "the prompt says the pick renames the Mac" "$out" 'the first switch renames this Mac to it'
expect "the prompt asks for the name in full" "$out" 'Type its host name in full'
expect "the pick is repeated back with the two-Macs warning" "$out" \
  "This Mac will become $PICK. If $PICK is still in use, stop now (Ctrl-C): two Macs with one name write the same Drive folders."
expect "the warning is held until Return, so it cannot scroll away" "$out" \
  "Return to continue as $PICK, Ctrl-C to stop: HOST=$PICK"
for digit in 1 2; do
  out=$(answer_menu "$digit" "${fresh[@]}")
  refuse "a menu digit ($digit) takes no identity" "$out" 'HOST='
  expect "a menu digit ($digit) is named as undeclared" "$out" "'$digit' is not a declared host name"
done
typo="${PMAC%?}"
out=$(answer_menu "$typo" "${fresh[@]}")
refuse "a mistyped name takes no identity" "$out" 'HOST='
refuse "a mistyped name gets no warning about becoming a host" "$out" 'This Mac will become'
refuse "a mistyped name is not held at the pause" "$out" 'Return to continue'
expect "a mistyped name is refused with the declared names" "$out" "'$typo' is not a declared host name ($KNOWN_NOW): re-run and type one exactly, or 'new'."
# The name with its case changed: lowercased, or uppercased when it is
# lowercase already (the stand-in registry's host is).
recased=$(printf '%s' "$PMAC" | tr '[:upper:]' '[:lower:]')
[ "$recased" != "$PMAC" ] || recased=$(printf '%s' "$PMAC" | tr '[:lower:]' '[:upper:]')
out=$(answer_menu "$recased" "${fresh[@]}")
refuse "the name is matched exactly, case included" "$out" 'HOST='
out=$(answer_menu '' "${fresh[@]}")
refuse "an empty answer takes no identity" "$out" 'HOST='
out=$(answer_menu new "${fresh[@]}")
expect "the prompt offers a way out for a new Mac" "$out" "or type 'new' for a Mac that is none of these."
expect "a new Mac is refused with the pointer" "$out" "This Mac is not declared in hosts/registry.nix; add it first: README.md, 'Adding a machine'"
refuse "a new Mac takes no identity" "$out" 'HOST='

finish
