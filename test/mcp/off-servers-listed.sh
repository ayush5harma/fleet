#!/usr/bin/env bash
# Default-off MCP servers are LISTED and DISABLED (2026-09-27), not absent.
#
#   generator  both identities' .claude.json carry every server; each OFF one
#              is in every existing project's disabledMcpServers; the owner's
#              own names and every other key survive; a second run rewrites
#              nothing; off.txt is the one list the launcher reads
#   launcher   an interactive launch adds the launch directory's project entry
#              (Claude's default keys, everything OFF disabled), keys a
#              worktree by its main checkout, re-disables a server the owner
#              enabled last session (but not under a live sibling session in
#              the same project), leaves headless runs alone, and still
#              launches when the file is missing or locked
#   codex      the generated config.toml parses, every server listed, OFF ones
#              `enabled = false`, and `-c mcp_servers.<id>.enabled=true` turns
#              one on (only when codex is installed; scratch CODEX_HOME)
#
# Offline and side-effect-free: the generator runs against scratch HOMEs with
# no age key (PLACEHOLDER secrets), the launcher execs a stub instead of
# Claude Code (SC_CLAUDE_BIN), and nothing reads or writes the owner's real
# .claude.json, ~/.codex or ~/.mcp-auth.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GEN="$W/scripts/generate-mcp-config.sh"
# The registry gates servers by ROLE, so the generator is told the role and
# the host names here are invented: nothing in mcp-registry.json reads them.
PERSONAL_HOST=testhost
LAUNCH="$W/scripts/claude-launch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"   # /var -> /private/var: the key Claude would compute
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
check() { if jq -e "$2" "$3" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

REAL_HOME="$HOME"
H="$T/home"
mkdir -p "$H/.claude" "$H/.claude-personal"

# Two projects the owner already has: A disabled a server of their own choice
# (an ON one, claude-safari, and an OFF one, GitHub, out of registry order);
# B carries keys this change must not touch.
SAMPLE='{
  "numStartups": 7,
  "mcpServers": {"stale-hand-added": {"type": "stdio", "command": "/bin/true"}},
  "projects": {
    "/work/a": {"allowedTools": [], "hasTrustDialogAccepted": true,
                "disabledMcpServers": ["claude-safari", "GitHub"]},
    "/work/b": {"allowedTools": ["Bash(ls)"], "lastCost": 0.25, "custom": {"x": [1, 2]}}
  }
}'
printf '%s\n' "$SAMPLE" > "$H/.claude.json"
printf '%s\n' "$SAMPLE" > "$H/.claude-personal/.claude.json"

# The registry rendered here is what a personal Mac folds
# (test/lib/mcp-registry.sh): the committed one, the personal role's layer,
# and the test layer, whose `warehouse` and `dashboards` stand for the
# servers a host adds in a layer of its own, both off by default.
# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
REG="$T/registry.json"; role_registry "$REG" personal
gen() {
  HOME="$H" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-key" SC_PATHS_ENV="$T/no-paths" \
    SC_CODEX_CLI=1 SC_ANTIGRAVITY_CLI=0 bash "$GEN" "$PERSONAL_HOST" personal "$REG" >"$T/gen.log" 2>&1
}
gen || bad "generator exited non-zero (see below)"

CAT="$H/.config/system-config/mcp/claude"
OFF_FILE="$CAT/off.txt"
# The expected split, from the catalog the same run wrote: every Claude name,
# and the OFF ones = every name not in ~/.claude/.mcp.json (the ON set).
ALL_NAMES=$(jq -c '.mcpServers | keys' "$CAT/all.json")
ON_NAMES=$(jq -c '.mcpServers | keys' "$H/.claude/.mcp.json")
OFF_NAMES=$(jq -cn --argjson a "$ALL_NAMES" --argjson o "$ON_NAMES" '$a - $o')

echo "=== generator"
[ "$ON_NAMES" = '["apple","apple-events","claude-safari","context7","safari-cleanroom"]' ] \
  && ok ".claude/.mcp.json still holds exactly the local servers" \
  || bad ".claude/.mcp.json is not the local set: $ON_NAMES"
[ "$(jq -cn --argjson o "$OFF_NAMES" '$o | sort')" = \
  '["GitHub","atlassian-mcp-server","dashboards","google-photos","growwmcp","indmoney","prometheus","warehouse"]' ] \
  && ok "the OFF set is the seven authenticating servers" \
  || bad "unexpected OFF set: $OFF_NAMES"
