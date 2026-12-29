#!/usr/bin/env bash
# scripts/google-photos-mcp-install.sh: the third-party Google Photos server is
# fetched at ONE commit and installed from its own lockfile, without the extras
# that carry a browser-login dependency, and only on a host whose own registry
# (the one the switch links into its home) declares it.
#
# Offline, with stub `git` and `uv` that record their arguments. Nothing is
# cloned, nothing is installed, and the real project is never run: what is
# asserted is the DECISION the script takes (what it fetches, what it asks uv
# for, what it leaves behind on each failure), which is all a stub can prove.
# That the real `uv sync --frozen` succeeds on this lockfile is not proved here.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$W/scripts/google-photos-mcp-install.sh"
COMMIT=bd36ca8e1b10bc66a089bbc351acb53677933b99
# The host names here are invented: no registry reads them.
PERSONAL_HOST=testhost
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# The registries a Mac may have in its home: what a personal Mac folds (the
# shared file and its role's layer, which is where the server is declared),
# the shared file alone (any Mac without that layer), and a copy whose entry
# is gated to a role, for the gates the installer still honours.
# shellcheck source=test/lib/mcp-registry.sh
. "$W/test/lib/mcp-registry.sh"
ROLE_REG="$T/reg-personal.json"; layered_registry "$ROLE_REG" "$W/hosts/roles/personal.mcp-registry.json"
REG_SHARED="$W/mcp-registry.json"
REG_GATED="$T/reg-gated.json"; jq '(.servers[] | select(.id == "google-photos")).role = "personal"' "$ROLE_REG" > "$REG_GATED"
REG_HOSTED="$T/reg-hosted.json"; jq '(.servers[] | select(.id == "google-photos")).host = "testhost"' "$ROLE_REG" > "$REG_HOSTED"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { [ "$2" = "$3" ] && ok "$1" || bad "$1 (want '$3', got '$2')"; }

mkdir -p "$T/bin"
# git: records argv; `rev-parse HEAD` answers STUB_HEAD (default: the pin).
cat > "$T/bin/git" <<'STUB'
#!/bin/sh
echo "git $*" >> "$STUB_LOG"
case "$*" in
  *"rev-parse HEAD"*) echo "${STUB_HEAD:-bd36ca8e1b10bc66a089bbc351acb53677933b99}" ;;
esac
exit 0
STUB
# uv: records argv, then builds the venv entry point the real one would, in the
# --directory it was given. STUB_UV_FAIL fails; STUB_UV_PATCHRIGHT plants a
# browser-login package the way an extra would.
cat > "$T/bin/uv" <<'STUB'
#!/bin/sh
echo "uv $*" >> "$STUB_LOG"
[ -n "${STUB_UV_FAIL:-}" ] && exit 1
dir=""
while [ "$#" -gt 0 ]; do
  [ "$1" = "--directory" ] && dir="$2"
  shift
done
mkdir -p "$dir/.venv/bin" "$dir/.venv/lib/python3.15/site-packages"
printf '#!/bin/sh\nexit 0\n' > "$dir/.venv/bin/google-photos-mcp"; chmod +x "$dir/.venv/bin/google-photos-mcp"
[ -n "${STUB_UV_PATCHRIGHT:-}" ] && mkdir -p "$dir/.venv/lib/python3.15/site-packages/patchright"
exit 0
STUB
chmod +x "$T/bin/git" "$T/bin/uv"

# run <host> [VAR=value...]: the real script against a scratch HOME and a scratch
# paths.env naming the host and its role (RUN_ROLE, personal unless set); PATH
# is the stubs first, then the system's.
run() {
  local host="$1"; shift
  printf "SC_HOST='%s'\nSC_ROLE='%s'\n" "$host" "${RUN_ROLE-personal}" > "$T/paths.env"
  env HOME="$T/home" SC_PATHS_ENV="$T/paths.env" STUB_LOG="$T/log" PATH="$T/bin:/usr/bin:/bin:$(dirname "$(command -v jq)")" "$@" \
    bash "$SCRIPT" > "$T/out" 2>&1
}
# fresh [REGISTRY|none]: an empty home holding that registry where the switch
# links it (a personal Mac's unless one is named; `none` for no registry).
fresh() {
  rm -rf "${T:?}/home" "${T:?}/log"; mkdir -p "$T/home/.config/system-config"; : > "$T/log"
  [ "${1-}" = none ] || cp "${1:-$ROLE_REG}" "$T/home/.config/system-config/mcp-registry.json"
}
ROOT() { printf '%s' "$T/home/.local/share/google-photos-mcp"; }

