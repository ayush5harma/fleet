#!/usr/bin/env bash
# Where the weekly resilience snapshot lands, and which one is newest.
#
# ONE definition, because two scripts have to agree on it: resilience-backup.sh
# WRITES the snapshot and pending-setup.sh REPORTS on what it wrote. A second
# copy of this derivation is a check that silently watches a different
# directory from the one being written -- the failure shape scripts/lib/filing.sh
# already exists to prevent, where the filing report and the filing sweep had
# to share `past_age` for exactly that reason.
#
# Both callers source lib/paths.sh and run sc_load_paths before this.

# resilience_dest_root: where THIS host's weekly snapshot lands, by what the host
# declares (sc.resilience.destination, SC_RESILIENCE_DEST in paths.env). Until
# 2026-12-03 the role decided: `work` meant the second answer below and every
# other label, or none, the first. The reasons are the destinations' own, which
# is why a role's module sets one as a default (hosts/roles/) and a host of any
# label may choose.
#
#   icloud     the iCloud backups root (resilience_legacy_root), where the weekly
#              backup has always gone and where nothing changed on 2026-11-30.
#              Where the hive is in the Mac's own Google Drive, the
#              backup is deliberately in the OTHER provider: with both in one
#              Drive, one provider's failure or a lost account takes the hive and
#              its only backup together. (The first version of the 2026-11-30 move
#              sent every Mac to its own Drive, which did exactly that to this one.)
#   drive      this Mac's own Drive, the Backups area next to the Git WIP backup
#              (the parent of SC_GIT_WIP_DIR, which flake.nix already numbers per
#              account: [04] on the work Drive). The account boundary is the reason:
#              the personal Apple account is not the place for the corporate Mac's
#              hive, and the work account's data belongs in the work account. With
#              that Drive unmounted the answer is the real local directory.
#   not said   a real local directory, in no cloud. A paths.env older than the
#              variable must not be read as either answer: the iCloud root is
#              the personal Apple account on a Mac an employer owns, and a
#              Drive is the hive's own provider on the other. resilience-backup
#              refuses to write in that case (resilience_dest_declared) and
#              `pending` finds no snapshot there; a switch renders the variable.
#
# RESILIENCE_DIR overrides everything (an operator's, and the test hook).
#
# The work Drive counts as present when its My Drive is mounted even if the Backups
# folder does not exist yet (mkdir -p makes it); with it unmounted the answer is a
# REAL local directory -- deliberately not ~/Documents, which is a symlink INTO My
# Drive on the Drive host (the trap archive-conversation.sh documents), so it
# dangles while the Drive is away.
resilience_dest_root() {
  local root="${RESILIENCE_DIR:-}" wip="${SC_GIT_WIP_DIR:-}"
  if [ -z "$root" ]; then
    case "${SC_RESILIENCE_DEST:-}" in
      drive)
        if [ -n "$wip" ] && { [ -d "$(dirname "$wip")" ] || { [ -n "${SC_MY_DRIVE:-}" ] && [ -d "$SC_MY_DRIVE" ]; }; }; then
          root="$(dirname "$wip")"
        else
          root="$HOME/.local/state/resilience-backup"
        fi ;;
      icloud) root="$(resilience_legacy_root)" ;;
      *) root="$HOME/.local/state/resilience-backup" ;;
    esac
  fi
  printf '%s\n' "$root"
}

# resilience_dest_declared: whether paths.env says where the weekly snapshot
# goes. RESILIENCE_DIR (an operator's own destination, and the tests') needs no
# declaration.
resilience_dest_declared() {
  [ -n "${RESILIENCE_DIR:-}" ] && return 0
  case "${SC_RESILIENCE_DEST:-}" in drive|icloud) return 0 ;; esac
  return 1
}

