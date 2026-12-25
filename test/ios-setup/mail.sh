#!/usr/bin/env bash
#
# Mail: what kind each account is, the profile built from them (never a
# password), and when it is held back because it would add accounts twice.
#
#   bash test/ios-setup/mail.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

python3 - <<'EOF'
import plistlib
from harness import *
from iossetup import mail

def account(address, kind="imap", server="imap.example.org", **more):
    return dict({"name": address.split("@")[1], "type": kind, "enabled": True, "addresses": [address],
                 "server": server, "port": 993, "ssl": True}, **more)

cases = {
    "iCloud by its type": (account("owner@example.com", "iCloud", None), "icloud"),
    "iCloud by its server": (account("owner@example.com", "imap", "p01-imap.mail.me.com"), "icloud"),
    "Google Workspace by its server": (account("owner@example.com", "imap", "imap.gmail.com"), "google"),
    "Exchange with no server": (account("owner@example.com", "unknown", None), "exchange"),
    "Exchange on Microsoft 365": (account("owner@example.com", "imap", "outlook.office365.com"), "exchange"),
    "Exchange by a tenant domain": (account("owner@example.onmicrosoft.com"), "exchange"),
    "IMAP": (account("owner@example.org"), "imap"),
    "POP": (account("owner@example.org", "pop", "pop.example.org"), "pop"),
    "anything else": (account("owner@example.org", "smtp", "mail.example.org"), "manual"),
}
for what, (value, want) in cases.items():
    equal(f"classify: {what}", mail.classify(value), want)

accounts = [
    account("cloud@example.com", "iCloud", None),
    account("work@example.com", "imap", "imap.gmail.com", full_name="Test Owner", password="sentinel-secret"),
    account("staff@example.onmicrosoft.com", "unknown", None, password="sentinel-secret"),
    account("owner@example.org", user="owner", password="sentinel-secret",
            smtp={"server": "smtp.example.org", "port": 465, "ssl": True, "user": "owner"}),
    account("old@example.org", "pop", "pop.example.org"),
]
raw = mail.build_profile(accounts)
profile = plistlib.loads(raw)
payloads = {p["EmailAddress"]: p for p in profile["PayloadContent"]}
equal("one payload per account that needs one", {a: p["PayloadType"] for a, p in payloads.items()}, {
    "work@example.com": "com.apple.google-oauth",
    "staff@example.onmicrosoft.com": "com.apple.eas.account",
    "owner@example.org": "com.apple.mail.managed"})

def keys(value):
    if isinstance(value, dict):
        for k, v in value.items():
            yield k
            yield from keys(v)
    elif isinstance(value, list):
        for v in value:
            yield from keys(v)

# Apple's password keys; OutgoingPasswordSameAsIncomingPassword is a flag.
equal("no password key in it", set(keys(profile)) & {"Password", "IncomingPassword", "OutgoingPassword"}, set())
check("and no password from the input leaks through", b"sentinel-secret" not in raw)
equal("IMAP keeps the servers and ports Mail reported",
      [payloads["owner@example.org"][k] for k in ("IncomingMailServerHostName", "IncomingMailServerPortNumber",
                                                   "OutgoingMailServerHostName", "OutgoingMailServerPortNumber")],
      ["imap.example.org", 993, "smtp.example.org", 465])
equal("Exchange signs in with modern auth",
      (payloads["staff@example.onmicrosoft.com"]["OAuth"], payloads["staff@example.onmicrosoft.com"]["Host"]),
      (True, "outlook.office365.com"))

again = plistlib.loads(mail.build_profile(list(reversed(accounts))))
ident = lambda d: (d["PayloadIdentifier"], d["PayloadUUID"],
                   sorted((p["EmailAddress"], p["PayloadIdentifier"], p["PayloadUUID"]) for p in d["PayloadContent"]))
equal("identifiers are the same on a second build", ident(again), ident(profile))
equal("and differ per account", len({p["PayloadUUID"] for p in payloads.values()}), 3)
equal("nothing to send for iCloud and POP alone", mail.build_profile([accounts[0], accounts[4]]), None)
equal("an address is masked in output", mail.masked("owner@example.org"), "ow***@example.org")

# ── The stage ───────────────────────────────────────────────────────────────
put("accounts.json", accounts + [account("off@example.org", enabled=False), account("skip@example.org")])
on = {"mail": {"enabled": True, "skip": ["skip@example.org"]}}
seed()
dev, out = device()
m = manifest(on)
equal("disabled accounts are not listed", len(mail.mac_accounts(dev)), 6)

clear_calls()
mail.run(manifest({}), dev, out)
equal("off by default: Mail on the Mac is not even asked", calls("osascript"), [])

report = mail.run(m, dev, out)
text = out.out.getvalue()
check("an unknown number of accounts on the device: nothing is sent",
      "profile_sent" not in report and "a second time" in text, text)
equal("so nothing changes", changes(), [])
check("no whole address is printed", "owner@example.org" not in text and "skip@" not in text, text)

dry, dry_out = device(dry_run=True)
clear_calls()
mail.run(m, dry, dry_out, send=True)
equal("a dry send sends nothing", changes(), [])
check("and writes no profile", not (W / "state" / UDID / "mail-accounts.mobileconfig").exists())

clear_calls()
report = mail.run(m, dev, out, send=True)
path = W / "state" / UDID / "mail-accounts.mobileconfig"
equal("send sends it", (report.get("profile_sent"), [c["argv"][:2] for c in changes()]), (True, [["profile", "install"]]))
equal("kept readable by the owner alone", path.stat().st_mode & 0o777, 0o600)
equal("the skipped account is not in it",
      sorted(p["EmailAddress"] for p in plistlib.loads((STUB / "profile-sent").read_bytes())["PayloadContent"]),
      ["owner@example.org", "staff@example.onmicrosoft.com", "work@example.com"])

seed(profiles={"OrderedIdentifiers": [mail.PROFILE_ID], "ProfileMetadata": {}})
dev, out = device()
clear_calls()
mail.run(m, dev, out)
equal("a profile already on the device is left alone", changes(), [])
done()
EOF
