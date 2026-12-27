#!/usr/bin/env bash
# Every claude-tcc run, and every status-line refresh, leaves the BUNDLE's
# name as the most recent lookup of the Claude Code binary.
#
# ClaudeCode.app/Contents/MacOS/claude is a hardlink to versions/<x.y.z>, and
# macOS tells a thread that has looked neither name up itself the name of the
# most recent lookup by anyone -- which is what a TCC prompt is named after
# ("2.1.283" instead of "Claude Code"). The measurement is in the comment
# beside the trap in scripts/claude-tcc.sh and in vnode-name.py here.
#
# This is observed through the real kernel, not a stub: the fixture "version"
# is a copy of a bash Mach-O (so the running process's executable IS the
# fixture file; a script's would be its interpreter), hardlinked into a
# scratch ClaudeCode.app by claude-tcc itself, started through the bundle
# path and parked on a fifo. It must not be /bin/bash or any other system
# binary: macOS launch constraints kill a copy of one run from elsewhere
# (measured: a copy of /bin/sleep died with SIGKILL), so the Nix bash on PATH
# is used and the suite SKIPS when there is none.
# Nothing touches the real ~/.local/share/claude: CLAUDE_TCC_ROOT is scratch,
# `codesign` is a stub, and CLAUDE_TCC_DB names an absent file.
#
#   bash test/claude-tcc/last-lookup.sh
#
# TCC_UNDER_TEST / SL_UNDER_TEST run it against another copy of either script
# (the fails-first proof ran it against the pre-change ones).
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TCC="${TCC_UNDER_TEST:-$W/scripts/claude-tcc.sh}"
# Run from a tmux pane, the status line would ask that server for the pane's
# size and print its short form.
unset TMUX TMUX_PANE
SL="${SL_UNDER_TEST:-$W/scripts/claude-statusline.sh}"
PROBE="$W/test/claude-tcc/vnode-name.py"
# Physical path: the kernel reports /private/var/..., mktemp answers /var/...
T="$(cd "$(mktemp -d)" && /bin/pwd -P)"
SLEEPER=""
trap '[ -n "$SLEEPER" ] && kill "$SLEEPER" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

mkdir -p "$T/bin" "$T/cs" "$T/home" "$T/root/versions"
# Everything here is about ANTHROPIC'S hardlinked bundle, the fallback: a file
# where bundles/ would be keeps claude-tcc from making a per-version one.
: > "$T/root/bundles"
export HOME="$T/home" CLAUDE_TCC_ROOT="$T/root" CLAUDE_TCC_DB="$T/no-tcc.db" CLAUDE_TCC_NO_OPEN=1
# shellcheck source=guard.sh
. "$(dirname "${BASH_SOURCE[0]}")/guard.sh"
guard_claude_root "$CLAUDE_TCC_ROOT" "$HOME/.local/share/claude"
skip() { echo "  SKIP  $1"; echo "0 passed, 0 failed (skipped)"; exit 77; }
FIXTURE=""
IFS=: read -r -a _dirs <<<"$PATH"
for d in "${_dirs[@]}"; do
  case "$d" in /bin|/usr/bin|/sbin|/usr/sbin|"") continue ;; esac
  [ -x "$d/bash" ] && { FIXTURE="$d/bash"; break; }
done
[ -n "$FIXTURE" ] || skip "no non-system bash on PATH to use as the fixture executable"
/bin/cp "$(/usr/bin/python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$FIXTURE")" "$T/root/versions/1.0.0"
ln -s "$T/root/versions/1.0.0" "$T/bin/claude"
VER="$T/root/versions/1.0.0"
BUNDLE="$T/root/ClaudeCode.app/Contents/MacOS/claude"

# The stub answers with Anthropic's requirement only while $T/genuine exists,
# so an unverifiable bundle is one rm away (the same seam as launch-exec.sh).
cat > "$T/cs/codesign" <<EOF
#!/bin/sh
[ -f "$T/genuine" ] || { echo "code object is not signed at all" >&2; exit 1; }
printf 'designated => identifier "com.anthropic.claude-code" and anchor apple generic and certificate leaf[subject.OU] = Q6L2SF6YDW\n'
EOF
chmod 755 "$T/cs/codesign"
: > "$T/genuine"
export PATH="$T/cs:$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"

bash "$TCC" refresh >/dev/null 2>&1
if [ "$(/usr/bin/stat -f %i "$BUNDLE" 2>/dev/null)" != "$(/usr/bin/stat -f %i "$VER")" ]; then
  echo "setup: claude-tcc refresh did not hardlink the fixture bundle"; exit 1
