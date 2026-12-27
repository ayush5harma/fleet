#!/usr/bin/env bash
# The other upkeep commands in a flake of one's own, each beside its answer in
# a fork: the shared layout helper, self-sync, relock-commit, clone-repos,
# nix-check, pending, secrets, and the copies in ~/.local/bin that used to
# look for fleet's files in the checkout. Scratch repositories and stubs only.
set -u
# shellcheck source=fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

fleet_tree "$T/gen1" gen1
installed "$T/bin" "$T/gen1"
own_flake "$T/own"
fork_of_fleet "$T/fork"
real() { cp "$W/scripts/$1" "$T/gen1/scripts/$1"; }   # a stubbed script, for real

echo "================ 1. which layout, and whose files =========================="
layout() { HOME="$T/home" bash -c '. "$1/lib/checkout-layout.sh"; shift; "$@"' _ "$T/gen1/scripts" "$@"; }
declare_mac "$T/own"
is "the flake is one's own"           "$(layout sc_own_flake "$T/own" && echo yes)" yes
is "a fork is not"                    "$(layout sc_own_flake "$T/fork" || echo no)" no
is "a directory with no flake is not" "$(layout sc_own_flake "$T/home" || echo no)" no
is "scripts: the installed tree"      "$(layout sc_fleet_scripts)" "$T/gen1/scripts"
is "scripts: a fork's own"            "$(layout sc_fleet_scripts "$T/fork")" "$T/fork/scripts"
is "fleet's file: the installed tree's" "$(layout sc_fleet_file mcp-registry.json)" "$T/gen1/mcp-registry.json"
is "fleet's file: a fork's own"       "$(layout sc_fleet_file mcp-registry.json "$T/fork")" "$T/fork/mcp-registry.json"
is "a lock's nixpkgs, one level down" "$(layout sc_lock_node "$T/own/flake.lock" nixpkgs)" nixpkgs_2
cat >"$T/follows.lock" <<'EOF'
{ "nodes": { "fleet": { "inputs": { "nixpkgs": ["nixpkgs"] } }, "nixpkgs": {},
  "root": { "inputs": { "fleet": "fleet", "nixpkgs": "nixpkgs" } } }, "root": "root" }
EOF
is "... through a follows"            "$(layout sc_lock_node "$T/follows.lock" nixpkgs)" nixpkgs
printf '{"nodes":{"n":{},"root":{"inputs":{"nixpkgs":"n"}}},"root":"root"}\n' >"$T/root.lock"
is "... and at the root, as in fleet" "$(layout sc_lock_node "$T/root.lock" nixpkgs)" n

echo "================ 2. self-sync =============================================="
sync_() { bash "$W/scripts/self-sync.sh" --repo "$1" 2>&1; }
out="$(sync_ "$T/own")"; rc=$?
is     "exit 0"                        "$rc" 0
says   "no origin is not a warning"    "$out" "checkout: no origin remote"
saysnt "no WARNING"                    "$out" "WARNING"
"${G[@]}" -C "$T/fork" checkout -q main
out="$(sync_ "$T/fork")"
says   "a fork without one is as before" "$out" "WARNING: main tracks nothing, not origin/main"
# An origin that is a git bundle file: published by one Mac, fetched by another.
own_flake "$T/publisher"
"${G[@]}" -C "$T/publisher" bundle create "$T/flake.bundle" HEAD main >/dev/null 2>&1
git clone -q "$T/flake.bundle" "$T/consumer" 2>/dev/null
echo newer >"$T/publisher/note"
"${G[@]}" -C "$T/publisher" add note && "${G[@]}" -C "$T/publisher" commit -qm newer
"${G[@]}" -C "$T/publisher" bundle create "$T/flake.bundle" HEAD main >/dev/null 2>&1
out="$(sync_ "$T/consumer")"
says   "a bundle origin fast-forwards" "$out" "checkout: fast-forwarded main"
is     "to the publisher's commit" "$(git -C "$T/consumer" rev-parse HEAD)" "$(git -C "$T/publisher" rev-parse HEAD)"
"${G[@]}" -C "$T/consumer" branch --unset-upstream
says   "a missing upstream names the command" "$(sync_ "$T/consumer")" "branch --set-upstream-to=origin/main main"
"${G[@]}" -C "$T/consumer" branch -q --set-upstream-to=origin/main main

