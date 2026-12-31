#!/usr/bin/env bash
# Report the manual steps this machine still needs — the things no rebuild can
# do: interactive logins, 2FA, browser consent, and deliberate arming gates.
#
# Printed at the END of every `nix-switch` (hosts/common/activation.nix, run as
# the user) and available on its own as `pending`.
#
# THREE RULES, because this runs on every single switch:
#   1. FAST and NETWORK-FREE. Local checks only: nothing here boots or starts
#      a device or a service, and a helper that could wait is bounded.
#   2. SILENT WHEN THERE IS NOTHING TO SAY. A healthy machine prints nothing.
#   3. ALWAYS exit 0. A reminder must never fail a rebuild.
#
# Add a check here rather than leaving a step in a commit message or a session
# transcript: anything needing a human is invisible the moment that session ends.

set -uo pipefail

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# sc_fleet_scripts, sc_fleet_file, sc_lock_node: fleet's own files, which a
# flake of your own does not hold.
# shellcheck disable=SC1091
. "$_LIBDIR/checkout-layout.sh"
. "$_LIBDIR/proc.sh"
# git_stored: a merge-base that ignores replace refs and grafts.
# shellcheck disable=SC1091
. "$_LIBDIR/git-stored.sh"
# sc_override_pane: the pane name Accessibility grants sit under on this macOS.
# shellcheck disable=SC1091
. "$_LIBDIR/privacy-pane.sh"
# counts_read: the filing counts file is `key<TAB>value` DATA and is never
# sourced -- see scripts/lib/filing.sh for what sourcing it cost.
# shellcheck disable=SC1091
. "$_LIBDIR/filing.sh"
# pam_refused: the sudo_local load test the activation guard runs.
# shellcheck disable=SC1091
. "$_LIBDIR/pam-load.sh"
# resilience_dest_root / resilience_newest_snapshot: the same definition
# resilience-backup.sh WRITES with, so this can never report on another dir.
# shellcheck disable=SC1091
. "$_LIBDIR/resilience.sh"
# messages_backup_root / messages_newest_backup / messages_backup_declared:
# likewise the definitions messages-backup.sh writes with.
# shellcheck disable=SC1091
. "$_LIBDIR/messages.sh"
# act_class / act_hint / $ACT_WARN_FILE: the steps the last switch could not
# run, and the table that classifies them.
# shellcheck disable=SC1091
. "$_LIBDIR/activation-steps.sh"
# pending_erase_items: the erase-readiness report's findings (issue #210).
# shellcheck disable=SC1091
. "$_LIBDIR/pending-erase.sh"
# claude_auth_*: the names and files of this host's Claude login snapshots,
# shared with claude-auth, restore-secrets (which writes them) and
# claude-launch.
# shellcheck disable=SC1091
. "$_LIBDIR/claude-auth.sh"
# da_report: the protected folders the enabled features need and what macOS
# answers for them, from the same table the switch and grant-fda read.
# shellcheck disable=SC1091
. "$_LIBDIR/disk-access.sh"
# mesh_load / mesh_state: what the private-network clients say, bounded.
# shellcheck disable=SC1091
. "$_LIBDIR/mesh.sh"
unset _LIBDIR

sc_seed_path
sc_load_paths

BUF="$(mktemp)"; N=0
trap 'rm -f "$BUF"' EXIT

# Colour only when stdout is a terminal — a switch sometimes pipes this
# through `tee` or a log, and raw escape codes there are noise, not signal.
if [ -t 1 ]; then
  _CYAN=$'\033[36m'; _BOLD=$'\033[1m'; _DIM=$'\033[2m'; _RESET=$'\033[0m'
else
  _CYAN=""; _BOLD=""; _DIM=""; _RESET=""
fi

item() {  # item <title> <command>
  N=$((N+1))
  printf '  %s%s %s%s\n      %s$ %s%s\n' "$_BOLD" "●" "$1" "$_RESET" "$_DIM" "$2" "$_RESET" >>"$BUF"
}

# feat_on <toggle>...: every named sc.features toggle is on. Each item below
# that only a toggle brings (a tool, an agent, an account) asks for it first,
# so a Mac that never turned the feature on is not told to set it up (a review
# of the public page, 2026-12-12: the `minimal` preset printed gcloud, two
# Claude logins and the menubar apps at the end of every switch). Only the
# toggles paths.env lists in SC_FEATURES_OFF can be asked here; the ones with a
# line of their own (SC_REMOTE_SHELL, SC_CODEX_CLI, SC_MESSAGES_BACKUP, ...)
# are read from it, as the items for them always were.
feat_on() {
  local f
  for f in "$@"; do
    sc_feature_off "$f" && return 1
  done
  return 0
}

# ── The declared account ─────────────────────────────────────────────────────
# flake.nix's `username`, rendered as SC_USERNAME. Every path the flake
# computes is built from it and home-manager owns that home directory, so a
# session running as anyone else is writing user state nothing will manage.
[ -n "${SC_USERNAME:-}" ] && [ "$(id -un)" != "$SC_USERNAME" ] && \
  item "This is the '$(id -un)' account, but the flake declares '$SC_USERNAME' — every path it computes is built from that name" \
       "run as $SC_USERNAME (or change 'username' in flake.nix and switch)"

# ── Protected folders ────────────────────────────────────────────────────────
# Several later steps misbehave quietly when macOS refuses them a folder, so
# it goes first. Each needed folder is asked (lib/disk-access.sh), not "is
# Full Disk Access on": since macOS 27.3 a grant can be limited to chosen
# folders (reported), and nothing is said when everything needed is readable.
# Where nobody can answer a prompt (a hook, or the run at the end of a switch,
# which sets DA_ATTENDED=0) the folders macOS may ask about are not opened and
# are listed as that. A folder is named by its label: these lines are logged,
# and a cloud folder's path holds the account's address.
_da="$(da_report)"
_da_held=""
while IFS="$(printf '\t')" read -r state label skipped _; do
  case "$state" in
    refused) item "macOS refuses this terminal $label -- skipped: $skipped" "grant-fda" ;;
    unanswered) item "macOS did not answer for $label (a privacy prompt may be waiting); the folders after it were not asked about" "grant-fda --check" ;;
    unchecked) _da_held="${_da_held:+$_da_held, }$label" ;;
  esac
done <<< "$_da"
[ -z "$_da_held" ] || item "Protected folders not checked from here: $_da_held" "grant-fda --check    # in a terminal"
unset _da _da_held state label skipped

# ── Claude Code itself ───────────────────────────────────────────────────────
# sc.features.claudeCode sets Claude Code up (settings, hooks, the launcher);
# the program is installed by tools-update, which is a toggle of its own
# because it installs outside Nix. The `recommended` preset takes the first
# and not the second, so such a Mac has a launcher for a program that is not
# there, and until this item nothing said so (a review of the public page,
# 2026-12-12). No item when either is off the table: claudeCode off, or a
# `claude` anywhere on PATH, however it got there. PENDING_CLAUDE_BIN names
# the program for test/pending/claude-missing.sh.
if ! sc_feature_off claudeCode; then
  _cb="${PENDING_CLAUDE_BIN-$(command -v claude 2>/dev/null || true)}"
  [ -n "$_cb" ] || { [ -x "$HOME/.local/bin/claude" ] && _cb="$HOME/.local/bin/claude"; }
  if [ -z "$_cb" ] || [ ! -x "$_cb" ]; then
    if sc_feature_off toolsUpdate; then
      item "Claude Code is set up but not installed: sc.features.toolsUpdate is off, so nothing here installs it" \
           "set sc.features.toolsUpdate = true and switch    # or install Claude Code yourself (claude.com/claude-code)"
    else
      item "Claude Code is set up but not installed yet" "tools-update"
    fi
  fi
  unset _cb
fi

