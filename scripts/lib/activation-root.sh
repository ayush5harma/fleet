#!/usr/bin/env bash
# The root block's own steps, as functions, each ONE step for act_run: it
# returns non-zero only for a failure worth recording and prints its own
# detail. Source after lib/activation-steps.sh (whose header explains act_run
# and the record) and call act_root_begin first. They are here rather than in
# the Nix string because their decisions (a stamp, a migration) need a test.
#
# Their stamps live in the root state dir, not the user's ~/.cache (review
# F16). A stamp an earlier generation left in the user's cache is read and
# removed AS THE USER, adopted once if well-formed, then gone.

# The protected-location table, beside this file in the store.
ACT_DISK_ACCESS="$(dirname "${BASH_SOURCE[0]}")/disk-access.sh"

# Write <file> atomically; the directory is root's own.
_act_root_write() {  # _act_root_write <file> <content>
  printf '%s\n' "$2" > "$1.tmp.$$" && mv -f "$1.tmp.$$" "$1" || { rm -f "$1.tmp.$$"; return 1; }
}

# act_migrate_user_stamp <file> <sha|flag>: move a legacy ~/.cache/system-config
# stamp into the root state dir. `sha` stamps are adopted only when they hold a
# 64-hex digest; `flag` stamps by existing. Idempotent.
act_migrate_user_stamp() {
  local name="$1" kind="$2" new old val
  new="$ACT_ROOT_STATE/$name"
  old="$ACT_USERHOME/.cache/system-config/$name"
  [ "${ACT_ROOT_STATE_OK:-1}" -eq 1 ] || return 0
  _act_as_user test -e "$old" || return 0
  if [ ! -e "$new" ]; then
    if [ "$kind" = flag ]; then
      : > "$new"
    else
      val="$(_act_as_user cat "$old" 2>/dev/null || true)"
      if printf '%s' "$val" | grep -Eq '^[0-9a-f]{64}$'; then _act_root_write "$new" "$val"; fi
    fi
  fi
  _act_as_user rm -f "$old" 2>/dev/null || true
  return 0
}

# act_nixconf_kickstart: the nix-daemon caches its merged config at start, so a
# change to ~/.config/nix/nix.conf (home-manager) or /etc/nix/nix.custom.conf
# (Determinate's module) is invisible until it is re-launched. Hash both
# against the last APPLIED digest; only a real change kickstarts, and the stamp
# is written only after the kickstart succeeded so a failure is retried on the
# next switch. Stays root: `launchctl kickstart system/...` needs it.
act_nixconf_kickstart() {
  local stamp="$ACT_ROOT_STATE/nix-conf.sha" new old
  act_migrate_user_stamp nix-conf.sha sha
  new="$(shasum -a 256 "$ACT_USERHOME/.config/nix/nix.conf" "${ACT_NIX_CUSTOM_CONF:-/etc/nix/nix.custom.conf}" 2>/dev/null | shasum -a 256 | cut -d' ' -f1)"
  old="$(cat "$stamp" 2>/dev/null || echo "")"
  if [ "$new" = "$old" ]; then return 0; fi
  echo "  nix.conf changed — kickstarting nix-daemon"
  if "${ACT_LAUNCHCTL:-launchctl}" kickstart -k system/systems.determinate.nix-daemon; then
    if [ "${ACT_ROOT_STATE_OK:-1}" -eq 1 ]; then _act_root_write "$stamp" "$new" || true; fi
    return 0
  fi
  echo "    WARNING: kickstart failed — restart manually if needed (retried next switch)"
  return 1
}

# Run a command in the user's GUI session as the user (the Settings pane).
_act_gui_as_user() {
  if [ -n "${ACT_GUI_AS_USER:-}" ]; then
    # shellcheck disable=SC2086 # a command prefix, split on purpose
    $ACT_GUI_AS_USER "$@"
  else
    launchctl asuser "$(id -u "$ACT_USER")" sudo -u "$ACT_USER" "$@"
  fi
}

