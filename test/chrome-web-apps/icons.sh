#!/usr/bin/env bash
#
# chrome-web-app-icons.sh's declared artwork (2026-11-04).
#
#   bash test/chrome-web-apps/icons.sh
#
# What it pins: Looker's pages serve the employer's whitelabel favicon, so the
# host declares Looker's own mark as an https url pinned by sha256. The script
# must render THAT, fetch it once, and fall back to the shim's own icon (with a
# NOTE, never a skipped tile) when the fetch fails, the hash differs or the url
# is not https; an app with no declaration never touches the network.
#
# Real renderer, real iconutil, real NSWorkspace icon attach, on fake shims in
# a scratch HOME. curl is a stub that serves a fixture and logs each call; the
# Dock is never restarted (CHROME_WEB_APP_ICONS_NO_DOCK). Needs uv, like the
# script itself. Exits non-zero on a failure.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
REPO="$PWD"
command -v uv >/dev/null 2>&1 || { echo "SKIP: uv is not on PATH"; exit 77; }

SCR="$(mktemp -d "${TMPDIR:-/tmp}/chrome-web-app-icons.XXXXXX")"
trap 'rm -rf "$SCR"' EXIT
# uv keeps its cache and interpreters under HOME; a scratch HOME would make it
# resolve the renderer's environment from the network on every run (it sat
# five minutes doing that the first time).
UV_CACHE_DIR="$(uv cache dir)"; UV_PYTHON_INSTALL_DIR="$(uv python dir)"
export UV_CACHE_DIR UV_PYTHON_INSTALL_DIR
export HOME="$SCR/home"
APPS="$HOME/Applications/Chrome Apps.localized"
CACHE="$HOME/.cache/system-config/chrome-web-app-icons"
RES=/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources
mkdir -p "$APPS" "$SCR/fixtures"

fails=0; passes=0
ok()   { passes=$((passes + 1)); printf '  ok    %s\n' "$1"; }
fail() { fails=$((fails + 1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; }
sha()  { /usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{print $1}'; }

# The declared artwork, and a shim whose own icon is a different picture, so
# the stamp says which one was rendered.
/usr/bin/sips -s format png -z 512 512 "$RES/GenericFolderIcon.icns" --out "$SCR/fixtures/mark.png" >/dev/null
MARK_SHA="$(sha "$SCR/fixtures/mark.png")"
mkshim() {   # mkshim <name>: a bundle with Chrome's app.icns and nothing else
  mkdir -p "$APPS/$1.app/Contents/Resources"
  /bin/cp "$RES/GenericApplicationIcon.icns" "$APPS/$1.app/Contents/Resources/app.icns"
}
mkshim Looker
mkshim Fastpath

cat >"$SCR/curl" <<EOF
#!/bin/bash
# Serves the fixture to -o, or fails like curl -f when CURL_FAIL is set.
echo "\$*" >>"$SCR/curl.calls"
[ -n "\${CURL_FAIL:-}" ] && exit 22
out=""
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && { out="\$2"; shift; }; shift; done
/bin/cp "$SCR/fixtures/mark.png" "\$out"
EOF
chmod +x "$SCR/curl"

run() {   # run <icons.tsv contents>: one pass of the script for both apps
  printf '%b' "$1" >"$SCR/icons.tsv"
  CHROME_WEB_APP_ICONS_TSV="$SCR/icons.tsv" CHROME_WEB_APP_ICONS_CURL="$SCR/curl" \
    CHROME_WEB_APP_ICONS_NO_DOCK=1 bash "$REPO/scripts/chrome-web-app-icons.sh" Looker Fastpath 2>&1
}
calls() { [ -f "$SCR/curl.calls" ] && /usr/bin/wc -l <"$SCR/curl.calls" | /usr/bin/tr -d ' ' || echo 0; }
key()   { /usr/bin/sed -n 's/^source_key=//p' "$CACHE/$1.stamp" 2>/dev/null; }
reset() { rm -rf "$CACHE" "$SCR/curl.calls"; for a in Looker Fastpath; do rm -rf "$APPS/$a.app"; mkshim "$a"; done; }

URL="https://www.gstatic.com/cloud/images/navigation/looker.png"

echo "1. declared artwork is fetched once, pinned, and rendered"
out="$(run "Looker\t$URL\t$MARK_SHA\n")"
printf '%s' "$out" | grep -q "rendered dark: Looker Fastpath" && ok "both tiles rendered" || fail "render line" "$out"
[ "$(key Looker)" = "$MARK_SHA-$(sha "$REPO/scripts/chrome-web-app-icons.py")" ] \
  && ok "Looker's stamp names the declared artwork" || fail "Looker key $(key Looker)"
[ -f "$CACHE/sources/$MARK_SHA.png" ] && ok "cached as sources/<sha256>.png" || fail "not cached"
[ "$(calls)" = 1 ] && grep -q -- "--proto =https" "$SCR/curl.calls" \
  && ok "one fetch, https-only on every hop" || fail "curl calls: $(cat "$SCR/curl.calls" 2>/dev/null)"
case "$(key Fastpath)" in "$MARK_SHA"-*) fail "Fastpath rendered from Looker's artwork" ;; ?*) ok "an undeclared app keeps its own icon" ;; *) fail "Fastpath not stamped" ;; esac
[ -s "$APPS/Looker.app/Icon"$'\r'/..namedfork/rsrc ] && ok "a custom icon is attached" || fail "no Icon\\r resource fork"

