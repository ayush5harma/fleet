#!/usr/bin/env bash
# Exercise the Safari 27 toolbar repair on a scratch plist without touching
# the user's Safari domain. The fixture contains customized and untouched lists.
set -euo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PLIST="$T/safari.plist"
python3 - "$PLIST" <<'PY'
import plistlib,sys
p=sys.argv[1]
d={
 'ExtensionsToolbarConfiguration BrowserToolbarIdentifier-v6':{
  'OrderedToolbarItemIdentifiers':['BackForwardToolbarIdentifier','WebExtension-example','ShowDownloadsToolbarIdentifier','ShareToolbarIdentifier']},
 'ExtensionsToolbarConfiguration ProfileStandaloneTabBarBrowserToolbarIdentifier-v3-example':{
  'OrderedToolbarItemIdentifiers':['BackForwardToolbarIdentifier','ShareToolbarIdentifier']},
 'ExtensionsToolbarConfiguration ProfileCompactTabBarBrowserToolbarIdentifier-v3-example':{
  'OrderedToolbarItemIdentifiers':['BackForwardToolbarIdentifier','UnifiedTabBarToolbarIdentifier','ShareToolbarIdentifier']},
 'ExtensionsToolbarConfiguration PrivateBrowsingCompactTabBarBrowserToolbarIdentifier':{
  'UserRemovedToolbarItemIdentifiers':[]},
}
with open(p,'wb') as f:plistlib.dump(d,f)
PY
# Load only the pure repair functions; the rest of safari-defaults.sh writes
# live Safari preferences and is deliberately not sourced by this fixture.
eval "$(sed -n '/^toolbar_list()/,/^}/p' "$W/scripts/safari-defaults.sh")"
eval "$(sed -n '/^restore_extension_input()/,/^}/p' "$W/scripts/safari-defaults.sh")"
changed=0; failed=0
# Model defaults write against the scratch plist, preserving sibling keys.
defaults() {
  [ "$1" = write ] && [ "$2" = com.apple.Safari ]
  python3 - "$PLIST" "$3" "$4" <<'PY'
import plistlib,sys
p,key,xml=sys.argv[1:]
with open(p,'rb') as f:d=plistlib.load(f)
d[key]=plistlib.loads(xml.encode())
with open(p,'wb') as f:plistlib.dump(d,f)
PY
}
restore_extension_input 'ExtensionsToolbarConfiguration BrowserToolbarIdentifier-v6'
restore_extension_input 'ExtensionsToolbarConfiguration ProfileStandaloneTabBarBrowserToolbarIdentifier-v3-example'
restore_extension_input 'ExtensionsToolbarConfiguration ProfileCompactTabBarBrowserToolbarIdentifier-v3-example'
restore_extension_input 'ExtensionsToolbarConfiguration PrivateBrowsingCompactTabBarBrowserToolbarIdentifier'
python3 - "$PLIST" <<'PY'
import plistlib,sys
with open(sys.argv[1],'rb') as f:d=plistlib.load(f)
a=d['ExtensionsToolbarConfiguration BrowserToolbarIdentifier-v6']['OrderedToolbarItemIdentifiers']
assert a==['BackForwardToolbarIdentifier','WebExtension-example','UnifiedTabBarToolbarIdentifier','ShowDownloadsToolbarIdentifier','ShareToolbarIdentifier'],a
b=d['ExtensionsToolbarConfiguration ProfileStandaloneTabBarBrowserToolbarIdentifier-v3-example']['OrderedToolbarItemIdentifiers']
assert b==['BackForwardToolbarIdentifier','InputFieldsToolbarIdentifier','ShareToolbarIdentifier'],b
c=d['ExtensionsToolbarConfiguration ProfileCompactTabBarBrowserToolbarIdentifier-v3-example']['OrderedToolbarItemIdentifiers']
assert c.count('UnifiedTabBarToolbarIdentifier')==1,c
assert 'OrderedToolbarItemIdentifiers' not in d['ExtensionsToolbarConfiguration PrivateBrowsingCompactTabBarBrowserToolbarIdentifier']
print('Safari toolbar repair: customized Compact and Separate restored; other items retained; untouched list unchanged')
PY
[ "$changed" = 2 ] && [ "$failed" = 0 ]
