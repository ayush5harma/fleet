#!/usr/bin/env bash
# model-brain: pick each agentic CLI's session "brain" -- the best model the
# owner ranked in model-brain.json that is AVAILABLE on this host and account
# -- and hand every consumer the same answer, so no model id is declared twice.
# Deployed as ~/.local/bin/model-brain (hosts/common/home/scripts.nix).
#
#   model-brain [--refresh] resolve [claude|codex|agy]...  JSON, all by default
#   model-brain [--refresh] show                           one line per provider
#   model-brain get <provider> <key>     brain | effort | fallback | tier.<role>
#                                        | tier.<role>.effort
#   model-brain claude-settings          the settings.json overlay claude.nix merges
#   model-brain codex-toml <base.toml>   the base with its @model-brain:...@ filled in
#   model-brain codex-agent <agent.toml> <role>
#                                        a codex agent file with the role's tier model
#   model-brain claude-bound             the most seconds a Claude resolve can take
#
# NO MODEL ID IS DECLARED FOR CODEX OR AGY (2026-11-30). Their entries in
# model-brain.json are selectors, {"role": "think"}, and the ids come from
# `fleet rank show --tool <cli>`, which ranks the inventory of what the CLI
# offers now; Claude entries are family aliases. A literal {"model": ...} in
# the file is a pin: it is used as written and is what remains when `fleet`
# cannot answer. With neither, the provider has no brain and every consumer
# keeps the model it already has.
#
# NO SIDE EFFECTS BEYOND ITS OWN CACHE. Codex and agy are read statically, from
# files they already wrote; nothing here runs codex or agy, because both can
# start an OAuth flow or open a browser. Claude is the one live check, a
# one-turn probe under --safe-mode (no hooks, plugins or CLAUDE.md),
# --no-session-persistence (no transcript, so no SessionEnd archive) and
# --strict-mcp-config with an EMPTY config (no MCP server, no OAuth).
#
# WHY THE PROBE READS modelUsage AND NOT THE EXIT STATUS. Measured 2026-09-26
# on Claude Code 2.1.283: `--model claude-nonexistent-9` exits 0 with
# is_error false and result "OK" -- it silently answered on the settings
# floor's fallbackModel, and only modelUsage (keyed "claude-opus-5") and a
# stderr line "[claude-code:unrecognized_model]" said so. A candidate is
# available only when modelUsage names exactly the id asked for.
#
# AN ANSWER NOBODY COULD CHECK IS NOT A "NO". When no candidate answers in a
# config dir (offline, signed out, a timeout) that identity says nothing and
# the next is tried; when none answers anywhere, the first candidate the owner
# did not mark retired is kept and the evidence says "not verified". That
# answer is cached for an hour, not a day, so one offline switch does not pin
# a stale choice. Codex and agy fall back the same way when their catalog or
# log cannot be read.
#
# THE CACHE (~/.cache/system-config/model-brain/<provider>.json, 24 h) is keyed
# on the provider's own section of model-brain.json and, for codex and agy, on
# the mtime of the catalog or log they were read from: editing the ranking or a
# new catalog re-resolves at once, while the Claude probe costs one run a day.
# For claude the key also holds the identities in the order they are probed:
# an answer probed from a personal session (CLAUDE_CONFIG_DIR set) is not the
# one activation, which probes ~/.claude first, may reuse (review round 2, L4).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")")" && pwd)"
_LIBDIR="$SCRIPT_DIR/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/proc.sh
. "$_LIBDIR/proc.sh"
# shellcheck source=lib/claude-bin.sh
. "$_LIBDIR/claude-bin.sh"
# Absent only in a checkout older than this script, reached through the
# SC_SYSTEM_REPO fallback above (test/agent-arm/deployed-layout.sh).
# shellcheck source=lib/checkout-layout.sh
[ ! -r "$_LIBDIR/checkout-layout.sh" ] || . "$_LIBDIR/checkout-layout.sh"
unset _LIBDIR

RANKING="${MODEL_BRAIN_FILE:-$SCRIPT_DIR/../model-brain.json}"
# Else fleet's file: the checkout's, or for a flake of your own (and for the
# copy in ~/.local/bin) the one in the fleet tree it was installed from.
if [ ! -r "$RANKING" ]; then
  if command -v sc_fleet_file >/dev/null 2>&1; then
    RANKING="$(sc_fleet_file model-brain.json "${SC_SYSTEM_REPO:-}")"
  elif [ -n "${SC_SYSTEM_REPO:-}" ]; then
    RANKING="$SC_SYSTEM_REPO/model-brain.json"
  fi
