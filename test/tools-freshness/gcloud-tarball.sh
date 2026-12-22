#!/usr/bin/env bash
# tools-update's Google Cloud SDK tarball install (security review r3, M1,
# 2026-12-05), lifted out of the REAL script (_tu_gcloud) and driven offline.
#
# Google publishes no checksum or signature for the bundle tarball, so what
# this pins is the part that can be made safe: the versioned tarball of the
# release compared is the one fetched; a tarball with any member outside
# google-cloud-sdk/ (or a "..") is refused; one that does not unpack to a
# gcloud leaves the previous install in place; a good one replaces it whole.
#
# Stubs: uv (so no real Python is installed), curl for components-2.json,
# download_parallel serving a scratch tarball and recording the URL, and the
# tarball's own install.sh, which records that it ran. HOME is scratch.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

awk '/^_tu_gcloud\(\) \{/,/^\}/' "$W/scripts/tools-update.sh" >"$T/fn.sh"
awk '/^tu_behind\(\) \{/,/^\}/' "$W/scripts/tools-update.sh" >"$T/behind.sh"
grep -q 'google-cloud-cli-\$gcloud_latest-darwin-arm.tar.gz' "$T/fn.sh" \
  && ok "lifted _tu_gcloud out of the real tools-update.sh" \
  || { bad "could not lift _tu_gcloud"; printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1; }

mkdir -p "$T/bin"
printf '#!/bin/sh\n[ "$1 $2" = "python find" ] && echo /bin/sh\nexit 0\n' >"$T/bin/uv"
chmod +x "$T/bin/uv"

# sdk <dir> <version>: a google-cloud-sdk tree whose gcloud cannot update
# (so the tarball path is taken) and whose install.sh records that it ran.
sdk() {
  mkdir -p "$1/google-cloud-sdk/bin"
  printf '#!/bin/sh\nexit 1\n' >"$1/google-cloud-sdk/bin/gcloud"
  printf '#!/bin/sh\necho "INSTALL.SH RAN in $(cd "$(dirname "$0")" && pwd -P)" >>"%s/ran"\n' "$T" >"$1/google-cloud-sdk/install.sh"
  echo "$2" >"$1/google-cloud-sdk/VERSION"
  chmod +x "$1/google-cloud-sdk/bin/gcloud" "$1/google-cloud-sdk/install.sh"
}
sdk "$T/good" 594.0.1
tar -czf "$T/good.tgz" -C "$T/good" google-cloud-sdk
sdk "$T/evil" 594.0.1; mkdir -p "$T/evil/elsewhere"; echo x >"$T/evil/elsewhere/planted"
tar -czf "$T/evil.tgz" -C "$T/evil" google-cloud-sdk elsewhere
mkdir -p "$T/empty/google-cloud-sdk"; echo nothing >"$T/empty/google-cloud-sdk/README"
tar -czf "$T/empty.tgz" -C "$T/empty" google-cloud-sdk

# drive <tarball> [answer of components-2.json]: one run against a scratch
# HOME that already has gcloud 590.0.1.
drive() {
  rm -rf "${T:?}/home"; mkdir -p "$T/home"; : >"$T/ran"; : >"$T/urls"
  [ -n "${FRESH:-}" ] || { sdk "$T/home" 590.0.1; touch "$T/home/google-cloud-sdk/OLD-MARKER"; }
  (
    export HOME="$T/home" PATH="$T/bin:$PATH"
    curl() { printf '%s\n' "${GANSWER-{\"version\": \"594.0.1\"\}}"; }
    download_parallel() { echo "URL=$2" >>"$T/urls"; cp "$TARBALL" "$3"; }
    # shellcheck disable=SC1091
    . "$W/scripts/lib/uv-tools.sh"
    # shellcheck disable=SC1091
    . "$T/fn.sh"
    # shellcheck disable=SC1090,SC1091
    . "$T/behind.sh"
    _tu_gcloud; echo "RC=$?"
    cat "$T/urls" "$T/ran"
  ) 2>&1
}

echo "================ 1. a good tarball replaces the install whole ============="
out="$(TARBALL="$T/good.tgz" drive)"
says   "the versioned tarball of the compared release is fetched" "$out" "URL=https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/google-cloud-cli-594.0.1-darwin-arm.tar.gz"
is     "the new tree is in place"          "$(cat "$T/home/google-cloud-sdk/VERSION")" "594.0.1"
[ -e "$T/home/google-cloud-sdk/OLD-MARKER" ] && bad "nothing of the old tree is left in it" || ok "nothing of the old tree is left in it"
says   "its install.sh ran from the final place" "$out" "INSTALL.SH RAN in $(cd "$T/home/google-cloud-sdk" && pwd -P)"
is     "no scratch or old tree left in HOME" "$(find "$T/home" -maxdepth 1 -name '.google-cloud-sdk.new.*' -o -maxdepth 1 -name 'google-cloud-sdk.old.*' | wc -l | tr -d ' ')" "0"

echo "================ 2. a member outside google-cloud-sdk/ is refused ========="
out="$(TARBALL="$T/evil.tgz" drive)"
says   "it says why"                       "$out" "entries outside google-cloud-sdk/ — not installed"
[ -e "$T/home/elsewhere" ] && bad "nothing was unpacked" || ok "nothing was unpacked"
[ -e "$T/home/google-cloud-sdk/OLD-MARKER" ] && ok "the previous install is kept" || bad "the previous install is kept"
says   "and the step failed"               "$out" "RC=1"

echo "================ 3. a tarball with no gcloud keeps the previous install ===="
out="$(TARBALL="$T/empty.tgz" drive)"
says   "it says so"                        "$out" "did not unpack to a gcloud — previous install kept"
[ -e "$T/home/google-cloud-sdk/OLD-MARKER" ] && ok "the previous install is kept" || bad "the previous install is kept"
saysnt "no install.sh ran"                 "$out" "INSTALL.SH RAN"

echo "================ 4. no channel answer, no gcloud yet: the unversioned link"
out="$(TARBALL="$T/good.tgz" GANSWER='' FRESH=1 drive)"
says   "it falls back to the unversioned tarball" "$out" "URL=https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/google-cloud-cli-darwin-arm.tar.gz"
out="$(TARBALL="$T/good.tgz" GANSWER='{"version": "594.0.1/../x"}' FRESH=1 drive)"
saysnt "an answer that is not a version is never put into the URL" "$out" "594.0.1/../x"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