fi
mkfifo "$T/hold"
"$BUNDLE" --norc --noprofile -c 'read -r _ < "$1"' _ "$T/hold" &
SLEEPER=$!
/bin/sleep 0.3
kill -0 "$SLEEPER" 2>/dev/null || skip "the fixture executable did not stay running"

# name_after <command...>: the name an unpinned thread is told once the
# version name has been made the most recent and <command> has run. Three
# trials; the answer is BUNDLE or VERSION only when all three agree.
name_after() {
  local out seen=""
  for _ in 1 2 3; do
    out="$(/usr/bin/python3 "$PROBE" "$SLEEPER" "$VER" -- "$@")"
    case "$out" in
      "$BUNDLE") seen="$seen B" ;;
      "$VER")    seen="$seen V" ;;
      *)         seen="$seen ?($out)" ;;
    esac
  done
  case "$seen" in
    " B B B") echo BUNDLE ;;
    " V V V") echo VERSION ;;
    *)        echo "MIXED:$seen" ;;
  esac
}
expect() {  # expect <label> <want> <command...>
  local label="$1" want="$2" got; shift 2
  got="$(name_after "$@")"
  if [ "$got" = "$want" ]; then ok "$label"; else bad "$label (want $want, got $got)"; fi
}

echo "================ the seam: the kernel behaviour this rests on ================"
# If either of these fails the machine does not behave as measured (another
# filesystem, another macOS), and every row below would be meaningless.
base="$(name_after /usr/bin/true)"
flip="$(name_after /usr/bin/stat -f %i "$BUNDLE")"
if [ "$base" != VERSION ] || [ "$flip" != BUNDLE ]; then
  skip "this kernel does not report the most recent hardlink name (baseline $base, after a bundle stat $flip)"
fi
ok "after the version path is looked up, the version name is reported"
ok "one stat of the bundle path is enough to change it"

echo
echo "================ claude-tcc leaves the bundle's name on every subcommand ================"
expect "refresh"                                   BUNDLE bash "$TCC" refresh
expect "path --refresh (verified bundle)"          BUNDLE bash "$TCC" path --refresh
expect "path"                                      BUNDLE bash "$TCC" path
# The shape `pending` runs on every switch: path_keyed_rows resolves `claude`
# last, and the resolve's `[ -L ]` walk ends on versions/<x.y.z>.
expect "status --porcelain (what pending runs)"    BUNDLE bash "$TCC" status --porcelain
expect "status"                                    BUNDLE bash "$TCC" status
expect "prune"                                     BUNDLE bash "$TCC" prune
rm -f "$T/genuine"
# Unverifiable: both path forms end on resolve_claude before answering.
expect "path --refresh (unverifiable bundle)"      BUNDLE bash "$TCC" path --refresh
expect "path (unverifiable bundle)"                BUNDLE bash "$TCC" path
: > "$T/genuine"

echo
echo "================ the trap changes no answer and no exit status ================"
out="$(bash "$TCC" path --refresh 2>/dev/null)"
if [ "$out" = "$BUNDLE" ]; then ok "path --refresh still prints the bundle and nothing else"
else bad "path --refresh still prints the bundle and nothing else (got '$out')"; fi
PATH="$T/cs:/usr/bin:/bin" bash "$TCC" path >/dev/null 2>&1; rc=$?
# With no `claude` on PATH but a verified bundle, `path` answers the bundle.
if [ "$rc" -eq 0 ]; then ok "path with no claude on PATH still exits 0"; else bad "path with no claude on PATH still exits 0 (rc $rc)"; fi
rm -f "$T/genuine"
PATH="$T/cs:/usr/bin:/bin" bash "$TCC" path >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 1 ]; then ok "path with nothing to run still exits 1"; else bad "path with nothing to run still exits 1 (rc $rc)"; fi
: > "$T/genuine"
bash "$TCC" bogus >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "an unknown subcommand still exits 2"; else bad "an unknown subcommand still exits 2 (rc $rc)"; fi

echo
echo "================ the status line re-asserts it on every refresh ================"
printf '{}' > "$T/payload.json"
expect "one status-line refresh leaves the bundle's name" BUNDLE \
  /bin/sh -c 'exec bash "$1" < "$2"' _ "$SL" "$T/payload.json"
line="$(bash "$SL" < "$T/payload.json" | head -1)"
case "$line" in *claude*) ok "and still prints its first row" ;; *) bad "and still prints its first row (got '$line')" ;; esac

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