echo "================ 3. relock-commit =========================================="
MARK="$HOME/.cache/system-config/relock-push.pending"
move_lock() { sed 's/"rev-fleet-[0-9]*"/"rev-fleet-'"$RANDOM"'"/' "$1/flake.lock" >"$T/l" && mv "$T/l" "$1/flake.lock"; }
# Without the folders that hold a flake-publish: a Mac built by fleet has one
# on PATH, and relock-commit then names that command instead of git's.
BARE="$(printf '%s' "$PATH" | tr ':' '\n' | while IFS= read -r d; do [ -x "$d/flake-publish" ] || printf '%s:' "$d"; done)"
relock() { SC_RELOCK_PUSH=1 PATH="${2:-}$BARE" bash "$W/scripts/relock-commit.sh" --repo "$1" 2>&1; }
declare_mac "$T/own"
move_lock "$T/own"; out="$(relock "$T/own")"
says   "no origin: committed"          "$out" "lock: committed flake.lock on main"
says   "... and no push attempted"     "$out" "not pushed: this flake has no origin remote"
is     "... and no pending item"       "$([ -e "$MARK" ] && echo yes || echo no)" no
mkdir -p "$(dirname "$MARK")"; printf 'sha=x\nrepo=%s\n' "$T/consumer" >"$MARK"
move_lock "$T/consumer"; out="$(relock "$T/consumer")"
says   "bundle origin: committed"      "$out" "lock: committed flake.lock on main"
says   "... not pushed, and why"       "$out" "origin is a git bundle file, which takes no push"
saysnt "... no failed push"            "$out" "NOT pushed"
is     "... an older marker of this checkout goes" "$([ -e "$MARK" ] && echo yes || echo no)" no
cmd="$(sed -n 's/^lock:   to put this lock in the bundle: //p' <<<"$out")"
says   "... it names the next command" "$cmd" "bundle create '$T/flake.bundle' main"
eval "$cmd" >/dev/null 2>&1
mkdir -p "$T/fp"; printf '#!/bin/sh\n' >"$T/fp/flake-publish"; chmod +x "$T/fp/flake-publish"
is     "... which works" "$(git bundle list-heads "$T/flake.bundle" 2>/dev/null | cut -d' ' -f1 | head -n 1)" "$(git -C "$T/consumer" rev-parse HEAD)"
move_lock "$T/consumer"
says   "... or fleet's own, where it is installed" "$(relock "$T/consumer" "$T/fp:")" "to put this lock in the bundle: flake-publish"
printf 'sha=x\nrepo=/somewhere/else\n' >"$MARK"
move_lock "$T/consumer"; relock "$T/consumer" >/dev/null
is     "another checkout's marker stays" "$([ -e "$MARK" ] && echo yes || echo no)" yes
rm -f "$MARK"
move_lock "$T/fork"; out="$(relock "$T/fork")"
says   "a fork without origin is as before" "$out" "NOT pushed: origin is unreachable"
rm -f "$MARK"

echo "================ 4. clone-repos' manifest =================================="
real clone-repos.sh
printf '{"repos":{"common":{"from-fleet":"file:///nonexistent/a.git"}}}\n' >"$T/gen1/repos.json"
printf '{"repos":{"common":{"from-the-flake":"file:///nonexistent/b.git"}}}\n' >"$T/own/repos.json"
cp "$W/scripts/clone-repos.sh" "$T/fork/scripts/clone-repos.sh"
printf '{"repos":{"common":{"from-the-fork":"file:///nonexistent/c.git"}}}\n' >"$T/fork/repos.json"
clones() { bash "$1/scripts/clone-repos.sh" --dir "$T/clones" --dry-run 2>&1; }
declare_mac "$T/own"
out="$(clones "$T/gen1")"
says   "the flake's own repos.json"    "$out" "from-the-flake"
saysnt "not fleet's"                   "$out" "from-fleet"
mv "$T/own/repos.json" "$T/own.repos.json"
out="$(clones "$T/gen1")"
says   "with none, it says so"         "$out" "no repos.json in $T/own, so fleet's is used"
says   "... and uses fleet's"          "$out" "from-fleet"
mv "$T/own.repos.json" "$T/own/repos.json"
declare_mac "$T/fork"
out="$(clones "$T/fork")"
says   "a fork's manifest"             "$out" "from-the-fork"
saysnt "... with no note"              "$out" "no repos.json in"