echo "2. a second run fetches nothing and prints nothing"
out="$(run "Looker\t$URL\t$MARK_SHA\n")"
[ -z "$out" ] && [ "$(calls)" = 1 ] && ok "silent, no fetch" || fail "calls=$(calls)" "$out"

echo "3. a hash that does not match is refused, and the tile still renders"
reset
out="$(run "Looker\t$URL\t$(printf '0%.0s' $(seq 64))\n")"
printf '%s' "$out" | grep -q "NOTE: Chrome web-app icon -- Looker: the declared icon .* not the pinned" \
  && ok "a NOTE names the mismatch" || fail "no mismatch note" "$out"
printf '%s' "$out" | grep -q "rendered dark: Looker" && ok "rendered from its own icon instead" || fail "not rendered" "$out"
[ ! -e "$CACHE/sources/$MARK_SHA.png" ] && ok "the unpinned file is not cached" || fail "cached a mismatching file"

echo "4. a failed fetch falls back, and is retried next run"
reset
out="$(CURL_FAIL=1 run "Looker\t$URL\t$MARK_SHA\n")"
printf '%s' "$out" | grep -q "could not fetch the declared icon" && printf '%s' "$out" | grep -q "rendered dark: Looker" \
  && ok "NOTE, and the tile rendered from its own icon" || fail "fallback" "$out"
out="$(run "Looker\t$URL\t$MARK_SHA\n")"
[ "$(key Looker)" = "$MARK_SHA-$(sha "$REPO/scripts/chrome-web-app-icons.py")" ] \
  && ok "the next run fetched and re-rendered from the artwork" || fail "key $(key Looker)" "$out"

echo "5. a url that is not https is never fetched"
reset
out="$(run "Looker\thttp://example.com/x.png\t$MARK_SHA\n")"
[ "$(calls)" = 0 ] && printf '%s' "$out" | grep -q "not an https url" \
  && ok "refused before any fetch" || fail "calls=$(calls)" "$out"

echo "6. no declaration file: no network at all"
reset
rm -f "$SCR/icons.tsv"
out="$(CHROME_WEB_APP_ICONS_TSV="$SCR/none.tsv" CHROME_WEB_APP_ICONS_CURL="$SCR/curl" \
  CHROME_WEB_APP_ICONS_NO_DOCK=1 bash "$REPO/scripts/chrome-web-app-icons.sh" Looker 2>&1)"
[ "$(calls)" = 0 ] && printf '%s' "$out" | grep -q "rendered dark: Looker" \
  && ok "rendered from the shim's own icon, curl never called" || fail "calls=$(calls)" "$out"

# What the launchd agent runs (2026-11-10): Chrome rebuilt Looker's and
# Operations Dashboard's shims as whole new bundles, which takes the custom
# icon with them, and nothing put it back until the next switch.
echo "7. --watch re-attaches the switch's icon after Chrome replaces a shim"
reset
LOGF="$HOME/.cache/system-config/chrome-web-app-icons.log"
printf 'Looker\thttps://acme.looker.example/dashboards/2642\nFastpath\thttps://manage.fastpath.example/home\n' >"$SCR/apps.tsv"
watch() {
  CHROME_WEB_APPS_TSV="$SCR/apps.tsv" CHROME_WEB_APP_ICONS_SETTLE=0 \
    CHROME_WEB_APP_ICONS_TSV="$SCR/none.tsv" CHROME_WEB_APP_ICONS_CURL="$SCR/curl" \
    CHROME_WEB_APP_ICONS_NO_DOCK=1 CHROME_WEB_APPS_NO_DOCK=1 CHROME_WEB_APPS_DATA_DIR="$SCR/chrome-data" \
    bash "$REPO/scripts/chrome-web-app-icons.sh" --watch 2>&1
}
out="$(watch)"
[ -z "$out" ] && grep -q "Looker: no rendered icon cached yet" "$LOGF" && [ ! -e "$APPS/Looker.app/Icon"$'\r' ] \
  && ok "before any switch it renders nothing and says so in the log" || fail "watch before a render" "$out $(cat "$LOGF" 2>/dev/null)"