# ── Claude Code's privacy grants ─────────────────────────────────────────────
# `claude-tcc` keeps launches on Anthropic's
# signed bundle identity so a grant covers every later version, and what remains
# is the one click per service SIP will never let a script do. Read from the
# SYSTEM database, which macOS refuses to a terminal without the whole of Full
# Disk Access whatever its mode says (measured 2026-09-12, scripts/lib/
# disk-access.sh): claude-tcc then reports no grants, and nothing is listed.
# Where sessions inside tmux start in an identity app, claude-tcc reports the
# app's rows in place of Anthropic's (its pane_app), and the item names it.
# ONE LINE PER KIND (2026-09-07: was a line per grant plus a line per stale
# row, six of ten items on a healthy Mac). Grants macOS 27 cannot read back
# are not listed: a step nobody can verify is not a step.
if feat_on claudeCode && command -v claude-tcc >/dev/null 2>&1; then
  tcc_missing=""; tcc_who=""; tcc_stale=""; tcc_open=""; tcc_dead=0
  # Bounded (2026-09-20): in the fresh-Mac guest this read hung `pending` for
  # 35 minutes and with it the proof; a privacy check that cannot answer in
  # 20 s reports nothing rather than holding a switch.
  _tcc_out="$(/usr/bin/mktemp -t pending-tcc)"
  bounded_capture 20 1 "$_tcc_out" claude-tcc status --porcelain || :
  while IFS="$(printf '\t')" read -r state label who anchor pane; do
    case "$state" in
      # `unasked` (Sending keystrokes never asked) is not here on purpose:
      # claude-tcc lists it, but only Claude Code's own computer use raises
      # that prompt, so no remedy printed here could clear it.
      missing|denied) tcc_missing="${tcc_missing:+$tcc_missing, }$label ($state for $who)"
                      case " and $tcc_who and " in *" and $who and "*) ;; *) tcc_who="${tcc_who:+$tcc_who and }$who" ;; esac
                      [ -n "$tcc_open" ] || tcc_open="open \"x-apple.systempreferences:com.apple.preference.security?$anchor\"    # $pane" ;;
      # A path-keyed row carries its auth_value where a grant row carries its
      # client. Only an ALLOWED stale row is a grant the next update takes
      # away; a denied one grants nothing (both of the work Mac's, 2026-10-07)
      # and naming it would be a nag no click is ever needed for.
      stale)          [ "$who" = 2 ] && tcc_stale="${tcc_stale:+$tcc_stale, }${label##*/}" ;;
      # A row whose binary is GONE (2026-09-20): it grants nothing and macOS
      # offers no way to delete it -- `tccutil reset SERVICE <path>` answers
      # "No such bundle identifier ... -10814" because it resolves its
      # argument through LaunchServices, and SIP blocks writing TCC.db even as
      # root. So this is a CLICK, and the count is what a human needs;
      # `claude-tcc prune` lists them and opens the pane.
      #
      # ONLY Claude's own version rows are counted, and that is the difference
      # between a step and a nag (PR review). Every nixpkgs bump retires the
      # MCP children's `/nix/store/…/bin/{node,bash}` and mints another dead
      # row, so counting those would give `pending` a permanent, growing item
      # whose cause this flake itself keeps generating -- against rule 2 of
      # this script's own header. The version rows are finite: the launcher
      # stops new ones being written and the clicks end. `claude-tcc prune`,
      # which a human runs deliberately, still lists every one of them.
      dead)           case "$label" in
                        */claude/versions/*) tcc_dead=$((tcc_dead + 1)) ;;
                      esac ;;
    esac
  done < "$_tcc_out"
  rm -f "$_tcc_out"
  # Named by the client each row belongs to: the line used to say "headless
  # identity" whichever client it was.
  case "$tcc_who" in *" and "*) tcc_verb=lack ;; *) tcc_verb=lacks ;; esac
  [ -n "$tcc_missing" ] && item "$tcc_who $tcc_verb a privacy grant: $tcc_missing" \
       "claude-tcc grant    # opens each pane; or: $tcc_open"
  [ -n "$tcc_stale" ] && item "Privacy rows keyed to a path the next update replaces (remove them with the pane's '-' button): $tcc_stale" \
       "claude-tcc status"
  [ "$tcc_dead" -gt 0 ] && item "$tcc_dead dead privacy row(s) name a Claude Code build that no longer exists; only the pane's '-' button removes one (prune lists the /nix/store ones too, which every nixpkgs bump makes more of)" \
       "claude-tcc prune"
  unset tcc_missing tcc_who tcc_verb tcc_stale tcc_open tcc_dead

  # A launch that cannot use the per-version bundle falls back and says so on a
  # stderr the launchers drop, so this is where it is heard.
  _tcc_out="$(/usr/bin/mktemp -t pending-tcc)"
  bounded_capture 10 1 "$_tcc_out" claude-tcc fallback || :
  while IFS="$(printf '\t')" read -r version since why; do
    [ -n "$why" ] || continue
    item "Claude Code $version does not run from its own bundle since $since ($why), so a running session can lose its privacy grants when Claude Code updates" \
         "claude-tcc status    # or end the experiment: rm ~/.config/system-config/claude-bundles"
  done < "$_tcc_out"
  rm -f "$_tcc_out"
  unset version since why
fi

# ── The first switch of a fresh Mac leaves things for a second one ──────────
# (audit 2026-09-07, widened 2026-09-12.) There is no item for a switch that
# could not decrypt secrets.env.age any more: generate-mcp-config.sh reads no
# secret (2026-11-30), so no config holds a placeholder and nothing writes the
# mcp-config.secrets-missing marker; the generator removes a stale one. The
# GitHub and Prometheus servers read their tokens at launch through
# mcp-secret-launcher, and `secrets-doctor` says whether they resolve.
# The last secrets read by a switch (lib/secrets.sh, secrets_record). A key
# that is not usable here yet left ~/.kube/config and working MCP configs as
# they were; a wrong or damaged key or file stops every switch at
# preActivation's secrets-decrypt until it decrypts (or the gate's override
# file exists). A missing key is the age-key item below, so rc 1 is not
# repeated here.
sec_status="$(cat "${SECRETS_STATUS_FILE:-$HOME/.cache/system-config/secrets.status}" 2>/dev/null || true)"
# The repository's ciphertext, where restore-secrets looks for it (lib/secrets.sh).
_sec_enc="${SC_SYSTEM_REPO:-/nonexistent}/secrets.env.age"
case "$sec_status" in
  "unavailable rc=1"|"") ;;
  none)
    item "No secrets.env.age in ${SC_SYSTEM_REPO:-the repository}: this Mac keeps no secrets, so nothing was restored. To keep some (a kubeconfig, tokens for MCP servers), start the file; if this repository should already have one, pull it" \
         "secrets-init && secrets-edit    # then commit secrets.env.age; the key stays out of the repository" ;;
  "unavailable rc=8")
    item "The last switch could not open the age key (rc=8: it is there, but its permissions or a privacy denial refused the read): ~/.kube/config and the MCP configs were left as they were" \
         "secrets-doctor    # it names the key: fix its owner or mode (ls -lO), then nix-switch --no-update" ;;
  unavailable*)
    item "The last switch could not read secrets.env.age (${sec_status#unavailable }: the ciphertext is missing, iCloud has not delivered the age key, or the read timed out): ~/.kube/config and the MCP configs were left as they were" \
         "secrets-doctor && nix-switch --no-update" ;;
  *)
    item "secrets.env.age does not decrypt on this Mac (${sec_status#failed }: 4 = the age key here does not match the file, 9 = the key or the file is damaged, 5 = it decrypted to nothing, 3 = no age binary); switches stop at the secrets check until it does" \
         "secrets-doctor    # then copy the right age key from the other Mac; meanwhile: sudo touch /var/db/system-config/secrets-gate.off" ;;
esac
unset sec_status

# ── Google Drive for Desktop ────────────────────────────────────────────────
# The work account mounts on both Macs and the personal one on the personal Mac only
# (the owner's decision, 2026-10-07: "personal only should be mounted on
# the personal Mac"), and every Drive-shaped step is gated on the mount and skipped with
# a note while it is absent -- the hive, the artifacts tree, the conversation
# archive, and on the work host the whole filing tree. The mount is a
# FileProvider path, so its existence IS the sign-in: a fresh Mac where Drive
# was never opened is silently missing all of it, which is what the 2026-09-12
# review found had no line here at all. Never create anything at these paths
# to "check" them: a real local directory is one Drive then refuses to mount
# over.
# This host's own account and the work one, deduped: on the work host the two
# are the same account. SC_PERSONAL_MY_DRIVE is deliberately not checked: on
# the personal Mac it IS this host's own, and on the work Mac it never mounts, so naming
# it there would be an item no switch and no sign-in is meant to clear.
#
# The registry always names an account, so naming one is no declaration that
# Drive is wanted: the mount is only asked for when something this Mac turned
# on writes to it (a Mac on the `minimal` preset needs no Drive, and was told
# to sign in on every switch). Claude Code is not on that list: its archive
# hook falls back to a local folder, so it does not need the mount.
drive_wanted() {
  feat_on claudeHive || feat_on filing || feat_on downloadsSweep \
    || [ "${SC_MESSAGES_BACKUP:-0}" = 1 ] || [ "${SC_ICLOUD_MIRROR:-0}" = 1 ] \
    || [ "${SC_RESILIENCE_DEST:-}" = drive ] \
    || [ -n "${SC_DOCUMENTS_TARGET:-}${SC_DESKTOP_TARGET:-}" ]
}
drive_missing=""
for _pair in "${SC_DRIVE_ACCOUNT:-}|${SC_MY_DRIVE:-}" \
             "${SC_WORK_ACCOUNT:-}|${SC_WORK_MY_DRIVE:-}"; do
  _acct="${_pair%%|*}"; _dir="${_pair#*|}"
  drive_wanted || continue
  { [ -n "$_dir" ] && [ ! -d "$_dir" ]; } || continue
  case ",$drive_missing," in *",$_acct,"*) continue ;; esac
  drive_missing="${drive_missing:+$drive_missing,}${_acct:-unnamed account}"
done
[ -n "$drive_missing" ] && \
  item "Google Drive for Desktop is not mounted for ${drive_missing//,/ and } — every Drive-gated step is skipped (the Claude hive, the artifacts tree, the archive, the Finder tree)" \
       "open -a 'Google Drive'    # sign into the account(s) named, keep Stream mode; then: nix-switch --no-update"
unset drive_missing _pair _acct _dir

# ── The second switch a fresh Mac needs ─────────────────────────────────────
# Drive is mounted but the switch that would use it has not run: claude-hive
# links the brain once the mount exists, so an unlinked ~/.claude/rules with
# the mount present means no switch has happened since Drive arrived. NOT a
# bare `nix-switch`: that also runs `nix flake update` and a Determinate
# upgrade, and a machine still being set up should first prove itself on what
# the checkout pins. Deliberately NOT also keyed on ~/Documents: the
# filing-tree item below already carries that one, and one human step must
# produce exactly one line.
if feat_on claudeHive && [ -d "${SC_MY_DRIVE:-/nonexistent}" ] && [ -n "${SC_HIVE_DIR:-}" ]; then
  case "$(readlink "$HOME/.claude/rules" 2>/dev/null)" in
    "$SC_HIVE_DIR"/*) ;;
    *) item "Google Drive is mounted but no switch has picked it up yet: the Claude hive is not linked (memory, rules, plans)" \
            "nix-switch --no-update    # builds exactly what the checkout pins" ;;
  esac
fi

# ── Safari web apps the switch writes (2026-10-26) ──────────────────────────
# The host layer declares them (sc.safariWebApps) and hosts/common/defaults.nix
# pins each right after Safari;
# scripts/safari-web-apps.sh writes the bundle and the LaunchServices record
# that lets it launch (a bundle whose record does not name its CDHash is
# refused with kLSNoExecutableErr). Two things can still be wrong after a
# switch, each named here: no bundle (the write was skipped: the app was open,
# or a step failed, and the switch output says which), or a record that does
# not match the bundle on disk, which is checked against the UUID the bundle
# itself carries, so it answers "will this open" rather than "is it ours".
# SAFARI_WEB_APPS_TSV is the test's fixture (test/safari-web-apps/pending.sh).
_wa_tsv="${SAFARI_WEB_APPS_TSV:-/etc/system-config/safari-web-apps.tsv}"
_wa_hashes="$HOME/Library/Application Support/com.apple.LaunchServicesTemplateApp.dv/HashesV1"
if [ -r "$_wa_tsv" ]; then
  # `|| [ -n ... ]` keeps a last line with no newline; the Nix-rendered file
  # always ends in one, a hand-made test fixture may not.
  while IFS=$'\t' read -r _wa_name _wa_url _wa_rest || [ -n "$_wa_name" ]; do
    _wa_url="${_wa_url%$'\r'}"
    [ -n "$_wa_name" ] && [ -n "$_wa_url" ] || continue
    _wa_app="$HOME/Applications/$_wa_name.app"
    if [ ! -d "$_wa_app" ]; then
      item "Safari web app \"$_wa_name\" is not on this Mac: its Dock tile beside Safari shows a \"?\"" \
           "nix-switch --no-update    # writes it; its output names any reason it could not"
      continue
    fi
    _wa_uuid="$(/usr/bin/plutil -extract LSTemplateApplicationParameters.TemplateAppUUID raw "$_wa_app/Contents/Info.plist" 2>/dev/null)"
    _wa_have="$(/usr/bin/codesign -dvvv "$_wa_app" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')"
    _wa_rec="$(/usr/bin/plutil -extract uniquehash raw "$_wa_hashes/$_wa_uuid.plist" 2>/dev/null \
      | /usr/bin/base64 -D 2>/dev/null | /usr/bin/xxd -p | /usr/bin/tr -d '\n')"
    # The CDHash is the one stored in the signature; --verify is what sees a
    # file edited after signing.
    [ -n "$_wa_have" ] && [ "$_wa_have" = "$_wa_rec" ] \
      && /usr/bin/codesign --verify "$_wa_app" >/dev/null 2>&1 && continue
    item "Safari web app \"$_wa_name\" will not open: macOS has no launch record matching its bundle" \
         "nix-switch --no-update    # rewrites the bundle and its record; quit the app first if it is open"
  done < "$_wa_tsv"
fi
unset _wa_tsv _wa_hashes _wa_name _wa_url _wa_rest _wa_app _wa_uuid _wa_have _wa_rec

# ── Session transcripts still on this Mac only (2026-09-20) ─────────────────
# The switch's own --archive-backfill drive job (hosts/common/home/claude.nix) clears
# these, but it can only write when this host's Drive is MOUNTED -- with the
# mount absent the worker falls back to a local directory, which is no
# durability at all, so the arrears keep growing invisibly. Gated on exactly
# that: the count is reported only while the Drive is away, and a Mac whose
# sessions are all archived reports nothing either way.
#
# Bounded through bounded_capture rather than run_bounded, because the answer
# IS the subprocess's stdout (the trap `pending` learned on 2026-09-20 when a
# check that read a subprocess had no bound and sat 35 minutes inside it).
#
# 60 s, not 20 (PR #51 review, finding 4): the survey spawns about three
# processes per candidate -- two stats, a ledger grep, and for a pending one a
# `head | jq | jq` to read its cwd -- so a Mac with a few hundred session
# files is a few hundred process spawns, and a 20 s ceiling would have turned
# a slow-but-healthy survey into a silently missing item.
#
# `tail -1` before the digit strip, for the same reason (finding 4):
# bounded_capture merges stderr into the same file, so ANY digit on stderr --
# a jq warning, a shell diagnostic naming a line number -- would have been
# concatenated onto the count and reported an arrears of 1234106 rather than
# 106. The count is the script's last line by construction.
if feat_on claudeCode && drive_wanted && [ ! -d "${SC_MY_DRIVE:-/nonexistent}" ] \
   && [ -x "$HOME/.local/bin/archive-conversation" ]; then
  _ab_tmp="$(mktemp)"
  if bounded_capture 60 1 "$_ab_tmp" \
       "$HOME/.local/bin/archive-conversation" --backfill --count >/dev/null 2>&1; then
    _ab_n="$(tail -1 "$_ab_tmp" | tr -dc '0-9')"
    [ -n "$_ab_n" ] && [ "$_ab_n" -gt 0 ] && \
      item "$_ab_n Claude session transcript(s) are still only on this Mac: the archive needs this host's Drive, and it is not mounted" \
           "open -a 'Google Drive'   # then: archive-conversation --backfill"
  fi
  rm -f "$_ab_tmp"
  unset _ab_tmp _ab_n
fi

# ── Extra checks a host layer installs (2026-12-04) ─────────────────────────
# A module that owns a check of its own links an executable into this
# directory (home-manager: home.file) instead of this file naming it. Each
# runs bounded (10 s) with the same environment, writes nothing, and prints
# one item per line as `<title><TAB><command>`; a non-zero exit, a timeout or
# a line without both fields is ignored, so a broken extra check can never
# fail or hide a built-in one. The first user is a host's own private module.
_px_dir="${PENDING_EXTRA_DIR:-$HOME/.config/system-config/pending.d}"
if [ -d "$_px_dir" ]; then
  for _px in "$_px_dir"/*; do
    [ -f "$_px" ] && [ -x "$_px" ] || continue
    _px_out="$(mktemp)"
    if bounded_capture 10 1 "$_px_out" "$_px" >/dev/null 2>&1; then
      while IFS="$_ACT_TAB" read -r _px_title _px_cmd; do
        [ -n "$_px_title" ] && [ -n "$_px_cmd" ] && item "$_px_title" "$_px_cmd"
      done < "$_px_out"
    fi
    rm -f "$_px_out"
  done
fi
unset _px_dir _px _px_out _px_title _px_cmd

# ── The weekly resilience snapshot's hive tar (2026-09-20) ──────────────────
# The hive is the only copy of this machine's Claude memory outside one Drive
# account, and its tar failed in EVERY weekly snapshot from 2026-07-26 to
# 2026-09-20 -- a 124-byte empty archive that an `ls` of the snapshot reads as
# present -- while the run logged "COMPLETED WITH WARNINGS" and nothing said so
# for eight weeks. The cause is TCC: the launchd agent's program is /bin/sh,
# which has no Full Disk Access, so it cannot read the Drive FileProvider mount
# (measured; scripts/resilience-backup.sh carries the probe). Nothing a rebuild
# can do fixes that, which is exactly what belongs here.
#
# SIZE ONLY, never a read: the snapshot lives in iCloud, and faulting a dataless
# stub in can block for ever (the rule the SSH restore follows).
# /usr/bin/stat by absolute path, because this runs under
# home-manager's activation PATH where a bare `stat` is GNU's and -f means
# "filesystem status".
#
# The floor is 512 bytes. It only has to tell the STUB shape from a real
# archive -- the script's own "at least one entry that is not a directory"
# check is the actual gate, and this cannot run that without reading a file
# that may be an iCloud stub. The five real broken archives measured 118-194
# bytes; a deliberately tiny but GOOD hive (22 files) tars to 1,667, which the
# first 4 KiB floor called empty (PR #40 review). Only reachable on a fresh Mac
# with a nearly empty hive -- which is exactly the Mac where a wrong "needs one
# hand-run" is most confusing.
# A paths.env that does not say where the weekly snapshot goes (it is older
# than the scripts beside it, or the word is not a destination): the backup
# refuses to write, and this is the one place that says so. Its log line is no
# verdict on purpose, and with nothing declared there is no cloud to look for a
# snapshot in, so the checks below have nothing to judge (2026-12-03).
_res_snap=""
if sc_feature_off backups; then
  :   # sc.features.backups is off: no weekly snapshot is meant to exist
elif resilience_dest_declared; then
  _res_root="$(resilience_dest_root)"
  _res_snap="$(resilience_newest_snapshot "$_res_root" "$(sc_host)")"
else
  item "The weekly resilience backup refuses to run: paths.env does not say where this host's weekly snapshot goes (SC_RESILIENCE_DEST is missing or is no destination), and no cloud is guessed" \
       "nix-switch    # renders it from sc.resilience.destination (icloud or drive)"
fi
if [ -n "$_res_snap" ]; then
  _res_hive="$_res_snap/claude-hive.tgz"
  _res_size=0
  [ -f "$_res_hive" ] && _res_size="$(/usr/bin/stat -f%z "$_res_hive" 2>/dev/null || echo 0)"
  # The WEEKLY run's own verdict, for a failure that was NOT the hive (a
  # bundle, mcp-auth, claude-settings). It must be the last VERDICT line, not
  # the last line: the switch's --hive-only pass appends to this same log on
  # every switch and runs before `pending` in that switch, so `tail -1` was
  # always a `--hive-only` line and this branch was dead from the first switch
  # onward -- confirmed against the live log, which held a real
  # `resilience-backup: FAILED` verdict that nothing reported (PR #40 review).
  # The two runs' verdicts are distinguishable by construction: the weekly one
  # writes `resilience-backup: <verdict>`, the switch's writes
  # `resilience-backup --hive-only: ...`, so this pattern matches only the
  # weekly one.
  # AND the switch's OWN last pass, because a good-but-STALE tar hides a hive
  # failure from the size check above (final review, measured): with a good tar
  # already in the newest snapshot, a hive that changes and then becomes
  # unreadable leaves --hive-only logging FAILED while the size check happily
  # passes on the OLD tar, so the off-machine copy silently stops tracking
  # changes until the next weekly snapshot arrives without one -- up to a week,
  # or for ever if the agent is not running. This line self-clears: the next
  # pass that packs or finds the hive unchanged writes a later --hive-only line,
  # and an absent hive is a SKIP rather than a FAILED, so a fresh Mac with no
  # Drive yet stays quiet.
  _res_log="$HOME/.cache/system-config/resilience-backup.log"
  _res_last=""; _res_hive_last=""
  if [ -f "$_res_log" ]; then
    _res_last="$(/usr/bin/grep -E 'resilience-backup: (OK|FAILED)' "$_res_log" 2>/dev/null | /usr/bin/tail -1)"
    _res_hive_last="$(/usr/bin/grep -F 'resilience-backup --hive-only:' "$_res_log" 2>/dev/null | /usr/bin/tail -1)"
  fi
  if [ "${_res_size:-0}" -lt 512 ]; then
    if [ -f "$_res_hive" ]; then _res_why="is ${_res_size} bytes (empty) in"; else _res_why="is missing from"; fi
    item "The weekly resilience snapshot has no usable copy of the Claude hive: claude-hive.tgz $_res_why $(basename "$_res_snap") -- the launchd agent cannot read the Drive mount (TCC, and a shell script that launchd starts can never be granted it), so the SWITCH fills that tar in; seeing this means no switch has completed since that snapshot" \
         "resilience-backup --hive-only    # or just run nix-switch, which does this"
  else
    # THE HIVE-ONLY FORM IS NOT NEWS, and must be matched FIRST (a `case` takes
    # the first matching pattern). On this fleet the weekly run's hive tar fails
    # every Sunday BY CONSTRUCTION -- the agent cannot read the Drive mount, and
    # the switch's --hive-only pass is what fills that tar in -- so reporting a
    # bare "the weekly run FAILED, go and re-run it" would fire on every switch
    # of both Macs for ever, with a false explanation ("the hive tar is good, so
    # something else failed") and the hand-run this whole change abolished. The
    # hive's real state is judged above, by the snapshot's own size, which is
    # authoritative because the switch keeps that tar current (PR #40 delta
    # review; the suite asserts both halves).
    case "$_res_last" in
      # The PARENTHESISED form is the writer saying "every part that failed is
      # one the SWITCH makes, and pending judges each on its own evidence" --
      # the hive by the snapshot's own size above, the Messages copy by its own
      # dated folder below. It was literally "(claude-hive)" until the Messages
      # backup joined that set on 2026-09-20; matching the punctuation rather
      # than the one name is what keeps the two scripts' contract to one rule.
      *"resilience-backup: FAILED ("*) : ;;
      *"resilience-backup: FAILED"*)
        # Name the PARTS rather than claiming the hive was fine: on this fleet
        # claude-hive is in every bracket list, so "failed on something other
        # than the hive" asserted something false while firing for a good
        # reason (final review). The list is `FAILED [a b c]`.
        _res_parts="$(printf '%s' "$_res_last" | /usr/bin/sed -n 's/.*FAILED \[\([^]]*\)\].*/\1/p')"
        item "The last weekly resilience-backup run FAILED on: ${_res_parts:-see the log}${_res_parts:+ (claude-hive in that list is expected -- the switch packs that one)} -- read the reason and re-run it" \
             "tail -20 ~/.cache/system-config/resilience-backup.log; resilience-backup" ;;
    esac
    # The switch's own pass, when its last word was a failure (see above).
    case "$_res_hive_last" in
      *"--hive-only: FAILED"*)
        item "The switch's own hive pass FAILED on its last run, so the snapshot's claude-hive.tgz is good but STALE -- it no longer matches the hive. Usually the Drive mount was unreadable from that context" \
             "resilience-backup --hive-only    # re-run it; the log says why it could not read the hive" ;;
    esac
  fi
fi
unset _res_root _res_snap _res_hive _res_size _res_log _res_last _res_hive_last _res_parts _res_why

# ── Sign-ins still in the legacy iCloud snapshots (2026-11-30) ───────────────
# Until 2026-11-30 every weekly snapshot carried mcp-auth.tgz, the OAuth sign-ins
# of every MCP server, in the shared iCloud. The backup stopped taking them (a
# sign-in is repeated by hand, a leaked one is an incident) but also stopped
# pruning that root, so they would have stayed for ever; resilience-backup now
# prunes this host's folder there by the window it always had, and this names
# them for as long as any remains. THIS host's folder only: the other Mac names
# its own. Names only, never a read, bounded because iCloud is a FileProvider.
_mt_root="$(resilience_legacy_root)"; _mt_host="$(sc_host)"; _mt_n=0
if [ -d "$_mt_root/$_mt_host" ]; then
  _mt_out="$(mktemp)" && bounded_capture 20 1 "$_mt_out" /usr/bin/find "$_mt_root/$_mt_host" -maxdepth 2 -name mcp-auth.tgz \
    && _mt_n="$(/usr/bin/grep -c 'mcp-auth.tgz$' "$_mt_out" 2>/dev/null || true)"
  rm -f "$_mt_out"
fi
case "$_mt_n" in ''|*[!0-9]*) _mt_n=0 ;; esac
if [ "$_mt_n" -gt 0 ]; then
  item "$_mt_n old resilience snapshot(s) for $_mt_host in iCloud still hold mcp-auth.tgz: the OAuth sign-ins of every MCP server, which the backup stopped taking on 2026-11-30 because they must not live in a cloud. resilience-backup removes each with its snapshot as the retention window passes; remove them now" \
       "/usr/bin/find \"$_mt_root/$_mt_host\" -maxdepth 2 -name mcp-auth.tgz -delete"
fi
unset _mt_root _mt_host _mt_n _mt_out

# ── The Messages backup (2026-09-20) ────────────────────────────────────────
# Same class of problem as the hive tar, and reported the same way: reading
# ~/Library/Messages is TCC-gated, the weekly launchd agent has no Full Disk
# Access and never can (it is a shell script that launchd starts), so the copy is made by the
# switch -- and a copy that has stopped being made is invisible unless
# something says so. Seeing this means no switch has completed in over a week,
# or the terminal that ran the last one did not hold the grant.
#
# NAMES ONLY, never a read: the dated directories live in a Drive
# FileProvider mount and this must stay fast and local. The age comes from the
# directory's own NAME (`YYYY-MM-DD`), which is also how the writer prunes, so
# a restamped mtime on a cloud mount cannot make a stale copy look fresh.
#
# Eight days, not seven: a weekly cadence plus a Mac that spent the weekend
# asleep is normal, and a report that fires on the eighth day of a healthy
# fortnight is one a human learns to ignore.
if messages_backup_declared; then
  _mb_root="$(messages_backup_root)"
  _mb_src="${MESSAGES_SOURCE_DIR:-$HOME/Library/Messages}"
  # Only judge a Mac that HAS Messages data and a mounted destination. A fresh
  # Mac before its first sign-in, or one whose Drive is not mounted yet, is not
  # a Mac with a stale backup.
  #
  # The mount test is the shared one, NOT a directory test on the backup folder
  # (PR #49 review): `mkdir -p` succeeds on an absent FileProvider mount, so a
  # writer without the guard leaves a real local tree behind and a plain
  # `[ -d ]` here would then be satisfied by exactly that mistake -- the check
  # certifying the bug. The writer now refuses the same way, so the two agree.
  if [ -f "$_mb_src/chat.db" ] && messages_backup_mounted "$_mb_root" \
     && [ -d "$(dirname "$_mb_root")" ]; then
    _mb_newest="$(messages_newest_backup "$_mb_root")"
    if [ -z "$_mb_newest" ]; then
      item "No Messages backup exists yet: chat.db and the non-media attachments have exactly one copy, on this Mac -- the switch makes it, and it needs this terminal's Full Disk Access" \
           "messages-backup    # or just run nix-switch, which does this; grant-fda if it reports TCC"
    else
      _mb_day="$(basename "$_mb_newest")"
      # /bin/date, the BSD one, as line 798 already does. This file's
      # `sc_seed_path` call does NOT pass /usr/bin, so the system directories
      # land BEHIND the store ones and a bare `date` under home-manager's
      # activation PATH is GNU coreutils', which answers `invalid option --
      # 'v'`. The cutoff was then empty, the `[ -n ]` guard swallowed the item,
      # and this check was dead in the one channel that matters -- the switch.
      # Measured against a nine-day-old fixture (PR #49 review): one line under
      # a login PATH, none under the activation PATH; the suite now asserts it
      # under the PATH lifted from the built generation.
      _mb_cut="$(/bin/date -v-8d '+%Y-%m-%d' 2>/dev/null || true)"
      if [ -n "$_mb_cut" ] && [[ "$_mb_day" < "$_mb_cut" ]]; then
        item "The newest Messages backup is from $_mb_day -- over a week old, so anything said or received since then has one copy. The SWITCH makes this copy and the weekly agent cannot (no Full Disk Access)" \
             "messages-backup    # from a terminal that holds Full Disk Access; grant-fda opens the pane"
      fi
    fi
  fi
  # THE EXPORT'S OWN FAILURE, which no other line here can see (PR #49
  # review). The copy and the export are separate steps: a perfectly fresh
  # dated copy says nothing about whether the readable transcript is being
  # written, and the export runs on a switch where stdout and stderr are
  # discarded. The writer leaves one line naming the reason and clears it on
  # the next run that succeeds or is already up to date, so this self-heals.
  _mb_fail="$HOME/.local/state/system-config/messages-backup/export.failed"
  if [ -r "$_mb_fail" ]; then
    item "The Messages transcript export last FAILED ($(/usr/bin/cut -f2 "$_mb_fail" 2>/dev/null | /usr/bin/head -1)) -- the dated copy of chat.db is still being made, but the readable export has stopped advancing" \
         "tail -20 ~/.cache/system-config/messages-backup.log; messages-backup"
  fi
fi
unset _mb_root _mb_src _mb_newest _mb_day _mb_cut _mb_fail

