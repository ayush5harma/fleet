#!/usr/bin/env bash
# shellcheck disable=SC2034  # TRUST_* and CURRENT_* are read by install-apps.sh
# The trust boundary of install-apps.sh (security review r3, H1 and H2,
# 2026-12-05). Sourced by install-apps.sh after scripts/lib/installers.sh; it
# reads that script's MANIFEST, CURRENT_DEST, INSTALLER_PREFIX, APPS_ROOT and
# calls its manifest_field, ensure_sudo and (when defined) bounded_capture.
#
# Two rules, both enforced before root acts on anything:
#
# 1. AUTHENTICITY (H2). A vendor installer (.pkg, .dmg, .iso, .zip) is
#    installed only when its manifest entry says how to authenticate it:
#      "team_id": "<10-char Apple Developer Team ID>"  -- the floating case
#          (always-latest URLs): every app copied out of a dmg/zip must pass
#          `codesign --verify --deep --strict` against an Apple-anchored
#          requirement naming that team, `spctl --assess --type execute`
#          (notarised Developer ID), and report that TeamIdentifier. One
#          thing --strict objects to is let through: Finder info on the
#          bundle's files (Google Chrome's own image carries it on every
#          file, 2026-12-31). It is outside the seal and no part of the
#          code, so such a bundle must pass the same check with only the
#          sideband test left out, and its copy must pass the full one once
#          the Finder info is removed (trust_app_strip_sideband); every
#          pkg (top-level or inside a dmg) must pass `pkgutil
#          --check-signature` as a Developer ID Installer of that team and
#          `spctl --assess --type install`.
#      "sha256": "<64 hex>" -- the pinned case: the exact bytes, checked on
#          the root-owned staged copy; nothing else is needed.
#      "trust": "github-digest" -- the floating case for a GitHub release
#          with no Developer ID (an ad-hoc signed app): only an entry whose
#          resolver is "github" may use it. Before root acts, the staged
#          copy's sha256 must equal the `digest` GitHub publishes for the
#          release's matching asset, which root reads from the releases API
#          itself (never from anything the user's fetch wrote); no digest,
#          no install. This authenticates the bytes as the repository
#          owner's upload, not as a notarised app.
#    An entry with none of these is REFUSED (fail closed; before this the
#    absence of both passed). The older per-role keys still work and win for their
#    role: "pkg_team_id" (an embedded pkg), "run_team_id" (a vendor installer
#    app that is RUN), "install_team_id" (the Parallels product app). A "run"
#    entry needs a team: a sha256 alone does not authenticate an app that was
#    extracted where the user can touch it. .xip (Xcode; the expanded bundle
#    is checked against Apple's own requirement by install_xip), .mas (the
#    App Store) and .ipa (installed AS THE USER) are outside this rule.
#
# 2. ROOT ACTS ONLY ON ROOT-OWNED BYTES (H1). The installer cache
#    (~/.cache/system-config/installers) is the user's. Before root reads an
#    installer to install it, the file is cloned into a fresh root-owned
#    directory under /private/var/tmp (root:wheel, not writable by the user)
#    and every check and the install itself use that copy, so no process of
#    the user can swap the bytes between the check and the use. A root run
#    (activation) stages every kind above; a user-shell run stages what it
#    hands to sudo (a pkg, and a pinned-only image whose embedded pkg would be
#    trusted by its hash alone); an embedded pkg on an image the user mounted
#    is staged on its own before it is verified. The .xip is not staged here
#    but by install_xip itself (xip_stage, since 2026-12-13): its four-byte
#    look and its expander run on a root-owned copy only, made by a
#    copy-on-write clone where the volume allows it, which trust_copy_in
#    below deliberately never is.
#
# The tools are parameters with production defaults so the suites can stub
# them (test/installer-trust); nothing sets them in production, and swapping
# one in a user's own shell gains nothing that user could not already do.

IT_CODESIGN="${IT_CODESIGN:-/usr/bin/codesign}"
IT_SPCTL="${IT_SPCTL:-/usr/sbin/spctl}"
IT_PKGUTIL="${IT_PKGUTIL:-/usr/sbin/pkgutil}"
IT_STAGE_PARENT="${IT_STAGE_PARENT:-/private/var/tmp}"
IT_CURL="${IT_CURL:-/usr/bin/curl}"
IT_XATTR="${IT_XATTR:-/usr/bin/xattr}"

