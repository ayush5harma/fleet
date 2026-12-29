"""The `ios-setup` command."""
from __future__ import annotations

import argparse
import os
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

from . import apps as apps_mod
from . import backup as backup_mod
from . import eider as eider_mod
from . import layout as layout_mod
from . import mail as mail_mod
from . import preflight, records
from . import profiles as profiles_mod
from . import settings as settings_mod
from .device import Device, pick_device
from .manifest import Manifest, load, normalise_app, setup_dir
from .util import Runner, SetupError, Tools, Ui, expand, read_json, variables, write_json

STAGES = ("profiles", "apps", "eider", "layout", "settings", "mail")
TOOLS = (
    ("pymobiledevice3", "reads the device, installs apps, copies files", True),
    ("ideviceinstaller", "second install tool", False),
    ("ios", "go-ios: third install tool", False),
    ("ipatool", "App Store downloads, only when appstore.method is ipatool", False),
    ("codesign", "signs custom apps", True),
    ("security", "reads profiles and the keychain", True),
    ("xcrun", "Apple's devicectl: starts WebDriverAgent and Eider", False),
)


class Context:
    def __init__(self, args: argparse.Namespace):
        self.args = args
        self.env = dict(os.environ)
        self.ui = Ui()
        self.runner = Runner(self.ui, dry_run=getattr(args, "dry_run", False))
        self.tools = Tools(self.env)
        self.folder = setup_dir(getattr(args, "dir", None), self.env)
        self._device: Optional[Device] = None
        self._manifest: Optional[Manifest] = None

    @property
    def device(self) -> Device:
        if self._device is None:
            self._device = pick_device(self.runner, self.tools, getattr(self.args, "device", None))
        return self._device

    def manifest(self, require_owner: bool = True, with_device: bool = True) -> Manifest:
        if self._manifest is None:
            identity = self.device.identity() if with_device else None
            self._manifest = load(self.folder, identity, self.env, require_owner=require_owner)
        return self._manifest


def layout_file(ctx: Context) -> Optional[Path]:
    manifest = ctx.manifest()
    declared = manifest.get("layout", {})
    name = declared.get(manifest.label or "") or declared.get(ctx.device.klass)
    if not name:
        return None
    return expand(name, variables(manifest.folder, ctx.env), manifest.folder)


# ── apply ───────────────────────────────────────────────────────────────────
def cmd_apply(ctx: Context) -> int:
    args, ui = ctx.args, ctx.ui
    chosen = [s for s in STAGES if (not args.only or s in args.only) and s not in (args.skip or [])]
    ui.stage("Device")
    device = ctx.device
    manifest = ctx.manifest()
    ui.ok(device.describe())
    ui.info("manifest: " + ", then ".join(manifest.layers))
    if ctx.runner.dry_run:
        ui.info("dry run: the device is read, nothing on it is changed")
    ui.stage("Before anything changes")
    # Only the settings stage reads the person's answers; a run without it
    # has no business renaming them.
    if args.fresh or "settings" in chosen:
        records.check(device, ui, ctx.env, fresh=args.fresh)
    plan, warned = None, len(ui.warnings)
    if "apps" in chosen:
        try:
            plan = apps_mod.build_plan(manifest, device, ui, args.update, ctx.env)
        except SetupError:
            pass  # the apps stage builds it again and reports why it cannot
    preflight.report(manifest, device, ui, chosen, plan, len(ui.warnings) > warned, ctx.env)
    report: Dict[str, Any] = {}
    origins: List[Dict[str, str]] = []
    for stage in chosen:
        try:
            if stage == "profiles":
                ui.stage("Profiles")
                report["profiles"] = profiles_mod.run(manifest, device, ui, env=ctx.env)
            elif stage == "apps":
                ui.stage("Apps")
                report["apps"] = apps_mod.run(manifest, device, ui, update=args.update, assume_yes=args.yes, env=ctx.env,
                                              plan=plan)
                origins = report["apps"]["origins"]
            elif stage == "eider":
                ui.stage("Eider")
                if "apps" not in chosen:
                    # On its own this stage still tells Eider which apps to
                    # follow; it used to hand over an empty list.
                    origins = apps_mod.present_origins(apps_mod.build_plan(manifest, device, ui, env=ctx.env))
                report["eider"] = eider_mod.run(manifest, device, ui, origins, ctx.env)
            elif stage == "layout":
                ui.stage("Home Screen")
                path = layout_file(ctx)
                if path is None:
                    ui.info("no layout declared for this device (run `ios-setup capture` on the device to copy)")
                elif not path.is_file():
                    ui.warn(f"the layout file is missing: {path}")
                else:
                    options = manifest.get("layout_options", {})
                    report["layout"] = layout_mod.apply(device, layout_mod.load_file(path), ui,
                                                        create_widgets=bool(options.get("create_widgets")),
                                                        assume_yes=args.yes, env=ctx.env)
            elif stage == "settings":
                ui.stage("Settings")
                report["settings"] = settings_mod.run(manifest, device, ui, ctx.env)
            elif stage == "mail":
                ui.stage("Mail")
                if ctx.runner.dry_run and manifest.get("mail", {}).get("enabled"):
                    ui.would("read the Mac's Mail accounts and options and compare them with the device "
                             "(`ios-setup --dry-run mail` does the reading)")
                else:
                    report["mail"] = mail_mod.run(manifest, device, ui, ctx.env)
        except SetupError as exc:
            # One stage failing does not stop the ones after it: a profile
            # that will not install is no reason to leave the apps missing.
            ui.fail(f"{stage}: {exc}")
    ui.stage("Summary")
    if "apps" in report:
        a = report["apps"]
        ui.info(f"apps: {len(a['present'])} present, {len(a['installed'])} "
                f"{'would be installed' if ctx.runner.dry_run else 'installed'}, {len(a['pending'])} for you, {len(a['failed'])} failed")
    last = backup_mod.sets(_backup_root(ctx)) if _backup_root(ctx) else []
    mine = [s for s in last if s.get("udid") == device.udid]
    ui.info(f"last backup of this device: {mine[0]['created'] if mine else 'none'} (`ios-setup backup` makes one)")
    if ui.failures:
        ui.info(f"{len(ui.failures)} failure(s) above; fix and run again, finished steps are not repeated")
    undone = [] if ctx.runner.dry_run else unfinished(manifest, device, report)
    if undone:
        ui.warn("not everything asked for is done (exit status 1): " + "; ".join(undone))
    if ui.todos:
        ui.stage("Still to do by hand")
        for line in ui.todos:
            ui.info(f"- {line}")
    return 1 if ui.failures or undone else 0


