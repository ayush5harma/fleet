#!/usr/bin/env bash
# Exercises the lifecycle against a local bare origin.  No user worktree,
# credential or network endpoint is touched.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIFECYCLE="$ROOT/scripts/agent-worktree-lifecycle.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok() { printf 'ok - %s\n' "$1"; PASS=$((PASS + 1)); }
bad() { printf 'not ok - %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

mkdir -p "$T/bin"
printf '#!/usr/bin/env bash\nexit "${SCAN_EXIT:-0}"\n' > "$T/bin/gitleaks"; chmod +x "$T/bin/gitleaks"
git init --bare "$T/origin.git" >/dev/null
git clone "$T/origin.git" "$T/primary" >/dev/null 2>&1
git -C "$T/primary" config user.email test@example.invalid
git -C "$T/primary" config user.name test
printf 'seed\n' > "$T/primary/README"
git -C "$T/primary" add README && git -C "$T/primary" commit -m seed >/dev/null
git -C "$T/primary" branch -M main && git -C "$T/primary" push -u origin main >/dev/null
git -C "$T/primary" worktree add -b agent/close "$T/agent" >/dev/null
git -C "$T/agent" config user.email test@example.invalid
git -C "$T/agent" config user.name test
printf 'node_modules/\n' > "$T/agent/.gitignore"
printf '{"name":"lifecycle-test","version":"1.0.0"}\n' > "$T/agent/package.json"
printf '{"name":"lifecycle-test","lockfileVersion":3}\n' > "$T/agent/package-lock.json"
git -C "$T/agent" add .gitignore package.json package-lock.json && git -C "$T/agent" commit -m ignore >/dev/null

bash "$LIFECYCLE" begin "$T/agent" >/dev/null
printf '{"cwd":"%s","session_id":"session-a"}' "$T/agent" | bash "$LIFECYCLE" register
printf 'change\n' >> "$T/agent/README"
mkdir "$T/agent/node_modules"; printf x > "$T/agent/node_modules/cache"
printf '{"cwd":"%s","session_id":"session-a","reason":"prompt_input_exit"}' "$T/agent" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ ! -d "$T/agent" ] && ok 'remote-verified session removes its worktree' || bad 'eligible worktree remains'
git --git-dir="$T/origin.git" show-ref --verify --quiet refs/heads/agent/close && ok 'saved branch reached origin' || bad 'branch was not pushed'

git -C "$T/primary" worktree add -b agent/keep "$T/keep" >/dev/null
git -C "$T/keep" config user.email test@example.invalid
git -C "$T/keep" config user.name test
printf 'local/\n' > "$T/keep/.gitignore"
git -C "$T/keep" add .gitignore && git -C "$T/keep" commit -m ignore >/dev/null
bash "$LIFECYCLE" begin "$T/keep" >/dev/null
printf '{"cwd":"%s","session_id":"session-b"}' "$T/keep" | bash "$LIFECYCLE" register
mkdir "$T/keep/local"; printf keep > "$T/keep/local/data"
printf '{"cwd":"%s","session_id":"session-b","reason":"prompt_input_exit"}' "$T/keep" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -d "$T/keep" ] && [ -f "$T/keep/local/data" ] && ok 'unknown ignored data leaves the worktree intact' || bad 'ignored data was removed'

git -C "$T/primary" worktree add -b agent/other "$T/other" >/dev/null
bash "$LIFECYCLE" begin "$T/other" >/dev/null
printf '{"cwd":"%s","session_id":"session-c"}' "$T/other" | bash "$LIFECYCLE" register
[ "$(sed -n '1p' "$(git -C "$T/keep" rev-parse --git-path system-config-agent-worktree-session)")" = session-b ] && [ "$(sed -n '1p' "$(git -C "$T/other" rev-parse --git-path system-config-agent-worktree-session)")" = session-c ] && ok 'worktree session markers do not share state' || bad 'worktree marker leaked to another worktree'
printf '{"cwd":"%s","session_id":"session-d","reason":"prompt_input_exit"}' "$T/other" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -d "$T/other" ] && ok 'a different session cannot remove an active worktree' || bad 'wrong session removed worktree'

printf '{"cwd":"%s","session_id":"session-d"}' "$T/other" | bash "$LIFECYCLE" register
printf '{"cwd":"%s","session_id":"session-c","reason":"logout"}' "$T/other" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -d "$T/other" ] && [ "$(sed -n '1p' "$(git -C "$T/other" rev-parse --git-path system-config-agent-worktree-session)")" = conflicted ] && ok 'overlapping sessions disable automatic close for both' || bad 'first session removed an overlapping worktree'

