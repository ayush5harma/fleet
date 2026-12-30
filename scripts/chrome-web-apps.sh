#!/usr/bin/env bash
# Makes sure Chrome has built the app shim for every declared web app, so the
# Dock tiles that point at ~/Applications/Chrome Apps.localized/<name>.app
# resolve on a fresh Mac's first switch (2026-09-08).
#
# The web apps themselves are a Chrome policy (WebAppInstallForceList) in a
# configuration profile, /etc/system-config/chrome-web-apps.mobileconfig
# (the work host's default.nix declares them once and says why a
# profile: a plist in ~/Library/Preferences is only RECOMMENDED policy, which
# Chrome ignores for a force-install list). Only the owner can approve a
# profile, so while the installed list differs from the declared one this
# offers it -- `open` registers it and macOS shows "Profile Downloaded", once
# per profile content -- and stops: Chrome cannot build shims without it.
#
# Chrome installs the apps and writes the shims only while it RUNS, and
# nix-darwin restarts the Dock before this step, so without the launch below a
# fresh Mac shows a "?" tile per app until someone opens Chrome and logs out.
# This runs AS THE USER in the user's GUI session from the host's
# post-activation block, after install-apps (which is what puts Chrome on a
# Mac that lacks it). The everyday case -- every shim already there -- costs
# one directory test per app and no wait.
#
# A shortcut the user made by hand for the same page has its own app id, so
# Chrome may create "<name> 2.app" beside it; the Dock path is the declared
# name either way. Every OTHER Chrome profile (a throwaway --user-data-dir
# Chrome included) installs the same force-listed apps into this same folder,
# so a shim whose profile no longer exists goes to the Trash and only this
# profile's shims are ever adopted (2026-11-04). Always exits 0 when run for
# the switch: a rebuild never fails on Chrome.
#
# Usage: chrome-web-apps.sh <apps.tsv> <profile.mobileconfig>
#        chrome-web-apps.sh --check <apps.tsv>
#        chrome-web-apps.sh --adopt <apps.tsv>
#   apps.tsv: name<TAB>url per line. --check (for `pending`) prints nothing
#   and exits 0 when the installed profile carries exactly that list, every
#   shim exists and is this profile's, and none opens a sign-in page; else it
#   prints one line per finding and exits 1. --adopt (for the folder's
#   watcher, chrome-web-app-icons.sh --watch) only renames this profile's
#   shims to their declared names, the moment Chrome has built them: Chrome
#   builds a shim whenever it likes (a first sign-in, an update), a switch is
#   the only other thing that names it, and until then its Dock tile is "?"
#   (measured 2026-12-31: a shim built half an hour after the switch kept its
#   host name). It starts nothing, offers nothing and moves nothing away.

set -uo pipefail

APPS_DIR="$HOME/Applications/Chrome Apps.localized"
# Overridable so the offline suite can never launch the owner's Chrome, even
# when a regression leaves a declared tile missing.
CHROME_APP="${CHROME_WEB_APPS_CHROME_APP:-/Applications/Google Chrome.app}"
# Where macOS materialises a device profile's com.google.Chrome payload, and
# what Chrome reads as forced (mandatory) policy.
MANAGED="${CHROME_WEB_APPS_MANAGED_PLIST:-/Library/Managed Preferences/com.google.Chrome.plist}"
POLICY_TSV="${CHROME_WEB_APPS_POLICY_TSV:-/etc/system-config/chrome-policy.tsv}"
OFFERED="${CHROME_WEB_APPS_OFFERED:-$HOME/.local/state/system-config/chrome-web-apps.offered}"
LAUNCH_WAIT="${CHROME_WEB_APPS_LAUNCH_WAIT:-120}"
RUNNING_WAIT="${CHROME_WEB_APPS_RUNNING_WAIT:-30}"
# The real profile's data directory (no --user-data-dir), and where a shim of
# a deleted profile goes. Both overridable for the offline test.
CHROME_DATA_DIR="${CHROME_WEB_APPS_DATA_DIR:-$HOME/Library/Application Support/Google/Chrome}"
TRASH_DIR="${CHROME_WEB_APPS_TRASH:-$HOME/.Trash}"

check=0; adopt=0
case "${1:-}" in
  --check) check=1; shift ;;
  --adopt) adopt=1; shift ;;
