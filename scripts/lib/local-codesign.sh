# shellcheck shell=bash
# scripts/lib/local-codesign.sh -- this Mac's own code-signing identity, and
# signing a bundle with it, for every locally built app whose privacy grant has
# to survive a rebuild.
#
# WHY A SHARED IDENTITY (2026-09-26). An ad-hoc signature's designated
# requirement is its cdhash, and TCC stores that requirement with the grant, so
# every rebuild of an ad-hoc app leaves System Settings showing the grant ON
# while macOS refuses the running binary. Measured twice on the personal Mac the same
# day: a local helper's Accessibility row held the 2026-09-23 build's cdhash
# while a newer build ran, and a menu-bar app rebuilt by tools-update from an
# outside input and signed ad hoc by that input's own build script (the
# retired photo pipeline's app) logged "Operation not permitted" on
# ~/Library/Messages at every run. A self-signed identity in the
# login keychain gives a requirement of the form
#   identifier "<bundle id>" and certificate leaf = H"<sha1>"
# which is the same for every build. The certificate is untrusted, which
# codesign accepts and TCC does not consult; Gatekeeper would reject it, which
# does not matter for local launchd agents that carry no quarantine.
#
# One identity per Mac, found by its common name, created once by whichever
# caller needs it first. The Apple Development identity in the keychain is
# deliberately not used: it belongs to another team, and a grant tied to it
# would be tied to someone else's account.
#
# Sourced by scripts/agentic-screens-install.sh (the one caller since the photo
# pipeline's signer was removed). Bash 3.2 compatible, since it runs under
# /bin/bash.
#
# Overrides, for the offline suite (test/code-signing/) only:
#   LCS_KEYCHAIN   the keychain holding the identity (login keychain)
#   LCS_SECURITY / LCS_CODESIGN / LCS_OPENSSL   the three tools
# A suite that moves the keychain but leaves `security` real could import an
# identity somewhere nobody asked for, so that shape is refused outright.

LCS_CN="system-config local code signing"
LCS_KEYCHAIN="${LCS_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
LCS_SECURITY="${LCS_SECURITY:-security}"
LCS_CODESIGN="${LCS_CODESIGN:-codesign}"
LCS_OPENSSL="${LCS_OPENSSL:-openssl}"
# Present only during a fresh Mac's first switch (scripts/bootstrap.sh): every
# keychain signature waits until bootstrap has given codesign the signing keys
# with the login password, so no "codesign wants to sign using key" dialog can
# hold the switch. On 2026-10-25 one went unanswered behind other windows for
# 300 s and left a locally signed app ad hoc, and the grant made to that copy
# died with the next switch. Bootstrap removes the file at its end in every case.
LCS_DEFER_FILE="${LCS_DEFER_FILE:-$HOME/.local/state/system-config/signing-deferred}"

lcs_deferred() { [ -f "$LCS_DEFER_FILE" ]; }

lcs_sandbox_ok() {
  [ "$LCS_SECURITY" = security ] || return 0
  if [ "$LCS_KEYCHAIN" != "$HOME/Library/Keychains/login.keychain-db" ]; then
    echo "local-codesign: refusing: LCS_KEYCHAIN is overridden but security is the real one" >&2
    return 1
  fi
  # A scratch HOME has no login keychain, and what the real `security` does
  # with an absent one is not something to find out by importing a key.
  if [ ! -f "$LCS_KEYCHAIN" ]; then
    echo "local-codesign: refusing: no login keychain at $LCS_KEYCHAIN, so no identity is looked up or made" >&2
    return 1
  fi
}

# The identity's SHA-1, upper case as `security` prints it, or nothing.
lcs_identity_sha1() {
  "$LCS_SECURITY" find-certificate -c "$LCS_CN" -Z "$LCS_KEYCHAIN" 2>/dev/null \
    | sed -nE 's/^SHA-1 hash: ([0-9A-F]+)$/\1/p' | head -n 1 || true
}

