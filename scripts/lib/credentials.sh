#!/usr/bin/env bash
# The ONE list of file names that look like credential material, for every
# script that carries files into Google Drive. Source via _LIBDIR like the
# other libs (scripts/lib/secrets.sh has the probe order).
#
# WHY ONE LIST (2026-09-19). icloud-drive-mirror.sh kept its own rsync
# excludes for signing certs, profiles and keys, so work credential material
# never gained a personal-Drive copy. The downloads sweep then gained two
# sources a person drops arbitrary files into (the Desktop, and iCloud's
# Downloads/ the iPhone saves to), and the personal Mac's Desktop held an
# `apple_id.txt` the first switch would have uploaded (the PR #22 review).
# Two copies of this list drift; both scripts now ask these functions.
#
# TWO KINDS OF RULE (the PR #22 delta review measured the first version: a
# recursive scan with every rule flagged 14 of 30 apps in /Applications --
# `roots.pem`, `*Password*.strings`, `git-credential-store`, a "Token Light"
# theme -- and took ~25 s):
#   KEY-FILE names: exact shapes of key and credential files. They apply to
#     any file, at any depth inside a PLAIN folder (never inside a bundle).
#   WORD names (`*token*`, `*secret*`, ...): a person's own note or export.
#     They apply ONLY to a top-level plain file the sweep is looking at,
#     never to folders or to files inside them, where they mostly hit
#     localisation strings and themes.
# Matching is on the BASENAME, case-insensitive, as shell globs.

CREDENTIAL_KEY_GLOBS=(
  # what icloud-drive-mirror.sh excluded since 2026-08-31
  '*.p12' '*.mobileprovision' '*.keychain*' '*.pem'
  'id_rsa*' 'id_ed25519*' 'id_ecdsa*' 'id_dsa*' '*Signing Certificates*'
  # the delta review's gaps, each a key type this owner holds or uses
  'age-key*' '*age*key*' '*.age'                 # age identity and ciphertext
  '*.p8' 'AuthKey_*'                            # App Store Connect / APNs keys
  '*.jks' '*.keystore'                          # Android signing
  '*.pfx' '*.kdbx' '*.ppk'                      # PKCS#12, KeePass, PuTTY
  'secring*' '*private*key*'                    # GPG secret keyrings, exported private keys
  # VPN profiles and config files that carry tokens
  '*.ovpn' '.env' '*.env' '.netrc' 'kubeconfig' '*.kubeconfig'
  '.npmrc' '.pypirc' '.git-credentials'
  # AWS console downloads (2026-10-07): a new IAM access key saves as
  # `<user>_accessKeys.csv`, the root key as `rootkey.csv` and the console
  # password as `<user>_credentials.csv`, each with a browser " (1)" suffix on
  # a repeat; none matched anything above. They end in .csv, so these apply at
  # any depth without catching source files (AccessKeyHelper.swift,
  # AccessKeysWithSDKNudges.jsx, axe-core's accesskeys.json).
  '*accesskey*.csv' '*access[-_ ]key*.csv' 'rootkey*.csv' '*credentials*.csv'
  # Other credential exports and service-account keys that carry no word name.
  '*firebase-adminsdk*.json'
  # Bitwarden exports are .json, .csv or .zip; a bare `bitwarden*export*` held
  # a bitwarden/clients checkout (bitwarden-json-export-types.ts).
  'bitwarden*export*.json' 'bitwarden*export*.csv' 'bitwarden*export*.zip'
  # Firefox writes exactly `logins.csv` (plus a browser dedupe suffix); a wider
  # `logins*.csv` held analytics exports (logins-per-day.csv).
  'logins.csv' 'logins (*).csv' 'logins(*).csv' 'logins-[0-9].csv'
)
# GCP service-account key files are `<project>-<12 hex>.json`, with a browser
# " (1)" or `-1` suffix on a repeat. The name only SHORTLISTS: twelve digits or
# hex also end timestamps (export-202610071230.json) and dashboard ids, so
# is_gcp_service_account reads the first bytes and wants the key's own
# `"type": "service_account"` before holding the file.
_HEX12='[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]'
CREDENTIAL_GCP_NAME_GLOBS=("*-$_HEX12.json" "*-$_HEX12 (*).json" "*-$_HEX12-[0-9].json")
CREDENTIAL_WORD_GLOBS=(
  '*apple_id*' '*password*' '*passwd*' '*credential*' '*secret*' '*token*' '*recovery*'
  # A person's own note or export of an access key. Word names only: at depth
  # a loose name would hold back source trees. The name must END at "key(s)" or
  # continue with `-`, `_` or `.`, so "Remote Access Keynote.pdf", "Access
  # keyboard shortcuts.pdf" and "Data Access Keys policy.docx" stay ordinary
  # (a space after "keys" does not count: it is prose, not a file name).
  '*accesskey' '*accesskey[-_.]*' '*accesskeys' '*accesskeys[-_.]*'
  '*access[-_ ]key' '*access[-_ ]key[-_.]*' '*access[-_ ]keys' '*access[-_ ]keys[-_.]*'
  # A browser's dedupe suffix starts with a space, which the forms above
  # exclude on purpose: "access key (1).txt" is the same note downloaded twice.
  '*accesskey (*' '*accesskeys (*' '*access[-_ ]key (*' '*access[-_ ]keys (*'
)

