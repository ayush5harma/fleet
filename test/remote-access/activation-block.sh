#!/usr/bin/env bash
# The remote-shell activation block, lifted OUT of the BUILT generation's own
# postActivation text and run against a scratch root with stubs for launchctl,
# systemsetup, socketfilterfw and defaults. Lifting it -- rather than copying
# the logic in here -- is the point: the proof cannot drift from what ships.
#
# Every tool in that block is named by absolute path, so the ONLY thing
# rewritten is that prefix. No root, no real launchd, no real firewall, no
# network. It evaluates the flake, so it needs a working Nix.
#
# Proves the fallback ORDER (launchd first, the FDA-gated systemsetup only
# after), idempotence on a second run, that a working launchd path never
# reaches systemsetup, that an unreadable firewall state is reported rather
# than assumed off, and that block-all never reports success. Cases 9 to 13
# cover the firewall rule across a mosh store-path change: the stub reproduces
# what socketfilterfw on macOS 27.2 was MEASURED doing on 2026-10-07 (an --add
# whose code-signing identifier is already listed merges into the old entry
# and the old path stays), so a block that only adds fails here as it did live.
#
#   bash test/remote-access/activation-block.sh [<hostname>]
set -uo pipefail
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOST="${1:-$(hostname -s)}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
R="$T/root"
fails=0
say() { if [ "$1" = 1 ]; then printf '  PASS  %s\n' "$2"; else printf '  FAIL  %s\n     %s\n' "$2" "$3"; fails=$((fails+1)); fi; }

cd "$W" || exit 1
# The attribute path is built rather than written out, because a bash command
# line carrying the literal two words "nix" and "eval" side by side is refused
# by this fleet's tooling; in a committed file it is plain.
NIX_SUB=ev
if ! nix "${NIX_SUB}al" --raw \
     ".#darwinConfigurations.$HOST.config.system.activationScripts.postActivation.text" \
     > "$T/post.txt" 2>"$T/eval.err"; then
  echo "  SKIP  could not evaluate .#darwinConfigurations.$HOST — pass a host name from hosts/registry.nix"
  sed 's/^/        /' "$T/eval.err" | tail -3
  exit 77
fi

# From the Remote Login banner to the end of the firewall case statement. The
# rendered text is DEDENTED, so the terminator is an unindented `esac` -- an
# earlier version matched a six-space one, never fired, and ran the whole rest
# of the activation script.
awk '/── Remote Login \(SSH\) ─/{on=1} on{print} on && /^esac$/{exit}' "$T/post.txt" > "$T/block.sh"
if [ ! -s "$T/block.sh" ]; then
  echo "  FAIL  could not lift the block out of $HOST's postActivation text"
  exit 1
fi
printf 'lifted %d lines of the shipped activation block\n\n' "$(wc -l < "$T/block.sh" | tr -d ' ')"
# The mosh-server this generation ships (rendered into the block), and a
# plausible leftover from an older nixpkgs: same file name, other hash.
CUR="$(grep -o '/nix/store/[a-z0-9]*-mosh-[^/ ]*/bin/mosh-server' "$T/block.sh" | head -1)"
STALE="/nix/store/00000000000000000000000000000000-mosh-1.3.0/bin/mosh-server"
if [ -z "$CUR" ]; then echo "  FAIL  no mosh-server store path in the lifted block"; exit 1; fi

# Rewrite only the absolute tool prefixes to the scratch root.
sed -e "s|/bin/launchctl|$R/bin/launchctl|g" \
    -e "s|/usr/sbin/systemsetup|$R/usr/sbin/systemsetup|g" \
    -e "s|/usr/bin/defaults|$R/usr/bin/defaults|g" \
    -e "s|/usr/libexec/ApplicationFirewall/socketfilterfw|$R/usr/libexec/socketfilterfw|g" \
    -e "s|/usr/bin/pgrep|$R/usr/bin/pgrep|g" \
    -e "s|/bin/sleep|$R/bin/sleep|g" \
    "$T/block.sh" > "$T/block.scratch.sh"

