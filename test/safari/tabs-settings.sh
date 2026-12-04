#!/usr/bin/env bash
# Run the real scripts/safari-defaults.sh against a scratch container plist and
# prove the Safari 27 Tabs settings land, are idempotent, and leave a customized
# Vertical toolbar alone. Safari's live domain is never touched: HOME points at
# a scratch tree (the script derives PLIST from it) and `defaults` is an
# exported shell function that edits that scratch plist, so the real cfprefsd is
# never reached.
set -euo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home"
PLIST="$HOME/Library/Containers/com.apple.Safari/Data/Library/Preferences/com.apple.Safari.plist"
mkdir -p "$(dirname "$PLIST")"

# Starting state = what the live container held on 2026-11-04 for these keys
# (the owner had already chosen Vertical by hand): none of TabBarStyle,
# TabCreationPolicy, CommandClickMakesTabs present. The Vertical toolbar carries
# a saved extension order with no tab-bar item, which the Compact repair would
# "fix" by inserting UnifiedTabBarToolbarIdentifier if it matched the key.
python3 - "$PLIST" <<'PY'
import plistlib,sys
d={
 'ShowStandaloneTabBar':False,'CloseTabsAutomatically':1,'TabClusteringPolicy':2,
 'ExtensionsToolbarConfiguration ProfileVerticalTabBarBrowserToolbarIdentifier-example':{
  'OrderedToolbarItemIdentifiers':['BackForwardToolbarIdentifier','ShareToolbarIdentifier']},
}
with open(sys.argv[1],'wb') as f:plistlib.dump(d,f)
PY

# Model `defaults` for the Safari domain against the scratch plist; any other
# domain is a no-op so SandboxBroker writes cannot escape either.
defaults() {
  case "$1:$2" in
    write:com.apple.Safari) ;;
    delete:com.apple.Safari) ;;
    # The script only writes ShowDevelopMenu when this reads back as not 1.
    read:com.apple.Safari.SandboxBroker) echo 1; return 0 ;;
    read:*) return 1 ;;
    *) return 0 ;;
  esac
  python3 - "$PLIST" "$@" <<'PY'
import plistlib,sys
p,verb,_dom,key=sys.argv[1:5]
with open(p,'rb') as f:d=plistlib.load(f)
if verb=='delete':
    d.pop(key,None)
else:
    a=sys.argv[5:]
    if a[0]=='-int':d[key]=int(a[1])
    elif a[0]=='-bool':d[key]=a[1]=='true'
    elif a[0]=='-string':d[key]=a[1]
    else:d[key]=plistlib.loads(a[0].encode())
with open(p,'wb') as f:plistlib.dump(d,f)
PY
}
export -f defaults

run() { SAFARI_TAB_LAYOUT=vertical bash "$W/scripts/safari-defaults.sh" 2>&1; }
first="$(run)"
second="$(run)"
# Show both runs when an assertion below fails.
trap 'printf "first run:\n%s\nsecond run:\n%s\n" "$first" "$second"; rm -rf "$T"' ERR

python3 - "$PLIST" <<'PY'
import plistlib,sys
with open(sys.argv[1],'rb') as f:d=plistlib.load(f)
def eq(k,v):
    assert k in d and d[k]==v and type(d[k])==type(v),(k,d.get(k))
eq('TabBarStyle',2)                  # Vertical
eq('TabCreationPolicy',1)            # Open pages in tabs: Automatically
eq('CommandClickMakesTabs',True)
eq('CloseTabsAutomatically',1)       # After one day
eq('TabClusteringPolicy',2)          # Automatically Create Topics
eq('ShowStandaloneTabBar',False)
eq('WBSAutoDarkModeEnabled',True)    # Adaptive Dark Mode on
v=d['ExtensionsToolbarConfiguration ProfileVerticalTabBarBrowserToolbarIdentifier-example']
assert v['OrderedToolbarItemIdentifiers']==['BackForwardToolbarIdentifier','ShareToolbarIdentifier'],v
PY

printf '%s\n' "$first" | grep -q 'set vertical tab layout'
printf '%s\n' "$first" | grep -q 'set open pages in tabs: automatically'
printf '%s\n' "$first" | grep -q 'set command-click opens a new tab'
printf '%s\n' "$first" | grep -q 'set Adaptive Dark Mode'
if printf '%s\n' "$first" | grep -q 'restored'; then echo "FAIL: Vertical toolbar was repaired as Compact"; exit 1; fi
printf '%s\n' "$second" | grep -q 'Safari settings already current.'
echo "Safari Tabs settings: Vertical, automatic tab creation, command-click tabs written; second run already current; Vertical toolbar untouched"
