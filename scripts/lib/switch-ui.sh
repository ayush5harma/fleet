#!/usr/bin/env bash
# The parts of nix-switch's output that are bookkeeping rather than drawing:
# per-phase timings, the warnings a run collects, the nom build view and the
# one-screen summary at the end. Sourced by scripts/nix-switch.sh (issue #199);
# the colour variables, glyphs and the header/rule drawing stay in that
# script's "Presentation" section, which test/switch-updates/render-contract.sh
# lifts out and runs, so everything here only READS them:
#
#   B D R Y G RD C   colour escapes, empty when not on a terminal / NO_COLOR
#   FANCY            1 on a terminal with colour: box-drawing and symbols
#   OKM FAILM        the "done" / "failed" marks (tick / cross when FANCY, "ok" / "FAILED" otherwise)
#   SUM_DIR          a scratch directory the run owns (set by nix-switch.sh)
#
# State is FILES under $SUM_DIR, not variables, because the renderer is the
# tail of a pipeline and runs in a subshell: nothing it sets reaches the main
# shell, but a line it appends to a file does. Every function is a no-op until
# SUM_DIR is set, so the renderer can be driven alone (the render-contract
# test) without a summary directory.
#
# Phases, in the order the summary prints them: "update inputs", "build",
# "activate", "post-steps". A step registers itself with `banner <name>
# [phase]`; a step that names no phase is a post-step, so a new late step needs
# only its banner line.

# fmt_secs <var> <seconds>: 75 -> "1m15s".
fmt_secs() {
  if [ "$2" -lt 60 ]; then printf -v "$1" '%ds' "$2"; else printf -v "$1" '%dm%02ds' $((${2} / 60)) $((${2} % 60)); fi
}

# phase_record <phase> <seconds> <name>
phase_record() {
  [ -n "${SUM_DIR:-}" ] || return 0
  printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$SUM_DIR/phases"
}

# step_close: record the step opened by the last `banner`, if any.
CUR_NAME="" CUR_PHASE="" CUR_T0=0
step_close() {
  [ -n "$CUR_NAME" ] || return 0
  phase_record "$CUR_PHASE" $((SECONDS - CUR_T0)) "$CUR_NAME"
  CUR_NAME=""
}

# warn_note <text>: keep a warning or error line for the summary. Colour codes
# are stripped (the summary colours it its own way) and the line is trimmed.
warn_note() {
  [ -n "${SUM_DIR:-}" ] || return 0
  printf '%s\n' "$1" | sed -E $'s/\033\\[[0-9;]*[A-Za-z]//g; s/^[[:space:]]+//; s/[[:space:]]+$//' | grep -v '^\(error:\)\{0,1\}$' >>"$SUM_DIR/warnings"
  return 0
}

