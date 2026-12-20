#!/usr/bin/env bash
# Put the fleet's Apple signing material where codesign and Xcode find it:
# every *.p12 in SC_SIGNING_CERTIFICATES_DIR (<iCloud>/Documents/[90] System/
# Certificates) into the login keychain, Apple's WWDR G3 intermediate beside
# it, and every *.mobileprovision into Xcode's profile store. tools-update runs
# it before the Claude for Safari build, so bootstrap's first switch signs that
# app (and wBlock, the iOS export) with the real identity; safe to run by hand.
#
# Until 2026-10-26 the identity was a `security import` the iOS export printed
# for a human to run, so a fresh Mac built Claude for Safari ad hoc until
# someone did. The .p12 password is SIGNING_P12_PASSWORD in secrets.env.age,
# read in a subshell and handed to `security -i` and openssl on stdin, never
# on a command line (measured: `security -i` takes quoted paths with spaces
# and brackets, returns 1 on a wrong password, and does not echo the line).
#
# Keychain writes need the user's GUI security session, which a terminal
# switch has and root activation does not (restore-secrets.sh): a refused
# import is one line and exit 1, so tools-update retries at the next switch.
# The first codesign with a newly imported key may still ask "codesign wants
# to sign using key"; Always Allow answers it for good.
set -uo pipefail

_SCRIPTDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
[ -f "$_SCRIPTDIR/lib/paths.sh" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _SCRIPTDIR="$_sc_r/scripts"; }
[ -f "$_SCRIPTDIR/lib/paths.sh" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_SCRIPTDIR/lib/paths.sh"
# shellcheck disable=SC1091
. "$_SCRIPTDIR/lib/fs.sh"
# shellcheck disable=SC1091
. "$_SCRIPTDIR/lib/secrets.sh"
# The overrides exist for test/code-signing/signing-import.sh, which points
# all three at a scratch root; nothing in the fleet sets them. A folder in the
# environment wins over paths.env, which sc_load_paths would otherwise apply.
_env_dir="${SC_SIGNING_CERTIFICATES_DIR:-}"
sc_load_paths
sc_seed_path
KC="${SIGNING_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
PROFILES="${SIGNING_PROFILE_STORE:-$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles}"
DIR="${_env_dir:-${SC_SIGNING_CERTIFICATES_DIR:-}}"
unset _env_dir
# LibreSSL reads the RC2-40 bags macOS Keychain exports; OpenSSL 3 (first on
# the seeded PATH) refuses them without -legacy.
OPENSSL=/usr/bin/openssl
FETCH_TIMEOUT="${SIGNING_FETCH_TIMEOUT:-120}"
rc=0

if [ -z "$DIR" ] || [ ! -d "$DIR" ]; then
  echo "  signing: no certificates folder (${DIR:-undeclared}) — nothing to import"
  exit 0
fi

# ── Provisioning profiles ───────────────────────────────────────────────────
for pp in "$DIR"/*.mobileprovision; do
  [ -f "$pp" ] || continue
  name="${pp##*/}"
  # An evicted file is requested and waited for, never read as a stub (the
  # iOS export's 2026-10-16 lesson); both kinds are a few KB.
  cloud_fetch_bytes "$pp" "$FETCH_TIMEOUT" 2>/dev/null \
    || { echo "  signing: $name is not downloaded from iCloud yet — the next run asks again"; rc=1; continue; }
  uuid="$(security cms -D -i "$pp" 2>/dev/null | plutil -extract UUID raw -o - - 2>/dev/null)"
  [[ "$uuid" =~ ^[0-9A-Fa-f-]{36}$ ]] || { echo "  signing: $name is not a readable provisioning profile"; rc=1; continue; }
  dest="$PROFILES/$uuid.mobileprovision"
  if cmp -s "$pp" "$dest"; then
    echo "  signing: profile $name current"
  elif mkdir -p "$PROFILES" && install -m 0600 "$pp" "$dest"; then
    echo "  signing: installed profile $name ($uuid)"
  else
    echo "  signing: could not install profile $name"; rc=1
  fi
done

