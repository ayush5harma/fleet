#!/usr/bin/env bash
# Offline contract for scripts/wblock-source-install.sh's two 2026-10-07
# fixes, driven against stubs (security, xcodebuild, curl, codesign, ditto)
# so nothing is downloaded, compiled, signed or installed for real.
#
#   1. A REVOKED identity is never chosen. `security find-identity -v` still
#      lists one, annotated (CSSMERR_TP_CERT_REVOKED), and on the work Mac it
#      sorted first: every switch compiled wBlock for 199 s and failed at the
#      final codesign while a valid identity sat on the next line.
#   2. A build that failed twice in a row with nothing changed that could
#      change the outcome (tag+commit, Xcode, identity, the script) is not
#      rebuilt for a week, and is rebuilt as soon as one of them moves. One
#      failure alone is retried (it may be transient). It exits 1 each time.
#   3. (2026-10-22, issue #207) By default a due build runs in the BACKGROUND:
#      the caller gets its answer at once, even through a pipe, one build runs
#      at a time, the app is installed when it ends, and the next run reports
#      a failed one (exit 1) and retries it under the same memo. Sections 1-5
#      drive --foreground, the old synchronous behaviour.
#   4. (review round 1 of #218) the next run reports a background install
#      once, `pending` names a failed build until one works, and a build
#      killed mid-install leaves no staging copy (a moved-aside app goes back).
#   5. (2026-12-11) wBlock 4.0.0 needs upstream's Rust engine built first
#      (Packages/wblock-engine/scripts/build-xcframework.sh, which needs
#      rustup) or xcodebuild stops at "local binary target 'WBE' ... does not
#      contain a binary artifact"; a source tree without that script is built
#      as before, a missing rustup is one WARNING line and no doomed build, and
#      the failure memo's own line starts with WARNING: so the switch's summary
#      keeps it.
# The last section runs the suite against a MUTANT whose detached build writes
# to the caller's stdout; the suite must fail it (WBLOCK_NO_MUTANTS=1 skips
# that section, and the mutant run sets it).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# WBLOCK_SUT points the suite at a mutant copy, to prove a check bites.
SUT="${WBLOCK_SUT:-$W/scripts/wblock-source-install.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }
# starts <label> <output> <prefix>: some LINE begins with the prefix (column 0).
starts() { if printf '%s\n' "$2" | grep -q "^$3"; then ok "$1"; else bad "$1 (no line starting '$3' in: $2)"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
BIN="$T/bin"; mkdir -p "$BIN"
REVOKED=1111111111111111111111111111111111111111
VALID=2222222222222222222222222222222222222222
COMMIT=a57ee911dcaf063e4209e26dd256203dffa072b7

printf '[{"name":"3.2.0","commit":{"sha":"%s"}}]\n' "$COMMIT" >"$T/tags.json"

# The source archive: a build-dmg.sh that logs the identity it was handed and
# fails while $T/build.fail exists.
mkdir -p "$T/srcroot/wBlock-$COMMIT/scripts"
cat >"$T/srcroot/wBlock-$COMMIT/scripts/build-dmg.sh" <<STUB
#!/usr/bin/env bash
echo "\$SIGNING_IDENTITY" >>"$T/builds"
ps -o tt= -p \$\$ >"$T/build.tty"
[ -e "$T/build.fail" ] && exit 1
[ -e "$T/build.hang" ] && sleep 30
[ -e "$T/build.slow" ] && sleep 2
mkdir -p "build/homebrew/DerivedData/Build/Products/Release/wBlock.app/Contents"
STUB
chmod +x "$T/srcroot/wBlock-$COMMIT/scripts/build-dmg.sh"
# build-dmg.sh runs from the extracted tree: the script cds nowhere, so the
# stub writes relative to its own directory's parent instead.
sed -i '' 's#^mkdir -p "build#cd "$(dirname "$0")/.." \&\& mkdir -p "build#' "$T/srcroot/wBlock-$COMMIT/scripts/build-dmg.sh"
tar -czf "$T/source.tar.gz" -C "$T/srcroot" "wBlock-$COMMIT"

cat >"$BIN/security" <<STUB
#!/usr/bin/env bash
case "\$1" in
  find-identity) cat "$T/identities" ;;
  *) exit 0 ;;