# ── Which steps may fail ─────────────────────────────────────────────────────
# ONE table (issue #199, review finding F9). A REQUIRED step that fails makes
# the summary red and the exit status non-zero; an OPTIONAL one (it needs the
# network, or the system is already activated without it) is only a warning in
# the summary. Keys are what a step passes to step_failed; a new step adds a
# row here and nothing else.
STEP_POLICY='
inputs      optional   network: an offline switch builds from the committed flake.lock (F8)
daemon      optional   network: determinate-nixd upgrade
tools       optional   network: tools-update
retire      optional   Usage Meter retirement retry
self-sync   optional   Checkout: fast-forward this checkout first (#200); else the local tree is built
repo-sync   optional   Repos: the background sync of repos.json (#200); its failures are reported
cache-push  optional   network: pushing the new builds to the binary cache (sc.cache.push)
build       required   no closure, nothing to activate
activate    required   the switch itself
lock        required   the relocked flake.lock is not recorded
flake-copy  optional   the copy of the flake in iCloud (sc.features.flakeBundle); pending repeats it
'
step_policy() { printf '%s\n' "$STEP_POLICY" | awk -v k="$1" '$1 == k { print $2; found = 1 } END { if (!found) print "required" }'; }

# step_failed <key> <message>: a step did not work. A required one is recorded
# in $SUM_DIR/failures (the summary goes red, the run exits 1); an optional one
# becomes a warning line. Either way the message is shown now, once.
step_failed() {
  local pol; pol="$(step_policy "$1")"
  if [ "$pol" = required ]; then
    [ -n "${SUM_DIR:-}" ] && printf '%s\n' "$2" >>"$SUM_DIR/failures"
    printf '  %s%s%s\n' "$RD" "$2" "$R"
  else
    warn_note "$2"
    printf '  %s%s%s\n' "$Y" "$2" "$R"
  fi
  printf '%s\n' "step $1 ($pol) failed: $2" >>"$LOG"
  return 0
}

# have_failures: did a required step fail?
have_failures() { [ -s "${SUM_DIR:-/nonexistent}/failures" ]; }

# fatal <key> <message>: a required step failed and nothing after it can run:
# record it, close the step, draw the red summary and exit 1.
fatal() {
  step_failed "$1" "$2"
  step_close
  print_summary
  exit 1
}

# EXTRA_STEPS counts the steps registered after the original five/seven (#200's
# Checkout and Repos); TOTAL is computed from it.
EXTRA_STEPS=0
register_step() { EXTRA_STEPS=$((EXTRA_STEPS + 1)); }

# run_step <key> <label> <phase> <command...>: banner, run the command through
# the renderer, record a failure per STEP_POLICY. The seam #200 uses.
run_step() {
  local key="$1" label="$2" phase="$3" t=$SECONDS; shift 3
  banner "$label" "$phase"
  if [ "${DRYRUN:-0}" -eq 1 ]; then done_line "would run: $label"; return 0; fi
  if "$@" 2>&1 | render; then step_ok "$label · $(elapsed "$t")"; else step_failed "$key" "$label failed — see $LOG"; fi
}

# summary_note <label> <text>: one line the summary prints under its label
# (Checkout after a fast-forward, the Repos totals).
summary_note() {
  [ -n "${SUM_DIR:-}" ] || return 0
  printf '%s\t%s\n' "$1" "$2" >>"$SUM_DIR/notes"
}

# ── The build view ───────────────────────────────────────────────────────────
# nom (nix-output-monitor) only on a colour terminal with it installed, and not
# under --verbose (which asks for every line, and nom replaces lines with a
# tree). SC_SWITCH_NOM=0 opts out. Everything else gets the plain renderer's
# live line, which already draws a spinner and a bar from nix's own output;
# nix's `--log-format bar-with-logs` was not used for the fallback because its
# redraws would fight that renderer's.
nom_wanted() {
  [ "${FANCY:-0}" -eq 1 ] && [ "${VERBOSE:-0}" -eq 0 ] && [ "${SC_SWITCH_NOM:-1}" != 0 ] && command -v nom >/dev/null 2>&1
}

# nom_sink: the tail of the build pipeline when nom_wanted. nix is run with
# --log-format internal-json; the raw stream goes whole to the log (so it stays
# the full record, in nix's own JSON) and to build.raw for build_digest, and
# nom draws it. Determinate Nix tags its own activities with types nom does not
# know (10113: EvaluateFlakeDerivationOutput, BuildInstallables, "querying info
# about missing paths"), and nom 2.2.0 printed a raw "ParseNixJSONMessageError
# ... invalid activity type: 10113" line for each one: 8 on a one-derivation
# build with Determinate Nix 3.23.2 (2026-10-21; the recorded stream is
# test/switch-updates/fixtures/). Those are dropped on nom's side of the tee
# only.
nom_sink() {
  tee -a "$SUM_DIR/build.raw" "$LOG" | grep --line-buffered -Ev '"type":1[0-9]{4}[,}]' | nom --json
}

# nix_build <nix build args>: nix with the log format its sink reads.
nix_build() {
  if nom_wanted; then nix build "$@" --log-format internal-json -v; else nix build "$@"; fi
}

# build_sink: whichever sink the build's output goes to.
build_sink() {
  if nom_wanted; then nom_sink; else render; fi
}

# build_digest <rc>: after a nom build, put what the plain renderer would have
# logged (warnings, errors, and on failure the tail of the build log) into the
# log file, and the warnings into the summary. Needs jq; without it the build
# was still shown, only the log and summary lack the detail.
build_digest() {
  local raw="${SUM_DIR:-/nonexistent}/build.raw" msg
  [ -s "$raw" ] && command -v jq >/dev/null 2>&1 || return 0
  printf '%s\n' "build output was drawn by nom (nix's JSON above); its warnings and errors follow" >>"$LOG"
  # The whole message (an eval error's trace included) goes to the log; the
  # summary gets its first line only. jq ends each message with a NUL, so its
  # newlines and backslashes arrive as they are: the old one-line form expanded
  # with printf '%b' cut a message short at a "\c" and ate the next newline.
  while IFS= read -r -d '' msg; do
    printf '%s\n' "$msg" | sed -E $'s/\033\\[[0-9;]*[A-Za-z]//g' >>"$LOG"
    case "$msg" in *"Git tree"*) continue ;; esac
    warn_note "${msg%%$'\n'*}"
  done < <(sed -n 's/^@nix //p' "$raw" | jq -j 'select(.action=="msg" and .level<=1) | (if .level==0 then "error: " else "warning: " end) + ((.raw_msg // .msg) | gsub("\u001b\\[[0-9;]*m"; "") | sub("^(warning|error): "; "")) + "\u0000"' 2>/dev/null)
  if [ "${1:-0}" -ne 0 ]; then
    { printf '%s\n' "last lines of the build log:"
      sed -n 's/^@nix //p' "$raw" | jq -r 'select(.action=="result" and .type==101) | .fields[0]' 2>/dev/null | tail -n 40
    } >>"$LOG"
  fi
  return 0
}

# ── The summary ──────────────────────────────────────────────────────────────
# closure_changes <old-system> <new-system>: the version table. nvd when it is
# installed, else the diff-closures the lock commit message already uses.
closure_changes() {
  if command -v nvd >/dev/null 2>&1; then
    nvd --color "$([ "${FANCY:-0}" -eq 1 ] && echo always || echo never)" diff "$1" "$2" 2>/dev/null
  else
    nix store diff-closures "$1" "$2" 2>/dev/null
  fi
}

# print_summary: what happened, on one screen. Reads $SUM_DIR, and these from
# the caller: HOST old_gen new_gen old_sys DIFF_FILE MOVED_FILE LOG T0.
print_summary() {
  local total e ph secs shown=0 nwarn lines label text
  fmt_secs total $((SECONDS - T0))
  rule_line "Summary"
  if have_failures; then
    printf '  %s%s%s %s: %d required step(s) failed%s\n' "$RD$B" "$FAILM" "$R$RD" "$HOST" "$(wc -l <"$SUM_DIR/failures" | tr -d ' ')" "$R"
    sed "s/^/    ${RD}x${R} /" "$SUM_DIR/failures"
    # A failure AFTER activation (the lock) must not read as "did not apply".
    [ -n "${new_gen:-}" ] && printf '  %sactivated: %s is on generation %s (from %s)%s\n' "$D" "$HOST" "$new_gen" "${old_gen:-?}" "$R"
  elif [ "${old_gen:-}" != "${new_gen:-}" ]; then
    printf '  %s%s%s %s is on generation %s%s%s %s(from %s)%s\n' "$G" "$OKM" "$R" "$HOST" "$B" "${new_gen:-?}" "$R" "$D" "${old_gen:-?}" "$R"
  else
    printf '  %s%s%s %s rebuilt generation %s%s%s %s(nothing changed)%s\n' "$G" "$OKM" "$R" "$HOST" "$B" "${new_gen:-?}" "$R" "$D" "$R"
  fi
  if [ -s "${SUM_DIR:-/nonexistent}/phases" ]; then
    printf '  %sTime%s\n' "$B" "$R"
    for ph in "update inputs" build activate post-steps; do
      secs="$(awk -F'\t' -v p="$ph" '$1 == p { s += $2; n++ } END { if (n) print s }' "$SUM_DIR/phases")"
      [ -n "$secs" ] || continue
      fmt_secs e "$secs"
      printf '    %-14s %s\n' "$ph" "$e"
      shown=1
    done
    [ "$shown" -eq 1 ] && printf '    %s%-14s %s%s\n' "$D" "total" "$total" "$R"
  fi
  if ! have_failures && [ -n "${old_sys:-}" ] && [ "$old_sys" != "$(readlink /run/current-system 2>/dev/null)" ]; then
    lines="$(closure_changes "$old_sys" /run/current-system | head -n 30)"
    [ -n "$lines" ] && { printf '  %sChanged%s\n' "$B" "$R"; printf '%s\n' "$lines" | sed 's/^/    /'; }
  fi
  if [ -s "${MOVED_FILE:-/nonexistent}" ]; then
    printf '  %sInputs moved%s\n' "$B" "$R"
    sed 's/^/    /' "$MOVED_FILE"
  fi
  if [ -s "${SUM_DIR:-/nonexistent}/notes" ]; then
    while IFS=$'\t' read -r label text; do
      printf '  %s%-9s%s %s\n' "$B" "$label" "$R" "$text"
    done <"$SUM_DIR/notes"
  fi
  if [ -s "${SUM_DIR:-/nonexistent}/warnings" ]; then
    nwarn="$(awk '!seen[$0]++' "$SUM_DIR/warnings" | wc -l | tr -d ' ')"
    printf '  %sWarnings (%s)%s\n' "$Y$B" "$nwarn" "$R"
    # tools-update's own two lines (the failed steps, what was not updated) go
    # first: they are written last, after whatever the switch warned about.
    awk '!seen[$0]++ { if (/^WARNING: tools-update: /) top = top $0 "\n"; else rest = rest $0 "\n" }
         END { printf "%s%s", top, rest }' "$SUM_DIR/warnings" | head -n 8 | cut -c1-110 | sed "s/^/    ${Y}!${R} /"
    [ "$nwarn" -gt 8 ] && printf '    %s... and %d more, see the log%s\n' "$D" $((nwarn - 8)) "$R"
  else
    printf '  %sWarnings: none%s\n' "$D" "$R"
  fi
  printf '  %slog: %s%s\n' "$D" "$LOG" "$R"
}
