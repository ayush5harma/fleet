#!/usr/bin/env bash
# Where the Messages backup lands, which attachments it takes, and whether this
# host declares the job at all. Source via:
#   . "$(dirname "$0")/lib/messages.sh"
# (same resolution precedent as scripts/lib/secrets.sh -- see its header.)
#
# ONE definition, because two scripts have to agree on all three:
# messages-backup.sh WRITES the dated copies and pending-setup.sh REPORTS on
# what it wrote. A second copy of the root derivation is a check that silently
# watches a different directory from the one being written -- the failure shape
# scripts/lib/resilience.sh and scripts/lib/filing.sh already exist to prevent.
#
# Both callers source lib/paths.sh and run sc_load_paths before this.

# messages_backup_root: the folder holding the dated copies.
# MESSAGES_BACKUP_DIR overrides (an operator's, and the test hook);
# SC_MESSAGES_BACKUP_DIR is what paths-env.nix renders from flake.nix
# `paths.messagesBackup`, so the "[01] Personal/[05] Media & Chats" spelling
# lives in the flake and nowhere else ("Cloud paths come from `paths` in
# specialArgs -- never re-derive them", CLAUDE.md).
#
# Last resort is a REAL local directory, deliberately not ~/Documents, which is
# a symlink INTO My Drive on this fleet and dangles when Drive is unmounted
# (the trap archive-conversation.sh documents).
messages_backup_root() {
  printf '%s\n' "${MESSAGES_BACKUP_DIR:-${SC_MESSAGES_BACKUP_DIR:-$HOME/.local/state/messages-backup}}"
}

# messages_newest_backup <root>: the newest dated copy, without a trailing
# slash, or nothing at all.
#
# By NAME, never by mtime. The directories are `YYYY-MM-DD`, so a string sort
# IS the date order, and mtime is wrong for the same reason it was wrong for
# the resilience snapshots: a Drive FileProvider mount can restamp a directory
# long after the day it stands for, and the whole point is the date the copy
# ANNOUNCES to whoever reads the backup. /bin/ls by absolute path, because
# pending-setup runs under home-manager's activation PATH where a bare `ls` is
# GNU's.
messages_newest_backup() {
  # shellcheck disable=SC2012
  /bin/ls -1d "$1"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ 2>/dev/null \
    | /usr/bin/sort | /usr/bin/tail -1 | /usr/bin/sed 's#/$##'
}

# messages_backup_mounted <root>: true when the cloud the backup lands on is
# really mounted (or is not a cloud path at all -- a scratch root, the local
# last resort).
#
# THE TEST CANNOT BE `mkdir -p`, AND CANNOT BE `[ -d "$root" ]` EITHER.
# `mkdir -p` SUCCEEDS on an absent FileProvider mount and leaves ordinary local
# directories behind that Drive then refuses to mount over (measured
# 2026-09-20; CLAUDE.md states the consequence in its own words), and a plain
# directory test on the backup folder is satisfied by exactly that mistake --
# which is how the writer's bug could make `pending` report a healthy Mac. So
# the test is the MOUNT ROOT's own "My Drive", the same one claude-hive.sh,
# drive-offload.sh, artifacts-reconcile.sh and the owner's layout migration use, and
# it lives here so the writer and the reporter ask exactly one question.
messages_backup_mounted() {
  case "$1" in
    "$HOME/Library/CloudStorage/"*) ;;
    *) return 0 ;;
  esac
  local _m="${1#"$HOME/Library/CloudStorage/"}"
  [ -d "$HOME/Library/CloudStorage/${_m%%/*}/My Drive" ]
}

# messages_backup_declared: true when this host runs the job.
# SC_MESSAGES_BACKUP is rendered by paths-env.nix from
# `sc.features.messagesBackup`, the same shape as SC_REMOTE_SHELL -- so a host
# that deliberately turns the job off is never nagged about a backup it does
# not want. A paths.env that does not say is a no: the Mac's label is not the
# declaration (until 2026-12-03 the role `personal` stood in for a missing
# key, for a generation older than the key; both Macs render it).
#
# The personal role's module turns the option on because the destination is
# the personal Drive's `[01] Personal` area, which the work Drive does not
# have and which `filing-system` is forbidden to create there
# (.claude/rules/clouds.md).
messages_backup_declared() {
  [ "${SC_MESSAGES_BACKUP:-0}" = 1 ]
}

# messages_is_media <path>: true for a photo or video attachment, the ten
# extensions the backup leaves out of its own copy.
#
# THE EXTENSION SPLIT LIVES HERE AND NOWHERE ELSE. The backup copies every
# attachment that is NOT one of these. The split was made because the
# icloud-to-google-photos pipeline (retired) was to upload the camera roll and
# verify it before anything was reclaimed, so duplicating gigabytes of HEIC and
# MOV into a second Drive folder every few days would have bought nothing and
# cost the sync.
#
# THAT PREMISE NO LONGER HOLDS (off on every host since 2026-10-11, removed
# with c1ef88a, and its Messages source never reached this fleet): these
# attachments have no second copy beyond what the readable export's `-c full`
# carries under its cap. Whether the copy should take them now is the owner's
# decision, still open; the split is unchanged until then.
#
# THIS LIST IS THE PIPELINE'S OWN, COPIED, NOT A SUPERSET OF IT (PR #49
# review). The first version denied thirty extensions where the pipeline's
# `MSG_EXTS` takes ten, and the twenty in between -- 3gp 3g2 avi avif bmp dng
# hevc hif jp2 jpe m2ts mkv mpeg mpg mts qt raw tif tiff webm -- were taken by
# NEITHER side: an MMS video from an Android phone, a scan, a raw file, each
# excluded here because "it belongs to the photo pipeline" and then never
# collected by it. Nothing was ever double-copied, so the error ran in the
# losing direction, which is the one this list is shaped to avoid. The ten are
# `MSG_EXTS` in that project's `lib/messages.sh`; anything else falls to the
# backup, which is the deny list's stated safety direction anyway.
#
# So: an extension nobody anticipated -- a new sticker container, a document
# type Messages grows next year -- is KEPT rather than dropped, and the
# failure mode is a few extra megabytes, never a lost attachment. A file with
# no extension at all is kept for the same reason.
#
# Measured on the personal Mac 2026-09-20 over 1,481 real attachment files: 1,244 match
# here (heic 759, mov 162, jpeg 160, png 105, mp4 21, gif 20, jpg 17) and 237
# do not (pluginpayloadattachment 221, caf 7, pdf 3, html 3, plist 2, csv 1) --
# 20 MB against 3.0 GB, and the real run copied exactly those 237. That census
# happened to contain none of the twenty and no extensionless file, which is
# precisely why the RULE is written down rather than inferred from it.
#
# Case-folded with bash's own `${v,,}`: this runs once per attachment and a
# `tr` per file would be a thousand processes for nothing.
messages_is_media() {
  local _name="${1##*/}" _ext
  case "$_name" in
    *.*) _ext="${_name##*.}" ;;
    # No extension at all -- keep it. Messages stores some payloads that way
    # and a file nothing can identify is exactly the one worth having.
    *) return 1 ;;
  esac
  # The retired photo pipeline's MSG_EXTS, copied: "heic heif jpg jpeg png
  # gif webp mov mp4 m4v". Nothing has to be kept in step with it now.
  case "${_ext,,}" in
    heic|heif|jpg|jpeg|png|gif|webp|mov|mp4|m4v) return 0 ;;
  esac
  return 1
}