esac
STUB
cat >"$BIN/xcodebuild" <<STUB
#!/usr/bin/env bash
printf 'Xcode %s\nBuild version 27A1\n' "\$(cat "$T/xcode")"
STUB
cat >"$BIN/curl" <<STUB
#!/usr/bin/env bash
out=""; while [ \$# -gt 0 ]; do [ "\$1" = -o ] && { out="\$2"; shift; }; shift; done
cp "$T/source.tar.gz" "\$out"
STUB
cat >"$BIN/codesign" <<'STUB'
#!/usr/bin/env bash
case "$*" in *-dvv*) echo "TeamIdentifier=ABCDE12345" >&2 ;; esac
exit 0
STUB
cat >"$BIN/ditto" <<'STUB'
#!/usr/bin/env bash
cp -R "$1" "$2"
STUB
chmod +x "$BIN"/*

identities_both() {
  cat >"$T/identities" <<EOF
  1) $REVOKED "Apple Development: someone@example.invalid (SFCBLLNHVN)" (CSSMERR_TP_CERT_REVOKED)
  2) $VALID "iPhone Developer: Created via API (ABCDE12345)"
     2 valid identities found
EOF
}
run() {
  PATH="$BIN:$PATH" WBLOCK_TAGS_JSON="$T/tags.json" WBLOCK_APP_ROOT="$T/apps" \
    WBLOCK_STATE_DIR="$T/state" WBLOCK_SECURITY="$BIN/security" WBLOCK_XCODEBUILD="$BIN/xcodebuild" \
    TMPDIR="$T" bash "$SUT" --foreground 2>&1
}
run_bg() {
  PATH="$BIN:$PATH" WBLOCK_TAGS_JSON="$T/tags.json" WBLOCK_APP_ROOT="$T/apps" \
    WBLOCK_STATE_DIR="$T/state" WBLOCK_SECURITY="$BIN/security" WBLOCK_XCODEBUILD="$BIN/xcodebuild" \
    TMPDIR="$T" bash "$SUT" 2>&1
}
# Wait (at most 20 s) for the detached build the last run_bg started: the
# build lock names it (run_bg returns only once it does, or the build is gone).
wait_bg() {
  local p n=0
  p="$(readlink "$T/state/build.lock" 2>/dev/null)" || return 0
  while [ -n "$p" ] && kill -0 "$p" 2>/dev/null && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
}
builds() { [ -f "$T/builds" ] && wc -l <"$T/builds" | tr -d ' ' || echo 0; }

mkdir -p "$T/apps"; echo 27.0 >"$T/xcode"; identities_both

echo "== 1. a revoked identity listed first is skipped =="
touch "$T/build.fail"
out="$(run)"; rc=$?
is   "the failed build exits 1"              "$rc" "1"
is   "it built once"                          "$(builds)" "1"
is   "with the VALID identity"                "$(tail -1 "$T/builds")" "$VALID"

echo "== 2. one failure is retried; the SAME failure twice is not rebuilt =="
out="$(run)"; rc=$?
is   "a single failure may be transient: compiled again" "$(builds)" "2"
out="$(run)"; rc=$?
is   "still exits 1 (the failure is still reported)" "$rc" "1"
is   "after two in a row, no third compile"   "$(builds)" "2"
has  "and says why"                           "$out" "not rebuilding until one of them changes"
starts "the memo line starts with WARNING: (the summary keeps it)" "$out" "WARNING: wBlock 3.2.0 failed to build twice"
has  "and says how to retry now"              "$out" "to retry now: rm"

echo "== 3. a new Xcode retries it =="
echo 27.1 >"$T/xcode"
run >/dev/null; is "rebuilt after the Xcode update"          "$(builds)" "3"
run >/dev/null; is "... and once more (the count starts over)" "$(builds)" "4"
run >/dev/null; is "... then memoised again"                 "$(builds)" "4"

echo "== 3b. a memo lapses after a week =="
old_epoch=$(( $(date +%s) - 8 * 86400 ))
/usr/bin/sed -i '' "4s/.*/$old_epoch/" "$T/state/failed"
run >/dev/null; is "an eight-day-old memo is retried"        "$(builds)" "5"
run >/dev/null; is "... counted afresh (one failure retries)" "$(builds)" "6"
run >/dev/null; is "... and memoised again after two"        "$(builds)" "6"

echo "== 4. a new identity retries it, and success clears the memo =="
rm -f "$T/build.fail"
cat >"$T/identities" <<EOF
  1) 3333333333333333333333333333333333333333 "iPhone Developer: Another Mac (ABCDE12345)"
     1 valid identities found
