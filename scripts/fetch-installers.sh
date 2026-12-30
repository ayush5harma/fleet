#!/usr/bin/env bash
# Fetches app installers from upstream into a LOCAL, TEMPORARY cache, driven
# by app-sources.json (repo root); install-apps.sh installs whatever the
# cache holds and deletes the installer. Nothing is kept on disk or in a cloud
# since 2026-09-06 (an installer is fetched fresh, so a stored copy cannot go stale).
# Every acquired file goes through ONE shared pipeline below: verify ->
# normalize (zip_app repack) -> byte-compare -> atomic write into <root>/<dest>.
#
# "Already installed" is decided from install-apps' records
# (~/.local/state/nix-app-installer/installed/<dest>): same upstream
# fingerprint (HEAD Last-Modified/Content-Length/ETag, or the Xcode version)
# AND every named app present in /Applications. Xcode additionally compares
# the installed Xcode.app build against the newest one, so an up-to-date
# Xcode is never re-downloaded even with no record.
#
# Resolvers:
#   direct   use 'url' verbatim (vendor "latest" links)
#   github   newest release of 'repo', first asset matching 'asset' regex
#   appcast  newest enclosure in a Sparkle 'appcast' matching the dest's type
#            (optional 'asset' regex narrows the enclosures first)
#   xcodes   latest Xcode via the `xcodes` CLI — the ONLY way through Apple's
#            sign-in gate. Version discovery is unauthenticated
#            (xcodereleases.com/data.json); the download itself needs a one-time
#            interactive sign-in (xcode-signin) to store the Apple ID session in
#            the Keychain, after which unattended runs work until the session
#            expires. 'channel': "latest" (the highest version, beta or stable),
#            "prerelease" (the newest by date, the default) or "release" (the
#            newest final release by date).
#   adobe    Adobe's Creative Cloud desktop app, the standalone build. The
#            version comes from the feature feed the app itself polls
#            (ccdConfig.xml) and the CDN path is composed from it, the way
#            Homebrew's cask tracks it; an installed app at or past that
#            version is current, record or not. 'url' is the manual fallback.
#   mas      a Mac App Store app (kind .mas, 2026-09-08). NOTHING is
#            downloaded here: the Store owns the bytes and the updates. Every
#            'produces' bundle present means current; otherwise the cache file
#            is a one-line marker (mas_id=<id>, the numeric App Store id) and
#            install-apps.sh does the install.
#   manual   browser-assisted flow (opens 'url', detects the download) — for
#            vendors with no stable machine-fetchable source. Interactive only.
#   file     an installer already on this Mac: 'path' (absolute, '~', or
#            $SC_* from paths.env; nothing else is expanded) to a file whose
#            extension is the key's (2026-09-10). Copied into the cache with
#            clonefile where the volume allows and never touched otherwise;
#            fingerprint = size|mtime, so a replaced file installs once. The
#            default when an entry has a 'path' and no 'url'. A .dmg whose
#            apps are all installed is additionally version-gated
#            (dmg_version_gate, 2026-09-26): it installs only when the app
#            inside is strictly newer than the installed one.
# A downloaded .dmg (every resolver above but adobe) goes through the same
# gate since 2026-12-03, so an app the gate can READ as at or past the release
# upstream serves is not replaced by it. Where the versions are in doubt (no
# build number on either side, short version and build disagreeing) the
# download installs, as it did before; pkg and zip downloads keep the two
# equality tests (the fingerprint, the installed version in the URL).
# Optional per-entry 'zip_app': repack a .zip so the bundle inside is named
# <zip_app>.app — applied on EVERY path, manual included.
# Optional per-entry 'produces': the /Applications-relative bundles the entry
# owns (install-apps.sh records them and reconciles on them). Here they are
# the "is it already there?" test for the two cases with no bytes to compare:
# the mas resolver, and present_is_current below.
# Optional per-entry 'present_is_current' (2026-09-08): true means "this app
# updates ITSELF, so the flake only ensures it exists" (Google Chrome). Every
# 'produces' bundle present is then the whole check, whatever upstream now
# serves -- a switch never re-downloads a browser that is already newer than
# the vendor's "latest" installer. Needed for a pkg whose app runs ahead of
# its link; for a dmg it is a choice (the gate would refuse the downgrade,
# at the price of one download per upstream change).
#
# Custom sources: app-sources.custom.json beside the manifest, merged in
# below (scripts/lib/installers.sh, merge_manifest_layers): new entries, or
# a curated key with just a 'url' to fetch that app from somewhere else.
#
# Modes: default is auto (manual entries are skipped when there is no TTY —
# the weekly installer-refresh agent runs exactly that; --no-manual skips them
# even on a terminal, which is what activation passes). --manual forces the
# browser flow for the selected entries (useful when a vendor URL breaks).
#
# Host scoping: the fetch is scoped to this host, like the install
# (2026-09-07). --host overrides; default is
# SC_HOST from paths.env, then the HostName -- same resolution as install-apps.sh.
#
# Usage:
#   fetch-installers.sh [--auto|--manual|--no-manual] [--dry-run] [--only <dest>] [--log]
#                       [--host <name>] <manifest.json> <cache-root>

set -uo pipefail

MODE="auto"
NO_MANUAL=0
DRY_RUN=0
ONLY=""
DO_LOG=0
HOST=""
ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --auto)      MODE="auto"; shift ;;
    --manual)    MODE="manual"; shift ;;
    --no-manual) NO_MANUAL=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --only)    [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "fetch-installers: --only needs a value" >&2; exit 2; }; ONLY="${2:-}"; shift 2 ;;
    --host)    [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "fetch-installers: --host needs a value" >&2; exit 2; }; HOST="${2:-}"; shift 2 ;;
    --log)     DO_LOG=1; shift ;;
    # Print the leading comment block, however long it grows (a hardcoded
    # sed range silently truncates after a header edit).
    --help|-h) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    --*)       echo "Unknown flag: $1" >&2; exit 2 ;;
    *)         ARGS+=("$1"); shift ;;
  esac
done

if [ "${#ARGS[@]}" -ne 2 ]; then
  echo "Usage: fetch-installers.sh [--auto|--manual|--no-manual] [--dry-run] [--only <dest>] [--log] [--host <name>] <manifest.json> <cache-root>" >&2
  exit 2
fi
MANIFEST="${ARGS[0]}"
ROOT="${ARGS[1]}"

# Resolve scripts/lib/*.sh — same probe order as scripts/lib/secrets.sh.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/log.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/installers.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/fs.sh"
# shellcheck disable=SC1091
. "$_LIBDIR/proc.sh"
unset _LIBDIR

# launchd runs with a sparse PATH; seed the Nix profile locations.
sc_seed_path

for bin in jq curl shasum; do
  command -v "$bin" >/dev/null 2>&1 || { echo "ERROR: '$bin' not found on PATH" >&2; exit 1; }
done
[ -f "$MANIFEST" ] || { echo "ERROR: manifest not found: $MANIFEST" >&2; exit 1; }

# One merged manifest for every jq read below (merge_manifest_layers,
# scripts/lib/installers.sh: a custom key overrides the curated entry's
# fields, a custom url is fetched direct).
MERGED_MANIFEST=""
merge_manifest_layers || exit 1
[ -z "$MERGED_MANIFEST" ] || trap 'rm -f "$MERGED_MANIFEST"' EXIT

# --log: own the rotated log (agents send stdout to /dev/null — see the
# logging convention in hosts/common/home/services.nix).
if [ "$DO_LOG" -eq 1 ]; then
  LOG="$HOME/.cache/system-config/installer-refresh.log"
  log_init "$LOG"
  exec >>"$LOG" 2>&1
  echo "── fetch-installers $(date '+%Y-%m-%d %H:%M:%S') (mode=$MODE) ──"
fi

# Live progress for cloud downloads. Under --no-manual (every switch) entries
# run in background subshells whose output is held in a log and printed when
# the batch ends, so a stalled download was silent for up to its whole timeout
# after "Fetching app installers..." -- the 2026-08-25 symptom. cloud_fetch_bytes
# writes its heartbeat to the fd named here instead, which is the real stderr,
# opened once before any job forks.
exec 3>&2
export CLOUD_FETCH_PROGRESS_FD=3

STAMPS="$ROOT/.stamps"
mkdir -p "$STAMPS" 2>/dev/null || true

# paths.env on every run, not only when --host is absent: a file entry's
# 'path' may name $SC_* (expand_local_path), and activation passes --host.
sc_load_paths
# Which <host>/ entries apply (see "Host scoping" in the header).
[ -n "$HOST" ] || HOST="${SC_HOST:-$(scutil --get HostName 2>/dev/null || scutil --get LocalHostName 2>/dev/null || hostname -s)}"

HAVE_TTY=0
if [ -t 0 ]; then HAVE_TTY=1; fi

# curl_retry (scripts/lib/installers.sh): HTTPS-only, fails closed rather
# than silently fetching over http. 1800s below is generous for a ~2 GB
# Xcode xip; this keeps the retry notice's 4-space indent.
export CURL_RETRY_INDENT="    "