# ── What the filing tree's own report counted (2026-09-19) ──────────────────
# `filing-system` writes one counts file per root it reconciles, at the end of
# the run every switch makes, so this stays a read of three small files rather
# than a walk of three cloud trees (rule 1: fast, local). Silent at zero.
# A root is named only when a count CHANGED since the previous switch, or on
# the first report: the numbers are real drift in trees the owner built over
# years, and a line nobody can drive to zero would print for ever and break
# the "a healthy switch prints nothing" contract (PR #26 review).
for _fc in "$HOME/.local/state/system-config/filing"/*.counts; do
  feat_on filing || break
  [ -f "$_fc" ] || continue
  counts_read "$_fc" || continue
  [ $(( CNT_DEEP + CNT_CONTAINERS + CNT_AGED )) -gt 0 ] || continue
  if [ "$CNT_FIRST" = 0 ] \
     && [ "$CNT_DEEP" = "${CNT_PREV_DEEP:-}" ] \
     && [ "$CNT_CONTAINERS" = "${CNT_PREV_CONTAINERS:-}" ] \
     && [ "$CNT_AGED" = "${CNT_PREV_AGED:-}" ]; then continue; fi
  if [ "$CNT_FIRST" = 1 ]; then _when="first report"; else _when="changed since the last switch"; fi
  item "Filing ($_when): $(basename "$CNT_ROOT") has $CNT_DEEP document(s) deeper than [NN] Area/[NN] Topic/file, $CNT_CONTAINERS container(s) that do not belong in a filing tree, and $CNT_AGED inbox item(s) past their age" \
       "filing-system --report --root \"$CNT_ROOT\""
done
unset _fc _when

# ── What the two sweeps will not move (2026-09-19) ──────────────────────────
# Credential-looking names never go to Google and never into an archive, and
# an online-only stub is not read; both stay where they are, and each sweep
# rewrites its own list every pass. Same four-column shape, so one loop.
for _left in "$HOME/.local/state/downloads-to-drive/left-in-place.tsv" \
             "$HOME/.local/state/filing-sweep/left-in-place.tsv"; do
  [ -s "$_left" ] || continue
  # The cloud sweep is downloads-to-drive, which filing deploys too.
  case "$_left" in
    *filing-sweep*) feat_on filing || continue; _which="the weekly filing sweep" ;;
    *) feat_on downloadsSweep || feat_on filing || continue; _which="the cloud sweep" ;;
  esac
  while IFS=$'\t' read -r _k _dir _name _why; do
    [ -n "$_name" ] || continue
    case "$_k" in
      credential) item "\"$_name\" in $_dir was held back from $_which because its name looks like a credential; move it to where it belongs (a password manager, ~/.ssh, <iCloud>/Documents/[90] System) or rename it if it is not one" \
                       "open \"$_dir\"" ;;
      partial-removal)
                  item "\"$_name\" in $_dir was zipped into the archive AND the zip verified, but the source could not be fully removed -- check the zip, then delete what is left by hand ($_why)" \
                       "open \"$_dir\"" ;;
      *)          item "Not swept (online-only, not downloaded to this Mac): \"$_name\" in $_dir -- open it once, or move it by hand" \
                       "open \"$_dir\"" ;;
    esac
  done < "$_left"
done
unset _left _which _k _dir _name _why

# ── ~/Documents and ~/Desktop into the cloud filing tree ────────────────────
# hosts/common/finder-tree.nix converts both into symlinks into this host's
# tree (SC_DOCUMENTS_TARGET / SC_DESKTOP_TARGET, rendered from the module's own
# options so this file holds no second copy of either host's cloud layout). It
# converts only while its gate mount is there, and it REFUSES rather than
# risking data whenever ~/Documents still holds files it was not told to adopt,
# or iCloud's Desktop & Documents sync owns the folders (the item below). Each
# refusal is a WARNING line inside a switch's output, which scrolls past; a
# folder still unconverted days later is invisible without this.
for _pair in "Documents|${SC_DOCUMENTS_TARGET:-}" "Desktop|${SC_DESKTOP_TARGET:-}"; do
  _name="${_pair%%|*}"; _tgt="${_pair#*|}"
  [ -n "$_tgt" ] || continue
  [ -d "${SC_FINDER_GATE:-/nonexistent}" ] || continue   # no mount: the Drive item above says so
  [ -L "$HOME/$_name" ] && continue
  item "Filing tree: ~/$_name is still a local folder — it should be a symlink to $_tgt (the switch refuses while it holds unfiled items, or while iCloud syncs it)" \
       "ls -ld ~/$_name    # then nix-switch --no-update and read the ~/$_name warning it prints"
done
unset _pair _name _tgt

# ── iCloud "Desktop & Documents Folders" sync ───────────────────────────────
# While it is on, iCloud OWNS ~/Documents and ~/Desktop: the folders live in
# its container, so on the personal Mac the conversion's source and target can resolve
# to the same directory and on the work host two sync engines would fight over
# the same files. finder-tree refuses to convert either way, and nothing
# declarative can turn the toggle off, so the refusal is only ever visible here.
# Only a Mac whose host declares the conversion (finder-tree renders the two
# targets) has a refusal to report; for any other, iCloud owning those folders
# is the user's own choice.
dnd=""
if [ -n "${SC_DOCUMENTS_TARGET:-}${SC_DESKTOP_TARGET:-}" ]; then
  [ "$(defaults read com.apple.finder FXICloudDriveDesktop 2>/dev/null)" = "1" ] && dnd="Desktop"
  [ "$(defaults read com.apple.finder FXICloudDriveDocuments 2>/dev/null)" = "1" ] && dnd="${dnd:+$dnd and }Documents"
fi
[ -n "$dnd" ] && \
  item "iCloud is syncing your $dnd folder(s)" \
       "turn off System Settings > Apple ID > iCloud Drive > Desktop & Documents Folders; the switch refuses to convert while it is on"
unset dnd

# ── The running generation vs the checkout ──────────────────────────────────
# nix-darwin stamps every generation with the git revision it was built from
# (system.configurationRevision via `darwin-version --json`), so "not
# switched since the last commit" is a local, network-free comparison -- the
# convergence gap the 2026-09-07 review found: the other Mac's agents keep
# running old scripts until someone pulls and switches, silently. A "-dirty"
# suffix on the same revision is work in progress, not a stale generation.
repo="${SC_SYSTEM_REPO:-/nonexistent}"
if command -v darwin-version >/dev/null 2>&1 && [ -d "$repo/.git" ]; then
  gen_rev="$(darwin-version --json 2>/dev/null | jq -r '.configurationRevision // empty' 2>/dev/null)"
  head_rev="$(git -C "$repo" rev-parse HEAD 2>/dev/null)"
  case "$gen_rev" in
    ""|"$head_rev"|"$head_rev-dirty") ;;
    *) item "The running generation was built from ${gen_rev%-dirty} but the checkout is at $head_rev (${gen_rev:0:7} vs ${head_rev:0:7})" "nix-switch" ;;
  esac
fi

# ── A role module Git does not track (2026-12-20, issue #336) ───────────────
# What a role turns on lives in hosts/roles/<label>.nix (roles/<label>.nix in
# a flake made from the starter), with an optional MCP registry layer beside it. The switch builds the flake's copy of the
# checkout, which holds tracked files only, so one written and never added is
# silently not applied. Network-free: ls-files reads the index.
if [ -n "${SC_ROLE:-}" ] && [ -e "$repo/.git" ]; then   # -e: a worktree's .git is a file
  for rm_f in "hosts/roles/$SC_ROLE.nix" "hosts/roles/$SC_ROLE.mcp-registry.json" \
              "roles/$SC_ROLE.nix" "roles/$SC_ROLE.mcp-registry.json"; do
    if [ -f "$repo/$rm_f" ] && ! git -C "$repo" ls-files --error-unmatch -- "$rm_f" >/dev/null 2>&1; then
      item "The role module $rm_f is not in Git: a switch copies tracked files only, so what the \"$SC_ROLE\" role turns on is not applied on this Mac" \
           "cd $repo && git add $rm_f    # then commit it"
    fi
  done
  unset rm_f
fi

# ── Flake and tool freshness (2026-09-20) ───────────────────────────────────
# "Up to date" is a property of CADENCES, not of any one package, and this
# fleet has four of them. Two of them only advance when a switch RUNS the update, and
# NOTHING on the machine reported when one had stopped -- that gap, not any
# measured drift, is why this item exists. The generation-vs-checkout item
# above cannot stand in for it: that compares the running generation against
# the COMMIT, and a lock that never moves is committed and current by that
# measure.
#
# NETWORK-FREE, like everything in this file (rule 1 at the top): the lock's
# own `lastModified` and the tools stamp's own mtime are both local facts.
# There is deliberately NO "is there a newer nixpkgs?" or "is there a newer
# codex?" query here, now or ever. What UPSTREAM has is tools-update's
# business -- it already runs with the network -- and `codex doctor`'s.
#
# ONE item for both halves, because they have one answer: a plain `nix-switch`
# updates the inputs AND re-runs tools-update. Two items would be two lines of
# switch scroll naming the same command.
#
# READ THE ROOT'S OWN nixpkgs NODE, AND THIS IS THE WHOLE TRAP (2026-09-20).
# `flake.lock` here contains a node literally NAMED `nixpkgs` that belongs to
# some other input's own nixpkgs, while the root flake's is `nixpkgs_3`. On
# the day this was written the decoy sat at 2026-08-29 and the real one at
# 2026-09-14, so a check reading the node by NAME would have called this Mac
# 22 days stale while it was six days old -- which is exactly the mistake that
# was made by hand before this was written. So: follow `.root`, take its
# `inputs.nixpkgs`, and read the node that name points at. It is also the
# NODE's `lastModified` and never the FILE's mtime, since a rebase, a
# `nix flake check` or any other input moving touches the file without moving
# the pin that decides every package's version.
#
# THE THRESHOLD IS 21 DAYS, for both halves, and it is chosen to be quiet
# rather than eager. A Mac in daily use switches well inside three weeks: the
# live lock on the day this landed was SIX days old on a machine nobody
# thought was stale, so a seven-day threshold would have fired on a healthy
# switch and become scroll to ignore -- against rule 2 at the top of this
# file. Three weeks is long enough that the honest reading is "a channel
# stopped moving" rather than "it is Tuesday". The two halves detect
# different failures at that same age: a stale TOOLS STAMP means no switch
# ran at all (or tools-update kept failing, since activation only stamps a
# clean run), while a stale LOCK with a fresh stamp means switches ran but
# always as `--no-update`. Such a run says it too, at 7 days
# (lib/switch-stale.sh): that line answers somebody who just chose to skip the
# update, while this item asks for action, so it waits longer.
fresh_lock="$repo/flake.lock"
fresh_max_days=21
fresh_say=""
if [ -r "$fresh_lock" ] && command -v jq >/dev/null 2>&1; then
  # In a flake of your own that node is under the fleet input
  # (lib/checkout-layout.sh).
  fresh_node="$(sc_lock_node "$fresh_lock" nixpkgs)"
  fresh_lm="$(jq -r --arg n "$fresh_node" '.nodes[$n].locked.lastModified // empty' "$fresh_lock" 2>/dev/null)"
  case "$fresh_lm" in
    ""|*[!0-9]*) ;;   # absent or not a number: say nothing rather than guess
    *)
      fresh_days=$(( ( $(date +%s) - fresh_lm ) / 86400 ))
      [ "$fresh_days" -gt "$fresh_max_days" ] \
        && fresh_say="flake.lock pins nixpkgs $fresh_days days back, so every package it names is that old"
      ;;
  esac
fi
# stamp_age returns an epoch-sized number when the stamp does not exist, so
# "never" is separated out rather than printed as 20000-odd days. A stamp that
# is genuinely missing means the outside-Nix tools were never installed here
# (or tools-update last failed -- activation only stamps on a clean run), which
# is worth naming on its own.
fresh_stamp="$HOME/.cache/system-config/tools-update.stamp"
if sc_feature_off toolsUpdate; then
  :   # nothing installs outside Nix here, so there is no stamp to age
elif [ ! -f "$fresh_stamp" ]; then
  fresh_say="${fresh_say:+$fresh_say, and }the outside-Nix tools (gcloud, AWS CLI, agy, the menubar apps) have never been installed on this Mac"
else
  fresh_tdays=$(( $(stamp_age "$fresh_stamp") / 86400 ))
  [ "$fresh_tdays" -gt "$fresh_max_days" ] \
    && fresh_say="${fresh_say:+$fresh_say, and }the outside-Nix tools were last refreshed $fresh_tdays days ago"
fi
[ -n "$fresh_say" ] && \
  item "This Mac has stopped getting updates: $fresh_say" \
       "nix-switch    # the plain one; --no-update never moves the lock"
unset fresh_lock fresh_node fresh_max_days fresh_say fresh_lm fresh_days fresh_stamp fresh_tdays

# ── A relocked flake.lock that never reached origin ──────────────────────────
# relock-commit.sh leaves this marker when its push failed for good (origin
# unreachable, both Macs relocked, other unpushed work on main), naming the
# commit. Stamp read, network-free: the commit already on origin/main as of
# the last fetch, or no longer on main at all (the owner dropped or rebased
# it), makes the marker stale, and it is removed without a word.
relock_mark="$HOME/.cache/system-config/relock-push.pending"
if [ -f "$relock_mark" ]; then
  rl_sha="$(sed -n 's/^sha=//p' "$relock_mark")"
  rl_repo="$(sed -n 's/^repo=//p' "$relock_mark")"
  if [ -z "$rl_sha" ] || [ ! -e "${rl_repo:-/nonexistent}/.git" ] \
     || git_stored -C "$rl_repo" merge-base --is-ancestor "$rl_sha" refs/remotes/origin/main 2>/dev/null \
     || ! git_stored -C "$rl_repo" merge-base --is-ancestor "$rl_sha" refs/heads/main 2>/dev/null; then
    rm -f "$relock_mark"
  else
    item "flake.lock relock ${rl_sha:0:7} is on this Mac's main but not on origin: $(sed -n 's/^reason=//p' "$relock_mark")" \
         "$(sed -n 's/^command=//p' "$relock_mark")"
  fi
fi
unset relock_mark rl_sha rl_repo

# ── The background repository sync ──────────────────────────────────────────
# nix-switch starts clone-repos detached and never waits for it, so its
# failures surface here: the last FINISHED run's log (a killed run leaves only
# its .part). Network-free: the log is read, nothing is fetched.
rs_log="$HOME/.cache/system-config/repo-sync.log"
if [ -s "$rs_log" ] && grep -q '^repos: FAILED' "$rs_log"; then
  rs_failed="$(sed -n 's/^repos: FAILED  *\([^:]*\):.*/\1/p' "$rs_log" | head -n 5 | tr '\n' ' ')"
  [ -n "$rs_failed" ] || rs_failed="$(grep -m 1 '^repos: FAILED' "$rs_log" | cut -c16-100)"
  item "the last repo sync could not clone or sync: ${rs_failed% } (log: $rs_log)" \
       "clone-repos    # in the foreground, to see why"
fi
unset rs_log rs_failed

# ── wBlock's last source build ──────────────────────────────────────────────
# A new tag builds detached after the switch (#207), so a failed or stopped
# build (an unanswered keychain prompt, a compile error) is reported here as
# soon as it ends. last-result is "<epoch> <rc> <tag> <commit> <how>".
wb_dir="$HOME/.local/state/system-config/wblock-source"
if feat_on wblock && read -r wb_epoch wb_rc wb_tag _ 2>/dev/null <"$wb_dir/last-result" && [ "${wb_rc:-0}" != 0 ]; then
  item "the last wBlock $wb_tag source build failed or was stopped (exit $wb_rc, $(/bin/date -r "${wb_epoch:-0}" '+%Y-%m-%d %H:%M' 2>/dev/null); logs in $wb_dir)" \
       "tools-update    # retries it; at a keychain prompt enter the login password and choose Always Allow"
fi
unset wb_dir wb_epoch wb_rc wb_tag
# Before the first build there is no last-result: a fresh Mac with no Apple
# signing identity skips the build (wblock-source-install.sh exit 75) and only
# this line says why.
# Captured first: under pipefail an early `grep -q` exit can SIGPIPE
# `security` and read as "no identity".
# Only wBlock and the Claude for Safari build need one, and both are built by
# tools-update. PENDING_SECURITY_BIN and PENDING_APPS_ROOT (/Applications, for
# the menubar apps and Xcode below) exist for test/pending/feature-gates.sh and
# nothing sets them.
_ids="$("${PENDING_SECURITY_BIN:-/usr/bin/security}" find-identity -v -p codesigning 2>/dev/null || true)"
if feat_on toolsUpdate && { feat_on wblock || feat_on safariBridge; } \
   && ! printf '%s\n' "$_ids" | grep -v 'CSSMERR_' \
     | grep -E '"(Developer ID Application|Apple Development|iPhone Developer):' >/dev/null; then
  item "no Apple signing identity in the login keychain, so wBlock (and a signed Claude for Safari) are not built" \
       "tools-update    # imports Certificates.p12 from ${SC_SIGNING_CERTIFICATES_DIR:-the Certificates folder of the machine area in iCloud} (signing-import.sh)"
fi
unset _ids

# ── Xcode Command Line Tools ────────────────────────────────────────────────
# /usr/bin/swiftc is a shim on every Mac; without the tools the two Swift
# menubar apps (Usage Meter, Stay Awake) never build. Xcode.app satisfies this too.
# "Claude Meter" until the 2026-09-21 rename; the bundle checked below is
# deliberately the NEW name only, because a Mac still carrying the old one
# has a meter and needs no item -- and during the transition the old path
# is a symlink the input's build.sh writes, which `-d` follows.
if ! feat_on menubarApps toolsUpdate; then
  :   # no menubar apps to build on this Mac
elif ! { [ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ] \
       || [ -x /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc ]; }; then
  item "Xcode Command Line Tools not installed -- the Usage Meter and Stay Awake menubar apps cannot be built" \
       "xcode-select --install    # then: tools-update"
elif [ ! -d "${PENDING_APPS_ROOT:-/Applications}/Usage Meter.app" ] || [ ! -d "${PENDING_APPS_ROOT:-/Applications}/Stay Awake.app" ]; then
  item "A menubar app is missing (Usage Meter / Stay Awake) although the compiler is present" "tools-update"
fi

# ── ~/.ssh restored from iCloud ─────────────────────────────────────────────
# sync-ssh-keys runs every switch; a file it could not restore (still an
# evicted stub, or the copy failed) stays a human step. Metadata-only
# comparison here too, never a read of the stub.
_ssh_src="${SC_SSH_DIR:-${SC_ICLOUD:+$SC_ICLOUD/Documents/[90] System/SSH}}"
# The retired iCloud-root folder until this Mac's migrating switch has run.
[ -n "$_ssh_src" ] && [ ! -d "$_ssh_src" ] && [ -d "${SC_ICLOUD:-/nonexistent}/SSH" ] \
  && _ssh_src="$SC_ICLOUD/SSH"
