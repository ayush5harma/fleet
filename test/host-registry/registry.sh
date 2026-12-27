#!/usr/bin/env bash
# hosts/registry.nix through the real flake, in scratch copies of this
# checkout: a third Mac is ONE entry (no hosts/<name>/ directory, no other
# file), a malformed entry is one named error, and a registry that
# generate-mcp-config.sh would refuse at activation fails host evaluation.
# Evaluation only; nothing is built or switched.
set -u
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
registry_names

# with_entry <dir> <nix attrs>: the scratch registry plus one more host.
with_entry() {
  mv "$1/hosts/registry.nix" "$1/hosts/registry.declared.nix"
  printf '(import ./registry.declared.nix) // { %s }\n' "$2" > "$1/hosts/registry.nix"
}
ev() { nix eval --raw "path:$1#$2" 2>&1; }

echo "== a third Mac is one registry entry"
S="$T/third"; scratch_flake "$S"
with_entry "$S" 'NewMac = { role = "lab"; system = "aarch64-darwin"; user = "'"$REG_USER"'";
  claudeAccount = "'"$WORKACCT"'"; personalAccount = "'"$REG_PERSONAL_ACCOUNT"'"; };'
out=$(nix eval --json "path:$S#darwinConfigurations" --apply builtins.attrNames 2>&1)
expect "darwinConfigurations lists it" "$out" '"NewMac"'
out=$(nix eval --json "path:$S#checks.aarch64-darwin" --apply builtins.attrNames 2>&1)
expect "nix flake check gets a check for it" "$out" '"NewMac"'
expect "hostName is the registry key" "$(ev "$S" darwinConfigurations.NewMac.config.networking.hostName)" 'NewMac'
expect "sc.role comes from the entry" "$(ev "$S" darwinConfigurations.NewMac.config.sc.role)" 'lab'
expect "the primary user comes from the entry" "$(ev "$S" darwinConfigurations.NewMac.config.system.primaryUser)" "$REG_USER"
out=$(ev "$S" darwinConfigurations.NewMac.system.drvPath)
expect "its whole system evaluates without a hosts/NewMac directory" "$out" '-darwin-system-'

echo "== a malformed entry is one named error"
S="$T/bad"; scratch_flake "$S"; give_work_account "$S" || exit 1
with_entry "$S" 'Bad = { role = "Server Room"; system = "aarch64-darwin"; usr = "x";
  claudeAccount = "a@b"; personalAccount = "'"$WORKACCT"'"; };'
out=$(ev "$S" darwinConfigurations.Bad.config.sc.role)
expect "missing field named"   "$out" 'hosts/registry.nix, host Bad: missing `user`'
expect "unknown field named"   "$out" 'unknown field `usr`'
expect "a role is a label, by its form" "$out" 'role must be a label (lowercase letters, digits and hyphens, starting with a letter), not "Server Room"'
expect "personalAccount must not be the work account" "$out" 'personalAccount is the work account'
# Seven words already mean something where a role is read: repos.json's shared
# scope, and the answers git-WIP gives about a repository or one of its
# remotes (a side is a role's label, so a role must not be one of them).
for r in common none unknown failed other both unreadable; do
  printf '(import ./registry.declared.nix) // { Bad = { role = "%s"; system = "aarch64-darwin"; user = "x"; claudeAccount = "a@b.example"; personalAccount = "c@d.example"; }; }\n' "$r" > "$S/hosts/registry.nix"
  out=$(ev "$S" darwinConfigurations.Bad.config.sc.role)
  expect "the label $r is taken" "$(grep -E '^[[:space:]]*error: ' <<<"$out" | tail -1)" "role \"$r\" already means something"
done

