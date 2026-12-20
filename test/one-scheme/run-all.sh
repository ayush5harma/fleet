#!/usr/bin/env bash
#
# The offline suites for the 2026-09-19 "one folder scheme" change (PR #26).
#
#   bash test/one-scheme/run-all.sh
#
# Every suite builds its own world under `mktemp -d` and points the script it
# exercises at it through that script's own environment overrides, so nothing
# here needs root, a Google account, an iCloud sign-in or the network, and no
# real cloud path is read or written. They run from any clone or worktree:
# each resolves the checkout from its own path.
#
# Two kinds of file live here, and the difference is deliberate.
#
#   ASSERTING suites count PASS/FAIL and exit non-zero on a failure. They are
#   the gate, and this runner's exit status is theirs:
#     secrets-parse.sh           lib/secrets.sh's parser on CRLF, export,
#                                comments, quotes, `*`, $( ) and the shapes of
#                                the real values, against the parser before
#                                its 2026-10-26 rewrite (scratch key only)
#     filing-system.sh           the per-root canonical set, the README
#                                templates, the violation report, and that the
#                                counts file is DATA and never sourced
#     filing-tidy.sh             --tidy (issue #201): the report's exemption
#                                table, flatten/zip, a zip that fails its
#                                check, renames, dedupe, dry run, idempotence
#     filing-sweep.sh            ages, the ditto/unzip -t exception to
#                                never-delete, the holdbacks, and that a
#                                folder is never zipped twice
#     viewer-deploy.sh           the viewer's per-account ROOT_PATH
#     notes-plan-retirement.sh   no Drive Plans switch path; local history is
#                                still bundled and verified
#     cloud-document-inspect.sh selected-file read bounds and private output
#     downloads-plan.sh          the downloads sweep's plan: the six sections,
#                                each count agreeing with its own listing, and
#                                the exact line each kind of item produces
#     downloads-guard.sh         that a sweep whose mktemp cannot make the plan
#                                file stops, says why in the log and moves
#                                nothing, instead of failing on an empty path
#     downloads-airdrop.sh       AirDrop deliveries through the sweep: a file
#                                still being written, a folder arriving file
#                                by file with original mtimes, quarantine
#                                stamps on files and folders, --sweep waiting
#     credentials.sh             which names count as credential material,
#                                including the AWS console's own downloads
#                                and the near misses that must stay ordinary
#     icloud-drive-mirror.sh      preview purity, apply, and failed source
#                                metadata scans against scratch cloud roots
#     paths-claude-area.sh       the one assertion no scratch tree can make:
#                                that the FLAKE places Claude's three folders
#                                under each role's own area (`nix eval` of the
#                                paths.env each host renders; SKIPs without a
#                                Nix on PATH)
#
#     fresh-mac-guest.sh         fresh-mac-vm's guest identity: the host,
#                                account, full name and agent label prefix
#                                from the host layer or an override, what
#                                `bootstrap` sends the guest (stand-ins for
#                                tart, ssh and id; SKIPs without a Nix)
#
#   EVIDENCE scripts print what a human reads and always exit 0. They cover
#   the paths where the interesting output is a resolved path or a file mode
#   rather than a yes/no:
#     secrets-key-path.sh        which key file `secrets_load` resolves with
#                                the key at the new path, the retired one,
#                                both and neither (throwaway keys, generated
#                                in the scratch tree)
#     secrets-doctor.sh          secrets-doctor against each of those layouts
#     ssh-restore.sh             sync-ssh-keys restoring from both layouts
#     fresh-mac-seed.sh          the seed layout `fresh-mac-vm prepare` builds,
#                                with its file and directory modes
#
# What is NOT here, because it cannot be: the dry runs against this Mac's own
# real roots (read-only, pasted into the PR), a real switch, the VM proof and
# a real weekly sweep.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call BSD tools by absolute path where it matters, but they also
# run plain git, find and age-keygen: seed a PATH that has both the Nix
# profile and /usr/bin, the way a login shell here does.
# paths-claude-area.sh also needs `nix` itself, which lives in the Determinate
# profile rather than the system one; it SKIPs when it is not there.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ASSERTING="fresh-mac-guest.sh secrets-parse.sh filing-system.sh filing-tidy.sh filing-sweep.sh viewer-deploy.sh notes-plan-retirement.sh cloud-document-inspect.sh downloads-plan.sh downloads-guard.sh downloads-airdrop.sh credentials.sh icloud-drive-mirror.sh paths-claude-area.sh"
EVIDENCE="secrets-key-path.sh secrets-doctor.sh ssh-restore.sh fresh-mac-seed.sh"
LOGDIR="$(mktemp -d)"
# Exit 77 = the suite could not run here (a tool it needs is missing): shown as
# SKIPPED, not a failure, and the runner then exits 77 unless something failed.
rc=0 skipped=0

for s in $ASSERTING; do
  printf '=== %-26s ' "$s"
  bash "$s" > "$LOGDIR/$s.out" 2>&1; st=$?
  if [ "$st" -eq 0 ]; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out")"
  elif [ "$st" -eq 77 ]; then
    skipped=1; printf 'SKIPPED  (%s)\n' "$(grep -m1 SKIP "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
  else
    rc=1
    printf 'RED\n'
    sed 's/^/    /' "$LOGDIR/$s.out"
  fi
done

if [ "${1:-}" = "--evidence" ]; then
  for s in $EVIDENCE; do
    printf '\n=== %s\n' "$s"
    bash "$s" 2>&1 | sed 's/^/    /'
  done
else
  printf '\n(the evidence scripts print rather than assert: run with --evidence)\n'
fi

printf '\nfull output: %s\n' "$LOGDIR"
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