if feat_on sshKeySync && [ -n "$_ssh_src" ] && [ -d "$_ssh_src" ]; then
  ssh_missing=""
  for _f in "$_ssh_src"/*; do
    [ -f "$_f" ] || continue
    case "$(basename "$_f")" in .*|config) continue ;; esac
    [ -f "$HOME/.ssh/$(basename "$_f")" ] || ssh_missing="$ssh_missing $(basename "$_f")"
  done
  [ -n "$ssh_missing" ] && item "SSH: ~/.ssh is missing files that $_ssh_src holds:$ssh_missing (evicted, or the copy failed)" \
       "sync-ssh-keys    # requests the bytes from iCloud and waits; --check to inspect"
  unset ssh_missing _f
fi
unset _ssh_src

# ── Local-only credentials, kept in secrets.env.age (issue #202) ──────────
# Every switch restores what this Mac never held; what is still missing is a
# human step, split by reason. --check never fetches an evicted iCloud file
# and never asks iCloud for the age key, so this stays fast and offline. A
# credential deleted on purpose ("removed") is not a pending item. Since
# 2026-10-26 the copy is the CRED_*_B64 secret, and only the owner can put a
# changed live file there (--capture, then a commit: the switch cannot commit
# for itself), so that drift is an item, and so is a plain-text iCloud copy
# left behind once its secret exists (ADP is off).
# The sibling script, so this reports with the code this generation deployed.
_cred_script="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/sync-credentials.sh"
if [ -f "$_cred_script" ]; then
  _cred_out="$(bash "$_cred_script" --check ${SC_CREDENTIALS_DIR:+"$SC_CREDENTIALS_DIR"} 2>/dev/null)"
  # _cred_names <state> [<phrase>|<phrase>...]: the names on that state's
  # lines holding one of the phrases (every line of it with none).
  _cred_names() {
    printf '%s\n' "$_cred_out" | /usr/bin/awk -v st="$1" -v want="${2:-}" '
      BEGIN { nw = split(want, w, "|") }
      $1 == st {
        hit = (nw == 0); for (i = 1; i <= nw; i++) if (index($0, w[i])) hit = 1
        if (hit) { x = $2; sub(/:$/, "", x); printf "%s%s", (n++ ? ", " : ""), x }
      }
      END { print "" }'
  }
  # No table to check against is its own item: a missing table says nothing
  # about what this Mac holds, and every other line below would be silent.
  ! printf '%s\n' "$_cred_out" | /usr/bin/grep -q '^  undeclared ' || \
    item "The local-only credentials cannot be checked: this Mac renders no credential table this script can read (sc.credentials; the generation is older than the script, or the table is damaged)" \
         "nix-switch    # renders /etc/system-config/credential-table; then: sync-credentials --check"
  _cred_restorable="$(_cred_names missing '(in secrets.env.age|(in iCloud only|(secrets.env.age is not readable')"
  _cred_lost="$(_cred_names missing '(in neither')"
  _cred_drift="$(_cred_names uncaptured), $(_cred_names differs)"
  _cred_drift="${_cred_drift#, }"; _cred_drift="${_cred_drift%, }"
  # Only copies proven byte-identical, with secrets.env.age pushed: --check
  # says "moves it to the Trash" for exactly those, so this item clears once
  # they are purged. Copies that differ or are evicted are their own item.
  _cred_plain="$(_cred_names plaintext 'moves it to the Trash')"
  _cred_odd="$(_cred_names plaintext 'differs from secrets.env.age|is evicted')"
  [ -z "$_cred_restorable" ] || item "Credentials not restored on this Mac yet: $_cred_restorable (from secrets.env.age, or the iCloud copy where no secret holds one yet)" \
       "sync-credentials    # if vault then answers permission denied: vault login"
  [ -z "$_cred_lost" ] || item "Credentials missing on this Mac and in neither secrets.env.age nor the iCloud backup: $_cred_lost" \
       "sync-credentials --check    # recreate each, then: sync-credentials --capture; for a vault token: vault login"
  [ -z "$_cred_drift" ] || item "Credentials on this Mac that secrets.env.age does not hold yet, or holds an older copy of: $_cred_drift" \
       "sync-credentials --capture    # then commit and push secrets.env.age"
  [ -z "$_cred_plain" ] || item "Plain-text credential copies still in iCloud, identical to their secret in the pushed secrets.env.age: $_cred_plain" \
       "sync-credentials --purge-icloud    # moves each to the Trash; then empty the Trash and iCloud's Recently Deleted"
  [ -z "$_cred_odd" ] || item "Plain-text credential copies in iCloud not shown identical to their secret: $_cred_odd" \
       "sync-credentials --check    # an evicted one: --purge-icloud fetches and compares it; one that differs: delete it by hand once the secret is the copy to keep"
  unset -f _cred_names; unset _cred_restorable _cred_lost _cred_drift _cred_plain _cred_odd _cred_out
fi
unset _cred_script

# ── Provisioning profiles for iOS builds ────────────────────────────────────
# Xcode's profiles are re-downloadable from the developer account but never
# declared, so a fresh Mac has none. Only the host that builds the iOS app (the
# one the flake gives a signing-certificates folder, SC_SIGNING_CERTIFICATES_DIR)
# needs them. Xcode 16+ keeps them under Library/Developer/Xcode/UserData; older
# Xcodes under Library/MobileDevice. Fixed globs, no read.
# paths.env renders the certificates folder on every host now, so the iOS build
# is told by its own declaration: SC_SAFARI_EXTENSIONS_DIR, the hand-off folder
# of the Claude for Safari iOS build (sc.features.safariIosExport).
if [ -n "${SC_SAFARI_EXTENSIONS_DIR:-}" ] && [ -n "${SC_SIGNING_CERTIFICATES_DIR:-}" ] && [ -d "${PENDING_APPS_ROOT:-/Applications}/Xcode.app" ]; then
  _pp_found=0
  for _pp in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision \
             "$HOME/Library/MobileDevice/Provisioning Profiles"/*.mobileprovision; do
    [ -e "$_pp" ] && { _pp_found=1; break; }
  done
  [ "$_pp_found" -eq 0 ] && item "Xcode has no provisioning profiles (a fresh Mac has none; the iOS build cannot sign)" \
       "open -a Xcode    # Settings > Accounts > your team > Download Manual Profiles"
  unset _pp_found _pp
fi

# ── Chrome web apps profile (work Mac) ──────────────────────────────────────
# The web apps are a force-install policy that Chrome honours only from a
# configuration profile (the work host's default.nix), and only
# the owner can approve one. chrome-web-apps.sh --check compares what is
# installed with the declared list; the .tsv exists only where it is declared.
if [ -r /etc/system-config/chrome-web-apps.tsv ]; then
  if _cwa_gap="$(bash "$(sc_fleet_scripts "${SC_SYSTEM_REPO:-/nonexistent}")/chrome-web-apps.sh" --check /etc/system-config/chrome-web-apps.tsv 2>/dev/null)"; then :; else
    # One item per line: --check can name several things, each with its own remedy.
    while IFS= read -r _cwa_line; do
      case "$_cwa_line" in
        *"not built"*) item "$_cwa_line" "osascript -e 'quit app \"Google Chrome\"'; open -a 'Google Chrome'    # Chrome builds them at start; the next switch fixes the Dock" ;;
        # Chrome kept the sign-in page an install landed on (2026-11-04), and
        # reinstalls a policy app only when its url changes.
        *"sign-in page"*) item "$_cwa_line" \
                "sign in to it in Chrome, give its url in hosts/${SC_HOST:-<this host>}/default.nix (chromeWebApps) a new value (Chrome reinstalls only for a new url), nix-switch, and approve the updated profile" ;;
        # A tile written by a second Chrome profile (a throwaway --user-data-dir
        # one, 2026-11-04): it starts that profile's Chrome, not yours.
        *"another Chrome profile"*) item "$_cwa_line" \
                "quit the Chrome using that profile and delete its folder if it is a throwaway; the next nix-switch replaces the tile" ;;
        # Memory Saver and the rest ride the same profile; the apps are fine.
        *"declared Chrome policy"*) item "$_cwa_line (the web apps are unaffected)" \
                "open /etc/system-config/chrome-web-apps.mobileconfig    # then System Settings > General > Device Management > Install" ;;
        *) item "${_cwa_line:-the Chrome web-apps profile is not installed}, so the Chrome web apps (and their Dock tiles) are missing" \
                "open /etc/system-config/chrome-web-apps.mobileconfig    # then System Settings > General > Device Management > Install" ;;
      esac
    done <<<"$_cwa_gap"
  fi
  unset _cwa_gap _cwa_line
fi

# ── MDM enrollment profile ──────────────────────────────────────────────────
# The enrollment profile sits beside bootstrap.sh in iCloud (flake.nix
# paths.mdmProfile) and only a person can approve it. Reported only where it
# can be acted on: a Mac that declares the enrolment (SC_MDM_PROFILE is
# rendered where sc.features.mdmEnrollment is on, because every Mac signed in
# to the same iCloud sees the file), is not enrolled and has the file there.
# `profiles status` needs no root and answers locally; PENDING_PROFILES_BIN
# stands in for it in test/activation-hardening/pending-mdm.sh.
_mdm_profile="${SC_MDM_PROFILE:-}"
if [ -n "$_mdm_profile" ] && [ -f "$_mdm_profile" ] \
   && "${PENDING_PROFILES_BIN:-/usr/bin/profiles}" status -type enrollment 2>/dev/null | /usr/bin/grep -q 'MDM enrollment: No'; then
  item "This Mac is not MDM-enrolled; the enrollment profile is in iCloud beside bootstrap.sh" \
       "open \"$_mdm_profile\"    # then System Settings > General > Device Management > install it"
fi
unset _mdm_profile

# ── Secrets ──────────────────────────────────────────────────────────────────
# NOT secrets-init: on a Mac that joins this fleet the key comes from iCloud or
# from an existing Mac, and secrets-init would mint a NEW one that cannot read
# the committed ciphertext (activation.nix says the same at the top of a
# switch). secrets-init is for a fresh REPO, which is the other fault.
# The key is in <iCloud>/Documents/[90] System since 2026-09-19; the retired
# root path still counts until this Mac's migrating switch has moved it.
# With no secrets.env.age there is nothing for a key to open: the `none`
# item above says how to start both.
if [ -n "${SC_ICLOUD:-}" ] && { [ -e "$_sec_enc" ] || [ -L "$_sec_enc" ]; } \
   && [ ! -f "${SC_AGE_KEY:-$SC_ICLOUD/Documents/[90] System/age-key.txt}" ] \
   && [ ! -f "$SC_ICLOUD/age-key.txt" ]; then
  item "age key missing — nothing on this machine can decrypt secrets.env.age" \
       "wait for iCloud to deliver it to ${SC_AGE_KEY:-<iCloud>/Documents/[90] System/age-key.txt}, or copy it from an existing Mac; then: secrets-doctor"
fi
unset _sec_enc

# ── The one-time logins, as pure FILE probes ────────────────────────────────
# `gh auth status`, `gcloud auth list` and a Claude session all reach the
# network or the keychain, which rule 1 forbids here -- but each writes a file
# when it succeeded, and `bootstrap --auths` already detects them exactly this
# way. Cheap, local, and the answer a fresh Mac needs (added 2026-09-12: the
# review found a machine could sit for days with no gh login and nothing said).
[ -s "$HOME/.config/gh/hosts.yml" ] || \
  item "GitHub CLI is not logged in — every gh call and claude-task's draft-PR step fail" \
       "gh auth login"
# Both halves: a configuration alone is not enough, because everything here
# that talks to Google (the BigQuery toolbox)
# goes through Application Default Credentials.
gc_missing=""
[ -f "$HOME/.config/gcloud/active_config" ] || gc_missing="no configuration"
[ -f "$HOME/.config/gcloud/application_default_credentials.json" ] \
  || gc_missing="${gc_missing:+$gc_missing, }no Application Default Credentials"
# cloudClis brings the Google Cloud CLI (tools-update installs it).
[ -n "$gc_missing" ] && feat_on cloudClis && \
  item "gcloud: $gc_missing — the BigQuery toolbox" \
       "gcloud init && gcloud auth application-default login"
unset gc_missing
# With this host's snapshot on disk (restore-secrets writes it), the first
# thing to try is putting it back; claude-launch does that by itself on the
# next launch of that identity.
# Two identities exist only where claude-launch fronts `claude`
# (sc.features.claudeRouter: `claude` is ~/.claude-personal, `claude-extended`
# the default profile). Without it `claude` is Anthropic's own command and the
# login is the user's to make when they first run it.
if feat_on claudeCode claudeRouter && command -v jq >/dev/null 2>&1; then
  _snap_hint() { [ -s "$(claude_auth_file "$1")" ] && printf "claude-auth --restore %s    # from this Mac's snapshot; if Claude still asks: " "$1"; }
  # A login about to end (2026-12-21, Claude Code 2.1.353). `claude auth
  # status` carries `loginExpiresAt`, and since 2.1.340 a session whose Team
  # or Enterprise login has ended stops instead of carrying on with another
  # saved sign-in. Claude Code says so only inside a session ("this sign-in
  # can end at any time from now until <date>. Renewing it does not move that
  # date. Run claude auth login now"), which a background or headless run
  # prints to nobody. Measured that day on the personal Mac: 0.1 s per login,
  # the JSON on stdout, one login 2 days from its end and the other 29. The
  # item appears PENDING_CLAUDE_LOGIN_DAYS (7) before the end. Asked only of
  # an identity the file test above found logged in; a Claude Code without the
  # field, a login the Keychain will not show (an ssh shell) and a call that
  # fails or is slow say nothing. PENDING_NOW is the clock, for the test.
  _login_end() {  # _login_end <LABEL> <login> [<config dir>]
    local out end left when clock days
    [ -n "$_cb" ] && [ -x "$_cb" ] || return 0
    out="$(mktemp)" || return 0
    if [ -n "${3:-}" ]; then
      bounded_capture 10 0.2 "$out" /usr/bin/env CLAUDE_CONFIG_DIR="$3" "$_cb" auth status || :
    else
      bounded_capture 10 0.2 "$out" /usr/bin/env -u CLAUDE_CONFIG_DIR "$_cb" auth status || :
    fi
    # bounded_capture puts stderr in the same file. Claude Code wrote nothing
    # there on 2.1.353, but one stray line ahead of the answer would cost the
    # item, so the answer is read from its opening brace.
    end="$(/usr/bin/sed -n '/^{/,$p' "$out" 2>/dev/null \
           | jq -r 'select(.loggedIn == true) | .loginExpiresAt // empty
                    | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601' 2>/dev/null)"
    rm -f "$out"
    case "$end" in ''|*[!0-9]*) return 0 ;; esac
    # A setting that is not a whole number is ignored, never an arithmetic
    # error: this script has no `set -e`, but bash ends it on one all the same
    # (review, 2026-12-21: PENDING_CLAUDE_LOGIN_DAYS=7d ended the whole report).
    clock="${PENDING_NOW:-}"; case "$clock" in ''|*[!0-9]*) clock="$(/bin/date +%s)" ;; esac
    days="${PENDING_CLAUDE_LOGIN_DAYS:-}"; case "$days" in ''|*[!0-9]*) days=7 ;; esac
    # All digits is not enough: bash reads a leading zero as octal, so 08 is an
    # arithmetic error and 010 is eight (second review, 2026-12-21).
    clock=$(( 10#$clock )); days=$(( 10#$days ))
    left=$(( end - clock ))
    [ "$left" -lt $(( days * 86400 )) ] || return 0
    when="$(/bin/date -r "$end" '+%d %b %Y' 2>/dev/null)"
    if [ "$left" -le 0 ]; then
      item "Claude Code's $1 login reached its end date (${when:-date unknown}): sessions on it stop" \
           "claude-launch --login $2 auth login    # then: claude-auth --capture, so this Mac's snapshot is the new login"
    else
      item "Claude Code's $1 login ends by ${when:-a date that could not be read} ($(( left / 86400 )) d): sessions on it stop then, and a token refresh does not move the date" \
           "claude-launch --login $2 auth login    # then: claude-auth --capture, so this Mac's snapshot is the new login"
    fi
  }
  _cb="${PENDING_CLAUDE_BIN-$(command -v claude 2>/dev/null || true)}"
  [ -n "$_cb" ] || { [ -x "$HOME/.local/bin/claude" ] && _cb="$HOME/.local/bin/claude"; }
  if jq -e '.oauthAccount' "$HOME/.claude-personal/.claude.json" >/dev/null 2>&1; then
    _login_end PERSONAL personal "$HOME/.claude-personal"
  else
    item "Claude Code's PERSONAL identity is not logged in" "$(_snap_hint claude)claude    # then: /login"
  fi
  if jq -e '.oauthAccount' "$HOME/.claude.json" >/dev/null 2>&1; then
    _login_end WORK extended
  else
    item "Claude Code's WORK identity is not logged in" "$(_snap_hint claude-extended)claude-extended    # then: /login"
  fi
  unset -f _snap_hint _login_end
  unset _cb
fi

# ── Claude Code login snapshots in secrets.env.age (2026-10-26) ────────────
# restore-secrets writes this host's CLAUDE_TOKEN_<HOST>_CLAUDE and
# _CLAUDE_EXTENDED snapshots to ~/.local/state/system-config/claude-auth/,
# and claude-launch puts one back into the Keychain for a logged-out
# identity. A missing file after a good read means the snapshot is not
# stored: name it, with the owner's command. After a failed read the secrets
# item above already speaks and the files say nothing, so this stays quiet.
# Read from the files, not the ciphertext, so pending decrypts nothing for it.
if feat_on claudeCode claudeRouter && [ ! -s "${SECRETS_STATUS_FILE:-$HOME/.cache/system-config/secrets.status}" ]; then
  _auth_host="$(claude_auth_hostkey "$(sc_host)")"; _auth_missing=""
  for _auth_ident in "${CLAUDE_AUTH_IDENTITIES[@]}"; do
    [ -s "$(claude_auth_file "$_auth_ident")" ] && continue
    _auth_missing="${_auth_missing:+$_auth_missing, }$(claude_auth_secret "$_auth_host" "$_auth_ident")"
  done
  [ -z "$_auth_missing" ] || \
    item "No snapshot of this Mac's Claude Code login in secrets.env.age: $_auth_missing, so a lost login needs an interactive /login" \
         "claude-auth --capture    # with both identities logged in; then commit and push secrets.env.age, and nix-switch --no-update"
  unset _auth_host _auth_ident _auth_missing
fi

# ── MCP servers waiting for their one-off /mcp sign-in ───────────────────────
# The three OAuth servers are NATIVE remote entries since 2026-09-20, which
# means Claude Code holds and refreshes their tokens itself and will NEVER open
# an authorization page on its own -- it reports the server as needing sign-in
# and carries on (mcp-remote opened an unattended Safari tab from every headless run: the
# tab storm that bought this).
# The flip side is that the one interactive step is now the human's, once per
# server, for good: a headless `claude -p` can no longer stumble into an OAuth
# flow, so nothing will complete it by accident either.
#
# mcp-auth-warm (login + 09:45) writes one record per line, TAB-separated:
# "<launcher>\t<server>". DATA -- read field by field, never sourced, the
# filing-counts convention. No file means the check has not run yet on this
# Mac, which is not something to nag about; an empty file means every server
# on every identity is authenticated.
#
# The LAUNCHER matters because the tokens are per identity: Claude Code keys a
# native server's grant to its CLAUDE_CONFIG_DIR, and this fleet runs two
# (`claude` = ~/.claude-personal, `claude-extended` = ~/.claude). Authenticating
# in one does nothing for the other, so the nag has to name which session to do
# it in.
#
# STALE RECORDS ARE IGNORED (PR #58 review). The human's `/mcp` fixes the
# grant immediately, but this file is only rewritten when the check next runs
# (login, or 09:45 tomorrow) -- so without a bound `pending` would keep naming
# a server that was authenticated hours ago, which is how a report stops being
# believed. 26 h covers the daily tick plus slack for a Mac that was asleep at
# 09:45; anything older is treated as "not measured recently" rather than as a
# gap, exactly like a missing file.
_needs_auth="$HOME/.local/state/system-config/mcp-needs-auth"
if feat_on mcpConfigs && [ -f "$_needs_auth" ] && [ "$(stamp_age "$_needs_auth")" -lt 93600 ]; then
  while IFS="$(printf '\t')" read -r _launcher _srv; do
    # Tolerate a record written before the launcher field existed.
    [ -n "$_srv" ] || { _srv="$_launcher"; _launcher=""; }
    [ -n "$_srv" ] || continue
    if [ -n "$_launcher" ]; then
      item "MCP server \"$_srv\" is not authenticated for the \`$_launcher\` identity — Claude Code will not open its login page by itself" \
           "run /mcp in a \`$_launcher\` session and authenticate $_srv    # once per identity, then every session and every headless run on it reuses the token"
    else
      item "MCP server \"$_srv\" is not authenticated — Claude Code will not open its login page by itself" \
           "run /mcp in a \`claude\` session and authenticate $_srv, and again in a \`claude-extended\` one    # the tokens are per identity"
    fi
  done < "$_needs_auth"
fi
unset _needs_auth _srv _launcher

# ── Atlassian: one sign-in for every client ──────────────────────────────────
# Atlassian is `single_sign_in` in mcp-registry.json (2026-11-30): both Claude
# logins, Codex and agy start it through the one mcp-remote proxy and its
# one token folder, ~/.mcp-auth, so the grants each client held before do not
# carry over and ONE browser consent is needed after the switch, whichever
# client asks first (enabling Atlassian in any one of them does the same
# sign-in). Shown while the token file is absent: a stat, no read, no network.
# The file is named by the md5 of the server URL alone (getServerUrlHash, no
# resource or header for this server; the same in 0.1.37 and 0.17.2) inside
# `mcp-remote-v1`, the one folder every version since 0.2 keeps sign-ins in
# (measured on 0.17.2 on 2026-12-02; 0.1.x used a folder per version). The URL
# comes from the file the generator renders from, so a changed one shows up
# here by itself; the version is only what the suggested command names.
# The registry, in the generator's own order for a run that is handed none:
# the host's folded file home-manager links into the home (sc.mcp, there
# whatever sc.fleet.enable says), then fleet's rendered copy of the same file,
# then the checkout's shared file on a Mac that has not switched yet.
pending_mcp_registry() {
  local f
  for f in "$HOME/.config/system-config/mcp-registry.json" \
           "$HOME/.config/system-config/fleet/mcp-registry.json" \
           "$(sc_fleet_file mcp-registry.json "${SC_SYSTEM_REPO:-/nonexistent}")"; do
    [ -r "$f" ] && { printf '%s' "$f"; return 0; }
  done
  printf '%s' "$f"
}
atl_reg="$(pending_mcp_registry)"
atl_gen="$HOME/.local/bin/generate-mcp-config"
[ -r "$atl_gen" ] || atl_gen="$(sc_fleet_scripts "${SC_SYSTEM_REPO:-/nonexistent}")/generate-mcp-config.sh"
if feat_on mcpConfigs && [ -r "$atl_reg" ] && [ -r "$atl_gen" ] && command -v jq >/dev/null 2>&1; then
  atl_url="$(jq -r --arg h "${SC_HOST:-}" --arg r "${SC_ROLE:-}" '.servers[] | select(.id == "atlassian" and .single_sign_in == true and ((has("host") | not) or ($h != "" and .host == $h)) and ((has("role") | not) or ($r != "" and .role == $r))) | .url // empty' "$atl_reg" 2>/dev/null)"
  atl_ver="$(sed -n 's/^MCP_REMOTE="mcp-remote@\(.*\)"$/\1/p' "$atl_gen" 2>/dev/null | head -n 1)"
  # The generator's rule: the cached newest release when it is a plain x.y.z
  # at or above that floor (scripts/mcp-remote-latest.sh).
  atl_seen="$(head -n 1 "$HOME/.cache/system-config/mcp-remote-version" 2>/dev/null || true)"
  if [ -n "$atl_ver" ] && printf '%s' "$atl_seen" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' \
     && [ "$(printf '%s\n%s\n' "$atl_ver" "$atl_seen" | sort -V | tail -n 1)" = "$atl_seen" ]; then
    atl_ver="$atl_seen"
  fi
  unset atl_seen
  if [ -n "$atl_url" ] && [ -n "$atl_ver" ]; then
    atl_hash="$(printf '%s' "$atl_url" | /sbin/md5 -q 2>/dev/null)"
    if [ -n "$atl_hash" ] && [ ! -s "$HOME/.mcp-auth/mcp-remote-v1/${atl_hash}_tokens.json" ]; then
      item "Atlassian: sign in once; every client shares ~/.mcp-auth (single sign-in)" \
           "MCP_REMOTE_CONFIG_DIR=\$HOME/.mcp-auth npx -y mcp-remote@$atl_ver $atl_url    # approve in the browser, then Ctrl-C"
    fi
    unset atl_hash
  fi
  unset atl_url atl_ver
fi
unset atl_reg atl_gen

# ── Google Photos MCP server: the owner's two inputs (2026-12-01) ────────────
# The registry entry `google-photos` is declared in the personal role's layer; the server is off
# by default, and its launcher refuses to start without the one-line account
# file and a cookie snapshot in a local 0700 directory. Both are the owner's:
# the address is not in the repo, and the cookies are a Google login. Shown
# only on a Mac whose registry has the entry (and whose gates, if it carries any, admit it), and only while either is missing or
# empty (a stat each; no read of a cookie, no network). The server is optional,
# so `touch ~/.config/system-config/google-photos-mcp/skip` hides the item.
gp_reg="$(pending_mcp_registry)"
if feat_on mcpConfigs && [ -r "$gp_reg" ] && command -v jq >/dev/null 2>&1 \
   && jq -e --arg h "${SC_HOST:-}" --arg r "${SC_ROLE:-}" '.servers[]? | select(.id == "google-photos" and ((has("host") | not) or ($h != "" and .host == $h)) and ((has("role") | not) or ($r != "" and .role == $r)))' "$gp_reg" >/dev/null 2>&1; then
  if [ ! -e "$HOME/.config/system-config/google-photos-mcp/skip" ] \
     && { [ ! -s "$HOME/.config/system-config/google-photos-mcp/account" ] \
          || [ ! -s "$HOME/.local/state/google-photos-mcp/session/cookies.txt" ] \
          || [ ! -s "$HOME/.local/state/google-photos-mcp/session/meta.json" ]; }; then
    item "Google Photos MCP server stays off until you set up two things. (1) Write the one Google address it may serve on a single line into ~/.config/system-config/google-photos-mcp/account (chmod 600). (2) From a dedicated browser profile signed in to that one account (Chrome is simplest: meta.json needs a Chrome user agent), export the cookies as Netscape cookies.txt into ~/.local/state/google-photos-mcp/session/ (chmod 600) and write meta.json beside it: schema 1, generation 1, email (the same address), account_index 0, user_agent, chromium_major, verified_at. Do not want it: touch ~/.config/system-config/google-photos-mcp/skip hides this item" \
         "mkdir -p ~/.config/system-config/google-photos-mcp && printf '%s\\n' 'ADDRESS' > ~/.config/system-config/google-photos-mcp/account && chmod 600 ~/.config/system-config/google-photos-mcp/account    # then the session; the launcher says what is still missing"
  fi
fi
unset gp_reg

# ── Drive HTML Viewer ────────────────────────────────────────────────────────
# archive-conversation writes a shareable <name>.url.txt beside every exported
# artifact — but only once this account's viewer /exec URL is in secrets
# (DRIVE_VIEWER_URL_PERSONAL / _WORK). A bare `artifact-url` exits non-zero
# exactly when that setup is missing (and prints the steps), so probe it —
# gated on the artifacts tree existing so an unmounted Drive stays silent, and
# on Claude Code, whose hook is what exports the artifacts.
if ! feat_on claudeCode; then
  :   # no artifact export on this Mac, so no share links to make
elif [ -d "${SC_ARTIFACTS_DIR:-/nonexistent}" ] && command -v artifact-url >/dev/null 2>&1 \
   && ! run_bounded 30 artifact-url; then
  item "Drive HTML Viewer not deployed for this account (${SC_DRIVE_ACCOUNT:-?}) — artifact .url.txt share links are skipped" \
       "drive-viewer-deploy    # names the two one-time steps (Apps Script API toggle, --login), then deploys and stores the URL"
elif [ -d "${SC_ARTIFACTS_DIR:-/nonexistent}" ] && [ -n "${SC_MY_DRIVE:-}" ]; then
  # DEPLOYED but walking the WRONG folder (the PR #54 review). The viewer's
  # ROOT_PATH is baked into Google's copy of the script, so the only
  # network-free way to know which folder it walks is the stamp
  # drive-viewer-deploy writes on a verified deployment. When the artifacts
  # folder MOVES -- as this account's did on 2026-09-20 -- the viewer keeps
  # walking the old one and every existing share link resolves to nothing
  # until it is pushed again. A stamp that is absent counts as stale for the
  # same reason: one run of the command below settles it either way, so this
  # is a step a human can drive to zero rather than a standing number.
  _vw_kind="$(sc_account_kind "${SC_DRIVE_ACCOUNT:-}")"
  _vw_stamp="${DRIVE_VIEWER_STAMP_DIR:-$HOME/.cache/system-config/drive-viewer}/$_vw_kind.root"
  _vw_want="${SC_ARTIFACTS_DIR#"$SC_MY_DRIVE"/}"
  _vw_have="$(head -1 "$_vw_stamp" 2>/dev/null || true)"
  # --redeploy, not a bare deploy: a deploy whose stored URL still answers
  # returns before it pushes (drive-viewer-deploy's step 1), so it never wrote
  # the stamp this item waits for, and the item could not be cleared by its
  # own remedy (found 2026-09-27 on the rebuilt personal Mac, stamp directory
  # absent, stored URL answering).
  if [ "$_vw_have" != "$_vw_want" ]; then
    item "Drive HTML Viewer for this account (${SC_DRIVE_ACCOUNT:-?}) was last deployed for ${_vw_have:-an unrecorded folder}, not \"$_vw_want\" — its index and every artifact share link resolve through the old folder until it is pushed again" \
         "drive-viewer-deploy --$_vw_kind --redeploy    # re-pushes ROOT_PATH from paths.env and verifies the index renders"
  # The personal viewer stays "anyone with the link" (the owner's decision,
  # 2026-09-27) and is made safe by SIGNED LINKS: an unsigned anonymous
  # viewer serves ?id= and ?path=/ for every file in the account, so one
  # leaked link reads everything. A verified deploy records owner-only
  # (<kind>.access = MYSELF) or proved signing (<kind>.signing = v1); with
  # neither, this is the item, and html-sidecars writes no links outside the
  # artifacts folder. The work viewer stays unsigned for its teammates until
  # it has keys, so only the personal kind is named.
  elif [ "$_vw_kind" = personal ] \
       && [ "$(head -n 1 "${_vw_stamp%.root}.access" 2>/dev/null | tr -d '[:space:]')" != MYSELF ] \
       && [ "$(head -n 1 "${_vw_stamp%.root}.signing" 2>/dev/null | tr -d '[:space:]')" != v1 ]; then
    item "Drive HTML Viewer for this account (${SC_DRIVE_ACCOUNT:-?}) is anonymous and does not sign its links yet — anyone holding one link can read ANY file in this Drive (?id=, ?path=/), so html-sidecars writes no viewer links outside the artifacts folder" \
         "drive-viewer-deploy --login --personal (the browser consent, once per Mac); drive-viewer-keys --personal generate; drive-viewer-deploy --personal --redeploy (pushes the keys and retires older deployments itself; no paste); nix-switch; commit secrets.env.age    # 'drive-viewer-keys steps' has the whole order"
    # The gate stops NEW links; the ones written while the viewer WAS
    # owner-only still sit in their folders, each now a working
    # read-anything link for whoever sees that folder (the PR review of
    # 2026-09-27). Only html-sidecars' own manifest is counted, never a file.
    # Signing makes each of them grant its own page only, and html-sidecars
    # relinks them, so the same remedy above ends this one too.
    _vw_written="$(grep -c . "${HTML_SIDECARS_STATE_DIR:-$HOME/.local/state/system-config/html-sidecars}/written.tsv" 2>/dev/null || true)"
    if [ "${_vw_written:-0}" -gt 0 ] 2>/dev/null; then
      item "$_vw_written viewer link(s) html-sidecars wrote are still beside their pages, and the viewer is now neither owner-only nor signing" \
           "html-sidecars --undo --apply    # removes exactly those (a file edited since is kept), or finish the signing steps above"
    fi
    unset _vw_written
  fi
  unset _vw_kind _vw_stamp _vw_want _vw_have
fi

# ── ~/Downloads inbox (downloads-to-drive) ───────────────────────────────────
# The design is in scripts/downloads-to-drive.sh. Wrong
# states here: the 2026-09-05 symlink still in place, or the sweep agent not
# loaded (this item's test was inverted and fired every switch until 2026-09-07).
if feat_on downloadsSweep && [ -n "${SC_DOWNLOADS_DIR:-}" ]; then
  if [ -L "$HOME/Downloads" ]; then
    item "Downloads is still the 2026-09-05 symlink (AirDrop and the Dock stack break) — restore the inbox folder" \
         "downloads-to-drive --activation"
  elif [ -z "${SC_LABEL_PREFIX:-}" ]; then
    # A paths.env from before the label prefix was rendered into it: the
    # agent cannot be asked for by name, and saying nothing would hide that.
    item "paths.env has no SC_LABEL_PREFIX, so the downloads-sweep agent was not checked" "nix-switch"
  elif ! launchctl print "gui/$(id -u)/$SC_LABEL_PREFIX.downloads-sweep" >/dev/null 2>&1; then
    item "The downloads-sweep agent is not loaded — files left in ~/Downloads are not moving to Drive" "nix-switch"
  fi
fi
if { feat_on downloadsSweep || feat_on filing; } \
   && [ -d "$HOME/Downloads.local" ] && [ -n "$(ls -A "$HOME/Downloads.local" 2>/dev/null)" ]; then
  dl_n="$(find "$HOME/Downloads.local" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
  item "Held-back downloads: ~/Downloads.local has $dl_n item(s) kept OFF Drive ($(du -sh "$HOME/Downloads.local" 2>/dev/null | cut -f1)) — cracked installers are never uploaded; delete them, or move what is legitimate into ~/Downloads" \
       "open ~/Downloads.local    # the folder removes itself once empty"
  unset dl_n
fi

# ── Remote Login: the phone's mosh + tmux route ──────────────────────────────
# hosts/common/remote-shell.nix asserts Apple's sshd on every switch (launchd
# first, the FDA-gated systemsetup as the fallback) and hardens it to KEY-ONLY
# auth. Two things can leave that unusable, and both are visible from here.
#
# READ THE BANNER, NOT THE PORT (corrected 2026-09-20 by the PR #28 review).
# sshd here is socket-activated: LAUNCHD owns the listener and execs sshd per
# connection, so `nc -z 127.0.0.1 22` succeeds even when sshd dies immediately
# -- including on a sshd_config this repo itself newly writes and sshd refuses
# to parse, which is the one failure this check exists for. The banner proves
# sshd actually ran (measured: `printf '' | nc -w 2 127.0.0.1 22` prints
# "SSH-2.0-OpenSSH_10.5"). Still loopback only and bounded at a second, so
# rule 1 holds. The output is captured rather than piped into grep because
# this script runs under `set -o pipefail` and nc's own exit status would
# otherwise decide a pipeline grep had already answered.
#
# The other steps this route needs cannot be checked from here at all and are
# documented instead of nagged about: the PHONE has to be on the same private
# network (nothing on the Mac can see whether it is), and a phone client's mosh
# support may be behind a paid tier. docs/remote-access.md has
# the Mac's side of the route. A stamped once-per-host notice was considered
# and dropped: `pending` has no
# acknowledge mechanism, and a reminder that cannot be dismissed would print on
# every switch forever, which is rule 2.
if [ "${SC_REMOTE_SHELL:-0}" = 1 ]; then
  rs_banner="$(printf '' | /usr/bin/nc -G 1 -w 1 127.0.0.1 22 2>/dev/null | head -1)"
  case "$rs_banner" in
    SSH-*)
      # sshd is genuinely up. With passwords refused, an authorized_keys that
      # is missing or carries no key means NO login is possible -- and the
      # port answers either way, so nothing else would say so.
      rs_ak="$HOME/.ssh/authorized_keys"
      if [ ! -s "$rs_ak" ] || ! grep -qE '^(ssh|ecdsa|sk)-' "$rs_ak" 2>/dev/null; then
        item "Remote Login is on but ~/.ssh/authorized_keys is empty or missing — key-only SSH means NO login can succeed" \
             "put this Mac's ~/.ssh/id_*.pub in \"\$SC_SSH_DIR\", then: sync-ssh-keys"
      else
        # A LOOP, not `ls <glob>`: under `shopt -s nullglob` an unmatched glob
        # vanishes and a bare `ls` succeeds against the working directory, so
        # the check would never fire. This script does not set nullglob today,
        # but the same line in sync-ssh-keys.sh did and was silently dead.
        rs_phone=0
        for rs_f in "${SC_SSH_DIR:-/nonexistent}"/authorized_keys.d/*.pub; do
          [ -f "$rs_f" ] && { rs_phone=1; break; }
        done
      fi
      if [ -n "${SC_SSH_DIR:-}" ] && [ "${rs_phone:-1}" -eq 0 ]; then
        # Only while that folder holds nothing: the phone's key is the last
        # step of the route and the only one a Mac can see is still undone.
        item "No phone key yet: $SC_SSH_DIR/authorized_keys.d holds no *.pub, so only this fleet's own keys can log in" \
             "copy the public key from the SSH client on the iPhone, then: remote-access add-key --clipboard && sync-ssh-keys"
      fi
      ;;
    *)
      item "Remote Login is not answering on port 22 — the phone's SSH route (mosh + tmux over the private network) cannot reach this Mac" \
           "grant-fda && nix-switch    # or System Settings > General > Sharing > Remote Login"
      ;;
  esac
  # An MDM firewall payload (Jamf on the work Mac, 2026-10-26) makes
  # socketfilterfw refuse every change, root included, and drops every entry
  # it did not declare, so activation cannot allow mosh-server and says so
  # without a warning. This is where the owner hears it: only while the
  # firewall is on, the payload is present and mosh-server is not allowed
  # (an IT-declared allow makes it vanish). Reads only, no root.
  rs_fw=/usr/libexec/ApplicationFirewall/socketfilterfw
  if [ -e "/Library/Managed Preferences/com.apple.security.firewall.plist" ] \
     && "$rs_fw" --getglobalstate 2>/dev/null | grep -q 'State = [12]'; then
    rs_mosh="$(readlink -f /run/current-system/sw/bin/mosh-server 2>/dev/null || true)"
    rs_list="$("$rs_fw" --listapps 2>/dev/null || true)"
    if [ -n "$rs_mosh" ] && ! printf '%s\n' "$rs_list" | grep -A1 -F "$rs_mosh" | grep -q Allow; then
      item "The MDM-managed firewall blocks mosh-server: the phone's mosh route hangs at 'Connecting...' (SSH still works)" \
           "use SSH (not mosh) from the phone for this Mac, or ask IT to allow code-signing identifier 'mosh-server' in the firewall profile"
    fi
  fi
  unset rs_banner rs_ak rs_phone rs_f rs_fw rs_mosh rs_list
fi

# ── Apple Mail filing keys (mail-quick-actions) ──────────────────────────────
# Control-Shift-F/W/R drive Mail's own Move To menu via Automator Workflow
# Runner, which macOS never prompts for: a refused grant fails -1719, posts a
# notification and leaves this marker (stamp read, network-free), cleared by
# the next successful run.
mqa_denied="$HOME/.cache/system-config/mail-quick-actions.accessibility-denied"
if feat_on mailRules && [ -f "$mqa_denied" ]; then
  # macOS 27 moved the Accessibility grant to another pane (name per version:
  # lib/privacy-pane.sh); the new row may not show even though the grant is
  # live (measured 2026-09-04).
  item "Mail filing keys (Control-Shift-F/W/R) are blocked: Automator Workflow Runner has no Accessibility grant (refused $(head -1 "$mqa_denied"))" \
       "System Settings > Privacy & Security > $(sc_override_pane) > + > Shift-Cmd-G > /System/Library/Frameworks/AppKit.framework/Versions/C/XPCServices/WorkflowServiceRunner.xpc > Open"
fi

# ── Apple Mail: the three folders on Exchange accounts ───────────────────────
# mail-mailboxes makes Follow Up / Waiting / Read Through on IMAP accounts,
# but a folder Mac Mail creates on Exchange never reaches iOS (measured
# 2026-09-05) -- those must come from the iPhone. Asked only when Mail is
# already running: one bounded Apple event round.
if feat_on mailRules && pgrep -x Mail >/dev/null 2>&1 && command -v mail-mailboxes >/dev/null 2>&1; then
  _mm_out="$(/usr/bin/mktemp -t pending-mail)"
  bounded_capture 30 1 "$_mm_out" mail-mailboxes --check || :
  while IFS= read -r acct; do
    [ -n "$acct" ] && item "Mail: Exchange account '$acct' lacks the Inbox Zero folders (a Mac-created Exchange folder never reaches iOS)" \
         "on the iPhone: Mail > Mailboxes > Edit > New Mailbox, location = $acct, for Follow Up / Waiting / Read Through"
  done < <(sed -n 's/^mail-mailboxes: exchange \([^:]*\):.*/\1/p' "$_mm_out")
  rm -f "$_mm_out"
