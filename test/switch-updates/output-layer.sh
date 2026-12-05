#!/usr/bin/env bash
# nix-switch's output layer (issue #199), proved without switching anything:
#
#   * a fake terminal (script(1)) gets colour and box-drawing; a pipe, NO_COLOR
#     and TERM=dumb get neither, and the text is otherwise the same
#   * the one-screen summary: green with the phase times, versions and warnings;
#     red when a required step failed
#   * the step policy table (which failures are fatal; #213's checkout and repo
#     syncs are optional) and nom selection
#   * the summary's Checkout and Repos lines (summary_note)
#   * F8: an offline `nix flake update` builds from the committed flake.lock
#   * F9: a failed required step ends in a red summary and exit 1
#   * F21: activation and nix-switch agree on the driver marker, no pid and ps
#   * nom never sees Determinate's own activity types (10113), the log and
#     build.raw keep the whole stream, and build_digest keeps messages whole
# The scratch subshells source the library with plain colour variables whose
# use shellcheck cannot see across the source.
# shellcheck disable=SC2034,SC1090
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
UI="$W/scripts/lib/switch-ui.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
ESC="$(printf '\033')"
RULE="━"

mkdir -p "$T/home"
# declared_env <repo> <file>: this Mac's paths.env with <repo> as the declared
# clone, since nix-switch runs only the declared clone or one of its worktrees
# (review r3, M2) and each checkout here is the one being switched.
declared_env() {
  printf '[ -r /etc/system-config/paths.env ] && . /etc/system-config/paths.env\nSC_SYSTEM_REPO=%q\n' "$1" >"$2"
}
declared_env "$W" "$T/paths-w.env"
# --dry-run stops before anything external or root; HOME is scratch so the log
# and the stamps are too.
pipe()  { (cd "$W" && HOME="$T/home" SC_PATHS_ENV="$T/paths-w.env" bash "$NS" --dry-run --no-update 2>&1 </dev/null); }
# script(1) gives the child a pty on stdout; -q silences its banner. BSD syntax.
tty_()  { (cd "$W" && HOME="$T/home" SC_PATHS_ENV="$T/paths-w.env" script -q /dev/null bash "$NS" --dry-run --no-update 2>&1 </dev/null | tr -d '\r'); }

echo "================ 1. piped vs fake terminal ==============================="
out="$(pipe)"
says   "piped: step counter header"          "$out" "[1/6] Build"
saysnt "piped: no escapes"                   "$out" "$ESC"
saysnt "piped: no box-drawing"               "$out" "$RULE"
if command -v script >/dev/null 2>&1; then
  out="$(TERM=xterm-256color tty_)"
  says   "tty: step counter header"          "$out" "[1/6] Build"
  says   "tty: colour escapes"               "$out" "${ESC}["
  says   "tty: heavy rule"                   "$out" "$RULE"
  out="$(TERM=xterm-256color NO_COLOR=1 tty_)"
  saysnt "tty + NO_COLOR: no escapes"        "$out" "$ESC"
  saysnt "tty + NO_COLOR: no box-drawing"    "$out" "$RULE"
  says   "tty + NO_COLOR: header kept"       "$out" "[1/6] Build"
  out="$(TERM=dumb tty_)"
  saysnt "tty + TERM=dumb: no escapes"       "$out" "$ESC"
else
  echo "  SKIP  script(1) is not available -- the fake-terminal half needs it"
fi

