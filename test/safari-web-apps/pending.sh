#!/usr/bin/env bash
# The `pending` items for the declared Safari web apps
# (sc.safariWebApps, set from the host layer and rendered as name<TAB>url<TAB>UUID
# <TAB>icon). Runs the REAL pending-setup.sh with a scratch HOME whose
# ~/Applications and LaunchServices records were written by the real
# scripts/safari-web-apps.sh, against a FIXTURE list (SAFARI_WEB_APPS_TSV):
# nothing for an app that will open, one item for a missing app and one for an
# app whose record no longer matches its bundle.
#
#   bash test/safari-web-apps/pending.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PS="$W/scripts/pending-setup.sh"
GEN="$W/scripts/safari-web-apps.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# The scripts copy the icon and never read it, so any file stands in for one;
# the real icons are the host layer's.
ICON="$T/fixture.icns"; printf 'not a real icon: a stand-in for one\n' > "$ICON"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

H="$T/home"
HASHES="$H/Library/Application Support/com.apple.LaunchServicesTemplateApp.dv/HashesV1"
U1=11111111-AAAA-4BBB-8CCC-000000000001
U2=22222222-AAAA-4BBB-8CCC-000000000002
TSV="$T/web-apps.tsv"
printf 'Present | App\thttps://example.com/present\t%s\t%s\nSecond\thttps://example.com/second\t%s\t%s\n' \
  "$U1" "$ICON" "$U2" "$ICON" > "$TSV"
HOME="$H" SAFARI_WEB_APPS_TEST=1 bash "$GEN" "$TSV" >/dev/null 2>&1

# The tailnet check is pointed at a plist that does not exist, so this suite
# never asks this Mac's real tailscaled anything.
pend() {
  HOME="$H" SAFARI_WEB_APPS_TSV="$1" PENDING_TAILSCALED_PLIST="$T/absent.plist" bash "$PS" 2>&1
  echo "rc=$?"
}
items() { grep -c '● Safari web app ' <<<"$1"; }

out=$(pend "$TSV")
[ "$(items "$out")" = 0 ] && ok "both written by the switch: no item" || bad "both written by the switch: no item ($(items "$out"))"
grep -q '^rc=0$' <<<"$out" && ok "exit 0" || bad "exit 0"

printf 'Missing - One\thttps://example.com/a?b=1&c=2#d\t%s\t%s\n' 33333333-AAAA-4BBB-8CCC-000000000003 "$ICON" >> "$TSV"
out=$(pend "$TSV")
[ "$(items "$out")" = 1 ] && ok "a declared app with no bundle: exactly one item" || bad "a declared app with no bundle: exactly one item ($(items "$out"))"
grep -q '"Missing - One" is not on this Mac' <<<"$out" && ok "... naming it" || bad "... naming it"
grep -qF 'nix-switch --no-update' <<<"$out" && ok "... with the switch as the remedy" || bad "... with the switch as the remedy"

rm -f "$HASHES/$U2.plist"
out=$(pend "$TSV")
grep -q '"Second" will not open' <<<"$out" && ok "a missing launch record: the will-not-open item" || bad "a missing launch record: the will-not-open item"

HOME="$H" SAFARI_WEB_APPS_TEST=1 bash "$GEN" "$TSV" >/dev/null 2>&1
printf '<!-- touched -->' >> "$H/Applications/Second.app/Contents/Info.plist"
out=$(pend "$TSV")
grep -q '"Second" will not open' <<<"$out" && ok "a bundle edited after its record: the will-not-open item" || bad "a bundle edited after its record: the will-not-open item"
grep -q '"Present | App"' <<<"$out" && bad "the untouched app: still no item" || ok "the untouched app: still no item"

printf 'Present | App\thttps://example.com/present\t%s\t%s\nNo Newline\thttps://example.com/last\t%s\t%s' \
  "$U1" "$ICON" 44444444-AAAA-4BBB-8CCC-000000000004 "$ICON" > "$T/nonl.tsv"
out=$(pend "$T/nonl.tsv")
grep -q '"No Newline" is not on this Mac' <<<"$out" && ok "a last line with no newline is still read" || bad "a last line with no newline is still read"

printf 'Carriage\thttps://example.com/crlf\r\n' > "$T/crlf.tsv"
out=$(pend "$T/crlf.tsv")
grep -q '"Carriage" is not on this Mac' <<<"$out" && ok "a CRLF line is read" || bad "a CRLF line is read"

: > "$T/empty.tsv"
out=$(pend "$T/empty.tsv")
[ "$(items "$out")" = 0 ] && ok "empty list: no item" || bad "empty list: no item"

out=$(pend "$T/absent.tsv")
[ "$(items "$out")" = 0 ] && ok "no list file: no item" || bad "no list file: no item"
grep -q 'absent.tsv' <<<"$out" && bad "no list file: no error line" || ok "no list file: no error line"
grep -q '^rc=0$' <<<"$out" && ok "no list file: exit 0" || bad "no list file: exit 0"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
