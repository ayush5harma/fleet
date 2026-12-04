#!/usr/bin/env bash
# pending_erase_items: name, through pending's own `item`, every finding of
# the last erase-readiness report (issue #210), and the report itself when it
# is missing or stale. Sourced by scripts/pending-setup.sh, which defines
# `item`; kept in its own file because pending-setup.sh is edited by several
# open PRs at once and this needed only two lines there.
#
# It reads ONE local file and never walks a repo or a cloud folder: pending
# runs at the end of every switch and must stay fast and network-free, so the
# walking is erase-readiness's, on the weekly git-wip-backup agent and on
# demand. The one exception is the transcript count, re-taken live (below). The file is `kind<TAB>title<TAB>command` DATA, first line
# `# erase-readiness <epoch> <date>`, read and never sourced.
#
# The messages-backup row is skipped: pending's own Messages section already
# names a missing or eight-day-old copy, from the copy's own folder name, and
# two items for one fact is one a human learns to ignore.

ERASE_READINESS_STALE_DAYS=8

# _erase_live_transcripts: the unarchived-session count, now. The transcripts
# row is the one the daily archive-backfill agent changes between two weekly
# reports, so a count copied from Sunday's report would name sessions that
# Monday's run archived -- an item that is wrong six days in seven is one a
# human learns to skip. The count reads ~/.claude and the ledger only, never
# Drive, and costs 0.06-0.3 s (test/archive-backfill/survey.sh; the real
# 1,000-file work Mac, 2026-10-21). Prints nothing when it cannot count.
_erase_live_transcripts() {
  local ac n
  ac="$(command -v archive-conversation 2>/dev/null)" || ac="$HOME/.local/bin/archive-conversation"
  [ -x "$ac" ] || return 0
  if declare -F bounded_capture >/dev/null; then
    # pending's own bound helper (scripts/lib/proc.sh): a wedged count must
    # not hold up the end of a switch.
    local out; out="$(mktemp "${TMPDIR:-/tmp}/pending-erase.XXXXXX")" || return 0
    ARCHIVE_SKIP_SESSION=none bounded_capture 30 0.2 "$out" "$ac" --backfill --count \
      && n="$(tail -1 "$out" | tr -cd '0-9')"
    rm -f "$out"
  else
    n="$(ARCHIVE_SKIP_SESSION=none "$ac" --backfill --count 2>/dev/null | tail -1 | tr -cd '0-9')"
  fi
  printf '%s' "${n:-}"
}

pending_erase_items() {
  local f="${ERASE_READINESS_REPORT:-$HOME/.local/state/system-config/erase-readiness/report.tsv}"
  local epoch now days kind title cmd
  if [ ! -f "$f" ]; then
    item "Nothing has checked what an erase of this Mac would lose yet (the weekly git-wip-backup agent runs it on Sundays)" \
         "erase-readiness"
    return 0
  fi
  epoch="$(/usr/bin/sed -n '1s/^# erase-readiness \([0-9][0-9]*\).*/\1/p' "$f" 2>/dev/null)"
  now="$(/bin/date +%s)"
  if [ -z "$epoch" ]; then
    item "The erase-readiness report is unreadable" "erase-readiness"
    return 0
  fi
  days=$(( (now - epoch) / 86400 ))
  if [ "$days" -gt "$ERASE_READINESS_STALE_DAYS" ]; then
    item "The erase-readiness report is $days days old: the weekly git-wip-backup agent has not refreshed it, so what follows may be out of date" \
         "erase-readiness"
  fi
  local live
  while IFS=$'\t' read -r kind title cmd; do
    case "$kind" in ''|'#'*|messages-backup) continue ;; esac
    [ -n "$title" ] || continue
    if [ "$kind" = transcripts ]; then
      # Both of the report's transcript titles start with the count.
      live="$(_erase_live_transcripts)"
      case "$live" in
        '') ;;
        0) continue ;;
        *) case "$title" in [0-9]*' Claude session'*) title="$live ${title#* }" ;; esac ;;
      esac
    fi
    # A secret in bundled history is a warning about what IS in Drive, not
    # something an erase would lose.
    case "$kind" in
      git-history) item "Check: $title" "${cmd:-erase-readiness}" ;;
      *) item "Erase would lose: $title" "${cmd:-erase-readiness}" ;;
    esac
  done < "$f"
}
