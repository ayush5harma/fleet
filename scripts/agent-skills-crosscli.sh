#!/usr/bin/env bash
# Links a plain Agent-Skills-format pack (no .claude-plugin/plugin.json of its
# own, so it cannot become a claude-dev.nix `packs` entry -- see that file's
# comment on the FWC SwiftUI Skills pack) into codex's and agy's own
# skill-discovery locations, so one flake input serves all three CLIs instead
# of being typed three times. Called from hosts/common/home/claude-dev.nix's
# home.activation with the pack's `skills/` directory as $1; Claude Code's own
# half is plain `home.file` entries in that same module, since a skill with no
# manifest loads there exactly like any other plugin-less skill.
#
# Measured 2026-09-21 against codex 0.155.1 and agy 1.2.7 on the personal Mac -- the
# only host either runs (sc.features.codexCli / .antigravityCli are
# personal-role only, gated below by SC_CODEX_CLI / SC_ANTIGRAVITY_CLI from
# paths.env, the same flags generate-mcp-config.sh and pending-setup.sh read):
#
#   codex: a FIXED directory, $CODEX_HOME/skills/<name>/SKILL.md (default
#   ~/.codex/skills), scanned one level deep -- codex's own bundled
#   `skill-installer` skill targets exactly that path ("Installs into
#   $CODEX_HOME/skills/<skill-name>"). There is no config.toml key for an
#   extra search path: probed live with `codex exec --strict-config`, the
#   `[skills]` table accepts only `bundled` (bool -- codex's own curated set,
#   on by default), `include_instructions` and `max_context_tokens`;
#   `-c skills.bundled=[...]` is refused ("invalid type: map, expected a
#   boolean"), and `skills_paths` / `skills.paths` / `skills.extra_paths` /
#   `skills.dirs` are all refused as unknown fields. So the only way in is a
#   real entry under that directory -- this script SYMLINKS each skill folder
#   there directly, one name at a time, and never touches an existing
#   NON-symlink entry (that is codex's own installed skill, e.g. from its
#   `skill-installer` skill, and this script is not the place to judge it).
#
#   agy: a GLOBAL customization root, ~/.gemini/config/ (the project-level
#   equivalent is `.agents/` inside a repo, which does not fit a pack that
#   applies fleet-wide rather than to one checkout). Its bundled doc
#   (~/.gemini/antigravity-cli/builtin/skills/agy-customizations/docs/
#   json_configs.md, read on-device) describes a `skills.json` manifest there
#   taking an `entries` array of paths -- absolute, ~/home-relative or
#   workspace-relative -- each scanned ONE level deep for `<name>/SKILL.md`
#   folders. So this script MERGES one entry (the pack's `skills/` directory)
#   into that file instead of symlinking each skill: one entry covers every
#   skill the pack ever adds, and the merge preserves every other entry a
#   human or another pack already put there (jq, cmp-before-write, an
#   unparseable file left alone -- the same rule this repo applies to every
#   file it does not exclusively own, e.g. agy's own settings.json).
#
# A pack whose skills share files OUTSIDE their own folder (Addy Osmani's
# agent-skills, added 2026-09-27: 8 of its 25 SKILL.md files point at
# `../../references/<name>.md`, a directory that sits beside `skills/` at the
# pack's OWN root, not inside any one skill) needs one more entry for codex,
# and needs none for agy. agy's one merged `entries` path IS the pack's real
# `skills/` directory (no extra indirection this script adds), so a skill
# under it sits at its own natural depth and `../../references` already
# resolves under the pack root exactly as it does for Claude Code, which
# deploys the whole pack tree as one plugin folder (claude-dev.nix's `packs`).
# codex is the one that FLATTENS: each skill is symlinked directly under
# $CODEX_HOME/skills/<name>, one directory level shallower than its home
# inside the pack (pack-root/skills/<name>), so `../../references` computed
# from that fixed discovery path lands on $CODEX_HOME/references, which does
# not exist -- the same two directory levels the pack's own layout would have
# reached its references/ folder with, just rooted at the wrong place because
# codex's one-level-deep scan admits no nesting under $CODEX_HOME/skills for
# an intermediate pack-root directory to live in. So this script also
# symlinks $CODEX_HOME/references -> <pack-root>/references whenever that
# directory exists beside the pack's skills dir, tracked in the same
# managed-link state as the skill symlinks and left alone if something
# non-managed already occupies that name (a second pack with its own
# references/ would only warn, never clobber the first; only one pack here
# has one as of this writing). A pack with no such directory (FWC SwiftUI
# Skills, the curated fleet set) costs this script one failed `[ -d ]` test.
#
# Eligible fresh hosts get their discovery directories before first launch.
# Pack IDs track replacements without modifying entries owned by the user.
#
# `agent-skills-crosscli.sh --retire <pack-id>` undoes a pack the flake no
# longer deploys (2026-11-30: apple-data-recovery went with the flake's own
# skills): it removes only what this script recorded for that ID, the codex
# links whose target still matches and the agy entry it owns, and forgets the
# ID. Without it a dropped pack would leave a dangling symlink in
# ~/.codex/skills and a path to a collected store directory in agy's
# skills.json for ever, since the linking mode never removes a whole pack.
set -u
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib"
# shellcheck source=lib/paths.sh
if [ -f "$_LIBDIR/paths.sh" ]; then
  . "$_LIBDIR/paths.sh"
  sc_load_paths 2>/dev/null || true
