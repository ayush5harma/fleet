#!/usr/bin/env bash
# Shared helpers for the declared-host / declared-paths / launchd-PATH
# conventions that recur across scripts/*.sh. Source via:
#   . "$(dirname "$0")/lib/paths.sh"
# (same resolution precedent as scripts/lib/secrets.sh — see its header.)

# sc_load_paths: source /etc/system-config/paths.env (rendered by
# hosts/common/paths-env.nix from flake.nix `paths`) when it is readable.
# A no-op on a host that predates it or when run outside this fleet.
# Callers still treat every SC_* variable as a DEFAULT — an operator's own
# override (CLAUDE_HIVE_DIR, DOWNLOADS_DRIVE_DIR, ...) wins, per the
# convention documented in paths-env.nix.
#
# SC_PATHS_ENV names another rendering of the same file (2026-09-19): the one
# inside a BUILT but not yet activated closure (<closure>/etc/...), so a
# script can be dry-run against the layout the next switch will declare, and
# a scratch copy for tests. Unset, it is the live /etc copy.
sc_load_paths() {
  local _f="${SC_PATHS_ENV:-/etc/system-config/paths.env}"
  # shellcheck disable=SC1090
  [ -r "$_f" ] && . "$_f"
  return 0
}

# sc_feature_off <name>: true when the host turned sc.features.<name> off.
# paths.env lists the off toggles that have no SC_* line of their own in
# SC_FEATURES_OFF, and only when there is one, so an unset variable means
# "everything on" and a Mac that predates the toggles keeps its behaviour.
sc_feature_off() {
  case " ${SC_FEATURES_OFF:-} " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

# sc_seed_path [extra-dir ...]: launchd agents and home-manager's activation
# both hand scripts a sparse, store-only PATH, so every scheduled or
# activation-run script re-seeds the Nix profile locations before relying on
# anything from them. This is the base order carried verbatim by the scripts
# that need nothing more; pass extra directories (messages-backup.sh passes
# /usr/bin and /bin) to have them inserted between $HOME/.local/bin and the incoming
# $PATH, matching the variants that append one. The trailing system path is
# appended once, at the end, so codesign/pkgutil/xcrun/curl/tar -- everything
# under /usr/bin, /bin, /usr/sbin, /sbin -- are always reachable even when
# home-manager's activation PATH has none of them.
#
# Appended, never prepended, and that ordering is load-bearing in the other
# direction too: Nix coreutils stay AHEAD of /usr/bin, so a script that needs
# BSD semantics (stat -f, primarily) must name /usr/bin/<tool> by absolute path
# rather than rely on this -- see scripts/lib/artifacts.sh and
# scripts/claude-tcc.sh for the two that learned it.
#
# /nix/var/nix/profiles/system/sw/bin sits right behind /run/current-system,
# for the FIRST switch on a fresh Mac (2026-09-12): darwin-rebuild sets the
# system profile before it runs the new generation's activate script, so the
# profile link already resolves while /run/current-system may still be absent
# or still point at nothing. Identical contents once both exist, so it costs a
# lookup and nothing else.
#
# The other consequence, and it is deliberate: the two links differ for the
# window BETWEEN the profile being set and activation repointing
# /run/current-system -- a mid-switch moment, and a rollback until its
# activation lands -- and in that window /run/current-system still wins here,
# so a scheduled script that starts mid-switch keeps the generation currently
# ACTIVATED rather than the one being installed. The profile path is the
# fallback for "/run/current-system does not resolve at all", never a preference
# over it.
sc_seed_path() {
  local _user="${USER:-$(id -un)}"
  local _base="/run/current-system/sw/bin:/nix/var/nix/profiles/system/sw/bin:/etc/profiles/per-user/$_user/bin:/nix/var/nix/profiles/default/bin:$HOME/.nix-profile/bin:$HOME/.local/bin"
  local _extra=""
  local _d
  for _d in "$@"; do
    _extra="$_extra:$_d"
  done
  local _tail="/usr/bin:/bin:/usr/sbin:/sbin"
  case "$PATH" in
    *"$_tail") ;;              # a second call in the same shell: already there
    *) PATH="$PATH:$_tail" ;;
  esac
  export PATH="${_base}${_extra}:$PATH"
}

# sc_account_kind <account>: "work" when it is the declared work account
# (SC_WORK_ACCOUNT in paths.env, from hosts/owner.nix), "personal" otherwise,
# and "personal" when no work account is declared. Compared without regard to
# case: a Drive mount's folder carries the address as it was typed at sign-in.
# The scripts that ask used to match one employer's domain, so a work account
# anywhere else was treated as personal (review of PR #305).
sc_account_kind() {
  local a w
  a="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')"
  w="$(printf '%s' "${SC_WORK_ACCOUNT:-}" | tr '[:upper:]' '[:lower:]')"
  if [ -n "$w" ] && [ "$a" = "$w" ]; then echo work; else echo personal; fi
}

# sc_host: the declared host name. SC_HOST (from paths.env, rendered from
# nix-darwin's networking.hostName) first, then scutil's HostName (what
# nix-darwin pins), then LocalHostName (macOS renames this on a Bonjour
# collision -- "<name>-2" -- so it is the last resort, not the first), then
# hostname -s. Call sc_load_paths first if SC_HOST should come from
# paths.env; this function only reads what's already in the environment.
sc_host() {
  printf '%s\n' "${SC_HOST:-$(scutil --get HostName 2>/dev/null || scutil --get LocalHostName 2>/dev/null || hostname -s)}"
}
