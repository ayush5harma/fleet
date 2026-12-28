#!/usr/bin/env bash
# nix-switch's two new decisions, proved without switching anything:
#
#   * which flag combinations run the external-tools step, and which skip it
#     (--dry-run prints the decision and stops before the first root call);
#   * that a FAILED BUILD puts flake.lock back and names the input that moved;
#   * that a Ctrl-C a command swallows (nix exits 1 on SIGINT) still ends the
#     run: nothing is built or activated after an interrupted update, and
#     nothing is committed after an interrupted tools-update;
#   * that a checkout behind origin is fast-forwarded and handed to the script
#     it pulled, once, and that the two read as ONE run: step 1 Checkout, the
#     pulled script from step 2, one title, one summary (#212 + #213);
#   * that the Repos step shows the last sync's report, starts the next (a
#     stub: no suite touches the real ~/Github) and puts its totals and its
#     failures in the summary without failing the run.
#
# The second half is a real `nix flake update` and a real `nix build`, but
# entirely OFFLINE: the scratch flake's only input is a LOCAL git repository,
# so a commit in it is an input that genuinely moved, and the flake has no
# darwinConfigurations at all, so the build fails exactly where an input whose
# HEAD does not build fails -- after a successful update. Nothing here touches
# the real checkout, the real $HOME, the system profile, sudo or the network.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

mkdir -p "$T/home"
# declared_env <repo> <file>: this Mac's paths.env with <repo> as the declared
# clone. nix-switch runs only the declared clone or one of its worktrees
# (review r3, M2), and every checkout this suite runs it in is, for the run,
# the one being switched -- this worktree included, which need not be a
# worktree of the clone this Mac declares.
declared_env() {
  printf '[ -r /etc/system-config/paths.env ] && . /etc/system-config/paths.env\nSC_SYSTEM_REPO=%q\n' "$1" >"$2"
}
declared_env "$W" "$T/paths-w.env"
# The real checkout is the repo under test for the dry-run half: --dry-run
# stops before `nix flake update`, the build, the root block, tools-update and
# the lock commit, so running it against this worktree changes nothing.
# SC_CACHE_PUSH_ENV names a file that does not exist: the cache push is a step
# only on a Mac that turned it on, and read from the Mac's own /etc this suite
# counted ten steps there and nine everywhere else (red on the personal Mac,
# 2026-12-20). test/cache holds the step's own cases.
plan() { (cd "$W" && HOME="$T/home" SC_PATHS_ENV="$T/paths-w.env" SC_CACHE_PUSH_ENV="$T/no-cache-push.env" bash "$NS" --dry-run "$@" 2>&1); }

echo "================ 1. the plain switch runs the tools step ================="
out="$(plan)"
says "tools step would run"        "$out" "would run tools-update (every switch refreshes them"
saysnt "no 24h cache line"         "$out" "24h cache"
says "and it stops before root"    "$out" "dry run — nothing was updated, built, activated or committed"
says "the first stage is step 1 of 9"   "$out" "[1/9] Checkout"
says "the inputs are step 2 of 9"  "$out" "[2/9] Flake inputs"
# The preview numbers steps as the real run does: the checkout sync (#213) is
# 1, the root block's three stages (Determinate Nix, Preflight, Activate) are
# 4-6, the repo sync (#213) 8, so the lock is 9/9 (L4).
says "activation is step 6 of 9"   "$out" "[6/9] Activate"
says "the repo sync is step 8 of 9" "$out" "[8/9] Repos"
says "the lock is step 9 of 9"     "$out" "[9/9] Lock"
# This worktree is a branch (or main, clean or not): whichever, the checkout
# line comes first and --dry-run never fetches.
says "the checkout sync is previewed"   "$out" "checkout: "
says "the repo sync would start"   "$out" "would start clone-repos in the background"
# The way back from a broken sudo is a root shell, and a switch run from it
# builds and writes this user's files as root.
mkdir -p "$T/as-root"; printf '#!/bin/sh\necho 0\n' >"$T/as-root/id"; chmod +x "$T/as-root/id"
out="$(PATH="$T/as-root:$PATH" plan; echo "rc=$?")"
says "run as root: refused"        "$out" "run it as yourself, not as root"
says "  with status 1"             "$out" "rc=1"
saysnt "  before any step"         "$out" "Checkout"
printf '#!/bin/sh\n' >"$T/as-root/id"
out="$(PATH="$T/as-root:$PATH" plan; echo "rc=$?")"
says "who is running cannot be told: refused" "$out" "rc=1"
saysnt "  before any step"         "$out" "Checkout"

