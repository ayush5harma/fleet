#!/usr/bin/env bash
# Safari settings the flake owns, applied on every rebuild.
#
# See "Safari's settings are NOT system.defaults..." in .claude/rules/safari.md
# for why this is a script: Safari is sandboxed and TCC-protected, so only a
# process with Full Disk Access can reach its container plist (the terminal
# running `nix-switch` has it; a launchd job would not), and why every
# setting here "applies at next launch" rather than immediately: Safari
# reads its plist at launch and rewrites it from memory on quit, reverting
# any write made while it was running.
#
# Idempotent, safe to run repeatedly, and it VERIFIES each write by reading the
# container plist back — a silent no-op is the failure mode that wasted the
# most time here, so every setting is confirmed or reported.
#
# Usage: safari-defaults.sh            (run AS THE USER, from activation)
# Env:
#   SAFARI_USER_AGENT      UA string to send globally; empty/unset = leave
#                          Safari's own default (and clear any override)
#   SAFARI_DEVELOP_MENU    1 = show the Develop menu (default 1)
#   SAFARI_APPLE_EVENTS_JS 1 = "Allow JavaScript from Apple Events" (default 1)
#   SAFARI_TAB_LAYOUT      vertical = tabs in a sidebar (default); compact =
#                          combine tabs and address field
#   SAFARI_CLOSE_TABS_DAYS 1 = close tabs after one day (default)
#   SAFARI_TAB_TOPICS      1 = automatically create tab topics (default)
#   SAFARI_TAB_CREATION    1 = open pages in tabs instead of windows,
#                          "Automatically" (default; TabCreationPolicy)
#   SAFARI_COMMAND_CLICK_TABS 1 = command-click opens a link in a new tab
#                          (default)
#   SAFARI_RELAXED_SECURITY 1 = "Disable local file restrictions" AND
#                          "Disable cross-origin restrictions". OFF by default:
#                          it turns off the same-origin policy for every page,
#                          not just local ones.
#
# Remote automation ("Allow remote automation and external agents") is NOT set
# here: it is applied by `safaridriver --enable`, which needs root and is run
# from activation.nix directly.
#
# Besides the settings above, the script repairs any toolbar configuration
# whose saved item list has lost the tab-bar item; see "Safari's Compact tab
# layout can lose its tab-bar toolbar item..." in .claude/rules/safari.md
# and the Toolbar section below for the measurement.

set -uo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:$PATH"

PLIST="$HOME/Library/Containers/com.apple.Safari/Data/Library/Preferences/com.apple.Safari.plist"
changed=0
failed=0

# Read a key straight out of the container plist rather than trusting the
# `defaults read` round trip: they can disagree while cfprefsd holds a cached
# value, and the plist is what Safari loads at launch.
plist_get() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null; }

# set_pref <key> <type> <value> <human description>
set_pref() {
  local key="$1" type="$2" value="$3" desc="$4" current
  current="$(plist_get "$key")"
  # PlistBuddy prints booleans as true/false; normalise the comparison.
  case "$type" in
    -bool) [ "$value" = "1" ] && value="true" || value="false"
           [ "$current" = "$value" ] && return 0 ;;
    *)     [ "$current" = "$value" ] && return 0 ;;
  esac
  if ! defaults write com.apple.Safari "$key" "$type" "$value" 2>/dev/null; then
    echo "    WARNING: could not write $key ($desc)"
    failed=$((failed + 1)); return 0
  fi
  # Verify: a write that returns 0 but does not land means the container is not
  # writable from here (no Full Disk Access), which must not pass silently.
  local after; after="$(plist_get "$key")"
  if [ "$after" != "$value" ]; then
    echo "    WARNING: $key did not take (wrote '$value', plist says '${after:-absent}')"
    echo "             Grant Full Disk Access to the terminal running nix-switch: grant-fda"
    failed=$((failed + 1)); return 0
  fi
  echo "    set $desc"
  changed=$((changed + 1))
}

unset_pref() {
  local key="$1" desc="$2"
  [ -n "$(plist_get "$key")" ] || return 0
  defaults delete com.apple.Safari "$key" 2>/dev/null \
    && { echo "    cleared $desc"; changed=$((changed + 1)); } \
    || { echo "    WARNING: could not clear $key"; failed=$((failed + 1)); }
}

