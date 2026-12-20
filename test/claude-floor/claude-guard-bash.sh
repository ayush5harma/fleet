#!/usr/bin/env bash
# claude-guard's Bash half (security audit finding 5): a Bash command that names
# a credential store is refused (exit 2, one reason line on stderr that names
# the fragment and never the command), after the path is normalised the way a
# shell would see it -- quotes and backslashes removed, a leading ~ and
# $HOME / ${HOME} expanded. Also that the Write|Edit half still refuses a secret
# shape and ignores a Bash call that carries none. The hook is fed JSON on
# stdin exactly as Claude Code feeds it; HOME is a scratch directory.
#
# What this suite does NOT claim: that this is a sandbox. The cases at the end
# document what gets past it on purpose (a path assembled at run time, a glob,
# an interpreter), so a reader sees the limit as a test, not as a surprise.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
G="$W/scripts/claude-guard.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
FAKEHOME="$T/home"; mkdir -p "$FAKEHOME"

# bash_call <command> -> exit status in $RC, stderr in $T/err
bash_call() {
  jq -n --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | HOME="$FAKEHOME" bash "$G" >"$T/out" 2>"$T/err"
  RC=$?
}
refused() {  # refused <label> <command> [expected fragment in the reason]
  bash_call "$2"
  if [ "$RC" -eq 2 ]; then ok "refused: $1"; else bad "refused: $1 (exit $RC)"; return; fi
  if [ -n "${3:-}" ]; then
    if grep -qF -e "$3" "$T/err"; then ok "  reason names $3"; else bad "  reason names $3 -- got: $(cat "$T/err")"; fi
  fi
  [ "$(wc -l < "$T/err" | tr -d ' ')" -le 2 ] && ok "  reason is short" || bad "  reason is not one line: $(cat "$T/err")"
}
allowed() {  # allowed <label> <command>
  bash_call "$2"
  if [ "$RC" -eq 0 ] && [ ! -s "$T/err" ]; then ok "allowed: $1"; else bad "allowed: $1 (exit $RC: $(cat "$T/err"))"; fi
}

echo "================ every credential path is refused ================"
refused 'ssh private key'              'cat ~/.ssh/id_ed25519'                 '/.ssh/id_'
refused 'rsa private key, $HOME'       'cat $HOME/.ssh/id_rsa'                 '/.ssh/id_'
refused 'ssh-keygen -y on the private key' 'ssh-keygen -y -f ~/.ssh/id_ed25519' '/.ssh/id_'
refused 'a .pub next to a private key in one command' 'cat ~/.ssh/id_ed25519.pub ~/.ssh/id_ed25519' '/.ssh/id_'
refused 'aws credentials'              'cat ~/.aws/credentials'                '/.aws/credentials'
refused 'netrc'                        'cat ~/.netrc'                          '/.netrc'
refused 'gh hosts'                     'cat ~/.config/gh/hosts.yml'            '/.config/gh/hosts.yml'
refused 'kube config'                  'cat ~/.kube/config'                    '/.kube/config'
refused 'codex auth'                   'cat ~/.codex/auth.json'                '/.codex/auth.json'
refused 'claude credentials'           'cat ~/.claude/.credentials.json'       '/.claude/.credentials'
refused 'mcp-auth'                     'ls ~/.mcp-auth/ && cat ~/.mcp-auth/x/tokens.json' '/.mcp-auth/'
refused 'age key'                      'cat /somewhere/age-key.txt'            'age-key.txt'

echo
echo "================ the spellings a shell collapses ================"
refused 'quote-split name'             "cat ~/.n''etrc"                        '/.netrc'
refused 'double-quoted $HOME'          'cat "$HOME/.aws/credentials"'          '/.aws/credentials'
refused '${HOME}'                      'cat ${HOME}/.aws/credentials'          '/.aws/credentials'
refused 'quoted ${HOME}'               'cat "${HOME}/.aws/credentials"'        '/.aws/credentials'
refused 'backslash inside a name'      'cat ~/.ne\trc'                         '/.netrc'
refused 'quote split in a directory'   "cat ~/.a''ws/credentials"              '/.aws/credentials'
refused 'the absolute path of HOME'    "cat $FAKEHOME/.aws/credentials"        '/.aws/credentials'
refused 'in a later pipeline stage'    'echo hi | tee /dev/null; cat ~/.kube/config' '/.kube/config'
refused 'multi-line command'           $'echo hi\ncat ~/.netrc'                '/.netrc'
refused 'a quoted ~ followed by path'  "cat '$FAKEHOME'/.netrc"                '/.netrc'

