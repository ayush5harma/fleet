#!/usr/bin/env bash
# The `ipa` installer kind (2026-11-11): an iOS app in Custom Apps, built for
# the Mac by Eider's command line at every changed .ipa (ipa-install-on-mac
# until 2026-12-27; Eider replaced that tool and carries the same installer).
#
#   bash test/installer-run-ipa/run-all.sh
#
# fetch-installers: a `file` .ipa entry is verified (a zip with
# Payload/<App>.app inside) and copied into the cache; a zip that is not an
# app archive is rejected. install-apps: `eider install` runs with --dest
# "$APPS_ROOT", the entry's ipa_args and the cached file, in that order; the
# tool is EIDER_BIN, else the copy inside "$APPS_ROOT/Eider.app", else PATH; the
# produced bundle (named with a leading U+200E, as WhatsApp's is) is recorded
# and the cache emptied; a running copy is not replaced and the .ipa stays
# cached; a missing tool fails without losing the .ipa.
#
# Everything is scratch: HOME, APPS_ROOT and the cache under a mktemp root, a
# stub eider that records its argv and creates the bundle, no
# network, no /Applications, no root.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
RUNNING_PID=""
cleanup() { [ -z "$RUNNING_PID" ] || kill "$RUNNING_PID" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }

APP=$'‎Fake.app'                     # the bundle name the stub produces
mkdir -p "$T/bin" "$T/home" "$T/apps" "$T/cache/ScratchHost" "$T/src" "$T/tmp"
REC="$T/home/.local/state/nix-app-installer/installed/ScratchHost__Fake.ipa"

# An .ipa over verify_download's 1 MB floor: random bytes do not compress.
make_ipa() {   # make_ipa <out> <payload dir name> [salt]
  local d="$T/build.$$"; rm -rf "$d"; mkdir -p "$d/$2/Fake.app"
  printf '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.fake.%s</string></dict></plist>\n' \
    "${3:-a}" > "$d/$2/Fake.app/Info.plist"
  head -c 1200000 /dev/urandom > "$d/$2/Fake.app/blob"
  rm -f "$1"; (cd "$d" && /usr/bin/zip -qr "$1" "$2"); rm -rf "$d"
}