if [ ! -f "$PLIST" ]; then
  echo "  Safari preferences not found — skipping (Safari has never run?)"
  exit 0
fi

# ── User agent ───────────────────────────────────────────────────────────────
# See "The UA default is honest Safari..." in .claude/rules/safari.md for why
# the default is UNSET (the branch below CLEARS any override in place) and
# the Chrome spoof lives in the Claude for Safari extension instead, scoped to
# ua-chrome-sites.js. WHEN A HOST OPTS BACK INTO A GLOBAL OVERRIDE
# (safari.userAgent non-null), PREFER THE CACHED MAJOR OVER THE FLAKE PIN:
# the pin in flake.nix goes stale by one Chrome release every ~4 weeks, and
# chrome-ua-update.sh refreshes ~/.cache/system-config/chrome-ua weekly but
# cannot write Safari's sandboxed prefs itself (needs Full Disk Access,
# which this activation context has and a launchd agent does not). The pin
# remains the FLOOR: a cached value is used only when its major is >= the
# pin's, so a garbled or stale cache can never downgrade the UA, and an
# offline machine still gets the flake's value.
if [ -n "${SAFARI_USER_AGENT:-}" ]; then
  ua="$SAFARI_USER_AGENT"
  ua_cache="$HOME/.cache/system-config/chrome-ua"
  if [ -s "$ua_cache" ]; then
    cached="$(head -1 "$ua_cache")"
    cm="$(printf '%s' "$cached"              | sed -nE 's/.*Chrome\/([0-9]+)\..*/\1/p')"
    pm="$(printf '%s' "$SAFARI_USER_AGENT"   | sed -nE 's/.*Chrome\/([0-9]+)\..*/\1/p')"
    case "$cm" in ''|*[!0-9]*) cm=0 ;; esac
    case "$pm" in ''|*[!0-9]*) pm=0 ;; esac
    if [ "$cm" -ge "$pm" ] && [ "$cm" -gt 0 ]; then
      ua="$cached"
      [ "$cm" -gt "$pm" ] && echo "    user agent: using refreshed Chrome $cm (flake pin is $pm)"
    fi
  fi
  set_pref CustomUserAgent -string "$ua" "user agent -> Chrome"
else
  unset_pref CustomUserAgent "user agent override (back to real Safari)"
fi

# ── Develop menu ─────────────────────────────────────────────────────────────
# Two domains, both required: modern Safari shows the menu from SandboxBroker's
# ShowDevelopMenu, while IncludeDevelopMenu remains the one the Settings pane
# and older releases read. Setting only one leaves the menu in a half state.
if [ "${SAFARI_DEVELOP_MENU:-1}" = "1" ]; then
  set_pref IncludeDevelopMenu -bool 1 "Develop menu"
  set_pref WebKitDeveloperExtrasEnabledPreferenceKey -bool 1 "web inspector"
  set_pref "WebKitPreferences.developerExtrasEnabled" -bool 1 "web inspector (WebKit2)"
  if [ "$(defaults read com.apple.Safari.SandboxBroker ShowDevelopMenu 2>/dev/null)" != "1" ]; then
    defaults write com.apple.Safari.SandboxBroker ShowDevelopMenu -bool true 2>/dev/null \
      && { echo "    set Develop menu (SandboxBroker)"; changed=$((changed + 1)); }
  fi
fi

# ── Address bar, status bar, downloads (2026-09-07) ──────────────────────────
# Full URL (query string/fragment matter to a web developer), status bar
# (link target on hover), and no auto-opening of "safe" downloads (a
# drive-by archive unpacking itself; install-apps handles real installers).
# Same launch/quit-time rules as every other Safari-managed key here.
set_pref ShowFullURLInSmartSearchField -bool 1 "full URL in the address bar"
set_pref ShowOverlayStatusBar -bool 1 "status bar (link targets on hover)"
set_pref AutoOpenSafeDownloads -bool 0 "auto-open of safe downloads OFF"
# Downloads go to ~/Downloads, the local inbox the downloads-sweep agent
# empties into this host's Drive (2026-09-19). Written ONLY when unset: the
# key was absent on the personal Mac that day (Safari's own default is that folder),
# and a folder picked later in Safari's settings is the user's choice to keep,
# where set_pref would reset it on every switch. Written as an absolute path;
# that Safari 27 honours it at its next launch is not yet verified.
if [ -z "$(plist_get DownloadsPath)" ]; then
  set_pref DownloadsPath -string "$HOME/Downloads" "download folder ~/Downloads (was unset)"