echo "---- the pin ----"
grep -q "bd36ca8e1b10bc66a089bbc351acb53677933b99" "$SCRIPT" && ok "the script names the reviewed commit" || bad "the reviewed commit is not in the script"
[ "$(grep -c '[0-9a-f]\{40\}' "$SCRIPT")" -ge 1 ] && [ "$(grep -o '[0-9a-f]\{40\}' "$SCRIPT" | sort -u | wc -l | tr -d ' ')" = "1" ] \
  && ok "and no other 40-character revision" || bad "the script carries a second revision"
grep -v '^[[:space:]]*#' "$SCRIPT" | grep -q -e '--branch' -e 'origin/' -e 'git .*pull' && bad "the script follows a branch" || ok "the script never follows a branch"

echo "---- which Macs get it ----"
is "the shared registry does not declare the server (it is the personal role's)" "$(jq '[.servers[] | select(.id == "google-photos")] | length' "$REG_SHARED")" "0"
fresh "$REG_SHARED"; RUN_ROLE=work run workhost; rc=$?
is "a Mac whose registry is the shared file alone: exit 0" "$rc" "0"
[ ! -s "$T/log" ] && ok "... git and uv are never started" || bad "... git or uv ran: $(cat "$T/log")"
[ ! -e "$(ROOT)" ] && ok "... and nothing is created" || bad "... a directory was created"
[ ! -s "$T/out" ] && ok "... and it says nothing" || bad "... it printed: $(cat "$T/out")"
# The label does not decide: a Mac labelled personal that folds no such layer
# has no entry, and the file beside the script (the shared one) is not read.
fresh "$REG_SHARED"; run "$PERSONAL_HOST"; rc=$?
[ "$rc" = 0 ] && [ ! -s "$T/log" ] && [ ! -e "$(ROOT)" ] && ok "the same registry on a Mac labelled personal: nothing either" || bad "a Mac labelled personal installed without an entry in its registry"
fresh none; run "$PERSONAL_HOST"; rc=$?
[ "$rc" = 0 ] && [ ! -s "$T/log" ] && [ ! -e "$(ROOT)" ] && ok "a Mac with no registry in its home (not switched yet): nothing, exit 0" || bad "a Mac with no registry in its home installed (rc=$rc)"
fresh none; mkdir -p "$T/home/.config/system-config/fleet"; cp "$ROLE_REG" "$T/home/.config/system-config/fleet/mcp-registry.json"
run "$PERSONAL_HOST"; rc=$?
[ "$rc" = 0 ] && grep -q '^git .*fetch ' "$T/log" && ok "fleet's copy of the host's registry serves when the first is missing" || bad "fleet's copy of the registry was not read (rc=$rc)"

echo "---- a gate on the entry is honoured ----"
fresh "$REG_GATED"; RUN_ROLE=work run workhost; rc=$?
is "an entry gated to another role: exit 0" "$rc" "0"
[ ! -s "$T/log" ] && [ ! -e "$(ROOT)" ] && [ ! -s "$T/out" ] && ok "... nothing started, created or said" || bad "... it installed past the gate"
fresh "$REG_GATED"; RUN_ROLE='' run "$PERSONAL_HOST"; rc=$?
is "a gated entry on a Mac that declares no role: exit 0" "$rc" "0"
[ ! -s "$T/log" ] && [ ! -e "$(ROOT)" ] && ok "... and nothing is installed there either" || bad "... it installed on a Mac of unknown role"
fresh "$REG_GATED"; run "$PERSONAL_HOST"; rc=$?
[ "$rc" = 0 ] && grep -q '^git .*fetch ' "$T/log" && ok "a gated entry on a Mac of that role installs" || bad "a gated entry on its own role did not install (rc=$rc)"
# A gate is judged by its presence: a role that is null, false or empty is a
# typo, and a typo closes the server on every Mac rather than opening it.
for bad_role in null false '""'; do
  jq --argjson r "$bad_role" '(.servers[] | select(.id == "google-photos")).role = $r' "$ROLE_REG" > "$T/reg-bad.json"
  fresh "$T/reg-bad.json"; run "$PERSONAL_HOST"; rc=$?
  [ "$rc" = 0 ] && [ ! -s "$T/log" ] && [ ! -e "$(ROOT)" ] && ok "role $bad_role on the entry: nothing is installed, even on a personal Mac" || bad "role $bad_role on the entry opened the server (rc=$rc)"
