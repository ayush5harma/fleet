#!/usr/bin/env bash
# mail-mailboxes.sh — the three Inbox Zero folders on every Mail account.
#
# Ensures Follow Up / Waiting / Read Through exist as top-level mailboxes on
# each IMAP account in Apple Mail (iCloud and Gmail: Mail creates them on the
# server, so a Gmail account gets three IMAP-visible labels), which is what
# the Control-Shift-F/W/R filing keys and the iPhone's Move picker file into.
# Idempotent: existing mailboxes are left alone.
#
# Exchange accounts are deliberately SKIPPED: a folder Mac Mail creates over
# EWS is visible to Mac Mail but never to iOS Mail (measured 2026-09-05, the
# Microsoft account: not after a resync, not after a rename). Those three
# folders have to be created from the iPhone (Mail > Mailboxes > Edit > New
# Mailbox, location = the Exchange account); the script reports which
# Exchange accounts still lack them, and pending-setup repeats that line.
#
# Runs on every switch (home/mail.nix) and by hand as `mail-mailboxes`. It
# only talks to Mail when Mail is already running — a rebuild must not launch
# apps — and never fails the switch.
#
# Usage: mail-mailboxes.sh [--check]     --check: report only, create nothing
set -uo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"

MODE="ensure"
[ "${1:-}" = "--check" ] && MODE="check"

log() { printf 'mail-mailboxes: %s\n' "$*"; }

if ! pgrep -x Mail >/dev/null 2>&1; then
  log "Mail is not running; run \`mail-mailboxes\` with Mail open after adding accounts"
  exit 0
fi

# One Apple event round per account; bounded so a busy Mail cannot stall a
# switch (the whole thing measured ~2 s with seven accounts).
result="$(osascript - "$MODE" <<'EOF' 2>&1
on run argv
	set mode to item 1 of argv
	set wanted to {"Follow Up", "Waiting", "Read Through"}
	set out to ""
	with timeout of 60 seconds
		tell application "Mail"
			repeat with acct in accounts
				if enabled of acct then
					set an to name of acct
					set t to (account type of acct) as text
					set have to name of mailboxes of acct
					set missing to {}
					repeat with w in wanted
						if have does not contain {w as text} then set end of missing to (w as text)
					end repeat
					if (count of missing) is 0 then
						set out to out & "ok " & an & linefeed
					else if t is "imap" or t is "iCloud" then
						if mode is "check" then
							set out to out & "missing " & an & ": " & (missing as text) & linefeed
						else
							repeat with m in missing
								try
									make new mailbox with properties {name:(m as text)} at acct
									set out to out & "created " & an & ": " & (m as text) & linefeed
								on error e
									set out to out & "failed " & an & ": " & (m as text) & " (" & e & ")" & linefeed
								end try
							end repeat
						end if
					else
						set out to out & "exchange " & an & ": create from the iPhone: " & (missing as text) & linefeed
					end if
				end if
			end repeat
		end tell
	end timeout
	return out
end run
EOF
)"
status=$?
if [ "$status" -ne 0 ]; then
  log "could not query Mail (${result})"
  exit 0
fi

printf '%s\n' "$result" | sed '/^$/d' | while IFS= read -r line; do log "$line"; done
exit 0