fi

# ── Xcode / Apple sign-in ────────────────────────────────────────────────────
# --check: 1 = a sign-in is the fix (the last unattended fetch could not pass
# Apple's gate, or Xcode is absent with no session), 2 = Xcode is absent but a
# session is stored (a fetch fixes it; asking for a sign-in would not).
# `xcode-signin` is a shell ALIAS (shell.nix), never a binary on PATH, so the
# old `command -v xcode-signin` guard was always false and this item never
# fired -- call the script directly with the paths.env paths the alias passes.
xc_script="$(sc_fleet_scripts "${SC_SYSTEM_REPO:-/nonexistent}")/xcode-signin.sh"
# The shared manifest is fleet's; a flake of your own has only its layer.
xc_manifest="$(sc_fleet_file app-sources.json "${SC_SYSTEM_REPO:-/nonexistent}")"
# A Mac that installs no vendor apps (sc.features.appInstallers off), or that
# skips the Xcode entry (sc.apps.skip, by stem, file or full key), is not
# waiting for an installer.
feat_on appInstallers || xc_script=""
case " ${SC_APPS_SKIP:-} " in
  *" Xcode_27_beta "*|*" Xcode_27_beta.xip "*|*" common/Xcode_27_beta.xip "*) xc_script="" ;;
esac
if [ -f "$xc_script" ] && [ -f "$xc_manifest" ]; then
  bash "$xc_script" --check "$xc_manifest" \
    "${SC_INSTALLERS_CACHE:-$HOME/.cache/system-config/installers}" >/dev/null 2>&1; xc_rc=$?
  case "$xc_rc" in
    1) item "Xcode installer needs an Apple sign-in (xcodes authenticates only during a download)" \
            "xcode-signin" ;;
    2) item "Xcode is not installed (the Apple session is stored, so a fetch does it)" \
            "update-apps && install-apps    # or simply the next nix-switch on a network" ;;
  esac
  unset xc_rc xc_script xc_manifest