sha_of() { shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'; }

# sha256_ok <file> <expected>: a pinned sha256 (custom, self-hosted sources) is
# the only integrity check a vendor signature does not give; an empty
# expectation pins nothing. It hashes ONCE -- both call sites used to read the
# file a second time just to name the digest in the rejection, which on a
# multi-GB installer is a second full pass for a log line.
sha256_ok() {
  local got
  [ -n "$2" ] || return 0
  got=$(sha_of "$1")
  [ "$got" = "$2" ] && return 0
  echo "    ERROR: sha256 mismatch (expected $2, got $got) — rejected"
  return 1
}

# Size gate first: different builds almost always differ in size, and hashing
# costs two full sequential reads (multiple GB for an Xcode xip, plus a
# fault-in from iCloud if the target was evicted). Only size-equal files hash.
same_bytes() {
  local a="$1" b="$2"
  [ "$(/usr/bin/stat -f %z "$a" 2>/dev/null)" = "$(/usr/bin/stat -f %z "$b" 2>/dev/null)" ] || return 1
  [ "$(sha_of "$a")" = "$(sha_of "$b")" ]
}

stamp_path() { printf '%s/%s\n' "$STAMPS" "${1//\//__}"; }
# A stamp records the upstream fingerprint of the file beside it; install-apps
# reads it into the installed record and removes both. The metadata guard
# stays from the iCloud era (a dataless stamp read blocked the whole refresh
# on 2026-08-25): an unreadable stamp must still read as "no stamp".
stamp_read()  {
  local f; f=$(stamp_path "$1")
  has_local_bytes "$f" || return 0
  cat "$f" 2>/dev/null || true
}
stamp_write() { printf '%s\n' "$2" > "$(stamp_path "$1")" 2>/dev/null || true; }

# Every "is the cached copy still there?" test below is has_local_bytes
# (scripts/lib/fs.sh), never `[ -f ]`: a bare -f test on an evicted file
# reports "up to date (upstream unchanged)" and the file stays dataless
# FOREVER.

# install-apps.sh's records (its header documents the format it writes).
# "Installed and current" = same fingerprint AND every named app present, so
# an app removed by hand is fetched and installed again, and an upstream
# change is fetched exactly once.
export INSTALLED_DIR="$HOME/.local/state/nix-app-installer/installed"
# Root's records (install-apps.sh, "WHOSE STATE"; rec_read_path takes the
# newer of the two). Only for the account's own home: a run with a scratch
# HOME (every test) must not read this Mac's real records.
ROOT_INSTALLED_DIR=""
if [ -n "${INSTALL_APPS_ROOT_STATE:-}" ]; then
  ROOT_INSTALLED_DIR="$INSTALL_APPS_ROOT_STATE/installed"
elif [ "$HOME" = "$(/usr/bin/dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | awk '{print $2}')" ]; then
  ROOT_INSTALLED_DIR=/var/db/nix-app-installer/installed
fi
export ROOT_INSTALLED_DIR
# APPS_ROOT is a parameter with the production default purely so the two
# up-to-date decisions below can be exercised against a planted bundle: their
# whole job is to compare what is INSTALLED with what upstream names, and a
# test cannot write into the real /Applications. Nothing sets it in
# production. Same shape, and the same reason, as install-apps.sh's.
APPS_ROOT="${APPS_ROOT:-/Applications}"
# rec_path (scripts/lib/installers.sh) — shared with install-apps.sh, which
# writes the records this reads.
installed_current() {   # installed_current <dest> <fingerprint>
  local f app; f=$(rec_read_path "$1")
  [ -f "$f" ] || return 1
  [ "$(sed -n 's/^fingerprint=//p' "$f" | head -1)" = "$2" ] || return 1
  while IFS= read -r app; do
    case "$app" in app=*) [ -d "$APPS_ROOT/${app#app=}" ] || return 1 ;; esac
  done < "$f"
  return 0
}

# A self-updating app (Microsoft AutoUpdate) can be ahead of its record, so
# this check is an exact match of CFBundleVersion (or short
# version) against the resolved URL, on purpose (a numeric compare of a
# version PARSED from a URL across vendors' shapes is where it would start
# lying; the ordered compare reads the downloaded bundle instead, see
# dmg_version_gate).
#
# The match is of a WHOLE dotted number (2026-12-03). A bare substring read
# an installed "10.1" as current against a link naming 10.1.5, and "6.113"
# against 16.113: found when Progressive Downloader (short version 10.1,
# link .../update/10.1/PSD_10_1.dmg) was about to become a managed entry.
# A wrong "no" here costs one download; a wrong "yes" pins the app for ever.
ver_in_text() {   # ver_in_text <version> <text>: not a part of a longer number
  local v="$1" head="" rest="$2" pre post
  [ -n "$v" ] || return 1   # an empty version matches everywhere and never advances
  while [[ "$rest" == *"$v"* ]]; do
    pre="$head${rest%%"$v"*}"; post="${rest#*"$v"}"
    [[ "$pre" =~ [0-9]\.?$ ]] || [[ "$post" =~ ^\.?[0-9] ]] || return 0
    # One character on, not past the match: occurrences can overlap.
    head="$pre${v:0:1}"; rest="${v:1}$post"
  done
  return 1
}
installed_build_in_url() {   # installed_build_in_url <dest> <resolved-url>
  local f app plist v; f=$(rec_read_path "$1")
  [ -f "$f" ] || return 1
  grep -q '^app=' "$f" || return 1
  while IFS= read -r app; do
    case "$app" in
      app=*)
        plist="$APPS_ROOT/${app#app=}/Contents/Info.plist"
        [ -f "$plist" ] || return 1
        for key in CFBundleVersion CFBundleShortVersionString; do
          v=$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null || true)
          [ -n "$v" ] && [ "${v//./}" != "$v" ] && ver_in_text "$v" "$2" && continue 2
        done
        return 1 ;;
    esac
  done < "$f"
  return 0
}

# xcodes keeps the Apple session in the login keychain under this service
# (NOT "xcodes" -- see xcode-signin.sh). Its absence is why an unattended
# Xcode download fails; the marker below tells xcode-signin and pending-setup
# so, network-free.
XCODES_KEYCHAIN_SERVICE="com.robotsandpencils.xcodes"
XCODE_SESSION_MARKER="$HOME/.cache/system-config/xcode-session.missing"
apple_session_stored() { security find-generic-password -s "$XCODES_KEYCHAIN_SERVICE" >/dev/null 2>&1; }
# A STORED Apple ID whose session Apple has expired is a different dead end.
# xcodes signs in again with the stored password, Apple sends a two-factor
# code to the owner's devices, and an unattended run answers from /dev/null
# with nothing: "The code that was entered is incorrect" twice, then the
# download fails (measured 2026-11-04, nix-switch on the work Mac). The
# password is still in the keychain, so apple_session_stored says yes and
# xcode-signin used to stay silent, which left nobody asking for the code.
# This marker records that a person has to sign in. It also stops the next
# unattended run from trying again, because every try sends the owner's
# devices another code that nothing can type.
XCODE_2FA_MARKER="$HOME/.cache/system-config/xcode-session.2fa"
# xcodes 2.0.3 prints "Two-factor authentication is enabled for this
# account." and "Enter the 6 digit code from one of your trusted devices";
# its SMS path asks for a "security code".
xcodes_log_wants_code() { grep -Eqi 'two-factor|digit code|security code|verification code' "$1" 2>/dev/null; }
# No download is wanted, so no sign-in can happen: xcodes authenticates only
# during a download, and a marker left here would ask for a sign-in that
# xcode-signin could never complete. A dry run changes nothing.
xcode_2fa_moot() { [ "$DRY_RUN" -eq 1 ] || rm -f "$XCODE_2FA_MARKER" 2>/dev/null; }
# The marker holds unattended runs back for a week, then lets one through:
# the session may have been renewed another way (xcodes by hand, or an
# xcode-signin whose code was accepted but whose 2 GB download then failed),
# and a marker that never expires would keep saying "Apple wants a code" for
# ever. The worst case is one unanswerable code a week; the attempt rewrites
# the marker if Apple asks again.
XCODE_2FA_RETRY=604800
xcode_2fa_blocks() {
  [ "${XCODES_INTERACTIVE:-0}" != 1 ] && [ -f "$XCODE_2FA_MARKER" ] \
    && [ "$(stamp_age "$XCODE_2FA_MARKER")" -lt "$XCODE_2FA_RETRY" ]
}