def unfinished(manifest: Any, device: Any, report: Dict[str, Any]) -> List[str]:
    """What the run was asked for and did not do, without anything having failed."""
    undone = []
    if "eider" in report and manifest["eider"].get("handover"):
        if report["eider"] is False:
            undone.append("Eider did not confirm the hand-over")
        elif report["eider"] is None and device.installed_version(manifest["eider"].get("bundle_id")) is None:
            undone.append("Eider is not on the device")
    missing = len(report.get("apps", {}).get("not_found", []))
    if missing:
        undone.append(f"{missing} app(s) of yours have no install file")
    problems = report.get("settings", {}).get("notifications", {}).get("problems", 0)
    if problems:
        undone.append(f"{problems} app(s) did not get their notification settings")
    return undone


def _backup_root(ctx: Context) -> Optional[Path]:
    try:
        return backup_mod.destination(ctx.manifest(), ctx.env)
    except SetupError:
        return None


# ── capture ─────────────────────────────────────────────────────────────────
def cmd_capture(ctx: Context) -> int:
    ui, device = ctx.ui, ctx.device
    ui.stage("Capture")
    ui.ok(device.describe())
    folder = ctx.folder
    base = load(folder, None, ctx.env)
    entries = apps_mod.capture(device, ui, base["appstore"].get("country", "us"), ctx.env)
    layout_name = f"layout-{device.klass}.json"
    target = folder / "manifest.json"
    if target.is_file():
        existing = read_json(target)
        known = {normalise_app(n, e).get("bundle_id") for n, e in (existing.get("apps") or {}).items() if e is not None}
        mine = existing.setdefault("apps", {})
        added = 0
        for name, entry in entries.items():
            if entry.get("bundle_id") in known:
                continue
            # The device's names are only display names. An entry the owner
            # wrote under one is never replaced: without a bundle id (a link,
            # a file, an address) it may well be this very app.
            if name in mine:
                if mine[name] is None or not normalise_app(name, mine[name]).get("bundle_id"):
                    ui.info(f"kept your entry `{name}`; {entry['bundle_id']} on the device was not added beside it")
                    continue
                suffix = 2
                while f"{name} ({suffix})" in mine:
                    suffix += 1
                name = f"{name} ({suffix})"
            mine[name] = entry
            added += 1
        existing.setdefault("layout", {}).setdefault(device.klass, layout_name)
        data, what = existing, f"{added} new app(s) added to"
    else:
        data = {"version": 1, "apps": entries, "layout": {device.klass: layout_name}}
        what = f"{len(entries)} app(s) written to"
    if ctx.runner.dry_run:
        ui.would(f"{what} {target}")
    else:
        folder.mkdir(parents=True, exist_ok=True)
        write_json(target, data)
        ui.ok(f"{what} {target}")
    layout_mod.capture(device, folder / layout_name, ui)
    ui.info("the manifest is yours to edit: remove what a fresh device should not get, "
            "give custom apps a `path` or a source, then try `ios-setup --dry-run`")
    return 0


