#!/usr/bin/env bash
# What a flake built on this one gets by default (lib.mkFleet with a registry
# and an owner of its own), by EVALUATING a scratch copy of the tree:
#
#   bash test/catalogue/adopter.sh
#   ADOPTER_SRC=<tree> bash test/catalogue/adopter.sh   # a tree of your own
#
#   1. two users in the registry: every host evaluates with bootstrapCopy
#      off (the published bootstrap.sh checks one short name), and the same
#      registry with it on is refused by a message that names the toggle;
#   2. no binary cache is trusted until a host names one, and the first
#      switch's darwin-rebuild adds none either;
#   3. sc.relock.push renders as SC_RELOCK_PUSH, off by default;
#   4. a toggle that needs another (catalogue `requires`) is refused for a
#      hand-written host, with both names in the message;
#   6. no workAccount and no personalAccount: nothing is mounted for them;
#   7. sc.locale.lang is unset by default (en_US.UTF-8 where remoteShell is on);
#   8. a caller's own repos.json is the one the modules read;
#   10. mkFleet refuses an unknown or missing argument by name, names the
#       caller's own files in its errors, and refuses a system but Apple silicon;
#   11. git's pager and delta settings follow modernCli;
#   12. the iCloud mirror without a workAccount fails the build;
#   9. sudo's PAM stack (sudo_local, pam_reattach, the Watch module) is
#      managed and built only where sudoTouchId is on.
# ADOPTER_SRC lets a mutation proof point it at a tree with a fix undone.
# Nothing is built or switched; every name is invented.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

if ! command -v nix >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  printf 'SKIP  nix or jq is not available here\n0 passed, 0 failed\n'
  exit 77
fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

if [ -n "${ADOPTER_SRC:-}" ]; then
  S="$ADOPTER_SRC"
else
  S="$T/tree"; mkdir -p "$S"
  # Tracked and untracked files git does not ignore: the suite runs before a commit.
  if ! git -C "$W" rev-parse --git-dir >/dev/null 2>&1; then
    printf 'SKIP  not a git checkout\n0 passed, 0 failed\n'; exit 77
  fi
  git -C "$W" ls-files -z --cached --others --exclude-standard | (cd "$W" && xargs -0 tar -cf -) | tar -xf - -C "$S"
fi

# A host folder that opts in to what the adopter has to choose.
mkdir -p "$T/hosts/testhost-a"
cat > "$T/hosts/testhost-a/default.nix" <<EOF
{
  imports = [ "$S/hosts/common/default.nix" ];
  sc.cache.substituters = [ { inherit (import "$S/hosts/common/fleet-cache.nix") url publicKey; } ];
  sc.relock.push = true;
  sc.locale.lang = "en_US.UTF-8";
}
EOF
cat > "$T/repos.json" <<'EOF'
{ "cloneEveryScope": false,
  "sides": { "mine": ["mine"] },
  "repos": { "mine": { "tool": "git@github.com:someorg/tool.git" } } }
EOF
sed -e "s#@SRC@#$S#g" -e "s#@HOSTS@#$T/hosts#g" -e "s#@REPOS@#$T/repos.json#g" \
  "$W/test/catalogue/adopter.nix" > "$T/adopter.nix"

echo "================ evaluating the scratch fleet"
if ! nix eval --impure --json --file "$T/adopter.nix" > "$T/r.json" 2> "$T/err"; then
  printf '  FAIL  the scratch fleet did not evaluate: %s\n' "$(grep -v '^warning' "$T/err" | tail -4)"
  printf '0 passed, 1 failed\n'; exit 1
fi
q() { jq -c "$1" "$T/r.json"; }
qr() { jq -r "$1" "$T/r.json"; }

