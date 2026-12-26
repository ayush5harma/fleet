#!/usr/bin/env bash
# The fresh-Mac proof: boot a throwaway macOS guest with tart, run
# scripts/bootstrap.sh inside it against a seeded "fake iCloud", and collect
# evidence that a factory Mac reaches a configured one.
#
# Why a VM at all: the fresh-Mac path is the one path in this repo that cannot
# be exercised on either real machine -- both are already configured, and the
# only honest test of "day one" is a machine that has never been switched. The
# bootstrapper's three overrides (ICLOUD, BOOTSTRAP_REPO_URL, BOOTSTRAP_REF)
# exist for exactly this harness and nothing else.
#
#   fresh-mac-vm prepare [--age-key test|real] [--ssh-key deploy|real]
#                        [--icloud seeded|real] [--ref <branch>] [--force]
#                        (--icloud real: no key or SSH seed; the guest signs
#                         into the user's own Apple Account and iCloud delivers
#                         them, the way a real Mac gets them -- macOS 15+ host
#                         and guest, a VM created from a 15+ restore image)
#   fresh-mac-vm create  [--recreate]
#   fresh-mac-vm run     [--no-wait]
#   fresh-mac-vm gate-check [--timeout <sec>]
#   fresh-mac-vm bootstrap
#   fresh-mac-vm seed-icloud     (bootstrap runs it; re-run it alone on a guest
#                                 bootstrapped before 2026-09-13)
#   fresh-mac-vm verify  [--sync-on]
#   fresh-mac-vm restart         (bootstrap runs it when the guest asks: an
#                                 authenticated restart under FileVault, then
#                                 waits for sshd and for the console login)
#   fresh-mac-vm status | ssh [cmd...] | stop | destroy [--force]
#
# ONE human gate, and it is unavoidable (researched 2026-09-12, all three
# routes round it are closed): in the guest's window, System Settings >
# General > Sharing > Remote Login > (i) > "Allow full disk access for remote
# users". `tccutil` only resets, never grants; a PPPC profile that grants FDA
# needs user-approved MDM, which an unenrolled VM does not have; and the
# SIP-off + sqlite3 route needs a human in Recovery anyway. `systemsetup
# -setremotelogin` is likewise FDA-gated, which is why the VM is provisioned
# with Remote Login already on (--provisioning-opts) and only the FDA checkbox
# is left. That is also exactly the gate a real fresh Mac has: bootstrap.sh
# step_fda waits for the same TCC read to succeed.
#
# Measured against tart 2.36.0 (`nix run .#tart -- --version`) on a macOS 27
# host, which is what makes the from-IPSW route cheap: --provisioning-opts
# only takes effect on a macOS 27 guest's first boot from a macOS 27 host, and
# it replaces the whole Setup Assistant click-through. tart has NO `ssh`
# subcommand and a from-IPSW guest carries no Tart Guest Agent (so no `tart
# exec` either), which is why plain ssh -- one sshpass login to install a key,
# key-based after that -- is the only way in.
#
# State: ~/.cache/system-config/fresh-mac-vm/ (seed, harness key, reports),
# log: ~/.cache/system-config/fresh-mac-vm.log (the fleet-wide convention).
# The guest is this Mac's declared host and account unless FRESH_MAC_VM_GUEST_*
# says otherwise (below); `status` shows who it will be.

set -euo pipefail

# Same resolution precedent as scripts/lib/secrets.sh: the lib/ sibling of
# whatever copy is running (store path or bare checkout), else the clone.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/paths.sh
. "$_LIBDIR/paths.sh"
# shellcheck source=lib/log.sh
. "$_LIBDIR/log.sh"
sc_load_paths

# The checkout under test -- the flake `nix run .#tart` comes from, the
# bootstrap.sh that is seeded, and the default ref. The copy that is RUNNING
# wins, deliberately ahead of paths.env's SC_SYSTEM_REPO: the whole point is to
# prove a branch before it is merged, and this script is usually invoked from a
# worktree of it, where SC_SYSTEM_REPO still names the canonical clone. A
# deployed copy lives in the store, whose parent has no flake.nix, and then the
# declared clone is right.
_HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
if [ -n "${FRESH_MAC_VM_REPO:-}" ]; then
  REPO="$FRESH_MAC_VM_REPO"
elif [ -f "$_HERE/../flake.nix" ]; then
  REPO="$(cd "$_HERE/.." && pwd)"
else
  REPO="${SC_SYSTEM_REPO:-}"
fi
[ -n "$REPO" ] || { echo "fresh-mac-vm: cannot find the checkout (set SC_SYSTEM_REPO or FRESH_MAC_VM_REPO)" >&2; exit 1; }
# The harness proves fleet's own bootstrap.sh; a flake of one's own has no copy.
if [ -f "$REPO/flake.nix" ] && [ ! -d "$REPO/hosts/common" ]; then
  echo "fresh-mac-vm: $REPO is a flake of your own; this harness tests fleet or a fork." >&2
  echo "  Run it from a clone of fleet: bash <fleet clone>/scripts/fresh-mac-vm.sh" >&2
  exit 1
fi

STATE="${FRESH_MAC_VM_STATE:-$HOME/.cache/system-config/fresh-mac-vm}"
LOG="${FRESH_MAC_VM_LOG:-$HOME/.cache/system-config/fresh-mac-vm.log}"
SEED="$STATE/seed"
# seed.env sits OUTSIDE the seed on purpose: the seed directory is mounted
# into the guest, and the guest has no business reading the harness's own
# choices or its own account password back out of the fake iCloud.
SEED_ENV="$STATE/seed.env"
KEYDIR="$STATE/ssh"
KNOWN_HOSTS="$STATE/known_hosts"
RUN_LOG="$STATE/tart-run.log"
RUN_PID="$STATE/tart-run.pid"
IP_FILE="$STATE/vm.ip"

VM="${FRESH_MAC_VM_NAME:-fresh-mac}"
# Who the guest is. Nothing is typed here (issue #367): the guest takes this
# Mac's declared identity, and each part has an override.
#   FRESH_MAC_VM_GUEST_HOST      the declared host the guest is named after
#                                (default SC_HOST): bootstrap.sh's pick_host
#                                resolves nothing else
#   FRESH_MAC_VM_GUEST_USER      its account (default SC_USERNAME, else whoever
#                                runs this): the short name the registry
#                                declares for that host, because bootstrap.sh
#                                refuses to run from any other, first thing
#   FRESH_MAC_VM_GUEST_FULLNAME  the account's full name (default: the full
#                                name of whoever runs this)
GUEST_HOSTNAME="${FRESH_MAC_VM_GUEST_HOST:-${SC_HOST:-}}"
GUEST_USER="${FRESH_MAC_VM_GUEST_USER:-${SC_USERNAME:-$(id -un)}}"
GUEST_FULLNAME="${FRESH_MAC_VM_GUEST_FULLNAME:-$(id -F 2>/dev/null || true)}"
# tart's --provisioning-opts is one comma-separated list of key=value: a name
# that list cannot carry (a directory account's "Surname, Name"), or none,
# gives way to the short name.
case "$GUEST_FULLNAME" in ''|*[,=\"\'\\]*|*$'\n'*) GUEST_FULLNAME="$GUEST_USER" ;; esac
GUEST_SEED_DIR="/Volumes/My Shared Files/seed"
# Where the seed is COPIED inside the guest before the bootstrapper runs: the
# real iCloud container path, relative to the guest's HOME. bootstrap.sh takes
# an ICLOUD override, but the flake does not -- paths.ageKey, <iCloud>/SSH and
# the Finder tree's gate are all this path, evaluated at build time. Measured
# 2026-09-13 with the share passed as ICLOUD instead: the first switch went
# through, but reported the age key missing, wrote PLACEHOLDER MCP configs,
# skipped the Finder tree ("iCloud Documents tree not present") and left
# ~/.ssh to the bootstrapper's own seeding -- so `verify --sync-on` could
# never have asserted its refusal, and secrets-doctor could never pass.
GUEST_ICLOUD_REL="Library/Mobile Documents/com~apple~CloudDocs"
# One marker file the seed puts in its Documents and Desktop trees, and one
# the harness writes into the guest's own ~/Documents and ~/Desktop before the
# first switch: after the conversion both must be reachable through the
# symlink, which is the "nothing is lost" half of the finder-tree guard.
SEED_MARKER="fresh-mac-vm-seed.txt"
LOCAL_MARKER="fresh-mac-vm-local.txt"
# The address the guest clones (2026-12-13): FRESH_MAC_VM_CLONE_URL, else this
# checkout's own declared repoUrl (hosts/owner.nix, read with nix). Until then
# the maintainer's repository was written here and the public export rewrote it.
# Errors go to stderr: the caller captures stdout.
clone_url() {
  local u="${FRESH_MAC_VM_CLONE_URL:-}"
  [ -n "$u" ] || u="$(nix --extra-experimental-features 'nix-command flakes' eval --raw --file "$REPO/hosts/owner.nix" repoUrl 2>/dev/null)" || u=""
  [ -n "$u" ] || { echo "no clone address: set FRESH_MAC_VM_CLONE_URL, or declare repoUrl in $REPO/hosts/owner.nix" >&2; return 1; }
  printf '%s' "$u"
}

log_init "$LOG"
# The dual-output log() variant sanctioned by lib/log.sh's header: this script
# is always run by a human watching it, and every line is also the evidence.
log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG"; }
die() { log "ERROR: $*"; exit 1; }

# The guest's host, account and label prefix are pasted into commands the
# guest runs, two of them as root (cmd_bootstrap's setup script), so each must
# be a plain name. The letters are spelled out rather than given as a range,
# which a locale's collation can widen (the system bash 3.2 lets accented
# letters through [A-Za-z] in a UTF-8 locale; measured in the review of #367).
NAME_CHARS='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
# A host: letters, digits and "-", not first. An account: letters, digits,
# ".", "_" and "-", with a letter, digit or "_" first (a leading "-" reads as
# an ssh option). A prefix: the flake's own rule for owner.labelPrefix, two
# or more "."-separated parts of letters, digits and "-".
valid_host()    { case "$1" in ''|-*|*[!${NAME_CHARS}-]*) return 1 ;; esac; return 0; }
valid_account() { case "$1" in ''|[.-]*|*[!${NAME_CHARS}._-]*) return 1 ;; esac; return 0; }
valid_prefix()  {
  case "$1" in ''|*[!${NAME_CHARS}.-]*) return 1 ;; esac
  case ".$1." in *..*) return 1 ;; esac
  case "$1" in *.*) return 0 ;; esac
  return 1
}

# The guest's identity is decided ONCE, by `create`, and recorded in the state
# directory; every later command reads the record. Recomputed per command from
# the environment, a `destroy` run without the override `create` had was
# answered by a failed ssh to the wrong account, read that as "nobody to sign
# out", and would have deleted a guest still signed into the Apple Account
# (review of #367). An override that disagrees with the record is refused, not
# ignored; `destroy` clears the record with the rest of the state.
GUEST_ENV="$STATE/guest.env"
GUEST_CONFLICT=""
guest_record_write() {
  mkdir -p "$STATE"
  printf 'host=%s\nuser=%s\nfullname=%s\n' "$GUEST_HOSTNAME" "$GUEST_USER" "$GUEST_FULLNAME" > "$GUEST_ENV.new"
  mv -f "$GUEST_ENV.new" "$GUEST_ENV"
}
# Read as data, never sourced.
guest_record_load() {
  [ -r "$GUEST_ENV" ] || return 0
  local line h="" u="" f=""
  while IFS= read -r line; do
    case "$line" in
      host=*)     h="${line#host=}" ;;
      user=*)     u="${line#user=}" ;;
      fullname=*) f="${line#fullname=}" ;;
    esac
  done < "$GUEST_ENV"
  if [ -n "${FRESH_MAC_VM_GUEST_HOST:-}" ] && [ "$FRESH_MAC_VM_GUEST_HOST" != "$h" ]; then
    GUEST_CONFLICT="FRESH_MAC_VM_GUEST_HOST"
  elif [ -n "${FRESH_MAC_VM_GUEST_USER:-}" ] && [ "$FRESH_MAC_VM_GUEST_USER" != "$u" ]; then
    GUEST_CONFLICT="FRESH_MAC_VM_GUEST_USER"
  fi
  GUEST_HOSTNAME="$h"; GUEST_USER="$u"; GUEST_FULLNAME="${f:-$u}"
}

