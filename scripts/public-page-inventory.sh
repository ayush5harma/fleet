#!/usr/bin/env bash
# public-page-inventory: every item the public page (docs/index.html) must
# mention, read from the tree, one "<kind><TAB><name>" line each.
#
#   public-page-inventory [--root DIR] [--catalogue FILE] [--no-nix] [--kind K]
#   public-page-inventory --coverage [--page FILE]   ...and fail on an unmentioned one
#
# Kinds: feature (sc.features), darwinModule, homeModule, command (on PATH
# from ~/.local/bin), agent (launchd label suffix), app (app-sources.json).
# Features and apps come from `nix eval .#fleetCatalogue` when the flake has
# that output, else from hosts/common/sc.nix and app-sources.json
# (PUBLIC_PAGE_NO_NIX=1 or --no-nix forces the text). The logic, and why
# only public facts are read, is scripts/lib/public-page.py.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "${1:-}" = "--coverage" ]; then
  shift
  exec python3 "$here/lib/public-page.py" coverage "$@"
fi
exec python3 "$here/lib/public-page.py" inventory "$@"
