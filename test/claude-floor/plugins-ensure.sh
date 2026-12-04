#!/usr/bin/env bash
# scripts/claude-plugins-ensure.sh against a stub `claude`: the install path,
# and the --absent list that makes removing a plugin declarative (2026-11-30,
# warp@claude-code-warp). The stub keeps the two state files Claude Code owns
# (installed_plugins.json, known_marketplaces.json) in a scratch HOME and logs
# every call, so each case asserts what the script ASKED the CLI to do and
# what the state looked like afterwards -- nothing real is read or written.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

mkdir -p "$T/bin"
cat > "$T/bin/claude" <<'STUB'
#!/usr/bin/env bash
# claude plugin uninstall <id> --scope user --json
# claude plugin marketplace remove <name> --scope user --json
# claude plugin marketplace add <repo>
# claude plugin install <id> --scope user --json
printf '%s\n' "$*" >> "$STUB_CALLS"
printf '%s\n' "$PWD" >> "$STUB_CWDS"
ip="$HOME/.claude/plugins/installed_plugins.json"
kn="$HOME/.claude/plugins/known_marketplaces.json"
[ -n "${STUB_FAIL:-}" ] && case "$*" in *"$STUB_FAIL"*) echo "boom" >&2; exit 1 ;; esac
ARGS2="$2 $3"
case "$ARGS2" in
  "uninstall "*)
    scope=user; id="$3"
    while [ $# -gt 0 ]; do [ "$1" = "--scope" ] && scope="$2"; shift; done
    # Removes the entries of that scope (a project one only for the project of
    # the CWD, as the real CLI does), and the key once none is left.
    jq --arg p "$id" --arg s "$scope" --arg d "$PWD" \
       '.plugins[$p] |= map(select((.scope == $s and ($s != "project" or .projectPath == $d)) | not))
        | if (.plugins[$p] | length) == 0 then del(.plugins[$p]) else . end' "$ip" > "$ip.n" && mv "$ip.n" "$ip" ;;
  "marketplace remove")
    # STUB_NOT_DECLARED: the real CLI's answer once the user-settings
    # declaration is gone but the entry is still known (see the block below).
    if [ -n "${STUB_NOT_DECLARED:-}" ]; then
      case "$*" in *"--scope user"*)
        printf '{"command":"marketplace-remove","marketplace":"%s","outcome":"failed","failureCode":"not_configured"}\n' "$4"
        exit 1 ;;
      esac
    fi
    jq --arg m "$4" 'del(.[$m])' "$kn" > "$kn.n" && mv "$kn.n" "$kn" ;;
  "marketplace add") n="${4##*/}"; jq --arg m "$n" '. + {($m): {}}' "$kn" > "$kn.n" && mv "$kn.n" "$kn" ;;
  "install "*) jq --arg p "$3" '.plugins[$p] = [{"scope":"user"}]' "$ip" > "$ip.n" && mv "$ip.n" "$ip" ;;
esac
exit 0
STUB
chmod +x "$T/bin/claude"

MKTS='{"claude-plugins-official":"anthropics/claude-plugins-official","claude-code-warp":"warpdotdev/claude-code-warp"}'

# world <installed json object body> <known marketplaces json>
world() {
  rm -rf "${T:?}/home"; mkdir -p "$T/home/.claude/plugins"
  printf '{"version":2,"plugins":{%s}}\n' "$1" > "$T/home/.claude/plugins/installed_plugins.json"
  printf '%s\n' "$2" > "$T/home/.claude/plugins/known_marketplaces.json"
  : > "$T/calls"; : > "$T/cwds"
}
# run <args...>: the script under the stub, stdout+stderr captured to $OUT.
# BASH_BIN picks the interpreter (default bash; "/bin/bash" is macOS's 3.2).
run() {
  OUT="$(HOME="$T/home" SC_CLAUDE_BIN="$T/bin/claude" STUB_CALLS="$T/calls" STUB_CWDS="$T/cwds" \
    "${BASH_BIN:-bash}" "$W/scripts/claude-plugins-ensure.sh" "$@" 2>&1)"; RC=$?
}
calls() { cat "$T/calls"; }
installed() { jq -c '.plugins | keys' "$T/home/.claude/plugins/installed_plugins.json"; }
known() { jq -c 'keys' "$T/home/.claude/plugins/known_marketplaces.json"; }
USER_ENTRY='[{"scope":"user"}]'

echo "---- absent: the plugin and its now-unused marketplace go ----"
world "\"warp@claude-code-warp\":$USER_ENTRY,\"clangd-lsp@claude-plugins-official\":$USER_ENTRY" \
      '{"claude-plugins-official":{},"claude-code-warp":{}}'