EOF
out="$(run)"; rc=$?
is   "the build with the new identity succeeds" "$rc" "0"
is   "it compiled"                              "$(builds)" "7"
has  "the app is installed"                     "$out" "installed wBlock 3.2.0"
if [ ! -e "$T/state/failed" ]; then ok "the failure memo is gone"; else bad "the failure memo survived a success"; fi
out="$(run)"
has  "the next run is the cheap 'already current'" "$out" "already current"
is   "without compiling"                       "$(builds)" "7"

echo "== 5. a build stuck on a keychain dialog is stopped, and not memoised =="
rm -rf "${T:?}/state" "$T/apps/wBlock.app"; touch "$T/build.hang"
t0="$(date +%s)"
out="$(WBLOCK_BUILD_TIMEOUT=2 run)"; rc=$?
dt=$(( $(date +%s) - t0 ))
is   "it exits 1"                              "$rc" "1"
if [ "$dt" -lt 15 ]; then ok "stopped at the bound (${dt} s), not waited on"; else bad "took ${dt} s"; fi
has  "the keychain heads-up came first"        "$out" "macOS asks for keychain access"
has  "the WARNING names the dialog"            "$out" "most likely waiting on an unanswered keychain dialog"
if [ ! -e "$T/state/failed" ]; then ok "a timeout is not memoised as a failure"; else bad "a timeout was memoised"; fi
rm -f "$T/build.hang"

echo "== 6. a due build goes to the background; the caller does not wait =="
rm -rf "${T:?}/state" "$T/apps/wBlock.app"; touch "$T/build.slow"
n0="$(builds)"
t0="$(date +%s)"
out="$(run_bg)"; rc=$?
dt=$(( $(date +%s) - t0 ))
is   "it exits 0 at once"                      "$rc" "0"
if [ "$dt" -le 1 ]; then ok "through a pipe, in ${dt} s (the build takes 2)"; else bad "through a pipe: the caller waited ${dt} s"; fi
has  "it says where the build went"            "$out" "in the background"
has  "the keychain heads-up still comes first" "$out" "macOS asks for keychain access"
out="$(run_bg)"; rc=$?
is   "a second run while it builds exits 0"    "$rc" "0"
has  "and leaves it alone"                     "$out" "already building"
wait_bg
is   "only one build ran"                      "$(builds)" "$((n0 + 1))"
if [ -d "$T/apps/wBlock.app" ]; then ok "the background build installed the app"; else bad "no app after the background build"; fi
has  "and recorded its outcome, as the background build's" "$(cat "$T/state/last-result" 2>/dev/null)" " 0 3.2.0 $COMMIT background"
has  "its log is the build's, not a later run's" "$(cat "$T/state/background.log" 2>/dev/null)" "installed wBlock 3.2.0"
out="$(run_bg)"
has  "the next run reports the background install" "$out" "wBlock 3.2.0: installed by the background build at"
out="$(run_bg)"
has  "once: the run after it is 'already current'" "$out" "already current"

echo "== 6b. the background build has no controlling terminal =="
# It runs upstream's Xcode build phases while sudo's tty ticket from the
# switch's root block is still valid, so it must not keep the switch's
# terminal (review round 2, L3). `script` gives the caller a pty, and the
# caller stays until the build has looked: when it exits, its session loses
# the terminal and every process in it would read "??" anyway.
rm -rf "${T:?}/state" "$T/apps/wBlock.app"; rm -f "$T/build.tty" "$T/caller.tty"
( export PATH="$BIN:$PATH" WBLOCK_TAGS_JSON="$T/tags.json" WBLOCK_APP_ROOT="$T/apps" \
    WBLOCK_STATE_DIR="$T/state" WBLOCK_SECURITY="$BIN/security" WBLOCK_XCODEBUILD="$BIN/xcodebuild" TMPDIR="$T"
  script -q /dev/null bash -c 'ps -o tt= -p $$ >"$1"; bash "$2" >/dev/null 2>&1
    n=0; while [ ! -s "$3" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done' \
    _ "$T/caller.tty" "$SUT" "$T/build.tty" </dev/null >/dev/null 2>&1 )
wait_bg
caller_tty="$(tr -d ' ' <"$T/caller.tty" 2>/dev/null)"
case "$caller_tty" in ''|'??') bad "script gave the caller no terminal ('$caller_tty'), so this proves nothing" ;;
  *) ok "the caller has a terminal ($caller_tty)" ;; esac