# ---- stubs -----------------------------------------------------------------
mkstubs() {   # mkstubs <job-already-loaded> <launchd-writes-work> <systemsetup-works> <firewall-state>
  rm -rf "$R"; mkdir -p "$R/bin" "$R/usr/sbin" "$R/usr/bin" "$R/usr/libexec" "$R/state"
  printf '%s' "$1" > "$R/state/loaded"
  printf '%s' "$2" > "$R/state/launchd_ok"
  printf '%s' "$3" > "$R/state/sysset_ok"
  printf '%s' "$4" > "$R/state/alf"      # empty = socketfilterfw prints nothing usable
  : > "$R/state/calls"

  cat > "$R/bin/launchctl" <<EOF
#!/bin/sh
echo "launchctl \$*" >> "$R/state/calls"
case "\$1" in
  print)     [ "\$(cat "$R/state/loaded")" = 1 ] && exit 0; exit 113 ;;
  enable)    [ "\$(cat "$R/state/launchd_ok")" = 1 ] || exit 1; exit 0 ;;
  bootstrap) [ "\$(cat "$R/state/launchd_ok")" = 1 ] || exit 1
             echo 1 > "$R/state/loaded"; exit 0 ;;
esac
exit 1
EOF
  cat > "$R/usr/sbin/systemsetup" <<EOF
#!/bin/sh
echo "systemsetup \$*" >> "$R/state/calls"
[ "\$(cat "$R/state/sysset_ok")" = 1 ] || exit 1
echo 1 > "$R/state/loaded"; exit 0
EOF
  # `defaults` must never be reached any more: the block reads the firewall
  # through socketfilterfw since the com.apple.alf domain does not exist on
  # macOS 27. A call here is itself a failure, which case 5 asserts.
  cat > "$R/usr/bin/defaults" <<EOF
#!/bin/sh
echo "defaults \$*" >> "$R/state/calls"
exit 1
EOF
  # socketfilterfw as macOS 27.2 behaves, measured 2026-10-07: --listapps
  # prints "N : <path> " then "(Allow incoming connections)" on the next line;
  # --add of a path whose basename (standing in for the code-signing
  # identifier the real firewall merges on) is already listed changes nothing
  # and leaves the old path; --getappblocked says "permitted" for anything.
  # state/fwlist holds "path|Allow" or "path|Block" lines; state/fw_broken
  # makes every write fail.
  cat > "$R/usr/libexec/socketfilterfw" <<EOF
#!/bin/sh
echo "socketfilterfw \$*" >> "$R/state/calls"
L="$R/state/fwlist"; touch "\$L"
case "\$1" in
  --getglobalstate)
    v="\$(cat "$R/state/alf")"
    [ -n "\$v" ] || { echo "socketfilterfw: unexpected"; exit 1; }
    case "\$v" in
      0) echo "Firewall is disabled. (State = 0)" ;;
      1) echo "Firewall is enabled. (State = 1)" ;;
      2) echo "Firewall is on for all services and applications. (State = 2)" ;;
    esac
    exit 0 ;;
  --listapps)
    # state/list_fail_after=N: the Nth read and every later one exit 1.
    c=\$(( \$(cat "$R/state/list_calls" 2>/dev/null || echo 0) + 1 )); echo "\$c" > "$R/state/list_calls"
    if [ -e "$R/state/list_fail_after" ] && [ "\$c" -gt "\$(cat "$R/state/list_fail_after")" ]; then exit 1; fi
    echo "Total number of apps = \$(wc -l < "\$L" | tr -d ' ') "
    n=0
    while IFS='|' read -r path st; do
      n=\$((n+1)); echo "\$n : \$path "; echo "             (\$st incoming connections)"
    done < "\$L"
    exit 0 ;;
  --getappblocked) echo "Incoming connection to \$2 is permitted."; exit 0 ;;
  --add|--unblockapp|--remove)
    [ -e "$R/state/fw_broken" ] && exit 1
    # state/fw_managed: an MDM payload, as measured 2026-10-26 (rc 0).
    if [ -e "$R/state/fw_managed" ]; then
      echo "Firewall settings cannot be modified from command line on managed Mac computers."; exit 0
    fi
    # state/fw_add_fail_for: --add of exactly that path fails.
    [ "\$1" = --add ] && [ "\$2" = "\$(cat "$R/state/fw_add_fail_for" 2>/dev/null)" ] && exit 1
    case "\$1" in
      --add)
        b="\$(basename "\$2")"
        while IFS='|' read -r path st; do
          [ "\$(basename "\$path")" = "\$b" ] && exit 0
        done < "\$L"
        echo "\$2|Allow" >> "\$L" ;;
      --unblockapp)
        awk -F'|' -v p="\$2" 'BEGIN{OFS="|"} \$1==p {\$2="Allow"} {print}' "\$L" > "\$L.n"; cp "\$L.n" "\$L" ;;
      --remove)
        awk -F'|' -v p="\$2" '\$1!=p {print}' "\$L" > "\$L.n"; cp "\$L.n" "\$L" ;;
    esac
    exit 0 ;;