TEAM_ID_RE='^[A-Z0-9]{10}$'
SHA256_RE='^[0-9a-fA-F]{64}$'
GH_REPO_RE='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'

# Per-install state, reset by trust_prepare for every installer.
TRUST_FILE=""        # the path the installer functions are given
TRUST_STAGE_DIR=""   # the root-owned directory holding it, when staged
CURRENT_TEAM=""      # the entry's validated team, empty when none
CURRENT_PINNED=0     # 1 = the entry's sha256 matched the staged bytes
TRUST_SIDEBAND=0     # 1 = the app last gated passed only without the sideband test

# trust_entry_team <dest>: the entry's team (team_id, else the first per-role
# key), printed only when well formed.
trust_entry_team() {
  local t
  t=$(manifest_field "$1" '.team_id // .pkg_team_id // .run_team_id // .install_team_id')
  [[ "$t" =~ $TEAM_ID_RE ]] && printf '%s\n' "$t"
  return 0
}

# trust_role_team <dest> <role key>: that role's own key, else the entry team.
trust_role_team() {
  local t
  t=$(manifest_field "$1" ".$2")
  if [ -n "$t" ]; then
    [[ "$t" =~ $TEAM_ID_RE ]] && printf '%s\n' "$t"
    return 0
  fi
  trust_entry_team "$1"
}

trust_entry_sha() {
  local s
  s=$(manifest_field "$1" '.sha256')
  [[ "$s" =~ $SHA256_RE ]] && printf '%s\n' "$s"
  return 0
}

# trust_entry_digest <dest>: "1" when the entry declares "trust":
# "github-digest" and is a well-formed GitHub release entry (resolver github,
# an owner/name repo, an asset regex); empty otherwise.
trust_entry_digest() {
  [ "$(manifest_field "$1" '.trust')" = github-digest ] || return 0
  [ "$(manifest_field "$1" '.resolver')" = github ] || return 0
  [[ "$(manifest_field "$1" '.repo')" =~ $GH_REPO_RE ]] || return 0
  [ -n "$(manifest_field "$1" '.asset')" ] || return 0
  echo 1
}

