#!/usr/bin/env bash
# hosts/owner.nix's optional `cloud`, through the real flake in scratch copies
# of this checkout. Until 2026-12-26 the three iCloud folders this flake uses
# (the machine's area with the age key, the folder bootstrap.sh is published
# to, the installers) were spelled in flake.nix and in bootstrap.sh, so no
# owner could keep them anywhere else. Now each is the owner's to place, the
# defaults are where they were, and the published bootstrap.sh carries the
# two it needs before the flake exists.
# Evaluation and one small text build; nothing is switched.
set -u
# shellcheck source=test/host-registry/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
command -v nix >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { echo "SKIP nix and jq are needed"; echo "all passed"; exit 77; }
SYS=$(nix eval --raw --impure --expr builtins.currentSystem)

# An invented owner and one invented host: nothing of a real one is evaluated.
owner_file() {
  cat > "$1/hosts/owner.nix" <<EOF
{
  labelPrefix = "org.example.fleet";
  timeZone    = "Europe/London";
  repoDir     = "Github/fleet";
  repoUrl     = "https://example.org/fleet.git";
  git = { name = "Tester"; email = "owner@example.com"; };
  $2
}
EOF
  printf '{ testhost = { role = "mac"; system = "aarch64-darwin"; user = "tester"; claudeAccount = "owner@example.com"; personalAccount = "owner@example.com"; }; }\n' > "$1/hosts/registry.nix"
}
# declared <dir>: what paths.env tells the scripts, with every feature that
# declares one of these folders turned on, and then the activation text, which
# is where the published bootstrap.sh's destination is written.
declared() {
  nix eval --raw "path:$1#darwinConfigurations.testhost" --apply 'c: let k = (c.extendModules { modules = [ {
    sc.features.bootstrapCopy = true; sc.features.flakeBundle = true; sc.features.iosSetup = true;
    sc.features.safariBridge = true; sc.features.safariIosExport = true; sc.features.mdmEnrollment = true;
  } ]; }).config; in k.environment.etc."system-config/paths.env".text + "\n"
    + builtins.concatStringsSep "\n" (map (s: s.text or "") (builtins.attrValues k.system.activationScripts))' 2>"$T/nix.err" || tail -3 "$T/nix.err"
}
IC="/Users/tester/Library/Mobile Documents/com~apple~CloudDocs"
line() { expect "$1" "$2" "$3='$4'"; }
rendered() { local o; o=$(nix build --no-link --print-out-paths "path:$1#packages.$SYS.bootstrap" 2>&1 | tail -1); cat "$o" 2>/dev/null || printf '%s\n' "$o"; }

echo "== no cloud: every folder is where it always was"
S="$T/none"; scratch_flake "$S"; owner_file "$S" ""
out=$(declared "$S")
line "the machine's area"        "$out" SC_ICLOUD_SYSTEM            "$IC/Documents/[90] System"
line "the age key in it"         "$out" SC_AGE_KEY                  "$IC/Documents/[90] System/age-key.txt"
expect "the published bootstrap" "$out" "act_publish_bootstrap \"$IC/Documents/[03] Reference Docs/bootstrap.sh\""
line "the MDM profile beside it" "$out" SC_MDM_PROFILE              "$IC/Documents/[03] Reference Docs/MDM Profile - enrollmentProfile.mobileconfig"
line "the installers"            "$out" SC_CUSTOM_APPS_DIR          "$IC/Custom Apps"
line "the Safari hand-over"      "$out" SC_SAFARI_EXTENSIONS_DIR    "$IC/Custom Apps/Safari Extensions"
boot=$(rendered "$S")
expect "bootstrap.sh carries the default area"   "$boot" 'ICLOUD_SYSTEM_REL="Documents/[90] System"'
expect "and the default folder it is found in"   "$boot" 'ICLOUD_BOOTSTRAP_REL="Documents/[03] Reference Docs"'