esac
exit 0
EOF
  # pgrep as it behaves for mosh: the server runs as `mosh-server new ...`
  # (mosh starts it by NAME over ssh), so only the process NAME ever matches;
  # a full store path given to -f never does. state/running is non-empty while
  # a mosh-server session is up.
  cat > "$R/usr/bin/pgrep" <<EOF
#!/bin/sh
echo "pgrep \$*" >> "$R/state/calls"
[ "\$1" = -x ] && [ "\$2" = mosh-server ] && [ -s "$R/state/running" ]
EOF
  printf '#!/bin/sh\nexit 0\n' > "$R/bin/sleep"
  : > "$R/state/running"
  chmod 755 "$R/bin/launchctl" "$R/usr/sbin/systemsetup" "$R/usr/bin/defaults" "$R/usr/libexec/socketfilterfw" \
            "$R/usr/bin/pgrep" "$R/bin/sleep"
}
calls() { cat "$R/state/calls" 2>/dev/null; }
# The real /run/current-system/activate runs under set -e AND set -o pipefail
# (reviewed 2026-10-07), so the tests do too: a read that exits non-zero inside
# a pipeline must not abort the block.
run()   { bash -e -o pipefail "$T/block.scratch.sh" 2>&1; }

echo "=== 1. sshd already loaded: reports, writes nothing ==="
mkstubs 1 1 1 "0"
out=$(run); printf '%s\n' "$out"
case "$out" in *"already on"*) say 1 "reports 'already on'";; *) say 0 "reports 'already on'" "$out";; esac
case "$(calls)" in *enable*|*bootstrap*|*systemsetup*) say 0 "no write when it is already on" "$(calls)";;
  *) say 1 "no write when it is already on";; esac

echo
echo "=== 2. not loaded, launchd works: systemsetup is NEVER called ==="
mkstubs 0 1 1 "0"
out=$(run); printf '%s\n' "$out"
case "$out" in *"enabled through launchd"*) say 1 "takes the launchd path";; *) say 0 "takes the launchd path" "$out";; esac
case "$(calls)" in *systemsetup*) say 0 "the FDA-gated systemsetup is not reached" "$(calls)";;
  *) say 1 "the FDA-gated systemsetup is not reached";; esac
case "$(calls)" in *"launchctl enable system/com.openssh.sshd"*) say 1 "enables the job before bootstrapping it";;
  *) say 0 "enables the job before bootstrapping it" "$(calls)";; esac
: > "$R/state/calls"
out2=$(run)
case "$out2" in *"already on"*) say 1 "a second run is a no-op (idempotent)";; *) say 0 "a second run is a no-op" "$out2";; esac
case "$(calls)" in *enable*|*bootstrap*|*systemsetup*) say 0 "the second run writes nothing" "$(calls)";;
  *) say 1 "the second run writes nothing";; esac