# trust_github_digest <dest>: the hex sha256 GitHub publishes as the `digest`
# of the newest release's first asset matching the entry's regex -- the same
# asset fetch-installers' resolve_github picks. Root asks the API itself:
# the cache, its stamps and anything else the user's fetch wrote are the
# user's to change. curl runs with an empty environment and -q (no proxy
# variables, no ~/.curlrc of the HOME a root activation still carries),
# https only, bounded. Unauthenticated on purpose: no token is read as root,
# and one call per install is far inside the 60-an-hour limit. A release
# published between the fetch and this read names other bytes: that is a
# mismatch, refused and retried at the next switch, never a pass.
trust_github_digest() {
  local repo re json d
  repo=$(manifest_field "$1" '.repo'); re=$(manifest_field "$1" '.asset')
  [[ "$repo" =~ $GH_REPO_RE ]] || return 1
  json=$(/usr/bin/env -i PATH=/usr/bin:/bin "$IT_CURL" -q -fsSL \
           --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 60 \
           -H 'Accept: application/vnd.github+json' \
           "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null) || return 1
  d=$(printf '%s' "$json" | jq -r --arg re "$re" \
        'first(.assets[]? | select(.name | test($re))) | (.digest // "")' 2>/dev/null) || return 1
  [[ "$d" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "${d#sha256:}"
}

# trust_kind <file>: "vendor" for the kinds rule 1 covers, else "exempt".
trust_kind() {
  case "$1" in
    *.pkg|*.dmg|*.iso|*.zip) echo vendor ;;
    *) echo exempt ;;
  esac
}

# trust_policy <dest> <file>: rule 1's precondition. A malformed team_id or
# sha256 is a refusal too: a typo must not read as "none declared, pinned by
# the other key".
trust_policy() {
  local dest="$1" file="$2" k v
  [ "$(trust_kind "$file")" = vendor ] || return 0
  for k in team_id pkg_team_id run_team_id install_team_id; do
    v=$(manifest_field "$dest" ".$k")
    if [ -n "$v" ] && ! [[ "$v" =~ $TEAM_ID_RE ]]; then
      echo "    ERROR: $dest: \"$k\" is not a ten-character Apple Developer Team ID; refusing to install it"
      return 1
    fi
  done
  v=$(manifest_field "$dest" '.sha256')
  if [ -n "$v" ] && ! [[ "$v" =~ $SHA256_RE ]]; then
    echo "    ERROR: $dest: \"sha256\" is not 64 hex digits; refusing to install it"
    return 1
  fi
  v=$(manifest_field "$dest" '.trust')
  if [ -n "$v" ] && [ "$v" != github-digest ]; then
    echo "    ERROR: $dest: \"trust\": \"$v\" is not a trust mode this installer knows (only \"github-digest\"); refusing to install it"
    return 1
  fi
  if [ "$v" = github-digest ] && [ -z "$(trust_entry_digest "$dest")" ]; then
    echo "    ERROR: $dest: \"trust\": \"github-digest\" needs a GitHub release entry (\"resolver\": \"github\", \"repo\" owner/name, \"asset\"); refusing to install it"
    return 1
  fi
  if [ -z "$(trust_entry_team "$dest")" ] && [ -z "$(trust_entry_sha "$dest")" ] && [ -z "$(trust_entry_digest "$dest")" ]; then
    echo "    ERROR: $dest declares neither \"team_id\" nor \"sha256\"; an installer nothing can authenticate is not installed"
    echo "      fix: add the vendor's Developer ID team (\`codesign -dv <App>.app\` prints TeamIdentifier) as \"team_id\", pin \"sha256\", or for a GitHub release set \"trust\": \"github-digest\""
    return 1
  fi
  if [ -n "$(manifest_field "$dest" '.run')" ] && [ -z "$(trust_role_team "$dest" run_team_id)" ]; then
    echo "    ERROR: $dest runs a vendor installer app (\"run\") but declares no team; add \"team_id\" (or \"run_team_id\")"
    return 1
  fi
  return 0
}

trust_is_root() { [ "${#INSTALLER_PREFIX[@]}" -eq 0 ]; }

# trust_mkstage <tag>: a fresh root-owned directory (0755, so the unprivileged
# verifiers can read it; nothing in it is writable by the user). Prints it.
trust_mkstage() {
  local d
  ensure_sudo >&2 || return 1
  d=$("${INSTALLER_PREFIX[@]}" /usr/bin/mktemp -d "$IT_STAGE_PARENT/install-apps-$1.XXXXXX" 2>/dev/null) || d=""
  [ -n "$d" ] || { echo "    ERROR: could not create a root-owned staging directory" >&2; return 1; }
  if ! "${INSTALLER_PREFIX[@]}" /usr/sbin/chown root:wheel "$d" \
     || ! "${INSTALLER_PREFIX[@]}" /bin/chmod 0755 "$d"; then
    "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$d"
    echo "    ERROR: could not secure the staging directory $d" >&2
    return 1
  fi
  printf '%s\n' "$d"
}

# trust_read_as_user <file>: the file's bytes on stdout, OPENED with the
# user's rights. The cache is the user's, so a name in it can be a symlink or
# a hard link to a file only root may read; root following it would copy that
# file into a world-readable stage (fresh-context review, 2026-12-05). A root
# run drops to the cache owner for the read; any other run is the user already.
trust_read_as_user() {
  if [ "$(id -u)" = 0 ] && [[ "${HOME_OWNER:-}" =~ ^[0-9]+$ ]] && [ "$HOME_OWNER" != 0 ]; then
    /usr/bin/sudo -n -u "#$HOME_OWNER" /bin/cat -- "$1"
  else
    /bin/cat -- "$1"
  fi
}

# trust_copy_in <src> <stage dir>: copy <src> into <stage dir>, read with the
# user's rights (trust_read_as_user) and written by root, then make the copy
# root's and read-only for everyone else. Prints the copy's path. A full copy,
# not a clone: `cp -c` as root would follow a link the user planted.
trust_copy_in() {
  local src="$1" d="$2" dst
  dst="$d/$(basename "$src")"
  if [ -L "$src" ] || ! [ -f "$src" ]; then
    echo "    ERROR: $(basename "$src") in the cache is not a regular file; not staged" >&2
    return 1
  fi
  # The source is opened by this (unprivileged, or dropped) side and handed
  # over as stdin; only the write into the root-owned stage runs as root.
  local rc
  trust_read_as_user "$src" | "${INSTALLER_PREFIX[@]}" /bin/sh -c 'umask 077; exec /bin/cat > "$1"' sh "$dst"
  rc=("${PIPESTATUS[@]}")
  if [ "${rc[0]}" -ne 0 ] || [ "${rc[1]}" -ne 0 ]; then
    echo "    ERROR: could not stage $(basename "$src") under root" >&2
    return 1
  fi
  if ! "${INSTALLER_PREFIX[@]}" /usr/sbin/chown root:wheel "$dst" \
     || ! "${INSTALLER_PREFIX[@]}" /bin/chmod 0644 "$dst"; then
    echo "    ERROR: could not secure the staged $(basename "$src")" >&2
    return 1
  fi
  printf '%s\n' "$dst"
}

trust_unstage() {
  [ -n "$TRUST_STAGE_DIR" ] || return 0
  case "$TRUST_STAGE_DIR" in
    "$IT_STAGE_PARENT"/install-apps-*) "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$TRUST_STAGE_DIR" ;;
  esac
  TRUST_STAGE_DIR=""
}

