#!/usr/bin/env bash
# Offline contract tests for artifact-publish. The declared artifacts root,
# viewer and dates are scratch fixtures; no cloud path, secret or live config
# is read or written.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d /private/tmp/artifact-publish-test.XXXXXX)"; trap 'rm -rf "$T"' EXIT
ROOT="$T/declared"; OTHER="$T/not-declared"; mkdir -p "$ROOT" "$OTHER" "$T/bin"
printf "SC_ARTIFACTS_DIR='%s'\n" "$ROOT" > "$T/paths.env"
export SC_PATHS_ENV="$T/paths.env" ARTIFACT_PUBLISH_DATE=2026-10-16
P="$W/scripts/artifact-publish.sh"
PASS=0 FAIL=0
ok() { PASS=$((PASS+1)); printf 'ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf 'FAIL %s\n' "$1"; }
expect_fail() { if "$@" >"$T/out" 2>"$T/err"; then bad "$1 was accepted"; else ok "$1 is refused"; fi; }

cat > "$T/one.html" <<'EOF'
<!doctype html><html><head><title>API v2 for iOS</title><style>body{color:#123}</style></head><body><a href="#details">Details</a><h1 id="details">One</h1></body></html>
EOF
printf '%s\n' '#!/bin/sh' "printf '%s\\n' 'https://viewer.invalid/?id=fixed&s=signed-secret'" > "$T/bin/artifact-url"
chmod +x "$T/bin/artifact-url"
export ARTIFACT_URL_BIN="$T/bin/artifact-url"

out="$(bash "$P" "$T/one.html" 2>"$T/err")"
want="$ROOT/API v2 for iOS (2026-10-16).html"
[ "$out" = "$want" ] && [ -f "$want" ] && ok "meaningful casing and identifiers are preserved" || bad "published path: $out"
[ "$(find "$ROOT" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')" = 2 ] && ok "artifact and sidecar are flat at the declared root" || bad "unexpected root contents"
[ ! -e "$OTHER/API v2 for iOS (2026-10-16).html" ] && ok "an undeclared directory is untouched" || bad "wrote outside the declared root"
[ "$(/usr/bin/stat -f %Lp "$ROOT/API v2 for iOS (2026-10-16).txt")" = 600 ] && ok "the signed-link sidecar is protected" || bad "sidecar mode is not 0600"
case "$out$(cat "$T/err")" in *signed-secret*) bad "the signed URL was printed" ;; *) ok "the signed URL is written only to the sidecar" ;; esac

printf '<html><head><title>Acme API v3</title></head></html>\n' > "$T/uppercase.HTML"
upper="$(bash "$P" "$T/uppercase.HTML" 2>/dev/null)"
[ "$upper" = "$ROOT/Acme API v3 (2026-10-16).HTML" ] \
  && ok "uppercase extensions still use the embedded descriptive title" || bad "uppercase title extraction"

again="$(bash "$P" "$T/one.html" 2>/dev/null)"
[ "$again" = "$want" ] && [ "$(find "$ROOT" -name '*.html' | wc -l | tr -d ' ')" = 1 ] && ok "identical re-publication is idempotent" || bad "identical content duplicated"
sed 's/>One</>Two</' "$T/one.html" > "$T/two.html"
two="$(bash "$P" --title 'API v2 for iOS' "$T/two.html" 2>/dev/null)"
[ "$two" = "$ROOT/API v2 for iOS (2026-10-16) (2).html" ] && grep -q '>Two<' "$two" && grep -q '>One<' "$want" \
  && ok "different content gets a deterministic collision suffix without overwrite" || bad "collision behavior"
two_again="$(bash "$P" --title 'API v2 for iOS' "$T/two.html" 2>/dev/null)"
[ "$two_again" = "$two" ] && ok "suffixed content is hash-idempotent" || bad "suffixed content duplicated"

printf '<img src="assets/chart.png">\n' > "$T/local.html"
expect_fail "HTML with a local dependency" bash "$P" --title Local "$T/local.html"
printf 'pdf\n' > "$T/report.pdf"
pdf="$(bash "$P" --title 'Q4 API Export' "$T/report.pdf" 2>"$T/pdf.err")"
[ -f "$pdf" ] && [ ! -e "${pdf%.pdf}.txt" ] && grep -q 'no Apps Script viewer sidecar' "$T/pdf.err" \
  && ok "a PDF publishes at the root without a fake viewer link" || bad "PDF publication"
printf 'exe\n' > "$T/report.exe"
expect_fail "an unsupported executable type" bash "$P" "$T/report.exe"
dd if=/dev/zero of="$T/too-large.html" bs=1048577 count=10 2>/dev/null
expect_fail "a file over the viewer limit" bash "$P" "$T/too-large.html"
mv "$T/too-large.html" "$T/large.pdf"
large="$(bash "$P" --title 'Large PDF Export' "$T/large.pdf" 2>/dev/null)"
[ -f "$large" ] && ok "the 10 MiB viewer limit does not reject a non-HTML original" || bad "large PDF publication"
ln -s "$T/one.html" "$T/link.html"
expect_fail "a source symlink" bash "$P" "$T/link.html"
printf '<html>key</html>\n' > "$T/secret-token.html"
expect_fail "a credential-looking source" bash "$P" "$T/secret-token.html"

printf 'human notes\n' > "$ROOT/Human Notes (2026-10-16).txt"
printf '<html><title>Human Notes</title></html>\n' > "$T/human-notes.html"
hn="$(bash "$P" "$T/human-notes.html" 2>/dev/null)"
[ "$(cat "$ROOT/Human Notes (2026-10-16).txt")" = 'human notes' ] \
  && [ "$(cat "$hn.url.txt")" = 'https://viewer.invalid/?id=fixed&s=signed-secret' ] \
  && ok "unrelated human .txt is preserved and the link uses the canonical fallback" || bad "occupied sidecar behavior"