# Upstream fingerprint without downloading: URL + Last-Modified +
# Content-Length + ETag. Fails (forcing the download path) when the server
# sends none of them — a constant fingerprint would read as "always up to date".
#
# TWO lines out (2026-09-12): the fingerprint, then the URL the redirect chain
# ended at. The second one is why -- `installed_build_in_url` is a substring
# test against the URL, and the four Microsoft entries resolve to
# `go.microsoft.com/fwlink/?linkid=...`, which carries no build number, so the
# guard their _note and installers.md describe could never match: a dry run
# said "would download" for Word, Excel and PowerPoint while CFBundleVersion
# 16.112.26090911 was exactly the build the redirect names
# (.../Microsoft_Word_16.112.26090911_Installer.pkg), about 3.6 GB downloaded
# and discarded per Microsoft release. This request already follows the chain
# (-L), so -w costs nothing extra; the fingerprint's first field stays the
# REQUESTED url, since a record written before this change must keep matching.
head_fingerprint() {
  local url="$1" hdrs lm len et eff
  hdrs=$(curl -fsSIL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 30 \
           -w '\nx-sc-url-effective: %{url_effective}\n' "$url" 2>/dev/null) || return 1
  # One pass over the block rather than a tr plus four grep|tail|cut pipelines
  # (2026-09-20: 20.5 ms -> 5.3 ms per entry, and this runs once per manifest
  # entry). A later assignment wins, which is the `tail -1` the redirect chain
  # needs -- curl's own -w line is written after the last response, so the
  # effective URL is ours.
  #
  # `IFS= read`, not a bare one: RFC 9110 allows any amount of whitespace after
  # a header's colon and `cut -d' ' -f2-` kept all of it past the first space,
  # so a server sending "Last-Modified:  <date>" would otherwise get a
  # fingerprint one space shorter than the stamp already on disk -- a spurious
  # re-download of that entry, once, on the next switch.
  { IFS= read -r lm; IFS= read -r len; IFS= read -r et; IFS= read -r eff; } < <(printf '%s\n' "$hdrs" | awk '
    { gsub(/\r/, ""); l = tolower($0) }
    l ~ /^last-modified:/      { lm  = substr($0, index($0, " ") + 1) }
    l ~ /^content-length:/     { len = $2 }
    l ~ /^etag:/               { et  = $2 }
    l ~ /^x-sc-url-effective:/ { eff = $2 }
    END { print lm; print len; print et; print eff }')
  case "$eff" in https://*) ;; *) eff="" ;; esac   # https only, like every fetch here
  [ -n "$lm$len$et" ] || return 1
  printf '%s|%s|%s|%s\n%s\n' "$url" "$lm" "$len" "$et" "$eff"
}

# entry_field <dest> <jq expr>: one field of a manifest entry, raw; empty when
# the entry or the field is absent. Mirrors install-apps.sh's manifest_field.
# The manifest loop below carries the scalar fields every entry needs on one
# 0x1f-joined line; a LIST ('produces') and the fields only one resolver each
# reads ('present_is_current', 'mas_id') are looked up per entry instead of
# widening that line for all of them (2026-09-08).
entry_field() {
  jq -r --arg d "$1" "(.apps[\$d] | $2) // empty" "$MANIFEST" 2>/dev/null
}

# produces_all_present <dest>: every bundle the entry declares it produces is
# in /Applications. False when it declares none -- "owns nothing" must never
# read as "already installed".
produces_all_present() {
  local p n=0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    n=$((n + 1))
    [ -d "$APPS_ROOT/$p" ] || return 1
  done < <(entry_field "$1" '.produces[]?')
  [ "$n" -gt 0 ]
}

# ── Resolvers ─────────────────────────────────────────────────────────────────

# The unauthenticated API allows 60 requests an hour per IP, and one switch
# resolves every github entry (2026-10-25: curl 403 three times, "could not
# resolve a download URL (github)"). A token lifts that to 5,000, taken from
# the environment (GH_TOKEN before GITHUB_TOKEN, as gh orders them) or, failing
# that, from `gh` for github.com only when it is signed in. It goes in through a
# 0600 header file (`-H @file`), never argv, and only to api.github.com. The
# file lives in JOBS_DIR, the run's own 0700 temp dir that cleanup_fetch removes
# on exit, Ctrl-C and kill: a job killed mid-fetch runs no trap of its own (bash
# resets traps in a subshell), so a mktemp of its own would be left behind
# (review round 1). xtrace is switched off around the token so `bash -x` never
# prints it. A 401 means the token is bad (revoked, or exported in a stale
# shell): the unauthenticated call would have worked, so retry once without it.
#
# Output: the asset's download URL, then on a second line the hex sha256 GitHub
# publishes as the asset's `digest` (2026-10-26), when there is one. A release
# entry that follows `latest` cannot carry a manifest sha256, so this digest is
# what the download is checked against instead: Photos Backup gave up a pinned
# v0.3.0 hash for it. Assets uploaded before GitHub computed digests have none,
# and their entries download unchecked, as every github entry did before.
resolve_github() {
  local xt=0 rc
  case $- in *x*) xt=1 ;; esac
  set +x
  _resolve_github "$@"; rc=$?
  [ "$xt" -eq 0 ] || set -x
  return "$rc"
}
_resolve_github() {
  local repo="$1" asset_re="$2" tok="${GH_TOKEN:-${GITHUB_TOKEN:-}}" hdr="" errf="" out rc
  local url="https://api.github.com/repos/$repo/releases/latest"
  if [ -z "$tok" ] && command -v gh >/dev/null 2>&1; then
    tok=$(gh auth token --hostname github.com 2>/dev/null) || tok=""
  fi
  if [ -n "$tok" ]; then
    hdr=$(mktemp "${JOBS_DIR:-${TMPDIR:-/tmp}}/.gh-auth.XXXXXX") || hdr=""
    [ -z "$hdr" ] || printf 'Authorization: Bearer %s\n' "$tok" >"$hdr" || { rm -f "$hdr"; hdr=""; }
  fi
  unset tok
  if [ -n "$hdr" ]; then
    errf="$hdr.err"
    out=$(curl_retry 1800 "$url" -H "@$hdr" 2>"$errf"); rc=$?
    [ ! -s "$errf" ] || cat "$errf" >&2
    if [ "$rc" -ne 0 ] && grep -q 'error: 401' "$errf"; then
      echo "  github token rejected (401); retrying without it" >&2
      out=$(curl_retry 1800 "$url"); rc=$?
    fi
    rm -f "$hdr" "$errf"
  else
    out=$(curl_retry 1800 "$url"); rc=$?
  fi
  [ "$rc" -eq 0 ] || return 1
  printf '%s' "$out" \
    | jq -r --arg re "$asset_re" \
        'first(.assets[]? | select(.name | test($re)))
         | .browser_download_url,
           ((.digest // "") | select(test("^sha256:[0-9a-f]{64}$")) | ltrimstr("sha256:"))'
}

# Sparkle appcast: newest enclosure matching the dest's kind. The char class
# excludes quotes/spaces/angle-brackets so a malformed template (one
# vendor shipped one) can't smear into a "URL". Optional 'asset' regex narrows first:
# TeamViewer's feed lists both TeamViewer.pkg and TeamViewerHost.pkg for the
# same version, and version sort alone picks the Host edition (2026-09-07).
resolve_appcast() {
  local appcast="$1" kind="$2" asset_re="${3:-}"
  curl_retry 1800 "$appcast" \
    | grep -oE "https://[^\"' <>]+\.${kind}" \
    | { if [ -n "$asset_re" ]; then grep -E "$asset_re"; else cat; fi; } \
    | sort -uV | tail -1
}

# Scrape a page for the newest download link matching a regex — for vendors
# with neither an appcast nor a stable "latest" URL. Written for KDE Connect's
# CI directory (KDE Connect itself left the manifest 2026-09-06, resolver kept for the next
# vendor shaped like that). Takes the FIRST match, so the regex must be tight
# enough to pick the right channel on its own; relative hrefs are resolved
# against the page URL, since directory listings emit bare filenames.
resolve_scrape() {
  local page="$1" re="$2" hit
  hit=$(curl_retry 1800 "$page" | grep -oE "$re" | head -1)
  [ -n "$hit" ] || return 1
  case "$hit" in
    http*) printf '%s\n' "$hit" ;;
    /*)    printf '%s%s\n' "$(printf '%s' "$page" | sed -E 's#^(https?://[^/]+).*#\1#')" "$hit" ;;
    *)     printf '%s%s\n' "${page%/}/" "$hit" ;;
  esac
}

# The Xcode a channel resolves to, from xcodereleases.com (unauthenticated,
# newest-first by DATE). Prints a version stamp like "27.0 beta 5 (27A5237l)".
#   latest      the highest version number, beta or stable; for one number a
#               release beats an rc and an rc a beta. By number, not by date:
#               an older line's point release is often published after a newer
#               beta, and would win as the feed's first entry.
#   prerelease  the feed's first entry, whatever it is
#   release     the feed's first final release
# newest-prerelease is xcodes_fetch's own: the newest beta or rc by date.
xcode_latest() {
  local channel="$1" filter
  case "$channel" in
    release) filter='first(.[] | select(.name == "Xcode" and .version.release.release == true))' ;;
    newest-prerelease)
      filter='first(.[] | select(.name == "Xcode" and (.version.release | .beta or .rc)))' ;;
    # 27 and 27.0 are one number, so trailing zeros go; old entries also carry
    # gm, gmSeed and dp, which rank below a beta. reverse: max_by keeps the last
    # of equals, and two builds of one version go to the feed's first.
    latest) filter='[.[] | select(.name == "Xcode")] | reverse | max_by([
          (.version.number | split(".") | map(tonumber? // 0)
            | until(length == 0 or .[-1] != 0; .[:-1])),
          (.version.release | if .release then 3 elif .rc then 2 elif .beta then 1 else 0 end),
          (.version.release | .rc // .beta // 0)])' ;;
    *) filter='first(.[] | select(.name == "Xcode"))' ;;
  esac
  # XCODE_RELEASES_FILE: a local copy of the feed for the offline test
  # (test/xcode-2fa); nothing sets it in production.
  if [ -n "${XCODE_RELEASES_FILE:-}" ]; then cat "$XCODE_RELEASES_FILE"
  else curl_retry 1800 "https://xcodereleases.com/data.json"; fi | jq -r "$filter"' |
    .version.number
    + (if .version.release.beta then " beta \(.version.release.beta)"
       elif .version.release.rc then " rc \(.version.release.rc)"
       else "" end)
    + " (" + .version.build + ")"' 2>/dev/null
}

# Adobe Creative Cloud desktop app: no stable "latest" URL for the standalone
# build, so the version comes from the feature feed the app itself polls
# (ccdConfig.xml, entry ccd.fw.update.greenline.latest) and the CDN path is
# composed from it, the way Homebrew's cask tracks it.
adobe_arch() { [ "$(/usr/bin/uname -m)" = arm64 ] && echo macarm64 || echo osx10; }
adobe_latest() {
  # The feed is one long line; split on '<' so the entry and its <data> land
  # on their own lines, then take the version out of the JSON.
  curl_retry 1800 "https://ffc-static-cdn.oobesaas.adobe.com/features/v3/$(adobe_arch)/ccdConfig.xml" \
    | tr '<' '\n' \
    | awk '/^feature-entry id="ccd\.fw\.update\.greenline\.latest"/ { hit = 1 }
           hit && /^data>/ { sub(/^data>/, ""); print; exit }' \
    | grep -oE '"version" *: *"[0-9.]+"' | grep -oE '[0-9][0-9.]*' | head -1
}
resolve_adobe() {   # resolve_adobe <version>: 6.10.0.252.3 -> the standalone dmg URL
  local v="$1" mmp bb
  mmp=$(printf '%s' "$v" | cut -d. -f1-3)
  bb=$(printf '%s' "$v" | cut -d. -f4-)
  [ -n "$mmp" ] && [ -n "$bb" ] && [ "$bb" != "$v" ] || return 1
  printf 'https://ccmdls.adobe.com/AdobeProducts/StandaloneBuilds/ACCC/ESD/%s/%s/%s/ACCCx%s.dmg\n' \
    "$mmp" "$bb" "$(adobe_arch)" "${v//./_}"
}
# The installed desktop app is the evidence, record or not (the Xcode.app
# build check, same idea): it updates ITSELF and runs ahead of the standalone
# feed (2026-09-07: 6.10.0.253 installed, 6.10.0.252.3 in the feed), so
# "current" is installed >= feed via sort -V -- safe here because both sides
# are Adobe's own dotted integers for one app (installed_build_in_url refuses
# this compare across vendors). Reads the real bundle under Utilities:
# /Applications/Adobe Creative Cloud is a folder of symlinks beside it.
ADOBE_CC_APP="/Applications/Utilities/Adobe Creative Cloud/ACC/Creative Cloud.app"
adobe_installed_version() {
  /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ADOBE_CC_APP/Contents/Info.plist" 2>/dev/null
}
adobe_installed_current() {   # adobe_installed_current <feed-version>
  local inst newest
  inst=$(adobe_installed_version) || return 1
  [ -n "$inst" ] || return 1
  newest=$(printf '%s\n%s\n' "$1" "$inst" | sort -V | tail -1)
  [ "$newest" = "$inst" ]
}

# ── Verification / normalization ─────────────────────────────────────────────

verify_download() {
  local file="$1" kind="$2" size min=1000000
  [ "$kind" = "xip" ] && min=1000000000   # an Xcode xip is never under 1 GB
  size=$(/usr/bin/stat -f %z "$file" 2>/dev/null || echo 0)
  if [ "$size" -lt "$min" ]; then
    echo "    rejected: implausibly small ($size bytes — likely an error page)"
    return 1
  fi
  case "$kind" in
    dmg|iso) hdiutil imageinfo "$file" >/dev/null 2>&1 || { echo "    rejected: not a valid disk image"; return 1; } ;;
    pkg)     /usr/bin/xar -tf "$file"  >/dev/null 2>&1 || { echo "    rejected: not a valid xar/pkg archive"; return 1; } ;;
    zip)     /usr/bin/unzip -l "$file" >/dev/null 2>&1 || { echo "    rejected: not a valid zip archive"; return 1; } ;;
    # An Apple Encrypted Archive (see archive_is_aea) is not a xar, so
    # pkgutil cannot check it; install-apps checks the bundle it expands to
    # against Xcode's own signing requirement before installing it.
    xip)     if archive_is_aea "$file"; then echo "    NOTE: Xcode arrived as an Apple Encrypted Archive (.aea); the bundle's signature is checked after it is expanded"
             else /usr/sbin/pkgutil --check-signature "$file" >/dev/null 2>&1 || { echo "    rejected: xip signature check failed"; return 1; }; fi ;;
  esac
  return 0
}

# Repack a zip in place so its bundle is named <app>.app, for a vendor whose zip
# names it otherwise (TablePro's per-arch zips did: TablePro-arm64.app, which
# install-apps would treat as a different app; no entry needs it since TablePro
# moved to its dmg, 2026-10-25, but the manifest key stays documented).
repack_zip_app() {
  local file="$1" app="$2" dir bundle out
  dir=$(mktemp -d) || return 1
  if ! /usr/bin/ditto -xk "$file" "$dir"; then rm -rf "$dir"; return 1; fi
  bundle=$(find "$dir" -maxdepth 2 -name '*.app' -print 2>/dev/null | head -1)
  [ -n "$bundle" ] || { rm -rf "$dir"; return 1; }
  if [ "$(basename "$bundle")" != "$app.app" ]; then
    mv "$bundle" "$(dirname "$bundle")/$app.app" || { rm -rf "$dir"; return 1; }
    bundle="$(dirname "$bundle")/$app.app"
  fi
  out="$file.repack"
  # --norsrc (2026-09-08): without it ditto stores each item's xattrs IN the
  # archive as an AppleDouble "._<name>" member, and /usr/bin/unzip on the
  # other side writes those back as REAL files inside the bundle -- which
  # breaks its code seal ("a sealed resource is missing or invalid") and
  # Gatekeeper then calls the app damaged. That was TablePro. Nothing is lost:
  # the xattrs on a freshly extracted bundle are quarantine/provenance noise,
  # and a code signature lives inside the bundle, never in an xattr.
  # (install-apps.sh extracts with `ditto -xk` now for the same reason.)
  if /usr/bin/ditto -c -k --norsrc --keepParent "$bundle" "$out"; then
    mv "$out" "$file"; rm -rf "$dir"; return 0
  fi
  rm -f "$out"; rm -rf "$dir"; return 1
}

# ── The ONE post-acquisition pipeline ─────────────────────────────────────────
# Every path (URL download, xcodes, manual pick) feeds its candidate file
# here -- see the file header. mode "move" consumes the source (already a
# temp of ours); "copy" leaves it alone (a file in ~/Downloads is the user's).
# Returns: 0 updated, 1 failed, 2 unchanged.
finalize_installer() {
  local src="$1" target="$2" kind="$3" zip_app="$4" mode="$5" tmp attempt
  mkdir -p "$(dirname "$target")"
  tmp=$(mktemp "$(dirname "$target")/.fetch-XXXXXX") || { echo "    ERROR: mktemp failed"; return 1; }
  if [ "$mode" = "move" ]; then
    mv "$src" "$tmp" || { rm -f "$tmp"; echo "    ERROR: could not stage $src"; return 1; }
  else
    cp "$src" "$tmp" || { rm -f "$tmp"; echo "    ERROR: could not stage $src"; return 1; }
  fi
  verify_download "$tmp" "$kind" || { rm -f "$tmp"; return 1; }
  if [ -n "$zip_app" ] && [ "$kind" = "zip" ]; then
    if ! repack_zip_app "$tmp" "$zip_app"; then
      echo "    ERROR: could not repack zip around $zip_app.app"; rm -f "$tmp"; return 1
    fi
  fi
  if [ -f "$target" ] && same_bytes "$target" "$tmp"; then
    echo "    unchanged"; rm -f "$tmp"; return 2
  fi
  # The rename can transiently fail with EPERM when fileproviderd holds the
  # target mid-sync/eviction (the 2026-08-29 agent run lost all nine entries
  # to exactly that; retry briefly rather than discard a verified download).
  # A target evicted to a dataless stub can refuse rename-onto outright;
  # unlinking it first loses nothing (it holds no local bytes) and confines
  # the non-atomic window to the already-degraded case.
  attempt=0
  while [ "$attempt" -lt 3 ]; do
    if mv "$tmp" "$target"; then
      [ "$attempt" -eq 0 ] && echo "    updated -> $target" \
        || echo "    updated -> $target (after retry)"
      return 0
    fi
    if [ -f "$target" ] && ! has_local_bytes "$target"; then
      rm -f "$target" 2>/dev/null
      if mv "$tmp" "$target"; then
        echo "    updated -> $target (replaced an evicted stub)"; return 0
      fi
    fi
    attempt=$((attempt + 1))
    [ "$attempt" -lt 3 ] && sleep 5
  done
  echo "    ERROR: could not write $target"; rm -f "$tmp"; return 1
}

# ── Per-resolver fetch flows (each returns finalize/bump codes) ──────────────

# Manual (browser-assisted). Extra return code 3 = user skipped.
manual_fetch() {
  local dest="$1" url="$2" target="$3" kind="$4" zip_app="$5"
  local name pattern target_mtime file ans
  name=$(basename "$dest"); name="${name%.*}"
  pattern="${name//[-_]/.*}"

  if [ -f "$target" ]; then
    ans=""
    printf '    have it already — check for a newer build? [y/N]: '
    read -r ans </dev/tty || ans=""
    [[ "$ans" =~ ^[Yy]$ ]] || { echo "    kept existing"; return 2; }
  fi
  target_mtime=0
  [ -f "$target" ] && target_mtime=$(/usr/bin/stat -f %m "$target" 2>/dev/null || echo 0)

  file=$(detect_download "$pattern" "$target_mtime")
  if [ -n "$file" ]; then
    echo "    found in Downloads: $file"
  else
    echo "    opening $url"
    open "$url"
    ans=""
    printf '    download it, then Enter to auto-detect (or drag the file here, or "s" to skip): '
    read -r ans </dev/tty || ans=""
    case "$ans" in
      s|S|skip) echo "    skipped"; return 3 ;;
      "")       file=$(detect_download "$pattern" "$target_mtime") ;;
      *)        ans="${ans//\'/}"; ans="${ans//\\/}"
                ans="${ans#"${ans%%[![:space:]]*}"}"; file="${ans%"${ans##*[![:space:]]}"}" ;;
    esac
  fi

  if [ -z "$file" ] || [ ! -f "$file" ]; then
    echo "    ERROR: no installer found (${file:-none})"; return 1
  fi
  finalize_installer "$file" "$target" "$kind" "$zip_app" copy
}

# Newest file in ~/Downloads whose name fuzzily matches the installer basename,
# and is NEWER than the copy already in the tree (without the mtime floor this
# kept re-finding its own earlier copy and became a permanent no-op).
detect_download() (
  shopt -s nullglob nocasematch
  pattern="$1" min_mtime="${2:-0}" newest="" newest_mtime=0
  for f in "$HOME/Downloads"/*.dmg "$HOME/Downloads"/*.iso \
           "$HOME/Downloads"/*.pkg "$HOME/Downloads"/*.xip "$HOME/Downloads"/*.zip; do
    [ -f "$f" ] || continue
    [[ "$(basename "$f")" =~ $pattern ]] || continue
    mtime=$(/usr/bin/stat -f %m "$f" 2>/dev/null) || continue
    # Freshness = the NEWER of modify and birth time: Chromium-family browsers
    # (Dia, Chrome) stamp mtime with the server's Last-Modified (often the
    # vendor's build date), which made fresh downloads read as stale. Birth
    # time cannot predate the download (0 where the filesystem lacks it).
    birth=$(/usr/bin/stat -f %B "$f" 2>/dev/null) || birth=0
    [ "$birth" -gt "$mtime" ] && mtime=$birth
    [ "$mtime" -gt "$min_mtime" ] || continue
    if [ "$mtime" -gt "$newest_mtime" ]; then
      newest_mtime="$mtime"; newest="$f"
    fi
  done
  printf '%s\n' "$newest"
)

# Xcode through Apple's sign-in gate. Version-gated by the unauthenticated
# xcodereleases feed, so an up-to-date tree costs one small JSON fetch.
xcodes_fetch() {
  local dest="$1" target="$2" channel="${3:-prerelease}" kind="$4"
  local latest dlarg tmpdir xip rc dl_rc
  latest=$(xcode_latest "$channel")
  if [ -z "$latest" ]; then
    echo "    ERROR: could not resolve the latest Xcode from xcodereleases.com"; return 1
  fi
  echo "    latest: Xcode $latest"
  # The installed Xcode.app itself is the best "already have it" evidence:
  # its ProductBuildVersion is the build in the parentheses of $latest. No
  # download, no record needed -- a Mac whose Xcode is current never fetches.
  local build inst_build
  build=$(printf '%s' "$latest" | sed -n 's/.*(\([^)]*\)).*/\1/p')
  inst_build=$(/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$APPS_ROOT/Xcode.app/Contents/version.plist" 2>/dev/null || true)
  if [ -n "$build" ] && [ "$inst_build" = "$build" ]; then
    echo "    installed and current (Xcode.app build $inst_build)"; xcode_2fa_moot; return 2
  fi
  if installed_current "$dest" "xcode|$latest"; then
    echo "    installed and current"; xcode_2fa_moot; return 2
  fi
  if has_local_bytes "$target" && [ "$(stamp_read "$dest")" = "xcode|$latest" ]; then
    echo "    downloaded, awaiting install (nix-switch or install-apps)"; xcode_2fa_moot; return 2
  fi
  if xcode_2fa_blocks; then
    if [ "$DRY_RUN" -eq 1 ]; then echo "    [dry-run] would skip: Apple wants a two-factor code (xcode-signin)"; return 3; fi
    # Skipped, not failed (2026-12-11): the failure was the run that wrote the
    # marker. Until the owner signs in this is one known cause, and counting
    # it failed again made every switch print an ERROR, "fetch-installers
    # failed" and a second pending item for it (four reports, one cause,
    # measured on two switches that day). xcode-signin --check still exits 1,
    # so pending names it once, and the switch's next step asks for it.
    echo "    NOTE: Xcode is waiting on your Apple sign-in: Apple wants a two-factor code only you can type (xcode-signin)"
    echo "    not trying until then: every attempt sends your devices a code nothing here can enter"
    XCODE_HINT=1; return 3
  fi
  if [ "$DRY_RUN" -eq 1 ]; then echo "    [dry-run] would download via xcodes"; return 3; fi
  # XCODES_BIN: an explicit binary from the caller (xcode-signin.sh captures
  # the one on its PATH before sc_seed_path prepends the system profile), so
  # a newer xcodes handed in through `nix shell` is the one that runs. Without
  # one, tools-update's copy of the latest release comes before the Nix one,
  # which only exists for a fresh Mac's first switch (2026-10-26).
  if [ -z "${XCODES_BIN:-}" ] && [ -x "$HOME/.local/bin/xcodes" ]; then XCODES_BIN="$HOME/.local/bin/xcodes"; fi
  if ! command -v "${XCODES_BIN:-xcodes}" >/dev/null 2>&1; then
    echo "    ERROR: xcodes not on PATH (nix-switch installs it)"; XCODE_HINT=1; return 1
  fi
  if [ "${XCODES_INTERACTIVE:-0}" != 1 ] && [ -f "$XCODE_2FA_MARKER" ]; then
    echo "    the two-factor marker is over a week old; trying once in case the session was renewed another way"
  fi
  if [ "${XCODES_INTERACTIVE:-0}" != 1 ] && ! apple_session_stored; then
    echo "    ERROR: no Apple ID session in the keychain — unattended runs cannot pass Apple's gate (xcode-signin)"
    mkdir -p "$(dirname "$XCODE_SESSION_MARKER")" 2>/dev/null; : > "$XCODE_SESSION_MARKER"
    XCODE_HINT=1; return 1
  fi
  # Ask xcodes for what was resolved above, not for what the channel is called.
  # --latest is its highest final release. --latest-prerelease is its newest
  # beta or rc by release DATE, not by number (XcodesKit 1.1.0
  # latestPrerelease, read 2026-12-29), so where that is another build the
  # version is named, in the spelling xcodes parses.
  dlarg="--latest"
  case "$latest" in
    *" beta "*|*" rc "*)
      dlarg="--latest-prerelease"
      if [ "$latest" != "$(xcode_latest newest-prerelease)" ]; then
        dlarg=$(printf '%s' "$latest" | sed 's/ (.*//; s/ beta / Beta /; s/ rc / Release Candidate /; s/ 1$//')
      fi ;;
  esac
  # The cache's common/ subfolder does not exist on a fresh Mac until another
  # entry has been fetched into it (measured in the VM proof, 2026-09-20:
  # "mkdtemp failed on .../installers/common/.fetch-xcode-...: No such file or
  # directory", so xcode-signin failed before xcodes ever prompted). Every
  # other resolver creates its target's folder first; this one now does too.
  mkdir -p "$(dirname "$target")"
  tmpdir=$(mktemp -d "$(dirname "$target")/.fetch-xcode-XXXXXX") || return 1
  # stdin from /dev/null so a missing Apple ID session fails fast instead of
  # hanging on an invisible "Apple ID:" prompt (activation and the weekly
  # installer-refresh agent have no terminal). XCODES_INTERACTIVE=1 opts into
  # the opposite and is set ONLY by xcode-signin (which demands a real TTY);
  # it is deliberately NOT also gated on
  # [ -t 0 ] -- a second tty test here previously killed the one path meant
  # to reach the prompt ("Missing username or a password"). One gate, at the
  # entry point.
  if [ "${XCODES_INTERACTIVE:-0}" = 1 ]; then
    echo "    interactive sign-in enabled — xcodes will prompt if a session is needed"
    # Read the Apple ID from the CONTROLLING TERMINAL, not inherited stdin:
    # this function runs inside the manifest's `while read ... done < <(jq
    # ...)` loop, so stdin here is the jq process substitution -- already at
    # EOF -- and xcodes' readLine() died with "Apple ID: Missing username or
    # a password" no matter how interactive the session was. Redirecting the
    # outer script's stdin does NOT help; the loop overrides it for
    # everything inside. Diagnosed 2026-08-25 after three wrong guesses.
    if { exec 7<>/dev/tty; } 2>/dev/null; then
      exec 7>&-
      "${XCODES_BIN:-xcodes}" download "$dlarg" --directory "$tmpdir" </dev/tty; dl_rc=$?
    else
      "${XCODES_BIN:-xcodes}" download "$dlarg" --directory "$tmpdir"; dl_rc=$?
    fi
  else
    # Teed to a log beside the download so a failure can be told apart: Apple
    # asking for a two-factor code needs a person, a network failure does not.
    "${XCODES_BIN:-xcodes}" download "$dlarg" --directory "$tmpdir" </dev/null 2>&1 | tee "$tmpdir.log"; dl_rc=${PIPESTATUS[0]}
  fi
  if [ "$dl_rc" -ne 0 ]; then
    if xcodes_log_wants_code "$tmpdir.log"; then
      echo "    ERROR: Apple asked for a two-factor code (the stored Apple ID's session expired); an unattended run cannot type it"
      mkdir -p "$(dirname "$XCODE_2FA_MARKER")" 2>/dev/null; : > "$XCODE_2FA_MARKER"
    else
      echo "    ERROR: xcodes download failed (an expired Apple ID session, or the network)"
    fi
    if ! apple_session_stored; then mkdir -p "$(dirname "$XCODE_SESSION_MARKER")" 2>/dev/null; : > "$XCODE_SESSION_MARKER"; fi
    XCODE_HINT=1; rm -rf "$tmpdir" "$tmpdir.log"; return 1
  fi
  rm -f "$XCODE_SESSION_MARKER" "$XCODE_2FA_MARKER" "$tmpdir.log" 2>/dev/null
  xip=$(find "$tmpdir" \( -name '*.xip' -o -name '*.aea' \) -print 2>/dev/null | head -1)
  if [ -z "$xip" ]; then
    echo "    ERROR: xcodes produced no .xip or .aea in $tmpdir (found: $(ls "$tmpdir" 2>/dev/null | tr '\n' ' '))"; rm -rf "$tmpdir"; return 1
  fi
  finalize_installer "$xip" "$target" "$kind" "" move; rc=$?
  rm -rf "$tmpdir"
  # Stamp only on success (updated or byte-identical) — stamping a failure
  # would make the next run report "up to date" over a stale target.
  case "$rc" in 0|2) stamp_write "$dest" "xcode|$latest" ;; esac
  return "$rc"
}

