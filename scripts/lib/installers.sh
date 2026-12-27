#!/usr/bin/env bash
# Shared helpers for the installer pipeline (fetch-installers.sh downloads,
# install-apps.sh installs). Source via:
#   . "$(dirname "$0")/lib/installers.sh"
# (same resolution precedent as scripts/lib/secrets.sh — see its header.)

# What both scripts say about an entry or a cached file ending in `.ipa`.
# From 2026-11-11 to 2026-12-27 such an entry was built for the Mac by
# ipa-install-on-mac, a flake input. Eider replaced that tool and is an app
# with a library, bundle names and updates of its own, so an app list that
# drove its installer would fight it (a review on 2026-12-27 found the names
# differ and that it will not replace a bundle it did not install). iOS apps
# on a Mac are Eider's; the app list no longer has the kind.
# shellcheck disable=SC2034  # read by fetch-installers.sh and install-apps.sh
IOS_APPS_NOTE="iOS apps are installed with Eider, not from the app list (eider install <file>; https://github.com/ayush5harma/eider)"

# rec_path <dest>: the record file path under $INSTALLED_DIR for a manifest
# dest (e.g. "common/Rockxy.dmg"), with the "/" escaped so the record stays a
# flat file. Both fetch-installers.sh (deciding what's already installed)
# and install-apps.sh (writing the record) key off the same path.
rec_path() { printf '%s/%s\n' "$INSTALLED_DIR" "${1//\//__}"; }

# rec_read_path <dest>: the record a READER (fetch-installers) should consult.
# Since 2026-12-05 a root run of install-apps keeps its records under
# $ROOT_INSTALLED_DIR (/var/db/nix-app-installer/installed) and a user-shell
# run its own under $INSTALLED_DIR; the newer of the two describes what was
# installed last. A record only ever lets a reader skip a download, so a
# reader may take the user's copy; install-apps' root run never does.
rec_read_path() {
  local u r
  u=$(rec_path "$1")
  r="${ROOT_INSTALLED_DIR:-}/${1//\//__}"
  if [ -n "${ROOT_INSTALLED_DIR:-}" ] && [ -f "$r" ] && { [ ! -f "$u" ] || [ "$r" -nt "$u" ]; }; then
    printf '%s\n' "$r"
  else
    printf '%s\n' "$u"
  fi
}

# archive_is_aea <file>: the file is an Apple Encrypted Archive, by its first
# four bytes ("AEA1"), not by its name. The cache keeps one name per Xcode
# entry (common/Xcode_27_beta.xip) whichever archive xcodes delivered, so the
# extension cannot say. Watch item 2026-12-11: macOS 27.3 ships
# `archiveutil extractXcodeAEA` and xcodes 2.2.1 accepts "--path *.aea", but no
# Xcode download has been seen as .aea yet (the 27 beta fetched as a signed
# .xip the same day); whether Apple moves Xcode to .aea is unconfirmed, and so
# is whether the expander checks Apple's signature, which is why install_xip
# checks the expanded bundle itself.
archive_is_aea() {
  # A regular file only: root asks this of a name in a cache the user can
  # write, and a pipe planted there would hold the read open.
  [ -f "$1" ] && [ "$(LC_ALL=C head -c 4 "$1" 2>/dev/null)" = "AEA1" ]
}

stage_vendor_payload() {
  local app_path="$1" stage="$2"
  "${INSTALLER_PREFIX[@]}" /usr/bin/ditto "$app_path" "$stage/$(basename "$app_path")"
}