# ── Identities ──────────────────────────────────────────────────────────────
p12s=()
for p in "$DIR"/*.p12; do [ -f "$p" ] && p12s+=("$p"); done
[ "${#p12s[@]}" -gt 0 ] || { echo "  signing: no .p12 in $DIR"; exit "$rc"; }

if [ -n "${SIGNING_P12_PASSWORD+x}" ]; then
  pw=$SIGNING_P12_PASSWORD; unset SIGNING_P12_PASSWORD
else
  # A subshell, so the exported plaintext of every other secret dies with it
  # instead of reaching security, openssl and curl as environment.
  pw="$(secrets_load >/dev/null 2>&1 && printf '%s' "${SIGNING_P12_PASSWORD:-}")"
fi
if [ -z "$pw" ]; then
  echo "  signing: SIGNING_P12_PASSWORD is not in secrets.env.age (or it did not decrypt) — set it with: secrets-edit --set-stdin SIGNING_P12_PASSWORD"
  exit 1
fi

have_identity() { security find-identity -p codesigning "$KC" 2>/dev/null | grep -q "$1"; }

# The private key's keychain label is the .p12's friendly name, and this one
# carries none, so `security import` names the key with a random hex id. The
# copy imported is re-packed under this fixed name instead, so bootstrap can
# give codesign exactly this key (set-key-partition-list -l) and no other
# app's (2026-10-26).
SIGNING_KEY_LABEL="system-config Apple signing"

for p in "${p12s[@]}"; do
  name="${p##*/}"
  cloud_fetch_bytes "$p" "$FETCH_TIMEOUT" 2>/dev/null \
    || { echo "  signing: $name is not downloaded from iCloud yet — the next run asks again"; rc=1; continue; }
  sha1="$(printf '%s\n' "$pw" | "$OPENSSL" pkcs12 -in "$p" -nokeys -clcerts -passin stdin 2>/dev/null \
    | "$OPENSSL" x509 -noout -fingerprint -sha1 2>/dev/null | sed 's/.*=//; s/://g')"
  [[ "$sha1" =~ ^[0-9A-F]{40}$ ]] \
    || { echo "  signing: $name does not open with SIGNING_P12_PASSWORD — not imported"; rc=1; continue; }
  subject="$(printf '%s\n' "$pw" | "$OPENSSL" pkcs12 -in "$p" -nokeys -clcerts -passin stdin 2>/dev/null \
    | "$OPENSSL" x509 -noout -subject 2>/dev/null | sed -nE 's/.*CN *= *([^/,]+).*/\1/p')"
  if have_identity "$sha1"; then
    echo "  signing: ${subject:-$name} already in the keychain"
    continue
  fi
  # The re-pack (SIGNING_KEY_LABEL) happens in a private scratch folder that is
  # removed straight after; if it fails, the original is imported as before.
  src="$p"; stage="$(mktemp -d)"; chmod 700 "$stage"
  if printf '%s\n' "$pw" | "$OPENSSL" pkcs12 -in "$p" -nodes -passin stdin -out "$stage/id.pem" 2>/dev/null \
     && printf '%s\n' "$pw" | "$OPENSSL" pkcs12 -export -in "$stage/id.pem" -name "$SIGNING_KEY_LABEL" \
          -passout stdin -out "$stage/id.p12" 2>/dev/null; then
    src="$stage/id.p12"
  fi
  # -x: the private key stays non-extractable once imported. -T: codesign and
  # security may use it without a prompt per call. No `-f pkcs12`: with it
  # `security import` ignores the friendly name and labels the key "Imported
  # Private Key" (measured 2026-10-26); the .p12 extension sets the format.
  printf 'import "%s" -k "%s" -x -T /usr/bin/codesign -T /usr/bin/security -P "%s"\n' \
    "$src" "$KC" "$pw" | security -i >/dev/null 2>&1
  rm -rf "$stage"
  if have_identity "$sha1"; then
    echo "  signing: imported ${subject:-$name} into the keychain"
  else
    echo "  signing: the keychain refused $name (locked, or no GUI session) — the next switch retries"
    rc=1
  fi
done
unset pw

# ── Apple's WWDR G3 intermediate ────────────────────────────────────────────
# The .p12 carries the leaf and key but not the intermediate, and codesign
# does not fetch it, so a fresh Mac reports zero VALID identities after a good
# import. Apple's published bytes, pinned (the iOS export's check, same hash).
if [ "${SIGNING_SKIP_WWDR:-0}" != 1 ]; then
  wwdr_sha=dcf21878c77f4198e4b4614f03d696d89c66c66008d4244e1b99161aac91601f
  if ! security find-certificate -a -c 'Apple Worldwide Developer Relations Certification Authority' -Z 2>/dev/null \
       | tr '[:upper:]' '[:lower:]' | grep -q "$wwdr_sha"; then
    wwdr="$(mktemp /tmp/AppleWWDRCAG3.XXXXXX)"
    if /usr/bin/curl -fsSL --proto '=https' --proto-redir '=https' --max-time 60 \
         https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer -o "$wwdr" \
       && [ "$(shasum -a 256 "$wwdr" | awk '{print $1}')" = "$wwdr_sha" ] \
       && security import "$wwdr" -k "$KC" -t cert >/dev/null 2>&1; then
      echo "  signing: installed Apple's WWDR G3 intermediate"
    else
      echo "  signing: could not install Apple's WWDR G3 intermediate (offline?) — the next switch retries"
      rc=1
    fi
    rm -f "$wwdr"
  fi
fi

exit "$rc"
