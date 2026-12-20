#!/usr/bin/env bash
# sc_override_pane: what System Settings calls the Privacy & Security section
# that holds the per-app grant of the Accessibility kind (TCC service
# kTCCServiceAccessibility, anchor Privacy_Accessibility), for the macOS this
# runs on. One definition, so the hints in claude-tcc, mail-quick-actions and
# pending-setup cannot drift apart.
#
#   macOS 26 and older : "Accessibility"
#   macOS 27.0 - 27.2  : both 27 names. "Device Control and Data Access" was
#                        read once, on a 27.0 beta (2026-09-04); nobody read
#                        27.1 or 27.2, so which of the two a Mac on them shows
#                        is not known and the hint says both
#   macOS 27.3 and up  : "System & App Protection Override" (measured on 27.3:
#                        SecurityPrivacyExtension.appex Localizable.loctable,
#                        key ACCESSIBILITY; its sibling key ACCESSIBILITY_APPS
#                        is a separate "Accessibility" sub-pane that lists only
#                        apps with an accessibility designation, so a terminal,
#                        Claude Code or the Workflow Runner is added to the
#                        override section, not to that one)
#
# Test seam: SC_MACOS_VERSION replaces `sw_vers -productVersion`. An unreadable
# or unparsable version answers the oldest name.

sc_macos_version() {
  if [ -n "${SC_MACOS_VERSION:-}" ]; then printf '%s\n' "$SC_MACOS_VERSION"; return 0; fi
  /usr/bin/sw_vers -productVersion 2>/dev/null || true
}

sc_override_pane() {
  local v major rest minor
  v="$(sc_macos_version)"
  major="${v%%.*}"; minor=0
  case "$v" in *.*) rest="${v#*.}"; minor="${rest%%.*}" ;; esac
  case "$major" in ''|*[!0-9]*) printf 'Accessibility\n'; return 0 ;; esac
  case "$minor" in ''|*[!0-9]*) minor=0 ;; esac
  if [ "$major" -lt 27 ]; then
    printf 'Accessibility\n'
  elif [ "$major" -eq 27 ] && [ "$minor" -lt 3 ]; then
    printf 'Device Control and Data Access (or System & App Protection Override)\n'
  else
    printf 'System & App Protection Override\n'
  fi
}

# sc_override_pane_path: the breadcrumb a hint prints.
sc_override_pane_path() { printf 'Privacy & Security > %s\n' "$(sc_override_pane)"; }