# merge_manifest_layers: one manifest out of the three places an app can be
# declared, written to a temp copy that MANIFEST is then pointed at;
# MERGED_MANIFEST names the temp file for the caller's EXIT trap. With nothing
# to fold, MANIFEST is left alone and MERGED_MANIFEST stays empty.
#
# 1. $MANIFEST itself: what every Mac gets ("common/<File>"), and the shared
#    half of "unmanaged".
# 2. hosts/<host>/app-sources.json beside it, one per Mac that has apps of its
#    own (2026-12-03): {"apps": {"<File>": {...}}, "unmanaged": {...}}. Its
#    apps are folded in as "<host>/<File>" and its unmanaged block as
#    unmanaged.<host>, which is the shape every reader below already filters
#    by host. EVERY host's file is folded, not only this Mac's, so the cache
#    cleanup in fetch-installers still learns the other hosts' folder names.
#    - A host file that is not that shape FAILS (return 1; both callers exit).
#      Reading it as "no entries" would make each app it declares look
#      unmanaged, and a host in mode "uninstall" would trash them.
#    - A key declared twice (in the root as "<host>/<File>" and in the host
#      file, or unmanaged.<host> in both) fails too: neither should silently
#      win. A root that lists a host's apps itself, with no host file, keeps
#      working.
#    - "common" is the shared folder's name, so a host folder called that is
#      refused.
# 3. app-sources.custom.json beside it, the owner's self-hosted sources. No
#    custom file, or one that is not {"apps": {<key>: {...}}}, changes
#    nothing (the latter with a warning; a custom file can only add or
#    repoint, so ignoring it removes no curated app).
#   Of the custom file:
#   - Only .apps is read: a top-level "unmanaged" in the custom file is
#     ignored, so a custom file can add an app but never widen what the
#     reconcile may remove. .[0] + {...} keeps the curated file's other keys.
#   - A key that repeats a curated one is merged FIELD BY FIELD onto it (jq
#     `*`; a whole-entry replacement before 2026-09-10, which made a one-url
#     override drop produces/run/uninstall). {"url": ...} alone repoints an
#     app; a null field removes the curated one.
#   - A custom entry that gives a url without naming a resolver is fetched
#     direct, whatever resolver the curated entry used: an appcast or github
#     entry would otherwise keep its resolver and ignore the url. One with a
#     path and no url is taken from that file (resolver file); a url beside
#     it wins.
#   - An EMPTY STRING url/path/sha256 is a PLACEHOLDER, not a value
#     (2026-09-12): the field is dropped before both of the rules above, so
#     `"common/MyTool.zip": { "path": "" }` leaves a curated entry in force
#     until someone fills it in. Without this the resolver rule turned the
#     empty path into resolver "file" and every switch failed the entry with
#     "no such file" -- which is exactly the shape a placeholder committed for
#     a human to complete has. Only the empty STRING is stripped: an explicit
#     null keeps its documented meaning of removing the curated field (jq's *
#     sets it to null, and every reader spells the field `// ""`).
# apps_skip_names: the apps this Mac does not take (sc.apps.skip, rendered
# into paths.env as SC_APPS_SKIP, space separated), one per line. The
# environment wins, so a test or a one-off run can say it without a switch;
# otherwise only that one variable is read from paths.env, in a subshell, so
# the caller's environment is not changed by a library function.
apps_skip_names() {
  local list
  if [ -n "${SC_APPS_SKIP+x}" ]; then
    list="$SC_APPS_SKIP"
  else
    # shellcheck disable=SC1090
    list=$( SC_APPS_SKIP=""; . "${SC_PATHS_ENV:-/etc/system-config/paths.env}" >/dev/null 2>&1; printf '%s' "${SC_APPS_SKIP:-}" )
  fi
  printf '%s\n' "$list" | tr ' ' '\n' | sed '/^$/d'
}