fi

# ── Tabs (Safari 27, measured on the personal Mac 2026-09-23 and 2026-11-04) ──────────
# The Tabs settings UI writes these exact values: CloseTabsAutomatically=1 for
# After One Day and TabClusteringPolicy=2 for Automatically Create Topics. The
# last feature uses Apple Intelligence and may stay visually unavailable until
# the host's language, region and Apple Intelligence setup meet Safari's
# requirements.
#
# Layout: on 2026-11-04, with Vertical chosen in Settings > Tabs, the live
# container held TabBarStyle=2 and ShowStandaloneTabBar=false (the latter is
# also what Compact wrote on 2026-09-23, so it stays false for both). The
# TabBarStyle value for Compact was never measured, so the compact branch
# keeps its old, ShowStandaloneTabBar-only behaviour.
#
# TabCreationPolicy=1 ("Open pages in tabs instead of windows: Automatically";
# 0 never, 2 always, per com.apple.Safari.manifest) and
# CommandClickMakesTabs=true are Safari's registered defaults, read from
# Safari.framework/Resources/Defaults.plist on 2026-11-04, and both were ABSENT
# from the live container then. Writing them explicitly means a value changed
# by hand drifts back at the next switch, like every other key here.
#
# Not written, because the key is not pinned (both absent live on 2026-11-04,
# so the live state equals Safari's default): "Show color in tab bar" (on) and
# "Always show website titles in tabs" (off). The Safari code names
# SFDisableBackgroundColorInTabBar and ShowIconOnly/ShowIconsOnly, but which
# string each preference stores under was not confirmed.
case "${SAFARI_TAB_LAYOUT:-vertical}" in
  vertical) set_pref TabBarStyle -int 2 "vertical tab layout"
            set_pref ShowStandaloneTabBar -bool 0 "vertical tab layout (standalone tab bar off)" ;;
  compact)  set_pref ShowStandaloneTabBar -bool 0 "Compact tab layout" ;;
esac
[ "${SAFARI_CLOSE_TABS_DAYS:-1}" = 1 ] \
  && set_pref CloseTabsAutomatically -int 1 "automatic tab closing after one day"
[ "${SAFARI_TAB_TOPICS:-1}" = 1 ] \
  && set_pref TabClusteringPolicy -int 2 "automatic tab topics"
[ "${SAFARI_TAB_CREATION:-1}" = 1 ] \
  && set_pref TabCreationPolicy -int 1 "open pages in tabs: automatically"
[ "${SAFARI_COMMAND_CLICK_TABS:-1}" = 1 ] \
  && set_pref CommandClickMakesTabs -bool 1 "command-click opens a new tab"

# ── Adaptive Dark Mode (Safari 27; the owner's request of 2026-11-04) ───────
# Safari darkens sites that have no dark appearance of their own, which is
# what the Noir extension did before. Its switch in the container is
# WBSAutoDarkModeEnabled, read as true on 2026-11-04 while Settings >
# Websites > Adaptive Dark Mode showed "When visiting other websites: On".
# The per-site defaults themselves live in ~/Library/Safari/
# PerSitePreferences.db (default_preferences, PerSitePreferencesAutoDarkMode),
# a SQLite file Safari holds open in WAL mode and syncs through iCloud, so it
# is deliberately not written from here.
[ "${SAFARI_ADAPTIVE_DARK:-1}" = 1 ] \
  && set_pref WBSAutoDarkModeEnabled -bool 1 "Adaptive Dark Mode"

# ── JavaScript from Apple Events ─────────────────────────────────────────────
# `claude-tab` and the claude-safari bridge drive Safari through AppleScript
# `do JavaScript`, which is refused outright without this.
[ "${SAFARI_APPLE_EVENTS_JS:-1}" = "1" ] \
  && set_pref AllowJavaScriptFromAppleEvents -bool 1 "JavaScript from Apple Events"