echo "== a role is a label of the user's own, and a module when they write one"
# What a label turns on is hosts/roles/<label>.nix, not a list built into the
# shared modules (2026-12-03). The values expected here are written out by
# hand: read from the role files they would agree with whatever those said.
# nix's stderr is kept out of the value (another nix process fetching prints
# "waiting for ..." there, and a parallel run then failed on sound values);
# a failed evaluation gives the last line of its error instead.
feat() { nix eval --json "path:$1#darwinConfigurations.$2.config.sc" --apply 'sc: { inherit (sc) role installerRefreshHour; inherit (sc.claude) archiveMode; f = { inherit (sc.features) icloudMirror messagesBackup codexCli antigravityCli tailscale; }; }' 2>"$T/nix.err" || tail -1 "$T/nix.err"; }
# The three hosts are invented whole (user and accounts too): a failing case
# prints the end of nix's error, and nothing of a real host can be in it.
entry() { printf '%s = { role = "%s"; system = "aarch64-darwin"; user = "tester"; claudeAccount = "claude@example.org"; personalAccount = "home@example.org"; };' "$1" "$2"; }
S="$T/roles"; scratch_flake "$S"
printf '{ %s }\n' "$(entry LabMac lab) $(entry HomeMac personal) $(entry DeskMac work)" > "$S/hosts/registry.nix"
OFF='{"antigravityCli":false,"codexCli":false,"icloudMirror":false,"messagesBackup":false,"tailscale":false}'
ON='{"antigravityCli":true,"codexCli":true,"icloudMirror":true,"messagesBackup":true,"tailscale":true}'
out=$(feat "$S" LabMac)
is_json() { if [ "$(jq -S -c "$3" <<<"$2" 2>/dev/null)" = "$4" ]; then pass "$1"; else fail "$1 (want $4, got $(jq -S -c "$3" <<<"$2" 2>/dev/null || printf '%s' "$2" | tail -1 | cut -c1-200))"; fi; }
is_json "a label nobody wrote a module for evaluates"        "$out" '.role' '"lab"'
is_json "... with every role-following feature off"          "$out" '.f' "$OFF"
is_json "... and the neutral settings"                       "$out" '[.archiveMode, .installerRefreshHour]' '["artifacts-only",4]'
out=$(feat "$S" HomeMac)
is_json "the personal role's module turns its features on"   "$out" '.f' "$ON"
is_json "... and sets its own pre-fetch hour, nothing else"  "$out" '[.archiveMode, .installerRefreshHour]' '["artifacts-only",10]'
out=$(feat "$S" DeskMac)
is_json "the work role's module archives in full, features off" "$out" '[.archiveMode, .installerRefreshHour, .f]' "[\"full\",4,$OFF]"
# The label itself turns nothing on: with the personal role's file gone, a
# host labelled personal is a host whose role has no module. (Defaults that
# followed the label inside the shared options would pass every case above.)
mv "$S/hosts/roles/personal.nix" "$T/personal.nix.aside"
out=$(feat "$S" HomeMac)
is_json "without its file the personal label turns nothing on" "$out" '[.f, .archiveMode, .installerRefreshHour]' "[$OFF,\"artifacts-only\",4]"
mv "$T/personal.nix.aside" "$S/hosts/roles/personal.nix"
# The mirror's command and agent follow the toggle, whatever the label.
mirror() { nix eval --json "path:$1#darwinConfigurations.$2.config.home-manager.users.tester" --apply 'h: { agent = h.launchd.agents ? icloud-drive-mirror; command = h.home.file ? ".local/bin/icloud-drive-mirror"; }' 2>"$T/nix.err" || tail -1 "$T/nix.err"; }
BOTH='{"agent":true,"command":true}'; NEITHER='{"agent":false,"command":false}'
is_json "the personal role's hosts get the iCloud mirror" "$(mirror "$S" HomeMac)" '.' "$BOTH"
is_json "a host of a label with no module does not"   "$(mirror "$S" LabMac)" '.' "$NEITHER"
# A role's module is an ordinary module: a new label gets one by adding a file.
printf '{ lib, ... }: { sc.features.tailscale = lib.mkDefault true; sc.installerRefreshHour = lib.mkDefault 7; }\n' > "$S/hosts/roles/lab.nix"
out=$(feat "$S" LabMac)
is_json "a module written for a new label is applied to its hosts" "$out" '[.f.tailscale, .installerRefreshHour, .f.codexCli]' '[true,7,false]'
out=$(feat "$S" DeskMac)
is_json "... and to no host of another label"                "$out" '[.f.tailscale, .installerRefreshHour]' '[false,4]'
# A host's own setting still wins over its role's.
mkdir -p "$S/hosts/LabMac"
printf '{ ... }: { imports = [ ../common ]; sc.features.tailscale = false; }\n' > "$S/hosts/LabMac/default.nix"
out=$(feat "$S" LabMac)
is_json "a host's own setting wins over its role's"          "$out" '[.f.tailscale, .installerRefreshHour]' '[false,7]'
# ... over the two role modules this tree ships as well: every value in them is
# a default. One written as a plain value would make a host that decides
# otherwise fail to evaluate (two definitions of one option), on a Mac that
# has had its own setting for months.
mkdir -p "$S/hosts/HomeMac" "$S/hosts/DeskMac"
printf '{ ... }: { imports = [ ../common ]; sc.features = { icloudMirror = false; messagesBackup = false; codexCli = false; antigravityCli = false; tailscale = false; }; sc.installerRefreshHour = 3; }\n' > "$S/hosts/HomeMac/default.nix"
printf '{ ... }: { imports = [ ../common ]; sc.claude.archiveMode = "artifacts-only"; }\n' > "$S/hosts/DeskMac/default.nix"
out=$(feat "$S" HomeMac)
is_json "a host may turn off everything the personal role turns on" "$out" '[.f, .installerRefreshHour]' "[$OFF,3]"
is_json "... the mirror too: a personal host that turns it off has neither its command nor its agent" "$(mirror "$S" HomeMac)" '.' "$NEITHER"
printf '{ lib, ... }: { sc.features.icloudMirror = lib.mkDefault true; }\n' > "$S/hosts/roles/lab.nix"
is_json "... and a label of the user's own that turns it on has both" "$(mirror "$S" LabMac)" '.' "$BOTH"
out=$(feat "$S" DeskMac)
is_json "a host may undo what the work role sets"            "$out" '.archiveMode' '"artifacts-only"'

