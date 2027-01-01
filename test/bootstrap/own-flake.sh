#!/usr/bin/env bash
# bootstrap.sh's owner route when the clone is a flake of the owner's own
# (template/starter/) rather than fleet itself, and the clone from the
# flake's git bundle. Offline: functions are lifted out of the script (and
# --switch and --status run it whole) against a scratch flake, a scratch
# "store" copy of fleet, real git in scratch directories and a stub `nix`.
# Nothing is fetched, switched or signed into, and the real home is not read.
#
#   bash test/bootstrap/own-flake.sh
# Variables set here are read by the lifted functions.
# shellcheck disable=SC2034
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BS="$W/scripts/bootstrap.sh"
command -v jq >/dev/null 2>&1 || { echo "  SKIP  no jq on PATH"; exit 77; }
T="$(mktemp -d)"; T="$(cd -P "$T" && pwd)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 ('$3' is in: $2)" ;; *) ok "$1" ;; esac; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=owner@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=owner@example.com
g() { git -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }

# ── Lifting ──────────────────────────────────────────────────────────────────
lift() {   # one function, a one-line one included
  awk -v f="^$1[(][)][[:space:]]*[{]" '$0 ~ f { p = 1; print; if ($0 !~ /\{[[:space:]]*(#.*)?$/) exit; next }
                     p { print } p && /^}/ { exit }' "$BS"
}
lift_sub() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\(" {p=1} p {print} p && /^\)/ {exit}' "$BS"; }
FNS="declared app_skipped have_nix nix_bin no_nix jq_c own_flake fleet_has find_fleet need_fleet self_path self_cmd name_hints
     flake_bundle have_bundle settings_folder fetch_settings await_bundle git_c checkout_ref sync_clone materialise clone_from step_clone step_fleet
     manifest_host shared_manifest user_layer manifest_part manifest_merged mas_apps_missing
     xcode_wanted xcode_manifest xcode_signin_cmd xcode_manual_hint step_xcode pick_host
     ic_pick icloud_has_secrets step_icloud step_final"
{
  echo 'say() { printf "%s\n" "$*"; }; hdr() { printf "== %s ==\n" "$*"; }'
  echo 'ok() { printf "  [done] %s\n" "$*"; }; todo() { printf "  [    ] %s\n" "$*"; }'
  for f in $FNS; do lift "$f"; done
  lift_sub do_switch
} > "$T/lib.sh"
missing=""
for f in $FNS do_switch; do grep -q "^$f()[[:space:]]*[{(]" "$T/lib.sh" || missing="$missing $f"; done
is "every function was lifted" "$missing" ""
bash -n "$T/lib.sh" && ok "the lifted file parses" || bad "the lifted file parses"

# ── Fixtures ─────────────────────────────────────────────────────────────────
# fleet as an input's store path: the scripts and the shared manifest.
FL="$T/store/abc-source"; mkdir -p "$FL/scripts/lib"
rec() {   # rec <file>: a stub script that records how it was run
  printf '#!/bin/bash\n{ printf "script=%%s\\n" "$0"; printf "args=%%s\\n" "$*"; printf "repo=%%s\\n" "${SC_SYSTEM_REPO-unset}"; printf "host=%%s\\n" "${SC_HOST-unset}"; printf "pwd=%%s\\n" "$PWD"; } > "%s/%s"\n' "$T" "$(basename "$1").called" > "$1"
}
for s in nix-switch xcode-signin clone-repos; do rec "$FL/scripts/$s.sh"; done
cp "$W/scripts/self-sync.sh" "$FL/scripts/"
cp "$W/scripts/lib/"*.sh "$FL/scripts/lib/"   # whatever self-sync sources
cat > "$FL/app-sources.json" <<'JSON'
{ "apps": {
    "common/Shared.mas": { "resolver": "mas", "produces": ["Zz Shared Fixture.app"] },
    "common/Xcode.xip":  { "resolver": "xcodes", "produces": ["Zz Xcode Fixture.app"] } } }
JSON

# A flake of the owner's own.
own="$T/h/Github/my-macs"; mkdir -p "$own/hosts/testhost"
printf '{ }\n' > "$own/flake.nix"
printf '{ "version": 7 }\n' > "$own/flake.lock"
printf '{ "apps": { "common/Layer.mas": { "resolver": "mas", "produces": ["Zz Layer Fixture.app"] } } }\n' > "$own/app-sources.json"
printf '{ "apps": { "Own.mas": { "resolver": "mas", "produces": ["Zz Own Fixture.app"] } } }\n' > "$own/hosts/testhost/app-sources.json"
printf '{ "repos": {} }\n' > "$own/repos.json"
# A fork of fleet.
fork="$T/h/Github/fork"; mkdir -p "$fork/scripts" "$fork/hosts/testhost"
printf '{ }\n' > "$fork/flake.nix"
rec "$fork/scripts/nix-switch.sh"; rec "$fork/scripts/xcode-signin.sh"; rec "$fork/scripts/clone-repos.sh"
: > "$fork/scripts/bootstrap.sh"
cp "$FL/app-sources.json" "$fork/app-sources.json"
printf '{ "apps": { "common/Custom.mas": { "resolver": "mas", "produces": ["Zz Custom Fixture.app"] } } }\n' > "$fork/app-sources.custom.json"

STUB="$T/stub"; mkdir -p "$STUB"
cat > "$STUB/nix" <<EOF
#!/bin/bash
printf 'nix %s\n' "\$*" >> "$T/nix.calls"
case "\$*" in
  *"flake archive"*) [ -f "$T/archive.json" ] || { echo "error: cannot fetch" >&2; exit 1; }; cat "$T/archive.json" ;;
  shell*) printf 'SC_HOST=%s\n' "\${SC_HOST-unset}" >> "$T/nix.calls" ;;
