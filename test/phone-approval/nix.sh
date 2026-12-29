#!/usr/bin/env bash
# What sc.features.phoneApproval makes a switch write, by evaluating the real
# flake (nothing is switched; the one small package of root's approver commands
# is built): the PAM line and its place, the state
# directory and its modes, paths.env, sshd's keepalive, and nothing at all
# where it is off. No shipped role turns it on. Needs nix and jq.
#
#   bash test/phone-approval/nix.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $(printf '%s' "$2" | tail -c 300))" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found '$3')" ;; *) ok "$1" ;; esac; }
if ! command -v nix >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  printf 'SKIP  nix or jq is not available here\n0 passed, 0 failed\n'; exit 77
fi
T="$(mktemp -d)"
MOUNTS=()
cleanup() {
  local m
  for m in ${MOUNTS[@]+"${MOUNTS[@]}"}; do /usr/bin/hdiutil detach -quiet -force "$m" 2>/dev/null; done
  rm -rf -x "$T"
}
trap cleanup EXIT
# shellcheck source=test/lib/hosts.sh
. "$W/test/lib/hosts.sh" || { printf 'SKIP  the host registry cannot be read here\n0 passed, 0 failed\n'; exit 77; }
if ! FLAKE="git+file://$W" HOST="$REG_ANY" nix eval --impure --json --file "$W/test/phone-approval/nix.nix" >"$T/v.json" 2>"$T/err"; then
  printf '  FAIL  evaluation: %s\n0 passed, 1 failed\n' "$(grep -E 'error' "$T/err" | tail -3)"; exit 1
fi
v() { jq -r "$1" "$T/v.json"; }
modules() { v ".$1.sudoLocal" | awk 'NF { n = $3; sub(/.*\//, "", n); printf "%s:%s ", $2, n }'; }

echo "================ sudo's stack"
is "off: as it was" "$(modules off)" "optional:pam_reattach.so sufficient:pam_watchid_local.so sufficient:pam_tid.so "
is "on: after reattach, before the Watch and Touch ID" "$(modules on)" \
  "optional:pam_reattach.so sufficient:pam_fleet_approve.so sufficient:pam_watchid_local.so sufficient:pam_tid.so "
is "on without the Watch" "$(modules noWatch)" "optional:pam_reattach.so sufficient:pam_fleet_approve.so sufficient:pam_tid.so "
has "its timeout and the name the phone paired with" "$(v .on.sudoLocal)" "pam_fleet_approve.so timeout=90 host=$REG_ANY"
has "a module path in the store, which the activation guard load-tests" "$(v .on.sudoLocal)" "/nix/store/"

echo "================ the switch script passes the lint its build runs"
# nix-darwin lints the whole script when a system is built, which nothing here
# does: with the feature on, a loop over one name failed there (2026-12-28).
if command -v shellcheck >/dev/null 2>&1; then
  for variant in on off noTouch; do
    { echo 'systemConfig=/run/current-system'; v ".$variant.activation"; } >"$T/activation-$variant.sh"
    if shellcheck -s bash -S warning "$T/activation-$variant.sh" >"$T/lint" 2>&1; then ok "$variant"; else bad "$variant: $(grep -m 2 'SC[0-9]' "$T/lint")"; fi
  done
else
  printf '  SKIP  shellcheck is not available here\n'
fi

echo "================ root's copy of the approver commands"
is "in the system profile only where it is on" "$(v '"\(.on.approver) \(.off.approver) \(.noTouch.approver)"')" "true false false"
if ! pkg="$(nix build --no-link --print-out-paths "git+file://$W#darwinConfigurations.$REG_ANY.pkgs.fleet-approver" 2>"$T/err")"; then
  bad "the package builds: $(tail -3 "$T/err")"
else
  is "its first line reads no environment" "$(head -n 1 "$pkg/bin/fleet-approver")" "#!/bin/bash -p"
  OUT="$("$pkg/bin/fleet-approver" add phone 2>&1 </dev/null)"; RC=$?
  is "add without sudo is refused" "$RC" "1"
  has "  with the command" "$OUT" "/usr/bin/sudo /run/current-system/sw/bin/fleet-approver add phone"
  OUT="$("$pkg/bin/fleet-approver" sessions 2>&1)"; RC=$?
  is "approver commands alone" "$RC" "2"
  # The store is what the ownership check must accept, with the real stat.
  printf '#!/bin/sh\necho 0\n' >"$T/id0"; chmod +x "$T/id0"; mkdir -p "$T/state/approvers"; : >"$T/paths.env"
  OUT="$(ID_BIN="$T/id0" PHONE_APPROVE_ROOT="$T/state" SC_PATHS_ENV="$T/paths.env" \
    /bin/bash "$pkg/libexec/fleet-approver/remote-access.sh" approver list 2>&1)"; RC=$?
  is "as root it runs from the store" "$RC" "0"
  has "  and lists" "$OUT" "No approver is enrolled"