fi
CACHE_DIR="${MODEL_BRAIN_CACHE_DIR:-$HOME/.cache/system-config/model-brain}"
TTL="${MODEL_BRAIN_TTL:-86400}"
UNVERIFIED_TTL="${MODEL_BRAIN_UNVERIFIED_TTL:-3600}"
PROBE_TIMEOUT="${MODEL_BRAIN_PROBE_TIMEOUT:-60}"
CODEX_CATALOG="${MODEL_BRAIN_CODEX_CATALOG:-${CODEX_HOME:-$HOME/.codex}/models_cache.json}"
AGY_LOG_DIR="${MODEL_BRAIN_AGY_LOG_DIR:-$HOME/.gemini/antigravity-cli/log}"
AGY_SETTINGS_FILE="${MODEL_BRAIN_AGY_SETTINGS:-$HOME/.gemini/antigravity-cli/settings.json}"
REFRESH=0

die() { printf 'model-brain: %s\n' "$1" >&2; exit "${2:-1}"; }
now() { printf '%s\n' "${MODEL_BRAIN_NOW:-$(date +%s)}"; }
# ~ for $HOME in evidence strings; a variable, because a literal ~ in a
# replacement is tilde-expanded by some bash versions and not others.
TILDE='~'
tildify() { printf '%s' "${1/#$HOME/$TILDE}"; }
mtime() { /usr/bin/stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null || echo 0; }

command -v jq >/dev/null 2>&1 || die "jq is not on PATH"
jq -e . "$RANKING" >/dev/null 2>&1 || die "cannot read the ranking $RANKING"

# The provider's block, with every {"role": R} selector already replaced by
# what `fleet rank` lists (prime does that, once, in the main shell: section
# is called from command substitutions, where a memo would be lost).
_SEC_codex=""; _SEC_agy=""
section() {
  local have="" var="_SEC_$1"
  case "$1" in codex|agy) have="${!var:-}" ;; esac
  if [ -n "$have" ]; then printf '%s\n' "$have"; else jq -c --arg p "$1" '.[$p]' "$RANKING"; fi
}

# find_fleet: the command that runs `fleet`, or fail. The deployed name first,
# then the script beside this one, then PATH.
find_fleet() {
  local f
  if [ -n "${MODEL_BRAIN_FLEET:-}" ]; then printf '%s\n' "$MODEL_BRAIN_FLEET"; return 0; fi
  for f in "$SCRIPT_DIR/fleet" "$SCRIPT_DIR/fleet.py"; do
    [ -x "$f" ] && { printf '%s\n' "$f"; return 0; }
  done
  f=$(command -v fleet 2>/dev/null) && [ -n "$f" ] && { printf '%s\n' "$f"; return 0; }
  return 1
}

# fleet_rank <tool>: `fleet rank show --json --tool <tool>`, or fail. Bounded,
# stderr dropped inside the bound so only the JSON reaches the capture file.
fleet_rank() {
  local fleet out rc
  fleet=$(find_fleet) || return 1
  out=$(mktemp "${TMPDIR:-/tmp}/model-brain-rank.XXXXXX") || return 1
  bounded_capture "${MODEL_BRAIN_FLEET_TIMEOUT:-20}" 0.2 "$out" /bin/sh -c 'exec "$@" 2>/dev/null' sh \
    "$fleet" rank show --json --tool "$1"
  rc=$?
  if [ "$rc" -eq 0 ] && jq -e '.roles | type == "object"' "$out" >/dev/null 2>&1; then
    cat "$out"; rm -f "$out"; return 0
  fi
  rm -f "$out"; return 1
}