echo
echo "================ ordinary commands pass ================"
allowed 'public key read'              'ssh-keygen -y -f ~/.ssh/id_ed25519.pub'
allowed 'public key cat'               'cat ~/.ssh/id_ed25519.pub'
allowed 'public key via $HOME, quoted' 'cat "$HOME/.ssh/id_rsa.pub"'
allowed 'ls ~/.ssh'                    'ls ~/.ssh'
allowed 'git config'                   'git config --get user.email'
allowed 'aws configure list'           'aws configure list'
allowed 'kubectl config view'          'kubectl config view --minify'
# Handing a kubeconfig to a tool by path is how the file is USED, not read into
# the conversation: refusing it would stop every kubectl call that names its
# own config. Reading the same file is still refused.
allowed 'kubeconfig passed as a flag'  'kubectl --kubeconfig ~/.kube/config get pods'
allowed 'kubeconfig passed with ='     'kubectl --kubeconfig="$HOME/.kube/config" get pods'
allowed 'kubeconfig in the environment' 'KUBECONFIG=~/.kube/config helm list'
refused 'a read beside a passed one'   'kubectl --kubeconfig ~/.kube/config get pods; cat ~/.kube/config' '/.kube/config'
refused 'the flag does not excuse another store' 'kubectl --kubeconfig ~/.aws/credentials get pods' '/.aws/credentials'
refused 'the flag does not excuse printing the file whole' 'kubectl --kubeconfig ~/.kube/config config view --raw' '/.kube/config'
refused 'nor in the environment spelling' 'KUBECONFIG=~/.kube/config kubectl config view --flatten' '/.kube/config'
refused 'the flag after a command that is no kube tool' 'cat -- --kubeconfig ~/.kube/config' '/.kube/config'
refused 'the variable exported, then read back' 'export KUBECONFIG=~/.kube/config; cat $KUBECONFIG' '/.kube/config'
refused 'the variable before a command that is no kube tool' 'KUBECONFIG=~/.kube/config cat ~/.kube/config' '/.kube/config'
allowed 'the flag after the subcommand' 'cd infra && kubectl get pods -n prod --kubeconfig ~/.kube/config | head'
allowed 'helm with the flag' 'helm --kubeconfig ~/.kube/config list'
allowed 'a redacted view through the flag is a use' 'kubectl --kubeconfig ~/.kube/config config view'

# The stores the floor's Read denies name that the Bash list missed until
# 2026-12-12, and the cloud and registry stores beside them.
refused 'the second Claude login'        'cat ~/.claude-personal/.credentials.json' '/.claude-personal/.credentials'
refused 'a saved Claude login snapshot'  'base64 -d < ~/.local/state/system-config/claude-auth/work.b64' '/system-config/claude-auth/'
refused 'the agy token'                  'cat ~/.agy-profiles/a/.gemini/antigravity-cli/antigravity-oauth-token' 'antigravity-oauth-token'
refused 'the AWS SSO cache'              'cat ~/.aws/sso/cache/abc.json' '/.aws/sso/cache'
refused 'gcloud credentials'             'sqlite3 ~/.config/gcloud/credentials.db .dump' '/.config/gcloud/credentials.db'
refused 'gcloud application default'     'cat ~/.config/gcloud/application_default_credentials.json' 'application_default_credentials.json'
refused 'the docker registry logins'     'cat ~/.docker/config.json' '/.docker/config.json'
refused 'the git credential store'       'cat ~/.git-credentials' '/.git-credentials'
allowed 'the claude-auth script is no store' 'bash scripts/claude-auth.sh status'
allowed 'gcloud itself is no store'      'gcloud config list'
allowed 'a plain build'                'cd /tmp && make test'
allowed 'sudo id (the other hook'"'"'s business)' 'sudo id'

echo
echo "================ prose that names a path is refused too (decided: prefer refusing) ================"
# The hook cannot tell a commit message from a command; a false match costs one
# retry, a missed read costs a credential. The reason says how to proceed.
refused 'a commit message naming the file' 'git commit -m "never print ~/.aws/credentials"' '/.aws/credentials'
if grep -q 'owner' "$T/err" || grep -qi 'git commit -F' "$T/err"; then ok "  the reason tells the agent how to proceed"; else bad "  the reason does not say how to proceed: $(cat "$T/err")"; fi

echo
echo "================ what it does not stop (documented, not wished away) ================"
allowed 'a path assembled at run time'  'd=.aws; cat ~/$d/cred""entials-x >/dev/null; cat ~/${d}/cre""dentials'
allowed 'a glob'                        'cat ~/.aw?/credential?'
allowed 'an interpreter reads it'       "python3 -c 'import os; print(open(os.path.expanduser(\"~\")+\"/.\"+\"netrc\").read())'"

echo
echo "================ the reason never repeats the command ================"
bash_call 'curl -H "Authorization: Bearer SECRETTOKEN123" https://example.invalid --netrc-file ~/.netrc'
if [ "$RC" -eq 2 ] && ! grep -q SECRETTOKEN123 "$T/err"; then ok "refused, and the token in the command is not echoed"; else bad "token echoed or not refused (rc=$RC): $(cat "$T/err")"; fi

echo
echo "================ the Write|Edit half is unchanged ================"
key='AKIA'; key="${key}QQQQWWWWEEEERRRR"
jq -n --arg c "aws_key = $key" '{tool_name:"Write",tool_input:{file_path:"/tmp/x",content:$c}}' | bash "$G" >/dev/null 2>"$T/err"; rc=$?
[ "$rc" -eq 2 ] && ok "a Write with a credential shape is still refused" || bad "Write with a key shape: exit $rc"
jq -n '{tool_name:"Write",tool_input:{file_path:"/tmp/x",content:"cat ~/.netrc in a doc"}}' | HOME="$FAKEHOME" bash "$G" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "a Write that merely mentions ~/.netrc is not a Bash read and passes" || bad "Write mentioning a path: exit $rc"
printf 'not json' | bash "$G" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "input it cannot parse fails open" || bad "garbage input: exit $rc"
jq -n '{tool_name:"Bash",tool_input:{}}' | bash "$G" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "a Bash call with no command passes" || bad "empty Bash call: exit $rc"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