run "" >/dev/null                             # the switch's pass renders both
icns_before="$(sha "$CACHE/Looker.icns")"; key_before="$(key Looker)"
lines="$(/usr/bin/wc -l <"$LOGF" | /usr/bin/tr -d ' ')"
watch >/dev/null
[ "$(/usr/bin/wc -l <"$LOGF" | /usr/bin/tr -d ' ')" = "$lines" ] \
  && ok "a pass with nothing to do logs nothing" || fail "log grew on a no-op pass" "$(cat "$LOGF")"
# Chrome's rebuild: a new bundle without the custom icon, and with a different
# icon of its own, which the agent must not render from (TCC hides the real
# source from it; the shim's own icon is Chrome's white plate).
rm -rf "$APPS/Looker.app"; mkshim Looker
/bin/cp "$RES/GenericDocumentIcon.icns" "$APPS/Looker.app/Contents/Resources/app.icns"
watch >/dev/null
[ -s "$APPS/Looker.app/Icon"$'\r'/..namedfork/rsrc ] && tail -n 1 "$LOGF" | grep -q "re-attached after a Chrome rebuild: Looker$" \
  && ok "the rebuilt shim got its icon back, and only it" || fail "rebuild not repaired" "$(tail -n 2 "$LOGF")"
[ "$(sha "$CACHE/Looker.icns")" = "$icns_before" ] && [ "$(key Looker)" = "$key_before" ] \
  && ok "from the cached render: nothing re-rendered, the stamp's source kept" || fail "watch re-rendered" "key $(key Looker)"
lines="$(/usr/bin/wc -l <"$LOGF" | /usr/bin/tr -d ' ')"
watch >/dev/null
[ "$(/usr/bin/wc -l <"$LOGF" | /usr/bin/tr -d ' ')" = "$lines" ] \
  && ok "and the next pass is a no-op again" || fail "re-attached twice" "$(tail -n 2 "$LOGF")"
# A shim Chrome built since the switch has Chrome's name for it: the watcher
# gives it the declared one first, so the tile resolves and the icon applies.
rm -rf "$APPS/Fastpath.app"; mkshim "manage.fastpath.example"
/usr/bin/plutil -create xml1 "$APPS/manage.fastpath.example.app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleIdentifier -string com.google.Chrome.app.wwwwww "$APPS/manage.fastpath.example.app/Contents/Info.plist"
/usr/bin/plutil -insert CrAppModeShortcutURL -string "https://manage.fastpath.example/home" "$APPS/manage.fastpath.example.app/Contents/Info.plist"
/usr/bin/plutil -insert CrAppModeUserDataDir -string "$SCR/chrome-data/-/Web Applications/_crx_wwwwww" "$APPS/manage.fastpath.example.app/Contents/Info.plist"
watch >/dev/null
[ -d "$APPS/Fastpath.app" ] && [ ! -e "$APPS/manage.fastpath.example.app" ] && grep -q 'renamed Chrome.s "manage.fastpath.example.app" to "Fastpath.app"' "$LOGF" \
  && ok "a shim built after the switch gets its declared name, and the log says so" || fail "watch did not name the new shim" "$(tail -n 3 "$LOGF")"
[ -s "$APPS/Fastpath.app/Icon"$'\r'/..namedfork/rsrc ] \
  && ok "and its icon in the same pass" || fail "the renamed shim has no icon" "$(tail -n 3 "$LOGF")"
out="$(CHROME_WEB_APPS_TSV="$SCR/missing.tsv" CHROME_WEB_APP_ICONS_SETTLE=0 \
  bash "$REPO/scripts/chrome-web-app-icons.sh" --watch 2>&1; echo "rc=$?")"
[ "$out" = "rc=0" ] && ok "no declared apps: silent, exit 0" || fail "missing tsv" "$out"

echo
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
