#!/usr/bin/env bash
#
# uv_tools_reclaim (scripts/lib/uv-tools.sh): a uv tool environment that a
# `sudo` run left partly root-owned is handed back before tools-update installs
# or upgrades anything, and a read-only entry is made writable again
# (2026-11-04: 41 root-owned __pycache__ entries blocked every pymobiledevice3
# reinstall for nine days).
#
# A test cannot create a root-owned file without root, so the "another user
# owns it" cases pretend the caller is someone else (UV_TOOLS_USER) and replace
# sudo with a stub (UV_TOOLS_SUDO) that records what it was asked to run.
# Everything lives in a scratch directory; nothing touches ~/.local/share/uv.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
REPO="$PWD"

SCR="$(mktemp -d "${TMPDIR:-/tmp}/uv-reclaim.XXXXXX")"
trap '/bin/chmod -R u+w "$SCR" 2>/dev/null; rm -rf "$SCR"' EXIT
# shellcheck source=/dev/null
. "$REPO/scripts/lib/uv-tools.sh"

fails=0; passes=0
ok()   { passes=$((passes + 1)); printf '  ok    %s\n' "$1"; }
fail() { fails=$((fails + 1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; }

mkenv() {   # a minimal tool environment shaped like the broken one
  rm -rf "$SCR/tools"
  mkdir -p "$SCR/tools/pymobiledevice3/lib/python3.13/site-packages/uvicorn/loops/__pycache__"
  : > "$SCR/tools/pymobiledevice3/lib/python3.13/site-packages/uvicorn/loops/__pycache__/x.pyc"
}

cat > "$SCR/sudo-ok" <<EOF
#!/bin/sh
echo "\$*" >> "$SCR/sudo.calls"
exit 0
EOF
cat > "$SCR/sudo-refused" <<EOF
#!/bin/sh
echo "\$*" >> "$SCR/sudo.calls"
exit 1
EOF
chmod +x "$SCR/sudo-ok" "$SCR/sudo-refused"

echo "1. a tree that is already the user's costs nothing"
mkenv; rm -f "$SCR/sudo.calls"
out="$(UV_TOOLS_SUDO="$SCR/sudo-ok" uv_tools_reclaim "$SCR/tools")"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && [ ! -f "$SCR/sudo.calls" ] \
  && ok "silent, exit 0, sudo never called" || fail "rc=$rc out=$out"

echo "2. entries another user owns are reclaimed through sudo -n"
mkenv; rm -f "$SCR/sudo.calls"
out="$(UV_TOOLS_USER=nobody UV_TOOLS_SUDO="$SCR/sudo-ok" uv_tools_reclaim "$SCR/tools")"; rc=$?
[ "$rc" -eq 0 ] && ok "exit 0" || fail "rc=$rc"
grep -q -- "-n /usr/sbin/chown -R nobody $SCR/tools" "$SCR/sudo.calls" 2>/dev/null \
  && ok "it ran sudo -n chown -R <user> <tool dir>, nothing else" || fail "sudo calls: $(cat "$SCR/sudo.calls" 2>/dev/null)"
printf '%s' "$out" | grep -q "reclaimed" && ok "and said so" || fail "no line" "$out"

echo "3. sudo refused: a WARNING with the exact fix, and exit 1"
mkenv; rm -f "$SCR/sudo.calls"
out="$(UV_TOOLS_USER=nobody UV_TOOLS_SUDO="$SCR/sudo-refused" uv_tools_reclaim "$SCR/tools")"; rc=$?
[ "$rc" -eq 1 ] && ok "exit 1" || fail "rc=$rc"
printf '%s' "$out" | grep -q "WARNING: .* next nix-switch .* or now: sudo chown -R nobody '$SCR/tools'" \
  && ok "the warning names the command" || fail "wording" "$out"

echo "4. a read-only entry is made writable, so the tree can be replaced"
mkenv
/bin/chmod 555 "$SCR/tools/pymobiledevice3/lib/python3.13/site-packages/uvicorn/loops/__pycache__"
if rm -rf "$SCR/tools/pymobiledevice3" 2>/dev/null; then fail "the fixture was not read-only"; fi
out="$(UV_TOOLS_SUDO="$SCR/sudo-ok" uv_tools_reclaim "$SCR/tools")"; rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "writable again" && ok "reported and fixed" || fail "rc=$rc" "$out"
rm -rf "$SCR/tools/pymobiledevice3" 2>/dev/null && [ ! -e "$SCR/tools/pymobiledevice3" ] \
  && ok "the environment can now be removed" || fail "still not removable"

echo "5. no tool directory is not an error"
out="$(uv_tools_reclaim "$SCR/missing")"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "silent, exit 0" || fail "rc=$rc out=$out"

echo "6. uv_last_error keeps uv's own reason"
err="$(uv_last_error $'Resolved 91 packages in 43ms\n\nerror: failed to remove directory `/x/lib`: Permission denied (os error 13)\n')"
printf '%s' "$err" | grep -q "Permission denied" && ok "the reason is in the warning" || fail "lost it" "$err"

echo
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