# prime <provider>: expand the provider's selectors. A brain selector becomes
# the role's eligible candidates, ranked ones first, as plain {model, effort}
# entries; a tier selector becomes the role's first such candidate, or the tier
# is dropped when the role has none. A selector's own `effort` picks that
# effort's id where the CLI lists one per effort (agy). Ids are held to the
# characters real ids use, because they land in TOML, JSON and sed.
prime() {
  case "$1" in codex|agy) ;; *) return 0 ;; esac
  local have="" raw rank="" exp var="_SEC_$1"
  have="${!var:-}"
  [ -z "$have" ] || return 0
  raw=$(jq -c --arg p "$1" '.[$p]' "$RANKING")
  if jq -e '[.brain[]?, .tiers[]?] | any(type == "object" and has("role"))' <<< "$raw" >/dev/null 2>&1; then
    rank=$(fleet_rank "$1") || rank='{"roles":{}}'
    exp=$(jq -c --argjson r "$rank" '
      def idok: type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._() -]{0,79}$");
      def cands($role): [($r.roles[$role].candidates // [])[] | select(.model | idok)];
      def idat($c; $e): if $e != null and (($c.ids // {})[$e] | type) == "string" then $c.ids[$e] else $c.model end;
      def first_of($role): cands($role) as $c
        | ([$c[] | select(.eligible and .ranked)][0]) // ([$c[] | select(.eligible)][0]) // $c[0];
      def brain_of($sel):
        if ($sel | type) == "object" and ($sel | has("role")) then
          cands($sel.role) as $c
          | ([$c[] | select(.eligible)]) as $ok
          | (if ($ok | length) > 0 then $ok else $c end)
          | sort_by(.ranked | not)
          | map({model: idat(.; $sel.effort), effort: ($sel.effort // .effort)})
        else [$sel] end;
      def tier_of($sel):
        if ($sel | type) == "object" and ($sel | has("role")) then
          first_of($sel.role) as $c
          | if $c == null then empty else {model: idat($c; $sel.effort), effort: ($sel.effort // $c.effort)} end
        else $sel end;
      .brain = ([(.brain // [])[] | brain_of(.)[]] | reduce .[] as $e ([]; if any(.[]; .model == $e.model) then . else . + [$e] end))
      | .tiers = ((.tiers // {}) | map_values(tier_of(.)))' <<< "$raw") \
      || exp=$(jq -c '.brain |= map(select(has("model"))) | .tiers |= with_entries(select(.value | has("model")))' <<< "$raw") || exp="$raw"
  else
    exp="$raw"
  fi
  printf -v "$var" '%s' "$exp"
}

# Every id this script emits lands in TOML, JSON and a sed replacement, so it
# is held to the characters real ids use (letters, digits, . _ - space and the
# parentheses of an agy label). Anything else is a ranking-file error.
valid_id() { printf '%s' "$1" | LC_ALL=C grep -Eq '^[A-Za-z0-9][A-Za-z0-9._() -]{0,79}$'; }
jq -r '[(.claude, .codex, .agy) | objects | (.brain[]?.model, .tiers[]?.model, .retired[]?) | select(. != null)] | .[]' "$RANKING" |
  while IFS= read -r id; do valid_id "$id" || die "unsafe model id in $RANKING: $id"; done || exit 1

# ── cache ────────────────────────────────────────────────────────────────────
cache_key() { # <provider> <source stamp>
  printf '%s|%s' "$(section "$1")" "$2" | shasum -a 256 | cut -c1-16
}
cache_read() { # <provider> <key>: prints the cached result when fresh
  local f="$CACHE_DIR/$1.json" at ttl
  [ "$REFRESH" -eq 0 ] && [ -r "$f" ] || return 1
  jq -e --arg k "$2" '.key == $k' "$f" >/dev/null 2>&1 || return 1
  at=$(jq -r '.at' "$f"); ttl=$(jq -r '.ttl' "$f")
  [ $(( $(now) - at )) -lt "$ttl" ] || return 1
  jq -c '.result' "$f"
}
cache_write() { # <provider> <key> <ttl> <result json>
  mkdir -p "$CACHE_DIR" 2>/dev/null || return 0
  local tmp; tmp=$(mktemp "$CACHE_DIR/.$1.XXXXXX") || return 0
  if jq -n --arg k "$2" --argjson at "$(now)" --argjson ttl "$3" --argjson r "$4" \
       '{key:$k, at:$at, ttl:$ttl, result:$r}' > "$tmp"; then
    mv "$tmp" "$CACHE_DIR/$1.json"
  else
    rm -f "$tmp"
  fi
}

# pick <provider> <statuses json> <tier statuses json> <evidence>: the common
# tail of every resolver. Takes [{model, effort, status}] in ranking order,
# status one of available, unavailable, retired or unknown. The brain is the
# first candidate that is available OR unknown -- an unchecked candidate keeps
# its rank, because for agy "unknown" only means the log has not spoken yet --
# and the fallback is every eligible one after it. When every candidate was
# CHECKED and found unavailable or retired, the brain is null (PR review): a
# consumer then keeps the model it already has rather than being handed one
# this very check just refused -- codex-toml fails, agy's merge skips `model`,
# claude-settings merges nothing.
pick() {
  local ts="${3:-}"
  [ -n "$ts" ] || ts='{}'
  jq -nc --arg p "$1" --argjson c "$2" --argjson tiers "$(section "$1" | jq -c '.tiers // {}')" \
     --argjson tierStatus "$ts" --arg evidence "$4" '
    ($c | map(select(.status == "available" or .status == "unknown"))) as $pool
    | {
        provider: $p,
        brain: ($pool[0].model // null),
        effort: ($pool[0].effort // null),
        fallback: [$pool[1:][].model],
        verified: ([$c[] | select(.status == "available")] | length > 0),
        evidence: $evidence,
        candidates: $c,
        tiers: ($tiers | with_entries(.value += {status: ($tierStatus[.key] // "alias")}))
      }'
}

# unchecked <provider>: every candidate as `unknown` (or `retired` when the
# ranking says so) -- the input to pick when nothing could be checked.
unchecked() {
  section "$1" | jq -c '(.retired // []) as $r
    | [.brain[] | . as $c | {model: $c.model, effort: ($c.effort // null),
                             status: (if ($r | index($c.model)) then "retired" else "unknown" end)}]'
}

# ── claude: a probe per candidate ────────────────────────────────────────────
# probe_claude <config dir> <model>: prints available:<id the answer named> |
# unavailable | unknown | silent. silent = no answer at all, so this identity
# cannot tell. A family ALIAS (opus, not claude-opus-5-5) is available when
# modelUsage names a claude-<alias>-... id, and that id is what the brain
# becomes: the alias would follow every newer model, but the delegation guard
# tells the brain from a `claude-task -m opus` delegate by the full id. An answer
# on ANOTHER model is unavailable only with the CLI's own
# "[claude-code:unrecognized_model]" on stderr (measured 2.1.283): fallbackModel
# also covers an overloaded model, and an overloaded brain is still the brain,
# so without the marker the answer is unknown and the candidate keeps its rank.
probe_claude() {
  local dir="$1" model="$2" claude_bin out mcp rc
  claude_bin="${MODEL_BRAIN_CLAUDE_BIN:-$(sc_claude_bin)}"
  out=$(mktemp "${TMPDIR:-/tmp}/model-brain-probe.XXXXXX") || { echo silent; return; }
  mcp="$out.mcp.json"
  printf '{"mcpServers":{}}\n' > "$mcp"
  # The default identity is reached by UNSETTING the variable: set to
  # ~/.claude, even exactly, Claude Code picks a hash-suffixed Keychain item
  # and reports logged out.
  local identity=(-u CLAUDE_CONFIG_DIR)
  [ "$dir" = "$HOME/.claude" ] || identity=(CLAUDE_CONFIG_DIR="$dir")
  # run_bounded sends the child's own stdout to /dev/null, so the shell it
  # starts does the capture; the whole process group goes at the bound.
  run_bounded "$PROBE_TIMEOUT" /bin/sh -c 'out="$1"; shift; exec "$@" >"$out" 2>"$out.err" </dev/null' \
    sh "$out" env "${identity[@]}" "$claude_bin" -p --safe-mode --no-session-persistence \
    --strict-mcp-config --mcp-config "$mcp" --output-format json --model "$model" "Reply with OK"
  rc=$?
  if [ "$rc" -eq 0 ] && jq -e 'type == "object" and (.is_error | not) and (.modelUsage | type == "object")' "$out" >/dev/null 2>&1; then
    local named
    named=$(jq -r --arg m "$model" '.modelUsage | keys
              | map(select(. == $m or startswith($m + "[") or startswith("claude-" + $m + "-") or startswith("claude-" + $m + "[")))
              | first // empty | sub("\\[.*$"; "")' "$out" 2>/dev/null)
    # The CLI's own marker comes first: an unknown alias is answered on the
    # settings fallbackModel, which may itself be an Opus, and a family prefix
    # would then take that answer for the alias's.
    if grep -q 'unrecognized_model' "$out.err" 2>/dev/null; then
      echo unavailable
    elif [ -n "$named" ]; then
      echo "available:$named"
    else
      echo unknown
    fi
  else
    echo silent
  fi
  rm -f "$out" "$out.err" "$mcp"
}

# claude_dirs: the config dirs to probe, one per line (a HOME with a space
# survives). Both identities share one settings.json, so the first identity
# that answers decides for both; the other's own limits are what
# fallbackModel is for.
claude_dirs() {
  printf '%s\n' "${MODEL_BRAIN_CLAUDE_CONFIG_DIRS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}
$HOME/.claude-personal}"
}

# claude_probe_worst: the longest the probe loop in resolve_claude can take, in
# seconds -- a silent first probe in every identity but the last, then every
# candidate of the last answering just inside PROBE_TIMEOUT. 240 s for two
# identities and three candidates at 60 s.
claude_probe_worst() {
  local d n
  d=$(claude_dirs | grep -c .)
  n=$(section claude | jq '.brain | length')
  echo $(( (d - 1 + n) * PROBE_TIMEOUT ))
}

# claude_probe_lock: take the probe lock, or wait for the run that holds it
# and succeed only if that run left an answer under <key> -- printed. Returns
# 0 = answered from the cache, 1 = this run probes (the lock held in
# PROBE_LOCK_HELD when it could be taken). One probe at a time because the
# switch's warm-up and activation's claudeSettingsBase both land here on the
# first switch of a day: a fast switch reached activation while the warm-up
# was still probing, and both paid the 7-21 s (review round 2, L4).
PROBE_LOCK_HELD=0
claude_probe_lock() {
  local key="$1" lock="$CACHE_DIR/claude.probe.lock" waited=0 bound cached
  mkdir -p "$CACHE_DIR" 2>/dev/null
  single_flight_lock "$lock"
  case $? in
    0) PROBE_LOCK_HELD=1; return 1 ;;
    2) return 1 ;;   # cannot lock at all (an unwritable cache): probe anyway
  esac
  bound=$(( $(claude_probe_worst) * 5 ))
  while [ -n "${SFL_PID:-}" ] && _sfl_pid_alive "$SFL_PID" && [ "$waited" -lt "$bound" ]; do
    sleep 0.2; waited=$((waited + 1))
  done
  cached=$(cache_read claude "$key") && { printf '%s\n' "$cached"; return 0; }
  single_flight_lock "$lock" && PROBE_LOCK_HELD=1
  return 1
}

resolve_claude() {
  local key cached dirs dir statuses model effort retired st resolved verdict_dir="" n i gave_up
  dirs=$(claude_dirs)
  key=$(cache_key claude "$dirs")
  cached=$(cache_read claude "$key") && { printf '%s\n' "$cached"; return; }
  claude_probe_lock "$key" && return
  n=$(section claude | jq '.brain | length')
  statuses=""
  while IFS= read -r dir; do
    [ -n "$dir" ] && [ -d "$dir" ] || continue
    statuses="["; i=0; gave_up=0
    while [ "$i" -lt "$n" ]; do
      model=$(section claude | jq -r ".brain[$i].model")
      effort=$(section claude | jq -c ".brain[$i].effort // null")
      retired=$(section claude | jq -r --arg m "$model" '(.retired // []) | index($m) != null')
      if [ "$retired" = true ]; then st=retired
      elif [ "$gave_up" = 1 ]; then st=unknown
      else st=$(probe_claude "$dir" "$model"); fi
      resolved="$model"
      case "$st" in available:*) resolved="${st#available:}"; st=available ;; esac
      # A silent FIRST probe means this identity answers nothing: try the next
      # one. A silent later probe (a timeout, a family limit) keeps what the
      # earlier probes proved and marks the rest unknown without more waiting.
      if [ "$st" = silent ]; then
        [ "$i" -eq 0 ] && { statuses=""; break; }
        st=unknown; gave_up=1
      fi
      [ "$i" -gt 0 ] && statuses="$statuses,"
      statuses="$statuses$(jq -cn --arg m "$model" --arg r "$resolved" --argjson e "$effort" --arg s "$st" \
        '{model:$r, effort:$e, status:$s} + (if $r != $m then {alias:$m} else {} end)')"
      i=$((i + 1))
    done
    if [ -n "$statuses" ]; then statuses="$statuses]"; verdict_dir="$dir"; break; fi
  done <<< "$dirs"
  local result ttl="$TTL"
  if [ -n "$verdict_dir" ]; then
    result=$(pick claude "$statuses" '{}' "probe under $(tildify "$verdict_dir"): modelUsage must name the id")
  else
    statuses=$(unchecked claude)
    result=$(pick claude "$statuses" '{}' "no config dir answered a probe (offline or signed out?); first ranked candidate kept")
    ttl="$UNVERIFIED_TTL"
  fi
  # A probe run that confirmed nothing is also short-lived.
  [ "$(jq -r '.verified' <<< "$result")" = true ] || ttl="$UNVERIFIED_TTL"
  cache_write claude "$key" "$ttl" "$result"
  [ "$PROBE_LOCK_HELD" -eq 0 ] || { single_flight_release "$CACHE_DIR/claude.probe.lock"; PROBE_LOCK_HELD=0; }
  printf '%s\n' "$result"
}

# ── codex: the on-disk catalog ───────────────────────────────────────────────
# Available = listed (visibility "list"), not past upgrade.retirement_at. An
# effort the model does not support falls back to its default_reasoning_level.
resolve_codex() {
  local key cached result statuses tierStatus ttl="$TTL"
  prime codex
  key=$(cache_key codex "$(mtime "$CODEX_CATALOG")")
  cached=$(cache_read codex "$key") && { printf '%s\n' "$cached"; return; }
  # `statuses=$(...)` inside the test: a catalog entry the filter cannot read
  # (a null slug, an offset timestamp) must fall back like a missing catalog,
  # not fail the whole codex config (PR review).
  if jq -e '.models | type == "array"' "$CODEX_CATALOG" >/dev/null 2>&1 \
     && statuses=$(jq -c --argjson s "$(section codex)" --argjson now "$(now)" '
      def epoch: try (sub("\\.[0-9]+"; "") | sub("(\\+00:?00)$"; "Z") | fromdateiso8601) catch null;
      (.models | map(select(.slug | type == "string")) | map({key: .slug, value: .}) | from_entries) as $cat
      | [$s.brain[] | . as $c | $cat[$c.model] as $m
         | {model: $c.model,
            effort: (if $m and $c.effort and (($m.supported_reasoning_levels // []) | map(.effort) | index($c.effort))
                     then $c.effort else ($m.default_reasoning_level // $c.effort // null) end),
            status: (if (($s.retired // []) | index($c.model)) then "retired"
                     elif $m == null or $m.visibility != "list" then "unavailable"
                     elif (($m.upgrade.retirement_at // null) | if type == "string" then epoch else null end) as $r
                          | $r != null and $r <= $now then "retired"
                     else "available" end)}]' "$CODEX_CATALOG" 2>/dev/null); then
    tierStatus=$(jq -c --argjson s "$(section codex)" '
      (.models | map(select(.slug | type == "string")) | map({key: .slug, value: .visibility}) | from_entries) as $cat
      | $s.tiers | map_values(if $cat[.model] == "list" then "available" else "not in catalog" end)' "$CODEX_CATALOG" 2>/dev/null) || tierStatus='{}'
    result=$(pick codex "$statuses" "$tierStatus" "catalog $(tildify "$CODEX_CATALOG") fetched $(jq -r '.fetched_at // "?"' "$CODEX_CATALOG")")
  else
    statuses=$(unchecked codex)
    result=$(pick codex "$statuses" '{}' "no readable catalog at $(tildify "$CODEX_CATALOG"); first ranked candidate kept")
    ttl="$UNVERIFIED_TTL"
  fi
  cache_write codex "$key" "$ttl" "$result"
  printf '%s\n' "$result"
}

# ── agy: the CLI's own remap log ─────────────────────────────────────────────
# agy 1.2.11 keeps no local catalog (it calls fetchAvailableModels after
# login), but model_resolver.go logs every remap:
#   model alias "gemini-3.1-pro-high" resolved to "Gemini 3.8 Flash (High)"
# The latest line per alias wins. A remap to a DIFFERENT base model (slug or
# label normalised, effort suffix dropped) means that alias is not served on
# this account; a remap to the same base is only alias or effort resolution
# and confirms the candidate. With no line for a candidate it stays eligible:
# once it is written and agy runs, the log answers, and the next resolve moves
# on if the answer was a remap -- the choice corrects itself within a day.
#
# A value agy takes WITHOUT an alias line (a display label it matches
# directly, say) would stay "unknown" for ever on that signal alone, so the
# model agy actually ran is read too: the last
#   Propagating selected model override to backend: label="Gemini 3.8 Flash (High)"
# of a log written after settings.json was, paired with the `model` that file
# names now. Same base: confirmed; another base: that value is a remap.
resolve_agy() {
  local key cached result statuses stamp remaps ttl="$TTL" configured ran
  prime agy
  stamp=$(ls -1 "$AGY_LOG_DIR" 2>/dev/null | tail -1)
  key=$(cache_key agy "$stamp:$(mtime "$AGY_LOG_DIR/$stamp"):$(mtime "$AGY_SETTINGS_FILE")")
  cached=$(cache_read agy "$key") && { printf '%s\n' "$cached"; return; }
  if [ -n "$stamp" ]; then
    # Filenames carry the start time (cli-YYYYMMDD_HHMMSS.log), so name order
    # is time order and a later line overwrites an earlier one.
    remaps=$(ls -1 "$AGY_LOG_DIR"/cli-*.log 2>/dev/null | sort | while IFS= read -r f; do
               LC_ALL=C grep -a -o -E 'model alias "[^"]+" resolved to "[^"]+"' "$f" 2>/dev/null
             done | sed -E 's/^model alias "([^"]+)" resolved to "([^"]+)"$/\1\t\2/' |
             jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: .[1]}) | from_entries')
    configured=$(jq -r '.model // empty' "$AGY_SETTINGS_FILE" 2>/dev/null) || configured=""
    ran=""
    if [ -n "$configured" ] && [ "$(mtime "$AGY_LOG_DIR/$stamp")" -ge "$(mtime "$AGY_SETTINGS_FILE")" ]; then
      ran=$(LC_ALL=C grep -a -o -E 'override to backend: label="[^"]+"' "$AGY_LOG_DIR/$stamp" 2>/dev/null |
              tail -1 | sed -E 's/^.*label="([^"]+)"$/\1/')
    fi
    if [ -n "$ran" ]; then
      remaps=$(jq -c --arg k "$configured" --arg v "$ran" '(. // {}) | if has($k) then . else .[$k] = $v end' <<< "${remaps:-null}")
    fi
    statuses=$(jq -cn --argjson s "$(section agy)" --argjson r "${remaps:-null}" '
      ($r // {}) as $r
      | def base: ascii_downcase | gsub("[()]"; "") | gsub("[ _]+"; "-")
                | sub("-(extra-low|minimal|low|medium|high|xhigh)$"; "");
      [$s.brain[] | . as $c
       | {model: $c.model, effort: ($c.effort // null),
          status: (if (($s.retired // []) | index($c.model)) then "retired"
                   elif $r[$c.model] == null then "unknown"
                   elif ($r[$c.model] | base) == ($c.model | base) then "available"
                   else "unavailable" end),
          resolved_to: $r[$c.model]}]')
    result=$(pick agy "$statuses" '{}' "cli log $(tildify "$AGY_LOG_DIR") (remaps only; agy keeps no local catalog)")
  else
    statuses=$(unchecked agy)
    result=$(pick agy "$statuses" '{}' "no agy log at $(tildify "$AGY_LOG_DIR"); first ranked candidate kept")
    ttl="$UNVERIFIED_TTL"
  fi
  cache_write agy "$key" "$ttl" "$result"
  printf '%s\n' "$result"
}

resolve_one() {
  case "$1" in
    claude) resolve_claude ;;
    codex) resolve_codex ;;
    agy) resolve_agy ;;
    *) die "unknown provider: $1 (claude, codex or agy)" 2 ;;
  esac
}

# ── commands ─────────────────────────────────────────────────────────────────
cmd_resolve() {
  local p out="{}" r
  [ "$#" -gt 0 ] || set -- claude codex agy
  for p in "$@"; do
    r=$(resolve_one "$p") || exit 1
    out=$(jq -c --arg p "$p" --argjson r "$r" '.[$p] = $r' <<< "$out")
  done
  jq . <<< "$out"
}

cmd_get() {
  [ "$#" -eq 2 ] || die "usage: model-brain get <provider> <brain|effort|fallback|tier.<role>[.effort]>" 2
  local r role
  case "$2" in
    # Tiers are declarations, not choices: read them straight from the ranking
    # so an agent-arm call never waits on a brain probe it does not need.
    tier.*)
      prime "$1"
      role="${2#tier.}"
      case "$role" in
        *.effort) section "$1" | jq -r --arg t "${role%.effort}" '.tiers[$t].effort // empty' ;;
        *) section "$1" | jq -r --arg t "$role" '.tiers[$t].model // empty' ;;
      esac
      return ;;
  esac
  r=$(resolve_one "$1") || exit 1
  case "$2" in
    brain) jq -r '.brain // empty' <<< "$r" ;;
    effort) jq -r '.effort // empty' <<< "$r" ;;
    fallback) jq -r '.fallback[]' <<< "$r" ;;
    *) die "unknown key: $2" 2 ;;
  esac
}

cmd_show() {
  local p r
  for p in claude codex agy; do
    r=$(resolve_one "$p") || continue
    jq -r '"\(.provider)\tbrain=\(.brain) effort=\(.effort // "-") fallback=\(.fallback | join(",") | if . == "" then "-" else . end)"
           + "\n\ttiers when unrouted: " + ([.tiers | to_entries[] | "\(.key)=\(.value.model)"] | join(" "))
           + "\n\tverified=\(.verified): \(.evidence)"
           + "\n\tskipped: " + ([.candidates[] | select(.status == "retired" or .status == "unavailable") | "\(.model) (\(.status)\(if .resolved_to then " -> " + .resolved_to else "" end))"] | join(", ") | if . == "" then "none" else . end)' <<< "$r"
  done
  printf 'trivial\tfm-task %s first, then the provider trivial tier on any non-zero exit\n' \
    "$(jq -r '.apple.trivial.tasks | join("|")' "$RANKING")"
  # The brain is the owner's order and what a session starts on; it is not what
  # a routed run takes (2026-12-27: brain=opus, `fleet route` picked fable).
  printf 'routed\tbrain is the session default. A routed run takes its model from `fleet route --role R --delegated` (agent-arm --list shows it)\n'
}

# The keys of ~/.claude/settings.json this script owns: the brain, the next
# available candidates as fallbackModel, and the default subagent model.
cmd_claude_settings() {
  resolve_claude | jq -c 'if .brain == null then {env: {CLAUDE_CODE_SUBAGENT_MODEL: .tiers.subagent.model}}
                          else {model: .brain, fallbackModel: .fallback, env: {CLAUDE_CODE_SUBAGENT_MODEL: .tiers.subagent.model}} end'
}

# codex-config.base.toml names its model keys as @model-brain:<key>@ so the
# floor stays one readable file; this fills them from the resolved answer.
cmd_codex_toml() {
  [ "$#" -eq 1 ] && [ -r "$1" ] || die "usage: model-brain codex-toml <codex-config.base.toml>" 2
  local r brain effort sub subeffort v
  local script=()
  r=$(resolve_codex) || exit 1
  brain=$(jq -r '.brain // empty' <<< "$r"); effort=$(jq -r '.effort // "medium"' <<< "$r")
  sub=$(jq -r '.tiers.subagent.model // empty' <<< "$r"); subeffort=$(jq -r '.tiers.subagent.effort // "medium"' <<< "$r")
  # No ranked candidate in codex's own catalog: write the floor WITHOUT the
  # two lead-model keys, so codex picks its own default model. Refusing here
  # used to cost the whole file -- sandbox posture, [analytics], every MCP
  # server -- for want of one key: on 2026-10-26 the account's catalog listed
  # only gpt-6-luna, gpt-5.6-terra and gpt-5.6-luna, none of the three ranked
  # then, and the personal Mac was left with no ~/.codex/config.toml at all. The
  # subagent tier is held to the same rule since 2026-11-30: with no pin and
  # no answer from `fleet` it has no model to name, and codex then uses the
  # session's own for an unnamed subagent.
  if [ -z "$brain" ]; then
    echo "model-brain: no ranked codex model is available; writing config.toml without model keys (codex picks its default) -- run \`fleet inventory collect\`, or pin one in model-brain.json" >&2
    script+=(-e '/@model-brain:brain@/d' -e '/@model-brain:effort@/d')
  else
    for v in "$brain" "$effort"; do valid_id "$v" || die "refusing to write model id: $v"; done
    script+=(-e "s|@model-brain:brain@|$brain|g" -e "s|@model-brain:effort@|$effort|g")
  fi
  if [ -z "$sub" ]; then
    script+=(-e '/@model-brain:subagent@/d' -e '/@model-brain:subagent.effort@/d')
  else
    for v in "$sub" "$subeffort"; do valid_id "$v" || die "refusing to write model id: $v"; done
    script+=(-e "s|@model-brain:subagent@|$sub|g" -e "s|@model-brain:subagent.effort@|$subeffort|g")
  fi
  sed "${script[@]}" "$1"
}

# codex-agent <agent.toml> <role>: a codex agent file (codex-agents/fleet-*.toml)
# with its `model` and `model_reasoning_effort` lines taken from the role's
# tier. A role with no tier leaves the file as it is, so the literal in the
# file is the fallback and never the choice. codex.nix renders these files per
# host at every switch (the codexAgents activation step runs this command, and
# falls back to the repo's own file when it has no answer).
cmd_codex_agent() {
  [ "$#" -eq 2 ] && [ -r "$1" ] || die "usage: model-brain codex-agent <agent.toml> <role>" 2
  prime codex
  local model effort
  local script=()
  model=$(section codex | jq -r --arg t "$2" '.tiers[$t].model // empty')
  effort=$(section codex | jq -r --arg t "$2" '.tiers[$t].effort // empty')
  if [ -z "$model" ]; then cat "$1"; return; fi
  valid_id "$model" || die "refusing to write model id: $model"
  script+=(-e "s|^model = .*|model = \"$model\"|")
  if [ -n "$effort" ]; then
    valid_id "$effort" || die "refusing to write effort: $effort"
    script+=(-e "s|^model_reasoning_effort = .*|model_reasoning_effort = \"$effort\"|")
  fi
  sed "${script[@]}" "$1"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --refresh) REFRESH=1; shift ;;
    -h|--help) sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) break ;;
  esac
done
[ "$#" -gt 0 ] || set -- show
cmd="$1"; shift
case "$cmd" in
  resolve) cmd_resolve "$@" ;;
  get) cmd_get "$@" ;;
  show) cmd_show ;;
  claude-settings) cmd_claude_settings ;;
  codex-toml) cmd_codex_toml "$@" ;;
  codex-agent) cmd_codex_agent "$@" ;;
  # A wait for another run's probe, then a probe of its own, plus 30 s for the
  # jq and cache work around them: what a caller's outer bound must cover.
  claude-bound) echo $(( 2 * $(claude_probe_worst) + 30 )) ;;
  *) die "unknown command: $cmd (resolve, get, show, claude-settings, codex-toml, codex-agent, claude-bound)" 2 ;;
esac