trust_sha_ok() {   # trust_sha_ok <file> <expected>
  local got
  got=$(/usr/bin/shasum -a 256 "$1" 2>/dev/null)
  got="${got%% *}"
  [ -n "$got" ] && [ "${got,,}" = "${2,,}" ]
}

# _trust_run <secs> <out> <cmd...>: bounded when install-apps' bounded_capture
# is there (an activation may not hang on a verify); 124 = it had to be killed.
_trust_run() {
  local secs="$1" out="$2"; shift 2
  if declare -F bounded_capture >/dev/null; then
    bounded_capture "$secs" 0.2 "$out" "$@"
  else
    "$@" >"$out" 2>&1 </dev/null
  fi
}

# trust_app_ok <bundle> <team>: rule 1 for an app. The designated
# requirement, not a bare verify: a self-signed certificate NAMED like the
# vendor's passes `codesign --verify` (test/installer-run-zip forges one).
# A verify that does not finish is a refusal. A bundle the full check refuses
# gets one more, with only the sideband test left out (--strict=symlinks):
# passing that means the seal and the team are right and what --strict found
# is data beside the files, which trust_app_strip_sideband settles on the copy.
trust_app_ok() {
  local app="$1" team="$2" out rc got name
  name=$(basename "$app")
  out=$(mktemp) || return 1
  _trust_run 300 "$out" "$IT_CODESIGN" --verify --deep --strict \
    -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$app"
  rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ]; then
    _trust_run 300 "$out" "$IT_CODESIGN" --verify --deep --strict=symlinks \
      -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$app"
    case $? in
      0) rc=0; TRUST_SIDEBAND=1
         echo "    $name carries data outside its signature; Finder info is removed from the copy, which must then pass the full check" ;;
      124) rc=124 ;;
    esac
  fi
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 124 ]; then echo "    ERROR: $name: signature check did not finish in 300 s; not installed"
    else echo "    ERROR: $name is not validly signed by Developer ID team $team (Apple-anchored, deep, strict); not installed"; fi
    rm -f "$out"; return 1
  fi
  _trust_run 120 "$out" "$IT_SPCTL" --assess --type execute -vv "$app"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "    ERROR: $name is not accepted by Gatekeeper (notarised Developer ID): $(head -1 "$out")"
    rm -f "$out"; return 1
  fi
  _trust_run 60 "$out" "$IT_CODESIGN" -dv --verbose=2 "$app" || true
  got=$(sed -n 's/^TeamIdentifier=//p' "$out" | head -1)
  rm -f "$out"
  if [ "$got" != "$team" ]; then
    echo "    ERROR: $name is signed by team '${got:-none}', expected $team; not installed"
    return 1
  fi
  echo "    Signature verified: $name, Developer ID team $team, notarised"
  return 0
}