run "$MKTS" clangd-lsp@claude-plugins-official --absent warp@claude-code-warp
is "exit status 0" "$RC" "0"
is "warp is uninstalled" "$(installed)" '["clangd-lsp@claude-plugins-official"]'
is "its marketplace is removed" "$(known)" '["claude-plugins-official"]'
is "uninstall is user scope" "$(calls | grep -c '^plugin uninstall warp@claude-code-warp --scope user')" "1"
is "marketplace remove is user scope" "$(calls | grep -c '^plugin marketplace remove claude-code-warp --scope user')" "1"
is "the declared, installed plugin cost no call" "$(calls | grep -c clangd)" "0"

echo "---- a second run is silent and spawns nothing ----"
: > "$T/calls"
run "$MKTS" clangd-lsp@claude-plugins-official --absent warp@claude-code-warp
is "exit status 0" "$RC" "0"
is "no claude call at all" "$(calls | wc -l | tr -d ' ')" "0"
is "nothing printed" "$OUT" ""

echo "---- the marketplace stays while something installed still comes from it ----"
world "\"warp@claude-code-warp\":$USER_ENTRY,\"other@claude-code-warp\":$USER_ENTRY" \
      '{"claude-code-warp":{}}'
run "$MKTS" --absent warp@claude-code-warp
is "warp is uninstalled" "$(installed)" '["other@claude-code-warp"]'
is "the marketplace is kept" "$(known)" '["claude-code-warp"]'
is "no marketplace remove call" "$(calls | grep -c 'marketplace remove')" "0"

echo "---- a project-scope install at another path is not the flake's to touch ----"
world '"warp@claude-code-warp":[{"scope":"project","projectPath":"/some/other/repo"}]' '{"claude-code-warp":{}}'
run "$MKTS" --absent warp@claude-code-warp
is "no uninstall call" "$(calls | grep -c 'uninstall')" "0"
is "the marketplace stays, since the plugin is still installed somewhere" "$(known)" '["claude-code-warp"]'

echo "---- a declared plugin's marketplace is never removed ----"
world "\"warp@claude-code-warp\":$USER_ENTRY" '{"claude-code-warp":{}}'
run "$MKTS" extra@claude-code-warp --absent warp@claude-code-warp
is "the marketplace is kept for the declared plugin" "$(calls | grep -c 'marketplace remove')" "0"

echo "---- declared and absent at once: declared wins ----"
world "\"warp@claude-code-warp\":$USER_ENTRY" '{"claude-code-warp":{}}'
run "$MKTS" warp@claude-code-warp --absent warp@claude-code-warp
is "nothing uninstalled" "$(calls | grep -c 'uninstall')" "0"
printf '%s' "$OUT" | grep -q 'both declared and absent' && ok "and it says so" || bad "no warning for a plugin both declared and absent -- $OUT"

echo "---- already gone: no calls ----"
world '' '{"claude-plugins-official":{}}'
run "$MKTS" --absent warp@claude-code-warp
is "no claude call" "$(calls | wc -l | tr -d ' ')" "0"

echo "---- a failed uninstall is one warning, exit 0, and the marketplace stays ----"
world "\"warp@claude-code-warp\":$USER_ENTRY" '{"claude-code-warp":{}}'
STUB_FAIL="uninstall" run "$MKTS" --absent warp@claude-code-warp
is "exit status 0" "$RC" "0"
printf '%s' "$OUT" | grep -q "could not uninstall 'warp@claude-code-warp'" && ok "named in one line" || bad "no warning -- $OUT"
is "marketplace left in place" "$(known)" '["claude-code-warp"]'

echo "---- the install path is unchanged ----"
world '' '{"claude-plugins-official":{}}'
run "$MKTS" clangd-lsp@claude-plugins-official
is "a missing declared plugin is installed at user scope" \
   "$(calls | grep -c '^plugin install clangd-lsp@claude-plugins-official --scope user')" "1"
is "and shows up installed" "$(installed)" '["clangd-lsp@claude-plugins-official"]'

echo "---- an absent-only call with no declared plugins still works ----"
world "\"warp@claude-code-warp\":$USER_ENTRY" '{"claude-code-warp":{}}'
run "$MKTS" --absent warp@claude-code-warp
is "removed" "$(installed)" '[]'

echo "---- a project-scope copy installed from \$HOME is uninstalled too ----"
HOME_PROJ="{\"scope\":\"project\",\"projectPath\":\"$T/home\"}"
world "\"warp@claude-code-warp\":[{\"scope\":\"user\"},$HOME_PROJ]" '{"claude-code-warp":{}}'
run "$MKTS" --absent warp@claude-code-warp
is "exit status 0" "$RC" "0"
is "both copies are gone" "$(installed)" '[]'
is "so the marketplace is removed" "$(known)" '[]'
is "the project uninstall used --scope project" "$(calls | grep -c '^plugin uninstall warp@claude-code-warp --scope project')" "1"
is "and ran from \$HOME" "$(paste -d' ' "$T/calls" "$T/cwds" | grep -F -- '--scope project' | awk '{print $NF}')" "$T/home"
: > "$T/calls"
run "$MKTS" --absent warp@claude-code-warp
is "a second run issues no call" "$(calls | wc -l | tr -d ' ')" "0"
is "and prints nothing" "$OUT" ""

