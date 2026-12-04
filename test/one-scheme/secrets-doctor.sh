#!/usr/bin/env bash
# secrets-doctor against a scratch iCloud root in each layout, and bootstrap's
# own ic_pick probe -- the function text LIFTED OUT of bootstrap.sh, so the
# test cannot drift from the script. No real cloud is touched: the keys are
# throwaways made here.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$PATH"

mk() { mkdir -p "$1/$(dirname "$2")"; age-keygen -o "$1/$2" 2>/dev/null; chmod 600 "$1/$2"; }

A="$T/new-only"; mk "$A" 'Documents/[90] System/age-key.txt'
mkdir -p "$A/Documents/[90] System/SSH"; : > "$A/Documents/[90] System/SSH/id_ed25519"
B="$T/old-only"; mk "$B" 'age-key.txt'
mkdir -p "$B/SSH"; : > "$B/SSH/id_ed25519"
N="$T/none"; mkdir -p "$N"

echo "===== secrets-doctor, key at the NEW path only ====="
( export ICLOUD_ROOT="$A"; bash "$W/scripts/secrets-doctor.sh" 2>&1 | sed -n '1,12p' )
echo
echo "===== secrets-doctor, key at the RETIRED root path only ====="
( export ICLOUD_ROOT="$B"; bash "$W/scripts/secrets-doctor.sh" 2>&1 | sed -n '1,12p' )

echo
echo "===== bootstrap.sh ic_pick (lifted from the script), three layouts ====="
LIFT="$T/ic_pick.sh"
{
  sed -n '/^ICLOUD_SYSTEM=/,/^}$/p' "$W/scripts/bootstrap.sh"
  cat <<'EOS'
printf '  key -> %s\n  SSH -> %s\n' "$(ic_pick "$KEYNAME")" "$(ic_pick SSH)"
EOS
} > "$LIFT"
KEYNAME='age-key.txt'
for root in "$A" "$B" "$N"; do
  printf '%s:\n' "$(basename "$root")"
  ICLOUD="$root" KEYNAME="$KEYNAME" bash "$LIFT" | sed "s#$root/##"
done

echo
echo "===== sync-ssh-keys --check, three layouts (source resolution) ====="
for root in "$A" "$B" "$N"; do
  printf '%s: ' "$(basename "$root")"
  HOME="$T/home-$(basename "$root")" ICLOUD_ROOT_UNUSED=1 \
    bash -c 'mkdir -p "$HOME/.ssh"; exec bash "$0" --check' "$W/scripts/sync-ssh-keys.sh" 2>&1 \
    | head -2 | tr '\n' '|' || true
  echo
done
echo "(the real iCloud root is what an unseeded HOME resolves to; the layouts above"
echo " are exercised by the explicit-argument path the flake uses)"
for root in "$A" "$B"; do
  printf '%s explicit arg: ' "$(basename "$root")"
  HOME="$T/home2-$(basename "$root")" bash -c 'mkdir -p "$HOME/.ssh"; exec bash "$0" --check "$1"' \
    "$W/scripts/sync-ssh-keys.sh" "$root/Documents/[90] System/SSH" 2>&1 | head -2 | tr '\n' '|'
  echo
done