[ -f "$OFF_FILE" ] && [ "$(jq -Rsc 'split("\n") | map(select(length > 0)) | sort' "$OFF_FILE")" = \
  "$(jq -cn --argjson o "$OFF_NAMES" '$o | sort')" ] \
  && ok "off.txt lists exactly the OFF names" || bad "off.txt missing or wrong"
[ "$(/usr/bin/stat -f %Lp "$OFF_FILE" 2>/dev/null)" = 600 ] && ok "off.txt is 0600" || bad "off.txt mode"

for f in "$H/.claude.json" "$H/.claude-personal/.claude.json"; do
  id="$(basename "$(dirname "$f")")"
  check "$id: mcpServers is the whole catalog (on and off)" \
    ".mcpServers | keys == $ALL_NAMES" "$f"
  check "$id: project a keeps the owner's names first, then gains every OFF one" \
    ".projects[\"/work/a\"].disabledMcpServers | .[0:2] == [\"claude-safari\",\"GitHub\"] and (($OFF_NAMES - .) | length == 0) and length == ($OFF_NAMES | length) + 1" "$f"
  check "$id: project b gains every OFF name" \
    "(($OFF_NAMES - .projects[\"/work/b\"].disabledMcpServers) | length) == 0" "$f"
  check "$id: project b's other keys are untouched" \
    '.projects["/work/b"] | .allowedTools == ["Bash(ls)"] and .lastCost == 0.25 and .custom == {"x":[1,2]}' "$f"
  check "$id: project a's other keys are untouched" \
    '.projects["/work/a"] | .hasTrustDialogAccepted == true and .allowedTools == []' "$f"
  check "$id: top-level keys outside mcpServers survive" '.numStartups == 7' "$f"
  check "$id: no ON server is disabled by the generator" \
    "[.projects[\"/work/b\"].disabledMcpServers[] | select(IN(${ON_NAMES}[]))] | length == 0" "$f"
done

[ ! -e "$H/.claude.json.lock" ] && [ ! -e "$H/.claude-personal/.claude.json.lock" ] \
  && ok "the generator releases Claude's lock on both files" || bad "generator left a .claude.json.lock"

# A second switch with nothing changed rewrites nothing.
cp "$H/.claude.json" "$T/before-2nd"; cp "$H/.claude-personal/.claude.json" "$T/before-2nd-p"
gen
cmp -s "$T/before-2nd" "$H/.claude.json" && cmp -s "$T/before-2nd-p" "$H/.claude-personal/.claude.json" \
  && ok "second generator run is a no-op on both identities" \
  || bad "second generator run changed a .claude.json"

# A missing personal file is seeded with every server (and no projects yet).
H2="$T/home-seed"; mkdir -p "$H2/.claude"; printf '{}\n' > "$H2/.claude.json"
HOME="$H2" SECRETS_ENC="$W/secrets.env.age" AGE_KEY_FILE="$T/no-key" SC_PATHS_ENV="$T/no-paths" \
  bash "$GEN" "$PERSONAL_HOST" personal "$REG" >"$T/gen-seed.log" 2>&1
check "seeded personal .claude.json carries the whole catalog" \
  ".mcpServers | keys == $ALL_NAMES" "$H2/.claude-personal/.claude.json"

echo "=== launcher"
mkdir -p "$T/bin"
cat > "$T/bin/claude-stub" <<'EOF'
#!/bin/sh
printf 'RAN %s\n' "$*"
EOF
chmod 755 "$T/bin/claude-stub"
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"
CJ="$H/.claude-personal/.claude.json"
launch() {   # launch <dir> <args...>: non-tty launch, personal identity, stub claude
  local d="$1"; shift
  (cd "$d" && HOME="$H" CLAUDE_CONFIG_DIR="$H/.claude-personal" SC_CLAUDE_BIN="$T/bin/claude-stub" \
    bash "$LAUNCH" "$@" </dev/null 2>"$T/launch.err")
}

NEW="$T/new-dir"; mkdir -p "$NEW"
out="$(launch "$NEW")"
[ "$out" = "RAN " ] && ok "launch still execs claude" || bad "launch output: $out"
check "a new directory gets a project entry with every OFF server disabled" \
  ".projects[\"$NEW\"].disabledMcpServers | sort == ($OFF_NAMES | sort)" "$CJ"