# Called first by the commands that make, boot or name the guest.
need_guest() {
  [ -n "$GUEST_HOSTNAME" ] \
    || die "no host to name the guest after: this Mac's paths.env declares none (SC_HOST). Name a declared host: FRESH_MAC_VM_GUEST_HOST=<host>"
}

# The label prefix of the guest's launchd agents: what the checkout under test
# declares (hosts/owner.nix -- the guest builds that checkout's flake), else
# what this Mac's paths.env does. Left empty when neither says; cmd_bootstrap
# refuses then. Sets GUEST_LABEL_PREFIX in THIS shell, once.
GUEST_LABEL_PREFIX=""
guest_label_prefix() {
  [ -z "$GUEST_LABEL_PREFIX" ] || return 0
  local p=""
  if [ -f "$REPO/hosts/owner.nix" ]; then
    p="$(nix eval --raw --file "$REPO/hosts/owner.nix" labelPrefix 2>/dev/null || true)"
  fi
  [ -n "$p" ] || p="${SC_LABEL_PREFIX:-}"
  GUEST_LABEL_PREFIX="$p"
}

# `create` decides the identity; every other command reads what it decided.
# Validated once, here, for every command: `ssh`, `verify`, `restart` and
# `destroy` use the account too.
[ "${1:-}" = create ] || guest_record_load
if [ -n "$GUEST_HOSTNAME" ] && ! valid_host "$GUEST_HOSTNAME"; then
  die "the guest host '$GUEST_HOSTNAME' is not a host name (letters, digits and \"-\", not first)"
fi
valid_account "$GUEST_USER" \
  || die "the guest account '$GUEST_USER' is not a short name (letters, digits, \".\", \"_\" and \"-\"; a letter, digit or \"_\" first)"
case "${1:-}" in
  status|prepare|-h|--help|"") ;;
  *) [ -z "$GUEST_CONFLICT" ] \
       || die "this guest was created as $GUEST_USER on host $GUEST_HOSTNAME (recorded in $GUEST_ENV), and $GUEST_CONFLICT says otherwise: unset it, or destroy the guest first" ;;
esac

# ── Tools ────────────────────────────────────────────────────────────────────
# tart is unfree-licensed, so it comes from THIS flake's pkgs (allowUnfree is
# set there) rather than an --impure NIXPKGS_ALLOW_UNFREE in the caller's
# environment; sshpass comes from the same locked nixpkgs via --inputs-from, so
# neither depends on the caller's registry. Resolved to a store path ONCE per
# invocation: `nix run` re-evaluates the flake on every call, and the gate and
# ip loops call these repeatedly.
_TART=""
_SSHPASS=""

nix_bin() {  # nix_bin <binary-name> <nix build args...>
  local name=$1; shift
  local p out
  # `type -P`, never `command -v`: this script wraps tart in a SHELL FUNCTION
  # of the same name, and command -v answers with the function ("tart"), which
  # the wrapper then executes -- unbounded recursion, SIGSEGV, and a silent
  # exit 139 with nothing in the log (measured 2026-09-12, three times before
  # the cause was obvious). -P searches PATH for an executable FILE only.
  if p="$(type -P "$name" 2>/dev/null)" && [ -n "$p" ]; then printf '%s\n' "$p"; return 0; fi
  # No `| head -1`: the pipe would hand nix a SIGPIPE and turn a good build
  # into a resolver failure. --print-out-paths prints one line per output, and
  # the last is the one wanted. An OUT-LINK, never --no-link: the path is used
  # for the length of a run, and a run spans the Sunday 03:00 nix-housekeeping
  # GC (root, twice weekly). Measured 2026-09-13: the unrooted sshpass path
  # was collected at 03:00 while `run` was retrying the key install, every
  # attempt then failed with "No such file or directory", and the loop ran to
  # its 30-minute deadline against a guest that had been ready since 03:02.
  # The same trap took nix-switch's build closure on 2026-09-08. The link
  # lives in the state directory and goes with `destroy`.
  mkdir -p "$STATE"
  out="$(nix build --out-link "$STATE/.gcroot-$name" --print-out-paths "$@" 2>/dev/null)" || return 1
  out="${out##*$'\n'}"
  { [ -n "$out" ] && [ -x "$out/bin/$name" ]; } || return 1
  printf '%s\n' "$out/bin/$name"
}

# Resolution is its own function so that a caller which cannot go through the
# wrapper -- `nohup` takes a command, not a shell function -- can still name the
# binary as "$_TART".
tart_resolve() {
  [ -n "$_TART" ] || {
    _TART="$(nix_bin tart "$REPO#tart")" \
      || die "could not resolve tart (nix build $REPO#tart failed)"
  }
}

tart() { tart_resolve; "$_TART" "$@"; }

# The bootstrapper under test: the checkout's `packages.<system>.bootstrap`,
# the very artifact activation publishes to iCloud (scripts/bootstrap.sh with
# its host block rendered from hosts/registry.nix). Never the raw
# scripts/bootstrap.sh, whose block is only what a run from the checkout sees
# and can lag the registry. Out-linked for the run, like nix_bin. Sets
# $_BOOTSTRAP in THIS shell (no command substitution, so `die` ends the run).
_BOOTSTRAP=""
bootstrap_resolve() {
  [ -z "$_BOOTSTRAP" ] || return 0
  mkdir -p "$STATE"
  _BOOTSTRAP="$(nix build --out-link "$STATE/.gcroot-bootstrap" --print-out-paths "$REPO#bootstrap" 2>/dev/null)" \
    && [ -f "$_BOOTSTRAP" ] \
    || die "could not build the bootstrapper (nix build $REPO#bootstrap failed)"
}

sshpass_bin() {
  if [ -z "$_SSHPASS" ]; then
    _SSHPASS="$(nix_bin sshpass --inputs-from "$REPO" nixpkgs#sshpass)" \
      || die "could not resolve sshpass from $REPO's locked nixpkgs"
  fi
  printf '%s\n' "$_SSHPASS"
}

# ── Guest ssh ────────────────────────────────────────────────────────────────
# A per-VM known_hosts, never ~/.ssh/known_hosts: this is a NAT address the
# host hands out again to the next throwaway guest, so its key belongs to the
# harness's state and dies with it.
ssh_opts() {
  # -F /dev/null: never the operator's ~/.ssh/config. Measured 2026-09-12: a Host
  # block there matched the guest's 192.168.64.x and sent it through a corporate
  # ProxyCommand, so ssh reported "UNKNOWN port 65535" and timed out in banner
  # exchange while a raw nc got the banner at once. Same flag on the sshpass login.
  printf '%s\n' \
    -F /dev/null \
    -o StrictHostKeyChecking=accept-new \
    -o UserKnownHostsFile="$KNOWN_HOSTS" \
    -o ConnectTimeout=10 \
    -o LogLevel=ERROR \
    -i "$KEYDIR/id_ed25519"
}

require_ip() {
  [ -s "$IP_FILE" ] || die "no guest address yet -- run 'fresh-mac-vm run' first"
  cat "$IP_FILE"
}

# gssh <remote command...>: key-based, non-interactive. The address is read
# into a variable first, never inlined as "$(require_ip)" in the ssh arguments:
# die() inside a command substitution exits only the SUBSHELL, which would
# leave an empty host name and a confusing ssh error in place of the message.
gssh() {
  local ip; ip="$(require_ip)"
  local opts=(); while IFS= read -r o; do opts+=("$o"); done < <(ssh_opts)
  ssh "${opts[@]}" "$GUEST_USER@$ip" "$@"
}

# The guest's PATH for a non-login ssh shell. /etc/zshenv does seed the
# nix-darwin systemPath, but only after the first switch has written it, and
# the deployed scripts live in ~/.local/bin -- so every remote command this
# harness runs states the PATH it needs rather than hoping.
rpre() {
  printf 'export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/etc/profiles/per-user/%s/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin"; ' "$GUEST_USER"
}

# ── prepare ──────────────────────────────────────────────────────────────────
seed_password() {
  [ -r "$SEED_ENV" ] || die "no seed yet -- run 'fresh-mac-vm prepare' first"
  # shellcheck disable=SC1090
  ( . "$SEED_ENV"; printf '%s\n' "${GUEST_PASSWORD:-}" )
}

seed_ref() {
  [ -r "$SEED_ENV" ] || die "no seed yet -- run 'fresh-mac-vm prepare' first"
  # shellcheck disable=SC1090
  ( . "$SEED_ENV"; printf '%s\n' "${BOOTSTRAP_REF:-}" )
}

# `seeded` (the default): the harness fakes iCloud from the seed. `real`: the
# guest is signed into the user's own Apple Account and iCloud delivers the
# key, the SSH keys and the bootstrapper the way it does on a real Mac -- the
# only mode that proves that delivery. A seed prepared before this mode
# existed reads as seeded.
seed_icloud_mode() {
  [ -r "$SEED_ENV" ] || { printf 'seeded\n'; return 0; }
  # shellcheck disable=SC1090
  ( . "$SEED_ENV"; printf '%s\n' "${ICLOUD_MODE:-seeded}" )
}

