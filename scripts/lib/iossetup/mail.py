"""Carry the Mac's Mail setup to the device: the accounts, and the options
that have the same meaning on both.

Accounts. Mail on the Mac is asked, through its scripting interface, which
accounts it has. An iCloud account needs nothing (it arrives with the Apple
Account). Every other one becomes a payload of one configuration profile:
Google sign-in for a Gmail or Google Workspace account, Exchange with modern
sign-in for a Microsoft one, IMAP for the rest. The profile holds addresses
and server names and never a password: the device asks for each, or opens the
provider's sign-in page, when the profile is approved.

The device cannot be asked which accounts it has over USB, and a profile sent
to a phone whose accounts were added by hand would add every one twice. So
the profile is sent only when the device shows fewer accounts than the Mac
(read from Settings through WebDriverAgent), or when the person says to.

Options. A Mail preference the Mac holds an explicit value for is mirrored to
the switch of the same meaning in Settings > Apps > Mail; `mail.settings` and
`mail.choices` in the manifest set any other row by its label. The labels are
the ones iOS 27.4 shows in English (read 2026-12-26). Swipe actions are not
among them: iOS 27.4 has no Swipe Options row in Mail's settings, so those
stay on the checklist.
"""
from __future__ import annotations

import hashlib
import json
import plistlib
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional

from .device import Device
from .manifest import Manifest
from .settings import SWITCH, _wait
from .util import SetupError, Ui, state_dir
from .wda import SETTINGS, Wda, WdaError

MAIL_APP = "com.apple.mobilemail"
PROFILE_ID = "ios-setup.mail-accounts"
NAMESPACE = uuid.UUID("6f1c6c1e-6a0c-4b53-9d5e-2f0d3c2b7a11")
# Mac preference -> (the switch on the device, how its value maps)
MIRROR = {
    "ThreadingDefault": ("Organize by Thread", lambda v: bool(v)),
    "ConversationViewSortDescending": ("Most Recent Message on Top", lambda v: bool(v)),
    "DisableURLLoading": ("Load Remote Images", lambda v: not bool(v)),
}
# One property at a time, each guarded: Mail raises on a property an account
# type does not have (an Exchange account has no delivery account), and one
# raise would otherwise lose every account.
ACCOUNTS_SCRIPT = r'''
var m = Application("Mail"); var out = [];
function g(f) { try { var v = f(); return v === undefined ? null : v } catch (e) { return null } }
(g(function () { return m.accounts() }) || []).forEach(function (a) {
  out.push({
    name: g(function () { return a.name() }), full_name: g(function () { return a.fullName() }),
    type: String(g(function () { return a.accountType() })), enabled: g(function () { return a.enabled() }),
    addresses: g(function () { return a.emailAddresses() }) || [], user: g(function () { return a.userName() }),
    server: g(function () { return a.serverName() }), port: g(function () { return a.port() }),
    ssl: g(function () { return a.usesSsl() }),
    smtp: g(function () { var d = a.deliveryAccount(); return d ? {server: d.serverName(), port: d.port(), ssl: d.usesSsl(), user: d.userName()} : null })
  })
});
JSON.stringify(out)
'''


def mac_accounts(device: Device) -> List[Dict[str, Any]]:
    """The Mac's enabled Mail accounts. Opens Mail if it is closed, and macOS
    asks once for permission to control it."""
    osascript = device.tools.need("osascript", "it asks Mail for its accounts")
    last = ""
    for _ in range(3):
        result = device.runner.read([osascript, "-l", "JavaScript", "-e", ACCOUNTS_SCRIPT], timeout=90)
        if result.ok:
            try:
                data = json.loads(result.out.strip() or "[]")
            except ValueError:
                data = None
            if isinstance(data, list):
                return [a for a in data if a.get("enabled") is not False and a.get("addresses")]
        last = result.tail(1)
        time.sleep(4)  # a Mail that was just opened answers after it has loaded
    raise SetupError(f"Mail on this Mac did not list its accounts ({last or 'no answer'}); "
                     "allow the terminal to control Mail in System Settings > Privacy & Security > Automation")


def mac_preference(device: Device, key: str) -> Optional[Any]:
    defaults = device.tools.find("defaults")
    if not defaults:
        return None
    result = device.runner.read([defaults, "read", "com.apple.mail", key], timeout=20)
    text = result.out.strip()
    if not result.ok or not text:
        return None
    return int(text) if text.lstrip("-").isdigit() else text


def classify(account: Dict[str, Any]) -> str:
    kind = (account.get("type") or "").lower()
    server = (account.get("server") or "").lower()
    domain = account["addresses"][0].rsplit("@", 1)[-1].lower()
    if kind == "icloud" or server.endswith("mail.me.com"):
        return "icloud"
    if server.endswith("gmail.com") or server.endswith("googlemail.com"):
        return "google"
    if kind in ("unknown", "exchange", "ews") and not server or server.endswith("office365.com") \
            or domain.endswith("onmicrosoft.com") or domain in ("outlook.com", "hotmail.com", "live.com"):
        return "exchange"
    if kind in ("imap", "pop"):
        return kind
    return "manual"


