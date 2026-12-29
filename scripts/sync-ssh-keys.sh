#!/usr/bin/env bash
# Restore ~/.ssh from the iCloud-synced SSH folder, then fix modes.
#
# Usage: sync-ssh-keys.sh [<source-dir>]        (default: <iCloud>/Documents/
#                                               [90] System/SSH, then the
#                                               retired <iCloud>/SSH)
#        sync-ssh-keys.sh --check [<source-dir>] report only, exit 1 if anything
#                                                is still missing from ~/.ssh
#
# Called from hosts/common/home/ssh.nix (home.activation) on EVERY switch, as
# the user (these land in the user's ~/.ssh and must stay user-owned), seeded
# once more by bootstrap.sh before the first switch, and deployed as
# `sync-ssh-keys` for a run by hand. This is how a fresh Mac gets its SSH
# identity back: whatever
# the iCloud folder holds -- private keys, their .pub files, known_hosts,
# .pem files -- is restored. Three exclusions:
#   - `config`: the flake writes ~/.ssh/config (hosts/common/home/ssh.nix); a
#     copy in iCloud would fight home-manager's symlink on every switch;
#   - `authorized_keys`: this script COMPOSES that file from the folder's
#     `*.pub` files and `authorized_keys.d/*.pub` (see
#     compose_authorized_keys below) -- copying one as well would give it two
#     writers, and which won would depend on the order;
#   - dotfiles (.DS_Store and friends).
# Idempotent: a file is copied only when absent or different, so a settled
# machine prints nothing.
#
# WHAT THE CLOUD FOLDER IS TRUSTED FOR, said plainly (audit finding 9): whoever
# can write that folder can log in to this Mac over SSH wherever Remote Login is
# on (every key it holds in a *.pub is authorised, see compose_authorized_keys),
# can plant a private key or a `known_hosts` here, and can REPLACE this Mac's
# `known_hosts` (restored as is, by design: it is how a fresh Mac knows its
# hosts). Only the key itself is taken from an authorised line -- `<type>
# <base64> [comment]`; a line with options, cert-authority, a marker or a
# certificate type is refused and never installed -- so the folder can add a
# login, but not a forced command, a CA or a restriction-free option.
#
# iCloud can hand back an EVICTED file (dataless stub, zero local bytes), and
# reading one blocks with no timeout -- on a fresh Mac that is the normal
# state of a folder nobody has opened yet. Bytes are tested by metadata only
# (has_local_bytes(), scripts/lib/fs.sh), an evicted file is requested through
# cloud_fetch_bytes() with a bounded wait, and one that never arrives is
# reported here and by `pending` after every switch, never read.
#
# A STAMP skips all of that on a settled machine (sync mode only): a digest of
# what a run would read or write, built without reading an iCloud file (each
# source's size and mtime, sha256 of each local input and managed destination,
# this script's sha256), matching the last clean run's means nothing to do;
# only the mode pass runs. Measured: sshKeysFromICloud took 7-14 s on the
# switches after iCloud evicted the folder (9, 14, 16 Oct), 0.1 s stamped.
# Limit: a same-size source replaced with its mtime kept (cp -p, rsync -t,
# Time Machine) reads as unchanged; delete the stamp after such a restore.
#   SSH_SYNC_STAMP   stamp file (default ~/.local/state/system-config/ssh-sync.stamp)

set -uo pipefail

case "${1:-}" in
  -h|--help) cat <<'EOF'
Usage: sync-ssh-keys [<folder>]          restore ~/.ssh from the folder and compose authorized_keys
       sync-ssh-keys --check [<folder>]  report what is missing; change nothing

The folder is the SSH folder of fleet's area in iCloud Drive unless you name one.
EOF
    exit 0 ;;
  ""|--check|[!-]*) ;;
  *) echo "sync-ssh-keys: unknown flag: $1 (try --help)" >&2; exit 2 ;;
esac
export PATH="/usr/bin:/bin:/usr/sbin:$PATH"

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/stamp.sh"
unset _LIBDIR

