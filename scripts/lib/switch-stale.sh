#!/usr/bin/env bash
# What a `nix-switch --no-update` run says about being behind. It moves no input
# and upgrades nothing, and until 2026-12-22 it said nothing about that either:
# a Mac switched only that way was observed on that date a Determinate Nix
# release behind. Sourced by scripts/nix-switch.sh after lib/switch-ui.sh
# (warn_note, $SUM_DIR) and lib/proc.sh (bounded_capture). Both checks only add
# a warning to the summary; on anything they cannot answer (no history,
# offline, a failing query) they are silent, and neither fails a switch.
#
# SC_SWITCH_STALE_DAYS: how many days old the nixpkgs pin may be before a line
# says so, 7 unless set; 0 turns both lines off. 7 here and 21 in
# pending-setup.sh on purpose: this line is read by someone who has just chosen
# to build without updating, where a week's drift is worth knowing, while
# `pending` raises an item asking for action and must stay quiet on a Mac
# that simply was not switched for a week or two.
# sc_lock_node and sc_own_flake: the pin of a flake of one's own sits under
# its fleet input, not at the root (2026-12-26).
command -v sc_lock_node >/dev/null 2>&1 \
  || . "$(dirname "${BASH_SOURCE[0]}")/checkout-layout.sh"
stale_days() {
  case "${SC_SWITCH_STALE_DAYS:-7}" in
    *[!0-9]*) echo 7 ;;
    *) echo "$(( 10#${SC_SWITCH_STALE_DAYS:-7} ))" ;;
  esac
}

# stale_lock_warning <repo>: how long ago the nixpkgs pin last moved. Not the
# last commit that touched flake.lock: a relock of any one other input reset
# that to 0 days with nixpkgs unchanged (2026-12-22). `git log -S<rev>` finds
# the commit that brought the locked rev in. A lock that differs from HEAD was
# relocked and not committed, so the file's own mtime stands in; it can only
# understate the age. A shallow clone understates it too: the boundary commit
# appears to bring in every line, so its date is used.
stale_lock_warning() {
  local repo="$1" max node rev ct rc=0 days
  max="$(stale_days)"
  [ "$max" -gt 0 ] || return 0
  git -C "$repo" rev-parse -q --verify HEAD >/dev/null 2>&1 || return 0
  git -C "$repo" diff --quiet HEAD -- flake.lock 2>/dev/null || rc=$?
  case "$rc" in
    0)
      # The node fleet builds with, as pending-setup.sh reads the lock.
      node="$(sc_lock_node "$repo/flake.lock" nixpkgs)" || return 0
      [ -n "$node" ] || return 0
      rev="$(jq -r --arg n "$node" '.nodes[$n].locked.rev // empty' "$repo/flake.lock" 2>/dev/null)" || return 0
      [ -n "$rev" ] || return 0
      ct="$(git -C "$repo" -c log.showSignature=false log -1 --format=%ct -S"$rev" -- flake.lock 2>/dev/null)" || return 0 ;;
    1) ct="$(/usr/bin/stat -f %m "$repo/flake.lock" 2>/dev/null)" || return 0 ;;
    *) return 0 ;;
  esac
  case "$ct" in ''|*[!0-9]*) return 0 ;; esac
  days=$(( ($(date +%s) - ct) / 86400 ))
  [ "$days" -gt "$max" ] || return 0
  if sc_own_flake "$repo"; then
    # An update takes fleet's latest commit, and the nixpkgs that commit pins:
    # it cannot move nixpkgs past what fleet has.
    warn_note "the nixpkgs pin in flake.lock (fleet's) last moved $days days ago; a plain nix-switch takes fleet's latest"
  else
    warn_note "the nixpkgs pin in flake.lock last moved $days days ago; a plain nix-switch updates it"
  fi
}

# version_newer <a> <b>: is the dotted number <a> greater than <b>?
version_newer() {
  /usr/bin/awk -v a="$1" -v b="$2" 'BEGIN {
    n = split(a, x, "."); m = split(b, y, ".")
    for (i = 1; i <= n || i <= m; i++) if (x[i] + 0 != y[i] + 0) exit !(x[i] + 0 > y[i] + 0)
    exit 1 }'
}

# stale_nix_warning: `determinate-nixd version` names the installed release and,
# when it can reach Determinate, the latest one (3.24.3, measured 2026-12-22:
# "Determinate Nixd daemon version: 3.24.3" ... "Latest version: 3.25.0", about
# 1 s). It can reach the network, so it is bounded at 5 s. It is the same binary
# the root block runs `upgrade` on; /usr/local/bin is where the installer puts
# it. A successful answer with neither version readable is said once, or a
# changed format would end the check with nothing to show it.
# NIX_SWITCH_DETERMINATE_NIXD is the test's seam.
stale_nix_warning() {
  local bin="${NIX_SWITCH_DETERMINATE_NIXD:-}" out rc=0 have latest
  [ "$(stale_days)" -gt 0 ] && [ -n "${SUM_DIR:-}" ] || return 0
  [ -n "$bin" ] || bin="$(command -v determinate-nixd 2>/dev/null)" || bin=/usr/local/bin/determinate-nixd
  [ -x "$bin" ] || return 0
  out="$SUM_DIR/nixd-version"
  bounded_capture 5 0.2 "$out" "$bin" version || rc=$?
  [ "$rc" -eq 0 ] || return 0
  have="$(sed -n 's/^Determinate Nixd daemon version: *\([0-9][0-9.]*\)$/\1/p' "$out" | head -n 1)"
  latest="$(sed -n 's/^Latest version: *\([0-9][0-9.]*\)$/\1/p' "$out" | head -n 1)"
  if [ -z "$have" ] && [ -z "$latest" ]; then
    warn_note "determinate-nixd version: output not understood, so its release was not checked"
    return 0
  fi
  [ -n "$have" ] && [ -n "$latest" ] || return 0
  version_newer "$latest" "$have" || return 0
  warn_note "Determinate Nix $have is installed and $latest is out; a plain nix-switch upgrades it"
}
