#!/usr/bin/env bash
# Writes every declared Safari web app (Safari > File > Add to Dock) into
# ~/Applications on every switch, so a fresh Mac gets them launchable and the
# Dock tiles hosts/common/defaults.nix pins right after Safari resolve
# (2026-10-26).
#
# A Safari web app is a bundle with no program in it: an Info.plist marking it
# LSTemplateApplication of com.apple.Safari.WebApp (LaunchServices runs
# /System/Cryptexes/App/System/Library/CoreServices/Web App.app with
# --bundlepath <the bundle>), an icon and an ad-hoc signature. A bundle with
# those alone is refused at launch (kLSNoExecutableErr). What Safari also
# writes, and what LaunchServices checks, is a trust record per app:
# ~/Library/Application Support/com.apple.LaunchServicesTemplateApp.dv/
# HashesV1/<UUID>.plist, whose `uniquehash` is the bundle's CDHash. Measured on
# macOS 27.2 that day: a bundle this script's way, with no Safari involved and
# no quarantine stamp, launched once its record was written, and an edited
# bundle is refused until its record names the new hash. The record format was
# read off the records Safari wrote (Jamf community thread 31226 named the
# folder); nothing documents it, so a macOS update may change it.
#
# The UUID is declared, not generated: the bundle id is
# com.apple.Safari.WebApp.<UUID>, and the app's cookies and storage live under
# that id in ~/Library/Containers/com.apple.Safari.WebApp, so rewriting a
# bundle keeps its logins. A web app already at the name under another UUID
# (made by hand in Safari) keeps that UUID for the same reason, and anything
# at the name that is not a Safari web app is left alone with a note. A bundle
# is rewritten only when the one this script
# builds has a different CDHash (ad-hoc signing is deterministic, so a match
# means nothing changed), and never while that web app runs: the next switch
# does it. Changes end in `killall Dock`, which caches tiles per bundle.
# Always exits 0: a rebuild never fails on a web app.
#
# Usage: safari-web-apps.sh <list.tsv>
#   Each line: name<TAB>start_url<TAB>UUID<TAB>icns path (rendered by Nix as
#   /etc/system-config/safari-web-apps.tsv). SAFARI_WEB_APPS_TEST=1 (the
#   suite) skips the running check, lsregister and the Dock restart, and the
#   two directories come from SAFARI_WEB_APPS_DIR / SAFARI_WEB_APPS_HASHES.

set -uo pipefail

APPS_DIR="${SAFARI_WEB_APPS_DIR:-$HOME/Applications}"
HASHES="${SAFARI_WEB_APPS_HASHES:-$HOME/Library/Application Support/com.apple.LaunchServicesTemplateApp.dv/HashesV1}"
TEST="${SAFARI_WEB_APPS_TEST:-0}"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
UUID_RE='^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$'
PROXY=com.apple.Safari.WebApp

list="${1:-}"
[ -r "$list" ] || { echo "  NOTE: safari-web-apps: no list at '${list}'; nothing written"; exit 0; }

xml_escape() {
  local s="$1"
  s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"
  printf '%s' "$s"
}