# ── status / doctor ─────────────────────────────────────────────────────────
def cmd_status(ctx: Context) -> int:
    ui = ctx.ui
    ui.stage("Tools")
    for name, why, required in TOOLS:
        path = ctx.tools.find(name)
        if path:
            ui.ok(f"{name}: {path}")
        else:
            (ui.fail if required else ui.info)(f"{name}: not found ({why})")
    ui.ok(f"layout writes and backups: {ctx.tools.pmd3_python()}") if ctx.tools.pmd3_python() else \
        ui.warn("the Python behind pymobiledevice3 was not found; layout writes and backups need it")
    ui.stage("Manifest")
    ui.info(f"folder: {ctx.folder}")
    try:
        device = ctx.device
    except SetupError as exc:
        manifest = load(ctx.folder, None, ctx.env)
        ui.info(f"{len(manifest.apps)} app(s) declared; layers: " + (", ".join(manifest.layers) or "none"))
        ui.stage("Device")
        ui.fail(str(exc))
        return 1
    manifest = ctx.manifest(require_owner=False)
    ui.info("layers: " + (", then ".join(manifest.layers) or "none (run `ios-setup capture`)"))
    ui.stage("Device")
    ui.ok(device.describe())
    mode = device.developer_mode()
    ui.info(f"Developer Mode: {'on' if mode else 'off' if mode is False else 'unknown'} "
            "(needed for apps signed with a development certificate, and for WebDriverAgent)")
    plan = apps_mod.build_plan(manifest, device, ui, env=ctx.env)
    counts = {k: len(plan.by_action(k)) for k in ("present", "install", "update", "pending")}
    ui.info(f"apps: {counts['present']} present, {counts['install']} to install, {counts['pending']} for you to install")
    for item in plan.by_action("install"):
        ui.info(f"- to install: {item.name}")
    path = layout_file(ctx)
    if path and path.is_file():
        state = device.icon_state()
        check = layout_mod.build_plan(layout_mod.load_file(path), state, device.apps(), device.klass)
        ui.info("Home Screen: " + ("matches the layout file" if check.unchanged else "differs from the layout file"))
        for widget in check.missing_widgets:
            ui.info(f"- widget to add by hand: {widget}")
    facts = settings_mod.probes(device)
    ui.info("backup encryption: " + ("on" if facts["backup_encrypted"] else "off")
            + "; iCloud Backup: " + {True: "on", False: "off", None: "unknown"}[facts["icloud_backup"]])
    records.check(device, ui, ctx.env, look_only=True)
    ui.info(f"checklist: {len(settings_mod.pending(manifest, device, ctx.env))} item(s) open")
    return 1 if ui.failures else 0


# ── add ─────────────────────────────────────────────────────────────────────
def cmd_add(ctx: Context) -> int:
    ui, args = ctx.ui, ctx.args
    target = ctx.folder / "manifest.json"
    data = read_json(target) if target.is_file() else {"version": 1, "apps": {}}
    text = args.what
    if text.lower().endswith(".ipa") and "://" not in text:
        path = Path(os.path.expanduser(text)).resolve()
        info = apps_mod.ipa_info(path)
        # Stored relative to a declared root when it sits under one, so the
        # manifest reads the same on another Mac.
        values = variables(ctx.folder, ctx.env)
        shown = str(path)
        for key in ("ICLOUD", "SETUP_DIR", "HOME"):
            root = values.get(key)
            if root and shown.startswith(root.rstrip("/") + "/"):
                shown = "${" + key + "}" + shown[len(root.rstrip("/")):]
                break
        entry: Any = {"source": "ipa", "path": shown, "bundle_id": info["bundle_id"]}
        name = args.name or info["name"]
    else:
        entry = normalise_app(args.name or text, text)
        entry.pop("name", None)
        name = args.name
        if entry["source"] == "appstore":
            found = apps_mod.Store(load(ctx.folder, None, ctx.env)["appstore"].get("country", "us"), ctx.env).lookup(app_id=entry["id"])
            if found:
                entry["bundle_id"] = found["bundle_id"]
                name = name or found["name"]
        name = name or entry.get("bundle_id") or text
    if args.devices:
        entry["devices"] = args.devices
    replaced = name in (data.get("apps") or {})
    if ctx.runner.dry_run:
        ui.would(f"{'replace' if replaced else 'add'} {name} in {target}: {entry}")
        return 0
    data.setdefault("apps", {})[name] = entry
    ctx.folder.mkdir(parents=True, exist_ok=True)
    write_json(target, data)
    ui.ok(f"{'replaced' if replaced else 'added'} {name} ({entry['source']}) in {target}")
    return 0


