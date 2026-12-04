#!/usr/bin/env bash
# `archive-conversation --artifacts-from <dir>`: the importer for the pages the
# backfill CANNOT copy, because the Artifact call's recorded file_path no
# longer exists (a scratchpad a reboot wiped, a worktree since removed). A
# session downloads those pages into one directory and this files them.
#
# The property that matters is that an imported page is indistinguishable from
# a hooked one: the same scripts/lib/artifacts.sh name, the same sidecar. It is
# run by hand, possibly twice, so it must also be idempotent and must never
# rewrite a page Drive has already synced.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AC="$W/scripts/archive-conversation.sh"
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$(mktemp -d /private/tmp/archive-artifacts-test.XXXXXX)"; trap 'rm -rf "$T"' EXIT
ab_setup "$T"

IN="$T/inbox"; mkdir -p "$IN"
day() { /usr/bin/stat -f %Sm -t %Y-%m-%d "$1"; }

echo "== a page with its own <title> is named by it =="
ab_html "$IN/downloaded-thing.html" "Recovered Fleet Report"
ab_run "$AC" --artifacts-from "$IN" > "$T/out1" 2>&1
if [ -f "$ARTS/Recovered Fleet Report ($(day "$IN/downloaded-thing.html")).html" ]; then
  ok "\"<Title> (<date>).html\", not the download's own file name"
else bad "\"<Title> (<date>).html\" (got: $(/usr/bin/find "$ARTS" -maxdepth 1 -type f -exec basename {} \;))"; fi
if grep -q '1 file(s) seen, 1 copied' "$T/out1"; then
  ok "the caller retains export counters outside a subshell"
else bad "the export counters were lost"; fi

echo
echo "== a page WITHOUT a <title> falls back to the fast model =="
printf '<!doctype html><html><body><p>no title element here</p></body></html>\n' > "$IN/untitled.html"
ab_run "$AC" --artifacts-from "$IN" > "$T/out2" 2>&1
if [ -f "$ARTS/Fixture Topic Title ($(day "$IN/untitled.html")).html" ]; then
  ok "the titler named it"
else bad "the titler named it (got: $(/usr/bin/find "$ARTS" -maxdepth 1 -type f -exec basename {} \;))"; fi

echo
echo "== IDEMPOTENT: a second run copies nothing and rewrites nothing =="
target="$ARTS/Recovered Fleet Report ($(day "$IN/downloaded-thing.html")).html"
before="$(/usr/bin/stat -f %m "$target")"
sleep 1
ab_run "$AC" --artifacts-from "$IN" > "$T/out3" 2>&1
is "the file was not rewritten (same mtime)" "$(/usr/bin/stat -f %m "$target")" "$before"
if grep -q 'unchanged' "$T/out3"; then ok "it reports the page as unchanged"; else bad "it reports the page as unchanged"; fi
is "still two artifacts, not four" \
   "$(/usr/bin/find "$ARTS" -maxdepth 1 -name '*.html' -type f | wc -l | tr -d ' ')" "2"

echo
echo "== a CHANGED page of the same title gets a collision-safe copy =="
ab_html "$IN/downloaded-thing.html" "Recovered Fleet Report"
printf '<!-- revised -->\n' >> "$IN/downloaded-thing.html"
ab_run "$AC" --artifacts-from "$IN" > "$T/out4" 2>&1
changed="$ARTS/Recovered Fleet Report ($(day "$IN/downloaded-thing.html")) (2).html"
if cmp -s "$IN/downloaded-thing.html" "$changed" && ! cmp -s "$IN/downloaded-thing.html" "$target"; then
  ok "the new copy is numbered and the prior publication is not overwritten"
else bad "the collision-safe copy"; fi

echo
echo "== an unrelated existing target is left alone =="
target="$ARTS/Recovered Fleet Report ($(day "$IN/downloaded-thing.html")).html"
printf '<!doctype html><html><head><title>Recovered Fleet Report</title></head><body>NEWER</body></html>\n' > "$target"
/usr/bin/touch -t "$(/bin/date -r "$(( $(/bin/date +%s) + 3600 ))" '+%Y%m%d%H%M.%S')" "$target"
ab_run "$AC" --artifacts-from "$IN" > "$T/outn" 2>&1
if grep -q 'NEWER' "$target"; then ok "the newer copy survived"; else bad "the newer copy survived"; fi
if [ "$(find "$ARTS" -maxdepth 1 -name 'Recovered Fleet Report*.html' -type f | wc -l | tr -d ' ')" = 2 ]; then
  ok "the importer reuses the identical numbered copy instead of creating another"
else bad "the importer created another collision copy"; fi
# Put the target back in step with the source for the sections below.
cp "$IN/downloaded-thing.html" "$target"

echo
echo "== the viewer-link sidecar is written when the account has a viewer =="
# artifact-url prints setup steps rather than a URL until DRIVE_VIEWER_URL_* is
# in secrets, and the hook's viewer_link gates on the http prefix for exactly
# that reason -- so both branches are exercised here.
is "no sidecar while no viewer is deployed" \
   "$(/usr/bin/find "$ARTS" -maxdepth 1 -name '*.txt' -type f | wc -l | tr -d ' ')" "0"
cat > "$H/.local/bin/artifact-url" <<'STUB'
#!/usr/bin/env bash
printf 'https://script.google.com/macros/s/fixture/exec?id=fixture&s=signed\n'
STUB
chmod +x "$H/.local/bin/artifact-url"
ab_run "$AC" --artifacts-from "$IN" > "$T/out5" 2>&1
is "a sidecar per artifact now" \
   "$(/usr/bin/find "$ARTS" -maxdepth 1 -name '*.txt' -type f | wc -l | tr -d ' ')" "2"
side="$ARTS/Recovered Fleet Report ($(day "$IN/downloaded-thing.html")).txt"
if [ -f "$side" ] && grep -q '^https://' "$side"; then
  ok "it is \"<Title> (<date>).txt\" holding one https line"
else bad "it is \"<Title> (<date>).txt\" holding one https line"; fi

echo
echo "== a supplemental data artifact is preserved without a fake viewer link =="
printf 'metric,value\nrequests,42\n' > "$IN/API Metrics.csv"
ab_run "$AC" --artifacts-from "$IN" > "$T/out-data" 2>&1
data="$ARTS/API Metrics ($(day "$IN/API Metrics.csv")).csv"
if [ -f "$data" ] && [ ! -e "${data%.csv}.txt" ]; then
  ok "the CSV is published at the root and gets no Apps Script sidecar"
else bad "the supplemental CSV publication"; fi

echo
echo "== --dry-run writes nothing =="
ab_html "$IN/third.html" "Third Recovered Page"
ab_run "$AC" --artifacts-from "$IN" --dry-run > "$T/out6" 2>&1
is "still four artifacts" \
   "$(/usr/bin/find "$ARTS" -maxdepth 1 -type f ! -name '*.txt' | wc -l | tr -d ' ')" "4"
if grep -q 'would import' "$T/out6"; then ok "it says what it would do"; else bad "it says what it would do"; fi

echo
echo "== a directory with nothing importable says so =="
mkdir -p "$T/emptyin"
ab_run "$AC" --artifacts-from "$T/emptyin" > "$T/out7" 2>&1
if grep -q 'no supported artifact' "$T/out7"; then ok "it reports an empty directory"; else bad "it reports an empty directory"; fi

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