# ── Relaxed security (opt-in) ────────────────────────────────────────────────
# "Disable local file restrictions" + "Disable cross-origin restrictions":
# webSecurityEnabled=false switches OFF the same-origin policy for every
# page in the browser you also read mail and bank in, so it is opt-in only.
if [ "${SAFARI_RELAXED_SECURITY:-0}" = "1" ]; then
  set_pref "WebKitPreferences.allowFileAccessFromFileURLs" -bool 1 "local file access"
  set_pref "WebKitPreferences.universalAccessFromFileURLsAllowed" -bool 1 "universal access from file URLs"
  set_pref "WebKitPreferences.webSecurityEnabled" -bool 0 "cross-origin restrictions OFF"
fi

# ── Toolbar: the tab-bar item must stay in every customized toolbar ─────────
# See "Safari's Compact tab layout can lose its tab-bar toolbar item..." in
# .claude/rules/safari.md for the full measurement (2026-09-05, Safari 27.0).
# Safari keeps one NSToolbar configuration per tab layout, under keys named
# "NSToolbar Configuration <layout>"; a configuration carries a saved
# "TB Item Identifiers" list only once customized, else "TB Default Item
# Identifiers" applies. In Compact layout the tabs AND the address field are
# ONE item, UnifiedTabBarToolbarIdentifier (InputFieldsToolbarIdentifier is
# Separate's), and toolbar customization can drop it like any button. So,
# for every configuration with a saved list, put the tab-bar item its
# default set names back where the default set has it (before the first
# later default item the saved list still holds, else at the end), keeping
# the rest of the customization. Like every write here it applies at
# Safari's next launch.

toolbar_list() {  # toolbar_list <configuration key> <list key>: one item per line
  /usr/libexec/PlistBuddy -c "Print \":$1:$2\"" "$PLIST" 2>/dev/null \
    | sed -e '1d' -e '$d' -e 's/^ *//'
}

restore_tab_bar_item() {
  local key="$1" items defaults_set anchor="" candidate after line n idx tmp xml
  items="$(toolbar_list "$key" "TB Item Identifiers")"
  [ -n "$items" ] || return 0            # never customized: the default set applies
  defaults_set="$(toolbar_list "$key" "TB Default Item Identifiers")"
  for candidate in UnifiedTabBarToolbarIdentifier InputFieldsToolbarIdentifier; do
    printf '%s\n' "$defaults_set" | grep -qFx "$candidate" && { anchor="$candidate"; break; }
  done
  [ -n "$anchor" ] || return 0           # a toolbar whose default set has no tab bar
  printf '%s\n' "$items" | grep -qFx "$anchor" && return 0
  idx="$(printf '%s\n' "$items" | wc -l | tr -d ' ')"
  after="$(printf '%s\n' "$defaults_set" | awk -v a="$anchor" 'f { print } $0 == a { f = 1 }')"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    n="$(printf '%s\n' "$items" | awk -v x="$line" '$0 == x { print NR - 1; exit }')"
    [ -n "$n" ] && { idx="$n"; break; }
  done <<< "$after"
  # Insert on a scratch copy, then write the whole configuration dict back
  # through cfprefsd like every other setting here (the container plist is
  # never edited in place: cfprefsd would overwrite it from its cache).
  tmp="$(mktemp)"
  cp "$PLIST" "$tmp"
  /usr/libexec/PlistBuddy -c "Add \":$key:TB Item Identifiers:$idx\" string $anchor" "$tmp" 2>/dev/null
  xml="$(/usr/libexec/PlistBuddy -x -c "Print \":$key\"" "$tmp" 2>/dev/null)"
  rm -f "$tmp"
  if [ -z "$xml" ] || ! defaults write com.apple.Safari "$key" "$xml" 2>/dev/null; then
    echo "    WARNING: could not restore the tab bar item in toolbar ${key#NSToolbar Configuration }"
    failed=$((failed + 1)); return 0
  fi
  if toolbar_list "$key" "TB Item Identifiers" | grep -qFx "$anchor"; then
    echo "    restored the tab bar item in toolbar ${key#NSToolbar Configuration } (position $idx)"
    changed=$((changed + 1))
  else
    echo "    WARNING: tab bar item did not take in toolbar ${key#NSToolbar Configuration }"
    echo "             Grant Full Disk Access to the terminal running nix-switch: grant-fda"
    failed=$((failed + 1))
  fi
}

toolbar_keys="$(plutil -convert xml1 -o - "$PLIST" 2>/dev/null \
  | sed -n 's/^\t<key>\(NSToolbar Configuration [^<]*\)<\/key>$/\1/p')"