# ── the smaller commands ────────────────────────────────────────────────────
def cmd_backup(ctx: Context) -> int:
    ctx.ui.stage("Backup")
    ctx.ui.ok(ctx.device.describe())
    backup_mod.run(ctx.manifest(require_owner=False), ctx.device, ctx.ui, ctx.env)
    return 0


def cmd_restore(ctx: Context) -> int:
    ctx.ui.stage("Restore")
    ctx.ui.ok(ctx.device.describe())
    return 0 if backup_mod.restore(ctx.manifest(require_owner=False), ctx.device, ctx.ui, ctx.args.source, ctx.env) else 1


def cmd_layout(ctx: Context) -> int:
    ui, device, args = ctx.ui, ctx.device, ctx.args
    ui.stage("Home Screen")
    if args.action == "capture":
        layout_mod.capture(device, ctx.folder / f"layout-{device.klass}.json", ui)
        return 0
    if args.action == "restore":
        if not args.file:
            raise SetupError("name the snapshot to restore (the path a layout write printed)")
        path = Path(os.path.expanduser(args.file))
    else:
        path = Path(os.path.expanduser(args.file)) if args.file else layout_file(ctx)
        if path is None:
            raise SetupError("no layout declared for this device; name a layout file")
    create = bool(ctx.manifest(require_owner=False).get("layout_options", {}).get("create_widgets"))
    return 0 if layout_mod.apply(device, layout_mod.load_file(path), ui, create_widgets=create,
                                 assume_yes=args.yes, env=ctx.env) else 1


def cmd_checklist(ctx: Context) -> int:
    device, manifest = ctx.device, ctx.manifest(require_owner=False)
    records.check(device, ctx.ui, ctx.env)
    own = not ctx.runner.dry_run and records.proven(device, ctx.env)
    for ids, value, verb in ((ctx.args.done, "done", "mark done"), (ctx.args.skip_item, "skipped", "mark skipped"),
                             (ctx.args.reopen, None, "reopen")):
        for item in ids or []:
            if ctx.runner.dry_run:
                ctx.ui.would(f"{verb}: {item}")
            else:
                settings_mod.mark(device, item, value, ctx.env)
    left = settings_mod.show_checklist(manifest, device, ctx.ui, ctx.env, walk=ctx.args.walk)
    if own:
        records.stamp(device, ctx.ui, ctx.env)
    if not left:
        ctx.ui.ok("nothing open on the checklist")
    return 0


def cmd_notifications(ctx: Context) -> int:
    device, manifest, ui = ctx.device, ctx.manifest(require_owner=False), ctx.ui
    if ctx.args.action == "plan":
        settings_mod.show_plan(settings_mod.plan(manifest, device, ctx.env), ui)
        return 0
    ui.stage("Notifications")
    records.check(device, ui, ctx.env, fresh=getattr(ctx.args, "fresh", False))
    if ctx.args.action == "undo":
        counts = settings_mod.undo(manifest, device, ui, ctx.env, only=ctx.args.app)
    else:
        counts = settings_mod.apply_plan(manifest, device, ui, ctx.env, everything=ctx.args.all, only=ctx.args.app,
                                         turn_on=True if ctx.args.turn_on else None)
    return 1 if counts["problems"] else 0


def cmd_mail(ctx: Context) -> int:
    ctx.ui.stage("Mail")
    ctx.ui.ok(ctx.device.describe())
    ctx.ui.mail_requested = True  # asked for by name, whatever mail.enabled says
    mail_mod.run(ctx.manifest(require_owner=False), ctx.device, ctx.ui, ctx.env, send=ctx.args.action == "send")
    return 1 if ctx.ui.failures else 0