fi

# ── Microsoft 365 (the personal Mac: Word / Excel / PowerPoint / OneDrive) ──────────
# Activation is a Microsoft-account sign-in no installer can perform. Read-only:
# a subscription licence lands in the Office group container's Licenses folder
# (a volume licence in com.microsoft.office.licensingV2.plist); OneDrive keeps
# one settings folder per signed-in account.
if [ -d "/Applications/Microsoft Word.app" ]; then
  lic="$HOME/Library/Group Containers/UBF8T346G9.Office/Licenses"
  if [ -z "$(ls -A "$lic" 2>/dev/null)" ] && [ ! -f /Library/Preferences/com.microsoft.office.licensingV2.plist ]; then
    item "Microsoft 365 is installed but not activated -- sign in once with the Microsoft account (Word, Excel and PowerPoint share it)" "open -a 'Microsoft Word'    # Sign in > Activate"
  fi
fi
if [ -d "/Applications/OneDrive.app" ]; then
  od_signed=0
  for d in "$HOME/Library/Application Support/OneDrive/settings" \
           "$HOME/Library/Containers/com.microsoft.OneDrive-mac/Data/Library/Application Support/OneDrive/settings"; do
    [ -n "$(ls -d "$d"/Personal "$d"/Business* 2>/dev/null)" ] && od_signed=1
  done
  [ "$od_signed" -eq 1 ] || item "OneDrive is installed but not signed in" "open -a OneDrive    # sign in, pick the folder location"
fi

# ── Adobe Creative Cloud (the personal Mac) ──────────────────────────────────────────
# The manifest installs the desktop app only; sign-in and the Adobe apps
# themselves come from it, by hand. Read-only: a signed-in account leaves a
# per-account prefs file in OOBE (com.adobe.acc.<hex id>.prefs).
acc="/Applications/Utilities/Adobe Creative Cloud/ACC/Creative Cloud.app"
if [ -d "$acc" ]; then
  acc_signed=0
  for f in "$HOME/Library/Application Support/Adobe/OOBE"/com.adobe.acc.[0-9A-F][0-9A-F][0-9A-F][0-9A-F]*.prefs; do
    [ -f "$f" ] && acc_signed=1 && break
  done
  [ "$acc_signed" -eq 1 ] || item "Adobe Creative Cloud is installed but not signed in -- sign in once, then install the Adobe apps from it" "open '$acc'"
fi

# ── OpenDisplay (the personal Mac) ────────────────────────────────────────────────────
# The extended-display sender needs Screen Recording and Accessibility, which
# only the user can grant, and it asks for both on its first launch. Read-only:
# the app's defaults domain exists only once it has run (Sparkle writes
# SUHasLaunchedBefore there), and macOS 27's TCC database cannot be read for a
# per-app grant (see the Full Disk Access block above), so "never opened" is
# the one condition this can state truthfully.
od="/Applications/OpenDisplay.app"
if [ -d "$od" ] && [ ! -f "$HOME/Library/Preferences/com.peetzweg.opensidecar.mac.plist" ]; then
  item "OpenDisplay is installed but has never been opened -- open it once and grant Screen Recording and Accessibility when it asks" "open '$od'"
fi

# ── Progressive Downloader Plus (the personal Mac) ────────────────────────────────────
# Plus is stored per app version (psFeatures, keyed by CFBundleShortVersionString)
# and a new version gets it back from the vendor's API only at its first launch
# (measured 2026-10-26: about a minute). A version nobody has opened yet, or a
# re-grant the API refused, therefore looks exactly like "Plus is gone", which
# is how it was lost that day. Read by file path: `defaults` resolves com.PS.PSD
# to the App Store copy's container while that container exists. The licence
# story and the re-activation steps are the entry's _note in this Mac's manifest.
pd="/Applications/Progressive Downloader.app"
pd_prefs="$HOME/Library/Preferences/com.PS.PSD.plist"
# The entry is in this Mac's own manifest (hosts/<host>/app-sources.json): the
# app is declared for the Mac it is installed on, and that is the Mac this
# report runs on.
pd_note="jq -r '.apps[\"ProgressiveDownloader.dmg\"]._note' '$repo/hosts/${SC_HOST:-<this host>}/app-sources.json'"
if [ -d "$pd/Contents/_MASReceipt" ]; then
  # The App Store installs INTO any bundle carrying com.PS.PSD (measured
  # 2026-10-26), and a switch then counts the overwritten bundle as present,
  # so only this check notices that the vendor build is gone.
  item "Progressive Downloader.app is the App Store build, not the vendor's -- trash it and switch again to reinstall the vendor build" "open -R '$pd'"
elif [ -d "$pd" ]; then
  pd_ver="$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$pd/Contents/Info.plist" 2>/dev/null)"
  pd_checked="$(/usr/bin/plutil -extract psReceiptChecked raw -o - "$pd_prefs" 2>/dev/null)"
  # Captured, not piped into grep -q: under pipefail an early grep exit can
  # SIGPIPE the producer and read as "not found".
  pd_feats="$(/usr/bin/plutil -extract psFeatures raw -o - "$pd_prefs" 2>/dev/null \
    | /usr/bin/base64 -D 2>/dev/null | /usr/bin/plutil -p - 2>/dev/null)"
  if [ ! -f "$pd_prefs" ]; then
    item "Progressive Downloader has never been opened -- open it once; Plus then needs the App Store copy's receipt (steps: $pd_note)" "open '$pd'"
  elif [ "$pd_checked" != "true" ]; then
    item "Progressive Downloader Plus is not activated (psReceiptChecked is not true) -- re-activate it from the App Store copy's receipt, steps in the manifest note" "$pd_note"
  # The version KEY only: the archive's per-version flags are references into
  # its object table, and a key the server wrote with every flag false would
  # pass. It has never been seen; resolving the references is not worth it.
  elif [ -n "$pd_ver" ] && [[ "$pd_feats" != *"\"$pd_ver\""* ]]; then
    item "Progressive Downloader $pd_ver has no Plus yet -- open it once; the vendor's API (de.macpsd.net) grants it again within about a minute" "open '$pd'"
  fi
  if [ -d /Applications/PD.app ] && [ "$pd_checked" = "true" ]; then
    item "PD.app, the App Store copy, is still installed after Plus was activated -- trash it, or its Safari extension replaces Progressive Downloader's" "open -R /Applications/PD.app"
  fi
fi

# ── Agent screens: AgenticScreens.app (both hosts, the agent-screen backend) ─
# tools-update builds the app from the repository's newest commit
# (agentic-screens-install.sh; scripts/agentic-screens.pin is the first-run
# fallback) and writes every
# outcome to <state>/last-result as "<epoch><TAB>ok|skipped|failed<TAB><reason>".
# No app installed is an item only when that file says why (a skip is never
# fatal to a switch, so this is the one place it is visible) or when the
# installer has never run.
#
# Installed, the tool needs two grants for itself (the fleet runs it with
# AGENTIC_SCREENS_RESPONSIBLE=self, see scripts/agent-screen.sh): Screen
# Recording for the recording and the picture-in-picture mirror, Accessibility
# for typing and clicking into the picture-in-picture and for closing the
# agent window. macOS never prompts for either, so the owner adds the app by
# hand. Both live in the SYSTEM database (-rw-r--r-- root:wheel), readable
# without Full Disk Access (measured 2026-09-26 for Screen Recording on
# the personal Mac). The bundle id is read from the app, never written as a
# literal, because that is what TCC keys on. auth_value 2 allowed, 0 denied, no row =
# never asked; anything but 2 is the item, repeated at every run until it is
# granted. An unreadable database says nothing: "unknown" is not a step.
# PENDING_AGENTIC_SCREENS_APP, PENDING_AGENTIC_SCREENS_RESULT and
# PENDING_TCC_DB exist for the offline suite (test/agentic-screens/pending.sh)
# and nothing sets them.
as_app="${PENDING_AGENTIC_SCREENS_APP:-/Applications/AgenticScreens.app}"
as_result="${PENDING_AGENTIC_SCREENS_RESULT:-$HOME/.local/state/system-config/agentic-screens/last-result}"
as_tcc="${PENDING_TCC_DB:-$DA_TCC_DB}"
as_grants_missing=0
# agent-screen, and the app behind it, belong to sc.features.safariBridge.
if ! feat_on safariBridge; then
  :
elif [ ! -d "$as_app" ]; then
  IFS=$'\t' read -r _ as_kind as_why < "$as_result" 2>/dev/null || as_kind=""
  case "${as_kind:-}" in
    skipped|failed)
      item "Agent screens (AgenticScreens.app) are not installed -- the build ${as_kind}: ${as_why:-no reason recorded}" \
           "tools-update    # retries the build of the newest commit" ;;
    *)
      item "Agent screens (AgenticScreens.app) have not been built on this Mac yet" \
           "tools-update    # builds it from the newest commit; needs Xcode (Swift 6) and git" ;;
  esac
# A database that does not answer is a grant nobody can read, not a missing
# one: `test -r` asks the file mode, which macOS's privacy refusal is not in.
elif /usr/bin/sqlite3 -readonly "$as_tcc" "SELECT 1 FROM access LIMIT 1;" >/dev/null 2>&1; then
  as_id="$(/usr/bin/defaults read "$as_app/Contents/Info" CFBundleIdentifier 2>/dev/null)"
  as_missing=""
  if [ -n "$as_id" ]; then
    for as_pair in "kTCCServiceScreenCapture:Screen Recording" "kTCCServiceAccessibility:Accessibility"; do
      as_auth="$(/usr/bin/sqlite3 -readonly "$as_tcc" \
        "SELECT auth_value FROM access WHERE service='${as_pair%%:*}' AND client='$as_id' LIMIT 1;" 2>/dev/null)"
      [ "${as_auth:-}" = 2 ] || as_missing="${as_missing:+$as_missing and }${as_pair#*:}"
    done
    if [ -n "$as_missing" ]; then
      as_grants_missing=1
      item "AgenticScreens has no $as_missing permission -- agent-screen's picture-in-picture, recording and window control need both Screen Recording and Accessibility; macOS never asks, so add AgenticScreens with the + button and turn it on" \
           "open 'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture'    # and ?Privacy_Accessibility"
    fi
  fi
fi

# ── Agent screens: the last `agent-screen selftest` verdict ──────────────────
# The selftest runs the whole dedicated-run path (Safari automation, a virtual
# display, the bridge's tab, a visible page, a picture-in-picture that is not
# blank) on a stand-in owner display. It opens displays and Safari windows, so
# it is NEVER run from here; it records its verdict
# ("epoch<TAB>code<TAB>reason") in ~/.local/state/agentic-screens-selftest.tsv
# (beside the tool's state directory, not under it), and this reads that. Never
# run on a Mac that has the app is an item too, since a fresh Mac's first agent
# run is the wrong moment to find out, and so is the first run after the
# install. A code-15 verdict (blank picture-in-picture) is the grants item
# above already, so it is not said twice.
st_file="${PENDING_AGENT_SCREEN_VERDICT:-$HOME/.local/state/agentic-screens-selftest.tsv}"
if feat_on safariBridge && [ -d "$as_app" ]; then
  if [ ! -r "$st_file" ]; then
    item "Agent screens have never been checked on this Mac -- run the selftest once after the install (bootstrap --auths walks through anything it finds missing)" \
         "agent-screen selftest"
  else
    IFS=$'\t' read -r _ st_code st_reason < "$st_file" || true
    if [ -n "${st_code:-}" ] && [ "$st_code" != 0 ] && ! { [ "$st_code" = 15 ] && [ "$as_grants_missing" = 1 ]; }; then
      # In a flake of one's own, fleet's copy of bootstrap.sh carries fleet's
      # example host and clone path: the generation's rendering is the one
      # that knows this Mac (paths.env, SC_BOOTSTRAP), and a generation that
      # renders none (sc.features.bootstrapCopy off) has no walk-through to
      # name.
      st_fix="bash $(sc_fleet_scripts "${SC_SYSTEM_REPO:-<your checkout>}")/bootstrap.sh --auths   # then: agent-screen selftest"
      if sc_own_flake "${SC_SYSTEM_REPO:-}"; then
        if [ -n "${SC_BOOTSTRAP:-}" ]; then st_fix="bash $SC_BOOTSTRAP --auths   # then: agent-screen selftest"
        else st_fix="agent-screen selftest"; fi
      fi
      item "Agent screens: the last selftest failed (exit $st_code): ${st_reason:-no reason recorded}" \
           "$st_fix"
    fi
  fi
fi
unset as_app as_result as_tcc as_kind as_why as_id as_pair as_auth as_missing as_grants_missing st_file st_code st_reason st_fix

# ── Tailscale personal tailnet (personal role) ───────────────────────────────
# hosts/common/tailscale.nix installs tailscaled when sc.features.tailscale is
# on; the login is the one step no switch can do. Keyed on what the switch
# installed (the daemon plist, measured on the personal Mac 2026-09-26), never on a
# hostname. `tailscale status --json` is local (it asks tailscaled over its
# socket, no network) and bounded, so a wedged daemon cannot stall a switch;
# BackendState "Running" is signed in and up, anything else is the item. The
# CLI is looked up on PATH, then at the system profile, because this runs
# from activation where PATH is store-only. PENDING_TAILSCALED_PLIST and
# PENDING_TAILSCALE exist for test/bootstrap/agent-screens-tailscale.sh.
ts_plist="${PENDING_TAILSCALED_PLIST:-/Library/LaunchDaemons/com.tailscale.tailscaled.plist}"
ts_bin="${PENDING_TAILSCALE:-$(command -v tailscale 2>/dev/null || echo /run/current-system/sw/bin/tailscale)}"
ts_covered=0
if [ -f "$ts_plist" ] && [ -x "$ts_bin" ]; then
  ts_covered=1
  ts_out="$(mktemp "${TMPDIR:-/tmp}/pending-ts.XXXXXX")"
  bounded_capture 10 1 "$ts_out" "$ts_bin" status --json || :
  ts_state="$(jq -r '.BackendState // empty' "$ts_out" 2>/dev/null)"
  rm -f "$ts_out"
  [ "${ts_state:-}" = Running ] || \
    item "Tailscale is not up (${ts_state:-no answer from tailscaled}) -- sign in with the same account as the Pixel and iPhone" \
         "sudo tailscale up --accept-dns=false"
fi
unset ts_plist ts_bin ts_out ts_state

# ── The private networks remote access comes in over ──────────────────────────
# sc.remoteShell.networks, where sshd admits logins from those only
# (hosts/common/remote-shell.nix): a network that cannot carry the phone leaves
# a Mac that looks reachable and is not. Named here are the states a person has
# to clear; a client merely disconnected is the owner's own choice of moment.
# A tailscaled this flake installed already has its item above. fleet never
# installs, sets up or signs in NetBird: each NetBird line is for the owner.
pa_nets=""
[ "${SC_REMOTE_SHELL:-0}" = 1 ] && pa_nets="${SC_REMOTE_NETWORKS:-}"
for pa_net in $pa_nets; do
  [ "$pa_net" = tailscale ] && [ "$ts_covered" = 1 ] && continue
  mesh_load "$pa_net" || continue
  case "$pa_net:$(mesh_state "$pa_net")" in
    tailscale:absent)
      item "Tailscale is a chosen network for remote access but is not installed here" \
           "sc.features.tailscale = true; in this host's default.nix, then nix-switch" ;;
    tailscale:signed-out)
      item "Tailscale is not signed in -- the phone cannot reach this Mac over it" \
           "tailscale up    # then: remote-access doctor" ;;
    netbird:absent)
      item "NetBird is a chosen network for remote access but its client is not installed here" \
           "install your organisation's NetBird client (fleet does not set it up), then: remote-access doctor" ;;
    netbird:signed-out)
      item "NetBird is not signed in -- the phone cannot reach this Mac over it" \
           "netbird up    # sign in with your organisation's login" ;;
    netbird:no-peers)
      item "NetBird is connected, but the server offers this Mac no devices: its access rules decide that, so the phone cannot reach it" \
           "ask whoever runs the NetBird server to let your phone reach this Mac, then: remote-access status" ;;
  esac