echo "================ 1. two users, bootstrapCopy at its default"
is "the host evaluates down to its system derivation" "$(q '.twoUsersOff.drv | test("^/nix/store/.*[.]drv$")')" true
is "the registry has two users" "$(q '.twoUsersOff.users')" 2
is "the published copy is not written into the activation" "$(q '.twoUsersOff.publishes')" false
is "bootstrapCopy on with two users is refused" "$(q '.twoUsersOn')" false
# The refusal's own text, from a direct evaluation of the one host.
cat > "$T/on.nix" <<EOF
let
  flake = builtins.getFlake "path:$S";
  ownerT = import "$S/template/owner.nix";
  h = user: { role = "mac"; system = "aarch64-darwin"; inherit user; claudeAccount = "owner@example.com"; };
  f = flake.lib.mkFleet { registry = { testhost-a = h "alpha"; testhost-b = h "beta"; }; owner = ownerT; };
in (f.darwinConfigurations.testhost-a.extendModules { modules = [ { sc.features.bootstrapCopy = true; } ]; }).config.system.activationScripts.postActivation.text
EOF
nix eval --impure --raw --file "$T/on.nix" > /dev/null 2> "$T/on.err"
case "$(cat "$T/on.err")" in
  *alpha*beta*"sc.features.bootstrapCopy"*) ok "the refusal names the toggle and both users" ;;
  *) bad "the refusal names the toggle and both users ($(grep -v '^warning' "$T/on.err" | tail -2))" ;;
esac
is "one user, bootstrapCopy on: the step is still there" "$(q '.oneUserOn')" true

echo "================ 2. no cache is trusted until a host names one"
is "sc.cache.substituters is empty by default" "$(q '.cache.declared')" '[]'
is "the daemon's extra substituters are the third party's alone" "$(q '.cache.daemon | map(test("nix-community"))')" '[true]'
fleetUrl="$(q '.cache.fleetUrl')"
is "... and the flake author's cache is not among them" "$(q ".cache.daemon | index($fleetUrl)")" null
case "$(q '.cache.app')" in
  *"/bin/darwin-rebuild\"") ok "the first switch's darwin-rebuild is the plain one (no --option)" ;;
  *) bad "the first switch's darwin-rebuild is the plain one ($(q '.cache.app'))" ;;
esac
is "a host that names the cache declares it" "$(q '.cache.optedDeclared')" "[$fleetUrl]"
is "... and the daemon trusts it" "$(q ".cache.optedDaemon | index($fleetUrl) != null")" true
case "$(q '.cache.optedApp')" in
  *"/bin/darwin-rebuild\"") bad "... and the first switch's darwin-rebuild is the wrapper that adds it ($(q '.cache.optedApp'))" ;;
  *) ok "... and the first switch's darwin-rebuild is the wrapper that adds it" ;;
esac

echo "================ 3. the relock push"
is "off by default: SC_RELOCK_PUSH='0'" "$(q '.relock.default')" true
is "on where a host says so: SC_RELOCK_PUSH='1'" "$(q '.relock.optedIn')" true

echo "================ 4. a toggle that needs another"
is "skillPacks without claudeCode is refused" "$(q '.requires.alone | length')" 1
case "$(q '.requires.alone[0]')" in
  *"sc.features.skillPacks"*"sc.features.claudeCode"*) ok "... naming both toggles" ;;
  *) bad "... naming both toggles ($(q '.requires.alone'))" ;;
esac
is "claudeHive without claudeCode is refused" "$(q '.requires.hive | length')" 1
is "both on: nothing refused" "$(q '.requires.both')" '[]'
is "the default host: nothing refused" "$(q '.requires.none')" '[]'

echo "================ 6. no work account, no personal account"
is "the owner file of the template names no workAccount" "$(q '.noAccounts.ownerHasNone')" true
is "SC_WORK_ACCOUNT is empty" "$(q '.noAccounts.work')" true
is "SC_WORK_MY_DRIVE is empty, not a mount named for nobody" "$(q '.noAccounts.workDrive')" true
is "SC_PERSONAL_ACCOUNT is empty" "$(q '.noAccounts.personal')" true
is "SC_PERSONAL_MY_DRIVE is empty" "$(q '.noAccounts.personalDrive')" true
is "a null workAccount evaluates" "$(q '.nullWork')" true
is "a malformed workAccount is still refused" "$(q '.badWork')" false

