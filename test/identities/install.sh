#!/usr/bin/env bash
# scripts/identity-install.sh against scratch bundles, with `security`,
# `codesign` and `lsregister` as stubs that log their arguments: what is
# copied and signed, what is left alone, and that nothing is ever signed
# ad hoc or installed without this Mac's identity.
#
#   bash test/identities/install.sh
#
# Nothing here reads a keychain, signs a real app or writes /Applications.
# What a real signature gives is in test/code-signing's header.
# shellcheck disable=SC2015  # `cond && ok || bad`: ok cannot fail
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# The scratch "store" is read-only, like the real one.
T="$(mktemp -d)"; trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got [$2], want [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: [$3] is not in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: [$3] is in: $2" ;; *) ok "$1" ;; esac; }

S="$T/stub"; mkdir -p "$S" "$T/bin" "$T/home/Library/Keychains"
SHA=ABCDEF0123456789ABCDEF0123456789ABCDEF01
cat >"$T/bin/security" <<'STUB'
#!/usr/bin/env bash
printf 'security %s\n' "$*" >> "$STUB/calls"
case "$1" in
  find-certificate)
    [ -f "$STUB/identity" ] || { echo "security: not found" >&2; exit 44; }
    printf 'SHA-1 hash: %s\n' "$(cat "$STUB/identity")" ;;
  import) exit 1 ;;   # no identity can be made here: a test says so by removing the file
  *) exit 64 ;;
esac
STUB
cat >"$T/bin/openssl" <<'STUB'
#!/usr/bin/env bash
printf 'openssl %s\n' "$1" >> "$STUB/calls"
[ "$1" = rand ] && { echo 0123456789abcdef0123456789abcdef; exit 0; }
prev=""; for a in "$@"; do case "$prev" in -out|-keyout) : > "$a" ;; esac; prev=$a; done
STUB
# The signature is a file inside the bundle, "<identity or adhoc>|<identifier>",
# so it travels with a copy the way a real one does.
cat >"$T/bin/codesign" <<'STUB'
#!/usr/bin/env bash
printf 'codesign %s\n' "$*" >> "$STUB/calls"
for a in "$@"; do path=$a; done
sigf="$path/Contents/_sig"
case "$1" in
  --force)
    sign="" id=""; prev=""
    for a in "$@"; do
      case "$prev" in --sign) sign=$a ;; --identifier) id=$a ;; esac; prev=$a
    done
    [ -e "$STUB/sign-fails" ] && exit 1
    [ -e "$STUB/sign-hangs" ] && { sleep 30; exit 0; }
    printf '%s|%s' "$sign" "$id" > "$sigf" ;;
  --verify) [ -f "$sigf" ] ;;
  -d)
    s="$(cat "$sigf" 2>/dev/null)"
    case "$s" in
      adhoc*|"") echo '# designated => cdhash H"98518e3cdb73c005ab0ed0c10416928cf6ccaf2b"' ;;
      *) printf 'designated => identifier "%s" and certificate leaf = H"%s"\n' \
           "${s#*|}" "$(printf '%s' "${s%%|*}" | tr 'A-F' 'a-f')" ;;
    esac ;;
  *) exit 64 ;;
esac
STUB
cat >"$T/bin/lsregister" <<'STUB'
#!/bin/sh
printf 'lsregister %s\n' "$*" >> "$STUB/calls"
STUB
chmod +x "$T/bin/"*