done
unset pa_nets pa_net ts_covered

# ── The two other agentic CLIs, and the logins only a human can do ──────────
# Both sign in through a browser, once per Mac, into the owner's own account:
# there is no API key anywhere in this flake for either (the owner's decision,
# 2026-09-20). Neither login survives an erase, so both come back on a fresh
# Mac exactly like `gh auth login` and the two Claude Code identities -- which
# is the whole reason they are named here rather than in a commit message.
#
# Gated on what the HOST declared (SC_CODEX_CLI / SC_ANTIGRAVITY_CLI), so the
# work Mac prints nothing, and on the binary being present, because a declared
# tool that has not been installed yet is tools-update's business and not a
# human's.

# Codex: a pure FILE probe, the shape the gh/gcloud block above uses. `codex
# doctor --json` names the file itself -- "auth file:
# $CODEX_HOME/auth.json", "auth storage mode: File" -- and `codex login
# status` answers "Not logged in" from that file alone in 18 ms with no
# network, which is what makes the file safe to trust here.
#
# The MCP sign-ins ride along in the command text rather than as their own
# item, and that is a KNOWN GAP stated rather than papered over: where a
# COMPLETED `codex mcp login` grant is stored was not observable without an
# account (an interrupted login wrote nothing anywhere we could see), so
# nothing local can tell an authenticated server from an unauthenticated one
# yet. `codex mcp list` can, but it is the client asking the server, which
# rule 1 forbids here.
if [ "${SC_CODEX_CLI:-0}" = "1" ] && command -v codex >/dev/null 2>&1; then
  if [ ! -s "${CODEX_HOME:-$HOME/.codex}/auth.json" ]; then
    item "Codex CLI is not signed in -- every codex run fails until this is done once on this Mac" \
         "codex login    # then: codex mcp login indmoney (NOT growwmcp -- blocked server-side); Atlassian shares ~/.mcp-auth with every other client and is its own item above"
  fi
fi

# The generator's credential guard is a STUCK STATE and it says so here rather
# than in one line of switch scroll (2026-09-20, PR #65 review): while
# ~/.codex/config.toml holds credential-shaped keys the generator will not
# rewrite it, so the declared floor and the GitHub token stop regenerating for
# good. The marker is DATA (one path) written by generate-mcp-config.sh and
# cleared by the next run that does write; read, never sourced.
_codex_stuck="$HOME/.cache/system-config/codex-config.not-written"
if [ -s "$_codex_stuck" ]; then
  read -r _codex_stuck_path < "$_codex_stuck"
  item "Codex's config.toml holds credential-shaped keys, so the flake stopped rewriting it -- its floor and its GitHub token are now frozen" \
       "less \"${_codex_stuck_path:-$HOME/.codex/config.toml}\"    # move what codex wrote aside, then: mcp-refresh"
fi
unset _codex_stuck _codex_stuck_path

# A host that turned the feature OFF keeps ~/.codex/auth.json, deliberately --
# deleting a sign-in is worse than leaving one. But nothing rotates it any
# more, and an OpenAI refresh token sitting unattended is the exact shape of
# the 2026-08-22 removal, so it is named once rather than forgotten.
if [ "${SC_CODEX_CLI:-0}" != "1" ] && [ -s "${CODEX_HOME:-$HOME/.codex}/auth.json" ]; then
  item "Codex is not declared on this Mac but its sign-in is still on disk, and nothing rotates it now" \
       "codex logout    # or: rm ${CODEX_HOME:-\$HOME/.codex}/auth.json"
fi

# agy: two local signals, MEASURED against a real signed-in tree on
# 2026-09-21 (the owner logged in on generation 79). Both are local and
# network-free. This replaces a pair of guesses that were wrong on BOTH
# counts and made `pending` print "not signed in" to a signed-in Mac:
#
#   WRONG, 2026-09-20: `~/.gemini/antigravity/` as the session directory.
#     That path does not exist and never did -- it appears in the binary
#     (artifacts, transcript.jsonl) but belongs to another surface. agy's
#     own state is `~/.gemini/antigravity-cli/`, with `-cli`.
#   WRONG, 2026-09-20: a candidate list of keychain SERVICE names
#     (antigravity, Antigravity, antigravity-cli, "Antigravity CLI", agy).
#     The real item is service `gemini`, account `antigravity`.
#
# (1) ~/.gemini/antigravity-cli/cache/onboarding.json -- the primary signal,
#     and the one that is agy-specific and LOGIN-ONLY. Measured by running
#     agy in two scratch HOMEs whose authentication failed and diffing them
#     against the signed-in tree: `brain/`, `conversations/`,
#     `jetski_state.pbtxt`, `settings.json` and `installation_id` are written
#     WITHOUT a login and are therefore useless as signals, while
#     `cache/onboarding.json`, `mcp/`, `bin/` and `implicit/` appear only
#     after one. onboarding.json is the semantic one -- it records that the
#     human finished onboarding, which follows the sign-in.
#
# (2) The keychain item, service `gemini` account `antigravity`, class genp.
#     `security find-generic-password -s gemini -a antigravity` is a local
#     lookup that exits 0 when present and 44 when absent, prints attributes
#     only and raises no unlock prompt; `-w` is never passed, so no secret is
#     ever read. Its `mdat` moved to the exact minute of the login, which is
#     what identifies it.
#
#     A SECOND item exists and is NOT this one: service "Gemini Safe Storage",
#     account "Gemini Keys". Its cdat and mdat are both 2026-07-12 and neither
#     moved at the login -- it is the Electron/Chromium "<App> Safe Storage"
#     encryption key left by the Antigravity IDE era, not a CLI credential.
#     Told apart by attributes alone, never by reading either.
#
#     On THIS Mac the `gemini`/`antigravity` item was CREATED 2026-07-11,
#     before agy existed here, so its presence alone does not prove an agy
#     login on a machine with that history; on a fresh Mac the login creates
#     it. That is why it is the second signal and not the only one.
#
# ~/.gemini is SHARED with the `gemini-cli` package in packages.nix (a bare
# `gemini --version` creates ~/.gemini and projects.json.* in it), so every
# path here names `antigravity-cli/`, which agy alone writes.
if [ "${SC_ANTIGRAVITY_CLI:-0}" = "1" ] && command -v agy >/dev/null 2>&1; then
  agy_state="$HOME/.gemini/antigravity-cli"
  agy_signed_in=0
  [ -s "$agy_state/cache/onboarding.json" ] && agy_signed_in=1
  if [ "$agy_signed_in" -eq 0 ] \
     && security find-generic-password -s gemini -a antigravity >/dev/null 2>&1; then
    agy_signed_in=1
  fi
  if [ "$agy_signed_in" -eq 0 ]; then
    item "Antigravity CLI (agy) is not signed in -- it prints an authorization URL and waits 60 s on every run until this is done once" \
         "agy    # Google account in a browser, then /exit"
  fi

  # These OAuth servers are stdio proxies through mcp-remote. Their URL
  # spelling matches the shared token-cache key, so an existing grant is reused.
  # If no tools were listed yet, an interactive proxy start may need one
  # browser callback. agy's native Authenticate action is not this path.
  if [ "$agy_signed_in" -eq 1 ]; then
    for agy_mcp_server in atlassian growwmcp indmoney; do
      if [ ! -d "$agy_state/mcp/$agy_mcp_server" ]; then
        item "agy has not listed tools from $agy_mcp_server yet -- its mcp-remote proxy may need an interactive OAuth callback" \
             "open agy interactively -> /mcp -> highlight $agy_mcp_server -> Restart; complete the browser callback if offered    # shared mcp-remote cache"
      fi
    done
    unset agy_mcp_server
  fi

  # NO TELEMETRY ITEM HERE, deliberately (2026-09-21). agy 1.2.7 persists no
  # telemetry setting at all -- it drops `enableTelemetry` whether set true or
  # false, carries no AGY_*/ANTIGRAVITY_*/GEMINI_* telemetry environment
  # variable, honours no DO_NOT_TRACK or OTEL_SDK_DISABLED, and its onboarding
  # record holds only two completion flags. That is worth knowing and is NOT a
  # pending step: nothing a human does here clears it, so an item for it would
  # print on every switch for ever and cost `pending` the one property that
  # makes it worth reading -- silence when there is nothing to do. It lives in
  # the README and agy-settings.base.json
  # instead, which is where someone deciding whether to run agy will look.

  unset agy_signed_in agy_state
fi

# ── Foundation Models CLI licence (fm-task) ──────────────────────────────────
# /usr/bin/fm ships with macOS 27.2+ but its Legal Notice & Terms must be
# agreed INTERACTIVELY (`fm license`, no non-interactive flag agrees it --
# claude-rules/model-routing.md, ~/.cache/system-config/fm/
# research-2026-09-20.md) before `fm-task` -- or anything else calling
# `fm respond`/`fm count-tokens` -- can answer. This matters because the
# licence is a per-Mac agreement outside any file the flake writes: a fresh
# Mac starts unagreed no matter how many times it switches. Bounded (5 s),
# and read only through `fm license --status`, never by touching the
# private store that answer comes from.
if [ -x /usr/bin/fm ]; then
  fm_lic_out="$(mktemp)"
  bounded_capture 5 1 "$fm_lic_out" /usr/bin/fm license --status
  if ! grep -Eiq 'agreed to license' "$fm_lic_out" 2>/dev/null; then
    item "Foundation Models CLI licence not agreed -- fm-task cannot answer until this is done once" \
         "sudo fm license    # run in a terminal and agree; fm needs a privileged user for it (2026-09-27)"
  fi
  rm -f "$fm_lic_out"; unset fm_lic_out
fi

# ── Safari per-site UA spoof (the Claude for Safari extension) ──────────────
# Since 2026-09-01 the per-site Chrome spoof (the employer's sites, Slack) lives in
# the extension, not Safari's own UA -- those products show "unsupported
# browser" wherever it is not loaded. Two invisible states: a stale installed
# build (tools-update is 24h-gated) and a Safari running since before the
# bundle was replaced (needs a REAL quit). Per-profile enablement has no
# reliable read from here, so it stays in CLAUDE.md, not nagged.
# /usr/bin explicitly: Nix coreutils shadow BSD stat/date on this PATH.
appex_mf="/Applications/Claude for Safari.app/Contents/PlugIns/Claude for Safari Extension.appex/Contents/Resources/manifest.json"
# The extension is the `claude-for-safari` input since 2026-09-12, so the
# "what should be installed" side is its store path (SC_SRC_CLAUDE_SAFARI from
# paths.env), not a path in this checkout. No fallback: with the variable
# absent there is nothing to compare against and the check self-gates below.
repo_mf="${SC_SRC_CLAUDE_SAFARI:-}/extension/manifest.json"
feat_on safariBridge || repo_mf=""   # no extension is built on a Mac without the bridge
mf_ver() { /usr/bin/python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$1" 2>/dev/null; }
if [ -f "$repo_mf" ]; then
  ext_want="$(mf_ver "$repo_mf")"; ext_have="$(mf_ver "$appex_mf")"
  if [ -n "$ext_want" ] && [ "$ext_want" != "${ext_have:-}" ]; then
    item "Claude for Safari is ${ext_have:-not installed} but the pinned input carries $ext_want — the per-site Chrome spoof (the work sites, Slack) is stale" \
         "tools-update    # then REALLY quit and relaunch Safari"
  elif [ -n "$ext_want" ] && pgrep -x Safari >/dev/null 2>&1; then
    # lstart pads single-digit days with a second space; normalise first.
    saf_lstart="$(ps -p "$(pgrep -x Safari | head -1)" -o lstart= 2>/dev/null | awk '{$1=$1};1')"
    saf_epoch="$(/bin/date -j -f '%a %b %d %T %Y' "$saf_lstart" +%s 2>/dev/null)"
    appex_epoch="$(/usr/bin/stat -f %m "$appex_mf" 2>/dev/null)"
    if [ -n "${saf_epoch:-}" ] && [ -n "${appex_epoch:-}" ] && [ "$saf_epoch" -lt "$appex_epoch" ]; then
      item "Safari has been running since before Claude for Safari $ext_want was installed — it is still on the old extension bundle" \
           "osascript -e 'quit app \"Safari\"' && open -a Safari"
    fi
  fi
fi

# ── Claude Code plugins outside the flake ────────────────────────────────────
# The flake's skill packs load from ~/.claude/skills as pinned inputs and
# never appear in installed_plugins.json; anything that does was hand-
# installed into a mutable cache the other Mac never gets, and its hooks run
# in every session here (the Warp plugin, found 2026-09-07, ran seven hooks
# per session for a terminal no longer installed). Promote it, or remove it.
#
# A MARKETPLACE PLUGIN CAN NOW BE DECLARED TOO (2026-09-21, PR #70), and this
# check had not caught up: `clangd-lsp@claude-plugins-official` is declared in
# home/claude-dev.nix's `marketplacePlugins` and installed by
# claude-plugins-ensure.sh, yet it still appeared here every switch -- and the
# remediation it printed was impossible for that kind, since a marketplace
# plugin has no manifest of its own and can never be a skills-dir `packs`
# entry.
#
# THE DECLARED SET COMES FROM THE BUILT GENERATION, never from the .nix
# source: `pending` reports on the generation that is actually installed, and
# a checkout can be ahead of it or behind it. home-manager renders the
# declaration as the ARGUMENTS of its claude-plugins-ensure call inside its
# own activate script, so that line is the fact -- the same "read the built
# generation's own table" precedent as etc-preflight.sh. A generation that
# predates the mechanism has no such line, the declared set is empty, and
# every installed plugin is reported exactly as before.
#
# The ids are picked out by the `@` in `<name>@<marketplace>`, which the other
# argument (the marketplaces JSON) never contains. Quoted or not: escapeShellArg
# leaves an id with no shell metacharacters bare, which is how the generation
# renders every one of them (2026-10-07; matching only '...' named them all).
# Everything from `--absent` on is the removal list (2026-11-30), which is not
# a declaration: an installed plugin on it is still named here until the
# switch uninstalls it.
_hm_act="$HOME/.local/state/home-manager/gcroots/current-home/activate"
_plug_ok=" "
if [ -r "$_hm_act" ]; then
  _plug_ok=" $(awk '
      /claude-plugins-ensure\.sh/ { inblk = 1 }
      /claude-plugins-ensure\.sh/ { absent = 0 }
      inblk {
        i = index($0, "--absent")
        if (i > 0) { absent = 1; print substr($0, 1, i - 1) }
        else if (!absent) print
        if ($0 !~ /\\[[:space:]]*$/) inblk = 0
      }
    ' "$_hm_act" 2>/dev/null \
    | grep -oE "[A-Za-z0-9._-]+@[A-Za-z0-9._-]+" | tr '\n' ' ') "
fi
ipj="$HOME/.claude/plugins/installed_plugins.json"
# Only where the flake declares Claude's plugins (skillPacks): with it off a
# plugin the user installed is theirs, not drift from a declaration.
if feat_on skillPacks && [ -r "$ipj" ] && command -v jq >/dev/null 2>&1; then
  while IFS= read -r plug; do
    [ -n "$plug" ] || continue
    case "$_plug_ok" in
      *" $plug "*) continue ;;   # declared at user scope by this generation
    esac
    # Split by KIND, because the two have different homes and naming the
    # wrong one sends a human to a list the plugin cannot go in. Anything in
    # installed_plugins.json is a marketplace plugin; the no-`@` branch is
    # the defensive one.
    case "$plug" in
      *@*) # Name the scope(s) it is really installed at: a project-scope copy
           # (a hand install from ~ or from a repo) is not removed by the
           # default `--scope user`, and acts on the project of its cwd.
           _unin=""
           if [ "$(jq -r --arg p "$plug" '(.plugins[$p] // []) | any(.scope == "user")' "$ipj" 2>/dev/null)" = "true" ]; then
             _unin="claude plugin uninstall $plug"
           fi
           while IFS= read -r _pp; do
             [ -n "$_pp" ] || continue
             _unin="${_unin:+$_unin; }(cd '$_pp' && claude plugin uninstall $plug --scope project)"
           done < <(jq -r --arg p "$plug" '(.plugins[$p] // [])[] | select(.scope == "project") | .projectPath // empty' "$ipj" 2>/dev/null)
           [ -n "$_unin" ] || _unin="claude plugin uninstall $plug"
           item "Claude Code marketplace plugin installed outside the flake: $plug" \
                "$_unin    # or declare it: marketplaces + marketplacePlugins in home/claude-dev.nix"
           unset _unin _pp ;;
      *)   item "Claude Code plugin installed outside the flake: $plug" \
                "claude plugin uninstall $plug    # or pin it: one input in flake.nix + the packs list in home/claude-dev.nix" ;;
    esac
  done < <(jq -r '.plugins // {} | keys[]' "$ipj" 2>/dev/null)
fi
unset _hm_act _plug_ok

# ── Claude Code's resume-from-summary dialog dismissed for good ──────────────
# "Don't ask me again" in that dialog writes
# resumeReturnDismissed into the identity's .claude.json and it never returns;
# nothing in the flake may touch that file (rewritten constantly), so the key
# is only named here.
for cj in "$HOME/.claude.json" "$HOME/.claude-personal/.claude.json"; do
  feat_on claudeCode || break
  [ -r "$cj" ] || continue
  if [ "$(jq -r '.resumeReturnDismissed // false' "$cj" 2>/dev/null)" = "true" ]; then
    item "Claude Code's 'Resume from summary' dialog was dismissed for good in $cj" \
         "jq 'del(.resumeReturnDismissed)' '$cj' > '$cj.new' && mv '$cj.new' '$cj'    # with no Claude session running on that identity"
  fi
done

# ── Switch started from an app being removed ─────────────────────────────────
# install-apps.sh will not quit or trash the app the running switch lives in
# (killing a terminal ends the switch mid-activation), so it keeps the app and
# its install record and lists it here. The cure is to run the switch from
# another terminal. A listed app that is gone is a stale line, dropped quietly.
switch_host_marker="$HOME/.cache/system-config/switch-host-app.pending"
if [ -f "$switch_host_marker" ]; then
  sh_left=""
  while IFS= read -r _a; do
    [ -n "$_a" ] && [ -d "${APPS_ROOT:-/Applications}/$_a" ] && sh_left="${sh_left:+$sh_left, }$_a"
  done < "$switch_host_marker"
  if [ -n "$sh_left" ]; then
    item "$sh_left was left in place because the last switch ran inside it; run the switch from Terminal.app to finish removing it" \
         "open -a Terminal    # then: nix-switch --no-update"
  else
    rm -f "$switch_host_marker"
  fi
  unset sh_left _a
fi
unset switch_host_marker

# ── App Store sign-in (mas) ──────────────────────────────────────────────────
# A manifest entry with the "mas" resolver installs through the App Store, and
# `mas` can only reach a session the user signed in to themselves -- nothing
# scripts that. install-apps.sh leaves this marker when an install failed for
# want of one, or when the Store gave no answer inside the wait (a window of
# its own that nobody answered), listing the bundles that are waiting (one per
# line), and clears
# it on the next success. Stamp read, network-free.
appstore_missing="$HOME/.cache/system-config/appstore-session.missing"
if [ -f "$appstore_missing" ]; then
  as_names=""; as_all_present=1
  while IFS= read -r _n; do
    [ -n "$_n" ] || continue
    [ -d "/Applications/$_n" ] || as_all_present=0
    as_names="${as_names:+$as_names, }$_n"
  done < "$appstore_missing"
  if [ -n "$as_names" ] && [ "$as_all_present" -eq 1 ]; then
    # Every app it names is installed: the sign-in happened (by hand, or on
    # a switch that then had no reason to rewrite the marker). Stale stamp,
    # not a pending step -- drop it and say nothing.
    rm -f "$appstore_missing"
  else
    item "The App Store is waiting for you: mas could not install ${as_names:-the App Store entries}" \
         "open -a 'App Store'    # sign in, or get the app there once (or leave it out: sc.apps.skip); then: nix-switch"
  fi
  unset as_names as_all_present _n