echo "== what a role turns on is read by option, never by its label"
# Six places in the shared modules compared the role with "personal" or "work"
# (2026-12-03, issue #336): the agy status-line bridge, the Codex panel, the
# devenv cache, iCloud's Downloads in the sweep, iCloud's Documents as a
# filing root and the hand-off folder of the iOS export. Each reads an option
# now, so a label of the user's own can turn each on and a shipped label off.
# Two of them ride on something that is a toggle of its own since round 3 of
# issue #301 and off where no role turns it on: the Codex panel is a variable
# of the Safari bridge's agent, and iCloud's Downloads a watch path of the
# downloads-sweep agent. CARRY turns those carriers on in the lab role, so each
# case still asks only about the option it names.
S="$T/caps"; scratch_flake "$S"
CARRY='safariBridge = true; downloadsSweep = true;'
printf '{ %s }\n' "$(entry LabMac lab) $(entry HomeMac personal) $(entry DeskMac work)" > "$S/hosts/registry.nix"
sites() { nix eval --json "path:$1#darwinConfigurations.$2.config" --apply 'c: let
    h = c.home-manager.users.tester; flat = builtins.replaceStrings ["\n"] [" "]; has = re: t: builtins.match ".*${re}.*" (flat t) != null;
  in {
    agyBridge = h.home.file ? ".local/bin/agy-usage-statusline";
    codexPanel = (h.launchd.agents.claude-safari-bridge.config.EnvironmentVariables or { }) ? BRIDGE_CODEX_PANEL;
    devenvCache = builtins.any (l: builtins.isString l && builtins.match "extra-substituters = .*devenv[.]cachix[.]org.*" l != null) (builtins.split "\n" c.environment.etc."nix/nix.custom.conf".text);
    icloudFilingVar = has "SC_ICLOUD_FILING=.1." c.environment.etc."system-config/paths.env".text;
    icloudDownloads = builtins.any (has "CloudDocs/Downloads") (h.launchd.agents.downloads-sweep.config.WatchPaths or [ ]);
    icloudFilingRoot = has "--filing-root [^-]*CloudDocs/Documents" h.home.activation.driveJobs.data;
    iosExportDir = has "SC_SAFARI_EXTENSIONS_DIR=" c.environment.etc."system-config/paths.env".text;
  }' 2>"$T/nix.err" || tail -1 "$T/nix.err"; }
ALL_OFF='{"agyBridge":false,"codexPanel":false,"devenvCache":false,"icloudDownloads":false,"icloudFilingRoot":false,"icloudFilingVar":false,"iosExportDir":false}'
is_json "the personal role's hosts: everything but the devenv cache" "$(sites "$S" HomeMac)" '.' '{"agyBridge":true,"codexPanel":true,"devenvCache":false,"icloudDownloads":true,"icloudFilingRoot":true,"icloudFilingVar":true,"iosExportDir":true}'
is_json "the work role's hosts: the devenv cache alone" "$(sites "$S" DeskMac)" '.' '{"agyBridge":false,"codexPanel":false,"devenvCache":true,"icloudDownloads":false,"icloudFilingRoot":false,"icloudFilingVar":false,"iosExportDir":false}'
is_json "a label with no module: none of them" "$(sites "$S" LabMac)" '.' "$ALL_OFF"
printf '{ ... }: { sc.features = { %s antigravityCli = true; codexCli = true; devenvCache = true; icloudFiling = true; safariIosExport = true; }; }\n' "$CARRY" > "$S/hosts/roles/lab.nix"
is_json "a label of the user's own can turn every one on" "$(sites "$S" LabMac)" '.' '{"agyBridge":true,"codexPanel":true,"devenvCache":true,"icloudDownloads":true,"icloudFilingRoot":true,"icloudFilingVar":true,"iosExportDir":true}'
mkdir -p "$S/hosts/HomeMac" "$S/hosts/DeskMac"
printf '{ ... }: { imports = [ ../common ]; sc.features = { antigravityCli = false; codexCli = false; icloudFiling = false; safariIosExport = false; }; }\n' > "$S/hosts/HomeMac/default.nix"
printf '{ ... }: { imports = [ ../common ]; sc.features.devenvCache = false; }\n' > "$S/hosts/DeskMac/default.nix"
is_json "a personal host can turn each of them off" "$(sites "$S" HomeMac)" '.' "$ALL_OFF"
is_json "a work host can do without the devenv cache" "$(sites "$S" DeskMac)" '.' "$ALL_OFF"
# One at a time, so that no site reads its neighbour's option.
for one in antigravityCli:agyBridge codexCli:codexPanel devenvCache:devenvCache safariIosExport:iosExportDir; do
  printf '{ ... }: { sc.features = { %s %s = true; }; }\n' "$CARRY" "${one%%:*}" > "$S/hosts/roles/lab.nix"
  is_json "${one%%:*} alone turns on ${one##*:} and nothing else here" "$(sites "$S" LabMac)" '[to_entries[] | select(.value) | .key]' "[\"${one##*:}\"]"
done
printf '{ ... }: { sc.features = { %s icloudFiling = true; }; }\n' "$CARRY" > "$S/hosts/roles/lab.nix"
is_json "icloudFiling alone turns on the two iCloud folders and its variable, and nothing else here" "$(sites "$S" LabMac)" '[to_entries[] | select(.value) | .key]' '["icloudDownloads","icloudFilingRoot","icloudFilingVar"]'

echo "== what scripts read from paths.env instead of asking the label"
# The mirror's first refusal and `pending`'s device-management item each read
# a declaration: SC_ICLOUD_MIRROR says 1 or 0 on every Mac, and SC_MDM_PROFILE
# is rendered only where the enrolment is declared (every Mac on one iCloud
# sees the profile file, so the path cannot say which of them it is for).
# HomeMac and DeskMac still carry the host folders written above; neither
# touches these two options, so each shows what its role's module sets.
decl() { nix eval --json "path:$1#darwinConfigurations.$2.config.environment.etc.\"system-config/paths.env\".text" --apply 't: let
    flat = builtins.replaceStrings ["\n"] [" "] t; has = re: builtins.match ".*${re}.*" flat != null;
  in { mirrorOn = has "SC_ICLOUD_MIRROR=.1."; mirrorOff = has "SC_ICLOUD_MIRROR=.0."; mdmProfile = has "SC_MDM_PROFILE="; }' 2>"$T/nix.err" || tail -1 "$T/nix.err"; }
# The two never go together: the mirror copies the owner's own documents and a
# Mac an employer manages must not be where they land. The build refuses the
# pair (what a failed assertion does), as the script does at run time.
failed() { nix eval --json "path:$1#darwinConfigurations.$2.config.assertions" --apply 'as: builtins.filter (m: builtins.match ".*icloudMirror.*mdmEnrollment.*" m != null) (map (a: a.message) (builtins.filter (a: !a.assertion) as))' 2>"$T/nix.err" || tail -1 "$T/nix.err"; }
is_json "the shipped personal role does not trip the mirror's assertion" "$(failed "$S" HomeMac)" 'length' '0'
is_json "nor the shipped work role" "$(failed "$S" DeskMac)" 'length' '0'
printf '{ ... }: { sc.features = { icloudMirror = true; mdmEnrollment = true; }; }\n' > "$S/hosts/roles/lab.nix"
is_json "a Mac that declares both the mirror and the enrolment fails its build" "$(failed "$S" LabMac)" 'length' '1'
printf '{ ... }: { sc.features.icloudFiling = true; }\n' > "$S/hosts/roles/lab.nix"
is_json "the personal role's hosts declare the mirror and no enrolment" "$(decl "$S" HomeMac)" '.' '{"mdmProfile":false,"mirrorOff":false,"mirrorOn":true}'
is_json "the work role's hosts declare the enrolment and no mirror" "$(decl "$S" DeskMac)" '.' '{"mdmProfile":true,"mirrorOff":true,"mirrorOn":false}'
is_json "a label whose module sets neither declares neither (iCloud filing is not the mirror)" "$(decl "$S" LabMac)" '.' '{"mdmProfile":false,"mirrorOff":true,"mirrorOn":false}'
printf '{ ... }: { sc.features.icloudMirror = true; }\n' > "$S/hosts/roles/lab.nix"
is_json "icloudMirror alone declares the mirror" "$(decl "$S" LabMac)" '.' '{"mdmProfile":false,"mirrorOff":false,"mirrorOn":true}'
printf '{ ... }: { sc.features.mdmEnrollment = true; }\n' > "$S/hosts/roles/lab.nix"
is_json "mdmEnrollment alone renders the profile's path" "$(decl "$S" LabMac)" '.' '{"mdmProfile":true,"mirrorOff":true,"mirrorOn":false}'
printf '{ ... }: { imports = [ ../common ]; sc.features = { devenvCache = false; mdmEnrollment = false; }; }\n' > "$S/hosts/DeskMac/default.nix"
is_json "a work host can do without the enrolment" "$(decl "$S" DeskMac)" '.' '{"mdmProfile":false,"mirrorOff":true,"mirrorOn":false}'
printf '{ ... }: { imports = [ ../common ]; sc.features = { antigravityCli = false; codexCli = false; icloudFiling = false; safariIosExport = false; icloudMirror = false; }; }\n' > "$S/hosts/HomeMac/default.nix"
is_json "a personal host can do without the mirror" "$(decl "$S" HomeMac)" '.' '{"mdmProfile":false,"mirrorOff":true,"mirrorOn":false}'

# Where the weekly resilience snapshot lands is a declaration too
# (sc.resilience.destination, SC_RESILIENCE_DEST): until 2026-12-03 the role
# `work` meant the Mac's own Drive and every other label the iCloud root.
dest() { nix eval --json "path:$1#darwinConfigurations.$2.config.environment.etc.\"system-config/paths.env\".text" --apply 't: let
    m = builtins.match ".* SC_RESILIENCE_DEST=.([a-z]*). .*" (builtins.replaceStrings ["\n"] [" "] t);
  in if m == null then null else builtins.head m' 2>"$T/nix.err" || tail -1 "$T/nix.err"; }
is_json "the personal role's hosts keep the weekly snapshot in iCloud" "$(dest "$S" HomeMac)" '.' '"icloud"'
is_json "the work role's hosts keep it in their own Drive" "$(dest "$S" DeskMac)" '.' '"drive"'
is_json "a label whose module does not say gets the default, iCloud" "$(dest "$S" LabMac)" '.' '"icloud"'
# The personal role's line equals the option's default, so the value above
# cannot tell whether the role says it. Where the definition comes from can.
destfiles() { nix eval --json "path:$1#darwinConfigurations.$2.options.sc.resilience.destination.files" 2>"$T/nix.err" || tail -1 "$T/nix.err"; }
is_json "the personal role's own module says so (the line equals the default, so only this pins it)" "$(destfiles "$S" HomeMac)" 'map(select(endswith("/hosts/roles/personal.nix"))) | length' '1'
is_json "... as the work role's does" "$(destfiles "$S" DeskMac)" 'map(select(endswith("/hosts/roles/work.nix"))) | length' '1'
is_json "... and for a label whose module does not say, the only definition is the option's own default" "$(destfiles "$S" LabMac)" 'map(sub(".*/hosts/"; "hosts/"))' '["hosts/common/sc.nix"]'
printf '{ ... }: { sc.resilience.destination = "drive"; }\n' > "$S/hosts/roles/lab.nix"
is_json "a label of the user's own may choose the Drive" "$(dest "$S" LabMac)" '.' '"drive"'
printf '{ ... }: { imports = [ ../common ]; sc.resilience.destination = "icloud"; }\n' > "$S/hosts/DeskMac/default.nix"
is_json "a host's own choice wins over its role's" "$(dest "$S" DeskMac)" '.' '"icloud"'
printf '{ ... }: { sc.resilience.destination = "dropbox"; }\n' > "$S/hosts/roles/lab.nix"
dest "$S" LabMac >/dev/null
expect "a word that is no destination fails evaluation, by the option's name" "$(grep -E '^[[:space:]]*error: ' "$T/nix.err" | tail -1)" 'sc.resilience.destination'

echo "== a git-snapshot side is a label, and repos.json says which scopes are whose"
# The owner table (sc.eraseReady.gitOwners.sides, rendered as SC_GIT_OWNERS)
# is keyed by a side's label; which scopes of repos.json make up which side is
# that file's own `sides` key, because a scope may be a host's and the shared
# scope belongs to whichever side the owner says (2026-12-03). The manifest
# here is invented whole, and every expected value is written out by hand.
G="$T/sides"; scratch_flake "$G"
printf '{ %s }\n' "$(entry LabMac lab) $(entry HomeMac personal) $(entry DeskMac work) $(entry AddMac lab) $(entry TwoMac lab) $(entry WordMac lab) $(entry DeclMac lab) $(entry SoloMac solo) $(entry ThirdMac lab) $(entry ClashMac lab)" > "$G/hosts/registry.nix"
rm -rf "$G/hosts/LabMac" "$G/hosts/HomeMac" "$G/hosts/DeskMac"
cat > "$T/repos.base.json" <<'EOF'
{ "cloneEveryScope": false,
  "sides": { "work": ["work"], "personal": ["common", "personal"], "lab": ["rigs"] },
  "repos": {
    "common":   { "dots": "git@github.com:me/dots.git" },
    "personal": { "notes": "https://github.com/me/notes.git", "fork": "git@github.com:dup/fork.git" },
    "work":     { "api": "git@github.com:acme/api.git", "tool": "git@github.com:dup/tool.git", "up": "https://github.com/nixos/nixpkgs.git" },
    "rigs":     { "rig": "git@github.com:labco/rig.git" },
    "LabMac":   { "x": "git@github.com:elsewhere/x.git" }
  } }
EOF
cp "$T/repos.base.json" "$G/repos.json"
hostdir() { mkdir -p "$G/hosts/$1"; printf '{ ... }: { imports = [ ../common ]; %s }\n' "$2" > "$G/hosts/$1/default.nix"; }
hostdir AddMac   'sc.eraseReady.gitOwners.sides = { field = [ "fieldco" ]; work = [ "acme" "acme-labs" ]; };'
hostdir TwoMac   'sc.eraseReady.gitOwners.sides.lab = [ "labco" "acme" ];'
hostdir WordMac  'sc.eraseReady.gitOwners.sides.other = [ "someone" ];'
hostdir DeclMac  'sc.eraseReady.gitSides = { scratch = "nowhere"; };'
hostdir SoloMac  'sc.eraseReady.gitSides = { a = "none"; b = "work"; c = "solo"; };'
hostdir ThirdMac 'sc.eraseReady.gitOwners.thirdParty = [ "labco" ];'
hostdir ClashMac 'sc.eraseReady.gitOwners = { thirdParty = [ "labco" ]; sides.lab = [ "labco" ]; };'
# One evaluation for every host of the tree: per host the owner table as an
# option, the line paths.env carries (null when the variable is absent), and
# the failed assertions that speak of the sides.
sides_all() { nix eval --json "path:$1#darwinConfigurations" --apply 'hs: builtins.mapAttrs (_: h: let
    c = h.config; flat = builtins.replaceStrings ["\n"] [" "];
    m = builtins.match ".* SC_GIT_OWNERS=.([a-z0-9:| -]*). .*" (flat c.environment.etc."system-config/paths.env".text);
  in {
    inherit (c.sc.eraseReady.gitOwners) sides;
    table = if m == null then null else builtins.head m;
    failed = builtins.filter (s: builtins.match ".*(gitOwners|gitSides|repos[.]json).*" s != null)
      (map (a: flat a.message) (builtins.filter (a: !a.assertion) c.assertions));
  }) hs' 2>"$T/nix.err" || tail -1 "$T/nix.err"; }
out=$(sides_all "$G")
is_json "each side's owners are those of its scopes; an owner two sides share and a third-party upstream are on neither" "$out" '.LabMac.sides' '{"lab":["labco"],"personal":["me"],"work":["acme"]}'
is_json "... rendered as one table, a side's label before its owners" "$out" '.LabMac.table' '"lab:labco|personal:me|work:acme"'
is_json "... the same on a Mac of any label (the table is the tree's, not the role's)" "$out" '[.HomeMac.table, .DeskMac.table, .SoloMac.table] | unique' '["lab:labco|personal:me|work:acme"]'
is_json "... and no assertion about the sides fails" "$out" '[.LabMac.failed, .HomeMac.failed, .DeskMac.failed] | add' '[]'
is_json "a host that adds a side and replaces one list keeps the others" "$out" '.AddMac.sides' '{"field":["fieldco"],"lab":["labco"],"personal":["me"],"work":["acme","acme-labs"]}'
is_json "... in its table too" "$out" '[.AddMac.table, .AddMac.failed]' '["field:fieldco|lab:labco|personal:me|work:acme acme-labs",[]]'
is_json "an owner put on two sides fails the build, by name" "$out" '.TwoMac.failed | map(contains("acme is on more than one side"))' '[true]'
is_json "a side named with one of git-WIP's answers fails the build" "$out" '.WordMac.failed | map(contains("other cannot name a side"))' '[true]'
is_json "a folder declared for a side nobody is fails the build" "$out" '.DeclMac.failed | map(contains("scratch is declared for a side that is neither"))' '[true]'
is_json "a folder may be declared none, a side with owners, or the host's own role" "$out" '.SoloMac.failed' '[]'
is_json "a third-party owner leaves a side's default, and the side stays (with nobody on it)" "$out" '[.ThirdMac.sides, .ThirdMac.table, .ThirdMac.failed]' '[{"lab":[],"personal":["me"],"work":["acme","nixos"]},"lab:|personal:me|work:acme nixos",[]]'
is_json "an owner listed as third-party and on a side fails the build" "$out" '.ClashMac.failed | map(contains("labco is listed as thirdParty and as a side"))' '[true]'
# The manifest's own mistakes.
jq '.sides = { work: ["work"], personal: ["common", "personal"], both: ["rigs"] }' "$T/repos.base.json" > "$G/repos.json"
is_json "a side in repos.json named with an answer word fails the build" "$(sides_all "$G")" '.LabMac.failed | map(contains("both cannot name a side"))' '[true]'
jq '.sides.lab = ["rigs", "gone"]' "$T/repos.base.json" > "$G/repos.json"
out=$(sides_all "$G")
is_json "a side naming a scope the manifest lacks fails the build" "$out" '.LabMac.failed | map(contains("names a scope the file does not have: gone"))' '[true]'
is_json "... on every Mac, since the manifest is everyone's" "$out" '[.HomeMac.failed, .DeskMac.failed] | map(length)' '[1,1]'
jq 'del(.sides)' "$T/repos.base.json" > "$G/repos.json"
out=$(sides_all "$G")
is_json "a manifest that names no sides gives an empty table, present in paths.env" "$out" '[.LabMac.sides, .LabMac.table, .LabMac.failed]' '[{},"",[]]'
is_json "... and a host may still write its own" "$out" '[.AddMac.sides, .AddMac.table]' '[{"field":["fieldco"],"work":["acme","acme-labs"]},"field:fieldco|work:acme acme-labs"]'
# The registry refuses an answer word as a role; a host folder that forces
# one past it must fail too, or every owner-unknown repository would read as
# that Mac's own.
mkdir -p "$G/hosts/LabMac"; printf '{ lib, ... }: { imports = [ ../common ]; sc.role = lib.mkForce "unknown"; }\n' > "$G/hosts/LabMac/default.nix"
out=$(ev "$G" darwinConfigurations.LabMac.config.sc.role)
expect "a host folder cannot force an answer word as its role" "$(grep -E '^[[:space:]]*error: ' <<<"$out" | tail -1)" 'sc.role'

echo "== a label is only a label: a shipped role under another name is the same Mac"
# The lint check refuses the plain spellings of "compare the role with a
# name"; this does not depend on spelling. Each shipped role file is copied
# under an invented label, and a host of that label must evaluate to what a
# host of the shipped label does, once the label and the host name themselves
# are put back: the variables and files, every agent's whole config, every
# activation script, the package names. The MCP registry's own role gates are
# taken out of this tree, because a gate is the label used as a label.
S="$T/same"; scratch_flake "$S"
cp "$S/hosts/roles/personal.nix" "$S/hosts/roles/labq7.nix"; cp "$S/hosts/roles/work.nix" "$S/hosts/roles/labw7.nix"
jq 'del(.servers[].role)' "$S/mcp-registry.json" > "$T/reg.json" && cp "$T/reg.json" "$S/mcp-registry.json"
printf '{ %s }\n' "$(entry Maca personal) $(entry Macb labq7) $(entry Macc work) $(entry Macd labw7)" > "$S/hosts/registry.nix"
whole() {   # whole <host> <its label> <the shipped label> <the shipped label's host>
  nix eval --json "path:$S#darwinConfigurations.$1.config" --apply 'c: let h = c.home-manager.users.tester; in {
      sc = c.sc; env = c.environment.etc."system-config/paths.env".text; etc = builtins.attrNames c.environment.etc;
      agents = builtins.mapAttrs (_: a: a.config) h.launchd.agents; daemons = builtins.attrNames c.launchd.daemons;
      files = builtins.mapAttrs (_: f: f.text) h.home.file; act = builtins.mapAttrs (_: v: v.data) h.home.activation;
      packages = map (p: p.name or "") (h.home.packages ++ c.environment.systemPackages);
    }' 2>"$T/nix.err" \
    | sed -E "s#/nix/store/[a-z0-9]{32}-#/nix/store/H-#g; s#$1#$4#g; s#$(printf '%s' "$1" | tr 'A-Z' 'a-z')#$(printf '%s' "$4" | tr 'A-Z' 'a-z')#g; s#$2#$3#g" > "$T/whole.$1.json"
  [ -s "$T/whole.$1.json" ] && jq -e . "$T/whole.$1.json" >/dev/null 2>&1
}
same() {    # same <what> <host a> <host b>: equal, or the first few places that differ
  if cmp -s "$T/whole.$2.json" "$T/whole.$3.json"; then pass "$1"; return; fi
  fail "$1: differs at $(jq -n -c --slurpfile a "$T/whole.$2.json" --slurpfile b "$T/whole.$3.json" '[ $a[0] | paths(scalars) ] | map(select(. as $p | ($a[0] | getpath($p)) != ($b[0] | getpath($p))) | map(tostring) | join(".")) | .[0:6]' 2>/dev/null)"
}
if whole Maca personal personal Maca && whole Macb labq7 personal Maca && whole Macc work work Macc && whole Macd labw7 work Macc; then
  pass "four invented hosts evaluate ($(jq -r '.agents | length' "$T/whole.Maca.json") agents, $(jq -r '.act | length' "$T/whole.Maca.json") activation entries, $(jq -r '.files | length' "$T/whole.Maca.json") home files compared)"
  same "the personal role under another name is the same Mac" Maca Macb
  same "the work role under another name is the same Mac" Macc Macd
  if cmp -s "$T/whole.Maca.json" "$T/whole.Macc.json"; then fail "the two shipped roles evaluate alike, so the comparison shows nothing"; else pass "the two shipped roles do differ, so the comparison can fail"; fi
else
  fail "the four invented hosts did not evaluate: $(tail -1 "$T/nix.err" | cut -c1-200)"
fi

echo "== a shipped role stops the build until its host has accepted it"
# hosts/roles/personal.nix and work.nix describe the maintainer's own Macs
# and are shipped under labels anyone may type, so a host that types one gets
# a failed assertion, until it sets sc.acceptShippedRole
# (2026-12-20; a warning until 2026-12-27). A label with no module never does, and
# a copy of the file under another label is the user's own file.
S="$T/shipped"; scratch_flake "$S"
printf '{ %s }\n' "$(entry HomeMac personal) $(entry DeskMac work) $(entry LabMac lab) $(entry OkMac personal)" > "$S/hosts/registry.nix"
mkdir -p "$S/hosts/OkMac"
printf '{ ... }: { imports = [ ../common ]; sc.acceptShippedRole = true; }\n' > "$S/hosts/OkMac/default.nix"
shipped() { nix eval --json "path:$S#darwinConfigurations.$1.config.assertions" --apply 'as: builtins.filter (w: builtins.match ".*shipped role.*" w != null) (map (a: if a.assertion then "" else a.message) as)' 2>"$T/nix.err" || tail -1 "$T/nix.err"; }
out=$(shipped HomeMac)
expect "the personal role's host is refused, naming the role" "$out" 'shipped role \"personal\"'
expect "... says it describes the maintainer's own Mac" "$out" "maintainer's own Mac"
expect "... names the passwordless sudo session" "$out" 'passwordless sudo session'
expect "... names Remote Login" "$out" 'Remote Login'
expect "... names the cache push and the MCP servers" "$out" 'personal.mcp-registry.json'
expect "... and says how to proceed" "$out" 'sc.acceptShippedRole = true'
out=$(shipped DeskMac)
expect "the work role's host is refused, naming the role" "$out" 'shipped role \"work\"'
expect "... and the trusted user" "$out" 'trusting your user'
is_json "a label with no module is not refused" "$(shipped LabMac)" 'length' '0'
is_json "a host that accepted the role is not refused" "$(shipped OkMac)" 'length' '0'
for h in $REG_HOSTS; do
  w=$(nix eval --json "path:$W#darwinConfigurations.\"$h\".config.assertions" --apply 'as: map (a: a.message) (builtins.filter (a: !a.assertion) as)' 2>"$T/nix.err" || tail -1 "$T/nix.err")
  if [ "$w" = "[]" ]; then pass "a declared host meets every assertion"; else fail "a declared host does not build: $w"; fi
done

echo "== a registry the MCP generator would refuse fails host evaluation"
S="$T/mcp"; scratch_flake "$S"
printf '{"policy":{"approval":"approve"},"servers":{}}\n' > "$S/mcp-registry.json"
out=$(ev "$S" darwinConfigurations."$REG_ANY".config.networking.hostName)
expect "the build stops before activation could" "$out" 'mcp-registry.json: `servers` is not a list'

finish
