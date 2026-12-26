#!/usr/bin/env bash
# Export the pinned Claude for Safari iOS build with the fleet's exact signing
# profile. The private key stays in the login keychain; this script never reads
# a P12 password or passes one on a command line.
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
. "$_SCRIPTDIR/lib/src.sh"

sc_load_paths
sc_seed_path

force=0
source_dir=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --force) force=1 ;;
    --help|-h)
      echo "Usage: claude-safari-ios-export [--force] [source-dir]"
      exit 0 ;;
    --*) echo "claude-safari-ios-export: unknown option: $1" >&2; exit 2 ;;
    *)
      [ -z "$source_dir" ] || { echo "claude-safari-ios-export: one source directory expected" >&2; exit 2; }
      source_dir=$1 ;;
  esac
  shift
done

# The export belongs to a Mac that declares its hand-off folder
# (sc.features.safariIosExport renders SC_SAFARI_EXTENSIONS_DIR), not to a
# role's name: until 2026-12-03 this asked for the role "personal".
if [ -z "${SAFARI_IOS_EXPORT_DIR:-${SC_SAFARI_EXTENSIONS_DIR:-}}" ]; then
  echo "  no iOS export on this Mac (sc.features.safariIosExport is off) — skipping"
  exit 0
fi

if [ -z "$source_dir" ]; then
  [ -n "${SC_SRC_CLAUDE_SAFARI:-}" ] || { echo "  Claude for Safari source is undeclared" >&2; exit 1; }
  sc_src_workdir claude-for-safari "$SC_SRC_CLAUDE_SAFARI" || exit 1
  source_dir=$SC_SRC_DIR
fi
[ -x "$source_dir/build-ios.sh" ] || { echo "  build-ios.sh missing from $source_dir" >&2; exit 1; }

export_dir="${SAFARI_IOS_EXPORT_DIR:-${SC_SAFARI_EXTENSIONS_DIR:-}}"
cert_dir="${SC_SIGNING_CERTIFICATES_DIR:-}"
# The profile's file name carries the Apple account's ids, so it is found by
# pattern rather than written here: the one iPhone-Developer-*.mobileprovision
# in the declared certificates folder (two would be ambiguous, so neither is
# taken and the missing-file check below names the problem).
profile="${SAFARI_IOS_PROFILE_FILE:-}"
if [ -z "$profile" ] && [ -n "$cert_dir" ]; then
  profiles=()
  for f in "$cert_dir"/iPhone-Developer-*.mobileprovision; do [ -e "$f" ] && profiles+=("$f"); done
  if [ "${#profiles[@]}" -eq 1 ]; then profile=${profiles[0]}
  else profile="$cert_dir/iPhone-Developer-*.mobileprovision (found ${#profiles[@]})"; fi
fi
p12="${SAFARI_IOS_P12_FILE:-$cert_dir/Certificates.p12}"
[ -n "$export_dir" ] && [ -n "$cert_dir" ] || { echo "  Safari export/signing paths are undeclared" >&2; exit 1; }
# Older builds are removed from this folder further down, so it is only ever
# the one this Mac declares: an override that names another folder is refused.
# Until 2026-12-26 the comparison was against a spelled iCloud path, which no
# Mac could move (sc.safariIosExport.dir now can).
case "$export_dir" in
  /*) ;;
  *) echo "  refusing export directory that is not an absolute path: $export_dir" >&2; exit 1 ;;
esac
[ "$export_dir" = "${SC_SAFARI_EXTENSIONS_DIR:-}" ] \
  || { echo "  refusing export directory other than the one this Mac declares (SC_SAFARI_EXTENSIONS_DIR): $export_dir" >&2; exit 1; }

for signing_file in "$profile" "$p12"; do
  [ -f "$signing_file" ] || { echo "  signing file missing: $signing_file" >&2; exit 1; }
  # An evicted profile or P12 (iCloud's Optimize Mac Storage) is requested and
  # waited for, never read as a stub: 2026-10-16 the old refusal made every
  # tools-update report "tools-update reported a failure" until the files were
  # opened by hand. Both are a few KB (18 KB and 3 KB measured), so 120 s is
  # generous; a miss exits 1 and the next run asks again.
  cloud_fetch_bytes "$signing_file" "${SAFARI_IOS_SIGNING_FETCH_TIMEOUT:-120}" \
    || { echo "  signing file is not downloaded from its cloud yet (the next run asks again): $signing_file" >&2; exit 1; }
done

profile_value() {
  security cms -D -i "$profile" 2>/dev/null | plutil -extract "$1" raw -o - - 2>/dev/null
}
profile_name="$(profile_value Name)"
profile_uuid="$(profile_value UUID)"
profile_team="$(profile_value TeamIdentifier.0)"
profile_appid="$(profile_value Entitlements.application-identifier)"
[ -n "$profile_name" ] && [ -n "$profile_uuid" ] && [ -n "$profile_team" ] \
  || { echo "  could not read the declared provisioning profile" >&2; exit 1; }
# The app's bundle id (2026-12-13): SAFARI_IOS_BUNDLE_ID, else the declared label
# prefix (SC_LABEL_PREFIX, hosts/owner.nix) with ".claude-safari". No account is
# written here; with neither, only a wildcard profile is accepted.
bundle_id="${SAFARI_IOS_BUNDLE_ID:-${SC_LABEL_PREFIX:+$SC_LABEL_PREFIX.claude-safari}}"
if [ "$profile_appid" != "$profile_team.*" ] \
  && { [ -z "$bundle_id" ] || [ "$profile_appid" != "$profile_team.$bundle_id" ]; }; then
  echo "  declared profile does not authorise Claude for Safari: $profile_appid" >&2
  exit 1
fi

profile_store="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
profile_copy="$profile_store/$profile_uuid.mobileprovision"
mkdir -p "$profile_store"
if [ ! -f "$profile_copy" ] || ! cmp -s "$profile" "$profile_copy"; then
  install -m 0600 "$profile" "$profile_copy"
fi

# The P12 contains the leaf and key but not Apple's WWDR G3 intermediate.
# codesign does not fetch intermediates even though `security verify-cert` can,
# so a fresh Mac otherwise reports zero valid identities after a successful
# import. Pin Apple's published certificate bytes before adding the public CA.
wwdr_sha=dcf21878c77f4198e4b4614f03d696d89c66c66008d4244e1b99161aac91601f
wwdr_hashes="$(security find-certificate -a -c 'Apple Worldwide Developer Relations Certification Authority' -Z 2>/dev/null \
  | tr '[:upper:]' '[:lower:]')"
case "$wwdr_hashes" in *"$wwdr_sha"*) wwdr_present=1 ;; *) wwdr_present=0 ;; esac
if [ "$wwdr_present" -eq 0 ]; then
  wwdr="$(mktemp /tmp/AppleWWDRCAG3.XXXXXX.cer)" || exit 1
  if ! /usr/bin/curl -fsSL --proto '=https' --proto-redir '=https' \
       https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer -o "$wwdr" \
     || [ "$(shasum -a 256 "$wwdr" | awk '{print $1}')" != "$wwdr_sha" ] \
     || ! security import "$wwdr" -k "$HOME/Library/Keychains/login.keychain-db" -t cert >/dev/null; then
    unlink "$wwdr" 2>/dev/null || true
    echo "  could not install Apple's pinned WWDR G3 intermediate" >&2
    exit 1
  fi
  unlink "$wwdr"
fi

sign_identity=""
while IFS= read -r identity; do
  identity_team="$(security find-certificate -c "$identity" -p 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null \
    | sed -nE 's/.*OU *= *([A-Z0-9]+).*/\1/p')"
  if [ "$identity_team" = "$profile_team" ]; then sign_identity=$identity; break; fi