# apps_skip_apply: the last step of the merge. An entry is skipped when a
# name in the list is its full key ("common/Gemini.dmg"), its file
# ("Gemini.dmg") or its file stem ("Gemini", what the catalogue lists). A
# skipped entry leaves .apps, so nothing fetches or installs it; its key goes
# to .skipped, which install-apps' phase 2 counts as still expected, and its
# bundles go to the shared leave list, which phase 3 never touches. Skipping
# means the flake stops managing the app, never that it trashes a copy the
# Mac already has: that is what removing an entry does. A name that matches
# nothing is a warning, not a failure (an app may leave the manifest while a
# host still names it). Uses the caller's $merged (dynamic scope).
apps_skip_apply() {
  local names tmp
  names=$(apps_skip_names | jq -R . | jq -s -c .) || return 1
  [ "$names" != "[]" ] || return 0
  tmp=$(mktemp) || return 1
  if ! jq --argjson skip "$names" '
      def stem: split("/") | last | sub("\\.[^.]*$"; "");
      def hit($k): ($skip | index($k)) or ($skip | index($k | split("/") | last)) or ($skip | index($k | stem));
      ([.apps | keys[] | select(hit(.))]) as $gone
      | if ($gone | length) == 0 then .
        else .skipped = ((.skipped // []) + $gone)
          | .unmanaged.common.leave = (((.unmanaged.common.leave // []) + [$gone[] as $k | .apps[$k].produces[]?]) | unique)
          | .apps |= with_entries(select(.key as $k | $gone | index($k) | not))
        end' "${merged:-$MANIFEST}" > "$tmp"; then
    rm -f "$tmp"; return 1
  fi
  jq -r --argjson skip "$names" '
      def stem: split("/") | last | sub("\\.[^.]*$"; "");
      [(.apps | keys[]), (.skipped // [])[]] as $all
      | $skip[] | select(. as $n | $all | any(. == $n or (split("/") | last) == $n or stem == $n) | not)
      | "WARNING: sc.apps.skip names \(.), which is no app of the manifest"' "$tmp" >&2
  rm -f "$merged"
  merged="$tmp"
}

merge_manifest_layers() {
  local dir custom host_file host merged="" tmp msg
  dir="$(dirname "$MANIFEST")"
  custom="$dir/app-sources.custom.json"

  for host_file in "$dir"/hosts/*/app-sources.json; do
    [ -f "$host_file" ] || continue          # an unmatched glob stays literal
    host="$(basename "$(dirname "$host_file")")"
    if [ "$host" = common ]; then
      echo "ERROR: $host_file: a host cannot be named common (that is the shared folder)" >&2
      rm -f "$merged"; return 1
    fi
    # Exactly one JSON value, and no key but these three: a typo such as
    # "app" would otherwise fold as "this host declares no apps".
    if ! jq -e -s '
        length == 1 and (.[0]
          | type == "object"
          and (keys - ["_comment", "apps", "unmanaged"] == [])
          and (if has("apps") then .apps | type == "object" and all(.[]; type == "object") else true end)
          and (if has("unmanaged") then .unmanaged | type == "object" else true end))' "$host_file" >/dev/null 2>&1; then
      echo "ERROR: $host_file is not a host manifest (one object with \"apps\": {<File>: {...}}, \"unmanaged\": {...} and \"_comment\", nothing else) -- refusing to continue: its apps would read as unmanaged" >&2
      rm -f "$merged"; return 1
    fi
    if ! jq -e '(.apps // {}) | all(keys[]; contains("/") | not)' "$host_file" >/dev/null 2>&1; then
      echo "ERROR: $host_file: a key is the file name alone (\"App.dmg\"), the folder is the host" >&2
      rm -f "$merged"; return 1
    fi
    tmp=$(mktemp) || { rm -f "$merged"; return 1; }
    # error() carries the repeated key out as jq's message, captured from
    # stderr: a second temp file beside $tmp would have a guessable name, and
    # install-apps runs as root.
    if ! msg=$(jq -s --arg h "$host" '
        .[0] as $root | .[1] as $host
        | ($host.apps // {} | with_entries(.key = $h + "/" + .key)) as $apps
        | ([$apps | keys[] | select(. as $k | $root.apps | has($k))]) as $twice
        | if ($twice | length) > 0 then error("declared twice: " + ($twice | join(", ")))
          elif ($host | has("unmanaged")) and (($root.unmanaged // {}) | has($h))
            then error("unmanaged." + $h + " is declared twice")
          else . end
        | $root
        | .apps += $apps
        | if ($host | has("unmanaged")) then .unmanaged[$h] = $host.unmanaged else . end
      ' "${merged:-$MANIFEST}" "$host_file" 2>&1 >"$tmp"); then
      echo "ERROR: $host_file and the manifest beside hosts/: $(printf '%s\n' "$msg" | sed -e 's/^jq: error (at [^)]*): //' | head -1)" >&2
      rm -f "$tmp" "$merged"; return 1
    fi
    rm -f "$merged"
    merged="$tmp"
  done

  if [ -f "$custom" ]; then
    if ! jq -e '.apps | type == "object" and all(.[]; type == "object")' "$custom" >/dev/null 2>&1; then
      echo "WARNING: your own app list ($(readlink "$custom" 2>/dev/null || echo "$custom")) is not a manifest ({\"apps\": {<key>: {...}}}), or not valid JSON (jq . <file> names the line) — ignoring all of it" >&2
    else
      tmp=$(mktemp) || { rm -f "$merged"; return 1; }
      jq -s '
        (.[1].apps | with_entries(.value |=
          (reduce ("url", "path", "sha256") as $k (.;
             if .[$k] == "" then del(.[$k]) else . end)
           | if (.resolver // "") != "" then .
             elif (.url // "") != "" then . + {resolver: "direct"}
             elif (.path // "") != "" then . + {resolver: "file"}
             else . end)))
        as $custom
        | .[0] + { apps: (.[0].apps * $custom) }
      ' "${merged:-$MANIFEST}" "$custom" > "$tmp" || { rm -f "$tmp" "$merged"; return 1; }
      rm -f "$merged"
      merged="$tmp"
    fi
  fi

  apps_skip_apply || { rm -f "$merged"; return 1; }

  [ -n "$merged" ] || return 0
  # Read by the caller's EXIT trap, which removes the temp file.
  # shellcheck disable=SC2034
  MERGED_MANIFEST="$merged"
  MANIFEST="$merged"
}

# curl_retry <max-time> [curl-args...]: HTTPS-only curl with up to 4 attempts
# and a 2s backoff — an unattended run fails closed rather than silently
# fetching over http, and retries the "SSL_read: unexpected eof" mid-transfer
# drop that curl's own --retry does not reliably catch inside a redirect
# chain. <max-time> bounds a CONNECTED-but-stalled transfer (an Xcode xip is
# ~2 GB, so fetch-installers.sh passes a generous ceiling; tools-update.sh's
# installs are far smaller); --connect-timeout alone only covers the
# handshake. The retry notice is indented with $CURL_RETRY_INDENT (default
# two spaces) so it matches each caller's own nested message style.
# A 4xx other than 408/429 is not retried: it answers the same 2 s later, and
# the 22 Oct switch spent ~40 s on five installers asking the GitHub API four
# times each for one rate-limit 403 (#207). curl's message still reaches stderr.
curl_retry() {
  local max_time="$1"; shift
  local indent="${CURL_RETRY_INDENT:-  }"
  local attempt=1 rc err
  err=$(mktemp "${TMPDIR:-/tmp}/curl-retry.XXXXXX") || err=/dev/null
  while true; do
    curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 \
      --max-time "$max_time" --speed-limit 1024 --speed-time 60 "$@" 2>"$err"; rc=$?
    [ "$err" = /dev/null ] || cat "$err" >&2
    [ "$rc" -eq 0 ] && break
    grep -q 'returned error: 4[0-9][0-9]' "$err" && ! grep -qE 'returned error: (408|429)' "$err" && break
    [ "$attempt" -ge 4 ] && break
    echo "${indent}download attempt $attempt failed; retrying in 2s..." >&2
    attempt=$((attempt + 1))
    sleep 2
  done
  [ "$err" = /dev/null ] || rm -f "$err"
  [ "$rc" -eq 0 ]
}

# download_parallel <max-time> <https-url> <output-file>: a local 32 MiB
# range-server check on 2026-09-23 observed seven starts and an identical SHA.
# aria2 can use up to 16 HTTPS connections; curl retries when range support or
# aria2 itself is absent. Callers verify before replacing an installed file.
download_parallel() {
  local max_time=$1 url=$2 output=$3 dir name
  case "$url" in https://*) ;; *) echo "download requires HTTPS: $url" >&2; return 1 ;; esac
  dir=$(dirname "$output")
  name=$(basename "$output")
  if command -v aria2c >/dev/null 2>&1; then
    if aria2c --no-conf=true --check-certificate=true --max-connection-per-server=16 \
        --split=16 --min-split-size=4M --file-allocation=none \
        --auto-file-renaming=false --allow-overwrite=true --max-tries=4 \
        --connect-timeout=15 --timeout=60 --stop="$max_time" \
        --dir="$dir" --out="$name" --quiet=true "$url"; then
      [ -s "$output" ] && return 0
    fi
    rm -f "$output" "$output.aria2"
  fi
  curl_retry "$max_time" "$url" -o "$output"
}