fi
unset appstore_missing

# ── iPhone and iPad apps from the App Store (sc.apps.iosFromAppStore) ────────
# `mas` cannot install these, so each stays here until somebody has. macOS keeps
# such an app under any bundle name ("NetBird 2.app" beside another NetBird.app),
# so it is known by the App Store id in its Wrapper, not by its name.
if [ -n "${SC_APPS_IOS_STORE:-}" ]; then
  ios_have=" "
  for ios_meta in "${PENDING_APPS_ROOT:-/Applications}"/*.app/Wrapper/iTunesMetadata.plist; do
    [ -f "$ios_meta" ] || continue
    ios_have="$ios_have$(/usr/bin/plutil -extract itemId raw -o - "$ios_meta" 2>/dev/null) "
  done
  ios_rest="$SC_APPS_IOS_STORE|"
  while [ -n "$ios_rest" ]; do
    ios_one=${ios_rest%%|*}; ios_rest=${ios_rest#*|}
    case "$ios_have" in *" ${ios_one%%=*} "*) continue ;; esac
    item "${ios_one#*=} is not installed -- it is an iPhone app, which only the App Store itself can install" \
         "open 'macappstore://apps.apple.com/app/id${ios_one%%=*}'    # then: Get"
  done
  unset ios_have ios_meta ios_rest ios_one
fi

# ── Selective VPN (sc.selectiveVpn) ──────────────────────────────────────────
# /etc/selective-vpn/base.json exists only where the module is enabled. The
# key file is root-only but its directory is 0755, so existence is readable
# here; the daemon is judged by its sing-box child, which runs only with the
# rendered config in the state dir. Local reads only.
#
# A daemon that is still STARTING has no sing-box child yet: pending runs
# right after activation writes the key (or reloads the daemon after a list
# edit), while the daemon may still be in its API calls (up to ~2 x 15 s plus
# retries). So "not running" is held back while the key or the daemon's log
# changed within the last 180 s -- unless the log's last line is an ERROR:
# a daemon that fails at start is restarted by launchd every 30 s and writes
# an ERROR each time, so its log never goes quiet, and a log-age grace alone
# hid exactly the crash loop this item exists to report (delta review,
# 2026-09-19).
svpn_state=/var/db/selective-vpn
svpn_log=/var/log/selective-vpn.log
svpn_recent() {  # svpn_recent <file>: modified within the last 180 s
  local m
  m=$(/usr/bin/stat -f %m "$1" 2>/dev/null) || return 1
  [ $(( $(date +%s) - m )) -lt 180 ]
}
if [ -f /etc/selective-vpn/base.json ]; then
  if [ ! -f "$svpn_state/private.key" ]; then
    item "Selective VPN is on but has no NordVPN key" \
         "selective-vpn key && nix-switch"
  elif ! pgrep -f "sing-box run.*$svpn_state/config.json" >/dev/null 2>&1 \
       && ! svpn_recent "$svpn_state/private.key" \
       && { ! svpn_recent "$svpn_log" || tail -n 1 "$svpn_log" 2>/dev/null | grep 'ERROR:' >/dev/null; }; then
    item "Selective VPN daemon is not running" \
         "tail -20 $svpn_log"
  fi
fi
unset svpn_state svpn_log
unset -f svpn_recent

# ── Apple Watch approval (sc.features.watchIdSudo, hosts/common/sudo.nix) ───
# Only asked where this generation actually wired the Watch into sudo, which
# the rendered /etc/pam.d/sudo_local says for itself (its line names
# pam_watchid_local.so) -- so a host with the toggle off prints nothing and
# needs no second declaration to read.
#
# The one-time switch, System Settings > Touch ID & Password > "Use Apple
# Watch to unlock your applications and your Mac", is what LocalAuthentication
# checks before it will offer the Watch to anyone. It turns on, together: the
# sudo line (PAM), the SecurityAgent administrator dialogs -- System Settings
# padlocks, `nix-switch --gui-auth`, the Claude sudo grant's dialog -- and
# unlocking the Passwords app's list. It does NOT turn on AutoFill of one
# saved password on a Mac with Touch ID: Safari asks for Touch ID or the login
# password there, never the Watch (reported 2024 and still in 2026; the
# workaround is "Other Passwords...", which does ask the Watch). None of it is
# declarable: there is no preference domain (com.apple.security.AutoUnlock
# does not exist), nix-darwin installs no configuration profiles, and the
# only MDM key (com.apple.applicationaccess allowAutoUnlock) permits the
# feature rather than turning it on; pairing needs both devices and a human.
#
# The switch has no readable state of its own (macOS 27 keeps the user TCC
# database behind SIP). The one readable signal is the Auto Unlock PAIRING
# RECORD, and it is a HEURISTIC, not the switch: a record can outlive the
# toggle being turned off, and pairing several watches or updating watchOS
# can leave a stale one. So this reports only the honest direction -- NO
# record at all means the feature was never set up on this Mac -- and says
# nothing when one exists, which keeps a healthy switch silent and never
# accuses a Mac that is already fine. PENDING_SUDO_LOCAL exists for
# test/watch-auth/run-all.sh.
watch_pam="${PENDING_SUDO_LOCAL:-/etc/pam.d/sudo_local}"
watch_pairings="$HOME/Library/Sharing/AutoUnlock/pairing-records.plist"
if [ -r "$watch_pam" ] && /usr/bin/grep -q 'pam_watchid' "$watch_pam" 2>/dev/null; then
  if ! /usr/bin/plutil -p "$watch_pairings" 2>/dev/null | /usr/bin/grep -q 'Pairing ID'; then
    item "sudo asks the Apple Watch first, but this Mac has no Auto Unlock pairing -- turn on \"Use Apple Watch to unlock your applications and your Mac\" once" \
         "open 'x-apple.systempreferences:com.apple.preferences.password'    # Touch ID & Password > Apple Watch"
  fi
fi
# A sudo_local line whose module will not LOAD fails pam_start, and with it
# every sudo, NOPASSWD rules included ("unable to initialize PAM"; review
# round 3, M1). Activation load-tests every module the file names by path and
# REMOVES sudo_local when one fails (hosts/common/sudo.nix; round 4, H1, L3):
# stock macOS, Apple's own password lines. So there are two states to name. A
# sudo_local this generation renders but that is not there: sudo works, on
# the password alone. A sudo_local naming a module that stopped loading after
# the switch (a macOS update): every sudo fails, and the way back cannot be
# sudo: an administrator dialog removes the file, which is the first state.
# The load check is the one this generation's activation ran (activate names
# it); pam_reattach reads the PAM handle, so it is loaded and resolved, not
# called (scripts/lib/pam-load.sh, which the guard shares). PENDING_SYSTEM
# stands in for /run/current-system in
# test/watch-auth/run-all.sh.
watch_sys="${PENDING_SYSTEM:-/run/current-system}"
watch_rendered="$watch_sys/etc/pam.d/sudo_local"
watch_load=$(/usr/bin/grep -o '[^[:space:]]*/libexec/pam_watchid_local_load' "$watch_sys/activate" 2>/dev/null | /usr/bin/head -n 1)
watch_so=$(pam_refused "$watch_load" "$watch_pam" 2>/dev/null)
if [ -n "$watch_so" ]; then
  item "sudo is locked out: $watch_so, which /etc/pam.d/sudo_local names, does not load, and that fails every sudo -- remove the file through an administrator dialog, then switch" \
       "osascript -e 'do shell script \"/bin/rm -f /etc/pam.d/sudo_local\" with administrator privileges'"
elif [ ! -e "$watch_pam" ] && [ -e "$watch_rendered" ]; then
  watch_so=$(pam_refused "$watch_load" "$watch_rendered" 2>/dev/null)
  case "$watch_so" in
    "")
      item "sudo asks only for the password: /etc/pam.d/sudo_local is missing (removed by hand, or a module did not load at the last switch); its modules load now, so a switch links the file again" \
           "nix-switch --no-update" ;;
    */pam_watchid_local.so)
      item "sudo asks only for the password: the Apple Watch module does not load on this Mac, so activation removed /etc/pam.d/sudo_local (no Watch, Touch ID or tmux reattach until a switch whose modules load)" \
           "nix-switch --no-update    # after sc.features.watchIdSudo = false; in hosts/<this Mac>/default.nix, or after a flake update rebuilds the module" ;;
    */pam_fleet_approve.so)
      item "sudo asks only for the password: the phone approval module does not load on this Mac, so activation removed /etc/pam.d/sudo_local (no Watch, Touch ID or tmux reattach until a switch whose modules load)" \
           "nix-switch --no-update    # after sc.features.phoneApproval = false; in hosts/<this Mac>/default.nix, or after a flake update rebuilds the module" ;;
    *)
      item "sudo asks only for the password: $watch_so does not load on this Mac, so activation removed /etc/pam.d/sudo_local (no Watch, Touch ID or tmux reattach until a switch whose modules load)" \
           "${watch_load:-pam_watchid_local_load} --resolve-only $watch_so    # the reason; fix forward (a flake update that rebuilds it, then nix-switch): a rollback to a generation from before #215 links its own pam_reattach unguarded" ;;
  esac
fi
unset watch_pam watch_pairings watch_so watch_load watch_sys watch_rendered

# ── Phone approval of sudo (sc.features.phoneApproval) ──────────────────────
# Enrolling is a person's act at the Mac, with the phone in hand; until then
# the module has nobody to ask (docs/phone-approval.md). PENDING_APPROVE_ROOT
# exists for test/phone-approval/scripts.sh.
phone_approval_pending() {
  local f
  [ "${SC_PHONE_APPROVAL:-0}" = 1 ] || return 0
  for f in "${PENDING_APPROVE_ROOT:-/var/db/fleet-approve}"/approvers/*.pub; do
    [ -f "$f" ] && return 0
  done
  item "Phone approval of sudo is on, but no phone is enrolled to approve it" \
       "/usr/bin/sudo /run/current-system/sw/bin/fleet-approver add NAME --clipboard    # NAME for the phone; copy its approval key first"
}
phone_approval_pending
unset -f phone_approval_pending

# ── Fleet routing (sc.fleet.enable, SC_FLEET) ───────────────────────────────
# What the owner has to do for the router and the ledger, and what `fleet
# doctor` last said. Local reads only (rule 1): the agy sign-in state is
# `agy-profile list`, which stats token files and asks the keychain for an
# item's attributes, and the doctor is READ from the report it leaves, never
# run. Silent while the feature is off.
if [ "${SC_FLEET:-0}" = 1 ]; then
  # agy accounts. The primary account is the real home's sign-in and has its
  # own item in the agy block above; the profiles are the ones to sign in.
  if [ "${SC_ANTIGRAVITY_CLI:-0}" = 1 ] && command -v agy-profile >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    fl_agy="$(mktemp)"
    if bounded_capture 20 1 "$fl_agy" agy-profile list --json && jq -e '.agy | type == "array"' "$fl_agy" >/dev/null 2>&1; then
      while IFS="$(printf '\t')" read -r fl_name fl_alias; do
        [ -n "$fl_name" ] || continue
        item "agy account '$fl_name' is not signed in, so the fleet cannot send it work" \
             "$fl_alias    # sign in with the right Google account; macOS shows 'Keychain Not Found' once for a profile: choose Cancel"
      done < <(jq -r '.agy[] | select(.home != null and .signed_in == false) | [.name, .alias] | @tsv' "$fl_agy" 2>/dev/null)
      # Which Google account is which: until `expect` is declared, the first
      # identity agy-profile sees for an account is pinned and a later mismatch
      # refused. `doctor` names each account's address (masked), whether the
      # profile folder is outside Drive and iCloud, and one command to run
      # INSIDE each agy, which is how the owner learns whether the commands agy
      # runs see the real home (not measured when this was written, 2026-11-30).
      if [ "$(jq -r '[.agy[] | select(.signed_in and (.expect_declared | not))] | length' "$fl_agy" 2>/dev/null)" -gt 0 ] 2>/dev/null; then
        item "agy: confirm which Google account is the primary and which each profile is; \`expect\` is not declared, so the first identity seen is pinned" \
             "agy-profile doctor    # names each account (masked); then set expect = \"<address>\"; on its line in sc.agy.accounts (hosts/${SC_HOST:-<this Mac>}/default.nix), and run the command it prints inside each agy"
      fi
    fi
    rm -f "$fl_agy"
    unset fl_agy fl_name fl_alias
    # A login whose check only ever times out may be signed out: the collector
    # marks it after three in a row, and only its file is read here.
    while IFS="$(printf '\t')" read -r fl_name fl_n; do
      [ -n "$fl_name" ] || continue
      item "agy account '$fl_name' has not answered $fl_n checks in a row: it may need sign-in" \
           "agy-profile run $fl_name    # sign in if agy asks, then: fleet quota collect --now"
    done < <(jq -r '.accounts[]? | select(.tool == "agy" and .check_timeout.may_need_sign_in == true) | [.account, .check_timeout.count] | @tsv' \
      "${FLEET_CACHE_DIR:-$HOME/.cache/system-config/fleet}/quota.json" 2>/dev/null)
    unset fl_name fl_n
  fi

  # The standing list of skills this Mac uses. ECC is deployed whole on a host
  # with no usage file in its host folder (claude-dev.nix); a file makes it
  # deploy only what was used. The switch builds the flake's copy of the
  # checkout, which holds tracked files only, so a file that was written and
  # never added is the same as no file: say so, or the item would go quiet
  # while the whole pack is still deployed.
  fl_repo="${SC_SYSTEM_REPO:-/nonexistent}"
  fl_keep="$(sc_fleet_file claude-skills-keep.json "$fl_repo")"
  fl_own="hosts/${SC_HOST:-}/claude-skills-keep.json"
  fl_cd="cd $(printf %q "${SC_SYSTEM_REPO:-<your checkout>}")"
  if [ -r "$fl_keep" ] && [ -n "${SC_HOST:-}" ] && command -v jq >/dev/null 2>&1 \
     && jq -e . "$fl_keep" >/dev/null 2>&1; then
    if [ ! -f "$fl_repo/$fl_own" ]; then
      item "No skills keep-list for $SC_HOST: the whole ECC pack is deployed here, so every session lists skills nothing uses" \
           "$fl_cd && fleet skills-used --days 30 --write-keep-list $fl_own$([ ! -e "$fl_repo/.git" ] || echo " && git add $fl_own    # then commit it")"
    elif git -C "$fl_repo" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
         && ! git -C "$fl_repo" ls-files --error-unmatch -- "$fl_own" >/dev/null 2>&1; then
      item "The skills keep-list for $SC_HOST is not in Git: a switch copies tracked files only, so the whole ECC pack is still deployed here" \
           "$fl_cd && git add $fl_own    # then commit it"
    fi
  fi
  unset fl_repo fl_keep fl_own fl_cd

  # What `fleet doctor` last found. It leaves its report at
  # ~/.cache/system-config/fleet/doctor.json (the switch's fleet-durable job
  # runs it); pending reads it and never runs the doctor.
  fl_doc="${FLEET_CACHE_DIR:-$HOME/.cache/system-config/fleet}/doctor.json"
  if command -v jq >/dev/null 2>&1 && command -v fleet >/dev/null 2>&1; then
    fl_at=""
    [ -s "$fl_doc" ] && fl_at="$(jq -r '.at // empty' "$fl_doc" 2>/dev/null)"
    case "$fl_at" in ''|*[!0-9]*) fl_at="" ;; esac
    if [ -z "$fl_at" ] || [ $(( $(date +%s) - fl_at )) -gt 172800 ]; then
      item "fleet doctor has not run in two days, so nothing says whether the fleet's durable state is where an erase would find it" \
           "fleet doctor"
    else
      # A hive that is not kept downloaded: a tar or an export of cloud-only
      # files outlasts its bound.
      while IFS="$(printf '\t')" read -r fl_detail fl_where; do
        [ -n "$fl_detail" ] || continue
        item "$fl_detail" \
             "open -R \"${fl_where:-the hive folder}\"    # Finder: right-click the folder, Available offline; a tar or an export of cloud-only files otherwise outlasts its bound"
      done < <(jq -r '.checks[]? | select(.id == "hive-files" and .status == "warn") | [(.detail // "the hive is not kept downloaded"), (.where // "")] | @tsv' "$fl_doc" 2>/dev/null)
      # An export older than a day, or never run while there is something to
      # export (a gap).
      while IFS="$(printf '\t')" read -r fl_status fl_detail; do
        [ -n "$fl_detail" ] || continue
        if [ "$fl_status" = gap ]; then
          item "Erase would lose: $fl_detail" "fleet export"
        else
          item "$fl_detail" "fleet export"
        fi
      done < <(jq -r '.checks[]? | select(.id == "fleet-export" and (.status == "warn" or .status == "gap")) | [.status, (.detail // "the fleet export is older than a day")] | @tsv' "$fl_doc" 2>/dev/null)
      # Every other gap: the row's own detail carries the remedy.
      while IFS= read -r fl_detail; do
        [ -n "$fl_detail" ] || continue
        item "Erase would lose: $fl_detail" "fleet doctor    # re-run after fixing; the detail above names the remedy"
      done < <(jq -r '.checks[]? | select(.status == "gap" and .id != "fleet-export") | .detail // empty' "$fl_doc" 2>/dev/null)
    fi
    unset fl_at fl_detail fl_where fl_status
  fi
  unset fl_doc
fi

# ── Activation steps the last switch could not run ──────────────────────────
# The record scripts/lib/activation-steps.sh keeps (its header explains it);
# a step the table no longer lists is ignored. Local reads only.
if [ -s "$ACT_WARN_FILE" ]; then
  while IFS="$_ACT_TAB" read -r aw_name _ aw_epoch aw_detail; do
    case "$(act_class "$aw_name")" in required|essential|optional) ;; *) continue ;; esac
    # /bin/date: under the activation PATH GNU date reads -r as a FILE.
    aw_when="$(/bin/date -r "$aw_epoch" '+%Y-%m-%d %H:%M' 2>/dev/null || true)"
    item "Activation step '$aw_name' failed in the last switch ($aw_detail${aw_when:+, $aw_when}) — $(act_hint "$aw_name")" \
         "nix-switch --no-update    # runs the step again; its own output says why it failed"
  done < "$ACT_WARN_FILE"
  unset aw_name aw_epoch aw_detail aw_when
fi

# ── What an erase would lose (scripts/lib/pending-erase.sh) ─────────────────
# The report is written by the weekly git-wip-backup agent, which sc.features.backups owns:
# without it nothing refreshes the report and its "nothing has checked" item
# could never clear.
feat_on backups && declare -F pending_erase_items >/dev/null && pending_erase_items

# ── Output ───────────────────────────────────────────────────────────────────
if [ "$N" -gt 0 ]; then
  printf '\n%s▸%s %s%d%s thing(s) need you\n' "$_CYAN" "$_RESET" "$_BOLD" "$N" "$_RESET"
  cat "$BUF"
  printf '  %sre-run any time: pending%s\n\n' "$_DIM" "$_RESET"
fi
exit 0
