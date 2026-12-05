# Apple Mail — the Inbox Zero setup that a rebuild can reproduce. Two pieces,
# both idempotent, both run on every switch: mail-quick-actions.sh makes
# Control-Shift-F / W / R (Automator Quick Actions scoped to Mail) file the
# selected messages into the Follow Up / Waiting / Read Through mailbox of the
# message's OWN account (a Gmail message gets its Gmail label, an Exchange
# message its Exchange folder); mail-mailboxes.sh creates those three mailboxes
# server-side on every IMAP account Mail knows (iCloud, Gmail), so a fresh Mac
# gets them back the first time it switches with Mail open — Exchange accounts
# are skipped on purpose (a Mac-created Exchange folder never shows on iOS) and
# pending-setup names any that still lack them. Everything else lives on the
# servers (Gmail labels, their IMAP visibility, Auto-Expunge, filters) or on
# each device by hand (iPhone swipe options, Categories off, the Accessibility
# grant for the runner).
{ lib, osConfig, userHome, scriptsDir, ... }: {
  # sc.features.mailRules (hosts/common/sc.nix).
  config = lib.mkIf osConfig.sc.features.mailRules {
  # A failure here must never abort a switch (the 2026-09-04 first run did,
  # on a PATH without /usr/bin): report it and move on, the next switch retries.
  home.activation.mailQuickActions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    HOME=${userHome} $DRY_RUN_CMD /bin/bash ${scriptsDir}/mail-quick-actions.sh \
      || echo "mail-quick-actions: failed, the Mail filing keys were not (re)installed" >&2
  '';
  # Only talks to Mail when Mail is already running: a rebuild never launches
  # apps. With Mail closed it prints the one-line hint and moves on.
  home.activation.mailMailboxes = lib.hm.dag.entryAfter [ "mailQuickActions" ] ''
    HOME=${userHome} $DRY_RUN_CMD /bin/bash ${scriptsDir}/mail-mailboxes.sh \
      || echo "mail-mailboxes: failed, run it by hand with Mail open" >&2
  '';
};
}