esac
EOF
printf '#!/bin/sh\necho testhost\n' > "$STUB/scutil"
printf '#!/bin/sh\necho "zsh $*" >> "%s/zsh.calls"\n' "$T" > "$STUB/zsh"
chmod +x "$STUB/nix" "$STUB/scutil" "$STUB/zsh"
# The input is deliberately not called fleet, and one before it is not fleet.
mkdir -p "$T/store/other-source" "$T/store/clone-source"
archive() {   # archive <path of the input that is fleet, or nothing>
  cat > "$T/archive.json" <<EOF
{ "path": "$T/store/clone-source",
  "inputs": {
    "aaa":  { "path": "$T/store/other-source", "inputs": {} },
    "base": { "path": "${1:-$T/store/other-source}", "inputs": { "nixpkgs": { "path": "$T/store/other-source", "inputs": {} } } } } }
EOF
}
archive "$FL"
ICL="$T/icloud"; DOCS="$ICL/Documents/[03] Reference Docs"; mkdir -p "$DOCS"

# in_lib <script>: the lifted functions with the globals a run has, under
# `set -u` as the script runs. REPO, PENV, SCRIPT, URL and HOSTV vary a case.
# PATH_C is a PATH of the case's own (NONIX below has no nix on it) and
# NIXDEF_C the file Nix is installed at; by default that file is absent, so
# no case finds the nix of the Mac the suite runs on.
in_lib() {
  env -u HOST -u SC_SYSTEM_REPO -u SC_HOST HOME="$T/h" PATH="${PATH_C:-$STUB:$PATH}" \
    REPO="${REPO_C:-$own}" PENV="${PENV:-$T/absent.env}" NIXDEF="${NIXDEF_C:-$T/absent/nix}" bash -c '
    set -u
    REPO="$REPO"; FLEET=""; AUTHS_CMD="bootstrap --auths"; STATUS_PATHS_ENV="$PENV"; NIX_DEFAULT_BIN="$NIXDEF"
    . "$0"
    eval "$1"' "$T/lib.sh" "$1" 2>&1
}

echo "== fleet is found =="
: > "$T/nix.calls"
is "in the flake input that has the scripts, whatever it is called" "$(in_lib 'find_fleet && echo "$FLEET"')" "$FL"
says "by archiving the clone" "$(cat "$T/nix.calls")" "flake archive --json --no-write-lock-file $own"
: > "$T/nix.calls"
in_lib 'find_fleet; find_fleet' >/dev/null
is "once per run" "$(grep -c 'flake archive' "$T/nix.calls")" 1
: > "$T/nix.calls"
DECL="$T/declared-source"; mkdir -p "$DECL/scripts"; : > "$DECL/scripts/nix-switch.sh"
printf "SC_SCRIPTS_DIR='%s/scripts'\nSC_SYSTEM_REPO='%s'\n" "$DECL" "$own" > "$T/declared.env"
is "what the last switch declared comes first" "$(PENV="$T/declared.env" in_lib 'find_fleet && echo "$FLEET"')" "$DECL"
is "and nothing is evaluated for it" "$(cat "$T/nix.calls")" ""
printf "SC_SCRIPTS_DIR='%s/scripts'\nSC_SYSTEM_REPO='%s/another'\n" "$DECL" "$T" > "$T/other.env"
is "not when that switch built another flake" "$(PENV="$T/other.env" in_lib 'find_fleet && echo "$FLEET"')" "$FL"
printf "SC_SCRIPTS_DIR='%s/gone/scripts'\nSC_SYSTEM_REPO='%s'\n" "$T" "$own" > "$T/stale.env"
is "a declared folder that is gone falls back to the inputs" "$(PENV="$T/stale.env" in_lib 'find_fleet && echo "$FLEET"')" "$FL"
: > "$T/nix.calls"
is "offline never runs nix" "$(in_lib 'find_fleet offline || echo none')$(cat "$T/nix.calls")" "none"
is "a tree that went away is found again" \
  "$(in_lib 'FLEET=/nonexistent; find_fleet && echo "$FLEET"')" "$FL"

