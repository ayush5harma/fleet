#!/usr/bin/env bash
# The offline suites for the 2026-10-16 "download evicted cloud files" change.
#
#   bash test/cloud-fetch/run-all.sh
#
# Each suite builds its own world under `mktemp -d` and touches no real cloud:
#   helper.sh           cloud_fetch_bytes (scripts/lib/fs.sh): already local,
#                       local after N polls, never local, refused, hung and
#                       missing
#   fetch-installers.sh a `file` entry whose source is a stub: a dry run never
#                       requests a download, a live run requests once and
#                       copies, a stub that is already current is not pulled
#   secrets.sh          secrets_load with the age key a stub: requested and
#                       waited for, and a key that never arrives skips (rc 6)
#   github-resolver.sh  resolve_github: the TablePro pattern against the real asset list, and the
#                       API token (env, else gh) sent by 0600 header file, never argv
#   ios-export.sh       claude-safari-ios-export with stub signing files: requested
#                       and waited for, a miss exits 1 naming the retry
set -u
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Exit 77 = the suite could not run here (a tool it needs is missing): shown as
# SKIPPED, not a failure, and the runner then exits 77 unless something failed.
rc=0 skipped=0
for s in helper.sh fetch-installers.sh secrets.sh github-resolver.sh ios-export.sh; do
  echo "######## $s"
  bash "$D/$s"; st=$?
  if [ "$st" -eq 77 ]; then skipped=1; echo "SKIPPED  $s"; elif [ "$st" -ne 0 ]; then rc=1; fi
done
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
