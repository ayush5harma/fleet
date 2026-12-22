# shellcheck shell=bash
# uv_tools_reclaim <uv tool dir>: give every entry under uv's tool directory
# back to the user, writable, so `uv tool install --force` and
# `uv tool upgrade` can replace an environment. One line per repair; returns 1
# when entries remain that could not be reclaimed (the line names the fix).
#
# Why (2026-11-04, work Mac): a `sudo pymobiledevice3 ...` run by hand on
# 2026-10-26 (a device tunnel) made Python write __pycache__ into the user's
# tool environment AS ROOT -- 41 root-owned entries under uvicorn/ and
# pydantic/v1/. From then on every reinstall died with "failed to remove
# directory .../pymobiledevice3/lib: Permission denied", the half-removed
# environment (no bin/, no receipt) made `uv tool upgrade --all` call the tool
# "not installed", and ~/.local/bin/pymobiledevice3 dangled. Every switch
# printed only "pymobiledevice3 install failed", because the install's output
# went to /dev/null.
#
# The chown goes through `sudo -n`: anywhere without a sudo ticket the line
# says what to run instead of prompting. Inside a switch that is the common
# case (the dialog authentication leaves no ticket; the personal Mac failed this way
# for nine days until 2026-12-01), so the switch's own root step,
# scripts/uv-tools-reclaim-root.sh, removes the root-owned bytecode caches
# first and this one is for a `tools-update` run by hand. UV_TOOLS_SUDO and UV_TOOLS_USER are the offline
# suite's seams (a test cannot create a root-owned file without root).
uv_tools_reclaim() {
  local dir="$1" me n
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  me="${UV_TOOLS_USER:-$(/usr/bin/id -un)}"
  n="$(/usr/bin/find "$dir" ! -user "$me" 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
  if [ "$n" -gt 0 ]; then
    if "${UV_TOOLS_SUDO:-/usr/bin/sudo}" -n /usr/sbin/chown -R "$me" "$dir" 2>/dev/null; then
      echo "  reclaimed $n entries another user owned under $dir (a uv tool run with sudo)"
    else
      echo "  WARNING: $n entries under $dir belong to another user (a uv tool run with sudo), so uv cannot replace them; the next nix-switch removes the bytecode caches among them in its root step, or now: sudo chown -R $me '$dir'"
      return 1
    fi
  fi
  # A read-only entry blocks the removal just the same.
  n="$(/usr/bin/find "$dir" ! -perm -u+w 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
  if [ "$n" -gt 0 ]; then
    /bin/chmod -R u+w "$dir" 2>/dev/null && echo "  made $n read-only entries under $dir writable again"
  fi
  return 0
}

# uv_last_error <output>: the last two non-empty lines of a failed uv run,
# indented, so a WARNING carries uv's own reason instead of nothing.
uv_last_error() {
  printf '%s\n' "$1" | /usr/bin/grep -v '^[[:space:]]*$' | /usr/bin/tail -2 | /usr/bin/sed 's/^/    /'
}

# _uv_python_version <minor>: the patch version uv's managed CPython <minor>
# reports, nothing when uv manages none. --system and --no-project keep a
# virtualenv or a project's pin in the caller's directory out of the answer.
_uv_python_version() {
  local py
  py="$(uv python find --managed-python --system --no-project "$1" 2>/dev/null)" || return 0
  [ -n "$py" ] && [ -x "$py" ] || return 0
  "$py" -V 2>/dev/null </dev/null | /usr/bin/sed -n 's/^Python \([0-9][0-9.]*\).*/\1/p'
}

# uv_python_patch <minor>: move uv's managed CPython <minor> to the newest
# patch release this uv knows. `uv python install <minor>` is satisfied by any
# patch already there, so a Mac kept the one it first installed (2026-12-22).
# Environments made on the minor version follow the upgrade (uv's docs; stable
# since uv 0.10.0). Bounded, never fatal, and silent when uv manages no
# <minor>. Through a child bash, because bounded_capture execs what it is given
# and the offline suites stub uv as an exported function.
# UV_PYTHON_PATCH_TIMEOUT is the suite's seam for the bound.
uv_python_patch() {
  local minor="$1" secs="${UV_PYTHON_PATCH_TIMEOUT:-180}" before after out rc=0
  before="$(_uv_python_version "$minor")"
  [ -n "$before" ] || return 0
  command -v bounded_capture >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/proc.sh"
  out="$(mktemp "${TMPDIR:-/tmp}/uv-python.XXXXXX")" || return 0
  # shellcheck disable=SC2016  # expanded by the child
  bounded_capture "$secs" 1 "$out" "${BASH:-/bin/bash}" -c 'uv python upgrade "$1"' _ "$minor" || rc=$?
  after="$(_uv_python_version "$minor")"
  if [ "$rc" -eq 124 ]; then
    echo "  WARNING: uv Python $before: patch upgrade did not finish in $secs s"
  elif [ "$rc" -ne 0 ]; then
    echo "  WARNING: uv Python $before: patch upgrade failed: $(/usr/bin/grep -v '^[[:space:]]*$' "$out" | /usr/bin/tail -n 1)"
  elif [ -n "$after" ] && [ "$after" != "$before" ]; then
    echo "  upgraded uv Python $before -> $after"
  else
    echo "  uv Python $before current"
  fi
  rm -f "$out"
  return 0
}
