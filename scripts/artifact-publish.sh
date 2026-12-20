#!/usr/bin/env bash
# Publish a final agent artifact into this host's declared flat artifacts root.
#
#   artifact-publish [--title "Descriptive Title"] FILE
#
# FILE must be an allowlisted final document, data file or image. HTML must be
# standalone and at most 10 MiB: local src/href/url() dependencies cannot be
# served by the one-file Drive viewer. The result is named "<Title> (YYYY-MM-DD).ext" without changing the
# title's meaningful casing, brands or identifiers. Existing content is never
# overwritten; repeated identical content resolves to its existing copy.
#
# A viewer URL is written beside HTML/HTM/Markdown only when artifact-url can
# make one. Other formats remain published originals without a fake viewer
# link. A newly copied Drive file may need to sync first; rerun the command
# later to add the sidecar. Under the signed viewer, Markdown has no public link.
set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
# shellcheck source=lib/paths.sh
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/fs.sh
. "$_LIBDIR/fs.sh"
# shellcheck source=lib/credentials.sh
. "$_LIBDIR/credentials.sh"
# shellcheck source=lib/artifacts.sh
. "$_LIBDIR/artifacts.sh"
unset _LIBDIR

usage() { echo 'usage: artifact-publish [--title "Descriptive Title"] FILE' >&2; exit 2; }
title=""
while [ $# -gt 0 ]; do
  case "$1" in
    --title) shift; [ -n "${1:-}" ] && [ "${1#--}" = "$1" ] || { echo "artifact-publish: --title needs a value" >&2; usage; }; title="$1" ;;
    -h|--help) sed -n '2,/^set -/ { s/^# \{0,1\}//; p; }' "$0"; exit 0 ;;
    --*) usage ;;
    *) [ -z "${src:-}" ] || usage; src="$1" ;;
  esac
  shift
done
[ -n "${src:-}" ] || usage

sc_load_paths
root="${SC_ARTIFACTS_DIR:-}"
if [ -z "$root" ] || [ ! -d "$root" ]; then
  echo 'artifact-publish: the declared SC_ARTIFACTS_DIR is unavailable; nothing was written' >&2
  exit 1
fi

artifact_publish_into_root "$src" "$root" "$title" "${ARTIFACT_PUBLISH_DATE:-}"
rc=$?
case "$rc" in
  0)
    printf '%s\n' "$ARTIFACT_PUBLISH_PATH"
    case "$ARTIFACT_PUBLISH_LINK_STATUS" in
      written|existing) echo "artifact-publish: $ARTIFACT_PUBLISH_OUTCOME; viewer sidecar ready" >&2 ;;
      unsupported) echo "artifact-publish: $ARTIFACT_PUBLISH_OUTCOME; this file type has no Apps Script viewer sidecar" >&2 ;;
      *) echo "artifact-publish: $ARTIFACT_PUBLISH_OUTCOME; viewer sidecar deferred (sync or viewer configuration)" >&2 ;;
    esac
    ;;
  10) echo 'artifact-publish: source must be a regular file, not a symlink' >&2; exit 1 ;;
  11) echo 'artifact-publish: unsupported final artifact type' >&2; exit 1 ;;
  12) echo 'artifact-publish: source name looks like credential material; refused' >&2; exit 1 ;;
  13) echo 'artifact-publish: HTML has local file dependencies; publish a self-contained page' >&2; exit 1 ;;
  14) echo 'artifact-publish: the declared artifacts root must be a real directory' >&2; exit 1 ;;
  15) echo 'artifact-publish: invalid publication date' >&2; exit 1 ;;
  17) echo 'artifact-publish: source changed while it was being published; retry when complete' >&2; exit 1 ;;
  18) echo 'artifact-publish: HTML exceeds the Drive viewer 10 MiB limit' >&2; exit 1 ;;
  *) echo 'artifact-publish: publication failed without replacing an existing file' >&2; exit 1 ;;
esac