# resilience_legacy_root: the shared iCloud backups root (`<root>/<host>/<date>/`),
# where both Macs wrote before 2026-11-30. What it is now depends on the declared
# destination (resilience_dest_root):
#   - icloud: it IS the destination (resilience_dest_root), so the
#     normal retention applies and nothing else prunes it. Old snapshots there
#     still carry `mcp-auth.tgz` (OAuth sign-ins, which must not live in a cloud,
#     fleet.md rule 6) until the window pushes them out; `pending` names them.
#   - drive: a repository that is NOT of this host's side (the personal
#     system-config and plans history) is bundled here and not into the work
#     Drive, which is where its bundle went before the snapshot moved; a restore
#     takes it from here. This host's own folder is still pruned by the window it
#     always had (the newest RESILIENCE_KEEP snapshots, and none older than that
#     many weeks), because a Mac that writes less here no longer pushes the old
#     snapshots, and their sign-ins, out by count alone. Another host's folder is
#     never touched.
#
# WHEN THE REST CAN GO (a `drive` host): once it has eight weekly snapshots in its own
# Drive (the retention window), the iCloud copies hold nothing the Drive does not,
# bar the other side's bundles above. Delete the `mcp-auth.tgz` files in them
# first and do not wait; the rest is the owner's to remove by hand.
resilience_legacy_root() {
  printf '%s\n' "${SC_ICLOUD_BACKUPS:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/Documents/[05] Backups}"
}

# resilience_newest_snapshot <root> <host>: the newest dated snapshot directory
# for that host, without a trailing slash, or nothing at all. Newest by mtime,
# the same order resilience-backup's retention prunes by. /bin/ls by absolute
# path: pending-setup runs under home-manager's activation PATH, which resolves
# GNU coreutils, and this must be the BSD one the writer also uses.
resilience_newest_snapshot() {
  # shellcheck disable=SC2012
  /bin/ls -1dt "$1/$2"/*/ 2>/dev/null | /usr/bin/head -1 | /usr/bin/sed 's#/$##'
}

# resilience_repo_side <repo|bare> <path>: whose Drive may hold this repository's
# history -- a side's label, none, unknown or failed, in git_wip_side's words
# (scripts/lib/git-wip.sh: the GitHub owner of its remotes against the owner table
# paths.env carries, SC_GIT_OWNERS, and the owner's own declarations in
# SC_GIT_WIP_SIDES). The ONE question three callers
# put to it -- the weekly bundles, the hive's plans bundle and `fleet doctor` --
# so a repository can never be written by one and judged by another.
#
# THE RULE (PR #222, and its review H1): only this host's role's repositories go to
# this host's cloud. On 2026-11-30 the weekly backup root moved into this Mac's
# own Drive, and the personal system-config repository (it carries the encrypted
# secrets of BOTH Macs) and the personal plans history were bundled into the
# work account's Drive on the work Mac, because nothing asked whose they were.
# Git WIP never did that, and now neither does this.
resilience_repo_side() {
  declare -F git_wip_side >/dev/null 2>&1 \
    || . "$(dirname "${BASH_SOURCE[0]}")/git-wip.sh" 2>/dev/null \
    || { printf unknown; return 0; }
  git_wip_side "$1" "$2" </dev/null 2>/dev/null || printf unknown
}

# resilience_repo_is_own <repo|bare> <path>: 0 only when the repository's side IS
# this host's role. No role declared, "none", "unknown" and "failed" are all no:
# nothing is guessed into a Drive, and the bundle goes to the legacy root instead.
# The role is read through git_wip_role, which answers nothing for a role that
# is itself one of those words: with SC_ROLE='unknown' every repository of
# unknown owner would otherwise be this host's own (PR #349 review).
resilience_repo_is_own() {
  (
    declare -F git_wip_role >/dev/null 2>&1 \
      || . "$(dirname "${BASH_SOURCE[0]}")/git-wip.sh" 2>/dev/null \
      || exit 1
    role="$(git_wip_role)"
    [ -n "$role" ] && [ "$(git_wip_side "$1" "$2" </dev/null 2>/dev/null || printf unknown)" = "$role" ]
  )
}

# resilience_newest_with <root> <host> <file>: the newest snapshot of that host
# which holds <file> (not empty), without a trailing slash, or nothing.
resilience_newest_with() {
  local d
  # shellcheck disable=SC2012
  while IFS= read -r d; do
    [ -s "${d%/}/$3" ] && { printf '%s\n' "${d%/}"; return 0; }
  done < <(/bin/ls -1dt "$1/$2"/*/ 2>/dev/null)
  return 0
}