echo "== a value that would cut paths.env short is refused, whichever option it comes from"
failed() {   # failed <dir>: the messages of the assertions that fail with that iosSetup.dir
  nix eval --json "path:$S#darwinConfigurations.testhost" --apply "c: map (a: a.message) (builtins.filter (a: !a.assertion)
    (c.extendModules { modules = [ { sc.features.iosSetup = true; sc.iosSetup.dir = \"$1\"; } ]; }).config.assertions)" 2>&1 | tail -1
}
expect "a plain folder passes" "$(failed "/Users/tester/The phone")" "[]"
expect "an apostrophe is refused, by name" "$(failed "/Users/tester/Sam's phone")" "SC_IOS_SETUP_DIR='/Users/tester/Sam's phone'"

echo "== cloud names one folder for all of it"
S="$T/one"; scratch_flake "$S"; owner_file "$S" 'cloud = { system = "System"; bootstrap = "System"; apps = "System/Custom Apps"; };'
out=$(declared "$S")
line "the machine's area"        "$out" SC_ICLOUD_SYSTEM            "$IC/System"
line "the age key"               "$out" SC_AGE_KEY                  "$IC/System/age-key.txt"
line "the SSH folder"            "$out" SC_SSH_DIR                  "$IC/System/SSH"
line "the credentials"           "$out" SC_CREDENTIALS_DIR          "$IC/System/Credentials"
line "the signing certificates"  "$out" SC_SIGNING_CERTIFICATES_DIR "$IC/System/Certificates"
line "the flake's copy"          "$out" SC_FLAKE_BUNDLE             "$IC/System/Flake/fleet.bundle"
line "the phone's setup"         "$out" SC_IOS_SETUP_DIR            "$IC/System/iOS Setup"
expect "the published bootstrap" "$out" "act_publish_bootstrap \"$IC/System/bootstrap.sh\""
line "the MDM profile beside it" "$out" SC_MDM_PROFILE              "$IC/System/MDM Profile - enrollmentProfile.mobileconfig"
line "the installers"            "$out" SC_CUSTOM_APPS_DIR          "$IC/System/Custom Apps"
line "the Safari hand-over"      "$out" SC_SAFARI_EXTENSIONS_DIR    "$IC/System/Custom Apps/Safari Extensions"
refuse "nothing is left pointing at the default area" "$out" "$IC/Documents/[90] System"
refuse "nor at the default folder for bootstrap.sh"   "$out" "$IC/Documents/[03] Reference Docs/bootstrap.sh"
boot=$(rendered "$S")
expect "bootstrap.sh carries the owner's area"  "$boot" 'ICLOUD_SYSTEM_REL="System"'
expect "and the folder it is published to"      "$boot" 'ICLOUD_BOOTSTRAP_REL="System"'
refuse "and no longer the default one"          "$boot" 'ICLOUD_SYSTEM_REL="Documents/[90] System"'
# The rendered script resolves the area where the owner said, by its own lines.
got=$(HOME=/Users/tester bash -c "$(sed -n '/^: "${ICLOUD:=/p; /^ICLOUD_SYSTEM_REL=/p; /^ICLOUD_SYSTEM=/p' <<<"$boot")"'; printf %s "$ICLOUD_SYSTEM"' 2>&1)
if [ "$got" = "$IC/System" ]; then pass "the script's own ICLOUD_SYSTEM is that folder"; else fail "the script's own ICLOUD_SYSTEM is that folder"; printf '     got: %s\n' "$got"; fi

echo "== one field named: the others keep their defaults"
S="$T/some"; scratch_flake "$S"; owner_file "$S" 'cloud = { apps = "Installers"; };'
out=$(declared "$S")
line "the installers moved"       "$out" SC_CUSTOM_APPS_DIR         "$IC/Installers"
line "the machine's area did not" "$out" SC_ICLOUD_SYSTEM           "$IC/Documents/[90] System"

echo "== cloud.config: the settings themselves are a folder in iCloud"
all='system = "System"; bootstrap = "System"; apps = "System/Custom Apps";'
S="$T/config"; scratch_flake "$S"; owner_file "$S" "cloud = { $all config = \"System/Config\"; };"
sed -i '' -e '/^ *repoDir *=/d' -e '/^ *repoUrl *=/d' "$S/hosts/owner.nix"
out=$(declared "$S")
line "it is what every script is told to build" "$out" SC_SYSTEM_REPO "$IC/System/Config"
line "the machine's area is beside it"          "$out" SC_ICLOUD_SYSTEM "$IC/System"
boot=$(rendered "$S")
expect "bootstrap.sh is told the same folder" "$boot" 'REPO_DIR="Library/Mobile Documents/com~apple~CloudDocs/System/Config"'
expect "and that there is nothing to clone"   "$boot" 'REPO_URL_DEFAULT=""'
refused() {   # refused <name> <cloud set> <words> [keep]
  local s="$T/refused"; rm -rf "$s"; scratch_flake "$s"; owner_file "$s" "cloud = { $2 };"
  [ -n "${4:-}" ] || sed -i '' -e '/^ *repoDir *=/d' -e '/^ *repoUrl *=/d' "$s/hosts/owner.nix"
  expect "$1" "$(nix eval --raw "path:$s#darwinConfigurations.testhost.config.sc.role" 2>&1)" "$3"
}
# The folder is copied into the store, which every account can read.
refused "refused: the folder the key is in"     "$all config = \"System\";"  'cloud.config must be a folder of its own'
refused "refused: a folder above it"            'system = "A/B"; config = "A";' 'cloud.system ("A/B") is inside it'
refused "refused: a folder above it, in other letter case" 'config = "documents";'  'cloud.system ("Documents/[90] System") is inside it'
refused "refused: the installers inside it"     'apps = "Set/Apps"; config = "Set";' 'cloud.apps ("Set/Apps") is inside it'
refused "refused: a path that is not plain"     'config = "/System/Config";'   'cloud.config must be a plain path below the iCloud Drive folder'
refused "refused: a character Nix reads as its own" 'config = "Set #1";'         'cloud.config must not contain # or ?'
refused "refused: repoDir beside it"            "$all config = \"System/Config\";" 'repoDir and cloud.config both say where your settings are' keep
refused "a neighbour with a longer name is not inside" 'system = "Set2"; config = "Set"; apps = 1;' 'cloud.apps must be a plain path'

echo "== claudeFolder: one folder in the owner's own Drive for Claude's three"
GD="/Users/tester/Library/CloudStorage/GoogleDrive-owner@example.com/My Drive"
out=$(declared "$T/none")
line "left out, the hive is where it was" "$out" SC_HIVE_DIR "$GD/[01] Personal/[10] Claude Hive"
S="$T/claude"; scratch_flake "$S"; owner_file "$S" 'claudeFolder = "Mine/[09] Claude";'
out=$(declared "$S")
line "the conversations"  "$out" SC_ARCHIVE_DIR   "$GD/Mine/[09] Claude/[01] Claude Conversations"
line "the artifacts"      "$out" SC_ARTIFACTS_DIR "$GD/Mine/[09] Claude/[02] Artifacts & Reports"
line "the hive"           "$out" SC_HIVE_DIR      "$GD/Mine/[09] Claude/[03] Claude Hive"
line "and the folder the viewer is deployed for" "$out" SC_PERSONAL_ARTIFACTS_DIR "$GD/Mine/[09] Claude/[02] Artifacts & Reports"
S="$T/claude-work"; scratch_flake "$S"
owner_file "$S" 'workAccount = "me@employer.example"; claudeFolder = "Mine/[09] Claude";'
printf '{ testhost = { role = "mac"; system = "aarch64-darwin"; user = "tester"; claudeAccount = "me@employer.example"; personalAccount = "owner@example.com"; }; }\n' > "$S/hosts/registry.nix"
out=$(declared "$S")
line "a work account's Drive keeps its own places" "$out" SC_HIVE_DIR "${GD/owner@example.com/me@employer.example}/[01] Work/[06] Claude Hive"
line "and that Mac knows the owner's folder"       "$out" SC_PERSONAL_ARTIFACTS_DIR "$GD/Mine/[09] Claude/[02] Artifacts & Reports"
S="$T/bad"; rm -rf "$S"; scratch_flake "$S"; owner_file "$S" 'claudeFolder = "/Claude";'
expect "refused: a path that is not plain" "$(nix eval --raw "path:$S#darwinConfigurations.testhost.config.sc.role" 2>&1)" 'claudeFolder must be a plain path below My Drive'

echo "== a malformed cloud is one named error"
# Each is the literal text Nix is handed inside an indented string.
# shellcheck disable=SC2016
for bad in '/System' 'System/' 'a/../b' "it's" 'a$b' ''; do
  S="$T/bad"; rm -rf "$S"; scratch_flake "$S"; owner_file "$S" "cloud = { system = ''$bad''; };"
  out=$(nix eval --raw "path:$S#darwinConfigurations.testhost.config.sc.role" 2>&1)
  expect "refused: [$bad]" "$out" 'cloud.system must be a plain path below the iCloud Drive folder'
done
S="$T/unknown"; rm -rf "$S"; scratch_flake "$S"; owner_file "$S" 'cloud = { sytem = "System"; };'
out=$(nix eval --raw "path:$S#darwinConfigurations.testhost.config.sc.role" 2>&1)
expect "a misspelt field is unknown" "$out" 'unknown field `cloud.sytem`'
S="$T/notset"; rm -rf "$S"; scratch_flake "$S"; owner_file "$S" 'cloud = "System";'
out=$(nix eval --raw "path:$S#darwinConfigurations.testhost.config.sc.role" 2>&1)
expect "a string is not a set" "$out" 'cloud must be a set'

finish