# The stub: records argv one per line, makes "$DEST/<U+200E>Fake.app".
cat > "$T/bin/eider" <<EOS
#!/bin/bash
printf '%s\n' "\$@" > "$T/argv"
echo run >> "$T/runs"
dest=""; while [ \$# -gt 0 ]; do [ "\$1" = --dest ] && dest="\$2"; shift; done
mkdir -p "\$dest/$APP" && echo "Installed \$dest/$APP"
EOS
chmod +x "$T/bin/eider"

cat > "$T/manifest.json" <<EOF
{
  "apps": {
    "ScratchHost/Fake.ipa": {
      "path": "$T/src/Fake.ipa",
      "ipa_args": ["--mac-idiom"],
      "produces": ["\\u200eFake.app"]
    }
  },
  "unmanaged": { "common": { "leave": [] }, "ScratchHost": { "mode": "report", "leave": [] } }
}
EOF

fetch() {
  HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" \
    bash "$W/scripts/fetch-installers.sh" --no-manual --host ScratchHost --only ScratchHost/Fake.ipa \
    "$T/manifest.json" "$T/cache" 2>&1
}
install() {   # install [env assignments...]
  env HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" "$@" \
    bash "$W/scripts/install-apps.sh" --no-uninstall --manifest "$T/manifest.json" --host ScratchHost "$T/cache" 2>&1
}
runs() { wc -l < "$T/runs" 2>/dev/null | tr -d ' ' || echo 0; }

echo "================ fetch"
/usr/bin/zip -qj "$T/src/Fake.ipa" /etc/hosts 2>/dev/null
head -c 1200000 /dev/urandom > "$T/tmp/pad" && /usr/bin/zip -qj "$T/src/Fake.ipa" "$T/tmp/pad"
out=$(fetch)
says "a zip with no Payload/<App>.app is rejected" "$out" "no Payload/<App>.app in the .ipa"
[ ! -e "$T/cache/ScratchHost/Fake.ipa" ] && ok "  ...and nothing is cached" || bad "  ...a rejected .ipa was cached"
make_ipa "$T/src/Fake.ipa" Payload a
out=$(fetch)
[ -f "$T/cache/ScratchHost/Fake.ipa" ] && ok "a real .ipa is copied into the cache" || bad "a real .ipa was not cached: $out"
cmp -s "$T/src/Fake.ipa" "$T/cache/ScratchHost/Fake.ipa" && ok "  ...byte for byte, source left in place" || bad "  ...cache differs from the source"

echo "================ install"
out=$(install EIDER_BIN="$T/bin/eider")
want=$(printf '%s\n' install --dest "$T/apps" --mac-idiom "$T/cache/ScratchHost/Fake.ipa")
[ "$(cat "$T/argv" 2>/dev/null)" = "$want" ] && ok "eider install ran with --dest APPS_ROOT, ipa_args, the cached .ipa" \
  || bad "argv was: $(tr '\n' ' ' < "$T/argv" 2>/dev/null)"
[ -d "$T/apps/$APP" ] && ok "the bundle exists, U+200E and all" || bad "no bundle: $out"
grep -Fqx "app=$APP" "$REC" 2>/dev/null && ok "the install is recorded with its bundle" || bad "record: $(cat "$REC" 2>/dev/null)"
[ ! -e "$T/cache/ScratchHost/Fake.ipa" ] && ok "the cache is emptied after the install" || bad "the .ipa is still cached"

# (Same content twice is is_recorded's generic dedupe, which reads
# /Applications itself rather than APPS_ROOT, so a scratch root cannot show it.)

echo "================ a running copy is not replaced"
make_ipa "$T/cache/ScratchHost/Fake.ipa" Payload b      # new content: would install
# A copy of an Apple binary is killed at exec when run from another path, so
# the running "app" is compiled here; the name keeps the U+200E, which ps
# cannot print but argv carries.
printf '#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n' > "$T/tmp/s.c"
if ! cc -o "$T/apps/$APP/Fake" "$T/tmp/s.c" 2>/dev/null; then
  echo "  SKIP  no C compiler for the running-app case"
else
"$T/apps/$APP/Fake" & RUNNING_PID=$!
sleep 0.5
before=$(runs); out=$(install EIDER_BIN="$T/bin/eider")
says "it says the app is running" "$out" "is running; quit it and switch again"
[ "$(runs)" = "$before" ] && ok "  ...and the tool never ran" || bad "  ...the tool ran over a running app"
[ -f "$T/cache/ScratchHost/Fake.ipa" ] && ok "  ...and the .ipa stays cached for the next switch" || bad "  ...the .ipa was dropped"
kill "$RUNNING_PID" 2>/dev/null; wait "$RUNNING_PID" 2>/dev/null; RUNNING_PID=""
out=$(install EIDER_BIN="$T/bin/eider")
[ ! -e "$T/cache/ScratchHost/Fake.ipa" ] && ok "once it has quit, the new .ipa installs" || bad "not installed after quit: $out"
fi

echo "================ the copy inside Eider.app"
# No EIDER_BIN and nothing on PATH: the command line Eider.app carries is the
# one a switch finds, since activation runs before any shell profile.
mkdir -p "$T/apps/Eider.app/Contents/Resources/cli/bin"
cp "$T/bin/eider" "$T/apps/Eider.app/Contents/Resources/cli/bin/eider"
make_ipa "$T/cache/ScratchHost/Fake.ipa" Payload d
before=$(runs); out=$(install EIDER_BIN="" PATH="/usr/bin:/bin:/usr/sbin:/sbin")
[ "$(runs)" = "$((before+1))" ] && ok "Eider.app's own command line installs the .ipa" || bad "the bundled tool did not run: $out"
[ ! -e "$T/cache/ScratchHost/Fake.ipa" ] && ok "  ...and the cache is emptied" || bad "  ...the .ipa is still cached"
rm -rf "$T/apps/Eider.app"

echo "================ no tool"
make_ipa "$T/cache/ScratchHost/Fake.ipa" Payload c
out=$(install EIDER_BIN="" PATH="/usr/bin:/bin:/usr/sbin:/sbin")
says "a missing tool is named" "$out" "Eider is not installed"
says "  ...with where to get it" "$out" "github.com/ayush5harma/eider"
[ -f "$T/cache/ScratchHost/Fake.ipa" ] && ok "  ...and the .ipa stays cached" || bad "  ...the .ipa was dropped"

echo "================ a tool that fails"
# Eider refuses an option it does not know (one only the retired tool took,
# say) with a non-zero exit: the entry fails and the .ipa waits.
printf '#!/bin/bash\necho "Error: Unknown option" >&2\nexit 64\n' > "$T/bin/eider-refuses"; chmod +x "$T/bin/eider-refuses"
out=$(install EIDER_BIN="$T/bin/eider-refuses")
says "its message is shown" "$out" "Unknown option"
[ -f "$T/cache/ScratchHost/Fake.ipa" ] && ok "  ...and the .ipa stays cached" || bad "  ...the .ipa was dropped"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
