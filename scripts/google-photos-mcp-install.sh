#!/usr/bin/env bash
# Installs the third-party Google Photos MCP server (benjamin-di/
# google-photos-mcp, MIT) at ONE reviewed commit, on the Macs whose MCP
# registry declares `google-photos` (the personal role's layer does). Called from
# tools-update.sh; silent when there is nothing to do, exit 1 when the install
# failed so the caller's 24h stamp is not advanced.
#
# The project is third-party code that reads a Google login, and a security
# review accepted it only under conditions. The ones that are install-time:
#   - the source is the commit below and no other. Nothing follows a branch or
#     a tag, a moved ref changes nothing here, and the revision that was
#     checked out is read back and compared before anything is built;
#   - the dependencies come from the project's own uv.lock (`uv sync --frozen`),
#     without the `login` extra (patchright) or the `session` extra
#     (playwright): no browser-automation dependency is installed. The venv is
#     searched for both afterwards, so an extra that crept in through a changed
#     default fails the install instead of shipping;
#   - the dev group (pytest, ruff) is left out.
# It is built on uv's own CPython, the version named below. The lockfile has a
# wheel for it for every package but pyyaml 6.0.3, which is built from the
# locked source archive in seconds, in pure Python (2026-12-29: 36 s for the
# whole sync, and the server answered initialize and listed its 17 tools).
# The start-time conditions (stdio only, the account file, a local 0700
# session, the write budget) are scripts/mcp-google-photos-launcher.sh's.
#
# Layout: ~/.local/share/google-photos-mcp/<commit>/ holds the checkout and its
# .venv, built IN PLACE because a venv's scripts name their own absolute path
# and do not run from anywhere else; `current` is a link to it, switched only
# after the build was verified, and `.installed` (written last) is the only
# thing that makes a tree count as complete. A failed build removes its own tree
# and leaves `current` where it was. Trees of any other revision are retired
# after a success. A complete tree built on another Python is rebuilt: it is set
# aside as <commit>.previous and moved back if the build fails.
#
# NOT proved offline (test/mcp/google-photos-install.sh drives stubs): that the
# real `uv sync --frozen` succeeds on this lockfile, and that hatchling builds
# the project from a bare `git fetch` checkout.

set -uo pipefail

COMMIT="bd36ca8e1b10bc66a089bbc351acb53677933b99"
PYTHON="3.15"
REPO_URL="https://github.com/benjamin-di/google-photos-mcp.git"

_SCRIPTDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
_LIBDIR="$_SCRIPTDIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
sc_load_paths

# The registry is the one statement of which Macs get the server: THIS host's
# registry, the shared file with the layers its role and its own folder add
# (sc.mcp), which the switch links into the home. Not the shared file beside
# this script: the server is declared in a role's layer (2026-12-03), so that
# file names it on no Mac. A Mac that has not switched yet has neither copy
# and gets nothing installed until it has. A `role` or `host` gate on the
# entry is honoured as generate-mcp-config.sh applies them.
REGISTRY="$HOME/.config/system-config/mcp-registry.json"
[ -r "$REGISTRY" ] || REGISTRY="$HOME/.config/system-config/fleet/mcp-registry.json"
if ! command -v jq >/dev/null 2>&1 || [ ! -r "$REGISTRY" ] \
   || ! jq -e --arg h "${SC_HOST:-}" --arg r "${SC_ROLE:-}" '.servers[]? | select(.id == "google-photos" and ((has("host") | not) or ($h != "" and .host == $h)) and ((has("role") | not) or ($r != "" and .role == $r)))' "$REGISTRY" >/dev/null 2>&1; then
  exit 0
fi

ROOT="$HOME/.local/share/google-photos-mcp"
TREE="$ROOT/$COMMIT"
ASIDE="$TREE.previous"

# A run killed during a rebuild leaves the complete tree aside: put it back.
if [ -f "$ASIDE/.installed" ] && [ ! -f "$TREE/.installed" ]; then
  rm -rf "$TREE" && mv "$ASIDE" "$TREE"
fi

# Already installed: the stamp, the link, the entry point and the Python agree.
if [ -f "$TREE/.installed" ] && [ "$(readlink "$ROOT/current" 2>/dev/null)" = "$COMMIT" ] \
   && [ -x "$TREE/.venv/bin/google-photos-mcp" ] && [ -d "$TREE/.venv/lib/python$PYTHON" ]; then
  exit 0
fi

echo "==> Google Photos MCP server (pinned ${COMMIT:0:12})"
for tool in git uv; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "  WARNING: $tool not found — the Google Photos MCP server cannot be installed"
    exit 1
  fi
done

fail_tree() {
  echo "  WARNING: $1 — leaving the previous install in place"
  rm -rf "$TREE"
  [ ! -d "$ASIDE" ] || mv "$ASIDE" "$TREE"
  exit 1
}

mkdir -p "$ROOT" || exit 1
chmod 700 "$ROOT" 2>/dev/null
rm -rf "$ASIDE"
[ ! -f "$TREE/.installed" ] || mv "$TREE" "$ASIDE" || exit 1
rm -rf "$TREE"
mkdir -p "$TREE" || fail_tree "could not create $TREE"

export GIT_TERMINAL_PROMPT=0
git -C "$TREE" init -q || fail_tree "git init failed"
# Fetching by object id, not by ref: the id is the pin.
git -C "$TREE" fetch -q --depth 1 "$REPO_URL" "$COMMIT" || fail_tree "could not fetch $COMMIT"
git -C "$TREE" checkout -q --detach FETCH_HEAD || fail_tree "could not check out the fetched commit"
HEAD_NOW="$(git -C "$TREE" rev-parse HEAD 2>/dev/null)"
[ "$HEAD_NOW" = "$COMMIT" ] || fail_tree "the checkout is not the reviewed commit"

uv --directory "$TREE" sync --frozen --no-dev --no-extra login --no-extra session \
  --python "$PYTHON" --managed-python >/dev/null 2>&1 || fail_tree "uv sync --frozen failed"
[ -x "$TREE/.venv/bin/google-photos-mcp" ] || fail_tree "the entry point was not built"

# A browser-login package in the venv means an extra was installed.
if [ -n "$(find "$TREE/.venv" -maxdepth 6 -type d \( -name patchright -o -name playwright \) 2>/dev/null | head -n 1)" ]; then
  fail_tree "a browser-login package (patchright or playwright) is in the environment; the login extras must stay out"
fi

: > "$TREE/.installed"
rm -rf "$ASIDE"
# ln -sfn, not a rename over the link: -h/-T differ between BSD and GNU mv, and
# this runs under a PATH where either may come first. A launch in the instant
# between the unlink and the new link finds no install and refuses, which is
# harmless.
ln -sfn "$COMMIT" "$ROOT/current" \
  || { echo "  WARNING: could not point current at $COMMIT"; exit 1; }

# Retire every other revision's tree (names are 40 hex digits; nothing else is touched).
for old in "$ROOT"/*; do
  [ -d "$old" ] || continue
  name="${old##*/}"
  case "$name" in
    "$COMMIT") continue ;;
    *[!0-9a-f]*) continue ;;
  esac
  [ "${#name}" -eq 40 ] && rm -rf "$old"
done

echo "  installed google-photos-mcp ${COMMIT:0:12} (frozen, no login extras)"
exit 0
