#!/usr/bin/env bash
# The exact version of each npx/uvx-started MCP package, shared by the one
# reader (generate-mcp-config.sh) and the one writer (mcp-pins-latest.sh).
# Round-3 security review H5: the configs used to name `<package>@latest`, so
# every server start fetched and ran whatever the registry served that moment.
# They now name `<package>@<exact version>`, resolved at a switch and recorded
# here, on the rule mcp-remote already follows (mcp-remote-latest.sh): the
# recorded version counts only when it is a plain x.y.z at or above the floor in
# mcp-package-floors.json, so a garbled, pre-release or older answer changes
# nothing and a Mac that never asked renders the floor.
#
# The record is one file per package, ~/.cache/system-config/mcp-pin-<name>
# (the name with every character outside [A-Za-z0-9._-] turned into `_`, so
# `@upstash/context7-mcp` is `_upstash_context7-mcp`), holding the version on
# its first line. mcp-remote keeps its own file (mcp-remote-version) because
# pending-setup.sh and fleetlib read it by that name.
#
# Plain bash 3.2 and jq only.

mcp_pin_is_version() { printf '%s' "$1" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; }

# mcp_pin_at_least <a> <b>: a >= b by sort -V (both plain x.y.z, checked by the caller).
mcp_pin_at_least() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]; }

mcp_pin_cache_file() {
  printf '%s/.cache/system-config/mcp-pin-%s\n' "$HOME" "$(printf '%s' "$1" | sed 's/[^A-Za-z0-9._-]/_/g')"
}

# mcp_pin_exact <package> <floor>: the version the configs name.
mcp_pin_exact() {
  local seen
  seen="$(head -n 1 "$(mcp_pin_cache_file "$1")" 2>/dev/null || true)"
  if mcp_pin_is_version "$seen" && mcp_pin_at_least "$seen" "$2"; then
    printf '%s\n' "$seen"
  else
    printf '%s\n' "$2"
  fi
}

# mcp_pins_json <floors-file>: {"$<var>": "<package>@<exact version>", ...},
# the registry placeholders the generator resolves. Fails (non-zero, nothing
# printed) on a floors file it cannot read or a floor that is not x.y.z, since
# a config naming a placeholder it did not resolve would start no server.
mcp_pins_json() {
  local file="$1" out='{}' pkg var floor rows
  [ -r "$file" ] || return 1
  rows="$(jq -r '.packages | to_entries[] | [.key, .value.var, .value.floor] | @tsv' "$file")" || return 1
  [ -n "$rows" ] || return 1
  while IFS=$'\t' read -r pkg var floor; do
    mcp_pin_is_version "$floor" || return 1
    printf '%s' "$var" | grep -Eq '^[a-z][a-z0-9_]*$' || return 1
    out="$(jq -c --arg k "\$$var" --arg v "$pkg@$(mcp_pin_exact "$pkg" "$floor")" '. + {($k): $v}' <<<"$out")" || return 1
  done <<<"$rows"
  printf '%s\n' "$out"
}