fi

echo "================ Claude Code's hook for what a sudo is for"
is "installed only where it is on" "$(v '"\(.on.hookInstalled) \(.off.hookInstalled)"')" "true false"
# The settings merge's own words for it, run on the floor.
added() { v ".$1.claude" | sed -n 's/.*{ hooks: { SessionEnd: \$sessionEnd } }\(.*\) | \.permissions\.allow = .*/\1/p'; }
is "off: the merge is as it was" "$(added off)" ""
jq "del(._comment) | .$(added on | sed 's/^ | \.//')" "$W/claude-settings.base.json" >"$T/merged.json" 2>"$T/err"
is "on: before and after each Bash call, a failed one too" \
  "$(jq -r '[.hooks | to_entries[] | select(any(.value[].hooks[]; .command | test("claude-sudo-why"))) | .key] | sort | join(",")' "$T/merged.json")" \
  "PostToolUse,PostToolUseFailure,PreToolUse"
is "  on Bash alone" "$(jq -r '[.hooks[][] | select(any(.hooks[]; .command | test("claude-sudo-why"))) | .matcher] | unique | join(",")' "$T/merged.json")" "Bash"
# A PreToolUse hook that exits 2 refuses the call: the command as merged, run
# with a PERL5OPT that perl dies on, and with the script gone.
cmd="$(jq -r '.hooks.PreToolUse[].hooks[].command | select(test("claude-sudo-why"))' "$T/merged.json")"
mkdir -p "$T/home/.local/bin"
cp "$W/scripts/claude-sudo-why.pl" "$T/home/.local/bin/claude-sudo-why"; chmod 755 "$T/home/.local/bin/claude-sudo-why"
ran() {
  printf '%s' '{"hook_event_name":"PreToolUse","session_id":"s","tool_use_id":"u","tool_name":"Bash","tool_input":{"command":"sudo true","description":"d"}}' \
    | env -i PATH=/usr/bin:/bin HOME="$T/home" PERL5OPT=-Mno_such_module PERL5LIB="$T" /bin/sh -c "$cmd" >/dev/null 2>&1
}
ran; is "a bad PERL5OPT fails no call" "$?" "0"
is "  and the hook still did its work" "$(jq -r .why "$T/home/.cache/fleet/sudo-why/u" 2>/dev/null)" "d"
rm "$T/home/.local/bin/claude-sudo-why"
ran; is "no script there: no failed call either" "$?" "0"
is "the floor empties the event it alone uses, so turning off removes it" \
  "$(jq -c '.hooks.PostToolUseFailure' "$W/claude-settings.base.json")" "[]"