# _cred_match <name> <glob...>: case-insensitive glob match on a basename.
# The option is restored with shopt -q rather than `$(shopt -p)`: a command
# substitution forks, and this runs once per name a scan returns.
_cred_match() {
  local name="$1" g rc=1 was=0
  shift
  shopt -q nocasematch && was=1
  shopt -s nocasematch
  for g in "$@"; do
    # shellcheck disable=SC2053  # $g is a glob on purpose
    if [[ $name == $g ]]; then rc=0; break; fi
  done
  [ "$was" -eq 1 ] || shopt -u nocasematch
  return "$rc"
}

# is_key_file <path>: a key-file name, or a `.key` that is not a Keynote deck.
# `*.key` is both a PEM/raw private key and Apple's Keynote format; a Keynote
# deck is either a package (a directory) or a zip (magic "PK"), so a regular
# file whose first two bytes are not "PK" counts. The two bytes are read only
# when the file has local bytes (reading a dataless stub can block); a stub
# named *.key is held, the safe side.
is_key_file() {
  local p="$1" name="${1##*/}"
  _cred_match "$name" "${CREDENTIAL_KEY_GLOBS[@]}" && return 0
  if _cred_match "$name" '*.key' && [ -f "$p" ] && [ ! -L "$p" ]; then
    if declare -F has_local_bytes >/dev/null && ! has_local_bytes "$p"; then return 0; fi
    [ "$(head -c 2 "$p" 2>/dev/null)" = "PK" ] && return 1
    return 0
  fi
  return 1
}

# is_gcp_service_account <path>: a regular file named like a GCP key AND whose
# first ~300 bytes carry `"type": "service_account"` (any whitespace). Bytes
# are read only when the file has local bytes (a stub could block); a stub with
# the name is held, the safe side, as for `.key`.
is_gcp_service_account() {
  local p="$1"
  _cred_match "${p##*/}" "${CREDENTIAL_GCP_NAME_GLOBS[@]}" || return 1
  [ -f "$p" ] && [ ! -L "$p" ] || return 1
  if declare -F has_local_bytes >/dev/null && ! has_local_bytes "$p"; then return 0; fi
  head -c 300 "$p" 2>/dev/null | tr -d '\n\r' | grep -qE '"type"[[:space:]]*:[[:space:]]*"service_account"'
}

# is_credential_top <path>: for a TOP-LEVEL plain file (an item the sweep
# found directly in a source): a key file, a word name, or a service-account
# key by name and content.
is_credential_top() {
  is_key_file "$1" && return 0
  _cred_match "${1##*/}" "${CREDENTIAL_WORD_GLOBS[@]}" && return 0
  is_gcp_service_account "$1"
}

# is_bundle <dir>: a macOS bundle or package, which is an opaque unit: its
# insides are the vendor's (certificates, "Password" strings) and it moves or
# stays whole. By extension, or by the Contents/Info.plist every bundle has.
is_bundle() {
  case "${1%/}" in
    *.app|*.framework|*.bundle|*.plugin|*.appex|*.kext|*.utm|*.pkg|*.mpkg|*.xcarchive|*.photoslibrary|*.key|*.pages|*.numbers|*.rtfd|*.xcodeproj|*.xcworkspace|*.playground) return 0 ;;
  esac
  [ -f "$1/Contents/Info.plist" ]
}

# credential_paths <dir> [first]: print, one per line and relative to <dir>,
# every entry at or under a PLAIN folder whose name is a key file (with
# `first`, only the first). Never enters a bundle: bundles are pruned by
# extension, and a `Contents` directory (every bundle's interior) wherever it
# appears. Names only, apart from the two-byte `.key` check above. find does
# the name matching (-iname, the same globs), so only candidates reach the
# shell: per-file shell matching cost 4.4 s over /Applications (2026-09-19).
credential_paths() {
  local dir="$1" first="${2:-}" p hit=1 g
  local -a names=()
  is_bundle "$dir" && return 1
  for g in "${CREDENTIAL_KEY_GLOBS[@]}" '*.key'; do names+=(-o -iname "$g"); done
  while IFS= read -r -d '' p; do
    if is_key_file "$dir/${p#./}"; then
      printf '%s\n' "${p#./}"; hit=0
      [ -n "$first" ] && return 0
    fi
  done < <(cd "$dir" 2>/dev/null && find . -mindepth 1 \
      \( -type d \( -name Contents -o -iname '*.app' -o -iname '*.framework' -o -iname '*.bundle' \
         -o -iname '*.plugin' -o -iname '*.appex' -o -iname '*.kext' -o -iname '*.utm' -o -iname '*.pkg' \
         -o -iname '*.xcarchive' -o -iname '*.photoslibrary' -o -iname '*.key' -o -iname '*.pages' \
         -o -iname '*.numbers' -o -iname '*.rtfd' \) -prune \) \
      -o \( -false "${names[@]}" \) -print0 2>/dev/null)
  return "$hit"
}
credential_inside() { credential_paths "$1" first; }