echo "================ 2. the summary ========================================="
# The library reads colours and glyphs from the script's Presentation section;
# plain values are enough to pin its text.
render_summary() {   # $1 = scenario dir with phases/warnings/failures files
  (
    FANCY=0 B="" D="" R="" Y="" G="" RD="" C="" OKM=ok FAILM=FAILED
    # shellcheck disable=SC2034
    LOG="$T/log" HOST=testhost old_gen=4 new_gen=5 old_sys="" T0=$SECONDS MOVED_FILE="$1/moved" VERBOSE=0
    rule_line() { printf '\n== %s ==\n' "$1"; }
    SUM_DIR="$1"
    # shellcheck source=../../scripts/lib/switch-ui.sh
    . "$UI"
    print_summary
  )
}
S="$T/ok"; mkdir -p "$S"
printf 'update inputs\t5\tFlake inputs\nbuild\t75\tBuild\nactivate\t12\tActivate\npost-steps\t9\tExternal tools\n' >"$S/phases"
printf '  dep (2026-10-19)\n  -> dep (2026-10-20)\n' >"$S/moved"
printf 'warning: Git tree is dirty\nwarning: Git tree is dirty\nNOTE: something\n' >"$S/warnings"
out="$(render_summary "$S")"
says   "green: generation line"      "$out" "ok testhost is on generation 5 (from 4)"
says   "phase times: build 1m15s"    "$out" "build          1m15s"
says   "phase times: total"          "$out" "total"
says   "inputs moved listed"         "$out" "dep (2026-10-20)"
says   "warnings counted once each"  "$out" "Warnings (2)"
saysnt "no failure marker"           "$out" "FAILED"
S="$T/red"; mkdir -p "$S"
printf 'build\t3\tBuild\n' >"$S/phases"; : >"$S/moved"
printf 'build failed - see log\n' >"$S/failures"
out="$(render_summary "$S")"
says   "red: names the failure"      "$out" "FAILED testhost: 1 required step(s) failed"
says   "red: lists it"               "$out" "x build failed - see log"
saysnt "red: no success line"        "$out" "ok testhost is on generation"
says   "red: after activation says so" "$out" "activated: testhost is on generation 5"
# The lines the Checkout and Repos steps (#213) leave for it, through
# summary_note, in the order they were noted, red summary or green.
printf 'Checkout\tfast-forwarded abc1234..def5678 from origin/main\nRepos\tlast sync: 2 updated, 0 cloned, 1 skipped, 40 current · next one started\n' >"$S/notes"
out="$(render_summary "$S")"
says   "notes: the checkout line"    "$out" "Checkout  fast-forwarded abc1234..def5678 from origin/main"
says   "notes: the repos line"       "$out" "Repos     last sync: 2 updated, 0 cloned, 1 skipped, 40 current · next one started"
is     "notes: in order"             "$(printf '%s\n' "$out" | grep -E '^  (Checkout|Repos) ' | cut -c3-10 | tr -d ' ' | tr '\n' ,)" "Checkout,Repos,"
S="$T/note"; mkdir -p "$S"
( LOG="$T/log"; SUM_DIR="$S"; . "$UI"; summary_note Repos "no finished sync to report · next one started" )
is     "summary_note writes label TAB text" "$(cat "$S/notes")" "$(printf 'Repos\tno finished sync to report · next one started')"

echo "================ 3. the step policy table ==============================="
policy() { ( LOG="$T/log"; SUM_DIR=""; . "$UI"; step_policy "$1" ); }
is "inputs is optional"              "$(policy inputs)" "optional"
is "tools is optional"               "$(policy tools)" "optional"
is "build is required"               "$(policy build)" "required"
is "activate is required"            "$(policy activate)" "required"
is "an unknown key is required"      "$(policy never-heard-of-it)" "required"
is "the checkout sync is optional"   "$(policy self-sync)" "optional"
is "the repo sync is optional"       "$(policy repo-sync)" "optional"
is "the lock is required"            "$(policy lock)" "required"
S="$T/pol"; mkdir -p "$S"; : >"$T/log"
( FANCY=0 R="" Y="" RD=""; LOG="$T/log"; SUM_DIR="$S"; . "$UI"
  step_failed tools "tools-update reported a failure" >/dev/null; step_failed lock "relock failed" >/dev/null )
is "optional failure is a warning"   "$(cat "$S/warnings" 2>/dev/null)" "tools-update reported a failure"
is "required failure is recorded"    "$(cat "$S/failures" 2>/dev/null)" "relock failed"

echo "================ 4. nom is for terminals only ==========================="
mkdir -p "$T/bin"; printf '#!/bin/sh\ncat >/dev/null\n' >"$T/bin/nom"; chmod +x "$T/bin/nom"
nomq() { ( PATH="$T/bin:$PATH" FANCY="$1" VERBOSE="$2" SC_SWITCH_NOM="${3:-1}" LOG="$T/log"; . "$UI"; nom_wanted && echo yes || echo no ); }
is "terminal with colour: nom"       "$(nomq 1 0)" "yes"
is "piped: no nom"                   "$(nomq 0 0)" "no"
is "--verbose: no nom"               "$(nomq 1 1)" "no"
is "SC_SWITCH_NOM=0: no nom"         "$(nomq 1 0 0)" "no"
is "build log format follows nom"    "$( PATH="$T/bin:$PATH" FANCY=1 VERBOSE=0 LOG="$T/log"; . "$UI"; nix() { echo "$*"; }; nix_build .#x )" "build .#x --log-format internal-json -v"
is "plain build has no log format"   "$( FANCY=0 VERBOSE=0 LOG="$T/log"; . "$UI"; nix() { echo "$*"; }; nix_build .#x )" "build .#x"

