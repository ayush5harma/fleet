# shellcheck shell=bash
# Shared scaffolding for the archive-backfill suites: a scratch HOME with a
# fake ~/.claude/projects tree, stubbed `claude` and `artifact-url`, and
# destinations that are plain directories rather than a Drive mount.
#
# Nothing here touches the real Drive, the real ledger or the real session
# files. Three things make that hold, and each is load-bearing:
#   - ARCHIVE_DRIVE_DIR / ARCHIVE_ARTIFACTS_DIR are read BEFORE paths.env, so
#     resolve_dests never looks at SC_ARCHIVE_DIR at all;
#   - SC_PATHS_ENV points at an empty file, so sc_load_paths sources nothing;
#   - HOME is the scratch home, which is what moves ~/.claude/projects, the
#     titler directory and the `claude` stub into the sandbox -- sc_seed_path
#     puts "$HOME/.local/bin" on PATH ahead of the system directories, so a
#     stub placed there is the binary the script finds.

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# ab_setup <tmpdir>: build the sandbox. Sets H, PROJ, ARCH, ARTS, STATE.
ab_setup() {
  T="$1"
  H="$T/home"
  PROJ="$H/.claude/projects"
  ARCH="$T/drive/conversations"
  ARTS="$T/drive/artifacts"
  STATE="$H/.local/state/system-config/archive"
  mkdir -p "$PROJ" "$ARCH" "$ARTS" "$STATE" "$H/.local/bin" "$H/.claude"
  : > "$T/paths.env"

  # `claude` stub: llm_title feeds it a seed on stdin under an overriding
  # --system-prompt and keeps the first line. A fixed answer makes every slug
  # in these suites deterministic, which is what lets the layout-equality
  # check compare two runs byte for byte.
  cat > "$H/.local/bin/claude" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
printf 'Fixture Topic Title\n'
STUB
  chmod +x "$H/.local/bin/claude"
}

# ab_run <script> [args...]: run archive-conversation in the sandbox, under
# AB_BASH when it is set. run-all.sh runs every suite twice, the second time
# with AB_BASH=/bin/bash: the archive-backfill launchd agent starts the script
# through `#!/usr/bin/env bash` on launchd's minimal PATH, which is macOS's
# bash 3.2, so a bash 4 feature in the backfill must fail a suite here rather
# than the agent there.
ab_run() {
  local s="$1"; shift
  env -u CLAUDE_CONFIG_DIR -u CLAUDE_CODE_SESSION_ID \
      HOME="$H" \
      SC_PATHS_ENV="$T/paths.env" \
      ARCHIVE_DRIVE_DIR="$ARCH" \
      ARCHIVE_ARTIFACTS_DIR="$ARTS" \
      ARCHIVE_STATE_DIR="$STATE" \
      ARCHIVE_TITLER_DIR="$H/.cache/titler" \
      "${AB_BASH:-bash}" "$s" "$@"
}

# ab_archives <project slug>: how many Markdown archives carry that slug (the
# last two components of the session's cwd, joined by "-").
ab_archives() {
  /usr/bin/find "$ARCH" -maxdepth 1 -name "*__$1__*.md" -type f | wc -l | tr -d ' '
}

# ab_ledgered <session file>: "yes" when the ledger holds the file's CURRENT
# id, size and mtime -- the key the backfill writes and reads back.
ab_ledgered() {
  local id size mtime
  id="$(basename "$1" .jsonl)"
  size="$(/usr/bin/stat -f %z "$1")"; mtime="$(/usr/bin/stat -f %m "$1")"
  if LC_ALL=C grep -qF "$(printf '%s\t%s\t%s\t' "$id" "$size" "$mtime")" "$STATE/ledger.tsv" 2>/dev/null
  then echo yes; else echo no; fi
}

# ab_html <path> <title>: a published page with its own <title>.
ab_html() {
  mkdir -p "$(dirname "$1")"
  printf '<!doctype html><html><head><title>%s</title></head><body><p>x</p></body></html>\n' "$2" > "$1"
}

# ab_session <project dir> <session id> <cwd> [<artifact path>] [<missing path>]
# One fixture transcript: a user turn, an assistant turn, and up to two
# Artifact tool_use records -- one whose file_path exists and one whose does
# not, which is the case the backfill exists to report on.
ab_session() {
  local dir="$1" id="$2" cwd="$3" art="${4:-}" gone="${5:-}" f
  mkdir -p "$PROJ/$dir"
  f="$PROJ/$dir/$id.jsonl"
  {
    printf '{"type":"user","cwd":%s,"sessionId":%s,"message":{"role":"user","content":"Archive this fixture conversation please"}}\n' \
      "$(ab_json "$cwd")" "$(ab_json "$id")"
    printf '{"type":"assistant","cwd":%s,"message":{"role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"Here is the answer."}' \
      "$(ab_json "$cwd")"
    [ -n "$art" ]  && printf ',{"type":"tool_use","name":"Artifact","input":{"file_path":%s,"title":"Fixture Report","description":"a fixture"}}' "$(ab_json "$art")"
    [ -n "$gone" ] && printf ',{"type":"tool_use","name":"Artifact","input":{"file_path":%s,"title":"Vanished Report","description":"its file is gone"}}' "$(ab_json "$gone")"
    printf ']}}\n'
  } > "$f"
  printf '%s\n' "$f"
}

# ab_json <string>: a JSON string literal, so a path with a space or a bracket
# (every real one here lives under "[02] Work") cannot corrupt the fixture.
ab_json() { printf '%s' "$1" | jq -R -s 'rtrimstr("\n")'; }

# ab_age <file> <minutes ago>: push a file's mtime back, so the backfill's
# "younger than LIVE_SECS is still being written" rule can be exercised both
# ways without sleeping.
ab_age() { /usr/bin/touch -t "$(/bin/date -r "$(( $(/bin/date +%s) - $2 * 60 ))" '+%Y%m%d%H%M.%S')" "$1"; }