MODE=sync
[ "${1:-}" = "--check" ] && { MODE=check; shift; }
# The folder moved from the iCloud ROOT into the tree's machine-owned area on
# 2026-09-19 (see scripts/lib/secrets.sh for the same move and its reason).
# The caller (hosts/common/home/ssh.nix) passes the DECLARED new path; the
# retired root one is the transition fallback, taken only when the declared
# path does not exist yet — the owner's layout migration performs the move at this
# Mac's own switch, and this script runs in the same switch, before it on a
# first run. A source given on the command line is still honoured first.
ICLOUD_ROOT="$HOME/Library/Mobile Documents/com~apple~CloudDocs"
SRC="${1:-}"
# A run by hand has no SC_SSH_DIR in its environment (2026-12-28: it then
# looked in the retired folder and reported the keys missing), so read the
# declared one. Before the first switch there is no paths.env and this is a
# no-op.
if [ -z "$SRC" ] && [ -z "${SC_SSH_DIR:-}" ] && [ -r "${SC_PATHS_ENV:-/etc/system-config/paths.env}" ]; then
  SC_SSH_DIR="$(sed -n "s/^SC_SSH_DIR='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" | head -n 1)"
fi
if [ -z "$SRC" ] || [ ! -d "$SRC" ]; then
  for c in "$SRC" "${SC_SSH_DIR:-}" "$ICLOUD_ROOT/Documents/[90] System/SSH" "$ICLOUD_ROOT/SSH"; do
    [ -n "$c" ] && [ -d "$c" ] && { SRC="$c"; break; }
  done
fi
[ -n "$SRC" ] || SRC="${SC_SSH_DIR:-$ICLOUD_ROOT/Documents/[90] System/SSH}"
DEST="$HOME/.ssh"
WAIT_PER_FILE="${SSH_SYNC_WAIT:-60}"   # seconds to wait for an evicted file
STAMP="${SSH_SYNC_STAMP:-$HOME/.local/state/system-config/ssh-sync.stamp}"
SELF="${BASH_SOURCE[0]}"
warned=0   # set by every WARNING below: a run that warned must not be stamped

if [ ! -d "$SRC" ]; then
  echo "WARNING: SSH key directory not found at $SRC"
  echo "  To set up: mkdir -p '$SRC' && cp ~/.ssh/id_* '$SRC/'"
  exit 0
fi
# Ask iCloud for the bytes and wait, bounded; 0 = usable. This was its own
# `brctl download` plus a 2 s poll; cloud_fetch_bytes (scripts/lib/fs.sh) is
# the one owner of request-then-poll now, with the same wait ceiling.
materialise() { cloud_fetch_bytes "$1" "$WAIT_PER_FILE"; }
mode_for() {   # private material 600, public/known material 644
  case "$1" in
    *.pub|known_hosts|known_hosts.old) echo 644 ;;
    *) echo 600 ;;
  esac
}
wanted() {   # wanted <path>: a regular file we restore
  local n; n=$(basename "$1")
  [ -f "$1" ] || return 1
  # `authorized_keys` is COMPOSED below, not copied: this script now owns that
  # file, and a hand-made copy in iCloud would fight the composition on every
  # switch (whichever ran last would win, silently). `authorized_keys2` is the
  # legacy second file sshd may still read, and a copy of it would be an
  # unvetted route round the line check in compose_authorized_keys (audit
  # finding 9): never restored either.
  case "$n" in .*|config|authorized_keys|authorized_keys2) return 1 ;; esac
  # sshd RUNS ~/.ssh/rc at every login and reads ~/.ssh/environment: neither
  # is key material, and a copy from a synced folder would be code on every
  # Mac it reaches (security review r3, M6).
  case "$n" in rc|environment) return 1 ;; esac
  return 0
}