def _payload(kind: str, address: str, body: Dict[str, Any]) -> Dict[str, Any]:
    ident = hashlib.sha256(address.lower().encode()).hexdigest()[:12]
    body.update({"PayloadType": kind, "PayloadVersion": 1, "PayloadIdentifier": f"{PROFILE_ID}.{ident}",
                 "PayloadUUID": str(uuid.uuid5(NAMESPACE, kind + address.lower())).upper(),
                 "PayloadDisplayName": address})
    return body


def build_profile(accounts: List[Dict[str, Any]]) -> Optional[bytes]:
    """The .mobileconfig for these accounts, or None when none needs one.
    Identifiers come from the addresses, so the same accounts always make the
    same profile and a re-send replaces it."""
    payloads = []
    for account in accounts:
        address = account["addresses"][0]
        name = account.get("name") or address
        kind = classify(account)
        if kind == "google":
            payloads.append(_payload("com.apple.google-oauth", address, {
                "EmailAddress": address, "AccountDescription": name,
                **({"AccountName": account["full_name"]} if account.get("full_name") else {})}))
        elif kind == "exchange":
            payloads.append(_payload("com.apple.eas.account", address, {
                "EmailAddress": address, "UserName": address, "Host": account.get("server") or "outlook.office365.com",
                "SSL": True, "OAuth": True}))
        elif kind == "imap":
            smtp = account.get("smtp") or {}
            user = account.get("user") or address
            payloads.append(_payload("com.apple.mail.managed", address, {
                "EmailAccountType": "EmailTypeIMAP", "EmailAddress": address, "EmailAccountDescription": name,
                "EmailAccountName": account.get("full_name") or address,
                "IncomingMailServerAuthentication": "EmailAuthPassword",
                "IncomingMailServerHostName": account["server"], "IncomingMailServerPortNumber": int(account.get("port") or 993),
                "IncomingMailServerUseSSL": bool(account.get("ssl", True)), "IncomingMailServerUsername": user,
                "OutgoingMailServerAuthentication": "EmailAuthPassword",
                "OutgoingMailServerHostName": smtp.get("server") or account["server"],
                "OutgoingMailServerPortNumber": int(smtp.get("port") or 587),
                "OutgoingMailServerUseSSL": bool(smtp.get("ssl", True)),
                "OutgoingMailServerUsername": smtp.get("user") or user, "OutgoingPasswordSameAsIncomingPassword": True}))
    if not payloads:
        return None
    return plistlib.dumps({
        "PayloadType": "Configuration", "PayloadVersion": 1, "PayloadIdentifier": PROFILE_ID,
        "PayloadUUID": str(uuid.uuid5(NAMESPACE, PROFILE_ID)).upper(), "PayloadDisplayName": "Mail accounts",
        "PayloadDescription": "The mail accounts of your Mac, without passwords. Made by ios-setup.",
        "PayloadContent": payloads})


def masked(address: str) -> str:
    local, _, domain = address.partition("@")
    return (local[:2] + "***@" + domain) if domain else address


def wanted_options(manifest: Manifest, device: Device) -> Dict[str, bool]:
    options = manifest.get("mail", {})
    want: Dict[str, bool] = {}
    if options.get("mirror", True):
        for key, (label, convert) in MIRROR.items():
            value = mac_preference(device, key)
            if value is not None:
                want[label] = convert(value)
    want.update({k: bool(v) for k, v in (options.get("settings") or {}).items()})
    return want


def device_account_count(wda: Wda) -> Optional[int]:
    rows = wda.find("type == 'XCUIElementTypeButton' AND label BEGINSWITH 'Mail Accounts'")
    if len(rows) != 1:
        return None
    label = str(wda.attribute(rows[0], "label") or "")
    tail = label.rsplit(",", 1)[-1].strip()
    return int(tail) if tail.isdigit() else 0 if "," not in label else None


def choose(wda: Wda, row: str, value: str, dry_run: bool) -> str:
    """Set a row that opens a list (Preview, Undo Send Delay). `already`,
    `changed`, `would`, `absent` or `stuck`."""
    def current() -> Optional[str]:
        rows = wda.find(f"type == 'XCUIElementTypeButton' AND label BEGINSWITH {wda.quote(row + ',')}")
        return str(wda.attribute(rows[0], "label")).split(",", 1)[1].strip() if len(rows) == 1 else None
    now = current()
    if now is None:
        return "absent"
    if now == value:
        return "already"
    if dry_run:
        return "would"
    rows = wda.find(f"type == 'XCUIElementTypeButton' AND label BEGINSWITH {wda.quote(row + ',')}")
    wda.show(rows[0])
    wda.click(rows[0])
    options = _wait(wda, f"(type == 'XCUIElementTypeButton' OR type == 'XCUIElementTypeCell' OR "
                         f"type == 'XCUIElementTypeStaticText') AND label == {wda.quote(value)}")
    if not options:
        back = wda.find("type == 'XCUIElementTypeButton' AND label == 'Back'")
        if back:
            wda.click(back[0])
        return "absent"
    wda.click(options[0])
    back = wda.find("type == 'XCUIElementTypeButton' AND label == 'Back'")
    if back and current() is None:
        wda.click(back[0])
    for _ in range(6):
        time.sleep(0.4)
        if current() == value:
            return "changed"
    return "stuck"


