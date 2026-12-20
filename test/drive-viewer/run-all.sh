#!/usr/bin/env bash
#
# The offline suites for the Drive HTML Viewer everywhere change (2026-09-27)
# and its signed links (the same day).
#
#   bash test/drive-viewer/run-all.sh
#
#   signing.sh      the shell HMAC (scripts/lib/viewer-sign.sh) against RFC
#                   4231, and against node crypto and the viewer's own signId_
#                   on the same (key, id) pairs: a link the shell writes is one
#                   the viewer accepts
#   viewer-gs.mjs   drive-html-viewer.gs run unmodified in a vm with fake Apps
#                   Script services: the picker's owner gate, the Drive API
#                   listing and folder paths, escaping of hostile names, the
#                   chunked cache, pickerRender, the DriveApp fallback, the old
#                   routes, and every route an anonymous request can take under
#                   REQUIRE_SIGNED
#   link-shim.mjs   the link script every framed page carries (2026-11-17),
#                   taken from what sandboxed_ serves and run against a fake
#                   DOM: in-page fragments scroll in place instead of
#                   navigating the frame to a blank page, external links open
#                   as _blank, everything else is left alone
#   mutants.sh      each guard of the signed-link gate and of the link script
#                   removed in turn: the two suites above must fail against
#                   every mutant
#   sidecars.sh     html-sidecars against a scratch tree carrying real
#                   com.google.drivefs.item-id#S xattrs: the gate, signed
#                   links, the relink pass, the dry run, never overwriting a
#                   .txt it did not write, the skipped trees, idempotence, URL
#                   validation, undo, and that its skip list and the picker's
#                   MACHINE_NAMES give the same verdict on 53 names
#   keys.sh         drive-viewer-keys against a scratch secrets.env.age and
#                   age key: generate once, never print a value, rotate
#   account-kind.sh which account is "work": the declared one, never a domain
#   artifact-url.sh artifact-url's signed links (exit 3 for no Drive id yet, 4 for
#                   Markdown), --picker, and artifacts-reconcile skipping one
#                   unlinkable file rather than giving up on the rest
#   deploy.sh       drive-viewer-deploy end to end against a stub clasp and a
#                   stub signed viewer: --login before a project exists, a
#                   login only on a positive answer, the keys rendered into
#                   Keys.gs for the push alone (gone after a failed or killed
#                   push, never in argv, env, output or any file), and the
#                   extra deployments retired -- or nothing retired when the
#                   stored one is not listed
#
# What is NOT here, because it cannot be: Google's own behaviour -- whether
# Session.getActiveUser() names the owner under each access setting, the
# HtmlService sandbox, Utilities' HMAC on Google's side, script properties,
# the real Drive API -- which the deployed viewer and a signed-in browser
# prove (the PR lists the steps).
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
# Exit 77 = the suite could not run here (a tool it needs is missing): shown as
# SKIPPED, not a failure, and the runner then exits 77 unless something failed.
rc=0 skipped=0
for s in signing.sh viewer-gs.mjs link-shim.mjs mutants.sh sidecars.sh keys.sh artifact-url.sh account-kind.sh deploy.sh; do
  [ -f "$s" ] || continue
  echo "######## $s"
  case "$s" in
    *.mjs) if command -v node >/dev/null 2>&1; then node "./$s" || rc=1; else echo "  SKIP  node is not on PATH"; skipped=1; fi ;;
    *)     bash "./$s"; st=$?
           if [ "$st" -eq 77 ]; then skipped=1; echo "SKIPPED  $s"; elif [ "$st" -ne 0 ]; then rc=1; fi ;;
  esac
  echo
done
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