# mv, which a test can make fail for the one move that puts a signed app in place.
mkdir -p "$T/mvbin"
cat >"$T/mvbin/mv" <<'STUB'
#!/bin/sh
case "$1" in */.staging.*/*) [ -e "$STUB/mv-fails" ] && { echo "mv: stubbed failure" >&2; exit 1; } ;; esac
exec /bin/mv "$@"
STUB
chmod +x "$T/mvbin/mv"

SRC="$T/src"; ROOT="$T/Applications/Fleet"
# built <key> <bundle id> <name> <content>: one app as the build leaves it,
# read-only like the store, and its row in the table.
built() {
  local app="$SRC/Applications/$3.app"
  [ ! -d "$app" ] || { chmod -R u+w "$app"; rm -rf "$app"; }
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  printf '#!/bin/sh\nexec "$@"\n' > "$app/Contents/MacOS/$3"; chmod 555 "$app/Contents/MacOS/$3"
  printf 'plist of %s\n' "$2" > "$app/Contents/Info.plist"
  printf '%s\n' "$4" > "$app/Contents/Resources/build-digest"
  chmod -R a-w "$app"
  printf '%s\t%s\t-\t%s\n' "$1" "$2" "$3" >> "$SRC/identities.tsv"
}
fresh_src() {
  [ ! -d "$SRC" ] || { chmod -R u+w "$SRC"; rm -rf "$SRC"; }
  mkdir -p "$SRC/Applications"
  built tmux org.example.fleet.tmux tmux "${1:-digest-1}"
  built claude org.example.fleet.claude "Claude Sessions" "${1:-digest-1}"
}
reset() { rm -f "$S"/calls "$S"/sign-fails "$S"/sign-hangs "$S"/mv-fails; : > "$S/calls"; printf '%s' "$SHA" > "$S/identity"; rm -f "$T/home/deferred"; }
calls() { cat "$S/calls"; }
sig() { cat "$1/Contents/_sig" 2>/dev/null; }
# run [args...]: the installer under /bin/bash 3.2 with every seam on scratch.
run() {
  OUT="$(env -i HOME="$T/home" PATH="$T/mvbin:/usr/bin:/bin:/usr/sbin:/sbin" STUB="$S" \
    LCS_SECURITY="$T/bin/security" LCS_CODESIGN="$T/bin/codesign" LCS_OPENSSL="$T/bin/openssl" \
    LCS_KEYCHAIN="$T/home/Library/Keychains/login.keychain-db" LCS_DEFER_FILE="$T/home/deferred" \
    LCS_SIGN_TIMEOUT="${SIGN_TIMEOUT:-20}" SC_PATHS_ENV="$T/none.env" SC_IDENTITIES_SRC="${SRC_ENV-$SRC}" \
    SC_IDENTITY_APP_ROOT="$ROOT" SC_IDENTITY_TCC_DB="$T/no-tcc.db" SC_IDENTITY_STATE_DIR="$T/home/state" \
    IDENTITY_LSREGISTER="$T/bin/lsregister" IDENTITY_BOOT_EPOCH="${BOOT:-0}" \
    /bin/bash "$W/scripts/identity-install.sh" "$@" 2>&1)"; RC=$?
}
never_adhoc() { if calls | grep -q -- '--sign -'; then bad "$1: something was signed ad hoc"; else ok "$1: nothing was signed ad hoc"; fi; }

echo "================ 1. nothing declared"
reset
SRC_ENV="" run
is "no table: exit 0" "$RC" 0
has "and it says the toggle is off" "$OUT" "none declared"
[ ! -e "$ROOT" ] && [ ! -s "$S/calls" ] && ok "nothing made, no tool called" || bad "it acted: $(calls | head -3)"

echo "================ 2. a first install"
reset; fresh_src
run
is "exit 0" "$RC" 0
for n in tmux "Claude Sessions"; do
  [ -x "$ROOT/$n.app/Contents/MacOS/$n" ] && ok "$n.app is installed, its executable named after it" || bad "$n.app is not installed: $OUT"
done
is "tmux.app is signed with this Mac's identity under its bundle id" "$(sig "$ROOT/tmux.app")" "$SHA|org.example.fleet.tmux"
is "a name with a space is signed the same way" "$(sig "$ROOT/Claude Sessions.app")" "$SHA|org.example.fleet.claude"
[ -w "$ROOT/tmux.app/Contents/Info.plist" ] && ok "the copy is writable (the store's files are not, and a signature is written in)" || bad "the copy is read-only"
calls | grep -q "^lsregister -f $ROOT/tmux.app" && ok "LaunchServices is told where the app is" || bad "no lsregister -f: $(calls | grep lsregister)"
has "the owner is told the new app holds no grant yet" "$OUT" "privacy grant"
calls | grep -q -- "--force .*/tmux.app$" && ok "the bundle is signed under its own name, which is what the keychain heads-up shows" || bad "signed under another name: $(calls | grep -- --force | head -1)"
never_adhoc "first install"
[ -z "$(find "$ROOT" -name '.staging.*' 2>/dev/null)" ] && ok "no staging folder is left" || bad "a staging folder is left"

echo "================ 3. unchanged content is not touched"
ino="$(/usr/bin/stat -f %i "$ROOT/tmux.app")"
reset
run
is "exit 0" "$RC" 0
is "it says so, in one line" "$OUT" "  Identity apps: 2 of 2 already current in $ROOT"
calls | grep -q -- "--force" && bad "something was signed again: $(calls | grep -- --force)" || ok "nothing is signed again"
is "the app is the same folder as before" "$(/usr/bin/stat -f %i "$ROOT/tmux.app")" "$ino"
[ ! -e "$ROOT/.replaced" ] && ok "nothing is moved aside" || bad ".replaced appeared"
run --check
is "--check: exit 0 when every app is current" "$RC" 0