# trust_pkg_ok <pkg> <team>: rule 1 for a pkg. pkgutil must name an
# Apple-issued distribution certificate whose leaf is a Developer ID Installer
# of exactly this team, and Gatekeeper must accept it for install.
trust_pkg_ok() {
  local pkg="$1" team="$2" out rc name
  name=$(basename "$pkg")
  out=$(mktemp) || return 1
  _trust_run 120 "$out" "$IT_PKGUTIL" --check-signature "$pkg"
  rc=$?
  if [ "$rc" -ne 0 ] \
     || ! grep -Fq 'Status: signed by a developer certificate issued by Apple for distribution' "$out" \
     || ! grep -Eq "^[[:space:]]*1\. Developer ID Installer: .* \($team\)\$" "$out"; then
    echo "    ERROR: $name is not signed by a Developer ID Installer certificate of team $team; not installed"
    rm -f "$out"; return 1
  fi
  _trust_run 120 "$out" "$IT_SPCTL" --assess --type install -vv "$pkg"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "    ERROR: $name is not accepted by Gatekeeper for install (notarised Developer ID): $(head -1 "$out")"
    rm -f "$out"; return 1
  fi
  rm -f "$out"
  echo "    Signature verified: $name, Developer ID Installer team $team, notarised"
  return 0
}

# trust_prepare <dest> <cached file>: rule 1's precondition, then rule 2's
# staging, then the sha256 pin (the manifest's, else GitHub's digest for a
# "github-digest" entry; a manifest pin wins, as it does in the fetch). Sets TRUST_FILE (what to install),
# TRUST_STAGE_DIR, CURRENT_TEAM and CURRENT_PINNED. Returns 1 = refused (the
# caller counts it failed and keeps the cached file).
trust_prepare() {
  local dest="$1" file="$2" sha stage=0 staged
  TRUST_FILE="$file"; TRUST_STAGE_DIR=""; CURRENT_TEAM=""; CURRENT_PINNED=0
  [ "$(trust_kind "$file")" = vendor ] || return 0
  trust_policy "$dest" "$file" || return 1
  CURRENT_TEAM=$(trust_entry_team "$dest")
  sha=$(trust_entry_sha "$dest")
  if trust_is_root; then
    stage=1
  else
    case "$file" in
      *.pkg) stage=1 ;;
      *.dmg|*.iso) [ -n "$CURRENT_TEAM" ] || stage=1 ;;
    esac
  fi
  if [ "$stage" -eq 1 ]; then
    TRUST_STAGE_DIR=$(trust_mkstage src) || { TRUST_STAGE_DIR=""; return 1; }
    staged=$(trust_copy_in "$file" "$TRUST_STAGE_DIR") || { trust_unstage; return 1; }
    TRUST_FILE="$staged"
  fi
  if [ -n "$sha" ]; then
    if ! trust_sha_ok "$TRUST_FILE" "$sha"; then
      echo "    ERROR: $(basename "$file") does not match its pinned sha256; not installed"
      trust_unstage; return 1
    fi
    CURRENT_PINNED=1
  elif [ -n "$(trust_entry_digest "$dest")" ]; then
    if ! sha=$(trust_github_digest "$dest"); then
      echo "    ERROR: $(basename "$file"): GitHub gave no sha256 digest for the release asset (API unreachable, no matching asset, or an asset uploaded before GitHub computed digests); not installed"
      trust_unstage; return 1
    fi
    if ! trust_sha_ok "$TRUST_FILE" "$sha"; then
      echo "    ERROR: $(basename "$file") does not match the digest GitHub publishes for the newest release asset ($sha); not installed"
      trust_unstage; return 1
    fi
    echo "    Digest verified: $(basename "$file") is the GitHub release asset (sha256 $sha)"
    CURRENT_PINNED=1
  fi
  if [[ "$file" == *.pkg ]] && [ "$CURRENT_PINNED" -eq 0 ]; then
    trust_pkg_ok "$TRUST_FILE" "$CURRENT_TEAM" || { trust_unstage; return 1; }
  fi
  return 0
}

# trust_app_gate <bundle>: rule 1 for an app about to be copied into
# /Applications. Pinned bytes need no signature; a team is checked; anything
# else never reaches here (trust_prepare refused it).
trust_app_gate() {
  TRUST_SIDEBAND=0
  if [ -n "$CURRENT_TEAM" ]; then trust_app_ok "$1" "$CURRENT_TEAM"; return; fi
  [ "$CURRENT_PINNED" -eq 1 ] && return 0
  echo "    ERROR: $(basename "$1"): no team and no pinned sha256 for $CURRENT_DEST; not installed"
  return 1
}