done
fresh "$REG_HOSTED"; run otherhost; rc=$?
[ "$rc" = 0 ] && [ ! -s "$T/log" ] && [ ! -e "$(ROOT)" ] && ok "an entry pinned to another host: nothing is installed" || bad "an entry pinned to another host installed (rc=$rc)"
fresh "$REG_HOSTED"; run "$PERSONAL_HOST"; rc=$?
[ "$rc" = 0 ] && grep -q '^git .*fetch ' "$T/log" && ok "an entry pinned to this host installs" || bad "an entry pinned to this host did not install (rc=$rc)"

echo "---- a fresh install on a personal Mac ----"
fresh; run "$PERSONAL_HOST"; rc=$?
is "exit 0" "$rc" "0"
grep -q "^git .*fetch .*github.com/benjamin-di/google-photos-mcp.* $COMMIT\$" "$T/log" \
  && ok "git fetches exactly the reviewed commit from the project's own repository" || bad "the fetch is not pinned: $(grep fetch "$T/log")"
grep -q "^git .*checkout .*--detach" "$T/log" && ok "the tree is checked out detached" || bad "no detached checkout"
grep -q "^git .*rev-parse HEAD" "$T/log" && ok "and the checked-out revision is read back" || bad "the revision is not verified"
sync_line="$(grep '^uv ' "$T/log")"
case "$sync_line" in *" sync "*"--frozen"*) ok "uv sync --frozen" ;; *) bad "not a frozen sync: $sync_line" ;; esac
case "$sync_line" in *--extra*|*--all-extras*|*--all-groups*) bad "an extra was asked for: $sync_line" ;; *) ok "no extra is installed (login and session stay out)" ;; esac
case "$sync_line" in *"--no-dev"*) ok "the dev group is left out" ;; *) bad "dev dependencies are installed" ;; esac
case "$sync_line" in *"--python 3.15 --managed-python"*) ok "on uv's own CPython 3.15" ;; *) bad "not on the newest Python: $sync_line" ;; esac
[ "$(grep -c '^uv ' "$T/log")" = "1" ] && ok "one uv call" || bad "more than one uv call"
is "current points at the pinned commit" "$(readlink "$(ROOT)/current")" "$COMMIT"
[ -x "$(ROOT)/current/.venv/bin/google-photos-mcp" ] && ok "the entry point the launcher runs exists" || bad "no entry point"
[ -f "$(ROOT)/$COMMIT/.installed" ] && ok "the completion stamp is written" || bad "no completion stamp"
[ -s "$T/out" ] && grep -q "google-photos-mcp" "$T/out" && ok "it says what it did" || bad "it installed silently"

echo "---- idempotent ----"
: > "$T/log"; run "$PERSONAL_HOST"; rc=$?
is "second run: exit 0" "$rc" "0"
[ ! -s "$T/log" ] && ok "... no git, no uv" || bad "... it ran again: $(cat "$T/log")"
[ ! -s "$T/out" ] && ok "... and silent" || bad "... it printed: $(cat "$T/out")"

echo "---- a partial install is redone ----"
rm -f "$(ROOT)/$COMMIT/.installed"; : > "$T/log"; run "$PERSONAL_HOST"; rc=$?
is "exit 0" "$rc" "0"
grep -q '^uv ' "$T/log" && ok "no stamp means the tree is rebuilt, never trusted" || bad "a stampless tree was trusted"

