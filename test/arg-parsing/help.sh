#!/usr/bin/env bash
# `--help` answers and does nothing else, and an unknown flag is refused.
# Until 2026-12-27 seven commands took no notice of it: tools-update ran the
# whole update, sync-ssh-keys restored keys and rewrote authorized_keys,
# secrets-init made an age key, secrets-edit opened the editor, and
# generate-mcp-config and mcp-auth-warm took "--help" for a hostname.
#
# Each command runs with a scratch HOME, no paths.env and a PATH whose tools
# that could act (open, osascript, defaults, security, curl, git, nix, age ...)
# are recording stubs. The test is what it left behind, not only what it said:
# no file in HOME and no stub called.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

mkdir -p "$T/bin"
for t in open osascript defaults security curl git nix age age-keygen launchctl codesign uv npm npx claude codex nvim sudo; do
  printf '#!/bin/sh\necho "%s $*" >> "%s/called"\nexit 1\n' "$t" "$T" > "$T/bin/$t"; chmod +x "$T/bin/$t"
done

run() {   # run <shell> <script> [arg ...]: out, rc; a fresh HOME each time
  local sh="$1" s="$2"; shift 2
  rm -rf "${T:?}/home" "$T/called"; mkdir -p "$T/home" "$T/tmp"
  out="$(cd "$T" && env -i HOME="$T/home" USER=testuser TMPDIR="$T/tmp" PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    SC_PATHS_ENV="$T/none.env" EDITOR="$T/bin/nvim" "$sh" "$W/scripts/$s.sh" "$@" </dev/null 2>&1)"; rc=$?
}
untouched() { [ -z "$(find "$T/home" "$T/tmp" -mindepth 1 2>/dev/null | head -1)" ] && [ ! -e "$T/called" ]; }

# helps <shell> <script> <word the text must hold> [leading args ...]
helps() {
  local sh="$1" s="$2" word="$3" flag; shift 3
  for flag in --help -h; do
    run "$sh" "$s" "$@" "$flag"
    case "$out" in *"$word"*) [ "$rc" -eq 0 ] ;; *) false ;; esac \
      && ok "$s${1:+ <args>} $flag prints its use" || bad "$s${1:+ <args>} $flag: rc=$rc, said: $(printf '%s' "$out" | head -2)"
    untouched && ok "$s${1:+ <args>} $flag leaves nothing behind" \
      || bad "$s${1:+ <args>} $flag acted: $(cat "$T/called" 2>/dev/null | head -3; find "$T/home" "$T/tmp" -mindepth 1 | head -3)"
  done
}
refuses() {   # refuses <script> <args ...>
  local s="$1"; shift
  run bash "$s" "$@"
  [ "$rc" -eq 2 ] && ok "$s refuses: $*" || bad "$s took $* (rc=$rc): $(printf '%s' "$out" | head -2)"
  untouched && ok "$s $* leaves nothing behind" || bad "$s $* acted: $(cat "$T/called" 2>/dev/null | head -3)"
}

helps bash secrets-init Usage
helps bash secrets-edit Usage
helps bash secrets-doctor Usage
helps bash sync-ssh-keys Usage
helps bash tools-update Usage
helps bash tools-update Usage testhost          # as the alias calls it
helps bash generate-mcp-config Usage
helps bash generate-mcp-config Usage testhost personal /dev/null
helps bash mcp-auth-warm Usage
helps bash chrome-ua-update Usage
helps bash grant-fda Usage
helps bash remote-access Usage
helps bash remote-access Usage add-key
helps /bin/bash remote-access Usage sessions
helps /bin/bash remote-access Usage approvals watch
helps bash remote-access Usage approver add
helps bash privacy Usage
helps bash privacy Usage grant
helps bash identity-install Usage
helps bash identity-run Usage
helps bash tmux-server-start Usage
helps bash nix-switch --no-update               # its header is its help
helps /bin/bash nix-switch --no-update          # before a Mac's first switch
helps /bin/bash bootstrap --status

refuses secrets-init --force
refuses secrets-edit --sett A=B
refuses secrets-doctor extra
refuses sync-ssh-keys --chekc
refuses tools-update testhost --quick
refuses generate-mcp-config --dry-run
refuses mcp-auth-warm --all
refuses chrome-ua-update --forse
refuses privacy --opne
refuses privacy clean now
refuses identity-install --chekc
refuses identity-run --detach x y
refuses tmux-server-start --force
refuses bootstrap --init --dry-run              # only the first was read, and --init ran
refuses bootstrap --status extra
refuses remote-access sessions --jsn
refuses remote-access pears
refuses remote-access approvals wtach
refuses remote-access approver add          # needs a NAME
refuses remote-access approver add my.phone
refuses remote-access approvals watch --key=short

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