done < <(security find-identity -v -p codesigning 2>/dev/null \
  | grep -v 'CSSMERR_' | sed -nE 's/^[^"]*"([^"]+)".*/\1/p')
if [ -z "$sign_identity" ]; then
  echo "  the Certificates.p12 identity is not in the login keychain" >&2
  echo "  tools-update imports it (scripts/signing-import.sh, password SIGNING_P12_PASSWORD" >&2
  echo "  in secrets.env.age); see what it said, or run it and rerun:" >&2
  printf '    bash %q\n' "$_SCRIPTDIR/signing-import.sh" >&2
  exit 1
fi

version="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' \
  "$source_dir/extension/manifest.json" 2>/dev/null)"
[ -n "$version" ] || { echo "  extension manifest has no version" >&2; exit 1; }
mkdir -p "$export_dir"
zip="$export_dir/ClaudeForSafari-iOS-$version.zip"
ipa="$export_dir/ClaudeForSafari-iOS-$version.ipa"
stamp="$HOME/.cache/system-config/claude-safari-ios-export.stamp"
profile_sha="$(shasum -a 256 "$profile" | awk '{print $1}')"
source_id="${SC_SRC_CLAUDE_SAFARI:-$source_dir}"
want_stamp="$source_id|$profile_sha|$profile_uuid|$sign_identity"
if [ "$force" -eq 0 ] && [ -s "$zip" ] && [ -s "$ipa" ] && [ -f "$stamp" ] \
   && [ "$(cat "$stamp" 2>/dev/null)" = "$want_stamp" ]; then
  echo "  Claude for Safari iOS $version already current — skipping build"
  exit 0
fi

SAFARI_IOS_EXPORT_DIR="$export_dir" SAFARI_IOS_PROFILE="$profile_name" \
  bash "$source_dir/build-ios.sh" --export-only || exit 1
[ -s "$zip" ] && [ -s "$ipa" ] || { echo "  current signed iOS export is incomplete" >&2; exit 1; }

embedded_member=""
while IFS= read -r archive_member; do
  case "$archive_member" in
    Payload/*.app/embedded.mobileprovision) embedded_member=$archive_member; break ;;
  esac
done < <(/usr/bin/unzip -Z1 "$ipa")
embedded_uuid="$(/usr/bin/unzip -p "$ipa" "$embedded_member" 2>/dev/null \
  | security cms -D -i /dev/stdin 2>/dev/null \
  | plutil -extract UUID raw -o - - 2>/dev/null)"
[ "$embedded_uuid" = "$profile_uuid" ] || {
  echo "  signed IPA does not embed the declared provisioning profile" >&2
  exit 1
}

for old in "$export_dir"/ClaudeForSafari-iOS-*.zip "$export_dir"/ClaudeForSafari-iOS-*.ipa; do
  [ -f "$old" ] || continue
  case "$old" in "$zip"|"$ipa") ;; *) rm -f -- "$old" ;; esac
done
mkdir -p "$(dirname "$stamp")"
printf '%s\n' "$want_stamp" > "$stamp"
chmod 0600 "$stamp"
echo "  current signed iOS hand-off: $ipa"