# drop_staged <dest> <target>: the installed app is at or past what upstream
# serves, so an installer still staged for it can only be older or the same.
# A dry run reports and removes nothing.
drop_staged() {
  [ -e "$2" ] || return 0
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "    [dry-run] would discard the staged installer (not newer than the installed app)"; return 0
  fi
  rm -f "$2" "$(stamp_path "$1")"
  echo "    discarded the staged installer (not newer than the installed app)"
}

# direct / github / appcast: resolve a URL, skip if upstream unchanged,
# download beside the target, finalize.
url_fetch() {
  local dest="$1" resolver="$2" url="$3" repo="$4" asset="$5" appcast="$6" zip_app="$7" target="$8" kind="$9" sha256="${10:-}"
  local resolved hf fp eff dl rc latest gh_out gate
  local sha_done=0   # dmg_version_gate assigns it; kept out of the global scope
  case "$resolver" in
    direct)  resolved="$url" ;;
    adobe)   latest=$(adobe_latest)
             [ -n "$latest" ] || { echo "    ERROR: could not read the version from Adobe's ccdConfig feed"; return 1; }
             echo "    latest: Creative Cloud $latest"
             if adobe_installed_current "$latest"; then
               echo "    installed and current (Creative Cloud.app is $(adobe_installed_version), at or past the standalone build)"; return 2
             fi
             resolved=$(resolve_adobe "$latest") ;;
    # A manifest sha256 still wins; otherwise GitHub's own digest is the pin.
    github)  gh_out=$(resolve_github "$repo" "$asset")
             resolved=$(printf '%s\n' "$gh_out" | sed -n 1p)
             [ -n "$sha256" ] || sha256=$(printf '%s\n' "$gh_out" | sed -n 2p)
             # "trust": "github-digest" makes the digest the entry's only
             # authentication, so an asset without one is not fetched at all
             # (install-apps would refuse it anyway, after a wasted download).
             if [ -z "$sha256" ] && [ "$(entry_field "$dest" '.trust')" = github-digest ]; then
               echo "    ERROR: GitHub publishes no sha256 digest for this release asset, and the entry is \"trust\": \"github-digest\"; not downloaded"
               return 1
             fi ;;
    appcast) resolved=$(resolve_appcast "$appcast" "$kind" "$asset") ;;
    # 'url' is the page to scrape, 'asset' the link regex — same meaning that
    # field already has for the github resolver, so no new manifest field.
    scrape)  resolved=$(resolve_scrape "$url" "$asset") ;;
    *)       echo "    ERROR: unknown resolver '$resolver'"; return 1 ;;
  esac
  if [ -z "$resolved" ]; then
    echo "    ERROR: could not resolve a download URL ($resolver)"; return 1
  fi
  echo "    source: $resolved"

  # "This app updates itself, so the flake only ensures it EXISTS": every
  # declared bundle present is the whole test, whatever upstream now serves.
  # See 'present_is_current' in the header (2026-09-08).
  if [ "$(entry_field "$dest" '.present_is_current')" = "true" ] && produces_all_present "$dest"; then
    echo "    installed and current (present; this app updates itself, so the flake only ensures it exists)"
    return 2
  fi

  hf=$(head_fingerprint "$resolved" || true)
  fp=$(printf '%s\n' "$hf" | sed -n 1p)
  eff=$(printf '%s\n' "$hf" | sed -n 2p)
  if [ -n "$fp" ] && installed_current "$dest" "$fp"; then
    echo "    installed and current (upstream unchanged)"; return 2
  fi
  # The build check reads the URL, so it must read the one the SERVER ends at:
  # a vendor redirector (Microsoft's fwlink) names no build at all. The
  # effective URL comes free with the HEAD above, and is only consulted when
  # it differs -- a fresh Mac with no record pays nothing either way, since
  # installed_build_in_url returns at once without one.
  if installed_build_in_url "$dest" "$resolved"; then
    echo "    installed and current (the installed build is the one upstream names)"; return 2
  fi
  if [ -n "$eff" ] && [ "$eff" != "$resolved" ] && installed_build_in_url "$dest" "$eff"; then
    echo "    installed and current (the installed build is the one upstream names: $(basename "${eff%%\?*}"))"; return 2
  fi
  # The ordered compare (2026-12-03). Everything above is an equality: the
  # same upstream, or the installed build named in the URL. Neither can say
  # "the installed app is AHEAD", so an app its own updater had taken past the
  # vendor's link was downloaded and the older release handed to install-apps.
  # A dmg now goes through the gate a `file` dmg has had since 2026-09-26: the
  # bundle inside the download replaces the installed app only when strictly
  # newer. Here from the probe cached under this upstream's fingerprint, so an
  # upstream already read once is answered without downloading it again; a
  # miss (4) is settled below, once the bytes are here. Not for `adobe`: its
  # image holds an installer, and adobe_installed_current already compared in
  # order. pkg and zip keep the equality tests, there being no bundle to read
  # without unpacking.
  #
  # It runs ahead of the awaiting-install answer, and "not newer" also drops
  # an installer staged by an earlier run (review, PR #300): install-apps
  # installs whatever is staged without comparing versions, so a copy left by
  # a failed install would go over an app that has since updated itself.
  gate=4
  if [ "$kind" = "dmg" ] && [ "$resolver" != "adobe" ] && [ -n "$fp" ]; then
    dmg_version_gate "$dest" "" "$fp" "" cache-only; gate=$?
    if [ "$gate" -eq 2 ]; then drop_staged "$dest" "$target"; return 2; fi
  fi
  if [ -n "$fp" ] && has_local_bytes "$target" && [ "$(stamp_read "$dest")" = "$fp" ]; then
    echo "    downloaded, awaiting install (nix-switch or install-apps)"; return 2
  fi
  if [ -f "$target" ] && ! has_local_bytes "$target"; then
    echo "    cached copy has no local bytes — re-fetching"
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "    [dry-run] would download and compare against $target"; return 3
  fi

  mkdir -p "$(dirname "$target")"
  dl=$(mktemp "$(dirname "$target")/.fetch-dl-XXXXXX") || return 1
  if ! download_parallel 1800 "$resolved" "$dl"; then
    echo "    ERROR: download failed"; rm -f "$dl"; return 1
  fi
  # A mismatch is rejected, never stamped.
  if ! sha256_ok "$dl" "$sha256"; then rm -f "$dl"; return 1; fi
  # gate 0 = the cache already answered "go on" for this fingerprint, and a
  # second call would only print it again. The pin was checked just above, so
  # the gate is handed none. "Not newer" discards the download unstamped: the
  # cached probe, not a stamp, is what spares the next run this download.
  if [ "$kind" = "dmg" ] && [ "$resolver" != "adobe" ] && [ "$gate" -ne 0 ]; then
    dmg_version_gate "$dest" "$dl" "$fp" ""; rc=$?
    if [ "$rc" -ne 0 ]; then
      rm -f "$dl"
      [ "$rc" -ne 2 ] || drop_staged "$dest" "$target"
      return "$rc"
    fi
  fi
  finalize_installer "$dl" "$target" "$kind" "$zip_app" move; rc=$?
  # Stamp only on success — see xcodes_fetch.
  case "$rc" in 0|2) [ -n "$fp" ] && stamp_write "$dest" "$fp" ;; esac
  return "$rc"
}