git -C "$T/primary" worktree add -b agent/concurrent "$T/concurrent" >/dev/null
bash "$LIFECYCLE" begin "$T/concurrent" >/dev/null
printf '{"cwd":"%s","session_id":"parallel-a"}' "$T/concurrent" | bash "$LIFECYCLE" register & first_register=$!
printf '{"cwd":"%s","session_id":"parallel-b"}' "$T/concurrent" | bash "$LIFECYCLE" register & second_register=$!
wait "$first_register" "$second_register"
printf '{"cwd":"%s","session_id":"parallel-a","reason":"logout"}' "$T/concurrent" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -d "$T/concurrent" ] && [ "$(sed -n '1p' "$(git -C "$T/concurrent" rev-parse --git-path system-config-agent-worktree-session)")" = conflicted ] && ok 'concurrent starts cannot leave one apparent owner' || bad 'parallel start left one closing owner'

git -C "$T/primary" worktree add -b agent/registering "$T/registering" >/dev/null
bash "$LIFECYCLE" begin "$T/registering" >/dev/null
printf '{"cwd":"%s","session_id":"registering-session"}' "$T/registering" | bash "$LIFECYCLE" register
registration_lock="$(git -C "$T/registering" rev-parse --git-path agent-worktree-register.lock)"
mkdir "$registration_lock"
printf '{"cwd":"%s","session_id":"registering-session","reason":"logout"}' "$T/registering" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -d "$T/registering" ] && ok 'active registration lock blocks removal' || bad 'close removed a registering worktree'
rmdir "$registration_lock"

printf '{"cwd":"%s","session_id":"session-c","reason":"clear"}' "$T/other" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -d "$T/other" ] && ok 'a non-closing session event does not remove a worktree' || bad 'a turn event removed worktree'

git -C "$T/primary" worktree add -b agent/scan "$T/scan" >/dev/null
bash "$LIFECYCLE" begin "$T/scan" >/dev/null
printf '{"cwd":"%s","session_id":"scan-session"}' "$T/scan" | bash "$LIFECYCLE" register
printf 'scan candidate\n' >> "$T/scan/README"
printf '{"cwd":"%s","session_id":"scan-session","reason":"logout"}' "$T/scan" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 SCAN_EXIT=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -d "$T/scan" ] && ! git --git-dir="$T/origin.git" show-ref --verify --quiet refs/heads/agent/scan && ok 'failed secret scan keeps the worktree local' || bad 'failed scan closed worktree'

queue="$T/cache/system-config/agent-worktree-close"
mkdir -p "$queue"
generation="$(sed -n 's/^generation=//p' "$(git -C "$T/scan" rev-parse --git-path system-config-agent-worktree-session)")"
printf '{"cwd":"%s","session_id":"scan-session","reason":"logout","_agent_worktree_generation":"%s"}' "$T/scan" "$generation" > "$queue/event.resumed"
printf '{"cwd":"%s","session_id":"scan-session"}' "$T/scan" | bash "$LIFECYCLE" register
XDG_CACHE_HOME="$T/cache" SCAN_EXIT=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close-worker "$queue/event.resumed" >/dev/null
[ -d "$T/scan" ] && ok 'a resumed session cancels its queued close' || bad 'queued close removed a resumed session'

git -C "$T/primary" worktree add -b agent/no-lock "$T/no-lock" >/dev/null
printf 'node_modules/\n' > "$T/no-lock/.gitignore"
git -C "$T/no-lock" add .gitignore && git -C "$T/no-lock" commit -m ignore >/dev/null
bash "$LIFECYCLE" begin "$T/no-lock" >/dev/null
printf '{"cwd":"%s","session_id":"no-lock-session"}' "$T/no-lock" | bash "$LIFECYCLE" register
mkdir "$T/no-lock/node_modules"; printf irreplaceable > "$T/no-lock/node_modules/data"
printf '{"cwd":"%s","session_id":"no-lock-session","reason":"logout"}' "$T/no-lock" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -f "$T/no-lock/node_modules/data" ] && ok 'node_modules without a tracked lockfile stays local' || bad 'unproven dependency tree was removed'

