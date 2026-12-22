#!/usr/bin/env bash
#
# The offline suites for the 2026-09-20 "always latest" change: this fleet
# installs software through four channels with four different cadences, two of
# them advance only when a switch runs the update, and nothing on the machine
# reported when one had stopped. The owner found it the way anyone would --
# `codex` was behind upstream -- and the cause was a flake.lock pinned 22 days
# back behind a run of `nix-switch --no-update`.
#
#   bash test/tools-freshness/run-all.sh
#
# Both suites are OFFLINE and side-effect-free. `pending` is run for real
# against a scratch HOME and a scratch checkout; nothing here touches the
# live one, and nothing reaches the network (which is itself asserted).
#
#   freshness.sh   `pending` names a stale flake.lock and a stale tools-update
#                  stamp as ONE item with the command that fixes both, stays
#                  silent on a current Mac and at either threshold, says
#                  "never" rather than an epoch-sized age for a stamp that was
#                  never written, guesses nothing from an absent or
#                  unparseable lock, and makes no network call at all; and the
#                  four-channel rule it points at exists
#   claude-guard.sh  tools-update installs Claude Code only when the release
#                  endpoint names another version than the installed one; the
#                  channel follows the setting; no downloaded script runs, the
#                  binary must match the manifest's sha256 and Anthropic's
#                  Developer ID first, and no version means nothing installed
#                  (review r3, M1)
#   gcloud-tarball.sh  the Google Cloud SDK tarball: the compared release's
#                  versioned tarball, no member outside google-cloud-sdk/, the
#                  old install kept until a new one unpacked (review r3, M1)
#   parallel-group.sh  curl_retry stops on a definitive 4xx (403/404) and
#                  still retries 408/429/network; the toolbox, gcloud and AWS
#                  CLI blocks run as one parallel group (#207): together,
#                  each with its duration, a failure failing only its own step
#                  and the script, a TERM leaving nothing running
#   gh-release-bin.sh  the GitHub release binaries (imessage-exporter,
#                  kubectl-argo-rollouts, xcodes) install upstream's latest only
#                  when GitHub's sha256 digest matches, the file is a Mach-O
#                  reporting the tag's version and a named team signed it;
#                  every refusal keeps the installed copy (2026-10-26)
#   failed-steps.sh  tools-update names every step that failed (tu_fail) and
#                  ends with one `WARNING: tools-update: failed step(s): ...`
#                  line, so nix-switch's summary says which one (2026-12-11)
#   toggles.sh     the real tools-update, whole: a CLI it did not install is
#                  deleted only with sc.features.migrations on (never on a
#                  missing paths.env), the codex install it made still goes
#                  with its toggle; vault and argo-rollouts follow cloudClis,
#                  the MCP package steps mcpConfigs, pymobiledevice3
#                  devToolchains; no `uv tool upgrade --all` (2026-12-12)
#   gates.sh       the real tools-update, whole: the signing import follows
#                  safariBridge/wblock, caliper skillPacks, xcodes appInstallers,
#                  claude-tcc claudeCode, and the retire script runs only when
#                  migrations is on AND a paths.env was read (2026-12-13)
#   skip-warnings.sh  the real tools-update, whole: what could not be asked
#                  for is ONE line and the failed steps stay in the summary;
#                  anything else left as it is is a WARNING of its own; a
#                  toggle that is off and a deliberate wait are not
#                  (2026-12-22)
#   uv-python-patch.sh  `uv python install -U 3.13` runs once, before the
#                  steps that use that Python, bounded, a failure a name in the
#                  one line, and a TERM leaves no uv behind (2026-12-22)
#
# The codex CHANNEL assertions are deliberately not here. They lived in a
# `codex-channel.sh` beside this file for one day, while codex was a nixpkgs
# package; once it moved to its own upstream release (2026-09-21) they belong
# with the script that installs it, so they are in
# `test/agentic-clis/install-and-gates.sh` beside agy's -- one suite per
# subsystem, and the whole-run end-state case can then cover both tools in a
# single run of the real script, which is the only way two blocks fighting
# each other is visible at all.
#
# What is NOT here, because only the live Mac can answer it:
#   - that a real `nix-switch` moves flake.lock at all
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call jq, date, stat and awk; seed a PATH with both the Nix
# profile and /usr/bin, the way a login shell here does.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ASSERTING="freshness.sh claude-guard.sh gcloud-tarball.sh parallel-group.sh gh-release-bin.sh uv-reclaim.sh uv-reclaim-root.sh failed-steps.sh toggles.sh gates.sh skip-warnings.sh uv-python-patch.sh"
LOGDIR="$(mktemp -d)"
# Exit 77 = the suite could not run here (a tool it needs is missing): shown as
# SKIPPED, not a failure, and the runner then exits 77 unless something failed.
rc=0 skipped=0

for s in $ASSERTING; do
  printf '=== %-20s ' "$s"
  bash "$s" > "$LOGDIR/$s.out" 2>&1; st=$?
  if [ "$st" -eq 0 ]; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
  elif [ "$st" -eq 77 ]; then
    skipped=1; printf 'SKIPPED  (%s)\n' "$(grep -m1 SKIP "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
  else
    rc=1
    printf 'RED\n'
    sed 's/^/    /' "$LOGDIR/$s.out"
  fi
done

printf '\nfull output: %s\n' "$LOGDIR"
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