echo "================ 4. a new build replaces the app and keeps the old copy"
reset; fresh_src digest-2
run --check
is "--check sees the change: exit 1" "$RC" 1
[ "$(/usr/bin/stat -f %i "$ROOT/tmux.app")" = "$ino" ] && ! calls | grep -q -- "--force" && ok "and changed nothing" || bad "--check acted"
reset
run
is "exit 0" "$RC" 0
is "the installed app is the new build" "$(cat "$ROOT/tmux.app/Contents/Resources/build-digest")" "digest-2"
is "signed like the old one, so its grants hold" "$(sig "$ROOT/tmux.app")" "$SHA|org.example.fleet.tmux"
old="$(find "$ROOT/.replaced" -maxdepth 1 -name '*.tmux.app' 2>/dev/null | head -n 1)"
[ -n "$old" ] && [ "$(cat "$old/Contents/Resources/build-digest")" = digest-1 ] \
  && ok "the old copy was moved aside whole, for a server still running inside it" || bad "no old copy under .replaced: $(ls -a "$ROOT/.replaced" 2>&1)"
is "  with its signature" "$(sig "$old")" "$SHA|org.example.fleet.tmux"
calls | grep -q "^lsregister -u $ROOT/.replaced/" && ok "  and LaunchServices is told it is not the app to offer" || bad "no lsregister -u"
has "the owner is told a running server keeps the old copy" "$OUT" "keeps it until it ends"
never_adhoc "update"

echo "================ 5. old copies go once the Mac has restarted"
reset
BOOT=1 run
[ -d "$old" ] && ok "a copy moved aside since the last start is kept" || bad "the copy was removed while something may still run from it"
BOOT=99999999999 run
[ ! -e "$ROOT/.replaced" ] && ok "after a restart the copies and their folder are removed" || bad ".replaced is still there: $(ls -a "$ROOT/.replaced")"

echo "================ 6. no identity: nothing installed, never ad hoc"
rm -rf "$ROOT"; reset; rm -f "$S/identity"; fresh_src
run
is "exit 75" "$RC" 75
has "a WARNING says why" "$OUT" "WARNING: Identity apps: no local signing identity"
[ ! -d "$ROOT/tmux.app" ] && ok "nothing is installed" || bad "an app was installed without the identity"
never_adhoc "no identity"
# ... and with an older, signed install in place it stays exactly as it was.
reset; fresh_src digest-1; run
reset; rm -f "$S/identity"; fresh_src digest-2
run
is "with an older install: exit 75" "$RC" 75
is "  and the old app stays" "$(cat "$ROOT/tmux.app/Contents/Resources/build-digest")" "digest-1"
is "  with its signature" "$(sig "$ROOT/tmux.app")" "$SHA|org.example.fleet.tmux"

echo "================ 7. a signature that fails or never comes"
reset; touch "$S/sign-fails"
run
is "codesign fails: exit 75" "$RC" 75
is "the old app stays" "$(cat "$ROOT/tmux.app/Contents/Resources/build-digest")" "digest-1"
[ -z "$(find "$ROOT" -name '.staging.*' 2>/dev/null)" ] && ok "the half-made copy is removed" || bad "a staging folder is left"
has "a WARNING names the app" "$OUT" "WARNING: Identity app tmux: signing"
never_adhoc "failed signature"
reset; touch "$S/sign-hangs"
SIGN_TIMEOUT=1 run
is "a keychain dialog nobody answers: exit 75" "$RC" 75
is "  and only the first app waited for it" "$(calls | grep -c -- '--force')" 1
is "  the old app stays" "$(cat "$ROOT/tmux.app/Contents/Resources/build-digest")" "digest-1"

echo "================ 8. bootstrap's first switch defers signing"
reset; touch "$T/home/deferred"
run
is "exit 0 (by design, the second switch signs)" "$RC" 0
has "it says deferred" "$OUT" "deferred"
calls | grep -q -- "--force" && bad "something was signed while deferred" || ok "nothing is signed"
is "the old app stays" "$(cat "$ROOT/tmux.app/Contents/Resources/build-digest")" "digest-1"

echo "================ 9. an installed app that lost this Mac's signature is replaced"
reset; fresh_src digest-1; run
printf 'adhoc|' > "$ROOT/tmux.app/Contents/_sig"
reset
run
is "exit 0" "$RC" 0
is "signed again with the identity" "$(sig "$ROOT/tmux.app")" "$SHA|org.example.fleet.tmux"

echo "================ 10. a renamed identity, and an app that is not ours"
mkdir -p "$ROOT/Other.app/Contents"   # no build-digest: somebody else's
reset
chmod -R u+w "$SRC"; rm -rf "$SRC"; mkdir -p "$SRC/Applications"
built tmux org.example.fleet.tmux "Panes" digest-3
run
is "exit 0" "$RC" 0
[ -d "$ROOT/Panes.app" ] && ok "the app under its new name is installed" || bad "Panes.app is missing"
[ ! -d "$ROOT/tmux.app" ] && [ -n "$(find "$ROOT/.replaced" -maxdepth 1 -name '*.tmux.app')" ] \
  && ok "the app under the old name is moved aside, so no two share a bundle id" || bad "tmux.app is still installed"