echo "================ 5. F21: one marker, no pid and ps ======================"
ACT="$W/hosts/common/home/activation.nix"
grep -q 'nix-switch.driver' "$ACT" && ok "activation reads the driver marker" || bad "activation does not read nix-switch.driver"
grep -q 'nix-switch.driver' "$NS" && ok "nix-switch writes the driver marker" || bad "nix-switch does not write nix-switch.driver"
if grep -q 'ps -p\|tools-after' "$ACT" "$NS"; then bad "the pid and ps coupling is still there"; else ok "no pid and ps coupling left"; fi

echo "================ 6. nom gets Determinate's stream without parse errors =="
# A one-derivation build recorded from Determinate Nix 3.23.2 with
# --log-format internal-json -v, through the real nom_sink. Unfiltered, nom
# 2.2.0 printed "nix-output-monitor error: ... invalid activity type: 10113"
# for each of its 8 Determinate activities.
FIX="$W/test/switch-updates/fixtures/determinate-3.23.2-build.jsonl"
FIX_N="$(wc -l <"$FIX" | tr -d ' ')"
S="$T/nom"; mkdir -p "$S" "$T/nomstub"; : >"$T/nomlog"
printf '#!/bin/sh\ncat >"%s"\n' "$T/nom-seen" >"$T/nomstub/nom"; chmod +x "$T/nomstub/nom"
( PATH="$T/nomstub:$PATH" LOG="$T/nomlog" SUM_DIR="$S"; . "$UI"; nom_sink <"$FIX" )
is     "build.raw keeps every line"        "$(wc -l <"$S/build.raw" | tr -d ' ')" "$FIX_N"
is     "the log keeps every line"          "$(grep -c '^@nix ' "$T/nomlog")" "$FIX_N"
is     "nom is spared exactly those 8"     "$(wc -l <"$T/nom-seen" | tr -d ' ')" "$((FIX_N - 8))"
saysnt "no Determinate activity reaches nom" "$(cat "$T/nom-seen")" '"type":10113'
NOMBIN="$(command -v nom 2>/dev/null || true)"
[ -n "$NOMBIN" ] || NOMBIN="$(nix build --offline --inputs-from "$W" nixpkgs#nix-output-monitor --no-link --print-out-paths 2>/dev/null | head -n 1)/bin/nom"
if [ -x "$NOMBIN" ]; then
  : >"$T/nomlog"; rm -f "$S/build.raw"
  out="$( ( PATH="$(dirname "$NOMBIN"):$PATH" LOG="$T/nomlog" SUM_DIR="$S"; . "$UI"; nom_sink <"$FIX" ) 2>&1 )"
  # Match the parse error itself: nom also reports a .drv the fixture names
  # once garbage collection has removed it, which says nothing about H1.
  saysnt "real nom: no activity-type parse errors" "$out" "invalid activity type"
  printf '  INFO  unfiltered, nom reports %s invalid-activity errors on the fixture\n' \
    "$("$NOMBIN" --json <"$FIX" 2>&1 | grep -o 'invalid activity type' | wc -l | tr -d ' ')"
else
  echo "  SKIP  nom is not available (on PATH or offline from the flake's nixpkgs) -- the real-nom half needs it"
fi

echo "================ 7. build_digest keeps nix's messages whole ============="
# printf '%b' over a one-line escaped form cut a message at "\c" (review L2).
if command -v jq >/dev/null 2>&1; then
  S="$T/dig"; mkdir -p "$S"; : >"$T/diglog"
  { printf '@nix %s\n' '{"action":"msg","level":0,"msg":"error: path a\\cb is broken\n       … while evaluating x"}'
    printf '@nix %s\n' '{"action":"msg","level":1,"msg":"\u001b[35;1mwarning:\u001b[0m Git tree is dirty"}'
    printf '@nix %s\n' '{"action":"msg","level":1,"msg":"warning: second"}'
  } >"$S/build.raw"
  ( LOG="$T/diglog" SUM_DIR="$S"; . "$UI"; build_digest 0 )
  says   "a backslash-c does not cut it"     "$(cat "$T/diglog")" 'path a\cb is broken'
  says   "its trace line is kept"            "$(cat "$T/diglog")" "while evaluating x"
  says   "the Git tree warning is logged"    "$(cat "$T/diglog")" "warning: Git tree is dirty"
  is     "the summary gets first lines only" "$(cat "$S/warnings")" 'error: path a\cb is broken