def build_parser() -> argparse.ArgumentParser:
    # SUPPRESS, so that an option given before the subcommand is not reset
    # by the subcommand's own default; main() fills in what was not given.
    common = argparse.ArgumentParser(add_help=False, argument_default=argparse.SUPPRESS)
    common.add_argument("--dir", help="the folder holding manifest.json (default: what this Mac declares, else ~/.config/ios-setup)")
    common.add_argument("--device", help="a UDID, the end of one, or a device name, when more than one is connected")
    common.add_argument("-n", "--dry-run", action="store_true", help="read the device and say what would happen; change nothing")
    common.add_argument("-y", "--yes", action="store_true", help="answer yes to confirmations (a restore, and turning on backup encryption, still ask)")
    parser = argparse.ArgumentParser(prog="ios-setup", parents=[common],
                                     description="Bring an iPhone or iPad to the state a manifest declares.")
    sub = parser.add_subparsers(dest="command")
    apply = sub.add_parser("apply", parents=[common], help="the full run (the default)")
    for p in (parser, apply):
        p.add_argument("--only", action="append", choices=STAGES, default=argparse.SUPPRESS,
                       help="run only this stage (repeatable)")
        p.add_argument("--skip", action="append", choices=STAGES, default=argparse.SUPPRESS,
                       help="leave this stage out (repeatable)")
        p.add_argument("--update", action="store_true", default=argparse.SUPPRESS,
                       help="also update custom apps that have a newer version")
        p.add_argument("--fresh", action="store_true", default=argparse.SUPPRESS,
                       help="the device was erased: do not use the records of earlier runs (they are kept, renamed)")
    sub.add_parser("capture", parents=[common], help="write a manifest and a layout from the connected device")
    sub.add_parser("status", parents=[common], help="tools, manifest and what a run would do")
    sub.add_parser("doctor", parents=[common], help="the same as status")
    add = sub.add_parser("add", parents=[common], help="add an app: an App Store link, an .ipa path or address, or a bundle id")
    add.add_argument("what")
    add.add_argument("--name")
    add.add_argument("--devices", nargs="+", help="iphone, ipad or a device label")
    sub.add_parser("backup", parents=[common], help="encrypted backup, packed into the backup folder")
    restore = sub.add_parser("restore", parents=[common], help="restore the newest backup set (replaces the device's data)")
    restore.add_argument("--from", dest="source", help="a backup set's folder")
    layout = sub.add_parser("layout", parents=[common], help="capture, apply or restore the Home Screen layout")
    layout.add_argument("action", choices=("capture", "apply", "restore"))
    layout.add_argument("file", nargs="?")
    checklist = sub.add_parser("checklist", parents=[common], help="the settings that are yours to make")
    checklist.add_argument("--walk", action="store_true", help="go through them one by one")
    checklist.add_argument("--done", nargs="+", metavar="ID")
    checklist.add_argument("--skip-item", nargs="+", metavar="ID")
    checklist.add_argument("--reopen", nargs="+", metavar="ID")
    notifications = sub.add_parser("notifications", parents=[common], help="per-app notification profiles")
    notifications.add_argument("action", choices=("plan", "apply", "undo"))
    notifications.add_argument("--all", action="store_true", help="revisit apps already set")
    notifications.add_argument("--turn-on", action="store_true",
                               help="also switch on an app whose notifications are off on the device")
    notifications.add_argument("--app", action="append", help="only this app (bundle id or name; repeatable)")
    mail = sub.add_parser("mail", parents=[common], help="carry the Mac's Mail accounts and options to the device")
    mail.add_argument("action", choices=("apply", "send"), nargs="?", default="apply",
                      help="send: send the accounts profile even when the device already shows accounts")
    return parser


COMMANDS = {"mail": cmd_mail, "apply": cmd_apply, "capture": cmd_capture, "status": cmd_status, "doctor": cmd_status, "add": cmd_add,
            "backup": cmd_backup, "restore": cmd_restore, "layout": cmd_layout, "checklist": cmd_checklist,
            "notifications": cmd_notifications}


def main(argv: Optional[List[str]] = None) -> int:
    args = build_parser().parse_args(argv)
    if not args.command:
        args.command = "apply"
    for name, default in (("dir", None), ("device", None), ("dry_run", False), ("yes", False),
                          ("only", None), ("skip", None), ("update", False), ("fresh", False)):
        if not hasattr(args, name):
            setattr(args, name, default)
    started = time.monotonic()
    ctx = Context(args)
    try:
        code = COMMANDS[args.command](ctx)
    except SetupError as exc:
        ctx.ui.fail(str(exc))
        code = 1
    except KeyboardInterrupt:
        ctx.ui.fail("stopped")
        code = 130
    if args.command == "apply":
        ctx.ui.info(f"took {int(time.monotonic() - started)} s")
    return code


if __name__ == "__main__":
    sys.exit(main())