# '~' and $SC_* (paths.env) expand, nothing else is evaluated: both Macs read
# the same committed file, each with its own Drive account, so a path there
# must not carry an account name.
expand_local_path() {
  local p="$1" re='\$\{?(SC_[A-Z0-9_]+)\}?' var
  case "$p" in [~]) p="$HOME" ;; [~]/*) p="$HOME/${p#\~/}" ;; esac
  while [[ "$p" =~ $re ]]; do
    var="${BASH_REMATCH[1]}"
    p="${p/"${BASH_REMATCH[0]}"/${!var:-}}"
  done
  printf '%s\n' "$p"
}

# ── Version gate for a `file` dmg (2026-09-26) ──────────────────────────────
# size|mtime alone made an iCloud re-download or a touch of the SAME dmg read
# as a new file, so the next switch re-copied and reinstalled the version
# already there. For a dmg the bundle inside is the evidence: it replaces an
# installed app only when strictly newer. Any doubt (no app named, an image
# that will not attach, a plist with no version) leaves today's fingerprint
# decision in charge, because a wrong "current" would pin an app forever.

# bundle_versions <app>: "<short>\t<build>"; short falls back to the build.
bundle_versions() {
  local plist="$1/Contents/Info.plist" s b
  [ -f "$plist" ] || return 1
  b=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist" 2>/dev/null || true)
  s=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null || true)
  [ -n "$s" ] || s="$b"
  [ -n "$s" ] || return 1
  printf '%s\t%s\n' "$s" "$b"
}

# ver_cmp <a> <b>: gt, eq or lt by sort -V (the Adobe resolver's compare).
# Fails when sort cannot version-sort, so that is never read as "not newer".
ver_cmp() {
  local top
  [ "$1" = "$2" ] && { echo eq; return 0; }
  top=$(printf '%s\n%s\n' "$1" "$2" | sort -V 2>/dev/null | tail -1) || return 1
  case "$top" in "$1") echo gt ;; "$2") echo lt ;; *) return 1 ;; esac
}

# dmg_probe <dmg> <app>...: "<app>\t<short>\t<build>" per named bundle, found
# at the image root or one level down (copy_apps' two depths, root first).
# `find -P -type d`, never a glob and `[ -d ]`: those follow symlinks, and a
# drag-install image's `Applications -> /Applications` alias then handed back
# the INSTALLED app, so a newer dmg compared equal (review, 2026-09-26). Read-only,
# nobrowse, on a private mountpoint, stdin closed (a licence prompt declines
# instead of waiting), attach bounded by DMG_ATTACH_SECS; the subshell's EXIT
# trap detaches on every path, a TERM from cleanup_fetch included. rmdir, never
# rm -rf: a mountpoint that failed to detach must not be descended into.
DMG_ATTACH_SECS="${DMG_ATTACH_SECS:-60}"
dmg_probe() {
  local src="$1"; shift
  (
    mnt=$(mktemp -d "${TMPDIR:-/tmp}/fetch-dmgver.XXXXXX") || exit 1
    unmount() {
      bounded_capture 30 0.2 /dev/null hdiutil detach "$mnt" -quiet \
        || bounded_capture 30 0.2 /dev/null hdiutil detach "$mnt" -force -quiet
      rmdir "$mnt" 2>/dev/null || true
    }
    trap unmount EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT
    bounded_capture "$DMG_ATTACH_SECS" 0.2 /dev/null \
      hdiutil attach -readonly -nobrowse -noverify -noautoopen -mountpoint "$mnt" "$src" || exit 1
    for app in "$@"; do
      name=$(basename "$app") found=""
      for depth in 1 2; do
        found=$(/usr/bin/find -P "$mnt" -mindepth 1 -maxdepth "$depth" -type d -name "$name" -print -quit 2>/dev/null)
        [ -z "$found" ] || break
      done
      [ -n "$found" ] || exit 1
      v=$(bundle_versions "$found") || exit 1
      printf '%s\t%s\n' "$name" "$v"
    done
  )
}

# dmg_version_gate <dest> <src> <fp> <sha256>: 0 = go on to copy (the dmg is
# newer, the app is missing, or the version could not be read), 2 = current,
# 1 = the sha256 pin rejected the file. "Current" needs the short version AND
# the build both to say not-newer: sort -V alone ranks 1.0-beta above 1.0 and
# 2024.1 above 24.2, so a beta would never be replaced by its release; when the
# two disagree, or there is no build to confirm with, the fingerprint decides
# as before (review, 2026-09-26). The probe is cached per fingerprint in
# <stamps>/<dest>.dmgver ("fp\tapp\tshort\tbuild" lines) so an unchanged file
# is mounted once, not on every switch; install-apps removes only the bare
# stamp, so the cache outlives an install. Written in --dry-run as well, being
# a fact about the file rather than a step of the install. The sha256 is
# checked before a live mount and sets the CALLER's sha_done (bash dynamic
# scope), so file_fetch does not hash a multi-GB file twice; a dry run hashes
# nothing, as it did before this gate, and a cache hit needs no hash because
# "current" copies nothing and "newer" is hashed by file_fetch before the copy.
# A fifth argument "cache-only" (a source whose bytes are not local) answers
# from the cache alone and returns 4 on a miss, never mounting.
dmg_version_gate() {
  local dest="$1" src="$2" fp="$3" sha256="$4" cache_only="${5:-}" rec a app name cache probe="" v
  local s b is ib c cb ds isd msg="" apps=()
  rec=$(rec_read_path "$dest")
  if [ -f "$rec" ] && grep -q '^app=' "$rec"; then
    while IFS= read -r a; do case "$a" in app=*) apps+=("${a#app=}") ;; esac; done < "$rec"
  else
    while IFS= read -r a; do [ -n "$a" ] && apps+=("$a"); done < <(entry_field "$dest" '.produces[]?')
  fi
  [ "${#apps[@]}" -gt 0 ] || return 0
  for app in "${apps[@]}"; do [ -d "$APPS_ROOT/$app" ] || return 0; done

  # An empty fingerprint (a URL whose HEAD failed) is no cache key: every such
  # download would read the last one's probe as its own.
  cache="$(stamp_path "$dest").dmgver"
  [ -n "$fp" ] && [ -f "$cache" ] && probe=$(awk -F'\t' -v fp="$fp" '$1 == fp { sub(/^[^\t]*\t/, ""); print }' "$cache")
  for app in "${apps[@]}"; do
    name=$(basename "$app")
    printf '%s\n' "$probe" | awk -F'\t' -v n="$name" '$1 == n { f = 1 } END { exit !f }' || { probe=""; break; }
  done
  if [ -z "$probe" ]; then
    # 4 = no cached probe and the caller (a stub, 5th argument) may not mount
    # a file whose bytes are not local: it must download first.
    [ "$cache_only" = cache-only ] && return 4
    if [ "$DRY_RUN" -eq 0 ]; then
      sha256_ok "$src" "$sha256" || return 1
      sha_done=1
    fi
    if ! probe=$(dmg_probe "$src" "${apps[@]}"); then
      echo "    version unreadable (the dmg did not attach, or its app has no version) — deciding by the file fingerprint as before"
      return 0
    fi
    if [ -n "$fp" ] && ! { printf '%s\n' "$probe" | awk -v fp="$fp" '{ print fp "\t" $0 }' > "$cache.tmp" \
           && mv "$cache.tmp" "$cache"; } 2>/dev/null; then
      rm -f "$cache.tmp"
    fi
  fi

  for app in "${apps[@]}"; do
    name=$(basename "$app")
    IFS=$'\t' read -r s b < <(printf '%s\n' "$probe" | awk -F'\t' -v n="$name" '$1 == n { print $2 "\t" $3; exit }')
    if ! v=$(bundle_versions "$APPS_ROOT/$app"); then
      echo "    version unreadable (installed $app has no version) — deciding by the file fingerprint as before"
      return 0
    fi
    IFS=$'\t' read -r is ib <<<"$v"
    ds=$s isd=$is cb=""
    c=$(ver_cmp "$s" "$is") || c=""
    if [ -n "$b" ] && [ -n "$ib" ]; then
      cb=$(ver_cmp "$b" "$ib") || cb=""
      ds="$s ($b)" isd="$is ($ib)"
    fi
    case "$c/$cb" in
      gt/gt|gt/eq|eq/gt|gt/) echo "    dmg $ds is newer than installed $isd ($name)"; return 0 ;;
      eq/eq|eq/lt|lt/eq|lt/lt) msg="${msg:+$msg; }dmg $ds not newer than installed $isd" ;;
      gt/lt|lt/gt) echo "    versions disagree (dmg $ds, installed $isd: short $c, build $cb) — deciding by the file fingerprint as before"; return 0 ;;
      *) echo "    version compare inconclusive (dmg $ds, installed $isd) — deciding by the file fingerprint as before"; return 0 ;;
    esac
  done
  echo "    installed and current ($msg)"
  return 2
}

# file: an installer already on this Mac. Same checks as url_fetch with the
# file's size|mtime as the fingerprint; the source is read, never moved.
file_fetch() {   # file_fetch <dest> <path> <target> <kind> <zip_app> <sha256>
  local dest="$1" src="$2" target="$3" kind="$4" zip_app="$5" sha256="$6" ext fp dl rc
  local sha_done=0   # set by dmg_version_gate when it already hashed the file
  src=$(expand_local_path "$src")
  echo "    source: $src"
  [ -f "$src" ] || { echo "    ERROR: no such file"; return 1; }
  ext=$(printf '%s' "${src##*.}" | tr '[:upper:]' '[:lower:]')
  if [ "$ext" != "$kind" ]; then
    echo "    ERROR: a .$ext file cannot be installed as $dest (the key's extension decides how it is installed)"; return 1
  fi
  # Evicted (a cloud stub): every decision down to the dry-run line below is
  # metadata (size, mtime, the file's NAME), so a stub that is already
  # installed and current is answered without pulling its bytes -- macOS
  # re-evicts these, and downloading 300 MB to learn nothing changed would
  # recur weekly. The bytes are requested only at the first step that reads
  # them. A READ of a stub is never the way in (2026-08-25 hang):
  # cloud_fetch_bytes requests the download and polls metadata.
  local evicted=0
  has_local_bytes "$src" || evicted=1
  if [ "$(entry_field "$dest" '.present_is_current')" = "true" ] && produces_all_present "$dest"; then
    echo "    installed and current (present; this app updates itself, so the flake only ensures it exists)"
    return 2
  fi
  fp="file|$(/usr/bin/stat -f '%z|%m' "$src")"
  if installed_current "$dest" "$fp"; then
    echo "    installed and current (file unchanged)"; return 2
  fi
  if installed_build_in_url "$dest" "$src"; then
    echo "    installed and current (the installed build is the one the file names)"; return 2
  fi
  if has_local_bytes "$target" && [ "$(stamp_read "$dest")" = "$fp" ]; then
    echo "    copied, awaiting install (nix-switch or install-apps)"; return 2
  fi
  if [ "$evicted" -eq 1 ]; then
    # The version probe is cached per fingerprint in .dmgver, so a stub whose
    # fingerprint no longer matches the install record (an iCloud re-download
    # touched its mtime) but whose cached probe already says "not newer" is
    # answered here, from metadata, instead of being pulled in full after each
    # re-eviction only to be told the same thing. Cache only: a miss (4) or a
    # newer image (0) needs the bytes and falls through to the download.
    if [ "$kind" = "dmg" ]; then
      dmg_version_gate "$dest" "$src" "$fp" "$sha256" cache-only; rc=$?
      [ "$rc" -ne 2 ] || return 2
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "    [dry-run] would download it from its cloud, then compare against $target"; return 3
    fi
    # A marker file, not a variable: entries run in background subshells in
    # batches of four, so only a file in the run's scratch directory is shared.
    # After one timeout the cloud is not delivering, and a stalled iCloud
    # would otherwise hold a switch for a full timeout per remaining file.
    if [ -e "$JOBS_DIR/cloud-stalled" ]; then
      echo "    ERROR: not downloaded from its cloud: an earlier download timed out this run, so none is retried — will retry next run"; return 1
    fi
    echo "    evicted to its cloud: downloading it"
    cloud_fetch_bytes "$src"; rc=$?
    [ "$rc" -ne 2 ] || : > "$JOBS_DIR/cloud-stalled"
    if [ "$rc" -ne 0 ]; then
      echo "    ERROR: still not downloaded from its cloud (reason above) — will retry next run"; return 1
    fi
    # The stamp and the .dmgver key record the revision that was delivered,
    # which an iCloud re-download can have given a new mtime.
    fp="file|$(/usr/bin/stat -f '%z|%m' "$src")"
  fi
  # pkg/zip/iso keep the fingerprint alone: only a dmg is mounted here.
  if [ "$kind" = "dmg" ]; then
    dmg_version_gate "$dest" "$src" "$fp" "$sha256"; rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "    [dry-run] would copy it and compare against $target"; return 3
  fi
  [ "$sha_done" -eq 1 ] || sha256_ok "$src" "$sha256" || return 1
  mkdir -p "$(dirname "$target")"
  dl=$(mktemp "$(dirname "$target")/.fetch-dl-XXXXXX") || return 1
  # The Nix PATH shadows macOS cp with GNU cp, which rejected -c during the
  # 2026-09-22 the personal Mac switch; /bin/cp keeps clonefile with cross-volume fallback.
  rm -f "$dl"
  if ! /bin/cp -c "$src" "$dl"; then
    echo "    ERROR: could not copy the file"; rm -f "$dl"; return 1
  fi
  finalize_installer "$dl" "$target" "$kind" "$zip_app" move; rc=$?
  case "$rc" in 0|2) stamp_write "$dest" "$fp" ;; esac
  return "$rc"
}

# Mac App Store (resolver "mas"). There is nothing to fetch: the Store owns
# the bytes and keeps the app updated, so this only decides between "already
# there" and "queue an install". The queued marker is a one-line file written
# with the same temp + mv as finalize_installer, but deliberately NOT through
# it: verify_download's 1 MB floor exists to catch an error page and would
# reject 20 legitimate bytes.
mas_fetch() {   # mas_fetch <dest> <target>
  local dest="$1" target="$2" id tmp
  id=$(entry_field "$dest" '.mas_id')
  case "$id" in
    ""|*[!0-9]*) echo "    ERROR: a mas entry needs a numeric 'mas_id'"; return 1 ;;
  esac
  if produces_all_present "$dest"; then
    echo "    installed and current (App Store install present; the App Store keeps it updated)"
    # The app is here, so whatever sign-in install-apps was waiting for has
    # happened: clear its marker, or `pending` nags about it for good. This
    # half runs as the user (activation fetches as the user), which is whose
    # cache the marker lives in.
    rm -f "$HOME/.cache/system-config/appstore-session.missing" \
          "$HOME/.cache/system-config/appstore-noanswer.$id" 2>/dev/null
    return 2
  fi
  if [ -f "$target" ] && [ "$(cat "$target" 2>/dev/null)" = "mas_id=$id" ]; then
    echo "    queued, awaiting install (nix-switch or install-apps)"
    return 2
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "    [dry-run] would queue an App Store install (mas id $id) -> $target"
    return 3
  fi
  mkdir -p "$(dirname "$target")"
  tmp=$(mktemp "$(dirname "$target")/.fetch-XXXXXX") || { echo "    ERROR: mktemp failed"; return 1; }
  if ! printf 'mas_id=%s\n' "$id" > "$tmp" || ! mv "$tmp" "$target"; then
    rm -f "$tmp"; echo "    ERROR: could not write $target"; return 1
  fi
  echo "    queued App Store install (mas id $id) -> $target"
  return 0
}

# ── Downloads cached for ANOTHER host ────────────────────────────────────────
# The fetch is scoped to this host, like the install.
# Prefixes come from the manifest, so nothing else under the root (.stamps,
# this host's own subtrees) is touched.
# Not on a --only run: one entry asked for is not a licence to delete.
while IFS= read -r other; do
  [ -z "$ONLY" ] || break
  [ -n "$other" ] && [ -d "$ROOT/$other" ] || continue
  n_other=$(find "$ROOT/$other" -type f | wc -l | tr -d ' ')
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] would remove $ROOT/$other ($n_other cached download(s) meant for $other, not this host)"
  else
    rm -rf "${ROOT:?}/${other:?}"; rm -f "$STAMPS/${other}__"*
    echo "  removed $ROOT/$other ($n_other cached download(s) meant for $other, not this host)"
  fi
done < <(jq -r '.apps | keys[] | split("/")[0]' "$MANIFEST" | sort -u | grep -v -x -F -e common -e "$HOST")

# ── Process the manifest ─────────────────────────────────────────────────────
count_updated=0 count_uptodate=0 count_failed=0 count_skipped=0 count_other=0
XCODE_HINT=0
JOBS_DIR=$(mktemp -d "${TMPDIR:-/tmp}/fetch-installers.XXXXXX") || exit 1
batch_pids=() batch_ids=() next_id=0
cleanup_fetch() {
  local pid
  if [ "${#batch_pids[@]}" -gt 0 ]; then
    for pid in "${batch_pids[@]}"; do
      kill -TERM -- "-$pid" 2>/dev/null || kill "$pid" 2>/dev/null || true
    done
    sleep 1
    for pid in "${batch_pids[@]}"; do
      kill -KILL -- "-$pid" 2>/dev/null || true
    done
    for pid in "${batch_pids[@]}"; do wait "$pid" 2>/dev/null || true; done
  fi
  [ -z "$MERGED_MANIFEST" ] || rm -f "$MERGED_MANIFEST"
  rm -rf "$JOBS_DIR"
}
trap cleanup_fetch EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

bump() {
  case "$1" in
    0) count_updated=$((count_updated+1)) ;;
    2) count_uptodate=$((count_uptodate+1)) ;;
    3) count_skipped=$((count_skipped+1)) ;;
    *) count_failed=$((count_failed+1)) ;;
  esac
}

# Fields joined with ASCII Unit Separator (0x1f), not tab: `read` collapses
# whitespace IFS runs, which would shift columns past any empty field.
fetch_entry() {
  local dest=$1 resolver=$2 url=$3 repo=$4 asset=$5 appcast=$6
  local channel=$7 zip_app=$8 sha256=$9 path=${10} target kind rc
  echo "  ${dest}:"

  target="$ROOT/$dest"
  kind="${dest##*.}"

  # Not a kind of this pipeline since 2026-12-27 (IOS_APPS_NOTE,
  # scripts/lib/installers.sh): said, counted as skipped, nothing cached.
  if [ "$kind" = "ipa" ]; then
    echo "    skipped: $IOS_APPS_NOTE"
    return 3
  fi

  # A local file has no page to open, so --manual does not apply to it.
  if [ "$resolver" = "file" ]; then
    file_fetch "$dest" "$path" "$target" "$kind" "$zip_app" "$sha256"; return $?
  # --manual forces the browser flow for anything that has a page to open.
  elif [ "$MODE" = "manual" ] || [ "$resolver" = "manual" ]; then
    if [ "$HAVE_TTY" -ne 1 ] || [ "$NO_MANUAL" -eq 1 ]; then
      echo "    skipped (manual entry — run update-apps in a terminal)"
      return 3
    else
      manual_fetch "$dest" "$url" "$target" "$kind" "$zip_app"; return $?
    fi
  elif [ "$resolver" = "xcodes" ]; then
    xcodes_fetch "$dest" "$target" "$channel" "$kind"; return $?
  elif [ "$resolver" = "mas" ]; then
    mas_fetch "$dest" "$target"; return $?
  else
    url_fetch "$dest" "$resolver" "$url" "$repo" "$asset" "$appcast" "$zip_app" "$target" "$kind" "$sha256"; return $?
  fi
}

flush_batch() {
  local i id rc
  for i in "${!batch_pids[@]}"; do
    id=${batch_ids[$i]}
    wait "${batch_pids[$i]}" || true
    cat "$JOBS_DIR/$id.log"
    rc=$(cat "$JOBS_DIR/$id.rc" 2>/dev/null || echo 1)
    bump "$rc"
    [ ! -e "$JOBS_DIR/$id.xcode" ] || XCODE_HINT=1
  done
  batch_pids=() batch_ids=()
}

# 2026-09-23: six independent ZIP fixtures finalized with matching bytes.
# Four concurrent entries overlap vendor latency within bounded disk/network
# use; interactive and authenticated resolvers stay serial.
PARALLEL=0
[ "$NO_MANUAL" -eq 1 ] || [ "$HAVE_TTY" -eq 0 ] && PARALLEL=1
while IFS=$'\037' read -r dest resolver url repo asset appcast channel zip_app sha256 path; do
  [ -z "$dest" ] && continue
  case "$dest" in
    common/*|"$HOST"/*) ;;
    *)
      count_other=$((count_other+1))
      [ -n "$ONLY" ] && [ "$ONLY" = "$dest" ] && echo "  ${dest}: skipped (meant for ${dest%%/*}; this host is $HOST)"
      continue ;;
  esac
  [ -n "$ONLY" ] && [ "$ONLY" != "$dest" ] && continue
  if [ "$PARALLEL" -eq 0 ] || [ "$resolver" = "manual" ] || [ "$resolver" = "xcodes" ] || [ "$resolver" = "mas" ]; then
    flush_batch
    fetch_entry "$dest" "$resolver" "$url" "$repo" "$asset" "$appcast" "$channel" "$zip_app" "$sha256" "$path"
    bump $?
  else
    next_id=$((next_id+1))
    # 2026-09-23: review found that killing a queued shell left curl alive.
    # Job control gives each worker a group; it is disabled inside the worker
    # so its download children inherit that same group for cleanup.
    set -m
    (
      set +m
      XCODE_HINT=0
      fetch_entry "$dest" "$resolver" "$url" "$repo" "$asset" "$appcast" "$channel" "$zip_app" "$sha256" "$path"
      rc=$?
      [ "$XCODE_HINT" -eq 0 ] || touch "$JOBS_DIR/$next_id.xcode"
      printf '%s\n' "$rc" >"$JOBS_DIR/$next_id.rc"
    ) >"$JOBS_DIR/$next_id.log" 2>&1 &
    batch_pids+=("$!")
    batch_ids+=("$next_id")
    set +m
    [ "${#batch_pids[@]}" -lt 4 ] || flush_batch
  fi
done < <(jq -r '
  .apps | to_entries[] |
  [ .key,
    (.value.resolver // (if .value.url then "direct" elif .value.path then "file" else "manual" end)),
    (.value.url      // ""),
    (.value.repo     // ""),
    (.value.asset    // ""),
    (.value.appcast  // ""),
    (.value.channel  // ""),
    (.value.zip_app  // ""),
    (.value.sha256   // ""),
    (.value.path     // "")
  ] | join("\u001f")' "$MANIFEST")
flush_batch

prefix=""; [ "$DRY_RUN" -eq 1 ] && prefix="[dry-run] "
other_note=""; [ "$count_other" -gt 0 ] && other_note=", $count_other for other hosts skipped"
echo "${prefix}fetch-installers: $count_updated updated, $count_uptodate up-to-date, $count_skipped skipped, $count_failed failed${other_note}."

if [ "$XCODE_HINT" -eq 1 ] && [ -f "$XCODE_2FA_MARKER" ]; then
  echo ""
  echo "  Xcode was NOT refreshed: Apple expired the stored Apple ID's session and"
  echo "  wants a two-factor code, which only you can type. In a terminal, run:"
  echo ""
  echo "      xcode-signin"
  echo ""
  echo "  and enter the code Apple shows for THAT sign-in, not an earlier one."
  echo "  nix-switch offers the same sign-in itself: at its terminal, or in a"
  echo "  dialog that opens a Terminal window when it has none."
elif [ "$XCODE_HINT" -eq 1 ]; then
  echo ""
  echo "  Xcode was NOT refreshed. One-time setup — run this in a terminal:"
  echo ""
  echo "      xcode-signin"
  echo ""
  echo "  It prompts for your Apple ID and password (plus a 2FA code the first"
  echo "  time), lets xcodes store them in the login keychain, then fetches the"
  echo "  latest build and replaces this installer. Every later run — including"
  echo "  the weekly agent — reuses that session until Apple expires it."
  echo "  Wrong account stored? Re-run as:  xcode-signin --reset"
fi

# Non-zero on any failure so callers (and the agent log) see it.
exit "$((count_failed > 0))"