# act_fda_check: a privacy grant is per app and macOS allows no programmatic
# one, so ask -- as the user, about each location this Mac's enabled features
# need (lib/disk-access.sh) -- and say which are refused and what that costs.
# DA_ATTENDED=0: a switch is root's child, so what macOS refuses silently is
# read and what it may raise a dialog for is not; one plain line, outside the
# summary's warnings, says how many were held back. The pane is opened once, on
# the first refusal; "once" is the root-owned stamp, and it is cleared when
# nothing is refused so a later revoke prompts again. The step keeps its name
# from when it asked for all of Full Disk Access.
act_fda_check() {
  local stamp="$ACT_ROOT_STATE/fda-prompted" out tag line opened="" refused=0 held=0
  act_migrate_user_stamp fda-prompted flag
  out="$(_act_as_user /usr/bin/env DA_ATTENDED=0 /bin/bash "$ACT_DISK_ACCESS" report)" || return 1
  while IFS="$(printf '\t')" read -r tag _ _ line; do
    case "$tag" in
      refused)
        refused=1
        if [ "${ACT_ROOT_STATE_OK:-1}" -eq 1 ] && [ ! -f "$stamp" ]; then
          if _act_gui_as_user /usr/bin/open \
               "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles" 2>/dev/null; then
            # The link is reported to stop at the top pane on macOS 27.3.
            opened=" (opened Privacy & Security for you: Full Disk Access)"
          fi
          : > "$stamp" 2>/dev/null || true
        fi
        echo "  $line" ;;
      unanswered) echo "  $line" ;;
      unchecked) held=$((held + 1)) ;;
    esac
  done <<< "$out"
  # A pane answers to the tmux binary for macOS privacy, never to the terminal
  # around it, so the terminal's grant does not reach a switch typed there (21
  # warnings from this one cause, 2026-12-10). Said on every refusal: the root
  # block cannot tell whether a pane started it.
  # Unindented, like the line after it: nix-switch hides indented detail
  # without --verbose, and this line was indented, so the one sentence that
  # names the cause never reached the screen. On 2026-12-29 the owner read
  # the warnings, gave Terminal the whole grant and typed the switch in a pane
  # again, to the same 26 lines. What to do in a pane is grant-fda's to say:
  # it can tell that it is in one, and whether this Mac has a tmux app.
  [ "$refused" -eq 0 ] ||
    echo "Allow what \`grant-fda\` lists, then re-run nix-switch. In a tmux pane a grant to the terminal does not reach the switch: run grant-fda in the pane and it says what does.$opened"
  # Unindented and without the words the summary counts (nix-switch.sh).
  [ "$held" -eq 0 ] ||
    echo "Protected folders not checked from this switch: $held. \`grant-fda --check\` in a terminal lists them."
  [ "$refused" -eq 1 ] || rm -f "$stamp" 2>/dev/null || true
  return 0
}

# Remote Login and sc.features.remoteShell (a review of the public tree,
# 2026-12-12). The toggle does two things: it turns Apple's sshd on, and it
# renders the drop-in that makes that sshd key-only. Turning the toggle OFF
# removed the drop-in and left sshd running, so the Mac went on listening on
# every interface with Apple's defaults, password and keyboard-interactive
# login included: worse than before the toggle was ever on. So a switch with
# the toggle on leaves a mark, and the first switch with it off turns Remote
# Login off where the mark is, once, and says so. Off is the safe side of not
# knowing who turned it on; the owner who wants Apple's sshd without this
# flake turns it back on in System Settings, and no later switch touches it,
# because the mark is gone. The mark stays while sshd could not be turned
# off, so that switch and every later one warns.
act_remote_login_mark() {
  [ "${ACT_ROOT_STATE_OK:-1}" -eq 1 ] || return 0
  : > "$ACT_ROOT_STATE/remote-login.managed" 2>/dev/null || true
  return 0
}