echo "---- a tree built on an older Python is rebuilt ----"
# older: the installed tree as a run of the previous script left it.
older() {
  fresh; run "$PERSONAL_HOST"
  mv "$(ROOT)/$COMMIT/.venv/lib/python3.15" "$(ROOT)/$COMMIT/.venv/lib/python3.13"
  : > "$(ROOT)/$COMMIT/old-build"; : > "$T/log"
}
kept() {   # kept <case>: the older tree is the current one again, complete
  [ -f "$(ROOT)/current/old-build" ] && [ -f "$(ROOT)/current/.installed" ] && [ -x "$(ROOT)/current/.venv/bin/google-photos-mcp" ] \
    && ok "... $1: the working install is still there" || bad "... $1: the working install is gone"
  [ "$(find "$(ROOT)" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = 2 ] && ok "... and nothing else beside it" || bad "... left over: $(ls "$(ROOT)")"
}
older; run "$PERSONAL_HOST"; rc=$?
is "exit 0" "$rc" "0"
[ -d "$(ROOT)/current/.venv/lib/python3.15" ] && [ ! -e "$(ROOT)/current/old-build" ] && ok "current is a new build on 3.15" || bad "the old build is still current"
[ "$(find "$(ROOT)" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = 2 ] && ok "and the old one is gone" || bad "left over: $(ls "$(ROOT)")"
older; run "$PERSONAL_HOST" STUB_UV_FAIL=1; rc=$?
is "a rebuild that fails: exit 1" "$rc" "1"
kept "a failed uv sync"
older; mv "$(ROOT)/$COMMIT" "$(ROOT)/$COMMIT.previous"; mkdir -p "$(ROOT)/$COMMIT/half"
run "$PERSONAL_HOST" STUB_UV_FAIL=1
kept "a rebuild killed halfway, then offline"

echo "---- failures leave the working install alone ----"
fresh; mkdir -p "$(ROOT)/0123456789abcdef0123456789abcdef01234567/.venv/bin"; ln -s 0123456789abcdef0123456789abcdef01234567 "$(ROOT)/current"
run "$PERSONAL_HOST" STUB_HEAD=ffffffffffffffffffffffffffffffffffffffff; rc=$?
is "a checkout that is not the pin: exit 1" "$rc" "1"
is "... current still points at the old tree" "$(readlink "$(ROOT)/current")" "0123456789abcdef0123456789abcdef01234567"
[ ! -e "$(ROOT)/$COMMIT" ] && ok "... and the unverified tree is removed" || bad "... an unverified tree was left"
grep -q '^uv ' "$T/log" && bad "uv ran on an unverified checkout" || ok "... uv never ran on it"

run "$PERSONAL_HOST" STUB_UV_FAIL=1; rc=$?
is "a failing uv sync: exit 1" "$rc" "1"
is "... current still points at the old tree" "$(readlink "$(ROOT)/current")" "0123456789abcdef0123456789abcdef01234567"
[ ! -e "$(ROOT)/$COMMIT" ] && ok "... and the half-built tree is removed" || bad "... a half-built tree was left"

run "$PERSONAL_HOST" STUB_UV_PATCHRIGHT=1; rc=$?
is "a browser-login package in the venv: exit 1" "$rc" "1"
is "... current still points at the old tree" "$(readlink "$(ROOT)/current")" "0123456789abcdef0123456789abcdef01234567"
grep -q "patchright\|browser" "$T/out" && ok "... and it says why" || bad "... no reason given"

echo "---- an older revision is retired after a good install ----"
run "$PERSONAL_HOST"; rc=$?
is "exit 0" "$rc" "0"
[ ! -e "$(ROOT)/0123456789abcdef0123456789abcdef01234567" ] && ok "the previous revision's tree is removed" || bad "the old tree is still there"
is "current is the pin" "$(readlink "$(ROOT)/current")" "$COMMIT"

echo "---- no git or no uv ----"
mkdir -p "$T/tools"
for t in jq dirname readlink rm mkdir ln mv find grep cat ls sed tr head basename; do
  p="$(command -v "$t" 2>/dev/null)"; [ -n "$p" ] && ln -sf "$p" "$T/tools/$t"
done
fresh
printf "SC_HOST='%s'\nSC_ROLE='personal'\n" "$PERSONAL_HOST" > "$T/paths.env"
env -i HOME="$T/home" SC_PATHS_ENV="$T/paths.env" PATH="$T/tools" /bin/bash "$SCRIPT" > "$T/out" 2>&1; rc=$?
is "neither tool present: exit 1 (so the 24h stamp is not advanced)" "$rc" "1"
grep -q "not found" "$T/out" && ok "... and it names what is missing" || bad "... nothing named: $(cat "$T/out")"

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
