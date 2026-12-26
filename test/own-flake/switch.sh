#!/usr/bin/env bash
# nix-switch from a flake of one's own, and unchanged from a fork: which
# checkout it builds, whose scripts it runs before and after activation, and
# what --dry-run names. The real driver with stub nix and sudo; no switch, no
# root, no network.
set -u
# shellcheck source=fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

fleet_tree "$T/gen1" gen1
fleet_tree "$T/gen2" gen2
installed "$T/bin" "$T/gen1"
own_flake "$T/own"
NS="$T/bin/nix-switch"
run() {   # run <dir> [args]: the installed command, started from <dir>
  local d="$1"; shift
  : >"$RAN"
  (cd "$d" && switch_env "$NS" "$@" 2>&1 </dev/null)
}
ran() { sed -n 's/^\([a-z0-9A-Z]*:[a-z-]*\).*/\1/p' "$RAN" | grep -v '^nix:' | tr '\n' ' '; }
steps() { grep -oE '^\[[0-9]+/[0-9]+\] .*' <<<"$1" | sed -E 's/ \(as [^)]*\)//' | tr '\n' ';'; }

echo "================ 1. --dry-run in a flake of one's own ======================"
declare_mac "$T/own" "$T/gen1/scripts"
out="$(run "$T" --dry-run)"; rc=$?
is     "exit 0"                                   "$rc" 0
says   "it says which layout and whose scripts"   "$out" "a flake of your own ($T/own): fleet's scripts from $T/gen1/scripts"
is     "every step is named" "$(steps "$out")" \
  "[1/9] Checkout;[2/9] Flake inputs;[3/9] Build;[4/9] Determinate Nix;[5/9] Preflight;[6/9] Activate;[7/9] External tools;[8/9] Repos;[9/9] Lock;"
says   "the checkout without an origin"           "$out" "checkout: no origin remote"
says   "the update is the flake's"                "$out" "would run: nix flake update in $T/own"
says   "tools"                                    "$out" "would run tools-update"
says   "the lock line says there is no push"      "$out" "lock:"
saysnt "no library is missing"                    "$out" ".sh is missing"
saysnt "nothing of the flake's scripts/ ran"      "$(cat "$RAN")" "POISON"

echo "================ 2. a plain switch ========================================="
declare_mac "$T/own" "$T/gen1/scripts"
FAKE_ACTIVATE="$T/paths.new"; export FAKE_ACTIVATE
declare_mac "$T/own" "$T/gen2/scripts"; mv "$PATHS" "$FAKE_ACTIVATE"
declare_mac "$T/own" "$T/gen1/scripts"
out="$(run "$T" --tools)"; rc=$?
unset FAKE_ACTIVATE
is     "exit 0"                                   "$rc" 0
says   "the flake's inputs were updated"          "$(cat "$RAN")" "nix:flake update [in $T/own]"
says   "the flake was built"                      "$(cat "$RAN")" ".#darwinConfigurations.testhost.system"
says   "the checkout sync came from gen1"         "$(ran)" "gen1:self-sync"
says   "tools-update is the new generation's"     "$(ran)" "gen2:tools-update"
says   "the retirement too"                       "$(ran)" "gen2:usage-meter-retire"
says   "the repo sync too"                        "$(ran)" "gen2:clone-repos"
says   "the lock commit too"                      "$(ran)" "gen2:relock-commit"
saysnt "no post step ran from the old tree"       "$(ran)" "gen1:tools-update"
is     "the lock was committed in the flake" \
  "$(git -C "$T/own" log -1 --format=%s | cut -d' ' -f1-2)" "chore(flake): relock"
is     "and only the lock" "$(git -C "$T/own" diff-tree --no-commit-id --name-only -r HEAD)" "flake.lock"
saysnt "nothing of the flake's scripts/ ran"      "$(cat "$RAN")" "POISON"

