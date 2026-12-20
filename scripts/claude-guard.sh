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
# of x's is ignored, the convention AWS uses for its documented example key
# id (the one that ends in EXAMPLE). Fails open (exit 0) on input it cannot parse: a broken
# hook must never block work. /usr/bin/grep, because the interactive shell
# here aliases grep to ugrep, whose ERE dialect differs.
#
# A SECOND JOB, on Bash tool calls (security audit finding 5): refuse a command
# that names a credential store. `permissions.deny` Read(...) rules bind the Read
# tool only; `cat ~/.aws/credentials` is a Bash call and is not a Read, so the
# deny floor does not cover it. See the Bash block below for what the check is
# and is not. Wiring: claude-settings.base.json must register this hook under
# the Bash matcher as well as Write|Edit.
set -u
input=$(cat)

if [ "$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)" = "Bash" ]; then
  # WHAT THIS IS: a string match on the command after it is normalised the way a
  # shell would see a path -- quote characters and backslashes removed (so
  # ~/.n''etrc and ~/.ne\trc read as ~/.netrc), a leading ~ and $HOME / ${HOME}
  # expanded -- against path fragments of the usual credential stores. It stops
  # the plain spelling and the quote-split spellings.
  # WHAT IT IS NOT: a sandbox. A path assembled at run time (d=.aws; cat
  # ~/$d/credentials), a glob (~/.aw?/credential?), `find -exec`, a `cd` into
  # the directory and a relative name, $'\x..' escapes, or an interpreter
  # (python -c 'open(...)') all get past it, and so does any store not in the
  # list. It reduces an accident and a lazy prompt injection; it does not
  # contain an adversary, and nothing here should be read as saying it does.
  # It cannot tell a read from a mention either: a commit message that names
  # ~/.aws/credentials matches. That is chosen (a false match costs one retry,
  # a missed read costs a credential) and the reason line says how to go on.
  # Public keys are fine: only an id_ file that does not end in .pub is a hit.
  cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)
  if [ -n "$cmd" ]; then
    norm=$(printf '%s' "$cmd" | LC_ALL=C /usr/bin/tr -d "'\"\\\\")
    # The expansions below change no verdict today (every fragment starts with a
    # slash, so ~/.netrc and $HOME/.netrc already contain /.netrc); they are here
    # so a fragment anchored on the home directory can be added without a gap.
    norm=${norm//'${HOME}'/$HOME}
    norm=${norm//'$HOME'/$HOME}
    norm=${norm//' ~/'/" $HOME/"}
    case "$norm" in \~/*) norm="$HOME/${norm#\~/}" ;; esac
    # A kubeconfig handed to a tool by path (--kubeconfig <path>, KUBECONFIG=
    # <path>) is the file being used, not read into the conversation, and every
    # kubectl call that names its own config would be refused otherwise. Only
    # that one store, only in those two spellings: the same path anywhere else
    # in the command is still a hit. Not when the command asks the tool to print
    # the file whole (`config view --raw`, `--flatten`): that is a read again.
    case "$norm" in *--raw*|*--flatten*) ;; *)
    # Only for a tool that takes a kubeconfig (2026-12-12: the first version
    # excused the flag after any command, so `cat -- --kubeconfig <path>` read
    # the file), and the variable only as a prefix of such a tool's own call.
    kt='kubectl|helm|k9s|kustomize|flux|argocd|argo|stern|kubectx|kubens'
    norm=$(printf '%s' "$norm" | LC_ALL=C /usr/bin/sed -E \
      -e "s#((^|[[:space:];|&(])($kt)([[:space:]][^;|&<>()]*)?[[:space:]]--kubeconfig[= ])[^[:space:];|&<>()]*/\\.kube/config([[:space:];|&<>()]|\$)#\\1 \\5#g" \
      -e "s#KUBECONFIG=[^[:space:];|&<>()]*/\\.kube/config([[:space:]]+($kt)([[:space:];|&<>()]|\$))#KUBECONFIG= \\1#g") ;;
    esac
    hit=""
    if printf '%s' "$norm" | /usr/bin/grep -o -E '/\.ssh/id_[^[:space:];|&<>()]*' | /usr/bin/grep -qv '\.pub$'; then
      hit='/.ssh/id_'
    fi
    if [ -z "$hit" ]; then
      # Every store the floor's Read denies name has a fragment here (the two
      # Claude logins and the saved login snapshots were missing until
      # 2026-12-12), plus the cloud and registry stores the same reasoning covers.
      for frag in /.aws/credentials /.aws/sso/cache /.netrc /.git-credentials /.config/gh/hosts.yml \
                  /.kube/config /.codex/auth.json /.claude/.credentials /.claude-personal/.credentials \
                  /system-config/claude-auth/ /.mcp-auth/ antigravity-oauth-token age-key.txt \
                  /.config/gcloud/credentials.db /.config/gcloud/access_tokens.db \
                  /.config/gcloud/legacy_credentials application_default_credentials.json \
                  /.docker/config.json; do
        case "$norm" in *"$frag"*) hit=$frag; break ;; esac
      done
    fi
    if [ -n "$hit" ]; then
      printf 'claude-guard: refusing a Bash command that names a credential store (%s). Ask the owner to run it, or if the path is only prose (a commit message) put the text in a file with the Write tool and use `git commit -F`.\n' "$hit" >&2
      exit 2
    fi
  fi
  exit 0
fi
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