esac
tsv="${1:-}"; profile="${2:-}"
if [ ! -r "$tsv" ]; then
  [ "$check$adopt" != 00 ] || echo "  NOTE: no Chrome web-app list at ${tsv:-<none>}"
  exit 0
fi

names=(); urls=()
while IFS=$'\t' read -r n u; do
  [ -n "$n" ] || continue
  names+=("$n"); urls+=("$u")
done <"$tsv"
[ "${#names[@]}" -gt 0 ] || exit 0

# The reason the installed policy is not the declared list, or nothing.
policy_gap() {
  local i got
  [ -r "$MANAGED" ] || { echo "the Chrome web-apps profile is not installed"; return; }
  for i in "${!names[@]}"; do
    got="$(/usr/bin/plutil -extract "WebAppInstallForceList.$i.url" raw -o - "$MANAGED" 2>/dev/null)"
    [ "$got" = "${urls[$i]}" ] || { echo "the installed Chrome web-apps profile is out of date (${names[$i]})"; return; }
    got="$(/usr/bin/plutil -extract "WebAppInstallForceList.$i.custom_name" raw -o - "$MANAGED" 2>/dev/null)"
    [ "$got" = "${names[$i]}" ] || { echo "the installed Chrome web-apps profile is out of date (${names[$i]})"; return; }
  done
  /usr/bin/plutil -extract "WebAppInstallForceList.${#names[@]}" raw -o - "$MANAGED" >/dev/null 2>&1 \
    && echo "the installed Chrome web-apps profile lists more apps than declared"
}
# The profile's other mandatory policies (Memory Saver, 2026-11-04). Kept
# apart from policy_gap on purpose: the web apps are installed either way, so
# a profile that only lacks these is offered again but never stops the shim
# cleanup below (the fresh-context review: until the owner approved the new
# profile, every switch would have exited before pruning anything).
extra_policy_gap() {
  local k v got
  [ -r "$MANAGED" ] && [ -r "$POLICY_TSV" ] || return 0
  while IFS=$'\t' read -r k v; do
    [ -n "$k" ] || continue
    got="$(/usr/bin/plutil -extract "$k" raw -o - "$MANAGED" 2>/dev/null)"
    [ "$got" = "$v" ] || { echo "the installed Chrome web-apps profile lacks the declared Chrome policy $k"; return; }
  done <"$POLICY_TSV"
}