REAL_GIT="$(command -v git)"
export REAL_GIT
cat > "$T/bin/git" <<'EOF'
#!/usr/bin/env bash
[ -n "${NETWORK_ENV_LOG:-}" ] && printf '%s|%s\n' "${GIT_TERMINAL_PROMPT:-}" "${GIT_SSH_COMMAND:-}" >> "$NETWORK_ENV_LOG"
case " $* " in
  *" push "*) [ "${BLOCK_NETWORK_GIT:-}" = push ] && exit 1 ;;
  *" ls-remote --heads "*)
    if [ "${BLOCK_NETWORK_GIT:-}" = mismatch ]; then
      printf '0000000000000000000000000000000000000000\trefs/heads/agent/mismatch\n'
      exit 0
    fi ;;
esac
exec "$REAL_GIT" "$@"
EOF
chmod +x "$T/bin/git"

git -C "$T/primary" worktree add -b agent/push "$T/push" >/dev/null
bash "$LIFECYCLE" begin "$T/push" >/dev/null
printf '{"cwd":"%s","session_id":"push-session"}' "$T/push" | bash "$LIFECYCLE" register
printf 'push candidate\n' >> "$T/push/README"
printf '{"cwd":"%s","session_id":"push-session","reason":"logout"}' "$T/push" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 BLOCK_NETWORK_GIT=push NETWORK_ENV_LOG="$T/network-env" PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -d "$T/push" ] && ! git --git-dir="$T/origin.git" show-ref --verify --quiet refs/heads/agent/push && ok 'failed push keeps the worktree local' || bad 'failed push closed worktree'
grep -q '^0|.*BatchMode=yes.*ConnectTimeout=15' "$T/network-env" && ok 'network Git cannot prompt for credentials' || bad 'network Git allowed an interactive prompt'

git -C "$T/primary" worktree add -b agent/mismatch "$T/mismatch" >/dev/null
bash "$LIFECYCLE" begin "$T/mismatch" >/dev/null
printf '{"cwd":"%s","session_id":"mismatch-session"}' "$T/mismatch" | bash "$LIFECYCLE" register
printf '{"cwd":"%s","session_id":"mismatch-session","reason":"logout"}' "$T/mismatch" | AGENT_WORKTREE_LIFECYCLE_SYNC=1 BLOCK_NETWORK_GIT=mismatch PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
[ -d "$T/mismatch" ] && git --git-dir="$T/origin.git" show-ref --verify --quiet refs/heads/agent/mismatch && ok 'remote OID mismatch leaves the worktree intact' || bad 'remote mismatch removed worktree'

printf '{"cwd":"%s","session_id":"scan-session","reason":"logout"}' "$T/scan" | XDG_CACHE_HOME="$T/cache" SCAN_EXIT=1 PATH="$T/bin:$PATH" bash "$LIFECYCLE" close >/dev/null
for ((attempt=0; attempt<40; attempt++)); do
  [ -f "$T/cache/system-config/agent-worktree-close/close.log" ] && grep -q 'secret scan failed' "$T/cache/system-config/agent-worktree-close/close.log" && break
  sleep 0.2
done
log="$T/cache/system-config/agent-worktree-close/close.log"
if [ -f "$log" ] && grep -q 'secret scan failed' "$log" && [ "$(stat -f %Lp "$log")" = 600 ]; then
  ok 'async failure is recorded in a private log'
else
  [ -f "$log" ] && cat "$log" >&2
  bad 'async failure was not logged privately'
fi

printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "$AGY_LOG"\ncat >/dev/null\n' > "$T/bin/agent-worktree-lifecycle"; chmod +x "$T/bin/agent-worktree-lifecycle"
printf '#!/usr/bin/env bash\nexit "${AGY_EXIT:-0}"\n' > "$T/bin/agy"; chmod +x "$T/bin/agy"
AGY_LOG="$T/agy-ok.log" PATH="$T/bin:$PATH" AGY_EXIT=0 bash "$ROOT/scripts/agy-session-run.sh" "$T/primary"
grep -qx close "$T/agy-ok.log" && ok 'agy zero exit requests lifecycle close' || bad 'agy zero exit did not close'
AGY_LOG="$T/agy-fail.log" PATH="$T/bin:$PATH" AGY_EXIT=7 bash "$ROOT/scripts/agy-session-run.sh" "$T/primary" || rc=$?
[ "${rc:-0}" -eq 7 ] && ! grep -qx close "$T/agy-fail.log" && ok 'agy nonzero exit keeps lifecycle untouched' || bad 'agy nonzero exit closed or changed status'

printf '%d checks, %d failures\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