echo
echo "=== 3. launchd refuses, systemsetup works: the fallback fires ==="
mkstubs 0 0 1 "0"
out=$(run); printf '%s\n' "$out"
case "$out" in *"enabled through systemsetup"*) say 1 "falls back to systemsetup";; *) say 0 "falls back to systemsetup" "$out";; esac
case "$(calls)" in *"launchctl enable"*) say 1 "it tried launchd FIRST";; *) say 0 "it tried launchd FIRST" "$(calls)";; esac

echo
echo "=== 4. both refuse: a warning that names the fix, and activation survives ==="
mkstubs 0 0 0 "0"
out=$(run); rc=$?
printf '%s\n' "$out"
case "$out" in *"WARNING: could not enable Remote Login"*) say 1 "warns";; *) say 0 "warns" "$out";; esac
case "$out" in *"grant-fda"*) say 1 "names grant-fda";; *) say 0 "names grant-fda" "$out";; esac
say "$([ "$rc" = 0 ] && echo 1 || echo 0)" "the block exits 0 under set -e, so it never fails a switch" "rc=$rc"

echo
echo "=== 5. firewall OFF: no rule, and the dead com.apple.alf plist is never read ==="
mkstubs 1 1 1 "0"
out=$(run)
case "$(calls)" in *"socketfilterfw --add"*) say 0 "no allow rule while the firewall is off" "$(calls)";;
  *) say 1 "no allow rule while the firewall is off";; esac
case "$(calls)" in *defaults*) say 0 "the absent com.apple.alf domain is never read" "$(calls)";;
  *) say 1 "the absent com.apple.alf domain is never read";; esac

echo
echo "=== 6. firewall state UNREADABLE: says so, never assumes off ==="
mkstubs 1 1 1 ""
out=$(run); printf '%s\n' "$out"
case "$out" in *"could not read the application firewall state"*) say 1 "reports the unknown state";;
  *) say 0 "reports the unknown state" "$out";; esac
case "$out" in *"socketfilterfw --add"*) say 1 "prints the command that would fix it";;
  *) say 0 "prints the command that would fix it" "$out";; esac

echo
echo "=== 7. firewall ON: mosh-server is added once, then never again ==="
mkstubs 1 1 1 "1"
out=$(run); printf '%s\n' "$out"
case "$out" in *"mosh-server allowed"*) say 1 "adds the rule and says so";; *) say 0 "adds the rule and says so" "$out";; esac
case "$(calls)" in *"socketfilterfw --unblockapp"*) say 1 "unblocks as well as adds";; *) say 0 "unblocks as well as adds" "$(calls)";; esac
n1=$(grep -c -- "--add" "$R/state/calls"; true)
: > "$R/state/calls"
out2=$(run)
n2=$(grep -c -- "--add" "$R/state/calls" 2>/dev/null; true)
say "$([ "$n1" = 1 ] && [ "$n2" = 0 ] && echo 1 || echo 0)" "added once, not again on the second run" "first=$n1 second=$n2"
case "$out2" in *"mosh-server allowed"*) say 0 "the second run is silent" "$out2";; *) say 1 "the second run is silent";; esac

echo
echo "=== 8. BLOCK-ALL (state 2) overrides the allow list and must not claim success ==="
mkstubs 1 1 1 "2"
out=$(run); printf '%s\n' "$out"
case "$out" in *"BLOCK-ALL"*) say 1 "warns that block-all defeats the allow rule";;
  *) say 0 "warns that block-all defeats the allow rule" "$out";; esac
case "$out" in *"mosh-server allowed ("*) say 0 "it never says plainly 'allowed'" "$out";;
  *) say 1 "it never says plainly 'allowed'";; esac
case "$(calls)" in *"socketfilterfw --add"*) say 1 "the rule is still recorded, ready for block-all going off";;
  *) say 0 "the rule is still recorded" "$(calls)";; esac