# Which Chrome data directory a shim belongs to. Its CrAppModeUserDataDir is
# "<user data dir>/-/Web Applications/_crx_<app id>" (measured 2026-11-04).
# The force-install policy is machine-wide, so EVERY Chrome profile installs
# the declared apps and writes its shims into this one folder: on 2026-11-04
# it held 33 shims for 5 apps, 28 of them from throwaway Chromes that agent
# sessions had started with --user-data-dir under /private/tmp
# (claude-chrome-a11y, claude-bench-chrome, claude-chrome-strict, chrome-v2.*),
# their data directories long gone. The rename below had picked one of those
# as the dashboard tile, so the tile started a second Chrome on an empty scratch
# profile: a second Dock icon and a login page every time.
shim_data_dir() {
  local udd
  udd="$(/usr/bin/plutil -extract CrAppModeUserDataDir raw -o - "$1/Contents/Info.plist" 2>/dev/null)" || return 1
  # Any other shape (an older per-profile layout, a future one) is "unknown",
  # never "deleted": without the marker the whole path would be taken for the
  # data directory and a live shim could be moved.
  case "$udd" in */-/Web\ Applications/*) ;; *) return 1 ;; esac
  printf '%s' "${udd%%/-/Web Applications/*}"
}
ours() { [ "$(shim_data_dir "$1")" = "$CHROME_DATA_DIR" ]; }
# Matched in bash against one ps snapshot per pass: `ps | grep -F <path>`
# matched grep's OWN command line whenever ps caught it, so every shim looked
# running and nothing was cleaned (the offline suite, flaky by timing).
PS_SNAPSHOT=""
running() { [[ $PS_SNAPSHOT == *"$1/Contents/MacOS/"* ]]; }

# A start URL on a sign-in page. Chrome records the page an install LANDS on
# as the app's start URL and reinstalls a policy app only for a new url, so an
# app installed signed out re-runs its sign-in at every launch: an analytics
# app's opened its login path and went through single sign-on each time, its
# 30-day token cookie valid all along (2026-11-04). Judged on the path, any
# case, never the query (`?ref=/login` is not a sign-in page), plus a
# hash route (`#/login`), which is the path of a hash-routed app. A whole
# segment only: `/login-history` and `/auth-tokens` are not sign-in pages.
signin_url() {
  local u p f re
  u="$(printf '%s' "${1#*://}" | /usr/bin/tr '[:upper:]' '[:lower:]')"
  case "$u" in */*) p="/${u#*/}" ;; *) p=/ ;; esac
  f=""; case "$p" in *'#'*) f="${p#*#}" ;; esac
  p="${p%%#*}"; p="${p%%\?*}"; f="${f%%\?*}"
  re='/(login|log-in|log_in|signin|sign-in|sign_in|servicelogin|sso|saml|oauth2?|auth)([/.]|$)'
  [[ $p =~ $re ]] || { [[ $f == /* ]] && [[ $f =~ $re ]]; }
}
shim_url() { /usr/bin/plutil -extract CrAppModeShortcutURL raw -o - "$1/Contents/Info.plist" 2>/dev/null; }

# --adopt only gives shims their names: the policy is the switch's business.
gap=""; extra_gap=""
if [ "$adopt" -eq 0 ]; then
  gap="$(policy_gap)"
  extra_gap="$(extra_policy_gap)"
fi
if [ "$check" -eq 1 ]; then
  [ -n "$gap" ] && { echo "$gap"; exit 1; }
  [ -n "$extra_gap" ] && { echo "$extra_gap"; exit 1; }
  # The policy is right; say so too when Chrome has not acted on it yet, so
  # `pending` does not go quiet over five "?" tiles.
  unbuilt=(); foreign=(); signin=()
  for i in "${!names[@]}"; do
    n="${names[$i]}"
    if [ ! -d "$APPS_DIR/$n.app" ]; then unbuilt+=("$n")
    elif ! ours "$APPS_DIR/$n.app"; then foreign+=("$n")
    elif u="$(shim_url "$APPS_DIR/$n.app")" && signin_url "$u" && ! signin_url "${urls[$i]}"; then
      signin+=("$n")
    fi
  done
  # Its own line, ahead of the others: pending gives it its own remedy.
  [ "${#signin[@]}" -eq 0 ] \
    || echo "Chrome web app(s) open their sign-in page at every launch (installed while signed out): $(IFS=,; echo "${signin[*]}")"
  [ "${#unbuilt[@]}" -eq 0 ] && [ "${#foreign[@]}" -eq 0 ] && [ "${#signin[@]}" -eq 0 ] && exit 0
  [ "${#unbuilt[@]}" -eq 0 ] || echo "Chrome has the web-apps policy but has not built: $(IFS=,; echo "${unbuilt[*]}")"
  if [ "${#foreign[@]}" -gt 0 ]; then
    f=()
    for n in "${foreign[@]}"; do f+=("$n ($(shim_data_dir "$APPS_DIR/$n.app" || echo unknown))"); done
    # One line: pending prints it as one item. Not "the next switch replaces
    # it": the switch moves a shim only once that profile's folder is gone.
    echo "Dock tile(s) open another Chrome profile, not yours: $(IFS=,; echo "${f[*]}")"
  fi
  exit 1
fi

offer_profile() {
  echo "        approve it once: System Settings > General > Device Management > \"Chrome web apps (system-config)\" > Install"
  [ -r "$profile" ] || return 0
  local sum
  sum="$(/usr/bin/shasum -a 256 "$profile" | /usr/bin/awk '{print $1}')"
  # Offered once per profile content: a second `open` of the same file only
  # repeats the notification on every switch.
  if [ "$(cat "$OFFERED" 2>/dev/null)" != "$sum" ]; then
    if /usr/bin/open "$profile" 2>/dev/null; then
      /usr/bin/open "x-apple.systempreferences:com.apple.Profiles-Settings.extension" 2>/dev/null || true
      mkdir -p "$(dirname "$OFFERED")" && printf '%s\n' "$sum" >"$OFFERED"
      echo "        offered: the profile is waiting in that pane now"
    fi
  else
    echo "        (offered already; to offer it again: open $profile)"
  fi
}

if [ -n "$gap" ]; then
  echo "  NOTE: $gap, so Chrome builds none of its web apps ($(IFS=,; echo "${names[*]}"))"
  offer_profile
  exit 0
fi
if [ -n "$extra_gap" ]; then
  echo "  NOTE: $extra_gap; the web apps are unaffected"
  offer_profile
fi

host_of() { local h="${1#*://}"; printf '%s' "${h%%/*}"; }
# CHROME_WEB_APPS_NO_DOCK=1 is the offline test's: it must never restart the
# owner's Dock.
restart_dock() { [ "${CHROME_WEB_APPS_NO_DOCK:-0}" = 1 ] || /usr/bin/killall Dock >/dev/null 2>&1 || true; }

# A shim whose data directory no longer exists can never launch the app it
# names, and Chrome's own profile ignores it (it neither updates nor deletes
# a bundle for another data directory), so it stays for ever. To the Trash,
# never removed: recoverable for 30 days. A shim of a data directory that
# still exists (a second profile, Canary, a test Chrome still running) is
# left alone, and so is a running one.
changed=""
trash_shim() {
  local shim="$1" base dest
  base="$(basename "$shim" .app)"
  dest="$TRASH_DIR/$base $(/bin/date +%Y%m%d-%H%M%S).app"
  /bin/mkdir -p "$TRASH_DIR" && /bin/mv -n "$shim" "$dest" 2>/dev/null && [ ! -e "$shim" ]
}
prune_orphans() {
  local shim dd id trashed=() kept=()
  PS_SNAPSHOT="$(/bin/ps -axww -o command=)"
  for shim in "$APPS_DIR"/*.app; do
    [ -d "$shim" ] || continue
    id="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$shim/Contents/Info.plist" 2>/dev/null)" || continue
    case "$id" in com.google.Chrome.app.*) ;; *) continue ;; esac
    dd="$(shim_data_dir "$shim")" || continue
    [ "$dd" = "$CHROME_DATA_DIR" ] && continue
    [ -d "$dd" ] && continue
    running "$shim" && continue
    if trash_shim "$shim"; then trashed+=("$(basename "$shim")"); changed=1
    else kept+=("$(basename "$shim")"); fi
  done
  [ "${#trashed[@]}" -eq 0 ] || echo "  moved ${#trashed[@]} Chrome shim(s) of deleted Chrome profiles to the Trash: $(IFS=,; echo "${trashed[*]}")"
  # ~/.Trash is TCC-protected and the switch runs this through launchctl
  # asuser and sudo, so a refused move must be visible, not swallowed.
  [ "${#kept[@]}" -eq 0 ] || echo "  NOTE: could not move to the Trash (left in place): $(IFS=,; echo "${kept[*]}")"
}

# Chrome names a shim after the page title at install (measured 2026-10-26:
# a dashboard's login redirect gave "Log in.app", an untitled page
# "<host name>.app"; on 2026-11-04 the dashboard app was still
# "<host>:dashboards:<id>.app"), while the Dock tiles and the
# icon step address the declared name. So THIS profile's shim on a declared
# app's host is renamed to it, an exact start-URL match first. Chrome looks a
# shim up by bundle id inside this folder (web_app_shortcut_mac.mm,
# SearchForBundlesById over GetChromeAppsFolder), so the renamed bundle is
# still the one it updates. A tile that belongs to another, still existing
# profile is reported and left.
foreign_noted=""
adopt_shims() {
  local i shim url base n declared pass
  for i in "${!names[@]}"; do
    if [ -d "$APPS_DIR/${names[$i]}.app" ]; then
      # Once per run: the wait loop calls this every 2 s. Not from --adopt:
      # the watcher runs at every change of the folder, and `pending` (--check)
      # already names such a tile.
      if [ "$adopt" -eq 0 ] && ! ours "$APPS_DIR/${names[$i]}.app" && [[ $foreign_noted != *"|$i|"* ]]; then
        echo "  NOTE: \"${names[$i]}.app\" belongs to another Chrome profile ($(shim_data_dir "$APPS_DIR/${names[$i]}.app" || echo unknown)); left alone"
        foreign_noted+="|$i|"
      fi
      continue
    fi
    for pass in exact host; do
      for shim in "$APPS_DIR"/*.app; do
        [ -d "$shim" ] || continue
        base="$(basename "$shim" .app)"
        declared=0
        for n in "${names[@]}"; do [ "$n" = "$base" ] && declared=1; done
        [ "$declared" -eq 1 ] && continue
        ours "$shim" || continue
        url="$(/usr/bin/plutil -extract CrAppModeShortcutURL raw -o - "$shim/Contents/Info.plist" 2>/dev/null)" || continue
        if [ "$pass" = exact ]; then [ "$url" = "${urls[$i]}" ] || continue
        else [ "$(host_of "$url")" = "$(host_of "${urls[$i]}")" ] || continue; fi
        /bin/mv -n "$shim" "$APPS_DIR/${names[$i]}.app" && [ ! -e "$shim" ] && changed=1 \
          && echo "  renamed Chrome's \"$base.app\" to \"${names[$i]}.app\" (the declared name)"
        continue 3
      done
    done
  done
}

missing_names() {   # prints the declared names with no shim yet
  local n
  for n in "${names[@]}"; do [ -d "$APPS_DIR/$n.app" ] || printf '%s\n' "$n"; done
}
join() { local IFS=', '; printf '%s' "$*"; }

if [ "$adopt" -eq 1 ]; then
  adopt_shims
  [ -z "$changed" ] || restart_dock
  exit 0
fi

prune_orphans
adopt_shims
missing=()
while IFS= read -r n; do [ -n "$n" ] && missing+=("$n"); done < <(missing_names)
[ "${#missing[@]}" -gt 0 ] || { [ -z "$changed" ] || restart_dock; exit 0; }

if [ ! -d "$CHROME_APP" ]; then
  echo "  NOTE: Google Chrome is not installed -- its web apps ($(join "${missing[@]}")) get their Dock tiles once it is"
  exit 0
fi

launched=0
deadline=$RUNNING_WAIT
if ! /usr/bin/pgrep -xq "Google Chrome"; then
  # Windowless and hidden: Chrome loads the profile, applies the policy and
  # writes the shims without a first-run or restore window in the way.
  if /usr/bin/open -g -j -a "Google Chrome" --args --no-startup-window 2>/dev/null; then
    launched=1
    deadline=$LAUNCH_WAIT
    echo "  Chrome launched windowless to build the web-app shims: $(join "${missing[@]}")"
  else
    echo "  NOTE: could not launch Google Chrome to build its web-app shims ($(join "${missing[@]}"))"
    exit 0
  fi
else
  # Chrome reloads platform policy by itself, so the only thing to do is wait a
  # little and say so if it has not finished. A restart of Chrome is what
  # finishes it, and that is the user's to do: killing their browser in the
  # middle of a switch is not an option.
  echo "  Chrome is running; waiting up to ${RUNNING_WAIT}s for it to build: $(join "${missing[@]}")"
fi

waited=0
while [ "$waited" -lt "$deadline" ]; do
  adopt_shims
  missing=()
  while IFS= read -r n; do [ -n "$n" ] && missing+=("$n"); done < <(missing_names)
  [ "${#missing[@]}" -eq 0 ] && break
  sleep 2; waited=$((waited + 2))
done

if [ "$launched" -eq 1 ]; then
  # Quit only the windowless instance this script started: if the user
  # clicked a Dock tile during the wait, Chrome now has a window and is theirs.
  windows=$(/usr/bin/osascript -e 'tell application "Google Chrome" to count windows' 2>/dev/null || echo 1)
  case "$windows" in
    0) /usr/bin/osascript -e 'tell application "Google Chrome" to quit' >/dev/null 2>&1 || true ;;
    *) echo "  Chrome acquired a window during the wait; leaving it open" ;;
  esac
fi

if [ "${#missing[@]}" -gt 0 ]; then
  echo "  NOTE: Chrome has not built the shim(s) for: $(join "${missing[@]}") -- quit and reopen Chrome once; the Dock tiles resolve on the next switch (or: killall Dock)"
  exit 0
fi

echo "  Chrome web apps ready under ~/Applications/Chrome Apps.localized: $(join "${names[@]}")"
# nix-darwin restarted the Dock before the shims existed; do it once more so
# the tiles stop showing "?".
restart_dock
exit 0
