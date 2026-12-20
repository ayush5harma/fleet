#!/usr/bin/env bash
# nix-switch's root pre-fetch of the fleet cache (the block headed "Fleet
# cache, on a Mac's first switch"), run with a stub `sudo` and a stub `nix`.
# The block is cut out of the real script and run in a harness: the script
# prepends the real nix to PATH, so a stub could not be put in front of it by
# running the whole switch, and a Mac that has switched has /run/current-system,
# which skips the block. Nothing here reaches root, the network or a store.
#
# What it proves: root never evaluates the checkout (it is handed an
# already-evaluated derivation and runs from /), it cannot leave a lock file
# behind, and the outcome the block prints is the real one.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS="$W/scripts/nix-switch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

mkdir -p "$T/bin" "$T/repo"
# The block, from its heading to the line after it. The absent-generation test
# is pointed at a path that does not exist, the one seam this needs.
# Root's nix is named by its full path in the block (never looked up on the
# user's PATH); that path is pointed at a stand-in of its own, so the checks
# can tell which nix root was handed.
awk '/^# ── Fleet cache, on a Mac/ { on = 1 } /^# The closure.s path is taken from the build.s own stdout/ { on = 0 } on' "$NS" \
  | sed -e "s#/run/current-system#$T/no-generation#" -e "s#/nix/var/nix/profiles/default/bin/nix#$T/rootbin/nix#g" > "$T/block.sh"
grep -q "$T/rootbin/nix" "$T/block.sh" && ok "the block names root's nix by a full path" \
  || bad "the block no longer names root's nix by its full path"
[ -s "$T/block.sh" ] && grep -q 'no-generation' "$T/block.sh" && ok "the block was found in nix-switch.sh" \
  || { bad "the block was not found in nix-switch.sh"; echo "prefetch: $PASS passed, $FAIL failed"; exit 1; }

cat > "$T/bin/nix" <<'STUB'
#!/usr/bin/env bash
printf 'nix cwd=%s args=%s\n' "$PWD" "$*" >> "$CALLS"
case "$1" in
  eval)
    case "$*" in
      *drvPath*) [ "${STUB_DRV_RC:-0}" -eq 0 ] || { echo "error: eval failed" >&2; exit 1; }
                 printf '%s' "${STUB_DRV:-/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-system.drv}" ;;
      *)         printf 'https://cache.example.test\nexample.test-1:AAAA' ;;
    esac ;;
  build) exit "${STUB_BUILD_RC:-0}" ;;
esac
STUB
cat > "$T/bin/sudo" <<'STUB'
#!/usr/bin/env bash
printf 'sudo cwd=%s args=%s\n' "$PWD" "$*" >> "$CALLS"
[ "$1 $2" = "-n true" ] && exit 0
while [ "${1:-}" = -n ] || [ "${1:-}" = -H ]; do shift; done
exec "$@"
STUB
chmod +x "$T/bin/nix" "$T/bin/sudo"
mkdir -p "$T/rootbin"
{ printf '#!/usr/bin/env bash\nprintf '"'"'rootnix '"'"' >> "$CALLS"\n'; printf 'exec %q "$@"\n' "$T/bin/nix"; } > "$T/rootbin/nix"
chmod +x "$T/rootbin/nix"

run_block() {   # run_block <build rc> <drvPath eval rc>
  : > "$T/calls"; : > "$T/log"
  (
    export CALLS="$T/calls" STUB_BUILD_RC="$1" STUB_DRV_RC="$2" STUB_DRV="${STUB_DRV:-}" PATH="$T/bin:$PATH"
    set -uo pipefail
    # shellcheck disable=SC2034  # read by the sourced block
    REPO="$T/repo" HOST=testhost DRYRUN=0 SUDO="$T/bin/sudo" LOG="$T/log" Y="" R="" D=""
    out() { printf '%s\n' "$1"; }
    done_line() { printf '  %s\n' "$1"; }
    elapsed() { printf '0s'; }
    # shellcheck disable=SC1091
    . "$T/block.sh"
    echo "after-block"
  ) 2>&1
}

echo "================ 1. the pre-fetch succeeds ================"
out="$(run_block 0 0)"; calls="$(cat "$T/calls")"
says   "the user evaluated the derivation"        "$calls" "nix cwd=$T/repo args=eval --raw .#darwinConfigurations.testhost.system.drvPath"
says   "root realised that derivation's outputs"  "$calls" "build --no-link --max-jobs 0 --keep-going"
says   "named by store path, outputs selected"    "$calls" "-system.drv^*"
saysnt "root was never given a flake reference"   "$(grep '^sudo' "$T/calls")" ".#"
saysnt "root did not run inside the checkout"     "$(grep '^nix cwd=.* args=build' "$T/calls")" "cwd=$T/repo"
says   "the substituters reach root's build"      "$calls" "extra-substituters https://cache.example.test"
says   "it reports done"                          "$out" "substitution as root done"
says   "root was handed the nix named in the block" "$(grep '^sudo' "$T/calls")" "args=-n -H $T/rootbin/nix build"
saysnt "and not the one first on the user's PATH"  "$(grep '^sudo' "$T/calls")" "args=-n -H $T/bin/nix"
says   "and the switch goes on"                   "$out" "after-block"
[ ! -e "$T/repo/flake.lock" ] && ok "no flake.lock was written into the checkout" || bad "a flake.lock appeared in the checkout"

echo "================ 2. the root build fails: said so, not 'done' ================"
out="$(run_block 1 0)"
saysnt "it does not claim success"                "$out" "substitution as root done"
says   "it says the pre-fetch did not finish"     "$out" "did not finish"
says   "it points at the log"                     "$out" "$T/log"
says   "and the switch goes on"                   "$out" "after-block"

echo "================ 3. the evaluation fails: root is never called to build ================"
out="$(run_block 0 1)"
saysnt "no root build was attempted"              "$(cat "$T/calls")" "nix build"
saysnt "it does not claim success"                "$out" "substitution as root done"
says   "it says the evaluation failed"            "$out" "could not evaluate"
says   "and the switch goes on"                   "$out" "after-block"

echo "================ 4. no nix where root's is expected: root runs nothing ================"
mv "$T/rootbin/nix" "$T/rootbin/nix.away"
out="$(run_block 0 0)"
saysnt "root was not handed the PATH's nix instead" "$(grep '^sudo' "$T/calls")" "nix build"
says   "it says why"                              "$out" "for root to run"
saysnt "it does not claim success"                "$out" "substitution as root done"
says   "and the switch goes on"                   "$out" "after-block"
mv "$T/rootbin/nix.away" "$T/rootbin/nix"

echo "================ 5. the evaluation prints something that is no store derivation ================"
for bad in "/tmp/evil.drv" "/nix/store/../tmp/evil.drv" "/nix/store/aaaa-system.drv --option x y" "/nix/store/aaaa-system"; do
  out="$(STUB_DRV="$bad" run_block 0 0)"
  saysnt "[$bad] root is not called to build"     "$(grep '^sudo' "$T/calls")" "nix build"
  says   "[$bad] it says so"                      "$out" "did not print a store derivation"
  says   "[$bad] and the switch goes on"          "$out" "after-block"
done

echo
echo "prefetch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