echo "================ 2b. a settings folder: plain files, no git ================"
SF="$T/Mobile Documents/com~x/System/Config"; mkdir -p "$SF"
(cd "$T/own" && tar -cf - --exclude .git .) | tar -xf - -C "$SF"
declare_mac "$SF" "$T/gen1/scripts"
out="$(run "$T" --dry-run)"; rc=$?
is     "a dry run exits 0"                        "$rc" 0
says   "it says what is being built"              "$out" "settings folder"
says   "and names it"                             "$out" "a flake of your own ($SF)"
says   "there is no checkout to sync"             "$out" "not a git checkout"
says   "nor a commit to make"                     "$out" "nothing is committed"
out="$(run "$T" --tools)"; rc=$?
is     "a switch exits 0"                         "$rc" 0
says   "the folder's inputs were updated"         "$(cat "$RAN")" "nix:flake update [in $SF]"
says   "and it was built"                         "$(cat "$RAN")" ".#darwinConfigurations.testhost.system"
says   "the new lock stays where it is"           "$out" "flake.lock is in the settings folder"
saysnt "no sync ran"                              "$(ran)" "self-sync"
saysnt "no lock commit ran"                       "$(ran)" "relock-commit"
is     "and no repository appeared"               "$(ls -d "$SF/.git" 2>/dev/null)" ""
declare_mac "$T/own" "$T/gen1/scripts"
out="$(run "$SF" --this-checkout --dry-run)"; rc=$?
is     "said out loud, the folder one is in is the target" "$rc" 0
says   "in place of the declared flake"           "$out" "a flake of your own ($SF)"
out="$(run "$SF" --dry-run)"
says   "not said, the declared flake stays it"    "$out" "a flake of your own ($T/own)"
mkdir -p "$T/empty"; declare_mac "$T/empty" "$T/gen1/scripts"
out="$(run "$T" --dry-run)"; rc=$?
is     "a folder with no flake.nix is refused"    "$rc" 1
says   "with its path"                            "$out" "no checkout at $T/empty"

echo "================ 3. --no-update, a generation with no SC_SCRIPTS_DIR ======="
own_flake "$T/own2"
declare_mac "$T/own2"
out="$(run "$T" --no-update)"; rc=$?
is     "exit 0"                                   "$rc" 0
says   "the tree it was installed from"           "$out" "fleet's scripts from $T/gen1/scripts"
says   "the pinned build is step 1 of 6"          "$out" "[1/6] Build"
says   "the nested nixpkgs pin is read"           "$out" "the nixpkgs pin in flake.lock (fleet's) last moved 30 days ago"
says   "tools are left to activation"             "$out" "skipped: --no-update runs no tools step of its own"
saysnt "nothing of the flake's scripts/ ran"      "$(cat "$RAN")" "POISON"

