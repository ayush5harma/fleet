#!/usr/bin/env bash
# scripts/safari-web-apps.sh against scratch directories: the bundle it writes,
# the LaunchServices record that lets it launch, and when it rewrites either.
# SAFARI_WEB_APPS_TEST=1 skips the running check, lsregister and the Dock
# restart, so nothing here touches this Mac's LaunchServices or Dock. Whether
# such a bundle LAUNCHES is a live fact this suite cannot prove; the PR that
# added it records the launch of every declared app.
#
#   bash test/safari-web-apps/generate.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GEN="$W/scripts/safari-web-apps.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# The scripts copy the icon and never read it, so any file stands in for one;
# the real icons are the host layer's.
ICON="$T/fixture.icns"; printf 'not a real icon: a stand-in for one\n' > "$ICON"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

APPS="$T/Applications"; HASHES="$T/HashesV1"; LIST="$T/list.tsv"
U1=11111111-AAAA-4BBB-8CCC-000000000001
U2=22222222-AAAA-4BBB-8CCC-000000000002
U3=33333333-AAAA-4BBB-8CCC-000000000003
gen() {
  HOME="$T/home" SAFARI_WEB_APPS_TEST=1 SAFARI_WEB_APPS_DIR="$APPS" SAFARI_WEB_APPS_HASHES="$HASHES" \
    SAFARI_WEB_APPS_STAGE="$T/stage" bash "$GEN" "$@" 2>&1
  echo "rc=$?"
}
cdhash()  { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
rechash() { plutil -extract uniquehash raw "$1" 2>/dev/null | base64 -D | xxd -p | tr -d '\n'; }
key()     { plutil -extract "$2" raw "$1/Contents/Info.plist" 2>/dev/null; }
reckey()  { plutil -extract "$2" raw "$1" 2>/dev/null; }

printf 'Slack\thttps://example.com/one\t%s\t%s\nDash | Board\thttps://example.com/two?a=1&b=2#c\t%s\t%s\n' \
  "$U1" "$ICON" "$U2" "$ICON" > "$LIST"
out=$(gen "$LIST")
A1="$APPS/Slack.app"; A2="$APPS/Dash | Board.app"
R1="$HASHES/$U1.plist"; R2="$HASHES/$U2.plist"
{ [ -d "$A1" ] && [ -d "$A2" ]; } && ok "first run writes both bundles" || bad "first run writes both bundles"
{ grep -q "written: Slack" <<<"$out" && grep -q "written: Dash | Board" <<<"$out"; } && ok "... and says so" || bad "... and says so"
{ codesign --verify --strict "$A1" && codesign --verify --strict "$A2"; } && ok "... signed, seal intact (--strict)" || bad "... signed, seal intact (--strict)"
[ "$(key "$A1" CFBundleIdentifier)" = "com.apple.Safari.WebApp.$U1" ] && ok "... bundle id from the declared UUID" || bad "... bundle id from the declared UUID"
{ [ "$(key "$A1" LSTemplateApplicationParameters.CFBundleIdentifier)" = com.apple.Safari.WebApp ] \
  && [ "$(key "$A1" LSTemplateApplicationParameters.TemplateAppUUID)" = "$U1" ]; } \
  && ok "... a template instance of the Safari web app proxy" || bad "... a template instance of the Safari web app proxy"
[ "$(key "$A2" Manifest.start_url)" = "https://example.com/two?a=1&b=2#c" ] && ok "... start_url with & and # intact" || bad "... start_url with & and # intact"
[ "$(key "$A2" CFBundleName)" = "Dash | Board" ] && ok "... CFBundleName is the declared name" || bad "... CFBundleName is the declared name"
cmp -s "$ICON" "$A1/Contents/Resources/ApplicationIcon.icns" && ok "... the icon is the declared file" || bad "... the icon is the declared file"
{ [ -f "$R1" ] && [ -f "$R2" ]; } && ok "a trust record per UUID" || bad "a trust record per UUID"
{ [ "$(rechash "$R1")" = "$(cdhash "$A1")" ] && [ "$(rechash "$R2")" = "$(cdhash "$A2")" ]; } \
  && ok "... its uniquehash is the bundle CDHash" || bad "... its uniquehash is the bundle CDHash"
file "$R1" | grep -q "binary property list" && ok "... a binary plist, as Safari writes" || bad "... a binary plist, as Safari writes"
reckey "$R2" url | grep -qF "/Dash%20%7C%20Board.app/" && ok "... its url percent-encodes space and |" || bad "... its url percent-encodes space and |"
{ [ "$(reckey "$R1" proxyHostBundleIdentifier)" = com.apple.Safari.WebApp ] \
  && [ "$(reckey "$R1" signing-identifier)" = "com.apple.Safari.WebApp.$U1" ] \
  && [ "$(reckey "$R1" uuid)" = "$U1" ]; } && ok "... proxy, signing identifier and uuid" || bad "... proxy, signing identifier and uuid"
grep -q '^rc=0$' <<<"$out" && ok "exit 0" || bad "exit 0"
[ -z "$(ls -A "$T/stage" 2>/dev/null)" ] && ok "no staging left behind" || bad "no staging left behind"

ino1=$(stat -f %i "$A1"); rec1=$(stat -f %m "$R1")
sleep 1
out=$(gen "$LIST")
[ "$out" = "rc=0" ] && ok "second run: silent" || bad "second run: silent ($out)"
[ "$(stat -f %i "$A1")" = "$ino1" ] && ok "... the bundle is not rewritten" || bad "... the bundle is not rewritten"
[ "$(stat -f %m "$R1")" = "$rec1" ] && ok "... nor its record" || bad "... nor its record"

old=$(cdhash "$A1")
printf 'Slack\thttps://example.com/one-changed\t%s\t%s\n' "$U1" "$ICON" > "$T/changed.tsv"
out=$(gen "$T/changed.tsv")
{ grep -q "written: Slack" <<<"$out" && [ "$(key "$A1" Manifest.start_url)" = "https://example.com/one-changed" ]; } \
  && ok "a changed URL rewrites the bundle" || bad "a changed URL rewrites the bundle"
{ [ "$(cdhash "$A1")" != "$old" ] && [ "$(rechash "$R1")" = "$(cdhash "$A1")" ]; } \
  && ok "... with a new CDHash, and the record follows it" || bad "... with a new CDHash, and the record follows it"

rm -f "$R1"
ino1=$(stat -f %i "$A1")
gen "$T/changed.tsv" >/dev/null
[ "$(rechash "$R1")" = "$(cdhash "$A1")" ] && ok "a deleted record is written again" || bad "a deleted record is written again"
[ "$(stat -f %i "$A1")" = "$ino1" ] && ok "... without rewriting the bundle" || bad "... without rewriting the bundle"

printf '<!-- touched -->' >> "$A1/Contents/Info.plist"
out=$(gen "$T/changed.tsv")
{ grep -q "written: Slack" <<<"$out" && codesign --verify --strict "$A1"; } \
  && ok "a bundle edited after signing is rewritten (same stored CDHash, broken seal)" \
  || bad "a bundle edited after signing is rewritten (same stored CDHash, broken seal)"

check_mode=$(stat -f %Lp "$R1")
[ "$check_mode" = 644 ] && ok "a record is 0644, as Safari writes" || bad "a record is 0644, as Safari writes ($check_mode)"

# A native app at a declared name: never touched.
mkdir -p "$APPS/Native.app/Contents"
plutil -create xml1 "$APPS/Native.app/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string com.example.native "$APPS/Native.app/Contents/Info.plist"
printf 'Native\thttps://example.com/native\t%s\t%s\n' "$U3" "$ICON" > "$T/native.tsv"
out=$(gen "$T/native.tsv")
{ grep -q "Native.app is not a Safari web app (com.example.native); left alone" <<<"$out" \
  && [ "$(key "$APPS/Native.app" CFBundleIdentifier)" = com.example.native ] && [ ! -f "$HASHES/$U3.plist" ]; } \
  && ok "a native app at the name is left alone, with a note" || bad "a native app at the name is left alone, with a note"

# A web app made by hand under another UUID: rewritten, keeping its UUID.
HAND=44444444-AAAA-4BBB-8CCC-000000000004
printf 'Hand\thttps://example.com/hand\t%s\t%s\n' "$HAND" "$ICON" > "$T/hand-made.tsv"
gen "$T/hand-made.tsv" >/dev/null
printf 'Hand\thttps://example.com/hand-declared\t%s\t%s\n' "$U3" "$ICON" > "$T/hand.tsv"
out=$(gen "$T/hand.tsv")
{ [ "$(key "$APPS/Hand.app" LSTemplateApplicationParameters.TemplateAppUUID)" = "$HAND" ] \
  && [ "$(key "$APPS/Hand.app" Manifest.start_url)" = "https://example.com/hand-declared" ] \
  && [ "$(rechash "$HASHES/$HAND.plist")" = "$(cdhash "$APPS/Hand.app")" ] && [ ! -f "$HASHES/$U3.plist" ]; } \
  && ok "a hand-made web app keeps its own UUID (and logins) when rewritten" \
  || bad "a hand-made web app keeps its own UUID (and logins) when rewritten"
out=$(gen "$T/hand.tsv")
[ "$out" = "rc=0" ] && ok "... and the next run is silent" || bad "... and the next run is silent ($out)"

lower=$(tr 'A-F' 'a-f' <<<"$U2")
printf 'Bad/Name\thttps://example.com\t%s\t%s\n' "$U1" "$ICON" > "$T/bad.tsv"
printf 'Plain\thttp://example.com\t%s\t%s\n' "$U1" "$ICON" >> "$T/bad.tsv"
printf 'LowerId\thttps://example.com\t%s\t%s\n' "$lower" "$ICON" >> "$T/bad.tsv"
printf 'NoIcon\thttps://example.com\t%s\t%s\n' "$U2" "$T/absent.icns" >> "$T/bad.tsv"
printf 'Good\thttps://example.com/good\t%s\t%s' "$U3" "$ICON" >> "$T/bad.tsv"
out=$(gen "$T/bad.tsv")
grep -q "is not a file name" <<<"$out" && ok "a name with a slash is skipped" || bad "a name with a slash is skipped"
{ grep -q "Plain: the URL must be https" <<<"$out" && [ ! -e "$APPS/Plain.app" ]; } && ok "an http URL is skipped" || bad "an http URL is skipped"
grep -q "LowerId: .* is not an uppercase UUID" <<<"$out" && ok "a lowercase UUID is skipped" || bad "a lowercase UUID is skipped"
{ grep -q "NoIcon: icon .* is missing" <<<"$out" && [ ! -e "$APPS/NoIcon.app" ]; } && ok "a missing icon is skipped" || bad "a missing icon is skipped"
[ -d "$APPS/Good.app" ] && ok "... and the good last line, with no newline, is written" || bad "... and the good last line, with no newline, is written"
grep -q '^rc=0$' <<<"$out" && ok "... exit 0" || bad "... exit 0"

out=$(gen "$T/absent.tsv")
{ grep -q "no list at" <<<"$out" && grep -q '^rc=0$' <<<"$out"; } && ok "no list: one note, exit 0" || bad "no list: one note, exit 0"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