lcs_create_identity() {
  local tmp pass
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" RETURN
  chmod 700 "$tmp"
  "$LCS_OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 7300 \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -subj "/CN=$LCS_CN" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "basicConstraints=critical,CA:false" >/dev/null 2>&1 || return 1
  # The passphrase only protects a temporary p12 that is deleted on return;
  # after the import the key exists only inside the keychain.
  pass="$("$LCS_OPENSSL" rand -hex 16)"
  # -name: the private key's keychain label is the friendly name, so it is
  # LCS_CN rather than a random hex id, and bootstrap can grant codesign this
  # key alone (set-key-partition-list -l) without touching other apps' keys.
  "$LCS_OPENSSL" pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$LCS_CN" \
    -out "$tmp/id.p12" -passout "pass:$pass" >/dev/null 2>&1 || return 1
  # -T /usr/bin/codesign: codesign may use the key without a keychain prompt.
  "$LCS_SECURITY" import "$tmp/id.p12" -k "$LCS_KEYCHAIN" -P "$pass" -T /usr/bin/codesign >/dev/null 2>&1
}

# Prints the identity's SHA-1, creating the identity first when there is none;
# prints nothing when it can be neither found nor made (a locked keychain over
# SSH, a failed import).
lcs_ensure_identity() {
  lcs_sandbox_ok || return 0
  local sha1
  sha1="$(lcs_identity_sha1)"
  [ -n "$sha1" ] || { lcs_create_identity || true; sha1="$(lcs_identity_sha1)"; }
  printf '%s' "$sha1"
}

# lcs_sign <bundle> <identifier> <sha1> [codesign args...]: sign with the
# identity and accept the result only when the seal verifies strictly.
#
# SAID FIRST, AND BOUNDED (2026-10-07). Using a login-keychain key can raise
# macOS's "codesign wants to sign using key ... in your keychain" dialog
# (SecurityAgent): the `-T /usr/bin/codesign` given at import does not cover
# the partition list modern macOS also checks, and setting that needs the
# keychain password. The dialog can open behind other windows, and a switch
# sat 30+ minutes in this codesign on the work Mac that day with nothing in
# the terminal saying why. So one plain line on stderr names the app and
# what to do BEFORE the call (on stderr, because a caller's stdout may be
# parsed), and the call is bounded by LCS_SIGN_TIMEOUT (300 s): a
# dialog nobody answers costs one app its signature this run, never the
# switch. Returns 124 after a timeout, 75 while signing is deferred
# (LCS_DEFER_FILE). No probe runs first: nothing tells
# whether the key's ACL admits codesign without itself raising the dialog.
lcs_sign() {
  local bundle=$1 ident=$2 sha1=$3 name rc=0
  shift 3
  name="$(basename "$bundle" .app)"
  if lcs_deferred; then
    echo "  signing $name deferred to bootstrap's second switch (no keychain dialog during the first)" >&2
    return 75
  fi
  if ! command -v run_bounded >/dev/null 2>&1; then
    # shellcheck source=proc.sh
    . "$(dirname "${BASH_SOURCE[0]}")/proc.sh"
  fi
  echo "  signing $name with this Mac's local identity -- if macOS asks for keychain access (\"codesign wants to sign using key\"), enter the login password and choose Always Allow" >&2
  run_bounded "${LCS_SIGN_TIMEOUT:-300}" "$LCS_CODESIGN" --force --sign "$sha1" --keychain "$LCS_KEYCHAIN" \
    --identifier "$ident" --timestamp=none "$@" "$bundle" || rc=$?
  if [ "$rc" -eq 124 ]; then
    echo "  WARNING: codesign for $name waited ${LCS_SIGN_TIMEOUT:-300} s, almost certainly on an unanswered keychain dialog (it may be behind other windows) -- stopped; $name is not signed with the local identity this run" >&2
    return 124
  fi
  [ "$rc" -eq 0 ] && "$LCS_CODESIGN" --verify --strict "$bundle" >/dev/null 2>&1
}

# lcs_signed_with <bundle> <identifier> <sha1>: true when the bundle already
# carries exactly the requirement this identity gives it and still verifies,
# so a caller can leave it (and every grant keyed to it) alone.
lcs_signed_with() {
  local want have line found=0
  want="designated => identifier \"$2\" and certificate leaf = H\"$(printf '%s' "$3" | tr 'A-F' 'a-f')\""
  # Captured and compared line by line, not piped into `grep -q`: under a
  # caller's pipefail an early grep exit can SIGPIPE the writer and turn a
  # match into a failure.
  have="$("$LCS_CODESIGN" -d -r- "$1" 2>&1)" || return 1
  while IFS= read -r line; do [ "$line" = "$want" ] && found=1; done <<EOF
$have
EOF
  [ "$found" = 1 ] && "$LCS_CODESIGN" --verify --strict "$1" >/dev/null 2>&1
}