warning: second'
else
  echo "  SKIP  jq is not on PATH -- build_digest needs it"
fi

# ── F8 / F9 against an offline flake ─────────────────────────────────────────
# The input is a LOCAL git repo; deleting it after the lock was committed makes
# `nix flake update` fail the way an offline run does, while the committed lock
# still names a revision. The flake has no darwinConfigurations, so the build
# fails afterwards: that is the F9 half.
NIXBIN="$(command -v nix || echo /nix/var/nix/profiles/default/bin/nix)"
if [ ! -x "$NIXBIN" ]; then
  echo "  SKIP  nix is not on PATH — the offline half needs it"
else
  DEP="$T/dep"; mkdir -p "$DEP"
  git init -q --initial-branch=main "$DEP" >/dev/null 2>&1
  git -C "$DEP" config user.name Test; git -C "$DEP" config user.email test@example.invalid; git -C "$DEP" config commit.gpgsign false
  printf 'v1\n' >"$DEP/payload.txt"; git -C "$DEP" add payload.txt >/dev/null 2>&1; git -C "$DEP" commit -q -m v1
  R="$T/repo"; mkdir -p "$R/hosts/common" "$R/scripts/lib"; declared_env "$R" "$T/paths-repo.env"
  git init -q --initial-branch=main "$R" >/dev/null 2>&1
  git -C "$R" config user.name Test; git -C "$R" config user.email test@example.invalid; git -C "$R" config commit.gpgsign false
  printf '{\n  inputs.dep = { url = "git+file://%s"; flake = false; };\n  outputs = _: { };\n}\n' "$DEP" >"$R/flake.nix"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$R/scripts/src-inputs-stamp.sh"
  cp "$W/scripts/relock-commit.sh" "$W/scripts/etc-preflight.sh" "$R/scripts/" 2>/dev/null || true
  cp "$W"/scripts/lib/*.sh "$R/scripts/lib/"
  git -C "$R" add -A >/dev/null 2>&1; git -C "$R" commit -q -m base
  ( cd "$R" && "$NIXBIN" flake update >/dev/null 2>&1 ); git -C "$R" add flake.lock >/dev/null 2>&1; git -C "$R" commit -q -m lock >/dev/null 2>&1
  LOCK_BEFORE="$(cat "$R/flake.lock")"
  # The input has to be unreachable for the update but the lock must not be
  # needed to fetch it again: move the repo away.
  mv "$DEP" "$T/dep-gone"
  # The fake sudo: no ticket probe, no keep-alive, no dialog (review L9); and no
  # pre-update collection of the real store.
  run_env=(HOME="$T/home" SC_PATHS_ENV="$T/paths-repo.env" NIX_SWITCH_SUDO="$W/test/switch-updates/fixtures/fake-sudo" NIX_GC_FLOOR_BYTES=0)
  out="$( (cd "$R" && env "${run_env[@]}" bash "$NS" 2>&1 </dev/null) )"
  rc="$( (cd "$R" && env "${run_env[@]}" bash "$NS" >/dev/null 2>&1 </dev/null); echo $? )"
  says   "F8: one warning, not an abort"      "$out" "nix flake update failed (offline?) — building from the committed flake.lock"
  # Step 1 is the checkout sync (#213); this scratch checkout predates it.
  says   "F8: the checkout step is drawn"     "$out" "[1/9] Checkout"
  says   "F8: the run goes on to the build"   "$out" "[3/9] Build"
  saysnt "F8: no 'inputs current' claim"      "$out" "all inputs already current"
  is     "F8: flake.lock is the committed one" "$(cat "$R/flake.lock")" "$LOCK_BEFORE"
  says   "F9: the summary is drawn"           "$out" "== Summary =="
  says   "F9: and is red about the build"     "$out" "required step(s) failed"
  says   "F9: naming it"                      "$out" "x build failed"
  is     "F9: exit 1"                         "$rc" "1"
  saysnt "F9: no success line"                "$out" "is on generation"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