cmd_prepare() {
  local age_mode=test ssh_mode=deploy icloud_mode=seeded ref="" force=0 keys_named=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --age-key) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || die "--age-key needs a value"; age_mode="${2:-}"; keys_named=1; shift 2 ;;
      --ssh-key) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || die "--ssh-key needs a value"; ssh_mode="${2:-}"; keys_named=1; shift 2 ;;
      --icloud)  [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || die "--icloud needs a value"; icloud_mode="${2:-}"; shift 2 ;;
      --ref)     [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || die "--ref needs a value"; ref="${2:-}"; shift 2 ;;
      --force)   force=1; shift ;;
      *) die "prepare: unknown flag $1" ;;
    esac
  done
  case "$age_mode" in test|real) ;; *) die "--age-key takes test or real" ;; esac
  case "$ssh_mode" in deploy|real) ;; *) die "--ssh-key takes deploy or real" ;; esac
  case "$icloud_mode" in seeded|real) ;; *) die "--icloud takes seeded or real" ;; esac
  # Refused rather than silently overridden: with the real iCloud in the
  # guest there is no seed key and no seed SSH set to choose a mode for.
  if [ "$icloud_mode" = real ] && [ "$keys_named" -eq 1 ]; then
    die "--icloud real takes no --age-key or --ssh-key: the guest's own Apple Account delivers both"
  fi
  [ -n "$ref" ] || ref="$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || echo main)"

  if [ -e "$SEED" ] && [ "$force" -eq 0 ]; then
    die "a seed already exists at $SEED -- re-run with --force to rebuild it"
  fi
  # A running guest keeps the virtiofs share bound to the directory INODE it
  # was started with: rebuilding the seed under it leaves the guest looking at
  # an empty, unlinked directory (measured 2026-09-12: bootstrap.sh "No such
  # file" while the host had it). Only a stop + run re-binds the share.
  if [ -e "$SEED" ] && vm_exists && vm_running; then
    log "prepare: $VM is running -- after this rebuild run 'fresh-mac-vm stop' then 'run', or the guest keeps seeing the old seed"
  fi
  rm -rf "$SEED"
  # The seed mirrors the iCloud layout the flake declares (2026-09-19): the age
  # key and SSH/ live in the tree's machine-owned area, Documents/[90] System,
  # not at the iCloud root. A guest seeded the old way would exercise only the
  # transition fallback, never the declared path.
  SEED_SYS="$SEED/Documents/[90] System"
  mkdir -p "$SEED_SYS/SSH" "$SEED/Documents/[03] Reference Docs" "$KEYDIR"
  # 0700 throughout: with --age-key real / --ssh-key real this directory holds
  # the user's own secrets key and private SSH keys.
  chmod 700 "$STATE" "$SEED" "$SEED/Documents" "$SEED_SYS" "$SEED_SYS/SSH" "$KEYDIR"

  local icloud="${SC_ICLOUD:-$HOME/Library/Mobile Documents/com~apple~CloudDocs}"
  local pub=""

  # With --icloud real the seed carries NOTHING but the bootstrapper: the key,
  # the SSH keys and the Documents/Desktop trees are the user's own, delivered
  # by iCloud into the guest after the Apple Account sign-in, and nothing of
  # the harness may land in that real tree.
  if [ "$icloud_mode" = real ]; then
    age_mode=icloud; ssh_mode=icloud
    rmdir "$SEED_SYS/SSH"
    log "prepare: --icloud real -- no key and no SSH seed; the guest's own Apple Account delivers them"
  else

  # age key. The test key is the honest default: it proves the pipeline end to
  # end EXCEPT decryption -- secrets-doctor then reports that this key cannot
  # decrypt secrets.env.age, which is the expected result and is recorded as
  # such in the report. Only --age-key real puts the real identity in the VM.
  if [ "$age_mode" = real ]; then
    # The host's own key, wherever this Mac still keeps it: the declared path
    # first, the retired iCloud-root one while a Mac has not taken its
    # migrating switch.
    local src="${SC_AGE_KEY:-$icloud/Documents/[90] System/age-key.txt}"
    [ -s "$src" ] || src="$icloud/age-key.txt"
    [ -s "$src" ] || die "no age key at $src"
    cp "$src" "$SEED_SYS/age-key.txt"
    log "prepare: age key copied from $src (REAL identity)"
  else
    age-keygen -o "$SEED_SYS/age-key.txt" >/dev/null 2>&1 \
      || die "age-keygen failed (is age on PATH?)"
    log "prepare: generated a THROWAWAY age key (secrets will not decrypt in the VM)"
  fi
  chmod 600 "$SEED_SYS/age-key.txt"

  # SSH. The deploy default generates a keypair whose public half is added to
  # the GitHub repo as a READ-ONLY deploy key, so the VM can clone and can do
  # nothing else; --ssh-key real copies the user's own keys, exactly the set
  # bootstrap.sh's step_ssh would seed from a real iCloud.
  if [ "$ssh_mode" = real ]; then
    # The same two spellings as the key, for the same reason.
    local sshsrc="${SC_SSH_DIR:-$icloud/Documents/[90] System/SSH}"
    [ -d "$sshsrc" ] || sshsrc="$icloud/SSH"
    [ -d "$sshsrc" ] || die "no $sshsrc to copy from"
    local f n
    for f in "$sshsrc"/*; do
      [ -f "$f" ] || continue
      n="$(basename "$f")"
      case "$n" in .*|config) continue ;; esac
      cp "$f" "$SEED_SYS/SSH/$n"
      case "$n" in *.pub|known_hosts|known_hosts.old) chmod 644 "$SEED_SYS/SSH/$n" ;; *) chmod 600 "$SEED_SYS/SSH/$n" ;; esac
    done
    log "prepare: SSH keys copied from $sshsrc (REAL keys)"
  else
    ssh-keygen -q -t ed25519 -N '' -C "fresh-mac-vm deploy key" -f "$SEED_SYS/SSH/id_ed25519"
    chmod 600 "$SEED_SYS/SSH/id_ed25519"; chmod 644 "$SEED_SYS/SSH/id_ed25519.pub"
    pub="$(cat "$SEED_SYS/SSH/id_ed25519.pub")"
    log "prepare: generated a deploy keypair"
  fi

  # github.com's host keys, so the clone inside the guest never meets an
  # interactive host-key prompt (bootstrap.sh also passes accept-new; both).
  ssh-keyscan -t rsa,ecdsa,ed25519 github.com > "$SEED_SYS/SSH/known_hosts" 2>/dev/null \
    || die "ssh-keyscan github.com failed (no network?)"
  chmod 644 "$SEED_SYS/SSH/known_hosts"

  # An iCloud Documents and Desktop tree, one marker file in each: the
  # finder-tree module converts ~/Documents and ~/Desktop only when the tree
  # exists (it skips entirely otherwise), so without these the guard that
  # PR fresh-mac/finder-tree-guard added is never exercised.
  mkdir -p "$SEED/Documents" "$SEED/Desktop"
  printf 'seeded by fresh-mac-vm on %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" > "$SEED/Documents/$SEED_MARKER"
  cp "$SEED/Documents/$SEED_MARKER" "$SEED/Desktop/$SEED_MARKER"

  fi  # seeded

  # The bootstrapper under test, built from the checkout under test -- the
  # same artifact activation republishes into the real iCloud on every switch
  # (bootstrap_resolve). In real mode this is the only thing the seed holds:
  # the guest's real iCloud already has a Documents/[03] Reference
  # Docs/bootstrap.sh (Configuration/bootstrap.sh until 2026-09-19), but that
  # is whatever the LAST switch on a real Mac published, not the revision
  # under test. Mode 0644, the one activation publishes it with (the store
  # file itself is 0555).
  bootstrap_resolve
  install -m 0644 "$_BOOTSTRAP" "$SEED/Documents/[03] Reference Docs/bootstrap.sh"

  # A throwaway password for the guest account, used exactly twice: the
  # provisioning options at first boot, and the one sshpass login that installs
  # the harness's public key.
  local pw
  pw="$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-20)"
  [ ${#pw} -ge 16 ] || die "could not generate a guest password"

  umask 077
  cat > "$SEED_ENV" <<EOF
# fresh-mac-vm seed, written $(date '+%Y-%m-%d %H:%M:%S') -- not for the guest.
ICLOUD_MODE=$icloud_mode
AGE_KEY_MODE=$age_mode
SSH_KEY_MODE=$ssh_mode
BOOTSTRAP_REF=$ref
GUEST_PASSWORD=$pw
SEED_SOURCE_REPO=$REPO
EOF
  chmod 600 "$SEED_ENV"

  log "prepare: seed ready at $SEED (ref=$ref, icloud=$icloud_mode, age=$age_mode, ssh=$ssh_mode)"
  if [ -n "$pub" ]; then
    printf '\n  Add this as a READ-ONLY deploy key on %s\n' "$(clone_url 2>/dev/null || echo 'the repository the guest clones')"
    printf '  (Settings > Deploy keys > Add deploy key; leave "Allow write access" OFF):\n\n'
    printf '    %s\n\n' "$pub"
  fi
}

# ── create ───────────────────────────────────────────────────────────────────
vm_exists() { tart get "$VM" >/dev/null 2>&1; }

cmd_create() {
  need_guest
  local recreate=0 ipsw=latest
  while [ $# -gt 0 ]; do
    case "$1" in
      --recreate) recreate=1; shift ;;
      # A path or URL to a specific restore image. `latest` is whatever Apple
      # currently ships, which is NOT necessarily the newest macOS: measured
      # 2026-09-12, it resolved to UniversalMac_26.6.2_25G83 two days before
      # macOS 27's GA, and --provisioning-opts needs a macOS 27 GUEST. Name a
      # Golden Gate IPSW here to get the one-gate path.
      --ipsw) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || die "--ipsw needs a value"; ipsw="${2:-}"; shift 2 ;;
      *) die "create: unknown flag $1" ;;
    esac
  done
  if vm_exists && [ "$recreate" -eq 1 ]; then
    # A running guest cannot be deleted, and tart's answer to trying is the
    # misleading "does not exist" (measured 2026-09-13), after which the old
    # `|| true` fell through to "already exists -- nothing to do" and the
    # rebuild silently never happened. Stop first, wait for the State column
    # to say so, and let a failed delete fail the command.
    if vm_running; then
      log "create: --recreate, stopping the running $VM first"
      tart stop "$VM" >/dev/null 2>&1 || true
      local waited=0
      until ! vm_running; do
        sleep 5; waited=$((waited + 5))
        [ "$waited" -ge 240 ] && die "create: $VM did not stop within 240 s"
      done
    fi
    log "create: --recreate, deleting the existing $VM"
    tart delete "$VM" || die "create: could not delete $VM"
    rm -f "$IP_FILE" "$KNOWN_HOSTS"
  fi
  if vm_exists; then
    log "create: $VM already exists -- nothing to do (use --recreate to start over)"
    return 0
  fi
  log "create: fetching Apple's LATEST restore image (an IPSW, about 15-20 GB)."
  log "create: this is the slow step -- tart prints its own progress below."
  local t0 t1
  t0=$(date +%s)
  # Retried, because the fetch is long enough to lose: measured 2026-09-12, the
  # first attempt died at 43% after 16 minutes with "The network connection was
  # lost". tart has no resume, so each attempt starts over and the partial VM
  # has to go first -- otherwise the next create refuses the name.
  local attempt=1 ok=0
  while [ "$attempt" -le 3 ]; do
    # No --cpu/--memory on create (verified against 2.36.0's help): they are a
    # separate `tart set`. The disk is sparse, so it costs what it uses -- and 60 GB
    # was not enough (measured 2026-09-13): the first switch BUILDS vault (BSL, so
    # never in cache.nixos.org), elasticsearch-core-mcp-server and pymobiledevice3
    # from source, and vault's Go build dir hit "no space left on device" with 15 GB
    # of store on a 54 GB container. 120 GB. An existing guest grows in two steps,
    # stopped: `tart set <vm> --disk-size 120`, then in the guest
    # `sudo diskutil apfs resizeContainer disk1s2 0`.
    # The output is kept as well as logged, so the restore image tart actually
    # resolved can be read back -- `run` needs it to know whether the
    # provisioning options will be honoured.
    if tart create "$VM" --from-ipsw="$ipsw" --disk-size 120 2>&1 \
         | tee "$STATE/create.out" | tee -a "$LOG"; then
      ok=1; break
    fi
    log "create: attempt $attempt failed (see above); discarding the partial VM"
    tart delete "$VM" >/dev/null 2>&1 || true
    attempt=$((attempt + 1))
    if [ "$attempt" -le 3 ]; then log "create: retrying ($attempt of 3)"; fi
  done
  [ "$ok" -eq 1 ] || die "create: the restore image could not be fetched in 3 attempts"
  tart set "$VM" --cpu 6 --memory 6144
  t1=$(date +%s)
  # Record which image this guest was built from, so `run` can say whether the
  # provisioning options (macOS 27 guests only) will be honoured or whether a
  # Setup Assistant click-through is coming.
  local img=""
  img="$(grep -o 'UniversalMac_[0-9][0-9.]*_[0-9A-Za-z]*' "$STATE/create.out" 2>/dev/null | tail -1 || true)"
  printf '%s\n' "${img:-unknown}" > "$STATE/ipsw.txt"
  guest_record_write
  log "create: the guest will be $GUEST_HOSTNAME, account $GUEST_USER (recorded in $GUEST_ENV)"
  log "create: $VM created in $(( (t1 - t0) / 60 ))m$(( (t1 - t0) % 60 ))s, set to 6 cpu / 6144 MB, from ${img:-an unrecognised image}"
}

# The guest's macOS major version, from the restore image's name; 0 when it
# cannot be read. --provisioning-opts takes effect only on a macOS 27 or newer
# guest (and only from a macOS 27 or newer host), which is the whole difference
# between one human gate and two.
guest_major() {
  local img major
  img="$(cat "$STATE/ipsw.txt" 2>/dev/null || true)"
  # A VM created before this harness recorded the name still has the create
  # transcript beside it.
  [ -n "$img" ] || img="$(grep -o 'UniversalMac_[0-9][0-9.]*_[0-9A-Za-z]*' "$STATE/create.out" 2>/dev/null | tail -1 || true)"
  major="$(printf '%s\n' "$img" | sed -n 's/^UniversalMac_\([0-9][0-9]*\)\..*$/\1/p')"
  printf '%s\n' "${major:-0}"
}

# ── run ──────────────────────────────────────────────────────────────────────
gate_text() {
  cat <<'EOF'

  ===================== THE ONE HUMAN GATE =====================
  In the guest's window (the VM is on screen now):

    System Settings > General > Sharing > Remote Login >
      the (i) button > turn ON "Allow full disk access for remote users"

  Nothing can do this for you: tccutil only resets grants, a PPPC profile
  needs user-approved MDM, and the SIP-off route needs Recovery. A real
  fresh Mac pays the same click -- bootstrap.sh gates on the same TCC read.
  ==============================================================

EOF
}

# NOT `tart ip`: it answers from the DHCP lease file, which outlives the guest
# (measured 2026-09-12: the address was still reported two minutes after
# `stop`, so `run` saw a stopped guest as running and waited on nothing). The
# State column of `tart list` is the VM's own state; $NF survives the spaces in
# the Accessed column.
vm_running() {
  tart list 2>/dev/null | awk -v vm="$VM" '$2 == vm && $NF == "running" { f = 1 } END { exit !f }'
}

cmd_run() {
  need_guest
  local wait_gate=1
  while [ $# -gt 0 ]; do
    case "$1" in --no-wait) wait_gate=0; shift ;; *) die "run: unknown flag $1" ;; esac
  done
  [ -d "$SEED" ] || die "no seed -- run 'fresh-mac-vm prepare' first"
  vm_exists || die "no VM named $VM -- run 'fresh-mac-vm create' first"

  local pw; pw="$(seed_password)"
  [ -n "$pw" ] || die "seed.env carries no GUEST_PASSWORD"

  if vm_running; then
    log "run: $VM is already running"
  else
    # A graphics window is REQUIRED: the human gate is a click in it, so no
    # --no-graphics here. The provisioning options replace Setup Assistant and
    # take effect only on the first boot after create -- passing them again on
    # a later run is harmless and keeps this idempotent.
    log "run: starting $VM (a window opens; first boot installs macOS, several minutes)"
    local major; major="$(guest_major)"
    if [ "$major" -lt 27 ] 2>/dev/null; then
      # Measured 2026-09-12, two days before macOS 27's GA: --from-ipsw=latest
      # resolved to UniversalMac_26.6.2_25G83, and tart states plainly that the
      # provisioning options take effect only on a macOS 27 or newer guest. So
      # on this image Setup Assistant appears and Remote Login is off, and the
      # proof costs a second human step until a Golden Gate restore image can
      # be passed with `create --ipsw`.
      {
        printf '\n  NOTE: this guest is macOS %s, so tart will IGNORE the provisioning\n' "${major:-?}"
        printf '  options. Click through Setup Assistant in the window with:\n'
        printf '      full name : %s\n' "$GUEST_FULLNAME"
        printf '      account   : %s   (the short name the flake declares)\n' "$GUEST_USER"
        printf '      password  : %s\n' "$pw"
        if [ "$(seed_icloud_mode)" = real ]; then
          printf '  SIGN IN with your Apple Account when Setup Assistant offers it (2FA on\n'
          printf '  your phone; iCloud Drive ON, Desktop & Documents Folders OFF), then\n'
          printf '  turn Remote Login ON in the same Sharing pane as the gate below.\n'
        else
          printf '  skip the Apple ID, then turn Remote Login ON in the same Sharing\n'
          printf '  pane as the gate below.\n'
        fi
        printf '  Re-create with `create --ipsw <macOS 27 IPSW>` for the one-gate path.\n\n'
      } | tee -a "$LOG"
    fi
    # The store path, not the tart() wrapper: nohup runs a COMMAND, and a shell
    # function is not one.
    tart_resolve
    nohup "$_TART" run "$VM" \
      --provisioning-opts="fullName=$GUEST_FULLNAME,username=$GUEST_USER,password=$pw,logsInAutomatically=true,enablesRemoteLogin=true" \
      --dir=seed:"$SEED":ro >>"$RUN_LOG" 2>&1 &
    printf '%s\n' "$!" > "$RUN_PID"
    log "run: tart pid $(cat "$RUN_PID"), output in $RUN_LOG"
  fi

  log "run: waiting for the guest's address (tart ip --wait)"
  local ip
  ip="$(tart ip "$VM" --wait 900)" || die "the guest never got an address -- see $RUN_LOG"
  printf '%s\n' "$ip" > "$IP_FILE"
  log "run: guest at $ip"

  # The harness's own key, one per state dir, never the user's.
  mkdir -p "$KEYDIR"; chmod 700 "$KEYDIR"
  [ -f "$KEYDIR/id_ed25519" ] || {
    ssh-keygen -q -t ed25519 -N '' -C "fresh-mac-vm harness" -f "$KEYDIR/id_ed25519"
    chmod 600 "$KEYDIR/id_ed25519"
  }
  # A recreated guest on a reused NAT address presents a new host key; the old
  # entry is this harness's own leftover, so drop it rather than fail closed.
  touch "$KNOWN_HOSTS"
  ssh-keygen -R "$ip" -f "$KNOWN_HOSTS" >/dev/null 2>&1 || true

  # The gate goes up BEFORE the key install, not after: on a guest that ignored
  # the provisioning options nothing is reachable until a human has clicked
  # through Setup Assistant and turned Remote Login on, so the instructions
  # have to be on screen while this waits.
  gate_text | tee -a "$LOG"

  local opts=(); while IFS= read -r o; do opts+=("$o"); done < <(ssh_opts)
  if ssh "${opts[@]}" -o BatchMode=yes "$GUEST_USER@$ip" true 2>/dev/null; then
    log "run: key-based ssh already works"
  else
    log "run: installing the harness key (one password login, waiting for sshd)"
    local sp; sp="$(sshpass_bin)"
    # Half an hour of WALL CLOCK, because on a pre-27 guest this is waiting for
    # a human to finish Setup Assistant, not just for sshd to come up. A
    # counter of sleeps would not be: measured 2026-09-12, each failed attempt
    # also spends the 10 s ConnectTimeout, so a loop of 180 ten-second sleeps
    # gave up after 60 minutes, not the 30 the comment claimed.
    local deadline=$(( $(date +%s) + 1800 )) installed=0
    while [ "$(date +%s)" -lt "$deadline" ]; do
      # TWO PLACES, and both are load-bearing (2026-09-20).
      #
      # `~/.ssh/authorized_keys` covers the window BEFORE the guest's first
      # switch, which is when this runs: nothing has composed that file yet.
      # sort -u makes the append idempotent, so a re-run never duplicates.
      #
      # `~/.ssh/authorized_keys.d/fresh-mac-vm-harness.pub` is what survives
      # the switch. sync-ssh-keys COMPOSES ~/.ssh/authorized_keys from the
      # iCloud SSH folder's *.pub files plus that host-local drop-in, and the
      # composition is a REWRITE -- so the appended line above is dropped the
      # moment the guest's first switch runs, and the harness (and `verify`,
      # and `restart`, and every later gssh) loses ssh to a guest it can no
      # longer log into with a password either, the flake having turned
      # password auth off. The drop-in is the third source precisely so a key
      # that belongs to ONE machine and must never reach iCloud has somewhere
      # to live. `verify` asserts it survived.
      if "$sp" -p "$pw" ssh -F /dev/null -o StrictHostKeyChecking=accept-new \
           -o UserKnownHostsFile="$KNOWN_HOSTS" -o ConnectTimeout=10 -o LogLevel=ERROR \
           "$GUEST_USER@$ip" \
           'umask 077; mkdir -p ~/.ssh/authorized_keys.d; k="$(cat)";
            printf "%s\n" "$k" >> ~/.ssh/authorized_keys
            sort -u -o ~/.ssh/authorized_keys ~/.ssh/authorized_keys
            printf "%s\n" "$k" > ~/.ssh/authorized_keys.d/fresh-mac-vm-harness.pub
            chmod 700 ~/.ssh/authorized_keys.d
            chmod 644 ~/.ssh/authorized_keys.d/fresh-mac-vm-harness.pub' \
           < "$KEYDIR/id_ed25519.pub" 2>>"$RUN_LOG"; then
        installed=1; break
      fi
      sleep 10
    done
    [ "$installed" -eq 1 ] || die "could not log in as $GUEST_USER@$ip with the seeded password -- is the guest still installing? see $RUN_LOG"
    ssh "${opts[@]}" -o BatchMode=yes "$GUEST_USER@$ip" true \
      || die "the key was installed but key-based ssh still fails"
    log "run: harness key installed; key-based ssh works"
  fi

  if [ "$wait_gate" -eq 1 ]; then
    cmd_gate_check
  else
    log "run: --no-wait, not polling. Run 'fresh-mac-vm gate-check' after the click."
  fi
}

# ── gate-check ───────────────────────────────────────────────────────────────
# The SAME probe bootstrap.sh uses (have_fda): the system TCC database is
# -rw-r--r-- root:wheel on every Mac, so its permissions let anyone read it and
# TCC is the only thing that can refuse -- which is what makes a successful
# read the proof that the checkbox is on.
gate_open() {
  gssh 'head -c1 "/Library/Application Support/com.apple.TCC/TCC.db" >/dev/null 2>&1' 2>/dev/null
}

cmd_gate_check() {
  local timeout=1800
  while [ $# -gt 0 ]; do
    case "$1" in --timeout) [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || die "--timeout needs a value"; timeout="${2:-}"; shift 2 ;; *) die "gate-check: unknown flag $1" ;; esac
  done
  # Fail loudly on "no VM yet" rather than polling a missing address for half
  # an hour: inside the loop gate_open's failure is indistinguishable from a
  # closed gate.
  require_ip >/dev/null
  # Wall clock, not a count of sleeps: a failed probe against an unreachable
  # guest also spends the ssh ConnectTimeout, so counting sleeps overshoots the
  # stated bound by however long each attempt took.
  local deadline first=1
  deadline=$(( $(date +%s) + timeout ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    if gate_open; then
      log "gate-check: full disk access for remote users is ON (TCC.db readable over ssh)"
      return 0
    fi
    # An `[ ... ] && log` here would be a FALSE simple command on every poll
    # after the first, which under set -e ends the loop and the script.
    if [ "$first" -eq 1 ]; then
      log "gate-check: polling every 10s for the Sharing-pane checkbox (timeout ${timeout}s)"
      first=0
    fi
    sleep 10
  done
  log "gate-check: still closed after ${timeout}s -- the switch would fail TCC-gated steps"
  return 1
}

# ── bootstrap ────────────────────────────────────────────────────────────────
# shellcheck disable=SC2120  # bootstrap calls it bare; the dispatcher passes the user's arguments
cmd_seed_icloud() {
  [ $# -eq 0 ] || die "seed-icloud: unexpected argument $1"
  # On a real-iCloud guest that container IS the user's iCloud Drive: the copy
  # would replace the published bootstrap.sh on every device and the chmod
  # walk would re-mode every file in it (review, 2026-09-13).
  [ "$(seed_icloud_mode)" != real ] || die "seed-icloud refuses on an --icloud real guest: it would write into the real iCloud container"
  local ip; ip="$(require_ip)"
  local opts=(); while IFS= read -r o; do opts+=("$o"); done < <(ssh_opts)
  log "seed-icloud: copying the seed into the guest's iCloud container (~/$GUEST_ICLOUD_REL)"
  # The share stays mounted read-only as the source; the copy is what the
  # flake reads. Modes are re-applied after the copy because virtiofs does not
  # carry the seed's 0600 through. The markers are written only when absent,
  # so a re-run after the conversion (when ~/Desktop is already the symlink)
  # changes nothing. A seed prepared before the Documents/Desktop trees existed
  # gets them here, so an older seed still proves the conversion. The guest's
  # own pre-existing file goes on the DESKTOP only: finder-tree merges every
  # loose Desktop file into the tree, but refuses ~/Documents while a loose
  # file sits at its top level ("still holds ... file them"), by design --
  # the filing tree has no place for unfiled files -- and a fresh Mac's
  # Documents holds nothing but .localized. Measured 2026-09-13: a marker
  # there left ~/Documents unconverted, exactly as documented.
  local script
  script="$(cat <<EOF
set -eu
ic="\$HOME/$GUEST_ICLOUD_REL"
mkdir -p "\$ic"
cp -R "$GUEST_SEED_DIR/." "\$ic/"
sys="\$ic/Documents/[90] System"
mkdir -p "\$sys/SSH" "\$ic/Documents" "\$ic/Desktop"
chmod 700 "\$ic" "\$sys" "\$sys/SSH"
find "\$ic" -type f -exec chmod 600 {} +
# THE ORDER IS THE GUARD, not a -path exclusion. The first version wrote
# \`-not -path "\$sys/*"\`, and find matches -path with fnmatch, where the [90]
# in the real path is a CHARACTER CLASS matching one of 9/0 -- so the pattern
# never matched, the exclusion was always true, and the blanket 644 landed on
# the age key and the private SSH keys, exactly the files it claimed to
# protect (PR #26 review, reproduced: 644 on both). Widen the document trees
# first, then narrow [90] System back to 600, then re-widen only the public
# halves. No pattern receives a bracketed name.
find "\$ic/Documents" "\$ic/Desktop" -type f -exec chmod 644 {} +
find "\$sys" -type f -exec chmod 600 {} +
find "\$sys/SSH" -type f \\( -name '*.pub' -o -name 'known_hosts*' \\) -exec chmod 644 {} +
for d in Documents Desktop; do
  [ -e "\$ic/\$d/$SEED_MARKER" ] || printf 'seeded by fresh-mac-vm on %s\\n' "\$(date '+%Y-%m-%d %H:%M:%S')" > "\$ic/\$d/$SEED_MARKER"
done
mkdir -p "\$HOME/Desktop"
[ -e "\$HOME/Desktop/$LOCAL_MARKER" ] || printf 'a local file that must survive the migration, written %s\\n' "\$(date '+%Y-%m-%d %H:%M:%S')" > "\$HOME/Desktop/$LOCAL_MARKER"
ls -la "\$ic"
EOF
)"
  printf '%s\n' "$script" | ssh "${opts[@]}" "$GUEST_USER@$ip" 'bash -s' || die "seed-icloud failed in the guest"
}

cmd_bootstrap() {
  [ $# -eq 0 ] || die "bootstrap: unexpected argument $1"
  need_guest
  # Before anything is done to the guest, not at the bootouts below: its
  # switch registers the agents, and a run that could not name them afterwards
  # would leave a guest acting on the real clouds on a schedule.
  guest_label_prefix
  [ -n "$GUEST_LABEL_PREFIX" ] \
    || die "no label prefix: neither $REPO/hosts/owner.nix nor this Mac's paths.env (SC_LABEL_PREFIX) declares one, so the guest's agents could not be kept off the real clouds"
  valid_prefix "$GUEST_LABEL_PREFIX" \
    || die "the label prefix '$GUEST_LABEL_PREFIX' is not a reverse-DNS name (two or more \".\"-separated parts of letters, digits and \"-\")"
  # Before any connection, with the other things that must be known first.
  CLONE_URL="$(clone_url)" || die "bootstrap: no clone address (set FRESH_MAC_VM_CLONE_URL, or declare repoUrl in $REPO/hosts/owner.nix)"
  local ip pw ref
  ip="$(require_ip)"; pw="$(seed_password)"; ref="$(seed_ref)"
  gate_open || die "the human gate is still closed -- see 'fresh-mac-vm gate-check'"

  local opts=(); while IFS= read -r o; do opts+=("$o"); done < <(ssh_opts)

  # A VM-ONLY NOPASSWD rule. Everything after this point calls sudo without a
  # tty it can prompt on: Determinate's installer, `sudo nix run .#darwin-rebuild`,
  # and the second switch. Nothing in the flake grants this -- it is written
  # here, into the guest, and dies with it.
  log "bootstrap: installing the VM-only sudoers rule and naming the guest $GUEST_HOSTNAME"
  local setup
  # Read from the here-document directly, not through $(cat <<EOF): bash 3.2
  # (/bin/bash, which a PATH with no Nix profile resolves) scans a
  # here-document inside $( ) for quotes, and the apostrophes in the comments
  # below left the whole file unparseable there, "unexpected end of file"
  # (measured 2026-12-04, the public repository's CI runner).
  IFS= read -r -d '' setup <<EOF || true
set -eu
printf '%s ALL=(ALL) NOPASSWD: ALL\n' '$GUEST_USER' > /etc/sudoers.d/fresh-mac-vm
chmod 440 /etc/sudoers.d/fresh-mac-vm
visudo -c -f /etc/sudoers.d/fresh-mac-vm
# All three name records, because bootstrap.sh's pick_host asks all three.
scutil --set ComputerName '$GUEST_HOSTNAME'
scutil --set HostName '$GUEST_HOSTNAME'
scutil --set LocalHostName '$GUEST_HOSTNAME'
# No display sleep, no screen saver: the person at the guest's window meets
# the hand-over an hour into a run, and a locked guest asks for the harness's
# throwaway password, which nobody knows by heart (measured 2026-09-13). VM
# only, like the sudoers rule.
pmset -a displaysleep 0 sleep 0 disksleep 0 >/dev/null 2>&1 || true
sudo -u '$GUEST_USER' defaults -currentHost write com.apple.screensaver idleTime -int 0 || true
EOF
  setup="${setup%$'\n'}"   # as $( ) left it: no trailing newline
  # Two connections rather than one: sudo -S wants the password on stdin, and
  # the script would be fighting it for the same pipe.
  printf '%s\n' "$setup" | ssh "${opts[@]}" "$GUEST_USER@$ip" 'cat > /tmp/fresh-mac-vm-setup.sh'
  printf '%s\n' "$pw" | ssh "${opts[@]}" "$GUEST_USER@$ip" "sudo -S -p '' /bin/bash /tmp/fresh-mac-vm-setup.sh" \
    || die "the guest setup step failed"

  # The guest's bash reads the bootstrapper by byte offset for the whole run,
  # so the copy it runs must not be replaced while a run is in progress
  # (measured 2026-09-13: a `cp` over the seed's copy mid-run made the guest
  # execute the new file's bytes from the old offset -- "e: command not
  # found", then the main flow again from the top).
  # Which bootstrapper, and how long its hand-over waits. Seeded: the copy at
  # the iCloud path (seed-icloud), waits that cannot be met answered at once
  # (BOOTSTRAP_DRIVE_WAIT=0: nobody signs into Drive in a seeded guest, so the
  # switch runs without the mounts and the Drive-gated steps are noted, which
  # is what that mode has always proved). Real: the share's copy -- the revision
  # under test -- against the guest's own iCloud, with an hour for the person
  # to finish each sign-in in the guest window.
  local script waits
  if [ "$(seed_icloud_mode)" = real ]; then
    # The revision under test, copied over ssh before the run rather than run
    # off the share. Measured 2026-09-13: the guest's virtiofs view of a file
    # replaced on the host is a stale inode -- a rename left the guest with a
    # link-count-0 entry and "No such file or directory", and a cp in place
    # kept the inode so a RUNNING bootstrapper read the new bytes from its old
    # offset. One copy per run, landed by rename, has neither problem.
    script="$(guest_bootstrap_path)"
    bootstrap_resolve
    ssh "${opts[@]}" "$GUEST_USER@$ip" \
      'mkdir -p "$HOME/.cache/fresh-mac-vm" && cat > "$HOME/.cache/fresh-mac-vm/bootstrap.sh.new" && mv -f "$HOME/.cache/fresh-mac-vm/bootstrap.sh.new" "$HOME/.cache/fresh-mac-vm/bootstrap.sh"' \
      < "$_BOOTSTRAP" || die "bootstrap: could not copy bootstrap.sh into the guest"
    log "bootstrap: copied $_BOOTSTRAP (packages.bootstrap of $REPO) into the guest"
    waits="BOOTSTRAP_HANDOVER_WAIT=3600"
    handover_text | tee -a "$LOG"
  else
    cmd_seed_icloud
    script="$(guest_bootstrap_path)"
    waits="BOOTSTRAP_DRIVE_WAIT=0"
  fi

  log "bootstrap: running $script in the guest (ref=$ref, $waits)"
  local t0 t1 rc=0 restarted=0
  t0=$(date +%s)
  # -tt because bootstrap.sh refuses to run without an interactive terminal
  # ([ -t 0 ]) -- the pty ssh allocates is one. BOOTSTRAP_UNATTENDED answers
  # every question with no (the post-switch sign-in chain is browser and TCC
  # work no VM can do); the hand-over waits are condition polls, not
  # questions, so they hold for the person at the guest's window. Until
  # 2026-09-13 an `n` was piped into the pty for the one question there was:
  # a program earlier in the run flushed it (nix and softwareupdate both reset
  # the terminal), and the question then blocked forever, since a pty never
  # delivers the pipe's EOF -- with the switch already complete behind it. No
  # ICLOUD override in either mode: the bootstrapper's own default is the path
  # the flake reads.
  while :; do
    rc=0
    ssh -tt "${opts[@]}" "$GUEST_USER@$ip" \
      "$(rpre) BOOTSTRAP_UNATTENDED=1 $waits BOOTSTRAP_REPO_URL='$CLONE_URL' BOOTSTRAP_REF='$ref' bash \"$script\"" \
      < /dev/null 2>&1 | sed -l 's/\r$//' | tee -a "$LOG" || rc=$?
    # sed -l (BSD: line-buffered), not tr: tr block-buffers into a pipe, so the
    # guest's progress reached the log in 4 KB chunks and a watcher saw nothing
    # for the whole Command Line Tools install (measured 2026-09-13).
    #
    # 75 is the bootstrapper's "restart me, then run me again": the /nix mount
    # point could not be created on this boot (its step_nix has the measured
    # case, a guest whose FileVault was turned on in Setup Assistant). On a
    # real Mac the person restarts and re-runs the one command; here the
    # harness does both, once -- the bootstrapper resumes at the Nix step,
    # everything before it detected as done.
    if [ "$rc" -eq 75 ] && [ "$restarted" -eq 0 ]; then
      log "bootstrap: the guest asked for a restart (rc=75: no /nix mount point on this boot)"
      cmd_restart
      ip="$(require_ip)"
      restarted=1
      log "bootstrap: running $script again after the restart"
      continue
    fi
    break
  done
  t1=$(date +%s)
  log "bootstrap: finished with rc=$rc in $(( (t1 - t0) / 60 ))m$(( (t1 - t0) % 60 ))s"

  # A guest with a real Mac's name on the user's REAL clouds must not keep acting on
  # them on a schedule: the weekly resilience snapshot lands in
  # `<iCloud>/Backups/<host>/` and prunes to the newest eight (a guest's would
  # rotate a real Mac's out), claude-hive's daily run rsyncs the guest's
  # skills into the real hive's skills-export with --delete, the mirror and
  # the sweep write into the real Drive, and the morning brief publishes into
  # the real artifacts trees. Unloaded here, after the switch that registered
  # them; the RunAtLoad runs that already happened DURING the switch
  # (claude-hive, the mirror) are what the rule names as the writes a bootout
  # cannot prevent. Each outcome is logged from a probe, not assumed.
  # bootout returns before the service is gone (measured 2026-09-13: an
  # agent's probe read "still loaded" and a look a minute later found it
  # unloaded), so the probe is polled for a few seconds.
  #
  # The icloud-to-google-photos.* names are the retired photo pipeline's
  # agents. No revision of this flake since c1ef88a registers them, so they
  # are normally reported "not loaded"; they stay in the list only so a guest
  # that builds an older BOOTSTRAP_REF, which still did, is kept off the real
  # clouds too.
  #
  # The prefix is the guest's own once its switch has rendered one: the guest
  # builds CLONE_URL at the seed's ref, which need not be the checkout the
  # host-side value came from (an unpushed change, another --ref), and a wrong
  # prefix makes every probe below a false "not loaded" (review of #367). The
  # host-side value stays for a ref older than SC_LABEL_PREFIX in paths.env.
  local gp
  gp="$(gssh '. /etc/system-config/paths.env 2>/dev/null; printf "%s" "${SC_LABEL_PREFIX:-}"' 2>/dev/null || true)"
  if [ -z "$gp" ]; then
    log "bootstrap: the guest's paths.env declares no label prefix (an older ref); booting out under $GUEST_LABEL_PREFIX"
  elif ! valid_prefix "$gp"; then
    log "bootstrap: WARNING the guest's paths.env declares a label prefix that is not a reverse-DNS name; booting out under $GUEST_LABEL_PREFIX"
  elif [ "$gp" != "$GUEST_LABEL_PREFIX" ]; then
    log "bootstrap: WARNING the guest declares the label prefix $gp, not $GUEST_LABEL_PREFIX; booting out under the guest's own"
    GUEST_LABEL_PREFIX="$gp"
  fi
  local agent agents="resilience-backup claude-hive icloud-drive-mirror downloads-sweep morning-brief
    icloud-to-google-photos.bootstrap icloud-to-google-photos.sync icloud-to-google-photos.setup
    icloud-to-google-photos.app icloud-to-google-photos.menubar"
  for agent in $agents; do
    gssh "launchctl bootout gui/\$(id -u)/$GUEST_LABEL_PREFIX.$agent >/dev/null 2>&1; for i in 1 2 3 4 5 6; do launchctl print gui/\$(id -u)/$GUEST_LABEL_PREFIX.$agent >/dev/null 2>&1 || exit 0; sleep 2; done; exit 1" \
      && log "bootstrap: guest agent $agent is not loaded" \
      || log "bootstrap: WARNING guest agent $agent is still loaded"
  done
  # Whatever the prefix: any of these agents still loaded under ANY label.
  local alt left l
  alt="$(printf '%s\n' $agents | sed 's/\./\\./g' | paste -sd'|' -)"
  left="$(gssh "launchctl list 2>/dev/null | awk '{ print \$3 }'" 2>/dev/null | grep -E "\.($alt)\$" || true)"
  for l in $left; do
    case "$l" in "$GUEST_LABEL_PREFIX".*) continue ;; esac  # reported above
    log "bootstrap: WARNING $l is loaded in the guest, under a label the bootouts above did not name"
  done
  return "$rc"
}

# What the person does in the guest's window while the real-iCloud bootstrap
# waits: everything bootstrap.sh's own hand-over lists, minus what the VM
# cannot do (the Mac App Store refuses to sign in inside a VM, so the mas
# entries stay for a real Mac).
# Restart the guest and wait until it is reachable again AND the person is
# logged in at its console. Under FileVault, fdesetup's authenticated restart
# with the seed password skips the pre-boot unlock once, so sshd comes back
# with nobody at the window; the login window that follows still needs the
# person (macOS allows no automatic login while FileVault is on), and the
# bootstrapper's switch needs that GUI session: launchd's gui domain for the
# agents, Google Drive's mounts, iCloud's own daemons all live in it. A
# guest without FileVault gets a plain restart and lands on the same login
# window. Measured 2026-09-13: `fdesetup supportsauthrestart` is true in a
# tart guest.
cmd_restart() {
  [ $# -eq 0 ] || die "restart: unexpected argument $1"
  local ip pw; ip="$(require_ip)"; pw="$(seed_password)"
  local opts=(); while IFS= read -r o; do opts+=("$o"); done < <(ssh_opts)
  if ssh "${opts[@]}" "$GUEST_USER@$ip" 'sudo -n fdesetup isactive >/dev/null 2>&1'; then
    log "restart: FileVault is on -- authenticated restart (the disk unlocks once without the pre-boot screen)"
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>Username</key><string>%s</string><key>Password</key><string>%s</string></dict></plist>\n' \
      "$GUEST_USER" "$pw" \
      | ssh "${opts[@]}" "$GUEST_USER@$ip" 'sudo -n fdesetup authrestart -inputplist' >/dev/null 2>&1 || true
  else
    log "restart: plain restart"
    ssh "${opts[@]}" "$GUEST_USER@$ip" 'sudo -n shutdown -r now' >/dev/null 2>&1 || true
  fi
  # Wall clock throughout, as in gate-check. First the guest must actually go
  # away, or the "back up" probe below would pass against the old boot.
  local deadline
  deadline=$(( $(date +%s) + 180 ))
  while ssh "${opts[@]}" -o ConnectTimeout=3 "$GUEST_USER@$ip" true 2>/dev/null; do
    [ "$(date +%s)" -lt "$deadline" ] || die "restart: the guest is still up after 180s -- did the restart command fail? see $LOG"
    sleep 3
  done
  log "restart: the guest is down; waiting for its address and sshd"
  ip="$(tart ip "$VM" --wait 600)" || die "restart: the guest got no address back"
  printf '%s\n' "$ip" > "$IP_FILE"
  deadline=$(( $(date +%s) + 600 ))
  until ssh "${opts[@]}" "$GUEST_USER@$ip" true 2>/dev/null; do
    [ "$(date +%s)" -lt "$deadline" ] || die "restart: no sshd within 600s -- a FileVault unlock screen in the guest's window?"
    sleep 5
  done
  log "restart: sshd is back at $ip"
  local console="who | awk -v u=$GUEST_USER '\$1 == u && \$2 == \"console\" { f = 1 } END { exit !f }'"
  if ! ssh "${opts[@]}" "$GUEST_USER@$ip" "$console" 2>/dev/null; then
    log "restart: LOG IN at the guest's window as $GUEST_USER with the seed password -- the switch needs the GUI session (waiting up to an hour)"
    deadline=$(( $(date +%s) + 3600 ))
    until ssh "${opts[@]}" "$GUEST_USER@$ip" "$console" 2>/dev/null; do
      [ "$(date +%s)" -lt "$deadline" ] || die "restart: nobody logged in at the guest's console within an hour"
      sleep 5
    done
  fi
  log "restart: $GUEST_USER is logged in at the console"
}

# The bootstrapper copy the guest runs, per mode, with a literal $HOME for the
# remote shell to expand: real mode runs the ssh-landed copy (see
# cmd_bootstrap), seeded mode the copy seed-icloud made at the iCloud path.
# Never the share: its view of a replaced file is a stale inode (measured
# 2026-09-13, `verify` read "No such file or directory" off it).
guest_bootstrap_path() {
  if [ "$(seed_icloud_mode)" = real ]; then printf '$HOME/.cache/fresh-mac-vm/bootstrap.sh'
  else printf '$HOME/%s/Documents/[03] Reference Docs/bootstrap.sh' "$GUEST_ICLOUD_REL"; fi
}

handover_text() {
  cat <<'EOF'

  ===================== HAND-OVER: SIGN IN IN THE GUEST ====================
  bootstrap.sh runs now and WAITS (up to an hour per item) while you, in the
  guest's window:

    1. Apple Account: if Setup Assistant was skipped, System Settings > sign
       in; iCloud Drive ON, Desktop & Documents Folders OFF. iCloud then
       delivers age-key.txt, SSH/ and Documents/ (the bootstrapper is in
       Documents/[03] Reference Docs) on its own.
    2. Google Drive: the bootstrapper installs it and opens it; sign into
       the accounts it names, keep "Stream files". The guest carries a
       declared host's name, so every Drive that host mounts must appear
       (a host that declares one account signs into that one only).
    3. Apple ID for Xcode: when the bootstrapper prints the xcodes command
       (after the clone), run it in a Terminal IN THE GUEST and answer
       xcodes' prompts (Apple ID, password, a two-factor code). It keeps
       the session in the guest's login keychain and downloads Xcode; the
       bootstrapper waits for both, and the first switch installs Xcode.

  The Mac App Store cannot sign in inside a VM, so App Store entries are
  not part of this proof. Everything else the switch consumes is now signed
  in before it runs, which is what makes ONE switch the whole proof.

  Afterwards, BEFORE destroy: sign out in the guest -- System Settings >
  Apple Account > Sign Out (keep no copy), and the Drive menu > each
  account > Disconnect -- so the VM leaves your Apple trusted-device list
  and each Google account's device list itself; `destroy` refuses while
  either is still signed in (--force skips). A guest deleted while signed
  in stays listed: remove it at appleid.apple.com > Devices and in each
  Google account's security page.
  ==========================================================================

EOF
}

# ── verify ───────────────────────────────────────────────────────────────────
REPORT=""
FAILURES=0

rsection() {  # rsection <title> <remote command>
  local title=$1 cmd=$2 out rc=0
  log "verify: $title"
  out="$(gssh "$(rpre)$cmd" 2>&1)" || rc=$?
  {
    printf '\n## %s\n\n' "$title"
    printf '`%s` (rc=%s)\n\n' "$cmd" "$rc"
    printf '```\n%s\n```\n' "$out"
  } >> "$REPORT"
  printf '%s\n' "$out"
}

rassert() {  # rassert <label> <0|1 pass>
  local label=$1 pass=$2
  if [ "$pass" -eq 0 ]; then
    printf '\n- ASSERT PASS: %s\n' "$label" >> "$REPORT"
    log "verify: ASSERT PASS -- $label"
  else
    printf '\n- ASSERT FAIL: %s\n' "$label" >> "$REPORT"
    log "verify: ASSERT FAIL -- $label"
    FAILURES=$((FAILURES + 1))
  fi
}

cmd_verify() {
  local sync_on=0
  while [ $# -gt 0 ]; do
    case "$1" in --sync-on) sync_on=1; shift ;; *) die "verify: unknown flag $1" ;; esac
  done
  local ip stamp
  ip="$(require_ip)"
  stamp="$(date '+%Y%m%d-%H%M%S')"
  REPORT="$STATE/report-$stamp.md"
  {
    printf '# Fresh-Mac VM proof -- %s\n\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf -- '- VM: `%s` at `%s`\n' "$VM" "$ip"
    printf -- '- Seed: `%s`\n' "$SEED"
    # shellcheck disable=SC1090
    ( . "$SEED_ENV"; printf -- '- Ref under test: `%s`, age key: %s, ssh keys: %s\n' \
        "${BOOTSTRAP_REF:-}" "${AGE_KEY_MODE:-}" "${SSH_KEY_MODE:-}" )
    printf -- '- Host harness: `%s`\n' "$REPO/scripts/fresh-mac-vm.sh"
  } > "$REPORT"

  rsection "bootstrap.sh --status (after the first switch)" \
    "bash \"$(guest_bootstrap_path)\" --status"
  # pending-setup, not pending: the latter is a zsh alias, and a non-interactive
  # ssh shell has none (measured 2026-09-13: "command not found: pending").
  rsection "pending (after the first switch)" "pending-setup"
  rsection "Finder tree: ~/Documents, ~/Desktop, ~/Downloads" \
    'ls -la ~/Documents ~/Desktop ~/Downloads'
  # With a throwaway age key this is EXPECTED to report that the key cannot
  # decrypt secrets.env.age: everything upstream of decryption is still proved.
  rsection "secrets-doctor" "secrets-doctor"
  rsection "paths.env: how many SC_ variables were rendered" \
    'grep -c SC_ /etc/system-config/paths.env'
  rsection "launchd agents for $GUEST_USER" \
    "launchctl list | grep $GUEST_USER || true"
  rsection "/Applications" 'ls /Applications'

  # The one-switch promise, sampled BEFORE any switch verify itself runs (the
  # review of 2026-09-13: sampled after them, the assertion could not tell one
  # switch from two): with the declared Drive mounts present -- this host's
  # own and the work one, which is the right pair on either host since the
  # personal Drive mounts on the personal Mac only (2026-10-07) -- the FIRST switch
  # must already have linked the hive. Both paths come from the guest's own
  # paths.env, never a third copy of the account names.
  local drive_first=0 hive_first=0
  if gssh "$(rpre)"'. /etc/system-config/paths.env && test -d "$SC_MY_DRIVE" && { test -z "${SC_WORK_ACCOUNT:-}" || test -d "$SC_WORK_MY_DRIVE"; }'; then
    drive_first=1
    # ~/.claude/agents is a symlink claude-hive makes into the hive; a plain
    # directory there is the unmounted case ("is not a directory (hive
    # unmounted?)" was the seeded guest's line), so the target is checked.
    if gssh "$(rpre)"'. /etc/system-config/paths.env && test -L "$HOME/.claude/agents" && case "$(readlink "$HOME/.claude/agents")" in "$SC_HIVE_DIR"/*) exit 0 ;; *) exit 1 ;; esac'; then
      hive_first=1
    fi
  fi

  # THE HARNESS'S OWN KEY SURVIVED THE SWITCH (2026-09-20). `run` appends it to
  # the guest's ~/.ssh/authorized_keys, but since remote-shell.nix landed that
  # file is COMPOSED by sync-ssh-keys on every switch -- a rewrite from the
  # iCloud SSH folder plus the host-local ~/.ssh/authorized_keys.d/ drop-in.
  # An appended line is therefore dropped by the guest's first switch, and
  # with password auth off by the same module the harness would have no way
  # back in at all: every later gssh, `restart` and this verify itself would
  # fail, on a guest that looked healthy. `run` writes the key into the
  # drop-in for exactly that reason, and this is the assertion that it worked.
  # The key is matched by its base64 body, the part that does not vary with
  # the comment either side rewrote.
  local hkey
  hkey="$(awk '{print $2}' "$KEYDIR/id_ed25519.pub" 2>/dev/null)"
  if [ -n "$hkey" ] && gssh "grep -qF $(printf %q "$hkey") \"\$HOME/.ssh/authorized_keys\""; then
    rassert "the harness key survived the switch in the composed ~/.ssh/authorized_keys" 0
  else
    rassert "the harness key survived the switch in the composed ~/.ssh/authorized_keys" 1
  fi
  if gssh "test -f \"\$HOME/.ssh/authorized_keys.d/fresh-mac-vm-harness.pub\""; then
    rassert "the harness key is in the host-local drop-in, not appended by hand" 0
  else
    rassert "the harness key is in the host-local drop-in, not appended by hand" 1
  fi

  if [ "$sync_on" -eq 1 ]; then
    # iCloud's "Desktop & Documents Folders" owns ~/Documents and ~/Desktop
    # while it is on, so finder-tree must refuse to convert them and pending
    # must say so -- the refusal is a warning inside a switch's output, which
    # scrolls past, and this is the only place it is ever asserted.
    log "verify: --sync-on, turning the iCloud Desktop & Documents toggle ON"
    gssh "$(rpre)"'defaults write com.apple.finder FXICloudDriveDesktop -bool true; defaults write com.apple.finder FXICloudDriveDocuments -bool true'
    # The refusal lives inside the "still a real directory" arm, so a guest
    # whose folders are already symlinks (a re-run after a plain verify) never
    # reaches it; asserting on the switch output there would fail for the
    # wrong reason. Run --sync-on BEFORE the conversion; a later run says so.
    if gssh "test -L \"\$HOME/Documents\" && test -L \"\$HOME/Desktop\""; then
      log "verify: --sync-on, both folders are already symlinks; the refusal cannot be exercised on this guest (run --sync-on before the plain verify)"
      printf '\n## Second switch with iCloud Desktop & Documents ON\n\nskipped: ~/Documents and ~/Desktop are already symlinks, so the refusal arm is unreachable on this guest.\n' >> "$REPORT"
    else
      local out rc=0
      out="$(gssh "$(rpre)nix-switch --no-update" 2>&1)" || rc=$?
      printf '\n## Second switch with iCloud Desktop & Documents ON (rc=%s)\n\n```\n%s\n```\n' "$rc" "$out" >> "$REPORT"
      # "NOT converting <src> -> <tgt>: ..." is the refusal finder-tree prints;
      # the other two alternatives catch the older wordings.
      if printf '%s\n' "$out" | grep -qiE 'NOT converting|WARNING: ~/(Documents|Desktop)|refus'; then
        rassert "the switch refused to convert ~/Documents or ~/Desktop while the toggle is on" 0
      else
        rassert "the switch refused to convert ~/Documents or ~/Desktop while the toggle is on" 1
      fi
    fi
    # gssh directly, not rsection: rsection runs in a command substitution when
    # its output is captured, which would fold its own log lines into the text
    # being asserted on.
    local pend prc=0
    pend="$(gssh "$(rpre)pending-setup" 2>&1)" || prc=$?
    printf '\n## pending with the toggle ON (rc=%s)\n\n```\n%s\n```\n' "$prc" "$pend" >> "$REPORT"
    if printf '%s\n' "$pend" | grep -qi 'iCloud is syncing your'; then
      rassert "pending names the iCloud Desktop & Documents toggle" 0
    else
      rassert "pending names the iCloud Desktop & Documents toggle" 1
    fi

    log "verify: --sync-on, turning the toggle back off"
    gssh "$(rpre)"'defaults delete com.apple.finder FXICloudDriveDesktop 2>/dev/null; defaults delete com.apple.finder FXICloudDriveDocuments 2>/dev/null; true'
  fi

  rsection "Second switch (nix-switch --no-update)" "nix-switch --no-update"
  rsection "pending (after the second switch)" "pending-setup"
  rsection "bootstrap.sh --status (after the second switch)" \
    "bash \"$(guest_bootstrap_path)\" --status"

  # The conversion is the other half of the finder-tree guard: with the
  # toggle OFF, ~/Documents and ~/Desktop must be symlinks into the iCloud
  # tree with the seed's marker reachable through each, and the Desktop must
  # also hold the guest's own pre-existing file (migration, not replacement;
  # see seed-icloud for why Documents carries no such file).
  # With the user's REAL iCloud in the guest there are no markers (nothing of
  # the harness may land in the real Documents or Desktop), so the assertion is
  # the symlink and a readable target only.
  if [ "$(seed_icloud_mode)" = real ]; then
    if gssh "test -L \"\$HOME/Documents\" && test -d \"\$HOME/Documents/\""; then
      rassert "the guest's Documents folder is a symlink into the real iCloud tree" 0
    else
      rassert "the guest's Documents folder is a symlink into the real iCloud tree" 1
    fi
    if gssh "test -L \"\$HOME/Desktop\" && test -d \"\$HOME/Desktop/\""; then
      rassert "the guest's Desktop folder is a symlink into the real iCloud tree" 0
    else
      rassert "the guest's Desktop folder is a symlink into the real iCloud tree" 1
    fi
  else
    if gssh "test -L \"\$HOME/Documents\" && test -f \"\$HOME/Documents/$SEED_MARKER\""; then
      rassert "the guest's Documents folder is a symlink into the iCloud tree holding the seed's marker" 0
    else
      rassert "the guest's Documents folder is a symlink into the iCloud tree holding the seed's marker" 1
    fi
    if gssh "test -L \"\$HOME/Desktop\" && test -f \"\$HOME/Desktop/$SEED_MARKER\" && test -f \"\$HOME/Desktop/$LOCAL_MARKER\""; then
      rassert "the guest's Desktop folder is a symlink into the iCloud tree holding the seed's and its own file" 0
    else
      rassert "the guest's Desktop folder is a symlink into the iCloud tree holding the seed's and its own file" 1
    fi
  fi
  # ── EVERY LINK A FRESH MAC MUST GET FROM THE FLAKE ALONE (2026-09-19) ────
  # The owner's audit: a fresh Mac must come up with all of these wired by the
  # switch, with no hand-made symlink anywhere. Each is one remote test, run
  # with the guest's own paths.env so this harness carries no second copy of
  # either host's cloud layout. A test whose PRECONDITION is absent (a Drive
  # that never mounted) is reported as
  # SKIPPED rather than failed: it would be failing the guest's network, not
  # this configuration.
  #
  # `link_ok <label> <guest test>`: the test runs under `set -e` with paths.env
  # sourced; exit 0 passes, 75 skips (the EX_TEMPFAIL convention bootstrap.sh
  # already uses for "not this run's fault"), anything else fails.
  link_ok() {
    local label="$1" test="$2" rc=0
    gssh "$(rpre)"'. /etc/system-config/paths.env; '"$test" >/dev/null 2>&1 || rc=$?
    case "$rc" in
      0)  rassert "$label" 0 ;;
      75) log "verify: SKIP -- $label (precondition absent in this guest)"
          printf '\n- ASSERT SKIP: %s (precondition absent)\n' "$label" >> "$REPORT" ;;
      *)  rassert "$label" 1 ;;
    esac
  }
  log "verify: the links a fresh Mac must get from the flake alone"
  link_ok "the ~/Documents symlink into this host's filing tree" \
    'test -L "$HOME/Documents" && test "$(readlink "$HOME/Documents")" = "$SC_DOCUMENTS_TARGET"'
  link_ok "the ~/Desktop symlink into this host's cloud Desktop" \
    'test -L "$HOME/Desktop" && test "$(readlink "$HOME/Desktop")" = "$SC_DESKTOP_TARGET"'
  link_ok "the ~/Downloads inbox as a REAL local folder, never a symlink" \
    'test -d "$HOME/Downloads" && ! test -L "$HOME/Downloads"'
  link_ok "the ~/Artifacts anchor pointing at this host's own artifacts folder" \
    'test -d "$SC_MY_DRIVE" || exit 75; test -L "$HOME/Artifacts" && test "$(readlink "$HOME/Artifacts")" = "$SC_ARTIFACTS_DIR"'
  link_ok "the ~/QuickShare anchor pointing into this host's filing tree" \
    'test -L "$HOME/QuickShare" && case "$(readlink "$HOME/QuickShare")" in *"] QuickShare") exit 0 ;; *) exit 1 ;; esac'
  link_ok "the ~/.ssh restore of every identity the iCloud tree carries" \
    'test -d "$SC_SSH_DIR" || exit 75; for f in "$SC_SSH_DIR"/*; do b="$(basename "$f")"; case "$b" in .*|config) continue ;; esac; test -f "$HOME/.ssh/$b" || exit 1; done'
  # The hive links, both identities. ~/.claude/<dir> points into the hive;
  # ~/.claude-personal/<dir> points back at ~/.claude, which is what makes the
  # two identities one brain.
  link_ok "every ~/.claude hive directory is a link into SC_HIVE_DIR" \
    'test -d "$SC_HIVE_DIR" || exit 75; for d in commands agents rules plans; do test -L "$HOME/.claude/$d" || exit 1; case "$(readlink "$HOME/.claude/$d")" in "$SC_HIVE_DIR"/*) ;; *) exit 1 ;; esac; done'
  # Compared by RESOLVED target: home-manager links each shared entry to its
  # store copy first (~/.claude-personal/<d> -> /nix/store/...-home-manager-
  # files/.claude-personal/<d> -> ~/.claude/<d>), so the first hop is never
  # ~/.claude. Measured 2026-09-20 in the proof: the first-hop test failed on
  # a guest whose links were byte-identical to the personal Mac's own.
  link_ok "every ~/.claude-personal shared entry resolves to the same place as ~/.claude" \
    'for d in skills agents commands plugins projects rules plans themes settings.json; do test -L "$HOME/.claude-personal/$d" || exit 1; test "$(readlink -f "$HOME/.claude-personal/$d")" = "$(readlink -f "$HOME/.claude/$d")" || exit 1; done'
  # The age key is 0600 at exactly one of two places: the DECLARED path
  # (Documents/[90] System) once the layout migration's secrets step
  # has run, or the retired iCloud root until then -- that move is deliberate
  # and waits for BOTH Macs to run the generation (clouds.md), so a proof taken
  # before it finds the key at the root by design (2026-09-20). A copy at both
  # is the one failure worth catching. Existence and mode only: nothing here
  # ever reads or prints the key, and `secrets-doctor` above already proves
  # it decrypts (with a real identity).
  link_ok "the age key is 0600 at the declared iCloud path, or at the retired root until --move-secrets, never both" \
    'd="$SC_AGE_KEY"; r="$SC_ICLOUD/age-key.txt"; if test -f "$d"; then test "$(/usr/bin/stat -f %A "$d")" = 600 && ! test -e "$r"; else test -f "$r" && test "$(/usr/bin/stat -f %A "$r")" = 600; fi'

  # The one-switch promise, on the sample taken before verify's own switches.
  if [ "$drive_first" -eq 1 ]; then
    if [ "$hive_first" -eq 1 ]; then
      rassert "with this host's Drive accounts mounted, the FIRST switch had already linked the hive (~/.claude/agents -> SC_HIVE_DIR)" 0
    else
      rassert "with this host's Drive accounts mounted, the FIRST switch had already linked the hive (~/.claude/agents -> SC_HIVE_DIR)" 1
    fi
  else
    log "verify: Drive was not mounted for this host's accounts before verify's switches; the one-switch assertion is skipped"
  fi
  # With the real identity in the guest -- copied in (real) or delivered by
  # the user's own iCloud (icloud) -- the whole secrets pipeline must pass;
  # with the throwaway one its report is the expected failure (recorded in
  # the secrets-doctor section above), so nothing is asserted.
  local age_mode
  # shellcheck disable=SC1090
  age_mode="$( . "$SEED_ENV"; printf '%s' "${AGE_KEY_MODE:-}" )"
  if [ "$age_mode" = real ] || [ "$age_mode" = icloud ]; then
    if gssh "$(rpre)secrets-doctor" >/dev/null 2>&1; then
      rassert "secrets-doctor passes with the real age key at the iCloud path" 0
    else
      rassert "secrets-doctor passes with the real age key at the iCloud path" 1
    fi
  fi

  log "verify: report written to $REPORT ($FAILURES assertion failure(s))"
  [ "$FAILURES" -eq 0 ]
}

# ── status / ssh / stop / destroy ────────────────────────────────────────────
cmd_status() {
  printf 'repo under test : %s\n' "$REPO"
  printf 'state           : %s\n' "$STATE"
  printf 'log             : %s\n' "$LOG"
  printf 'guest           : %s as %s ("%s")%s\n' \
    "${GUEST_HOSTNAME:-no host yet (FRESH_MAC_VM_GUEST_HOST=<a declared host>)}" "$GUEST_USER" "$GUEST_FULLNAME" \
    "$([ -r "$GUEST_ENV" ] && printf ', recorded by create' || true)"
  [ -z "$GUEST_CONFLICT" ] || printf 'guest conflict  : %s disagrees with the record; other commands refuse until it is unset\n' "$GUEST_CONFLICT"
  guest_label_prefix
  if [ -n "$GUEST_LABEL_PREFIX" ]; then printf 'guest agents    : %s.*\n' "$GUEST_LABEL_PREFIX"
  else printf 'guest agents    : label prefix unknown (no hosts/owner.nix in the repo under test, no SC_LABEL_PREFIX)\n'; fi
  if [ -r "$SEED_ENV" ]; then
    # shellcheck disable=SC1090
    ( . "$SEED_ENV"; printf 'seed            : %s (ref=%s, age=%s, ssh=%s)\n' \
        "$SEED" "${BOOTSTRAP_REF:-?}" "${AGE_KEY_MODE:-?}" "${SSH_KEY_MODE:-?}" )
  else
    printf 'seed            : none (run: fresh-mac-vm prepare)\n'
  fi
  if vm_exists; then
    printf 'vm              : %s exists\n' "$VM"
    if vm_running; then
      printf 'running         : yes, ip %s\n' "$(tart ip "$VM" --wait 1 2>/dev/null || echo '?')"
      if [ -f "$KEYDIR/id_ed25519" ] && [ -s "$IP_FILE" ]; then
        if gssh true 2>/dev/null; then
          printf 'ssh             : key-based ssh works\n'
          if gate_open; then printf 'human gate      : OPEN (full disk access for remote users is on)\n'
          else printf 'human gate      : CLOSED -- see: fresh-mac-vm gate-check\n'; fi
        else
          printf 'ssh             : not reachable with the harness key\n'
        fi
      fi
    else
      printf 'running         : no (run: fresh-mac-vm run)\n'
    fi
  else
    printf 'vm              : none (run: fresh-mac-vm create)\n'
  fi
  local r
  r="$(ls -1t "$STATE"/report-*.md 2>/dev/null | head -1 || true)"
  if [ -n "$r" ]; then printf 'newest report   : %s\n' "$r"; fi
  return 0
}

cmd_ssh() {
  local ip; ip="$(require_ip)"
  local opts=(); while IFS= read -r o; do opts+=("$o"); done < <(ssh_opts)
  exec ssh -t "${opts[@]}" "$GUEST_USER@$ip" "$@"
}

cmd_stop() {
  if vm_exists && vm_running; then
    log "stop: stopping $VM"
    tart stop "$VM" || true
  else
    log "stop: $VM is not running"
  fi
  if [ -s "$RUN_PID" ] && kill -0 "$(cat "$RUN_PID")" 2>/dev/null; then
    kill "$(cat "$RUN_PID")" 2>/dev/null || true
  fi
  rm -f "$RUN_PID" "$IP_FILE"
  return 0
}

# What the guest is still signed into, for `destroy` to refuse on (the user's
# rule, 2026-09-13): a guest signed into the Apple Account is a trusted device
# on it, and a Drive sign-in is a device on each Google account; signing out
# INSIDE the guest removes it from those lists, deleting the VM does not. The
# probes, each measured on both sides of a sign-out the same day: the iCloud
# Drive container `~/Library/Mobile Documents/com~apple~CloudDocs` exists
# while the Apple Account is signed in with iCloud Drive on (the hand-over
# requires exactly that) and the whole `Mobile Documents` directory is gone
# after the sign-out, whereas `MobileMeAccounts.plist` keeps the account's
# record either way (the first probe read it and refused a signed-out guest);
# and Google Drive keeps a `GoogleDrive-<account>` entry under
# ~/Library/CloudStorage per connected account, none once disconnected.
# Prints what is signed in; false when nothing is.
guest_signed_in() {
  local what=""
  if gssh 'test -d "$HOME/Library/Mobile Documents/com~apple~CloudDocs"' 2>/dev/null; then
    what="the Apple Account"
  fi
  if gssh 'ls "$HOME/Library/CloudStorage" 2>/dev/null | grep -q "^GoogleDrive-"' 2>/dev/null; then
    what="${what:+$what and }Google Drive"
  fi
  [ -n "$what" ] || return 1
  printf '%s\n' "$what"
}

cmd_destroy() {
  local force=0
  while [ $# -gt 0 ]; do
    case "$1" in --force) force=1; shift ;; *) die "destroy: unknown flag $1" ;; esac
  done
  # A guest that is off is not asked: there is nobody to sign out, and the
  # lists it may still be on are named in the hand-over text. A guest that
  # RUNS but does not answer is another matter: it may well be signed in, and
  # a failed ssh is no evidence that it is not (review of #367).
  if [ "$force" -eq 0 ] && [ -s "$IP_FILE" ] && vm_running; then
    gssh true 2>/dev/null \
      || die "destroy: $VM is running but does not answer ssh as $GUEST_USER, so whether it is still signed in cannot be checked -- sign out in its window, then: fresh-mac-vm destroy --force"
    local still=""
    still="$(guest_signed_in)" || true
    [ -z "$still" ] || die "destroy: the guest is still signed into $still -- sign out IN THE GUEST first (System Settings > Apple Account > Sign Out; the Drive menu > each account > Disconnect), so the VM leaves your device lists itself, then run destroy again (--force skips this)"
  fi
  cmd_stop
  if vm_exists; then
    log "destroy: deleting the VM $VM"
    tart delete "$VM" || true
  fi
  # The seed goes too, and that is the point: with --age-key real / --ssh-key
  # real it holds the user's own secrets key and private SSH keys, which exist
  # for the length of one proof and no longer. Reports are the only thing kept
  # -- they are the evidence the proof ran.
  if [ -d "$STATE" ]; then
    local keep; keep="$(mktemp -d)"
    local f found=0
    for f in "$STATE"/report-*.md; do
      [ -e "$f" ] || continue
      mv "$f" "$keep/"; found=1
    done
    rm -rf "$STATE"
    mkdir -p "$STATE"; chmod 700 "$STATE"
    if [ "$found" -eq 1 ]; then mv "$keep"/*.md "$STATE/"; fi
    rmdir "$keep" 2>/dev/null || rm -rf "$keep"
    log "destroy: state cleared (seed and keys removed; reports kept in $STATE)"
  fi
  return 0
}

usage() { sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'; }

case "${1:-}" in
  prepare)    shift; cmd_prepare "$@" ;;
  create)     shift; cmd_create "$@" ;;
  run)        shift; cmd_run "$@" ;;
  gate-check) shift; cmd_gate_check "$@" ;;
  bootstrap)  shift; cmd_bootstrap "$@" ;;
  seed-icloud) shift; cmd_seed_icloud "$@" ;;
  verify)     shift; cmd_verify "$@" ;;
  restart)    shift; cmd_restart "$@" ;;
  status)     shift; cmd_status "$@" ;;
  ssh)        shift; cmd_ssh "$@" ;;
  stop)       shift; cmd_stop "$@" ;;
  destroy)    shift; cmd_destroy "$@" ;;
  -h|--help|"") usage ;;
  *) printf 'unknown subcommand: %s\n\n' "$1"; usage; exit 2 ;;
esac