check "the new entry carries Claude's default project keys" \
  ".projects[\"$NEW\"] | .allowedTools == [] and .mcpServers == {} and .hasTrustDialogAccepted == false and .enabledMcpjsonServers == [] and .disabledMcpjsonServers == []" "$CJ"
check "the launcher left the other projects alone" \
  '.projects["/work/b"] | .allowedTools == ["Bash(ls)"] and .lastCost == 0.25' "$CJ"

cp "$CJ" "$T/before-relaunch"
launch "$NEW" >/dev/null
cmp -s "$T/before-relaunch" "$CJ" && ok "a second launch in the same directory writes nothing" \
  || bad "a second launch rewrote .claude.json"

# The owner enabled atlassian in /mcp last session: the next launch disables it again.
jq --arg k "$NEW" '.projects[$k].disabledMcpServers -= ["atlassian-mcp-server"]' "$CJ" > "$T/x" && mv "$T/x" "$CJ"
launch "$NEW" -p "hello" >/dev/null
check "a headless launch does not touch the owner's in-session choice" \
  ".projects[\"$NEW\"].disabledMcpServers | index(\"atlassian-mcp-server\") == null" "$CJ"
launch "$NEW" -c >/dev/null
check "a resume does not touch it either (it is the same session)" \
  ".projects[\"$NEW\"].disabledMcpServers | index(\"atlassian-mcp-server\") == null" "$CJ"
for flag in -p --bg; do
  HEADLESS_DIR="$T/headless$flag"; mkdir -p "$HEADLESS_DIR"
  launch "$HEADLESS_DIR" "$flag" hello >/dev/null
  check "a $flag launch in a directory with no entry creates it, everything OFF disabled" \
    ".projects[\"$HEADLESS_DIR\"].disabledMcpServers | sort == ($OFF_NAMES | sort)" "$CJ"
done
launch "$NEW" mcp list >/dev/null
check "a subcommand does not touch it either" \
  ".projects[\"$NEW\"].disabledMcpServers | index(\"atlassian-mcp-server\") == null" "$CJ"
launch "$NEW" >/dev/null
check "the next interactive launch disables it again" \
  ".projects[\"$NEW\"].disabledMcpServers | index(\"atlassian-mcp-server\") != null" "$CJ"

# A live session in the same project (the one that may have enabled the
# server) keeps its choice; a dead one's registry file does not count.
jq --arg k "$NEW" '.projects[$k].disabledMcpServers -= ["atlassian-mcp-server"]' "$CJ" > "$T/x" && mv "$T/x" "$CJ"
mkdir -p "$H/.claude-personal/sessions" "$NEW/sub"
sleep 60 & LIVE=$!
printf '{"pid": %d, "cwd": "%s/sub"}\n' "$LIVE" "$NEW" > "$H/.claude-personal/sessions/$LIVE.json"
launch "$NEW" >/dev/null
check "a live sibling session's enabled server is left enabled" \
  ".projects[\"$NEW\"].disabledMcpServers | index(\"atlassian-mcp-server\") == null" "$CJ"
grep -q 'another live session' "$T/launch.err" && ok "and the launcher says why in one line" \
  || bad "no note for the live sibling: $(cat "$T/launch.err")"
OTHER="$T/other-dir"; mkdir -p "$OTHER"
printf '{"pid": %d, "cwd": "%s"}\n' "$LIVE" "$OTHER" > "$H/.claude-personal/sessions/other.json"
launch "$OTHER" >/dev/null
check "a project with no entry yet is created even with a live session in it" \
  ".projects[\"$OTHER\"].disabledMcpServers | sort == ($OFF_NAMES | sort)" "$CJ"
kill "$LIVE" 2>/dev/null; wait "$LIVE" 2>/dev/null
launch "$NEW" >/dev/null
check "once that session has ended, the next launch disables it again" \
  ".projects[\"$NEW\"].disabledMcpServers | index(\"atlassian-mcp-server\") != null" "$CJ"
rm -rf "$H/.claude-personal/sessions"

# A worktree is filed under its main checkout, the way Claude Code keys it.
REPO="$T/repo"
git init -q "$REPO" && git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init \
  && git -C "$REPO" worktree add -q "$REPO/.claude/worktrees/wt" -b wt 2>/dev/null
mkdir -p "$REPO/.claude/worktrees/wt/sub"
launch "$REPO/.claude/worktrees/wt/sub" >/dev/null
check "a launch inside a worktree files the project under the main checkout" \
  "(.projects[\"$REPO\"].disabledMcpServers | sort == ($OFF_NAMES | sort)) and (.projects | has(\"$REPO/.claude/worktrees/wt\") | not)" "$CJ"