echo "================ 5. nix-check =============================================="
real nix-check.sh
check() { local d="$1"; shift; : >"$RAN"; (cd "$d" && PATH="$T/stubs:$PATH" bash "$T/gen1/scripts/nix-check.sh" "$@" 2>&1); }
declare_mac "$T/own"
out="$(check "$T/own/hosts/testhost")"; rc=$?
is     "exit 0 with no lint check"     "$rc" 0
says   "every host is evaluated"       "$out" "testhost evaluates"
says   "... the other too"             "$out" "otherhost evaluates"
says   "the skip is one line"          "$out" "skipped: no lint and public-tree check in this flake"
says   "in the flake's root"           "$(cat "$RAN")" "nix:flake check --no-build [in $T/own]"
saysnt "nothing of fleet's is built"   "$(cat "$RAN")" "nix:build"
out="$(FAKE_CHECKS='["lint"]' check "$T/own")"
says   "the flake's own check is built" "$(cat "$RAN")" "nix:build .#checks.aarch64-darwin.lint --no-link"
says   "and only the absent one is skipped" "$out" "skipped: no public-tree check"
out="$(FAKE_EVAL_FAILS=otherhost check "$T/own")"; rc=$?
is     "a host that fails fails it"    "$rc" 1
says   "naming the next command"       "$out" "nix eval --show-trace .#darwinConfigurations.otherhost.system.drvPath"
out="$(check "$T/home")"
says   "outside any flake: the declared one" "$out" "$T/own is a flake of your own"
mkdir -p "$T/project"; printf '{ outputs = _: { }; }\n' >"$T/project/flake.nix"
out="$(check "$T/project")"
says   "in a project's own flake too"  "$out" "$T/own is a flake of your own"
SF="$T/Mobile Documents/System/Config"; mkdir -p "$SF"
(cd "$T/own" && tar -cf - --exclude .git .) | tar -xf - -C "$SF"
out="$(check "$SF")"; rc=$?
is     "a settings folder with no git: exit 0" "$rc" 0
says   "... its hosts evaluated"       "$out" "testhost evaluates"
# In a session that has turned downloading on a read off, nix gets it back on
# (1 is off, 2 is on; the second number is the policy the stub nix runs under).
policy='my $p = pack("iii", 0, 3, 0); syscall(322, 1, $p); print((unpack("iii", $p))[2])'
sed -i '' "2i\\
/usr/bin/perl -e '$policy' >\"$T/policy\"
" "$T/stubs/nix"
off() { /usr/bin/perl -e 'my $p = pack("iii", 0, 3, 1); syscall(322, 2, $p); exec { $ARGV[0] } @ARGV' "$@"; }
is     "control: this shell has it off" "$(off /usr/bin/perl -e "$policy")" 1
(cd "$SF" && PATH="$T/stubs:$PATH" off bash "$T/gen1/scripts/nix-check.sh" >/dev/null 2>&1)
is     "a settings folder: nix may download what it reads" "$(cat "$T/policy" 2>/dev/null)" 2
mv "$T/gen1/scripts/lib/fs.sh" "$T/fs.real"
printf 'cloud_fetch_tree() { echo "cloud-fetch: owner.nix still has no local bytes" >&2; return 1; }\n' >"$T/gen1/scripts/lib/fs.sh"
out="$(check "$SF")"; rc=$?
is     "a file iCloud does not deliver fails it" "$rc" 1
says   "... with the reason"           "$out" "iCloud has not delivered every file of $SF"
saysnt "... and before nix reads it"   "$(cat "$RAN")" "nix:"
mv -f "$T/fs.real" "$T/gen1/scripts/lib/fs.sh"
out="$(check "$T/fork" --show-trace)"; rc=$?
is     "a fork: exit 0"                "$rc" 0
is     "a fork: the alias's two commands, as before" "$(sed 's/ \[in .*//' "$RAN")" \
  "nix:flake check --no-build
nix:build .#checks.aarch64-darwin.lint .#checks.aarch64-darwin.public-tree --no-link --show-trace"

echo "================ 6. pending ================================================"
declare_mac "$T/own"
out="$(PENDING_CLAUDE_BIN="$T/absent" PENDING_AGENTIC_SCREENS_APP="$T/absent.app" PENDING_TCC_DB="$T/absent.db" \
  PENDING_AGENT_SCREEN_VERDICT="$T/absent.tsv" PENDING_AGENTIC_SCREENS_RESULT="$T/absent.result" \
  PENDING_TAILSCALED_PLIST="$T/absent.plist" bash "$W/scripts/pending-setup.sh" 2>&1)"
says   "the nested nixpkgs pin ages"   "$out" "flake.lock pins nixpkgs 40 days back"
saysnt "nothing of the flake's scripts/ ran" "$(cat "$RAN")" "POISON"

echo "================ 7. the copies in ~/.local/bin ============================="
: >"$RAN"; declare_mac "$T/own"
"$T/bin/resilience-backup" --messages >/dev/null 2>&1
says   "messages-backup is fleet's"    "$(cat "$RAN")" "gen1:messages-backup"
saysnt "not the flake's"               "$(cat "$RAN")" "POISON"
: >"$RAN"; declare_mac "$T/fork"
"$T/bin/resilience-backup" --messages >/dev/null 2>&1
says   "a fork's is still its own"     "$(cat "$RAN")" "fork:messages-backup"