# ── ~/.ssh/authorized_keys is COMPOSED, never copied and never appended to ───
# Added 2026-09-20 with hosts/common/remote-shell.nix, which turns sshd on and
# enforces key-only auth. Without this the feature is dead on arrival: measured
# on the personal Mac that day, ~/.ssh/authorized_keys did NOT EXIST and neither did
# nix-darwin's /etc/ssh/nix_authorized_keys.d/, so with passwords refused NO
# login would have been possible at all -- while port 22 answered, so nothing
# would have said so.
#
# The file is built from two sources under the iCloud SSH folder, in this
# order, both of them `*.pub` globs so a key is added by dropping a FILE in
# rather than by editing anything:
#
#   <SSH>/*.pub                  the fleet's own keys, so each Mac can reach
#                                the other (they are already synced there for
#                                the identity restore above)
#   <SSH>/authorized_keys.d/*.pub  everything else -- the phone's key goes
#                                here. An SSH client app (Blink, say) generates a key pair on
#                                the device and exports the public half; drop
#                                that .pub into this folder from the phone's
#                                own Files app and the next switch authorises
#                                it. No terminal, no `ssh-copy-id`, no editing
#                                a file two machines both write.
#   ~/.ssh/authorized_keys.d/*.pub  keys that belong to THIS MAC ONLY, never
#                                synced anywhere (2026-09-20). Read last. This
#                                is the escape hatch for a key that must not
#                                reach the other Mac or the phone: a harness's
#                                throwaway key, a temporary device. Added
#                                because the composition is a REWRITE, so
#                                anything appended to ~/.ssh/authorized_keys by
#                                hand or by a tool is dropped at the next
#                                switch -- which is exactly how
#                                `fresh-mac-vm` lost ssh to its own guest
#                                (scripts/fresh-mac-vm.sh installs its key
#                                there now). Directory 0700, files 0644, both
#                                asserted here.
#
# Written atomically (temp file in the same directory, then rename) at 0600 and
# only when the content actually differs, so a settled machine prints nothing
# and the mtime does not churn. An empty result NEVER replaces an existing
# file: composing an empty authorized_keys over a good one is precisely how
# key-only SSH locks a machine out, and an iCloud folder that has not synced
# yet looks exactly like an empty one.
assert_dropin_modes() {   # the host-local drop-in: directory 0700, keys 0644
  local f
  [ -d "$DEST/authorized_keys.d" ] || return 0
  chmod 700 "$DEST/authorized_keys.d" 2>/dev/null || true
  for f in "$DEST"/authorized_keys.d/*.pub; do
    [ -f "$f" ] && chmod 644 "$f" 2>/dev/null || true
  done
}
compose_authorized_keys() {
  local out tmp f n=0
  out="$DEST/authorized_keys"
  if [ -L "$out" ]; then
    echo "  WARNING: $out is a symlink (managed elsewhere) — not composed"
    warned=1
    return 0
  fi
  tmp="$(mktemp "$DEST/.authorized_keys.XXXXXX")" || {
    echo "  WARNING: could not write into ~/.ssh — authorized_keys not composed"; warned=1; return 1; }
  chmod 600 "$tmp"
  # The host-local drop-in, which is never synced anywhere.
  assert_dropin_modes
  {
    printf '# Composed by sync-ssh-keys from %s\n' "$SRC"
    printf '# Sources, in order: every *.pub there, then every *.pub in its\n'
    printf '# authorized_keys.d/, then every *.pub in ~/.ssh/authorized_keys.d/\n'
    printf '# (this Mac only, never synced).\n'
    printf '# EDITS HERE ARE OVERWRITTEN on the next switch. To authorise a key,\n'
    printf '# drop its .pub into one of those folders; to revoke one, delete it.\n'
  } > "$tmp"
  for f in "$SRC"/*.pub "$SRC"/authorized_keys.d/*.pub "$DEST"/authorized_keys.d/*.pub; do
    [ -f "$f" ] || continue
    if ! materialise "$f"; then
      echo "  WARNING: $(basename "$f") is still iCloud-evicted — NOT in authorized_keys yet"
      warned=1
      continue
    fi
    # ONLY THE KEY is taken from a line (security audit finding 9). The folder is
    # writable by anything that syncs into it, and a line copied whole carries
    # its options with it: command="...", from=, permitopen=, environment=,
    # cert-authority, a @marker. ssh-keygen -l accepts those, so it cannot be
    # the gate. A line is installed only when its FIRST field is a plain key type
    # (not a certificate) and its second is base64, and what is written is
    # `<type> <base64> [comment]` rebuilt from those fields; anything else is
    # refused with the file's name (never the line's content) and not installed.
    keys_in_file=0
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%$'\r'}"
      # read splits on whitespace without globbing, so a comment word like `*`
      # cannot expand into file names.
      read -r ktype kb64 krest <<<"$line"
      [ -n "$ktype" ] || continue
      case "$ktype" in '#'*) continue ;; esac
      case "$ktype" in
        ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com) ;;
        *) echo "  WARNING: $(basename "$f") is not a valid public key on one line (only the plain '<type> <base64> [comment]' form is installed; options, cert-authority, markers and certificates are refused) — that line not installed"
           warned=1; continue ;;
      esac
      case "$kb64" in
        ''|*[!A-Za-z0-9+/=]*)
          echo "  WARNING: $(basename "$f") is not a valid public key on one line (the key is not base64) — that line not installed"
          warned=1; continue ;;
      esac
      kline="$ktype $kb64${krest:+ $krest}"
      if ! printf '%s\n' "$kline" > "$tmp.chk" || ! /usr/bin/ssh-keygen -l -f "$tmp.chk" >/dev/null 2>&1; then
        echo "  WARNING: $(basename "$f") is not a valid public key on one line — that line not installed"
        warned=1; continue
      fi
      printf '%s\n' "$kline" >> "$tmp"
      keys_in_file=$((keys_in_file + 1))
    done < "$f"
    rm -f "$tmp.chk"
    n=$((n + keys_in_file))
  done

  if [ "$n" -eq 0 ]; then
    rm -f "$tmp"
    warned=1
    if [ -s "$out" ]; then
      echo "  WARNING: no usable *.pub under $SRC or ~/.ssh/authorized_keys.d — ~/.ssh/authorized_keys left as it is"
    else
      echo "  WARNING: no *.pub anywhere and no ~/.ssh/authorized_keys — key-only SSH cannot let anyone in"
      echo "    (put this Mac's id_*.pub in $SRC, the phone's in its authorized_keys.d/,"
      echo "     and any key that must stay on this Mac only in ~/.ssh/authorized_keys.d/)"
    fi
    return 1
  fi

  if [ -f "$out" ] && cmp -s "$tmp" "$out"; then rm -f "$tmp"; chmod 600 "$out"; return 0; fi
  if mv "$tmp" "$out"; then
    chmod 600 "$out"
    echo "  Composed ~/.ssh/authorized_keys from $n public key(s)"
  else
    rm -f "$tmp"
    echo "  WARNING: could not replace ~/.ssh/authorized_keys"
    warned=1
    return 1
  fi
  return 0
}

missing=0; restored=0
shopt -s nullglob
if [ "$MODE" = check ]; then
  for f in "$SRC"/*; do
    wanted "$f" || continue
    n=$(basename "$f")
    if [ ! -f "$DEST/$n" ]; then echo "  missing  $n"; missing=$((missing + 1))
    elif has_local_bytes "$f" && ! cmp -s "$f" "$DEST/$n"; then echo "  differs  $n"; missing=$((missing + 1)); fi
  done
  # authorized_keys is composed rather than copied, so --check reports on the
  # RESULT: is there one, and does it carry a key at all.
  if [ ! -s "$DEST/authorized_keys" ] || ! grep -qE '^(ssh|ecdsa|sk)-' "$DEST/authorized_keys" 2>/dev/null; then
    echo "  missing  authorized_keys (no key authorised — key-only SSH would refuse every login)"
    missing=$((missing + 1))
  fi
  # A LOOP, not `ls <glob>`: `shopt -s nullglob` is set above, so an unmatched
  # glob vanishes from the command line and a bare `ls` lists the working
  # directory and succeeds -- the check would then never fire (caught by
  # test/remote-access/authorized-keys.sh).
  akd_keys=0
  for f in "$SRC"/authorized_keys.d/*.pub; do [ -f "$f" ] && { akd_keys=1; break; }; done
  if [ "$akd_keys" -eq 0 ]; then
    echo "  note     no *.pub in $SRC/authorized_keys.d — no phone (or other non-fleet) key is authorised"
  fi
  [ "$missing" -eq 0 ] && echo "  ~/.ssh matches $SRC"
  [ "$missing" -eq 0 ]; exit $?
fi

mkdir -p "$DEST"

# The manifest (header, STAMP): tab-separated so a name with a space stays one
# field; shasum's "<sha256>  <path>" lines need no tag, the path tells them apart.
manifest_inputs() {
  local f local_pubs=()
  printf 'src-dir\t%s\n' "$SRC"
  for f in "$SRC"/*; do
    wanted "$f" || continue
    printf 'src\t%s\t%s\n' "${f##*/}" "$(/usr/bin/stat -L -f '%z %m' "$f" 2>/dev/null || echo gone)"
  done
  for f in "$SRC"/*.pub "$SRC"/authorized_keys.d/*.pub; do
    [ -f "$f" ] || continue
    printf 'pub\t%s\t%s\n' "${f#"$SRC"/}" "$(/usr/bin/stat -L -f '%z %m' "$f" 2>/dev/null || echo gone)"
  done
  for f in "$DEST"/authorized_keys.d/*.pub; do
    [ -f "$f" ] && local_pubs+=("$f")
  done
  # One shasum process for this script and every local key (about 30 ms each).
  /usr/bin/shasum -a 256 -- "$SELF" ${local_pubs[@]+"${local_pubs[@]}"} 2>/dev/null || true
}
manifest_outputs() {
  local f paths=() present=()
  for f in "$SRC"/*; do
    wanted "$f" && paths+=("$DEST/${f##*/}")
  done
  paths+=("$DEST/authorized_keys")
  for f in "${paths[@]}"; do
    if [ -L "$f" ]; then printf 'dst\t%s\tsymlink\n' "${f##*/}"
    elif [ -f "$f" ]; then printf 'dst\t%s\tfile\n' "${f##*/}"; present+=("$f")
    else printf 'dst\t%s\tmissing\n' "${f##*/}"
    fi
  done
  [ "${#present[@]}" -eq 0 ] || /usr/bin/shasum -a 256 -- "${present[@]}" 2>/dev/null || true
}
# The input half is frozen before the run, the output half read after it.
manifest_inputs_text=$(manifest_inputs)
manifest_digest() {
  { printf '%s\n' "$manifest_inputs_text"; manifest_outputs; } | LC_ALL=C sort | /usr/bin/shasum -a 256 | cut -d' ' -f1
}