is   "the background build has none"           "$(tr -d ' ' <"$T/build.tty" 2>/dev/null)" "??"
run_bg >/dev/null; run_bg >/dev/null

echo "== 7. a failed background build is reported by the next run, then retried =="
rm -rf "$T/apps/wBlock.app"; rm -f "$T/state/installed"; touch "$T/build.fail"
n0="$(builds)"
run_bg >/dev/null; wait_bg
has  "the failure is recorded"                 "$(cat "$T/state/last-result" 2>/dev/null)" " 1 3.2.0 $COMMIT"
out="$(run_bg)"; rc=$?
is   "the next run exits 1 (tools-update reports it)" "$rc" "1"
has  "with a WARNING naming the failed build"  "$out" "last background build of wBlock 3.2.0 failed"
wait_bg
is   "and it retried once"                     "$(builds)" "$((n0 + 2))"
out="$(run_bg)"; rc=$?
is   "two in a row: memoised, still exit 1"    "$rc" "1"
has  "with the memo's reason"                  "$out" "not rebuilding until one of them changes"
wait_bg
is   "and no third compile"                    "$(builds)" "$((n0 + 2))"

echo "== 8. a failed build is a pending item until a build works =="
pend() {
  rm -rf "$T/phome"; mkdir -p "$T/phome/.local/state/system-config/wblock-source"
  [ -f "$T/state/last-result" ] && cp "$T/state/last-result" "$T/phome/.local/state/system-config/wblock-source/"
  HOME="$T/phome" SC_PATHS_ENV="$T/no-such-paths.env" SC_SYSTEM_REPO="$T/no-repo" \
    PATH="/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin" bash "$W/scripts/pending-setup.sh" 2>&1
}
has  "pending names the failed build"          "$(pend)" "the last wBlock 3.2.0 source build failed or was stopped (exit 1"

echo "== 9. a build killed mid-install: staging swept, the moved-aside app restored =="
rm -rf "$T/apps/wBlock.app"
mkdir -p "$T/apps/.wBlock.app.4242/Contents" "$T/apps/.wBlock.previous.4241/Contents"
touch "$T/apps/.wBlock.previous.4241/Contents/old-build"
run >/dev/null   # still failing (memoised): the sweep runs before any of that
if [ -e "$T/apps/wBlock.app/Contents/old-build" ]; then ok "the moved-aside app is back in place"; else bad "the moved-aside app was not restored"; fi
is   "no staging copy is left"                 "$(find "$T/apps" -maxdepth 1 -name '.wBlock.*' | wc -l | tr -d ' ')" "0"

rm -f "$T/build.fail" "$T/build.slow" "$T/state/failed"
run >/dev/null
out="$(pend)"
case "$out" in *"wBlock 3.2.0 source build failed"*) bad "a working build still leaves the pending item" ;; *) ok "a working build clears the pending item" ;; esac

echo "== 9b. no signing identity: skipped (75), and a warning for the switch summary =="
rm -rf "${T:?}/state" "$T/apps/wBlock.app"; printf '     0 valid identities found\n' >"$T/identities"
out="$(run)"; rc=$?
is   "it exits 75"                             "$rc" "75"
has  "the warning names wBlock and the reason (2026-12-22)" "$out" "WARNING: wBlock source build: no Developer ID"
identities_both

echo "== 10. upstream's Rust engine is built first, with rustup, when the tree has one =="
# A second source archive whose tree carries the engine script. The stub
# engine records its slice selection and PATH, fails while engine.fail exists,
# and writes the xcframework's Info.plist; the engine tree's build-dmg.sh
# records whether the xcframework was there when it started.
ENG="$T/srcroot-engine"; mkdir -p "$ENG"; cp -R "$T/srcroot/wBlock-$COMMIT" "$ENG/"
mkdir -p "$ENG/wBlock-$COMMIT/Packages/wblock-engine/scripts"
cat >"$ENG/wBlock-$COMMIT/Packages/wblock-engine/scripts/build-xcframework.sh" <<STUB
#!/usr/bin/env bash
echo "slices=\${WBE_SLICES:-} path=\${PATH%%:*}" >>"$T/engine.calls"
[ -e "$T/engine.fail" ] && exit 1
root="\$(cd "\$(dirname "\$0")/.." && pwd)"
mkdir -p "\$root/build/WBE.xcframework" && touch "\$root/build/WBE.xcframework/Info.plist"
STUB
chmod +x "$ENG/wBlock-$COMMIT/Packages/wblock-engine/scripts/build-xcframework.sh"
dmg="$ENG/wBlock-$COMMIT/scripts/build-dmg.sh"
{ sed -n 1,2p "$dmg"
  cat <<STUB
if [ -f "\$(dirname "\$0")/../Packages/wblock-engine/build/WBE.xcframework/Info.plist" ]; then echo present; else echo absent; fi >>"$T/engine.seen"
STUB
  sed -n '3,$p' "$dmg"; } >"$dmg.new" && mv "$dmg.new" "$dmg" && chmod +x "$dmg"