echo "================ 7. the locale"
is "sc.locale.lang is unset by default" "$(q '.locale.default')" null
is "and set where a host says so" "$(q '.locale.opted')" '"en_US.UTF-8"'
is "remoteShell brings a UTF-8 default (mosh refuses to start without one)" "$(q '.locale.remote')" '"en_US.UTF-8"'
is "... and a host's own locale wins over it" "$(q '.locale.remoteOwn')" '"de_DE.UTF-8"'

echo "================ 9. sudo's PAM stack is the host's to ask for"
is "a host with every toggle at its default does not manage /etc/pam.d/sudo_local" "$(q '.sudo.managedByDefault')" false
drv="$(qr '.sudo.drv')"
is "... and its closure holds neither pam-watchid-local nor pam-reattach" \
   "$(nix-store -qR "$drv" 2>/dev/null | grep -Ec 'pam-watchid|pam-reattach')" 0
is "sudoTouchId turns the file on" "$(q '.sudo.touchManaged')" true
case "$(qr '.sudo.touchText')" in
  *pam_reattach.so*pam_tid.so*) ok "... with pam_reattach and Touch ID" ;;
  *) bad "... with pam_reattach and Touch ID ($(q '.sudo.touchText'))" ;;
esac
case "$(qr '.sudo.touchText')" in
  *pam_watchid*) bad "... and no Watch line until watchIdSudo says so" ;;
  *) ok "... and no Watch line until watchIdSudo says so" ;;
esac
case "$(qr '.sudo.bothText')" in
  *pam_reattach.so*pam_watchid_local.so*pam_tid.so*) ok "watchIdSudo adds the Watch line before Touch ID" ;;
  *) bad "watchIdSudo adds the Watch line before Touch ID ($(q '.sudo.bothText'))" ;;
esac
case "$(q '.sudo.watchAlone')" in
  *"sc.features.watchIdSudo"*"sc.features.sudoTouchId"*) ok "watchIdSudo without sudoTouchId is refused, naming both" ;;
  *) bad "watchIdSudo without sudoTouchId is refused, naming both ($(q '.sudo.watchAlone'))" ;;
esac
is "nix-darwin's own touchIdAuth works where sudoTouchId is off" "$(q '.sudo.nativeFlag')" true
is "... without a refusal" "$(q '.sudo.nativeFlagFails')" '[]'
case "$(q '.sudo.flagWithTouch')" in
  *"sc.features.sudoTouchId"*) ok "touchIdAuth beside sudoTouchId is refused (the file would ignore it)" ;;
  *) bad "touchIdAuth beside sudoTouchId is refused ($(q '.sudo.flagWithTouch'))" ;;
esac

echo "================ 10. mkFleet refuses what it does not understand"
# A misspelt optional argument used to build the host from fleet's own
# hosts/common/ and ignore the caller's overrides without a word.
fleet_err() {   # fleet_err <mkFleet arguments as a nix attrset body>: the evaluation's error text, or OK
  local expr="let flake = builtins.getFlake \"path:$S\"; ownerT = import \"$S/template/owner.nix\";
    host = { role = \"mac\"; system = \"aarch64-darwin\"; user = \"alpha\"; claudeAccount = \"owner@example.com\"; };
    reg = { testhost-a = host; }; in
    (flake.lib.mkFleet { $1 }).darwinConfigurations.testhost-a.config.time.timeZone"
  if nix eval --impure --raw --expr "$expr" >"$T/fe.out" 2>"$T/fe.err"; then echo OK; else grep -E '^[[:space:]]*error: ' "$T/fe.err" | tail -1; fi
}
case "$(fleet_err 'registry = reg; owner = ownerT; hostDir = ./.;')" in
  *"unknown argument(s) hostDir"*) ok "a misspelt argument is refused by name" ;;
  *) bad "a misspelt argument is refused by name ($(fleet_err 'registry = reg; owner = ownerT; hostDir = ./.;'))" ;;
esac
case "$(fleet_err 'registry = reg;')" in
  *"missing argument(s) owner"*) ok "a missing owner is refused by name" ;;
  *) bad "a missing owner is refused by name ($(fleet_err 'registry = reg;'))" ;;