def run(manifest: Manifest, device: Device, ui: Ui, env=None, send: bool = False) -> Dict[str, Any]:
    options = manifest.get("mail", {})
    report: Dict[str, Any] = {}
    if not options.get("enabled") and not send and not getattr(ui, "mail_requested", False):
        ui.info("carrying Mail over from the Mac is off (mail.enabled)")
        return report
    dry_run = device.runner.dry_run
    accounts = [a for a in mac_accounts(device) if a["addresses"][0] not in (options.get("skip") or [])]
    kinds = {a["addresses"][0]: classify(a) for a in accounts}
    for address, kind in sorted(kinds.items()):
        ui.info(f"{masked(address)}: " + {
            "icloud": "iCloud, arrives with the Apple Account", "google": "Google sign-in", "exchange": "Exchange sign-in",
            "imap": "IMAP, the device asks for its password", "pop": "POP: add it by hand", "manual": "add it by hand"}[kind])
    profile = build_profile(accounts) if options.get("accounts", True) else None
    want = wanted_options(manifest, device)
    choices = dict(options.get("choices") or {})
    have_profile = PROFILE_ID in {p["identifier"] for p in device.profiles()}
    with Wda(device, ui, manifest["settings"].get("automation", {}).get("wda_bundle_id"), env) as wda:
        usable = wda.start() and not wda.locked()
        count: Optional[int] = None
        if usable:
            wda.terminate(SETTINGS)
            wda.open_url("App-prefs:" + MAIL_APP)
            # The row, not the navigation bar: Settings shows a bar before
            # it has finished opening the page that was asked for.
            _wait(wda, "type == 'XCUIElementTypeButton' AND label BEGINSWITH 'Mail Accounts'", 8.0)
            count = device_account_count(wda)
            for label, value in sorted(want.items()):
                try:
                    outcome = wda.set_toggle(label, value, SWITCH, dry_run)
                except WdaError as exc:
                    outcome = str(exc)
                _say(ui, f"Mail: {label} {'on' if value else 'off'}", outcome)
            for row, value in sorted(choices.items()):
                try:
                    outcome = choose(wda, row, str(value), dry_run)
                except WdaError as exc:
                    outcome = str(exc)
                _say(ui, f"Mail: {row} = {value}", outcome)
        elif want or choices:
            ui.todo(f"{len(want) + len(choices)} Mail option(s) to set by hand in Settings > Apps > Mail "
                    "(WebDriverAgent is not available, or the device is locked): "
                    + ", ".join(f"{k} {'on' if v else 'off'}" for k, v in sorted(want.items()))
                    + "".join(f", {k} = {v}" for k, v in sorted(choices.items())))
    report["device_accounts"] = count
    needing = [a for a, k in kinds.items() if k not in ("icloud", "pop", "manual")]
    if profile is None or not needing:
        return report
    if have_profile and not send:
        ui.ok("the mail accounts profile is on the device")
        return report
    expected = len(kinds)
    if not send and (count is None or count >= expected):
        shown = "an unknown number of" if count is None else str(count)
        ui.info(f"the device shows {shown} mail account(s) and the Mac has {expected}: the accounts profile is not sent, "
                "because it would add each account a second time. `ios-setup mail send` sends it anyway")
        return report
    path = state_dir(env) / device.udid / "mail-accounts.mobileconfig"
    if dry_run:
        ui.would(f"send a profile with {len(needing)} mail account(s), without passwords, for you to approve on the device")
        return report
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(profile)
    path.chmod(0o600)
    result = device.pmd3("profile", "install", str(path), timeout=120)
    if not result.ok:
        ui.fail(f"could not send the mail accounts profile: {result.tail(2)}")
        return report
    from .profiles import APPROVE
    ui.todo(f"approve Mail accounts on the device ({APPROVE}); it then asks you to sign in to each of "
            f"{len(needing)} account(s)")
    report["profile_sent"] = True
    return report


def _say(ui: Ui, what: str, outcome: str) -> None:
    if outcome == "already":
        ui.ok(what)
    elif outcome == "changed":
        ui.ok(what + " (changed)")
    elif outcome == "would":
        ui.would("set " + what)
    else:
        ui.todo(f"set by hand, {what}: {outcome}")