echo "================ 4. libraries that are copies: SC_SCRIPTS_DIR =============="
mkdir -p "$T/copies/lib"; cp "$NS" "$T/copies/nix-switch"; cp "$T"/gen1/scripts/lib/* "$T/copies/lib/" 2>/dev/null
declare_mac "$T/own2" "$T/gen2/scripts"
out="$(cd "$T" && switch_env "$T/copies/nix-switch" --dry-run 2>&1)"; rc=$?
is     "exit 0"                                   "$rc" 0
says   "paths.env names the tree"                 "$out" "fleet's scripts from $T/gen2/scripts"
declare_mac "$T/own2"
out="$(cd "$T" && switch_env "$T/copies/nix-switch" --dry-run 2>&1)"; rc=$?
is     "with neither, it stops"                   "$rc" 1
says   "and names the next command"               "$out" "sudo darwin-rebuild switch --flake $T/own2#testhost"
saysnt "nothing of the flake's scripts/ ran"      "$(cat "$RAN")" "POISON"

echo "================ 5. which checkout ========================================="
declare_mac "$T/own2" "$T/gen1/scripts"
"${G[@]}" -C "$T/own2" worktree add -q "$T/own-wt" -b task 2>/dev/null
out="$(run "$T/own-wt" --dry-run)"
says   "a worktree of the flake is the target"    "$out" "would run: nix flake update in $T/own-wt"
own_flake "$T/other"
out="$(run "$T/other" --dry-run)"; rc=$?
is     "another flake of one's own is refused"    "$rc" 2
says   "with the flag"                            "$out" "nix-switch --this-checkout"
says   "and why"                                  "$out" "What it declares would be activated as root"
out="$(run "$T/other" --this-checkout --dry-run)"
says   "--this-checkout takes it"                 "$out" "would run: nix flake update in $T/other"
mkdir -p "$T/project"; printf '{ outputs = _: { }; }\n' >"$T/project/flake.nix"
"${G[@]}" -C "$T/project" init -q && "${G[@]}" -C "$T/project" add -A
out="$(run "$T/project" --dry-run)"
says   "a project's own flake is not a checkout"  "$out" "would run: nix flake update in $T/own2"
fork_of_fleet "$T/fork"
out="$(run "$T/fork" --dry-run)"; rc=$?
is     "a fork beside the declared flake: refused" "$rc" 2
saysnt "nothing of the flake's scripts/ ran"      "$(cat "$RAN")" "POISON"

echo "================ 6. a fork is as before ===================================="
declare_mac "$T/fork" "$T/gen2/scripts"
out="$(run "$T" --tools)"; rc=$?
is     "exit 0"                                   "$rc" 0
saysnt "no own-flake line"                        "$out" "a flake of your own"
is     "the same steps" "$(steps "$out")" \
  "[1/9] Checkout;[2/9] Flake inputs;[3/9] Build;[4/9] Preflight;[5/9] Activate;[7/9] External tools;[8/9] Repos;[9/9] Lock;"
for n in self-sync tools-update usage-meter-retire clone-repos relock-commit; do
  says "the fork's own $n"                        "$(ran)" "fork:$n"
done
saysnt "none of the installed tree's"             "$(ran)" "gen1:"
saysnt "nor of SC_SCRIPTS_DIR's"                  "$(ran)" "gen2:"
own_flake "$T/elsewhere"
out="$(run "$T/elsewhere" --dry-run)"; rc=$?
is     "from another flake, the fork is still built" "$rc" 0
saysnt "and that flake is left alone"             "$out" "$T/elsewhere"
out="$(run "$T/elsewhere" --this-checkout --dry-run)"
says   "until --this-checkout asks for it"        "$out" "would run: nix flake update in $T/elsewhere"
saysnt "nothing of that flake's scripts/ ran"     "$(cat "$RAN")" "POISON"

echo "================ 7. an origin that is a bundle file ========================"
own_flake "$T/publisher"
"${G[@]}" -C "$T/publisher" bundle create "$T/flake.bundle" HEAD main >/dev/null 2>&1
git clone -q "$T/flake.bundle" "$T/consumer" 2>/dev/null
echo newer >"$T/publisher/note"
"${G[@]}" -C "$T/publisher" add note && "${G[@]}" -C "$T/publisher" commit -qm "other Mac: newer"
"${G[@]}" -C "$T/publisher" bundle create "$T/flake.bundle" HEAD main >/dev/null 2>&1
declare_mac "$T/consumer" "$T/gen1/scripts"
echo "SC_RELOCK_PUSH=1" >>"$PATHS"
out="$(run "$T" --tools)"; rc=$?
is     "exit 0"                                   "$rc" 0
says   "fast-forwarded from the bundle"           "$out" "checkout: fast-forwarded main"
is     "one Checkout step, no second run"         "$(grep -c '\[1/9\] Checkout' <<<"$out")" "1"
is     "one title"                                "$(grep -c '^nix-switch  ' <<<"$out")" "1"
says   "the summary says what moved"              "$out" "from origin/main"
says   "the lock is committed, not pushed"        "$out" "origin is a git bundle file, which takes no push"
says   "on top of the other Mac's commit"         "$(git -C "$T/consumer" log --format=%s -2 | tail -n 1)" "other Mac: newer"

echo "================ 8. the flake's copy in iCloud (sc.features.flakeBundle) ==="
# with_bundle <repo> <scripts> <bundle>: a paths.env that also names the copy.
with_bundle() { declare_mac "$1" "$2"; printf "SC_FLAKE_BUNDLE='%s'\n" "$3" >>"$PATHS"; }
bundle_head() { git bundle list-heads "$1" 2>/dev/null | awk '$2 == "HEAD" { print $1 }'; }
own_flake "$T/kept"
mkdir -p "$T/cloud"
declare_mac "$T/kept" "$T/gen1/scripts"
out="$(run "$T" --no-update)"; rc=$?
is     "toggle off: exit 0"                       "$rc" 0
saysnt "toggle off: nothing is published"         "$(ran)" "flake-publish"
# The switch that turns the toggle on: only the paths.env the activation
# writes names the copy, and it is the new generation's script that runs.
with_bundle "$T/kept" "$T/gen2/scripts" "$T/cloud/kept.bundle"; mv "$PATHS" "$T/paths.new"
FAKE_ACTIVATE="$T/paths.new"; export FAKE_ACTIVATE
declare_mac "$T/kept" "$T/gen1/scripts"
out="$(run "$T" --no-update)"; rc=$?
unset FAKE_ACTIVATE
is     "the switch that turns it on: exit 0"      "$rc" 0
says   "it publishes, with the new generation's"  "$(ran)" "gen2:flake-publish"
saysnt "and not with the old tree's"              "$(ran)" "gen1:flake-publish"
says   "it says what was published"               "$out" "published $(git -C "$T/kept" rev-parse --short HEAD) (main) to $T/cloud/kept.bundle"
is     "the bundle holds the checkout's HEAD"     "$(bundle_head "$T/cloud/kept.bundle")" "$(git -C "$T/kept" rev-parse HEAD)"
[ -f "$T/cloud/kept/flake.nix" ] && ok "the readable snapshot is beside it" || bad "the readable snapshot is beside it"
out="$(run "$T" --dry-run)"; rc=$?
says   "--dry-run names the step"                 "$out" "already current"
# An updating run commits the lock first, so the one publish carries it.
out="$(run "$T" --tools)"; rc=$?
is     "an updating run: exit 0"                  "$rc" 0
is     "the lock was committed" \
  "$(git -C "$T/kept" log -1 --format=%s | cut -d' ' -f1-2)" "chore(flake): relock"
is     "and the copy holds that commit"           "$(bundle_head "$T/cloud/kept.bundle")" "$(git -C "$T/kept" rev-parse HEAD)"
is     "published once"                           "$(ran | tr ' ' '\n' | grep -c 'flake-publish$')" "1"
# What was built is a task worktree; what is published is the declared clone.
"${G[@]}" -C "$T/kept" worktree add -q "$T/kept-wt" -b task 2>/dev/null
echo edit >"$T/kept-wt/note"; "${G[@]}" -C "$T/kept-wt" add note; "${G[@]}" -C "$T/kept-wt" commit -qm "task: an edit"
out="$(run "$T/kept-wt" --no-update)"; rc=$?
is     "from a task worktree: exit 0"             "$rc" 0
is     "the copy is still the declared clone's"   "$(bundle_head "$T/cloud/kept.bundle")" "$(git -C "$T/kept" rev-parse HEAD)"
# A cloud folder that is not there costs a warning, never the switch. Three
# missing levels: flake-publish makes two ([90] System and Flake in it).
with_bundle "$T/kept" "$T/gen2/scripts" "$T/gone/far/deeper/kept.bundle"
out="$(run "$T" --no-update)"; rc=$?
is     "an unreachable destination: still exit 0" "$rc" 0
says   "it is said as a warning"                  "$out" "the flake's copy in iCloud was not written"
saysnt "nothing of the flake's scripts/ ran"      "$(cat "$RAN")" "POISON"

finish