tar -czf "$T/source-engine.tar.gz" -C "$ENG" "wBlock-$COMMIT"
cp "$T/source.tar.gz" "$T/source-plain.tar.gz"
cat >"$BIN/rustup" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$BIN/rustup"
engines() { [ -f "$T/engine.calls" ] && wc -l <"$T/engine.calls" | tr -d ' ' || echo 0; }
fresh() { rm -rf "${T:?}/state" "$T/apps/wBlock.app"; rm -f "$T/build.fail" "$T/build.slow" "$T/build.hang" "$T/engine.fail"; }

fresh; cp "$T/source-engine.tar.gz" "$T/source.tar.gz"; : >"$T/engine.seen"
n0="$(builds)"; e0="$(engines)"
out="$(WBLOCK_RUSTUP="$BIN/rustup" run)"; rc=$?
is   "with rustup the build succeeds"           "$rc" "0"
is   "the engine was built once"                "$(engines)" "$((e0 + 1))"
has  "for the macOS slice only"                 "$(tail -1 "$T/engine.calls")" "slices=macos"
has  "with rustup's own directory first on PATH" "$(tail -1 "$T/engine.calls")" "path=$BIN"
is   "then the app was built"                   "$(builds)" "$((n0 + 1))"
is   "after the engine, not before"             "$(cat "$T/engine.seen")" "present"
has  "the app is installed"                     "$out" "installed wBlock 3.2.0"

fresh; : >"$T/engine.seen"; n0="$(builds)"; e0="$(engines)"
out="$(WBLOCK_RUSTUP="" run)"; rc=$?
is   "no rustup: exit 1"                        "$rc" "1"
starts "one WARNING line names rustup"          "$out" "WARNING: wBlock 3.2.0 needs rustup"
has  "and the toggle that fixes it"             "$out" "sc.features.wblock"
case "$out" in *"| sh"*|*"sh.rustup.rs"*) bad "the WARNING tells the owner to pipe an installer into a shell";; *) ok "and no pipe-to-shell remedy";; esac
is   "no engine build was started"              "$(engines)" "$e0"
is   "and no app build either"                  "$(builds)" "$n0"
if [ ! -e "$T/state/failed" ]; then ok "a missing rustup is not memoised (installing it is the fix)"; else bad "a missing rustup was memoised"; fi

# The flake's own rustup (SC_RUSTUP in paths.env) is the last place looked, so
# this case needs a PATH and a HOME with no rustup of their own; a Mac whose
# owner installed one skips it.
mkdir -p "$T/flake-rustup" "$T/emptyhome"; mv "$BIN/rustup" "$T/flake-rustup/rustup"
printf "SC_RUSTUP='%s'\n" "$T/flake-rustup/rustup" >"$T/paths.env"
if PATH="$BIN:$PATH" command -v rustup >/dev/null 2>&1; then
  echo "  SKIP  a rustup is on this Mac's PATH: the paths.env fallback cannot be reached here"
else
  fresh; : >"$T/engine.seen"; e0="$(engines)"
  out="$(HOME="$T/emptyhome" SC_PATHS_ENV="$T/paths.env" run)"; rc=$?
  is   "the flake's rustup (paths.env) is used when the owner has none" "$rc" "0"
  is   "the engine was built with it"             "$(engines)" "$((e0 + 1))"
  has  "its directory first on PATH"              "$(tail -1 "$T/engine.calls")" "path=$T/flake-rustup"
  fresh; e0="$(engines)"
  out="$(HOME="$T/emptyhome" SC_PATHS_ENV="$T/no-such-paths.env" run)"; rc=$?
  is   "no paths.env and no rustup: exit 1"       "$rc" "1"
  starts "with the WARNING"                       "$out" "WARNING: wBlock 3.2.0 needs rustup"
  is   "and no engine build"                      "$(engines)" "$e0"
