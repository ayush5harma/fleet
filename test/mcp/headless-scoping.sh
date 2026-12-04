#!/usr/bin/env bash
# Every headless Claude Code invocation in scripts/ must either scope its MCP
# servers with --strict-mcp-config, or be on the allow list below WITH A REASON.
#
# Why this is a test and not a convention. A headless run has no human in front
# of it, so anything a server does at startup happens unattended and unnoticed.
# That is how 2026-09-20 happened: the three OAuth servers went through
# mcp-remote, which opens an authorization page ITSELF when its token cannot be
# refreshed, and this session's agents made 86 MCP connections for them and
# left 10 abandoned OAuth tabs in Safari. The servers are native now and Claude
# Code never opens a page on its own -- but the cheap, general rule is that a
# headless call should load the servers it actually needs and nothing else, and
# a new call site added later should have to say why if it does not.
#
# Grep-based and offline: it reads the scripts, it never runs them.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# ── The allow list ───────────────────────────────────────────────────────────
# <script>|<reason>. A call site is exempt only with a reason recorded here, so
# the exemption is reviewable in the diff that adds it.
allow_reason() {
  case "$1" in
    morning-brief.sh)
      printf '%s' "needs MCP, and CANNOT be scoped: over half the brief's sources are claude.ai ACCOUNT CONNECTORS (mcp__claude_ai_Gmail/_Slack/_Google_Calendar), which --strict-mcp-config drops along with everything else (measured 2026-09-20). Safe because the OAuth servers are native and open no page of their own." ;;
    claude-task.sh)
      printf '%s' "dispatches a full background session (claude --bg) told to follow dev-workflow.md, which legitimately uses MCP -- the Safari servers to prove a change by effect, and Jira on a work repo. Scoping the dispatch would scope the whole session." ;;
    *) return 1 ;;
  esac
}

# ── Find the call sites ──────────────────────────────────────────────────────
# Shell continuations are joined first, so a flag on the second line of an
# invocation is seen as part of it (archive-conversation.sh and morning-brief.sh
# both wrap). Comments are dropped: several headers quote the command they run.
#
# A "headless invocation" is the Claude Code binary carrying -p / --print (a
# one-shot run) or --bg (a background session); a bare interactive `claude` is
# not one and is not scanned. Since 2026-09-20 the binary is rarely spelled
# `claude`: every call site resolves it through `sc_claude_bin`
# (scripts/lib/claude-bin.sh) so no process on this fleet runs a version-named
# path, and the scanner has to know the shapes that resolution leaves behind
# or it silently stops judging the very calls it exists for -- which is
# exactly what happened when the shapes changed (archive-conversation.sh and
# claude-resume-compact.sh both went unmatched). They are: a bare `claude`,
# `$CLAUDE_BIN`, a local `"$claude_bin"`, an inline `"$(sc_claude_bin)"`, and
# a positional `"$6"`, which is how mcp-auth-warm passes the resolved binary
# into the `/bin//bash -c` it bounds.
# The join is perl, not sed: BSD sed rejects the one-line `/\\$/{N;...;ta}`
# form with "unexpected EOF (pending }'s)", and this fleet is macOS only.
scan() {   # scan <file> -> one joined invocation per line
  /usr/bin/perl -0777 -pe 's/\\\n[ \t]*/ /g' "$1" \
    | grep -v '^[[:space:]]*#' \
    | grep -E '(^|[^-[:alnum:]_])(claude|"?\$\{?CLAUDE_BIN\}?"?|"\$claude_bin"|"\$\(sc_claude_bin\)"|"\$[0-9]+")[[:space:]]+(-[^[:space:]]+[[:space:]]+)*(-p|--print|--bg)([[:space:]]|$)'
}

found_any=0
while IFS= read -r f; do
  base="$(basename "$f")"
  invocations="$(scan "$f" 2>/dev/null)" || true
  [ -n "$invocations" ] || continue
  found_any=1
  n=0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    n=$((n+1))
    if printf '%s' "$line" | grep -q -- '--strict-mcp-config'; then
      ok "$base #$n: scoped with --strict-mcp-config"
    elif reason="$(allow_reason "$base")"; then
      ok "$base #$n: allow-listed -- $reason"
    else
      bad "$base #$n: headless Claude invocation with no --strict-mcp-config and no allow-list reason:"
      printf '          %s\n' "$(printf '%s' "$line" | sed 's/^[[:space:]]*//' | cut -c1-140)"
    fi
  done <<EOF
$invocations
EOF
done <<EOF
$(find "$W/scripts" -maxdepth 1 -name '*.sh' | sort)
EOF

# A scanner that silently matches nothing would make this suite pass for ever.
if [ "$found_any" -eq 1 ]; then
  ok "the scanner found at least one headless invocation to judge"
else
  bad "the scanner matched NOTHING -- it has drifted from the scripts and is asserting nothing"
fi

# And it must still see the call sites that are known to be scoped (agent-arm
# since 2026-11-30: its routed claude run is the one lean delegate), so a
# regression in either is a failure rather than a silent non-match.
for known in archive-conversation.sh claude-resume-compact.sh mcp-auth-warm.sh agent-arm.sh; do
  if scan "$W/scripts/$known" 2>/dev/null | grep -q -- '--strict-mcp-config'; then
    ok "$known: still scoped (pinned by name)"
  else
    bad "$known: no scoped headless invocation found -- it regressed, or the scanner stopped matching it"
  fi
done

# claude-task.sh is the one call site the scanner CANNOT see: it builds its
# flags in an array (`args=(--bg --name ... )`) and then runs
# `claude "${args[@]}"`, so --bg never appears on the same token run as the
# command. Its allow-list entry would otherwise be dead text that a reader
# takes for an enforced exemption, so it is pinned here by hand: assert it is
# still the array-built background dispatch the reason describes, and that it
# has not quietly become a `-p` run that the generic scan would have judged.
if grep -qE '^\s*args=\(\s*--bg' "$W/scripts/claude-task.sh"; then
  ok "claude-task.sh: still the array-built --bg dispatch its allow-list reason describes"
else
  bad "claude-task.sh: no array-built --bg dispatch found -- re-check it against the allow list by hand"
fi
if scan "$W/scripts/claude-task.sh" 2>/dev/null | grep -q .; then
  bad "claude-task.sh: now has a directly-visible headless invocation -- the generic scan above judged it, so its hand-written pin is stale"
else
  ok "claude-task.sh: no directly-visible headless invocation (as expected)"
fi

printf '  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