[ ! -d "$ROOT/Claude Sessions.app" ] && ok "an identity taken out of the table goes the same way" || bad "Claude Sessions.app is still installed"
[ -d "$ROOT/Other.app" ] && ok "an app this did not install is left alone" || bad "Other.app was moved"

echo "================ 11. signed with the hardened runtime"
# Without it the loader honours DYLD_INSERT_LIBRARIES for the app itself, and a
# library of somebody else's choosing would run under the app's grants.
reset; rm -rf "$ROOT" "$T/home/state"; fresh_src
run
n="$(calls | grep -c -- '--force .*--options runtime')"
is "every app is signed with --options runtime" "$n" 2

echo "================ 12. this Mac's signing certificate was made again"
# The rows in the privacy database were made for the old certificate: they
# still say allowed, and macOS refuses. The owner has to be told, and what was
# remembered about the app's grants must not outlive them.
SHA2=1111111111111111111111111111111111111111
mkdir -p "$T/home/state"
printf '1\n' > "$T/home/state/tmux.granted"; printf 'ok\t1700000000\t\n' > "$T/home/state/tmux.folders"
printf '1\n' > "$T/home/state/claude-ready"; printf '1700000000\tx\n' > "$T/home/state/tmux.runs"
reset; printf '%s' "$SHA2" > "$S/identity"
run
is "exit 0" "$RC" 0
is "the app is signed with the new certificate" "$(sig "$ROOT/tmux.app")" "$SHA2|org.example.fleet.tmux"
has "the owner is told every grant has to be made again" "$OUT" "every grant to tmux has to be made again"
hasnt "  and is not told the requirement is the same" "$OUT" "same bundle id and signing requirement"
[ ! -e "$T/home/state/tmux.granted" ] && [ ! -e "$T/home/state/tmux.folders" ] && [ ! -e "$T/home/state/claude-ready" ] \
  && ok "what was remembered about its grants is forgotten" || bad "a remembered grant outlived the certificate: $(ls "$T/home/state")"
[ ! -e "$T/home/state/tmux.runs" ] && ok "  and so is the last proof that the old copy ran" || bad "tmux.runs stayed"
reset; printf '%s' "$SHA2" > "$S/identity"; fresh_src digest-2
run
has "a new build under the same certificate: the requirement is said to be the same" "$OUT" "same bundle id and signing requirement"
hasnt "  and nothing is said about granting again" "$OUT" "made again"

echo "================ 13. the folder the apps go in must be the user's own"
reset; fresh_src
rm -rf "$T/elsewhere" "$T/LinkRoot"; mkdir -p "$T/elsewhere"; ln -s "$T/elsewhere" "$T/LinkRoot"
keep="$ROOT"; ROOT="$T/LinkRoot"; run; ROOT="$keep"
is "a link in place of the folder: refused" "$RC" 1
has "  with the reason" "$OUT" "is a link"
[ -z "$(ls -A "$T/elsewhere")" ] && ok "  and nothing is put where the link leads" || bad "something was installed through the link: $(ls -A "$T/elsewhere")"
calls | grep -q -- '--force' && bad "  something was signed" || ok "  and nothing is signed"
if [ -d /var/empty ] && [ ! -O /var/empty ]; then
  keep="$ROOT"; ROOT=/var/empty; run; ROOT="$keep"
  is "a folder that belongs to another user: refused" "$RC" 1
  has "  with the reason" "$OUT" "belongs to another user"
else
  echo "  SKIP  a folder of another user: /var/empty is not one here"
fi

echo "================ 14. the last move fails: the old app is put back"
reset; rm -rf "$ROOT"; fresh_src; run
reset; fresh_src digest-3; : > "$S/mv-fails"
run
is "exit 1" "$RC" 1
has "it says the old copy is back" "$OUT" "the copy that was there is back in place"
[ "$(cat "$ROOT/tmux.app/Contents/Resources/build-digest" 2>/dev/null)" = digest-1 ] && ok "the old app is where it was" || bad "tmux.app is missing or not the old one: $(ls "$ROOT")"
is "  still signed" "$(sig "$ROOT/tmux.app")" "$SHA|org.example.fleet.tmux"
[ -z "$(find "$ROOT" -name '.staging.*' 2>/dev/null)" ] && ok "  and no staging folder is left" || bad "a staging folder is left"
reset; run
is "the next run, with the move working, installs the new build" "$(cat "$ROOT/tmux.app/Contents/Resources/build-digest" 2>/dev/null)" digest-3

echo "================ 15. how it is called"
reset
run --help
is "--help: exit 0" "$RC" 0
has "  and its use" "$OUT" "Usage: identity-install"
[ ! -s "$S/calls" ] && ok "  and nothing else" || bad "--help acted"
run --nope
is "an unknown flag is refused" "$RC" 2

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
