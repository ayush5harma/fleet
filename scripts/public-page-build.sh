#!/usr/bin/env bash
# public-page-build: render the feature and app tables of docs/index.html
# from the catalogue, between its "BEGIN generated" and "END generated"
# markers. Run it after adding or changing a toggle or an app.
#
#   public-page-build [--root DIR] [--catalogue FILE] [--no-nix] [--page FILE]
#   public-page-build --check     exit 1 when the block is stale, 3 when this
#                                 run cannot read the source it was made from
#
# The source is `nix eval .#fleetCatalogue` when the flake has that output,
# else hosts/common/sc.nix and app-sources.json; the block records which.
# See scripts/lib/public-page.py.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$here/lib/public-page.py" build "$@"