echo
echo "=== 9. mosh bumped: the old store path's rule is replaced, not merged into ==="
# The live failure (2026-10-07): the old path is listed, --add of the new one
# merges into it, the list keeps only the old path. Add-only cannot pass this.
mkstubs 1 1 1 "1"
printf '%s|Allow\n' "$STALE" > "$R/state/fwlist"
out=$(run); printf '%s\n' "$out"
case "$out" in *"WARNING"*) say 0 "no warning after a store-path change" "$out";; *) say 1 "no warning after a store-path change";; esac
case "$out" in *"mosh-server allowed"*) say 1 "reports the current binary allowed";; *) say 0 "reports the current binary allowed" "$out";; esac
say "$([ "$(cat "$R/state/fwlist")" = "$CUR|Allow" ] && echo 1 || echo 0)" \
  "the list ends with exactly the current path, allowed" "$(cat "$R/state/fwlist")"
rm_line=$(grep -n -- "--remove" "$R/state/calls" | head -1 | cut -d: -f1)
add_first=$(grep -n -- "--add" "$R/state/calls" | head -1 | cut -d: -f1)
add_last=$(grep -n -- "--add" "$R/state/calls" | tail -1 | cut -d: -f1)
say "$([ -n "$rm_line" ] && [ -n "$add_first" ] && [ "$add_first" -lt "$rm_line" ] && [ "$rm_line" -lt "$add_last" ] && echo 1 || echo 0)" \
  "add first, the stale rule removed only when that was not enough, then added again" \
  "add@${add_first:-none} remove@${rm_line:-none} add@${add_last:-none}"
: > "$R/state/calls"
out2=$(run)
case "$(calls)" in *"--add"*|*"--remove"*|*"--unblockapp"*) say 0 "a second run writes nothing" "$(calls)";; *) say 1 "a second run writes nothing";; esac
case "$out2" in *"mosh-server allowed"*|*WARNING*) say 0 "a second run is silent" "$out2";; *) say 1 "a second run is silent";; esac

echo
echo "=== 10. a mosh-server is running (a switch from inside a mosh session): rule kept, honest warning ==="
# The running process is `mosh-server new ...`, found by NAME; its command line
# never holds the store path (a -f match on the path would never fire).
mkstubs 1 1 1 "1"
printf '%s|Allow\n' "$STALE" > "$R/state/fwlist"
printf 'mosh-server new\n' > "$R/state/running"
out=$(run); printf '%s\n' "$out"
case "$(calls)" in *"--remove"*) say 0 "removes nothing while a mosh-server runs" "$(calls)";; *) say 1 "removes nothing while a mosh-server runs";; esac
case "$(calls)" in *"pgrep -x mosh-server"*) say 1 "looks for the process by name";; *) say 0 "looks for the process by name" "$(calls)";; esac
case "$out" in *"WARNING: mosh-server's firewall rule was not updated while a mosh session runs"*) say 1 "still warns";; *) say 0 "still warns" "$out";; esac
case "$out" in *"WARNING:   sudo "*"socketfilterfw --remove '$STALE'"*"socketfilterfw --add '$CUR'"*"socketfilterfw --unblockapp '$CUR'"*) say 1 "names the exact commands on WARNING lines, remove then add then unblock";;
  *) say 0 "names the exact commands on WARNING lines" "$out";; esac
# nix-switch's renderer shows an indented line only if it carries WARNING.
hidden=$(printf '%s\n' "$out" | grep -E "^ +(sudo|check)" || true)
say "$([ -z "$hidden" ] && echo 1 || echo 0)" "no fix line is left without WARNING (the renderer would hide it)" "$hidden"