# A file:// URL for a path: everything but unreserved characters and `/`
# percent-encoded, byte by byte (what Safari's records hold).
file_url() {
  local p="$1" out="" c i
  local LC_ALL=C
  for (( i = 0; i < ${#p}; i++ )); do
    c="${p:i:1}"
    case "$c" in
      [A-Za-z0-9._~/-]) out+="$c" ;;
      *) out+="$(printf '%%%02X' "'$c")" ;;
    esac
  done
  printf 'file://%s/' "$out"
}

cdhash() { /usr/bin/codesign -dvvv "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p'; }

# The keys Safari 27 writes for "Add to Dock", in its order; CFBundleName is
# what the window and the menu bar show.
info_plist() {   # info_plist <name> <url> <uuid>
  local name url uuid="$3"
  name="$(xml_escape "$1")"; url="$(xml_escape "$2")"
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIconFile</key>
	<string>ApplicationIcon</string>
	<key>CFBundleIdentifier</key>
	<string>$PROXY.$uuid</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$name</string>
	<key>CFBundlePackageType</key>
	<string>AAPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleSupportedPlatforms</key>
	<array>
		<string>MacOSX</string>
	</array>
	<key>CFBundleURLTypes</key>
	<array>
		<dict>
			<key>CFBundleURLSchemes</key>
			<array>
				<string>x-webkit-app-launch</string>
			</array>
			<key>LSHandlerRank</key>
			<string>None</string>
		</dict>
	</array>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>LSTemplateApplication</key>
	<true/>
	<key>LSTemplateApplicationParameters</key>
	<dict>
		<key>CFBundleIdentifier</key>
		<string>$PROXY</string>
		<key>TemplateAppUUID</key>
		<string>$uuid</string>
		<key>defaultarguments</key>
		<true/>
		<key>teamIdentifier</key>
		<string>0000000000</string>
	</dict>
	<key>Manifest</key>
	<dict>
		<key>name</key>
		<string>$name</string>
		<key>start_url</key>
		<string>$url</string>
	</dict>
	<key>WKManifestIconKind</key>
	<string>Favicon</string>
	<key>WKPushBundleMetadata</key>
	<dict>
		<key>manifestId</key>
		<string>$url</string>
	</dict>
</dict>
</plist>
PLIST
}

# record_hash <record>: the uniquehash a trust record holds, as hex.
record_hash() {
  /usr/bin/plutil -extract uniquehash raw "$1" 2>/dev/null \
    | /usr/bin/base64 -D 2>/dev/null | /usr/bin/xxd -p | /usr/bin/tr -d '\n'
}

# write_record <app> <name> <uuid> <cdhash>: the record Safari writes, built in
# a temporary file and renamed into place.
write_record() {
  local app="$1" name="$2" uuid="$3" hash="$4" b64 tmp
  b64="$(printf '%s' "$hash" | /usr/bin/xxd -r -p | /usr/bin/base64)" || return 1
  /bin/mkdir -p "$HASHES" || return 1
  tmp="$(/usr/bin/mktemp "$HASHES/.$uuid.XXXXXX")" || return 1
  if /usr/bin/plutil -create binary1 "$tmp" \
     && /usr/bin/plutil -insert bundleIdentifier -string "$PROXY.$uuid" "$tmp" \
     && /usr/bin/plutil -insert name -string "$name" "$tmp" \
     && /usr/bin/plutil -insert proxyHostBundleIdentifier -string "$PROXY" "$tmp" \
     && /usr/bin/plutil -insert signing-identifier -string "$PROXY.$uuid" "$tmp" \
     && /usr/bin/plutil -insert teamIdentifier -string 0000000000 "$tmp" \
     && /usr/bin/plutil -insert uniquehash -data "$b64" "$tmp" \
     && /usr/bin/plutil -insert url -string "$(file_url "$app")" "$tmp" \
     && /usr/bin/plutil -insert uuid -string "$uuid" "$tmp" \
     && /usr/bin/plutil -insert version -array "$tmp" \
     && /usr/bin/plutil -insert version -string 1141.1 -append "$tmp" \
     && /usr/bin/plutil -insert version -integer 100 -append "$tmp" \
     && /bin/chmod 644 "$tmp" \
     && /bin/mv -f "$tmp" "$HASHES/$uuid.plist"; then
    return 0
  fi
  /bin/rm -f "$tmp"; return 1
}

running() {
  [ "$TEST" = 1 ] && return 1
  [ -n "$(/usr/bin/lsappinfo find "bundleid=$PROXY.$1" 2>/dev/null)" ]
}

# Built OUTSIDE ~/Applications, where LaunchServices would register a staged
# copy carrying the same bundle id; ~/.cache is on the same volume, so the
# swap below is a rename.
STAGE_ROOT="${SAFARI_WEB_APPS_STAGE:-$HOME/.cache/system-config/safari-web-apps}"
/bin/mkdir -p "$APPS_DIR" "$STAGE_ROOT" || { echo "  NOTE: safari-web-apps: $APPS_DIR or $STAGE_ROOT could not be created; nothing written"; exit 0; }
work="$(/usr/bin/mktemp -d "$STAGE_ROOT/stage.XXXXXX")" || exit 0
trap '/bin/rm -rf "$work"' EXIT

# A replaced bundle goes to the Trash, not away: the first switch replaces the
# bundles Safari made, and a bad rewrite should cost nothing. Where the Trash
# refuses it, it is kept under the staging root instead, never deleted.
retire() {   # retire <bundle> <name>
  local stamp; stamp="$(/bin/date +%Y%m%d%H%M%S)"
  if [ "$TEST" = 1 ]; then /bin/rm -rf "$1"; return; fi
  /bin/mkdir -p "$HOME/.Trash" && /bin/mv "$1" "$HOME/.Trash/$2.app.$stamp" 2>/dev/null && return
  /bin/mkdir -p "$STAGE_ROOT/retired" && /bin/mv "$1" "$STAGE_ROOT/retired/$2.app.$stamp" \
    && echo "  NOTE: safari-web-apps: the replaced $2.app could not go to the Trash; it is in $STAGE_ROOT/retired"
}

changed=0
written=()
while IFS=$'\t' read -r name url uuid icns || [ -n "$name" ]; do
  [ -n "$name" ] || continue
  case "$name" in */*) echo "  NOTE: safari-web-apps: '$name' is not a file name; skipped"; continue ;; esac
  case "$url" in https://*) ;; *) echo "  NOTE: safari-web-apps: $name: the URL must be https; skipped"; continue ;; esac
  [[ "$uuid" =~ $UUID_RE ]] || { echo "  NOTE: safari-web-apps: $name: '$uuid' is not an uppercase UUID; skipped"; continue; }
  [ -f "$icns" ] || { echo "  NOTE: safari-web-apps: $name: icon $icns is missing; skipped"; continue; }

  app="$APPS_DIR/$name.app"
  # Whatever already holds the name decides what may happen to it: an app
  # that is not a Safari web app (a native Slack installed per user) is never
  # touched, and a web app made by hand in Safari keeps its own UUID, because
  # its cookies and storage are keyed by it.
  if [ -e "$app" ]; then
    have_id="$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null)"
    case "$have_id" in
      "$PROXY".*)
        have_uuid="${have_id#"$PROXY".}"
        [[ "$have_uuid" =~ $UUID_RE ]] && uuid="$have_uuid" ;;
      *)
        echo "  NOTE: safari-web-apps: $app is not a Safari web app (${have_id:-no bundle id}); left alone"
        continue ;;
    esac
  fi
  new="$work/$uuid/$name.app"
  if ! { /bin/mkdir -p "$new/Contents/Resources" \
         && info_plist "$name" "$url" "$uuid" > "$new/Contents/Info.plist" \
         && /usr/bin/plutil -lint -s "$new/Contents/Info.plist" \
         && /bin/cp "$icns" "$new/Contents/Resources/ApplicationIcon.icns" \
         && /usr/bin/codesign --force --sign - "$new" >/dev/null 2>&1; }; then
    echo "  NOTE: safari-web-apps: $name could not be built; skipped"
    continue
  fi
  want="$(cdhash "$new")"
  [ "${#want}" -eq 40 ] || { echo "  NOTE: safari-web-apps: $name has no CDHash after signing; skipped"; continue; }

  # The CDHash codesign reports is the one stored in the signature, so a file
  # edited after signing still shows it; --verify is what sees the broken seal.
  if [ "$(cdhash "$app" 2>/dev/null)" != "$want" ] \
     || ! /usr/bin/codesign --verify "$app" >/dev/null 2>&1; then
    if running "$uuid"; then
      echo "  NOTE: Safari web app $name is open; quit it and the next switch rewrites it"
      continue
    fi
    if [ -e "$app" ] && ! /bin/mv "$app" "$work/$uuid/previous.app"; then
      echo "  NOTE: safari-web-apps: $app could not be moved aside; skipped"
      continue
    fi
    if ! /bin/mv "$new" "$app"; then
      if [ -e "$work/$uuid/previous.app" ]; then
        if /bin/mv "$work/$uuid/previous.app" "$app"; then
          echo "  NOTE: safari-web-apps: $name could not be put in place; the previous bundle is back"
        else
          retire "$work/$uuid/previous.app" "$name"
          echo "  NOTE: safari-web-apps: $name could not be put in place, nor the previous bundle put back; it is in the Trash"
        fi
      else
        echo "  NOTE: safari-web-apps: $name could not be put in place"
      fi
      continue
    fi
    [ -e "$work/$uuid/previous.app" ] && retire "$work/$uuid/previous.app" "$name"
    echo "  Safari web app written: $name"
    written+=("$app")
    changed=1
  fi

  [ "$(record_hash "$HASHES/$uuid.plist")" = "$want" ] && continue
  if write_record "$app" "$name" "$uuid" "$want"; then
    changed=1
  else
    echo "  NOTE: safari-web-apps: $name: its LaunchServices record could not be written; it will not launch until the next switch writes it"
  fi
done < "$list"

if [ "$changed" -eq 1 ] && [ "$TEST" != 1 ]; then
  for app in "${written[@]+"${written[@]}"}"; do
    "$LSREGISTER" -f "$app" >/dev/null 2>&1 || true
  done
  /usr/bin/killall Dock >/dev/null 2>&1 || true
fi
exit 0