printf 'do not touch\n' > "$T/victim.txt"
chmod 0600 "$T/victim.txt"
ln -s "$T/victim.txt" "$ROOT/Symlink Guard (2026-10-16).html"
printf '<html><title>Symlink Guard</title></html>\n' > "$T/symlink-guard.html"
sg="$(bash "$P" "$T/symlink-guard.html" 2>/dev/null)"
[ "$sg" = "$ROOT/Symlink Guard (2026-10-16) (2).html" ] \
  && [ "$(cat "$T/victim.txt")" = 'do not touch' ] && [ "$(/usr/bin/stat -f %Lp "$T/victim.txt")" = 600 ] \
  && ok "a planted destination symlink is skipped without touching its target" || bad "destination symlink guard"

printf '<html><title>Sidecar Symlink</title></html>\n' > "$T/sidecar-symlink.html"
ln -s "$T/victim.txt" "$ROOT/Sidecar Symlink (2026-10-16).txt"
ss="$(bash "$P" "$T/sidecar-symlink.html" 2>/dev/null)"
[ "$(cat "$T/victim.txt")" = 'do not touch' ] && [ -f "$ss.url.txt" ] \
  && ok "a planted sidecar symlink is skipped without touching its target" || bad "sidecar symlink guard"

printf '<html>race one</html>\n' > "$T/race-one.html"
printf '<html>race two</html>\n' > "$T/race-two.html"
bash "$P" --title 'Concurrent Export' "$T/race-one.html" > "$T/race-one.out" 2>/dev/null & p1=$!
bash "$P" --title 'Concurrent Export' "$T/race-two.html" > "$T/race-two.out" 2>/dev/null & p2=$!
wait "$p1"; r1=$?; wait "$p2"; r2=$?
if [ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] \
  && [ "$(find "$ROOT" -maxdepth 1 -name 'Concurrent Export*.html' -type f | wc -l | tr -d ' ')" = 2 ] \
  && grep -Rqs 'race one' "$ROOT"/Concurrent\ Export*.html \
  && grep -Rqs 'race two' "$ROOT"/Concurrent\ Export*.html; then
  ok "concurrent publishers retain both files through exclusive creation"
else
  bad "concurrent publication"
fi

printf '<html>same race</html>\n' > "$T/race-same.html"
bash "$P" --title 'Identical Concurrent Export' "$T/race-same.html" > "$T/race-same-one.out" 2>/dev/null & p1=$!
bash "$P" --title 'Identical Concurrent Export' "$T/race-same.html" > "$T/race-same-two.out" 2>/dev/null & p2=$!
wait "$p1"; r1=$?; wait "$p2"; r2=$?
if [ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] \
  && [ "$(find "$ROOT" -maxdepth 1 -name 'Identical Concurrent Export*.html' -type f | wc -l | tr -d ' ')" = 1 ]; then
  ok "identical concurrent publishers resolve to one file"
else
  bad "identical concurrent idempotence"
fi

printf '# Notes\n' > "$T/notes.md"
printf '#!/bin/sh\nexit 4\n' > "$T/bin/artifact-url"
md="$(bash "$P" "$T/notes.md" 2>"$T/md.err")"
[ -f "$md" ] && [ ! -e "${md%.md}.txt" ] && grep -q 'sidecar deferred' "$T/md.err" \
  && ok "signed Markdown publishes without inventing a viewer link" || bad "Markdown missing-viewer behavior"

printf '#!/bin/sh\nexit 1\n' > "$T/bin/artifact-url"
printf '<html><title>No Viewer</title></html>\n' > "$T/no-viewer.html"
nv="$(bash "$P" "$T/no-viewer.html" 2>"$T/nv.err")"
[ -f "$nv" ] && [ ! -e "${nv%.html}.txt" ] && grep -q 'sidecar deferred' "$T/nv.err" \
  && ok "a missing viewer leaves the artifact intact and no invented sidecar" || bad "missing-viewer behavior"

ln -s "$ROOT" "$T/root-link"
printf "SC_ARTIFACTS_DIR='%s'\n" "$T/root-link" > "$T/symlink-paths.env"
if SC_PATHS_ENV="$T/symlink-paths.env" bash "$P" "$T/no-viewer.html" >"$T/out" 2>"$T/err"; then
  bad "a symlink artifacts root was accepted"
else
  ok "a symlink artifacts root is refused"
fi

mkdir -p "$T/source-real"; printf '<html><title>Linked Parent</title></html>\n' > "$T/source-real/page.html"
ln -s "$T/source-real" "$T/source-link"
expect_fail "a symlink in the source ancestry" bash "$P" "$T/source-link/page.html"
mkdir -p "$T/root-real/declared"; ln -s "$T/root-real" "$T/root-parent-link"
printf "SC_ARTIFACTS_DIR='%s'\n" "$T/root-parent-link/declared" > "$T/symlink-parent-paths.env"
if SC_PATHS_ENV="$T/symlink-parent-paths.env" bash "$P" "$T/no-viewer.html" >"$T/out" 2>"$T/err"; then
  bad "a symlink in the destination ancestry was accepted"
else
  ok "a symlink in the destination ancestry is refused"
fi

# the title cut, under the C locale launchd and hooks run in (2026-12-13)
if bash "$W/test/artifact-publish/sanitize-locale.sh" >"$T/locale.out" 2>&1; then
  ok "artifact_sanitize cuts on a character boundary in every locale"
else
  bad "artifact_sanitize locale cases: $(grep '^FAIL' "$T/locale.out" | head -3 | tr '\n' ';')"
fi

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