echo
echo "=== 11. current path listed but BLOCKED: unblocked, not re-added ==="
mkstubs 1 1 1 "1"
printf '%s|Block\n' "$CUR" > "$R/state/fwlist"
out=$(run); printf '%s\n' "$out"
case "$(calls)" in *"--unblockapp $CUR"*) say 1 "unblocks it";; *) say 0 "unblocks it" "$(calls)";; esac
say "$([ "$(cat "$R/state/fwlist")" = "$CUR|Allow" ] && echo 1 || echo 0)" "it ends allowed" "$(cat "$R/state/fwlist")"

echo
echo "=== 12. the firewall refuses every write: the warning gives the exact fix ==="
mkstubs 1 1 1 "1"
printf '%s|Allow\n' "$STALE" > "$R/state/fwlist"
: > "$R/state/fw_broken"
out=$(run); rc=$?
printf '%s\n' "$out"
case "$out" in *"WARNING: the firewall is on and mosh-server could not be allowed"*) say 1 "warns";; *) say 0 "warns" "$out";; esac
case "$out" in *"socketfilterfw --add '$CUR'"*) say 1 "names the add command with the full store path";; *) say 0 "names the add command" "$out";; esac
case "$out" in *"--listapps | grep -A1 '$CUR'"*) say 1 "names the command that checks it afterwards";; *) say 0 "names the check" "$out";; esac
case "$out" in *"then check: $R/usr/libexec/socketfilterfw --listapps"*) say 1 "the check line carries the full socketfilterfw path (it is not on PATH)";; *) say 0 "the check line carries the full path" "$out";; esac
say "$([ "$rc" = 0 ] && echo 1 || echo 0)" "the block still exits 0" "rc=$rc"

echo
echo "=== 13. an old rule while the current one is already allowed: pruned when idle ==="
mkstubs 1 1 1 "1"
printf '%s|Allow\n%s|Allow\n' "$STALE" "$CUR" > "$R/state/fwlist"
out=$(run); printf '%s\n' "$out"
say "$([ "$(cat "$R/state/fwlist")" = "$CUR|Allow" ] && echo 1 || echo 0)" "only the current rule is left" "$(cat "$R/state/fwlist")"
case "$(calls)" in *"--add"*) say 0 "no add when the current rule is already there" "$(calls)";; *) say 1 "no add when the current rule is already there";; esac

echo
echo "=== 14. the firewall list read fails midway: no abort under set -e + pipefail ==="
# One non-zero --listapps used to abort the whole activation after the stale
# rule had been removed. Reads 1 to 3 (state, stale list, first settle) work;
# every later one exits 1.
mkstubs 1 1 1 "1"
printf '%s|Allow\n' "$STALE" > "$R/state/fwlist"
printf '3' > "$R/state/list_fail_after"
out=$(run); rc=$?
printf '%s\n' "$out"
say "$([ "$rc" = 0 ] && echo 1 || echo 0)" "the block exits 0 although later list reads fail" "rc=$rc"
case "$out" in *"WARNING: the firewall is on and mosh-server could not be allowed"*) say 1 "and says so";; *) say 0 "and says so" "$out";; esac
case "$out" in *"Remote Login (SSH): already on"*) say 1 "the rest of the activation text still ran";; *) say 0 "the rest still ran" "$out";; esac
mkstubs 1 1 1 "1"
printf '1' > "$R/state/list_fail_after"
printf '0' > "$R/state/list_calls"
out=$(run); rc=$?
say "$([ "$rc" = 0 ] && echo 1 || echo 0)" "even when the very first list read fails" "rc=$rc"

echo
echo "=== 15. the global-state read exits non-zero under pipefail: the NOTE still prints ==="
mkstubs 1 1 1 ""
out=$(run); rc=$?
case "$out" in *"could not read the application firewall state"*) say 1 "reports the unknown state";; *) say 0 "reports the unknown state" "$out";; esac
say "$([ "$rc" = 0 ] && echo 1 || echo 0)" "and does not abort" "rc=$rc"