# ssh refuses a private key that is not 0600 and a ~/.ssh that is not 0700;
# re-assert both every run (a restore from anywhere else can leave 644s),
# stamped or not.
assert_modes() {
  local k
  chmod 700 "$DEST"
  assert_dropin_modes
  for k in "$DEST"/*; do
    [ -f "$k" ] && [ ! -L "$k" ] || continue
    case "$(basename "$k")" in config) continue ;; esac
    chmod "$(mode_for "$(basename "$k")")" "$k" 2>/dev/null || true
  done
}

pre_digest=$(manifest_digest)
if stamp_fresh "$STAMP" "$pre_digest"; then  # stamp-gate
  assert_modes
  exit 0
fi

for f in "$SRC"/*; do
  wanted "$f" || continue
  n=$(basename "$f"); target="$DEST/$n"
  if [ -L "$target" ]; then
    echo "  WARNING: $target is a symlink (managed elsewhere) — not overwritten"
    warned=1; continue
  fi
  if ! materialise "$f"; then
    echo "  WARNING: $n is still iCloud-evicted after ${WAIT_PER_FILE}s — not restored yet (re-run: sync-ssh-keys)"
    missing=$((missing + 1)); warned=1; continue
  fi
  if [ ! -f "$target" ] || ! cmp -s "$f" "$target"; then
    # A different local file is kept beside it before iCloud's replaces it
    # (review r3, M6): a Mac that already had its own key must not lose it.
    # Not known_hosts: it differs after every new host this Mac meets, holds
    # no secret, and a copy per switch would pile up.
    case "$n" in known_hosts|known_hosts.old) bk=0 ;; *) bk=1 ;; esac
    if [ "$bk" -eq 1 ] && [ -f "$target" ] && ! cp -p "$target" "$target.pre-fleet.$(date +%s)"; then
      echo "  WARNING: could not back up $n before replacing it — left as it is"
      warned=1; continue
    fi
    # Created under umask 077: a private key copied first and narrowed after
    # was readable by the umask's mode in between (2026-12-20).
    if ( umask 077; cp "$f" "$target" ); then
      chmod "$(mode_for "$n")" "$target"
      echo "  Restored $n from iCloud"; restored=$((restored + 1))
    else
      echo "  WARNING: could not copy $n into ~/.ssh"; missing=$((missing + 1)); warned=1
    fi
  fi
done

# The restore has to have run first: the fleet's own *.pub files are read from
# the iCloud folder, not from ~/.ssh, but materialising them there means the
# common case costs nothing here.
compose_failed=0
compose_authorized_keys || compose_failed=1

assert_modes

# Only a run with nothing left undone is remembered; failing to write the
# stamp costs the next switch a full run, never this one.
if [ "$missing" -eq 0 ] && [ "$warned" -eq 0 ] && [ "$compose_failed" -eq 0 ]; then
  stamp_write "$STAMP" "$(manifest_digest)" || true
fi
exit 0