real agentic-screens-install.sh
mkdir -p "$T/gen1/hosts"; printf '{\n  repoUrl = "https://github.com/fleetowner/fleet.git";\n}\n' >"$T/gen1/hosts/owner.nix"
printf '{ }\n' >"$T/own/owner.nix"; declare_mac "$T/own"
out="$(AS_APP_ROOT="$T/apps" AS_BIN_DIR="$T/asbin" AS_SHARE_DIR="$T/asshare" AS_STATE_DIR="$T/asstate" \
  bash "$T/gen1/scripts/agentic-screens-install.sh" 2>&1)"
says   "the owner is the flake's owner.nix, never fleet's" "$out" "declare repoUrl in owner.nix"

if command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1; then
  mkdir -p "$HOME/.local/bin"; printf '#!/bin/sh\nexit 1\n' >"$HOME/.local/bin/security"; chmod +x "$HOME/.local/bin/security"
  for n in secrets-init secrets-edit; do cp "$W/scripts/$n.sh" "$T/bin/$n"; chmod +x "$T/bin/$n"; done
  export SC_AGE_KEY="$T/key.txt" ICLOUD_ROOT="$T/icloud"
  declare_mac "$T/own"
  out="$("$T/bin/secrets-edit" --set-stdin MINE <<<value 2>&1)"
  says "no key: secrets-init is fleet's" "$out" "bash $T/gen1/scripts/secrets-init.sh"
  age-keygen -o "$SC_AGE_KEY" 2>/dev/null
  "$T/bin/secrets-edit" --set-stdin MINE <<<value >/dev/null 2>&1
  plain="$(age --decrypt --identity "$SC_AGE_KEY" "$T/own/secrets.env.age" 2>/dev/null)"
  says "a new file starts from fleet's example" "$plain" "FLEET_EXAMPLE=from-gen1"
  says "... with the value"              "$plain" "MINE=value"
  rm -f "$T/own/secrets.env.age" "$SC_AGE_KEY"
  "$T/bin/secrets-init" >/dev/null 2>&1; rc=$?
  is "secrets-init as a command finds the declared flake" "$rc" 0
  says "... and seeds it" "$(age --decrypt --identity "$SC_AGE_KEY" "$T/own/secrets.env.age" 2>/dev/null)" "FLEET_EXAMPLE=from-gen1"
  # The file is the only copy of the secrets: a key that does not open it, or
  # is not here, ends the run with the file as it was (2026-12-26). There is
  # something to import, which is what used to be written over it.
  printf '#!/bin/sh\necho imported\n' >"$HOME/.local/bin/security"
  was="$(/usr/bin/shasum "$T/own/secrets.env.age")"; right="$SC_AGE_KEY"
  age-keygen -o "$T/other.key" 2>/dev/null
  out="$(SC_AGE_KEY="$T/other.key" "$T/bin/secrets-init" 2>&1)"; rc=$?
  is     "secrets-init with a key that does not open the file: exit 1" "$rc" 1
  says   "... says so"                 "$out" "does not open"
  is     "... and leaves the file"     "$(/usr/bin/shasum "$T/own/secrets.env.age")" "$was"
  out="$(SC_AGE_KEY="$T/absent.key" "$T/bin/secrets-init" 2>&1)"; rc=$?
  is     "with no key here: exit 1"    "$rc" 1
  says   "... names where it looked"   "$out" "its key is not at $T/absent.key"
  is     "... makes no second key"     "$(ls "$T/absent.key" 2>/dev/null)" ""
  is     "... and leaves the file"     "$(/usr/bin/shasum "$T/own/secrets.env.age")" "$was"
  is     "no temporary file is left"   "$(find "$T/own" -maxdepth 1 -name '*.new.*' | wc -l | tr -d ' ')" 0
  # The key's declared place reaches a command through paths.env alone.
  unset SC_AGE_KEY ICLOUD_ROOT
  mkdir -p "$T/my cloud/Keys"; mv "$right" "$T/my cloud/Keys/k.txt"
  printf "SC_AGE_KEY='%s'\n" "$T/my cloud/Keys/k.txt" >>"$SC_PATHS_ENV"
  got="$(bash -c '. "$1/scripts/lib/secrets.sh"; printf "%s" "$AGE_KEY_FILE"' _ "$W")"
  is     "the library reads the declared key's place" "$got" "$T/my cloud/Keys/k.txt"
  got="$(ICLOUD_ROOT="$T/icloud" bash -c '. "$1/scripts/lib/secrets.sh"; printf "%s" "$AGE_KEY_FILE"' _ "$W")"
  saysnt "a caller's own iCloud root wins over it" "$got" "my cloud"
  out="$("$T/bin/secrets-init" 2>&1)"; rc=$?
  is     "secrets-init uses it too"    "$rc" 0
  says   "... reusing that key"        "$out" "Reusing existing age key: $T/my cloud/Keys/k.txt"
else
  echo "  SKIP secrets: no age on PATH"; SKIPPED=1
fi

finish || exit 1
[ -z "${SKIPPED:-}" ] || exit 77
