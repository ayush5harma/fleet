#!/usr/bin/env bash
# claude-guard: Claude Code PreToolUse hook on Write|Edit, registered in
# claude-settings.base.json for both identities on both Macs. Refuses a write
# whose NEW content carries a credential shape, so a secret cannot land in a
# file -- and from there in a commit, a transcript archive or the hive -- by
# accident. Exit 2 blocks the tool call and puts the reason in front of
# Claude; nothing is written. The dev-workflow rule says "no secrets in code,
# logs or commits"; this is that rule as a gate rather than prose, which is
# what an unattended claude-task session needs: the auto-mode classifier is
# probabilistic and this check is not.
#
# The shapes are high-precision on purpose (each is a prefix the issuer chose
# to make grep-able), and a placeholder that is obviously fake still passes: a
# matching line that also says EXAMPLE, placeholder, dummy, redacted or a run
# of x's is ignored, the convention AWS uses for its documented
# AKIAIOSFODNN7EXAMPLE. Fails open (exit 0) on input it cannot parse: a broken
# hook must never block work. /usr/bin/grep, because the interactive shell
# here aliases grep to ugrep, whose ERE dialect differs.
set -u
input=$(cat)
content=$(printf '%s' "$input" | jq -r '.tool_input.content // .tool_input.new_string // empty' 2>/dev/null)
[ -n "$content" ] || exit 0

# name<TAB>ERE, one shape per line.
shapes='AWS access key id	(^|[^A-Z0-9])(AKIA|ASIA)[0-9A-Z]{16}([^A-Z0-9]|$)
GitHub token	gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,}
Slack token	xox[abprs]-[0-9A-Za-z-]{10,}
Google API key	AIza[0-9A-Za-z_-]{35}
Anthropic API key	sk-ant-[A-Za-z0-9_-]{20,}
Atlassian API token	ATATT3x[A-Za-z0-9_-]{20,}
age secret key	AGE-SECRET-KEY-1[A-Z0-9]{50,}
private key block	-----BEGIN [A-Z ]*PRIVATE KEY-----'

# TWO PASSES, and the first one is why (2026-09-20). This runs on EVERY Write
# and Edit, and the answer is almost always "no". Scanning the whole content
# once per shape cost five processes per shape -- 40-odd for a file nothing
# matches, measured at 62 ms a call over 20 runs on a 293-line script. One
# combined ERE answers the same question in two: a shape hit survives the
# placeholder filter iff some line does, the filter being per line and
# independent of which shape matched. The per-shape loop then runs only over
# the handful of surviving lines, to name the shapes for the message, and it
# takes their numbers from grep -n's own `N:` prefix rather than re-numbering.
#
# THE PREFIX IS SPLIT OFF BEFORE THE RE-MATCH, and that is not cosmetic (the
# PR #34 review). Matching a shape against the still-prefixed `12:<line>` is
# fine for every shape here, none of which is anchored at the start -- but a
# shape added later and anchored with a bare `^` would match in the combined
# pass, match NOTHING on the re-match, leave `hits` empty and exit 0: the tool
# call allowed, the secret written, silently. The reviewer demonstrated it with
# `^password [A-Za-z0-9]{12,}` (blocked before this optimisation, allowed
# after). awk splits the number from the text and matches the TEXT, so a shape
# sees exactly the line grep saw, anchors and all. Measured at 21.8 ms a call
# against 21.2 for the prefixed form, so correctness here is nearly free.
candidates=$(printf '%s\n' "$content" \
  | /usr/bin/grep -E -n -e "$(
      all=""; while IFS=$'\t' read -r _ re; do
        [ -n "$re" ] && all="${all:+$all|}$re"
      done <<<"$shapes"; printf '%s' "$all")" \
  | /usr/bin/grep -v -i -E 'example|placeholder|dummy|redacted|xxxx')
[ -n "$candidates" ] || exit 0

hits=""
while IFS=$'\t' read -r name re; do
  [ -n "$re" ] || continue
  lines=$(printf '%s\n' "$candidates" | /usr/bin/awk -v re="$re" \
            'match($0, /^[0-9]+:/) { n = substr($0, 1, RLENGTH - 1); s = substr($0, RLENGTH + 1); if (s ~ re) print n }' \
          | head -3 | tr '\n' ' ')
  [ -n "$lines" ] && hits="${hits}  ${name} (new-content line ${lines})"$'\n'
done <<<"$shapes"
[ -n "$hits" ] || exit 0
file=$(printf '%s' "$input" | jq -r '.tool_input.file_path // "?"' 2>/dev/null)

{
  printf 'claude-guard: refusing to write %s -- the new content carries a credential shape:\n%s' "$file" "$hits"
  printf 'Secrets go through secrets-edit into secrets.env.age and are read at runtime (scripts/lib/secrets.sh); a deliberate placeholder must be obviously fake (EXAMPLE, placeholder, xxxx).\n'
} >&2
exit 2