# trust_app_strip_sideband <staged copy>: the other half of the Finder-info
# allowance in trust_app_ok, for the copy about to be moved into place.
# Finder info is removed from every file (-s: from a link itself, never from
# what it points to), then the copy must pass the full strict check. So a
# resource fork, or anything else --strict refuses, still stops the install.
trust_app_strip_sideband() {
  local app="$1" out rc name
  [ "$TRUST_SIDEBAND" -eq 1 ] || return 0
  name=$(basename "$CURRENT_DEST")
  "$IT_XATTR" -rsd com.apple.FinderInfo "$app" 2>/dev/null || true
  out=$(mktemp) || return 1
  _trust_run 300 "$out" "$IT_CODESIGN" --verify --deep --strict \
    -R="anchor apple generic and certificate leaf[subject.OU] = \"$CURRENT_TEAM\"" "$app"
  rc=$?
  rm -f "$out"
  if [ "$rc" -eq 124 ]; then
    echo "    ERROR: $name: signature check of the copy did not finish in 300 s; not installed"
    return 1
  fi
  if [ "$rc" -ne 0 ]; then
    echo "    ERROR: the app from $name still carries data outside its signature with its Finder info removed; not installed"
    return 1
  fi
  return 0
}

# trust_embedded_pkg <pkg> <image is root-staged: 0|1>: rule 1 and 2 for a
# pkg found inside a disk image. On an image root staged and mounted the
# bytes are immutable; on one a user-shell run mounted they are not, so the
# pkg is staged on its own first. Sets TRUST_EMBEDDED to the path to hand to
# installer(8) -- a global, not stdout: the stage it records must outlive the
# call, which a command substitution's subshell would not.
TRUST_EMBEDDED=""
trust_embedded_pkg() {
  local pkg="$1" image_root="$2" team d staged
  TRUST_EMBEDDED=""
  team=$(trust_role_team "$CURRENT_DEST" pkg_team_id)
  staged="$pkg"
  if [ "$image_root" != 1 ]; then
    d=$(trust_mkstage pkg) || return 1
    TRUST_EXTRA_STAGES+=("$d")
    staged=$(trust_copy_in "$pkg" "$d") || return 1
  fi
  if [ -n "$team" ]; then
    trust_pkg_ok "$staged" "$team" || return 1
  elif [ "$CURRENT_PINNED" -eq 1 ] && [ "$image_root" = 1 ]; then
    :   # the whole image matched its pin and root mounted it
  else
    echo "    ERROR: $(basename "$pkg"): an embedded pkg needs a team (or a pinned image staged under root); not installed"
    return 1
  fi
  TRUST_EMBEDDED="$staged"
}
TRUST_EXTRA_STAGES=()
trust_unstage_extra() {
  local d
  for d in ${TRUST_EXTRA_STAGES[@]+"${TRUST_EXTRA_STAGES[@]}"}; do
    case "$d" in "$IT_STAGE_PARENT"/install-apps-*) "${INSTALLER_PREFIX[@]}" /bin/rm -rf "$d" ;; esac
  done
  TRUST_EXTRA_STAGES=()
}

# ── Records root may act on ────────────────────────────────────────────────
# safe_app_rel <name>: an /Applications-relative bundle path a record may name:
# relative, ending in .app, no empty, "." or ".." component, no component
# starting with "." (the staging and swap names), no control characters.
# Records and registry rows that fail this are ignored with a warning.
safe_app_rel() {
  local n="$1" c rest
  case "$n" in ''|/*|*//*|*/) return 1 ;; esac
  [[ "$n" == *.app ]] || return 1
  # ASCII controls only, by bytes: [[:cntrl:]] under some locales also takes
  # the UTF-8 continuation bytes of a name such as WhatsApp's, which starts
  # with an invisible U+200E (test/installer-run-ipa).
  [ "$n" = "$(printf '%s' "$n" | LC_ALL=C tr -d '\001-\037\177')" ] || return 1
  rest="$n"
  while [ -n "$rest" ]; do
    c="${rest%%/*}"
    case "$c" in ''|.*) return 1 ;; esac
    [ "$c" = "$rest" ] && break
    rest="${rest#*/}"
  done
  return 0
}

# app_path_unlinked <name>: no symlink between $APPS_ROOT and the bundle, the
# bundle included, so a move or delete of $APPS_ROOT/<name> stays inside it.
app_path_unlinked() {
  local p="$APPS_ROOT" rest="$1" c
  while [ -n "$rest" ]; do
    c="${rest%%/*}"
    p="$p/$c"
    [ -L "$p" ] && return 1
    [ "$c" = "$rest" ] && break
    rest="${rest#*/}"
  done
  return 0
}
