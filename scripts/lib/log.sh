#!/usr/bin/env bash
# Shared log-file rotation + append helpers, for the scripts that own a
# ~/.cache/system-config/<name>.log per the repo-wide logging convention
# (CLAUDE.md: "each script owns its log, rotates it at 5 MB, and writes
# every line there itself"). Source via:
#   . "$(dirname "$0")/lib/log.sh"
# (same resolution precedent as scripts/lib/secrets.sh — see its header.)
#
# Scripts whose log() ALSO echoes to stdout (for a human running it by
# hand — the launchd agent discards stdout, see home/services.nix), tees,
# or uses a different timestamp format keep their own log() function; call
# log_init from inside it (or once at startup) to still share the
# mkdir+rotate mechanics, which are byte-identical across the fleet.

# log_init <file> [max_bytes]: create <file>'s parent directory and rotate
# it to "<file>.1" (clobbering any previous .1) if it is already past
# max_bytes (default 5 MiB = 5242880, the fleet-wide ceiling). Does NOT set
# any global variable — callers that keep their message in $LOG still
# assign it themselves, so a script rotating a SECOND, differently-named
# log (e.g. a sub-log inside one function) can call this without disturbing
# its primary $LOG.
log_init() {
  local _file="$1"
  local _max="${2:-5242880}"
  mkdir -p "$(dirname "$_file")" 2>/dev/null
  if [ -f "$_file" ] && [ "$(/usr/bin/stat -f %z "$_file" 2>/dev/null || echo 0)" -gt "$_max" ]; then
    mv -f "$_file" "$_file.1"
  fi
}

# log <message>: append a timestamped line to $LOG. File only -- no stdout
# echo. Matches the plain (non-dual-output) log() functions across the
# fleet: "YYYY-MM-DD HH:MM:SS <message>". Callers set $LOG themselves
# (log_init does not), typically right before calling log_init.
log() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"
}

# log_quiet <message>: log_init + log for a hook that must never print or
# fail because of its own log (a missing directory, an unwritable file and a
# full disk are all swallowed). Takes the MESSAGE alone, like log(): both
# write to $LOG themselves. claude-delegation-guard and claude-sudo-session
# each carried a copy of this as say(); the guard's was fixed on 2026-09-21
# after it logged "<path> refused Read: ...", and the sudo hook's kept passing
# "$LOG" first and wrote its own path into every line until 2026-10-21.
log_quiet() {
  log_init "$LOG" 2>/dev/null
  log "$*" 2>/dev/null || true
}
