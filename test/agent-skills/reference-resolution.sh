#!/usr/bin/env bash
# Proves the actual trap agent-skills-crosscli.sh's references-symlink fix
# exists for: a skill deployed into codex's flattened $CODEX_HOME/skills/<name>
# still resolves a `../../references/<file>.md` link the way the real
# addyosmani/agent-skills pack writes it (8 of its 25 SKILL.md files use that
# form, confirmed against the pinned flake.lock revision), and a skill's OWN
# nested `references/<file>.md` (no `../..`, e.g. security-and-hardening's
# hardening-patterns.md) resolves without needing the fix at all. Generic
# rather than hardcoded to those two upstream skill names, so it also catches
# a future pack whose skills reference shared files a different way: it scans
# every deployed SKILL.md for any `references/<name>.md`-shaped path (with or
# without a leading `../`) and asserts the OS actually finds that file by
# following codex's real symlink chain and agy's real (unflattened) entry --
# not by re-deriving the path in shell and checking it never dereferences the
# symlinks the way the deployment itself does.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" CODEX_HOME="$WORK/home/.codex" XDG_STATE_HOME="$WORK/home/.local/state"
export SC_PATHS_ENV="$WORK/paths.env"
printf 'SC_CODEX_CLI=1\nSC_ANTIGRAVITY_CLI=1\n' > "$SC_PATHS_ENV"
mkdir -p "$HOME/.gemini/config"

# A pack shaped like the real one: a references/ dir shared by several
# skills (the `../../references/...` case), a skill with its OWN nested
# references/ (no shared-root indirection needed), and a skill with neither
# (the common case, most of the 25 -- must not be treated as broken by a
# scanner that assumes every skill has a reference to check).
PACK="$WORK/pack"
mkdir -p "$PACK/skills/shared-ref-skill" "$PACK/skills/nested-ref-skill/references" "$PACK/skills/no-ref-skill" "$PACK/references"
cat > "$PACK/skills/shared-ref-skill/SKILL.md" <<'EOF'
---
name: shared-ref-skill
description: exercises the pack-root ../../references form
---
For the full checklist see `../../references/definition-of-done.md`.
EOF
printf '# Definition of done\n' > "$PACK/references/definition-of-done.md"
cat > "$PACK/skills/nested-ref-skill/SKILL.md" <<'EOF'
---
name: nested-ref-skill
description: exercises a skill-local references/ dir, no ../.. needed
---
See [references/hardening-patterns.md](references/hardening-patterns.md).
EOF
printf '# Hardening patterns\n' > "$PACK/skills/nested-ref-skill/references/hardening-patterns.md"
cat > "$PACK/skills/no-ref-skill/SKILL.md" <<'EOF'
---
name: no-ref-skill
description: no reference link at all
---
Nothing to see here.
EOF

bash "$ROOT/scripts/agent-skills-crosscli.sh" "$PACK/skills" ref-proof

# Every `references/<name>.md`-shaped path in a deployed SKILL.md must
# resolve to a real file when opened from that SKILL.md's OWN discovery
# directory -- codex's flattened $CODEX_HOME/skills/<name> (through its
# symlink, plus the new $CODEX_HOME/references symlink for the shared-root
# form) and agy's unflattened entry directory (the pack's real skills/ dir,
# no flattening, so the shared form needs no extra symlink there at all).
check_dir() {
  local label="$1" base="$2" name skill_md rel found=0 checked=0
  for name in shared-ref-skill nested-ref-skill no-ref-skill; do
    skill_md="$base/$name/SKILL.md"
    [ -f "$skill_md" ] || { echo "FAIL ($label): $skill_md missing entirely"; exit 1; }
    while IFS= read -r rel; do
      checked=$((checked + 1))
      if [ -f "$base/$name/$rel" ]; then
        found=$((found + 1))
      else
        echo "FAIL ($label): $skill_md -> $rel does not resolve (looked for $base/$name/$rel)"
        exit 1
      fi
    done < <(grep -oE '(\.\./)*references/[A-Za-z0-9_.-]+\.md' "$skill_md" | sort -u)
  done
  [ "$checked" -ge 2 ] || { echo "FAIL ($label): scanner found too few reference links ($checked) -- test fixture drifted"; exit 1; }
  echo "OK ($label): $checked reference link(s) across $found resolved path(s)"
}
check_dir codex "$CODEX_HOME/skills"
check_dir agy "$PACK/skills"

# no-ref-skill must cost nothing extra: no references/ dir was created next
# to it, and it was never scanned for anything (checked implicitly above by
# the loop finding zero matches and not failing).
[ ! -e "$CODEX_HOME/skills/no-ref-skill/references" ]

echo 'PASS: pack-root and skill-local reference links both resolve through codex (flattened + references symlink) and agy (unflattened) deployments'