echo "---- home copy goes, a copy at another path stays and keeps the marketplace ----"
world "\"warp@claude-code-warp\":[{\"scope\":\"user\"},$HOME_PROJ,{\"scope\":\"project\",\"projectPath\":\"/some/other/repo\"}]" '{"claude-code-warp":{}}'
run "$MKTS" --absent warp@claude-code-warp
is "the other-path copy is the only one left" \
   "$(jq -c '.plugins["warp@claude-code-warp"] | map(.projectPath // .scope)' "$T/home/.claude/plugins/installed_plugins.json")" '["/some/other/repo"]'
is "the marketplace stays" "$(known)" '["claude-code-warp"]'
: > "$T/calls"
run "$MKTS" --absent warp@claude-code-warp
is "and a second run issues no call" "$(calls | wc -l | tr -d ' ')" "0"

echo "---- a failed project-scope uninstall is one warning, exit 0, marketplace stays ----"
world "\"warp@claude-code-warp\":[{\"scope\":\"user\"},$HOME_PROJ]" '{"claude-code-warp":{}}'
STUB_FAIL="--scope project" run "$MKTS" --absent warp@claude-code-warp
is "exit status 0" "$RC" "0"
printf '%s' "$OUT" | grep -q "could not uninstall 'warp@claude-code-warp' (project scope)" && ok "named in one line" || bad "no warning -- $OUT"
is "the user-scope copy still went" "$(jq -c '.plugins["warp@claude-code-warp"] | map(.scope)' "$T/home/.claude/plugins/installed_plugins.json")" '["project"]'
is "marketplace left in place" "$(known)" '["claude-code-warp"]'

echo "---- a marketplace known but no longer declared in user settings still goes ----"
# Seen on the personal Mac, 2026-11-30: the first switch's `marketplace remove --scope
# user` answered ok, the entry stayed in known_marketplaces.json, and every
# later switch warned "not declared in user settings" (failureCode
# not_configured) without removing anything.
world '' '{"claude-plugins-official":{},"claude-code-warp":{}}'
STUB_NOT_DECLARED=1 run "$MKTS" --absent warp@claude-code-warp
is "exit status 0" "$RC" "0"
is "the marketplace is removed" "$(known)" '["claude-plugins-official"]'
printf '%s' "$OUT" | grep -q "could not remove marketplace" && bad "warned although the retry removed it -- $OUT" || ok "and no warning"
is "the retry names no scope" "$(calls | grep -c '^plugin marketplace remove claude-code-warp --json$')" "1"
: > "$T/calls"
STUB_NOT_DECLARED=1 run "$MKTS" --absent warp@claude-code-warp
is "and a second run issues no call" "$(calls | wc -l | tr -d ' ')" "0"

echo "---- macOS /bin/bash 3.2 under set -u: empty arrays do not abort ----"
if [ -x /bin/bash ]; then
  world "\"warp@claude-code-warp\":$USER_ENTRY" '{"claude-plugins-official":{}}'
  BASH_BIN=/bin/bash run "$MKTS" clangd-lsp@claude-plugins-official
  is "no --absent list at all: exit 0" "$RC" "0"
  printf '%s' "$OUT" | grep -q 'unbound variable' && bad "unbound variable with no --absent list -- $OUT" || ok "and no unbound variable"
  is "the declared plugin was installed" "$(calls | grep -c '^plugin install clangd-lsp@claude-plugins-official')" "1"

  world '' '{"claude-plugins-official":{}}'
  BASH_BIN=/bin/bash run "$MKTS" clangd-lsp@claude-plugins-official --absent
  is "an empty --absent list: exit 0" "$RC" "0"
  printf '%s' "$OUT" | grep -q 'unbound variable' && bad "unbound variable with an empty --absent list -- $OUT" || ok "and no unbound variable"
  is "the declared plugin was installed" "$(calls | grep -c '^plugin install clangd-lsp@claude-plugins-official')" "1"

  world "\"warp@claude-code-warp\":$USER_ENTRY" '{"claude-code-warp":{}}'
  BASH_BIN=/bin/bash run "$MKTS" --absent warp@claude-code-warp
  is "only --absent ids (no declared plugin): exit 0" "$RC" "0"
  printf '%s' "$OUT" | grep -q 'unbound variable' && bad "unbound variable with no declared plugin -- $OUT" || ok "and no unbound variable"
  is "the plugin and its marketplace went" "$(installed)$(known)" '[][]'
else
  printf '  SKIP  no /bin/bash on this host\n'
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