fi

RETIRE=0
if [ "${1:-}" = "--retire" ]; then
  RETIRE=1
  PACK_SKILLS_DIR=""
  PACK_ID="${2:?usage: agent-skills-crosscli.sh --retire <pack-id>}"
else
  PACK_SKILLS_DIR="${1:?usage: agent-skills-crosscli.sh <pack-skills-dir> [pack-id] | --retire <pack-id>}"
  PACK_ID="${2:-fwc-swiftui}"
fi
case "$PACK_ID" in ""|*[!a-zA-Z0-9_-]*) echo "agent-skills-crosscli: invalid pack ID" >&2; exit 2 ;; esac

if [ "$RETIRE" -eq 0 ] && [ ! -d "$PACK_SKILLS_DIR" ]; then
  echo "agent-skills-crosscli: $PACK_SKILLS_DIR does not exist -- nothing to link" >&2
  exit 0
fi

link_codex() {
  local codex_home dest_root skill name dest state state_json previous target tmp refs_src refs_dest
  codex_home="${CODEX_HOME:-$HOME/.codex}"
  dest_root="$codex_home/skills"
  mkdir -p "$dest_root" 2>/dev/null || {
    echo "agent-skills-crosscli: could not create $dest_root" >&2
    return 0
  }
  # A pack-root `references/` directory sitting beside `$PACK_SKILLS_DIR`
  # (see the header comment); this is the one entry codex needs beyond the
  # per-skill symlinks below, and the only one whose destination sits outside
  # $dest_root, so it is handled with $codex_home directly rather than the
  # $dest_root the skill loop uses.
  refs_src="$(dirname "$PACK_SKILLS_DIR")/references"
  refs_dest="$codex_home/references"
  [ -d "$refs_src" ] || refs_src=""

  state="${XDG_STATE_HOME:-$HOME/.local/state}/system-config/codex-skill-links-${PACK_ID}.json"
  state_json='{}'
  if [ -s "$state" ]; then
    state_json="$(jq -ce 'select(type == "object")' "$state")" || return 0
  fi
  while IFS= read -r dest; do
    if [ "$dest" = "$refs_dest" ]; then
      [ -n "$refs_src" ] && continue
    else
      name="$(basename "$dest")"
      [ -f "$PACK_SKILLS_DIR/$name/SKILL.md" ] && continue
    fi
    previous="$(printf '%s' "$state_json" | jq -r --arg d "$dest" '.[$d]')"
    if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$previous" ]; then
      rm "$dest"
    fi
    state_json="$(printf '%s' "$state_json" | jq --arg d "$dest" 'del(.[$d])')"
  done < <(printf '%s' "$state_json" | jq -r 'keys[]')
  for skill in "$PACK_SKILLS_DIR"/*/; do
    [ -f "${skill}SKILL.md" ] || continue
    skill="${skill%/}"
    name="$(basename "$skill")"
    dest="$dest_root/$name"
    previous="$(printf '%s' "$state_json" | jq -r --arg d "$dest" '.[$d] // ""')"
    target="$(readlink "$dest" 2>/dev/null || true)"
    if { [ ! -L "$dest" ] && [ ! -e "$dest" ]; } ||
       { [ -L "$dest" ] && [ -n "$previous" ] && [ "$target" = "$previous" ]; }; then
      ln -sfn "$skill" "$dest"
      state_json="$(printf '%s' "$state_json" | jq --arg d "$dest" --arg p "$skill" '.[$d] = $p')"
    elif [ "$target" != "$skill" ]; then
      echo "agent-skills-crosscli: preserving existing $name (not a managed link)" >&2
    fi
  done
  if [ -n "$refs_src" ]; then
    previous="$(printf '%s' "$state_json" | jq -r --arg d "$refs_dest" '.[$d] // ""')"
    target="$(readlink "$refs_dest" 2>/dev/null || true)"
    if { [ ! -L "$refs_dest" ] && [ ! -e "$refs_dest" ]; } ||
       { [ -L "$refs_dest" ] && [ -n "$previous" ] && [ "$target" = "$previous" ]; }; then
      ln -sfn "$refs_src" "$refs_dest"
      state_json="$(printf '%s' "$state_json" | jq --arg d "$refs_dest" --arg p "$refs_src" '.[$d] = $p')"
    elif [ "$target" != "$refs_src" ]; then
      echo "agent-skills-crosscli: preserving existing references (not a managed link)" >&2
    fi
  fi
  mkdir -p "$(dirname "$state")"
  tmp="$(mktemp "${state}.XXXXXX")"
  printf '%s\n' "$state_json" > "$tmp"
  mv -f "$tmp" "$state"
}

retire_codex() {
  local state state_json dest previous
  state="${XDG_STATE_HOME:-$HOME/.local/state}/system-config/codex-skill-links-${PACK_ID}.json"
  [ -s "$state" ] || return 0
  state_json="$(jq -ce 'select(type == "object")' "$state")" || return 0
  while IFS= read -r dest; do
    previous="$(printf '%s' "$state_json" | jq -r --arg d "$dest" '.[$d]')"
    if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$previous" ]; then
      rm "$dest"
    fi
  done < <(printf '%s' "$state_json" | jq -r 'keys[]')
  rm -f "$state"
}

retire_agy() {
  local cfg existing merged tmp state state_json previous state_tmp
  state="${XDG_STATE_HOME:-$HOME/.local/state}/system-config/agent-skill-packs.json"
  [ -s "$state" ] || return 0
  state_json="$(jq -ce 'select(type == "object")' "$state")" || return 0
  previous="$(printf '%s' "$state_json" | jq -r --arg id "$PACK_ID" '.[$id] // ""')"
  [ -n "$previous" ] || return 0
  cfg="$HOME/.gemini/config/skills.json"
  if [ -s "$cfg" ]; then
    existing="$(jq -c '.' "$cfg" 2>/dev/null)" || {
      echo "agent-skills-crosscli: $cfg does not parse as JSON -- leaving it alone" >&2
      return 0
    }
    merged="$(printf '%s' "$existing" | jq --arg p "$previous" '. + { entries: ((.entries // []) | map(select(.path != $p))) }')" || return 0
    tmp="$(mktemp "${TMPDIR:-/tmp}/agy-skills-XXXXXX")"
    printf '%s\n' "$merged" | jq -S '.' > "$tmp"
    if cmp -s "$tmp" "$cfg"; then
      rm -f "$tmp"
    else
      mv -f "$tmp" "$cfg"
      echo "agent-skills-crosscli: retired $PACK_ID from $cfg"
    fi
  fi
  state_tmp="$(mktemp "${state}.XXXXXX")"
  printf '%s' "$state_json" | jq --arg id "$PACK_ID" 'del(.[$id])' > "$state_tmp"
  mv -f "$state_tmp" "$state"
}

link_agy() {
  local cfg_dir cfg existing merged tmp state state_json previous state_tmp owned
  if ! command -v jq >/dev/null 2>&1; then
    echo "agent-skills-crosscli: jq not on PATH -- agy skills.json not updated" >&2
    return 0
  fi
  cfg_dir="$HOME/.gemini/config"
  cfg="$cfg_dir/skills.json"
  mkdir -p "$cfg_dir" 2>/dev/null

  existing='{"entries":[]}'
  if [ -s "$cfg" ]; then
    if ! existing="$(jq -c '.' "$cfg" 2>/dev/null)"; then
      echo "agent-skills-crosscli: $cfg does not parse as JSON -- leaving it alone (agy may be mid-write)" >&2
      return 0
    fi
  fi

  # Remember only paths this writer owns; replace those on a pin update,
  # retaining human entries and avoiding repeated skill descriptions.
  state="${XDG_STATE_HOME:-$HOME/.local/state}/system-config/agent-skill-packs.json"
  state_json='{}'
  if [ -s "$state" ]; then
    state_json="$(jq -ce 'select(type == "object")' "$state")" || return 0
  fi
  previous="$(printf '%s' "$state_json" | jq -r --arg id "$PACK_ID" '.[$id] // ""')"
  owned=0
  if [ "$previous" = "$PACK_SKILLS_DIR" ] || ! printf '%s' "$existing" | jq -e --arg p "$PACK_SKILLS_DIR" 'any(.entries[]?; .path == $p)' >/dev/null; then
    owned=1
  fi
  if ! merged="$(printf '%s' "$existing" | jq --arg p "$PACK_SKILLS_DIR" --arg previous "$previous" '
      (.entries // [] | map(select(.path != $previous or $previous == ""))) as $e
      | if ($e | any(.path == $p))
        then . + { entries: $e }
        else . + { entries: ($e + [{"path": $p}]) }
        end
    ' 2>/dev/null)"; then
    echo "agent-skills-crosscli: could not compute the merged skills.json -- leaving it alone" >&2
    return 0
  fi

  tmp="$(mktemp "${TMPDIR:-/tmp}/agy-skills-XXXXXX")"
  printf '%s\n' "$merged" | jq -S '.' > "$tmp"
  if [ -f "$cfg" ] && cmp -s "$tmp" "$cfg"; then
    rm -f "$tmp"
  else
    mv -f "$tmp" "$cfg"
    echo "agent-skills-crosscli: registered $PACK_ID in $cfg"
  fi
  mkdir -p "$(dirname "$state")"
  state_tmp="$(mktemp "${state}.XXXXXX")"
  printf '%s' "$state_json" | jq --arg id "$PACK_ID" --arg p "$PACK_SKILLS_DIR" --argjson owned "$owned" 'if $owned == 1 then .[$id] = $p else del(.[$id]) end' > "$state_tmp"
  mv -f "$state_tmp" "$state"
}

command -v jq >/dev/null 2>&1 || { echo 'agent-skills-crosscli: jq unavailable' >&2; exit 1; }
if [ "$RETIRE" -eq 1 ]; then
  [ "${SC_CODEX_CLI:-0}" = "1" ] && retire_codex
  [ "${SC_ANTIGRAVITY_CLI:-0}" = "1" ] && retire_agy
  exit 0
fi
[ "${SC_CODEX_CLI:-0}" = "1" ] && link_codex
[ "${SC_ANTIGRAVITY_CLI:-0}" = "1" ] && link_agy

exit 0
