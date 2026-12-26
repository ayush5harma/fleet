#!/usr/bin/env bash
# Where fleet's own files are, for a checkout of either layout. Sourced;
# defines functions and one variable, runs nothing else.
#
# TWO LAYOUTS (2026-12-26). fleet, or a fork of it, carries hosts/common and
# scripts/ at its root, and everything a command needs is in the checkout. A
# flake of your own (template/starter) has a flake.nix that calls
# fleet.lib.mkFleet and nothing of fleet's: what is YOURS is read from it in
# both layouts (flake.lock, secrets.env.age, repos.json, hosts/<name>/), and
# what is FLEET'S (scripts/, mcp-registry.json, model-brain.json, the shared
# app-sources.json, secrets.env.example, claude-skills-keep.json) comes from
# the fleet tree this Mac's generation was built from. A scripts/ directory in
# a flake of your own is never read: it is not fleet's.
#
# Only a checkout positively seen to be a flake of its own is treated as one
# (a flake.nix without fleet's tree). Anything else is read as before.

# The scripts/ tree this very file belongs to. Resolved from THIS file, not
# from the script sourcing it: a script that is not executable in Git is
# COPIED into ~/.local/bin (checks/local-bin-libs.sh), where it has no
# sibling scripts, while the files of ~/.local/bin/lib are links into the
# whole tree in the store (measured 2026-12-26 with readlink -f on a switched
# Mac).
SC_OWN_SCRIPTS="$(dirname "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")")"

# sc_fleet_tree <dir>: fleet itself or a fork. hosts/common alone is not
# enough, since a flake of your own may keep a shared module there.
sc_fleet_tree() {
  [ -d "${1:-}/hosts/common" ] || return 1
  [ -f "$1/scripts/nix-switch.sh" ] || [ -f "$1/scripts/lib/switch-ui.sh" ]
}

# sc_own_flake <dir>: a flake that is not fleet's tree.
sc_own_flake() {
  [ -n "${1:-}" ] && [ -f "$1/flake.nix" ] && ! sc_fleet_tree "$1"
}

# sc_paths_value <KEY>: one value of paths.env as the file says NOW, without
# sourcing it. A caller that sourced it earlier still holds the values of the
# generation before an activation.
sc_paths_value() {
  sed -n "s/^$1='\(.*\)'\$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1
}

# sc_declared_repo: the declared clone, from the environment, else paths.env.
sc_declared_repo() {
  local r="${SC_SYSTEM_REPO:-}"
  [ -n "$r" ] || r="$(sc_paths_value SC_SYSTEM_REPO)"
  printf '%s\n' "$r"
}

# sc_scripts_complete <dir>: a whole fleet scripts/ tree, not the handful of
# copies in ~/.local/bin.
sc_scripts_complete() {
  [ -f "${1:-}/self-sync.sh" ] && [ -f "$1/lib/switch-ui.sh" ]
}

# sc_generation_scripts: the scripts/ tree of the activated generation
# (paths.env's SC_SCRIPTS_DIR). Fails on a generation that declares none.
sc_generation_scripts() {
  local d
  d="$(sc_paths_value SC_SCRIPTS_DIR)"
  sc_scripts_complete "$d" || return 1
  printf '%s\n' "$d"
}

# sc_fleet_scripts [checkout]: the scripts/ directory to run fleet's scripts
# from. The checkout defaults to the declared clone. When a flake of one's own
# has no tree to offer, the answer is a path that does not exist, never that
# flake's scripts/.
sc_fleet_scripts() {
  local c
  if [ $# -gt 0 ]; then c="$1"; else c="$(sc_declared_repo)"; fi
  if [ -n "$c" ] && ! sc_own_flake "$c"; then printf '%s/scripts\n' "$c"; return 0; fi
  if sc_scripts_complete "$SC_OWN_SCRIPTS"; then printf '%s\n' "$SC_OWN_SCRIPTS"; return 0; fi
  sc_generation_scripts || printf '/nonexistent/scripts\n'
}

# sc_fleet_file <path under fleet's root> [checkout]: one of fleet's files.
sc_fleet_file() {
  local c s
  if [ $# -gt 1 ]; then c="$2"; else c="$(sc_declared_repo)"; fi
  if [ -n "$c" ] && ! sc_own_flake "$c"; then printf '%s/%s\n' "$c" "$1"; return 0; fi
  s="$(sc_fleet_scripts "$c")"
  printf '%s/%s\n' "${s%/scripts}" "$1"
}

# sc_lock_node <flake.lock> <input>: the lock's node for <input> as fleet
# builds with it. In fleet's own lock that is the root's input. In a flake of
# your own it is one level down, under the root's `fleet` input (the name
# template/starter gives it), unless a `follows` points it back at the root;
# a `follows` is a path of input names from the root. Prints nothing when the
# lock has neither.
sc_lock_node() {
  jq -r --arg i "$2" '
    .root as $r | .nodes as $n
    | def node: if type == "array"
        then reduce .[] as $s ($r; $n[.].inputs[$s] | node)
        else . end;
      (($n[$r].inputs.fleet // empty | node) // null) as $f
      | (if $f != null and $n[$f].inputs[$i] != null then $n[$f].inputs[$i]
         else $n[$r].inputs[$i] // empty end)
      | node | strings' "$1" 2>/dev/null
}

# sc_cloud_reads_on <script> [args...]: run the script again, once, with a read
# of a file iCloud has evicted downloading it instead of failing. That is the
# system's own default, and a terminal has it; a Claude Code session switches it
# off for itself and all it starts, and nix then dies on the settings folder
# with "Resource deadlock avoided". Fetching the folder first is not enough:
# with the disk 98% full iCloud evicted all 33 files again 25 seconds after they
# had arrived (2026-12-26). filing-system.sh has what the call is.
sc_cloud_reads_on() {
  [ -z "${_SC_CLOUD_READS:-}" ] && [ -x /usr/bin/perl ] || return 0
  export _SC_CLOUD_READS=1
  exec /usr/bin/perl -e 'my $p = pack("iii", 0, 3, 2); syscall(322, 2, $p); exec { $ARGV[0] } @ARGV or exit 127' \
    "${BASH:-/bin/bash}" "$@"
}
