#!/usr/bin/env bash
# The scratch world the own-flake suites share. Sourced. Everything is under
# one mktemp directory: nothing reads the real /etc/system-config, $HOME,
# checkout or store.
#
#   $T/gen1/    the fleet tree this Mac's commands were installed from
#   $T/gen2/    the tree of the generation a switch then activates
#   $T/bin/     what ~/.local/bin looks like: nix-switch and resilience-backup
#               COPIED (they are not executable in Git), lib/ holding links
#               into gen1 (measured on a switched Mac, 2026-12-26)
#   $T/own/     a flake of one's own, with a scripts/ directory of poison: it
#               is not fleet's, so nothing may ever run it
#   $T/fork/    a fork of fleet: the other layout, which must behave as before
#
# Every stubbed script appends "<tree>:<name> <arguments>" to $RAN.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
finish() { printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; [ "$FAIL" -eq 0 ]; }

export RAN="$T/ran.log" TEST_STORE="$T/store" PATHS="$T/paths.env"
export HOME="$T/home" SC_PATHS_ENV="$PATHS"
unset SC_SYSTEM_REPO SC_SCRIPTS_DIR SC_HOST SC_ROLE SC_SWITCH_EXEC SC_SWITCH_SYNCED SC_SWITCH_SYNCED_FROM SC_RELOCK_PUSH NIX_CONFIG
mkdir -p "$HOME" "$TEST_STORE/sys" "$T/stubs"
: >"$RAN"; : >"$TEST_STORE/sys/activate"; chmod +x "$TEST_STORE/sys/activate"

G=(git -c user.name=test -c user.email=owner@example.com -c init.defaultBranch=main -c commit.gpgsign=false -c core.hooksPath=/dev/null)
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
printf '[user]\n\tname = test\n\temail = owner@example.com\n[init]\n\tdefaultBranch = main\n[commit]\n\tgpgsign = false\n' >"$GIT_CONFIG_GLOBAL"

# record <file> <tag> <name> [body]: a stub script that says which tree ran it.
record() {
  { echo '#!/usr/bin/env bash'
    printf 'printf "%%s\\n" "%s:%s $*" >>"$RAN"\n' "$2" "$3"
    [ -z "${4:-}" ] || printf '%s\n' "$4"
  } >"$1"
}

# fleet_tree <root> <tag>: fleet's scripts/ and root files. The libraries are
# the real ones, and so is nix-switch.sh (patched, below); self-sync,
# relock-commit and flake-publish record and then run for real; the rest only
# record.
fleet_tree() {
  local s="$1/scripts" n
  mkdir -p "$s" "$1/hosts/common"
  cp -R "$W/scripts/lib" "$s/lib"
  record "$s/src-inputs-stamp.sh" "$2" src-inputs-stamp 'exit 1'
  for n in tools-update usage-meter-retire switch-warm cache-push messages-backup chrome-web-apps xcode-signin secrets-init; do
    record "$s/$n.sh" "$2" "$n"
  done
  record "$s/clone-repos.sh" "$2" clone-repos '[ "${1:-}" != --background ] || echo "repos: syncing in the background"'
  for n in self-sync relock-commit flake-publish; do
    record "$s/$n.sh" "$2" "$n" "exec bash '$W/scripts/$n.sh' \"\$@\""
  done
  patched_switch "$s/nix-switch.sh"
  printf '{"tag":"%s"}\n' "$2" >"$1/model-brain.json"
  printf '{"servers":[]}\n' >"$1/mcp-registry.json"
  printf 'FLEET_EXAMPLE=from-%s\n' "$2" >"$1/secrets.env.example"
  printf '{}\n' >"$1/app-sources.json"
}

# patched_switch <dest>: the real driver with two changes a test needs. The
# stubs come first on the PATH it sets itself, and a "closure" may live in the
# scratch store: nothing outside /nix/store is one in production.
patched_switch() {
  sed -e 's|^export PATH="/run/current-system/sw/bin:|export PATH="'"$T/stubs"':/run/current-system/sw/bin:|' \
      -e 's@^  /nix/store/?\*) ;;$@  /nix/store/?*|"${TEST_STORE:?}"/*) ;;@' \
      "$W/scripts/nix-switch.sh" >"$1"
  grep -q "$T/stubs" "$1" && grep -q 'TEST_STORE' "$1" \
    || { echo "fixtures: nix-switch.sh no longer has a line this patches" >&2; exit 1; }
}

