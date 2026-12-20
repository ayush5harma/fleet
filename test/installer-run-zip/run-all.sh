#!/usr/bin/env bash
# A zip entry that declares "run" + "run_team_id" (2026-10-07)
# must never execute the extracted installer as root unless it is validly
# signed by that Developer ID team. Both refusals are checked by effect: the
# fake installer would write a marker file, and the marker must not exist.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0; skipped=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1"; }

mkdir -p "$T/home" "$T/cache/common" "$T/src/Fake_installer.app/Contents/MacOS"
cat > "$T/src/Fake_installer.app/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Fake_installer</string>
<key>CFBundleIdentifier</key><string>test.fake.installer</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PL
cat > "$T/src/Fake_installer.app/Contents/MacOS/Fake_installer" <<EOS
#!/bin/sh
touch "$T/ran"
EOS
chmod +x "$T/src/Fake_installer.app/Contents/MacOS/Fake_installer"

cat > "$T/manifest.json" <<'EOF2'
{
  "apps": {
    "common/Fake.zip": {
      "produces": ["Fake.app"],
      "run": "Fake_installer.app",
      "run_args": ["--quiet"],
      "run_team_id": "QED4VVPZWA"
    }
  },
  "unmanaged": { "common": { "leave": [] }, "testhost": { "mode": "report", "leave": [] } }
}
EOF2

run_case() {
  rm -f "$T/ran" "$T/cache/common/Fake.zip"
  (cd "$T/src" && /usr/bin/ditto -c -k --keepParent Fake_installer.app "$T/cache/common/Fake.zip")
  HOME="$T/home" bash "$ROOT/scripts/install-apps.sh" --no-uninstall \
    --manifest "$T/manifest.json" --host testhost "$T/cache" > "$T/out" 2>&1 || true
}

# The staging step escalates first (ensure_sudo), so the cases need root or a
# cached/passwordless sudo. Without either the refusals cannot be reached.
if [ "$(id -u)" -ne 0 ] && ! sudo -n true 2>/dev/null; then
  printf 'SKIP: needs root or passwordless sudo (the installer is staged under root before it is verified)\n'
  exit 77
fi

REFUSED='failed code-signature verification (valid seal, Apple-anchored, team QED4VVPZWA); not running it as root'
stage_leak() { { /bin/ls -d /private/var/tmp/install-apps.* 2>/dev/null || true; } | wc -l | tr -d ' '; }
leak0=$(stage_leak)

# 1. Unsigned: refused.
run_case
if grep -Fq "$REFUSED" "$T/out" && [ ! -e "$T/ran" ]; then ok; else bad "unsigned installer was not refused"; cat "$T/out"; fi

# 2. Ad-hoc signed (valid seal, no certificate): refused.
/usr/bin/codesign --force --sign - "$T/src/Fake_installer.app" 2>/dev/null
run_case
if grep -Fq "$REFUSED" "$T/out" && [ ! -e "$T/ran" ]; then ok; else bad "ad-hoc signed installer was not refused"; cat "$T/out"; fi

# 3. Self-signed certificate carrying Logitech's exact name AND team OU: a
# bare `codesign --verify` accepts it; the Apple-anchored requirement must not.
CN="Developer ID Application: Logitech Inc. (QED4VVPZWA)"
KC="$T/forge.keychain-db"
forged=0
if /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
     -keyout "$T/forge.key" -out "$T/forge.crt" \
     -subj "/CN=$CN/OU=QED4VVPZWA/O=Logitech Inc." \
     -addext "keyUsage=critical,digitalSignature" \
     -addext "extendedKeyUsage=critical,codeSigning" >/dev/null 2>&1 \
   && /usr/bin/openssl pkcs12 -export -inkey "$T/forge.key" -in "$T/forge.crt" \
     -out "$T/forge.p12" -passout pass:x >/dev/null 2>&1 \
   && security create-keychain -p x "$KC" >/dev/null 2>&1 \
   && security set-keychain-settings "$KC" >/dev/null 2>&1 \
   && security unlock-keychain -p x "$KC" >/dev/null 2>&1 \
   && security import "$T/forge.p12" -k "$KC" -P x -T /usr/bin/codesign >/dev/null 2>&1 \
   && security set-key-partition-list -S apple-tool:,apple: -s -k x "$KC" >/dev/null 2>&1 \
   && /usr/bin/codesign --force --keychain "$KC" --sign "$CN" "$T/src/Fake_installer.app" >/dev/null 2>&1; then
  forged=1
fi
if [ "$forged" -eq 1 ]; then
  # Precondition: the forgery really does pass a plain verify.
  if /usr/bin/codesign --verify --deep --strict "$T/src/Fake_installer.app" >/dev/null 2>&1; then
    run_case
    if grep -Fq "$REFUSED" "$T/out" && [ ! -e "$T/ran" ]; then ok; else bad "self-signed look-alike installer was not refused"; cat "$T/out"; fi
  else
    printf 'SKIP case 3: the forged app does not pass a plain verify here, so it proves nothing\n'; skipped=1
  fi
  security delete-keychain "$KC" >/dev/null 2>&1 || true
else
  printf 'SKIP case 3: could not create a self-signed code-signing identity in a scratch keychain\n'; skipped=1
  security delete-keychain "$KC" >/dev/null 2>&1 || true
fi

# 4. Whatever the outcome, no staging directory is left behind.
if [ "$(stage_leak)" = "$leak0" ]; then ok; else bad "a root staging directory was left in /private/var/tmp"; fi

printf '%d passed, %d failed\n' "$pass" "$fail"
# Case 3 (the forged installer must be refused) is the one that matters most: when it
# could not run the suite proved less than it says, so it exits 77 (a failure still wins).
[ "$fail" -eq 0 ] || exit 1
[ "$skipped" -eq 0 ] || exit 77
