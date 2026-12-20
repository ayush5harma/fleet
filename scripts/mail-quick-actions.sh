#!/usr/bin/env bash
# mail-quick-actions.sh — the three Inbox Zero filing keys for Apple Mail.
#
# Installs three Mail-only Quick Actions (Automator services) into
# ~/Library/Services and binds them in the Services keyboard-shortcut table:
#
#   Control-Shift-F  File to Follow Up
#   Control-Shift-W  File to Waiting
#   Control-Shift-R  File to Read Through
#
# Each one moves the selected messages into the SAME-NAMED mailbox of the
# message's OWN account, so the move syncs back as a Gmail label, an Exchange
# folder or an iCloud folder. Mail's native "Move to Favorite Mailbox"
# (Control-Command-1..9) targets one specific account's mailbox and would drag
# a Gmail message into the iCloud folder — a cross-account copy, not a label.
# No third-party app is involved (BetterTouchTool was dropped 2026-09-04).
#
# Idempotent: bundles are rewritten in place and the pbs entries re-added on
# every run, so home/mail.nix calls it on every switch. The Services menu
# picks the new entries up after `pbs -flush`; if that fails (no user session,
# e.g. a headless activation) the entries are still on disk and appear at the
# next login. Never fails the switch.
#
# Usage: mail-quick-actions.sh [--dry-run]
set -euo pipefail

# Home Manager's activation PATH is store-only and lacks /usr/bin, where
# uuidgen, plutil, defaults and pbs all live; sc_seed_path (scripts/lib/paths.sh)
# appends the system directories.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
# sc_override_pane_path: the Privacy & Security section name for this macOS.
# shellcheck disable=SC1091
. "$_LIBDIR/privacy-pane.sh"
unset _LIBDIR
sc_seed_path

DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

SERVICES_DIR="${HOME}/Library/Services"
PBS=/System/Library/CoreServices/pbs
MAIL_APP=/System/Applications/Mail.app
MAIL_ID=com.apple.mail

# "<mailbox name>|<key>" — the key is bound with Control-Shift.
ACTIONS=(
  "Follow Up|f"
  "Waiting|w"
  "Read Through|r"
)

log() { printf 'mail-quick-actions: %s\n' "$*"; }

# The AppleScript the service runs performs Mail's OWN move — the Message >
# Move To menu — on the current selection, picking the folder entry under the
# selected messages' account. Why not the `move` verb, and why GUI scripting
# needs a one-time Accessibility grant (the -1719 refusal, DENIED_MARKER,
# pending-setup): see the mail-quick-actions.sh bullet in the root CLAUDE.md.
#
# The Move To submenu is flat: a disabled account-name header followed by
# that account's mailboxes, repeated per account, so the folder is found by
# walking the items and remembering the last header seen. A selection
# spanning several accounts is refused rather than filed into one account's
# folder (the cross-account-copy trap Control-Command-N has).
DENIED_MARKER="${HOME}/.cache/system-config/mail-quick-actions.accessibility-denied"
RUNNER_XPC="/System/Library/Frameworks/AppKit.framework/Versions/C/XPCServices/WorkflowServiceRunner.xpc"

applescript_source() {
  local folder="$1"
  cat <<EOF
on run {input, parameters}
	set folderName to "${folder}"
	set acctName to ""
	tell application "Mail"
		set sel to (get selection)
		if (count of sel) is 0 then return input
		set acctName to name of account of mailbox of item 1 of sel
		repeat with msg in sel
			if name of account of mailbox of msg is not acctName then
				display notification "Select messages from one account at a time" with title "File to " & folderName
				return input
			end if
		end repeat
	end tell
	try
		tell application "System Events"
			tell process "Mail"
				set frontmost to true
				click menu bar item "Message" of menu bar 1
				delay 0.2
				set moveItem to menu item "Move to" of menu "Message" of menu bar 1
				click moveItem
				delay 0.4
				set target to missing value
				set currentAcct to ""
				repeat with entry in menu items of menu 1 of moveItem
					set n to name of entry
					if n is not missing value then
						if n is acctName then
							set currentAcct to n
						else if currentAcct is acctName and n is folderName then
							set target to entry
							exit repeat
						end if
					end if
				end repeat
				if target is missing value then
					key code 53
					key code 53
					display notification "No \\"" & folderName & "\\" mailbox in account " & acctName with title "File to " & folderName
					return input
				end if
				click target
			end tell
		end tell
		do shell script "rm -f " & quoted form of "${DENIED_MARKER}"
	on error errText number errNum
		if errNum is -1719 then
			do shell script "mkdir -p " & quoted form of "${DENIED_MARKER%/*}" & " && date '+%Y-%m-%d %H:%M:%S' > " & quoted form of "${DENIED_MARKER}"
			display notification "Grant Accessibility to Automator Workflow Runner once (System Settings > Privacy & Security; run 'pending' for the pane and the path)" with title "File to " & folderName
		else
			display notification errText with title "File to " & folderName & " failed"
		end if
	end try
	return input
end run
EOF
}