echo "================ 2. --no-update has no update step of its own ==========="
out="$(plan --no-update)"
says "tools step would skip"       "$out" "would skip tools-update: --no-update runs no tools step of its own; activation runs a stale one"
says "and names the way back"      "$out" "nix-switch --tools"
says "the lock step would skip"    "$out" "would skip: --no-update never relocks"
says "pinned build is step 1 of 6"   "$out" "[1/6] Build"
says "pinned activation is 3 of 6" "$out" "[3/6] Activate"
says "pinned repo step is 5 of 6"  "$out" "[5/6] Repos"
says "pinned lock step is 6 of 6"  "$out" "[6/6] Lock"
saysnt "no checkout sync"          "$out" "checkout: "
saysnt "and no checkout step"      "$out" "Checkout"
says "the repo sync would skip"    "$out" "would skip: --no-update syncs no repository"

echo "================ 3. --tools forces it even on --no-update ==============="
out="$(plan --no-update --tools)"
says "tools step would run"        "$out" "would run tools-update (forced by --tools"

echo "================ 4. a stamp this run did not write does NOT skip ========"
# The gate is "did THIS switch's own activation already run it", not an age:
# a stamp from yesterday must still run, which is the whole point of the change.
touch -t 202001010000 "$T/home/.cache/system-config/tools-update.stamp" 2>/dev/null || {
  mkdir -p "$T/home/.cache/system-config"
  touch -t 202001010000 "$T/home/.cache/system-config/tools-update.stamp"
}
out="$(plan)"
says "an old stamp still runs it"  "$out" "would run tools-update (every switch refreshes them"

echo "================ 4b. a side-project input that moved is named ==========="
# src-inputs-stamp reports "changed" when there is no stamp at all, which a
# scratch HOME guarantees -- the fresh-Mac case. The step must say why.
says "it names the moved input"    "$out" "a side-project input moved"

echo "================ 5. a stamp written DURING this run skips ==============="
# home-manager's toolsUpdate entry touches it mid-switch; without this test the
# switch would run a ~100 s tools refresh twice in one run.
touch -t 209901010000 "$T/home/.cache/system-config/tools-update.stamp"
out="$(plan)"
says "it skips"                    "$out" "would skip tools-update: this switch's own activation already refreshed them"
rm -f "$T/home/.cache/system-config/tools-update.stamp"

echo "================ 6. --no-commit-lock skips only the lock step ==========="
out="$(plan --no-commit-lock)"
says "the lock step would skip"    "$out" "would skip: --no-commit-lock"
says "the tools step still runs"   "$out" "would run tools-update"

echo "================ 7. an unknown flag is refused =========================="
rc="$( (cd "$W" && HOME="$T/home" SC_PATHS_ENV="$T/paths-w.env" bash "$NS" --nonsense >/dev/null 2>&1); echo $? )"
is   "exit 2"                      "$rc" "2"