echo "================ the state directory"
act="$(v .on.activation)"
has "modes: root and the keys" "$act" "chmod 0755 /var/db/fleet-approve /var/db/fleet-approve/approvers /var/db/fleet-approve/requests"
has "responses: written by all, listed by none" "$act" "chmod 1733 /var/db/fleet-approve/responses"
has "listeners: sticky" "$act" "chmod 1777 /var/db/fleet-approve/listeners"
has "root:wheel" "$act" "chown root:wheel /var/db/fleet-approve "
# What activation does, run for real with the two directories moved under the
# scratch tree and chown answered by true: nothing here is root.
S="$T/s"
section() {  # section <variant>
  v ".$1.activation" | sed -n '/── Phone approval of sudo/,/── end of phone approval ──/p' \
    | sed -e "s#/var/db/fleet-approve#$S/var#g" -e "s#/etc/sudoers\.d#$S/sudoers.d#g" -e 's#/usr/sbin/chown#true#g'
}
activate() { OUT="$(section "$1" | sed "${2:-s/^//}" | /bin/bash -eu 2>&1)"; RC=$?; }
RULE="$S/sudoers.d/zz-fleet-phone-approve"
rules() { grep -v '^#' "$RULE" 2>/dev/null; }

echo "================ one approval is one command"
activate on
is "on: activation runs" "$RC [$OUT]" "0 []"
is "  sudo is told to remember nothing" "$(rules)" "Defaults timestamp_timeout=0"
is "  in a file sudo will read" "$(/usr/bin/stat -f '%Lp' "$RULE") $(ls -A "$S/sudoers.d" | tr '\n' ' ')" "440 zz-fleet-phone-approve "
has "  checked by visudo before it takes that name" "$(section on)" "/usr/sbin/visudo -cqf"
activate remembers
is "sudoRemembers: the rule goes" "$RC $([ -e "$RULE" ] && echo there)" "0 "
rm -rf "$S"; activate on 's#/usr/sbin/visudo -cqf#false#'
is "a rule visudo refuses is not installed" "$RC $([ -e "$RULE" ] && echo there) $(ls -A "$S/sudoers.d" | wc -l | tr -d ' ')" "0  0"
is "  and the phone cannot be asked" "$([ -d "$S/var/listeners" ] && echo listeners)" ""
has "  said" "$OUT" "WARNING: visudo refused"

echo "================ turned off, and on again"
rm -rf "$S"; activate on
ssh-keygen -q -t ecdsa -b 256 -N '' -f "$T/k" && cp "$T/k.pub" "$S/var/approvers/my-phone.pub"
: >"$S/var/requests/left.req"; : >"$S/var/responses/left.rsp"; : >"$S/var/listeners/501.lock"
activate on
lacks "a switch with it on says nothing about keys" "$OUT" "can approve"
activate off
is "off: activation runs" "$RC [$OUT]" "0 []"
is "  only the enrolled keys stay" "$(ls -A "$S/var")" "approvers"
is "  the key is one of them" "$(ls -A "$S/var/approvers")" "my-phone.pub"
is "  and the rule is gone" "$([ -e "$RULE" ] && echo there)" ""
activate on
has "on again: each key that can approve is named" "$OUT" \
  "WARNING: phone approval is on again, and this key can approve sudo on this Mac: my-phone $(ssh-keygen -l -E sha256 -f "$T/k.pub" | awk '{print $2}')"
rm -rf "$S"; activate off
is "off where it never was: nothing made" "$RC $([ -e "$S" ] && echo made)" "0 "

echo "================ turning it off never stops a switch, or leaves the volume it is on"
rm -rf "$S"; activate on
activate off 's#/bin/rm -rfx#/usr/bin/stat -f %Lp#'
is "nobody else can put anything in them while they go" "$RC [$(printf '%s' "$OUT" | tr '\n' ' ')]" "0 [700 700 700]"
rm -rf "$S"; activate on
activate off 's#/bin/rm -rfx#false#'
is "a removal that fails does not fail activation" "$RC" "0"
has "  and is said" "$OUT" "WARNING: phone approval: could not remove $S/var/responses"
rm -rf "$S"; activate on
activate off 's#/usr/bin/stat -f %d#false#g'
is "which volume it is on cannot be seen: left" "$RC $([ -d "$S/var/responses" ] && echo there)" "0 there"
has "  and is said" "$OUT" "WARNING: phone approval: cannot tell"
# Any account can make a folder in responses/ and mount a disk image on it.
disk() {  # disk <mount point>: a scratch volume there, holding one file
  [ -f "$T/disk.dmg" ] || /usr/bin/hdiutil create -quiet -size 2m -fs HFS+ -volname scratch "$T/disk.dmg" >/dev/null 2>&1 || return 1
  /usr/bin/hdiutil attach -quiet -nobrowse -mountpoint "$1" "$T/disk.dmg" >/dev/null 2>&1 || return 1
  MOUNTS+=("$1")
}
unmount() { /usr/bin/hdiutil detach -quiet -force "$1" 2>/dev/null; }
rm -rf "$S"; activate on
mkdir "$S/var/responses/sub"
if disk "$S/var/responses/sub"; then
  echo keep >"$S/var/responses/sub/precious"
  activate off
  is "a volume mounted inside keeps its files" "$RC $(cat "$S/var/responses/sub/precious" 2>/dev/null)" "0 keep"
  has "  and is said" "$OUT" "WARNING: phone approval: could not remove $S/var/responses"
  is "  the rest still goes" "$([ -e "$S/var/requests" ] || [ -e "$S/var/listeners" ] && echo there)" ""
  unmount "$S/var/responses/sub"
  rm -rf "$S"; mkdir -p "$S/var/approvers" "$S/var/responses" "$S/sudoers.d"
  if disk "$S/var/responses"; then
    echo keep >"$S/var/responses/precious"
    activate off
    is "a directory that is a volume itself is left alone" "$RC $(cat "$S/var/responses/precious" 2>/dev/null)" "0 keep"
    has "  and is said" "$OUT" "WARNING: phone approval: $S/var/responses is a mount point"
    unmount "$S/var/responses"
  else
    bad "the second scratch volume did not mount"
  fi
else
  printf '  SKIP  no scratch volume can be mounted here\n'
fi

echo "================ paths.env and sshd"
has "paths.env says it is on" "$(v .on.paths)" "SC_PHONE_APPROVAL='1'"
lacks "off: no line" "$(v .off.paths)" "PHONE_APPROVAL"
lacks "  and not in the list of what is off either" "$(v .off.paths)" "phoneApproval"
has "a dead phone's session is closed" "$(v .on.sshd)" "ClientAliveInterval 15"
has "  after three unanswered" "$(v .on.sshd)" "ClientAliveCountMax 3"
lacks "off: sshd is not touched" "$(v .off.sshd)" "ClientAlive"

echo "================ what it needs"
is "nothing refused when on" "$(v '.on.refused | length')" "0"
has "without sudoTouchId" "$(v '.noTouch.refused | join(" ")')" "sc.features.sudoTouchId, which it needs"
has "without remoteShell" "$(v '.noRemote.refused | join(" ")')" "sc.features.remoteShell, which it needs"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