# A UUID-shaped digest of a string. /sbin/md5 by absolute path: the PATH here
# is Nix-first and coreutils has no md5.
uuid_for() {
  /sbin/md5 -q -s "$1" | tr 'a-f' 'A-F' | sed -E 's/^(.{8})(.{4})(.{4})(.{4})(.{12})$/\1-\2-\3-\4-\5/'
}

write_bundle() {
  local folder="$1" label="$2"
  local bundle="${SERVICES_DIR}/${label}.workflow"
  local contents="${bundle}/Contents"
  local uuid1 uuid2 uuid3 source
  # Deterministic UUIDs (a digest of the label, shaped 8-4-4-4-12): fresh
  # uuidgen values made every switch rewrite all three bundles with different
  # bytes and re-register them, so a clean second switch was never a no-op.
  # Automator only needs the ids unique within the workflow, not random.
  uuid1=$(uuid_for "$label:input"); uuid2=$(uuid_for "$label:output"); uuid3=$(uuid_for "$label:action")
  # The source is embedded in plist XML text: escape the three characters
  # XML reserves (AppleScript's `&` concatenation is the one that bites).
  source=$(applescript_source "$folder" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')

  if [ "$DRY_RUN" = 1 ]; then
    log "would write ${bundle}"
    return
  fi
  mkdir -p "$contents"

  # Generated into .new files first, compared, and installed only on a real
  # change (the "wrote" line then means something); see the end of the function.
  cat > "${contents}/Info.plist.new" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>NSServices</key>
	<array>
		<dict>
			<key>NSBackgroundColorName</key>
			<string>background</string>
			<key>NSIconName</key>
			<string>NSActionTemplate</string>
			<key>NSMenuItem</key>
			<dict>
				<key>default</key>
				<string>${label}</string>
			</dict>
			<key>NSMessage</key>
			<string>runWorkflowAsService</string>
			<key>NSRequiredContext</key>
			<dict>
				<key>NSApplicationIdentifier</key>
				<string>${MAIL_ID}</string>
			</dict>
		</dict>
	</array>
</dict>
</plist>
EOF

  cat > "${contents}/document.wflow.new" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AMApplicationBuild</key>
	<string>528</string>
	<key>AMApplicationVersion</key>
	<string>2.10</string>
	<key>AMDocumentVersion</key>
	<string>2</string>
	<key>actions</key>
	<array>
		<dict>
			<key>action</key>
			<dict>
				<key>AMAccepts</key>
				<dict>
					<key>Container</key>
					<string>List</string>
					<key>Optional</key>
					<true/>
					<key>Types</key>
					<array>
						<string>com.apple.applescript.object</string>
					</array>
				</dict>
				<key>AMActionVersion</key>
				<string>1.0.2</string>
				<key>AMApplication</key>
				<array>
					<string>Automator</string>
				</array>
				<key>AMParameterProperties</key>
				<dict>
					<key>source</key>
					<dict/>
				</dict>
				<key>AMProvides</key>
				<dict>
					<key>Container</key>
					<string>List</string>
					<key>Types</key>
					<array>
						<string>com.apple.applescript.object</string>
					</array>
				</dict>
				<key>ActionBundlePath</key>
				<string>/System/Library/Automator/Run AppleScript.action</string>
				<key>ActionName</key>
				<string>Run AppleScript</string>
				<key>ActionParameters</key>
				<dict>
					<key>source</key>
					<string>${source}</string>
				</dict>
				<key>BundleIdentifier</key>
				<string>com.apple.Automator.RunScript</string>
				<key>CFBundleVersion</key>
				<string>1.0.2</string>
				<key>CanShowSelectedItemsWhenRun</key>
				<false/>
				<key>CanShowWhenRun</key>
				<true/>
				<key>Category</key>
				<array>
					<string>AMCategoryUtilities</string>
				</array>
				<key>Class Name</key>
				<string>RunScriptAction</string>
				<key>InputUUID</key>
				<string>${uuid1}</string>
				<key>Keywords</key>
				<array>
					<string>Run</string>
				</array>
				<key>OutputUUID</key>
				<string>${uuid2}</string>
				<key>UUID</key>
				<string>${uuid3}</string>
				<key>UnlocalizedApplications</key>
				<array>
					<string>Automator</string>
				</array>
				<key>arguments</key>
				<dict>
					<key>0</key>
					<dict>
						<key>default value</key>
						<string>${source}</string>
						<key>name</key>
						<string>source</string>
						<key>required</key>
						<string>0</string>
						<key>type</key>
						<string>0</string>
						<key>uuid</key>
						<string>0</string>
					</dict>
				</dict>
				<key>isViewVisible</key>
				<integer>1</integer>
				<key>location</key>
				<string>309.000000:253.000000</string>
				<key>nibPath</key>
				<string>/System/Library/Automator/Run AppleScript.action/Contents/Resources/Base.lproj/main.nib</string>
			</dict>
			<key>isViewVisible</key>
			<integer>1</integer>
		</dict>
	</array>
	<key>connectors</key>
	<dict/>
	<key>workflowMetaData</key>
	<dict>
		<key>applicationBundleID</key>
		<string>${MAIL_ID}</string>
		<key>applicationBundleIDsByPath</key>
		<dict>
			<key>${MAIL_APP}</key>
			<string>${MAIL_ID}</string>
		</dict>
		<key>applicationPath</key>
		<string>${MAIL_APP}</string>
		<key>applicationPaths</key>
		<array>
			<string>${MAIL_APP}</string>
		</array>
		<key>backgroundColorName</key>
		<string>background</string>
		<key>inputTypeIdentifier</key>
		<string>com.apple.Automator.nothing</string>
		<key>outputTypeIdentifier</key>
		<string>com.apple.Automator.nothing</string>
		<key>presentationMode</key>
		<integer>15</integer>
		<key>processesInput</key>
		<integer>0</integer>
		<key>serviceApplicationBundleID</key>
		<string>${MAIL_ID}</string>
		<key>serviceApplicationPath</key>
		<string>${MAIL_APP}</string>
		<key>serviceInputTypeIdentifier</key>
		<string>com.apple.Automator.nothing</string>
		<key>serviceOutputTypeIdentifier</key>
		<string>com.apple.Automator.nothing</string>
		<key>serviceProcessesInput</key>
		<integer>0</integer>
		<key>systemImageName</key>
		<string>NSActionTemplate</string>
		<key>useAutomaticInputType</key>
		<integer>0</integer>
		<key>workflowTypeIdentifier</key>
		<string>com.apple.Automator.servicesMenu</string>
	</dict>
</dict>
</plist>
EOF

  if ! plutil -lint -s "${contents}/Info.plist.new" "${contents}/document.wflow.new"; then
    log "ERROR: generated plist for '${label}' does not parse" >&2
    rm -f "${contents}/Info.plist.new" "${contents}/document.wflow.new"
    return 1
  fi
  local changed=0 f
  for f in Info.plist document.wflow; do
    if [ -f "${contents}/$f" ] && cmp -s "${contents}/$f.new" "${contents}/$f"; then
      rm -f "${contents}/$f.new"
    else
      mv -f "${contents}/$f.new" "${contents}/$f"; changed=1
    fi
  done
  [ "$changed" -eq 1 ] && log "wrote ${bundle}"
  return 0
}

# The Services shortcut table lives in the pbs defaults domain, keyed by
# "(null) - <menu title> - <NSMessage>" for Automator services. Modifier
# glyphs: ^ control, $ shift, ~ option, @ command; the key itself is lower
# case. Control-Shift-<letter> is free in Mail (its own bindings use
# Command / Control-Command / Shift-Command), so the service wins.
bind_key() {
  local label="$1" key="$2"
  local entry="(null) - ${label} - runWorkflowAsService"
  if [ "$DRY_RUN" = 1 ]; then
    log "would bind Control-Shift-$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]') -> ${label}"
    return
  fi
  # Read before writing: `defaults write -dict-add` rewrites the pbs plist
  # even when nothing changes, so every switch moved its mtime and logged
  # "bound" (measured 2026-09-20 while proving the setup idempotent: the
  # bundles were byte-identical across runs, only this plist kept moving).
  # A binding already at the wanted key is reported as ok and left alone.
  local current
  current=$(defaults export pbs - 2>/dev/null | /usr/bin/plutil -extract "NSServicesStatus.${entry}.key_equivalent" raw -o - - 2>/dev/null || true)
  if [ "$current" = "^\$${key}" ]; then
    log "ok Control-Shift-$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]') -> ${label}"
    return
  fi
  # The key is passed in plist syntax (quoted), otherwise `defaults` tries to
  # parse the leading "(null)" as an array literal and rejects it.
  defaults write pbs NSServicesStatus -dict-add "\"${entry}\"" \
    "{ enabled_context_menu = 1; enabled_services_menu = 1; key_equivalent = \"^\$${key}\"; presentation_modes = { ContextMenu = 1; ServicesMenu = 1; }; }"
  log "bound Control-Shift-$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]') -> ${label}"
}

mkdir -p "$SERVICES_DIR"
for spec in "${ACTIONS[@]}"; do
  folder="${spec%%|*}"
  key="${spec##*|}"
  label="File to ${folder}"
  write_bundle "$folder" "$label"
  bind_key "$label" "$key"
done

if [ "$DRY_RUN" = 0 ]; then
  # Re-scan ~/Library/Services so the entries show up without a re-login.
  # Needs the user's GUI session; a headless activation just logs and moves on.
  if "$PBS" -flush 2>/dev/null; then
    log "services registry flushed"
  else
    log "pbs -flush unavailable in this session; entries appear at next login"
  fi
  if [ -f "$DENIED_MARKER" ]; then
    log "keys are blocked until Automator Workflow Runner is granted Accessibility (last refusal $(cat "$DENIED_MARKER")):"
    log "  System Settings > $(sc_override_pane_path) > + > Shift-Cmd-G > $RUNNER_XPC > Open"
  fi
fi
exit 0