# The work identity (no CLAUDE_CONFIG_DIR) reads and writes ~/.claude.json.
(cd "$NEW" && env -u CLAUDE_CONFIG_DIR HOME="$H" SC_CLAUDE_BIN="$T/bin/claude-stub" bash "$LAUNCH" </dev/null >/dev/null 2>&1)
check "the default identity's launch updates ~/.claude.json" \
  ".projects[\"$NEW\"].disabledMcpServers | sort == ($OFF_NAMES | sort)" "$H/.claude.json"

# A lock held by a running Claude: skip with one line, launch anyway, change nothing.
jq --arg k "$NEW" '.projects[$k].disabledMcpServers = []' "$CJ" > "$T/x" && mv "$T/x" "$CJ"
cp "$CJ" "$T/before-lock"; mkdir "$CJ.lock"
out="$(launch "$NEW")"
[ "$out" = "RAN " ] && cmp -s "$T/before-lock" "$CJ" && grep -q 'locked' "$T/launch.err" \
  && [ "$(wc -l < "$T/launch.err" | tr -d ' ')" = 1 ] \
  && ok "a locked .claude.json is skipped with one stderr line and the launch proceeds" \
  || bad "locked file: out=[$out] err=[$(cat "$T/launch.err")]"
[ -d "$CJ.lock" ] && ok "someone else's lock is left in place" || bad "the launcher removed a lock it did not take"
rmdir "$CJ.lock"
launch "$NEW" >/dev/null
[ ! -e "$CJ.lock" ] && ok "the launcher releases the lock it takes" || bad "lock left behind"

# A lock nobody has refreshed is a dead Claude's (2026-12-01: a switch printed
# "NOTE: ~/.claude.json.lock held for 5 s; writing without it"). proper-lockfile
# keeps a live lock's mtime fresh, so an old one is taken over, silently, the
# way Claude itself takes one over.
jq --arg k "$NEW" '.projects[$k].disabledMcpServers = []' "$CJ" > "$T/x" && mv "$T/x" "$CJ"
mkdir "$CJ.lock"; touch -t "$(date -v-120S +%Y%m%d%H%M.%S)" "$CJ.lock"
out="$(launch "$NEW")"
[ "$out" = "RAN " ] && [ ! -s "$T/launch.err" ] && [ ! -e "$CJ.lock" ] \
  && ok "an abandoned lock (untouched for two minutes) is taken over with no message" \
  || bad "abandoned lock: out=[$out] err=[$(cat "$T/launch.err")] lock=$([ -e "$CJ.lock" ] && echo left || echo gone)"
check "and the write it guarded happened" \
  ".projects[\"$NEW\"].disabledMcpServers | sort == ($OFF_NAMES | sort)" "$CJ"
mkdir "$H/.claude.json.lock"; touch -t "$(date -v-120S +%Y%m%d%H%M.%S)" "$H/.claude.json.lock"
gen
grep -q 'held for' "$T/gen.log" && bad "the generator still notes an abandoned lock: $(grep 'held for' "$T/gen.log")" \
  || ok "the generator takes an abandoned lock over with no note"
[ ! -e "$H/.claude.json.lock" ] && ok "and releases it" || bad "the generator left the abandoned lock"

# Missing file: the launch proceeds, with one line.
H3="$T/home-missing"; mkdir -p "$H3/.claude-personal" "$H3/.config/system-config/mcp/claude"
cp "$OFF_FILE" "$H3/.config/system-config/mcp/claude/off.txt"
out="$(cd "$NEW" && HOME="$H3" CLAUDE_CONFIG_DIR="$H3/.claude-personal" SC_CLAUDE_BIN="$T/bin/claude-stub" \
  bash "$LAUNCH" </dev/null 2>"$T/launch.err")"
[ "$out" = "RAN " ] && grep -q 'not found' "$T/launch.err" && [ ! -e "$H3/.claude-personal/.claude.json" ] \
  && ok "a missing .claude.json is skipped with a note and the launch proceeds" \
  || bad "missing file: out=[$out] err=[$(cat "$T/launch.err")]"

# Invalid JSON: never replaced, never blocks.
printf '{"broken": \n' > "$H3/.claude-personal/.claude.json"
out="$(cd "$NEW" && HOME="$H3" CLAUDE_CONFIG_DIR="$H3/.claude-personal" SC_CLAUDE_BIN="$T/bin/claude-stub" \
  bash "$LAUNCH" </dev/null 2>"$T/launch.err")"