echo "== fleet is not found =="
archive ""
out="$(in_lib 'need_fleet; echo "rc=$?"')"
says "status 1" "$out" "rc=1"
says "one plain line" "$out" "Cannot find fleet: neither $own nor any of its flake inputs has scripts/nix-switch.sh"
is "and only that line" "$(printf '%s\n' "$out" | grep -vc '^rc=')" 1
rm "$T/archive.json"
says "nix failing is the same end" "$(in_lib 'need_fleet; echo "rc=$?"')" "rc=1"
out="$(in_lib 'step_fleet; echo still-running')"
saysnt "step_fleet stops the run" "$out" "still-running"
archive "$FL"
out="$(in_lib 'step_fleet; echo "$AUTHS_CMD"')"
says "step_fleet names where it was found" "$out" "[done] $FL"

echo "== a fork's clone is fleet, unchanged =="
: > "$T/nix.calls"
is "the clone itself" "$(REPO_C="$fork" PENV="$T/declared.env" in_lib 'find_fleet && echo "$FLEET"')" "$fork"
is "without nix" "$(cat "$T/nix.calls")" ""
is "step_fleet says nothing" "$(REPO_C="$fork" in_lib 'step_fleet')" ""

echo "== the first switch =="
rm -f "$T"/*.called
in_lib 'HOST=testhost; do_switch' >/dev/null
called="$(cat "$T/nix-switch.sh.called" 2>/dev/null)"
says "fleet's nix-switch" "$called" "script=$FL/scripts/nix-switch.sh"
says "with --no-update, and the clone as the target whatever paths.env names" "$called" "args=--this-checkout --no-update"
says "told which flake to build" "$called" "repo=$own"
says "for the picked host" "$called" "host=testhost"
says "from the clone" "$called" "pwd=$own"
rm -f "$T"/*.called
REPO_C="$fork" in_lib 'HOST=testhost; do_switch' >/dev/null
called="$(cat "$T/nix-switch.sh.called" 2>/dev/null)"
says "a fork: its own nix-switch" "$called" "script=$fork/scripts/nix-switch.sh"
says "a fork: --no-update alone" "$called" "args=--no-update"
says "a fork: SC_SYSTEM_REPO left alone" "$called" "repo=unset"
says "a fork: from the clone" "$called" "pwd=$fork"

echo "== App Store apps from the three manifests =="
missing() { REPO_C="$1" in_lib 'find_fleet; mas_apps_missing | LC_ALL=C sort | tr "\n" "|"'; }
is "a flake of one's own: fleet's, the layer's and the host's" "$(missing "$own")" \
  "Zz Layer Fixture.app|Zz Own Fixture.app|Zz Shared Fixture.app|"
is "a fork: the shared one and app-sources.custom.json" "$(missing "$fork")" \
  "Zz Custom Fixture.app|Zz Shared Fixture.app|"

echo "== whether Xcode is wanted =="
wanted() { REPO_C="${1:-$own}" in_lib "XCODE_APP=${2:-$T/no-Xcode.app}; find_fleet; if xcode_wanted; then echo yes; else echo no; fi"; }
is "fleet's shared entry" "$(wanted)" yes
is "a fork's shared entry" "$(wanted "$fork")" yes
is "Xcode already there" "$(wanted "$own" "$T")" no
cp "$own/app-sources.json" "$T/layer.bak"
printf '{ "apps": { "common/Xcode.xip": { "path": "~/Downloads/x.xip" } } }\n' > "$own/app-sources.json"
is "the layer takes it from a file instead: no sign-in" "$(wanted)" no
cp "$T/layer.bak" "$own/app-sources.json"
printf '{ "apps": {} }\n' > "$FL/app-sources.json.new"; mv "$FL/app-sources.json" "$T/shared.bak"; mv "$FL/app-sources.json.new" "$FL/app-sources.json"
is "no entry anywhere" "$(wanted)" no
printf '{ "apps": { "common/X.xip": { "resolver": "xcodes" } } }\n' > "$own/app-sources.json"
is "an entry of the layer alone" "$(wanted)" yes
cp "$T/layer.bak" "$own/app-sources.json"
cp "$own/hosts/testhost/app-sources.json" "$T/host.bak"
printf '{ "apps": { "X.xip": { "resolver": "xcodes" } } }\n' > "$own/hosts/testhost/app-sources.json"
is "an entry of this host alone" "$(wanted)" yes
cp "$T/host.bak" "$own/hosts/testhost/app-sources.json"
printf '{ "apps": { "otherhost/X.xip": { "resolver": "xcodes" } } }\n' > "$own/app-sources.json"
is "another host's entry is not this one's" "$(wanted)" no
cp "$T/layer.bak" "$own/app-sources.json"; mv "$T/shared.bak" "$FL/app-sources.json"

echo "== the merge is the switch's own =="
view="$T/view"; mkdir -p "$view/hosts/testhost"
cat > "$view/app-sources.json" <<'JSON'
{ "apps": {
    "common/A.dmg": { "resolver": "github", "repo": "o/a", "produces": ["A.app"] },
    "common/B.dmg": { "url": "https://example.com/b.dmg", "produces": ["B.app"] },
    "common/C.mas": { "resolver": "mas", "mas_id": 1, "produces": ["C.app"] },
    "common/D.zip": { "resolver": "appcast", "appcast": "https://example.com/d.xml" } } }
JSON
printf '{ "apps": { "H.dmg": { "url": "https://example.com/h.dmg" } } }\n' > "$view/hosts/testhost/app-sources.json"
cat > "$view/app-sources.custom.json" <<'JSON'
{ "apps": {
    "common/A.dmg": { "url": "https://example.com/mine.dmg" },
    "common/B.dmg": { "path": "" , "url": ""},
    "common/C.mas": { "produces": null },
    "common/D.zip": { "path": "~/d.zip" },
    "testhost/H.dmg": { "sha256": "", "path": "/tmp/h.dmg", "url": "" },
    "common/New.pkg": { "url": "https://example.com/n.pkg" } } }
JSON
mkdir -p "$view/scripts"; : > "$view/scripts/nix-switch.sh"
theirs="$(SC_APPS_SKIP="" bash -c '. "$1/scripts/lib/installers.sh"; MANIFEST="$2/app-sources.json"; merge_manifest_layers || exit 1; jq -S .apps "$MANIFEST"' _ "$W" "$view")"
ours="$(REPO_C="$view" in_lib 'manifest_merged testhost | jq -S .apps')"
[ -n "$theirs" ] && ok "merge_manifest_layers ran" || bad "merge_manifest_layers ran"
is "bootstrap's merge equals it" "$ours" "$theirs"

echo "== the Xcode sign-in =="
prefix='. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh; '
cmd="$(in_lib 'HOST=testhost; XCODE_CACHE=/c; BOOT_MANIFEST="$HOME/boot/app-sources.json"; find_fleet; xcode_signin_cmd')"
is "a flake of one's own: fleet's script and nixpkgs, the merged manifest" "$cmd" \
  "${prefix}SC_HOST=testhost /nix/var/nix/profiles/default/bin/nix shell --inputs-from \"$FL\" \"$own#darwinConfigurations.testhost.pkgs.xcodes\" nixpkgs#jq nixpkgs#bash -c bash \"$FL/scripts/xcode-signin.sh\" \"$T/h/boot/app-sources.json\" \"/c\""
is "the merged manifest was written" "$(jq -r '.apps | keys | join(",")' "$T/h/boot/app-sources.json")" \
  "common/Layer.mas,common/Shared.mas,common/Xcode.xip,testhost/Own.mas"
cmd="$(REPO_C="$fork" in_lib 'HOST=testhost; XCODE_CACHE=/c; BOOT_MANIFEST="$HOME/boot/app-sources.json"; find_fleet; xcode_signin_cmd')"
is "a fork: the command is what it was" "$cmd" \
  "${prefix}/nix/var/nix/profiles/default/bin/nix shell --inputs-from \"$fork\" \"$fork#darwinConfigurations.testhost.pkgs.xcodes\" nixpkgs#jq nixpkgs#bash -c bash \"$fork/scripts/xcode-signin.sh\" \"$fork/app-sources.json\" \"/c\""
: > "$T/nix.calls"
in_lib "HOST=testhost; XCODE_CACHE=/c; XCODE_APP=$T/none; BOOT_MANIFEST=\"\$HOME/boot/app-sources.json\"; xcodes_ok() { return 1; }; ask() { return 0; }; step_xcode" >/dev/null
calls="$(cat "$T/nix.calls")"
says "asked at the terminal: the same script" "$calls" "-c bash $FL/scripts/xcode-signin.sh $T/h/boot/app-sources.json /c"
says "with fleet's nixpkgs" "$calls" "shell --inputs-from $FL $own#darwinConfigurations.testhost.pkgs.xcodes"
says "and the host named" "$calls" "SC_HOST=testhost"
says "the by-hand hint names the layer" "$(in_lib 'xcode_manual_hint')" "name it in $own/app-sources.json:"
says "which git has to track" "$(in_lib 'xcode_manual_hint')" "git add"
says "a fork's hint is unchanged" "$(REPO_C="$fork" in_lib 'xcode_manual_hint')" "name it in $fork/app-sources.custom.json:"

echo "== the repositories at the end =="
final() { REPO_C="$1" in_lib 'SIGN_DEFER="$HOME/defer"; SIGNING_DEFERRED=0; DRIVE_AT_SWITCH=1; say_still_manual() { :; }; step_final'; }
rm -f "$T"/*.called
final "$own" >/dev/null
called="$(cat "$T/clone-repos.sh.called" 2>/dev/null)"
says "fleet's clone-repos" "$called" "script=$FL/scripts/clone-repos.sh"
says "with the owner's repos.json" "$called" "args=--manifest $own/repos.json"
rm -f "$T"/*.called
final "$fork" >/dev/null
called="$(cat "$T/clone-repos.sh.called" 2>/dev/null)"
says "a fork: its own, with no manifest named" "$called" "script=$fork/scripts/clone-repos.sh
args=
"

echo "== hints name a path that exists =="
hint() { REPO_C="${1:-$own}" in_lib "ICLOUD='$ICL'; ICLOUD_BOOTSTRAP_REL='Documents/[03] Reference Docs'; SCRIPT_PATH='${2:-/nonexistent}'; self_cmd; echo; name_hints; echo \"\$AUTHS_CMD\""; }
: > "$T/ran-bootstrap.sh"
is "no published copy yet: the running script" "$(hint "$own" "$T/ran-bootstrap.sh")" \
  "bash $T/ran-bootstrap.sh
bash $T/ran-bootstrap.sh --auths"
: > "$DOCS/bootstrap.sh"
is "a flake of one's own: the published copy, quoted" "$(hint "$own" "$T/ran-bootstrap.sh")" \
  "bash \"$DOCS/bootstrap.sh\"
bash \"$DOCS/bootstrap.sh\" --auths"
is "a fork: its checkout, and the words it had" "$(hint "$fork" "$T/ran-bootstrap.sh")" \
  "bash $fork/scripts/bootstrap.sh
bootstrap --auths"
# The folder is the owner's (owner.nix `cloud.bootstrap`): flake.nix builds the
# path from it, and the script's own default is flake.nix's default.
# shellcheck disable=SC2016
grep -q 'bootstrapCopy  *= "${icloud}/${cloud.bootstrap}/bootstrap.sh";' "$W/flake.nix" \
  && ok "the published copy is in the owner's folder for it" || bad "the published copy is in the owner's folder for it"
is "the script's default folder is flake.nix's" \
  "$(sed -n 's/^ICLOUD_BOOTSTRAP_REL="\(.*\)"$/\1/p' "$W/scripts/bootstrap.sh")" \
  "$(sed -n 's/^ *bootstrap = "\(.*\)";$/\1/p' "$W/flake.nix")"
is "and so is its default machine area" \
  "$(sed -n 's/^ICLOUD_SYSTEM_REL="\(.*\)"$/\1/p' "$W/scripts/bootstrap.sh")" \
  "$(sed -n 's/^ *system = "\(.*\)";$/\1/p' "$W/flake.nix")"
# An owner who publishes it elsewhere is pointed at that copy.
mkdir -p "$ICL/System"; : > "$ICL/System/bootstrap.sh"
is "a folder of the owner's own: that copy" \
  "$(REPO_C="$own" in_lib "ICLOUD='$ICL'; ICLOUD_BOOTSTRAP_REL='System'; SCRIPT_PATH='$T/ran-bootstrap.sh'; self_cmd; echo; name_hints; echo \"\$AUTHS_CMD\"")" \
  "bash $ICL/System/bootstrap.sh
bash $ICL/System/bootstrap.sh --auths"
rm -rf "$ICL/System"
rm "$DOCS/bootstrap.sh"

echo "== the settings are a folder in iCloud Drive (owner.nix cloud.config) =="
# A path with the spaces the real one has, and nothing of git in it.
sf="$T/h/Library/Mobile Documents/com~apple~CloudDocs/System/Config"; mkdir -p "$sf/hosts/testhost"
printf '{ }\n' > "$sf/flake.nix"; printf '{ "repos": {} }\n' > "$sf/repos.json"; : > "$sf/empty"
: > "$T/nix.calls"
out="$(REPO_C="$sf" in_lib 'REPO_URL=""; SECRETS_GRACE=0; step_clone; echo "rc=$?"')"
says "nothing is cloned: the folder is it" "$out" "[done] $sf"
says "the step ends well" "$out" "rc=0"
is "no repository is made there" "$(ls -d "$sf/.git" 2>/dev/null)" ""
is "nor a Github folder made for one" "$(REPO_C="$sf" in_lib 'have_bundle && echo no-key-needed')" "no-key-needed"
is "fleet is found from it" "$(REPO_C="$sf" in_lib 'find_fleet && echo "$FLEET"')" "$FL"
says "by the folder's own path, spaces and all" "$(cat "$T/nix.calls")" "--no-write-lock-file $sf"
rm -f "$T"/*.called
REPO_C="$sf" in_lib 'HOST=testhost; SECRETS_GRACE=0; do_switch' >/dev/null
called="$(cat "$T/nix-switch.sh.called" 2>/dev/null)"
says "the first switch is told to build the folder" "$called" "repo=$sf"
says "from inside it" "$called" "pwd=$sf"
says "whatever flake built this Mac before" "$called" "args=--this-checkout --no-update"
mv "$sf/flake.nix" "$T/flake.bak"
out="$(REPO_C="$sf" in_lib 'REPO_URL=""; SECRETS_GRACE=0; step_clone; echo still-running')"
says "no settings there yet: it says so" "$out" "No settings at $sf"
saysnt "and stops" "$out" "still-running"
mv "$T/flake.bak" "$sf/flake.nix"
is "a checkout elsewhere is no settings folder" "$(in_lib 'settings_folder || echo no')" no

echo "== the clone from the bundle a switch published in iCloud =="
seed="$T/seed"; mkdir -p "$seed"; printf '{ }\n' > "$seed/flake.nix"; printf 'one\n' > "$seed/pin"
g -C "$seed" init -q && g -C "$seed" add -A && g -C "$seed" commit -qm one
FLK="$ICL/Documents/[90] System/Flake"; mkdir -p "$FLK"
B="$FLK/my-macs.bundle"
g -C "$seed" bundle create -q "$B" HEAD refs/heads/main
: > "$DOCS/bootstrap.sh"
g clone -q --bare "$seed" "$T/remote.git"
C="$T/clonehome/Github/my-macs"
clone_run() {   # clone_run <REPO_URL> [script path]: onto an empty home
  rm -rf "$T/clonehome"; mkdir -p "$T/clonehome"
  clone_again "$@"
}
clone_again() {   # the same step, over whatever the last run left
  env HOME="$T/clonehome" REPO_URL_C="$1" SCRIPT_C="${2:-$DOCS/bootstrap.sh}" PATH="$STUB:$PATH" \
      SYS_C="$ICL/Documents/[90] System" GRACE_C="${GRACE:-0}" bash -c '
    set -u
    REPO="$HOME/Github/my-macs"; REPO_DIR=Github/my-macs; REPO_URL="$REPO_URL_C"; SCRIPT_PATH="$SCRIPT_C"; REF=""; FLEET=""
    ICLOUD_SYSTEM="$SYS_C"; SECRETS_GRACE="$GRACE_C"
    . "$0"; step_clone' "$T/lib.sh" 2>&1
}
out="$(clone_run "")"
says "no remote declared: it says where from" "$out" "No remote is declared (owner.repoUrl): using the bundle"
says "and clones it" "$out" "cloned to $C from the bundle $B"
is "with a branch checked out" "$(git -C "$C" symbolic-ref --short HEAD 2>/dev/null)" main
is "origin is the bundle file" "$(git -C "$C" remote get-url origin 2>/dev/null)" "$B"
out="$(clone_run "$T/no-such-remote.git")"
says "the remote fails: it says so" "$out" "Clone from $T/no-such-remote.git failed; using the bundle"
is "and the clone is there" "$(cat "$C/pin" 2>/dev/null)" one
says "with the way back to the remote" "$out" "remote set-url origin $T/no-such-remote.git"
out="$(clone_run "$T/remote.git")"
is "a remote that answers is still what is cloned" "$(git -C "$C" remote get-url origin 2>/dev/null)" "$T/remote.git"
saysnt "with no word of the bundle" "$out" "bundle"
out="$(clone_run "$B" /nonexistent)"
is "BOOTSTRAP_REPO_URL may name a bundle" "$(git -C "$C" remote get-url origin 2>/dev/null)" "$B"
mv "$B" "$T/bundle.bak"
out="$(clone_run "" /nonexistent; echo "rc=$?")"
says "neither: it stops and says what is missing" "$out" "there is no my-macs.bundle in"
says "and where it looked" "$out" "$FLK or beside this script"
is "nothing was cloned" "$([ -e "$C" ] && echo yes || echo no)" no
out="$(clone_run "$T/no-such-remote.git")"
says "a failed remote with no bundle says what it always did" "$out" "Clone failed (SSH key not yet accepted on GitHub?)"

echo "== a bundle carried beside the script =="
cp "$T/bundle.bak" "$DOCS/my-macs.bundle"
out="$(clone_run "")"
is "is found when iCloud holds none" "$(git -C "$C" remote get-url origin 2>/dev/null)" "$DOCS/my-macs.bundle"
out="$(cd "$DOCS" && clone_run "" bootstrap.sh)"
is "run by a relative name: origin is still absolute" "$(git -C "$C" remote get-url origin 2>/dev/null)" "$DOCS/my-macs.bundle"
cp "$T/bundle.bak" "$B"
out="$(clone_run "")"
is "both: the one a switch keeps current wins" "$(git -C "$C" remote get-url origin 2>/dev/null)" "$B"
rm "$DOCS/my-macs.bundle" "$B"

echo "== a bundle iCloud lists late is waited for =="
( sleep 3; cp "$T/bundle.bak" "$B.part" && mv "$B.part" "$B" ) &
out="$(GRACE=30 clone_run "")"
wait
says "it says what it waits for" "$out" "waiting for iCloud to list my-macs.bundle"
is "and clones it once it is listed" "$(git -C "$C" remote get-url origin 2>/dev/null)" "$B"
out="$(GRACE=30 clone_run "$T/remote.git")"
saysnt "a remote that is declared is not kept waiting" "$out" "waiting for iCloud"
rm -f "$T/bundle.bak"

echo "== a re-run of a flake of one's own syncs from the bundle =="
clone_run "" >/dev/null
printf 'two\n' > "$seed/pin"; g -C "$seed" commit -qam two
g -C "$seed" bundle create -q "$B" HEAD refs/heads/main
archive "$FL"
out="$(clone_again "")"
says "with fleet's self-sync" "$out" "checkout: fast-forwarded main"
is "to what the bundle now holds" "$(cat "$C/pin")" two

echo "== an SSH key is not a condition of a bundle clone =="
SYSD="$ICL/Documents/[90] System"; mkdir -p "$SYSD"; printf 'AGE-SECRET-KEY-DUMMY\n' > "$SYSD/age-key.txt"
icloud() {   # icloud <REPO_URL> <script path>
  env REPO_URL_C="$1" SCRIPT_C="$2" bash -c '
    set -u
    ICLOUD="'"$ICL"'"; ICLOUD_SYSTEM="$ICLOUD/Documents/[90] System"; HANDOVER_WAIT=4; SECRETS_GRACE=2
    REPO_DIR=Github/my-macs; REPO_URL="$REPO_URL_C"; SCRIPT_PATH="$SCRIPT_C"
    . "$0"; step_icloud' "$T/lib.sh" 2>&1
  echo "rc=$?"
}
out="$(icloud "" "$DOCS/bootstrap.sh")"
says "no SSH key, a bundle: the run goes on" "$out" "rc=0"
says "with a note that other repositories need one" "$out" "other repositories do"
out="$(icloud "git@example.com:o/r.git" "$DOCS/bootstrap.sh")"
says "a remote that may fail over to the bundle: goes on too" "$out" "rc=0"
mv "$B" "$T/bundle.bak"
out="$(icloud "git@example.com:o/r.git" /nonexistent)"
says "no bundle: the key is required, as before" "$out" "rc=1"
says "and it says so" "$out" "no SSH key in"
mv "$T/bundle.bak" "$B"
out="$(icloud "" /nonexistent)"
says "the published bundle counts whatever script runs" "$out" "rc=0"
mkdir -p "$SYSD/SSH"; printf 'dummy\n' > "$SYSD/SSH/id_ed25519"
out="$(icloud "" "$DOCS/bootstrap.sh")"
says "a key that is there is still taken" "$out" "age key + SSH key present"

echo "== a Mac that has no Nix yet =="
# Seen on a freshly set-up Mac on 2026-12-30: `--switch` asked for the host
# name, waited for iCloud, ran a nix that was not there ("No such file or
# directory") and then said fleet could not be found in the flake's inputs.
NONIX="$T/nonix"; mkdir -p "$NONIX"; ln -s "$(command -v jq)" "$NONIX/jq"
NOPATH="$NONIX:/usr/bin:/bin:/usr/sbin:/sbin"
GLOB="ICLOUD='$ICL'; ICLOUD_BOOTSTRAP_REL='Documents/[03] Reference Docs'; SCRIPT_PATH='$T/ran-bootstrap.sh'"
: > "$T/ran-bootstrap.sh"; rm -f "$DOCS/bootstrap.sh" "$T"/*.called; : > "$T/nix.calls"
out="$(PATH_C="$NOPATH" in_lib "$GLOB; HOST=testhost; pick_host() { echo ASKED-THE-HOST; }; do_switch; echo \"rc=\$?\"")"
says "--switch stops" "$out" "rc=1"
says "it says Nix is not installed" "$out" "Nix is not installed on this Mac yet"
says "and names the run that installs it" "$out" "bash $T/ran-bootstrap.sh"
saysnt "never that fleet cannot be found" "$out" "Cannot find fleet"
saysnt "no program that is not there is run" "$out" "No such file"
saysnt "before anything is asked" "$out" "ASKED-THE-HOST"
is "and nothing is switched" "$(find "$T" -maxdepth 1 -name '*.called' | grep -c .)" 0
out="$(PATH_C="$NOPATH" REPO_C="$fork" in_lib "$GLOB; HOST=testhost; do_switch; echo \"rc=\$?\"")"
says "a fork is told the same: its switch needs Nix too" "$out" "Nix is not installed on this Mac yet"
is "and is not switched either" "$(find "$T" -maxdepth 1 -name '*.called' | grep -c .)" 0
out="$(PATH_C="$NOPATH" in_lib "$GLOB; find_fleet; echo \"rc=\$?\"")"
is "find_fleet without Nix fails quietly" "$out" "rc=1"
out="$(PATH_C="$NOPATH" in_lib "$GLOB; need_fleet; echo \"rc=\$?\"")"
says "need_fleet: status 1" "$out" "rc=1"
says "need_fleet says Nix is not installed" "$out" "Nix is not installed on this Mac yet"
saysnt "not that the inputs lack fleet" "$out" "Cannot find fleet"
is "need_fleet: and only that line" "$(printf '%s\n' "$out" | grep -vc '^rc=')" 1
is "a fork is still found without Nix" "$(PATH_C="$NOPATH" REPO_C="$fork" in_lib "$GLOB; need_fleet && echo \"\$FLEET\"")" "$fork"
# Control: Nix installed but not yet on PATH, the Mac --switch is for.
cp "$STUB/nix" "$T/default-nix"; rm -f "$T"/*.called
out="$(PATH_C="$NOPATH" NIXDEF_C="$T/default-nix" in_lib "$GLOB; HOST=testhost; do_switch; echo \"rc=\$?\"")"
saysnt "control: Nix where the installer puts it is enough" "$out" "Nix is not installed"
says "control: and the switch runs" "$(cat "$T/nix-switch.sh.called" 2>/dev/null)" "script=$FL/scripts/nix-switch.sh"
rm -f "$T"/*.called

echo "== the whole script: --switch and --status on a flake of one's own =="
# Its own block's names, so this holds in a fork as well as here.
host="$(sed -n 's/^KNOWN_HOSTS="\([^" ]*\).*/\1/p' "$BS")"
rdir="$(sed -n 's/^REPO_DIR="\(.*\)"$/\1/p' "$BS")"
S="$T/whole"; SB="$S/.local/bin"; mkdir -p "$SB" "$S/$rdir"
cp "$own/flake.nix" "$S/$rdir/"
cp "$STUB/nix" "$SB/nix"
printf '#!/bin/sh\necho %s\n' "$host" > "$SB/scutil"
# security: the Xcode session probe must not reach the real keychain.
for t in gh gcloud netbird claude-tcc security; do printf '#!/bin/sh\nexit 1\n' > "$SB/$t"; done
chmod +x "$SB"/*
whole() {   # whole <paths.env> <flag>
  env -u HOST -u SC_SYSTEM_REPO -u SC_HOST HOME="$S" BOOTSTRAP_UNATTENDED=1 ICLOUD="$ICL" \
    BOOTSTRAP_PATHS_ENV="$1" SC_PATHS_ENV="$1" BOOTSTRAP_AS_APP="$T/absent.app" \
    BOOTSTRAP_TAILSCALED_PLIST="$T/absent.plist" bash "$BS" "$2" </dev/null 2>&1
}
rm -f "$T"/*.called; : > "$T/nix.calls"
out="$(whole "$T/absent.env" --switch)"
called="$(cat "$T/nix-switch.sh.called" 2>/dev/null)"
says "--switch runs fleet's nix-switch" "$called" "script=$FL/scripts/nix-switch.sh"
says "on the clone" "$called" "repo=$S/$rdir"
says "for this host" "$called" "host=$host"
: > "$DOCS/bootstrap.sh"
printf "SC_SCRIPTS_DIR='%s/scripts'\nSC_SYSTEM_REPO='%s'\n" "$FL" "$S/$rdir" > "$T/st.env"
: > "$T/nix.calls"
out="$(whole "$T/st.env" --status)"
says "--status ran" "$out" "Bootstrap status"
says "its switch hint names the published copy" "$out" "bash \"$DOCS/bootstrap.sh\" --switch"
saysnt "never a script the clone does not have" "$out" "$S/$rdir/scripts/"
says "fleet's App Store entry is seen" "$out" "open -a 'App Store'"
is "and nothing was evaluated" "$(grep -c 'flake ' "$T/nix.calls")" 0

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