while IFS= read -r key; do
  [ -n "$key" ] && restore_tab_bar_item "$key"
done <<< "$toolbar_keys"

# Safari 27 also saves the visible order in ExtensionsToolbarConfiguration's
# OrderedToolbarItemIdentifiers. The older NSToolbar repair above cannot heal
# this second list; on 2026-09-21 both lists were present on the personal Mac. Repair
# only an existing customized list, keeping every other item and its order.
restore_extension_input() {
  local key="$1" item items idx n tmp xml
  case "$key" in
    # Vertical keys ("...VerticalTabBarBrowserToolbarIdentifier...") also
    # contain "BrowserToolbarIdentifier", so they must be excluded before the
    # Compact pattern below: the Vertical layout has no unified tab-bar item.
    *VerticalTabBar*) return 0 ;;
    *StandaloneTabBar*) item=InputFieldsToolbarIdentifier ;;
    *CompactTabBar*|*BrowserToolbarIdentifier*) item=UnifiedTabBarToolbarIdentifier ;;
    *) return 0 ;;
  esac
  items="$(toolbar_list "$key" "OrderedToolbarItemIdentifiers" || true)"
  [ -n "$items" ] || return 0
  printf '%s\n' "$items" | grep -qFx "$item" && return 0
  # Current Safari orders the input after navigation and before downloads or
  # sharing. Insert before the first surviving later item; if neither exists,
  # place it after BackForward, preserving all extension buttons and groups.
  idx="$(printf '%s\n' "$items" | wc -l | tr -d ' ')"
  for candidate in ShowDownloadsToolbarIdentifier ShareToolbarIdentifier NewTabToolbarIdentifier; do
    n="$(printf '%s\n' "$items" | awk -v x="$candidate" '$0 == x { print NR - 1; exit }')"
    [ -n "$n" ] && { idx="$n"; break; }
  done
  if [ "$idx" = "$(printf '%s\n' "$items" | wc -l | tr -d ' ')" ]; then
    n="$(printf '%s\n' "$items" | awk '$0 == "BackForwardToolbarIdentifier" { print NR; exit }')"
    [ -z "$n" ] || idx="$n"
  fi
  tmp="$(mktemp)"
  cp "$PLIST" "$tmp"
  /usr/libexec/PlistBuddy -c "Add \":$key:OrderedToolbarItemIdentifiers:$idx\" string $item" "$tmp" 2>/dev/null
  xml="$(/usr/libexec/PlistBuddy -x -c "Print \":$key\"" "$tmp" 2>/dev/null)"
  rm -f "$tmp"
  if [ -z "$xml" ] || ! defaults write com.apple.Safari "$key" "$xml" 2>/dev/null; then
    echo "    WARNING: could not restore address field in toolbar ${key#ExtensionsToolbarConfiguration }"
    failed=$((failed + 1)); return 0
  fi
  if toolbar_list "$key" "OrderedToolbarItemIdentifiers" | grep -qFx "$item"; then
    echo "    restored address field in toolbar ${key#ExtensionsToolbarConfiguration } (position $idx)"
    changed=$((changed + 1))
  else
    echo "    WARNING: address field did not take in toolbar ${key#ExtensionsToolbarConfiguration }"
    failed=$((failed + 1))
  fi
}

extension_toolbar_keys="$(plutil -convert xml1 -o - "$PLIST" 2>/dev/null \
  | sed -n 's/^\t<key>\(ExtensionsToolbarConfiguration [^<]*\)<\/key>$/\1/p')"
while IFS= read -r key; do
  [ -n "$key" ] && restore_extension_input "$key"
done <<< "$extension_toolbar_keys"

# ── Report ───────────────────────────────────────────────────────────────────
if [ "$changed" -gt 0 ] && pgrep -x Safari >/dev/null 2>&1; then
  echo "    NOTE: Safari is running — these apply at its next launch, and it"
  echo "          rewrites its own plist on quit. Quit and reopen Safari."
fi
[ "$failed" -gt 0 ] && echo "  Safari: $failed setting(s) could not be applied (see warnings above)."
[ "$changed" -eq 0 ] && [ "$failed" -eq 0 ] && echo "  Safari settings already current."
exit 0