esac
case "$(fleet_err 'owner = ownerT;')" in
  *"missing argument(s) registry"*) ok "a missing registry is refused by name" ;;
  *) bad "a missing registry is refused by name ($(fleet_err 'owner = ownerT;'))" ;;
esac
is "the arguments it does take evaluate" "$(fleet_err 'registry = reg; owner = ownerT; hostsDir = ./.; rolesDir = ./.; reposFile = "$S/repos.json"; rev = "r"; shortRev = "r"; registryName = "registry.nix"; ownerName = "owner.nix";')" "OK"
out="$(fleet_err 'registry = reg; owner = ownerT // { timeZone = "no zone"; };')"
case "$out" in
  *"hosts/owner.nix: timeZone"*) ok "an owner error names fleet's own file by default" ;;
  *) bad "an owner error names fleet's own file by default ($out)" ;;
esac
out="$(fleet_err 'registry = reg; owner = ownerT // { timeZone = "no zone"; }; ownerName = "owner.nix";')"
case "$out" in
  *"error: owner.nix: timeZone"*) ok "... and the caller's own file name when it gives one" ;;
  *) bad "... and the caller's own file name when it gives one ($out)" ;;
esac
out="$(fleet_err 'registry = { testhost-a = host // { user = "Bad User"; }; }; owner = ownerT; registryName = "registry.nix";')"
case "$out" in
  *"error: registry.nix, host testhost-a: user must be"*) ok "a registry error names the caller's file too" ;;
  *) bad "a registry error names the caller's file too ($out)" ;;
esac
out="$(fleet_err 'registry = { testhost-a = host // { system = "x86_64-darwin"; }; }; owner = ownerT;')"
case "$out" in
  *"host testhost-a: system must be \"aarch64-darwin\""*) ok "x86_64-darwin is refused at the registry, naming the host" ;;
  *) bad "x86_64-darwin is refused at the registry, naming the host ($out)" ;;
esac
is "a null sshKey is no key, as a null workAccount is no account" "$(fleet_err 'registry = reg; owner = ownerT // { sshKey = null; };')" "OK"
case "$(fleet_err 'registry = reg; owner = ownerT // { sshKey = "id_rsa"; };')" in
  *"sshKey must be a private key"*) ok "a malformed sshKey is still refused" ;;
  *) bad "a malformed sshKey is still refused" ;;
esac

echo "================ 11. git's pager is delta only where modernCli installs it"
is "modernCli on (the default): git pages through delta" "$(q '.git.defaultPager')" '"delta"'
is "... and carries its delta settings" "$(q '.git.defaultDelta')" true
is "modernCli off: git names no pager (it would fail with 'cannot run delta')" "$(q '.git.offPager')" null
is "... and no delta settings" "$(q '.git.offDelta')" false
is "... the rest of core is left alone" "$(q '.git.offEditor')" '"nvim"'

echo "================ 12. the iCloud mirror needs the work account"
is "icloudMirror with no workAccount still evaluates (no failed assertion)" "$(q '.mirror.noWork | length')" 0
is "... and warns once" "$(q '.mirror.noWorkWarns | length')" 1
case "$(q '.mirror.noWorkWarns[0]')" in
  *"sc.features.icloudMirror"*"workAccount"*) ok "... naming the toggle and the owner field" ;;
  *) bad "... naming the toggle and the owner field ($(q '.mirror.noWorkWarns'))" ;;
esac
is "with a workAccount: no warning" "$(q '.mirror.withWorkWarns | length')" 0
is "icloudMirror with a workAccount is not refused" "$(q '.mirror.withWork')" '[]'
is "no mirror, no work account: nothing refused" "$(q '.mirror.off')" '[]'

echo "================ 13. gated steps and reserved names"
is "mcpConfigs off: the switch does not announce generating MCP configs" "$(q '.mcpStep.offSays')" false
is "mcpConfigs on: it does" "$(q '.mcpStep.onSays')" true
is "a host named after one of the flake's own checks is refused" "$(q '.reserved')" false

echo "================ 8. the caller's own repos.json"
is "the sides come from the file the caller passed" "$(q '.repos')" '{"mine":["someorg"]}'

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
