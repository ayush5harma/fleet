#!/usr/bin/env bash
# Scratch proof of the age-key transition fallback: a scratch iCloud root with
# the key at the NEW path only, and one with it at the OLD root path only.
# Nothing here touches the real clouds; the key is a throwaway generated here.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USER/bin:$PATH"

mk() {  # mk <root> <relative key path>
  local root="$1" rel="$2"
  mkdir -p "$root/$(dirname "$rel")"
  age-keygen -o "$root/$rel" 2>/dev/null
  chmod 600 "$root/$rel"
}

SEC="$W/secrets.env.age"

probe() {  # probe <label> <icloud root>
  local label="$1" root="$2"
  (
    unset AGE_KEY_FILE SC_AGE_KEY
    ICLOUD_ROOT="$root"
    # shellcheck disable=SC1091
    . "$W/scripts/lib/secrets.sh"
    printf '%-22s AGE_KEY_FILE=%s\n' "$label" "${AGE_KEY_FILE#"$root"/}"
    SECRETS_ENC="$SEC"
    if secrets_check_files 2>/dev/null; then printf '%-22s secrets_check_files: found both\n' "$label"
    else printf '%-22s secrets_check_files: rc=%s\n' "$label" "$?"; fi
    # secrets_load must at least get past the file check to the decryption
    # attempt (a throwaway key cannot decrypt the real ciphertext, which is the
    # expected rc 4 and proves the key file was read).
    secrets_load 2>&1 | sed "s#^#${label} load: #"
  )
}

A="$T/new-only"; mk "$A" 'Documents/[90] System/age-key.txt'
B="$T/old-only"; mk "$B" 'age-key.txt'
C="$T/both";     mk "$C" 'Documents/[90] System/age-key.txt'; mk "$C" 'age-key.txt'
D="$T/neither";  mkdir -p "$D"

probe "new-path-only" "$A"
probe "old-path-only" "$B"
probe "both-present"  "$C"
probe "neither"       "$D"

echo
echo "-- SC_AGE_KEY (paths.env) wins when the file exists --"
(
  unset AGE_KEY_FILE
  export SC_AGE_KEY="$A/Documents/[90] System/age-key.txt"
  ICLOUD_ROOT="$B"
  # shellcheck disable=SC1091
  . "$W/scripts/lib/secrets.sh"
  printf 'SC_AGE_KEY set:        AGE_KEY_FILE=%s\n' "$AGE_KEY_FILE"
)