[ "$out" = "RAN " ] && [ "$(cat "$H3/.claude-personal/.claude.json")" = '{"broken": ' ] \
  && [ -z "$(find "$H3/.claude-personal" -maxdepth 1 -name '.claude.json.sc-*')" ] \
  && ok "an unparseable .claude.json is left alone, no temp file behind, launch proceeds" \
  || bad "invalid file: out=[$out]"

# Cost: the common case (nothing to change) and the write case.
. "$W/scripts/lib/claude-mcp-off.sh"
# shellcheck disable=SC2034  # read by the sourced library
SC_CLAUDE_MCP_OFF_FILE="$OFF_FILE"
ms() { local s e; s=$(perl -MTime::HiRes=time -e 'printf "%d", time*1000'); "$@"; e=$(perl -MTime::HiRes=time -e 'printf "%d", time*1000'); printf '%d' $((e - s)); }
t_noop=$(cd "$NEW" && HOME="$H" CLAUDE_CONFIG_DIR="$H/.claude-personal" ms sc_claude_mcp_off_reset "$NEW")
FRESH="$T/fresh"; mkdir -p "$FRESH"
t_write=$(cd "$FRESH" && HOME="$H" CLAUDE_CONFIG_DIR="$H/.claude-personal" ms sc_claude_mcp_off_reset "$FRESH")
# Interrupted while holding the lock: nothing may be left behind. The write's
# jq is slowed (a shadowing function; the library calls jq by name) so the
# signal lands inside the locked window.
INT_DIR="$T/interrupted"; mkdir -p "$INT_DIR"
(
  jq() { case "$*" in *sc_new_project*) sleep 3 ;; esac; command jq "$@"; }
  cd "$INT_DIR" && HOME="$H" CLAUDE_CONFIG_DIR="$H/.claude-personal" sc_claude_mcp_off_reset "$INT_DIR"
) 2>/dev/null & RESET=$!
sleep 1; kill -TERM "$RESET" 2>/dev/null; wait "$RESET" 2>/dev/null
[ ! -e "$CJ.lock" ] && [ -z "$(find "$H/.claude-personal" -maxdepth 1 -name '.claude.json.sc-*')" ] \
  && ok "a TERM inside the locked window releases the lock and leaves no temp file" \
  || bad "interrupted reset left the lock or a temp file behind"
rmdir "$CJ.lock" 2>/dev/null

printf '  (reset cost: %s ms with nothing to change, %s ms writing a new entry)\n' "$t_noop" "$t_write"
[ "$t_noop" -lt 50 ] && ok "no-op reset under 50 ms" || bad "no-op reset took ${t_noop} ms"
[ "$t_write" -lt 100 ] && ok "writing reset under 100 ms" || bad "writing reset took ${t_write} ms"

echo "=== codex"
CODEX="$REAL_HOME/.local/bin/codex"
if [ -x "$CODEX" ]; then
  cp -R "$H/.codex" "$T/codex-home"
  HOME="$T/codex-home-h" CODEX_HOME="$T/codex-home" timeout 30 "$CODEX" mcp list --json > "$T/codex.json" 2>"$T/codex.err"
  check "codex parses the generated config and lists every server" \
    '[.[].name] | sort == (["GitHub","apple","apple-events","atlassian","warehouse","claude-safari","computer-use","context7","google-photos","dashboards","growwmcp","indmoney","prometheus","safari-cleanroom"] | sort)' "$T/codex.json"
  check "codex reports exactly the authenticating servers disabled" \
    '[.[] | select(.enabled | not) | .name] | sort == ["GitHub","atlassian","dashboards","google-photos","growwmcp","indmoney","prometheus","warehouse"]' "$T/codex.json"
  HOME="$T/codex-home-h" CODEX_HOME="$T/codex-home" timeout 30 "$CODEX" -c mcp_servers.atlassian.enabled=true mcp list --json > "$T/codex-on.json" 2>/dev/null
  check "codex -c mcp_servers.atlassian.enabled=true enables it for that invocation" \
    '.[] | select(.name == "atlassian") | .enabled == true' "$T/codex-on.json"
else
  printf '  SKIP  codex not installed at %s\n' "$CODEX"
fi

if [ "$FAIL" -gt 0 ]; then sed 's/^/    gen: /' "$T/gen.log"; fi
printf '  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