echo "================ 7b. the installed symlink runs the checkout's driver ===="
# ~/.local/bin/nix-switch is a symlink into the store and the libraries come
# from the checkout, so a checkout that predates lib/switch-ui.sh (a worktree
# branched before #199) must run ITS OWN driver, not exit 1 on a missing lib.
OLD="$T/old-checkout"; RUNS="$T/home/old-driver-runs"; declared_env "$OLD" "$T/paths-old.env"
mkdir -p "$OLD/hosts/common" "$OLD/scripts" "$T/bin"
git init -q --initial-branch=main "$OLD" >/dev/null 2>&1
printf '{ outputs = _: { }; }\n' >"$OLD/flake.nix"
cat >"$OLD/scripts/nix-switch.sh" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$HOME/old-driver-runs" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$HOME/old-driver-runs"
[ "$n" -gt 3 ] && exit 99
echo "old driver: args=$* guard=${SC_SWITCH_EXEC:-unset}"
if [ -n "${LOOP_BACK:-}" ]; then exec "$LOOP_BACK" "$@"; fi
exit 0
EOF
# The store copy is executable and lives outside any checkout; the worktree's
# file need not be either.
mkdir -p "$T/store"; cp "$NS" "$T/store/nix-switch"; chmod +x "$T/store/nix-switch"
ln -sf "$T/store/nix-switch" "$T/bin/nix-switch"
out="$( (cd "$OLD" && HOME="$T/home" SC_PATHS_ENV="$T/paths-old.env" "$T/bin/nix-switch" --dry-run --no-update 2>&1); echo "rc=$?")"
says   "the checkout's driver ran"     "$out" "old driver: args=--dry-run --no-update guard=1"
says   "with its own exit status"      "$out" "rc=0"
saysnt "no missing-library failure"    "$out" "missing"
rm -f "$RUNS"
out="$( (cd "$OLD" && HOME="$T/home" SC_PATHS_ENV="$T/paths-old.env" bash "$NS" --dry-run 2>&1); echo "rc=$?")"
says   "a driver run by path defers too" "$out" "old driver: args=--dry-run guard=1"
# The checkout's copy hands straight back to the store driver: the guard must
# stop it there (it then fails on the libraries this checkout lacks), once.
rm -f "$RUNS"
out="$( (cd "$OLD" && HOME="$T/home" SC_PATHS_ENV="$T/paths-old.env" LOOP_BACK="$T/bin/nix-switch" "$T/bin/nix-switch" --dry-run 2>&1); echo "rc=$?")"
is     "SC_SWITCH_EXEC stops a loop"   "$(cat "$RUNS")" "1"
says   "and says what is missing"      "$out" "lib/nix-gc.sh is missing"

# ── The offline flake, for the failed-build half ─────────────────────────────
# The input is a LOCAL git repository, so a commit in it is an input that
# really moved as far as `nix flake update` is concerned -- with no network,
# and no dependence on how nix treats a path: input's narHash.
DEP="$T/dep"
mkdir -p "$DEP"
git init -q --initial-branch=main "$DEP" >/dev/null 2>&1
git -C "$DEP" config user.name  "Test"
git -C "$DEP" config user.email "test@example.invalid"
git -C "$DEP" config commit.gpgsign false
printf 'v1\n' > "$DEP/payload.txt"
git -C "$DEP" add payload.txt >/dev/null 2>&1
git -C "$DEP" commit -q -m "v1"

R="$T/repo"
mkdir -p "$R"
# The scratch repo is the switch's declared clone: nix-switch refuses a
# checkout that is not a worktree of SC_SYSTEM_REPO (review r3, M2). The rest
# of this Mac's paths.env still applies.
declared_env "$R" "$T/paths-repo.env"
git init -q --initial-branch=main "$R" >/dev/null 2>&1
git -C "$R" config user.name  "Test"
git -C "$R" config user.email "test@example.invalid"
git -C "$R" config commit.gpgsign false
mkdir -p "$R/hosts/common" "$R/scripts"
{
  printf '{\n'
  printf '  inputs.dep = { url = "git+file://%s"; flake = false; };\n' "$DEP"
  printf '  outputs = _: { };\n'
  printf '}\n'
} > "$R/flake.nix"
# nix-switch runs these two out of the repo it is switching, so the scratch
# repo needs them. src-inputs-stamp is stubbed (it reads /etc/system-config);
# relock-commit is the real one, and must not fire at all on this path.
printf '#!/usr/bin/env bash\nexit 1\n' > "$R/scripts/src-inputs-stamp.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$R/scripts/usage-meter-retire.sh"
cp "$W/scripts/relock-commit.sh" "$R/scripts/relock-commit.sh"
cp "$W/scripts/self-sync.sh" "$R/scripts/self-sync.sh"
# clone-repos is a STUB: the real one syncs the ~/Github that paths.env names,
# which no suite may touch. Its last report has one failed repository, and
# --background leaves a marker in the scratch HOME instead of starting a sync.
cat >"$R/scripts/clone-repos.sh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --last) printf '%s\n' "repos: last sync finished 2026-10-25 09:00 (5 min ago):" \
            "repos: FAILED  demo: clone failed" \
            "repos: 1 updated, 0 cloned, 0 skipped, 40 current, 1 FAILED (personal/test, /nowhere)" ;;
  --background) touch "$HOME/repos-background-started"
            echo "repos: syncing in the background; the next switch shows the result (now: clone-repos --last)" ;;
  *) echo "clone-repos stub: unexpected $*" >&2; exit 64 ;;