# nix: records, moves the lock on `flake update`, answers a build with the
# scratch closure and the two evaluations nix-check makes.
cat >"$T/stubs/nix" <<'STUB'
#!/usr/bin/env bash
printf 'nix:%s [in %s]\n' "$*" "$(pwd -P)" >>"$RAN"
case "$*" in
  "flake update"*)
    sed 's/"rev-fleet-1"/"rev-fleet-2"/' flake.lock >flake.lock.new && mv flake.lock.new flake.lock
    printf "• Updated input 'fleet':\n    'github:x/fleet/1' (2026-01-01)\n  → 'github:x/fleet/2' (2026-02-01)\n" ;;
  build*--print-out-paths*) echo "$TEST_STORE/sys" ;;
  "eval --json .#darwinConfigurations --apply"*) echo '["testhost","otherhost"]' ;;
  "eval --raw .#darwinConfigurations."*) [ "${FAKE_EVAL_FAILS:-}" = "" ] || case "$*" in *"$FAKE_EVAL_FAILS"*) exit 1 ;; esac
    echo /nix/store/x.drv ;;
  "eval --json .#checks.aarch64-darwin"*) [ -n "${FAKE_CHECKS:-}" ] || exit 1; echo "$FAKE_CHECKS" ;;
esac
exit 0
STUB
chmod +x "$T/stubs/nix"

# sudo: the switch suites' stub, plus what an activation does here: it writes
# the new generation's paths.env.
cat >"$T/stubs/sudo" <<STUB
#!/usr/bin/env bash
case " \$* " in *" /bin/bash "*) [ -z "\${FAKE_ACTIVATE:-}" ] || cp "\$FAKE_ACTIVATE" "$PATHS" ;; esac
exec "$W/test/switch-updates/fixtures/fake-sudo" "\$@"
STUB
chmod +x "$T/stubs/sudo"

# declare <repo> [scripts dir]: this Mac's paths.env, as the flake renders it.
declare_mac() {
  { printf "SC_SYSTEM_REPO='%s'\n" "$1"
    printf "SC_HOST='testhost'\nSC_ROLE='personal'\n"
    [ -z "${2:-}" ] || printf "SC_SCRIPTS_DIR='%s'\n" "$2"
  } >"$PATHS"
}

# lock_file <path>: a starter's lock. nixpkgs is fleet's, one level down.
lock_file() {
  local now; now="$(date +%s)"
  cat >"$1" <<EOF
{
  "nodes": {
    "fleet": { "inputs": { "nixpkgs": "nixpkgs_2" }, "locked": { "rev": "rev-fleet-1", "lastModified": $now } },
    "nixpkgs_2": { "locked": { "rev": "rev-nixpkgs-1", "lastModified": $((now - 40 * 86400)) } },
    "root": { "inputs": { "fleet": "fleet" } }
  },
  "root": "root",
  "version": 7
}
EOF
}

# own_flake <dir>: committed 30 days ago, so the pin has an age to report.
own_flake() {
  local d="$1" n when
  mkdir -p "$d/hosts/testhost" "$d/scripts/lib"
  printf '{ inputs.fleet.url = "github:x/fleet"; outputs = { fleet, ... }: fleet.lib.mkFleet { }; }\n' >"$d/flake.nix"
  printf '{ }\n' >"$d/registry.nix"
  printf '{\n  repoUrl = "https://github.com/someone/my-macs.git";\n}\n' >"$d/owner.nix"
  lock_file "$d/flake.lock"
  for n in self-sync relock-commit src-inputs-stamp tools-update usage-meter-retire clone-repos cache-push switch-warm messages-backup; do
    record "$d/scripts/$n.sh" POISON "$n"
  done
  for n in nix-gc switch-ui switch-stale proc checkout-layout; do
    printf 'echo "POISON:lib/%s" >>"$RAN"\n' "$n" >"$d/scripts/lib/$n.sh"
  done
  "${G[@]}" -C "$d" init -q && "${G[@]}" -C "$d" add -A
  when="$(( $(date +%s) - 30 * 86400 )) +0000"
  GIT_COMMITTER_DATE="$when" GIT_AUTHOR_DATE="$when" "${G[@]}" -C "$d" commit -qm init
}

# fork_of_fleet <dir>: fleet's layout, its own scripts tagged "fork".
fork_of_fleet() {
  fleet_tree "$1" fork
  : >"$1/flake.nix"; : >"$1/hosts/common/.keep"
  lock_file "$1/flake.lock"
  "${G[@]}" -C "$1" init -q && "${G[@]}" -C "$1" add -A && "${G[@]}" -C "$1" commit -qm init
}

# installed <dir> <tree>: the ~/.local/bin of a Mac that runs <tree>.
installed() {
  local f
  mkdir -p "$1/lib"
  patched_switch "$1/nix-switch"; chmod +x "$1/nix-switch"
  cp "$W/scripts/resilience-backup.sh" "$1/resilience-backup"; chmod +x "$1/resilience-backup"
  for f in "$2"/scripts/lib/*; do [ -f "$f" ] && ln -sf "$f" "$1/lib/${f##*/}"; done
}

# What nix-switch is told about this Mac, besides paths.env.
switch_env() {
  env NIX_SWITCH_SUDO="$T/stubs/sudo" NIX_GC_FLOOR_BYTES=0 SC_CACHE_PUSH_ENV="$T/no-cache-push.env" \
    NIX_SWITCH_DAEMON_CONF="$T/no-nix.conf" NIX_SWITCH_DETERMINATE_NIXD="$T/no-determinate" \
    FAKE_ROOT="${FAKE_ROOT:-ok}" "$@"
}
