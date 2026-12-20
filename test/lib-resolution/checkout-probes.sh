#!/usr/bin/env bash
# Three scripts that used to read only the environment for the checkout and
# then probe "/scripts/..." (review, 2026-12-13): they now ask the environment,
# then paths.env, and say so in one line when neither knows. Each runs as a
# copy with no lib/ beside it (what the deployed ~/.local/bin link looks like
# to a hand run), in a scratch HOME, so nothing real is read.
#
#   claude-session-start   ends 0 either way (a hook never fails the session);
#                          the line goes to stderr, stdout is session context
#   aws-credential-process exit 1 and the line
#   self-sync              exit 0 ("nothing synced"), the line names no checkout
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"
mkdir -p "$T/home" "$T/bare" "$T/checkout/scripts/lib" "$T/cwd"

# A checkout holding planted libs: each announces itself where the script can show it.
cat > "$T/checkout/scripts/lib/paths.sh" <<'LIB'
sc_load_paths() { SC_HIVE_DIR="/planted-hive-from-the-named-checkout"; }
LIB
cat > "$T/checkout/scripts/lib/secrets.sh" <<'LIB'
SECRETS_ENC="PLANTED-FROM-THE-NAMED-CHECKOUT"
secrets_load() { return 1; }
LIB
printf "SC_SYSTEM_REPO='%s'\n" "$T/checkout" > "$T/checkout.env"
: > "$T/empty.env"

run() {   # run <script> [args]: env -i, scratch HOME, cwd outside any repository, rc on the last line
  local s="$1"; shift
  ( cd "$T/cwd" && env -i PATH="$PATH" HOME="$T/home" USER=testuser ${RUN_ENV[@]+"${RUN_ENV[@]}"} bash "$T/bare/$s" "$@" </dev/null 2>"$T/err"; echo "rc=$?" ) > "$T/out"
}

cp "$W/scripts/claude-session-start.sh" "$T/bare/claude-session-start.sh"
echo "== claude-session-start =="
RUN_ENV=(SC_PATHS_ENV="$T/checkout.env"); run claude-session-start.sh
says "paths.env names the checkout: its paths.sh is used" "$(cat "$T/out")" "planted-hive-from-the-named-checkout"
RUN_ENV=(SC_PATHS_ENV="$T/empty.env" SC_SYSTEM_REPO="$T/checkout"); run claude-session-start.sh
says "the environment names it: its paths.sh is used" "$(cat "$T/out")" "planted-hive-from-the-named-checkout"
RUN_ENV=(SC_PATHS_ENV="$T/empty.env"); run claude-session-start.sh
says "neither: the hook still ends 0" "$(cat "$T/out")" "rc=0"
says "... with one clear line on stderr" "$(cat "$T/err")" "no scripts/lib beside it and no checkout known"
saysnt "... and none of it on stdout (that is session context)" "$(cat "$T/out")" "no checkout known"

cp "$W/scripts/aws-credential-process.sh" "$T/bare/aws-credential-process.sh"
echo "== aws-credential-process =="
RUN_ENV=(SC_PATHS_ENV="$T/checkout.env"); run aws-credential-process.sh
says "paths.env names the checkout: its secrets.sh is used" "$(cat "$T/err")" "PLANTED-FROM-THE-NAMED-CHECKOUT"
RUN_ENV=(SC_PATHS_ENV="$T/empty.env" SC_SYSTEM_REPO="$T/checkout"); run aws-credential-process.sh
says "the environment names it: its secrets.sh is used" "$(cat "$T/err")" "PLANTED-FROM-THE-NAMED-CHECKOUT"
RUN_ENV=(SC_PATHS_ENV="$T/empty.env"); run aws-credential-process.sh
says "neither: exit 1" "$(cat "$T/out")" "rc=1"
says "... and the one line says what to set" "$(cat "$T/err")" "cannot locate scripts/lib/secrets.sh (set SC_SYSTEM_REPO"

echo "== self-sync =="
mkdir -p "$T/notrepo"
printf "SC_SYSTEM_REPO='%s'\n" "$T/notrepo" > "$T/notrepo.env"
cp "$W/scripts/self-sync.sh" "$T/bare/self-sync.sh"; cp -R "$W/scripts/lib" "$T/bare/lib"
RUN_ENV=(SC_PATHS_ENV="$T/notrepo.env"); run self-sync.sh
says "paths.env names the checkout: it is the one looked at" "$(cat "$T/out")" "no git checkout at $T/notrepo"
RUN_ENV=(SC_PATHS_ENV="$T/empty.env"); run self-sync.sh
says "neither: one line that names no path" "$(cat "$T/out")" "no checkout known (set SC_SYSTEM_REPO"
says "... and exit 0 (a switch goes on)" "$(cat "$T/out")" "rc=0"
saysnt "... without probing '/.git'" "$(cat "$T/out")" "no git checkout at  "

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