esac
EOF
cp "$W/scripts/etc-preflight.sh" "$R/scripts/etc-preflight.sh" 2>/dev/null || true
mkdir -p "$R/scripts/lib" && cp "$W"/scripts/lib/*.sh "$R/scripts/lib/"
git -C "$R" add -A >/dev/null 2>&1
git -C "$R" commit -q -m "base"
NIXBIN="$(command -v nix || echo /nix/var/nix/profiles/default/bin/nix)"
if [ ! -x "$NIXBIN" ]; then
  echo "  SKIP  nix is not on PATH — the failed-build half needs it"
else
  ( cd "$R" && "$NIXBIN" flake update >/dev/null 2>&1 )
  git -C "$R" add flake.lock >/dev/null 2>&1
  git -C "$R" commit -q -m "lock" >/dev/null 2>&1
  LOCK_BEFORE="$(cat "$R/flake.lock")"

  # Every real run: the fake sudo (no ticket probe, no dialog, nothing as root;
  # review L9), no pre-update collection of the real store, no substituters.
  # And each runs the way a terminal runs it: in a process group of its own
  # (so a Ctrl-C sent to "the foreground job" reaches the switch and nothing of
  # this suite) with SIGINT at its default. A shell started this suite as an
  # async job, or a harness that ignores SIGINT, would otherwise hand the
  # switch SIGINT ignored, and 11's Ctrl-C would never land: it ended rc 1 that
  # way at 9ea7267 already. A watchdog kills the group after 120 s, so no run
  # can hang the suite.
  FAKE_SUDO="$W/test/switch-updates/fixtures/fake-sudo"
  SWALLOW_INT="$W/test/switch-updates/fixtures/swallow-int"
  as_job() {
    /usr/bin/perl -e '$SIG{INT} = "DEFAULT"; my $pid = fork // die "fork: $!";
      if (!$pid) { setpgrp(0, 0); exec @ARGV or exit 127 }
      setpgrp($pid, $pid);
      $SIG{ALRM} = sub { kill "KILL", -$pid; print STDERR "as_job: killed after 120 s\n" };
      alarm 120; waitpid($pid, 0); my $s = $?; alarm 0;
      exit(($s & 127) ? 128 + ($s & 127) : $s >> 8)' "$@"
  }
  switch_() { (cd "$R" && HOME="$T/home" SC_PATHS_ENV="$T/paths-repo.env" NIX_SWITCH_SUDO="$FAKE_SUDO" NIX_GC_FLOOR_BYTES=0 NIX_CONFIG="substituters =" as_job bash "$NS" "$@" 2>&1 </dev/null; echo "rc=$?"); }
  # NIX_SWITCH_SUDO_RULE points nowhere unless a case says otherwise, so a
  # Mac with phone approval on runs these cases as any other does.
  export NIX_SWITCH_SUDO_RULE="$T/no-sudo-rule"
  move_dep() { printf '%s\n' "$1" >"$DEP/payload.txt"; git -C "$DEP" add payload.txt >/dev/null 2>&1; git -C "$DEP" commit -q -m "$1" >/dev/null 2>&1; }

  echo "================ 8. a failed build restores flake.lock =================="
  move_dep "v2 — the input moved"
  # This flake has no darwinConfigurations at all, so the build fails the way
  # an input whose HEAD does not build fails: after a successful update.
  out="$(switch_)"
  says "it reports the build failed" "$out" "build failed"
  says "the checkout sync is step 1"  "$out" "[1/9] Checkout"
  says "completed update advances"    "$out" "[3/9] Build"
  saysnt "failed build never reaches 100%" "$out" "9/9"
  says "no origin: one warning, the switch goes on" "$out" "checkout: WARNING: main tracks nothing, not origin/main"
  if LC_ALL=C grep -q "$(printf '\033')" <<<"$out"; then bad "redirected output contains terminal escapes"; else ok "redirected output has no terminal escapes"; fi
  is   "exit 1"                      "${out##*rc=}" "1"
  says "it says the lock went back"  "$out" "flake.lock restored to what it was before this run"
  says "it lists what had moved"     "$out" "the input(s) that had moved:"
  says "and names the input"         "$out" "dep:"
  is   "flake.lock IS what it was"   "$(cat "$R/flake.lock")" "$LOCK_BEFORE"
  is   "the tree is clean"           "$(git -C "$R" status --porcelain --untracked-files=no | wc -l | tr -d ' ')" "0"
  saysnt "and nothing was committed" "$out" "committed flake.lock"
  is   "HEAD did not move"           "$(git -C "$R" log -1 --format=%s)" "lock"

  echo "================ 9. behind origin: fast-forwarded, then the PULLED script runs"
  # The other Mac pushed a commit that changes nix-switch.sh itself. The run
  # must fast-forward first and then hand over to the script it pulled -- once.
  git init -q --bare "$T/origin.git"
  git -C "$R" remote add origin "$T/origin.git"
  cp "$NS" "$R/scripts/nix-switch.sh"
  git -C "$R" add -A >/dev/null 2>&1
  git -C "$R" commit -q -m "switch script"
  git -C "$R" push -q -u origin main >/dev/null 2>&1
  git clone -q "$T/origin.git" "$T/other" 2>/dev/null
  awk 'NR == 2 { print "echo PULLED-VERSION" } 1' "$T/other/scripts/nix-switch.sh" >"$T/ns.new"
  cp "$T/ns.new" "$T/other/scripts/nix-switch.sh"
  git -C "$T/other" -c user.name=Other -c user.email=o@example.invalid -c commit.gpgsign=false commit -q -am "other: new switch"
  git -C "$T/other" push -q origin main
  # Through switch_ (the fake sudo, a process group of its own): the installed
  # driver defers to this checkout's copy (L12), which syncs and hands over.
  out="$(switch_)"
  says "it fast-forwarded first"     "$out" "checkout: fast-forwarded main"
  is   "the pulled script ran, once" "$(grep -c '^PULLED-VERSION$' <<<"$out")" "1"
  # One sync verdict; its indented "checkout:   " lines list what came in.
  is   "and did not sync again"      "$(grep -cE 'checkout: (fast-forwarded|main is|WARNING|dropped)' <<<"$out")" "1"
  says "it lists the incoming commit" "$out" "other: new switch"
  is   "the checkout is origin's"    "$(git -C "$R" rev-parse HEAD)" "$(git -C "$T/origin.git" rev-parse main)"
  # One run, numbered once, across the handover (the merge of #212 and #213):
  # the pulled script goes on at step 2 with no second title, and its failed
  # build (this flake has no system yet) names the tree from before the sync.
  is   "one Checkout step"           "$(grep -c '\[1/9\] Checkout' <<<"$out")" "1"
  says "the pulled script goes on at step 2" "$out" "[2/9] Flake inputs"
  says "and builds at step 3"        "$out" "[3/9] Build"
  is   "with no second title"        "$(grep -c '^nix-switch  ' <<<"$out")" "1"
  is   "exit 1"                      "${out##*rc=}" "1"
  says "the summary is red about it" "$out" "x build failed"
  says "it names the way back"       "$out" "this switch fast-forwarded the checkout from"
  says "the summary names the sync"  "$out" "Checkout  fast-forwarded"

  # From here the flake HAS a system for this host, a one-file derivation built
  # locally, so the update and the build work and what follows is the root
  # block's call (FAKE_ROOT). The lock rule (review M1): the pre-update lock
  # comes back on every exit but a working activation. The host is resolved the
  # way nix-switch resolves it (paths.env wins over the environment).
  SYS_HOST="$( [ -r /etc/system-config/paths.env ] && . /etc/system-config/paths.env; echo "${SC_HOST:-$(scutil --get HostName 2>/dev/null || hostname -s)}")"
  {
    printf '{\n'
    printf '  inputs.dep = { url = "git+file://%s"; flake = false; };\n' "$DEP"
    printf '  outputs = _: {\n'
    printf '    darwinConfigurations.%s.system = derivation {\n' "$SYS_HOST"
    printf '      name = "nix-switch-test-system"; system = "aarch64-darwin"; builder = "/bin/sh";\n'
    printf '      args = [ "-c" "/bin/mkdir $out && echo exit 0 >$out/activate && /bin/chmod +x $out/activate" ];\n'
    printf '    };\n  };\n}\n'
  } >"$R/flake.nix"
  git -C "$R" add -A >/dev/null 2>&1; git -C "$R" commit -q -m "system" >/dev/null 2>&1

  echo "================ 10. a failed activation restores flake.lock ============="
  move_dep v4
  out="$(switch_)"
  says "the build worked"            "$out" "closure built"
  says "the activation did not"      "$out" "switch failed"
  is   "exit 1"                      "${out##*rc=}" "1"
  says "it says the lock went back"  "$out" "flake.lock restored to what it was before this run"
  is   "flake.lock IS what it was"   "$(cat "$R/flake.lock")" "$LOCK_BEFORE"

  echo "================ 11. a Ctrl-C mid-activation restores flake.lock ========"
  move_dep v5
  out="$(FAKE_ROOT=int switch_)"
  is   "it ends on the interrupt"    "${out##*rc=}" "130"
  says "it says the lock went back"  "$out" "flake.lock restored to what it was before this run"
  is   "flake.lock IS what it was"   "$(cat "$R/flake.lock")" "$LOCK_BEFORE"

  echo "================ 12. a working activation keeps the new lock ============"
  move_dep v6
  out="$(FAKE_ROOT=ok switch_ --no-commit-lock)"
  is     "exit 0"                    "${out##*rc=}" "0"
  saysnt "the lock is not restored"  "$out" "flake.lock restored"
  if [ "$(cat "$R/flake.lock")" != "$LOCK_BEFORE" ]; then ok "flake.lock is the one that activated"; else bad "flake.lock went back after a working activation"; fi
  is     "and it is the only change" "$(git -C "$R" status --porcelain --untracked-files=no)" " M flake.lock"
  # The Repos step (#213) on a run that gets there: the last report shown, the
  # next sync started (the stub's marker), its totals in the summary, and its
  # failed repository a warning there, not a failure (exit 0 above).
  says   "the repo sync is step 8 of 9"     "$out" "[8/9] Repos"
  says   "the last report is shown"         "$out" "repos: FAILED  demo: clone failed"
  if [ -e "$T/home/repos-background-started" ]; then ok "the next sync was started"; else bad "clone-repos --background never ran"; fi
  says   "a failed repository is a warning" "$out" "last sync: 1 updated, 0 cloned, 0 skipped, 40 current, 1 FAILED — \`pending\` lists them"
  says   "the summary carries the totals"   "$out" "Repos     last sync: 1 updated, 0 cloned, 0 skipped, 40 current, 1 FAILED · next one started"
  says   "the lock is step 9 of 9"          "$out" "[9/9] Lock"

  echo "================ 12b. a sudo that remembers nothing is asked once ========"
  # The rule sc.features.phoneApproval installs, by another name.
  : >"$T/sudo-rule"; rm -f "$T/sudo.calls"
  out="$(NIX_SWITCH_SUDO_RULE="$T/sudo-rule" FAKE_SUDO_CALLS="$T/sudo.calls" FAKE_ROOT=ok switch_ --no-commit-lock)"
  is     "exit 0"                          "${out##*rc=}" "0"
  says   "it asks at activation"           "$out" "approve this one command"
  is     "one call installs and runs the block" "$(grep -c '/bin/sh -c' "$T/sudo.calls")" "1"
  is     "and no sudo -n has to follow an authentication" "$(grep -cE '/usr/bin/(install|shasum)|/bin/bash|^-n -v' "$T/sudo.calls")" "0"

  echo "================ 13. a Ctrl-C during the input update stops the run ====="
  # nix catches SIGINT and exits 1, the status an outage gives (review round 2,
  # M2), so the offline path carried on and activated (rc 0 on a pty at
  # 9ea7267). `nix flake update` is the swallow-int fixture here; every other
  # nix call is the real one. A function, because nix-switch puts the system
  # profile ahead of anything on PATH.
  move_dep v7
  LOCK_NOW="$(cat "$R/flake.lock")"
  out="$(export SWALLOW_INT
         nix() { if [ "${1:-} ${2:-}" = "flake update" ]; then "$SWALLOW_INT" "unpacking 'http://127.0.0.1/slow.tar.gz'"; else command nix "$@"; fi; }
         export -f nix
         FAKE_ROOT=ok switch_ --no-commit-lock)"
  is     "it ends on the interrupt"        "${out##*rc=}" "130"
  says   "and says so"                     "$out" "interrupted — nothing after this step runs"
  saysnt "it never takes the offline path" "$out" "building from the committed flake.lock"
  saysnt "it never builds"                 "$out" "[3/9] Build"
  saysnt "it never activates"              "$out" "Activate"
  is     "flake.lock is untouched"         "$(cat "$R/flake.lock")" "$LOCK_NOW"

  echo "================ 14. a Ctrl-C during tools-update commits nothing ======="
  # The same swallow after a working activation: tools-update (a tool's
  # installer, here swallow-int) exited 1, the run carried on, and the lock
  # commit recorded a lock the owner had asked to stop before. The activated
  # lock stays in the tree (LOCK_OK); it is just not committed.
  printf '#!/usr/bin/env bash\nexec %q "==> a tool"\n' "$SWALLOW_INT" >"$R/scripts/tools-update.sh"
  git -C "$R" add scripts/tools-update.sh >/dev/null 2>&1; git -C "$R" commit -q -m "tools" >/dev/null 2>&1
  HEAD_NOW="$(git -C "$R" rev-parse HEAD)"
  move_dep v8
  out="$(FAKE_ROOT=ok switch_ --tools)"
  says   "the activation worked"           "$out" "closure built"
  is     "it ends on the interrupt"        "${out##*rc=}" "130"
  saysnt "the repo step never runs"        "$out" "[8/9] Repos"
  saysnt "the lock step never runs"        "$out" "[9/9] Lock"
  is     "nothing was committed"           "$(git -C "$R" rev-parse HEAD)" "$HEAD_NOW"
  saysnt "the activated lock is kept"      "$out" "flake.lock restored"
  is     "and left in the tree"            "$(git -C "$R" status --porcelain --untracked-files=no)" " M flake.lock"

  echo "================ 15. the warm-ups: brain every run, prebuild after a relock commit"
  # switch-warm.sh is a stub that records its arguments (#207): the real one
  # would probe Claude and run a detached nix build.
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$HOME/warm.calls"\n' >"$R/scripts/switch-warm.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$R/scripts/tools-update.sh"
  git -C "$R" add scripts/switch-warm.sh scripts/tools-update.sh >/dev/null 2>&1
  git -C "$R" commit -q -m "warm stub" -- scripts/switch-warm.sh scripts/tools-update.sh >/dev/null 2>&1
  warm_calls() { local n=0; while [ "$n" -lt 50 ] && ! grep -q "^$1" "$T/home/warm.calls" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done; cat "$T/home/warm.calls" 2>/dev/null; }
  rm -f "$T/home/warm.calls"
  move_dep v9
  HEAD_NOW="$(git -C "$R" rev-parse HEAD)"
  out="$(FAKE_ROOT=ok switch_)"
  is     "exit 0"                          "${out##*rc=}" "0"
  if [ "$(git -C "$R" rev-parse HEAD)" != "$HEAD_NOW" ]; then ok "the lock was committed"; else bad "no relock commit, so 15 proves nothing"; fi
  calls="$(warm_calls brain)"
  says   "the brain probe is warmed"       "$calls" "brain"
  says   "the new rev is prebuilt, detached, against the rev the switch built" "$calls" "prebuild --detach $(cd "$R" && pwd -P) $SYS_HOST $HEAD_NOW"
  rm -f "$T/home/warm.calls"
  out="$(FAKE_ROOT=ok switch_)"
  is     "an unchanged run: exit 0"        "${out##*rc=}" "0"
  calls="$(warm_calls brain)"
  says   "it warms the brain again"        "$calls" "brain"
  saysnt "but prebuilds nothing (no new rev)" "$calls" "prebuild"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
