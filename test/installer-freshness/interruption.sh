#!/usr/bin/env bash
# 2026-09-23: interruption must stop a downloader's child, not only its queued
# shell. This fixture blocks image verification in a child process and checks
# that both Bash 3.2 and the Nix Bash leave no running child or queue scratch.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FI="$W/scripts/fetch-installers.sh"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home/.local/bin" "$T/tmp" "$T/cache"
dd if=/dev/zero of="$T/source.dmg" bs=1048576 count=2 >/dev/null 2>&1
cat >"$T/manifest.json" <<JSON
{"apps":{"ScratchHost/Block.dmg":{"resolver":"file","path":"$T/source.dmg"}}}
JSON
cat >"$T/home/.local/bin/hdiutil" <<'SH'
#!/bin/bash
/bin/sleep 300 &
printf '%s\n' "$!" >"$TEST_CHILD_PID"
wait "$!"
SH
chmod +x "$T/home/.local/bin/hdiutil"

for shell in /bin/bash "$(command -v bash)"; do
  [ -x "$shell" ] || continue
  : >"$T/child.pid"
  HOME="$T/home" TMPDIR="$T/tmp" TEST_CHILD_PID="$T/child.pid" \
    "$shell" "$FI" --auto --no-manual --host ScratchHost \
      "$T/manifest.json" "$T/cache" >"$T/output" 2>&1 &
  fetch_pid=$!
  child_pid=""
  for ((i=0; i<100; i++)); do
    child_pid=$(cat "$T/child.pid")
    [ -n "$child_pid" ] && break
    sleep 0.1
  done
  if [ -z "$child_pid" ]; then
    kill "$fetch_pid" 2>/dev/null || true
    wait "$fetch_pid" 2>/dev/null || true
    echo "FAIL $shell: verifier never started"
    cat "$T/output"
    exit 1
  fi
  kill -TERM "$fetch_pid"
  wait "$fetch_pid" 2>/dev/null || true
  state=$(/bin/ps -p "$child_pid" -o stat= 2>/dev/null || true)
  case "$state" in
    ""|Z*) ;;
    *) echo "FAIL $shell: child $child_pid still running ($state)"; exit 1 ;;
  esac
  if find "$T/tmp" -maxdepth 1 -name 'fetch-installers.*' -print | /usr/bin/grep -q .; then
    echo "FAIL $shell: queue scratch remains"; exit 1
  fi
  echo "PASS $shell: downloader child stopped and scratch removed"
done
