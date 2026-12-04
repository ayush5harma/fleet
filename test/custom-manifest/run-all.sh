#!/usr/bin/env bash
# Asserts the project-scoped guard that keeps Claude Code out of
# app-sources.custom.json (2026-09-20): the owner's self-hosted installer
# URLs stay private from the model, per .claude/rules/installers.md and the
# README's "Adding a custom installer" section.
#
# What this checks, and why there is no hook to test: `.claude/settings.json`
# carries three `Read` deny rules for the file (bare, `./`-relative and
# `**/`-glob, matching the three anchor forms `code.claude.com/docs/en/permissions`
# documents). Proved against the real 2.1.278 binary in an isolated scratch
# repo (--strict-mcp-config, --mcp-config '{"mcpServers":{}}', a --settings
# file holding only these three rules): the Read tool is refused
# ("File is in a directory that is denied by your permission settings"),
# Grep and Glob are ALSO refused/filtered by the same Read-deny rule (Grep:
# "Permission ... has been denied"; Glob: the file is silently absent from a
# `*.json` listing that still returns its curated sibling), and Bash reads
# naming the file (`cat`, `jq empty`, `head -c`, `sed -n '1,5p'`) are each
# refused by the permission layer before the shell ever runs them, while the
# identical command against the curated `app-sources.json` succeeds. So the
# deny rules alone cover Read, Grep, Glob and Bash — no PreToolUse hook is
# needed, and none is registered. `scripts/lib/installers.sh`'s
# `merge_custom_manifest` (run by activation and `fetch-installers`, never by
# Claude) is unaffected either way: these rules only gate Claude's own tool
# calls, not a plain shell script.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
SETTINGS=".claude/settings.json"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

if ! command -v jq >/dev/null 2>&1; then
  printf '  SKIP  no jq on PATH\n'
  printf '%s passed, %s failed\n' "$PASS" "$FAIL"
  exit 0
fi

if [ ! -f "$SETTINGS" ]; then
  bad "$SETTINGS does not exist"
  printf '%s passed, %s failed\n' "$PASS" "$FAIL"
  exit 1
fi

if jq empty "$SETTINGS" 2>/dev/null; then
  ok "$SETTINGS is valid JSON"
else
  bad "$SETTINGS is not valid JSON"
fi

for rule in \
  'Read(app-sources.custom.json)' \
  'Read(./app-sources.custom.json)' \
  'Read(**/app-sources.custom.json)'
do
  if jq -e --arg r "$rule" '.permissions.deny // [] | index($r) != null' "$SETTINGS" >/dev/null 2>&1; then
    ok "permissions.deny carries $rule"
  else
    bad "permissions.deny is missing $rule"
  fi
done

# The curated app-sources.json must NOT be caught by the same rules — the
# guard is scoped to the custom file by name, not to every manifest.
if jq -e '.permissions.deny // [] | map(select(. == "Read(app-sources.json)" or . == "Read(./app-sources.json)" or . == "Read(**/app-sources.json)")) | length == 0' "$SETTINGS" >/dev/null 2>&1; then
  ok "permissions.deny does not also catch the curated app-sources.json"
else
  bad "permissions.deny unexpectedly denies app-sources.json too"
fi

# No PreToolUse hook naming the custom manifest is registered: Bash reads of
# the file are already refused by the Read-deny rule (measured above), so a
# guard script would be redundant. If one is ever added, name it here and
# assert it refuses `cat app-sources.custom.json` while passing
# `cat app-sources.json`.
if jq -e '.hooks.PreToolUse // [] | map(.hooks[]?.command // "") | map(select(test("custom-manifest-guard"))) | length == 0' "$SETTINGS" >/dev/null 2>&1; then
  ok "no custom-manifest PreToolUse hook is registered (none is needed)"
else
  bad "a custom-manifest PreToolUse hook is registered but this suite does not test it"
fi

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