# ACT_SYSTEMSETUP is the test's seam, as ACT_LAUNCHCTL is; ACT_PREV_SYSTEM
# stands in for /run/current-system, which is still the generation being
# replaced while postActivation runs.
#
# "This configuration turned it on" is the mark, or the outgoing generation
# carrying the key-only drop-in: a Mac whose toggle was on before the mark
# existed (it is written since 2026-12-12) has no mark at the switch that turns
# the toggle off, and its drop-in is exactly what that switch removes. A Mac
# that turned the toggle off under an older revision has neither: its sshd may
# be on with Apple's defaults and nothing here can tell who turned it on, so it
# is told once (a stamp, never a reminder on every switch) and left alone.
act_remote_login_release() {
  local mark="$ACT_ROOT_STATE/remote-login.managed" noted="$ACT_ROOT_STATE/remote-login.noted"
  local lc="${ACT_LAUNCHCTL:-/bin/launchctl}" state_ok=0 managed=0
  local prev="${ACT_PREV_SYSTEM:-/run/current-system}/etc/ssh/sshd_config.d/100-system-config.conf"
  [ "${ACT_ROOT_STATE_OK:-1}" -eq 1 ] && state_ok=1
  if [ "$state_ok" -eq 1 ] && [ -e "$mark" ]; then managed=1; fi
  if [ -e "$prev" ] || [ -L "$prev" ]; then managed=1; fi
  if [ "$managed" -eq 0 ]; then
    if "$lc" print system/com.openssh.sshd >/dev/null 2>&1 && { [ "$state_ok" -eq 0 ] || [ ! -e "$noted" ]; }; then
      echo "  NOTE: Remote Login (SSH) is on and sc.features.remoteShell is off: this configuration is not managing it,"
      echo "  NOTE: so Apple's defaults apply, password logins included. If you did not turn it on yourself, turn it off"
      echo "  NOTE: in System Settings > General > Sharing, or turn remoteShell on for key-only login. Said once."
      [ "$state_ok" -eq 1 ] && : > "$noted" 2>/dev/null
    fi
    return 0
  fi
  if "$lc" print system/com.openssh.sshd >/dev/null 2>&1; then
    # The reverse of how remote-shell.nix turns it on: unload the job, then
    # record it disabled in launchd's override database so a restart does not
    # bring it back. systemsetup is the fallback there too (-f: no question).
    "$lc" bootout system/com.openssh.sshd >/dev/null 2>&1 || true
    "$lc" disable system/com.openssh.sshd >/dev/null 2>&1 || true
    if "$lc" print system/com.openssh.sshd >/dev/null 2>&1; then
      "${ACT_SYSTEMSETUP:-/usr/sbin/systemsetup}" -f -setremotelogin off >/dev/null 2>&1 || true
    fi
    if "$lc" print system/com.openssh.sshd >/dev/null 2>&1; then
      echo "  WARNING: Remote Login (SSH) is still ON although sc.features.remoteShell is off, and the key-only"
      echo "  WARNING: setting went with the toggle: this Mac accepts password logins over SSH on every network."
      echo "  WARNING: Turn it off: System Settings > General > Sharing > Remote Login (or turn remoteShell back on)."
      # The outgoing generation's drop-in is gone after this switch: the mark
      # is what makes the next one try, and warn, again.
      [ "$state_ok" -eq 1 ] && : > "$mark" 2>/dev/null
      return 1
    fi
    echo "  Remote Login (SSH) turned off: sc.features.remoteShell is off, and its key-only setting went with it"
    echo "    (to run Apple's sshd without this flake, turn Remote Login on in System Settings > General > Sharing)"
  fi
  # Told above, or nothing to tell: a Remote Login the owner turns on by hand
  # after this is theirs, and no note follows it.
  if [ "$state_ok" -eq 1 ]; then rm -f "$mark"; : > "$noted" 2>/dev/null; fi
  return 0
}

# act_publish_bootstrap <dest> <src>: the repo is PRIVATE, so a fresh machine
# cannot curl bootstrap.sh from GitHub; iCloud is signed in first and is the
# trusted channel. As the USER (root-owned files in a FileProvider mount
# confuse sync). `install -m 0644`, not `cp`: the source is a store file (mode
# 444) and a cp froze the published copy at its first version (2026-09-05).
act_publish_bootstrap() {
  _act_as_user mkdir -p "$(dirname "$1")" 2>/dev/null || true
  if ! _act_as_user install -m 0644 "$2" "$1" 2>/dev/null; then
    echo "  NOTE: could not publish bootstrap.sh to iCloud (mount not ready?)"
    return 1
  fi
}