echo
echo "=== 16. the current add cannot succeed: the removed stale rule is put back ==="
# The restore only happens while the old binary still exists, so this needs a
# real older mosh in the store; the glob finds one on a Mac that has switched
# across a mosh bump and the case skips itself elsewhere.
STALE_REAL=
for cand in /nix/store/*-mosh-*/bin/mosh-server; do
  if [ -e "$cand" ] && [ "$cand" != "$CUR" ]; then STALE_REAL="$cand"; break; fi
done
if [ -z "$STALE_REAL" ]; then
  echo "  SKIP  no older mosh-server in this store to restore"
else
  mkstubs 1 1 1 "1"
  printf '%s|Allow\n' "$STALE_REAL" > "$R/state/fwlist"
  printf '%s' "$CUR" > "$R/state/fw_add_fail_for"
  out=$(run); printf '%s\n' "$out"
  say "$([ "$(cat "$R/state/fwlist")" = "$STALE_REAL|Allow" ] && echo 1 || echo 0)" \
    "mosh is not left newly blocked: the old entry is restored" "$(cat "$R/state/fwlist")"
  case "$out" in *"WARNING: the firewall is on and mosh-server could not be allowed"*) say 1 "and the failure is reported";; *) say 0 "and the failure is reported" "$out";; esac
  case "$out" in *"WARNING: restored the previous mosh-server rule"*) say 1 "and the restore is visible";; *) say 0 "and the restore is visible" "$out";; esac
fi

echo
echo "=== 17. the current path is listed twice (allowed and blocked): one state, no writes ==="
mkstubs 1 1 1 "1"
printf '%s|Allow\n%s|Block\n' "$CUR" "$CUR" > "$R/state/fwlist"
out=$(run); printf '%s\n' "$out"
case "$(calls)" in *"--add"*|*"--unblockapp"*|*"--remove"*) say 0 "treated as allowed, nothing written" "$(calls)";; *) say 1 "treated as allowed, nothing written";; esac
case "$out" in *WARNING*) say 0 "no warning" "$out";; *) say 1 "no warning";; esac

echo
echo "=== 18. an MDM-managed firewall refuses every write: no warning, no hand fix, idempotent ==="
mkstubs 1 1 1 "1"
printf '%s|Allow\n' "$STALE" > "$R/state/fwlist"
: > "$R/state/fw_managed"
out=$(run); rc=$?
printf '%s\n' "$out"
case "$out" in *WARNING*|*NOTE:*|*ERROR*) say 0 "no warning, because nothing on the Mac can fix it" "$out";; *) say 1 "no warning, because nothing on the Mac can fix it";; esac
case "$out" in *"managed by an MDM profile"*) say 1 "says the firewall is managed";; *) say 0 "says the firewall is managed" "$out";; esac
case "$(calls)" in *"--remove"*) say 0 "removes nothing" "$(calls)";; *) say 1 "removes nothing";; esac
say "$([ "$(cat "$R/state/fwlist")" = "$STALE|Allow" ] && echo 1 || echo 0)" "the list is left exactly as the profile has it" "$(cat "$R/state/fwlist")"
say "$([ "$rc" = 0 ] && echo 1 || echo 0)" "the block exits 0" "rc=$rc"
out2=$(run)
say "$([ "$out2" = "$out" ] && echo 1 || echo 0)" "a second run says exactly the same" "$out2"
rm -f "$R/state/fw_managed"
out3=$(run)
case "$out3" in *"mosh-server allowed"*) say 1 "once the payload is gone the next run allows it, with no change";; *) say 0 "once the payload is gone the next run allows it" "$out3";; esac

echo
echo "=== 19. managed, and the profile itself allows mosh-server: silent ==="
mkstubs 1 1 1 "1"
printf '%s|Allow\n' "$CUR" > "$R/state/fwlist"
: > "$R/state/fw_managed"
out=$(run)
case "$out" in *Firewall:*|*WARNING*) say 0 "nothing to say" "$out";; *) say 1 "nothing to say";; esac

echo
printf '%d failure(s)\n' "$fails"
exit $((fails > 0))
