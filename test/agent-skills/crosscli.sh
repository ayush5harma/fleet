#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" CODEX_HOME="$WORK/home/.codex" XDG_STATE_HOME="$WORK/home/.local/state"
export SC_PATHS_ENV="$WORK/paths.env"
printf 'SC_CODEX_CLI=1\nSC_ANTIGRAVITY_CLI=1\n' > "$SC_PATHS_ENV"
mkdir -p "$WORK/v1/sample" "$WORK/v2/sample" "$HOME/.gemini/config"
printf 'test\n' > "$WORK/v1/sample/SKILL.md"
printf 'updated\n' > "$WORK/v2/sample/SKILL.md"
printf '{"entries":[{"path":"/user/skills"}],"custom":true}\n' > "$HOME/.gemini/config/skills.json"
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/v1" test-pack
[ -L "$CODEX_HOME/skills/sample" ]
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/v2" test-pack
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/v2" test-pack
[ "$(readlink "$CODEX_HOME/skills/sample")" = "$WORK/v2/sample" ]
jq -e --arg p "$WORK/v2" '.custom and (.entries | length == 2) and (.entries[0].path == "/user/skills") and (.entries[1].path == $p)' "$HOME/.gemini/config/skills.json" >/dev/null
mkdir -p "$WORK/v2/personal" "$CODEX_HOME/skills/personal"
printf 'upstream\n' > "$WORK/v2/personal/SKILL.md"
printf 'personal\n' > "$CODEX_HOME/skills/personal/SKILL.md"
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/v2" test-pack
[ "$(cat "$CODEX_HOME/skills/personal/SKILL.md")" = personal ]
mkdir -p "$WORK/v1/custom" "$WORK/v2/custom" "$WORK/my-custom"
printf 'test\n' > "$WORK/v1/custom/SKILL.md"
printf 'test\n' > "$WORK/v2/custom/SKILL.md"
ln -s "$WORK/my-custom" "$CODEX_HOME/skills/custom"
# A coincidentally matching user entry must not become flake-owned.
jq --arg p "$WORK/v1" '.entries += [{path:$p,user:true}]' "$HOME/.gemini/config/skills.json" > "$WORK/config"
mv "$WORK/config" "$HOME/.gemini/config/skills.json"
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/v1" user-collision
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/v2" user-collision
[ "$(readlink "$CODEX_HOME/skills/custom")" = "$WORK/my-custom" ]
jq -e --arg p "$WORK/v1" 'any(.entries[]; .path == $p and .user == true)' "$HOME/.gemini/config/skills.json" >/dev/null
mkdir -p "$WORK/v3"
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/v3" test-pack
[ ! -L "$CODEX_HOME/skills/sample" ]
[ -L "$CODEX_HOME/skills/custom" ]
printf 'SC_CODEX_CLI=0\nSC_ANTIGRAVITY_CLI=0\n' > "$SC_PATHS_ENV"
mkdir -p "$WORK/v2/disabled"
printf 'disabled\n' > "$WORK/v2/disabled/SKILL.md"
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/v2" test-pack
[ ! -e "$CODEX_HOME/skills/disabled" ]
printf 'SC_CODEX_CLI=1\nSC_ANTIGRAVITY_CLI=1\n' > "$SC_PATHS_ENV"

# A pack whose skills reference a shared pack-root `references/` dir (the
# agent-skills shape) also needs codex's $CODEX_HOME/references symlink --
# see the script header. None of the fixtures above have one, so $WORK/v1's
# and $WORK/v2's own runs already covered "no references dir -> no-op";
# assert that explicitly before layering the reference-owning pack on top.
[ ! -e "$CODEX_HOME/references" ]
mkdir -p "$WORK/refpack/v1/skills/a" "$WORK/refpack/v1/references" "$WORK/refpack/v2/skills/a" "$WORK/refpack/v2/references" "$WORK/refpack/v3/skills/a"
printf 'test\n' > "$WORK/refpack/v1/skills/a/SKILL.md"
printf 'shared v1\n' > "$WORK/refpack/v1/references/shared.md"
printf 'test\n' > "$WORK/refpack/v2/skills/a/SKILL.md"
printf 'shared v2\n' > "$WORK/refpack/v2/references/shared.md"
printf 'test\n' > "$WORK/refpack/v3/skills/a/SKILL.md"
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/refpack/v1/skills" refs-pack
[ "$(readlink "$CODEX_HOME/references")" = "$WORK/refpack/v1/references" ]
# A pin update repoints the managed references symlink like a managed skill.
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/refpack/v2/skills" refs-pack
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/refpack/v2/skills" refs-pack
[ "$(readlink "$CODEX_HOME/references")" = "$WORK/refpack/v2/references" ]
[ "$(cat "$CODEX_HOME/references/shared.md")" = "shared v2" ]
# A version with no references dir at all removes the managed symlink again.
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/refpack/v3/skills" refs-pack
[ ! -e "$CODEX_HOME/references" ]
# A non-managed real ~/.codex/references (a human's own directory, or another
# pack's) is preserved rather than replaced.
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/refpack/v2/skills" refs-pack
mkdir -p "$WORK/human-references"
rm "$CODEX_HOME/references"
ln -s "$WORK/human-references" "$CODEX_HOME/references"
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/refpack/v1/skills" refs-pack
[ "$(readlink "$CODEX_HOME/references")" = "$WORK/human-references" ]

# --retire removes only what the pack's own record names: the managed codex
# link and the agy entry it owns, never a user's entry or another pack's link.
mkdir -p "$WORK/gone/skills/gone-skill"
printf 'gone\n' > "$WORK/gone/skills/gone-skill/SKILL.md"
bash "$ROOT/scripts/agent-skills-crosscli.sh" "$WORK/gone/skills" gone-pack
[ -L "$CODEX_HOME/skills/gone-skill" ]
jq -e --arg p "$WORK/gone/skills" 'any(.entries[]; .path == $p)' "$HOME/.gemini/config/skills.json" >/dev/null
bash "$ROOT/scripts/agent-skills-crosscli.sh" --retire gone-pack
[ ! -e "$CODEX_HOME/skills/gone-skill" ] && [ ! -L "$CODEX_HOME/skills/gone-skill" ]
jq -e --arg p "$WORK/gone/skills" 'all(.entries[]; .path != $p)' "$HOME/.gemini/config/skills.json" >/dev/null
jq -e '.custom and any(.entries[]; .path == "/user/skills")' "$HOME/.gemini/config/skills.json" >/dev/null
[ -L "$CODEX_HOME/skills/custom" ]
# Retiring an unknown or already-retired pack is a quiet no-op.
bash "$ROOT/scripts/agent-skills-crosscli.sh" --retire gone-pack
bash "$ROOT/scripts/agent-skills-crosscli.sh" --retire never-existed
echo 'PASS: fresh discovery, pin replacement, idempotence, user files, host gating, shared references symlink, retire'