fi
mv "$T/flake-rustup/rustup" "$BIN/rustup"

fresh; touch "$T/engine.fail"; n0="$(builds)"; e0="$(engines)"
out="$(WBLOCK_RUSTUP="$BIN/rustup" run)"; rc=$?
is   "a failing engine build exits 1"           "$rc" "1"
is   "it ran"                                   "$(engines)" "$((e0 + 1))"
is   "the app build never started"              "$(builds)" "$n0"
has  "the engine failure is named"              "$out" "the Rust engine build failed"
is   "and memoised as a failure (count 1)"      "$(sed -n 3p "$T/state/failed" 2>/dev/null)" "1"
rm -f "$T/engine.fail"

fresh; cp "$T/source-plain.tar.gz" "$T/source.tar.gz"; n0="$(builds)"; e0="$(engines)"
out="$(WBLOCK_RUSTUP="" run)"; rc=$?
is   "a tree without the engine script builds as before, rustup or not" "$rc" "0"
is   "no engine build"                          "$(engines)" "$e0"
is   "the app built"                            "$(builds)" "$((n0 + 1))"
saysnt() { case "$2" in *"$3"*) bad "$1 ('$3' in: $2)" ;; *) ok "$1" ;; esac; }
saysnt "and it says nothing of rustup"          "$out" "rustup"
cp "$T/source-plain.tar.gz" "$T/source.tar.gz"
fresh; run >/dev/null

# The detach's perl one-liner, lifted from the real script (#207): setsid
# fails (EPERM) for a caller that is already a process group leader, and the
# command must then still start. Measured 2026-12-20: the perl macOS ships
# reports that failure as -1, not undef, so the `//` fallback never fires;
# that is harmless, since a failing caller already leads its own group, and
# what this pins is that the command runs for both callers: an ordinary one
# (a background job of this shell, never a leader) and a leader.
prog="$(sed -n "s#^.*/usr/bin/perl -e '\\(use POSIX.*\\)' .*#\\1#p" "$SUT" | head -n 1)"
case "$prog" in *"POSIX::setsid() // setpgrp(0, 0)"*) ok "lifted the detach one-liner from the script" ;;
  *) bad "could not lift the detach one-liner from the script (got '$prog')" ;; esac
probe='echo "ran $$ $(ps -o pgid= -p $$ | tr -d " ")"'
out="$(/usr/bin/perl -e "$prog" sh -c "$probe" 2>&1)"
set -- $out
is "an ordinary caller: the command runs, leading a group of its own" "$1 $2" "ran $3"
# A leader: the outer perl leads its group and execs into the one-liner, so
# the same pid reaches it as a group leader.
is "fixture: setsid alone fails for a group leader" \
  "$(/usr/bin/perl -MPOSIX -e 'setpgrp(0, 0); my $s = POSIX::setsid(); print defined($s) && $s != -1 ? "worked" : "failed"')" "failed"
out="$(/usr/bin/perl -e 'setpgrp(0, 0); exec { $ARGV[0] } @ARGV or exit 127' /usr/bin/perl -e "$prog" sh -c "$probe" 2>&1)"
set -- $out
is "a group leader: the fallback still runs the command" "$1 $2" "ran $3"

# --- mutant: the suite must catch a build that keeps the caller's pipe -------
if [ -z "${WBLOCK_NO_MUTANTS:-}" ]; then
  echo "== mutant: a detached build holding the caller's stdout must fail =="
  # Beside the real script, so its lib/ resolves the same way.
  M="$(dirname "$SUT")/.wblock-mutant.$$.sh"
  sed -e 's#--background-child </dev/null >/dev/null 2>&1 &#--background-child \&#' \
      -e 's#^  exec >"$BG_LOG" 2>&1$#  :#' "$SUT" >"$M"
  if cmp -s "$M" "$SUT"; then
    bad "the mutant could not be built (detach line not found)"
  elif WBLOCK_SUT="$M" WBLOCK_NO_MUTANTS=1 bash "${BASH_SOURCE[0]}" >"$T/mutant.out" 2>&1; then
    bad "the suite PASSED a mutant whose background build holds the pipe"
  elif grep -q 'FAIL  through a pipe' "$T/mutant.out"; then
    ok "the suite fails the mutant, at the pipe check"
  else
    bad "the suite failed the mutant, but not at the pipe check"
  fi
  rm -f "$M"
fi

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
