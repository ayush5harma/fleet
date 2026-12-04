#!/usr/bin/env bash
# claude-hold-notice: the UserPromptSubmit hook that stops a running session
# whose login is on hold (2026-12-01). The fleet's quota policy puts a login at
# hold_percent of its week on hold and the launcher stops giving it to new
# sessions and resumes, but Claude Code fixes the login at launch, so a session
# already running on it cannot be moved. The owner's rule is that a held login
# stops being used, so the hook BLOCKS the prompt (first built as a warning
# once per 30 minutes; the owner chose the block the same day) and names the
# two ways on: the command that continues the same session on the other login
# (both logins read the same transcripts; measured 2026-12-01: a session
# started on extended continued intact under `--login personal -r`), and the
# one that stays on this login knowingly, `--over`.
#
# WHO IS LET THROUGH. A session whose environment carries SC_FLEET_OVER=1:
# claude-launch sets it for --over and for the resume it lets onto a held
# login because no other login is free, and unsets an inherited one. A
# headless run (CLAUDE_CODE_ENTRYPOINT is `cli` for an interactive session and
# `sdk-cli` under -p; unattended work is routed at launch). `fleet pause` in
# force (the state dir's `paused` file), which is also the way out if this
# hook is ever wrong. When every Claude login is on hold the prompt is still
# blocked, as a new launch is refused then, and --over is the only way named.
#
# It runs on EVERY prompt, so the quiet path is one jq process and no fork
# besides: the fleet's cached files are read directly (no python, no `fleet` on
# this path), and every way of having nothing to say exits at once -- no
# quota.json, a reading older than six hours (fleet itself turns an old reading
# into `blind`; an old hold must not lock a session), a login that is not on
# hold. Every failure (no jq, a broken file) exits 0 with no output: the hook
# fails open, never closed. Nothing is written.
#
# THE STATE IS WORKED OUT HERE, NOT READ. Measured 2026-12-01: quota.json keeps
# the `state` word of the last `fleet quota collect` (extended said on-pace at
# 77%), while `fleet quota show` overlays the status line's newer
# statusline-<login>.json and applies the policy at the moment of the question
# (extended: hold at 80%). The status line's own fleet word reads the stale
# one, so a hold would reach this hook hours late. So the same overlay and the
# same two numbers (hold_percent and drain_hours from the flake's policy.json,
# defaults 80 and 12) are applied in jq: hold is the week at or over
# hold_percent, under 100, with more than drain_hours to its reset; out is a
# week or a 5-hour window at 100 that has not reset.
#
# The login comes from CLAUDE_CONFIG_DIR as in claude-statusline.sh: unset or
# ~/.claude is extended, ~/.claude-personal is personal, anything else gets
# nothing.
#
# Output is {"decision": "block", "reason": ...}: for UserPromptSubmit that
# stops the prompt before the model sees it and shows the reason to the person
# (measured 2026-12-01 with a one-hook settings file under `claude -p`: see
# .claude/rules/fleet.md). Exit status is always 0.
set -u
[ "${CLAUDE_CODE_ENTRYPOINT:-cli}" = cli ] || exit 0
[ "${SC_FLEET_OVER:-}" = 1 ] && exit 0
cache="${FLEET_CACHE_DIR:-$HOME/.cache/system-config/fleet}"
state="${FLEET_STATE_DIR:-$HOME/.local/state/system-config/fleet}"
[ -f "$cache/quota.json" ] || exit 0
[ -e "$state/paused" ] && exit 0
case "${CLAUDE_CONFIG_DIR:-}" in
  ""|"$HOME/.claude"|"$HOME/.claude/") me=extended; other=personal ;;
  "$HOME/.claude-personal"|"$HOME/.claude-personal/") me=personal; other=extended ;;
  *) exit 0 ;;
esac
IFS= read -r -d '' input || true

cfg="${FLEET_CONFIG_DIR:-$HOME/.config/system-config/fleet}"
# A missing file reads as an empty list, so $x[0] is null.
rd() { if [ -r "$1" ]; then printf '%s' "$1"; else printf /dev/null; fi; }
fields="$(jq -r --arg me "$me" --arg other "$other" --arg in "$input" \
  --slurpfile sme "$(rd "$cache/statusline-$me.json")" \
  --slurpfile sother "$(rd "$cache/statusline-$other.json")" \
  --slurpfile pol "$(rd "$cfg/policy.json")" '
  (now | floor) as $now
  | (($pol[0].hold_percent // 80) | tonumber) as $hp
  | (($pol[0].drain_hours // 12) | tonumber) as $dh
  # the reading as fleet quota show takes it: the stored windows, replaced by the
  # status line file when that is newer
  | def eff($a; $sl):
      ((.accounts // []) | map(select(.tool == "claude" and .account == $a)) | first // null) as $r
      | if $r == null then null else
          (($r.windows.week // {}) as $w | ($r.windows.five_hour // {}) as $f
           | if ($sl != null and ($sl.at // 0) > ($r.read_at // 0) and ($sl.week.used // null) != null)
             then {at: $sl.at, used: $sl.week.used, resets: ($sl.week.resets_at // $w.resets_at),
                   fused: ($sl.five_hour.used // $f.used), freset: ($sl.five_hour.resets_at // $f.resets_at)}
             else {at: ($r.read_at // 0), used: $w.used, resets: $w.resets_at, fused: $f.used, freset: $f.resets_at} end)
        end;
    def isout($e): ($e.used // 0) >= 100 and ($e.resets // 0) > $now
                   or ($e.fused // 0) >= 100 and ($e.freset // 0) > $now;
    def ishold($e): $e.used != null and $e.resets != null and $e.resets > $now
                    and $e.used >= $hp and $e.used < 100 and (($e.resets - $now) / 3600) > $dh;
  eff($me; $sme[0]) as $r
  | eff($other; $sother[0]) as $o
  | select($r != null and $r.at > $now - 21600 and ishold($r) and (isout($r) | not))
  | ((try ($in | fromjson) catch {}) // {}) as $ev
  | [($ev.session_id // "" | tostring),
     ($r.used | floor | tostring),
     ($r.resets | floor | strflocaltime("%a %H:%M")),
     (if $o != null and (ishold($o) | not) and (isout($o) | not) then $other else "" end)]
  | join("|")' "$cache/quota.json" 2>/dev/null)" || exit 0
[ -n "$fields" ] || exit 0
IFS='|' read -r sid used resets free <<EOF_FIELDS
$fields
EOF_FIELDS

# The id is printed inside a command the owner will paste.
case "$sid" in *[!A-Za-z0-9._-]*|.*) exit 0 ;; esac
how="-c"; [ -n "$sid" ] && how="-r $sid"

msg="The $me login is on hold: ${used:+$used% of its week used}${resets:+, resets $resets}. This prompt was not sent."
if [ -n "$free" ]; then
  msg="$msg Quit, then continue this session on the $free login: claude --login $free $how"
  msg="$msg  (to stay on $me anyway: claude --login $me --over $how)"
else
  msg="$msg No other Claude login is free. Quit, then to go on anyway: claude --login $me --over $how"
fi
jq -nc --arg m "$msg" '{decision: "block", reason: $m}' 2>/dev/null
exit 0
